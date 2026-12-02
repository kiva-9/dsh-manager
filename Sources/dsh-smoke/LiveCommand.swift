import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

enum LiveCommand {
    static func run(options: CLIOptions, writer: JSONLWriter) async throws -> Int32 {
        let root = try TemporaryRoot(explicitPath: options.value("root"), keepRoot: options.flag("keep-root"))
        var mayCleanRoot = true
        defer { if mayCleanRoot { root.cleanup() } }
        let managerRoot = root.path.appending("manager")!
        for path in [managerRoot, managerRoot.appending("locks")!, managerRoot.appending("runtimes")!, managerRoot.appending("downloads")!] {
            try makePrivateDirectory(path)
        }
        let helperPath = options.value("helper")
            ?? ProcessInfo.processInfo.environment["DSHMANAGER_HELPER_PATH"]
            ?? "\(FileManager.default.currentDirectoryPath)/.build/release/DSHNodeHelper"
        guard let helper = AbsolutePath(validating: helperPath) else {
            throw SmokeError("live.helper_invalid", "The helper path must be absolute.", exitCode: 2)
        }

        let instances = InstanceStore(root: managerRoot)
        let generations = GenerationStore(root: managerRoot, instanceStore: instances)
        let cloner = DataGenerationCloner(root: managerRoot, generationStore: generations)
        let keychain = MemoryKeychain()
        let backups = BackupManager(root: managerRoot,
                                    instanceStore: instances,
                                    generationStore: generations,
                                    cloner: cloner,
                                    keychain: keychain)
        let registry = DSHManagerRuntime.RegistryClient(configuration: .official)
        let node = NodeRuntimeManager(runtimesDirectory: managerRoot.appending("runtimes")!.appending("node")!,
                                      downloadsDirectory: managerRoot.appending("downloads")!,
                                      indexClient: NodeReleaseIndexClient())
        let events = EventBus<DSHManagerRuntime.ProcessEvent>()
        func makeSupervisor(inspector: any ProcessIdentityInspecting = LiveProcessIdentityInspector()) -> DSHManagerRuntime.ProcessSupervisor {
            DSHManagerRuntime.ProcessSupervisor(root: managerRoot, helperExecutable: helper, generations: generations,
                                                 keychain: keychain, identityInspector: inspector, events: events)
        }
        let initialSupervisor = makeSupervisor()
        let supervisor = makeSupervisor()
        let evidence = CurrentLaunchStartupEvidence(readyEvidence: supervisor)
        let checkedEvidence = LiveFaultEvidence(base: evidence)
        let health = HealthProbe(readyEvidence: supervisor,
                                 configuration: HealthProbeConfiguration(enableAPIEnhancement: false))

        let alpha = try await registry.resolve(.npmDistTag(name: "alpha"), packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
        let latest = try await registry.resolve(.npmDistTag(name: "latest"), packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
        let alphaNode = try await node.ensureInstalled(try await node.selectNode(for: alpha.engines, policy: .latestLTSCompatible))
        let latestNode = try await node.ensureInstalled(try await node.selectNode(for: latest.engines, policy: .latestLTSCompatible))

        guard alpha.version != latest.version else {
            throw SmokeError("live.channels_coincide", "The current alpha and latest tags do not provide two distinct versions for this upgrade test.")
        }
        let existing = try await instances.snapshot()
        var existingAlpha: Instance?
        var existingLatest: Instance?
        for instance in existing {
            let installedVersion = await version(of: instance, generations: generations)
            if instance.profileName == "live-alpha", installedVersion == alpha.version, existingAlpha == nil { existingAlpha = instance }
            if instance.profileName == "live-latest", installedVersion == latest.version, existingLatest == nil { existingLatest = instance }
        }
        let alphaInstance: Instance
        if let existingAlpha { alphaInstance = existingAlpha }
        else {
            alphaInstance = try await createInstance(name: "Live Alpha", profile: "live-alpha", candidate: alpha, node: alphaNode,
                                                     managerRoot: managerRoot, instances: instances, generations: generations)
        }
        let latestInstance: Instance
        if let existingLatest { latestInstance = existingLatest }
        else {
            latestInstance = try await createInstance(name: "Live Latest", profile: "live-latest", candidate: latest, node: latestNode,
                                                      managerRoot: managerRoot, instances: instances, generations: generations)
        }

        let cleanupIDs = [alphaInstance.id, latestInstance.id]
        do {
            let webLogs = await LiveWebAcceptance.startLogging(events: events, managerRoot: managerRoot)
            let firstHealth = HealthProbe(readyEvidence: initialSupervisor, configuration: HealthProbeConfiguration(enableAPIEnhancement: false))
            let runningA = try await startAndWait(instance: alphaInstance, generations: generations, supervisor: initialSupervisor, health: firstHealth)
            await initialSupervisor.detach(instanceID: alphaInstance.id)
            let rejectingSupervisor = makeSupervisor(inspector: MismatchedStartTime(pid: runningA.handle.pid))
            do {
                _ = try await rejectingSupervisor.adopt(instanceID: alphaInstance.id)
                throw SmokeError("live.identity_accepted", "A manager accepted a process with a different start time.")
            } catch let error as ProcessError where ["process.invalid_receipt", "process.identity_mismatch"].contains(error.code) {
                writer.emit(["rejectedBy": error.code, "changedField": "child.startTime"], event: "live-identity-rejection")
            }
            guard let adopted = try await supervisor.adopt(instanceID: alphaInstance.id), adopted == runningA.handle,
                  await initialSupervisor.handle(for: alphaInstance.id) == nil else {
                throw SmokeError("live.adopt_failed", "A fresh supervisor did not adopt the original launch identity.")
            }
            let adoptedReady = try await waitForHealth(handle: adopted, supervisor: supervisor, health: health)
            writer.emit(["launchID": adopted.launchID.rawValue, "pid": String(adopted.pid)], event: "live-detach-adopt")
            try await LiveWebAcceptance.verify(handle: adopted, evidence: evidence, health: health, logs: webLogs,
                                                managerRoot: managerRoot, writer: writer, openBrowser: options.flag("open-browser"))
            let runningB = try await startAndWait(instance: latestInstance, generations: generations, supervisor: supervisor, health: health)
            let dataA = try await generations.data(id: adopted.dataGenerationID)
            let dataB = try await generations.data(id: runningB.handle.dataGenerationID)
            guard adopted.pid != runningB.handle.pid, adoptedReady.ready.port != runningB.ready.port,
                  dataA.dshHome != dataB.dshHome, dataA.agentsHome != dataB.agentsHome else {
                throw SmokeError("live.isolation_failed", "The two live instances did not have independent processes, ports, and homes.")
            }
            try verifySeparateHomes(dataA, dataB)
            _ = try await supervisor.stop(instanceID: alphaInstance.id, policy: .graceful(timeout: .seconds(10)))
            _ = try await waitForHealth(handle: runningB.handle, supervisor: supervisor, health: health)
            writer.emit(LiveIsolation(instanceA: alphaInstance.id, instanceB: latestInstance.id,
                                      pidA: adopted.pid, pidB: runningB.handle.pid, portA: Int(adoptedReady.ready.port),
                                      portB: Int(runningB.ready.port), homesIndependent: true, bothReady: true),
                        event: "live-isolation", testId: "T41")

            let oldActivationID = try requireActivation(alphaInstance)
            let oldActivation = try await generations.activation(id: oldActivationID)
            try await verifyPortConflict(instance: alphaInstance, activation: oldActivation, competitor: runningB,
                                         records: LaunchRecordStore(root: managerRoot), supervisor: supervisor, health: health, writer: writer)
            let installerA = LiveApprovingInstaller(base: DSHInstaller(instanceID: alphaInstance.id, managerRoot: managerRoot))
            let generationStore = StorageGenerationStore(root: managerRoot, generations: generations, cloner: cloner, instances: instances)
            let updater = UpdateCoordinator(root: managerRoot,
                                            registry: registry,
                                            node: node,
                                            installer: installerA,
                                            instances: instances,
                                            generations: generationStore,
                                            supervisor: supervisor,
                                            health: health,
                                            evidence: checkedEvidence,
                                            backups: backups,
                                            diskSpace: ImportantUsageDiskSpaceProbe(),
                                            sizing: AppBackupSizing(generations: generationStore),
                                            portChecking: AppPortChecker())
            let available = try await updater.check(instanceID: alphaInstance.id, channel: latest.channel, forceRefresh: true)
            guard available.updateAvailable, available.candidate.version == latest.version,
                  available.candidate.registry.integrity == latest.registry.integrity else {
                throw SmokeError("live.target_changed", "The latest channel changed during acceptance.")
            }
            let previousReadyIDs = Set(try await updater.history(instanceID: alphaInstance.id).filter {
                $0.phase.serializedName == "READY"
            }.map(\.id))
            let prepared = try await updater.prepare(instanceID: alphaInstance.id, target: available.candidate)
            guard case .ready(let stagedRelease) = prepared.phase else {
                throw SmokeError("live.stage_not_ready", "Preparation did not return a ready release.")
            }
            let reusedReady = previousReadyIDs.contains(prepared.id)
            let callsThisRun = await installerA.stageCount
            let stageEntries = try await updater.journalEntries(for: prepared.id).filter { $0.idempotencyKey == "installer.stage" }
            let successfulStages = stageEntries.filter {
                $0.kind == .result && $0.details["result"] == stagedRelease.installKey.rawValue
            }
            let stagingCount = successfulStages.count
            guard stagingCount == 1, stageEntries.count == 2, stageEntries.first?.kind == .intent,
                  callsThisRun == (reusedReady ? 0 : 1) else {
                throw SmokeError("live.stage_count_mismatch", "The stage calls and successful durable install result do not agree.")
            }
            let confirmation = InstallConfirmation(confirmsStopInstance: true,
                                                   acknowledgesTaskStateUnknown: true,
                                                   acknowledgesDataMigration: true,
                                                   acknowledgesRollbackLimits: true,
                                                   confirmedAt: Date())
            let updated = try await updater.install(prepared.id, confirmation: confirmation)
            let updatedInstance = try await requireInstance(alphaInstance.id, instances: instances)
            guard case .committed(let updatedID, .updated) = updated.phase,
                  updatedInstance.currentActivationID == updatedID, stagingCount == 1,
                  await version(of: updatedInstance, generations: generations) == latest.version else {
                throw SmokeError("live.update_failed", "The real update did not commit the latest exact version.")
            }
            writer.emit(LiveUpdate(instanceID: alphaInstance.id,
                                   fromVersion: alpha.version.description,
                                   toVersion: latest.version.description,
                                   phase: updated.phase.serializedName,
                                   stagingInstallCount: stagingCount, stageCallsThisRun: callsThisRun,
                                   reusedReady: reusedReady, transactionID: prepared.id), event: "live-update", testId: "T24")

            let updatedActivation = try await generations.activation(id: updatedID)
            let updatedData = try await generations.data(id: updatedActivation.dataGenerationID)
            guard updatedData.id != dataA.id else { throw SmokeError("live.shared_update_data", "Update reused the active data generation.") }
            let marker = ".dsh-manager-live-" + UUID().uuidString
            let markerURL = updatedData.dshHome.url.appendingPathComponent(marker)
            let markerData = Data(UUID().uuidString.utf8)
            try markerData.write(to: markerURL, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: markerURL) }
            let rolledBack = try await updater.activateHistorical(oldActivationID, confirmation: confirmation)
            let rolledBackInstance = try await requireInstance(alphaInstance.id, instances: instances)
            let retained = try Data(contentsOf: markerURL) == markerData
            guard case .committed(let restoredID, _) = rolledBack.phase, restoredID == oldActivationID,
                  retained, !FileManager.default.fileExists(atPath: dataA.dshHome.url.appendingPathComponent(marker).path),
                  rolledBackInstance.currentActivationID == oldActivationID,
                  await version(of: rolledBackInstance, generations: generations) == alpha.version else {
                throw SmokeError("live.rollback_failed", "The explicit historical rollback did not restore the previous activation.")
            }
            writer.emit(LiveRollback(instanceID: alphaInstance.id,
                                     restoredVersion: alpha.version.description,
                                     phase: rolledBack.phase.serializedName,
                                     newDataRetained: retained), event: "live-rollback", testId: "T26")

            await checkedEvidence.rejectNextObservation(for: updatedID)
            let failed = try await updater.activateHistorical(updatedID, confirmation: confirmation)
            let afterFailure = try await requireInstance(alphaInstance.id, instances: instances)
            guard await checkedEvidence.didInject, case .committed(let recoveredID, .restoredPrevious) = failed.phase,
                  recoveredID == oldActivationID, afterFailure.currentActivationID == recoveredID,
                  let recovered = await supervisor.handle(for: alphaInstance.id), recovered.activationID == recoveredID,
                  try Data(contentsOf: markerURL) == markerData else {
                throw SmokeError("live.failed_switch_not_recovered", "The post-switch fault did not restore the running previous activation and retain the newer data.")
            }
            _ = try await waitForHealth(handle: recovered, supervisor: supervisor, health: health)
            writer.emit(["fault": "injected_missing_health_evidence_after_switch", "restoredActivation": recoveredID.rawValue,
                         "targetActivation": updatedID.rawValue], event: "live-update-failure-rollback")
            _ = try await supervisor.stop(instanceID: latestInstance.id, policy: .graceful(timeout: .seconds(10)))
            _ = try await supervisor.stop(instanceID: alphaInstance.id, policy: .graceful(timeout: .seconds(10)))
            writer.emit(LiveSummary(status: "PASS", alphaVersion: alpha.version.description,
                                    latestVersion: latest.version.description,
                                    multiInstanceIsolation: true,
                                    realUpdate: true,
                                    explicitRollback: true,
                                    rootRetained: root.isRetained), event: "live-summary")
            return 0
        } catch {
            for id in cleanupIDs {
                // Both managers use this run's memory-only credentials. Stop revalidates the full receipt.
                do {
                    _ = try await supervisor.stop(instanceID: id, policy: .graceful(timeout: .seconds(10)))
                } catch let stopError as ProcessError where stopError.code == "process.not_running" {
                    continue
                } catch {
                    mayCleanRoot = false
                    writer.emit(["instanceID": id.rawValue, "code": (error as? any DomainError)?.code ?? "unconfirmed"],
                                event: "live-cleanup", status: "FAIL")
                }
            }
            throw error
        }
    }

    private static func createInstance(name: String,
                                       profile: String,
                                       candidate: RegistryCandidate,
                                       node: NodeRuntimeIdentity,
                                       managerRoot: AbsolutePath,
                                       instances: InstanceStore,
                                       generations: GenerationStore) async throws -> Instance {
        let dataID = DataGenerationID(UUID().uuidString)
        let dataRoot = managerRoot.appending("data-generations")!.appending(dataID.rawValue)!
        let dshHome = dataRoot.appending("dsh-home")!
        let agentsHome = dataRoot.appending("agents-home")!
        for path in [dataRoot, dshHome, agentsHome] { try makePrivateDirectory(path) }
        let instance = try await instances.create(InstanceDraft(displayName: name,
                                                                profileName: profile,
                                                                dshHome: dshHome,
                                                                agentsHome: agentsHome,
                                                                portPolicy: .automatic,
                                                                launchArguments: [.trustedHost(loopbackLiteral: "127.0.0.1")],
                                                                autoStart: false,
                                                                desiredChannel: candidate.channel))
        let installer = LiveApprovingInstaller(base: DSHInstaller(instanceID: instance.id, managerRoot: managerRoot))
        let prepared = try await installer.prepare(candidate: candidate, node: node, progress: { _ in })
        let staged = try await installer.stage(prepared: prepared, node: node, progress: { _ in })
        let runtime = try await installer.publish(staged)
        let data = DataGeneration(id: dataID, instanceID: instance.id, parentID: nil, directory: dataRoot,
                                  dshHome: dshHome, agentsHome: agentsHome, manifestHash: "", state: .preparing, createdAt: Date())
        let publishedData = try await generations.publishData(data)
        let smoke = try await installer.smokeTest(runtime, dataGeneration: publishedData)
        guard smoke.passed else { throw SmokeError("live.create_smoke_failed", "The new live instance failed smoke testing.") }
        let activation = try await generations.publishActivation(instanceID: instance.id,
                                                                 runtimeGenerationID: runtime.id,
                                                                 dataGenerationID: publishedData.id,
                                                                 activatedAt: Date())
        _ = try await generations.activate(activation, previousActivationID: nil, instanceID: instance.id, expectedRevision: instance.revision)
        return try await requireInstance(instance.id, instances: instances)
    }

    private static func startAndWait(instance: Instance,
                                     generations: GenerationStore,
                                     supervisor: DSHManagerRuntime.ProcessSupervisor,
                                     health: HealthProbe) async throws -> (handle: ProcessHandle, ready: ReadyURL, report: HealthReport) {
        let activationID = try requireActivation(instance)
        let activation = try await generations.activation(id: activationID)
        let handle = try await supervisor.start(instance: instance, activation: activation, options: LaunchOptions(noOpen: true))
        return try await waitForHealth(handle: handle, supervisor: supervisor, health: health)
    }

    private static func waitForHealth(handle: ProcessHandle, supervisor: DSHManagerRuntime.ProcessSupervisor,
                                      health: HealthProbe) async throws -> (handle: ProcessHandle, ready: ReadyURL, report: HealthReport) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(90))
        var lastFailure = "no_ready_log"
        while ContinuousClock.now < deadline {
            guard await supervisor.isAlive(handle) else { throw SmokeError("live.process_exited", "The process exited before authenticated readiness.") }
            if let ready = await supervisor.readyEvidence(for: handle) {
                let report = await health.probe(handle: handle, readyURL: ready.cleanURL, startupToken: ready.startupToken)
                if report.coreReadyEvidenceSatisfied { return (handle, ready, report) }
                lastFailure = report.failureReason ?? "authentication_unconfirmed"
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw SmokeError("live.ready_timeout", "DSH readiness timed out (\(lastFailure)).")
    }

    private static func verifySeparateHomes(_ a: DataGeneration, _ b: DataGeneration) throws {
        for (home, other) in [(a.dshHome, b.dshHome), (b.agentsHome, a.agentsHome)] {
            let name = ".dsh-manager-live-" + UUID().uuidString
            let path = home.url.appendingPathComponent(name)
            try Data(name.utf8).write(to: path, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: path) }
            guard !FileManager.default.fileExists(atPath: other.url.appendingPathComponent(name).path) else {
                throw SmokeError("live.shared_home", "An instance canary was visible in the other instance.")
            }
        }
    }

    private static func verifyPortConflict(instance: Instance, activation: ActivationRecord,
                                           competitor: (handle: ProcessHandle, ready: ReadyURL, report: HealthReport),
                                           records: LaunchRecordStore, supervisor: DSHManagerRuntime.ProcessSupervisor,
                                           health: HealthProbe, writer: JSONLWriter) async throws {
        let port = competitor.ready.port
        let handle = try await supervisor.start(instance: instance, activation: activation, options: LaunchOptions(requestedPort: port, noOpen: true))
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline {
            if await supervisor.readyEvidence(for: handle) != nil {
                throw SmokeError("live.occupied_port_ready", "A conflicting launch reported readiness on an occupied port.")
            }
            if let record = try await records.loadHelper(instanceID: instance.id, launchID: handle.launchID), let exit = record.exit,
               exit.exitCode != 0, !exit.isExpected {
                _ = try await waitForHealth(handle: competitor.handle, supervisor: supervisor, health: health)
                writer.emit(["port": Int(port), "conflictingExitCode": Int(exit.exitCode), "unaffectedPID": Int(competitor.handle.pid)],
                            event: "live-port-conflict")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SmokeError("live.port_conflict_unconfirmed", "The conflicting process did not exit with an observed failure.")
    }

    private static func version(of instance: Instance, generations: GenerationStore) async -> SemanticVersion? {
        guard let id = instance.currentActivationID,
              let activation = try? await generations.activation(id: id),
              let runtime = try? await generations.runtime(id: activation.runtimeGenerationID) else { return nil }
        return runtime.release.prepared.candidate.version
    }

    private static func requireActivation(_ instance: Instance) throws -> ActivationID {
        guard let id = instance.currentActivationID else { throw SmokeError("live.activation_missing", "The instance has no current activation.") }
        return id
    }

    private static func requireInstance(_ id: InstanceID, instances: InstanceStore) async throws -> Instance {
        guard let instance = try await instances.instance(id: id) else { throw SmokeError("live.instance_missing", "The live instance disappeared.") }
        return instance
    }
}

private func makePrivateDirectory(_ path: AbsolutePath) throws {
    try FileManager.default.createDirectory(at: path.url, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.rawValue)
}

private actor LiveApprovingInstaller: DSHInstalling {
    private(set) var stageCount = 0
    init(base: DSHInstaller) { self.base = base }
    let base: DSHInstaller
    func prepare(candidate: RegistryCandidate, node: NodeRuntimeIdentity,
                 progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> PreparedRelease {
        try await base.prepare(candidate: candidate, node: node, progress: progress)
    }
    func stage(prepared: PreparedRelease, node: NodeRuntimeIdentity,
               progress: @Sendable (InstallProgress) -> Void) async throws -> StagedInstall {
        stageCount += 1
        return try await LifecycleScriptReview.$request.withValue({ disclosed in disclosed == prepared }) {
            try await base.stage(prepared: prepared, node: node, progress: progress)
        }
    }
    func publish(_ staged: StagedInstall) async throws -> RuntimeGeneration { try await base.publish(staged) }
    func smokeTest(_ generation: RuntimeGeneration, dataGeneration: DataGeneration) async throws -> SmokeReport {
        try await base.smokeTest(generation, dataGeneration: dataGeneration)
    }
    func quarantine(_ generation: RuntimeGeneration, reason: InstallError) async {
        await base.quarantine(generation, reason: reason)
    }
}

private struct MismatchedStartTime: ProcessIdentityInspecting {
    let pid: Int32
    let base = LiveProcessIdentityInspector()
    func bootID() -> String? { base.bootID() }
    func identity(for candidate: Int32) -> HelperProcessIdentity? {
        guard var identity = base.identity(for: candidate) else { return nil }
        if candidate == pid { identity.startTime += 1 }
        return identity
    }
}

private actor LiveFaultEvidence: StartupEvidenceProviding {
    private let base: any StartupEvidenceProviding
    private var failActivation: ActivationID?
    private(set) var didInject = false

    init(base: any StartupEvidenceProviding) { self.base = base }
    func rejectNextObservation(for activation: ActivationID) { failActivation = activation }
    func evidence(for handle: ProcessHandle) async throws -> StartupEvidence {
        let observed = try await base.evidence(for: handle)
        if handle.activationID == failActivation {
            failActivation = nil
            didInject = true
            throw SmokeError("live.injected_health_failure", "Injected post-switch health failure.")
        }
        return observed
    }
}

private struct LiveIsolation: Encodable {
    let instanceA: InstanceID
    let instanceB: InstanceID
    let pidA: Int32
    let pidB: Int32
    let portA: Int
    let portB: Int
    let homesIndependent: Bool
    let bothReady: Bool
}

private struct LiveUpdate: Encodable {
    let instanceID: InstanceID
    let fromVersion: String
    let toVersion: String
    let phase: String
    let stagingInstallCount: Int
    let stageCallsThisRun: Int
    let reusedReady: Bool
    let transactionID: UpdateTransactionID
}

private struct LiveRollback: Encodable {
    let instanceID: InstanceID
    let restoredVersion: String
    let phase: String
    let newDataRetained: Bool
}

private struct LiveSummary: Encodable {
    let status: String
    let alphaVersion: String
    let latestVersion: String
    let multiInstanceIsolation: Bool
    let realUpdate: Bool
    let explicitRollback: Bool
    let rootRetained: Bool
}
