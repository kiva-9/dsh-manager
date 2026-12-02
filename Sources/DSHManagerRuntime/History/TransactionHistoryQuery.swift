import Foundation
import DSHManagerCore

public enum TransactionHistoryStatus: String, Codable, Sendable, Hashable {
    case inProgress
    case rollingBack
    case committed
    case restoredPrevious
    case failed
    case deferred
    case recoveryRequired
    case recovered
}

public struct TransactionHistoryEntry: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let transactionID: UpdateTransactionID
    public let instanceID: InstanceID?
    public let transaction: UpdateTransaction?
    public let recovery: RecoveryReport?
    public let status: TransactionHistoryStatus
    public let outcome: UpdateOutcome?
    public let resultingActivationID: ActivationID?
    public let recordedAt: Date
    public let diagnosticReference: String
    public let reasonCode: String?

    public init(id: String,
                transactionID: UpdateTransactionID,
                instanceID: InstanceID?,
                transaction: UpdateTransaction?,
                recovery: RecoveryReport?,
                status: TransactionHistoryStatus,
                outcome: UpdateOutcome?,
                resultingActivationID: ActivationID?,
                recordedAt: Date,
                diagnosticReference: String,
                reasonCode: String?) {
        self.id = id
        self.transactionID = transactionID
        self.instanceID = instanceID
        self.transaction = transaction
        self.recovery = recovery
        self.status = status
        self.outcome = outcome
        self.resultingActivationID = resultingActivationID
        self.recordedAt = recordedAt
        self.diagnosticReference = diagnosticReference
        self.reasonCode = reasonCode
    }
}

public struct TransactionHistoryQuery: Sendable {
    private let coordinator: UpdateCoordinating
    private let recoveryHistoryProvider: @Sendable (InstanceID?) async -> [RecoveryReport]

    public init(coordinator: UpdateCoordinating,
                recoveryHistoryProvider: @escaping @Sendable (InstanceID?) async -> [RecoveryReport] = { _ in [] }) {
        self.coordinator = coordinator
        self.recoveryHistoryProvider = recoveryHistoryProvider
    }

    public func history(instanceID: InstanceID?) async throws -> [TransactionHistoryEntry] {
        let transactions = try await coordinator.history(instanceID: instanceID)
        let recoveries = await recoveryHistoryProvider(instanceID)
        let transactionByID = Dictionary(uniqueKeysWithValues: transactions.map { ($0.id, $0) })
        var entries = transactions.map { transactionEntry(for: $0) }

        for recovery in recoveries {
            let transaction = transactionByID[recovery.transactionID]
            if let instanceID, transaction?.instanceID != instanceID { continue }
            let status: TransactionHistoryStatus
            switch recovery.outcome {
            case .ready, .committed: status = .recovered
            case .recoveryRequired: status = .recoveryRequired
            }
            entries.append(TransactionHistoryEntry(
                id: "recovery:\(recovery.transactionID.rawValue):\(recovery.recoveredAt.timeIntervalSince1970)",
                transactionID: recovery.transactionID,
                instanceID: transaction?.instanceID,
                transaction: nil,
                recovery: recovery,
                status: status,
                outcome: nil,
                resultingActivationID: nil,
                recordedAt: recovery.recoveredAt,
                diagnosticReference: "update-recovery:\(recovery.transactionID.rawValue)",
                reasonCode: recovery.outcome.rawValue
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.recordedAt == rhs.recordedAt { return lhs.id < rhs.id }
            return lhs.recordedAt > rhs.recordedAt
        }
    }

    private static func deferReasonCode(_ reason: DeferReason) -> String {
        switch reason {
        case .taskStateUnknown: return "update.deferred.task_state_unknown"
        case .insufficientSpace: return "update.deferred.insufficient_space"
        case .permissionDenied: return "update.deferred.permission_denied"
        case .compatibility: return "update.deferred.compatibility"
        case .lockContention: return "update.deferred.lock_contention"
        case .instanceRunning: return "update.deferred.instance_running"
        case .backupUnavailable: return "update.deferred.backup_unavailable"
        case .confirmationRequired: return "update.deferred.confirmation_required"
        }
    }

    private func transactionEntry(for transaction: UpdateTransaction) -> TransactionHistoryEntry {
        let status: TransactionHistoryStatus
        let outcome: UpdateOutcome?
        let resultingActivationID: ActivationID?
        let reasonCode: String?
        switch transaction.phase {
        case .committed(let activationID, let kind):
            resultingActivationID = activationID
            switch kind {
            case .updated:
                status = .committed
                outcome = .committed
            case .restoredPrevious:
                status = .restoredPrevious
                outcome = .restoredPrevious
            }
            reasonCode = "update.committed.\(kind.rawValue)"
        case .rollingBack:
            status = .rollingBack
            outcome = nil
            resultingActivationID = nil
            reasonCode = "update.rolling_back"
        case .retryableError(let error):
            status = .failed
            outcome = .failed
            resultingActivationID = nil
            reasonCode = error.code
        case .deferred(let reason):
            status = .deferred
            outcome = .deferred
            resultingActivationID = nil
            reasonCode = Self.deferReasonCode(reason)
        case .recoveryRequired:
            status = .recoveryRequired
            outcome = .failed
            resultingActivationID = nil
            reasonCode = "update.recovery_required"
        default:
            status = .inProgress
            outcome = nil
            resultingActivationID = transaction.targetActivationID
            reasonCode = nil
        }
        return TransactionHistoryEntry(
            id: "transaction:\(transaction.id.rawValue)",
            transactionID: transaction.id,
            instanceID: transaction.instanceID,
            transaction: transaction,
            recovery: nil,
            status: status,
            outcome: outcome,
            resultingActivationID: resultingActivationID,
            recordedAt: transaction.completedAt ?? transaction.updatedAt,
            diagnosticReference: "update-journal:\(transaction.id.rawValue)",
            reasonCode: reasonCode
        )
    }
}
