import Darwin
import Foundation
import DSHManagerCore

public final class FileLock: @unchecked Sendable {
    public let path: AbsolutePath
    public let mode: LockMode
    public let inode: UInt64

    private let fd: Int32
    private let state = NSLock()
    private var released = false

    internal init(path: AbsolutePath, mode: LockMode, owner: String?) throws {
        self.path = path
        self.mode = mode
        let parent = path.url.deletingLastPathComponent()
        guard let parentPath = AbsolutePath(parent.path) else {
            throw StorageSupport.lockError("lock.invalid_path", "The lock file parent is invalid.", path: path)
        }
        _ = try StorageSupport.ensurePrivateDirectory(parentPath)
        let canonicalParent = CanonicalPathResolver().resolve(parentPath)!.path
        let canonicalPath = canonicalParent.url.appendingPathComponent(path.lastPathComponent)
        let descriptor = open(canonicalPath.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw StorageSupport.lockError("lock.open_failed", "The stable lock file cannot be opened.",
                                           path: path, cause: String(cString: strerror(errno)))
        }
        var opened = stat()
        var named = stat()
        guard fstat(descriptor, &opened) == 0,
              lstat(canonicalPath.path, &named) == 0,
              (opened.st_mode & S_IFMT) == S_IFREG,
              (named.st_mode & S_IFMT) == S_IFREG,
              opened.st_dev == named.st_dev,
              opened.st_ino == named.st_ino else {
            close(descriptor)
            throw StorageSupport.lockError("lock.inode_mismatch", "The lock file is not a stable regular file.",
                                           path: path)
        }
        guard fchmod(descriptor, 0o600) == 0 else {
            close(descriptor)
            throw StorageSupport.lockError("lock.chmod_failed", "The stable lock file permissions cannot be restricted.",
                                           path: path, cause: String(cString: strerror(errno)))
        }
        let operation: Int32 = mode == .exclusive ? LOCK_EX : LOCK_SH
        guard flock(descriptor, operation | LOCK_NB) == 0 else {
            let cause = String(cString: strerror(errno))
            close(descriptor)
            throw StorageSupport.lockError("lock.contention", "Another process holds the required file lock.",
                                           path: path, cause: cause)
        }
        var lockedName = stat()
        guard lstat(canonicalPath.path, &lockedName) == 0,
              lockedName.st_dev == opened.st_dev,
              lockedName.st_ino == opened.st_ino else {
            _ = flock(descriptor, LOCK_UN)
            close(descriptor)
            throw StorageSupport.lockError("lock.inode_changed", "The lock file was replaced while the lock was being acquired.",
                                           path: path)
        }
        self.fd = descriptor
        self.inode = UInt64(opened.st_ino)
        do {
            if mode == .exclusive { try writeDiagnostic(owner: owner) }
        } catch {
            flock(descriptor, LOCK_UN)
            close(descriptor)
            throw error
        }
    }

    internal func unlockAndClose() {
        state.lock()
        guard !released else {
            state.unlock()
            return
        }
        released = true
        state.unlock()
        _ = flock(fd, LOCK_UN)
        _ = close(fd)
    }

    deinit { unlockAndClose() }

    private func writeDiagnostic(owner: String?) throws {
        var bootID = "unknown"
        var size = 0
        sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
        if size > 0, let buffer = malloc(size) {
            defer { free(buffer) }
            if sysctlbyname("kern.bootsessionuuid", buffer, &size, nil, 0) == 0 {
                bootID = String(cString: buffer.assumingMemoryBound(to: CChar.self))
            }
        }
        var executable = [CChar](repeating: 0, count: 4096)
        var executableSize = UInt32(executable.count)
        let executablePath = _NSGetExecutablePath(&executable, &executableSize) == 0
            ? String(decoding: executable.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : "unknown"
        let diagnostic: [String: String] = [
            "pid": String(getpid()),
            "bootID": bootID,
            "executable": executablePath,
            "owner": owner ?? "unspecified",
            "acquiredAt": ISO8601DateFormatter().string(from: Date())
        ]
        let data = try StorageSupport.jsonEncoder.encode(diagnostic)
        _ = lseek(fd, 0, SEEK_SET)
        _ = ftruncate(fd, 0)
        try StorageSupport.writeAll(data, to: fd)
        guard fsync(fd) == 0 else {
            throw StorageSupport.lockError("lock.diagnostic_sync_failed", "Lock diagnostics could not be synchronized.",
                                           path: path, cause: String(cString: strerror(errno)))
        }
    }
}
