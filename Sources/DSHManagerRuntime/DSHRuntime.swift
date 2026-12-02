import DSHManagerCore
import DSHManagerStorage
import Foundation

public enum DSHServiceStatus: Equatable, Sendable {
    case stopped
    case starting
    case running
    case needsAttention(String)
}

public struct DSHRuntimeSnapshot: Sendable {
    public let migration: LegacyMigrationStatus
    public let settings: EnvironmentSettings
    public let current: InstalledVersion?
    public let history: [InstalledVersion]
    public let backups: [EnvironmentBackup]
    public let channels: [ChannelDescriptor]
    public let preparedVersion: InstalledVersion?
    public let service: DSHServiceStatus
    public let recoveryPending: Bool
    public let processID: Int32?
    public let launchID: LaunchID?

    public var latestVersion: SemanticVersion? {
        channels.first { $0.name == settings.channel }?.resolvedVersion
    }

    public var preparedVersionID: String? { preparedVersion?.id }
}

public enum DSHRuntimeError: LocalizedError, Sendable {
    case busy
    case migrationRequired
    case noInstalledVersion
    case updateNotPrepared
    case recoveryRequired
    case stopRequired
    case browserUnavailable
    case switchFailed(recovered: Bool)

    public var errorDescription: String? {
        switch self {
        case .busy: "Another DSH operation is in progress."
        case .migrationRequired: "Choose which previous DSH data to use before continuing."
        case .noInstalledVersion: "Install DSH before starting it."
        case .updateNotPrepared: "The reviewed update is no longer ready. Check for updates again."
        case .recoveryRequired: "DSH needs to finish recovering. Reopen Manager or check Logs."
        case .stopRequired: "Save your work and stop DSH before installing the Manager update."
        case .browserUnavailable: "The default browser could not open the verified DSH Web session."
        case .switchFailed(true): "The requested operation failed. The previous DSH state was recovered. See Logs for details."
        case .switchFailed(false): "The requested operation failed and DSH needs recovery. See Logs and the available backups."
        }
    }
}

public actor DSHRuntime {
    private let root: AbsolutePath
    private let environments: EnvironmentStore
    private let versions: VersionStore
    private let backups: EnvironmentBackupStore
    private let logs: LogStore
    private let registry: RegistryClient
    private let installer: OfficialNpmInstaller
    private let process: ProcessSupervisor

    private var managerLease: ManagerLease?
    private var environment: FixedEnvironment?
    private var channels: [ChannelDescriptor] = []
    private var prepared: InstalledVersion?
    private var exactPreparations: Set<String> = []
    private var installing = false
    private var working = false
    private var managerUpdatePending = false
    private var service: DSHServiceStatus = .stopped
    private var launch: ServiceLaunch?
    private var lastHealthCheck: Date?
    private var recoveryAttempted = false

    public init(root: AbsolutePath, helperExecutable: AbsolutePath, keychain: any KeychainStoring,
                managerLease: ManagerLease? = nil) {
        let versions = VersionStore(root: root)
        let logs = LogStore(root: root)
        let node = NodeRuntimeManager(runtimesDirectory: root.appending("node")!,
                                      downloadsDirectory: root.appending("downloads")!,
                                      indexClient: NodeReleaseIndexClient())
        self.root = root
        self.environments = EnvironmentStore(root: root)
        self.versions = versions
        self.backups = EnvironmentBackupStore(root: root, keychain: keychain)
        self.logs = logs
        self.registry = RegistryClient()
        self.installer = OfficialNpmInstaller(root: root, versions: versions, node: node, logs: logs)
        self.process = ProcessSupervisor(root: root, helperExecutable: helperExecutable, keychain: keychain, logs: logs)
        self.managerLease = managerLease
    }

    public func bootstrap() async throws -> DSHRuntimeSnapshot {
        try await withOperation(recovering: true) {
            switch try await environments.migrationStatus() {
            case .choose: return
            case .ready, .fresh, .automatic:
                let fixed = try await environments.initialize()
                environment = fixed
                try await loadExistingEnvironment(fixed)
            }
        }
        return try await snapshot()
    }

    public func migrate(selection: String?) async throws {
        try await withOperation(recovering: true) {
            let fixed = try await environments.initialize(selection: selection)
            environment = fixed
            try await loadExistingEnvironment(fixed)
        }
    }

    public func snapshot() async throws -> DSHRuntimeSnapshot {
        if !working, !managerUpdatePending, let environment, launch != nil {
            working = true
            await refreshService(environment)
            working = false
        }
        let settings = try await environments.settings()
        return DSHRuntimeSnapshot(migration: try await environments.migrationStatus(), settings: settings,
                                  current: try await versions.current(), history: try await versions.history(),
                                  backups: try await backups.list(), channels: channels, preparedVersion: prepared,
                                  service: service, recoveryPending: try await versions.pendingSwitch() != nil,
                                  processID: launch?.pid, launchID: launch?.id)
    }

    @discardableResult
    public func checkForUpdates() async throws -> [ChannelDescriptor] {
        let result = try await registry.availableChannels(packageName: RegistryConfiguration.dshPackageName,
                                                          forceRefresh: true)
        channels = result
        let settings = try await environments.settings()
        if prepared?.exactVersion != result.first(where: { $0.name == settings.channel })?.resolvedVersion {
            prepared = nil
        }
        return result
    }

    @discardableResult
    public func prepareUpdate() async throws -> String? {
        guard !installing, !managerUpdatePending else { throw DSHRuntimeError.busy }
        guard let current = try await versions.current() else { return nil }
        if channels.isEmpty { _ = try await checkForUpdates() }
        let channel = try await environments.settings().channel
        let candidate = try await resolve(.npmDistTag(name: channel))
        guard current.exactVersion != candidate.version else { return nil }
        let installed = try await prepare(candidate)
        guard try await environments.settings().channel == channel,
              try await versions.current()?.id != installed.id else { return nil }
        if let latest = channels.first(where: { $0.name == channel }), latest.resolvedVersion != installed.exactVersion {
            return nil
        }
        prepared = installed
        if !working {
            do { try await prune() }
            catch { await log(.warning, "Could not prune unused DSH program versions. " + error.localizedDescription) }
        }
        return installed.id
    }

    @discardableResult
    public func prepareExactVersion(_ version: SemanticVersion) async throws -> String {
        let installed = try await prepare(resolve(.exact(version)))
        exactPreparations.insert(installed.id)
        return installed.id
    }

    public func install(channel: String) async throws {
        try await withOperation {
            guard try await versions.current() == nil else { throw DSHRuntimeError.busy }
            let fixed = try readyEnvironment()
            let candidate = try await resolve(.npmDistTag(name: channel))
            let installed = try await prepare(candidate)
            var settings = try await environments.settings()
            settings.channel = channel
            try await environments.saveSettings(settings)
            try await switchProgram(to: installed, environment: fixed)
        }
    }

    public func applyPreparedUpdate(expectedID: String? = nil) async throws {
        try await withOperation {
            let settings = try await environments.settings()
            guard let prepared, expectedID == nil || expectedID == prepared.id,
                  channels.first(where: { $0.name == settings.channel })?.resolvedVersion == prepared.exactVersion else {
                throw DSHRuntimeError.updateNotPrepared
            }
            try await switchProgram(to: prepared, environment: readyEnvironment())
        }
    }

    public func switchVersion(id: String) async throws {
        try await withOperation {
            let version = try await versions.version(id: id)
            try await switchProgram(to: version, environment: readyEnvironment())
        }
    }

    public func start() async throws {
        try await withOperation {
            let fixed = try readyEnvironment()
            guard let version = try await versions.current() else { throw DSHRuntimeError.noInstalledVersion }
            recoveryAttempted = false
            try await startVerified(version, environment: fixed)
            try await rememberManualStop(nil)
        }
    }

    public func stop() async throws {
        try await withOperation {
            try await process.stop(version: versions.current(), environment: readyEnvironment())
            launch = nil
            service = .stopped
            try await rememberManualStop(process.bootID())
            await log(.notice, "DSH stopped after confirmation.")
        }
    }

    public func restart() async throws {
        try await withOperation {
            let fixed = try readyEnvironment()
            guard let version = try await versions.current() else { throw DSHRuntimeError.noInstalledVersion }
            try await process.stop(version: version, environment: fixed)
            launch = nil
            recoveryAttempted = false
            try await startVerified(version, environment: fixed)
            try await rememberManualStop(nil)
        }
    }

    public func openInBrowser(using opener: any WebURLOpening) async throws {
        guard !working, service == .running, let launch else { throw DSHRuntimeError.browserUnavailable }
        working = true
        defer { working = false }
        let ready = try await process.readyURL(for: launch, timeout: .zero)
        do {
            try await opener.open(ready.authenticationURL)
        } catch {
            throw DSHRuntimeError.browserUnavailable
        }
    }

    public func restoreBackup(id: BackupID) async throws {
        try await withOperation {
            let fixed = try readyEnvironment()
            _ = try await backups.verify(id)
            let current = try await versions.current()
            let wasRunning = try await process.reclaim(version: current, environment: fixed) != nil
            try await process.stop(version: current, environment: fixed)
            launch = nil
            service = .stopped
            do {
                let checkpoint = try await withWriterLease(fixed) {
                    let checkpoint = try await self.backups.create(environment: fixed, version: current, deferPruning: true)
                    if let current {
                        let pending = VersionSwitch(previousID: current.id, targetID: current.id,
                                                    backupID: checkpoint.id, restartOnRecovery: wasRunning)
                        try await self.versions.recordSwitch(pending)
                    }
                    try await self.backups.restore(id, into: fixed)
                    return checkpoint
                }
                if let current {
                    if wasRunning { try await startVerified(current, environment: fixed) }
                    try await versions.confirmSelection()
                }
                await backups.prune(after: checkpoint.id, environment: fixed)
                await log(.notice, "DSH data restored to the fixed environment.", source: .backup)
            } catch {
                try await recoverAfterFailure(error, previous: current, wasRunning: wasRunning, environment: fixed)
            }
        }
    }

    public func recoverInterruptedOperation() async throws {
        try await withOperation(recovering: true) {
            guard let pending = try await versions.pendingSwitch() else { return }
            try await recover(pending, environment: readyEnvironment(), mayStopRunning: true)
        }
    }

    public func setChannel(_ channel: String) async throws {
        try await withOperation {
            var settings = try await environments.settings()
            guard channel != settings.channel else { return }
            settings.channel = channel
            try await environments.saveSettings(settings)
            prepared = nil
        }
    }

    public func setAutoStart(_ enabled: Bool) async throws {
        try await withOperation {
            var settings = try await environments.settings()
            settings.autoStart = enabled
            try await environments.saveSettings(settings)
        }
    }

    public func setHistoryLimit(_ count: Int) async throws {
        try await withOperation {
            var settings = try await environments.settings()
            settings.historicalVersionLimit = count
            try await environments.saveSettings(settings)
            try await prune()
        }
    }

    public func recentLogs() async throws -> [LogEvent] {
        await logs.recent()
    }

    public func prepareForManagerUpdate() async throws {
        guard !installing else { throw DSHRuntimeError.busy }
        try await withOperation {
            if let fixed = environment {
                guard try await process.reclaim(version: versions.current(), environment: fixed) == nil else {
                    throw DSHRuntimeError.stopRequired
                }
                try await withWriterLease(fixed) {}
            } else if try await environments.migrationStatus() != .fresh {
                throw DSHRuntimeError.recoveryRequired
            }
            managerUpdatePending = true
        }
    }

    public func cancelManagerUpdatePreparation() {
        managerUpdatePending = false
    }

    /// Detaching leaves the authenticated helper and web process running.
    public func detach() async {
        await process.detach()
        if let lease = managerLease {
            managerLease = nil
            await lease.release()
        }
    }
}

private extension DSHRuntime {
    func withOperation<T: Sendable>(recovering: Bool = false,
                                    _ operation: () async throws -> T) async throws -> T {
        guard !working, !managerUpdatePending else { throw DSHRuntimeError.busy }
        working = true
        defer { working = false }
        do {
            if managerLease == nil { managerLease = try await ManagerLease.acquire(managerRoot: root) }
            if !recovering, try await versions.pendingSwitch() != nil { throw DSHRuntimeError.recoveryRequired }
            return try await operation()
        } catch {
            let hasLiveLaunch = (try? await process.currentLaunch()) != nil
            if recovering || (launch != nil && !hasLiveLaunch) {
                service = .needsAttention(error.localizedDescription)
            }
            await log(.error, error.localizedDescription)
            throw error
        }
    }

    func readyEnvironment() throws -> FixedEnvironment {
        guard let environment else { throw DSHRuntimeError.migrationRequired }
        return environment
    }

    func loadExistingEnvironment(_ fixed: FixedEnvironment) async throws {
        if try await versions.needsInitialSelection(),
           let legacy = try await environments.importableLegacyVersion() {
            do {
                try OfficialNpmInstaller.validateInstalled(legacy)
                _ = try await versions.reuseLegacy(legacy)
            } catch {
                await log(.warning, "The previous program is unavailable. The migrated data is ready for an official npm installation.")
            }
        }
        if let pending = try await versions.pendingSwitch() { try await resumeInterruptedSwitch(pending, environment: fixed) }
        let current = try await versions.current()
        if let active = try await process.reclaim(version: current, environment: fixed) {
            launch = active
            service = .starting
            _ = try await process.readyURL(for: active, timeout: .seconds(60))
            service = .running
            lastHealthCheck = Date()
        } else {
            try await withWriterLease(fixed) {}
            let settings = try await environments.settings()
            if let current, settings.autoStart, settings.manualStopBootID != (try await process.bootID()) {
                try await startVerified(current, environment: fixed)
            } else {
                launch = nil
                service = .stopped
            }
        }
    }

    func refreshService(_ fixed: FixedEnvironment) async {
        guard let launch else { return }
        do {
            if let pending = try await versions.pendingSwitch() {
                if try await process.currentLaunch() != nil {
                    _ = try await process.readyURL(for: launch, timeout: .zero)
                    try await confirmInterruptedSwitch(pending)
                } else if !recoveryAttempted, try await process.latestExit(for: launch.id) != nil {
                    recoveryAttempted = true
                    try await recover(pending, environment: fixed, mayStopRunning: false)
                }
                return
            }
            if try await process.currentLaunch() == nil {
                guard let exit = try await process.latestExit(for: launch.id) else {
                    throw ProcessSupervisorError.stopNotConfirmed
                }
                self.launch = nil
                if exit.isExpected {
                    service = .stopped
                    return
                }
                await log(.warning, "DSH exited unexpectedly.")
                guard !recoveryAttempted, let current = try await versions.current() else {
                    service = .needsAttention("DSH stopped unexpectedly. Open Logs or start it again.")
                    return
                }
                recoveryAttempted = true
                try await startVerified(current, environment: fixed)
                await log(.notice, "DSH recovered after its confirmed exit.")
                return
            }
            if service != .running || Date().timeIntervalSince(lastHealthCheck ?? .distantPast) >= 15 {
                lastHealthCheck = Date()
                _ = try await process.readyURL(for: launch, timeout: .zero)
                service = .running
            }
        } catch {
            if service != .needsAttention(error.localizedDescription) {
                service = .needsAttention(error.localizedDescription)
                await log(.warning, error.localizedDescription, source: .health)
            }
        }
    }

    func rememberManualStop(_ bootID: String?) async throws {
        var settings = try await environments.settings()
        settings.manualStopBootID = bootID
        try await environments.saveSettings(settings)
    }

    func startVerified(_ version: InstalledVersion, environment fixed: FixedEnvironment) async throws {
        service = .starting
        do {
            let launched = try await process.start(version: version, environment: fixed)
            launch = launched
            _ = try await process.readyURL(for: launched, timeout: .seconds(60))
            service = .running
            lastHealthCheck = Date()
        } catch {
            service = .needsAttention(error.localizedDescription)
            throw error
        }
    }

    func resolve(_ channel: SourceChannel) async throws -> RegistryCandidate {
        try await registry.resolve(channel, packageName: RegistryConfiguration.dshPackageName, forceRefresh: false)
    }

    func prepare(_ candidate: RegistryCandidate) async throws -> InstalledVersion {
        guard !installing, !managerUpdatePending else { throw DSHRuntimeError.busy }
        installing = true
        defer { installing = false }
        // An acceptance run may prepare an exact version before calling bootstrap.
        if managerLease == nil { managerLease = try await ManagerLease.acquire(managerRoot: root) }
        return try await installer.prepare(candidate)
    }

    func switchProgram(to target: InstalledVersion, environment fixed: FixedEnvironment) async throws {
        try OfficialNpmInstaller.validateInstalled(target)
        let previous = try await versions.current()
        if previous?.id == target.id { return }
        let wasRunning = try await process.reclaim(version: previous, environment: fixed) != nil
        try await process.stop(version: previous, environment: fixed)
        launch = nil
        service = .stopped
        do {
            try await withWriterLease(fixed) {
                let backup = try await self.backups.create(environment: fixed, version: previous)
                let pending = VersionSwitch(previousID: previous?.id, targetID: target.id,
                                            backupID: backup.id, restartOnRecovery: wasRunning)
                try await self.versions.recordSwitch(pending)
                try await self.versions.select(target.id)
            }
            try await startVerified(target, environment: fixed)
            try await versions.confirmSelection()
        } catch {
            try await recoverAfterFailure(error, previous: previous, wasRunning: wasRunning, environment: fixed)
        }
        if prepared?.id == target.id { prepared = nil }
        try? await rememberManualStop(nil)
        exactPreparations.remove(target.id)
        recoveryAttempted = false
        await log(.notice, "DSH \(target.exactVersion) is ready with the existing data.", source: .update)
        do { try await prune() }
        catch { await log(.warning, "Could not prune unused DSH program versions. " + error.localizedDescription) }
    }

    func recoverAfterFailure(_ error: Error, previous: InstalledVersion?, wasRunning: Bool,
                             environment fixed: FixedEnvironment) async throws -> Never {
        await log(.error, error.localizedDescription, source: .update)
        do {
            if let pending = try await versions.pendingSwitch() {
                try await recover(pending, environment: fixed, mayStopRunning: true)
            } else if let previous, wasRunning {
                try await startVerified(previous, environment: fixed)
            }
        } catch {
            service = .needsAttention(error.localizedDescription)
            await log(.critical, error.localizedDescription, source: .update)
            throw DSHRuntimeError.switchFailed(recovered: false)
        }
        throw DSHRuntimeError.switchFailed(recovered: true)
    }

    func resumeInterruptedSwitch(_ pending: VersionSwitch, environment fixed: FixedEnvironment) async throws {
        let selected = try await versions.current()
        guard let active = try await process.reclaim(version: selected, environment: fixed) else {
            try await recover(pending, environment: fixed, mayStopRunning: false)
            return
        }
        launch = active
        service = .starting
        // The app may have been closed for a long time. Revalidate the current
        // writer without interrupting tasks it could already be serving.
        _ = try await process.readyURL(for: active, timeout: .seconds(60))
        try await confirmInterruptedSwitch(pending)
    }

    func confirmInterruptedSwitch(_ pending: VersionSwitch) async throws {
        if try await versions.current()?.id == pending.targetID {
            try await versions.confirmSelection()
        } else {
            try await versions.recordSwitch(nil)
        }
        service = .running
        lastHealthCheck = Date()
    }

    func recover(_ pending: VersionSwitch, environment fixed: FixedEnvironment, mayStopRunning: Bool) async throws {
        let selected = try await versions.current()
        if !mayStopRunning, try await process.reclaim(version: selected, environment: fixed) != nil {
            throw DSHRuntimeError.recoveryRequired
        }
        try await process.stop(version: selected, environment: fixed)
        launch = nil
        service = .stopped
        try await withWriterLease(fixed) {
            if selected?.id == pending.targetID, let checkpoint = pending.backupID {
                try await self.backups.restore(checkpoint, into: fixed)
            }
            try await self.versions.select(pending.previousID)
        }
        if pending.restartOnRecovery, let previous = try await versions.current() {
            try await startVerified(previous, environment: fixed)
        }
        try await versions.recordSwitch(nil)
        await log(.notice, "Recovered the previous DSH program and data checkpoint.", source: .update)
    }

    func withWriterLease<T: Sendable>(_ fixed: FixedEnvironment,
                                      _ operation: @Sendable () async throws -> T) async throws -> T {
        try await SharedRootLockRegistry(managerRoot: root).withSharedRoots(
            roots: [fixed.dshHome, fixed.agentsHome], profileName: fixed.profile, operation: operation
        )
    }

    func prune() async throws {
        guard !installing, !(try await versions.installed()).isEmpty else { return }
        var keep = exactPreparations
        if let prepared { keep.insert(prepared.id) }
        try await versions.prune(retaining: environments.settings().historicalVersionLimit, protecting: keep)
    }

    func log(_ level: LogLevel, _ message: String, source: LogSource = .manager) async {
        await logs.append(LogEvent(id: LogEventID(UUID().uuidString), timestamp: Date(),
                                  instanceID: nil, generationID: nil, transactionID: nil,
                                  source: source, level: level, message: message, metadata: [:],
                                  redactionVersion: SecretRedactor.currentVersion))
    }
}
