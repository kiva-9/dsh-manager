import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class InstanceStoreTests: XCTestCase {
    func testRevisionCASAndSnapshot() async throws {
        let temporary = try TemporaryRoot()
        let store = InstanceStore(root: temporary.root)
        let instance = try await store.create(Fixtures.draft(root: temporary.root))
        XCTAssertEqual(instance.revision, 1)
        let updated = try await store.apply(InstancePatch(displayName: "Renamed"), to: instance.id, expectedRevision: 1)
        XCTAssertEqual(updated.revision, 2)
        XCTAssertEqual(updated.displayName, "Renamed")
        do {
            _ = try await store.apply(InstancePatch(displayName: "Stale"), to: instance.id, expectedRevision: 1)
            XCTFail("Stale revision should fail")
        } catch {
            XCTAssertEqual(error.dshCode, "instance.revision_conflict")
        }
        let snapshot = try await store.snapshot()
        XCTAssertEqual(snapshot.map(\.id), [instance.id])
    }

    func testFailedCreationOnlyTombstonesAnUnchangedDraft() async throws {
        let temporary = try TemporaryRoot()
        let store = InstanceStore(root: temporary.root)
        let initial = try await store.create(Fixtures.draft(root: temporary.root))
        let removed = try await store.discardUnactivatedDraft(initial)
        XCTAssertTrue(removed.dataRetained)
        let changed = try await store.create(Fixtures.draft(root: temporary.root))
        _ = try await store.apply(InstancePatch(displayName: "Retain"), to: changed.id, expectedRevision: changed.revision)
        do {
            _ = try await store.discardUnactivatedDraft(changed)
            XCTFail("Cleanup accepted a changed instance")
        } catch { XCTAssertEqual(error.dshCode, "instance.revision_conflict") }
        let remaining = try await store.snapshot()
        XCTAssertEqual(remaining.map(\.id), [changed.id])
    }

    func testT50TombstoneRetainsDataAndBlocksRunningInstance() async throws {
        let temporary = try TemporaryRoot()
        let draft = Fixtures.draft(root: temporary.root)
        let dataFile = draft.dshHome.appending("session.txt")!
        try FileManager.default.createDirectory(at: draft.dshHome.url, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: dataFile.url)
        let store = InstanceStore(root: temporary.root)
        let instance = try await store.create(draft)
        let report = try await store.delete(instance.id, policy: .tombstoneRetainData)
        XCTAssertTrue(report.dataRetained)
        XCTAssertTrue(FileManager.default.fileExists(atPath: report.tombstonePath.path))
        XCTAssertEqual(try Data(contentsOf: dataFile.url), Data("keep".utf8))
        let deleted = try await store.instance(id: instance.id)
        XCTAssertNil(deleted)

        let runningStore = InstanceStore(root: temporary.root,
                                         processReferenceProvider: { id in
            [ProcessReference(instanceID: id, launchID: "launch", pid: 123, observedAt: Date())]
        })
        let running = try await runningStore.create(draft)
        do {
            _ = try await runningStore.delete(running.id, policy: .tombstoneRetainData)
            XCTFail("Running instance deletion should fail")
        } catch {
            XCTAssertEqual(error.dshCode, "instance.process_referenced")
        }
    }

    func testActivationUpdatesCurrentAndPreviousWithCAS() async throws {
        let temporary = try TemporaryRoot()
        let store = InstanceStore(root: temporary.root)
        let instance = try await store.create(Fixtures.draft(root: temporary.root))
        let activated = try await store.activate("new", previousActivationID: "old", instanceID: instance.id, expectedRevision: 1)
        XCTAssertEqual(activated.currentActivationID, "new")
        XCTAssertEqual(activated.previousActivationID, "old")
        XCTAssertEqual(activated.revision, 2)
    }
}
