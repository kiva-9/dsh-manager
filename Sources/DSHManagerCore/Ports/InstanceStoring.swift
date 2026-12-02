import Foundation

public protocol InstanceStoring: Sendable {
    func snapshot() async throws -> [Instance]
    func instance(id: InstanceID) async throws -> Instance?
    func create(_ draft: InstanceDraft) async throws -> Instance
    func apply(_ patch: InstancePatch, to instanceID: InstanceID, expectedRevision: Int) async throws -> Instance
    func activate(_ activationID: ActivationID,
                  previousActivationID: ActivationID?,
                  instanceID: InstanceID,
                  expectedRevision: Int) async throws -> Instance
    func generations(instanceID: InstanceID) async throws -> [GenerationRecord]
    func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws
    func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport
}
