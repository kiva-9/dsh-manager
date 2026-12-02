import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class ManagerLeaseTests: XCTestCase {
    func testT55SecondManagerCannotWriteGlobalState() async throws {
        let temporary = try TemporaryRoot()
        let first = try await ManagerLease.acquire(managerRoot: temporary.root)
        XCTAssertTrue(first.isHeld)
        do {
            _ = try await ManagerLease.acquire(managerRoot: temporary.root)
            XCTFail("Second Manager lease should fail")
        } catch {
            XCTAssertEqual(error.dshCode, "lock.contention")
        }
        await first.release()
        XCTAssertFalse(first.isHeld)
        let second = try await ManagerLease.acquire(managerRoot: temporary.root)
        await second.release()
    }
}
