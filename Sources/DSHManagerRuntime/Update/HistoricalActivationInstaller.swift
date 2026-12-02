import Foundation
import DSHManagerCore

public struct HistoricalActivationTarget: Sendable, Hashable {
    public let activation: ActivationRecord
    public let runtime: RuntimeGeneration
    public let data: DataGeneration
    public let refreshedCandidate: RegistryCandidate

    public init(activation: ActivationRecord,
                runtime: RuntimeGeneration,
                data: DataGeneration,
                refreshedCandidate: RegistryCandidate) {
        self.activation = activation
        self.runtime = runtime
        self.data = data
        self.refreshedCandidate = refreshedCandidate
    }
}

public struct HistoricalActivationInstaller: Sendable {
    private let registry: any DSHManagerCore.RegistryClient
    private let generations: any GenerationStoring

    public init(registry: any DSHManagerCore.RegistryClient, generations: any GenerationStoring) {
        self.registry = registry
        self.generations = generations
    }

    public func resolve(_ activationID: ActivationID, forceRefresh: Bool = true) async throws -> HistoricalActivationTarget {
        let activation = try await generations.activation(id: activationID)
        let runtime = try await generations.runtime(id: activation.runtimeGenerationID)
        let data = try await generations.data(id: activation.dataGenerationID)
        guard runtime.instanceID == activation.instanceID,
              data.instanceID == activation.instanceID,
              runtime.state == .verified || runtime.state == .active || runtime.state == .retained else {
            throw UpdateOperationError(code: "update.historical_generation_invalid",
                                       message: "The historical activation is not backed by verified generations.")
        }
        let exactVersion = runtime.release.prepared.candidate.version
        let candidate = try await registry.refreshMetadata(for: exactVersion,
                                                           packageName: runtime.release.prepared.candidate.packageName,
                                                           forceRefresh: forceRefresh)
        guard candidate.version == exactVersion,
              candidate.registry.integrity == runtime.release.prepared.candidate.registry.integrity,
              candidate.registry.shasum == runtime.release.prepared.candidate.registry.shasum,
              candidate.packageName == runtime.release.prepared.candidate.packageName else {
            throw UpdateOperationError(code: "update.historical_metadata_mismatch",
                                       message: "The dynamically resolved historical release does not match the retained activation.")
        }
        return HistoricalActivationTarget(activation: activation,
                                          runtime: runtime,
                                          data: data,
                                          refreshedCandidate: candidate)
    }
}
