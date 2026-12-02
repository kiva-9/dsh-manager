import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class FileLockRegistryTests: XCTestCase {
    func testReentrantLeasesAreReferenceCounted() async throws {
        let temporary = try TemporaryRoot()
        let registry = FileLockRegistry()
        let descriptor = LockDescriptor(path: temporary.path("locks", "instance.lock"), key: "instance")
        let first = try await registry.acquire(descriptor, mode: .exclusive)
        let second = try await registry.acquire(descriptor, mode: .exclusive)
        XCTAssertEqual(first.id, second.id)
        let initialCount = await registry.heldLeaseCount
        XCTAssertEqual(initialCount, 1)
        await registry.release(first)
        let afterOneRelease = await registry.heldLeaseCount
        XCTAssertEqual(afterOneRelease, 1)
        await registry.release(second)
        let finalCount = await registry.heldLeaseCount
        XCTAssertEqual(finalCount, 0)
    }

    func testBatchRollbackAndSharedUpgradeConflict() async throws {
        let temporary = try TemporaryRoot()
        let registry = FileLockRegistry()
        let external = FileLockRegistry()
        let held = LockDescriptor(path: temporary.path("locks", "a.lock"), key: "a")
        let fresh = LockDescriptor(path: temporary.path("locks", "fresh.lock"), key: "fresh")
        let blocked = LockDescriptor(path: temporary.path("locks", "b.lock"), key: "b")
        let externalLease = try await external.acquire(blocked, mode: .exclusive)
        do {
            _ = try await registry.acquireAll([fresh, blocked], mode: .exclusive)
            XCTFail("Batch should fail on the externally held descriptor")
        } catch {}
        let countAfterRollback = await registry.heldLeaseCount
        XCTAssertEqual(countAfterRollback, 0)
        await external.release(externalLease)
        let shared = try await registry.acquire(held, mode: .shared)
        do {
            _ = try await registry.acquire(held, mode: .exclusive)
            XCTFail("Referenced shared lock must not be upgraded")
        } catch {
            XCTAssertEqual(error.dshCode, "lock.mode_conflict")
        }
        await registry.release(shared)
    }
}
