import Foundation

public protocol LogStoring: Sendable {
    func append(_ event: LogEvent) async
    func search(_ query: LogSearchQuery) async throws -> [LogEvent]
    func export(instanceID: InstanceID?, range: DateInterval?) async throws -> URL
    func rotateIfNeeded() async throws
}
