import DSHManagerCore
import Darwin
import Foundation

public struct NpmCommand: Sendable, Hashable {
    public let executableURL: URL
    public let arguments: [String]
    public let workingDirectory: URL
    public let environment: [String: String]
    public let outputDirectory: URL
    public let timeout: TimeInterval

    public init(executableURL: URL,
                arguments: [String],
                workingDirectory: URL,
                environment: [String: String],
                outputDirectory: URL,
                timeout: TimeInterval) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.outputDirectory = outputDirectory
        self.timeout = timeout
    }
}

public struct NpmCommandResult: Sendable, Hashable {
    public let terminationStatus: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let duration: TimeInterval

    public var succeeded: Bool { terminationStatus == 0 && !timedOut }
}

public struct NpmWorkspace: Sendable, Hashable {
    public let root: AbsolutePath
    public let prefix: AbsolutePath
    public let cache: AbsolutePath
    public let userConfig: AbsolutePath
    public let globalConfig: AbsolutePath
    public let home: AbsolutePath
    public let temporary: AbsolutePath

    public init(root: AbsolutePath, sharedCache: AbsolutePath? = nil) throws {
        self.root = root
        self.prefix = root.appending("prefix")!
        self.cache = sharedCache ?? root.appending("cache")!
        self.userConfig = root.appending("npm-user.conf")!
        self.globalConfig = root.appending("npm-global.conf")!
        self.home = root.appending("home")!
        self.temporary = root.appending("tmp")!
        for directory in [root, prefix, cache, home, temporary] {
            try InstallerSupport.ensurePrivateDirectory(directory)
        }
        try InstallerSupport.writePrivate(Data(), to: URL(fileURLWithPath: userConfig.rawValue))
        try InstallerSupport.writePrivate(Data(), to: URL(fileURLWithPath: globalConfig.rawValue))
    }

    public func command(node: NodeRuntimeIdentity,
                        npmCLI: URL,
                        arguments: [String],
                        workingDirectory: AbsolutePath,
                        additionalEnvironment: [String: String] = [:],
                        timeout: TimeInterval = 300) throws -> NpmCommand {
        let nodeURL = node.directory.url.appendingPathComponent("bin/node")
        guard FileManager.default.fileExists(atPath: nodeURL.path),
              FileManager.default.fileExists(atPath: npmCLI.path) else {
            throw InstallerSupport.error("install.npm_missing", "The selected Node runtime does not contain Node and npm.")
        }
        try InstallerSupport.ensurePrivateDirectory(workingDirectory)
        var environment = baseEnvironment(node: node)
        for (key, value) in additionalEnvironment {
            guard Self.allowedAdditionalKeys.contains(key) else {
                throw InstallerSupport.error("install.environment_rejected", "An installer environment override is not allowed.")
            }
            environment[key] = value
        }
        return NpmCommand(executableURL: nodeURL,
                          arguments: [npmCLI.path] + arguments,
                          workingDirectory: workingDirectory.url,
                          environment: environment,
                          outputDirectory: temporary.url,
                          timeout: max(1, timeout))
    }

    private func baseEnvironment(node: NodeRuntimeIdentity) -> [String: String] {
        [
            "PATH": node.directory.rawValue + "/bin:/usr/bin:/bin",
            "HOME": home.rawValue,
            "TMPDIR": temporary.rawValue,
            "LANG": "C",
            "LC_ALL": "C",
            "NPM_CONFIG_USERCONFIG": userConfig.rawValue,
            "NPM_CONFIG_GLOBALCONFIG": globalConfig.rawValue,
            "NPM_CONFIG_CACHE": cache.rawValue,
            "NPM_CONFIG_PREFIX": prefix.rawValue,
            "NPM_CONFIG_UPDATE_NOTIFIER": "false",
            "NPM_CONFIG_AUDIT": "false",
            "NPM_CONFIG_FUND": "false",
            "NPM_CONFIG_PROGRESS": "false"
        ]
    }

    private static let allowedAdditionalKeys: Set<String> = [
        "DSH_HOME", "DSH_AGENTS_HOME", "DSH_PROFILE", "CI", "NO_COLOR"
    ]
}

public struct NpmCommandRunner: Sendable {
    private let maximumOutputBytes: Int

    public init(maximumOutputBytes: Int = 2 * 1024 * 1024) {
        self.maximumOutputBytes = max(1024, maximumOutputBytes)
    }

    public func run(_ command: NpmCommand) async throws -> NpmCommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try Self.execute(command, maximumOutputBytes: maximumOutputBytes))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func runChecked(_ command: NpmCommand) async throws -> NpmCommandResult {
        let result = try await run(command)
        guard result.succeeded else {
            let reason = result.timedOut ? "timed out" : "exited with status \(result.terminationStatus)"
            throw InstallerSupport.error(result.timedOut ? "install.command_timeout" : "install.command_failed",
                                          "The isolated npm command \(reason).",
                                          operation: "npm.command",
                                          retryable: result.timedOut)
        }
        return result
    }

    private static func execute(_ command: NpmCommand, maximumOutputBytes: Int) throws -> NpmCommandResult {
        try InstallerSupport.ensurePrivateDirectory(AbsolutePath(validating: command.outputDirectory.path)!)
        let stdoutURL = command.outputDirectory.appendingPathComponent("stdout-" + UUID().uuidString)
        let stderrURL = command.outputDirectory.appendingPathComponent("stderr-" + UUID().uuidString)
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        chmod(stdoutURL.path, 0o600)
        chmod(stderrURL.path, 0o600)
        defer {
            try? FileManager.default.removeItem(at: stdoutURL)
            try? FileManager.default.removeItem(at: stderrURL)
        }
        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
        }

        let process = Process()
        process.executableURL = command.executableURL
        process.arguments = command.arguments
        process.currentDirectoryURL = command.workingDirectory
        process.environment = command.environment
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        let startedAt = Date()
        do {
            try process.run()
        } catch {
            throw InstallerSupport.error("install.command_launch_failed", "The isolated npm command could not be launched.")
        }
        let timedOut = InstallerLockedBox(false)
        DispatchQueue.global().asyncAfter(deadline: .now() + command.timeout) {
            if process.isRunning {
                timedOut.value = true
                process.terminate()
            }
        }
        let hardDeadline = startedAt.addingTimeInterval(command.timeout + 10)
        while process.isRunning && Date() < hardDeadline {
            usleep(50_000)
        }
        let stillRunning = process.isRunning
        if !stillRunning { process.waitUntilExit() }
        let status: Int32 = stillRunning ? -1 : process.terminationStatus
        return NpmCommandResult(terminationStatus: status,
                                stdout: Self.readOutput(stdoutURL, maximumBytes: maximumOutputBytes),
                                stderr: Self.readOutput(stderrURL, maximumBytes: maximumOutputBytes),
                                timedOut: timedOut.value || stillRunning,
                                duration: Date().timeIntervalSince(startedAt))
    }

    private static func readOutput(_ url: URL, maximumBytes: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumBytes) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
