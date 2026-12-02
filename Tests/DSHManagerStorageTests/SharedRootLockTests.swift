import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class SharedRootLockTests: XCTestCase {
    func testT55DifferentInstancesAndOverlappingRootsMutuallyExclude() async throws {
        let temporary = try TemporaryRoot()
        let parent = temporary.path("shared")
        let child = parent.appending("nested")!
        let firstRegistry = SharedRootLockRegistry(managerRoot: temporary.root)
        let secondRegistry = SharedRootLockRegistry(managerRoot: temporary.root)
        let first = try await firstRegistry.acquire(roots: [parent], profileName: "one")
        do {
            _ = try await secondRegistry.acquire(roots: [child], profileName: "two")
            XCTFail("Overlapping canonical roots must share an ancestor lock")
        } catch {
            XCTAssertEqual(error.dshCode, "lock.contention")
        }
        await first.release()
        let second = try await secondRegistry.acquire(roots: [child], profileName: "two")
        await second.release()
    }

    func testGenerationDoesNotChangeRootLockIdentity() async throws {
        let temporary = try TemporaryRoot()
        let registry = SharedRootLockRegistry(managerRoot: temporary.root)
        let root = temporary.path("data", "dsh-home")
        let first = try await registry.acquire(roots: [root])
        let firstPaths = Set(first.leases.map(\.descriptor.path))
        await first.release()
        let second = try await registry.acquire(roots: [root])
        XCTAssertEqual(Set(second.leases.map(\.descriptor.path)), firstPaths)
        await second.release()
    }
}
