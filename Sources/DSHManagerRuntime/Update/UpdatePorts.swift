import Foundation
import DSHManagerCore
import DSHManagerStorage

public protocol GenerationStoring: Sendable {
    func runtime(id: RuntimeGenerationID) async throws -> RuntimeGeneration
    func data(id: DataGenerationID) async throws -> DataGeneration
    func activation(id: ActivationID) async throws -> ActivationRecord
    func currentActivation(instanceID: InstanceID) async throws -> ActivationRecord?
    func previousActivation(instanceID: InstanceID) async throws -> ActivationRecord?
    func activations(instanceID: InstanceID) async throws -> [ActivationRecord]
    func cloneData(from sourceID: DataGenerationID, id: DataGenerationID) async throws -> DataGeneration
    func createTemporaryData(instanceID: InstanceID, id: DataGenerationID) async throws -> DataGeneration
    func publishActivation(instanceID: InstanceID,
                           runtimeGenerationID: RuntimeGenerationID,
                           dataGenerationID: DataGenerationID,
                           id: ActivationID) async throws -> ActivationRecord
    func activate(_ activation: ActivationRecord,
                  previousActivationID: ActivationID?,
                  instanceID: InstanceID,
                  expectedRevision: Int) async throws -> Instance
    func finishInterruptedRollback(_ activation: ActivationRecord, replaced: ActivationID, revision: Int) async throws
    func dataFingerprint(_ id: DataGenerationID) async throws -> String
    func deleteRuntime(_ id: RuntimeGenerationID) async throws
    func deleteData(_ id: DataGenerationID) async throws
}

extension GenerationStoring {
    public func finishInterruptedRollback(_ activation: ActivationRecord, replaced: ActivationID, revision: Int) async throws {
        throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
    }
}

public protocol UpdateJournaling: Sendable {
    func appendIntent(idempotencyKey: String,
                      phase: UpdatePhase,
                      expectedPhase: UpdatePhase?,
                      expectedCurrentActivationID: ActivationID?,
                      targetActivationID: ActivationID?,
                      details: [String: String]) async throws -> JournalEntry
    func appendResult(for intent: JournalEntry, phase: UpdatePhase, details: [String: String]) async throws -> JournalEntry
    func recordPhase(_ phase: UpdatePhase, details: [String: String]) async throws -> JournalEntry
    func saveState(_ transaction: UpdateTransaction) async throws
    func loadState() async throws -> UpdateTransaction?
    func entries() async throws -> [JournalEntry]
    func pendingIntents() async throws -> [JournalEntry]
}

public protocol UpdateTransactionArchiving: Sendable {
    func activeTransactions() async throws -> [UpdateTransaction]
    func transactions(instanceID: InstanceID?) async throws -> [UpdateTransaction]
    func transaction(id: UpdateTransactionID) async throws -> UpdateTransaction?
}

extension UpdateTransactionArchiving {
    public func transactions(instanceID: InstanceID?) async throws -> [UpdateTransaction] {
        try await activeTransactions().filter { instanceID == nil || $0.instanceID == instanceID }
    }

    public func transaction(id: UpdateTransactionID) async throws -> UpdateTransaction? {
        try await transactions(instanceID: nil).first { $0.id == id }
    }
}

public typealias UpdateJournalFactory = @Sendable (UpdateTransactionID, InstanceID, AbsolutePath) -> any UpdateJournaling

public struct StartupEvidence: Sendable, Hashable {
    public let readyURL: URL?
    public let startupToken: String?

    public init(readyURL: URL?, startupToken: String?) {
        self.readyURL = readyURL
        self.startupToken = startupToken
    }
}

public protocol StartupEvidenceProviding: Sendable {
    func evidence(for handle: ProcessHandle) async throws -> StartupEvidence
}

public protocol DiskSpaceProviding: Sendable {
    func availableBytes(at path: AbsolutePath) async throws -> Int64
}

public struct ImportantUsageDiskSpaceProbe: DiskSpaceProviding {
    public init() {}

    public func availableBytes(at path: AbsolutePath) async throws -> Int64 {
        let values = try path.url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let available = values.volumeAvailableCapacityForImportantUsage else {
            throw DSHManagerError.storage(StorageError(
                code: "storage.space_unknown",
                message: "Important-usage free space is unavailable.",
                diagnosticContext: DiagnosticContext(operation: "disk.available", errorCategory: "storage"),
                isRetryable: true,
                userImpact: "The operation was not started because free space could not be verified.",
                recoveryActions: [.retry, .freeSpace]
            ))
        }
        return max(0, available)
    }
}

public protocol BackupSizing: Sendable {
    func estimatedBytes(instanceID: InstanceID, scope: [BackupScope]) async throws -> Int64
}

public protocol UpdatePortChecking: Sendable {
    func isAvailable(_ instance: Instance) async -> Bool
}

public protocol TransactionRecoveryServicing: Sendable {
    func recoverInterruptedTransactions() async throws -> [RecoveryReport]
}

public struct UpdateOperationError: Error, Sendable, CustomStringConvertible {
    public let code: String
    public let message: String
    public let outcomeUnknown: Bool

    public init(code: String, message: String, outcomeUnknown: Bool = false) {
        self.code = code
        self.message = message
        self.outcomeUnknown = outcomeUnknown
    }

    public var description: String { "\(code): \(message)" }
}

public struct RecoveryRequiredError: Error, Sendable, CustomStringConvertible {
    public let reason: RecoveryReason

    public init(reason: RecoveryReason) {
        self.reason = reason
    }

    public var description: String { "recovery.required: \(reason)" }
}

public enum UpdateCode {
    public static let transactionActive = "update.transaction_active"
    public static let transactionNotFound = "update.transaction_not_found"
    public static let invalidPhase = "update.invalid_phase"
    public static let confirmationRequired = "update.confirmation_required"
    public static let instanceRunning = "update.instance_running"
    public static let stopTimeout = "update.stop_timeout"
    public static let backupInvalid = "update.backup_invalid"
    public static let insufficientSpace = "update.insufficient_space"
    public static let smokeFailed = "update.smoke_failed"
    public static let healthFailed = "update.health_failed"
    public static let switchUnknown = "update.switch_outcome_unknown"
    public static let processIdentityLost = "update.process_identity_lost"
    public static let portUnavailable = "update.port_unavailable"
    public static let generationNotFound = "update.generation_not_found"
    public static let generationProtected = "update.generation_protected"
    public static let sourceDataChanged = "update.source_data_changed"
}

public func updateError(_ code: String,
                        _ message: String,
                        operation: String = "update.operation",
                        retryable: Bool = false,
                        actions: [RecoveryAction] = [.retry, .exportDiagnostics]) -> UpdateError {
    UpdateError(code: code,
                message: message,
                diagnosticContext: DiagnosticContext(operation: operation, errorCategory: "update"),
                isRetryable: retryable,
                userImpact: "The update transaction was not committed.",
                recoveryActions: actions)
}
