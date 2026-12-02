import Foundation
import Testing
@testable import DSHManagerCore

private enum PortFakeError: Error { case unimplemented }

private actor FakeRegistryClient: RegistryClient {
    func availableChannels(packageName: String, forceRefresh: Bool) async throws -> [ChannelDescriptor] {
        [ChannelDescriptor(id: "latest", name: "latest", resolvedVersion: try Fixtures.version("1.2.3"), resolvedAt: Fixtures.now)]
    }

    func resolve(_ channel: SourceChannel, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        try Fixtures.candidate(channel: channel)
    }

    func refreshMetadata(for version: SemanticVersion, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        try Fixtures.candidate(channel: .exact(version))
    }

    func invalidateMetadataCache() async {}
}

private actor FakeNodeRuntimeManager: NodeRuntimeManaging {
    private var lastProtectedIDs: Set<NodeRuntimeID> = []

    func selectNode(for requirements: EngineRequirements, policy: NodeSelectionPolicy) async throws -> NodeRelease {
        NodeRelease(version: try Fixtures.version("22.1.0"),
                    downloadURL: try #require(URL(string: "https://nodejs.org/dist/v22.1.0/node-v22.1.0-darwin-arm64.tar.gz")),
                    sha256: "node-sha256",
                    isLTS: true,
                    ltsName: "Jod",
                    resolvedAt: Fixtures.now)
    }

    func ensureInstalled(_ release: NodeRelease) async throws -> NodeRuntimeIdentity { try Fixtures.node() }
    func installedRuntimes() async throws -> [NodeRuntimeIdentity] { [try Fixtures.node()] }

    func prune(protectedRuntimeIDs: Set<NodeRuntimeID>) async throws -> PruneReport {
        lastProtectedIDs = protectedRuntimeIDs
        return PruneReport()
    }

    func protectedIDs() -> Set<NodeRuntimeID> { lastProtectedIDs }
}

private actor FakeDSHInstaller: DSHInstalling {
    func prepare(candidate: RegistryCandidate, node: NodeRuntimeIdentity, progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease {
        progress(InstallProgress(phase: .resolving, message: "Preparing"))
        return try Fixtures.prepared(candidate: candidate)
    }

    func stage(prepared: PreparedRelease, node: NodeRuntimeIdentity, progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall {
        progress(InstallProgress(phase: .staged, message: "Staged"))
        let resolved = try Fixtures.resolved(prepared: prepared)
        return StagedInstall(resolvedRelease: resolved,
                             lockfile: prepared.lockfile,
                             scriptAudit: prepared.lifecycleScripts,
                             stagingDirectory: try Fixtures.path("/tmp/dsh-manager-tests/staging"),
                             cacheKey: resolved.installKey,
                             preparedAt: Fixtures.now)
    }

    func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration { try Fixtures.runtimeGeneration() }

    func smokeTest(_ generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport {
        SmokeReport(generationID: generation.id,
                    dataGenerationID: dataGeneration.id,
                    versionPassed: true,
                    helpPassed: true,
                    webPassed: true,
                    nativePassed: true,
                    testedAt: Fixtures.now,
                    diagnostics: [])
    }

    func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async {}
}

private actor FakeProcessSupervisor: ProcessSupervising {
    func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle { handle() }
    func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit {
        Fixtures.processExit(kind: .expectedStop, exitCode: 0, expected: true)
    }
    func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle { handle() }
    func adopt(instanceID: InstanceID) async throws -> ProcessHandle? { handle() }
    func detach(instanceID: InstanceID) async {}
    func handle(for instanceID: InstanceID) async -> ProcessHandle? { handle() }
    func metrics(for instanceID: InstanceID) async -> ProcessMetrics? { nil }

    private func handle() -> ProcessHandle {
        ProcessHandle(instanceID: "instance",
                      launchID: "launch",
                      activationID: "activation",
                      runtimeGenerationID: "runtime-generation",
                      dataGenerationID: "data-generation",
                      pid: 123,
                      processGroupID: 123,
                      processStartTime: 456,
                      executableIdentity: "test-cdhash",
                      startedAt: Fixtures.now)
    }
}

private actor FakeHealthProbe: HealthProbing {
    func probe(handle: ProcessHandle, readyURL: URL?, startupToken: String?) async -> HealthReport {
        HealthReport(readyURL: readyURL,
                     hasCurrentReadyLog: true,
                     httpStatus: 303,
                     cookiePresent: true,
                     apiCapability: .unavailable(reason: "optional API unavailable"),
                     latency: .milliseconds(5),
                     probedAt: Fixtures.now)
    }

    func observe(handle: ProcessHandle, readyURL: URL, startupToken: String, timeout: Duration) async throws -> HealthReport {
        await probe(handle: handle, readyURL: readyURL, startupToken: startupToken)
    }

    func cancelObservation(instanceID: InstanceID) async {}
}

private actor FakeInstanceStore: InstanceStoring {
    func snapshot() async throws -> [Instance] { [try Fixtures.instance()] }
    func instance(id: InstanceID) async throws -> Instance? { try Fixtures.instance() }
    func create(_ draft: InstanceDraft) async throws -> Instance { try Fixtures.instance() }
    func apply(_ patch: InstancePatch, to instanceID: InstanceID, expectedRevision: Int) async throws -> Instance { try Fixtures.instance() }
    func activate(_ activationID: ActivationID,
                  previousActivationID: ActivationID?,
                  instanceID: InstanceID,
                  expectedRevision: Int) async throws -> Instance { try Fixtures.instance() }
    func generations(instanceID: InstanceID) async throws -> [GenerationRecord] { [] }
    func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws {}
    func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport {
        DeletionReport(instanceID: instanceID,
                       policy: policy,
                       dataRetained: true,
                       backupID: nil,
                       tombstonePath: try Fixtures.path("/tmp/dsh-manager-tests/tombstones/\(instanceID.rawValue).json"),
                       deletedAt: Fixtures.now)
    }
}

private actor FakeBackupManager: BackupManaging {
    func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup { try Fixtures.backup() }
    func list(instanceID: InstanceID?) async throws -> [Backup] { [try Fixtures.backup()] }
    func verify(_ backupID: BackupID) async throws -> BackupManifest {
        BackupManifest(backupID: backupID,
                       manifestHash: "manifest",
                       fileCount: 2,
                       totalBytes: 100,
                       credentialsEncrypted: true,
                       permissionsValidated: true,
                       verifiedAt: Fixtures.now)
    }
    func restore(_ backupID: BackupID, options: RestoreOptions) async throws -> RestoreReport {
        RestoreReport(backupID: backupID,
                      instanceID: options.targetInstanceID,
                      dataGenerationID: "restored-data",
                      activationID: "restored-activation",
                      permissionsValidated: true,
                      versionReadable: true,
                      smokePassed: true,
                      restoredAt: Fixtures.now)
    }
    func delete(_ backupID: BackupID) async throws {}
    func prune(policy: BackupRetentionPolicy, protectedIDs: Set<BackupID>) async throws -> PruneReport { PruneReport() }
}

private actor FakeUpdateCoordinator: UpdateCoordinating {
    func check(instanceID: InstanceID, channel: SourceChannel, forceRefresh: Bool) async throws -> UpdateAvailability {
        UpdateAvailability(instanceID: instanceID,
                           currentActivationID: "activation",
                           candidate: try Fixtures.candidate(channel: channel),
                           updateAvailable: true,
                           checkedAt: Fixtures.now)
    }
    func prepare(instanceID: InstanceID, target: RegistryCandidate) async throws -> UpdateTransaction { try transaction(instanceID: instanceID, target: target) }
    func install(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        try transaction(instanceID: "instance", target: try Fixtures.candidate())
    }
    func cancel(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction {
        try transaction(instanceID: "instance", target: try Fixtures.candidate())
    }
    func rollback(_ transactionID: UpdateTransactionID, mode: RollbackMode) async throws -> UpdateTransaction {
        try transaction(instanceID: "instance", target: try Fixtures.candidate())
    }
    func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        try transaction(instanceID: "instance", target: try Fixtures.candidate())
    }
    func history(instanceID: InstanceID?) async throws -> [UpdateTransaction] { [try transaction(instanceID: instanceID ?? "instance", target: try Fixtures.candidate())] }
    func recoverInterruptedTransactions() async throws -> [RecoveryReport] { [] }

    private func transaction(instanceID: InstanceID, target: RegistryCandidate) throws -> UpdateTransaction {
        let prepared = try Fixtures.prepared(candidate: target)
        return UpdateTransaction(id: "transaction",
                                 instanceID: instanceID,
                                 fromActivationID: "activation",
                                 target: prepared,
                                 targetGenerationID: "runtime-generation",
                                 targetDataGenerationID: "data-generation",
                                 targetActivationID: "activation",
                                 phase: .ready(try Fixtures.resolved(prepared: prepared)),
                                 backupID: nil,
                                 journalPath: try Fixtures.path("/tmp/dsh-manager-tests/updates/transaction/journal.json"),
                                 progress: TransactionProgress(currentStep: "READY"),
                                 confirmation: nil,
                                 createdAt: Fixtures.now,
                                 updatedAt: Fixtures.now,
                                 completedAt: nil)
    }
}

private actor FakeLogStore: LogStoring {
    func append(_ event: LogEvent) async {}
    func search(_ query: LogSearchQuery) async throws -> [LogEvent] { [] }
    func export(instanceID: InstanceID?, range: DateInterval?) async throws -> URL {
        try #require(URL(string: "file:///tmp/dsh-manager-tests/logs/export.jsonl"))
    }
    func rotateIfNeeded() async throws {}
}

private actor FakeAtomicFileWriter: AtomicFileWriting {
    func writeAtomically<T: Encodable & Sendable>(_ value: T, to url: URL, permissions: FilePermissions) async throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url)
    }
    func replaceSymlink(_ target: RelativePath, at url: URL) async throws {}
}

private actor FakePlatformPorts: FileLocking, KeychainStoring, LaunchAtLoginManaging, TaskActivityProbe, DiagnosticExporting {
    private var keychain: [KeychainDescriptor: Data] = [:]

    func acquire(_ descriptor: LockDescriptor, mode: LockMode) async throws -> FileLease {
        FileLease(id: "lease", descriptor: descriptor, mode: mode, acquiredAt: Fixtures.now)
    }
    func release(_ lease: FileLease) async {}
    func read(_ descriptor: KeychainDescriptor) async throws -> Data? { keychain[descriptor] }
    func write(_ data: Data, for descriptor: KeychainDescriptor) async throws { keychain[descriptor] = data }
    func delete(_ descriptor: KeychainDescriptor) async throws { keychain[descriptor] = nil }
    func currentStatus() async -> LaunchAtLoginStatus { .disabled }
    func register() async throws -> LaunchAtLoginStatus { .enabled }
    func unregister() async throws {}
    func evidence(for instanceID: InstanceID) async -> TaskEvidence { .unsupported(observedAt: Fixtures.now) }
    func export(_ request: DiagnosticExportRequest) async throws -> DiagnosticExportReport {
        DiagnosticExportReport(url: try #require(URL(string: "file:///tmp/dsh-manager-tests/diagnostics.zip")),
                               createdAt: Fixtures.now,
                               redactionVersion: 1)
    }
}

@MainActor
private final class FakeWebURLOpener: WebURLOpening {
    private(set) var opened: [URL] = []
    func open(_ url: URL) async throws { opened.append(url) }
}

@MainActor
private final class FakeNotificationCenter: ManagerNotificationCenter {
    private(set) var notifications: [ManagerNotification] = []
    func requestAuthorization() async throws -> Bool { true }
    func notify(_ notification: ManagerNotification) async { notifications.append(notification) }
    func removeDeliveredNotifications(instanceID: InstanceID?) async {}
}

@Suite("Port contracts")
struct PortContractTests {
    @Test("Registry and Node ports expose immutable dynamic release values")
    func registryAndNodePorts() async throws {
        let registry = FakeRegistryClient()
        let candidate = try await registry.resolve(.npmDistTag(name: "latest"), packageName: "@deepseek-ai/dsh", forceRefresh: true)
        #expect(candidate.version.description == "1.2.3")
        let channels = try await registry.availableChannels(packageName: candidate.packageName, forceRefresh: false)
        #expect(channels.map(\.name) == ["latest"])

        let nodeManager = FakeNodeRuntimeManager()
        let release = try await nodeManager.selectNode(for: candidate.engines, policy: .latestLTSCompatible)
        let identity = try await nodeManager.ensureInstalled(release)
        #expect(identity.version == release.version)
        _ = try await nodeManager.prune(protectedRuntimeIDs: [identity.id])
        #expect(await nodeManager.protectedIDs() == [identity.id])
    }

    @Test("Installer, process, and health ports do not leak platform objects")
    func installerProcessAndHealthPorts() async throws {
        let installer = FakeDSHInstaller()
        let candidate = try Fixtures.candidate()
        let prepared = try await installer.prepare(candidate: candidate, node: Fixtures.node(), progress: { _ in })
        let staged = try await installer.stage(prepared: prepared, node: Fixtures.node(), progress: { _ in })
        #expect(staged.cacheKey == staged.resolvedRelease.installKey)
        let generation = try await installer.publish(staged)
        let smoke = try await installer.smokeTest(generation, dataGeneration: Fixtures.dataGeneration())
        #expect(smoke.passed)

        let supervisor = FakeProcessSupervisor()
        let adopted = try await supervisor.adopt(instanceID: "instance")
        let handle = try #require(adopted)
        #expect(handle.pid == 123)
        let metrics = await supervisor.metrics(for: "instance")
        #expect(metrics == nil)
        _ = try await supervisor.stop(instanceID: "instance", policy: .graceful(timeout: .seconds(10)))

        let probe = FakeHealthProbe()
        let report = await probe.probe(handle: handle, readyURL: URL(string: "http://127.0.0.1:3080/")!, startupToken: nil)
        #expect(report.coreReadyEvidenceSatisfied)
        #expect(report.apiCapability == .unavailable(reason: "optional API unavailable"))
    }

    @Test("Storage, backup, update, and log ports retain complete query contracts")
    func storageBackupUpdateAndLogPorts() async throws {
        let store = FakeInstanceStore()
        let storedInstance = try await store.instance(id: "instance")
        let instance = try #require(storedInstance)
        #expect(instance.id == "instance")
        let deletion = try await store.delete(instance.id, policy: .tombstoneRetainData)
        #expect(deletion.dataRetained)

        let backups = FakeBackupManager()
        let list = try await backups.list(instanceID: instance.id)
        #expect(list.count == 1)
        let manifest = try await backups.verify(list[0].id)
        #expect(manifest.permissionsValidated)

        let updates = FakeUpdateCoordinator()
        let transaction = try await updates.prepare(instanceID: instance.id, target: Fixtures.candidate())
        #expect(transaction.phase.serializedName == "READY")
        #expect(transaction.confirmation == nil)

        let logs = FakeLogStore()
        await logs.append(LogEvent(id: "log", timestamp: Fixtures.now, instanceID: instance.id, generationID: nil, transactionID: nil, source: .manager, level: .info, message: "test", metadata: [:], redactionVersion: 1))
        #expect(try await logs.search(LogSearchQuery(instanceID: instance.id)).isEmpty)
        #expect(try await logs.export(instanceID: instance.id, range: nil).isFileURL)
    }

    @Test("Platform ports preserve unsupported task evidence and optional secrets")
    func platformPorts() async throws {
        let platform = FakePlatformPorts()
        let descriptor = KeychainDescriptor(service: "test", account: "launch")
        let secret = Data("test-secret".utf8)
        try await platform.write(secret, for: descriptor)
        #expect(try await platform.read(descriptor) == secret)
        try await platform.delete(descriptor)
        #expect(try await platform.read(descriptor) == nil)
        let evidence = await platform.evidence(for: "instance")
        #expect(evidence.source == .unsupported)
        #expect(evidence.coverage == .none)
        let lease = try await platform.acquire(LockDescriptor(path: try Fixtures.path("/tmp/dsh-manager-tests/lock"), key: "root"), mode: .exclusive)
        #expect(lease.mode == .exclusive)
    }

    @Test("Main-actor system-browser and notification ports remain actor-isolated")
    @MainActor
    func webAndNotificationPorts() async throws {
        let web = FakeWebURLOpener()
        let instance = try Fixtures.instance()
        let url = try #require(URL(string: "http://127.0.0.1:3080/"))
        try await web.open(url)
        #expect(web.opened == [url])

        let notifications = FakeNotificationCenter()
        #expect(try await notifications.requestAuthorization())
        let notification = ManagerNotification(id: "notification", instanceID: instance.id, kind: .updateAvailable, title: "Update available", body: "A new exact version is ready.")
        await notifications.notify(notification)
        #expect(notifications.notifications == [notification])
    }
}
