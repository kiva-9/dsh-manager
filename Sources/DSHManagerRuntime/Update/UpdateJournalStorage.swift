import Foundation
import DSHManagerCore
import DSHManagerStorage

public struct StorageUpdateJournal: UpdateJournaling {
    private let journal: TransactionJournal

    public init(directory: AbsolutePath, transactionID: UpdateTransactionID, instanceID: InstanceID) {
        self.journal = TransactionJournal(directory: directory, transactionID: transactionID, instanceID: instanceID)
    }

    public func appendIntent(idempotencyKey: String,
                             phase: UpdatePhase,
                             expectedPhase: UpdatePhase?,
                             expectedCurrentActivationID: ActivationID?,
                             targetActivationID: ActivationID?,
                             details: [String: String]) async throws -> JournalEntry {
        try await journal.appendIntent(idempotencyKey: idempotencyKey,
                                       phase: phase,
                                       expectedPhase: expectedPhase,
                                       expectedCurrentActivationID: expectedCurrentActivationID,
                                       targetActivationID: targetActivationID,
                                       details: details)
    }

    public func appendResult(for intent: JournalEntry, phase: UpdatePhase, details: [String: String]) async throws -> JournalEntry {
        try await journal.appendResult(for: intent, phase: phase, details: details)
    }

    public func recordPhase(_ phase: UpdatePhase, details: [String: String]) async throws -> JournalEntry {
        try await journal.recordPhase(phase, details: details)
    }

    public func saveState(_ transaction: UpdateTransaction) async throws {
        try await journal.saveState(transaction)
    }

    public func loadState() async throws -> UpdateTransaction? {
        try await journal.loadState()
    }

    public func entries() async throws -> [JournalEntry] {
        try await journal.entries()
    }

    public func pendingIntents() async throws -> [JournalEntry] {
        try await journal.pendingIntents()
    }
}

public struct StorageUpdateTransactionArchive: UpdateTransactionArchiving {
    private let root: AbsolutePath

    public init(root: AbsolutePath) {
        self.root = root
    }

    public func activeTransactions() async throws -> [UpdateTransaction] {
        try await transactions(instanceID: nil).filter {
            $0.phase.isActive || $0.phase.serializedName == "RECOVERY_REQUIRED"
        }
    }

    public func transactions(instanceID: InstanceID?) async throws -> [UpdateTransaction] {
        let instancesRoot = root.appending("instances") ?? root
        guard FileManager.default.fileExists(atPath: instancesRoot.path) else { return [] }
        var result: [UpdateTransaction] = []
        for directoryID in try FileManager.default.contentsOfDirectory(atPath: instancesRoot.path).sorted() {
            if let instanceID, directoryID.caseInsensitiveCompare(instanceID.rawValue) != .orderedSame { continue }
            let updates = instancesRoot.url.appendingPathComponent(directoryID).appendingPathComponent("updates")
            guard FileManager.default.fileExists(atPath: updates.path) else { continue }
            for transactionID in try FileManager.default.contentsOfDirectory(atPath: updates.path).sorted() {
                let stateURL = updates.appendingPathComponent(transactionID).appendingPathComponent("state.json")
                guard FileManager.default.fileExists(atPath: stateURL.path) else { continue }
                let transaction = try JSONDecoder().decode(UpdateTransaction.self, from: Data(contentsOf: stateURL))
                if transaction.restoredBackupID != nil,
                   transaction.instanceID.rawValue.caseInsensitiveCompare(directoryID) != .orderedSame ||
                   transaction.id.rawValue.caseInsensitiveCompare(transactionID) != .orderedSame {
                    throw UpdateOperationError(code: "recovery.journal_owner_mismatch", message: "The transaction does not belong to this journal directory.")
                }
                if instanceID == nil || transaction.instanceID == instanceID { result.append(transaction) }
            }
        }
        return result.sorted { $0.createdAt < $1.createdAt }
    }

    public func transaction(id: UpdateTransactionID) async throws -> UpdateTransaction? {
        try await transactions(instanceID: nil).first { $0.id == id }
    }
}

@Sendable public func storageJournalFactory(_ transactionID: UpdateTransactionID,
                                  _ instanceID: InstanceID,
                                  _ directory: AbsolutePath) -> any UpdateJournaling {
    StorageUpdateJournal(directory: directory, transactionID: transactionID, instanceID: instanceID)
}
