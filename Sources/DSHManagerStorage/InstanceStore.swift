import Foundation
import DSHManagerCore

public actor InstanceStore: InstanceStoring {
    private let root: AbsolutePath
    private let writer: AtomicFileWriter
    private let locks: FileLockRegistry
    private let backupManager: (any BackupManaging)?
    private let processReferenceProvider: (@Sendable (InstanceID) async -> [ProcessReference])?
    private let activeTransactionProvider: (@Sendable (InstanceID) async -> Bool)?

    public init(root: AbsolutePath,
                writer: AtomicFileWriter = AtomicFileWriter(),
                locks: FileLockRegistry = FileLockRegistry(),
                backupManager: (any BackupManaging)? = nil,
                processReferenceProvider: (@Sendable (InstanceID) async -> [ProcessReference])? = nil,
                activeTransactionProvider: (@Sendable (InstanceID) async -> Bool)? = nil) {
        self.root = root
        self.writer = writer
        self.locks = locks
        self.backupManager = backupManager
        self.processReferenceProvider = processReferenceProvider
        self.activeTransactionProvider = activeTransactionProvider
    }

    public var instancesDirectory: AbsolutePath { root.appending("instances") ?? root }

    public func snapshot() async throws -> [Instance] {
        let directory = instancesDirectory.url
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let ids = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        var result: [Instance] = []
        for id in ids {
            let instanceURL = directory.appendingPathComponent(id).appendingPathComponent("instance.json")
            guard FileManager.default.fileExists(atPath: instanceURL.path) else { continue }
            result.append(try read(instanceURL))
        }
        return result.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    public func instance(id: InstanceID) async throws -> Instance? {
        try validateInstanceID(id)
        let url = instanceDirectory(id).appendingPathComponent("instance.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try read(url)
    }

    public func create(_ draft: InstanceDraft) async throws -> Instance {
        try validate(draft)
        let globals = try await globalLock()
        do {
            let id = InstanceID(UUID().uuidString)
            let now = Date()
            let instance = Instance(id: id,
                                    displayName: draft.displayName,
                                    profileName: draft.profileName,
                                    dshHome: draft.dshHome,
                                    agentsHome: draft.agentsHome,
                                    portPolicy: draft.portPolicy,
                                    launchArguments: draft.launchArguments,
                                    autoStart: draft.autoStart,
                                    desiredChannel: draft.desiredChannel,
                                    currentActivationID: nil,
                                    previousActivationID: nil,
                                    sharedRoots: draft.sharedRoots,
                                    revision: 1,
                                    createdAt: now,
                                    updatedAt: now)
            let directory = try StorageSupport.ensurePrivateDirectory(instanceDirectory(id))
            try await writer.writeAtomically(instance,
                                             to: directory.url.appendingPathComponent("instance.json"),
                                             permissions: .privateFile)
            await locks.release(globals)
            return instance
        } catch {
            await locks.release(globals)
            throw error
        }
    }

    public func apply(_ patch: InstancePatch,
                      to instanceID: InstanceID,
                      expectedRevision: Int) async throws -> Instance {
        try validateInstanceID(instanceID)
        let lease = try await instanceLease(for: instanceID)
        do {
            let current = try requireInstance(instanceID)
            guard current.revision == expectedRevision else { throw revisionConflict(current) }
            let updated = Instance(id: current.id,
                                   displayName: patch.displayName ?? current.displayName,
                                   profileName: patch.profileName ?? current.profileName,
                                   dshHome: current.dshHome,
                                   agentsHome: current.agentsHome,
                                   portPolicy: patch.portPolicy ?? current.portPolicy,
                                   launchArguments: patch.launchArguments ?? current.launchArguments,
                                   autoStart: patch.autoStart ?? current.autoStart,
                                   desiredChannel: patch.desiredChannel ?? current.desiredChannel,
                                   currentActivationID: current.currentActivationID,
                                   previousActivationID: current.previousActivationID,
                                   sharedRoots: patch.sharedRoots ?? current.sharedRoots,
                                   revision: current.revision + 1,
                                   createdAt: current.createdAt,
                                   updatedAt: Date())
            try validate(displayName: updated.displayName,
                         profileName: updated.profileName,
                         portPolicy: updated.portPolicy,
                         launchArguments: updated.launchArguments)
            try await persist(updated)
            await locks.release(lease)
            return updated
        } catch {
            await locks.release(lease)
            throw error
        }
    }

    public func activate(_ activationID: ActivationID,
                         previousActivationID: ActivationID?,
                         instanceID: InstanceID,
                         expectedRevision: Int) async throws -> Instance {
        try await activate(activationID,
                           previousActivationID: previousActivationID,
                           instanceID: instanceID,
                           expectedRevision: expectedRevision,
                           beforePersist: nil)
    }

    public func activate(_ activationID: ActivationID,
                         previousActivationID: ActivationID?,
                         instanceID: InstanceID,
                         expectedRevision: Int,
                         beforePersist: (@Sendable () async throws -> Void)?) async throws -> Instance {
        try validateInstanceID(instanceID)
        let lease = try await instanceLease(for: instanceID)
        do {
            let current = try requireInstance(instanceID)
            guard current.revision == expectedRevision else { throw revisionConflict(current) }
            let updated = Instance(id: current.id,
                                   displayName: current.displayName,
                                   profileName: current.profileName,
                                   dshHome: current.dshHome,
                                   agentsHome: current.agentsHome,
                                   portPolicy: current.portPolicy,
                                   launchArguments: current.launchArguments,
                                   autoStart: current.autoStart,
                                   desiredChannel: current.desiredChannel,
                                   currentActivationID: activationID,
                                   previousActivationID: previousActivationID,
                                   sharedRoots: current.sharedRoots,
                                   revision: current.revision + 1,
                                   createdAt: current.createdAt,
                                   updatedAt: Date())
            try await beforePersist?()
            try await persist(updated)
            await locks.release(lease)
            return updated
        } catch {
            await locks.release(lease)
            throw error
        }
    }

    public func generations(instanceID: InstanceID) async throws -> [GenerationRecord] {
        try validateInstanceID(instanceID)
        return try GenerationStore.scanGenerationRecords(root: root, instanceID: instanceID)
    }

    public func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws {
        try validateComponent(generationID.rawValue)
        let generationURL = root.appending("generations")!.appending(generationID.rawValue)!
        let manifest = generationURL.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            throw StorageSupport.storageError("generation.not_found", "The runtime generation does not exist.",
                                               operation: "generation.protect")
        }
        struct Protection: Codable, Sendable { let protected: Bool; let updatedAt: Date }
        try await writer.writeAtomically(Protection(protected: protected, updatedAt: Date()),
                                         to: generationURL.appendingPathComponent("protection.json"),
                                         permissions: .privateFile)
    }

    public func discardUnactivatedDraft(_ draft: Instance) async throws -> DeletionReport {
        try await delete(draft.id, policy: .tombstoneRetainData, unactivatedRevision: draft.revision)
    }

    public func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport {
        try await delete(instanceID, policy: policy, unactivatedRevision: nil)
    }

    private func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy, unactivatedRevision: Int?) async throws -> DeletionReport {
        try validateInstanceID(instanceID)
        _ = try requireInstance(instanceID)
        var backupID: BackupID?
        if policy == .exportBackupThenTombstone {
            guard let backupManager else {
                throw DSHManagerError.backup(BackupError(
                    code: "backup.unavailable", message: "A backup manager is required for this deletion policy.",
                    diagnosticContext: .empty, isRetryable: false,
                    userImpact: "The instance was not deleted.", recoveryActions: [.retry]))
            }
            let backup = try await backupManager.create(instanceID: instanceID, kind: .preRestore,
                                                        scope: [.dshHome, .agentsHome, .credentials, .environment,
                                                                .sessions, .storages, .attachments,
                                                                .profile, .managerMetadata])
            backupID = backup.id
        }
        let lease = try await instanceLease(for: instanceID)
        do {
            let instance = try requireInstance(instanceID)
            if let unactivatedRevision {
                var info = stat()
                let pointer = instanceDirectory(instanceID).appendingPathComponent("current")
                guard instance.revision == unactivatedRevision, instance.currentActivationID == nil,
                      lstat(pointer.path, &info) != 0, errno == ENOENT else { throw revisionConflict(instance) }
            }
            let references = try await processReferences(instanceID)
            guard references.isEmpty else {
                throw StorageSupport.storageError("instance.process_referenced", "The instance still has process references.",
                                                   operation: "instance.delete")
            }
            let active = try await hasActiveTransaction(instanceID)
            guard !active else {
                throw StorageSupport.storageError("instance.transaction_active", "The instance has an active update transaction.",
                                                   operation: "instance.delete")
            }
            let roots = SharedRootLockRegistry(managerRoot: root)
            let rootLease = try await roots.acquire(roots: [instance.dshHome, instance.agentsHome],
                                                    profileName: instance.profileName)
            do {
                let directory = instanceDirectory(instanceID)
                let tombstones = try StorageSupport.ensurePrivateDirectory(
                    directory.appending("tombstones") ?? directory
                )
                let tombstone = tombstones.appendingPathComponent("\(UUID().uuidString).json")
                let source = directory.appendingPathComponent("instance.json")
                guard rename(source.path, tombstone.path) == 0 else {
                    throw StorageSupport.storageError("instance.tombstone_failed", "The instance tombstone could not be published.",
                                                       operation: "instance.delete", cause: String(cString: strerror(errno)))
                }
                try StorageSupport.fsyncDirectory(directory.url)
                try StorageSupport.fsyncDirectory(tombstones.url)
                let report = DeletionReport(instanceID: instanceID,
                                            policy: policy,
                                            dataRetained: true,
                                            backupID: backupID,
                                            tombstonePath: AbsolutePath(tombstone.path)!,
                                            deletedAt: Date())
                await rootLease.release()
                await locks.release(lease)
                return report
            } catch {
                await rootLease.release()
                throw error
            }
        } catch {
            await locks.release(lease)
            throw error
        }
    }

    private func instanceDirectory(_ id: InstanceID) -> AbsolutePath {
        instancesDirectory.appending(id.rawValue) ?? instancesDirectory
    }

    private func read(_ url: URL) throws -> Instance {
        do {
            let data = try Data(contentsOf: url)
            return try StorageSupport.jsonDecoder.decode(Instance.self, from: data)
        } catch {
            throw StorageSupport.storageError("instance.corrupt_state", "The instance metadata is invalid or unreadable.",
                                               operation: "instance.read", cause: error.localizedDescription)
        }
    }

    private func requireInstance(_ id: InstanceID) throws -> Instance {
        try validateInstanceID(id)
        guard let instance = try instanceSync(id) else {
            throw StorageSupport.storageError("instance.not_found", "The instance does not exist.",
                                               operation: "instance.read")
        }
        return instance
    }

    private func instanceSync(_ id: InstanceID) throws -> Instance? {
        let url = instanceDirectory(id).appendingPathComponent("instance.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try read(url)
    }

    private func persist(_ instance: Instance) async throws {
        try await writer.writeAtomically(instance,
                                         to: instanceDirectory(instance.id).appendingPathComponent("instance.json"),
                                         permissions: .privateFile)
    }

    private func instanceLease(for id: InstanceID) async throws -> FileLease {
        try validateInstanceID(id)
        let directory = try StorageSupport.ensurePrivateDirectory(instanceDirectory(id))
        let lockDirectory = try StorageSupport.ensurePrivateDirectory(directory.appending("locks") ?? directory)
        return try await locks.acquire(LockDescriptor(path: lockDirectory.appending("instance.lock") ?? lockDirectory,
                                                      key: "instance:\(id.rawValue)",
                                                      owner: "instance-store"),
                                       mode: .exclusive)
    }

    private func globalLock() async throws -> FileLease {
        let locksDirectory = try StorageSupport.ensurePrivateDirectory(root.appending("locks") ?? root)
        return try await locks.acquire(LockDescriptor(path: locksDirectory.appending("globals.lock") ?? locksDirectory,
                                                      key: "manager-global-metadata",
                                                      owner: "instance-store"),
                                       mode: .exclusive)
    }

    private func revisionConflict(_ instance: Instance) -> StorageError {
        StorageSupport.storageError("instance.revision_conflict",
                                    "The instance revision does not match the expected revision.",
                                    operation: "instance.compareAndSwap",
                                    cause: "expected=\(instance.revision)")
    }

    private func validateInstanceID(_ id: InstanceID) throws {
        try validateComponent(id.rawValue)
    }

    private func validateComponent(_ value: String) throws {
        guard !value.isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\"), !value.contains("\0"),
              !value.contains("\n"), !value.contains("\r") else {
            throw StorageSupport.storageError("storage.invalid_identity", "An instance or generation ID contains invalid path characters.",
                                               operation: "storage.validateIdentity")
        }
    }

    private func validate(_ draft: InstanceDraft) throws {
        try validate(displayName: draft.displayName,
                     profileName: draft.profileName,
                     portPolicy: draft.portPolicy,
                     launchArguments: draft.launchArguments)
    }

    private func validate(displayName: String,
                          profileName: String,
                          portPolicy: PortPolicy,
                          launchArguments: [AllowedLaunchArgument]) throws {
        guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StorageSupport.storageError("instance.invalid_name", "The instance display name is empty.",
                                               operation: "instance.validate")
        }
        try InstanceProfilePolicy.validate(profileName)
        guard portPolicy.isValid else {
            throw StorageSupport.storageError("instance.invalid_port", "The fixed port must be nonzero.",
                                               operation: "instance.validate")
        }
        _ = try LaunchArgumentPolicy.validate(launchArguments)
    }

    private func processReferences(_ id: InstanceID) async throws -> [ProcessReference] {
        if let processReferenceProvider { return await processReferenceProvider(id) }
        let directory = instanceDirectory(id).appending("process") ?? instanceDirectory(id)
        guard FileManager.default.fileExists(atPath: directory.url.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.url.path)
        var references: [ProcessReference] = []
        for file in files {
            let url = directory.url.appendingPathComponent(file)
            if let data = try? Data(contentsOf: url),
               let reference = try? StorageSupport.jsonDecoder.decode(ProcessReference.self, from: data) {
                references.append(reference)
            } else {
                references.append(ProcessReference(instanceID: id,
                                                   launchID: "unreadable-process-record",
                                                   pid: 0,
                                                   observedAt: Date()))
            }
        }
        return references
    }

    private func hasActiveTransaction(_ id: InstanceID) async throws -> Bool {
        if let activeTransactionProvider { return await activeTransactionProvider(id) }
        let updates = instanceDirectory(id).appending("updates") ?? instanceDirectory(id)
        guard FileManager.default.fileExists(atPath: updates.url.path) else { return false }
        for transaction in try FileManager.default.contentsOfDirectory(atPath: updates.url.path) {
            let stateURL = updates.url.appendingPathComponent(transaction).appendingPathComponent("state.json")
            guard FileManager.default.fileExists(atPath: stateURL.path) else { continue }
            let state = try StorageSupport.jsonDecoder.decode(UpdateTransaction.self, from: Data(contentsOf: stateURL))
            if state.phase.isActive || state.phase.serializedName == "RECOVERY_REQUIRED" { return true }
        }
        return false
    }
}
