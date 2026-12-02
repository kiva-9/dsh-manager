import Darwin
import Foundation
import DSHManagerCore

private struct BackupSourceCollector {
    var files: [BackupSourceFile] = []
    var directories: [BackupDirectoryEntry] = []
    var seenFiles: Set<String> = []
    var seenDirectories: Set<String> = []
}

extension BackupManager {
    func createLocked(instance: Instance, kind: BackupKind, scope: [BackupScope]) async throws -> Backup {
        guard let keychain else { throw backupError("backup.key_unavailable", "A Keychain key port is required for encrypted backups.") }
        let (collector, sourceGenerationID) = try await collectSources(instance: instance, scope: scope)
        let id = BackupID(UUID().uuidString)
        let descriptor = KeychainDescriptor(service: keychainService, account: "backup.\(id.rawValue)")
        let key = BackupCrypto.randomKey()
        do {
            try await keychain.write(key, for: descriptor)
        } catch {
            throw backupError("backup.keychain_failed", "The backup key could not be stored in Keychain.")
        }
        let backupRoot = try StorageSupport.ensurePrivateDirectory(archiveRoot)
        let staging = backupRoot.appending(".\(id.rawValue).creating")!
        let final = backupRoot.appending(id.rawValue)!
        var rehearsal: AbsolutePath?
        do {
            _ = try StorageSupport.ensurePrivateDirectory(staging)
            _ = try StorageSupport.ensurePrivateDirectory(staging.appending("files")!)
            _ = try StorageSupport.ensurePrivateDirectory(staging.appending("encrypted")!)
            var entries: [BackupFileEntry] = []
            var totalBytes: Int64 = 0
            for (index, source) in collector.files.enumerated() {
                let plaintext = try Data(contentsOf: source.url, options: [.mappedIfSafe])
                let encryptedPath = "files/\(index).bin"
                let encrypted = try BackupCrypto.encrypt(plaintext, key: key, backupID: id, context: "file:\(index)")
                try writePrivateData(encrypted, to: staging.url.appendingPathComponent(encryptedPath), mode: 0o600)
                entries.append(BackupFileEntry(relativePath: source.relativePath,
                                               size: Int64(plaintext.count),
                                               mode: try StorageSupport.permissions(source.url),
                                               sha256: StorageSupport.sha256(plaintext),
                                               encryptedPath: encryptedPath,
                                               context: "file:\(index)",
                                               sensitive: source.sensitive))
                totalBytes += Int64(plaintext.count)
            }
            let payload = BackupManifestPayload(backupID: id,
                                                instanceID: instance.id,
                                                sourceProfile: instance.profileName,
                                                directories: collector.directories.sorted { $0.relativePath < $1.relativePath },
                                                files: entries,
                                                createdAt: Date())
            let manifestData = try StorageSupport.jsonEncoder.encode(payload)
            let manifestCiphertext = try BackupCrypto.encrypt(manifestData, key: key, backupID: id, context: "manifest")
            try writePrivateData(manifestCiphertext,
                                 to: staging.url.appendingPathComponent("encrypted/manifest.bin"),
                                 mode: 0o600)
            let envelope = BackupEnvelope(schemaVersion: 1,
                                          backupID: id,
                                          instanceID: instance.id,
                                          kind: kind,
                                          sourceGenerationID: sourceGenerationID,
                                          scope: scope,
                                          keychain: descriptor,
                                          manifestHash: StorageSupport.sha256(manifestData),
                                          totalBytes: totalBytes,
                                          fileCount: entries.count,
                                          credentialsEncrypted: true,
                                          state: .complete,
                                          createdAt: payload.createdAt,
                                          expiresAt: nil)
            try await writer.writeAtomically(envelope,
                                             to: staging.url.appendingPathComponent("manifest.json"),
                                             permissions: .privateFile)
            let rehearsalRoot = try StorageSupport.ensurePrivateDirectory(
                (root.appending("tmp") ?? root).appending("backup-rehearsal") ?? root
            ).appending(UUID().uuidString)!
            rehearsal = rehearsalRoot
            _ = try StorageSupport.ensurePrivateDirectory(rehearsalRoot)
            try decryptFiles(envelope: envelope, payload: payload, key: key, to: rehearsalRoot, sourceDirectory: staging)
            guard rename(staging.path, final.path) == 0 else {
                throw backupError("backup.publish_failed", "The verified backup could not be published atomically.")
            }
            try StorageSupport.fsyncDirectory(backupRoot.url)
            if let rehearsal { try? FileManager.default.removeItem(at: rehearsal.url) }
            var index = try loadIndex()
            index.entries.removeAll { $0.backupID == id }
            index.entries.append(BackupIndexEntry(backupID: id,
                                                  instanceID: instance.id,
                                                  state: .complete,
                                                  totalBytes: totalBytes,
                                                  createdAt: envelope.createdAt,
                                                  expiresAt: nil,
                                                  keychain: descriptor))
            try await saveIndex(index)
            return makeBackup(envelope)
        } catch {
            try? FileManager.default.removeItem(at: staging.url)
            if let rehearsal { try? FileManager.default.removeItem(at: rehearsal.url) }
            try? await keychain.delete(descriptor)
            if let error = error as? DSHManagerError { throw error }
            throw backupError("backup.create_failed", "The encrypted backup could not be created and verified.")
        }
    }

    fileprivate func collectSources(instance: Instance, scope: [BackupScope]) async throws -> (BackupSourceCollector, RuntimeGenerationID?) {
        let current = try await generationStore.currentActivation(instanceID: instance.id)
        let data: DataGeneration?
        if let current { data = try await generationStore.data(id: current.dataGenerationID) } else { data = nil }
        let dshHome = data?.dshHome ?? instance.dshHome
        let agentsHome = data?.agentsHome ?? instance.agentsHome
        try InstanceProfilePolicy.validate(instance.profileName)
        let profiles = dshHome.appending("profiles")!
        let profileRoot = profiles.appending(instance.profileName)!
        if scope.contains(where: { $0 != .managerMetadata && $0 != .agentsHome }) {
            var st = stat()
            guard lstat(dshHome.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else {
                throw backupError("backup.unsafe_source", "The DSH home must be a real directory.")
            }
        }
        var collector = BackupSourceCollector()
        for requested in scope {
            switch requested {
            case .credentials:
                try addFile(dshHome.url.appendingPathComponent(".credentials.yaml"),
                            relativePath: "dsh-home/.credentials.yaml", optional: true, collector: &collector)
            case .environment:
                try addFile(dshHome.url.appendingPathComponent(".env"),
                            relativePath: "dsh-home/.env", optional: true, collector: &collector)
            case .sessions:
                try addDirectory(dshHome.url.appendingPathComponent("sessions"),
                                 prefix: "dsh-home/sessions", optional: true, collector: &collector)
            case .storages:
                try addDirectory(dshHome.url.appendingPathComponent("storages"),
                                 prefix: "dsh-home/storages", optional: true, collector: &collector)
            case .attachments:
                try addDirectory(dshHome.url.appendingPathComponent("attachments"),
                                 prefix: "dsh-home/attachments", optional: true, collector: &collector)
            case .dshHome:
                try addDirectory(dshHome.url, prefix: "dsh-home", collector: &collector)
            case .agentsHome:
                try addDirectory(agentsHome.url, prefix: "agents-home", collector: &collector)
            case .profile:
                var st = stat()
                if lstat(profiles.path, &st) != 0, errno == ENOENT { continue }
                guard st.st_mode & S_IFMT == S_IFDIR else {
                    throw backupError("backup.unsafe_source", "The profile parent is not a real directory.")
                }
                try addDirectory(profileRoot.url, prefix: "dsh-home/profiles/\(instance.profileName)", optional: true, collector: &collector)
            case .managerMetadata:
                let instanceDirectory = (root.appending("instances") ?? root).appending(instance.id.rawValue)!
                try addFile(instanceDirectory.appendingPathComponent("instance.json"),
                            relativePath: "manager-metadata/instance.json", collector: &collector)
            }
        }
        return (collector, current?.runtimeGenerationID)
    }

    private func addDirectory(_ url: URL,
                              prefix: String,
                              optional: Bool = false,
                              collector: inout BackupSourceCollector) throws {
        var st = stat()
        let status = lstat(url.path, &st)
        if optional, status != 0, errno == ENOENT { return }
        guard status == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw backupError("backup.source_missing", "A requested backup directory is missing or unsafe.")
        }
        try addDirectoryEntry(url, relativePath: prefix, mode: st.st_mode & 0o777, collector: &collector)
        for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            var childStat = stat()
            guard lstat(child.path, &childStat) == 0 else {
                throw backupError("backup.source_unreadable", "A backup source path cannot be inspected.")
            }
            let relative = prefix + "/" + child.lastPathComponent
            switch childStat.st_mode & S_IFMT {
            case S_IFDIR:
                try addDirectory(child, prefix: relative, collector: &collector)
            case S_IFREG:
                try addFile(child, relativePath: relative, collector: &collector)
            default:
                throw backupError("backup.unsafe_source", "Backup sources cannot contain symbolic links or special files.")
            }
        }
    }

    private func addDirectoryEntry(_ url: URL,
                                   relativePath: String,
                                   mode: mode_t,
                                   collector: inout BackupSourceCollector) throws {
        guard RelativePath(validating: relativePath) != nil else {
            throw backupError("backup.invalid_relative_path", "A backup directory produced an invalid relative path.")
        }
        guard collector.seenDirectories.insert(relativePath).inserted else { return }
        collector.directories.append(BackupDirectoryEntry(relativePath: relativePath, mode: UInt16(mode & 0o777)))
    }

    private func addFile(_ url: URL,
                         relativePath: String,
                         optional: Bool = false,
                         collector: inout BackupSourceCollector) throws {
        guard RelativePath(validating: relativePath) != nil else {
            throw backupError("backup.invalid_relative_path", "A backup source produced an invalid relative path.")
        }
        var st = stat()
        let status = lstat(url.path, &st)
        if optional, status != 0, errno == ENOENT { return }
        guard status == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw backupError("backup.source_missing", "A requested backup file is missing or unsafe.")
        }
        let sensitive = isSensitive(relativePath)
        if sensitive {
            guard (st.st_mode & 0o077) == 0 else {
                throw backupError("backup.insecure_permissions", "Sensitive backup files must not be group- or world-accessible.")
            }
            var parentStat = stat()
            guard lstat(url.deletingLastPathComponent().path, &parentStat) == 0,
                  (parentStat.st_mode & 0o077) == 0 else {
                throw backupError("backup.insecure_permissions", "Sensitive backup directories must not be group- or world-accessible.")
            }
        }
        guard collector.seenFiles.insert(relativePath).inserted else { return }
        let components = Array(relativePath.split(separator: "/"))
        let parentComponents = components.dropLast()
        var directoryURL = url.deletingLastPathComponent()
        for index in stride(from: parentComponents.count - 1, through: 0, by: -1) {
            let prefix = parentComponents.prefix(index + 1).joined(separator: "/")
            var directoryStat = stat()
            guard lstat(directoryURL.path, &directoryStat) == 0, (directoryStat.st_mode & S_IFMT) == S_IFDIR else {
                throw backupError("backup.source_unreadable", "A backup parent directory cannot be inspected.")
            }
            try addDirectoryEntry(directoryURL, relativePath: prefix, mode: directoryStat.st_mode & 0o777, collector: &collector)
            directoryURL = directoryURL.deletingLastPathComponent()
        }
        collector.files.append(BackupSourceFile(url: url, relativePath: relativePath, sensitive: sensitive))
    }

    private func isSensitive(_ relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        return lower.hasSuffix("/.credentials.yaml") || lower.hasSuffix("/.env") ||
            lower.contains("/credentials/") || lower.hasPrefix("credentials/")
    }

    func loadEnvelope(_ backupID: BackupID) throws -> BackupEnvelope {
        guard BackupManager.isValidComponent(backupID.rawValue) else {
            throw backupError("backup.invalid_id", "The backup ID is invalid.")
        }
        let url = backupDirectory(backupID).appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw backupError("backup.not_found", "The backup does not exist.")
        }
        do {
            let envelope = try StorageSupport.jsonDecoder.decode(BackupEnvelope.self, from: Data(contentsOf: url))
            guard envelope.schemaVersion == 1, envelope.backupID == backupID else {
                throw backupError("backup.manifest_invalid", "The backup envelope is invalid.")
            }
            return envelope
        } catch {
            throw backupError("backup.manifest_invalid", "The backup envelope is invalid or unreadable.")
        }
    }

    func loadVerified(_ backupID: BackupID) async throws -> (BackupEnvelope, BackupManifestPayload, Data) {
        let envelope = try loadEnvelope(backupID)
        guard envelope.state == .complete else { throw backupError("backup.incomplete", "The backup is not complete.") }
        guard let keychain else { throw backupError("backup.key_unavailable", "A Keychain key port is required to verify this backup.") }
        let key: Data
        do {
            guard let stored = try await keychain.read(envelope.keychain), stored.count == 32 else {
                throw backupError("backup.key_unavailable", "The backup key is unavailable.")
            }
            key = stored
        } catch {
            throw backupError("backup.key_unavailable", "The backup key could not be read from Keychain.")
        }
        do {
            let payload = try decodeManifest(envelope: envelope, key: key)
            guard payload.backupID == backupID,
                  payload.instanceID == envelope.instanceID,
                  payload.files.count == envelope.fileCount,
                  payload.files.reduce(0, { $0 + $1.size }) == envelope.totalBytes,
                  StorageSupport.sha256(try StorageSupport.jsonEncoder.encode(payload)) == envelope.manifestHash else {
                throw backupError("backup.manifest_mismatch", "The decrypted backup manifest failed validation.")
            }
            for entry in payload.files {
                guard entry.sensitive == false || (entry.mode & 0o077) == 0 else {
                    throw backupError("backup.insecure_permissions", "The backup contains unsafe sensitive-file permissions.")
                }
                let encryptedURL = try destinationURL(for: entry.encryptedPath, relativeTo: backupDirectory(backupID).url)
                let encrypted = try Data(contentsOf: encryptedURL)
                let plaintext = try BackupCrypto.decrypt(encrypted, key: key, backupID: backupID, context: entry.context)
                guard plaintext.count == entry.size, StorageSupport.sha256(plaintext) == entry.sha256 else {
                    throw backupError("backup.file_mismatch", "A backup file failed its SHA-256 verification.")
                }
            }
            return (envelope, payload, key)
        } catch let error as BackupError {
            throw error
        } catch {
            throw backupError("backup.corrupt", "The backup failed authentication or integrity verification.")
        }
    }

    private func decodeManifest(envelope: BackupEnvelope, key: Data) throws -> BackupManifestPayload {
        let url = backupDirectory(envelope.backupID).url.appendingPathComponent("encrypted/manifest.bin")
        let encrypted = try Data(contentsOf: url)
        let plaintext = try BackupCrypto.decrypt(encrypted, key: key, backupID: envelope.backupID, context: "manifest")
        do {
            return try StorageSupport.jsonDecoder.decode(BackupManifestPayload.self, from: plaintext)
        } catch {
            throw backupError("backup.manifest_mismatch", "The backup manifest could not be decoded.")
        }
    }

    func decryptFiles(envelope: BackupEnvelope,
                      payload: BackupManifestPayload,
                      key: Data,
                      to directory: AbsolutePath,
                      sourceDirectory: AbsolutePath? = nil,
                      sourceProfile: String? = nil, targetProfile: String? = nil) throws {
        let source = sourceDirectory ?? backupDirectory(envelope.backupID)
        if let targetProfile { try InstanceProfilePolicy.validate(targetProfile) }
        if let sourceProfile { try InstanceProfilePolicy.validate(sourceProfile) }
        func restoreURL(_ relative: String) throws -> URL {
            // Older archives may store the selected profile under the top-level "profile" key.
            if let targetProfile {
                let prefixes = ["profile"] + (sourceProfile.map { ["dsh-home/profiles/" + $0] } ?? [])
                for prefix in prefixes where relative == prefix || relative.hasPrefix(prefix + "/") {
                    let path = "dsh-home/profiles/" + targetProfile + relative.dropFirst(prefix.count)
                    return try destinationURL(for: path, relativeTo: directory.url)
                }
            }
            return try destinationURL(for: relative, relativeTo: directory.url)
        }
        var restoredFiles: [URL: BackupFileEntry] = [:]
        for entry in payload.directories.sorted(by: { $0.relativePath.count < $1.relativePath.count }) {
            let url = try restoreURL(entry.relativePath)
            let path = try StorageSupport.ensurePrivateDirectory(AbsolutePath(url.path)!)
            _ = chmod(path.path, entry.mode)
        }
        for entry in payload.files {
            let plaintext = try BackupCrypto.decrypt(
                Data(contentsOf: source.url.appendingPathComponent(entry.encryptedPath)),
                key: key,
                backupID: envelope.backupID,
                context: entry.context
            )
            guard plaintext.count == entry.size, StorageSupport.sha256(plaintext) == entry.sha256 else {
                throw backupError("backup.file_mismatch", "A backup file failed verification during restore.")
            }
            let url = try restoreURL(entry.relativePath)
            if let previous = restoredFiles[url] {
                guard previous.sha256 == entry.sha256, previous.mode == entry.mode else {
                    throw backupError("backup.profile_conflict", "Two archived profile entries disagree on the same destination.")
                }
                continue
            }
            restoredFiles[url] = entry
            let parent = try StorageSupport.ensurePrivateDirectory(AbsolutePath(url.deletingLastPathComponent().path)!)
            try writePrivateData(plaintext, to: parent.url.appendingPathComponent(url.lastPathComponent), mode: entry.mode)
        }
    }

    func writePrivateData(_ data: Data, to url: URL, mode: mode_t) throws {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw backupError("backup.write_failed", "An encrypted backup file could not be created.") }
        do {
            _ = fchmod(fd, mode)
            try StorageSupport.writeAll(data, to: fd)
            guard fsync(fd) == 0 else { throw backupError("backup.sync_failed", "An encrypted backup file could not be synchronized.") }
        } catch {
            close(fd)
            throw error
        }
        close(fd)
    }

    func destinationURL(for relativePath: String, relativeTo base: URL) throws -> URL {
        guard let relative = RelativePath(validating: relativePath) else {
            throw backupError("backup.invalid_relative_path", "A backup contains an invalid relative path.")
        }
        let url = base.appendingPathComponent(relative.rawValue).standardizedFileURL
        guard url.path.hasPrefix(base.standardizedFileURL.path + "/") else {
            throw backupError("backup.path_escape", "A backup entry escapes its destination directory.")
        }
        return url
    }

    private var archiveRoot: AbsolutePath { root.appending("backups")! }
    // Earlier composition roots passed the backups directory as the Manager root.
    var legacyBackupRoot: AbsolutePath { archiveRoot.appending("backups")! }

    func loadIndex(in directory: AbsolutePath? = nil) throws -> BackupIndex {
        let backupRoot = directory ?? archiveRoot
        let url = backupRoot.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return BackupIndex(entries: []) }
        do { return try StorageSupport.jsonDecoder.decode(BackupIndex.self, from: Data(contentsOf: url)) }
        catch { throw backupError("backup.index_corrupt", "The backup index is invalid.") }
    }

    func saveIndex(_ index: BackupIndex, in directory: AbsolutePath? = nil) async throws {
        let backupRoot = try StorageSupport.ensurePrivateDirectory(directory ?? archiveRoot)
        try await writer.writeAtomically(index, to: backupRoot.appendingPathComponent("index.json"), permissions: .privateFile)
    }

    func makeBackup(_ envelope: BackupEnvelope) -> Backup {
        Backup(id: envelope.backupID,
               instanceID: envelope.instanceID,
               kind: envelope.kind,
               sourceGenerationID: envelope.sourceGenerationID,
               scope: envelope.scope,
               manifestPath: backupDirectory(envelope.backupID).appending("manifest.json")!,
               manifestHash: envelope.manifestHash,
               totalBytes: envelope.totalBytes,
               credentialsEncrypted: envelope.credentialsEncrypted,
               state: envelope.state,
               createdAt: envelope.createdAt,
               expiresAt: envelope.expiresAt)
    }

    func backupDirectory(_ backupID: BackupID) -> AbsolutePath {
        let current = archiveRoot.appending(backupID.rawValue)!
        if FileManager.default.fileExists(atPath: current.path) { return current }
        let legacy = legacyBackupRoot.appending(backupID.rawValue)!
        return FileManager.default.fileExists(atPath: legacy.path) ? legacy : current
    }

    func acquireInstanceLease(_ instanceID: InstanceID) async throws -> FileLease {
        let directory = try StorageSupport.ensurePrivateDirectory((root.appending("instances") ?? root).appending(instanceID.rawValue)!)
        let locksDirectory = try StorageSupport.ensurePrivateDirectory(directory.appending("locks") ?? directory)
        return try await locks.acquire(LockDescriptor(path: locksDirectory.appending("instance.lock")!,
                                                      key: "instance:\(instanceID.rawValue)",
                                                      owner: "backup-manager"),
                                       mode: .exclusive)
    }

    func requireInstance(_ instanceID: InstanceID) async throws -> Instance {
        guard let instance = try await instanceStore.instance(id: instanceID) else {
            throw backupError("backup.instance_not_found", "The backup instance does not exist.")
        }
        return instance
    }

    func activeBackupReferences() throws -> Set<BackupID> {
        let instances = root.appending("instances") ?? root
        guard FileManager.default.fileExists(atPath: instances.url.path) else { return [] }
        var result: Set<BackupID> = []
        for id in try FileManager.default.contentsOfDirectory(atPath: instances.url.path) {
            let updates = instances.url.appendingPathComponent(id).appendingPathComponent("updates")
            guard FileManager.default.fileExists(atPath: updates.path) else { continue }
            for transaction in try FileManager.default.contentsOfDirectory(atPath: updates.path) {
                let url = updates.appendingPathComponent(transaction).appendingPathComponent("state.json")
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let state = try StorageSupport.jsonDecoder.decode(UpdateTransaction.self, from: Data(contentsOf: url))
                if state.phase.isActive || state.phase.serializedName == "RECOVERY_REQUIRED" {
                    result.formUnion([state.backupID, state.restoredBackupID].compactMap { $0 })
                }
            }
        }
        return result
    }

    func backupError(_ code: String, _ message: String) -> BackupError {
        BackupError(code: code,
                    message: message,
                    diagnosticContext: DiagnosticContext(operation: "backup.operation", errorCategory: "backup"),
                    isRetryable: false,
                    userImpact: "The backup operation was not completed.",
                    recoveryActions: [.retry, .freeSpace, .unlockKeychain, .exportDiagnostics])
    }

    nonisolated static func isValidComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\") &&
            !value.contains("\0") && !value.contains("\n") && !value.contains("\r")
    }
}
