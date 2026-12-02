import Darwin
import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

enum LifecycleCommand {
    private static let scenarios = ["basic", "detach-adopt", "ignore-term", "crash", "signal", "child"]

    static func run(options: CLIOptions, writer: JSONLWriter) async throws -> Int32 {
        let scenario = options.value("scenario") ?? "basic"
        guard scenarios.contains(scenario) else {
            throw SmokeError("lifecycle.scenario_invalid", "The lifecycle scenario is not supported.", exitCode: 2)
        }
        if scenario == "ignore-term", !options.flag("force") {
            throw SmokeError("lifecycle.force_confirmation_required", "The ignore-term scenario requires explicit --force after the grace period.", exitCode: 2)
        }
        let root = try TemporaryRoot(explicitPath: options.value("root"), keepRoot: options.flag("keep-root"))
        defer { root.cleanup() }
        let supervisor = FixtureProcessSupervisor(root: root.path.appending("lifecycle")!, scenario: scenario)
        let fixture = try makeInstance(root: root)
        do {
            writer.emit(LifecycleEvent(state: "starting", scenario: scenario, pid: nil, pgid: nil,
                                       launchID: nil, exitCode: nil, signal: nil, detail: "spawn requested"),
                        event: "lifecycle-state")
            let handle = try await supervisor.start(instance: fixture.instance, activation: fixture.activation,
                                                    options: LaunchOptions(startupTimeout: .seconds(5)))
            writer.emit(ProcessEvidence(handle: handle), event: "process-launched", testId: "T23")
            if let metrics = await supervisor.metrics(for: fixture.instance.id) {
                writer.emit(metrics, event: "process-metrics", testId: "T38")
            }

            switch scenario {
            case "basic", "child":
                let stoppedAt = ContinuousClock.now
                let exit = try await supervisor.stop(instanceID: fixture.instance.id, policy: .graceful(timeout: .seconds(10)))
                writer.emit(LifecycleEvent(state: "stopped", scenario: scenario, pid: handle.pid, pgid: handle.processGroupID,
                                           launchID: handle.launchID.rawValue, exitCode: exit.exitCode, signal: exit.signal,
                                           detail: "graceful process-group stop verified"),
                            event: "lifecycle-state")
                _ = stoppedAt
            case "detach-adopt":
                await supervisor.detach(instanceID: fixture.instance.id)
                writer.emit(LifecycleEvent(state: "detached", scenario: scenario, pid: handle.pid, pgid: handle.processGroupID,
                                           launchID: handle.launchID.rawValue, exitCode: nil, signal: nil,
                                           detail: "manager disconnected without stopping child"), event: "lifecycle-state")
                let adoptedSupervisor = FixtureProcessSupervisor(root: root.path.appending("lifecycle")!, scenario: scenario)
                guard let adopted = try await adoptedSupervisor.adopt(instanceID: fixture.instance.id) else {
                    throw SmokeError("lifecycle.adopt_missing", "The detached process could not be adopted.")
                }
                guard adopted.pid == handle.pid, adopted.launchID == handle.launchID else {
                    throw SmokeError("lifecycle.adopt_mismatch", "Adoption returned a different process identity.")
                }
                writer.emit(ProcessEvidence(handle: adopted), event: "process-adopted", testId: "T37")
                let exit = try await adoptedSupervisor.stop(instanceID: fixture.instance.id, policy: .graceful(timeout: .seconds(10)))
                writer.emit(LifecycleEvent(state: "stopped", scenario: scenario, pid: adopted.pid, pgid: adopted.processGroupID,
                                           launchID: adopted.launchID.rawValue, exitCode: exit.exitCode, signal: exit.signal,
                                           detail: "adopted process stopped once"), event: "lifecycle-state")
            case "ignore-term":
                let started = ContinuousClock.now
                let exit = try await supervisor.stop(instanceID: fixture.instance.id, policy: .forceAfterGrace(timeout: .seconds(10)))
                let elapsed = started.duration(to: ContinuousClock.now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                guard seconds >= 9 else { throw SmokeError("lifecycle.grace_shortened", "The production grace period was shortened.") }
                writer.emit(LifecycleEvent(state: "force-stopped", scenario: scenario, pid: handle.pid, pgid: handle.processGroupID,
                                           launchID: handle.launchID.rawValue, exitCode: exit.exitCode, signal: exit.signal,
                                           detail: "10-second grace expired before explicit SIGKILL"), event: "lifecycle-state")
            case "crash", "signal":
                guard let exit = try await supervisor.waitForExit(instanceID: fixture.instance.id, timeout: .seconds(5)) else {
                    throw SmokeError("lifecycle.exit_timeout", "The fixture did not exit within the observation window.")
                }
                let expectedCrash = scenario == "crash" && exit.exitCode == 23
                let expectedSignal = scenario == "signal" && exit.signal == SIGTERM
                guard expectedCrash || expectedSignal else {
                    throw SmokeError("lifecycle.exit_mismatch", "The fixture exit evidence did not match the scenario.")
                }
                writer.emit(LifecycleEvent(state: "exited", scenario: scenario, pid: handle.pid, pgid: handle.processGroupID,
                                           launchID: handle.launchID.rawValue, exitCode: exit.exitCode, signal: exit.signal,
                                           detail: expectedCrash ? "uncaught nonzero exit" : "terminated by SIGTERM"),
                            event: "lifecycle-state")
            default:
                throw SmokeError("lifecycle.scenario_unhandled", "The lifecycle scenario was not handled.")
            }
            writer.emit(LifecycleSummary(status: "PASS", scenario: scenario, fixture: true,
                                         adoptVerified: scenario == "detach-adopt",
                                         forceUsed: scenario == "ignore-term"), event: "lifecycle-summary")
            try writer.throwIfFailed()
            return 0
        } catch {
            await supervisor.cleanup()
            throw error
        }
    }

    static func selftest(root: TemporaryRoot) async throws -> [String] {
        let supervisor = FixtureProcessSupervisor(root: root.path.appending("lifecycle-selftest")!, scenario: "basic")
        let fixture = try makeInstance(root: root)
        do {
            let handle = try await supervisor.start(instance: fixture.instance, activation: fixture.activation,
                                                    options: LaunchOptions(startupTimeout: .seconds(5)))
            guard handle.pid > 1, handle.processGroupID == handle.pid else {
                throw SmokeError("selftest.process_group", "The fixture child did not receive an independent process group.")
            }
            let exit = try await supervisor.stop(instanceID: fixture.instance.id, policy: .graceful(timeout: .seconds(10)))
            guard exit.isExpected else { throw SmokeError("selftest.process_stop", "The fixture stop was not recorded as expected.") }
            return ["posix_spawn child", "independent PID/PGID", "identity revalidation", "graceful process-group stop"]
        } catch {
            await supervisor.cleanup()
            throw error
        }
    }

    private static func makeInstance(root: TemporaryRoot) throws -> (instance: Instance, activation: ActivationRecord) {
        let instanceID = InstanceID(UUID().uuidString)
        let now = Date()
        let instance = Instance(id: instanceID, displayName: "Lifecycle fixture", profileName: "smoke",
                                dshHome: root.path.appending("fixture-dsh-home")!, agentsHome: root.path.appending("fixture-agents-home")!,
                                portPolicy: .automatic, launchArguments: [.trustedHost(loopbackLiteral: "127.0.0.1")],
                                autoStart: false, desiredChannel: .exact(SemanticVersion(major: 1, minor: 0, patch: 0)),
                                currentActivationID: nil, previousActivationID: nil, sharedRoots: [], revision: 1,
                                createdAt: now, updatedAt: now)
        let activation = ActivationRecord(id: ActivationID(UUID().uuidString), instanceID: instanceID,
                                         runtimeGenerationID: RuntimeGenerationID(UUID().uuidString),
                                         dataGenerationID: DataGenerationID(UUID().uuidString), manifestHash: "fixture",
                                         createdAt: now, activatedAt: now)
        return (instance, activation)
    }
}

private struct LifecycleEvent: Encodable {
    let state: String
    let scenario: String
    let pid: Int32?
    let pgid: Int32?
    let launchID: String?
    let exitCode: Int32?
    let signal: Int32?
    let detail: String
}

private struct LifecycleSummary: Encodable {
    let status: String
    let scenario: String
    let fixture: Bool
    let adoptVerified: Bool
    let forceUsed: Bool
}

private struct ProcessEvidence: Encodable {
    let instanceID: InstanceID
    let launchID: LaunchID
    let activationID: ActivationID
    let runtimeGenerationID: RuntimeGenerationID
    let dataGenerationID: DataGenerationID
    let pid: Int32
    let pgid: Int32
    let processStartTime: UInt64
    let executableIdentity: String
    let executableCDHash: String?
    let startedAt: Date

    init(handle: ProcessHandle) {
        instanceID = handle.instanceID
        launchID = handle.launchID
        activationID = handle.activationID
        runtimeGenerationID = handle.runtimeGenerationID
        dataGenerationID = handle.dataGenerationID
        pid = handle.pid
        pgid = handle.processGroupID
        processStartTime = handle.processStartTime
        if handle.executableIdentity.hasPrefix("cdhash-sha256-") {
            executableIdentity = "cdhash"
            executableCDHash = String(handle.executableIdentity.dropFirst("cdhash-sha256-".count))
        } else {
            executableIdentity = "fixture-path"
            executableCDHash = nil
        }
        startedAt = handle.startedAt
    }
}

private struct FixtureLaunchRecord: Codable, Sendable {
    var instanceID: InstanceID
    var launchID: LaunchID
    var activationID: ActivationID
    var runtimeGenerationID: RuntimeGenerationID
    var dataGenerationID: DataGenerationID
    var bootID: String
    var pid: Int32
    var pgid: Int32
    var processStartTime: UInt64
    var executableIdentity: String
    var executablePath: String
    var startedAt: Date
    var exit: ProcessExit?
}

private struct FixtureActiveState: Sendable {
    var record: FixtureLaunchRecord
    var active: Bool
    var stopRequested: Bool
}

private final class FixtureProcessSupervisor: ProcessSupervising, @unchecked Sendable {
    private let root: AbsolutePath
    private let scenario: String
    private let lock = NSLock()
    private let inspector = LiveProcessIdentityInspector()
    private let metricsSampler = ProcessMetricsSampler()
    private let writer = AtomicFileWriter()
    private var states: [InstanceID: FixtureActiveState] = [:]

    init(root: AbsolutePath, scenario: String) {
        self.root = root
        self.scenario = scenario
    }

    func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        let existing = withLock { states[instance.id] }
        if let state = existing, state.active, state.record.exit == nil {
            if await identityMatches(state.record) { return state.record.handle }
            throw SmokeError("lifecycle.identity_mismatch", "The existing fixture process identity no longer matches.")
        }

        let pid: pid_t
        if scenario == "basic" {
            pid = try spawn(executable: "/bin/sleep", arguments: ["3600"], home: root)
        } else {
            let script: String
            switch scenario {
            case "ignore-term": script = "trap '' TERM; while :; do /bin/sleep 1; done"
            case "crash": script = "exit 23"
            case "signal": script = "kill -TERM $$"
            case "child":
                script = "trap 'kill -TERM $child 2>/dev/null; exit 0' TERM INT; /bin/sleep 3600 & child=$!; wait $child"
            default:
                script = "trap 'exit 0' TERM INT; while :; do /bin/sleep 1; done"
            }
            pid = try spawn(executable: "/bin/bash", arguments: ["-c", script], home: root)
        }
        var identity: HelperProcessIdentity?
        for _ in 0..<50 {
            if let found = inspector.identity(for: pid) { identity = found; break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard let identity, identity.pgid == pid, identity.pid == pid else {
            _ = kill(-pid, SIGKILL)
            throw SmokeError("lifecycle.identity_unavailable", "The fixture process identity could not be verified after spawn.")
        }
        guard let bootID = inspector.bootID() else {
            _ = kill(-pid, SIGKILL)
            throw SmokeError("lifecycle.boot_id_unavailable", "The current boot identity is unavailable.")
        }
        let handle = ProcessHandle(instanceID: instance.id, launchID: LaunchID(UUID().uuidString),
                                   activationID: activation.id, runtimeGenerationID: activation.runtimeGenerationID,
                                   dataGenerationID: activation.dataGenerationID, pid: pid, processGroupID: identity.pgid,
                                   processStartTime: identity.startTime,
                                   executableIdentity: identity.cdHash.map { "cdhash-sha256-\($0)" } ?? "path:\(identity.path)",
                                   startedAt: Date())
        let record = FixtureLaunchRecord(instanceID: instance.id, launchID: handle.launchID, activationID: activation.id,
                                         runtimeGenerationID: activation.runtimeGenerationID, dataGenerationID: activation.dataGenerationID,
                                         bootID: bootID, pid: pid, pgid: identity.pgid, processStartTime: identity.startTime,
                                         executableIdentity: handle.executableIdentity, executablePath: identity.path,
                                         startedAt: handle.startedAt, exit: nil)
        withLock {
            states[instance.id] = FixtureActiveState(record: record, active: true, stopRequested: false)
        }
        try await persist(record)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 {
                if errno != EINTR { return }
            }
            self?.didExit(instanceID: instance.id, launchID: handle.launchID, status: status)
        }
        return handle
    }

    func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit {
        let existing = withLock { states[instanceID] }
        guard var state = existing, state.active else {
            throw SmokeError("lifecycle.not_running", "The fixture instance is not active.")
        }
        state.stopRequested = true
        withLock { states[instanceID] = state }
        let record = state.record
        guard await identityMatches(record) else {
            let live = inspector.identity(for: record.pid)
            throw SmokeError("lifecycle.identity_mismatch",
                             "The fixture process identity changed before signaling (pid=\(record.pid), pgid=\(record.pgid), start=\(record.processStartTime), path=\(record.executablePath), live=\(String(describing: live))).")
        }
        guard kill(-record.pgid, SIGTERM) == 0 || errno == ESRCH else {
            throw SmokeError("lifecycle.signal_failed", "SIGTERM could not be sent to the verified process group.")
        }
        let timeout: Duration
        switch policy {
        case .graceful(let value), .forceAfterGrace(let value): timeout = value
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if !processGroupExists(record.pgid) {
                return await currentExit(instanceID: instanceID) ?? expectedStopExit()
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        if case .forceAfterGrace = policy {
            guard await identityMatches(record) else {
                throw SmokeError("lifecycle.identity_mismatch", "The fixture process identity changed before explicit force.")
            }
            _ = kill(-record.pgid, SIGKILL)
            let forceDeadline = ContinuousClock.now.advanced(by: .seconds(2))
            while ContinuousClock.now < forceDeadline {
                if !processGroupExists(record.pgid) {
                    return await currentExit(instanceID: instanceID) ?? expectedStopExit(signal: SIGKILL)
                }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            throw SmokeError("lifecycle.force_failed", "The fixture process group did not exit after explicit SIGKILL.")
        }
        let observedExit = await currentExit(instanceID: instanceID)
        let live = inspector.identity(for: record.pid)
        throw SmokeError("lifecycle.stop_timeout",
                         "The 10-second grace expired; no SIGKILL was sent automatically (exit=\(String(describing: observedExit)), groupExists=\(processGroupExists(record.pgid)), live=\(String(describing: live))).")
    }

    func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        _ = try await stop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)))
        return try await start(instance: instance, activation: activation, options: options)
    }

    func adopt(instanceID: InstanceID) async throws -> ProcessHandle? {
        let url = root.url.appendingPathComponent("process").appendingPathComponent(instanceID.rawValue + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let record = try JSONDecoder().decode(FixtureLaunchRecord.self, from: Data(contentsOf: url))
        guard record.instanceID == instanceID, await identityMatches(record), record.bootID == inspector.bootID() else {
            throw SmokeError("lifecycle.adopt_identity_mismatch", "The persisted fixture launch record did not match the live process.")
        }
        withLock {
            states[instanceID] = FixtureActiveState(record: record, active: true, stopRequested: false)
        }
        return record.handle
    }

    func detach(instanceID: InstanceID) async {
        let record = withLock { () -> FixtureLaunchRecord? in
            guard var state = states[instanceID] else { return nil }
            state.active = false
            states[instanceID] = state
            return state.record
        }
        if let record { try? await persist(record) }
    }

    func handle(for instanceID: InstanceID) async -> ProcessHandle? {
        let record = withLock { () -> FixtureLaunchRecord? in
            guard let state = states[instanceID], state.active, state.record.exit == nil else { return nil }
            return state.record
        }
        guard let record else { return nil }
        return await identityMatches(record) ? record.handle : nil
    }

    func metrics(for instanceID: InstanceID) async -> ProcessMetrics? {
        guard let handle = await handle(for: instanceID) else { return nil }
        return await metricsSampler.sample(handle: handle)
    }

    func waitForExit(instanceID: InstanceID, timeout: Duration) async throws -> ProcessExit? {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if let exit = await currentExit(instanceID: instanceID) { return exit }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        return nil
    }

    func cleanup() async {
        let active = withLock { states.values.filter { $0.active && $0.record.exit == nil }.map(\.record) }
        for record in active {
            if await identityMatches(record) { _ = kill(-record.pgid, SIGKILL) }
        }
    }

    private func currentExit(instanceID: InstanceID) async -> ProcessExit? {
        withLock { states[instanceID]?.record.exit }
    }

    private func didExit(instanceID: InstanceID, launchID: LaunchID, status: Int32) {
        let record = withLock { () -> FixtureLaunchRecord? in
            guard var state = states[instanceID], state.record.launchID == launchID, state.record.exit == nil else { return nil }
            let signaled = (status & 0x7f) != 0
            let signal = signaled ? Int32(status & 0x7f) : nil
            let code = signaled ? 0 : Int32((status >> 8) & 0xff)
            let kind: ProcessExitKind = signaled ? .signal : (state.stopRequested ? .expectedStop : .normal)
            let exit = ProcessExit(kind: kind, exitCode: code, signal: signal,
                                   reason: state.stopRequested ? .userRequested : nil,
                                   diagnosticPath: nil, exitedAt: Date(), isExpected: state.stopRequested)
            state.record.exit = exit
            state.active = false
            states[instanceID] = state
            return state.record
        }
        if let record { Task { try? await self.persist(record) } }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func identityMatches(_ record: FixtureLaunchRecord) async -> Bool {
        guard record.pid > 1, record.pgid == record.pid,
              let live = inspector.identity(for: record.pid) else { return false }
        let expectedHash = record.executableIdentity.hasPrefix("cdhash-sha256-")
            ? String(record.executableIdentity.dropFirst("cdhash-sha256-".count)) : nil
        let executableMatches = expectedHash.map { live.cdHash == $0 } ?? (canonicalPath(live.path) == canonicalPath(record.executablePath))
        return live.pid == record.pid && live.pgid == record.pgid && live.startTime == record.processStartTime
            && executableMatches
    }

    private func canonicalPath(_ path: String) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let resolved = buffer.withUnsafeMutableBytes { realpath(path, $0.baseAddress) }
        guard let resolved else {
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        }
        return String(cString: resolved)
    }

    private func processGroupExists(_ pgid: Int32) -> Bool {
        guard pgid > 1 else { return false }
        if kill(-pgid, 0) == 0 { return true }
        return errno == EPERM
    }

    private func expectedStopExit(signal: Int32? = nil) -> ProcessExit {
        ProcessExit(kind: signal == nil ? .expectedStop : .signal, exitCode: 0, signal: signal,
                    reason: .userRequested, diagnosticPath: nil, exitedAt: Date(), isExpected: true)
    }

    private func persist(_ record: FixtureLaunchRecord) async throws {
        let directory = root.appending("process") ?? root
        try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.url.path)
        try await writer.writeAtomically(record, to: directory.url.appendingPathComponent(record.instanceID.rawValue + ".json"),
                                         permissions: .privateFile)
    }

    private func spawn(executable: String, arguments: [String], home: AbsolutePath) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        defer {
            if actions != nil { posix_spawn_file_actions_destroy(&actions) }
            if attributes != nil { posix_spawnattr_destroy(&attributes) }
        }
        var defaultSignals = sigset_t()
        guard sigemptyset(&defaultSignals) == 0,
              posix_spawn_file_actions_init(&actions) == 0, posix_spawnattr_init(&attributes) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawnattr_setflags(&attributes,
                                       Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaultSignals) == 0,
              posix_spawnattr_setsigmask(&attributes, &defaultSignals) == 0 else {
            throw SmokeError("lifecycle.spawn_setup_failed", "The isolated fixture process could not be configured.")
        }
        let argvValues = [executable] + arguments
        let envValues = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=" + home.rawValue, "TMPDIR=" + home.rawValue, "LANG=C"]
        let argv = argvValues.map { strdup($0) } + [nil]
        let envp = envValues.map { strdup($0) } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        guard result == 0, pid > 1 else {
            throw SmokeError("lifecycle.spawn_failed", "The fixture child process could not be spawned.")
        }
        return pid
    }
}

private extension FixtureLaunchRecord {
    var handle: ProcessHandle {
        ProcessHandle(instanceID: instanceID, launchID: launchID, activationID: activationID,
                      runtimeGenerationID: runtimeGenerationID, dataGenerationID: dataGenerationID,
                      pid: pid, processGroupID: pgid, processStartTime: processStartTime,
                      executableIdentity: executableIdentity, startedAt: startedAt)
    }
}
