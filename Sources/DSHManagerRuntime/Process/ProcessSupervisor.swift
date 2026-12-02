import CryptoKit
import DSHManagerCore
import DSHManagerStorage
import Darwin
import Foundation
import Security

enum ProcessSupervisorError: Error, LocalizedError, Sendable {
    case invalidHelperConfiguration
    case helperSpawnFailed
    case childExited(HelperStartupFailure?)
    case invalidReceipt
    case launchNotConfirmed
    case identityMismatch
    case bootIDUnavailable
    case keychainFailure
    case stopNotConfirmed
    case healthNotConfirmed

    var errorDescription: String? {
        switch self {
        case .invalidHelperConfiguration: "The bundled DSH helper is unavailable."
        case .helperSpawnFailed: "The DSH helper could not be started."
        case .childExited(let stage): "DSH stopped during startup (\(stage?.diagnosticCode ?? "process.early_exit"))."
        case .invalidReceipt, .identityMismatch:
            "The managed DSH process identity could not be verified. Its status needs attention."
        case .launchNotConfirmed: "DSH may still be starting. Its process receipt is unavailable."
        case .bootIDUnavailable: "The current macOS boot identity could not be read."
        case .keychainFailure: "The DSH helper credential could not be accessed in Keychain."
        case .stopNotConfirmed: "DSH did not confirm a complete stop. Check Logs before retrying."
        case .healthNotConfirmed: "DSH Web did not complete its browser authentication check. Check Logs."
        }
    }
}

/// Manages one authenticated helper. The helper holds the same writer lock
/// that Manager uses to protect data backups and restores.
actor ProcessSupervisor {
    private struct Attachment {
        let record: HelperLaunchRecord
        let token: Data
        var ready: ReadyURL?
        var conflictingReadiness = false
        var session: (any HelperControlSession)?
        var logTask: Task<Void, Never>?
        let requestID: UInt64
        var lastSavedLogSequence: UInt64
    }

    private let root: AbsolutePath
    private let helperExecutable: AbsolutePath
    private let keychain: any KeychainStoring
    private let logs: LogStore
    private let records: LaunchRecordStore
    private let launcher: any HelperLaunching
    private let inspector: any ProcessIdentityInspecting
    private let control: any HelperControlConnecting
    private let health: HealthProbe
    private let redactor = SecretRedactor()
    private var attachment: Attachment?
    private var requestSequence: UInt64 = 0

    init(root: AbsolutePath, helperExecutable: AbsolutePath, keychain: any KeychainStoring, logs: LogStore,
         launcher: any HelperLaunching = LiveHelperLauncher(), inspector: any ProcessIdentityInspecting = LiveProcessIdentityInspector(),
         control: any HelperControlConnecting = HelperControlClient(), health: HealthProbe = HealthProbe()) {
        self.root = root
        self.helperExecutable = helperExecutable
        self.keychain = keychain
        self.logs = logs
        self.records = LaunchRecordStore(root: root)
        self.launcher = launcher
        self.inspector = inspector
        self.control = control
        self.health = health
    }

    func bootID() throws -> String {
        guard let id = inspector.bootID() else { throw ProcessSupervisorError.bootIDUnavailable }
        return id
    }

    func reclaim(version: InstalledVersion?, environment: FixedEnvironment) async throws -> ServiceLaunch? {
        guard let intent = try records.current(), intent.bootID == (try bootID()), let pid = intent.helperPID else {
            return nil
        }
        guard let record = try records.receipt(intent) else {
            throw ProcessSupervisorError.launchNotConfirmed
        }
        if record.exit != nil {
            if attachment?.record.launchID == intent.launchID { await detach() }
            try? await keychain.delete(descriptor(intent.launchID))
            return nil
        }
        guard let version, record.versionID == version.id else { throw ProcessSupervisorError.identityMismatch }
        if let existing = attachment, existing.record.launchID == record.launchID,
           existing.record.versionID == version.id, existing.record.profile == environment.profile,
           isAlive(existing.record), existing.session != nil {
            return existing.record.launch
        }
        try validate(record, version: version, profile: environment.profile, pid: pid)
        guard let token = try await keychain.read(descriptor(intent.launchID)), token.count == 32 else {
            throw ProcessSupervisorError.keychainFailure
        }
        return try await attach(intent, record: record, version: version, profile: environment.profile, token: token)
    }

    /// Returns the verified launch state without treating an unconfirmed exit as a stop.
    func currentLaunch() throws -> ServiceLaunch? {
        guard let current = attachment else { return nil }
        if isAlive(current.record) { return current.record.launch }
        guard let intent = try records.current(), intent.launchID == current.record.launchID,
              let record = try records.receipt(intent), record.exit != nil else {
            throw ProcessSupervisorError.identityMismatch
        }
        return nil
    }

    func latestExit(for launchID: LaunchID) throws -> ProcessExit? {
        guard let intent = try records.current(), intent.launchID == launchID,
              intent.bootID == (try bootID()) else { return nil }
        return try records.receipt(intent)?.exit
    }

    func start(version: InstalledVersion, environment: FixedEnvironment) async throws -> ServiceLaunch {
        if let current = try await reclaim(version: version, environment: environment) { return current }
        try await assertWriterIsStopped(environment)
        try OfficialNpmInstaller.validateInstalled(version)

        let boot = try bootID()
        let launchID = LaunchID(UUID().uuidString)
        let intent = LaunchIntent(launchID: launchID, versionID: version.id, bootID: boot, helperPID: nil)
        let socket = try controlSocket(launchID)
        let receipt = try records.receiptURL(launchID)
        let token = try Self.randomToken()
        let credential = descriptor(launchID)
        try await keychain.write(token, for: credential)
        let previous = try records.current()
        do {
            try await records.write(intent)
        } catch {
            try? await keychain.delete(credential)
            throw error
        }
        records.retirePrevious(previous)
        if let previous { try? await keychain.delete(descriptor(previous.launchID)) }
        let arguments = ["--manager-root", root.rawValue,
                         "--socket", socket.rawValue, "--record", receipt.path,
                         "--bootstrap-fd", "__DSH_BOOTSTRAP_FD__", "--launch-id", launchID.rawValue,
                         "--version-id", version.id, "--node", version.nodeExecutable.rawValue,
                         "--dsh-cli", version.executable.rawValue, "--dsh-home", environment.dshHome.rawValue,
                         "--agents-home", environment.agentsHome.rawValue, "--profile", environment.profile, "--port", "0"]
        let spec = HelperLaunchSpec(executable: helperExecutable, arguments: arguments,
                                    environment: ProcessInfo.processInfo.environment, bootstrapToken: token,
                                    socketPath: socket, recordPath: AbsolutePath(validating: receipt.path)!)
        let records = self.records
        let pid: Int32
        do {
            pid = try await launcher.launch(spec) { pid in
                var spawned = intent
                spawned.helperPID = pid
                try await records.write(spawned)
            }
        } catch {
            // A failed bootstrap write cannot start a child.
            try await records.write(intent)
            try? await keychain.delete(credential)
            throw error
        }
        var spawned = intent
        spawned.helperPID = pid
        defer { LiveHelperLauncher.reapOnExit(pid) }
        do {
            let record = try await waitForReceipt(spawned, helperPID: pid)
            return try await attach(spawned, record: record, version: version,
                                    profile: environment.profile, token: token)
        } catch ProcessSupervisorError.childExited(let failure) {
            switch failure {
            case .arguments, .bootstrap, .child, .bootID, .writerLeaseContended, .writerLeaseUnavailable:
                try await records.write(intent)
                try? await keychain.delete(credential)
            default:
                if let record = try records.receipt(spawned), record.exit != nil {
                    try? await keychain.delete(credential)
                }
            }
            throw ProcessSupervisorError.childExited(failure)
        }
    }

    func stop(version: InstalledVersion?, environment: FixedEnvironment) async throws {
        guard let intent = try records.current(), intent.bootID == (try bootID()), let pid = intent.helperPID else {
            try await assertWriterIsStopped(environment)
            return
        }
        guard let record = try records.receipt(intent) else { throw ProcessSupervisorError.launchNotConfirmed }
        if record.exit == nil {
            let requestFailure: (any Error)?
            do {
                guard let version else { throw ProcessSupervisorError.identityMismatch }
                guard let token = try await keychain.read(descriptor(intent.launchID)), token.count == 32 else {
                    throw ProcessSupervisorError.keychainFailure
                }
                if let current = attachment, current.record.launchID == intent.launchID,
                   !Self.tokensMatch(current.token, token) {
                    throw ProcessSupervisorError.identityMismatch
                }
                // The verified helper can signal residual children after the leader has exited.
                try validate(record, version: version, profile: environment.profile, pid: pid, allowExitedLeader: true)
                let response = try await command(.init(operation: .stop, reason: .userRequested),
                                                 record: record, token: token)
                if let outcome = response.record?.stop?.outcomeCode,
                   outcome != "stopped" && response.record?.exit == nil {
                    throw ProcessSupervisorError.stopNotConfirmed
                }
                requestFailure = nil
            } catch {
                requestFailure = error
            }

            // A child or helper can disappear before the helper publishes its
            // final receipt. Require durable evidence from this exact launch.
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while try records.receipt(intent)?.exit == nil {
                guard ContinuousClock.now < deadline else {
                    throw requestFailure ?? ProcessSupervisorError.stopNotConfirmed
                }
                try await Task.sleep(for: .milliseconds(75))
            }
        }
        try await assertWriterIsStopped(environment)
        await detach()
        try? await keychain.delete(descriptor(intent.launchID))
    }

    func readyURL(for launch: ServiceLaunch, timeout: Duration) async throws -> ReadyURL {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        repeat {
            guard let current = attachment, current.record.launchID == launch.id,
                  !current.conflictingReadiness, isAlive(current.record) else {
                throw ProcessSupervisorError.healthNotConfirmed
            }
            if let ready = current.ready, await health.authenticate(ready),
               let checked = attachment, checked.ready == ready, !checked.conflictingReadiness, isAlive(checked.record) {
                return ready
            }
            if ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(200)) }
        } while ContinuousClock.now < deadline
        throw ProcessSupervisorError.healthNotConfirmed
    }

    func detach() async {
        guard let current = attachment else { return }
        attachment = nil
        current.logTask?.cancel()
        if let session = current.session { await session.close() }
    }

    private func assertWriterIsStopped(_ environment: FixedEnvironment) async throws {
        let lease = try await SharedRootLockRegistry(managerRoot: root).acquire(
            roots: [environment.dshHome, environment.agentsHome], profileName: environment.profile
        )
        await lease.release()
    }

    private func waitForReceipt(_ intent: LaunchIntent, helperPID: Int32) async throws -> HelperLaunchRecord {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        repeat {
            if let record = try records.receipt(intent) {
                if record.exit != nil { throw ProcessSupervisorError.childExited(nil) }
                if FileManager.default.fileExists(atPath: record.controlSocketPath.rawValue) { return record }
            }
            var status: Int32 = 0
            if waitpid(helperPID, &status, WNOHANG) == helperPID {
                let failure = status & 0x7f == 0 ? HelperStartupFailure(rawValue: (status >> 8) & 0xff) : nil
                throw ProcessSupervisorError.childExited(failure)
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        throw ProcessSupervisorError.launchNotConfirmed
    }

    private func attach(_ intent: LaunchIntent, record: HelperLaunchRecord, version: InstalledVersion,
                        profile: String, token: Data) async throws -> ServiceLaunch {
        guard let pid = intent.helperPID else { throw ProcessSupervisorError.invalidReceipt }
        try validate(record, version: version, profile: profile, pid: pid)
        let response = try await command(.init(operation: .adopt, expectedLaunchID: intent.launchID.rawValue),
                                         record: record, token: token)
        guard let adopted = response.record, adopted.launchID == intent.launchID else {
            throw ProcessSupervisorError.invalidReceipt
        }
        try validate(adopted, version: version, profile: profile, pid: pid)
        let savedLogs = await logs.recent(limit: 1000)
        let sequence = savedLogs.reversed().first { $0.metadata["launch_id"] == adopted.launchID.rawValue }
            .flatMap { $0.metadata["sequence"].flatMap(UInt64.init) } ?? 0
        requestSequence = max(requestSequence + 1, DispatchTime.now().uptimeNanoseconds)
        let requestID = requestSequence
        let session = try await control.connect(socketPath: adopted.controlSocketPath, launchID: adopted.launchID,
                                                token: token, requestID: requestID)
        await detach()
        attachment = Attachment(record: adopted, token: token,
                                session: session, requestID: requestID, lastSavedLogSequence: sequence)
        let launchID = adopted.launchID
        attachment?.logTask = Task { [weak self] in
            do {
                try await session.logs(after: 0, requestID: requestID) { [weak self] entry in
                    await self?.receive(entry, launchID: launchID)
                }
            } catch {}
            await self?.logStreamClosed(launchID, requestID: requestID)
        }
        return adopted.launch
    }

    private func receive(_ entry: HelperLogEntry, launchID: LaunchID) async {
        guard var current = attachment, current.record.launchID == launchID else { return }
        let line = entry.text.trimmingCharacters(in: .newlines)
        var safeLine = redactor.redact(line)
        var level: LogLevel = .info
        if entry.source == .stdout, line.trimmingCharacters(in: .whitespaces).hasPrefix("dsh web: http") {
            if let ready = try? ReadyURLParser.parse(line, launchID: launchID, expectedHost: "127.0.0.1",
                                                       expectedPort: current.record.requestedPort),
               !current.conflictingReadiness, current.ready == nil || current.ready == ready {
                redactor.registerSecret(ready.startupToken)
                current.ready = ready
                safeLine = ready.redactedLogLine()
            } else {
                current.ready = nil
                current.conflictingReadiness = true
                safeLine = "DSH reported an unexpected Web listener."
                level = .warning
            }
        }
        guard entry.sequence > current.lastSavedLogSequence else {
            attachment = current
            return
        }
        current.lastSavedLogSequence = entry.sequence
        attachment = current
        await publishOutput(entry, launchID: launchID, message: safeLine, level: level)
    }

    func publishOutput(_ entry: HelperLogEntry, launchID: LaunchID, message: String, level: LogLevel) async {
        await logs.append(LogEvent(id: LogEventID(UUID().uuidString), timestamp: entry.timestamp,
                                  instanceID: nil, generationID: nil, transactionID: nil,
                                  source: entry.source, level: level, message: message,
                                  metadata: ["launch_id": launchID.rawValue, "sequence": String(entry.sequence)],
                                  redactionVersion: SecretRedactor.currentVersion))
    }

    private func logStreamClosed(_ launchID: LaunchID, requestID: UInt64) {
        guard attachment?.record.launchID == launchID, attachment?.requestID == requestID else { return }
        attachment?.session = nil
    }

    private func command(_ command: HelperControlCommand, record: HelperLaunchRecord,
                         token: Data) async throws -> HelperControlResponse {
        requestSequence = max(requestSequence + 1, DispatchTime.now().uptimeNanoseconds)
        let requestID = requestSequence
        let session = try await control.connect(socketPath: record.controlSocketPath,
                                                launchID: record.launchID, token: token, requestID: requestID)
        do {
            let response = try await session.command(command, requestID: requestID)
            await session.close()
            return response
        } catch {
            await session.close()
            throw error
        }
    }

    private func validate(_ record: HelperLaunchRecord, version: InstalledVersion, profile: String, pid: Int32,
                          allowExitedLeader: Bool = false) throws {
        guard record.protocolVersion == 2, record.schemaVersion == 1,
              record.versionID == version.id, record.profile == profile, record.requestedPort == 0,
              HelperProcessIdentity.canonicalPath(record.executablePath.rawValue)
                == HelperProcessIdentity.canonicalPath(version.nodeExecutable.rawValue), record.exit == nil,
              record.child.pid > 1, record.child.pid == record.child.pgid, record.child.pid == record.child.sid,
              let helper = record.supervisor, helper.pid == pid,
              HelperProcessIdentity.canonicalPath(helper.path) == HelperProcessIdentity.canonicalPath(helperExecutable.rawValue),
              HelperProcessIdentity.canonicalPath(record.child.path) == HelperProcessIdentity.canonicalPath(version.nodeExecutable.rawValue),
              record.controlSocketPath == (try controlSocket(record.launchID)),
              record.bootID == inspector.bootID(), inspector.identity(for: helper.pid)?.matches(helper) == true else {
            throw ProcessSupervisorError.identityMismatch
        }
        if let child = inspector.identity(for: record.child.pid) {
            guard child.matches(record.child) else { throw ProcessSupervisorError.identityMismatch }
        } else {
            guard allowExitedLeader, Darwin.kill(record.child.pid, 0) == -1, errno == ESRCH else {
                throw ProcessSupervisorError.identityMismatch
            }
        }
        try validateSocket(record.controlSocketPath)
    }

    private func isAlive(_ record: HelperLaunchRecord) -> Bool {
        guard record.bootID == inspector.bootID(), let helper = record.supervisor,
              inspector.identity(for: helper.pid)?.matches(helper) == true,
              inspector.identity(for: record.child.pid)?.matches(record.child) == true else { return false }
        return true
    }

    private func validateSocket(_ path: AbsolutePath) throws {
        var info = stat()
        guard lstat(path.rawValue, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK,
              info.st_mode & 0o777 == 0o600, info.st_uid == geteuid() else {
            throw ProcessSupervisorError.identityMismatch
        }
    }

    private func controlSocket(_ id: LaunchID) throws -> AbsolutePath {
        guard UUID(uuidString: id.rawValue) != nil else { throw ProcessSupervisorError.invalidReceipt }
        let canonical = root.url.resolvingSymlinksInPath().standardizedFileURL.path
        let hash = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12)
        let directory = "/tmp/dshm-\(geteuid())-\(hash)"
        var info = stat()
        if lstat(directory, &info) != 0 {
            guard errno == ENOENT, mkdir(directory, 0o700) == 0 || errno == EEXIST,
                  lstat(directory, &info) == 0 else { throw ProcessSupervisorError.invalidHelperConfiguration }
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700, info.st_uid == geteuid(),
              let socket = AbsolutePath(validating: directory + "/" + id.rawValue + ".sock"),
              socket.rawValue.utf8.count < 104 else { throw ProcessSupervisorError.invalidHelperConfiguration }
        return socket
    }

    private func descriptor(_ launchID: LaunchID) -> KeychainDescriptor {
        let identifier = Bundle.main.bundleIdentifier ?? "com.dshmanager"
        return KeychainDescriptor(service: identifier + ".runtime.keychain", account: "helper.v2." + launchID.rawValue)
    }

    private static func randomToken() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw ProcessSupervisorError.keychainFailure }
        return Data(bytes)
    }

    private static func tokensMatch(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
