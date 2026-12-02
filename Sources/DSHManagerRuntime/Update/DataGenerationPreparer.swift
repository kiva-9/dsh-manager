import Foundation
import DSHManagerCore

public struct PreparedActivation: Sendable, Hashable {
    public let runtime: RuntimeGeneration
    public let data: DataGeneration
    public let activation: ActivationRecord

    public init(runtime: RuntimeGeneration, data: DataGeneration, activation: ActivationRecord) {
        self.runtime = runtime
        self.data = data
        self.activation = activation
    }
}

public struct DataGenerationPreparer: Sendable {
    private let generations: any GenerationStoring

    public init(generations: any GenerationStoring) {
        self.generations = generations
    }

    public func prepare(instanceID: InstanceID,
                        runtimeGenerationID: RuntimeGenerationID,
                        sourceDataGenerationID: DataGenerationID,
                        newDataGenerationID: DataGenerationID = DataGenerationID(UUID().uuidString),
                        activationID: ActivationID = ActivationID(UUID().uuidString)) async throws -> PreparedActivation {
        let runtime = try await generations.runtime(id: runtimeGenerationID)
        let source = try await generations.data(id: sourceDataGenerationID)
        guard runtime.instanceID == instanceID, source.instanceID == instanceID else {
            throw UpdateOperationError(code: "update.generation_ownership", message: "Generation ownership does not match the instance.")
        }
        let sourceBefore = try await generations.dataFingerprint(source.id)
        let data = try await generations.cloneData(from: source.id, id: newDataGenerationID)
        let sourceAfter = try await generations.dataFingerprint(source.id)
        guard sourceBefore == sourceAfter else {
            throw UpdateOperationError(code: UpdateCode.sourceDataChanged,
                                       message: "The source data generation changed while the new generation was prepared.")
        }
        guard data.parentID == source.id, data.dshHome != source.dshHome, data.agentsHome != source.agentsHome else {
            throw UpdateOperationError(code: "update.data_generation_invalid", message: "The prepared data generation is not an isolated child.")
        }
        let activation = try await generations.publishActivation(instanceID: instanceID,
                                                                  runtimeGenerationID: runtime.id,
                                                                  dataGenerationID: data.id,
                                                                  id: activationID)
        return PreparedActivation(runtime: runtime, data: data, activation: activation)
    }
}
