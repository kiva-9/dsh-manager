import CryptoKit
import Darwin
import Foundation
import DSHManagerCore

enum StorageSupport {
    static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let jsonDecoder = JSONDecoder()

    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func hex(_ digest: SHA256.Digest) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(SHA256.Digest.byteCount * 2)
        for byte in digest {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func sha256(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    static func sha256<Value: Encodable>(_ value: Value) throws -> String {
        try sha256(jsonEncoder.encode(value))
    }

    static func storageError(_ code: String,
                             _ message: String,
                             operation: String,
                             path: AbsolutePath? = nil,
                             cause: String? = nil,
                             retryable: Bool = false) -> StorageError {
        StorageError(code: code,
                     message: message,
                     diagnosticContext: DiagnosticContext(operation: operation,
                                                           redactedPath: path,
                                                           errorCategory: "storage",
                                                           underlyingErrorDescription: cause),
                     isRetryable: retryable,
                     userImpact: "The managed state was not changed.",
                     recoveryActions: [.retry, .exportDiagnostics])
    }

    static func lockError(_ code: String,
                          _ message: String,
                          path: AbsolutePath,
                          cause: String? = nil) -> LockError {
        LockError(code: code,
                  message: message,
                  diagnosticContext: DiagnosticContext(operation: "fileLock.acquire",
                                                        redactedPath: path,
                                                        errorCategory: "lock",
                                                        underlyingErrorDescription: cause),
                  isRetryable: true,
                  userImpact: "Another Manager or storage operation is using this resource.",
                  recoveryActions: [.closeOtherManager, .retry])
    }

    static func ensurePrivateDirectory(_ path: AbsolutePath) throws -> AbsolutePath {
        guard let resolved = CanonicalPathResolver().resolve(path) else {
            throw storageError("storage.invalid_path", "The directory path cannot be canonicalized.",
                               operation: "directory.create", path: path)
        }
        return try ensurePrivateDirectory(at: resolved.path.url)
    }

    static func ensurePrivateDirectory(at url: URL) throws -> AbsolutePath {
        let standardized = url.standardizedFileURL
        var ancestor = standardized
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { break }
            ancestor = parent
        }
        guard let resolvedAncestor = realpath(ancestor.path, nil) else {
            throw storageError("storage.path_unresolved", "An existing directory ancestor cannot be resolved.",
                               operation: "directory.create")
        }
        let base = URL(fileURLWithPath: String(cString: resolvedAncestor), isDirectory: true)
        free(resolvedAncestor)
        let baseComponents = ancestor.standardizedFileURL.pathComponents
        let components = standardized.pathComponents.dropFirst(baseComponents.count)
        var current = base
        for component in components {
            current.appendPathComponent(component, isDirectory: true)
            var st = stat()
            if lstat(current.path, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw storageError("storage.not_directory", "A storage path component is not a real directory.",
                                       operation: "directory.create")
                }
            } else {
                guard mkdir(current.path, 0o700) == 0 || errno == EEXIST else {
                    throw storageError("storage.directory_create_failed", "A private storage directory cannot be created.",
                                       operation: "directory.create", cause: String(cString: strerror(errno)))
                }
                guard lstat(current.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw storageError("storage.directory_unsafe", "The storage directory failed its real-directory check.",
                                       operation: "directory.create")
                }
            }
        }
        guard let result = AbsolutePath(current.path) else {
            throw storageError("storage.invalid_path", "The storage directory path is invalid.",
                               operation: "directory.create")
        }
        return result
    }

    static func rejectSymlink(_ url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == ENOENT { return }
            throw storageError("storage.lstat_failed", "The storage path cannot be inspected.",
                               operation: "file.inspect", cause: String(cString: strerror(errno)))
        }
        guard (st.st_mode & S_IFMT) != S_IFLNK else {
            throw storageError("storage.symlink_rejected", "Symbolic links are not valid storage state files.",
                               operation: "file.inspect")
        }
    }

    static func permissions(_ url: URL) throws -> mode_t {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw storageError("storage.lstat_failed", "File permissions cannot be read.",
                               operation: "file.permissions", cause: String(cString: strerror(errno)))
        }
        return st.st_mode & 0o777
    }

    static func fsyncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard fd >= 0 else {
            throw storageError("storage.directory_sync_failed", "The parent directory cannot be synchronized.",
                               operation: "file.sync", cause: String(cString: strerror(errno)))
        }
        defer { close(fd) }
        guard fsync(fd) == 0 else {
            throw storageError("storage.directory_sync_failed", "The parent directory could not be synchronized.",
                               operation: "file.sync", cause: String(cString: strerror(errno)))
        }
    }

    static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw storageError("storage.write_failed", "The storage file could not be written.",
                                       operation: "file.write", cause: String(cString: strerror(errno)))
                }
                guard count > 0 else {
                    throw storageError("storage.short_write", "The storage write made no progress.",
                                       operation: "file.write")
                }
                offset += count
            }
        }
    }
}
