import Foundation

public protocol BackupManaging: Sendable {
    func create(instanceID: InstanceID, kind: BackupKind, scope: [BackupScope]) async throws -> Backup
    func list(instanceID: InstanceID?) async throws -> [Backup]
    func verify(_ backupID: BackupID) async throws -> BackupManifest
    func restore(_ backupID: BackupID, options: RestoreOptions) async throws -> RestoreReport
    func delete(_ backupID: BackupID) async throws
    func prune(policy: BackupRetentionPolicy, protectedIDs: Set<BackupID>) async throws -> PruneReport
}
