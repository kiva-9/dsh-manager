import Foundation
import DSHManagerCore
import DSHManagerStorage
import DSHManagerRuntime

enum HistoryTestError: Error {
    case unused
}

actor HistoryFakeInstanceStore: InstanceStoring {
    private var instances: [Instance]
    private var records: [InstanceID: [GenerationRecord]]

    init(instances: [Instance], records: [InstanceID: [GenerationRecord]] = [:]) {
        self.instances = instances
        self.records = records
    }

    func snapshot() async throws -> [Instance] { instances }
    func instance(id: InstanceID) async throws -> Instance? { instances.first { $0.id == id } }
    func generations(instanceID: InstanceID) async throws -> [GenerationRecord] { records[instanceID] ?? [] }

    func create(_ draft: InstanceDraft) async throws -> Instance { throw HistoryTestError.unused }
    func apply(_ patch: InstancePatch, to instanceID: InstanceID, expectedRevision: Int) async throws -> Instance {
        throw HistoryTestError.unused
    }
    func activate(_ activationID: ActivationID,
                  previousActivationID: ActivationID?,
                  instanceID: InstanceID,
                  expectedRevision: Int) async throws -> Instance { throw HistoryTestError.unused }
    func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws {}
    func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport {
        throw HistoryTestError.unused
    }
}

actor HistoryFakeBackupManager: BackupManaging {
    private var backups: [Backup]
    private var verificationErrors: [BackupID: String]

    init(backups: [Backup], verificationErrors: [BackupID: String] = [:]) {
        self.backups = backups
        self.verificationErrors = verificationErrors
    }

    func list(instanceID: InstanceID?) async throws -> [Backup] {
        guard let instanceID else { return backups }
        return backups.filter { $0.instanceID == instanceID }
    }

    func verify(_ backupID: BackupID) async throws -> BackupManifest {
        if let code = verificationErrors[backupID] {
            throw BackupError(code: code,
                              message: "Fixture verification failure.",
                              userImpact: "The fixture backup is unavailable.",
                              recoveryActions: [])
        }
        guard let backup = backups.first(where: { $0.id == backupID }) else { throw HistoryTestError.unused }
        return HistoryModelFixtures.backupManifest(for: backup)
    }

    func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup {
        throw HistoryTestError.unused
    }
    func restore(_ backupID: BackupID, options: RestoreOptions) async throws -> RestoreReport {
        throw HistoryTestError.unused
    }
    func delete(_ backupID: BackupID) async throws { throw HistoryTestError.unused }
    func prune(policy: BackupRetentionPolicy, protectedIDs: Set<BackupID>) async throws -> PruneReport {
        throw HistoryTestError.unused
    }
}

actor HistoryFakeUpdateCoordinator: UpdateCoordinating {
    private var transactions: [UpdateTransaction]

    init(transactions: [UpdateTransaction]) {
        self.transactions = transactions
    }

    func history(instanceID: InstanceID?) async throws -> [UpdateTransaction] {
        guard let instanceID else { return transactions }
        return transactions.filter { $0.instanceID == instanceID }
    }

    func check(instanceID: InstanceID, channel: SourceChannel, forceRefresh: Bool) async throws -> UpdateAvailability {
        throw HistoryTestError.unused
    }
    func prepare(instanceID: InstanceID, target: RegistryCandidate) async throws -> UpdateTransaction {
        throw HistoryTestError.unused
    }
    func install(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        throw HistoryTestError.unused
    }
    func cancel(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction {
        throw HistoryTestError.unused
    }
    func rollback(_ transactionID: UpdateTransactionID, mode: RollbackMode) async throws -> UpdateTransaction {
        throw HistoryTestError.unused
    }
    func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async throws -> UpdateTransaction {
        throw HistoryTestError.unused
    }
    func recoverInterruptedTransactions() async throws -> [RecoveryReport] { [] }
}

actor HistoryContextBox {
    private var context: RetentionContext

    init(_ context: RetentionContext) {
        self.context = context
    }

    func set(_ context: RetentionContext) {
        self.context = context
    }

    func value() -> RetentionContext { context }
}

@discardableResult
func writeHistoryRuntimeManifest(_ generation: RuntimeGeneration,
                                 at url: URL,
                                 processReferences: [ProcessReference] = [],
                                 backupIDs: [BackupID] = [],
                                 isProtected: Bool = false) throws -> GenerationRecord {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let manifest = RuntimeGenerationManifest(generation: generation, files: [])
    try JSONEncoder().encode(manifest).write(to: url)
    return GenerationRecord(id: generation.id.rawValue,
                            kind: .runtime,
                            instanceID: generation.instanceID,
                            manifestPath: AbsolutePath(url.path)!,
                            createdAt: generation.createdAt,
                            activatedAt: nil,
                            isProtected: isProtected,
                            processReferences: processReferences,
                            backupIDs: backupIDs)
}

@discardableResult
func writeHistoryDataManifest(_ generation: DataGeneration,
                              at url: URL,
                              processReferences: [ProcessReference] = [],
                              backupIDs: [BackupID] = [],
                              isProtected: Bool = false) throws -> GenerationRecord {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let manifest = DataGenerationManifest(generation: generation, files: [])
    try JSONEncoder().encode(manifest).write(to: url)
    return GenerationRecord(id: generation.id.rawValue,
                            kind: .data,
                            instanceID: generation.instanceID,
                            manifestPath: AbsolutePath(url.path)!,
                            createdAt: generation.createdAt,
                            activatedAt: nil,
                            isProtected: isProtected,
                            processReferences: processReferences,
                            backupIDs: backupIDs)
}

@discardableResult
func writeHistoryActivationManifest(_ activation: ActivationRecord,
                                    at url: URL,
                                    processReferences: [ProcessReference] = [],
                                    backupIDs: [BackupID] = [],
                                    isProtected: Bool = false) throws -> GenerationRecord {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let manifest = ActivationManifest(activation: activation)
    try JSONEncoder().encode(manifest).write(to: url)
    return GenerationRecord(id: activation.id.rawValue,
                            kind: .activation,
                            instanceID: activation.instanceID,
                            manifestPath: AbsolutePath(url.path)!,
                            createdAt: activation.createdAt,
                            activatedAt: activation.activatedAt,
                            isProtected: isProtected,
                            processReferences: processReferences,
                            backupIDs: backupIDs)
}
