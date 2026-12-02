import Darwin
import Foundation
import DSHManagerCore

public enum JournalEntryKind: String, Sendable, Codable, Hashable {
    case intent
    case result
    case phase
    case recovery
}

public struct JournalEntry: Sendable, Codable, Hashable {
    public let schemaVersion: Int
    public let sequence: Int
    public let transactionID: UpdateTransactionID
    public let instanceID: InstanceID
    public let kind: JournalEntryKind
    public let idempotencyKey: String
    public let phase: UpdatePhase?
    public let expectedPhase: UpdatePhase?
    public let expectedCurrentActivationID: ActivationID?
    public let targetActivationID: ActivationID?
    public let details: [String: String]
    public let timestamp: Date
    public let checksum: String

    public init(schemaVersion: Int = 1,
                sequence: Int,
                transactionID: UpdateTransactionID,
                instanceID: InstanceID,
                kind: JournalEntryKind,
                idempotencyKey: String,
                phase: UpdatePhase? = nil,
                expectedPhase: UpdatePhase? = nil,
                expectedCurrentActivationID: ActivationID? = nil,
                targetActivationID: ActivationID? = nil,
                details: [String: String] = [:],
                timestamp: Date = Date(),
                checksum: String) {
        self.schemaVersion = schemaVersion
        self.sequence = sequence
        self.transactionID = transactionID
        self.instanceID = instanceID
        self.kind = kind
        self.idempotencyKey = idempotencyKey
        self.phase = phase
        self.expectedPhase = expectedPhase
        self.expectedCurrentActivationID = expectedCurrentActivationID
        self.targetActivationID = targetActivationID
        self.details = details
        self.timestamp = timestamp
        self.checksum = checksum
    }
}

public actor TransactionJournal {
    public nonisolated let directory: AbsolutePath
    public nonisolated let transactionID: UpdateTransactionID
    public nonisolated let instanceID: InstanceID
    public nonisolated let journalURL: URL
    public nonisolated let stateURL: URL

    private let writer: AtomicFileWriter
    private let fileLock = FileLockRegistry()

    public init(directory: AbsolutePath,
                transactionID: UpdateTransactionID,
                instanceID: InstanceID,
                writer: AtomicFileWriter = AtomicFileWriter()) {
        self.directory = directory
        self.transactionID = transactionID
        self.instanceID = instanceID
        self.journalURL = directory.url.appendingPathComponent("journal.jsonl")
        self.stateURL = directory.url.appendingPathComponent("state.json")
        self.writer = writer
    }

    public func appendIntent(idempotencyKey: String,
                             phase: UpdatePhase,
                             expectedPhase: UpdatePhase? = nil,
                             expectedCurrentActivationID: ActivationID? = nil,
                             targetActivationID: ActivationID? = nil,
                             details: [String: String] = [:]) async throws -> JournalEntry {
        let entries = try await entries()
        if let existing = entries.first(where: { $0.kind == .intent && $0.idempotencyKey == idempotencyKey }) {
            guard existing.phase == phase,
                  existing.expectedPhase == expectedPhase,
                  existing.expectedCurrentActivationID == expectedCurrentActivationID,
                  existing.targetActivationID == targetActivationID,
                  existing.details == details else {
                throw journalError("journal.idempotency_conflict", "The idempotency key was reused with different inputs.")
            }
            return existing
        }
        return try await append(kind: .intent,
                                idempotencyKey: idempotencyKey,
                                phase: phase,
                                expectedPhase: expectedPhase,
                                expectedCurrentActivationID: expectedCurrentActivationID,
                                targetActivationID: targetActivationID,
                                details: details)
    }

    public func appendResult(for intent: JournalEntry,
                             phase: UpdatePhase,
                             details: [String: String] = [:]) async throws -> JournalEntry {
        let entries = try await entries()
        guard entries.contains(where: { $0.kind == .intent && $0.sequence == intent.sequence && $0.idempotencyKey == intent.idempotencyKey }) else {
            throw journalError("journal.intent_missing", "A result cannot be recorded without its intent.")
        }
        if let existing = entries.first(where: { $0.kind == .result && $0.idempotencyKey == intent.idempotencyKey }) {
            guard existing.phase == phase, existing.details == details else {
                throw journalError("journal.idempotency_conflict", "The recorded result does not match the repeated result.")
            }
            return existing
        }
        return try await append(kind: .result,
                                idempotencyKey: intent.idempotencyKey,
                                phase: phase,
                                expectedPhase: intent.expectedPhase,
                                expectedCurrentActivationID: intent.expectedCurrentActivationID,
                                targetActivationID: intent.targetActivationID,
                                details: details)
    }

    public func recordPhase(_ phase: UpdatePhase, details: [String: String] = [:]) async throws -> JournalEntry {
        try await append(kind: .phase,
                         idempotencyKey: "phase:\(phase.serializedName):\(UUID().uuidString)",
                         phase: phase,
                         details: details)
    }

    public func performOnce(idempotencyKey: String,
                            phase: UpdatePhase,
                            resultPhase: UpdatePhase? = nil,
                            details: [String: String] = [:],
                            operation: () async throws -> String) async throws -> String {
        let existing = try await entries()
        if let result = existing.first(where: { $0.kind == .result && $0.idempotencyKey == idempotencyKey }) {
            guard let value = result.details["result"] else {
                throw journalError("journal.result_missing", "The recorded operation has no replayable result.")
            }
            return value
        }
        if existing.contains(where: { $0.kind == .intent && $0.idempotencyKey == idempotencyKey }) {
            throw journalError("journal.outcome_unknown", "The operation intent exists without a confirmed result; manual recovery is required.")
        }
        let intent = try await appendIntent(idempotencyKey: idempotencyKey, phase: phase, details: details)
        do {
            let value = try await operation()
            _ = try await appendResult(for: intent, phase: resultPhase ?? phase, details: ["result": value])
            return value
        } catch {
            let code = (error as? DSHManagerError)?.code ?? "operation.failed"
            _ = try? await appendResult(for: intent, phase: resultPhase ?? phase, details: ["errorCode": code])
            throw error
        }
    }

    public func saveState(_ transaction: UpdateTransaction) async throws {
        try await writer.writeAtomically(transaction, to: stateURL, permissions: .privateFile)
    }

    public func loadState() async throws -> UpdateTransaction? {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return nil }
        do {
            return try StorageSupport.jsonDecoder.decode(UpdateTransaction.self, from: Data(contentsOf: stateURL))
        } catch {
            throw journalError("journal.state_corrupt", "The transaction state snapshot is invalid.")
        }
    }

    public func entries() async throws -> [JournalEntry] {
        let lockPath = directory.appending("journal.lock")!
        let lease = try await fileLock.acquire(LockDescriptor(path: lockPath,
                                                              key: "journal:\(transactionID.rawValue)",
                                                              owner: "transaction-journal"),
                                               mode: .exclusive)
        do {
            let entries = try loadEntries()
            await fileLock.release(lease)
            return entries
        } catch {
            await fileLock.release(lease)
            throw error
        }
    }

    public func pendingIntents() async throws -> [JournalEntry] {
        let entries = try await entries()
        let results = Set(entries.filter { $0.kind == .result }.map(\.idempotencyKey))
        return entries.filter { $0.kind == .intent && !results.contains($0.idempotencyKey) }
    }

    private func append(kind: JournalEntryKind,
                        idempotencyKey: String,
                        phase: UpdatePhase,
                        expectedPhase: UpdatePhase? = nil,
                        expectedCurrentActivationID: ActivationID? = nil,
                        targetActivationID: ActivationID? = nil,
                        details: [String: String]) async throws -> JournalEntry {
        _ = try StorageSupport.ensurePrivateDirectory(directory)
        let lockPath = directory.appending("journal.lock")!
        let lease = try await fileLock.acquire(LockDescriptor(path: lockPath,
                                                              key: "journal:\(transactionID.rawValue)",
                                                              owner: "transaction-journal"),
                                               mode: .exclusive)
        do {
            let current = try loadEntries()
            let entry = try makeEntry(sequence: (current.last?.sequence ?? 0) + 1,
                                      kind: kind,
                                      idempotencyKey: idempotencyKey,
                                      phase: phase,
                                      expectedPhase: expectedPhase,
                                      expectedCurrentActivationID: expectedCurrentActivationID,
                                      targetActivationID: targetActivationID,
                                      details: details)
            var data = try StorageSupport.jsonEncoder.encode(entry)
            data.append(0x0A)
            let fd = open(journalURL.path, O_CREAT | O_APPEND | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else {
                throw journalError("journal.open_failed", "The append-only journal cannot be opened.")
            }
            do {
                try StorageSupport.writeAll(data, to: fd)
                guard fsync(fd) == 0 else {
                    throw journalError("journal.sync_failed", "The journal record could not be synchronized.")
                }
            } catch {
                close(fd)
                throw error
            }
            close(fd)
            await fileLock.release(lease)
            return entry
        } catch {
            await fileLock.release(lease)
            throw error
        }
    }

    private func loadEntries() throws -> [JournalEntry] {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return [] }
        try StorageSupport.rejectSymlink(journalURL)
        let data = try Data(contentsOf: journalURL)
        guard !data.isEmpty else { return [] }
        var result: [JournalEntry] = []
        for (offset, line) in data.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            if line.isEmpty && offset == data.split(separator: 0x0A, omittingEmptySubsequences: false).count - 1 { continue }
            do {
                let entry = try StorageSupport.jsonDecoder.decode(JournalEntry.self, from: Data(line))
                guard entry.schemaVersion == 1,
                      entry.transactionID == transactionID,
                      entry.instanceID == instanceID,
                      entry.sequence == result.count + 1,
                      try checksum(entry) == entry.checksum else {
                    throw journalError("journal.checksum_mismatch", "A journal record failed sequence or checksum validation.")
                }
                result.append(entry)
            } catch {
                throw journalError("journal.corrupt", "The append-only journal contains an invalid record.")
            }
        }
        return result
    }

    private func makeEntry(sequence: Int,
                           kind: JournalEntryKind,
                           idempotencyKey: String,
                           phase: UpdatePhase,
                           expectedPhase: UpdatePhase?,
                           expectedCurrentActivationID: ActivationID?,
                           targetActivationID: ActivationID?,
                           details: [String: String]) throws -> JournalEntry {
        let partial = JournalEntry(sequence: sequence,
                                   transactionID: transactionID,
                                   instanceID: instanceID,
                                   kind: kind,
                                   idempotencyKey: idempotencyKey,
                                   phase: phase,
                                   expectedPhase: expectedPhase,
                                   expectedCurrentActivationID: expectedCurrentActivationID,
                                   targetActivationID: targetActivationID,
                                   details: details,
                                   checksum: "")
        return JournalEntry(schemaVersion: partial.schemaVersion,
                            sequence: partial.sequence,
                            transactionID: partial.transactionID,
                            instanceID: partial.instanceID,
                            kind: partial.kind,
                            idempotencyKey: partial.idempotencyKey,
                            phase: partial.phase,
                            expectedPhase: partial.expectedPhase,
                            expectedCurrentActivationID: partial.expectedCurrentActivationID,
                            targetActivationID: partial.targetActivationID,
                            details: partial.details,
                            timestamp: partial.timestamp,
                            checksum: try checksum(partial))
    }

    private func checksum(_ entry: JournalEntry) throws -> String {
        struct Payload: Codable {
            let schemaVersion: Int
            let sequence: Int
            let transactionID: UpdateTransactionID
            let instanceID: InstanceID
            let kind: JournalEntryKind
            let idempotencyKey: String
            let phase: UpdatePhase?
            let expectedPhase: UpdatePhase?
            let expectedCurrentActivationID: ActivationID?
            let targetActivationID: ActivationID?
            let details: [String: String]
            let timestamp: Date
        }
        return try StorageSupport.sha256(Payload(schemaVersion: entry.schemaVersion,
                                                 sequence: entry.sequence,
                                                 transactionID: entry.transactionID,
                                                 instanceID: entry.instanceID,
                                                 kind: entry.kind,
                                                 idempotencyKey: entry.idempotencyKey,
                                                 phase: entry.phase,
                                                 expectedPhase: entry.expectedPhase,
                                                 expectedCurrentActivationID: entry.expectedCurrentActivationID,
                                                 targetActivationID: entry.targetActivationID,
                                                 details: entry.details,
                                                 timestamp: entry.timestamp))
    }

    private func journalError(_ code: String, _ message: String) -> StorageError {
        StorageSupport.storageError(code, message, operation: "journal.access", retryable: false)
    }
}
