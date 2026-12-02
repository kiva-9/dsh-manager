import Darwin
import Foundation
import DSHManagerCore

public actor DataGenerationCloner {
    private let root: AbsolutePath
    private let generationStore: GenerationStore

    public init(root: AbsolutePath, generationStore: GenerationStore) {
        self.root = root
        self.generationStore = generationStore
    }

    public func clone(from source: DataGeneration,
                      id: DataGenerationID = DataGenerationID(UUID().uuidString),
                      instanceID: InstanceID? = nil) async throws -> DataGeneration {
        let verifiedSource = try await generationStore.data(id: source.id)
        let dataRoot = root.appending("data-generations") ?? root
        guard verifiedSource.directory == dataRoot.appending(source.id.rawValue) else {
            throw StorageSupport.storageError("generation.path_mismatch", "The source data generation is outside the Manager data root.",
                                               operation: "data.clone")
        }
        guard let destination = dataRoot.appending(id.rawValue) else {
            throw StorageSupport.storageError("generation.path_mismatch", "The destination identity is invalid.",
                                               operation: "data.clone")
        }
        guard mkdir(destination.path, 0o700) == 0 else {
            guard errno == EEXIST else {
                throw StorageSupport.storageError("generation.copy_mkdir_failed", "The destination data generation cannot be created.",
                                                   operation: "data.clone", cause: String(cString: strerror(errno)))
            }
            throw StorageSupport.storageError("generation.already_exists", "The destination data generation already exists.",
                                               operation: "data.clone")
        }
        do {
            let before = try GenerationManifestCodec.snapshot(in: verifiedSource.directory.url)
            let children = try FileManager.default.contentsOfDirectory(at: verifiedSource.directory.url,
                                                                        includingPropertiesForKeys: nil)
            var copyBuffer = [UInt8](repeating: 0, count: 64 * 1024)
            for child in children where child.lastPathComponent != "manifest.json" && child.lastPathComponent != "protection.json" {
                let target = destination.url.appendingPathComponent(child.lastPathComponent)
                if clonefile(child.path, target.path, 0) != 0 {
                    if FileManager.default.fileExists(atPath: target.path) {
                        try FileManager.default.removeItem(at: target)
                    }
                    try copyTree(from: child, to: target, buffer: &copyBuffer)
                }
            }
            let after = try GenerationManifestCodec.snapshot(in: verifiedSource.directory.url)
            guard before == after else {
                throw StorageSupport.storageError("generation.source_changed", "The source data generation changed while it was cloned.",
                                                   operation: "data.clone")
            }
            let copied = try GenerationManifestCodec.snapshot(in: destination.url)
            guard copied == before else {
                throw StorageSupport.storageError("generation.clone_mismatch", "The cloned data generation does not match the source manifest.",
                                                   operation: "data.clone")
            }
            let candidate = DataGeneration(id: id,
                                           instanceID: instanceID ?? verifiedSource.instanceID,
                                           parentID: verifiedSource.id,
                                           directory: destination,
                                           dshHome: destination.appending("dsh-home")!,
                                           agentsHome: destination.appending("agents-home")!,
                                           manifestHash: "",
                                           state: .preparing,
                                           createdAt: Date())
            return try await generationStore.publishData(candidate, files: copied.files)
        } catch {
            try? FileManager.default.removeItem(at: destination.url)
            throw error
        }
    }

    private func copyTree(from source: URL, to destination: URL, buffer: inout [UInt8]) throws {
        var st = stat()
        guard lstat(source.path, &st) == 0 else {
            throw StorageSupport.storageError("generation.copy_stat_failed", "A source path cannot be inspected for cloning.",
                                               operation: "data.clone", cause: String(cString: strerror(errno)))
        }
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
            guard mkdir(destination.path, st.st_mode & 0o777) == 0 else {
                throw StorageSupport.storageError("generation.copy_mkdir_failed", "A cloned directory cannot be created.",
                                                   operation: "data.clone", cause: String(cString: strerror(errno)))
            }
            for child in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try copyTree(from: child, to: destination.appendingPathComponent(child.lastPathComponent), buffer: &buffer)
            }
            _ = chmod(destination.path, st.st_mode & 0o777)
        case S_IFREG:
            let input = open(source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard input >= 0 else {
                throw StorageSupport.storageError("generation.copy_open_failed", "A source file cannot be opened for cloning.",
                                                   operation: "data.clone", cause: String(cString: strerror(errno)))
            }
            let output = open(destination.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, st.st_mode & 0o777)
            guard output >= 0 else {
                close(input)
                throw StorageSupport.storageError("generation.copy_create_failed", "A cloned file cannot be created.",
                                                   operation: "data.clone", cause: String(cString: strerror(errno)))
            }
            do {
                while true {
                    let count = read(input, &buffer, buffer.count)
                    if count == 0 { break }
                    guard count > 0 else {
                        if errno == EINTR { continue }
                        throw StorageSupport.storageError("generation.copy_read_failed", "A source file cannot be read for cloning.",
                                                           operation: "data.clone", cause: String(cString: strerror(errno)))
                    }
                    try buffer.withUnsafeBytes { bytes in
                        var offset = 0
                        while offset < count {
                            let written = write(output, bytes.baseAddress!.advanced(by: offset), count - offset)
                            guard written > 0 else {
                                throw StorageSupport.storageError("generation.copy_write_failed", "A cloned file cannot be written.",
                                                                   operation: "data.clone", cause: String(cString: strerror(errno)))
                            }
                            offset += written
                        }
                    }
                }
                _ = fsync(output)
                _ = fchmod(output, st.st_mode & 0o777)
            } catch {
                close(input)
                close(output)
                throw error
            }
            close(input)
            close(output)
        default:
            throw StorageSupport.storageError("generation.unsafe_file_type", "Symbolic links and special files cannot be cloned.",
                                               operation: "data.clone")
        }
    }
}
