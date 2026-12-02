import Foundation
import DSHManagerCore

public struct UpdatePreflightContext: Sendable, Hashable {
    public let instance: Instance
    public let target: ResolvedRelease
    public let expectedRevision: Int
    public let confirmation: InstallConfirmation?
    public let taskEvidence: TaskEvidence
    public let processRunning: Bool
    public let portAvailable: Bool
    public let availableBytes: Int64
    public let requiredBytes: Int64

    public init(instance: Instance,
                target: ResolvedRelease,
                expectedRevision: Int,
                confirmation: InstallConfirmation?,
                taskEvidence: TaskEvidence,
                processRunning: Bool,
                portAvailable: Bool,
                availableBytes: Int64,
                requiredBytes: Int64) {
        self.instance = instance
        self.target = target
        self.expectedRevision = expectedRevision
        self.confirmation = confirmation
        self.taskEvidence = taskEvidence
        self.processRunning = processRunning
        self.portAvailable = portAvailable
        self.availableBytes = availableBytes
        self.requiredBytes = requiredBytes
    }
}

public enum UpdatePreflightResult: Sendable, Hashable {
    case approved
    case deferred(DeferReason)
}

public struct UpdatePreflight: Sendable {
    public init() {}

    public func evaluate(_ context: UpdatePreflightContext) -> UpdatePreflightResult {
        guard context.instance.revision == context.expectedRevision else {
            return .deferred(.lockContention)
        }
        guard context.target.prepared.compatibility.isCompatible else {
            return .deferred(.compatibility)
        }
        guard context.portAvailable else {
            return .deferred(.lockContention)
        }
        guard context.availableBytes >= context.requiredBytes else {
            return .deferred(.insufficientSpace(requiredBytes: context.requiredBytes,
                                                availableBytes: context.availableBytes))
        }
        guard context.taskEvidence.source == .unsupported,
              context.taskEvidence.coverage == .none,
              context.taskEvidence.expiresAt == nil else {
            return .deferred(.compatibility)
        }
        guard let confirmation = context.confirmation, confirmation.canActivate else {
            if context.processRunning { return .deferred(.taskStateUnknown) }
            return .deferred(.confirmationRequired)
        }
        return .approved
    }
}

/// The disk pointer, instance record and any live writer must describe the same generation pair.
func verifiedUpdateSource(_ instance: Instance, generations: any GenerationStoring,
                          supervisor: any ProcessSupervising) async throws -> (activation: ActivationRecord?, handle: ProcessHandle?) {
    let activation = try await generations.currentActivation(instanceID: instance.id)
    var writer = await supervisor.handle(for: instance.id)
    if writer == nil { writer = try await supervisor.adopt(instanceID: instance.id) }
    guard instance.currentActivationID == activation?.id, activation == nil || activation?.instanceID == instance.id else {
        throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
    }
    if let writer {
        guard writer.instanceID == instance.id, writer.activationID == activation?.id,
              writer.runtimeGenerationID == activation?.runtimeGenerationID,
              writer.dataGenerationID == activation?.dataGenerationID else { throw RecoveryRequiredError(reason: .processIdentityLost) }
    }
    return (activation, writer)
}
