import Foundation
import Testing
@testable import DSHManagerCore

@Suite("RetentionPolicy")
struct RetentionPolicyTests {
    @Test("Current, previous, running, and recovering generations are protected")
    func protectsReferencedGenerations() throws {
        let generations = try runtimeGenerations()
        let activations = try activations()
        let context = RetentionContext(
            currentActivationID: "current",
            previousActivationID: "previous",
            runningActivationIDs: ["running"],
            recoveringActivationIDs: ["recovering"]
        )
        let prunable = RetentionPolicy.prunableRuntimeGenerationIDs(generations, activations: activations, context: context)
        #expect(prunable == ["old"])
    }

    @Test("Unknown running or recovering activation references fail closed")
    func unresolvedReferencesFailClosed() throws {
        let generations = try runtimeGenerations()
        let activations = try activations()
        let context = RetentionContext(currentActivationID: "current", runningActivationIDs: ["missing"])
        #expect(RetentionPolicy.prunableRuntimeGenerationIDs(generations, activations: activations, context: context).isEmpty)
    }

    @Test("Non-retained and parent data generations are not cleaned")
    func protectsDataLineage() throws {
        let parent = DataGeneration(
            id: "parent", instanceID: "instance", parentID: nil,
            directory: try Fixtures.path("/tmp/dsh-manager-tests/data/parent"),
            dshHome: try Fixtures.path("/tmp/dsh-manager-tests/data/parent/dsh"),
            agentsHome: try Fixtures.path("/tmp/dsh-manager-tests/data/parent/agents"),
            manifestHash: "parent", state: .retained, createdAt: Fixtures.now
        )
        let child = DataGeneration(
            id: "child", instanceID: "instance", parentID: "parent",
            directory: try Fixtures.path("/tmp/dsh-manager-tests/data/child"),
            dshHome: try Fixtures.path("/tmp/dsh-manager-tests/data/child/dsh"),
            agentsHome: try Fixtures.path("/tmp/dsh-manager-tests/data/child/agents"),
            manifestHash: "child", state: .retained, createdAt: Fixtures.now
        )
        let active = DataGeneration(
            id: "active", instanceID: "instance", parentID: nil,
            directory: try Fixtures.path("/tmp/dsh-manager-tests/data/active"),
            dshHome: try Fixtures.path("/tmp/dsh-manager-tests/data/active/dsh"),
            agentsHome: try Fixtures.path("/tmp/dsh-manager-tests/data/active/agents"),
            manifestHash: "active", state: .active, createdAt: Fixtures.now
        )
        let context = RetentionContext(protectedDataGenerationIDs: ["child"])
        let prunable = RetentionPolicy.prunableDataGenerationIDs([parent, child, active], activations: [], context: context)
        #expect(prunable.isEmpty)
    }

    @Test("Backup retention respects minimums, maximums, and explicit protection")
    func backupRetention() throws {
        let now = Fixtures.now
        let backups = [
            try Fixtures.backup(id: "old", createdAt: now.addingTimeInterval(-300)),
            try Fixtures.backup(id: "middle", createdAt: now.addingTimeInterval(-200)),
            try Fixtures.backup(id: "new", createdAt: now.addingTimeInterval(-100))
        ]
        let policy = BackupRetentionPolicy(minimumBackupCount: 1, maximumBackupCount: 1)
        let context = RetentionContext(protectedBackupIDs: ["new"])
        let prunable = RetentionPolicy.prunableBackupIDs(backups, policy: policy, context: context, now: now)
        #expect(prunable == ["old"])
        #expect(!prunable.contains("new"))
    }

    @Test("Expired backups can be pruned only beyond the minimum")
    func expiredBackupRetention() throws {
        let now = Fixtures.now
        let backups = [
            try Fixtures.backup(id: "old", createdAt: now.addingTimeInterval(-1_000)),
            try Fixtures.backup(id: "recent", createdAt: now.addingTimeInterval(-10))
        ]
        let policy = BackupRetentionPolicy(minimumBackupCount: 1, maximumAge: .seconds(100))
        let prunable = RetentionPolicy.prunableBackupIDs(backups, policy: policy, context: RetentionContext(), now: now)
        #expect(prunable == ["old"])
    }

    private func runtimeGenerations() throws -> [RuntimeGeneration] {
        let base = try Fixtures.runtimeGeneration()
        return try ["current", "previous", "running", "recovering", "old"].map { id in
            RuntimeGeneration(
                id: RuntimeGenerationID(rawValue: id),
                instanceID: base.instanceID,
                release: base.release,
                node: base.node,
                installKey: base.installKey,
                directory: try Fixtures.path("/tmp/dsh-manager-tests/generations/\(id)"),
                manifestHash: id,
                state: .retained,
                createdAt: Fixtures.now
            )
        }
    }

    private func activations() -> [ActivationRecord] {
        ["current", "previous", "running", "recovering"].map { id in
            ActivationRecord(
                id: ActivationID(rawValue: id),
                instanceID: "instance",
                runtimeGenerationID: RuntimeGenerationID(rawValue: id),
                dataGenerationID: DataGenerationID(rawValue: "data-\(id)"),
                manifestHash: id,
                createdAt: Fixtures.now,
                activatedAt: Fixtures.now
            )
        }
    }
}
