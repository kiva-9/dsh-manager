import Foundation
import DSHManagerCore

public enum ActivationSwitchOutcome: Sendable, Hashable {
    case switched(Instance)
    case unchanged
    case unknown
}

public struct ActivationSwitcher: Sendable {
    private let generations: any GenerationStoring
    private let instances: any InstanceStoring

    public init(generations: any GenerationStoring, instances: any InstanceStoring) {
        self.generations = generations
        self.instances = instances
    }

    public func switchTo(_ activation: ActivationRecord,
                         expectedCurrent: ActivationID?,
                         instanceID: InstanceID,
                         expectedRevision: Int) async throws -> ActivationSwitchOutcome {
        do {
            guard let instance = try await instances.instance(id: instanceID) else {
                throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The instance is missing.")
            }
            guard instance.revision == expectedRevision else {
                throw UpdateOperationError(code: "update.revision_conflict", message: "The instance revision changed before activation.")
            }
            let current = try await generations.currentActivation(instanceID: instanceID)
            if current?.id == activation.id { return .switched(instance) }
            guard current?.id == expectedCurrent else {
                throw UpdateOperationError(code: "update.unexpected_current", message: "The current activation does not match the expected activation.")
            }
            let updated = try await generations.activate(activation,
                                                         previousActivationID: expectedCurrent,
                                                         instanceID: instanceID,
                                                         expectedRevision: expectedRevision)
            return .switched(updated)
        } catch {
            let current = try? await generations.currentActivation(instanceID: instanceID)
            if current?.id == activation.id { return .switched(try await requireInstance(instanceID)) }
            if current?.id == expectedCurrent { return .unchanged }
            return .unknown
        }
    }

    public func restore(_ activation: ActivationRecord,
                        expectedCurrent: ActivationID?,
                        instanceID: InstanceID,
                        expectedRevision: Int) async throws -> ActivationSwitchOutcome {
        try await switchTo(activation,
                           expectedCurrent: expectedCurrent,
                           instanceID: instanceID,
                           expectedRevision: expectedRevision)
    }

    private func requireInstance(_ id: InstanceID) async throws -> Instance {
        guard let instance = try await instances.instance(id: id) else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The instance is missing.")
        }
        return instance
    }
}
