import CryptoKit
import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

enum UpdateCommand {
    private static let scenarios = ["commit", "rollback", "task-unknown"]
    private static let faults = ["none", "health", "backup"]

    static func run(options: CLIOptions, writer: JSONLWriter) async throws -> Int32 {
        let scenario = options.value("scenario") ?? "rollback"
        let fault = options.value("fault") ?? "none"
        guard scenarios.contains(scenario), faults.contains(fault) else {
            throw SmokeError("update.scenario_or_fault_invalid", "The update scenario or fault is not supported.", exitCode: 2)
        }
        if scenario == "task-unknown", fault != "none" {
            throw SmokeError("update.fault_conflict", "The task-unknown scenario cannot be combined with an activation fault.", exitCode: 2)
        }
        let root = try TemporaryRoot(explicitPath: options.value("root"), keepRoot: options.flag("keep-root"))
        defer { root.cleanup() }
        let managerRoot = root.path.appending("manager")!
        try makePrivateDirectory(managerRoot)
        let fromVersion = try inputVersion(options.value("from"), role: "from") ?? SemanticVersion(major: 1, minor: 0, patch: 0)
        let toVersion = try inputVersion(options.value("to"), role: "to") ?? SemanticVersion(major: 1, minor: 1, patch: 0)
        guard fromVersion != toVersion else {
            throw SmokeError("update.versions_equal", "The synthetic update requires two distinct exact versions.", exitCode: 2)
        }

        let instanceStore = InstanceStore(root: managerRoot)
        let instance = try await instanceStore.create(InstanceDraft(
            displayName: "Update fixture", profileName: "smoke",
            dshHome: root.path.appending("instance-dsh-home")!, agentsHome: root.path.appending("instance-agents-home")!,
            portPolicy: .automatic, launchArguments: [.trustedHost(loopbackLiteral: "127.0.0.1")],
            autoStart: false, desiredChannel: .exact(toVersion), sharedRoots: []))
        let generationStore = GenerationStore(root: managerRoot, instanceStore: instanceStore)
        let generations = StorageGenerationStore(root: managerRoot, generations: generationStore,
                                                  cloner: DataGenerationCloner(root: managerRoot, generationStore: generationStore),
                                                  instances: instanceStore)
        let oldRuntime = try await makeRuntime(version: fromVersion, managerRoot: managerRoot, instanceID: instance.id)
        let targetRuntime = try await makeRuntime(version: toVersion, managerRoot: managerRoot, instanceID: instance.id)
        let oldData = try await makeInitialData(managerRoot: managerRoot, instanceStore: instanceStore, instanceID: instance.id)
        let oldActivation = try await generationStore.publishActivation(instanceID: instance.id,
                                                                        runtimeGenerationID: oldRuntime.id,
                                                                        dataGenerationID: oldData.id,
                                                                        activatedAt: Date())
        var currentInstance = try await generations.activate(oldActivation, previousActivationID: nil,
                                                             instanceID: instance.id, expectedRevision: instance.revision)
        let oldFingerprint = try await generations.dataFingerprint(oldData.id)
        let targetRelease = makeRelease(version: toVersion)
        let transactionID = UpdateTransactionID(UUID().uuidString)
        var machine = UpdateStateMachine()
        var backupID: BackupID?

        func record(_ phase: UpdatePhase, _ detail: String, current: ActivationID? = oldActivation.id,
                    target: ActivationID? = nil, data: DataGenerationID? = nil) throws {
            _ = try machine.transition(to: phase)
            writer.emit(UpdatePhaseEvent(phase: phase.serializedName, detail: detail, transactionID: transactionID,
                                         currentActivationID: current, targetActivationID: target,
                                         dataGenerationID: data, backupID: backupID,
                                         stagingInstallCount: machine.stagingInstallCount),
                        event: "update-phase", testId: "T24")
        }

        try record(.checking, "Resolve the exact target without changing current")
        try record(.updateAvailable(targetRelease.prepared.candidate), "Target candidate fixed from protocol values")
        try record(.downloading(targetRelease.prepared.candidate), "Verify immutable target artifacts")
        try record(.verifying(targetRelease.prepared.candidate), "SRI, family, Node, and script inventory checks")
        try record(.stagingInstall(targetRelease.prepared), "Stage the target runtime once")
        try record(.ready(targetRelease), "Background installation stops at READY")
        try record(.preflight(targetRelease), "Task evidence remains unknown")
        if scenario == "task-unknown" {
            try record(.deferred(.taskStateUnknown), "Automatic activation deferred because task state is unknown")
            let summary = UpdateSummary(status: "DEFERRED", scenario: scenario, fixture: true,
                                        fromVersion: fromVersion.description, toVersion: toVersion.description,
                                        finalPhase: machine.phase.serializedName, currentActivationID: oldActivation.id,
                                        previousActivationID: nil, backupID: nil, oldDataFingerprint: oldFingerprint,
                                        oldDataUnchanged: true, newDataRetained: false, newDataCanarySHA256: nil,
                                        stagingInstallCount: machine.stagingInstallCount,
                                        phases: machine.history.map(\.serializedName))
            writer.emit(summary, event: "update-summary")
            return 0
        }
        writer.emit(UpdateConfirmation(confirmsStopInstance: true, acknowledgesTaskStateUnknown: true,
                                       acknowledgesDataMigration: true, acknowledgesRollbackLimits: true,
                                       taskState: "unknown", raceProtectionClaimed: false),
                    event: "update-confirmation", testId: "T21")
        try record(.stopping(StopRequest(reason: .update, requestedAt: Date(), gracePeriod: .seconds(10))),
                   "Synthetic stopped-writer boundary; no live process is claimed")

        if fault == "backup" {
            let intendedBackup = BackupID(UUID().uuidString)
            backupID = intendedBackup
            try record(.backingUp(intendedBackup), "Inject missing backup source before switching")
            do {
                let backups = BackupManager(root: managerRoot, instanceStore: instanceStore, generationStore: generationStore,
                                            cloner: DataGenerationCloner(root: managerRoot, generationStore: generationStore),
                                            keychain: MemoryKeychain())
                _ = try await backups.create(instanceID: instance.id, kind: .preUpdate(transactionID), scope: [.attachments])
                throw SmokeError("update.backup_fault_not_triggered", "The backup fault did not reject the missing source.")
            } catch {
                _ = try machine.transition(to: .ready(targetRelease))
                writer.emit(UpdatePhaseEvent(phase: machine.phase.serializedName, detail: "Backup failed before current switch",
                                             transactionID: transactionID, currentActivationID: oldActivation.id,
                                             targetActivationID: nil, dataGenerationID: nil, backupID: intendedBackup,
                                             stagingInstallCount: machine.stagingInstallCount),
                            event: "update-phase", status: "FAIL", testId: "T28")
                throw SmokeError("update.backup_failed", "The injected backup failure preserved the old current activation.")
            }
        }

        let backups = BackupManager(root: managerRoot, instanceStore: instanceStore, generationStore: generationStore,
                                    cloner: DataGenerationCloner(root: managerRoot, generationStore: generationStore),
                                    keychain: MemoryKeychain())
        let backup = try await backups.create(instanceID: instance.id, kind: .preUpdate(transactionID),
                                              scope: [.dshHome, .managerMetadata])
        _ = try await backups.verify(backup.id)
        backupID = backup.id
        try record(.backingUp(backup.id), "Encrypted backup completed and verified")

        let preparer = DataGenerationPreparer(generations: generations)
        let prepared = try await preparer.prepare(instanceID: instance.id, runtimeGenerationID: targetRuntime.id,
                                                  sourceDataGenerationID: oldData.id)
        try record(.preparingData(old: oldData.id, new: prepared.data.id),
                   "New data generation cloned; old data remains immutable", data: prepared.data.id)
        let canaryURL = prepared.data.dshHome.url.appendingPathComponent("new-version.canary")
        try Data("new-generation:\(UUID().uuidString)".utf8).write(to: canaryURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: canaryURL.path)
        let canaryHash = try FileHasher.sha256(canaryURL)
        try record(.smokeTesting(prepared.activation.id), "Synthetic version/help/data smoke passed",
                   target: prepared.activation.id, data: prepared.data.id)

        let switcher = ActivationSwitcher(generations: generations, instances: instanceStore)
        try record(.switching(old: oldActivation.id, new: prepared.activation.id),
                   "Atomically replace the unique current activation", current: oldActivation.id,
                   target: prepared.activation.id, data: prepared.data.id)
        let switchOutcome = try await switcher.switchTo(prepared.activation, expectedCurrent: oldActivation.id,
                                                        instanceID: instance.id, expectedRevision: currentInstance.revision)
        guard case .switched(let updated) = switchOutcome else {
            throw SmokeError("update.switch_failed", "The target activation was not switched.")
        }
        currentInstance = updated
        try record(.restarting(prepared.activation.id), "Synthetic target restart boundary",
                   current: prepared.activation.id, target: prepared.activation.id, data: prepared.data.id)
        try record(.healthObserving(prepared.activation.id), "Observe target health evidence",
                   current: prepared.activation.id, target: prepared.activation.id, data: prepared.data.id)

        let shouldRollback = scenario == "rollback" || fault == "health"
        if shouldRollback {
            let plan = RollbackPlan(oldActivationID: oldActivation.id, newActivationID: prepared.activation.id,
                                    retainedDataGenerationID: prepared.data.id, backupID: backup.id,
                                    reason: fault == "health" ? "injected_health_failure" : "explicit_rollback_demo")
            try record(.rollingBack(plan), "Restore old activation and retain new data",
                       current: prepared.activation.id, target: oldActivation.id, data: prepared.data.id)
            let restoreOutcome = try await switcher.restore(oldActivation, expectedCurrent: prepared.activation.id,
                                                            instanceID: instance.id, expectedRevision: currentInstance.revision)
            guard case .switched(let restored) = restoreOutcome else {
                throw SmokeError("update.rollback_failed", "The old activation was not restored.")
            }
            currentInstance = restored
            try record(.committed(oldActivation.id, .restoredPrevious), "Rollback committed; new data retained",
                       current: oldActivation.id, target: oldActivation.id, data: prepared.data.id)
        } else {
            try record(.committed(prepared.activation.id, .updated), "Update committed after synthetic health observation",
                       current: prepared.activation.id, target: prepared.activation.id, data: prepared.data.id)
        }

        let finalCurrent = try await generations.currentActivation(instanceID: instance.id)
        let finalPrevious = try await generations.previousActivation(instanceID: instance.id)
        let oldAfter = try await generations.dataFingerprint(oldData.id)
        let newRetained = FileManager.default.fileExists(atPath: canaryURL.path)
        let expectedCurrent = shouldRollback ? oldActivation.id : prepared.activation.id
        guard finalCurrent?.id == expectedCurrent, oldAfter == oldFingerprint, newRetained,
              machine.stagingInstallCount == 1 else {
            throw SmokeError("update.invariant_failed", "The update demonstration violated a generation or rollback invariant.")
        }
        let summary = UpdateSummary(status: "PASS", scenario: shouldRollback ? "rollback" : "commit", fixture: true,
                                    fromVersion: fromVersion.description, toVersion: toVersion.description,
                                    finalPhase: machine.phase.serializedName, currentActivationID: finalCurrent?.id,
                                    previousActivationID: finalPrevious?.id, backupID: backup.id,
                                    oldDataFingerprint: oldAfter, oldDataUnchanged: oldAfter == oldFingerprint,
                                    newDataRetained: newRetained, newDataCanarySHA256: canaryHash,
                                    stagingInstallCount: machine.stagingInstallCount,
                                    phases: machine.history.map(\.serializedName))
        writer.emit(summary, event: "update-summary", testId: shouldRollback ? "T49" : "T24")
        try writer.throwIfFailed()
        return 0
    }

    private static func makeRelease(version: SemanticVersion) -> ResolvedRelease {
        let payload = Data(("fixture-release:" + version.description).utf8)
        let integrity = "sha512-" + Data(SHA512.hash(data: payload)).base64EncodedString()
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let now = Date()
        let candidate = RegistryCandidate(
            packageName: RegistryConfiguration.dshPackageName, channel: .exact(version), version: version,
            registry: RegistryProvenance(packumentURL: RegistryConfiguration.officialPackumentURL,
                                         tarballURL: RegistryConfiguration.officialPackumentURL.deletingLastPathComponent()
                                            .appendingPathComponent("fixture-" + sha + ".tgz"),
                                         integrity: integrity, shasum: String(sha.prefix(40)), fetchedAt: now, source: .official),
            engines: EngineRequirements(nodeRange: ">=18.0.0 <19.0.0"),
            platform: PlatformRequirements(os: "darwin", architectures: ["arm64"], libc: nil),
            declaredFamilyVersion: version, resolvedAt: now)
        let lockfile = LockfileDescriptor(
            lockfileHash: sha, nodeVersion: SemanticVersion(major: 18, minor: 0, patch: 0), nodeABI: "108",
            npmVersion: SemanticVersion(major: 10, minor: 0, patch: 0),
            dependencies: [LockfileDependency(name: candidate.packageName, version: version, integrity: integrity)],
            optionalDependencySetHash: sha, scriptSetHash: sha, generatedAt: now)
        let prepared = PreparedRelease(candidate: candidate, lockfile: lockfile, familyVersion: version,
                                       optionalDependencySetHash: sha, lifecycleScripts: [], upgradeGuideEntries: [],
                                       compatibility: CompatibilityReport(isCompatible: true, requiresBackup: true,
                                                                          hasIrreversibleMigrations: false, issues: [],
                                                                          evaluatedAt: now),
                                       preparedAt: now)
        return ResolvedRelease(prepared: prepared, installKey: InstallCacheKey("fixture-" + sha), generationManifestHash: sha)
    }

    private static func makeRuntime(version: SemanticVersion, managerRoot: AbsolutePath,
                                    instanceID: InstanceID) async throws -> RuntimeGeneration {
        let id = RuntimeGenerationID(UUID().uuidString)
        let directory = managerRoot.appending("generations")!.appending(id.rawValue)!
        let prefix = directory.appending("prefix")!
        try makePrivateDirectory(prefix)
        let cli = prefix.url.appendingPathComponent("cli.js")
        try Data(("// synthetic fixture " + version.description).utf8).write(to: cli, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cli.path)
        let release = makeRelease(version: version)
        let nodeDirectory = managerRoot.appending("runtimes")!.appending("node")!.appending(id.rawValue)!
        try makePrivateDirectory(nodeDirectory)
        let node = NodeRuntimeIdentity(id: NodeRuntimeID(UUID().uuidString),
                                       version: SemanticVersion(major: 18, minor: 0, patch: 0), abi: "108",
                                       os: "macos", arch: "arm64", downloadURL: NodeReleaseIndexConfiguration.officialIndexURL,
                                       sha256: SHA256.hash(data: Data(version.description.utf8)).map { String(format: "%02x", $0) }.joined(),
                                       signatureStatus: .adHocSigned, directory: nodeDirectory)
        let generation = RuntimeGeneration(id: id, instanceID: instanceID, release: release, node: node,
                                           installKey: release.installKey, directory: directory, manifestHash: "",
                                           state: .staging, createdAt: Date())
        let instanceStore = InstanceStore(root: managerRoot)
        return try await GenerationStore(root: managerRoot, instanceStore: instanceStore).publishRuntime(generation)
    }

    private static func makeInitialData(managerRoot: AbsolutePath, instanceStore: InstanceStore,
                                        instanceID: InstanceID) async throws -> DataGeneration {
        let id = DataGenerationID(UUID().uuidString)
        let directory = managerRoot.appending("data-generations")!.appending(id.rawValue)!
        let dshHome = directory.appending("dsh-home")!
        let agentsHome = directory.appending("agents-home")!
        try makePrivateDirectory(dshHome)
        try makePrivateDirectory(agentsHome)
        try Data("old-session:\(UUID().uuidString)".utf8).write(to: dshHome.url.appendingPathComponent("session.canary"), options: .atomic)
        try Data("old-agent:\(UUID().uuidString)".utf8).write(to: agentsHome.url.appendingPathComponent("agent.canary"), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dshHome.url.appendingPathComponent("session.canary").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: agentsHome.url.appendingPathComponent("agent.canary").path)
        let generation = DataGeneration(id: id, instanceID: instanceID, parentID: nil, directory: directory,
                                        dshHome: dshHome, agentsHome: agentsHome, manifestHash: "",
                                        state: .preparing, createdAt: Date())
        return try await GenerationStore(root: managerRoot, instanceStore: instanceStore).publishData(generation)
    }

    private static func inputVersion(_ path: String?, role: String) throws -> SemanticVersion? {
        guard let path else { return nil }
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        if let generation = try? JSONDecoder().decode(RuntimeGeneration.self, from: data) {
            return generation.release.prepared.candidate.version
        }
        if let manifest = try? JSONDecoder().decode(RuntimeGenerationManifest.self, from: data) {
            return manifest.generation.release.prepared.candidate.version
        }
        if let release = try? JSONDecoder().decode(ResolvedRelease.self, from: data) {
            return release.prepared.candidate.version
        }
        if let candidate = try? JSONDecoder().decode(RegistryCandidate.self, from: data) {
            return candidate.version
        }
        throw SmokeError("update.\(role)_input_invalid", "The --\(role) input is not a supported generation or release JSON value.", exitCode: 2)
    }

    private static func makePrivateDirectory(_ path: AbsolutePath) throws {
        try FileManager.default.createDirectory(at: path.url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.url.path)
    }
}

private struct UpdatePhaseEvent: Encodable {
    let phase: String
    let detail: String
    let transactionID: UpdateTransactionID
    let currentActivationID: ActivationID?
    let targetActivationID: ActivationID?
    let dataGenerationID: DataGenerationID?
    let backupID: BackupID?
    let stagingInstallCount: Int
}

private struct UpdateConfirmation: Encodable {
    let confirmsStopInstance: Bool
    let acknowledgesTaskStateUnknown: Bool
    let acknowledgesDataMigration: Bool
    let acknowledgesRollbackLimits: Bool
    let taskState: String
    let raceProtectionClaimed: Bool
}

private struct UpdateSummary: Encodable {
    let status: String
    let scenario: String
    let fixture: Bool
    let fromVersion: String
    let toVersion: String
    let finalPhase: String
    let currentActivationID: ActivationID?
    let previousActivationID: ActivationID?
    let backupID: BackupID?
    let oldDataFingerprint: String
    let oldDataUnchanged: Bool
    let newDataRetained: Bool
    let newDataCanarySHA256: String?
    let stagingInstallCount: Int
    let phases: [String]
}
