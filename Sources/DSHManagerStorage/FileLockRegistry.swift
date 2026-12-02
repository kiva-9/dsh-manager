import Foundation
import DSHManagerCore

public actor FileLockRegistry: FileLocking {
    private struct Key: Hashable {
        let path: AbsolutePath
        let lockKey: String
    }

    private struct Entry {
        let lock: FileLock
        let lease: FileLease
        var references: Int
    }

    private var entries: [Key: Entry] = [:]
    private var leases: [FileLeaseID: Key] = [:]

    public init() {}

    public func acquire(_ descriptor: LockDescriptor, mode: LockMode) async throws -> FileLease {
        try await acquireAll([descriptor], mode: mode)[0]
    }

    public func acquireAll(_ descriptors: [LockDescriptor], mode: LockMode) async throws -> [FileLease] {
        let ordered = descriptors.sorted {
            if $0.key == $1.key { return $0.path < $1.path }
            return $0.key < $1.key
        }
        var acquired: [FileLeaseID] = []
        do {
            var result: [FileLease] = []
            for descriptor in ordered {
                let key = Key(path: descriptor.path, lockKey: descriptor.key)
                if var existing = entries[key] {
                    guard existing.lease.mode == .exclusive || mode == .shared else {
                        throw StorageSupport.lockError("lock.mode_conflict",
                                                       "A shared lock cannot be upgraded while it is referenced.",
                                                       path: descriptor.path)
                    }
                    existing.references += 1
                    entries[key] = existing
                    leases[existing.lease.id] = key
                    acquired.append(existing.lease.id)
                    result.append(FileLease(id: existing.lease.id,
                                            descriptor: descriptor,
                                            mode: mode,
                                            acquiredAt: existing.lease.acquiredAt))
                    continue
                }
                let lock = try FileLock(path: descriptor.path, mode: mode, owner: descriptor.owner)
                let lease = FileLease(id: FileLeaseID(UUID().uuidString),
                                      descriptor: descriptor,
                                      mode: mode,
                                      acquiredAt: Date())
                entries[key] = Entry(lock: lock, lease: lease, references: 1)
                leases[lease.id] = key
                acquired.append(lease.id)
                result.append(lease)
            }
            return result
        } catch {
            for id in acquired.reversed() { releaseInternal(id) }
            throw error
        }
    }

    public func release(_ lease: FileLease) async {
        releaseInternal(lease.id)
    }

    public func releaseAll(_ leases: [FileLease]) async {
        for lease in leases.reversed() { releaseInternal(lease.id) }
    }

    public var heldLeaseCount: Int { leases.count }

    private func releaseInternal(_ id: FileLeaseID) {
        guard let key = leases[id] else { return }
        guard var entry = entries[key] else {
            leases.removeValue(forKey: id)
            return
        }
        entry.references -= 1
        if entry.references <= 0 {
            entries.removeValue(forKey: key)
            leases.removeValue(forKey: id)
            entry.lock.unlockAndClose()
        } else {
            entries[key] = entry
        }
    }
}
