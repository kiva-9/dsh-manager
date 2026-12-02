import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class DataGenerationPreparerTests: XCTestCase {
    func testPreparesIsolatedChildWithoutChangingSourceBytes() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let runtime = WS06Fixtures.runtime(id: "runtime-new",
                                           instanceID: harness.instance.id,
                                           root: harness.root,
                                           prepared: WS06Fixtures.prepared())
        await harness.generations.seed(runtime: runtime)

        let prepared = try await DataGenerationPreparer(generations: harness.generations).prepare(
            instanceID: harness.instance.id,
            runtimeGenerationID: runtime.id,
            sourceDataGenerationID: harness.oldData.id,
            newDataGenerationID: "data-new",
            activationID: "activation-new"
        )
        XCTAssertEqual(prepared.data.parentID, harness.oldData.id)
        XCTAssertNotEqual(prepared.data.dshHome, harness.oldData.dshHome)
        XCTAssertNotEqual(prepared.data.agentsHome, harness.oldData.agentsHome)
        XCTAssertEqual(prepared.activation.dataGenerationID, prepared.data.id)
        let oldFingerprint = try await harness.generations.dataFingerprint(harness.oldData.id)
        let cloneCalls = await harness.generations.cloneCalls
        XCTAssertEqual(oldFingerprint, "old-data-fingerprint")
        XCTAssertEqual(cloneCalls, 1)
    }

    func testSourceMutationDuringCloneFailsClosed() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let runtime = WS06Fixtures.runtime(id: "runtime-new",
                                           instanceID: harness.instance.id,
                                           root: harness.root,
                                           prepared: WS06Fixtures.prepared())
        await harness.generations.seed(runtime: runtime)
        await harness.generations.setMutateSourceDuringClone(true)

        do {
            _ = try await DataGenerationPreparer(generations: harness.generations).prepare(
                instanceID: harness.instance.id,
                runtimeGenerationID: runtime.id,
                sourceDataGenerationID: harness.oldData.id,
                newDataGenerationID: "data-new",
                activationID: "activation-new"
            )
            XCTFail("Source mutation should fail preparation")
        } catch let error as UpdateOperationError {
            XCTAssertEqual(error.code, UpdateCode.sourceDataChanged)
        }
    }
}

private extension WS06FakeGenerationStore {
    func setMutateSourceDuringClone(_ value: Bool) {
        mutateSourceDuringClone = value
    }
}
