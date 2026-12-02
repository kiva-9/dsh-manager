import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class TransactionJournalTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    func testIdempotentReplayDoesNotRepeatSideEffect() async throws {
        let temporary = try TemporaryRoot()
        let journal = TransactionJournal(directory: temporary.path("updates", "transaction"),
                                         transactionID: "transaction",
                                         instanceID: "instance")
        let counter = Counter()
        let first = try await journal.performOnce(idempotencyKey: "backup.create", phase: .backingUp("backup")) {
            String(counter.increment())
        }
        let second = try await journal.performOnce(idempotencyKey: "backup.create", phase: .backingUp("backup")) {
            String(counter.increment())
        }
        XCTAssertEqual(first, "1")
        XCTAssertEqual(second, "1")
        let entries = try await journal.entries()
        XCTAssertEqual(entries.filter { $0.kind == .intent }.count, 1)
        XCTAssertEqual(entries.filter { $0.kind == .result }.count, 1)
    }

    func testIntentWithoutResultRequiresRecoveryInsteadOfReplay() async throws {
        let temporary = try TemporaryRoot()
        let journal = TransactionJournal(directory: temporary.path("updates", "transaction"),
                                         transactionID: "transaction",
                                         instanceID: "instance")
        _ = try await journal.appendIntent(idempotencyKey: "activation.switch", phase: .switching(old: nil, new: "new"))
        do {
            _ = try await journal.performOnce(idempotencyKey: "activation.switch", phase: .switching(old: nil, new: "new")) {
                XCTFail("Side effect must not run again")
                return "unexpected"
            }
            XCTFail("Unconfirmed intent should fail closed")
        } catch {
            XCTAssertEqual(error.dshCode, "journal.outcome_unknown")
        }
        let pending = try await journal.pendingIntents()
        XCTAssertEqual(pending.count, 1)
    }

    func testChecksumCorruptionIsRejected() async throws {
        let temporary = try TemporaryRoot()
        let journal = TransactionJournal(directory: temporary.path("updates", "transaction"),
                                         transactionID: "transaction",
                                         instanceID: "instance")
        _ = try await journal.appendIntent(idempotencyKey: "key", phase: .checking, details: ["original": "yes"])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: journal.journalURL)) as? [String: Any])
        object["details"] = ["changed": "yes"]
        var corrupted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        corrupted.append(contentsOf: [0x0A])
        try corrupted.write(to: journal.journalURL)
        do {
            _ = try await journal.entries()
            XCTFail("Corrupt checksum should fail")
        } catch {
            XCTAssertEqual(error.dshCode, "journal.corrupt")
        }
    }

    func testStateSnapshotRoundTrip() async throws {
        let temporary = try TemporaryRoot()
        let journal = TransactionJournal(directory: temporary.path("updates", "transaction"),
                                         transactionID: "transaction",
                                         instanceID: "instance")
        let transaction = Fixtures.transaction(phase: .checking,
                                               journalPath: temporary.path("updates", "transaction", "journal.json"))
        try await journal.saveState(transaction)
        let loaded = try await journal.loadState()
        XCTAssertEqual(loaded, transaction)
    }
}
