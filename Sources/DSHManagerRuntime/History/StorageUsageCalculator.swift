import Darwin
import Foundation
import DSHManagerCore
import DSHManagerStorage

public enum StorageUsageCategory: String, Codable, Sendable, Hashable, CaseIterable {
    case runtime
    case data
    case backups
    case cache
    case logs
}

public struct StorageUsageSnapshot: Sendable, Codable, Hashable {
    public let instanceID: InstanceID?
    public let bytesByCategory: [StorageUsageCategory: Int64]
    public let unavailableReasons: [StorageUsageCategory: String]
    public let sampledAt: Date

    public init(instanceID: InstanceID?,
                bytesByCategory: [StorageUsageCategory: Int64],
                unavailableReasons: [StorageUsageCategory: String],
                sampledAt: Date) {
        self.instanceID = instanceID
        self.bytesByCategory = bytesByCategory
        self.unavailableReasons = unavailableReasons
        self.sampledAt = sampledAt
    }

    public var isComplete: Bool { unavailableReasons.isEmpty }
    public var totalBytes: Int64? {
        guard isComplete else { return nil }
        return StorageCategoryTotal.sum(bytesByCategory.values)
    }
    public func bytes(for category: StorageUsageCategory) -> Int64? { bytesByCategory[category] }
}

public struct StorageUsageCalculator: Sendable {
    private let root: AbsolutePath
    private let instanceStore: InstanceStoring
    private let backupManager: BackupManaging?
    private let now: @Sendable () -> Date

    public init(root: AbsolutePath,
                instanceStore: InstanceStoring,
                backupManager: BackupManaging? = nil,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.root = root
        self.instanceStore = instanceStore
        self.backupManager = backupManager
        self.now = now
    }

    public func calculate(instanceID: InstanceID?) async throws -> StorageUsageSnapshot {
        if let instanceID {
            return try await calculateForInstance(instanceID)
        }
        let instances = try await instanceStore.snapshot()
        var snapshots: [StorageUsageSnapshot] = []
        for instance in instances {
            snapshots.append(try await calculateForInstance(instance.id))
        }
        var bytes: [StorageUsageCategory: Int64] = [:]
        var unavailable: [StorageUsageCategory: String] = [:]
        for category in [StorageUsageCategory.runtime, .data, .backups, .logs] {
            var total: Int64 = 0
            var missing = false
            for snapshot in snapshots {
                guard let value = snapshot.bytesByCategory[category] else {
                    missing = true
                    break
                }
                guard let sum = StorageCategoryTotal.adding(total, value) else {
                    missing = true
                    break
                }
                total = sum
            }
            if missing {
                unavailable[category] = "instance_usage_unavailable"
            } else {
                bytes[category] = total
            }
        }

        let downloads = root.appending("downloads")
        let staging = root.appending("staging")
        if let downloads, let staging,
           let downloadBytes = directoryUsage(at: downloads),
           let stagingBytes = directoryUsage(at: staging),
           let cacheBytes = StorageCategoryTotal.adding(downloadBytes, stagingBytes) {
            bytes[.cache] = cacheBytes
        } else {
            unavailable[.cache] = "cache.directory_missing"
        }

        if snapshots.isEmpty, let logs = root.appending("logs") {
            if let logBytes = directoryUsage(at: logs, excluding: ["web-data", "exports"]) {
                bytes[.logs] = logBytes
            } else {
                unavailable[.logs] = "logs.directory_missing"
            }
        }
        return StorageUsageSnapshot(instanceID: nil,
                                    bytesByCategory: bytes,
                                    unavailableReasons: unavailable,
                                    sampledAt: now())
    }

    private func calculateForInstance(_ instanceID: InstanceID) async throws -> StorageUsageSnapshot {
        guard let instance = try await instanceStore.instance(id: instanceID) else {
            throw HistoryQueryError.instanceNotFound(instanceID)
        }
        let records = try await instanceStore.generations(instanceID: instanceID)
        var bytes: [StorageUsageCategory: Int64] = [:]
        var unavailable: [StorageUsageCategory: String] = [:]

        if let runtime = generationUsage(records, kind: .runtime) {
            bytes[.runtime] = runtime
        } else {
            unavailable[.runtime] = "runtime.measurement_failed"
        }
        if let data = generationUsage(records, kind: .data) {
            bytes[.data] = data
        } else {
            unavailable[.data] = "data.measurement_failed"
        }

        if let backupManager {
            do {
                let backups = try await backupManager.list(instanceID: instanceID)
                if let total = StorageCategoryTotal.sum(backups.map(\.totalBytes)) {
                    bytes[.backups] = total
                } else {
                    unavailable[.backups] = "backup.size_invalid"
                }
            } catch {
                unavailable[.backups] = "backup.history_unavailable"
            }
        } else {
            unavailable[.backups] = "backup.source_unavailable"
        }
        unavailable[.cache] = "cache.shared_scope"

        let instanceLogs = (root.appending("logs"))?.appending(instance.id.rawValue)
        if let instanceLogs, let logBytes = directoryUsage(at: instanceLogs) {
            bytes[.logs] = logBytes
        } else {
            unavailable[.logs] = "logs.directory_missing"
        }
        _ = instance
        return StorageUsageSnapshot(instanceID: instanceID,
                                    bytesByCategory: bytes,
                                    unavailableReasons: unavailable,
                                    sampledAt: now())
    }

    private func generationUsage(_ records: [GenerationRecord], kind: GenerationKind) -> Int64? {
        let matching = records.filter { $0.kind == kind }
        if matching.isEmpty { return 0 }
        let decoder = JSONDecoder()
        var total: Int64 = 0
        for record in matching {
            guard let data = try? Data(contentsOf: record.manifestPath.url) else { return nil }
            let directory: AbsolutePath
            switch kind {
            case .runtime:
                guard let manifest = try? decoder.decode(RuntimeGenerationManifest.self, from: data) else { return nil }
                directory = manifest.generation.directory
            case .data:
                guard let manifest = try? decoder.decode(DataGenerationManifest.self, from: data) else { return nil }
                directory = manifest.generation.directory
            case .activation:
                continue
            }
            guard let size = directoryUsage(at: directory),
                  let sum = StorageCategoryTotal.adding(total, size) else { return nil }
            total = sum
        }
        return total
    }

    private func directoryUsage(at path: AbsolutePath, excluding excluded: Set<String> = []) -> Int64? {
        var st = stat()
        guard lstat(path.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return walkDirectory(path.url, excluding: excluded)
    }

    private func walkDirectory(_ url: URL, excluding excluded: Set<String>) -> Int64? {
        guard let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else {
            return nil
        }
        var total: Int64 = 0
        for child in children {
            if excluded.contains(child.lastPathComponent) { continue }
            var st = stat()
            guard lstat(child.path, &st) == 0 else { return nil }
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                guard let size = walkDirectory(child, excluding: excluded),
                      let sum = StorageCategoryTotal.adding(total, size) else { return nil }
                total = sum
            case S_IFREG:
                guard let sum = StorageCategoryTotal.adding(total, Int64(st.st_size)) else { return nil }
                total = sum
            case S_IFLNK:
                continue
            default:
                return nil
            }
        }
        return total
    }
}

private enum StorageCategoryTotal {
    static func sum(_ values: some Sequence<Int64>) -> Int64? {
        var total: Int64 = 0
        for value in values {
            guard value >= 0, let sum = adding(total, value) else { return nil }
            total = sum
        }
        return total
    }

    static func adding(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow || sum < 0 ? nil : sum
    }
}
