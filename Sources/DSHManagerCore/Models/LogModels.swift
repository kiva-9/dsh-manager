import Foundation

public enum LogSource: String, Sendable, Codable, Hashable, CaseIterable {
    case manager
    case stdout
    case stderr
    case installer
    case health
    case update
    case backup
    case system
}

public enum LogLevel: String, Sendable, Codable, Hashable, CaseIterable {
    case debug
    case info
    case notice
    case warning
    case error
    case critical
}

public struct LogEvent: Sendable, Codable, Hashable, Identifiable {
    public let id: LogEventID
    public let timestamp: Date
    public let instanceID: InstanceID?
    public let generationID: RuntimeGenerationID?
    public let transactionID: UpdateTransactionID?
    public let source: LogSource
    public let level: LogLevel
    public let message: String
    public let metadata: [String: String]
    public let redactionVersion: Int

    public init(id: LogEventID,
                timestamp: Date,
                instanceID: InstanceID?,
                generationID: RuntimeGenerationID?,
                transactionID: UpdateTransactionID?,
                source: LogSource,
                level: LogLevel,
                message: String,
                metadata: [String: String],
                redactionVersion: Int) {
        self.id = id
        self.timestamp = timestamp
        self.instanceID = instanceID
        self.generationID = generationID
        self.transactionID = transactionID
        self.source = source
        self.level = level
        self.message = message
        self.metadata = metadata
        self.redactionVersion = redactionVersion
    }
}

public struct LogSearchQuery: Sendable, Codable, Hashable {
    public let instanceID: InstanceID?
    public let levels: Set<LogLevel>
    public let sources: Set<LogSource>
    public let from: Date?
    public let to: Date?
    public let text: String?
    public let limit: Int?

    public init(instanceID: InstanceID? = nil,
                levels: Set<LogLevel> = [],
                sources: Set<LogSource> = [],
                from: Date? = nil,
                to: Date? = nil,
                text: String? = nil,
                limit: Int? = nil) {
        self.instanceID = instanceID
        self.levels = levels
        self.sources = sources
        self.from = from
        self.to = to
        self.text = text
        self.limit = limit
    }
}
