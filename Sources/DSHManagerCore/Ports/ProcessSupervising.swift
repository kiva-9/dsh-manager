import Foundation

public protocol ProcessSupervising: Sendable {
    func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle
    func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit
    func stop(handle: ProcessHandle, policy: StopPolicy) async throws -> ProcessExit
    func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle
    func adopt(instanceID: InstanceID) async throws -> ProcessHandle?
    func detach(instanceID: InstanceID) async
    func handle(for instanceID: InstanceID) async -> ProcessHandle?
    func metrics(for instanceID: InstanceID) async -> ProcessMetrics?
}

extension ProcessSupervising {
    public func stop(handle: ProcessHandle, policy: StopPolicy) async throws -> ProcessExit {
        guard await self.handle(for: handle.instanceID) == handle else {
            throw ProcessError(code: "process.identity_mismatch", message: "The confirmed launch is no longer running.",
                               userImpact: "No stop signal was sent.", recoveryActions: [.retry])
        }
        return try await stop(instanceID: handle.instanceID, policy: policy)
    }
}
