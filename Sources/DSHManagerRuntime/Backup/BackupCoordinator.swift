import Foundation
import DSHManagerCore

public struct BackupCoordinator: Sendable {
    private let backups: any BackupManaging
    private let instances: any InstanceStoring
    private let supervisor: any ProcessSupervising
    private let diskSpace: any DiskSpaceProviding
    private let sizing: any BackupSizing
    private let archive: any UpdateTransactionArchiving

    public init(backups: any BackupManaging,
                instances: any InstanceStoring,
                supervisor: any ProcessSupervising,
                diskSpace: any DiskSpaceProviding,
                sizing: any BackupSizing,
                archive: any UpdateTransactionArchiving) {
        self.backups = backups
        self.instances = instances
        self.supervisor = supervisor
        self.diskSpace = diskSpace
        self.sizing = sizing
        self.archive = archive
    }

    public func createManual(instanceID: InstanceID, scope: [BackupScope]) async throws -> Backup {
        try await create(instanceID: instanceID, kind: .manual, scope: scope)
    }

    public func createPreUpdate(transactionID: UpdateTransactionID, instanceID: InstanceID? = nil) async throws -> Backup {
        let resolvedInstanceID: InstanceID
        if let instanceID {
            resolvedInstanceID = instanceID
        } else {
            guard let transaction = try await transactionForPreUpdate(transactionID) else {
                throw backupError("backup.transaction_not_found", "The pre-update transaction does not exist.")
            }
            resolvedInstanceID = transaction.instanceID
        }
        return try await create(instanceID: resolvedInstanceID,
                                kind: .preUpdate(transactionID),
                                scope: Self.updateScope)
    }

    public func createPreRestore(instanceID: InstanceID) async throws -> Backup {
        try await create(instanceID: instanceID, kind: .preRestore, scope: Self.updateScope)
    }

    public func verify(_ backupID: BackupID) async throws -> BackupManifest {
        let manifest = try await backups.verify(backupID)
        guard let backup = try await backups.list(instanceID: nil).first(where: { $0.id == backupID }),
              backup.state == .complete,
              backup.credentialsEncrypted,
              manifest.permissionsValidated,
              manifest.manifestHash == backup.manifestHash else {
            throw backupError("backup.invalid", "The backup is incomplete, unencrypted, or failed verification.")
        }
        return manifest
    }

    func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup {
        guard !scope.isEmpty else {
            throw backupError("backup.empty_scope", "At least one backup scope is required.")
        }
        guard let instance = try await instances.instance(id: instanceID) else {
            throw backupError("backup.instance_not_found", "The backup instance does not exist.")
        }
        var handle = await supervisor.handle(for: instanceID)
        if handle == nil { handle = try await supervisor.adopt(instanceID: instanceID) }
        guard handle == nil else {
            throw backupError("backup.instance_running", "The instance must be stopped before a consistent backup can be created.")
        }
        let available = try await diskSpace.availableBytes(at: instance.dshHome)
        let estimate = try await sizing.estimatedBytes(instanceID: instanceID, scope: scope)
        let reserve = max(64 * 1024 * 1024, available / 10)
        let required = saturatingAdd(estimate, reserve)
        guard available >= required else {
            throw backupError("backup.insufficient_space", "There is not enough important-usage free space for the backup and safety reserve.")
        }
        let backup = try await backups.create(instanceID: instanceID, kind: kind, scope: scope)
        _ = try await verify(backup.id)
        return backup
    }

    private func transactionForPreUpdate(_ transactionID: UpdateTransactionID) async throws -> UpdateTransaction? {
        let active = try await archive.activeTransactions()
        return active.first { $0.id == transactionID }
    }

    private func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        lhs > Int64.max - rhs ? Int64.max : lhs + rhs
    }

    private func backupError(_ code: String, _ message: String) -> BackupError {
        BackupError(code: code,
                    message: message,
                    diagnosticContext: DiagnosticContext(operation: "backup.coordinate", errorCategory: "backup"),
                    isRetryable: code == "backup.insufficient_space",
                    userImpact: "No activation switch was performed.",
                    recoveryActions: code == "backup.insufficient_space" ? [.freeSpace, .reduceBackupScope, .retry] : [.retry, .exportDiagnostics])
    }

    public static let updateScope: [BackupScope] = [
        .dshHome, .agentsHome, .credentials, .environment, .sessions, .storages, .attachments,
        .profile, .managerMetadata
    ]
}
