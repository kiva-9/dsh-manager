import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class GenerationStoreTests: XCTestCase {
    func testPublishVerifyAndTamperDetection() async throws {
        let temporary = try TemporaryRoot()
        let instances = InstanceStore(root: temporary.root)
        let instance = try await instances.create(Fixtures.draft(root: temporary.root))
        let generations = GenerationStore(root: temporary.root, instanceStore: instances)
        let runtimeID: RuntimeGenerationID = "runtime"
        let runtimeDirectory = temporary.path("generations", runtimeID.rawValue)
        try FileManager.default.createDirectory(at: runtimeDirectory.url, withIntermediateDirectories: true)
        let file = runtimeDirectory.appending(relative: RelativePath(validating: "prefix/version.txt")!)
        try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("version".utf8).write(to: file.url)
        let published = try await generations.publishRuntime(Fixtures.runtime(id: runtimeID, instanceID: instance.id, directory: runtimeDirectory))
        XCTAssertEqual(published.state, .verified)
        XCTAssertFalse(published.manifestHash.isEmpty)
        let verified = try await generations.runtime(id: runtimeID)
        XCTAssertEqual(verified, published)
        try Data("tampered".utf8).write(to: file.url)
        do {
            _ = try await generations.runtime(id: runtimeID)
            XCTFail("Tampered generation should fail verification")
        } catch {
            XCTAssertEqual(error.dshCode, "generation.file_mismatch")
        }
    }

    func testT49CurrentPointsOnlyToCompleteActivation() async throws {
        let temporary = try TemporaryRoot()
        let instances = InstanceStore(root: temporary.root)
        let instance = try await instances.create(Fixtures.draft(root: temporary.root))
        let generations = GenerationStore(root: temporary.root, instanceStore: instances)
        let runtimeID: RuntimeGenerationID = "runtime"
        let dataID: DataGenerationID = "data"
        let runtimeDirectory = temporary.path("generations", runtimeID.rawValue)
        try FileManager.default.createDirectory(at: runtimeDirectory.url, withIntermediateDirectories: true)
        try Data("runtime".utf8).write(to: runtimeDirectory.appending("version.txt")!.url)
        _ = try await generations.publishRuntime(Fixtures.runtime(id: runtimeID, instanceID: instance.id, directory: runtimeDirectory))
        let dataDirectory = temporary.path("data-generations", dataID.rawValue)
        try FileManager.default.createDirectory(at: dataDirectory.appending("dsh-home")!.url, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dataDirectory.appending("agents-home")!.url, withIntermediateDirectories: true)
        try Data("session".utf8).write(to: dataDirectory.appending(relative: RelativePath(validating: "dsh-home/session.txt")!).url)
        _ = try await generations.publishData(Fixtures.data(id: dataID, instanceID: instance.id, directory: dataDirectory))
        let activation = try await generations.publishActivation(instanceID: instance.id,
                                                                  runtimeGenerationID: runtimeID,
                                                                  dataGenerationID: dataID,
                                                                  id: "activation")
        _ = try await generations.activate(activation,
                                           previousActivationID: nil,
                                           instanceID: instance.id,
                                           expectedRevision: instance.revision)
        let current = try await generations.currentActivation(instanceID: instance.id)
        let cached = try await instances.instance(id: instance.id)
        XCTAssertEqual(current?.id, activation.id)
        XCTAssertEqual(cached?.currentActivationID, activation.id)
        let link = temporary.path("instances", instance.id.rawValue, "current")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../../activations/activation")
        try FileManager.default.removeItem(at: temporary.path("activations", "activation", "data").url)
        do {
            _ = try await generations.currentActivation(instanceID: instance.id)
            XCTFail("Incomplete activation must not be readable as current")
        } catch {
            XCTAssertEqual(error.dshCode, "activation.links_missing")
        }
    }
}
