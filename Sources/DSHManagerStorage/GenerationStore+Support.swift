import CryptoKit
import Darwin
import Foundation
import DSHManagerCore

enum GenerationManifestCodec {
    struct RuntimeHashPayload: Codable { let generation: RuntimeGeneration; let files: [GenerationFileEntry] }
    struct DataHashPayload: Codable { let generation: DataGeneration; let files: [GenerationFileEntry] }
    struct ActivationHashPayload: Codable { let activation: ActivationRecord }

    static func runtimeHash(_ generation: RuntimeGeneration, files: [GenerationFileEntry]) throws -> String {
        try StorageSupport.sha256(RuntimeHashPayload(generation: generation, files: files))
    }

    static func dataHash(_ generation: DataGeneration, files: [GenerationFileEntry]) throws -> String {
        try StorageSupport.sha256(DataHashPayload(generation: generation, files: files))
    }

    static func activationHash(_ activation: ActivationRecord) throws -> String {
        try StorageSupport.sha256(ActivationHashPayload(activation: activation))
    }

    static func readRuntime(_ url: URL) throws -> RuntimeGenerationManifest {
        try StorageSupport.rejectSymlink(url)
        let manifest = try StorageSupport.jsonDecoder.decode(RuntimeGenerationManifest.self, from: Data(contentsOf: url))
        guard manifest.schemaVersion == 1 else { throw invalidSchema(url) }
        let normalized = GenerationStore.replacing(manifest.generation, manifestHash: "", state: manifest.generation.state)
        guard try runtimeHash(normalized, files: manifest.files) == manifest.generation.manifestHash else {
            throw StorageSupport.storageError("generation.manifest_mismatch", "The runtime manifest hash does not match its contents.",
                                               operation: "generation.verify")
        }
        try validateEntries(manifest.files, in: url.deletingLastPathComponent())
        return manifest
    }

    static func readData(_ url: URL) throws -> DataGenerationManifest {
        let directory = url.deletingLastPathComponent()
        for component in [directory.deletingLastPathComponent(), directory,
                          directory.appendingPathComponent("dsh-home"), directory.appendingPathComponent("agents-home")] {
            var info = stat()
            guard lstat(component.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw StorageSupport.storageError("generation.unsafe_directory", "A managed data directory is missing or unsafe.",
                                                  operation: "generation.verify")
            }
        }
        try StorageSupport.rejectSymlink(url)
        let manifest = try StorageSupport.jsonDecoder.decode(DataGenerationManifest.self, from: Data(contentsOf: url))
        guard manifest.schemaVersion == 1 else { throw invalidSchema(url) }
        let normalized = GenerationStore.replacing(manifest.generation, manifestHash: "", state: manifest.generation.state)
        guard try dataHash(normalized, files: manifest.files) == manifest.generation.manifestHash else {
            throw StorageSupport.storageError("generation.manifest_mismatch", "The data manifest hash does not match its contents.",
                                               operation: "generation.verify")
        }
        // The manifest describes the publication baseline. DSH owns the mutable
        // contents of its homes from the moment this generation is launched.
        let generation = manifest.generation
        guard generation.id.rawValue == directory.lastPathComponent,
              generation.directory == AbsolutePath(directory.path),
              generation.dshHome == generation.directory.appending("dsh-home"),
              generation.agentsHome == generation.directory.appending("agents-home") else {
            throw StorageSupport.storageError("generation.path_mismatch", "The data manifest does not belong to this directory.",
                                              operation: "generation.verify")
        }
        return manifest
    }

    static func readActivation(_ url: URL) throws -> ActivationManifest {
        try StorageSupport.rejectSymlink(url)
        let manifest = try StorageSupport.jsonDecoder.decode(ActivationManifest.self, from: Data(contentsOf: url))
        guard manifest.schemaVersion == 1 else { throw invalidSchema(url) }
        let directoryID = url.deletingLastPathComponent().lastPathComponent
        let activationID = manifest.activation.id.rawValue
        // A UUID directory can have different casing on case-insensitive APFS.
        guard directoryID == activationID || (UUID(uuidString: directoryID).map { $0 == UUID(uuidString: activationID) } == true) else {
            throw StorageSupport.storageError("activation.path_mismatch", "The activation manifest belongs to another directory.",
                                              operation: "activation.verify")
        }
        let normalized = GenerationStore.replacing(manifest.activation, manifestHash: "")
        guard try activationHash(normalized) == manifest.activation.manifestHash else {
            throw StorageSupport.storageError("generation.manifest_mismatch", "The activation manifest hash does not match its contents.",
                                               operation: "activation.verify")
        }
        return manifest
    }

    struct TreeSnapshot: Codable, Equatable {
        var files: [GenerationFileEntry] = []
        var directoryModes: [String: UInt16] = [:]
    }

    static func snapshot(in directory: URL) throws -> TreeSnapshot {
        var result = TreeSnapshot()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        try walk(directory, relative: "", isRoot: true, snapshot: &result, buffer: &buffer)
        result.files.sort { $0.path.rawValue < $1.path.rawValue }
        return result
    }

    static func validateEntries(_ entries: [GenerationFileEntry], in directory: URL) throws {
        let paths = Set(entries.map(\.path.rawValue))
        guard paths.count == entries.count else {
            throw StorageSupport.storageError("generation.duplicate_file", "The generation manifest contains duplicate file paths.",
                                               operation: "generation.verify")
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        for entry in entries {
            let url = directory.appendingPathComponent(entry.path.rawValue)
            var st = stat()
            guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                throw StorageSupport.storageError("generation.file_missing", "A generation manifest file is missing or unsafe.",
                                                   operation: "generation.verify")
            }
            guard Int64(st.st_size) == entry.size,
                  UInt16(st.st_mode & 0o777) == entry.mode,
                  try fileDigest(url, buffer: &buffer) == entry.sha256 else {
                throw StorageSupport.storageError("generation.file_mismatch", "A generation file does not match its manifest entry.",
                                                   operation: "generation.verify")
            }
        }
    }

    private static func fileDigest(_ url: URL, buffer: inout [UInt8]) throws -> String {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            throw StorageSupport.storageError("generation.file_open_failed", "A generation file cannot be opened for verification.",
                                               operation: "generation.verify", cause: String(cString: strerror(errno)))
        }
        defer { close(fd) }
        var hash = SHA256()
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count == 0 { break }
            guard count > 0 else {
                if errno == EINTR { continue }
                throw StorageSupport.storageError("generation.file_read_failed", "A generation file cannot be read for verification.",
                                                   operation: "generation.verify", cause: String(cString: strerror(errno)))
            }
            hash.update(data: buffer.prefix(count))
        }
        return StorageSupport.hex(hash.finalize())
    }

    private static func walk(_ directory: URL,
                             relative: String,
                             isRoot: Bool,
                             snapshot: inout TreeSnapshot,
                             buffer: inout [UInt8]) throws {
        let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for child in children {
            let name = child.lastPathComponent
            if isRoot && (name == "manifest.json" || name == "protection.json") { continue }
            var st = stat()
            guard lstat(child.path, &st) == 0 else {
                throw StorageSupport.storageError("generation.lstat_failed", "A generation path cannot be inspected.",
                                                   operation: "generation.enumerate", cause: String(cString: strerror(errno)))
            }
            let path = relative.isEmpty ? name : relative + "/" + name
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                snapshot.directoryModes[path] = UInt16(st.st_mode & 0o777)
                try walk(child, relative: path, isRoot: false, snapshot: &snapshot, buffer: &buffer)
            case S_IFREG:
                guard let relativePath = RelativePath(path) else {
                    throw StorageSupport.storageError("generation.invalid_relative_path", "A generation file path is invalid.",
                                                       operation: "generation.enumerate")
                }
                snapshot.files.append(GenerationFileEntry(path: relativePath,
                                                          sha256: try fileDigest(child, buffer: &buffer),
                                                          size: Int64(st.st_size),
                                                          mode: UInt16(st.st_mode & 0o777)))
            default:
                throw StorageSupport.storageError("generation.unsafe_file_type", "Generation data contains a symbolic link or special file.",
                                                   operation: "generation.enumerate")
            }
        }
    }

    private static func invalidSchema(_ url: URL) -> StorageError {
        StorageSupport.storageError("generation.schema_unsupported", "The generation manifest schema is not supported.",
                                   operation: "generation.verify", path: AbsolutePath(url.path))
    }
}

extension GenerationStore {
    func generationDirectory(_ kind: GenerationKind, id: String) throws -> AbsolutePath {
        try Self.validateComponent(id)
        let parent = root.appending(kind == .runtime ? "generations" : "data-generations") ?? root
        return parent.appending(id) ?? parent
    }

    func activationDirectory(_ id: ActivationID) throws -> AbsolutePath {
        try Self.validateComponent(id.rawValue)
        let activations = root.appending("activations") ?? root
        return activations.appending(id.rawValue) ?? activations
    }

    func readRuntimeManifest(at url: URL) throws -> RuntimeGenerationManifest {
        try GenerationManifestCodec.readRuntime(url)
    }

    func readDataManifest(at url: URL) throws -> DataGenerationManifest {
        try GenerationManifestCodec.readData(url)
    }

    func readActivationManifest(at url: URL) throws -> ActivationManifest {
        let manifest = try GenerationManifestCodec.readActivation(url)
        let directory = url.deletingLastPathComponent()
        let runtimeTarget = "../../generations/\(manifest.activation.runtimeGenerationID.rawValue)"
        let dataTarget = "../../data-generations/\(manifest.activation.dataGenerationID.rawValue)"
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: directory.appendingPathComponent("runtime").path)) == runtimeTarget,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: directory.appendingPathComponent("data").path)) == dataTarget else {
            throw StorageSupport.storageError("activation.links_missing", "The activation runtime/data links are missing or incorrect.",
                                               operation: "activation.verify")
        }
        return manifest
    }

    func enumerateFiles(in directory: AbsolutePath) throws -> [GenerationFileEntry] {
        try GenerationManifestCodec.snapshot(in: directory.url).files
    }

    func validateEntries(_ entries: [GenerationFileEntry], in directory: AbsolutePath) throws {
        try GenerationManifestCodec.validateEntries(entries, in: directory.url)
    }

    func runtimeHash(_ generation: RuntimeGeneration, files: [GenerationFileEntry]) throws -> String {
        try GenerationManifestCodec.runtimeHash(generation, files: files)
    }

    func dataHash(_ generation: DataGeneration, files: [GenerationFileEntry]) throws -> String {
        try GenerationManifestCodec.dataHash(generation, files: files)
    }

    func activationHash(_ activation: ActivationRecord) throws -> String {
        try GenerationManifestCodec.activationHash(activation)
    }

    nonisolated static func replacing(_ generation: RuntimeGeneration, manifestHash: String, state: RuntimeGenerationState) -> RuntimeGeneration {
        RuntimeGeneration(id: generation.id,
                          instanceID: generation.instanceID,
                          release: generation.release,
                          node: generation.node,
                          installKey: generation.installKey,
                          directory: generation.directory,
                          manifestHash: manifestHash,
                          state: state,
                          createdAt: generation.createdAt)
    }

    nonisolated static func replacing(_ generation: DataGeneration, manifestHash: String, state: DataGenerationState) -> DataGeneration {
        DataGeneration(id: generation.id,
                       instanceID: generation.instanceID,
                       parentID: generation.parentID,
                       directory: generation.directory,
                       dshHome: generation.dshHome,
                       agentsHome: generation.agentsHome,
                       manifestHash: manifestHash,
                       state: state,
                       createdAt: generation.createdAt)
    }

    nonisolated static func replacing(_ activation: ActivationRecord, manifestHash: String) -> ActivationRecord {
        ActivationRecord(id: activation.id,
                         instanceID: activation.instanceID,
                         runtimeGenerationID: activation.runtimeGenerationID,
                         dataGenerationID: activation.dataGenerationID,
                         manifestHash: manifestHash,
                         createdAt: activation.createdAt,
                         activatedAt: activation.activatedAt)
    }

    func linkedActivation(named: String, instanceID: InstanceID) throws -> ActivationRecord? {
        try Self.validateComponent(instanceID.rawValue)
        let directory = root.appending("instances")!.appending(instanceID.rawValue)!
        let link = directory.appendingPathComponent(named)
        guard FileManager.default.fileExists(atPath: link.path) else { return nil }
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        let prefix = "../../activations/"
        guard target.hasPrefix(prefix) else {
            throw StorageSupport.storageError("activation.invalid_link", "The activation pointer has an invalid target.",
                                               operation: "activation.read")
        }
        let id = ActivationID(String(target.dropFirst(prefix.count)))
        try Self.validateComponent(id.rawValue)
        return try readActivationManifest(at: activationDirectory(id).appendingPathComponent("manifest.json")).activation
    }

    func createRelativeSymlink(_ target: String, at url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw StorageSupport.storageError("activation.link_exists", "An activation link already exists.",
                                               operation: "activation.publish")
        }
        guard symlink(target, url.path) == 0 else {
            throw StorageSupport.storageError("activation.link_create_failed", "An activation link cannot be created.",
                                               operation: "activation.publish", cause: String(cString: strerror(errno)))
        }
        try StorageSupport.fsyncDirectory(url.deletingLastPathComponent())
    }

    nonisolated static func scanGenerationRecords(root: AbsolutePath,
                                                  instanceID: InstanceID) throws -> [GenerationRecord] {
        try Self.validateComponent(instanceID.rawValue)
        var records: [GenerationRecord] = []
        var activatedAt: [String: Date] = [:]
        let activationRoot = root.appending("activations") ?? root
        if FileManager.default.fileExists(atPath: activationRoot.url.path) {
            for id in try FileManager.default.contentsOfDirectory(atPath: activationRoot.url.path) {
                let manifest = try GenerationManifestCodec.readActivation(activationRoot.url.appendingPathComponent(id).appendingPathComponent("manifest.json"))
                guard manifest.activation.instanceID == instanceID else { continue }
                activatedAt[manifest.activation.runtimeGenerationID.rawValue] = manifest.activation.activatedAt ?? manifest.activation.createdAt
                activatedAt[manifest.activation.dataGenerationID.rawValue] = manifest.activation.activatedAt ?? manifest.activation.createdAt
                records.append(GenerationRecord(id: manifest.activation.id.rawValue,
                                                kind: .activation,
                                                instanceID: instanceID,
                                                manifestPath: AbsolutePath(activationRoot.url.appendingPathComponent(id).appendingPathComponent("manifest.json").path)!,
                                                createdAt: manifest.activation.createdAt,
                                                activatedAt: manifest.activation.activatedAt,
                                                isProtected: false,
                                                processReferences: [],
                                                backupIDs: []))
            }
        }
        let runtimeRoot = root.appending("generations") ?? root
        if FileManager.default.fileExists(atPath: runtimeRoot.url.path) {
            for id in try FileManager.default.contentsOfDirectory(atPath: runtimeRoot.url.path) {
                let url = runtimeRoot.url.appendingPathComponent(id).appendingPathComponent("manifest.json")
                let manifest = try GenerationManifestCodec.readRuntime(url)
                guard manifest.generation.instanceID == instanceID else { continue }
                records.append(GenerationRecord(id: id,
                                                kind: .runtime,
                                                instanceID: instanceID,
                                                manifestPath: AbsolutePath(url.path)!,
                                                createdAt: manifest.generation.createdAt,
                                                activatedAt: activatedAt[id],
                                                isProtected: try isProtected(runtimeRoot.url.appendingPathComponent(id)),
                                                processReferences: [],
                                                backupIDs: []))
            }
        }
        let dataRoot = root.appending("data-generations") ?? root
        if FileManager.default.fileExists(atPath: dataRoot.url.path) {
            for id in try FileManager.default.contentsOfDirectory(atPath: dataRoot.url.path) {
                let url = dataRoot.url.appendingPathComponent(id).appendingPathComponent("manifest.json")
                let manifest = try GenerationManifestCodec.readData(url)
                guard manifest.generation.instanceID == instanceID else { continue }
                records.append(GenerationRecord(id: id,
                                                kind: .data,
                                                instanceID: instanceID,
                                                manifestPath: AbsolutePath(url.path)!,
                                                createdAt: manifest.generation.createdAt,
                                                activatedAt: activatedAt[id],
                                                isProtected: try isProtected(dataRoot.url.appendingPathComponent(id)),
                                                processReferences: [],
                                                backupIDs: []))
            }
        }
        return records.sorted {
            if $0.kind == $1.kind { return $0.createdAt < $1.createdAt }
            return $0.kind.rawValue < $1.kind.rawValue
        }
    }

    private nonisolated static func isProtected(_ directory: URL) throws -> Bool {
        struct Protection: Codable { let protected: Bool }
        let url = directory.appendingPathComponent("protection.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return try StorageSupport.jsonDecoder.decode(Protection.self, from: Data(contentsOf: url)).protected
    }

    private nonisolated static func validateComponent(_ value: String) throws {
        guard !value.isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\"), !value.contains("\0"),
              !value.contains("\n"), !value.contains("\r") else {
            throw StorageSupport.storageError("storage.invalid_identity", "A storage identity contains invalid path characters.",
                                               operation: "storage.validateIdentity")
        }
    }
}
