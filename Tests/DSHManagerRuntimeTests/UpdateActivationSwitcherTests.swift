import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class UpdateActivationSwitcherTests: XCTestCase {
    func testSwitchUsesSingleCurrentActivationAndRecordsPrevious() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let runtime = WS06Fixtures.runtime(id: "runtime-new",
                                           instanceID: harness.instance.id,
                                           root: harness.root,
                                           prepared: WS06Fixtures.prepared())
        let data = WS06Fixtures.data(id: "data-new", instanceID: harness.instance.id, root: harness.root, parentID: harness.oldData.id)
        let activation = WS06Fixtures.activation(id: "activation-new",
                                                instanceID: harness.instance.id,
                                                runtimeID: runtime.id,
                                                dataID: data.id)
        await harness.generations.seed(runtime: runtime)
        await harness.generations.seed(data: data)
        await harness.generations.seed(activation: activation)

        let outcome = try await harness.makeSwitcher().switchTo(activation,
                                                                expectedCurrent: harness.oldActivation.id,
                                                                instanceID: harness.instance.id,
                                                                expectedRevision: harness.instance.revision)
        guard case .switched = outcome else { return XCTFail("Expected a completed switch") }
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        let previous = try await harness.generations.previousActivation(instanceID: harness.instance.id)
        let switchCalls = await harness.generations.switchCalls
        XCTAssertEqual(current?.id, activation.id)
        XCTAssertEqual(previous?.id, harness.oldActivation.id)
        XCTAssertEqual(switchCalls, 1)
    }

    func testUnknownSwitchIsNotReportedAsSuccessOrUnchanged() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let runtime = WS06Fixtures.runtime(id: "runtime-new",
                                           instanceID: harness.instance.id,
                                           root: harness.root,
                                           prepared: WS06Fixtures.prepared())
        let data = WS06Fixtures.data(id: "data-new", instanceID: harness.instance.id, root: harness.root)
        let activation = WS06Fixtures.activation(id: "activation-new",
                                                instanceID: harness.instance.id,
                                                runtimeID: runtime.id,
                                                dataID: data.id)
        await harness.generations.seed(runtime: runtime)
        await harness.generations.seed(data: data)
        await harness.generations.seed(activation: activation)
        await harness.generations.setSwitchMode(.unknown)

        let outcome = try await harness.makeSwitcher().switchTo(activation,
                                                                expectedCurrent: harness.oldActivation.id,
                                                                instanceID: harness.instance.id,
                                                                expectedRevision: harness.instance.revision)
        XCTAssertEqual(outcome, .unknown)
    }
}
