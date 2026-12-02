import DSHManagerCore
import Darwin
import Foundation

public struct LiveWebSmokeProber: WebSmokeProbing {
    private let configuration: InstallerSmokeConfiguration

    public init(configuration: InstallerSmokeConfiguration = .default) {
        self.configuration = configuration
    }

    public func probe(generation: RuntimeGeneration,
                      dataGeneration: DataGeneration,
                      node: NodeRuntimeIdentity,
                      cliExecutableURL: URL) async throws -> WebSmokeEvidence {
        let child = try InstallerSmokeChild.start(node: node,
                                                  cliExecutableURL: cliExecutableURL,
                                                  dataGeneration: dataGeneration,
                                                  maximumOutputBytes: 4 * 1024 * 1024)
        let readyURL: URL
        do {
            readyURL = try child.waitForReadyURL(timeout: configuration.startupTimeout)
        } catch {
            _ = try? child.stop(grace: configuration.stopGrace)
            throw error
        }
        do {
            let authentication = try await probeAuthentication(readyURL)
            let stoppedCleanly = try child.stop(grace: configuration.stopGrace)
            return WebSmokeEvidence(readyLogObserved: true,
                                    authenticationStatus: authentication.status,
                                    signedCookiePresent: authentication.cookiePresent,
                                    stoppedCleanly: stoppedCleanly)
        } catch {
            _ = try? child.stop(grace: configuration.stopGrace)
            throw error
        }
    }

    private func probeAuthentication(_ url: URL) async throws -> (status: Int, cookiePresent: Bool) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = self.configuration.requestTimeout
        configuration.timeoutIntervalForResource = self.configuration.requestTimeout
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: url) { _, response, error in
                if error != nil {
                    continuation.resume(throwing: InstallerSupport.error("install.smoke_auth_request_failed", "The temporary Web authentication probe failed."))
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    continuation.resume(throwing: InstallerSupport.error("install.smoke_auth_response_invalid", "The temporary Web authentication probe returned a non-HTTP response."))
                    return
                }
                let cookie = http.value(forHTTPHeaderField: "Set-Cookie")
                continuation.resume(returning: (http.statusCode, cookie?.isEmpty == false))
            }.resume()
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class InstallerSmokeChild: @unchecked Sendable {
    private let pid: pid_t
    private let outputDirectory: URL
    private let stdoutURL: URL
    private let stderrURL: URL
    private let maximumOutputBytes: Int
    private let exitStatus: InstallerLockedBox<Int32?>

    private init(pid: pid_t,
                 outputDirectory: URL,
                 stdoutURL: URL,
                 stderrURL: URL,
                 maximumOutputBytes: Int,
                 exitStatus: InstallerLockedBox<Int32?>) {
        self.pid = pid
        self.outputDirectory = outputDirectory
        self.stdoutURL = stdoutURL
        self.stderrURL = stderrURL
        self.maximumOutputBytes = maximumOutputBytes
        self.exitStatus = exitStatus
    }

    deinit {
        try? FileManager.default.removeItem(at: outputDirectory)
    }

    static func start(node: NodeRuntimeIdentity,
                      cliExecutableURL: URL,
                      dataGeneration: DataGeneration,
                      maximumOutputBytes: Int) throws -> InstallerSmokeChild {
        let outputDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-smoke-output-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let stdoutURL = outputDirectory.appendingPathComponent("stdout")
            let stderrURL = outputDirectory.appendingPathComponent("stderr")
            guard FileManager.default.createFile(atPath: stdoutURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                  FileManager.default.createFile(atPath: stderrURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw InstallerSupport.error("install.smoke_output_failed", "The temporary DSH Web output files could not be created.")
            }
            let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
            let stderrHandle = try FileHandle(forWritingTo: stderrURL)
            defer {
                try? stdoutHandle.close()
                try? stderrHandle.close()
            }
            var fileActions: posix_spawn_file_actions_t?
            var attributes: posix_spawnattr_t?
            var ownsFileActions = false
            var ownsAttributes = false
            defer {
                if ownsFileActions { posix_spawn_file_actions_destroy(&fileActions) }
                if ownsAttributes { posix_spawnattr_destroy(&attributes) }
            }
            guard posix_spawn_file_actions_init(&fileActions) == 0 else {
                throw InstallerSupport.error("install.smoke_spawn_failed", "The temporary DSH Web process could not be prepared.")
            }
            ownsFileActions = true
            guard posix_spawn_file_actions_adddup2(&fileActions, stdoutHandle.fileDescriptor, STDOUT_FILENO) == 0,
                  posix_spawn_file_actions_adddup2(&fileActions, stderrHandle.fileDescriptor, STDERR_FILENO) == 0,
                  posix_spawn_file_actions_addclose(&fileActions, stdoutHandle.fileDescriptor) == 0,
                  posix_spawn_file_actions_addclose(&fileActions, stderrHandle.fileDescriptor) == 0 else {
                throw InstallerSupport.error("install.smoke_spawn_failed", "The temporary DSH Web output descriptors could not be configured.")
            }
            guard posix_spawnattr_init(&attributes) == 0 else {
                throw InstallerSupport.error("install.smoke_spawn_failed", "The temporary DSH Web process attributes could not be prepared.")
            }
            ownsAttributes = true
            let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
            guard posix_spawnattr_setflags(&attributes, flags) == 0,
                  posix_spawnattr_setpgroup(&attributes, 0) == 0 else {
                throw InstallerSupport.error("install.smoke_spawn_failed", "The temporary DSH Web process group could not be configured.")
            }

            let nodePath = node.directory.url.appendingPathComponent("bin/node").path
            let arguments = [nodePath, cliExecutableURL.path, "web", "--host", "127.0.0.1", "--port", "0", "--no-open"]
            let environment = [
                "PATH=" + node.directory.url.appendingPathComponent("bin").path + ":/usr/bin:/bin",
                "HOME=" + dataGeneration.directory.url.path,
                "TMPDIR=" + dataGeneration.directory.url.path,
                "LANG=C",
                "LC_ALL=C",
                "DSH_HOME=" + dataGeneration.dshHome.url.path,
                "DSH_AGENTS_HOME=" + dataGeneration.agentsHome.url.path,
                "NO_COLOR=1"
            ]
            var argv = arguments.map { strdup($0) }
            argv.append(nil)
            var envp = environment.map { strdup($0) }
            envp.append(nil)
            defer {
                for pointer in argv { if let pointer { free(pointer) } }
                for pointer in envp { if let pointer { free(pointer) } }
            }
            var childPID: pid_t = 0
            let result = argv.withUnsafeMutableBufferPointer { argvBuffer in
                envp.withUnsafeMutableBufferPointer { envpBuffer in
                    posix_spawn(&childPID, nodePath, &fileActions, &attributes, argvBuffer.baseAddress!, envpBuffer.baseAddress!)
                }
            }
            guard result == 0 else {
                throw InstallerSupport.error("install.smoke_spawn_failed", "The temporary DSH Web process could not be launched.")
            }
            return InstallerSmokeChild(pid: childPID,
                                       outputDirectory: outputDirectory,
                                       stdoutURL: stdoutURL,
                                       stderrURL: stderrURL,
                                       maximumOutputBytes: maximumOutputBytes,
                                       exitStatus: InstallerLockedBox<Int32?>(nil))
        } catch {
            try? FileManager.default.removeItem(at: outputDirectory)
            throw error
        }
    }

    func waitForReadyURL(timeout: TimeInterval) throws -> URL {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            _ = pollExit()
            if let status = exitStatus.value {
                throw InstallerSupport.error("install.smoke_process_exited", "The temporary DSH Web process exited before readiness with status \(status).")
            }
            let stdoutData = Self.readOutput(from: stdoutURL, maximumBytes: maximumOutputBytes)
            let stderrData = Self.readOutput(from: stderrURL, maximumBytes: maximumOutputBytes)
            if let url = Self.readyURL(in: stdoutData) ?? Self.readyURL(in: stderrData) { return url }
            usleep(50_000)
        }
        throw InstallerSupport.error("install.smoke_startup_timeout",
                                     "The temporary DSH Web process did not emit an authoritative ready URL (stdout \(Self.readOutput(from: stdoutURL, maximumBytes: maximumOutputBytes).count) bytes, stderr \(Self.readOutput(from: stderrURL, maximumBytes: maximumOutputBytes).count) bytes).")
    }

    func stop(grace: TimeInterval) throws -> Bool {
        if exitStatus.value != nil { return true }
        guard getpgid(pid) == pid else {
            throw InstallerSupport.error("install.smoke_identity_mismatch", "The temporary DSH Web process group identity changed before stop.")
        }
        guard kill(-pid, SIGTERM) == 0 || errno == ESRCH else {
            throw InstallerSupport.error("install.smoke_stop_failed", "The temporary DSH Web process group could not be stopped.")
        }
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline {
            if pollExit() { return true }
            usleep(50_000)
        }
        if pollExit() { return true }
        _ = pollExit()
        throw InstallerSupport.error("install.smoke_stop_timeout", "The temporary DSH Web process did not stop within the 10-second grace period; no SIGKILL was sent.")
    }

    @discardableResult
    private func pollExit() -> Bool {
        if exitStatus.value != nil { return true }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            exitStatus.value = status
            return true
        }
        return false
    }

    private static func readOutput(from url: URL, maximumBytes: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: max(0, maximumBytes))) ?? Data()
    }

    private static func readyURL(in data: Data) -> URL? {
        let marker = Data("dsh web:".utf8)
        var searchRange = data.startIndex..<data.endIndex
        while let range = data.range(of: marker, in: searchRange) {
            let lineStart = range.upperBound
            let lineEnd = data[lineStart...].firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) ?? data.endIndex
            let candidateData = Self.trimming(data[lineStart..<lineEnd], while: { $0 == 0x20 || $0 == 0x09 })
            if let candidate = String(data: candidateData, encoding: .utf8),
               let url = URL(string: candidate),
               let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               components.scheme?.lowercased() == "http",
               let host = components.host?.lowercased(),
               ["127.0.0.1", "localhost", "::1"].contains(Self.normalizeHost(host)),
               components.user == nil, components.password == nil, components.fragment == nil,
               components.path.isEmpty || components.path == "/",
               let port = components.port, port > 0, port <= Int(UInt16.max),
               let queryItems = components.queryItems, queryItems.count == 1,
               queryItems.allSatisfy({ $0.name == "token" }),
               let token = queryItems.first?.value, !token.isEmpty, token.count <= 4096,
               token.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }) {
                return url
            }
            searchRange = lineEnd..<data.endIndex
        }
        return nil
    }

    private static func trimming(_ data: Data.SubSequence, while predicate: (UInt8) -> Bool) -> Data {
        var start = data.startIndex
        var end = data.endIndex
        while start < end, predicate(data[start]) { start = data.index(after: start) }
        while end > start, predicate(data[data.index(before: end)]) { end = data.index(before: end) }
        return Data(data[start..<end])
    }

    private static func normalizeHost(_ host: String) -> String {
        var value = host.lowercased()
        if value.hasPrefix("["), value.hasSuffix("]") {
            value.removeFirst()
            value.removeLast()
        }
        return value
    }
}
