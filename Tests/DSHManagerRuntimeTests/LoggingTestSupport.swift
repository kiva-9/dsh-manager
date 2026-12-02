import Foundation
import DSHManagerCore
import DSHManagerRuntime

actor RecordingLogStore: LogStoring {
    private(set) var events: [LogEvent] = []

    func append(_ event: LogEvent) async {
        events.append(event)
    }

    func search(_ query: LogSearchQuery) async throws -> [LogEvent] {
        events.filter { event in
            if let instanceID = query.instanceID, event.instanceID != instanceID { return false }
            if !query.levels.isEmpty, !query.levels.contains(event.level) { return false }
            if !query.sources.isEmpty, !query.sources.contains(event.source) { return false }
            if let from = query.from, event.timestamp < from { return false }
            if let to = query.to, event.timestamp > to { return false }
            if let text = query.text, !text.isEmpty,
               event.message.range(of: text, options: .caseInsensitive) == nil { return false }
            return true
        }
    }

    func export(instanceID: InstanceID?, range: DateInterval?) async throws -> URL {
        throw NSError(domain: "LoggingTestSupport", code: 1)
    }

    func rotateIfNeeded() async throws {}
}

final class LoggingTemporaryRoot {
    let url: URL

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dsh-logging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

func loggingEvent(message: String,
                  instanceID: InstanceID? = nil,
                  metadata: [String: String] = [:],
                  id: LogEventID = LogEventID(UUID().uuidString)) -> LogEvent {
    LogEvent(id: id,
             timestamp: Date(timeIntervalSince1970: 1_700_000_000),
             instanceID: instanceID,
             generationID: nil,
             transactionID: nil,
             source: .stdout,
             level: .info,
             message: message,
             metadata: metadata,
             redactionVersion: 1)
}
