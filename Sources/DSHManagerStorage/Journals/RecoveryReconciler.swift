import Foundation
import DSHManagerCore

public struct ProcessRecoveryEvidence: Sendable, Hashable {
    public let activationID: ActivationID
    public let identityConfirmed: Bool
    public let healthy: Bool
    public let observationCompleted: Bool

    public init(activationID: ActivationID,
                identityConfirmed: Bool,
                healthy: Bool,
                observationCompleted: Bool) {
        self.activationID = activationID
        self.identityConfirmed = identityConfirmed
        self.healthy = healthy
        self.observationCompleted = observationCompleted
    }
}

public actor RecoveryReconciler {
    private let root: AbsolutePath
    private let instanceStore: InstanceStore
    private let generationStore: GenerationStore
    private let backupManager: (any BackupManaging)?
    private let processEvidenceProvider: (@Sendable (UpdateTransactionID) async -> ProcessRecoveryEvidence?)?

    public init(root: AbsolutePath,
                instanceStore: InstanceStore,
                generationStore: GenerationStore,
                backupManager: (any BackupManaging)? = nil,
                processEvidenceProvider: (@Sendable (UpdateTransactionID) async -> ProcessRecoveryEvidence?)? = nil) {
        self.root = root
        self.instanceStore = instanceStore
        self.generationStore = generationStore
        self.backupManager = backupManager
        self.processEvidenceProvider = processEvidenceProvider
    }

    public func reconcile(_ transaction: UpdateTransaction) async throws -> RecoveryReport {
        do {
            let entries = try await loadEntries(transaction)
            let current = try await generationStore.currentActivation(instanceID: transaction.instanceID)
            let pending = pendingIntents(entries)
            let old = transaction.fromActivationID
            let target = transaction.targetActivationID

            switch transaction.phase {
            case .committed(let activation, _):
                guard current?.id == activation else { return recovery(transaction, reason: "committed_activation_mismatch") }
                return RecoveryReport(transactionID: transaction.id, outcome: .committed, reason: nil, recoveredAt: Date())

            case .recoveryRequired:
                return recovery(transaction, reason: "transaction_marked_recovery_required")

            case .rollingBack:
                guard current?.id == old, !pending.contains(where: { isSwitch($0) }) else {
                    return recovery(transaction, reason: "rollback_outcome_unknown")
                }
                return RecoveryReport(transactionID: transaction.id,
                                      outcome: .committed,
                                      reason: "restored_previous_activation",
                                      recoveredAt: Date())

            case .switching:
                guard let intent = pending.first(where: { isSwitch($0) }) ?? entries.first(where: { isSwitch($0) }) else {
                    return recovery(transaction, reason: "switch_intent_missing")
                }
                let hasResult = entries.contains { $0.kind == .result && $0.idempotencyKey == intent.idempotencyKey }
                guard hasResult else { return recovery(transaction, reason: "switch_outcome_unknown") }
                guard current?.id == target || current?.id == old else {
                    return recovery(transaction, reason: "current_activation_unknown")
                }
                return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "switch_result_confirmed", recoveredAt: Date())

            case .restarting, .healthObserving:
                guard current?.id == target else { return recovery(transaction, reason: "post_switch_activation_mismatch") }
                guard let evidence = await processEvidenceProvider?(transaction.id),
                      evidence.activationID == target,
                      evidence.identityConfirmed,
                      evidence.healthy else {
                    return recovery(transaction, reason: "process_identity_or_health_unconfirmed")
                }
                if evidence.observationCompleted {
                    return RecoveryReport(transactionID: transaction.id, outcome: .committed, reason: "health_observation_confirmed", recoveredAt: Date())
                }
                return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "process_adopted_observation_pending", recoveredAt: Date())

            case .backingUp:
                guard current?.id == old else { return recovery(transaction, reason: "backup_phase_current_mismatch") }
                guard let backupID = transaction.backupID, let backupManager else {
                    return recovery(transaction, reason: "backup_result_unknown")
                }
                guard pending.contains(where: { $0.details["operation"] == "backup.create" }) == false else {
                    return recovery(transaction, reason: "backup_result_unknown")
                }
                do {
                    _ = try await backupManager.verify(backupID)
                    return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "backup_verified", recoveredAt: Date())
                } catch {
                    return recovery(transaction, reason: "backup_invalid")
                }

            default:
                guard current?.id == old else { return recovery(transaction, reason: "pre_switch_current_mismatch") }
                if pending.contains(where: { isSwitch($0) }) {
                    return recovery(transaction, reason: "switch_outcome_unknown")
                }
                return RecoveryReport(transactionID: transaction.id, outcome: .ready, reason: "pre_switch_state_preserved", recoveredAt: Date())
            }
        } catch {
            return recovery(transaction, reason: "journal_or_manifest_invalid")
        }
    }

    public func recoverInterrupted(instanceID: InstanceID? = nil) async throws -> [RecoveryReport] {
        let instancesRoot = root.appending("instances") ?? root
        guard FileManager.default.fileExists(atPath: instancesRoot.url.path) else { return [] }
        var reports: [RecoveryReport] = []
        for id in try FileManager.default.contentsOfDirectory(atPath: instancesRoot.url.path).sorted() {
            if let instanceID, id != instanceID.rawValue { continue }
            let updates = instancesRoot.url.appendingPathComponent(id).appendingPathComponent("updates")
            guard FileManager.default.fileExists(atPath: updates.path) else { continue }
            for transaction in try FileManager.default.contentsOfDirectory(atPath: updates.path).sorted() {
                let stateURL = updates.appendingPathComponent(transaction).appendingPathComponent("state.json")
                guard FileManager.default.fileExists(atPath: stateURL.path) else { continue }
                let value = try StorageSupport.jsonDecoder.decode(UpdateTransaction.self, from: Data(contentsOf: stateURL))
                guard value.phase.isActive || value.phase.serializedName == "RECOVERY_REQUIRED" else { continue }
                reports.append(try await reconcile(value))
            }
        }
        return reports
    }

    private func loadEntries(_ transaction: UpdateTransaction) async throws -> [JournalEntry] {
        let directory = AbsolutePath(transaction.journalPath.url.deletingLastPathComponent().path)!
        let journal = TransactionJournal(directory: directory,
                                         transactionID: transaction.id,
                                         instanceID: transaction.instanceID)
        return try await journal.entries()
    }

    private func pendingIntents(_ entries: [JournalEntry]) -> [JournalEntry] {
        let results = Set(entries.filter { $0.kind == .result }.map(\.idempotencyKey))
        return entries.filter { $0.kind == .intent && !results.contains($0.idempotencyKey) }
    }

    private func isSwitch(_ entry: JournalEntry) -> Bool {
        entry.details["operation"] == "activation.switch" || entry.idempotencyKey.contains("activation.switch")
    }

    private func recovery(_ transaction: UpdateTransaction, reason: String) -> RecoveryReport {
        RecoveryReport(transactionID: transaction.id,
                       outcome: .recoveryRequired,
                       reason: reason,
                       recoveredAt: Date())
    }
}
