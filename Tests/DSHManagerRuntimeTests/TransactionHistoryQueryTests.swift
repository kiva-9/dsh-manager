import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class TransactionHistoryQueryTests: XCTestCase {
    func testHistoryIncludesUpdatesRollbacksDeferralsAndRecovery() async throws {
        let instanceID = InstanceID("instance-a")
        let activationID = ActivationID("activation-a")
        let updated = HistoryModelFixtures.transaction(
            id: UpdateTransactionID("transaction-updated"),
            instanceID: instanceID,
            phase: .committed(activationID, .updated)
        )
        let restored = HistoryModelFixtures.transaction(
            id: UpdateTransactionID("transaction-restored"),
            instanceID: instanceID,
            phase: .committed(activationID, .restoredPrevious)
        )
        let deferred = HistoryModelFixtures.transaction(
            id: UpdateTransactionID("transaction-deferred"),
            instanceID: instanceID,
            phase: .deferred(.taskStateUnknown)
        )
        let recovery = RecoveryReport(transactionID: updated.id,
                                      outcome: .recoveryRequired,
                                      reason: "fixture recovery",
                                      recoveredAt: Date(timeIntervalSince1970: 1_700_000_300))
        let coordinator = HistoryFakeUpdateCoordinator(transactions: [updated, restored, deferred])
        let query = TransactionHistoryQuery(coordinator: coordinator, recoveryHistoryProvider: { _ in [recovery] })

        let history = try await query.history(instanceID: instanceID)
        XCTAssertEqual(history.count, 4)
        XCTAssertTrue(history.contains { $0.transactionID == updated.id && $0.status == .committed })
        XCTAssertTrue(history.contains { $0.transactionID == restored.id && $0.status == .restoredPrevious })
        XCTAssertTrue(history.contains { $0.transactionID == deferred.id && $0.status == .deferred })
        let recoveryEntry = try XCTUnwrap(history.first { $0.recovery?.transactionID == updated.id })
        XCTAssertEqual(recoveryEntry.status, .recoveryRequired)
        XCTAssertEqual(recoveryEntry.diagnosticReference, "update-recovery:\(updated.id.rawValue)")
        XCTAssertFalse(recoveryEntry.diagnosticReference.contains("/tmp"))
    }
}
