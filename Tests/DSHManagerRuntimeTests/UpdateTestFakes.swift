import Foundation
import DSHManagerCore
import DSHManagerStorage
@testable import DSHManagerRuntime

actor WS06FakeInstanceStore: InstanceStoring {
    private var values: [InstanceID: Instance] = [:]
    private var generationRecords: [InstanceID: [GenerationRecord]] = [:]
    private let root: AbsolutePath
    private(set) var deleteCalls = 0

    init(root: AbsolutePath) {
        self.root = root
    }

    func seed(_ instance: Instance) {
        values[instance.id] = instance
    }

    func setGenerations(_ records: [GenerationRecord], for instanceID: InstanceID) {
        generationRecords[instanceID] = records
    }

    func snapshot() async throws -> [Instance] {
        Array(values.values).sorted { $0.displayName < $1.displayName }
    }

    func instance(id: InstanceID) async throws -> Instance? {
        values[id]
    }

    func create(_ draft: InstanceDraft) async throws -> Instance {
        let now = Date()
        let instance = Instance(id: InstanceID(UUID().uuidString),
                                displayName: draft.displayName,
                                profileName: draft.profileName,
                                dshHome: draft.dshHome,
                                agentsHome: draft.agentsHome,
                                portPolicy: draft.portPolicy,
                                launchArguments: draft.launchArguments,
                                autoStart: draft.autoStart,
                                desiredChannel: draft.desiredChannel,
                                currentActivationID: nil,
                                previousActivationID: nil,
                                sharedRoots: draft.sharedRoots,
                                revision: 1,
                                createdAt: now,
                                updatedAt: now)
        values[instance.id] = instance
        return instance
    }

    func apply(_ patch: InstancePatch, to instanceID: InstanceID, expectedRevision: Int) async throws -> Instance {
        guard let current = values[instanceID], current.revision == expectedRevision else {
            throw WS06FixturesError.revisionConflict
        }
        let updated = Instance(id: current.id,
                               displayName: patch.displayName ?? current.displayName,
                               profileName: patch.profileName ?? current.profileName,
                               dshHome: current.dshHome,
                               agentsHome: current.agentsHome,
                               portPolicy: patch.portPolicy ?? current.portPolicy,
                               launchArguments: patch.launchArguments ?? current.launchArguments,
                               autoStart: patch.autoStart ?? current.autoStart,
                               desiredChannel: patch.desiredChannel ?? current.desiredChannel,
                               currentActivationID: current.currentActivationID,
                               previousActivationID: current.previousActivationID,
                               sharedRoots: patch.sharedRoots ?? current.sharedRoots,
                               revision: current.revision + 1,
                               createdAt: current.createdAt,
                               updatedAt: Date())
        values[instanceID] = updated
        return updated
    }

    func activate(_ activationID: ActivationID,
                  previousActivationID: ActivationID?,
                  instanceID: InstanceID,
                  expectedRevision: Int) async throws -> Instance {
        guard let current = values[instanceID], current.revision == expectedRevision else {
            throw WS06FixturesError.revisionConflict
        }
        let updated = Instance(id: current.id,
                               displayName: current.displayName,
                               profileName: current.profileName,
                               dshHome: current.dshHome,
                               agentsHome: current.agentsHome,
                               portPolicy: current.portPolicy,
                               launchArguments: current.launchArguments,
                               autoStart: current.autoStart,
                               desiredChannel: current.desiredChannel,
                               currentActivationID: activationID,
                               previousActivationID: previousActivationID,
                               sharedRoots: current.sharedRoots,
                               revision: current.revision + 1,
                               createdAt: current.createdAt,
                               updatedAt: Date())
        values[instanceID] = updated
        return updated
    }

    func generations(instanceID: InstanceID) async throws -> [GenerationRecord] {
        generationRecords[instanceID] ?? []
    }

    func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws {}

    func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport {
        deleteCalls += 1
        values[instanceID] = nil
        return DeletionReport(instanceID: instanceID,
                              policy: policy,
                              dataRetained: true,
                              backupID: nil,
                              tombstonePath: root.appending("instances/\(instanceID.rawValue)/tombstones/\(UUID().uuidString).json") ?? root,
                              deletedAt: Date())
    }
}

enum WS06SwitchMode: Sendable {
    case normal
    case failWithoutChange
    case unknown
}

actor WS06FakeGenerationStore: GenerationStoring {
    private var runtimes: [RuntimeGenerationID: RuntimeGeneration] = [:]
    private var dataGenerations: [DataGenerationID: DataGeneration] = [:]
    private var activations: [ActivationID: ActivationRecord] = [:]
    private var fingerprints: [DataGenerationID: String] = [:]
    private var current: ActivationRecord?
    private var previous: ActivationRecord?
    private let root: AbsolutePath
    private let instances: WS06FakeInstanceStore
    private(set) var switchCalls = 0
    private(set) var cloneCalls = 0
    private(set) var deletedRuntimeIDs: [RuntimeGenerationID] = []
    private(set) var deletedDataIDs: [DataGenerationID] = []
    var switchMode: WS06SwitchMode = .normal
    var mutateSourceDuringClone = false

    init(root: AbsolutePath, instances: WS06FakeInstanceStore) {
        self.root = root
        self.instances = instances
    }

    func seed(runtime: RuntimeGeneration) {
        runtimes[runtime.id] = runtime
    }

    func seed(data: DataGeneration, fingerprint: String? = nil) {
        dataGenerations[data.id] = data
        fingerprints[data.id] = fingerprint ?? "fingerprint-\(data.id.rawValue)"
    }

    func seed(activation: ActivationRecord) {
        activations[activation.id] = activation
    }

    func setCurrent(_ activation: ActivationRecord?, previous: ActivationRecord? = nil) {
        current = activation
        self.previous = previous
    }

    func runtime(id: RuntimeGenerationID) async throws -> RuntimeGeneration {
        guard let runtime = runtimes[id] else { throw WS06FixturesError.missingGeneration }
        return runtime
    }

    func data(id: DataGenerationID) async throws -> DataGeneration {
        guard let data = dataGenerations[id] else { throw WS06FixturesError.missingGeneration }
        return data
    }

    func activation(id: ActivationID) async throws -> ActivationRecord {
        guard let activation = activations[id] else { throw WS06FixturesError.missingGeneration }
        return activation
    }

    func currentActivation(instanceID: InstanceID) async throws -> ActivationRecord? {
        current
    }

    func previousActivation(instanceID: InstanceID) async throws -> ActivationRecord? {
        previous
    }

    func activations(instanceID: InstanceID) async throws -> [ActivationRecord] {
        activations.values.filter { $0.instanceID == instanceID }.sorted { $0.createdAt < $1.createdAt }
    }

    func cloneData(from sourceID: DataGenerationID, id: DataGenerationID) async throws -> DataGeneration {
        cloneCalls += 1
        guard let source = dataGenerations[sourceID] else { throw WS06FixturesError.missingGeneration }
        if mutateSourceDuringClone { fingerprints[sourceID] = "mutated-\(sourceID.rawValue)" }
        let clone = WS06Fixtures.data(id: id, instanceID: source.instanceID, root: root, parentID: sourceID)
        dataGenerations[id] = clone
        fingerprints[id] = "fingerprint-\(id.rawValue)"
        return clone
    }

    func createTemporaryData(instanceID: InstanceID, id: DataGenerationID) async throws -> DataGeneration {
        let data = WS06Fixtures.data(id: id, instanceID: instanceID, root: root)
        dataGenerations[id] = data
        fingerprints[id] = "temporary-\(id.rawValue)"
        return data
    }

    func publishActivation(instanceID: InstanceID,
                           runtimeGenerationID: RuntimeGenerationID,
                           dataGenerationID: DataGenerationID,
                           id: ActivationID) async throws -> ActivationRecord {
        let activation = WS06Fixtures.activation(id: id,
                                                instanceID: instanceID,
                                                runtimeID: runtimeGenerationID,
                                                dataID: dataGenerationID)
        activations[id] = activation
        return activation
    }

    func activate(_ activation: ActivationRecord,
                  previousActivationID: ActivationID?,
                  instanceID: InstanceID,
                  expectedRevision: Int) async throws -> Instance {
        switchCalls += 1
        switch switchMode {
        case .unknown:
            current = nil
            throw WS06FixturesError.unknownSwitch
        case .failWithoutChange:
            throw WS06FixturesError.switchFailed
        case .normal:
            let updated = try await instances.activate(activation.id,
                                                       previousActivationID: previousActivationID,
                                                       instanceID: instanceID,
                                                       expectedRevision: expectedRevision)
            current = activation
            previous = previousActivationID.flatMap { activations[$0] }
            return updated
        }
    }

    func dataFingerprint(_ id: DataGenerationID) async throws -> String {
        guard let fingerprint = fingerprints[id] else { throw WS06FixturesError.missingGeneration }
        return fingerprint
    }

    func deleteRuntime(_ id: RuntimeGenerationID) async throws {
        deletedRuntimeIDs.append(id)
        runtimes[id] = nil
    }

    func deleteData(_ id: DataGenerationID) async throws {
        deletedDataIDs.append(id)
        dataGenerations[id] = nil
        fingerprints[id] = nil
    }

    func restoreData(id: DataGenerationID, instanceID: InstanceID) -> DataGeneration {
        let data = WS06Fixtures.data(id: id, instanceID: instanceID, root: root)
        dataGenerations[id] = data
        fingerprints[id] = "restored-\(id.rawValue)"
        return data
    }

    func containsData(_ id: DataGenerationID) -> Bool {
        dataGenerations[id] != nil
    }
}

enum WS06FixturesError: Error {
    case revisionConflict
    case missingGeneration
    case switchFailed
    case unknownSwitch
}

actor WS06FakeSupervisor: ProcessSupervising {
    private var handles: [InstanceID: ProcessHandle] = [:]
    private var nextPID: Int32 = 500
    private(set) var startCalls = 0
    private(set) var stopCalls = 0
    private(set) var stopPolicies: [StopPolicy] = []
    var startError: Error?
    var stopError: Error?
    var leaveHandleAfterStop = false

    func seed(_ handle: ProcessHandle) {
        handles[handle.instanceID] = handle
    }

    func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        startCalls += 1
        if let startError { throw startError }
        let runtime = WS06Fixtures.runtime(id: activation.runtimeGenerationID,
                                           instanceID: instance.id,
                                           root: AbsolutePath("/tmp/ws06")!,
                                           prepared: WS06Fixtures.prepared())
        let data = WS06Fixtures.data(id: activation.dataGenerationID,
                                     instanceID: instance.id,
                                     root: AbsolutePath("/tmp/ws06")!)
        let handle = WS06Fixtures.process(activation, runtime: runtime, data: data, pid: nextPID)
        nextPID += 1
        handles[instance.id] = handle
        return handle
    }

    func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit {
        stopCalls += 1
        stopPolicies.append(policy)
        if let stopError { throw stopError }
        if !leaveHandleAfterStop { handles[instanceID] = nil }
        return ProcessExit(kind: .expectedStop,
                           exitCode: 0,
                           reason: .update,
                           exitedAt: Date(),
                           isExpected: true)
    }

    func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        try await start(instance: instance, activation: activation, options: options)
    }

    func adopt(instanceID: InstanceID) async throws -> ProcessHandle? {
        handles[instanceID]
    }

    func detach(instanceID: InstanceID) async {
        handles[instanceID] = nil
    }

    func handle(for instanceID: InstanceID) async -> ProcessHandle? {
        handles[instanceID]
    }

    func metrics(for instanceID: InstanceID) async -> ProcessMetrics? {
        nil
    }
}

actor WS06FakeInstaller: DSHInstalling {
    private let prepared: PreparedRelease
    private let instanceID: InstanceID
    private let root: AbsolutePath
    private let onPublish: @Sendable (RuntimeGeneration) async -> Void
    private(set) var stageCalls = 0
    private(set) var publishCalls = 0
    private(set) var smokeCalls = 0
    private(set) var quarantined: [RuntimeGenerationID] = []
    private(set) var publishedRuntime: RuntimeGeneration?
    var stageError: Error?
    var publishError: Error?
    var smokeError: Error?
    var smokePassed = true

    init(prepared: PreparedRelease,
         instanceID: InstanceID,
         root: AbsolutePath,
         onPublish: @escaping @Sendable (RuntimeGeneration) async -> Void = { _ in }) {
        self.prepared = prepared
        self.instanceID = instanceID
        self.root = root
        self.onPublish = onPublish
    }

    func prepare(candidate: RegistryCandidate,
                 node: NodeRuntimeIdentity,
                 progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease {
        prepared
    }

    func stage(prepared: PreparedRelease,
               node: NodeRuntimeIdentity,
               progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall {
        stageCalls += 1
        if let stageError { throw stageError }
        return StagedInstall(resolvedRelease: WS06Fixtures.resolved(prepared),
                             lockfile: prepared.lockfile,
                             scriptAudit: prepared.lifecycleScripts,
                             stagingDirectory: root.appending("staging/install") ?? root,
                             cacheKey: WS06Fixtures.resolved(prepared).installKey,
                             preparedAt: prepared.preparedAt)
    }

    func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration {
        publishCalls += 1
        if let publishError { throw publishError }
        let runtime = WS06Fixtures.runtime(id: "runtime-new",
                                           instanceID: instanceID,
                                           root: root,
                                           prepared: staged.resolvedRelease.prepared)
        publishedRuntime = runtime
        await onPublish(runtime)
        return runtime
    }

    func smokeTest(_ generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport {
        smokeCalls += 1
        if let smokeError { throw smokeError }
        return WS06Fixtures.smoke(generation, dataGeneration, passed: smokePassed)
    }

    func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async {
        quarantined.append(generation.id)
    }
}

actor WS06FakeRegistry: DSHManagerCore.RegistryClient {
    private let candidate: RegistryCandidate
    private(set) var refreshCalls = 0
    var refreshError: Error?

    init(candidate: RegistryCandidate) {
        self.candidate = candidate
    }

    func availableChannels(packageName: String, forceRefresh: Bool) async throws -> [ChannelDescriptor] {
        [ChannelDescriptor(id: candidate.channelDescription,
                           name: "fixture-channel",
                           resolvedVersion: candidate.version,
                           resolvedAt: candidate.resolvedAt)]
    }

    func resolve(_ channel: SourceChannel, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        candidate
    }

    func refreshMetadata(for version: SemanticVersion, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        refreshCalls += 1
        if let refreshError { throw refreshError }
        return candidate
    }

    func invalidateMetadataCache() async {}
}

extension RegistryCandidate {
    var channelDescription: String {
        switch channel {
        case .npmDistTag(let name): return name
        case .exact(let version): return version.description
        }
    }
}

actor WS06FakeNode: NodeRuntimeManaging {
    private let identity: NodeRuntimeIdentity
    private(set) var selectCalls = 0
    private(set) var ensureCalls = 0

    init(identity: NodeRuntimeIdentity) {
        self.identity = identity
    }

    func selectNode(for requirements: EngineRequirements, policy: NodeSelectionPolicy) async throws -> NodeRelease {
        selectCalls += 1
        return NodeRelease(version: identity.version,
                           downloadURL: identity.downloadURL,
                           sha256: identity.sha256,
                           isLTS: true,
                           ltsName: "Fixture",
                           resolvedAt: Date())
    }

    func ensureInstalled(_ release: NodeRelease) async throws -> NodeRuntimeIdentity {
        ensureCalls += 1
        return identity
    }

    func installedRuntimes() async throws -> [NodeRuntimeIdentity] {
        [identity]
    }

    func prune(protectedRuntimeIDs: Set<NodeRuntimeID>) async throws -> PruneReport {
        PruneReport()
    }
}

actor WS06FakeHealth: HealthProbing {
    private var unhealthyActivations: Set<ActivationID> = []
    private var unhealthyExcept: ActivationID?
    private var healthyOnly: ActivationID?
    var observeError: Error?
    private(set) var observations: [ActivationID] = []

    func setUnhealthy(_ activationIDs: Set<ActivationID>) {
        unhealthyActivations = activationIDs
    }

    func setUnhealthyExcept(_ activationID: ActivationID) {
        unhealthyExcept = activationID
    }

    func setHealthyOnly(_ activationID: ActivationID) {
        healthyOnly = activationID
    }

    func probe(handle: ProcessHandle, readyURL: URL?, startupToken: String?) async -> HealthReport {
        WS06Fixtures.health(ready: isReady(handle.activationID))
    }

    func observe(handle: ProcessHandle, readyURL: URL, startupToken: String, timeout: Duration) async throws -> HealthReport {
        observations.append(handle.activationID)
        if let observeError { throw observeError }
        return WS06Fixtures.health(ready: isReady(handle.activationID))
    }

    func cancelObservation(instanceID: InstanceID) async {}

    private func isReady(_ activationID: ActivationID) -> Bool {
        (healthyOnly == nil || activationID == healthyOnly) &&
            !unhealthyActivations.contains(activationID) && activationID != unhealthyExcept
    }
}

struct WS06FakeEvidence: StartupEvidenceProviding {
    func evidence(for handle: ProcessHandle) async throws -> StartupEvidence {
        StartupEvidence(readyURL: URL(string: "http://127.0.0.1:1234/?token=fixture")!,
                        startupToken: "fixture-token")
    }
}

actor WS06FakeBackupManager: BackupManaging {
    private var backups: [BackupID: Backup] = [:]
    private let root: AbsolutePath
    private let generations: WS06FakeGenerationStore
    private(set) var createCalls = 0
    private(set) var restoreCalls = 0
    var createError: Error?
    var verifyError: Error?

    init(root: AbsolutePath, generations: WS06FakeGenerationStore) {
        self.root = root
        self.generations = generations
    }

    func seed(_ backup: Backup) {
        backups[backup.id] = backup
    }

    func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup {
        createCalls += 1
        if let createError { throw createError }
        let id = BackupID(UUID().uuidString)
        let backup = WS06Fixtures.backup(id: id, instanceID: instanceID, kind: kind, root: root)
        backups[id] = backup
        return backup
    }

    func list(instanceID: InstanceID?) async throws -> [Backup] {
        backups.values.filter { instanceID == nil || $0.instanceID == instanceID }.sorted { $0.createdAt > $1.createdAt }
    }

    func verify(_ backupID: BackupID) async throws -> BackupManifest {
        if let verifyError { throw verifyError }
        guard let backup = backups[backupID] else { throw WS06FixturesError.missingGeneration }
        return WS06Fixtures.manifest(backup)
    }

    func restore(_ backupID: BackupID, options: RestoreOptions) async throws -> RestoreReport {
        restoreCalls += 1
        guard backups[backupID] != nil else { throw WS06FixturesError.missingGeneration }
        let dataID = DataGenerationID(UUID().uuidString)
        _ = await generations.restoreData(id: dataID, instanceID: options.targetInstanceID)
        return RestoreReport(backupID: backupID,
                             instanceID: options.targetInstanceID,
                             dataGenerationID: dataID,
                             activationID: nil,
                             permissionsValidated: true,
                             versionReadable: true,
                             smokePassed: false,
                             restoredAt: Date())
    }

    func delete(_ backupID: BackupID) async throws {
        backups[backupID] = nil
    }

    func prune(policy: BackupRetentionPolicy, protectedIDs: Set<BackupID>) async throws -> PruneReport {
        PruneReport()
    }
}

actor WS06FakeDiskSpace: DiskSpaceProviding {
    var available: Int64
    private(set) var queries: [AbsolutePath] = []

    init(available: Int64 = 1024 * 1024 * 1024) {
        self.available = available
    }

    func setAvailable(_ value: Int64) {
        available = value
    }

    func availableBytes(at path: AbsolutePath) async throws -> Int64 {
        queries.append(path)
        return available
    }
}

struct WS06FakeSizing: BackupSizing {
    var bytes: Int64

    init(bytes: Int64 = 1024) {
        self.bytes = bytes
    }

    func estimatedBytes(instanceID: InstanceID, scope: [BackupScope]) async throws -> Int64 {
        bytes
    }
}

struct WS06FakePortChecking: UpdatePortChecking {
    var available = true

    func isAvailable(_ instance: Instance) async -> Bool {
        available
    }
}

actor WS06FakeJournal: UpdateJournaling {
    private var entries: [JournalEntry] = []
    private var state: UpdateTransaction?
    private var pending: Set<String> = []

    func appendIntent(idempotencyKey: String,
                      phase: UpdatePhase,
                      expectedPhase: UpdatePhase?,
                      expectedCurrentActivationID: ActivationID?,
                      targetActivationID: ActivationID?,
                      details: [String: String]) async throws -> JournalEntry {
        if let existing = entries.first(where: { $0.kind == .intent && $0.idempotencyKey == idempotencyKey }) {
            return existing
        }
        let entry = JournalEntry(schemaVersion: 1,
                                 sequence: entries.count + 1,
                                 transactionID: state?.id ?? "transaction",
                                 instanceID: state?.instanceID ?? "instance",
                                 kind: .intent,
                                 idempotencyKey: idempotencyKey,
                                 phase: phase,
                                 expectedPhase: expectedPhase,
                                 expectedCurrentActivationID: expectedCurrentActivationID,
                                 targetActivationID: targetActivationID,
                                 details: details,
                                 timestamp: Date(),
                                 checksum: "fixture")
        entries.append(entry)
        pending.insert(idempotencyKey)
        return entry
    }

    func appendResult(for intent: JournalEntry, phase: UpdatePhase, details: [String: String]) async throws -> JournalEntry {
        if let existing = entries.first(where: { $0.kind == .result && $0.idempotencyKey == intent.idempotencyKey }) {
            return existing
        }
        let entry = JournalEntry(schemaVersion: 1,
                                 sequence: entries.count + 1,
                                 transactionID: intent.transactionID,
                                 instanceID: intent.instanceID,
                                 kind: .result,
                                 idempotencyKey: intent.idempotencyKey,
                                 phase: phase,
                                 expectedPhase: intent.expectedPhase,
                                 expectedCurrentActivationID: intent.expectedCurrentActivationID,
                                 targetActivationID: intent.targetActivationID,
                                 details: details,
                                 timestamp: Date(),
                                 checksum: "fixture")
        entries.append(entry)
        pending.remove(intent.idempotencyKey)
        return entry
    }

    func recordPhase(_ phase: UpdatePhase, details: [String: String]) async throws -> JournalEntry {
        let entry = JournalEntry(schemaVersion: 1,
                                 sequence: entries.count + 1,
                                 transactionID: state?.id ?? "transaction",
                                 instanceID: state?.instanceID ?? "instance",
                                 kind: .phase,
                                 idempotencyKey: "phase-\(entries.count + 1)",
                                 phase: phase,
                                 details: details,
                                 timestamp: Date(),
                                 checksum: "fixture")
        entries.append(entry)
        return entry
    }

    func saveState(_ transaction: UpdateTransaction) async throws {
        state = transaction
    }

    func loadState() async throws -> UpdateTransaction? {
        state
    }

    func entries() async throws -> [JournalEntry] {
        entries
    }

    func pendingIntents() async throws -> [JournalEntry] {
        entries.filter { $0.kind == .intent && pending.contains($0.idempotencyKey) }
    }

    func addPendingSwitch(transaction: UpdateTransaction, old: ActivationID, new: ActivationID) async throws {
        state = transaction
        _ = try await appendIntent(idempotencyKey: "activation.switch",
                                   phase: .switching(old: old, new: new),
                                   expectedPhase: .smokeTesting(new),
                                   expectedCurrentActivationID: old,
                                   targetActivationID: new,
                                   details: ["operation": "activation.switch"])
    }
}

actor WS06FakeArchive: UpdateTransactionArchiving {
    private var transactions: [UpdateTransaction] = []
    func set(_ values: [UpdateTransaction]) { transactions = values }
    func activeTransactions() async throws -> [UpdateTransaction] {
        transactions.filter { $0.phase.isActive || $0.phase.serializedName == "RECOVERY_REQUIRED" }
    }
    func transactions(instanceID: InstanceID?) async throws -> [UpdateTransaction] {
        transactions.filter { instanceID == nil || $0.instanceID == instanceID }
    }
    func transaction(id: UpdateTransactionID) async throws -> UpdateTransaction? {
        transactions.first { $0.id == id }
    }
}

struct WS06Harness {
    let root: AbsolutePath
    let instance: Instance
    let oldRuntime: RuntimeGeneration
    let oldData: DataGeneration
    let oldActivation: ActivationRecord
    let candidate: RegistryCandidate
    let instances: WS06FakeInstanceStore
    let generations: WS06FakeGenerationStore
    let supervisor: WS06FakeSupervisor
    let installer: WS06FakeInstaller
    let registry: WS06FakeRegistry
    let node: WS06FakeNode
    let health: WS06FakeHealth
    let backups: WS06FakeBackupManager
    let diskSpace: WS06FakeDiskSpace
    let sizing: WS06FakeSizing
    let portChecking: WS06FakePortChecking
    let archive: WS06FakeArchive
    let evidence = WS06FakeEvidence()

    init(running: Bool = true, availableBytes: Int64 = 1024 * 1024 * 1024) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-ws06-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        root = AbsolutePath(url.path)!
        oldRuntime = WS06Fixtures.runtime(id: "runtime-old",
                                          instanceID: "instance",
                                          root: root,
                                          prepared: WS06Fixtures.prepared(version: WS06Fixtures.oldVersion))
        oldData = WS06Fixtures.data(id: "data-old", instanceID: "instance", root: root)
        oldActivation = WS06Fixtures.activation(id: "activation-old",
                                               instanceID: "instance",
                                               runtimeID: oldRuntime.id,
                                               dataID: oldData.id)
        instance = WS06Fixtures.instance(root: root, current: oldActivation.id)
        candidate = WS06Fixtures.candidate()
        instances = WS06FakeInstanceStore(root: root)
        let generationStore = WS06FakeGenerationStore(root: root, instances: instances)
        generations = generationStore
        supervisor = WS06FakeSupervisor()
        installer = WS06FakeInstaller(prepared: WS06Fixtures.prepared(),
                                      instanceID: instance.id,
                                      root: root,
                                      onPublish: { runtime in
            await generationStore.seed(runtime: runtime)
        })
        registry = WS06FakeRegistry(candidate: candidate)
        node = WS06FakeNode(identity: WS06Fixtures.node(root))
        health = WS06FakeHealth()
        diskSpace = WS06FakeDiskSpace(available: availableBytes)
        sizing = WS06FakeSizing()
        portChecking = WS06FakePortChecking()
        archive = WS06FakeArchive()
        backups = WS06FakeBackupManager(root: root, generations: generations)
        await instances.seed(instance)
        await generations.seed(runtime: oldRuntime)
        await generations.seed(data: oldData, fingerprint: "old-data-fingerprint")
        await generations.seed(activation: oldActivation)
        await generations.setCurrent(oldActivation)
        if running {
            await supervisor.seed(WS06Fixtures.process(oldActivation, runtime: oldRuntime, data: oldData))
        }
    }

    func makeCoordinator(recoveryService: (any TransactionRecoveryServicing)? = nil) -> UpdateCoordinator {
        UpdateCoordinator(root: root,
                          registry: registry,
                          node: node,
                          installer: installer,
                          instances: instances,
                          generations: generations,
                          supervisor: supervisor,
                          health: health,
                          evidence: evidence,
                          backups: backups,
                          diskSpace: diskSpace,
                          sizing: sizing,
                          portChecking: portChecking,
                          archive: archive,
                          recoveryService: recoveryService)
    }

    func makeBackupCoordinator() -> BackupCoordinator {
        BackupCoordinator(backups: backups,
                          instances: instances,
                          supervisor: supervisor,
                          diskSpace: diskSpace,
                          sizing: sizing,
                          archive: archive)
    }

    func makeSwitcher() -> ActivationSwitcher {
        ActivationSwitcher(generations: generations, instances: instances)
    }

    func makeRollback() -> UpdateRollback {
        UpdateRollback(generations: generations,
                       instances: instances,
                       switcher: makeSwitcher(),
                       supervisor: supervisor,
                       installer: installer,
                       health: health,
                       evidence: evidence)
    }

    func makeRestoreCoordinator() -> RestoreCoordinator {
        RestoreCoordinator(root: root, backups: backups,
                           backupCoordinator: makeBackupCoordinator(),
                           instances: instances,
                           generations: generations,
                           supervisor: supervisor,
                           installer: installer,
                           health: health,
                           evidence: evidence,
                           switcher: makeSwitcher(),
                           diskSpace: diskSpace,
                           sizing: sizing)
    }

    func makeRecoveryCoordinator() -> RecoveryCoordinator {
        RecoveryCoordinator(archive: archive,
                            instances: instances,
                            generations: generations,
                            supervisor: supervisor,
                            backups: backups,
                            installer: installer,
                            health: health,
                            evidence: evidence,
                            switcher: makeSwitcher(),
                            rollbackService: makeRollback())
    }

    func prepare(_ coordinator: UpdateCoordinator) async throws -> UpdateTransaction {
        _ = try await coordinator.check(instanceID: instance.id,
                                        channel: .exact(candidate.version),
                                        forceRefresh: true)
        return try await coordinator.prepare(instanceID: instance.id, target: candidate)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root.url)
    }
}
