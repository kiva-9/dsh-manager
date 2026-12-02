import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class GenerationLifecycleServiceTests: XCTestCase {
    func testListAndPruneProtectCurrentActivation() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let retained = retainedRuntime(id: "runtime-retained", harness: harness)
        await harness.generations.seed(runtime: retained)
        await harness.instances.setGenerations([
            record("runtime-old", kind: .runtime, instanceID: harness.instance.id, harness: harness),
            record("data-old", kind: .data, instanceID: harness.instance.id, harness: harness),
            record("activation-old", kind: .activation, instanceID: harness.instance.id, harness: harness),
            record("runtime-retained", kind: .runtime, instanceID: harness.instance.id, harness: harness)
        ], for: harness.instance.id)
        let service = GenerationLifecycleService(instances: harness.instances,
                                                 generations: harness.generations,
                                                 supervisor: harness.supervisor,
                                                 backups: harness.backups,
                                                 archive: harness.archive)

        let listed = try await service.list(instanceID: harness.instance.id)
        XCTAssertEqual(listed.count, 4)
        let report = try await service.prune(instanceID: harness.instance.id,
                                             backupPolicy: BackupRetentionPolicy(minimumBackupCount: 1),
                                             minimumRollbackPoints: 1)
        XCTAssertEqual(report.removedRuntimeGenerationIDs, [retained.id])
        let deleted = await harness.generations.deletedRuntimeIDs
        XCTAssertEqual(deleted, [retained.id])
        let oldStillExists = try await harness.generations.runtime(id: harness.oldRuntime.id)
        XCTAssertEqual(oldStillExists.id, harness.oldRuntime.id)
    }

    private func retainedRuntime(id: RuntimeGenerationID, harness: WS06Harness) -> RuntimeGeneration {
        let base = WS06Fixtures.runtime(id: id,
                                        instanceID: harness.instance.id,
                                        root: harness.root,
                                        prepared: WS06Fixtures.prepared(version: WS06Fixtures.oldVersion))
        return RuntimeGeneration(id: base.id,
                                 instanceID: base.instanceID,
                                 release: base.release,
                                 node: base.node,
                                 installKey: base.installKey,
                                 directory: base.directory,
                                 manifestHash: base.manifestHash,
                                 state: .retained,
                                 createdAt: base.createdAt)
    }

    private func record(_ id: String,
                        kind: GenerationKind,
                        instanceID: InstanceID,
                        harness: WS06Harness) -> GenerationRecord {
        GenerationRecord(id: id,
                         kind: kind,
                         instanceID: instanceID,
                         manifestPath: harness.root.appending("manifests/\(id).json") ?? harness.root,
                         createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                         activatedAt: nil,
                         isProtected: false,
                         processReferences: [],
                         backupIDs: [])
    }
}
