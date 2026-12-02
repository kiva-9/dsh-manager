import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class BackupCoordinatorTests: XCTestCase {
    func testInsufficientSpaceDoesNotCreateBackup() async throws {
        let harness = try await WS06Harness(running: false, availableBytes: 1024)
        defer { harness.cleanup() }
        do {
            _ = try await harness.makeBackupCoordinator().createManual(instanceID: harness.instance.id,
                                                                        scope: BackupCoordinator.updateScope)
            XCTFail("Insufficient space should fail backup")
        } catch let error as BackupError {
            XCTAssertEqual(error.code, "backup.insufficient_space")
        }
        let createCalls = await harness.backups.createCalls
        XCTAssertEqual(createCalls, 0)
    }

    func testRunningInstanceDoesNotCreateConsistentBackup() async throws {
        let harness = try await WS06Harness(running: true)
        defer { harness.cleanup() }
        do {
            _ = try await harness.makeBackupCoordinator().createManual(instanceID: harness.instance.id,
                                                                        scope: BackupCoordinator.updateScope)
            XCTFail("Running instance backup should fail")
        } catch let error as BackupError {
            XCTAssertEqual(error.code, "backup.instance_running")
        }
        let createCalls = await harness.backups.createCalls
        XCTAssertEqual(createCalls, 0)
    }

    func testCompleteEncryptedBackupIsVerifiedBeforeReturning() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let backup = try await harness.makeBackupCoordinator().createManual(instanceID: harness.instance.id,
                                                                            scope: BackupCoordinator.updateScope)
        XCTAssertEqual(backup.state, .complete)
        XCTAssertTrue(backup.credentialsEncrypted)
        let manifest = try await harness.makeBackupCoordinator().verify(backup.id)
        XCTAssertTrue(manifest.permissionsValidated)
        XCTAssertEqual(manifest.manifestHash, backup.manifestHash)
        let createCalls = await harness.backups.createCalls
        XCTAssertEqual(createCalls, 1)
    }
}
