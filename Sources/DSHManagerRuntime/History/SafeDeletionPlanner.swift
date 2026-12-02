import Foundation
import DSHManagerCore
import DSHManagerStorage

public enum SafeDeletionTarget: Sendable, Codable, Hashable {
    case instance(InstanceID)
    case generation(GenerationKind, String)
    case backup(BackupID)
}

public enum DeletionBlockerCode: String, Codable, Sendable, Hashable {
    case notFound
    case current
    case previous
    case running
    case recovering
    case protected
    case processReference
    case backupReference
    case activeTransaction
    case incompleteBackup
    case restoring
    case notRetained
    case minimumRollbackPoint
    case retentionPolicy
    case backupUnavailable
    case unknownReference
}

public struct DeletionBlocker: Sendable, Codable, Hashable {
    public let code: DeletionBlockerCode
    public let target: String
    public let message: String

    public init(code: DeletionBlockerCode, target: String, message: String) {
        self.code = code
        self.target = target
        self.message = message
    }
}

public struct SafeDeletionPlan: Sendable, Codable, Hashable {
    public let target: SafeDeletionTarget
    public let allowed: Bool
    public let blockers: [DeletionBlocker]
    public let instanceDeletionPolicy: InstanceDeletionPolicy?
    public let dataRetained: Bool

    public var isBlocked: Bool { !allowed }
}

public struct SafeDeletionPlanner: Sendable {
    private let instanceStore: InstanceStoring
    private let backupManager: BackupManaging
    private let updateCoordinator: UpdateCoordinating
    private let contextProvider: @Sendable (InstanceID) async -> RetentionContext
    private let backupPolicy: BackupRetentionPolicy
    private let now: @Sendable () -> Date

    public init(instanceStore: InstanceStoring,
                backupManager: BackupManaging,
                updateCoordinator: UpdateCoordinating,
                contextProvider: @escaping @Sendable (InstanceID) async -> RetentionContext = { _ in .init() },
                backupPolicy: BackupRetentionPolicy = BackupRetentionPolicy(minimumBackupCount: 1),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.instanceStore = instanceStore
        self.backupManager = backupManager
        self.updateCoordinator = updateCoordinator
        self.contextProvider = contextProvider
        self.backupPolicy = backupPolicy
        self.now = now
    }

    public func planInstanceDeletion(_ instanceID: InstanceID,
                                     policy: InstanceDeletionPolicy) async throws -> SafeDeletionPlan {
        let target = SafeDeletionTarget.instance(instanceID)
        guard let instance = try await instanceStore.instance(id: instanceID) else {
            return plan(target, policy: policy, blockers: [blocker(.notFound, target: target)])
        }
        let context = try await effectiveContext(instance)
        let records = try await instanceStore.generations(instanceID: instanceID)
        let transactions = try await updateCoordinator.history(instanceID: instanceID)
        var blockers: [DeletionBlocker] = []

        if !context.runningActivationIDs.isEmpty || records.contains(where: { !$0.processReferences.isEmpty }) {
            blockers.append(blocker(.running, target: target))
        }
        if !context.recoveringActivationIDs.isEmpty ||
            transactions.contains(where: { requiresRecoveryProtection($0.phase) }) {
            blockers.append(blocker(.recovering, target: target))
        }
        if transactions.contains(where: { requiresTransactionProtection($0.phase) }) {
            blockers.append(blocker(.activeTransaction, target: target))
        }
        if policy == .exportBackupThenTombstone {
            let backups = try await backupManager.list(instanceID: instanceID)
            if !backups.contains(where: { $0.state == .complete }) {
                blockers.append(blocker(.backupUnavailable, target: target))
            }
        }
        return plan(target, policy: policy, blockers: blockers)
    }

    public func planGenerationDeletion(kind: GenerationKind,
                                       id: String,
                                       instanceID: InstanceID? = nil) async throws -> SafeDeletionPlan {
        let target = SafeDeletionTarget.generation(kind, id)
        let located = try await locateGeneration(kind: kind, id: id, instanceID: instanceID)
        guard let located else {
            return plan(target, policy: nil, blockers: [blocker(.notFound, target: target)])
        }
        let (instance, record) = located
        let context = try await effectiveContext(instance)
        let records = try await instanceStore.generations(instanceID: instance.id)
        let transactions = try await updateCoordinator.history(instanceID: instance.id)
        var blockers: [DeletionBlocker] = []

        do {
            let history = try await GenerationHistoryQuery(instanceStore: instanceStore,
                                                           contextProvider: contextProvider)
                .historyForInstance(instance.id)
            guard let entry = history.first(where: { $0.record.kind == kind && $0.record.id == id }) else {
                blockers.append(blocker(.notFound, target: target))
                return plan(target, policy: nil, blockers: blockers)
            }
            for role in entry.roles {
                switch role {
                case .current: blockers.append(blocker(.current, target: target))
                case .previous: blockers.append(blocker(.previous, target: target))
                case .running: blockers.append(blocker(.running, target: target))
                case .recovering: blockers.append(blocker(.recovering, target: target))
                case .protected: blockers.append(blocker(.protected, target: target))
                case .rollbackPoint: blockers.append(blocker(.minimumRollbackPoint, target: target))
                case .retained, .historical: break
                }
            }
        } catch {
            blockers.append(blocker(.unknownReference, target: target))
        }

        if !record.processReferences.isEmpty { blockers.append(blocker(.processReference, target: target)) }
        if !record.backupIDs.isEmpty { blockers.append(blocker(.backupReference, target: target)) }
        if kind != .activation, entryState(record) != "retained" {
            blockers.append(blocker(.notRetained, target: target))
        }
        if kind == .runtime, entryState(record) == "retained" {
            let prunable = RetentionPolicy.prunableRuntimeGenerationIDs(
                runtimeGenerations(records),
                activations: activationRecords(records),
                context: context
            )
            if !prunable.contains(RuntimeGenerationID(id)) { blockers.append(blocker(.protected, target: target)) }
        }
        if kind == .data, entryState(record) == "retained" {
            let prunable = RetentionPolicy.prunableDataGenerationIDs(
                dataGenerations(records),
                activations: activationRecords(records),
                context: context
            )
            if !prunable.contains(DataGenerationID(id)) { blockers.append(blocker(.protected, target: target)) }
        }
        if transactions.contains(where: { transaction in
            requiresTransactionProtection(transaction.phase) && references(transaction, kind: kind, id: id)
        }) {
            blockers.append(blocker(.activeTransaction, target: target))
        }
        return plan(target, policy: nil, blockers: unique(blockers))
    }

    public func planBackupDeletion(_ backupID: BackupID) async throws -> SafeDeletionPlan {
        let target = SafeDeletionTarget.backup(backupID)
        let backups = try await backupManager.list(instanceID: nil)
        guard let backup = backups.first(where: { $0.id == backupID }) else {
            return plan(target, policy: nil, blockers: [blocker(.notFound, target: target)])
        }
        guard let instance = try await instanceStore.instance(id: backup.instanceID) else {
            return plan(target, policy: nil, blockers: [blocker(.notFound, target: target)])
        }
        let context = try await effectiveContext(instance)
        let transactions = try await updateCoordinator.history(instanceID: backup.instanceID)
        var blockers: [DeletionBlocker] = []

        if backup.state != .complete { blockers.append(blocker(.incompleteBackup, target: target)) }
        if backup.state == .restoring { blockers.append(blocker(.restoring, target: target)) }
        if context.protectedBackupIDs.contains(backup.id) { blockers.append(blocker(.protected, target: target)) }
        if transactions.contains(where: { requiresTransactionProtection($0.phase) && $0.backupID == backup.id }) {
            blockers.append(blocker(.activeTransaction, target: target))
        }

        if let sourceGenerationID = backup.sourceGenerationID {
            do {
                let history = try await GenerationHistoryQuery(instanceStore: instanceStore,
                                                               contextProvider: contextProvider)
                    .historyForInstance(backup.instanceID)
                if let entry = history.first(where: {
                    $0.record.kind == .runtime && $0.record.id == sourceGenerationID.rawValue
                }) {
                    if entry.roles.contains(.current) { blockers.append(blocker(.current, target: target)) }
                    if entry.roles.contains(.previous) { blockers.append(blocker(.previous, target: target)) }
                    if entry.roles.contains(.running) { blockers.append(blocker(.running, target: target)) }
                    if entry.roles.contains(.recovering) { blockers.append(blocker(.recovering, target: target)) }
                }
            } catch {
                blockers.append(blocker(.unknownReference, target: target))
            }
        }

        let prunable = RetentionPolicy.prunableBackupIDs([backup],
                                                         policy: backupPolicy,
                                                         context: context,
                                                         now: now())
        if !prunable.contains(backup.id) { blockers.append(blocker(.retentionPolicy, target: target)) }
        return plan(target, policy: nil, blockers: unique(blockers))
    }

    private func locateGeneration(kind: GenerationKind,
                                  id: String,
                                  instanceID: InstanceID?) async throws -> (Instance, GenerationRecord)? {
        let ids: [InstanceID]
        if let instanceID {
            ids = [instanceID]
        } else {
            ids = try await instanceStore.snapshot().map(\.id)
        }
        for candidateInstanceID in ids {
            guard let instance = try await instanceStore.instance(id: candidateInstanceID) else { continue }
            let records = try await instanceStore.generations(instanceID: candidateInstanceID)
            if let record = records.first(where: { $0.kind == kind && $0.id == id }) {
                return (instance, record)
            }
        }
        return nil
    }

    private func effectiveContext(_ instance: Instance) async throws -> RetentionContext {
        let provided = await contextProvider(instance.id)
        return RetentionContext(
            currentActivationID: provided.currentActivationID ?? instance.currentActivationID,
            previousActivationID: provided.previousActivationID ?? instance.previousActivationID,
            runningActivationIDs: provided.runningActivationIDs,
            recoveringActivationIDs: provided.recoveringActivationIDs,
            protectedRuntimeGenerationIDs: provided.protectedRuntimeGenerationIDs,
            protectedDataGenerationIDs: provided.protectedDataGenerationIDs,
            protectedBackupIDs: provided.protectedBackupIDs,
            minimumRollbackPoints: provided.minimumRollbackPoints
        )
    }

    private func references(_ transaction: UpdateTransaction, kind: GenerationKind, id: String) -> Bool {
        switch kind {
        case .runtime: return transaction.targetGenerationID?.rawValue == id
        case .data: return transaction.targetDataGenerationID?.rawValue == id
        case .activation:
            return transaction.targetActivationID?.rawValue == id || transaction.fromActivationID?.rawValue == id
        }
    }

    private func runtimeGenerations(_ records: [GenerationRecord]) -> [RuntimeGeneration] {
        let decoder = JSONDecoder()
        return records.filter { $0.kind == .runtime }.compactMap { record in
            guard let data = try? Data(contentsOf: record.manifestPath.url),
                  let manifest = try? decoder.decode(RuntimeGenerationManifest.self, from: data) else { return nil }
            return manifest.generation
        }
    }

    private func dataGenerations(_ records: [GenerationRecord]) -> [DataGeneration] {
        let decoder = JSONDecoder()
        return records.filter { $0.kind == .data }.compactMap { record in
            guard let data = try? Data(contentsOf: record.manifestPath.url),
                  let manifest = try? decoder.decode(DataGenerationManifest.self, from: data) else { return nil }
            return manifest.generation
        }
    }

    private func activationRecords(_ records: [GenerationRecord]) -> [ActivationRecord] {
        let decoder = JSONDecoder()
        return records.filter { $0.kind == .activation }.compactMap { record in
            guard let data = try? Data(contentsOf: record.manifestPath.url),
                  let manifest = try? decoder.decode(ActivationManifest.self, from: data) else { return nil }
            return manifest.activation
        }
    }

    private func entryState(_ record: GenerationRecord) -> String? {
        guard record.kind != .activation,
              let data = try? Data(contentsOf: record.manifestPath.url) else { return nil }
        let decoder = JSONDecoder()
        if record.kind == .runtime,
           let manifest = try? decoder.decode(RuntimeGenerationManifest.self, from: data) {
            return manifest.generation.state.rawValue
        }
        if record.kind == .data,
           let manifest = try? decoder.decode(DataGenerationManifest.self, from: data) {
            return manifest.generation.state.rawValue
        }
        return nil
    }

    private func requiresTransactionProtection(_ phase: UpdatePhase) -> Bool {
        phase.isActive || requiresRecoveryProtection(phase)
    }

    private func requiresRecoveryProtection(_ phase: UpdatePhase) -> Bool {
        if case .recoveryRequired = phase { return true }
        if case .rollingBack = phase { return true }
        return false
    }

    private func unique(_ blockers: [DeletionBlocker]) -> [DeletionBlocker] {
        var seen: Set<DeletionBlocker> = []
        return blockers.filter { seen.insert($0).inserted }
    }

    private func blocker(_ code: DeletionBlockerCode, target: SafeDeletionTarget) -> DeletionBlocker {
        let targetID: String
        switch target {
        case .instance(let id): targetID = id.rawValue
        case .generation(let kind, let id): targetID = kind.rawValue + ":" + id
        case .backup(let id): targetID = id.rawValue
        }
        let message: String
        switch code {
        case .notFound: message = "The deletion target does not exist."
        case .current: message = "The target is the current activation or generation."
        case .previous: message = "The target is the previous activation or generation."
        case .running: message = "The target is referenced by a running process."
        case .recovering: message = "The target is referenced by recovery."
        case .protected: message = "The target is explicitly protected."
        case .processReference: message = "The target has process references."
        case .backupReference: message = "The target is referenced by a backup."
        case .activeTransaction: message = "The target is referenced by an active transaction."
        case .incompleteBackup: message = "The backup is not complete."
        case .restoring: message = "The backup is being restored."
        case .notRetained: message = "The generation is not in a retained state."
        case .minimumRollbackPoint: message = "The target is required as a rollback point."
        case .retentionPolicy: message = "The backup is required by the retention policy."
        case .backupUnavailable: message = "A complete backup is required before deletion."
        case .unknownReference: message = "A protected reference cannot be resolved."
        }
        return DeletionBlocker(code: code, target: targetID, message: message)
    }

    private func plan(_ target: SafeDeletionTarget,
                      policy: InstanceDeletionPolicy?,
                      blockers: [DeletionBlocker]) -> SafeDeletionPlan {
        SafeDeletionPlan(target: target,
                         allowed: blockers.isEmpty,
                         blockers: unique(blockers),
                         instanceDeletionPolicy: policy,
                         dataRetained: policy != nil)
    }
}
