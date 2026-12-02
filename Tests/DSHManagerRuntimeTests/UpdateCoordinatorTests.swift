import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class UpdateCoordinatorTests: XCTestCase {
    func testAutomaticPrepareStopsAtReadyAndStagesOnce() async throws {
        let harness = try await WS06Harness()
        defer { harness.cleanup() }
        let coordinator = harness.makeCoordinator()

        _ = try await coordinator.check(instanceID: harness.instance.id, channel: .exact(harness.candidate.version), forceRefresh: false)
        let transaction = try await harness.prepare(coordinator)
        XCTAssertEqual(transaction.phase.serializedName, "READY")
        let stageCalls = await harness.installer.stageCalls
        let stopCalls = await harness.supervisor.stopCalls
        let backupCalls = await harness.backups.createCalls
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(stageCalls, 1)
        XCTAssertEqual(stopCalls, 0)
        XCTAssertEqual(backupCalls, 0)
        XCTAssertEqual(current?.id, harness.oldActivation.id)

        let history = await coordinator.phaseHistory(for: transaction.id)
        XCTAssertEqual(WS06Fixtures.names(history), [
            "CHECKING", "UPDATE_AVAILABLE", "DOWNLOADING", "VERIFYING",
            "STAGING_INSTALL", "READY"
        ])

        let repeated = try await coordinator.prepare(instanceID: harness.instance.id, target: harness.candidate)
        let repeatedStageCalls = await harness.installer.stageCalls
        XCTAssertEqual(repeated.id, transaction.id)
        XCTAssertEqual(repeatedStageCalls, 1)
    }

    func testRestoringABackupInvalidatesReadyWithoutStoppingTheRestoredProcess() async throws {
        for attemptOldInstall in [true, false] {
            let harness = try await WS06Harness()
            defer { harness.cleanup() }
            let coordinator = harness.makeCoordinator()
            let ready = try await harness.prepare(coordinator)
            _ = try await harness.supervisor.stop(instanceID: harness.instance.id, policy: .graceful(timeout: .seconds(10)))
            let backup = WS06Fixtures.backup(root: harness.root)
            await harness.backups.seed(backup)
            let restored = try await harness.makeRestoreCoordinator().restore(backup.id, options: RestoreOptions(targetInstanceID: harness.instance.id))
            let launch = await harness.supervisor.handle(for: harness.instance.id)
            XCTAssertEqual(launch?.activationID, restored.activationID)
            XCTAssertNotEqual(ready.fromActivationID, restored.activationID)

            if attemptOldInstall {
                do {
                    _ = try await coordinator.install(ready.id, confirmation: WS06Fixtures.confirmation())
                    XCTFail("A READY confirmation for a former activation must expire before stop.")
                } catch let error as UpdateOperationError {
                    XCTAssertEqual(error.code, "update.source_changed")
                }
            }
            let next = try await coordinator.prepare(instanceID: harness.instance.id, target: harness.candidate)
            let oldJournal = try await coordinator.journalEntries(for: ready.id)
            XCTAssertEqual(oldJournal.last(where: { $0.kind == .phase })?.phase?.serializedName, "IDLE")
            XCTAssertNotEqual(next.id, ready.id)
            XCTAssertEqual(next.fromActivationID, restored.activationID)
            XCTAssertEqual(next.phase.serializedName, "READY")
            let stopCalls = await harness.supervisor.stopCalls
            let currentLaunch = await harness.supervisor.handle(for: harness.instance.id)
            XCTAssertEqual(stopCalls, 1, "Only the original, explicit stop may run.")
            XCTAssertEqual(currentLaunch, launch)
        }
    }

    func testInstallRequiresConfirmationAndCommitsWithNewDataGeneration() async throws {
        let harness = try await WS06Harness()
        defer { harness.cleanup() }
        let coordinator = harness.makeCoordinator()
        let prepared = try await harness.prepare(coordinator)

        let deferred = try await coordinator.install(prepared.id, confirmation: .init(
            confirmsStopInstance: false,
            acknowledgesTaskStateUnknown: false,
            acknowledgesDataMigration: false,
            acknowledgesRollbackLimits: false,
            confirmedAt: Date()
        ))
        XCTAssertEqual(deferred.phase.serializedName, "DEFERRED")
        if case .deferred(.taskStateUnknown) = deferred.phase {} else { XCTFail("Expected taskStateUnknown defer") }
        let stopsBeforeConfirmation = await harness.supervisor.stopCalls
        XCTAssertEqual(stopsBeforeConfirmation, 0)

        let committed = try await coordinator.install(prepared.id, confirmation: WS06Fixtures.confirmation())
        XCTAssertEqual(committed.phase.serializedName, "COMMITTED")
        if case .committed(let activationID, .updated) = committed.phase {
            XCTAssertNotEqual(activationID, harness.oldActivation.id)
        } else {
            XCTFail("Expected updated commit")
        }
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(current?.id, committed.targetActivationID)
        let oldFingerprint = try await harness.generations.dataFingerprint(harness.oldData.id)
        XCTAssertEqual(oldFingerprint, "old-data-fingerprint")
        if let newDataID = committed.targetDataGenerationID {
            let retainsNewData = await harness.generations.containsData(newDataID)
            XCTAssertTrue(retainsNewData)
        } else {
            XCTFail("Missing new data generation")
        }
        let stopPolicies = await harness.supervisor.stopPolicies
        XCTAssertEqual(stopPolicies.count, 1)
        if case .graceful(let timeout) = try XCTUnwrap(stopPolicies.first) {
            XCTAssertEqual(timeout, .seconds(10))
        } else {
            XCTFail("Normal update stop must be graceful")
        }
        let backupCalls = await harness.backups.createCalls
        XCTAssertEqual(backupCalls, 1)

        let history = await coordinator.phaseHistory(for: prepared.id)
        XCTAssertEqual(WS06Fixtures.names(history), [
            "CHECKING", "UPDATE_AVAILABLE", "DOWNLOADING", "VERIFYING",
            "STAGING_INSTALL", "READY", "PREFLIGHT", "DEFERRED", "PREFLIGHT",
            "STOPPING", "BACKING_UP", "PREPARING_DATA", "SMOKE_TESTING",
            "SWITCHING", "RESTARTING", "HEALTH_OBSERVING", "COMMITTED"
        ])
    }

    func testHealthFailureRollsBackAtomicallyAndRetainsNewData() async throws {
        let harness = try await WS06Harness()
        defer { harness.cleanup() }
        await harness.health.setHealthyOnly(harness.oldActivation.id)
        let coordinator = harness.makeCoordinator()
        let prepared = try await harness.prepare(coordinator)

        let result = try await coordinator.install(prepared.id, confirmation: WS06Fixtures.confirmation())
        XCTAssertEqual(result.phase.serializedName, "COMMITTED")
        if case .committed(let activationID, .restoredPrevious) = result.phase {
            XCTAssertEqual(activationID, harness.oldActivation.id)
        } else {
            XCTFail("Expected restoredPrevious commit")
        }
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(current?.id, harness.oldActivation.id)
        if let newDataID = result.targetDataGenerationID {
            let retained = await harness.generations.containsData(newDataID)
            XCTAssertTrue(retained)
        } else {
            XCTFail("Rollback must retain the new data generation identity")
        }
        let stopPolicies = await harness.supervisor.stopPolicies
        XCTAssertTrue(stopPolicies.allSatisfy { policy in
            if case .graceful(let timeout) = policy { return timeout == .seconds(10) }
            return false
        })
        let history = await coordinator.phaseHistory(for: prepared.id)
        XCTAssertTrue(history.contains(where: { if case .rollingBack = $0 { return true }; return false }))
    }

    func testInsufficientBackupSpaceDefersBeforeStoppingOrSwitching() async throws {
        let harness = try await WS06Harness(running: true, availableBytes: 1024)
        defer { harness.cleanup() }
        let coordinator = harness.makeCoordinator()
        let prepared = try await harness.prepare(coordinator)

        let deferred = try await coordinator.install(prepared.id, confirmation: WS06Fixtures.confirmation())
        XCTAssertEqual(deferred.phase.serializedName, "DEFERRED")
        if case .deferred(.insufficientSpace) = deferred.phase {} else { XCTFail("Expected insufficientSpace defer") }
        let stopCalls = await harness.supervisor.stopCalls
        let backupCalls = await harness.backups.createCalls
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(stopCalls, 0)
        XCTAssertEqual(backupCalls, 0)
        XCTAssertEqual(current?.id, harness.oldActivation.id)
    }

    func testStopTimeoutDoesNotForceOrSwitch() async throws {
        let harness = try await WS06Harness()
        defer { harness.cleanup() }
        await harness.supervisor.setStopError(WS06FixturesError.switchFailed)
        let coordinator = harness.makeCoordinator()
        let prepared = try await harness.prepare(coordinator)

        do {
            _ = try await coordinator.install(prepared.id, confirmation: WS06Fixtures.confirmation())
            XCTFail("Stop timeout should fail the install")
        } catch let error as UpdateError {
            XCTAssertEqual(error.code, UpdateCode.stopTimeout)
        }
        let history = try await coordinator.history(instanceID: harness.instance.id)
        let transaction = try XCTUnwrap(history.first)
        XCTAssertEqual(transaction.phase.serializedName, "STOPPING")
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        XCTAssertEqual(current?.id, harness.oldActivation.id)
        let backupCalls = await harness.backups.createCalls
        let stopCalls = await harness.supervisor.stopCalls
        XCTAssertEqual(backupCalls, 0)
        XCTAssertEqual(stopCalls, 1)
    }

    func testUnknownSwitchOutcomeEntersRecoveryRequired() async throws {
        let harness = try await WS06Harness()
        defer { harness.cleanup() }
        await harness.generations.setSwitchMode(.unknown)
        let coordinator = harness.makeCoordinator()
        let prepared = try await harness.prepare(coordinator)

        let result = try await coordinator.install(prepared.id, confirmation: WS06Fixtures.confirmation())
        XCTAssertEqual(result.phase.serializedName, "RECOVERY_REQUIRED")
        if case .recoveryRequired(.switchOutcomeUnknown) = result.phase {} else { XCTFail("Expected switchOutcomeUnknown") }
        let startCalls = await harness.supervisor.startCalls
        XCTAssertEqual(startCalls, 0)
        if let newDataID = result.targetDataGenerationID {
            let retained = await harness.generations.containsData(newDataID)
            XCTAssertTrue(retained)
        }
    }
}

private extension WS06FakeSupervisor {
    func setStopError(_ error: Error) {
        stopError = error
    }
}

extension WS06FakeGenerationStore {
    func setSwitchMode(_ mode: WS06SwitchMode) {
        switchMode = mode
    }
}
