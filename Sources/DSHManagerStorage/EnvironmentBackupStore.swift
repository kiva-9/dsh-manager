import Darwin
import Foundation
import DSHManagerCore

public struct EnvironmentBackup: Codable, Sendable, Hashable, Identifiable {
    public let id: BackupID
    public let createdAt: Date
    public let version: SemanticVersion?
}

public actor EnvironmentBackupStore {
    private static let retainedBackups = 3
    private static let pruningPrefix = ".pruning-"

    private struct Manifest: Codable, Equatable {
        let record: EnvironmentBackup
        let environmentID: UUID
        let tree: [EnvironmentTree.Entry]
        let fileDigests: [String]
    }

    private let root: AbsolutePath
    private let archive: AbsolutePath
    private let keychain: any KeychainStoring
    private let keychainService: String

    public init(root: AbsolutePath, keychain: any KeychainStoring, keychainService: String = "DSH Manager Environment Backups") {
        self.root = root
        archive = root.appending("backups")!.appending("environment")!
        self.keychain = keychain
        self.keychainService = keychainService
    }

    public func list() throws -> [EnvironmentBackup] {
        guard try archiveExists() else { return [] }
        return try ManagedFiles.children(of: archive)
            .filter { UUID(uuidString: $0) != nil }
            .compactMap { try? record(id: BackupID($0)) }
            .sorted {
                if $0.createdAt == $1.createdAt { return $0.id.rawValue < $1.id.rawValue }
                return $0.createdAt > $1.createdAt
            }
    }

    /// The caller has stopped DSH and holds its data-root lease while files are read.
    public func create(environment: FixedEnvironment, version: InstalledVersion?,
                       deferPruning: Bool = false) async throws -> EnvironmentBackup {
        let lock = try archiveLock()
        defer { lock.unlockAndClose() }
        let marker = try environmentMarker(environment)
        let tree = try EnvironmentTree(snapshotOf: .init(dsh: environment.dshHome, agents: environment.agentsHome))
        let id = BackupID(UUID().uuidString)
        let metadata = EnvironmentBackup(id: id, createdAt: Date(), version: version?.exactVersion)
        let key = BackupCrypto.randomKey()
        let descriptor = keychainDescriptor(id)
        do { try await keychain.write(key, for: descriptor) }
        catch { throw failure("key_unavailable", "The backup encryption key could not be saved.") }
        let stage = archive.appending("." + id.rawValue + ".creating")!
        let destination = try directory(id)
        do {
            try ManagedFiles.directory(stage, create: true)
            let files = tree.entries.filter { $0.kind == .file }.sorted { $0.path < $1.path }
            var digests: [String] = []
            for (index, entry) in files.enumerated() {
                let data = try tree.contents(of: entry)
                let digest = StorageSupport.sha256(data)
                try encrypt(data, as: fileName(index), in: stage, key: key, id: id)
                digests.append(digest)
            }
            guard try tree.unchanged() else {
                throw failure("source_changed", "The DSH data changed while the backup was created.")
            }
            let manifest = Manifest(record: metadata, environmentID: marker.id, tree: tree.entries, fileDigests: digests)
            try encrypt(StorageSupport.jsonEncoder.encode(manifest), as: "manifest.bin", in: stage, key: key, id: id)
            let savedKey = try await readKey(for: id)
            guard try loadManifest(in: stage, metadata: metadata, key: savedKey) == manifest else {
                throw failure("verification_failed", "The encrypted backup manifest could not be verified.")
            }
            try verifyFiles(manifest, key: savedKey, in: stage)
            try AtomicFileWriter.writeJSON(metadata, to: stage.appending("backup.json")!.url)
            try ManagedFiles.publish(stage, to: destination)
            let published = try record(id: id)
            guard published == metadata else {
                throw failure("verification_failed", "The published backup metadata changed during verification.")
            }
            if !deferPruning { await pruneVerified(after: published, for: marker.id) }
            return published
        } catch {
            try? FileManager.default.removeItem(at: stage.url)
            // A publish may have succeeded before the parent fsync reported an
            // error. Never discard the key for an archive visible on disk.
            if (try? ManagedFiles.directory(destination)) == false { try? await keychain.delete(descriptor) }
            throw error
        }
    }

    public func verify(_ id: BackupID) async throws -> EnvironmentBackup {
        try await verifiedBackup(id).0
    }

    /// Complete deferred retention after a restore and its restart have succeeded.
    public func prune(after checkpoint: BackupID, environment: FixedEnvironment) async {
        guard let lock = try? archiveLock() else { return }
        defer { lock.unlockAndClose() }
        guard let marker = try? environmentMarker(environment),
              let (backup, _) = try? await verifiedBackup(checkpoint, environmentID: marker.id) else { return }
        await pruneVerified(after: backup, for: marker.id)
    }

    /// Replaces both stopped homes in one atomic exchange. The paths and program
    /// selection are independent of the backup that supplied the new contents.
    public func restore(_ id: BackupID, into environment: FixedEnvironment) async throws {
        let lock = try archiveLock()
        defer { lock.unlockAndClose() }
        let (_, manifest, key) = try await open(id)
        let marker = try environmentMarker(environment)
        guard manifest.environmentID == marker.id else {
            throw failure("environment_mismatch", "The backup belongs to a different DSH data environment.")
        }
        let directory = try directory(id)
        let stage = root.appending(".restore-" + UUID().uuidString)!
        try ManagedFiles.directory(stage, create: true)
        var exchanged = false
        defer { if !exchanged { try? FileManager.default.removeItem(at: stage.url) } }
        let staged = FixedEnvironment(root: stage, profile: marker.profile)
        let files = manifest.tree.filter { $0.kind == .file }.sorted { $0.path < $1.path }
        let indices = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($0.element.path, $0.offset) })
        try EnvironmentTree.materialize(manifest.tree, into: staged) { entry in
            try verifiedFile(indices[entry.path]!, manifest: manifest, key: key, in: directory)
        }
        try marker.write(to: stage)
        guard renamex_np(stage.rawValue, environment.root.rawValue, UInt32(RENAME_SWAP)) == 0 else {
            throw failure("restore_exchange_failed", "The restored homes could not be exchanged atomically on this volume.")
        }
        exchanged = true
        try StorageSupport.fsyncDirectory(root.url)
        // The caller keeps a pre-restore backup. A failed cleanup leaves the
        // old tree privately staged and does not change the restored outcome.
        try? FileManager.default.removeItem(at: stage.url)
    }

    private func open(_ id: BackupID) async throws -> (EnvironmentBackup, Manifest, Data) {
        let backup = try record(id: id)
        let key = try await readKey(for: id)
        let manifest = try loadManifest(in: directory(id), metadata: backup, key: key)
        return (backup, manifest, key)
    }

    private func verifiedBackup(_ id: BackupID, environmentID: UUID? = nil) async throws -> (EnvironmentBackup, Manifest) {
        let (backup, manifest, key) = try await open(id)
        if let environmentID, manifest.environmentID != environmentID {
            throw failure("environment_mismatch", "The backup belongs to a different DSH data environment.")
        }
        try verifyFiles(manifest, key: key, in: directory(id))
        return (backup, manifest)
    }

    private func readKey(for id: BackupID) async throws -> Data {
        do {
            guard let stored = try await keychain.read(keychainDescriptor(id)), stored.count == 32 else {
                throw failure("key_unavailable", "The backup encryption key is missing.")
            }
            return stored
        } catch { throw failure("key_unavailable", "The backup encryption key is unavailable.") }
    }

    private func loadManifest(in directory: AbsolutePath, metadata: EnvironmentBackup, key: Data) throws -> Manifest {
        let data = try decrypt("manifest.bin", in: directory, key: key, id: metadata.id)
        let manifest = try StorageSupport.jsonDecoder.decode(Manifest.self, from: data)
        guard manifest.record == metadata, manifest.fileDigests.count == manifest.tree.filter({ $0.kind == .file }).count else {
            throw failure("verification_failed", "The backup manifest does not match its metadata.")
        }
        try EnvironmentTree.validate(manifest.tree, at: directory)
        return manifest
    }

    private func verifiedFile(_ index: Int, manifest: Manifest, key: Data, in directory: AbsolutePath) throws -> Data {
        let contents = try decrypt(fileName(index), in: directory, key: key, id: manifest.record.id)
        guard StorageSupport.sha256(contents) == manifest.fileDigests[index] else {
            throw failure("verification_failed", "A backed-up file could not be verified.")
        }
        return contents
    }

    private func verifyFiles(_ manifest: Manifest, key: Data, in directory: AbsolutePath) throws {
        for index in manifest.fileDigests.indices {
            _ = try verifiedFile(index, manifest: manifest, key: key, in: directory)
        }
    }

    private func pruneVerified(after checkpoint: EnvironmentBackup, for environmentID: UUID) async {
        // Unknown recovery state and unreadable archives are left for a later
        // pass. A clean-up failure does not invalidate the new checkpoint.
        guard let backups = try? list(), backups.contains(checkpoint),
              let paths = try? ManagedFiles.children(of: archive) else { return }
        let protected: Set<BackupID>
        do {
            let pendingID = try await VersionStore(root: root).pendingSwitch()?.backupID
            protected = Set([pendingID, checkpoint.id].compactMap { $0 })
        } catch { return }

        for path in paths where path.hasPrefix(Self.pruningPrefix) {
            let id = BackupID(String(path.dropFirst(Self.pruningPrefix.count)))
            guard UUID(uuidString: id.rawValue) != nil, !protected.contains(id) else { continue }
            try? await finishPruning(id)
        }

        var verified = 0
        for backup in backups {
            if backup.id == checkpoint.id {
                verified += 1
                continue
            }
            guard let (readback, manifest) = try? await verifiedBackup(backup.id, environmentID: environmentID),
                  readback == backup else { continue }
            verified += 1
            if verified > Self.retainedBackups, !protected.contains(backup.id) {
                try? await retire(backup.id, fileCount: manifest.fileDigests.count)
            }
        }
    }

    private func retire(_ id: BackupID, fileCount: Int) async throws {
        let directory = try directory(id)
        let expected = Set(["backup.json", "manifest.bin"] + (0..<fileCount).map(fileName))
        guard Set(try ManagedFiles.children(of: directory)) == expected else { return }
        try ManagedFiles.publish(directory, to: pruningDirectory(id))
        try await finishPruning(id)
    }

    private func finishPruning(_ id: BackupID) async throws {
        let retired = pruningDirectory(id)
        guard try ManagedFiles.metadata(directory(id)) == nil,
              try ManagedFiles.directory(retired) else { return }
        let children = try ManagedFiles.children(of: retired)
        for name in children {
            let index = Int(name.dropFirst("file-".count).dropLast(".bin".count))
            let isPayload = index.map { $0 >= 0 && fileName($0) == name } == true
            guard name == "backup.json" || name == "manifest.bin" || isPayload,
                  let path = retired.appending(name),
                  let info = try ManagedFiles.metadata(path), info.st_mode & S_IFMT == S_IFREG else { return }
        }
        for name in children {
            guard unlink(retired.appending(name)!.rawValue) == 0 else {
                throw failure("prune_failed", "A retired backup file could not be removed.")
            }
        }
        try StorageSupport.fsyncDirectory(retired.url)
        // Keep the hidden directory as a retry marker until its key is gone.
        try await keychain.delete(keychainDescriptor(id))
        guard rmdir(retired.rawValue) == 0 else {
            throw failure("prune_failed", "A retired backup directory could not be removed.")
        }
        try StorageSupport.fsyncDirectory(archive.url)
    }

    private func pruningDirectory(_ id: BackupID) -> AbsolutePath {
        archive.appending(Self.pruningPrefix + id.rawValue)!
    }

    private func encrypt(_ data: Data, as name: String, in directory: AbsolutePath, key: Data, id: BackupID) throws {
        let ciphertext = try BackupCrypto.encrypt(data, key: key, backupID: id, context: name)
        try ManagedFiles.writeFile(ciphertext, to: directory.appending(name)!, mode: 0o600)
    }

    private func decrypt(_ name: String, in directory: AbsolutePath, key: Data, id: BackupID) throws -> Data {
        do {
            return try BackupCrypto.decrypt(ManagedFiles.readFile(directory.appending(name)!),
                                            key: key, backupID: id, context: name)
        } catch {
            throw failure("verification_failed", "An encrypted backup file could not be authenticated.")
        }
    }

    private func fileName(_ index: Int) -> String { "file-\(index).bin" }

    private func record(id: BackupID) throws -> EnvironmentBackup {
        let directory = try directory(id)
        guard try archiveExists(), try ManagedFiles.directory(directory),
              let backup = try ManagedFiles.read(EnvironmentBackup.self, from: directory.appending("backup.json")!),
              backup.id == id else {
            throw failure("not_found", "The backup is missing or its metadata is invalid.")
        }
        return backup
    }

    private func directory(_ id: BackupID) throws -> AbsolutePath {
        guard UUID(uuidString: id.rawValue) != nil, let directory = archive.appending(id.rawValue) else {
            throw failure("invalid_id", "The backup identifier is invalid.")
        }
        return directory
    }

    private func keychainDescriptor(_ id: BackupID) -> KeychainDescriptor {
        KeychainDescriptor(service: keychainService, account: "backup.\(id.rawValue)")
    }

    private func environmentMarker(_ environment: FixedEnvironment) throws -> EnvironmentMarker {
        guard environment.root == root.appending("environment"), try ManagedFiles.directory(root),
              let marker = try EnvironmentMarker.load(from: environment.root), marker.profile == environment.profile else {
            throw failure("invalid_environment", "The fixed DSH data environment could not be verified.")
        }
        return marker
    }

    private func archiveExists() throws -> Bool {
        try ManagedFiles.directory(root) && ManagedFiles.directory(root.appending("backups")!) && ManagedFiles.directory(archive)
    }

    private func archiveLock() throws -> FileLock {
        try ManagedFiles.directory(root, create: true)
        try ManagedFiles.directory(root.appending("backups")!, create: true)
        try ManagedFiles.directory(archive, create: true)
        return try FileLock(path: archive.appending(".archive.lock")!, mode: .exclusive, owner: "DSH environment backup")
    }

    private func failure(_ code: String, _ message: String) -> BackupError {
        BackupError(code: "backup." + code, message: message,
                    diagnosticContext: DiagnosticContext(operation: "backup.environment", errorCategory: "storage"),
                    isRetryable: true, userImpact: "The backup operation did not complete.",
                    recoveryActions: [.retry, .exportDiagnostics])
    }
}
