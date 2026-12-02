import DSHManagerCore
import Darwin
import Foundation

public struct HelperLaunchSpec: Sendable {
    public let executable: AbsolutePath
    public let arguments: [String]
    public let environment: [String: String]
    public let bootstrapToken: Data
    public let socketPath: AbsolutePath
    public let recordPath: AbsolutePath

    public init(executable: AbsolutePath,
                arguments: [String],
                environment: [String: String],
                bootstrapToken: Data,
                socketPath: AbsolutePath,
                recordPath: AbsolutePath) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.bootstrapToken = bootstrapToken
        self.socketPath = socketPath
        self.recordPath = recordPath
    }
}

public protocol HelperLaunching: Sendable {
    func launch(_ spec: HelperLaunchSpec, beforeBootstrap: @Sendable (Int32) async throws -> Void) async throws -> Int32
}

public struct LiveHelperLauncher: HelperLaunching {
    public init() {}

    public func launch(_ spec: HelperLaunchSpec,
                       beforeBootstrap: @Sendable (Int32) async throws -> Void) async throws -> Int32 {
        guard FileManager.default.isExecutableFile(atPath: spec.executable.rawValue),
              spec.bootstrapToken.count == 32 else {
            throw ProcessSupervisorError.invalidHelperConfiguration
        }

        var pipeFDs: [Int32] = [-1, -1]
        guard pipe(&pipeFDs) == 0 else { throw ProcessSupervisorError.helperSpawnFailed }
        let readFD = pipeFDs[0]
        let writeFD = pipeFDs[1]
        defer { _ = close(writeFD) }
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        defer {
            if actions != nil { posix_spawn_file_actions_destroy(&actions) }
            if attributes != nil { posix_spawnattr_destroy(&attributes) }
        }
        guard posix_spawn_file_actions_init(&actions) == 0,
              posix_spawnattr_init(&attributes) == 0 else {
            _ = close(readFD)
            throw ProcessSupervisorError.helperSpawnFailed
        }
        guard posix_spawn_file_actions_addinherit_np(&actions, readFD) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else {
            _ = close(readFD)
            throw ProcessSupervisorError.helperSpawnFailed
        }
        let flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID)
        guard posix_spawnattr_setflags(&attributes, flags) == 0 else {
            _ = close(readFD)
            throw ProcessSupervisorError.helperSpawnFailed
        }

        let argvValues = [spec.executable.rawValue] + spec.arguments.map { argument in
            argument == "__DSH_BOOTSTRAP_FD__" ? String(readFD) : argument
        }
        let envValues = Self.sanitizedEnvironment(spec.environment).map { "\($0.key)=\($0.value)" }.sorted()
        let argv = argvValues.map { strdup($0) } + [nil]
        let envp = envValues.map { strdup($0) } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid,
                                 spec.executable.rawValue,
                                 &actions,
                                 &attributes,
                                 argv,
                                 envp)
        _ = close(readFD)
        guard result == 0, pid > 1 else { throw ProcessSupervisorError.helperSpawnFailed }
        do {
            // The broker cannot start Node until the spawn identity has been persisted.
            try await beforeBootstrap(pid)
            let written = spec.bootstrapToken.withUnsafeBytes { pointer in
                Darwin.write(writeFD, pointer.baseAddress, spec.bootstrapToken.count)
            }
            guard written == spec.bootstrapToken.count else {
                throw ProcessSupervisorError.helperSpawnFailed
            }
        } catch {
            Self.reapOnExit(pid)
            throw error
        }
        return pid
    }

    static func reapOnExit(_ pid: Int32) {
        var status: Int32 = 0
        let exited = waitpid(pid, &status, WNOHANG)
        if exited == pid || (exited < 0 && errno == ECHILD) { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler {
            var status: Int32 = 0
            while waitpid(pid, &status, WNOHANG) < 0 && errno == EINTR {}
            source.cancel()
        }
        source.resume()
    }

    private static func sanitizedEnvironment(_ requested: [String: String]) -> [String: String] {
        let allowed: Set<String> = ["PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ", "TERM"]
        var result: [String: String] = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        for (key, value) in requested where allowed.contains(key) {
            result[key] = value
        }
        return result
    }
}
