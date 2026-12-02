import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class InstanceDeletionServiceTests: XCTestCase {
    func testRunningInstanceCannotBeDeleted() async throws {
        let harness = try await WS06Harness(running: true)
        defer { harness.cleanup() }
        let service = InstanceDeletionService(instances: harness.instances,
                                              supervisor: harness.supervisor,
                                              backups: harness.backups,
                                              archive: harness.archive)
        do {
            _ = try await service.delete(harness.instance.id, policy: .tombstoneRetainData)
            XCTFail("Running instance deletion should fail")
        } catch let error as UpdateOperationError {
            XCTAssertEqual(error.code, UpdateCode.instanceRunning)
        }
        let deleteCalls = await harness.instances.deleteCalls
        XCTAssertEqual(deleteCalls, 0)
    }

    func testActiveTransactionBlocksDeletion() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let coordinator = harness.makeCoordinator()
        let transaction = try await harness.prepare(coordinator)
        await harness.archive.set([transaction])
        let service = InstanceDeletionService(instances: harness.instances,
                                              supervisor: harness.supervisor,
                                              backups: harness.backups,
                                              archive: harness.archive)
        do {
            _ = try await service.delete(harness.instance.id, policy: .tombstoneRetainData)
            XCTFail("Active transaction should block deletion")
        } catch let error as UpdateOperationError {
            XCTAssertEqual(error.code, UpdateCode.transactionActive)
        }
    }

    func testExportBackupThenTombstoneRetainsDataAndReturnsVerifiedBackup() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let service = InstanceDeletionService(instances: harness.instances,
                                              supervisor: harness.supervisor,
                                              backups: harness.backups,
                                              archive: harness.archive)
        let report = try await service.delete(harness.instance.id, policy: .exportBackupThenTombstone)
        XCTAssertTrue(report.dataRetained)
        XCTAssertNotNil(report.backupID)
        XCTAssertEqual(report.policy, .exportBackupThenTombstone)
        let backupCalls = await harness.backups.createCalls
        let deleteCalls = await harness.instances.deleteCalls
        XCTAssertEqual(backupCalls, 1)
        XCTAssertEqual(deleteCalls, 1)
    }
}
