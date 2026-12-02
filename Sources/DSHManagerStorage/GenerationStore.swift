import CryptoKit
import Darwin
import Foundation
import DSHManagerCore

public struct GenerationFileEntry: Sendable, Codable, Hashable {
    public let path: RelativePath
    public let sha256: String
    public let size: Int64
    public let mode: UInt16

    public init(path: RelativePath, sha256: String, size: Int64, mode: UInt16) {
        self.path = path
        self.sha256 = sha256
        self.size = size
        self.mode = mode
    }
}

public struct RuntimeGenerationManifest: Sendable, Codable, Hashable {
    public let schemaVersion: Int
    public let generation: RuntimeGeneration
    public let files: [GenerationFileEntry]

    public init(schemaVersion: Int = 1, generation: RuntimeGeneration, files: [GenerationFileEntry]) {
        self.schemaVersion = schemaVersion
        self.generation = generation
        self.files = files
    }
}

public struct DataGenerationManifest: Sendable, Codable, Hashable {
    public let schemaVersion: Int
    public let generation: DataGeneration
    public let files: [GenerationFileEntry]

    public init(schemaVersion: Int = 1, generation: DataGeneration, files: [GenerationFileEntry]) {
        self.schemaVersion = schemaVersion
        self.generation = generation
        self.files = files
    }
}

public struct ActivationManifest: Sendable, Codable, Hashable {
    public let schemaVersion: Int
    public let activation: ActivationRecord
    public let files: [GenerationFileEntry]

    public init(schemaVersion: Int = 1, activation: ActivationRecord, files: [GenerationFileEntry] = []) {
        self.schemaVersion = schemaVersion
        self.activation = activation
        self.files = files
    }
}

public actor GenerationStore {
    let root: AbsolutePath
    private let writer: AtomicFileWriter
    private let locks: FileLockRegistry
    private let instanceStore: InstanceStore

    public init(root: AbsolutePath,
                writer: AtomicFileWriter = AtomicFileWriter(),
                locks: FileLockRegistry = FileLockRegistry(),
                instanceStore: InstanceStore) {
        self.root = root
        self.writer = writer
        self.locks = locks
        self.instanceStore = instanceStore
    }

    public func publishRuntime(_ generation: RuntimeGeneration,
                               files: [GenerationFileEntry]? = nil) async throws -> RuntimeGeneration {
        guard generation.state == .staging || generation.state == .verified else {
            throw StorageSupport.storageError("generation.invalid_state", "Only staging or verified runtimes can be published.",
                                               operation: "generation.publishRuntime")
        }
        let directory = try generationDirectory(.runtime, id: generation.id.rawValue)
        guard generation.directory == directory else {
            throw StorageSupport.storageError("generation.path_mismatch", "The runtime generation directory does not match its identity.",
                                               operation: "generation.publishRuntime")
        }
        let manifestURL = directory.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            return try readRuntimeManifest(at: manifestURL).generation
        }
        let entries = try files ?? enumerateFiles(in: directory)
        try validateEntries(entries, in: directory)
        let normalized = Self.replacing(generation, manifestHash: "", state: .verified)
        let hash = try runtimeHash(normalized, files: entries)
        let published = Self.replacing(generation, manifestHash: hash, state: .verified)
        let manifest = RuntimeGenerationManifest(generation: published, files: entries)
        try await writer.writeAtomically(manifest, to: manifestURL, permissions: .privateFile)
        return published
    }

    public func publishData(_ generation: DataGeneration,
                            files: [GenerationFileEntry]? = nil) async throws -> DataGeneration {
        guard generation.state == .preparing || generation.state == .verified else {
            throw StorageSupport.storageError("generation.invalid_state", "Only preparing or verified data generations can be published.",
                                               operation: "generation.publishData")
        }
        let directory = try generationDirectory(.data, id: generation.id.rawValue)
        guard generation.directory == directory,
              generation.dshHome == directory.appending("dsh-home"),
              generation.agentsHome == directory.appending("agents-home") else {
            throw StorageSupport.storageError("generation.path_mismatch", "The data generation paths do not match its identity.",
                                               operation: "generation.publishData")
        }
        // Existing homes can contain live DSH state. Verify their identity
        // before creating any directories on a retry.
        for path in [directory.url.deletingLastPathComponent(), directory.url,
                     generation.dshHome.url, generation.agentsHome.url] {
            try StorageSupport.rejectSymlink(path)
        }
        let manifestURL = directory.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            let existing = try readDataManifest(at: manifestURL).generation
            guard existing.instanceID == generation.instanceID, existing.parentID == generation.parentID else {
                throw StorageSupport.storageError("generation.instance_mismatch", "The published data generation has a different owner or parent.",
                                                   operation: "generation.publishData")
            }
            return existing
        }
        _ = try StorageSupport.ensurePrivateDirectory(generation.dshHome)
        _ = try StorageSupport.ensurePrivateDirectory(generation.agentsHome)
        let entries = try files ?? enumerateFiles(in: directory)
        try validateEntries(entries, in: directory)
        let normalized = Self.replacing(generation, manifestHash: "", state: .verified)
        let hash = try dataHash(normalized, files: entries)
        let published = Self.replacing(generation, manifestHash: hash, state: .verified)
        let manifest = DataGenerationManifest(generation: published, files: entries)
        try await writer.writeAtomically(manifest, to: manifestURL, permissions: .privateFile)
        return published
    }

    public func publishActivation(instanceID: InstanceID,
                                  runtimeGenerationID: RuntimeGenerationID,
                                  dataGenerationID: DataGenerationID,
                                  id: ActivationID = ActivationID(UUID().uuidString),
                                  activatedAt: Date? = nil) async throws -> ActivationRecord {
        let runtime = try readRuntimeManifest(at: generationDirectory(.runtime, id: runtimeGenerationID.rawValue)
            .appendingPathComponent("manifest.json")).generation
        let data = try readDataManifest(at: generationDirectory(.data, id: dataGenerationID.rawValue)
            .appendingPathComponent("manifest.json")).generation
        guard runtime.instanceID == instanceID, data.instanceID == instanceID else {
            throw StorageSupport.storageError("generation.instance_mismatch", "Generation ownership does not match the activation instance.",
                                               operation: "activation.publish")
        }
        let directory = try activationDirectory(id)
        let existed = FileManager.default.fileExists(atPath: directory.path)
        if existed {
            return try readActivationManifest(at: directory.appendingPathComponent("manifest.json")).activation
        }
        _ = try StorageSupport.ensurePrivateDirectory(directory)
        let placeholder = ActivationRecord(id: id,
                                           instanceID: instanceID,
                                           runtimeGenerationID: runtimeGenerationID,
                                           dataGenerationID: dataGenerationID,
                                           manifestHash: "",
                                           createdAt: Date(),
                                           activatedAt: activatedAt)
        let hash = try activationHash(placeholder)
        let activation = Self.replacing(placeholder, manifestHash: hash)
        try await writer.writeAtomically(ActivationManifest(activation: activation),
                                         to: directory.appendingPathComponent("manifest.json"),
                                         permissions: .privateFile)
        try createRelativeSymlink("../../generations/\(runtimeGenerationID.rawValue)",
                                  at: directory.appendingPathComponent("runtime"))
        try createRelativeSymlink("../../data-generations/\(dataGenerationID.rawValue)",
                                  at: directory.appendingPathComponent("data"))
        return activation
    }

    public func runtime(id: RuntimeGenerationID) async throws -> RuntimeGeneration {
        try readRuntimeManifest(at: generationDirectory(.runtime, id: id.rawValue)
            .appendingPathComponent("manifest.json")).generation
    }

    public func data(id: DataGenerationID) async throws -> DataGeneration {
        try readDataManifest(at: generationDirectory(.data, id: id.rawValue)
            .appendingPathComponent("manifest.json")).generation
    }

    public func dataFingerprint(_ id: DataGenerationID) async throws -> String {
        let generation = try await data(id: id)
        return try StorageSupport.sha256(GenerationManifestCodec.snapshot(in: generation.directory.url))
    }

    public func activation(id: ActivationID) async throws -> ActivationRecord {
        try readActivationManifest(at: activationDirectory(id).appendingPathComponent("manifest.json")).activation
    }

    public func currentActivation(instanceID: InstanceID) async throws -> ActivationRecord? {
        try linkedActivation(named: "current", instanceID: instanceID)
    }

    public func previousActivation(instanceID: InstanceID) async throws -> ActivationRecord? {
        try linkedActivation(named: "previous", instanceID: instanceID)
    }

    public func activate(_ activation: ActivationRecord,
                         previousActivationID: ActivationID?,
                         instanceID: InstanceID,
                         expectedRevision: Int,
                         repairingCurrent: Bool = false) async throws -> ActivationRecord {
        let instance = try await instanceStore.instance(id: instanceID)
        guard let instance, instance.revision == expectedRevision else {
            throw StorageSupport.storageError("instance.revision_conflict", "The instance revision changed before activation.",
                                               operation: "activation.switch")
        }
        if repairingCurrent, instance.currentActivationID != previousActivationID, instance.currentActivationID != activation.id {
            throw StorageSupport.storageError("activation.unexpected_current", "The instance record changed before reconciliation.",
                                              operation: "activation.reconcile")
        }
        let verified = try await self.activation(id: activation.id)
        guard verified == activation, verified.instanceID == instanceID else {
            throw StorageSupport.storageError("generation.manifest_mismatch", "The activation manifest does not match the requested activation.",
                                               operation: "activation.switch")
        }
        let instanceDirectory = root.appending("instances")!.appending(instanceID.rawValue)!
        _ = try await instanceStore.activate(activation.id,
                                             previousActivationID: previousActivationID,
                                             instanceID: instanceID,
                                             expectedRevision: expectedRevision,
                                             beforePersist: { [writer] in
            let current = try await self.currentActivation(instanceID: instanceID)
            guard current?.id == (repairingCurrent ? activation.id : previousActivationID) else {
                throw StorageSupport.storageError("activation.unexpected_current",
                                                   "The current activation changed before the switch.",
                                                   operation: "activation.switch")
            }
            try await writer.replaceSymlinkTarget("../../activations/\(activation.id.rawValue)",
                                                  at: instanceDirectory.appendingPathComponent("current"),
                                                  maximumParentTraversals: 2)
            if let previousActivationID {
                try await writer.replaceSymlinkTarget("../../activations/\(previousActivationID.rawValue)",
                                                      at: instanceDirectory.appendingPathComponent("previous"),
                                                      maximumParentTraversals: 2)
            } else if FileManager.default.fileExists(atPath: instanceDirectory.appendingPathComponent("previous").path) {
                unlink(instanceDirectory.appendingPathComponent("previous").path)
            }
            try StorageSupport.fsyncDirectory(instanceDirectory.url)
        })
        return activation
    }
}
