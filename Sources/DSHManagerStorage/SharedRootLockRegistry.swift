import Foundation
import DSHManagerCore

public final class SharedRootLease: @unchecked Sendable {
    public let canonicalRoots: [AbsolutePath]
    public let leases: [FileLease]

    private let registry: FileLockRegistry
    private let state = NSLock()
    private var released = false

    internal init(canonicalRoots: [AbsolutePath], registry: FileLockRegistry, leases: [FileLease]) {
        self.canonicalRoots = canonicalRoots
        self.registry = registry
        self.leases = leases
    }

    public var isHeld: Bool {
        state.lock()
        defer { state.unlock() }
        return !released
    }

    public func release() async {
        guard markReleased() else { return }
        await registry.releaseAll(leases)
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
            let leases = self.leases
            Task { await registry.releaseAll(leases) }
        }
    }
}

public actor SharedRootLockRegistry {
    private let managerRoot: AbsolutePath
    private let resolver = CanonicalPathResolver()

    public init(managerRoot: AbsolutePath) {
        self.managerRoot = managerRoot
    }

    public func acquire(roots: [AbsolutePath],
                        profileName: String? = nil,
                        mode: LockMode = .exclusive) async throws -> SharedRootLease {
        guard !roots.isEmpty else {
            throw StorageSupport.lockError("lock.empty_roots", "At least one shared data root is required.",
                                           path: managerRoot)
        }
        let canonical = try roots.map { root -> AbsolutePath in
            guard let resolved = resolver.resolve(root) else {
                throw StorageSupport.lockError("lock.path_unresolved", "A shared data root cannot be canonicalized.",
                                               path: root)
            }
            return resolved.path
        }.sorted()
        let registry = FileLockRegistry()
        let lockRoot = try StorageSupport.ensurePrivateDirectory(
            managerRoot.appending("locks") ?? managerRoot
        )
        let rootsDirectory = try StorageSupport.ensurePrivateDirectory(
            lockRoot.appending("roots") ?? lockRoot
        )
        let rootPaths = Set(canonical.flatMap { canonicalPathAndAncestors($0) })
        let keys = try Set(rootPaths.map { try resolver.lockKey([$0]) })
        let targetKeys = try Set(canonical.map { try resolver.lockKey([$0]) })
        var requests = keys.map { key in
            let descriptor = LockDescriptor(path: rootsDirectory.appending("root-\(key).lock")!,
                                            key: "canonical-root:\(key)", owner: "shared-root")
            // Siblings share ancestors. An ancestor writer conflicts with every descendant.
            return (descriptor, targetKeys.contains(key) ? mode : .shared)
        }
        if let profileName {
            try InstanceProfilePolicy.validate(profileName)
            let profilesDirectory = try StorageSupport.ensurePrivateDirectory(
                lockRoot.appending("profiles") ?? lockRoot
            )
            let profilePath = managerRoot.appending("profiles")!.appending(profileName)!
            let key = try resolver.lockKey(canonical + [profilePath])
            requests.append((LockDescriptor(path: profilesDirectory.appending("profile-\(key).lock")!,
                                            key: "profile:\(key)", owner: "shared-root"), mode))
        }
        var leases: [FileLease] = []
        do {
            for (descriptor, requestedMode) in requests.sorted(by: { $0.0.key < $1.0.key }) {
                leases.append(try await registry.acquire(descriptor, mode: requestedMode))
            }
            return SharedRootLease(canonicalRoots: canonical, registry: registry, leases: leases)
        } catch {
            await registry.releaseAll(leases)
            throw error
        }
    }

    public func withSharedRoots<T: Sendable>(roots: [AbsolutePath],
                                             profileName: String? = nil,
                                             mode: LockMode = .exclusive,
                                             operation: @Sendable () async throws -> T) async throws -> T {
        let lease = try await acquire(roots: roots, profileName: profileName, mode: mode)
        do {
            let result = try await operation()
            await lease.release()
            return result
        } catch {
            await lease.release()
            throw error
        }
    }

    private func canonicalPathAndAncestors(_ path: AbsolutePath) -> [AbsolutePath] {
        var result: [AbsolutePath] = [path]
        var current = path
        while let parent = AbsolutePath(current.url.deletingLastPathComponent().path), parent != current {
            result.append(parent)
            current = parent
        }
        return result
    }
}
