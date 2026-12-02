import Foundation
import DSHManagerCore
import DSHManagerStorage

public struct StructuredLogRecord: Codable, Sendable, Hashable {
    public let schemaVersion: Int
    public let eventId: String
    public let timestamp: Date
    public let severity: String
    public let component: String
    public let instanceId: String?
    public let transactionId: String?
    public let launchId: String?
    public let generationId: String?
    public let backupId: String?
    public let phaseFrom: String?
    public let phaseTo: String?
    public let reasonCode: String?
    public let durationMs: Int64?
    public let message: String
    public let evidence: [String: String]
    public let redactionVersion: Int

    public init(schemaVersion: Int = 1,
                eventId: String,
                timestamp: Date,
                severity: String,
                component: String,
                instanceId: String? = nil,
                transactionId: String? = nil,
                launchId: String? = nil,
                generationId: String? = nil,
                backupId: String? = nil,
                phaseFrom: String? = nil,
                phaseTo: String? = nil,
                reasonCode: String? = nil,
                durationMs: Int64? = nil,
                message: String,
                evidence: [String: String],
                redactionVersion: Int) {
        self.schemaVersion = schemaVersion
        self.eventId = eventId
        self.timestamp = timestamp
        self.severity = severity
        self.component = component
        self.instanceId = instanceId
        self.transactionId = transactionId
        self.launchId = launchId
        self.generationId = generationId
        self.backupId = backupId
        self.phaseFrom = phaseFrom
        self.phaseTo = phaseTo
        self.reasonCode = reasonCode
        self.durationMs = durationMs
        self.message = message
        self.evidence = evidence
        self.redactionVersion = redactionVersion
    }
}

/// Actor-owned structured logging boundary. Raw events never reach LogStore.
public actor StructuredLogger {
    public static let allowedMetadataKeys: Set<String> = [
        "operation", "error_category", "pid", "pgid", "start_time", "executable_identity",
        "path", "bytes", "retry_count", "http_status", "cookie_present", "has_current_ready_log",
        "api_capability", "backup_hash", "lock_state", "exit_code", "signal", "stop_reason",
        "phase_from", "phase_to", "reason_code", "duration_ms", "launch_id", "backup_id",
        "generation_id", "transaction_id", "instance_id", "current_step", "total_bytes",
        "processed_bytes", "is_indeterminate", "package_name", "version", "node_version",
        "node_abi", "manifest_hash", "state", "role", "source"
    ]

    private let store: LogStoring
    private let redactor: SecretRedactor
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> LogEventID

    public init(store: LogStoring,
                redactor: SecretRedactor = SecretRedactor(),
                now: @escaping @Sendable () -> Date = Date.init,
                makeID: @escaping @Sendable () -> LogEventID = { LogEventID(UUID().uuidString) }) {
        self.store = store
        self.redactor = redactor
        self.now = now
        self.makeID = makeID
    }

    public func registerSecret(_ secret: String) {
        redactor.registerSecret(secret)
    }

    public func record(source: LogSource,
                       level: LogLevel,
                       message: String,
                       instanceID: InstanceID? = nil,
                       generationID: RuntimeGenerationID? = nil,
                       transactionID: UpdateTransactionID? = nil,
                       launchID: LaunchID? = nil,
                       backupID: BackupID? = nil,
                       phaseFrom: String? = nil,
                       phaseTo: String? = nil,
                       reasonCode: String? = nil,
                       durationMs: Int64? = nil,
                       metadata: [String: String] = [:],
                       timestamp: Date? = nil) -> StructuredLogRecord {
        var evidence = filteredMetadata(metadata)
        evidence["launch_id"] = launchID?.rawValue ?? evidence["launch_id"]
        evidence["backup_id"] = backupID?.rawValue ?? evidence["backup_id"]
        evidence["generation_id"] = generationID?.rawValue ?? evidence["generation_id"]
        evidence["transaction_id"] = transactionID?.rawValue ?? evidence["transaction_id"]
        evidence["instance_id"] = instanceID?.rawValue ?? evidence["instance_id"]
        evidence["phase_from"] = phaseFrom ?? evidence["phase_from"]
        evidence["phase_to"] = phaseTo ?? evidence["phase_to"]
        evidence["reason_code"] = reasonCode ?? evidence["reason_code"]
        if let durationMs, durationMs >= 0 { evidence["duration_ms"] = String(durationMs) }
        let redactedEvidence = redactor.redactMetadata(evidence)
        return StructuredLogRecord(
            eventId: makeID().rawValue,
            timestamp: timestamp ?? now(),
            severity: level.rawValue,
            component: source.rawValue,
            instanceId: instanceID?.rawValue,
            transactionId: transactionID?.rawValue,
            launchId: launchID?.rawValue,
            generationId: generationID?.rawValue,
            backupId: backupID?.rawValue,
            phaseFrom: phaseFrom.map(redactor.redact),
            phaseTo: phaseTo.map(redactor.redact),
            reasonCode: reasonCode.map(redactor.redact),
            durationMs: durationMs.flatMap { $0 >= 0 ? $0 : nil },
            message: redactor.redact(message),
            evidence: redactedEvidence,
            redactionVersion: SecretRedactor.currentVersion
        )
    }

    @discardableResult
    public func log(source: LogSource,
                    level: LogLevel,
                    message: String,
                    instanceID: InstanceID? = nil,
                    generationID: RuntimeGenerationID? = nil,
                    transactionID: UpdateTransactionID? = nil,
                    launchID: LaunchID? = nil,
                    backupID: BackupID? = nil,
                    phaseFrom: String? = nil,
                    phaseTo: String? = nil,
                    reasonCode: String? = nil,
                    durationMs: Int64? = nil,
                    metadata: [String: String] = [:],
                    timestamp: Date? = nil) async throws -> LogEvent {
        let record = record(source: source,
                            level: level,
                            message: message,
                            instanceID: instanceID,
                            generationID: generationID,
                            transactionID: transactionID,
                            launchID: launchID,
                            backupID: backupID,
                            phaseFrom: phaseFrom,
                            phaseTo: phaseTo,
                            reasonCode: reasonCode,
                            durationMs: durationMs,
                            metadata: metadata,
                            timestamp: timestamp)
        let event = record.event(source: source, level: level)
        try assertSafe(event)
        await store.append(event)
        return event
    }

    /// Redacts an already-created event while preserving its identity and ordering.
    @discardableResult
    public func persist(_ event: LogEvent) async throws -> LogEvent {
        let redacted = LogEvent(
            id: event.id,
            timestamp: event.timestamp,
            instanceID: event.instanceID,
            generationID: event.generationID,
            transactionID: event.transactionID,
            source: event.source,
            level: event.level,
            message: redactor.redact(event.message),
            metadata: redactor.redactMetadata(filteredMetadata(event.metadata)),
            redactionVersion: SecretRedactor.currentVersion
        )
        try assertSafe(redacted)
        await store.append(redacted)
        return redacted
    }

    private func filteredMetadata(_ metadata: [String: String]) -> [String: String] {
        metadata.filter { Self.allowedMetadataKeys.contains($0.key) }
    }

    private func assertSafe(_ event: LogEvent) throws {
        var text = event.message
        for key in event.metadata.keys.sorted() {
            text += "\n" + key + "=" + event.metadata[key]!
        }
        try redactor.assertNoSecrets(text)
    }
}

extension StructuredLogRecord {
    fileprivate func event(source: LogSource, level: LogLevel) -> LogEvent {
        LogEvent(id: LogEventID(eventId),
                 timestamp: timestamp,
                 instanceID: instanceId.map { InstanceID(rawValue: $0) },
                 generationID: generationId.map { RuntimeGenerationID(rawValue: $0) },
                 transactionID: transactionId.map { UpdateTransactionID(rawValue: $0) },
                 source: source,
                 level: level,
                 message: message,
                 metadata: evidence,
                 redactionVersion: redactionVersion)
    }
}
