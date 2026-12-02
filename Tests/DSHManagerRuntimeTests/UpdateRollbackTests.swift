import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class UpdateRollbackTests: XCTestCase {
    func testRollbackRestoresOldActivationAndKeepsNewData() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let runtime = WS06Fixtures.runtime(id: "runtime-new",
                                           instanceID: harness.instance.id,
                                           root: harness.root,
                                           prepared: WS06Fixtures.prepared())
        let data = WS06Fixtures.data(id: "data-new",
                                     instanceID: harness.instance.id,
                                     root: harness.root,
                                     parentID: harness.oldData.id)
        let activation = WS06Fixtures.activation(id: "activation-new",
                                                instanceID: harness.instance.id,
                                                runtimeID: runtime.id,
                                                dataID: data.id)
        await harness.generations.seed(runtime: runtime)
        await harness.generations.seed(data: data)
        await harness.generations.seed(activation: activation)
        _ = try await harness.generations.activate(activation,
                                                   previousActivationID: harness.oldActivation.id,
                                                   instanceID: harness.instance.id,
                                                   expectedRevision: harness.instance.revision)
        await harness.supervisor.seed(WS06Fixtures.process(activation, runtime: runtime, data: data, pid: 900))
        let plan = RollbackPlan(oldActivationID: harness.oldActivation.id,
                                newActivationID: activation.id,
                                retainedDataGenerationID: data.id,
                                backupID: "backup",
                                reason: "fixture")

        let verification = try await harness.makeRollback().rollback(instanceID: harness.instance.id, plan: plan)
        XCTAssertEqual(verification.process.activationID, harness.oldActivation.id)
        XCTAssertTrue(verification.smoke.passed)
        XCTAssertTrue(verification.health.coreReadyEvidenceSatisfied)
        let current = try await harness.generations.currentActivation(instanceID: harness.instance.id)
        let retained = await harness.generations.containsData(data.id)
        let stopPolicies = await harness.supervisor.stopPolicies
        XCTAssertEqual(current?.id, harness.oldActivation.id)
        XCTAssertTrue(retained)
        XCTAssertEqual(stopPolicies.count, 1)
        let firstPolicy = try XCTUnwrap(stopPolicies.first)
        if case .graceful(let timeout) = firstPolicy {
            XCTAssertEqual(timeout, .seconds(10))
        } else {
            XCTFail("Rollback stop must be graceful")
        }
    }
}
