import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import DSHManagerUI
import Foundation

public struct UnsupportedTaskActivityProbe: TaskActivityProbe {
    public init() {}
    public func evidence(for instanceID: InstanceID) async -> TaskEvidence {
        .unsupported(observedAt: Date())
    }
}

public actor JSONManagerSettingsStore: ManagerSettingsStoring {
    private let url: URL
    private let writer: AtomicFileWriter

    public init(managerRoot: AbsolutePath) {
        self.url = managerRoot.appending("manager-settings.json")!.url
        self.writer = AtomicFileWriter()
    }

    public func load() async throws -> ManagerSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return ManagerSettings() }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ManagerSettings.self, from: data)
    }

    public func save(_ settings: ManagerSettings) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await writer.writeAtomically(settings, to: url, permissions: .privateFile)
    }
}

public struct GenerationVerificationAdapter: GenerationVerificationServicing {
    let generations: GenerationStore
    public init(generations: GenerationStore) { self.generations = generations }
    public func verify(_ generationID: RuntimeGenerationID) async throws -> Date {
        _ = try await generations.runtime(id: generationID)
        return Date()
    }
}

public struct CacheCleaningAdapter: CacheCleaningServicing {
    let nodes: any NodeRuntimeManaging
    public init(nodes: any NodeRuntimeManaging) { self.nodes = nodes }
    public func clean(protectedRuntimeIDs: Set<NodeRuntimeID>, protectedBackupIDs: Set<BackupID>) async throws -> PruneReport {
        try await nodes.prune(protectedRuntimeIDs: protectedRuntimeIDs)
    }
}

public actor LiveInstanceCreationCoordinator: InstanceCreationCoordinating {
    private let managerRoot: AbsolutePath
    private let instances: InstanceStore
    private let factory: any InstanceInstallerFactoring
    private let generations: GenerationStore

    public init(managerRoot: AbsolutePath,
                instances: InstanceStore,
                factory: any InstanceInstallerFactoring,
                generations: GenerationStore) {
        self.managerRoot = managerRoot
        self.instances = instances
        self.factory = factory
        self.generations = generations
    }

    public func create(draft: InstanceDraft,
                       candidate: RegistryCandidate,
                       node: NodeRuntimeIdentity) async throws -> Instance {
        try InstanceProfilePolicy.validate(draft.profileName)
        let dataID = DataGenerationID(UUID().uuidString)
        let dataRoot = managerRoot.appending("data-generations")!.appending(dataID.rawValue)!
        let dshHome = dataRoot.appending("dsh-home")!
        let agentsHome = dataRoot.appending("agents-home")!
        let managedDraft = InstanceDraft(displayName: draft.displayName,
                                         profileName: draft.profileName,
                                         dshHome: dshHome,
                                         agentsHome: agentsHome,
                                         portPolicy: draft.portPolicy,
                                         launchArguments: draft.launchArguments,
                                         autoStart: draft.autoStart,
                                         desiredChannel: draft.desiredChannel,
                                         sharedRoots: draft.sharedRoots)
        let instance = try await instances.create(managedDraft)
        var publishedRuntime: RuntimeGeneration?
        do {
            for path in [dataRoot, dshHome, agentsHome] {
                try FileManager.default.createDirectory(at: path.url, withIntermediateDirectories: true)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.rawValue)
            }
            let installer = factory.makeInstaller(instanceID: instance.id)
            let prepared = try await installer.prepare(candidate: candidate, node: node, progress: { _ in })
            let staged = try await installer.stage(prepared: prepared, node: node, progress: { _ in })
            let runtime = try await installer.publish(staged)
            publishedRuntime = runtime
            let data = DataGeneration(id: dataID,
                                      instanceID: instance.id,
                                      parentID: nil,
                                      directory: dataRoot,
                                      dshHome: dshHome,
                                      agentsHome: agentsHome,
                                      manifestHash: "",
                                      state: .preparing,
                                      createdAt: Date())
            let publishedData = try await generations.publishData(data)
            let smoke = try await installer.smokeTest(runtime, dataGeneration: publishedData)
            guard smoke.passed else {
                throw InstallError(code: "install.smoke_failed",
                                   message: "The installed DSH release did not pass the real smoke test.",
                                   diagnosticContext: .empty,
                                   isRetryable: false,
                                   userImpact: "The instance was not activated.",
                                   recoveryActions: [.exportDiagnostics, .retry])
            }
            let activation = try await generations.publishActivation(instanceID: instance.id,
                                                                      runtimeGenerationID: runtime.id,
                                                                      dataGenerationID: publishedData.id,
                                                                      activatedAt: Date())
            _ = try await generations.activate(activation,
                                               previousActivationID: nil,
                                               instanceID: instance.id,
                                               expectedRevision: instance.revision)
            guard let activated = try await instances.instance(id: instance.id) else {
                throw InstallError(code: "install.activated_instance_missing",
                                   message: "The activated instance could not be read back.",
                                   diagnosticContext: .empty,
                                   isRetryable: false,
                                   userImpact: "The instance was activated but the UI could not load it.",
                                   recoveryActions: [.retry, .exportDiagnostics])
            }
            return activated
        } catch {
            // A failed read after a successful pointer switch must leave that runtime usable.
            guard (try? await instances.discardUnactivatedDraft(instance)) != nil else { throw error }
            if let publishedRuntime {
                let reason = error as? InstallError ?? InstallError(
                    code: "install.create_failed",
                    message: "Instance creation failed.",
                    diagnosticContext: .empty,
                    isRetryable: false,
                    userImpact: "The new instance was not activated.",
                    recoveryActions: [.exportDiagnostics, .retry])
                await factory.makeInstaller(instanceID: instance.id).quarantine(publishedRuntime, reason: reason)
            }
            throw error
        }
    }
}

public struct LiveInstanceStateReader: InstanceStateReading {
    let root: CompositionRoot

    public init(root: CompositionRoot) { self.root = root }

    public func projections() async throws -> [InstanceStateProjection] {
        let instances = try await root.instances.snapshot()
        let now = Date()
        let phases = try await updatePhases()
        var result: [InstanceStateProjection] = []
        for instance in instances {
            var handle = await root.supervisor.handle(for: instance.id)
            if handle == nil { handle = try? await root.supervisor.adopt(instanceID: instance.id) }
            let state = await projection(for: instance, handle: handle, phase: phases[instance.id] ?? .idle, at: now)
            result.append(state)
        }
        return result
    }

    func updatePhases() async throws -> [InstanceID: UpdatePhase] {
        let history = try await root.updates.history(instanceID: nil)
        let latest = Dictionary(grouping: history, by: \.instanceID)
        return latest.compactMapValues { $0.max { $0.updatedAt < $1.updatedAt }?.phase }
    }

    func projection(for instance: Instance, handle: ProcessHandle?, lastExit: ProcessExit? = nil,
                    phase: UpdatePhase, at now: Date) async -> InstanceStateProjection {
        let process: ProcessLiveness
        if handle != nil { process = .running }
        else if let lastExit { process = .exited(lastExit) }
        else { process = (try? await root.launchRecords.unattachedLiveness(instanceID: instance.id)) ?? .unknown }
        let health: HealthState
        if let handle {
            let startup = await root.startupEvidence.current(for: handle)
            let report = await root.health.probe(handle: handle, readyURL: startup?.cleanURL, startupToken: startup?.startupToken)
            if report.coreReadyEvidenceSatisfied, let url = report.readyURL {
                health = .ready(HealthSnapshot(readyURL: url,
                                               httpStatus: report.httpStatus ?? 0,
                                               cookiePresent: report.cookiePresent,
                                               apiCapability: report.apiCapability,
                                               latency: report.latency,
                                               verifiedAt: report.probedAt,
                                               observedAt: report.probedAt))
            } else if report.failureReason == "process_not_alive" {
                health = .unknown
            } else {
                health = .degraded(.authentication(report.failureReason ?? "health_evidence_unavailable"))
            }
        } else {
            health = .unknown
        }
        let evidence = EvidenceFreshness(sources: [
            EvidenceSourceStatus(source: .processSupervisor, observedAt: now, coverage: process == .unknown ? .none : .complete),
            EvidenceSourceStatus(source: .healthProbe, observedAt: handle == nil ? nil : now, coverage: handle == nil ? .none : .complete),
            EvidenceSourceStatus(source: .updateCoordinator, observedAt: now, coverage: .complete),
            EvidenceSourceStatus(source: .taskActivityUnsupported, observedAt: now, coverage: .none)
        ])
        return InstanceStateProjection(instanceID: instance.id,
                                             process: process,
                                             health: health,
                                             task: .unknown(.unsupported(observedAt: now)),
                                             update: phase,
                                             evidence: evidence,
                                             storage: nil,
                                             observedAt: now)
    }
}
