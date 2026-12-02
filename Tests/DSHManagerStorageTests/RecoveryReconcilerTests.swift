import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class RecoveryReconcilerTests: XCTestCase {
    func testUnknownSwitchOutcomeEntersRecoveryRequired() async throws {
        let temporary = try TemporaryRoot()
        let instances = InstanceStore(root: temporary.root)
        _ = try await instances.create(Fixtures.draft(root: temporary.root))
        let generations = GenerationStore(root: temporary.root, instanceStore: instances)
        let reconciler = RecoveryReconciler(root: temporary.root, instanceStore: instances, generationStore: generations)
        let journalPath = temporary.path("instances", "instance", "updates", "transaction", "journal.json")
        let journal = TransactionJournal(directory: AbsolutePath(journalPath.url.deletingLastPathComponent().path)!,
                                         transactionID: "transaction",
                                         instanceID: "instance")
        _ = try await journal.appendIntent(idempotencyKey: "activation.switch",
                                           phase: UpdatePhase.switching(old: nil, new: "new"),
                                           details: ["operation": "activation.switch"])
        let transaction = Fixtures.transaction(phase: .switching(old: nil, new: "new"), from: nil, journalPath: journalPath)
        let report = try await reconciler.reconcile(transaction)
        XCTAssertEqual(report.outcome, .recoveryRequired)
        XCTAssertEqual(report.reason, "switch_outcome_unknown")
    }

    func testPreSwitchStateIsPreserved() async throws {
        let temporary = try TemporaryRoot()
        let instances = InstanceStore(root: temporary.root)
        _ = try await instances.create(Fixtures.draft(root: temporary.root))
        let generations = GenerationStore(root: temporary.root, instanceStore: instances)
        let reconciler = RecoveryReconciler(root: temporary.root, instanceStore: instances, generationStore: generations)
        let journalPath = temporary.path("instances", "instance", "updates", "transaction", "journal.json")
        let transaction = Fixtures.transaction(phase: .preparingData(old: "old", new: "new"), from: nil, journalPath: journalPath)
        let report = try await reconciler.reconcile(transaction)
        XCTAssertEqual(report.outcome, .ready)
        XCTAssertEqual(report.reason, "pre_switch_state_preserved")
    }
}
