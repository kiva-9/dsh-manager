import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class RestoreCoordinatorTests: XCTestCase {
    func testRestoreCreatesNewDataGenerationAndCommitsActivation() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let backup = WS06Fixtures.backup(root: harness.root)
        await harness.backups.seed(backup)

        let report = try await harness.makeRestoreCoordinator().restore(backupID: backup.id,
                                                                        targetInstanceID: harness.instance.id)
        XCTAssertEqual(report.outcome, .committed)
        XCTAssertNotNil(report.resultingActivationID)
        XCTAssertNotNil(report.preRestoreBackupID)
        XCTAssertEqual(report.restore.activationID, report.resultingActivationID)
        XCTAssertTrue(report.restore.versionReadable)
        XCTAssertTrue(report.restore.smokePassed)
        XCTAssertTrue(report.restore.permissionsValidated)
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(current?.id, report.resultingActivationID)
        let retained = await harness.generations.containsData(report.retainedDataGenerationID)
        let restoreCalls = await harness.backups.restoreCalls
        XCTAssertTrue(retained)
        XCTAssertEqual(restoreCalls, 1)
    }

    func testFailedRestoreHealthRollsBackAndRetainsRestoredCopy() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let backup = WS06Fixtures.backup(root: harness.root)
        await harness.backups.seed(backup)
        await harness.health.setHealthyOnly(harness.oldActivation.id)

        let report = try await harness.makeRestoreCoordinator().restore(backupID: backup.id,
                                                                        targetInstanceID: harness.instance.id)
        XCTAssertEqual(report.outcome, .restoredPrevious)
        XCTAssertEqual(report.resultingActivationID, harness.oldActivation.id)
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        let retained = await harness.generations.containsData(report.retainedDataGenerationID)
        XCTAssertEqual(current?.id, harness.oldActivation.id)
        XCTAssertTrue(retained)
    }

    func testMaintenancePortReportsFailedRestoreAfterReturningToOriginalActivation() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let backup = WS06Fixtures.backup(root: harness.root)
        await harness.backups.seed(backup)
        await harness.health.setHealthyOnly(harness.oldActivation.id)

        let maintenance: any BackupManaging = harness.makeRestoreCoordinator()
        do {
            _ = try await maintenance.restore(backup.id, options: RestoreOptions(targetInstanceID: harness.instance.id))
            XCTFail("A rejected restore must stay visible to the user.")
        } catch let error as BackupError {
            XCTAssertEqual(error.code, "restore.reverted")
        }
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        let process = await harness.supervisor.handle(for: harness.instance.id)
        XCTAssertEqual(current?.id, harness.oldActivation.id)
        XCTAssertEqual(process?.activationID, harness.oldActivation.id)
        let observed = await harness.health.observations
        XCTAssertEqual(observed.count, 2)
        XCTAssertEqual(observed.last, harness.oldActivation.id)
    }

    func testMaintenancePortRefusesRunningWriterAndForeignBackupBeforeCopy() async throws {
        let harness = try await WS06Harness(running: true)
        defer { harness.cleanup() }
        let foreign = WS06Fixtures.backup(instanceID: "other", root: harness.root)
        await harness.backups.seed(foreign)
        let maintenance: any BackupManaging = harness.makeRestoreCoordinator()
        let options = RestoreOptions(targetInstanceID: harness.instance.id)
        do {
            _ = try await maintenance.restore(foreign.id, options: options)
            XCTFail("A running writer requires the operator to stop it.")
        } catch let error as BackupError { XCTAssertEqual(error.code, "restore.instance_running") }
        let stops = await harness.supervisor.stopCalls
        XCTAssertEqual(stops, 0)
        _ = try await harness.supervisor.stop(instanceID: harness.instance.id, policy: .graceful(timeout: .seconds(10)))
        do {
            _ = try await maintenance.restore(foreign.id, options: options)
            XCTFail("An in-place restore must not switch another instance.")
        } catch let error as BackupError { XCTAssertEqual(error.code, "restore.instance_mismatch") }
        let copies = await harness.backups.restoreCalls
        XCTAssertEqual(copies, 0)
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(current?.id, harness.oldActivation.id)
    }

    func testUnknownRestoreSwitchThrowsRecoveryRequired() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let backup = WS06Fixtures.backup(root: harness.root)
        await harness.backups.seed(backup)
        await harness.generations.setSwitchMode(.unknown)

        do {
            _ = try await harness.makeRestoreCoordinator().restore(backupID: backup.id,
                                                                    targetInstanceID: harness.instance.id)
            XCTFail("Unknown switch should require recovery")
        } catch let error as RecoveryRequiredError {
            if case .switchOutcomeUnknown = error.reason {} else { XCTFail("Expected switchOutcomeUnknown") }
        }
    }
    func testInterruptedRestoreRechecksForeignIdentityAndLaterCommitsHealthyAdoptedTarget() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let restored = WS06Fixtures.data(id: "restored-data", instanceID: harness.instance.id, root: harness.root)
        await harness.generations.seed(data: restored)
        let target = try await harness.generations.publishActivation(instanceID: harness.instance.id, runtimeGenerationID: harness.oldRuntime.id,
                                                                     dataGenerationID: restored.id, id: "restored-activation")
        _ = try await harness.generations.activate(target, previousActivationID: harness.oldActivation.id,
                                                   instanceID: harness.instance.id, expectedRevision: harness.instance.revision)
        let id = UpdateTransactionID("interrupted")
        let directory = harness.root.appending(relative: RelativePath("instances/instance/updates/interrupted")!)
        let phase = UpdatePhase.switching(old: harness.oldActivation.id, new: target.id)
        let original = UpdateTransaction(id: id, instanceID: harness.instance.id, fromActivationID: harness.oldActivation.id,
                                         wasRunningBeforeStop: false, target: harness.oldRuntime.release.prepared,
                                         targetGenerationID: target.runtimeGenerationID, targetDataGenerationID: target.dataGenerationID,
                                         targetActivationID: target.id, phase: phase, backupID: "pre-restore", restoredBackupID: "selected",
                                         journalPath: directory.appending("journal.jsonl")!,
                                         progress: TransactionProgress(currentStep: phase.serializedName), confirmation: nil,
                                         createdAt: Date(), updatedAt: Date(), completedAt: nil)
        try await StorageUpdateJournal(directory: directory, transactionID: id, instanceID: harness.instance.id).saveState(original)
        await harness.supervisor.seed(WS06Fixtures.process(harness.oldActivation, runtime: harness.oldRuntime, data: harness.oldData))
        let archive = StorageUpdateTransactionArchive(root: harness.root)
        func freshRecovery() -> RecoveryCoordinator {
            RecoveryCoordinator(archive: archive, instances: harness.instances, generations: harness.generations,
                                supervisor: harness.supervisor, backups: harness.backups, installer: harness.installer,
                                health: harness.health, evidence: harness.evidence, switcher: harness.makeSwitcher(),
                                rollbackService: harness.makeRollback(), restoreCoordinator: harness.makeRestoreCoordinator())
        }
        let refused = try await freshRecovery().recoverInterruptedTransactions()
        let pending = try await archive.activeTransactions()
        let stops = await harness.supervisor.stopCalls
        XCTAssertEqual(refused.first?.outcome, .recoveryRequired)
        XCTAssertEqual(pending.first?.id, id)
        XCTAssertEqual(stops, 0)

        await harness.supervisor.seed(WS06Fixtures.process(target, runtime: harness.oldRuntime, data: restored))
        let resumed = try await freshRecovery().recoverInterruptedTransactions()
        let saved = try await archive.transaction(id: id)
        let health = await harness.health.observations
        let remaining = try await archive.activeTransactions()
        XCTAssertEqual(resumed.first?.outcome, .committed)
        XCTAssertEqual(saved?.phase, .committed(target.id, .updated))
        XCTAssertEqual(health, [target.id])
        XCTAssertTrue(remaining.isEmpty)

        _ = try await harness.supervisor.stop(instanceID: harness.instance.id, policy: .graceful(timeout: .seconds(10)))
        let third = try await harness.generations.publishActivation(instanceID: harness.instance.id, runtimeGenerationID: harness.oldRuntime.id,
                                                                    dataGenerationID: restored.id, id: "other-confirmed-activation")
        let currentInstance = try await harness.instances.instance(id: harness.instance.id)
        let revision = try XCTUnwrap(currentInstance).revision
        _ = try await harness.generations.activate(third, previousActivationID: target.id, instanceID: harness.instance.id, expectedRevision: revision)
        try await StorageUpdateJournal(directory: directory, transactionID: id, instanceID: harness.instance.id).saveState(original)
        let unresolved = try await freshRecovery().recoverInterruptedTransactions()
        XCTAssertEqual(unresolved.first?.outcome, .recoveryRequired)
        let backup = WS06Fixtures.backup(root: harness.root)
        await harness.backups.seed(backup)
        let result = try await harness.makeRestoreCoordinator().restore(backup.id, options: RestoreOptions(targetInstanceID: harness.instance.id))
        let superseded = try await archive.transaction(id: id)
        XCTAssertEqual(superseded?.phase, .idle)
        let finalActivation = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(finalActivation?.id, result.activationID)
    }

}
