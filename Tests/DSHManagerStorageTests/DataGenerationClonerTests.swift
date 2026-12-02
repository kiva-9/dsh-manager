import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class DataGenerationClonerTests: XCTestCase {
    func testClonesCurrentContentsAfterDSHWrites() async throws {
        let temporary = try TemporaryRoot()
        let instances = InstanceStore(root: temporary.root)
        let instance = try await instances.create(Fixtures.draft(root: temporary.root))
        let store = GenerationStore(root: temporary.root, instanceStore: instances)
        let directory = temporary.path("data-generations", "source")
        let draft = Fixtures.data(id: "source", instanceID: instance.id, directory: directory)
        try FileManager.default.createDirectory(at: draft.dshHome.url, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: draft.agentsHome.url, withIntermediateDirectories: true)
        let existing = draft.dshHome.appending("session")!.url
        try Data("first".utf8).write(to: existing)
        let source = try await store.publishData(draft)
        let original = try await store.dataFingerprint(source.id)

        try Data("later".utf8).write(to: existing)
        let changed = try await store.dataFingerprint(source.id)
        XCTAssertNotEqual(changed, original)
        let added = draft.agentsHome.appending("new")!.url
        try Data("agent".utf8).write(to: added)
        let addedHash = try await store.dataFingerprint(source.id)
        XCTAssertNotEqual(addedHash, changed)
        try FileManager.default.removeItem(at: existing)
        let deletedHash = try await store.dataFingerprint(source.id)
        XCTAssertNotEqual(deletedHash, addedHash)
        let reread = try await store.data(id: source.id)
        XCTAssertEqual(reread, source)

        let clone = try await DataGenerationCloner(root: temporary.root, generationStore: store)
            .clone(from: source, id: "clone")
        let clonedHash = try await store.dataFingerprint(clone.id)
        XCTAssertEqual(clonedHash, deletedHash)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clone.dshHome.appending("session")!.path))
        XCTAssertEqual(try Data(contentsOf: clone.agentsHome.appending("new")!.url), Data("agent".utf8))

        // A valid, byte-for-byte copy of the source manifest belongs only to its
        // original managed path, even if its own checksum is still consistent.
        try Data(contentsOf: directory.appending("manifest.json")!.url)
            .write(to: clone.directory.appending("manifest.json")!.url)
        do {
            _ = try await store.data(id: clone.id)
            XCTFail("A manifest from another generation was accepted")
        } catch {
            XCTAssertEqual(error.dshCode, "generation.path_mismatch")
        }
        try FileManager.default.removeItem(at: source.dshHome.url)
        try FileManager.default.createSymbolicLink(at: source.dshHome.url, withDestinationURL: clone.dshHome.url)
        do {
            _ = try await store.data(id: source.id)
            XCTFail("A symlink was accepted as the source home")
        } catch {
            XCTAssertEqual(error.dshCode, "generation.unsafe_directory")
        }
    }

    func testT49CloneDoesNotMutateSourceGeneration() async throws {
        let temporary = try TemporaryRoot()
        let instances = InstanceStore(root: temporary.root)
        let instance = try await instances.create(Fixtures.draft(root: temporary.root))
        let generations = GenerationStore(root: temporary.root, instanceStore: instances)
        let sourceDirectory = temporary.path("data-generations", "source")
        try FileManager.default.createDirectory(at: sourceDirectory.appending("dsh-home")!.url, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDirectory.appending("agents-home")!.url, withIntermediateDirectories: true)
        let sourceFile = sourceDirectory.appending(relative: RelativePath(validating: "dsh-home/session.txt")!)
        try Data("original".utf8).write(to: sourceFile.url)
        let source = try await generations.publishData(Fixtures.data(id: "source", instanceID: instance.id, directory: sourceDirectory))
        let cloner = DataGenerationCloner(root: temporary.root, generationStore: generations)
        let clone = try await cloner.clone(from: source, id: "clone")
        XCTAssertEqual(clone.parentID, source.id)
        let cloneFile = clone.dshHome.appending("session.txt")!
        try Data("changed".utf8).write(to: cloneFile.url)
        XCTAssertEqual(try Data(contentsOf: sourceFile.url), Data("original".utf8))
        let verifiedSource = try await generations.data(id: source.id)
        XCTAssertEqual(verifiedSource, source)
        XCTAssertEqual(try Data(contentsOf: cloneFile.url), Data("changed".utf8))
    }
}
