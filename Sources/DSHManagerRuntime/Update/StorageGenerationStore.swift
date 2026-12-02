import Darwin
import Foundation
import DSHManagerCore
import DSHManagerStorage

public struct StorageGenerationStore: GenerationStoring {
    private let root: AbsolutePath
    private let generations: GenerationStore
    private let cloner: DataGenerationCloner
    private let instances: InstanceStore

    public init(root: AbsolutePath,
                generations: GenerationStore,
                cloner: DataGenerationCloner,
                instances: InstanceStore) {
        self.root = root
        self.generations = generations
        self.cloner = cloner
        self.instances = instances
    }

    public func runtime(id: RuntimeGenerationID) async throws -> RuntimeGeneration {
        try await generations.runtime(id: id)
    }

    public func data(id: DataGenerationID) async throws -> DataGeneration {
        try await generations.data(id: id)
    }

    public func activation(id: ActivationID) async throws -> ActivationRecord {
        try await generations.activation(id: id)
    }

    public func currentActivation(instanceID: InstanceID) async throws -> ActivationRecord? {
        try await generations.currentActivation(instanceID: instanceID)
    }

    public func previousActivation(instanceID: InstanceID) async throws -> ActivationRecord? {
        try await generations.previousActivation(instanceID: instanceID)
    }

    public func activations(instanceID: InstanceID) async throws -> [ActivationRecord] {
        let records = try await instances.generations(instanceID: instanceID)
        return try await withThrowingTaskGroup(of: ActivationRecord.self) { group in
            for record in records where record.kind == .activation {
                group.addTask {
                    try await self.activation(id: ActivationID(record.id))
                }
            }
            var result: [ActivationRecord] = []
            for try await value in group { result.append(value) }
            return result.sorted { $0.createdAt < $1.createdAt }
        }
    }

    public func cloneData(from sourceID: DataGenerationID, id: DataGenerationID) async throws -> DataGeneration {
        let source = try await generations.data(id: sourceID)
        return try await cloner.clone(from: source, id: id)
    }

    public func createTemporaryData(instanceID: InstanceID, id: DataGenerationID) async throws -> DataGeneration {
        let dataRoot = root.appending("data-generations") ?? root
        guard let directory = dataRoot.appending(id.rawValue) else {
            throw UpdateOperationError(code: "update.data_path_invalid", message: "The temporary data generation path is invalid.")
        }
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            throw UpdateOperationError(code: "update.data_generation_exists", message: "The temporary data generation already exists.")
        }
        do {
            try FileManager.default.createDirectory(at: directory.url,
                                                     withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: directory.url.appendingPathComponent("dsh-home"),
                                                     withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: directory.url.appendingPathComponent("agents-home"),
                                                     withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let candidate = DataGeneration(id: id,
                                           instanceID: instanceID,
                                           parentID: nil,
                                           directory: directory,
                                           dshHome: directory.appending("dsh-home") ?? directory,
                                           agentsHome: directory.appending("agents-home") ?? directory,
                                           manifestHash: "",
                                           state: .preparing,
                                           createdAt: Date())
            return try await generations.publishData(candidate)
        } catch {
            try? FileManager.default.removeItem(at: directory.url)
            throw error
        }
    }

    public func publishActivation(instanceID: InstanceID,
                                  runtimeGenerationID: RuntimeGenerationID,
                                  dataGenerationID: DataGenerationID,
                                  id: ActivationID) async throws -> ActivationRecord {
        try await generations.publishActivation(instanceID: instanceID,
                                                runtimeGenerationID: runtimeGenerationID,
                                                dataGenerationID: dataGenerationID,
                                                id: id)
    }

    public func activate(_ activation: ActivationRecord,
                         previousActivationID: ActivationID?,
                         instanceID: InstanceID,
                         expectedRevision: Int) async throws -> Instance {
        _ = try await generations.activate(activation,
                                          previousActivationID: previousActivationID,
                                          instanceID: instanceID,
                                          expectedRevision: expectedRevision)
        guard let instance = try await instances.instance(id: instanceID) else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The activated instance is missing.")
        }
        return instance
    }

    public func finishInterruptedRollback(_ activation: ActivationRecord, replaced: ActivationID, revision: Int) async throws {
        _ = try await generations.activate(activation, previousActivationID: replaced, instanceID: activation.instanceID,
                                           expectedRevision: revision, repairingCurrent: true)
    }

    public func dataFingerprint(_ id: DataGenerationID) async throws -> String {
        try await generations.dataFingerprint(id)
    }

    public func deleteRuntime(_ id: RuntimeGenerationID) async throws {
        let generation = try await generations.runtime(id: id)
        let expected = try requiredDirectory("generations", id: id.rawValue)
        guard generation.directory == expected else {
            throw UpdateOperationError(code: "update.generation_path_mismatch", message: "The runtime generation path is not managed.")
        }
        try removeVerifiedDirectory(expected)
    }

    public func deleteData(_ id: DataGenerationID) async throws {
        let generation = try await generations.data(id: id)
        let expected = try requiredDirectory("data-generations", id: id.rawValue)
        guard generation.directory == expected else {
            throw UpdateOperationError(code: "update.generation_path_mismatch", message: "The data generation path is not managed.")
        }
        try removeVerifiedDirectory(expected)
    }

    private func requiredDirectory(_ parent: String, id: String) throws -> AbsolutePath {
        guard let directory = root.appending(parent)?.appending(id) else {
            throw UpdateOperationError(code: "update.generation_path_invalid", message: "The generation path is invalid.")
        }
        return directory
    }

    private func removeVerifiedDirectory(_ directory: AbsolutePath) throws {
        var statValue = stat()
        guard lstat(directory.path, &statValue) == 0, (statValue.st_mode & S_IFMT) == S_IFDIR else {
            throw UpdateOperationError(code: UpdateCode.generationNotFound, message: "The generation directory is missing or unsafe.")
        }
        try FileManager.default.removeItem(at: directory.url)
    }
}
