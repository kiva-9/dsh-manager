import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class GenerationHistoryQueryTests: XCTestCase {
    func testHistoryIncludesEveryGenerationRoleAndVersionIdentity() async throws {
        let root = try HistoryTemporaryRoot()
        let instanceID = InstanceID("instance-a")
        let currentActivationID = ActivationID("activation-current")
        let previousActivationID = ActivationID("activation-previous")
        let instance = HistoryModelFixtures.instance(id: instanceID,
                                                     current: currentActivationID,
                                                     previous: previousActivationID)
        let currentVersion = try XCTUnwrap(SemanticVersion("1.2.3"))
        let previousVersion = try XCTUnwrap(SemanticVersion("1.2.2"))

        let currentRuntime = HistoryModelFixtures.runtimeGeneration(
            id: RuntimeGenerationID("runtime-current"),
            instanceID: instanceID,
            version: currentVersion,
            directory: AbsolutePath(root.url.appendingPathComponent("generations/runtime-current").path)!
        )
        let previousRuntime = HistoryModelFixtures.runtimeGeneration(
            id: RuntimeGenerationID("runtime-previous"),
            instanceID: instanceID,
            version: previousVersion,
            directory: AbsolutePath(root.url.appendingPathComponent("generations/runtime-previous").path)!
        )
        let currentData = HistoryModelFixtures.dataGeneration(
            id: DataGenerationID("data-current"),
            instanceID: instanceID,
            directory: AbsolutePath(root.url.appendingPathComponent("data-generations/data-current").path)!
        )
        let previousData = HistoryModelFixtures.dataGeneration(
            id: DataGenerationID("data-previous"),
            instanceID: instanceID,
            directory: AbsolutePath(root.url.appendingPathComponent("data-generations/data-previous").path)!
        )
        let currentActivation = HistoryModelFixtures.activation(
            id: currentActivationID,
            instanceID: instanceID,
            runtimeID: currentRuntime.id,
            dataID: currentData.id,
            activatedAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
        let previousActivation = HistoryModelFixtures.activation(
            id: previousActivationID,
            instanceID: instanceID,
            runtimeID: previousRuntime.id,
            dataID: previousData.id,
            activatedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )

        let records = [
            try writeHistoryRuntimeManifest(currentRuntime, at: root.url.appendingPathComponent("generations/runtime-current/manifest.json")),
            try writeHistoryRuntimeManifest(previousRuntime, at: root.url.appendingPathComponent("generations/runtime-previous/manifest.json")),
            try writeHistoryDataManifest(currentData, at: root.url.appendingPathComponent("data-generations/data-current/manifest.json")),
            try writeHistoryDataManifest(previousData, at: root.url.appendingPathComponent("data-generations/data-previous/manifest.json")),
            try writeHistoryActivationManifest(currentActivation, at: root.url.appendingPathComponent("activations/activation-current/manifest.json")),
            try writeHistoryActivationManifest(previousActivation, at: root.url.appendingPathComponent("activations/activation-previous/manifest.json"))
        ]
        let store = HistoryFakeInstanceStore(instances: [instance], records: [instanceID: records])
        let context = HistoryContextBox(RetentionContext(minimumRollbackPoints: 0))
        let query = GenerationHistoryQuery(instanceStore: store, contextProvider: { _ in await context.value() })

        let history = try await query.historyForInstance(instanceID)
        XCTAssertEqual(history.count, 6)
        let currentRuntimeEntry = try XCTUnwrap(history.first { $0.record.id == currentRuntime.id.rawValue })
        XCTAssertTrue(currentRuntimeEntry.roles.contains(.current))
        XCTAssertEqual(currentRuntimeEntry.exactVersion, currentVersion.description)
        XCTAssertEqual(currentRuntimeEntry.nodeVersion, currentVersion.description)
        XCTAssertEqual(currentRuntimeEntry.nodeABI, "fixture-abi")
        let previousDataEntry = try XCTUnwrap(history.first { $0.record.id == previousData.id.rawValue })
        XCTAssertTrue(previousDataEntry.roles.contains(.previous))
        XCTAssertEqual(previousDataEntry.state, "retained")
    }

    func testUnresolvedRunningReferenceFailsClosed() async throws {
        let instance = HistoryModelFixtures.instance()
        let store = HistoryFakeInstanceStore(instances: [instance])
        let context = HistoryContextBox(RetentionContext(runningActivationIDs: [ActivationID("missing")],
                                                          minimumRollbackPoints: 0))
        let query = GenerationHistoryQuery(instanceStore: store, contextProvider: { _ in await context.value() })
        do {
            _ = try await query.historyForInstance(instance.id)
            XCTFail("An unresolved running activation must not be silently omitted")
        } catch HistoryQueryError.unresolvedActivationReference(let id) {
            XCTAssertEqual(id.rawValue, "missing")
        }
    }
}
