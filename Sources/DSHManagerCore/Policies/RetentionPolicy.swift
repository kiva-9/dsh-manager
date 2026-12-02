import Foundation

public struct RetentionContext: Sendable, Codable, Hashable {
    public let currentActivationID: ActivationID?
    public let previousActivationID: ActivationID?
    public let runningActivationIDs: Set<ActivationID>
    public let recoveringActivationIDs: Set<ActivationID>
    public let protectedRuntimeGenerationIDs: Set<RuntimeGenerationID>
    public let protectedDataGenerationIDs: Set<DataGenerationID>
    public let protectedBackupIDs: Set<BackupID>
    public let minimumRollbackPoints: Int

    public init(currentActivationID: ActivationID? = nil,
                previousActivationID: ActivationID? = nil,
                runningActivationIDs: Set<ActivationID> = [],
                recoveringActivationIDs: Set<ActivationID> = [],
                protectedRuntimeGenerationIDs: Set<RuntimeGenerationID> = [],
                protectedDataGenerationIDs: Set<DataGenerationID> = [],
                protectedBackupIDs: Set<BackupID> = [],
                minimumRollbackPoints: Int = 1) {
        self.currentActivationID = currentActivationID
        self.previousActivationID = previousActivationID
        self.runningActivationIDs = runningActivationIDs
        self.recoveringActivationIDs = recoveringActivationIDs
        self.protectedRuntimeGenerationIDs = protectedRuntimeGenerationIDs
        self.protectedDataGenerationIDs = protectedDataGenerationIDs
        self.protectedBackupIDs = protectedBackupIDs
        self.minimumRollbackPoints = max(0, minimumRollbackPoints)
    }
}

public enum RetentionPolicy {
    public static func prunableRuntimeGenerationIDs(_ generations: [RuntimeGeneration],
                                                     activations: [ActivationRecord],
                                                     context: RetentionContext) -> Set<RuntimeGenerationID> {
        let protectedActivations = protectedActivationIDs(activations: activations, context: context)
        let knownActivationIDs = Set(activations.map(\.id))
        let unresolvedProtection = context.runningActivationIDs.union(context.recoveringActivationIDs)
            .subtracting(knownActivationIDs)
        guard unresolvedProtection.isEmpty else { return [] }

        var protected = context.protectedRuntimeGenerationIDs
        protected.formUnion(activations.filter { protectedActivations.contains($0.id) }.map(\.runtimeGenerationID))
        protected.formUnion(generations.filter { $0.state != .retained }.map(\.id))
        return Set(generations.filter { $0.state == .retained && !protected.contains($0.id) }.map(\.id))
    }

    public static func prunableDataGenerationIDs(_ generations: [DataGeneration],
                                                 activations: [ActivationRecord],
                                                 context: RetentionContext) -> Set<DataGenerationID> {
        let protectedActivations = protectedActivationIDs(activations: activations, context: context)
        let knownActivationIDs = Set(activations.map(\.id))
        let unresolvedProtection = context.runningActivationIDs.union(context.recoveringActivationIDs)
            .subtracting(knownActivationIDs)
        guard unresolvedProtection.isEmpty else { return [] }

        var protected = context.protectedDataGenerationIDs
        protected.formUnion(activations.filter { protectedActivations.contains($0.id) }.map(\.dataGenerationID))
        protected.formUnion(generations.filter { $0.state != .retained }.map(\.id))

        var changed = true
        while changed {
            changed = false
            for generation in generations where protected.contains(generation.id) {
                if let parent = generation.parentID, protected.insert(parent).inserted {
                    changed = true
                }
            }
        }
        return Set(generations.filter { $0.state == .retained && !protected.contains($0.id) }.map(\.id))
    }

    public static func prunableBackupIDs(_ backups: [Backup],
                                         policy: BackupRetentionPolicy,
                                         context: RetentionContext,
                                         now: Date = Date()) -> Set<BackupID> {
        let protected = context.protectedBackupIDs
        let sorted = backups.sorted { lhs, rhs in
            if lhs.createdAt == rhs.createdAt { return lhs.id.rawValue < rhs.id.rawValue }
            return lhs.createdAt > rhs.createdAt
        }
        var prunable: Set<BackupID> = []
        var completeSeen = 0
        for backup in sorted {
            guard backup.state == .complete, !protected.contains(backup.id) else { continue }
            completeSeen += 1
            let belowMinimum = completeSeen <= max(0, policy.minimumBackupCount)
            let exceedsMaximum: Bool
            if let maximum = policy.maximumBackupCount {
                exceedsMaximum = completeSeen > max(0, maximum)
            } else {
                exceedsMaximum = false
            }
            let expired: Bool
            if let maximumAge = policy.maximumAge {
                expired = Duration.seconds(now.timeIntervalSince(backup.createdAt)) > maximumAge
            } else if let expiresAt = backup.expiresAt {
                expired = now >= expiresAt
            } else {
                expired = false
            }
            if !belowMinimum && (exceedsMaximum || expired) {
                prunable.insert(backup.id)
            }
        }
        return prunable
    }

    public static func pruneReport(runtimeGenerations: [RuntimeGeneration],
                                   dataGenerations: [DataGeneration],
                                   activations: [ActivationRecord],
                                   backups: [Backup],
                                   backupPolicy: BackupRetentionPolicy,
                                   context: RetentionContext,
                                   now: Date = Date()) -> PruneReport {
        let runtimeIDs = prunableRuntimeGenerationIDs(runtimeGenerations, activations: activations, context: context)
        let dataIDs = prunableDataGenerationIDs(dataGenerations, activations: activations, context: context)
        let backupIDs = prunableBackupIDs(backups, policy: backupPolicy, context: context, now: now)
        let backupBytes = backups.filter { backupIDs.contains($0.id) }.reduce(Int64(0)) { $0 + $1.totalBytes }
        let reclaimedBytes: Int64? = runtimeIDs.isEmpty && dataIDs.isEmpty ? backupBytes : nil
        return PruneReport(removedRuntimeGenerationIDs: runtimeIDs.sorted { $0.rawValue < $1.rawValue },
                           removedDataGenerationIDs: dataIDs.sorted { $0.rawValue < $1.rawValue },
                           removedBackupIDs: backupIDs.sorted { $0.rawValue < $1.rawValue },
                           reclaimedBytes: reclaimedBytes)
    }

    private static func protectedActivationIDs(activations: [ActivationRecord], context: RetentionContext) -> Set<ActivationID> {
        var protected: Set<ActivationID> = context.runningActivationIDs.union(context.recoveringActivationIDs)
        if let current = context.currentActivationID { protected.insert(current) }
        if let previous = context.previousActivationID { protected.insert(previous) }

        let ordered = activations.sorted { lhs, rhs in
            let left = lhs.activatedAt ?? lhs.createdAt
            let right = rhs.activatedAt ?? rhs.createdAt
            if left == right { return lhs.id.rawValue < rhs.id.rawValue }
            return left > right
        }
        var rollbackPoints = 0
        for activation in ordered where !protected.contains(activation.id) {
            guard rollbackPoints < context.minimumRollbackPoints else { break }
            protected.insert(activation.id)
            rollbackPoints += 1
        }
        return protected
    }
}
