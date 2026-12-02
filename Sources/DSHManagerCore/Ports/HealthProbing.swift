import Foundation

public protocol HealthProbing: Sendable {
    func probe(handle: ProcessHandle, readyURL: URL?, startupToken: String?) async -> HealthReport
    func observe(handle: ProcessHandle, readyURL: URL, startupToken: String, timeout: Duration) async throws -> HealthReport
    func cancelObservation(instanceID: InstanceID) async
}
