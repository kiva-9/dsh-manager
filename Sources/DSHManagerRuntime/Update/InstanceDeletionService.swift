import Foundation
import DSHManagerCore

public struct InstanceDeletionService: Sendable {
    private let instances: any InstanceStoring
    private let supervisor: any ProcessSupervising
    private let backups: any BackupManaging
    private let archive: any UpdateTransactionArchiving

    public init(instances: any InstanceStoring,
                supervisor: any ProcessSupervising,
                backups: any BackupManaging,
                archive: any UpdateTransactionArchiving) {
        self.instances = instances
        self.supervisor = supervisor
        self.backups = backups
        self.archive = archive
    }

    public func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport {
        guard try await instances.instance(id: instanceID) != nil else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The instance does not exist.")
        }
        let active = try await archive.activeTransactions().filter { $0.instanceID == instanceID }
        guard active.isEmpty else {
            throw UpdateOperationError(code: UpdateCode.transactionActive,
                                       message: "The instance has an active update or recovery transaction.")
        }
        let handle = await supervisor.handle(for: instanceID)
        let adopted = handle == nil ? try await supervisor.adopt(instanceID: instanceID) : nil
        guard handle == nil, adopted == nil else {
            throw UpdateOperationError(code: UpdateCode.instanceRunning,
                                       message: "The instance must be stopped before it can be deleted.")
        }
        let records = try await instances.generations(instanceID: instanceID)
        guard records.allSatisfy({ $0.processReferences.isEmpty }) else {
            throw UpdateOperationError(code: UpdateCode.instanceRunning,
                                       message: "The instance still has process references.")
        }

        var backupID: BackupID?
        if policy == .exportBackupThenTombstone {
            let backup = try await backups.create(instanceID: instanceID,
                                                  kind: .preRestore,
                                                  scope: BackupCoordinator.updateScope)
            let manifest = try await backups.verify(backup.id)
            guard backup.state == .complete,
                  backup.credentialsEncrypted,
                  manifest.permissionsValidated,
                  manifest.backupID == backup.id,
                  manifest.manifestHash == backup.manifestHash else {
                throw UpdateOperationError(code: UpdateCode.backupInvalid,
                                           message: "The deletion backup did not pass verification.")
            }
            backupID = backup.id
        }
        let report = try await instances.delete(instanceID, policy: .tombstoneRetainData)
        return DeletionReport(instanceID: report.instanceID,
                              policy: policy,
                              dataRetained: report.dataRetained,
                              backupID: backupID ?? report.backupID,
                              tombstonePath: report.tombstonePath,
                              deletedAt: report.deletedAt)
    }

}
