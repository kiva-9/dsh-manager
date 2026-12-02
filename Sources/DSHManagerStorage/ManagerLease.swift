import Foundation
import DSHManagerCore

public final class ManagerLease: @unchecked Sendable {
    public let managerRoot: AbsolutePath
    public let lease: FileLease

    private let registry: FileLockRegistry
    private let state = NSLock()
    private var released = false

    private init(managerRoot: AbsolutePath, registry: FileLockRegistry, lease: FileLease) {
        self.managerRoot = managerRoot
        self.registry = registry
        self.lease = lease
    }

    public static func acquire(managerRoot: AbsolutePath,
                               owner: String? = nil) async throws -> ManagerLease {
        let root = try StorageSupport.ensurePrivateDirectory(managerRoot)
        guard let locks = root.appending("locks"),
              let managerLock = locks.appending("manager.lock") else {
            throw StorageSupport.lockError("lock.invalid_path", "The Manager lock path is invalid.", path: root)
        }
        let registry = FileLockRegistry()
        let lease = try await registry.acquire(LockDescriptor(path: managerLock,
                                                              key: "manager-single-instance",
                                                              owner: owner),
                                               mode: .exclusive)
        return ManagerLease(managerRoot: root, registry: registry, lease: lease)
    }

    public var isHeld: Bool {
        state.lock()
        defer { state.unlock() }
        return !released
    }

    public func release() async {
        guard markReleased() else { return }
        await registry.release(lease)
    }

    private func markReleased() -> Bool {
        state.lock()
        defer { state.unlock() }
        guard !released else { return false }
        released = true
        return true
    }

    deinit {
        let shouldRelease = markReleased()
        if shouldRelease {
            let registry = self.registry
            let lease = self.lease
            Task { await registry.release(lease) }
        }
    }
}
