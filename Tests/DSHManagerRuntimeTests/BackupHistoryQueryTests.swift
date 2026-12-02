import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class BackupHistoryQueryTests: XCTestCase {
    func testHistoryKeepsIncompleteFailedAndProtectedBackupsVisible() async throws {
        let instanceID = InstanceID("instance-a")
        let eligible = HistoryModelFixtures.backup(id: BackupID("backup-eligible"), instanceID: instanceID)
        let unencrypted = HistoryModelFixtures.backup(id: BackupID("backup-unencrypted"),
                                                       instanceID: instanceID,
                                                       credentialsEncrypted: false)
        let incomplete = HistoryModelFixtures.backup(id: BackupID("backup-incomplete"),
                                                      instanceID: instanceID,
                                                      state: .creating)
        let unverifiable = HistoryModelFixtures.backup(id: BackupID("backup-unverifiable"), instanceID: instanceID)
        let manager = HistoryFakeBackupManager(
            backups: [eligible, unencrypted, incomplete, unverifiable],
            verificationErrors: [unverifiable.id: "backup.fixture_corrupt"]
        )
        let context = HistoryContextBox(RetentionContext(protectedBackupIDs: [eligible.id], minimumRollbackPoints: 0))
        let query = BackupHistoryQuery(backupManager: manager, contextProvider: { _ in await context.value() })

        let history = try await query.history(instanceID: instanceID)
        XCTAssertEqual(history.count, 4)
        let eligibleEntry = try XCTUnwrap(history.first { $0.id == eligible.id })
        XCTAssertTrue(eligibleEntry.isRestoreEligible)
        XCTAssertTrue(eligibleEntry.isProtected)
        XCTAssertEqual(eligibleEntry.integrity, .verified)

        let unencryptedEntry = try XCTUnwrap(history.first { $0.id == unencrypted.id })
        XCTAssertFalse(unencryptedEntry.isRestoreEligible)
        XCTAssertTrue(unencryptedEntry.ineligibilityReasons.contains("credentials_not_encrypted"))

        let incompleteEntry = try XCTUnwrap(history.first { $0.id == incomplete.id })
        XCTAssertFalse(incompleteEntry.isRestoreEligible)
        XCTAssertEqual(incompleteEntry.integrity, .notRequired)
        XCTAssertTrue(incompleteEntry.ineligibilityReasons.contains("backup_not_complete"))

        let unverifiableEntry = try XCTUnwrap(history.first { $0.id == unverifiable.id })
        XCTAssertFalse(unverifiableEntry.isRestoreEligible)
        XCTAssertEqual(unverifiableEntry.integrity, .failed)
        XCTAssertEqual(unverifiableEntry.failureCode, "backup.fixture_corrupt")
    }
}
