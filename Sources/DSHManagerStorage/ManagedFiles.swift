import Darwin
import Foundation
import DSHManagerCore

enum ManagedFiles {
    static func metadata(_ path: AbsolutePath) throws -> stat? {
        var info = stat()
        if lstat(path.rawValue, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw failure("inspect_failed", "A managed path could not be inspected.", path)
    }

    @discardableResult
    static func directory(_ path: AbsolutePath, create: Bool = false) throws -> Bool {
        if let info = try metadata(path) {
            guard info.st_mode & S_IFMT == S_IFDIR else {
                throw failure("unsafe_directory", "A managed directory is not a real directory.", path)
            }
            return true
        }
        if create {
            // The Manager root may have missing ancestors. Existing storage
            // descendants are checked individually before invoking this helper.
            try FileManager.default.createDirectory(at: path.url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return try directory(path)
        }
        return false
    }

    static func children(of path: AbsolutePath) throws -> [String] {
        guard try directory(path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path.rawValue).sorted()
    }

    static func read<Value: Decodable>(_ type: Value.Type, from path: AbsolutePath) throws -> Value? {
        guard try metadata(path) != nil else { return nil }
        return try StorageSupport.jsonDecoder.decode(type, from: readFile(path))
    }

    static func readFile(_ path: AbsolutePath) throws -> Data {
        let fd = open(path.rawValue, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            throw failure("read_failed", "A managed file could not be opened safely.", path)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        var after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            throw failure("unsafe_file", "A managed file is not a regular file.", path)
        }
        let data = try handle.readToEnd() ?? Data()
        guard fstat(fd, &after) == 0, let named = try metadata(path),
              before.st_size == data.count, sameFile(before, after), sameFile(before, named) else {
            throw failure("file_changed", "A managed file changed while it was being read.", path)
        }
        return data
    }

    static func sameFile(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_size == rhs.st_size
            && lhs.st_mode == rhs.st_mode && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
            && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
            && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
            && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    static func writeFile(_ data: Data, to path: AbsolutePath, mode: mode_t) throws {
        let fd = open(path.rawValue, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw failure("create_failed", "A private file could not be created.", path) }
        defer { close(fd) }
        try StorageSupport.writeAll(data, to: fd)
        guard fchmod(fd, mode) == 0, fsync(fd) == 0 else {
            throw failure("sync_failed", "A private file could not be saved durably.", path)
        }
    }

    static func publish(_ from: AbsolutePath, to destination: AbsolutePath) throws {
        guard renamex_np(from.rawValue, destination.rawValue, UInt32(RENAME_EXCL)) == 0 else {
            throw failure("publish_failed", "A managed directory could not be published.", destination)
        }
        let parent = destination.url.deletingLastPathComponent()
        try StorageSupport.fsyncDirectory(parent)
        let previousParent = from.url.deletingLastPathComponent()
        if previousParent != parent { try StorageSupport.fsyncDirectory(previousParent) }
    }

    static func component(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".."
            && !value.contains("/") && !value.contains("\\")
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    // Legacy metadata can spell the same location through a platform alias
    // such as /tmp versus /private/tmp. Only use existing real paths here.
    static func resolvedPath(_ path: AbsolutePath) -> AbsolutePath? {
        guard let resolved = realpath(path.rawValue, nil) else { return nil }
        defer { free(resolved) }
        return AbsolutePath(String(cString: resolved))
    }

    static func sameLocation(_ recorded: AbsolutePath, _ actual: AbsolutePath) -> Bool {
        if recorded == actual { return true }
        guard let resolved = resolvedPath(actual),
              macOSPathSpelling(recorded.rawValue).caseInsensitiveCompare(resolved.rawValue) == .orderedSame else { return false }
        return resolvedPath(recorded) == resolved
    }

    static func managedDirectory(_ recorded: AbsolutePath, under root: AbsolutePath) throws -> AbsolutePath? {
        if try isRealDescendant(recorded, of: root, finalType: S_IFDIR) { return recorded }
        guard let canonicalRoot = resolvedPath(root),
              macOSPathSpelling(recorded.rawValue).lowercased().hasPrefix(canonicalRoot.rawValue.lowercased() + "/"),
              let canonicalDirectory = resolvedPath(recorded),
              canonicalDirectory.rawValue.hasPrefix(canonicalRoot.rawValue + "/"),
              let relative = RelativePath(String(canonicalDirectory.rawValue.dropFirst(canonicalRoot.rawValue.count + 1))) else { return nil }
        let path = root.appending(relative: relative)
        return try isRealDescendant(path, of: root, finalType: S_IFDIR) ? path : nil
    }

    private static func macOSPathSpelling(_ path: String) -> String {
        let privateRoots = ["/tmp", "/var", "/etc"]
        return privateRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) ? "/private" + path : path
    }

    // Check each internal component without following parent symlinks.
    static func isRealDescendant(_ path: AbsolutePath, of root: AbsolutePath, finalType: mode_t) throws -> Bool {
        guard path.rawValue.hasPrefix(root.rawValue + "/"),
              try directory(root) else { return false }
        let components = path.rawValue.dropFirst(root.rawValue.count + 1).split(separator: "/")
        var current = root
        for (index, component) in components.enumerated() {
            guard let next = current.appending(String(component)),
                  let info = try metadata(next),
                  info.st_mode & S_IFMT == (index == components.count - 1 ? finalType : S_IFDIR) else { return false }
            current = next
        }
        return !components.isEmpty
    }

    static func failure(_ code: String, _ message: String, _ path: AbsolutePath) -> StorageError {
        StorageSupport.storageError("storage." + code, message, operation: "file.managed", path: path)
    }
}
