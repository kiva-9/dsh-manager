import DSHManagerCore
import Foundation

import DSHManagerUI

actor UIFakeCore: InstanceStoring, ProcessSupervising, HealthProbing, UpdateCoordinating,
    BackupManaging, RegistryClient, NodeRuntimeManaging, DSHInstalling, LogStoring, TaskActivityProbe {
    var instances: [Instance]
    var records: [InstanceID: [GenerationRecord]]
    var transactions: [UpdateTransaction]
    var backups: [Backup]
    var channels: [ChannelDescriptor]
    var candidate: RegistryCandidate?
    var events: [LogEvent]
    var exportedURL: URL?

    init(instances: [Instance] = [],
         records: [InstanceID: [GenerationRecord]] = [:],
         transactions: [UpdateTransaction] = [],
         backups: [Backup] = [],
         channels: [ChannelDescriptor] = [],
         candidate: RegistryCandidate? = nil,
         events: [LogEvent] = []) {
        self.instances = instances
        self.records = records
        self.transactions = transactions
        self.backups = backups
        self.channels = channels
        self.candidate = candidate
        self.events = events
    }

    func snapshot() async throws -> [Instance] { instances }
    func instance(id: InstanceID) async throws -> Instance? { instances.first { $0.id == id } }
    func create(_ draft: InstanceDraft) async throws -> Instance { throw UIFakeError.unimplemented }
    func apply(_ patch: InstancePatch, to instanceID: InstanceID, expectedRevision: Int) async throws -> Instance {
        throw UIFakeError.unimplemented
    }
    func activate(_ activationID: ActivationID, previousActivationID: ActivationID?,
                  instanceID: InstanceID, expectedRevision: Int) async throws -> Instance {
        throw UIFakeError.unimplemented
    }
    func generations(instanceID: InstanceID) async throws -> [GenerationRecord] { records[instanceID] ?? [] }
    func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws {}
    func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport {
        throw UIFakeError.unimplemented
    }

    func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        throw UIFakeError.unimplemented
    }
    func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit { throw UIFakeError.unimplemented }
    func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        throw UIFakeError.unimplemented
    }
    func adopt(instanceID: InstanceID) async throws -> ProcessHandle? { nil }
    func detach(instanceID: InstanceID) async {}
    func handle(for instanceID: InstanceID) async -> ProcessHandle? { nil }
    func metrics(for instanceID: InstanceID) async -> ProcessMetrics? { nil }

    func probe(handle: ProcessHandle, readyURL: URL?, startupToken: String?) async -> HealthReport {
        HealthReport(readyURL: readyURL, hasCurrentReadyLog: false, httpStatus: nil,
                     cookiePresent: false, apiCapability: .notProbed, latency: nil,
                     probedAt: Date(), failureReason: "fake")
    }
    func observe(handle: ProcessHandle, readyURL: URL, startupToken: String,
                 timeout: Duration) async throws -> HealthReport {
        throw UIFakeError.unimplemented
    }
    func cancelObservation(instanceID: InstanceID) async {}

    func check(instanceID: InstanceID, channel: SourceChannel, forceRefresh: Bool) async throws -> UpdateAvailability {
        throw UIFakeError.unimplemented
    }
    func prepare(instanceID: InstanceID, target: RegistryCandidate) async throws -> UpdateTransaction {
        throw UIFakeError.unimplemented
    }
    func install(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        throw UIFakeError.unimplemented
    }
    func cancel(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction { throw UIFakeError.unimplemented }
    func rollback(_ transactionID: UpdateTransactionID, mode: RollbackMode) async throws -> UpdateTransaction {
        throw UIFakeError.unimplemented
    }
    func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        throw UIFakeError.unimplemented
    }
    func history(instanceID: InstanceID?) async throws -> [UpdateTransaction] {
        transactions.filter { instanceID == nil || $0.instanceID == instanceID }
    }
    func recoverInterruptedTransactions() async throws -> [RecoveryReport] { [] }

    func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup {
        throw UIFakeError.unimplemented
    }
    func list(instanceID: InstanceID?) async throws -> [Backup] {
        backups.filter { instanceID == nil || $0.instanceID == instanceID }
    }
    func verify(_ backupID: BackupID) async throws -> BackupManifest { throw UIFakeError.unimplemented }
    func restore(_ backupID: BackupID, options: RestoreOptions) async throws -> RestoreReport {
        throw UIFakeError.unimplemented
    }
    func delete(_ backupID: BackupID) async throws {}
    func prune(policy: BackupRetentionPolicy, protectedIDs: Set<BackupID>) async throws -> PruneReport { PruneReport() }

    func availableChannels(packageName: String, forceRefresh: Bool) async throws -> [ChannelDescriptor] { channels }
    func resolve(_ channel: SourceChannel, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        guard let candidate else { throw UIFakeError.unimplemented }
        return candidate
    }
    func refreshMetadata(for version: SemanticVersion, packageName: String,
                         forceRefresh: Bool) async throws -> RegistryCandidate {
        guard let candidate else { throw UIFakeError.unimplemented }
        return candidate
    }
    func invalidateMetadataCache() async {}

    func selectNode(for requirements: EngineRequirements, policy: NodeSelectionPolicy) async throws -> NodeRelease {
        throw UIFakeError.unimplemented
    }
    func ensureInstalled(_ release: NodeRelease) async throws -> NodeRuntimeIdentity { throw UIFakeError.unimplemented }
    func installedRuntimes() async throws -> [NodeRuntimeIdentity] { [] }
    func prune(protectedRuntimeIDs: Set<NodeRuntimeID>) async throws -> PruneReport { PruneReport() }

    func prepare(candidate: RegistryCandidate, node: NodeRuntimeIdentity,
                 progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease {
        throw UIFakeError.unimplemented
    }
    func stage(prepared: PreparedRelease, node: NodeRuntimeIdentity,
               progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall {
        throw UIFakeError.unimplemented
    }
    func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration { throw UIFakeError.unimplemented }
    func smokeTest(_ generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport {
        throw UIFakeError.unimplemented
    }
    func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async {}

    func append(_ event: LogEvent) async { events.append(event) }
    func search(_ query: LogSearchQuery) async throws -> [LogEvent] { events }
    func export(instanceID: InstanceID?, range: DateInterval?) async throws -> URL {
        exportedURL ?? URL(fileURLWithPath: "/tmp/dsh-manager-ui-test-export.jsonl")
    }
    func rotateIfNeeded() async throws {}

    func evidence(for instanceID: InstanceID) async -> TaskEvidence { .unsupported(observedAt: Date()) }
}

enum UIFakeError: Error { case unimplemented }

actor UIFakeStateReader: InstanceStateReading {
    var values: [InstanceStateProjection]
    init(_ values: [InstanceStateProjection]) { self.values = values }
    func projections() async throws -> [InstanceStateProjection] { values }
    func projection(for instanceID: InstanceID) async throws -> InstanceStateProjection? {
        values.first { $0.instanceID == instanceID }
    }
}

actor UIFakeSettingsStore: ManagerSettingsStoring {
    var value: ManagerSettings
    var shouldFail = false
    init(_ value: ManagerSettings = ManagerSettings()) { self.value = value }
    func setShouldFail(_ value: Bool) { shouldFail = value }
    func load() async throws -> ManagerSettings {
        if shouldFail { throw UIFakeError.unimplemented }
        return value
    }
    func save(_ settings: ManagerSettings) async throws {
        if shouldFail { throw UIFakeError.unimplemented }
        value = settings
    }
}

@MainActor
final class UIFakeEnvironment {
    let core: UIFakeCore
    let states: UIFakeStateReader
    let settingsStore: UIFakeSettingsStore
    let services: ManagerServices

    init(instances: [Instance] = [],
         projections: [InstanceStateProjection] = [],
         transactions: [UpdateTransaction] = [],
         backups: [Backup] = [],
         channels: [ChannelDescriptor] = [],
         candidate: RegistryCandidate? = nil,
         events: [LogEvent] = [],
         settings: ManagerSettings = ManagerSettings()) {
        core = UIFakeCore(instances: instances, transactions: transactions, backups: backups,
                          channels: channels, candidate: candidate, events: events)
        states = UIFakeStateReader(projections)
        settingsStore = UIFakeSettingsStore(settings)
        services = ManagerServices(instances: core,
                                   deleteInstance: core.delete,
                                   supervisor: core,
                                   health: core,
                                   updates: core,
                                   backups: core,
                                   registry: core,
                                   nodes: core,
                                   installer: core,
                                   logs: core,
                                   taskActivity: core,
                                   states: states,
                                   settingsStore: settingsStore,
                                   registryPackageName: "fixture.package",
                                   managerVersion: ManagerVersionInfo(version: "fixture", build: "1", architecture: "arm64", source: "test"))
    }
}

func uiTestInstance(id: InstanceID = InstanceID("instance-1"), name: String = "Fixture Instance") -> Instance {
    Instance(id: id,
             displayName: name,
             profileName: "fixture",
             dshHome: AbsolutePath("/tmp/\(id.rawValue)/dsh-home")!,
             agentsHome: AbsolutePath("/tmp/\(id.rawValue)/agents-home")!,
             portPolicy: .automatic,
             launchArguments: [],
             autoStart: false,
             desiredChannel: .npmDistTag(name: "fixture-tag"),
             currentActivationID: nil,
             previousActivationID: nil,
             sharedRoots: [],
             revision: 1,
             createdAt: Date(timeIntervalSince1970: 1),
             updatedAt: Date(timeIntervalSince1970: 1))
}

func uiTestProjection(_ instanceID: InstanceID,
                      process: ProcessLiveness = .running,
                      health: HealthState = .ready(HealthSnapshot(
                        readyURL: URL(string: "http://127.0.0.1:1234/")!,
                        httpStatus: 303,
                        cookiePresent: true,
                        apiCapability: .available,
                        latency: .milliseconds(1),
                        verifiedAt: Date(),
                        observedAt: Date())),
                      update: UpdatePhase = .idle) -> InstanceStateProjection {
    let now = Date()
    let evidence = EvidenceFreshness(sources: [
        EvidenceSourceStatus(source: .processSupervisor, observedAt: now, coverage: .complete),
        EvidenceSourceStatus(source: .healthProbe, observedAt: now, coverage: .complete),
        EvidenceSourceStatus(source: .taskActivityUnsupported, observedAt: now, coverage: .none)
    ])
    return InstanceStateProjection(instanceID: instanceID,
                                   process: process,
                                   health: health,
                                   task: .unknown(.unsupported(observedAt: now)),
                                   update: update,
                                   evidence: evidence,
                                   observedAt: now)
}
