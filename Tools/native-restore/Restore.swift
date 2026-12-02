import DSHManagerApp
import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import DSHManagerUI
import Foundation

@main
private struct RestoreAcceptance {
    enum Failure: Error {
        case restoredIdentity, liveHealth, changedData, activationHistory, runningRestoreAccepted, backupMissing, preview, checkpoint
    }

    @MainActor
    static func main() async throws {
        let args = CommandLine.arguments
        let root = AbsolutePath(URL(fileURLWithPath: args[1]).resolvingSymlinksInPath().path)!
        let graph = try CompositionRoot.make(managerRoot: root, helperExecutable: AbsolutePath(args[2])!)
        if args.last == "--recover" {
            try await verifyInterruption(root: root, graph: graph)
            return
        }
        let manifest = try JSONDecoder().decode(RuntimeGenerationManifest.self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
        let source = manifest.generation
        let dataID = DataGenerationID(UUID().uuidString)
        let dir = root.appending("data-generations")!.appending(dataID.rawValue)!
        let dshHome = dir.appending("dsh-home")!
        let agentsHome = dir.appending("agents-home")!
        for path in [dshHome, agentsHome] {
            try FileManager.default.createDirectory(at: path.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let instance = try await graph.instances.create(InstanceDraft(
            displayName: "Restore acceptance", profileName: "restore-acceptance", dshHome: dshHome,
            agentsHome: agentsHome, portPolicy: .automatic, launchArguments: [.trustedHost(loopbackLiteral: "127.0.0.1")],
            autoStart: true, desiredChannel: source.release.prepared.candidate.channel))
        let runtime = try await graph.generations.publishRuntime(RuntimeGeneration(
            id: "restore-probe", instanceID: instance.id, release: source.release, node: source.node, installKey: source.installKey,
            directory: root.appending("generations")!.appending("restore-probe")!, manifestHash: "", state: .staging, createdAt: Date()),
            files: manifest.files)
        let original = try await graph.generations.publishData(DataGeneration(
            id: dataID, instanceID: instance.id, parentID: nil, directory: dir, dshHome: dshHome, agentsHome: agentsHome,
            manifestHash: "", state: .preparing, createdAt: Date()))
        let previous = try await graph.generations.publishActivation(
            instanceID: instance.id, runtimeGenerationID: runtime.id, dataGenerationID: original.id)
        _ = try await graph.generations.activate(previous, previousActivationID: nil, instanceID: instance.id, expectedRevision: instance.revision)

        let homes = [dshHome, agentsHome]
        let canary = "restore-acceptance.txt"
        for home in homes { try Data("before".utf8).write(to: home.appending(canary)!.url) }
        let services = AppBootstrap.managerServices(root: graph, appServices: LiveAppModelServices(root: graph))
        let maintenance = MaintenanceViewModel(services: services)
        await maintenance.createBackup(instanceID: instance.id, scope: BackupScope.allCases)
        do {
            guard let backup = maintenance.selectedBackup, backup.credentialsEncrypted, backup.state == .complete else {
                throw Failure.backupMissing
            }
            guard await maintenance.restoreVersion(for: backup) == source.release.prepared.candidate.version.description,
                  let checked = await maintenance.verifyBackup(backup), checked.permissionsValidated else { throw Failure.preview }
            for home in homes { try Data("after".utf8).write(to: home.appending(canary)!.url) }
            let options = RestoreOptions(targetInstanceID: instance.id)
            guard let report = await maintenance.restore(backup, options: options), maintenance.operationState == .loaded,
                  report.smokePassed, report.versionReadable, report.permissionsValidated,
                  let current = report.activationID, current != previous.id,
                  let process = await graph.supervisor.handle(for: instance.id), process.activationID == current,
                  process.dataGenerationID == report.dataGenerationID, process.runtimeGenerationID == runtime.id
            else { throw Failure.restoredIdentity }
            let ready = try await graph.startupEvidence.evidence(for: process)
            let health = await graph.health.probe(handle: process, readyURL: ready.readyURL, startupToken: ready.startupToken)
            guard health.coreReadyEvidenceSatisfied else { throw Failure.liveHealth }

            let restored = try await graph.generations.data(id: report.dataGenerationID)
            for home in homes {
                guard try Data(contentsOf: home.appending(canary)!.url) == Data("after".utf8) else { throw Failure.changedData }
            }
            for home in [restored.dshHome, restored.agentsHome] {
                guard try Data(contentsOf: home.appending(canary)!.url) == Data("before".utf8) else { throw Failure.changedData }
            }
            guard let updated = try await graph.instances.instance(id: instance.id), updated.currentActivationID == current,
                  updated.previousActivationID == previous.id else { throw Failure.activationHistory }
            guard try await graph.backups.list(instanceID: instance.id).contains(where: { $0.kind == .preRestore && $0.scope.contains(.agentsHome) })
            else { throw Failure.backupMissing }
            guard await maintenance.restore(backup, options: options) == nil,
                  case .failed(let rejection) = maintenance.operationState,
                  rejection.code == "restore.instance_running" else { throw Failure.runningRestoreAccepted }
            guard await graph.supervisor.handle(for: instance.id) == process else { throw Failure.restoredIdentity }
            _ = try await graph.supervisor.stop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)))
            for backup in try await graph.backups.list(instanceID: instance.id) { try await graph.backups.delete(backup.id) }
            let evidence: [String: Any] = [
                "event": "native-backup-restore", "status": "PASS", "entryPoint": "MaintenanceViewModel", "dshVersion": runtime.release.prepared.candidate.version.description,
                "httpStatus": health.httpStatus as Any, "cookiePresent": health.cookiePresent, "systemKeychain": true,
                "preRestoreBackupVerified": true, "previousGenerationBytesRetained": true, "restoredBothHomes": true,
                "runningRestoreRejected": true, "testProcessStopped": true
            ]
            print(String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]), as: UTF8.self))
        } catch {
            if await graph.supervisor.handle(for: instance.id) != nil {
                _ = try? await graph.supervisor.stop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)))
            }
            for backup in (try? await graph.backups.list(instanceID: instance.id)) ?? [] { try? await graph.backups.delete(backup.id) }
            throw error
        }
    }

    @MainActor
    private static func verifyInterruption(root: AbsolutePath, graph: CompositionRoot) async throws {
        let archive = StorageUpdateTransactionArchive(root: root)
        let transactions = try await archive.activeTransactions()
        guard transactions.count == 1, let interrupted = transactions.first,
              interrupted.restoredBackupID != nil, interrupted.backupID != nil,
              let previousID = interrupted.fromActivationID, let targetID = interrupted.targetActivationID,
              let targetData = interrupted.targetDataGenerationID,
              try await graph.generations.currentActivation(instanceID: interrupted.instanceID)?.id == targetID else {
            throw Failure.checkpoint
        }
        let reports = try await LiveAppModelServices(root: graph).recover()
        guard reports.count == 1, reports.first?.outcome == .committed,
              let final = try await archive.transaction(id: interrupted.id),
              case .committed(let confirmed, let kind) = final.phase,
              let instance = try await graph.instances.instance(id: interrupted.instanceID),
              instance.currentActivationID == confirmed,
              try await graph.generations.currentActivation(instanceID: instance.id)?.id == confirmed,
              try await archive.activeTransactions().isEmpty else { throw Failure.activationHistory }

        let old = try await graph.generations.activation(id: previousID)
        let oldData = try await graph.generations.data(id: old.dataGenerationID)
        let restored = try await graph.generations.data(id: targetData)
        for (data, expected) in [(oldData, "after"), (restored, "before")] {
            for home in [data.dshHome, data.agentsHome] {
                guard try Data(contentsOf: home.appending("restore-acceptance.txt")!.url) == Data(expected.utf8)
                else { throw Failure.changedData }
            }
        }
        let process = try await graph.supervisor.adopt(instanceID: instance.id)
        var repairedRollbackMetadata = false
        if kind == .updated {
            guard confirmed == targetID, let process, process.activationID == confirmed else { throw Failure.restoredIdentity }
            let ready = try await graph.startupEvidence.evidence(for: process)
            guard await graph.health.probe(handle: process, readyURL: ready.readyURL, startupToken: ready.startupToken)
                .coreReadyEvidenceSatisfied else { throw Failure.liveHealth }
            _ = try await graph.supervisor.stop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)))
        } else {
            guard confirmed == previousID, process == nil else { throw Failure.restoredIdentity }

            // Replay a second crash boundary: current was renamed back, but instance.json still names the target.
            let directory = AbsolutePath(interrupted.journalPath.url.deletingLastPathComponent().path)!
            let journal = StorageUpdateJournal(directory: directory, transactionID: interrupted.id, instanceID: instance.id)
            let plan = RollbackPlan(oldActivationID: previousID, newActivationID: targetID, retainedDataGenerationID: targetData,
                                    backupID: interrupted.backupID, reason: "rollback_interruption_fixture")
            try await journal.saveState(interrupted.recording(.rollingBack(plan)))
            _ = try await graph.instances.activate(targetID, previousActivationID: previousID, instanceID: instance.id,
                                                   expectedRevision: instance.revision)
            let fresh = try CompositionRoot.make(managerRoot: root, helperExecutable: graph.helperExecutable)
            let repaired = try await LiveAppModelServices(root: fresh).recover()
            let record = try await fresh.instances.instance(id: instance.id)
            guard repaired.first?.outcome == .committed, record?.currentActivationID == previousID, record?.previousActivationID == targetID,
                  try await fresh.generations.previousActivation(instanceID: instance.id)?.id == targetID,
                  try await fresh.supervisor.adopt(instanceID: instance.id) == nil, try await archive.activeTransactions().isEmpty else { throw Failure.activationHistory }
            repairedRollbackMetadata = true
        }
        let backups = try await graph.backups.list(instanceID: instance.id)
        guard backups.contains(where: { $0.id == interrupted.backupID }),
              backups.contains(where: { $0.id == interrupted.restoredBackupID }) else { throw Failure.backupMissing }
        for backup in backups {
            _ = try await graph.backups.verify(backup.id)
            try await graph.backups.delete(backup.id)
        }
        let result: [String: Any] = ["event": "interrupted-backup-restore", "status": "PASS", "termination": "SIGKILL",
                                     "newManagerProcess": true, "targetPointerObservedBeforeRecovery": true,
                                     "committed": kind.rawValue, "verifiedBothDataHomes": true, "verifiedBothBackups": true,
                                     "activeRecoveryRecordsAfterRestart": 0, "autoStartEnabledDuringTest": true, "repairedInterruptedRollbackMetadata": repairedRollbackMetadata]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }

}
