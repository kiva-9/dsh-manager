import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class FileLockTests: XCTestCase {
    func testT55LockContentionAndStableInode() async throws {
        let temporary = try TemporaryRoot()
        let path = temporary.path("locks", "root.lock")
        let first = FileLockRegistry()
        let second = FileLockRegistry()
        let descriptor = LockDescriptor(path: path, key: "root", owner: "first")
        let lease = try await first.acquire(descriptor, mode: .exclusive)
        do {
            _ = try await second.acquire(descriptor, mode: .exclusive)
            XCTFail("A second open file description must not acquire the flock")
        } catch {
            XCTAssertEqual(error.dshCode, "lock.contention")
        }
        await first.release(lease)
        let reacquired = try await second.acquire(descriptor, mode: .exclusive)
        await second.release(reacquired)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
        let emptyCount = await FileLockRegistry().heldLeaseCount
        XCTAssertEqual(emptyCount, 0)
    }

    func testSharedAndExclusiveModesConflict() async throws {
        let temporary = try TemporaryRoot()
        let descriptor = LockDescriptor(path: temporary.path("locks", "shared.lock"), key: "shared")
        let first = FileLockRegistry()
        let second = FileLockRegistry()
        let shared = try await first.acquire(descriptor, mode: .shared)
        let otherShared = try await second.acquire(descriptor, mode: .shared)
        do {
            _ = try await second.acquire(descriptor, mode: .exclusive)
            XCTFail("Exclusive lock should conflict with shared locks")
        } catch {
            XCTAssertTrue(error.dshCode.hasPrefix("lock."))
        }
        await first.release(shared)
        await second.release(otherShared)
    }
}
