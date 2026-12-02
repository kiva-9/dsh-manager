import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerApp

final class AppRecoveryBootstrapTests: XCTestCase {
    func testConcurrentCallersShareOneReconciliation() async throws {
        let counter = LockedCounter()
        let bootstrap = RecoveryBootstrap {
            _ = counter.increment()
            try await Task.sleep(for: .milliseconds(20))
            return []
        }
        async let first = bootstrap.recover()
        async let second = bootstrap.recover()
        _ = try await [first, second]
        XCTAssertEqual(counter.value, 1)
    }

    func testRecoveryFailurePropagatesWithoutStickingSingleFlight() async throws {
        let counter = LockedCounter()
        let bootstrap = RecoveryBootstrap {
            let count = counter.increment()
            if count == 1 { throw CancellationError() }
            return []
        }
        do { _ = try await bootstrap.recover(); XCTFail("Expected failure") } catch { XCTAssertTrue(error is CancellationError) }
        let retry = try await bootstrap.recover()
        XCTAssertTrue(retry.isEmpty)
        XCTAssertEqual(counter.value, 2)
    }

    func testRecoveryRequiredIsReturnedToGateCommands() async throws {
        let report = RecoveryReport(transactionID: "tx", outcome: .recoveryRequired, reason: "unknown", recoveredAt: Date())
        let bootstrap = RecoveryBootstrap { [report] }
        let reports = try await bootstrap.recover()
        XCTAssertEqual(reports.first?.outcome, .recoveryRequired)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
