import DSHManagerCore
import Darwin
import Foundation

struct ChildLaunchSpec: Sendable {
    var executable: AbsolutePath
    var arguments: [String]
    var environment: [String: String]
    var workingDirectory: AbsolutePath?
    var logChannel: LogChannel

    func validated() throws -> ChildLaunchSpec {
        guard FileManager.default.isExecutableFile(atPath: executable.rawValue) else {
            throw ChildLaunchError.executableUnavailable
        }
        let executableURL = URL(fileURLWithPath: executable.rawValue)
        if let values = try? executableURL.resourceValues(forKeys: [.isRegularFileKey]),
           values.isRegularFile != true {
            throw ChildLaunchError.executableUnavailable
        }
        guard arguments.allSatisfy({ !$0.contains("\0") && !$0.contains("\n") && !$0.contains("\r") }) else {
            throw ChildLaunchError.invalidArgument
        }
        guard environment.keys.allSatisfy({ !$0.contains("=") && !$0.contains("\0") }),
              environment.values.allSatisfy({ !$0.contains("\0") }) else {
            throw ChildLaunchError.invalidEnvironment
        }
        return self
    }
}

enum ChildLaunchError: Error, Sendable {
    case executableUnavailable
    case invalidArgument
    case invalidEnvironment
    case spawnFailed(Int32)
    case fileActionFailed(Int32)
    case pipeFailed(Int32)
}

struct LaunchedChild: Sendable {
    let pid: Int32
    let identity: ProcessIdentity?
}

struct ChildExitStatus: Sendable {
    let pid: Int32
    let waitStatus: Int32

    var exitCode: Int32 { (waitStatus >> 8) & 0xff }
    var signal: Int32 { waitStatus & 0x7f }
    var didExitNormally: Bool { signal == 0 }
}

enum ChildLauncher {
    static func launch(_ spec: ChildLaunchSpec) throws -> LaunchedChild {
        let spec = try spec.validated()
        var stdoutPipe: [Int32] = [-1, -1]
        var stderrPipe: [Int32] = [-1, -1]
        guard pipe(&stdoutPipe) == 0 else { throw ChildLaunchError.pipeFailed(errno) }
        guard pipe(&stderrPipe) == 0 else {
            _ = close(stdoutPipe[0])
            _ = close(stdoutPipe[1])
            throw ChildLaunchError.pipeFailed(errno)
        }
        stdoutPipe[0] = moveAboveStdio(stdoutPipe[0])
        stdoutPipe[1] = moveAboveStdio(stdoutPipe[1])
        stderrPipe[0] = moveAboveStdio(stderrPipe[0])
        stderrPipe[1] = moveAboveStdio(stderrPipe[1])
        for fd in [stdoutPipe[0], stdoutPipe[1], stderrPipe[0], stderrPipe[1]] {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        var pid: pid_t = 0
        var ownsActions = false
        var ownsAttributes = false
        defer {
            if ownsActions { posix_spawn_file_actions_destroy(&actions) }
            if ownsAttributes { posix_spawnattr_destroy(&attributes) }
        }

        let actionsResult = posix_spawn_file_actions_init(&actions)
        guard actionsResult == 0 else { throw ChildLaunchError.fileActionFailed(actionsResult) }
        ownsActions = true
        let attributesResult = posix_spawnattr_init(&attributes)
        guard attributesResult == 0 else { throw ChildLaunchError.fileActionFailed(attributesResult) }
        ownsAttributes = true

        let flags = Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        var emptyMask = sigset_t()
        var defaultSignals = sigset_t()
        sigemptyset(&emptyMask)
        sigemptyset(&defaultSignals)
        sigaddset(&defaultSignals, SIGTERM)
        sigaddset(&defaultSignals, SIGINT)
        sigaddset(&defaultSignals, SIGHUP)
        sigaddset(&defaultSignals, SIGQUIT)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setsigmask(&attributes, &emptyMask) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaultSignals) == 0 else {
            throw ChildLaunchError.fileActionFailed(errno)
        }
        guard posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], STDERR_FILENO) == 0 else {
            throw ChildLaunchError.fileActionFailed(errno)
        }
        if let workingDirectory = spec.workingDirectory {
            guard posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.rawValue) == 0 else {
                throw ChildLaunchError.fileActionFailed(errno)
            }
        }

        let environment = ChildEnvironment.sanitized(spec.environment)
        let argvValues = [spec.executable.rawValue] + spec.arguments
        let envValues = environment.map { "\($0.key)=\($0.value)" }.sorted()
        let argv = argvValues.map { strdup($0) } + [nil]
        let envp = envValues.map { strdup($0) } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        let spawnResult = posix_spawn(&pid, spec.executable.rawValue, &actions, &attributes, argv, envp)
        _ = close(stdoutPipe[1])
        _ = close(stderrPipe[1])
        guard spawnResult == 0 else {
            _ = close(stdoutPipe[0])
            _ = close(stderrPipe[0])
            throw ChildLaunchError.spawnFailed(spawnResult)
        }

        startReader(fd: stdoutPipe[0], source: .stdout, channel: spec.logChannel)
        startReader(fd: stderrPipe[0], source: .stderr, channel: spec.logChannel)
        let identity = captureIdentityWithRetry(pid: pid)
        return LaunchedChild(pid: pid, identity: identity)
    }

    static func pollExit(pid: Int32) -> ChildExitStatus? {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid { return ChildExitStatus(pid: pid, waitStatus: status) }
        if result < 0 && errno == EINTR { return pollExit(pid: pid) }
        return nil
    }

    private static func startReader(fd: Int32, source: LogSource, channel: LogChannel) {
        Task {
            defer { _ = close(fd) }
            var pending = Data()
            var oversized = false
            while let chunk = await withBlockingIO({ readLogChunk(fd) }) {
                let lines = chunk.split(separator: 0x0A, omittingEmptySubsequences: false)
                for (index, line) in lines.enumerated() {
                    if pending.count + line.count > 8 * 1024 {
                        oversized = true
                        pending.removeAll(keepingCapacity: true)
                    }
                    if !oversized { pending.append(contentsOf: line) }
                    guard index < lines.count - 1 else { continue }
                    let text = oversized ? "[DSH log line exceeds 8 KiB]" : String(decoding: pending, as: UTF8.self)
                    await channel.append(text: text + "\n", source: source)
                    pending.removeAll(keepingCapacity: true)
                    oversized = false
                }
            }
            if !pending.isEmpty || oversized {
                let text = oversized ? "[DSH log line exceeds 8 KiB]" : String(decoding: pending, as: UTF8.self)
                await channel.append(text: text + "\n", source: source)
            }
        }
    }

    private static func readLogChunk(_ fd: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { return Data(buffer.prefix(count)) }
            if count < 0 && errno == EINTR { continue }
            return nil
        }
    }

    private static func moveAboveStdio(_ fd: Int32) -> Int32 {
        guard fd >= 0, fd <= STDOUT_FILENO else { return fd }
        let duplicate = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        guard duplicate >= 0 else { return fd }
        _ = close(fd)
        return duplicate
    }

    private static func captureIdentityWithRetry(pid: Int32) -> ProcessIdentity? {
        var candidate: ProcessIdentity?
        for _ in 0..<50 {
            if let identity = ProcessIdentity.capture(pid: pid) {
                if let candidate,
                   identity.path == candidate.path,
                   identity.cdHash == candidate.cdHash {
                    return identity
                }
                candidate = identity
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return candidate
    }
}

enum ChildEnvironment {
    static let allowedKeys: Set<String> = [
        "PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ", "TERM",
        "DSH_HOME", "DSH_AGENTS_HOME", "DSH_PROFILE"
    ]

    static func sanitized(_ requested: [String: String]) -> [String: String] {
        var result: [String: String] = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        for (key, value) in requested where allowedKeys.contains(key) {
            result[key] = value
        }
        return result
    }
}
