import Darwin
import Foundation
import DSHManagerCore

public actor AtomicFileWriter: AtomicFileWriting {
    public init() {}

    public func writeAtomically<T: Encodable & Sendable>(_ value: T,
                                                         to url: URL,
                                                         permissions: FilePermissions) async throws {
        try Self.writeJSONData(StorageSupport.jsonEncoder.encode(value), to: url, permissions: permissions)
    }

    public func writeAtomically(_ data: Data,
                                to url: URL,
                                permissions: FilePermissions) async throws {
        try Self.writeJSONData(data, to: url, permissions: permissions)
    }

    static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        try writeJSONData(StorageSupport.jsonEncoder.encode(value), to: url, permissions: .privateFile)
    }

    // Keep the write synchronous for stores that hold a lock across read/modify/write.
    private static func writeJSONData(_ data: Data, to url: URL, permissions: FilePermissions) throws {
        try validateJSON(data)
        let destination = try destinationURL(for: url)
        let parent = destination.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, permissions.mode)
        guard fd >= 0 else {
            throw StorageSupport.storageError("storage.temp_create_failed", "The atomic temporary file cannot be created.",
                                               operation: "file.atomicWrite", cause: String(cString: strerror(errno)))
        }
        var fdClosed = false
        defer { if !fdClosed { close(fd) } }
        do {
            guard fchmod(fd, permissions.mode) == 0 else {
                throw StorageSupport.storageError("storage.chmod_failed", "The temporary file permissions cannot be set.",
                                                   operation: "file.atomicWrite", cause: String(cString: strerror(errno)))
            }
            try StorageSupport.writeAll(data, to: fd)
            guard fsync(fd) == 0 else {
                throw StorageSupport.storageError("storage.fsync_failed", "The temporary file could not be synchronized.",
                                                   operation: "file.atomicWrite", cause: String(cString: strerror(errno)))
            }
            let closeResult = close(fd)
            fdClosed = true
            guard closeResult == 0 else {
                throw StorageSupport.storageError("storage.close_failed", "The temporary file could not be closed.",
                                                   operation: "file.atomicWrite", cause: String(cString: strerror(errno)))
            }
            let readBack = try Data(contentsOf: temporary, options: [.mappedIfSafe])
            try validateJSON(readBack)
            guard readBack == data else {
                throw StorageSupport.storageError("storage.readback_mismatch", "The atomic write did not read back byte-for-byte.",
                                                   operation: "file.atomicWrite")
            }
            guard rename(temporary.path, destination.path) == 0 else {
                throw StorageSupport.storageError("storage.rename_failed", "The atomic replacement could not be committed.",
                                                   operation: "file.atomicWrite", cause: String(cString: strerror(errno)))
            }
            try StorageSupport.fsyncDirectory(parent)
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    public func replaceSymlink(_ target: RelativePath, at url: URL) async throws {
        try await replaceSymlinkTarget(target.rawValue, at: url, maximumParentTraversals: 0)
    }

    public func replaceSymlinkTarget(_ target: String,
                                     at url: URL,
                                     maximumParentTraversals: Int = 0) async throws {
        try validateSymlinkTarget(target, maximumParentTraversals: maximumParentTraversals)
        let destination = try Self.destinationURL(for: url, allowSymlink: true)
        let parent = destination.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).link")
        guard symlink(target, temporary.path) == 0 else {
            throw StorageSupport.storageError("storage.symlink_create_failed", "The temporary activation link cannot be created.",
                                               operation: "symlink.replace", cause: String(cString: strerror(errno)))
        }
        do {
            let resolved = try FileManager.default.destinationOfSymbolicLink(atPath: temporary.path)
            guard resolved == target else {
                throw StorageSupport.storageError("storage.symlink_readback_failed", "The temporary activation link failed verification.",
                                                   operation: "symlink.replace")
            }
            guard rename(temporary.path, destination.path) == 0 else {
                throw StorageSupport.storageError("storage.symlink_rename_failed", "The activation link could not be replaced atomically.",
                                                   operation: "symlink.replace", cause: String(cString: strerror(errno)))
            }
            try StorageSupport.fsyncDirectory(parent)
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    private func validateSymlinkTarget(_ target: String,
                                       maximumParentTraversals: Int) throws {
        guard !target.hasPrefix("/"), !target.contains("\0"),
              !target.contains("\n"), !target.contains("\r") else {
            throw StorageSupport.storageError("storage.invalid_symlink_target", "The symbolic-link target is invalid.",
                                               operation: "symlink.replace")
        }
        let components = target.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." }) else {
            throw StorageSupport.storageError("storage.invalid_symlink_target", "The symbolic-link target contains an invalid component.",
                                               operation: "symlink.replace")
        }
        let parentTraversals = components.filter { $0 == ".." }.count
        guard parentTraversals <= maximumParentTraversals else {
            throw StorageSupport.storageError("storage.symlink_escape", "The symbolic-link target exceeds its allowed parent traversal.",
                                               operation: "symlink.replace")
        }
    }

    private static func destinationURL(for url: URL, allowSymlink: Bool = false) throws -> URL {
        let parentPath = url.deletingLastPathComponent()
        guard let parent = AbsolutePath(parentPath.path) else {
            throw StorageSupport.storageError("storage.parent_invalid", "The atomic write parent directory is invalid.",
                                               operation: "file.atomicWrite")
        }
        let canonicalParent = try StorageSupport.ensurePrivateDirectory(parent)
        let destination = canonicalParent.url.appendingPathComponent(url.lastPathComponent)
        if !allowSymlink { try StorageSupport.rejectSymlink(destination) }
        var st = stat()
        if lstat(destination.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
            throw StorageSupport.storageError("storage.target_is_directory", "A directory cannot be replaced by a state file.",
                                               operation: "file.atomicWrite")
        }
        return destination
    }

    private static func validateJSON(_ data: Data) throws {
        guard !data.isEmpty, (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else {
            throw StorageSupport.storageError("storage.invalid_json", "The state payload is not valid JSON.",
                                               operation: "file.atomicWrite")
        }
    }
}
