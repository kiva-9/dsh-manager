import DSHManagerCore
import Foundation

struct LogEntry: Codable, Sendable, Hashable {
    var sequence: UInt64
    var timestamp: Date
    var source: LogSource
    var text: String
    var redactionVersion: Int = 0
}

struct LogSnapshot: Sendable, Hashable {
    var entries: [LogEntry]
    var nextSequence: UInt64
    var droppedCount: UInt64
    var capacity: Int
}

actor LogChannel {
    private let capacity: Int
    private var entries: [LogEntry] = []
    private var nextSequence: UInt64 = 1
    private var droppedCount: UInt64 = 0
    private var subscribers: [UUID: AsyncStream<LogEntry>.Continuation] = [:]

    init(capacity: Int = 256) {
        self.capacity = max(1, capacity)
    }

    func append(text: String, source: LogSource, timestamp: Date = Date()) {
        append(LogEntry(sequence: nextSequence,
                        timestamp: timestamp,
                        source: source,
                        text: text,
                        redactionVersion: 0))
    }

    func append(_ entry: LogEntry) {
        var entry = entry
        entry.sequence = nextSequence
        entry.redactionVersion = 0
        nextSequence &+= 1
        if entries.count == capacity {
            entries.removeFirst()
            droppedCount &+= 1
        }
        entries.append(entry)
        for continuation in subscribers.values {
            continuation.yield(entry)
        }
    }

    func snapshot(after sequence: UInt64 = 0) -> LogSnapshot {
        LogSnapshot(entries: entries.filter { $0.sequence > sequence },
                    nextSequence: nextSequence,
                    droppedCount: droppedCount,
                    capacity: capacity)
    }

    func subscribe(after sequence: UInt64 = 0) -> (UUID, AsyncStream<LogEntry>) {
        let id = UUID()
        let stream = AsyncStream<LogEntry>(bufferingPolicy: .bufferingNewest(256)) { continuation in
            subscribers[id] = continuation
        }
        for entry in entries where entry.sequence > sequence {
            subscribers[id]?.yield(entry)
        }
        return (id, stream)
    }

    func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.finish()
    }

    func finish() {
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }
}
