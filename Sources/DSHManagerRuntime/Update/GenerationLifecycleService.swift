import Foundation
import DSHManagerCore

public struct GenerationLifecycleService: Sendable {
    private let instances: any InstanceStoring
    private let generations: any GenerationStoring
    private let supervisor: any ProcessSupervising
    private let backups: any BackupManaging
    private let archive: any UpdateTransactionArchiving

    public init(instances: any InstanceStoring,
                generations: any GenerationStoring,
                supervisor: any ProcessSupervising,
                backups: any BackupManaging,
                archive: any UpdateTransactionArchiving) {
        self.instances = instances
        self.generations = generations
        self.supervisor = supervisor
        self.backups = backups
        self.archive = archive
    }

    public func list(instanceID: InstanceID? = nil) async throws -> [GenerationRecord] {
        let allInstances = try await instances.snapshot()
        let selected = instanceID.map { id in allInstances.filter { $0.id == id } } ?? allInstances
        if instanceID != nil, selected.isEmpty {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The instance does not exist.")
        }
        var records: [GenerationRecord] = []
        for instance in selected {
            records.append(contentsOf: try await instances.generations(instanceID: instance.id))
        }
        return records.sorted {
            if $0.instanceID == $1.instanceID && $0.kind == $1.kind {
                return $0.createdAt < $1.createdAt
            }
            if $0.instanceID == $1.instanceID { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.instanceID.rawValue < $1.instanceID.rawValue
        }
    }

    public func prune(instanceID: InstanceID? = nil,
                      backupPolicy: BackupRetentionPolicy,
                      minimumRollbackPoints: Int = 1) async throws -> PruneReport {
        let active = try await archive.activeTransactions()
        guard active.isEmpty else {
            throw UpdateOperationError(code: UpdateCode.generationProtected,
                                       message: "Generations cannot be cleaned while an update or recovery transaction is active.")
        }
        let allInstances = try await instances.snapshot()
        let selected = instanceID.map { id in allInstances.filter { $0.id == id } } ?? allInstances
        if instanceID != nil, selected.isEmpty {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The instance does not exist.")
        }

        var runtimeGenerations: [RuntimeGeneration] = []
        var dataGenerations: [DataGeneration] = []
        var activations: [ActivationRecord] = []
        var runningActivationIDs: Set<ActivationID> = []
        var protectedRuntimeIDs: Set<RuntimeGenerationID> = []
        var protectedDataIDs: Set<DataGenerationID> = []
        var protectedBackupIDs: Set<BackupID> = []

        for instance in selected {
            let instanceRecords = try await instances.generations(instanceID: instance.id)
            for record in instanceRecords {
                guard record.processReferences.isEmpty else {
                    throw UpdateOperationError(code: UpdateCode.generationProtected,
                                               message: "A generation still has process references and cannot be cleaned.")
                }
                if record.isProtected {
                    switch record.kind {
                    case .runtime: protectedRuntimeIDs.insert(RuntimeGenerationID(record.id))
                    case .data: protectedDataIDs.insert(DataGenerationID(record.id))
                    case .activation: break
                    }
                }
                protectedBackupIDs.formUnion(record.backupIDs)
            }
            let handle = await supervisor.handle(for: instance.id)
            if let handle {
                runningActivationIDs.insert(handle.activationID)
            } else if let adopted = try await supervisor.adopt(instanceID: instance.id) {
                runningActivationIDs.insert(adopted.activationID)
            }
            let instanceActivations = try await generations.activations(instanceID: instance.id)
            activations.append(contentsOf: instanceActivations)
            for record in instanceRecords where record.kind == .runtime {
                runtimeGenerations.append(try await generations.runtime(id: RuntimeGenerationID(record.id)))
            }
            for record in instanceRecords where record.kind == .data {
                dataGenerations.append(try await generations.data(id: DataGenerationID(record.id)))
            }
        }

        let protectedActivationIDs = runningActivationIDs.union(
            selected.compactMap(\.currentActivationID)
        ).union(selected.compactMap(\.previousActivationID))
        for activation in activations where protectedActivationIDs.contains(activation.id) {
            protectedRuntimeIDs.insert(activation.runtimeGenerationID)
            protectedDataIDs.insert(activation.dataGenerationID)
        }

        let context = RetentionContext(currentActivationID: nil,
                                       previousActivationID: nil,
                                       runningActivationIDs: runningActivationIDs,
                                       recoveringActivationIDs: [],
                                       protectedRuntimeGenerationIDs: protectedRuntimeIDs,
                                       protectedDataGenerationIDs: protectedDataIDs,
                                       protectedBackupIDs: protectedBackupIDs,
                                       minimumRollbackPoints: minimumRollbackPoints)
        let runtimeIDs = RetentionPolicy.prunableRuntimeGenerationIDs(runtimeGenerations,
                                                                     activations: activations,
                                                                     context: context)
        let dataIDs = RetentionPolicy.prunableDataGenerationIDs(dataGenerations,
                                                                activations: activations,
                                                                context: context)
        for id in runtimeIDs {
            try await generations.deleteRuntime(id)
        }
        for id in dataIDs {
            try await generations.deleteData(id)
        }
        let backupReport = try await backups.prune(policy: backupPolicy, protectedIDs: protectedBackupIDs)
        return PruneReport(removedRuntimeGenerationIDs: runtimeIDs.sorted { $0.rawValue < $1.rawValue },
                           removedDataGenerationIDs: dataIDs.sorted { $0.rawValue < $1.rawValue },
                           removedBackupIDs: backupReport.removedBackupIDs,
                           reclaimedBytes: backupReport.reclaimedBytes)
    }
}
