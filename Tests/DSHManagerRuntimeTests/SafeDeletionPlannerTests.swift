import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class SafeDeletionPlannerTests: XCTestCase {
    func testGenerationDeletionProtectsCurrentPreviousRunningAndRecovering() async throws {
        let root = try HistoryTemporaryRoot()
        let instanceID = InstanceID("instance-a")
        let activationID = ActivationID("activation-a")
        let instance = HistoryModelFixtures.instance(id: instanceID, current: activationID, previous: activationID)
        let runtime = HistoryModelFixtures.runtimeGeneration(
            id: RuntimeGenerationID("runtime-a"),
            instanceID: instanceID,
            version: SemanticVersion(major: 1, minor: 2, patch: 3),
            directory: AbsolutePath(root.url.appendingPathComponent("generations/runtime-a").path)!
        )
        let data = HistoryModelFixtures.dataGeneration(
            id: DataGenerationID("data-a"),
            instanceID: instanceID,
            directory: AbsolutePath(root.url.appendingPathComponent("data-generations/data-a").path)!
        )
        let activation = HistoryModelFixtures.activation(id: activationID,
                                                         instanceID: instanceID,
                                                         runtimeID: runtime.id,
                                                         dataID: data.id)
        let records = [
            try writeHistoryRuntimeManifest(runtime, at: root.url.appendingPathComponent("manifests/runtime.json")),
            try writeHistoryDataManifest(data, at: root.url.appendingPathComponent("manifests/data.json")),
            try writeHistoryActivationManifest(activation, at: root.url.appendingPathComponent("manifests/activation.json"))
        ]
        let store = HistoryFakeInstanceStore(instances: [instance], records: [instanceID: records])
        let backups = HistoryFakeBackupManager(backups: [])
        let coordinator = HistoryFakeUpdateCoordinator(transactions: [])
        let context = HistoryContextBox(RetentionContext(runningActivationIDs: [activationID],
                                                          recoveringActivationIDs: [activationID],
                                                          minimumRollbackPoints: 0))
        let planner = SafeDeletionPlanner(instanceStore: store,
                                          backupManager: backups,
                                          updateCoordinator: coordinator,
                                          contextProvider: { _ in await context.value() })

        let runtimePlan = try await planner.planGenerationDeletion(kind: .runtime, id: runtime.id.rawValue)
        XCTAssertTrue(runtimePlan.isBlocked)
        XCTAssertTrue(runtimePlan.blockers.contains { $0.code == .current })
        XCTAssertTrue(runtimePlan.blockers.contains { $0.code == .previous })
        XCTAssertTrue(runtimePlan.blockers.contains { $0.code == .running })
        XCTAssertTrue(runtimePlan.blockers.contains { $0.code == .recovering })

        let dataPlan = try await planner.planGenerationDeletion(kind: .data, id: data.id.rawValue)
        XCTAssertTrue(dataPlan.blockers.contains { $0.code == .current })
        XCTAssertTrue(dataPlan.blockers.contains { $0.code == .running })
    }

    func testUnreferencedRetainedGenerationCanBeDeleted() async throws {
        let root = try HistoryTemporaryRoot()
        let instance = HistoryModelFixtures.instance()
        let runtime = HistoryModelFixtures.runtimeGeneration(
            id: RuntimeGenerationID("runtime-old"),
            instanceID: instance.id,
            version: SemanticVersion(major: 1, minor: 2, patch: 3),
            directory: AbsolutePath(root.url.appendingPathComponent("generations/runtime-old").path)!,
            state: .retained
        )
        let record = try writeHistoryRuntimeManifest(runtime, at: root.url.appendingPathComponent("manifests/runtime.json"))
        let store = HistoryFakeInstanceStore(instances: [instance], records: [instance.id: [record]])
        let planner = SafeDeletionPlanner(
            instanceStore: store,
            backupManager: HistoryFakeBackupManager(backups: []),
            updateCoordinator: HistoryFakeUpdateCoordinator(transactions: []),
            contextProvider: { _ in RetentionContext(minimumRollbackPoints: 0) }
        )

        let plan = try await planner.planGenerationDeletion(kind: .runtime, id: runtime.id.rawValue)
        XCTAssertTrue(plan.allowed)
        XCTAssertTrue(plan.blockers.isEmpty)
    }

    func testInstanceDeletionRejectsRunningAndRecoveryTransactions() async throws {
        let instance = HistoryModelFixtures.instance()
        let activationID = ActivationID("activation-a")
        let transaction = HistoryModelFixtures.transaction(
            id: UpdateTransactionID("transaction-a"),
            instanceID: instance.id,
            phase: .recoveryRequired(.switchOutcomeUnknown)
        )
        let store = HistoryFakeInstanceStore(instances: [instance])
        let context = HistoryContextBox(RetentionContext(runningActivationIDs: [activationID], minimumRollbackPoints: 0))
        let planner = SafeDeletionPlanner(
            instanceStore: store,
            backupManager: HistoryFakeBackupManager(backups: []),
            updateCoordinator: HistoryFakeUpdateCoordinator(transactions: [transaction]),
            contextProvider: { _ in await context.value() }
        )

        let plan = try await planner.planInstanceDeletion(instance.id, policy: .tombstoneRetainData)
        XCTAssertTrue(plan.isBlocked)
        XCTAssertTrue(plan.blockers.contains { $0.code == .running })
        XCTAssertTrue(plan.blockers.contains { $0.code == .recovering })
        XCTAssertTrue(plan.blockers.contains { $0.code == .activeTransaction })
        XCTAssertTrue(plan.dataRetained)
    }

    func testBackupDeletionProtectsCurrentSourceAndRetentionMinimum() async throws {
        let root = try HistoryTemporaryRoot()
        let instanceID = InstanceID("instance-a")
        let activationID = ActivationID("activation-a")
        let instance = HistoryModelFixtures.instance(id: instanceID, current: activationID)
        let runtime = HistoryModelFixtures.runtimeGeneration(
            id: RuntimeGenerationID("runtime-current"),
            instanceID: instanceID,
            version: SemanticVersion(major: 1, minor: 2, patch: 3),
            directory: AbsolutePath(root.url.appendingPathComponent("generations/runtime-current").path)!
        )
        let data = HistoryModelFixtures.dataGeneration(
            id: DataGenerationID("data-current"),
            instanceID: instanceID,
            directory: AbsolutePath(root.url.appendingPathComponent("data-generations/data-current").path)!
        )
        let activation = HistoryModelFixtures.activation(id: activationID,
                                                         instanceID: instanceID,
                                                         runtimeID: runtime.id,
                                                         dataID: data.id)
        let records = [
            try writeHistoryRuntimeManifest(runtime, at: root.url.appendingPathComponent("manifests/runtime.json")),
            try writeHistoryDataManifest(data, at: root.url.appendingPathComponent("manifests/data.json")),
            try writeHistoryActivationManifest(activation, at: root.url.appendingPathComponent("manifests/activation.json"))
        ]
        let backup = HistoryModelFixtures.backup(instanceID: instanceID, sourceGenerationID: runtime.id)
        let store = HistoryFakeInstanceStore(instances: [instance], records: [instanceID: records])
        let planner = SafeDeletionPlanner(
            instanceStore: store,
            backupManager: HistoryFakeBackupManager(backups: [backup]),
            updateCoordinator: HistoryFakeUpdateCoordinator(transactions: []),
            contextProvider: { _ in RetentionContext(minimumRollbackPoints: 0) }
        )

        let plan = try await planner.planBackupDeletion(backup.id)
        XCTAssertTrue(plan.isBlocked)
        XCTAssertTrue(plan.blockers.contains { $0.code == .current })
        XCTAssertTrue(plan.blockers.contains { $0.code == .retentionPolicy })
    }
}
