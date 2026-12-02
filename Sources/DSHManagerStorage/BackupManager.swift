import CryptoKit
import Darwin
import Foundation
import DSHManagerCore

struct BackupEnvelope: Codable, Sendable {
    let schemaVersion: Int
    let backupID: BackupID
    let instanceID: InstanceID
    let kind: BackupKind
    let sourceGenerationID: RuntimeGenerationID?
    let scope: [BackupScope]
    let keychain: KeychainDescriptor
    let manifestHash: String
    let totalBytes: Int64
    let fileCount: Int
    let credentialsEncrypted: Bool
    let state: BackupState
    let createdAt: Date
    let expiresAt: Date?
}

struct BackupManifestPayload: Codable, Sendable {
    let backupID: BackupID
    let instanceID: InstanceID
    let sourceProfile: String?
    let directories: [BackupDirectoryEntry]
    let files: [BackupFileEntry]
    let createdAt: Date
}

struct BackupDirectoryEntry: Codable, Sendable, Hashable {
    let relativePath: String
    let mode: UInt16
}

struct BackupFileEntry: Codable, Sendable, Hashable {
    let relativePath: String
    let size: Int64
    let mode: UInt16
    let sha256: String
    let encryptedPath: String
    let context: String
    let sensitive: Bool
}

struct BackupIndex: Codable, Sendable {
    var entries: [BackupIndexEntry]
}

struct BackupIndexEntry: Codable, Sendable, Hashable {
    let backupID: BackupID
    let instanceID: InstanceID
    let state: BackupState
    let totalBytes: Int64
    let createdAt: Date
    let expiresAt: Date?
    let keychain: KeychainDescriptor
}

struct BackupSourceFile: Sendable, Hashable {
    let url: URL
    let relativePath: String
    let sensitive: Bool
}

public actor BackupManager: BackupManaging {
    let root: AbsolutePath
    let instanceStore: InstanceStore
    let generationStore: GenerationStore
    let cloner: DataGenerationCloner
    let keychain: (any KeychainStoring)?
    let keychainService: String
    let writer: AtomicFileWriter
    let locks: FileLockRegistry
    let smokeTest: (@Sendable (DataGeneration) async throws -> Bool)?
    let versionReadable: (@Sendable (DataGeneration) async -> Bool)?

    public init(root: AbsolutePath,
                instanceStore: InstanceStore,
                generationStore: GenerationStore,
                cloner: DataGenerationCloner,
                keychain: (any KeychainStoring)?,
                keychainService: String = "DSH Manager Backup",
                writer: AtomicFileWriter = AtomicFileWriter(),
                smokeTest: (@Sendable (DataGeneration) async throws -> Bool)? = nil,
                versionReadable: (@Sendable (DataGeneration) async -> Bool)? = nil) {
        self.root = root
        self.instanceStore = instanceStore
        self.generationStore = generationStore
        self.cloner = cloner
        self.keychain = keychain
        self.keychainService = keychainService
        self.writer = writer
        self.locks = FileLockRegistry()
        self.smokeTest = smokeTest
        self.versionReadable = versionReadable
    }

    public func create(instanceID: InstanceID,
                       kind: BackupKind,
                       scope: [BackupScope]) async throws -> Backup {
        guard !scope.isEmpty else {
            throw backupError("backup.empty_scope", "At least one backup scope is required.")
        }
        let uniqueScope = Array(Set(scope)).sorted { $0.rawValue < $1.rawValue }
        let instance = try await requireInstance(instanceID)
        let instanceLease = try await acquireInstanceLease(instanceID)
        let rootLease: SharedRootLease
        do {
            rootLease = try await SharedRootLockRegistry(managerRoot: root).acquire(
                roots: [instance.dshHome, instance.agentsHome],
                profileName: instance.profileName
            )
        } catch {
            await locks.release(instanceLease)
            throw error
        }
        do {
            let backup = try await createLocked(instance: instance, kind: kind, scope: uniqueScope)
            await rootLease.release()
            await locks.release(instanceLease)
            return backup
        } catch {
            await rootLease.release()
            await locks.release(instanceLease)
            throw error
        }
    }

    public func list(instanceID: InstanceID? = nil) async throws -> [Backup] {
        let entries = try loadIndex().entries + loadIndex(in: legacyBackupRoot).entries
        var backups: [Backup] = []
        var seen = Set<BackupID>()
        for entry in entries where instanceID == nil || entry.instanceID == instanceID {
            guard seen.insert(entry.backupID).inserted else { continue }
            let envelope = try loadEnvelope(entry.backupID)
            backups.append(makeBackup(envelope))
        }
        return backups.sorted { $0.createdAt > $1.createdAt }
    }

    public func verify(_ backupID: BackupID) async throws -> BackupManifest {
        let (envelope, payload, _) = try await loadVerified(backupID)
        return BackupManifest(backupID: envelope.backupID,
                               manifestHash: envelope.manifestHash,
                               fileCount: payload.files.count,
                               totalBytes: envelope.totalBytes,
                               credentialsEncrypted: envelope.credentialsEncrypted,
                               permissionsValidated: true,
                               verifiedAt: Date())
    }

    public func restore(_ backupID: BackupID,
                        options: RestoreOptions) async throws -> RestoreReport {
        guard options.createNewDataGeneration else {
            throw backupError("backup.overwrite_forbidden", "Restore must create a new data generation; in-place overwrite is forbidden.")
        }
        if options.requireSmokeTest, smokeTest == nil {
            throw backupError("backup.smoke_unavailable", "A smoke-test adapter is required for this restore.")
        }
        let (envelope, payload, key) = try await loadVerified(backupID)
        let instance = try await requireInstance(options.targetInstanceID)
        let instanceLease = try await acquireInstanceLease(options.targetInstanceID)
        let rootLease: SharedRootLease
        do {
            rootLease = try await SharedRootLockRegistry(managerRoot: root).acquire(
                roots: [instance.dshHome, instance.agentsHome],
                profileName: instance.profileName
            )
        } catch {
            await locks.release(instanceLease)
            throw error
        }
        do {
            let id = DataGenerationID(UUID().uuidString)
            let dataRoot = root.appending("data-generations") ?? root
            let directory = dataRoot.appending(id.rawValue)!
            _ = try StorageSupport.ensurePrivateDirectory(directory)
            _ = try StorageSupport.ensurePrivateDirectory(directory.appending("dsh-home")!)
            _ = try StorageSupport.ensurePrivateDirectory(directory.appending("agents-home")!)
            let sourceProfile: String?
            if let name = payload.sourceProfile { sourceProfile = name }
            else { sourceProfile = try await instanceStore.instance(id: payload.instanceID)?.profileName }
            try decryptFiles(envelope: envelope, payload: payload, key: key, to: directory,
                             sourceProfile: sourceProfile, targetProfile: instance.profileName)
            let candidate = DataGeneration(id: id,
                                           instanceID: options.targetInstanceID,
                                           parentID: nil,
                                           directory: directory,
                                           dshHome: directory.appending("dsh-home")!,
                                           agentsHome: directory.appending("agents-home")!,
                                           manifestHash: "",
                                           state: .preparing,
                                           createdAt: Date())
            let restored = try await generationStore.publishData(candidate)
            var smokePassed = false
            if options.requireSmokeTest, let smokeTest {
                smokePassed = try await smokeTest(restored)
                guard smokePassed else { throw backupError("backup.smoke_failed", "The restored data generation failed its smoke test.") }
            }
            let readable = await versionReadable?(restored) ?? false
            let report = RestoreReport(backupID: backupID,
                                       instanceID: options.targetInstanceID,
                                       dataGenerationID: restored.id,
                                       activationID: nil,
                                       permissionsValidated: true,
                                       versionReadable: readable,
                                       smokePassed: smokePassed,
                                       restoredAt: Date())
            await rootLease.release()
            await locks.release(instanceLease)
            return report
        } catch {
            await rootLease.release()
            await locks.release(instanceLease)
            throw error
        }
    }

    public func delete(_ backupID: BackupID) async throws {
        let envelope = try loadEnvelope(backupID)
        let active = try activeBackupReferences()
        guard !active.contains(backupID) else {
            throw backupError("backup.protected", "The backup is referenced by an active transaction.")
        }
        let directory = backupDirectory(backupID)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw backupError("backup.not_found", "The backup does not exist.")
        }
        try FileManager.default.removeItem(at: directory.url)
        let archive = AbsolutePath(directory.url.deletingLastPathComponent().path)!
        var index = try loadIndex(in: archive)
        index.entries.removeAll { $0.backupID == backupID }
        try await saveIndex(index, in: archive)
        if let keychain {
            try? await keychain.delete(envelope.keychain)
        }
    }

    public func prune(policy: BackupRetentionPolicy,
                      protectedIDs: Set<BackupID>) async throws -> PruneReport {
        let backups = try await list()
        let active = try activeBackupReferences()
        var protected = protectedIDs.union(active)
        if policy.protectCurrentAndPrevious {
            for instanceID in Set(backups.map(\.instanceID)) {
                if let latest = backups.filter({ $0.instanceID == instanceID }).sorted(by: { $0.createdAt > $1.createdAt }).first {
                    protected.insert(latest.id)
                }
            }
        }
        var removed: [BackupID] = []
        var reclaimed: Int64 = 0
        let grouped = Dictionary(grouping: backups.filter { $0.state == .complete }, by: \.instanceID)
        for group in grouped.values {
            let sorted = group.sorted { $0.createdAt > $1.createdAt }
            for (index, backup) in sorted.enumerated() where !protected.contains(backup.id) {
                let exceedsCount = policy.maximumBackupCount.map { index >= $0 } ?? false
                let expires = policy.maximumAge.map { duration in
                    let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000
                    return Date().timeIntervalSince(backup.createdAt) > seconds
                }
                if index >= policy.minimumBackupCount && (exceedsCount || expires == true) {
                    try await delete(backup.id)
                    removed.append(backup.id)
                    reclaimed += backup.totalBytes
                }
            }
        }
        return PruneReport(removedBackupIDs: removed, reclaimedBytes: reclaimed)
    }
}
