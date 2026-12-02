import Foundation
import DSHManagerCore

public enum BackupIntegrityStatus: String, Codable, Sendable, Hashable {
    case notRequired
    case verified
    case failed
}

public struct BackupHistoryEntry: Sendable, Codable, Hashable, Identifiable {
    public let backup: Backup
    public let manifest: BackupManifest?
    public let integrity: BackupIntegrityStatus
    public let failureCode: String?
    public let protectionReasons: [String]
    public let ineligibilityReasons: [String]
    public let verifiedAt: Date?

    public var id: BackupID { backup.id }
    public var isRestoreEligible: Bool { ineligibilityReasons.isEmpty }
    public var isProtected: Bool { !protectionReasons.isEmpty }

    public init(backup: Backup,
                manifest: BackupManifest?,
                integrity: BackupIntegrityStatus,
                failureCode: String?,
                protectionReasons: [String],
                ineligibilityReasons: [String],
                verifiedAt: Date?) {
        self.backup = backup
        self.manifest = manifest
        self.integrity = integrity
        self.failureCode = failureCode
        self.protectionReasons = protectionReasons
        self.ineligibilityReasons = ineligibilityReasons
        self.verifiedAt = verifiedAt
    }
}

public struct BackupHistoryQuery: Sendable {
    private let backupManager: BackupManaging
    private let contextProvider: @Sendable (InstanceID) async -> RetentionContext
    private let now: @Sendable () -> Date

    public init(backupManager: BackupManaging,
                contextProvider: @escaping @Sendable (InstanceID) async -> RetentionContext = { _ in
                    RetentionContext(minimumRollbackPoints: 0)
                },
                now: @escaping @Sendable () -> Date = Date.init) {
        self.backupManager = backupManager
        self.contextProvider = contextProvider
        self.now = now
    }

    public func history(instanceID: InstanceID?) async throws -> [BackupHistoryEntry] {
        let backups = try await backupManager.list(instanceID: instanceID)
        let sorted = backups.sorted { lhs, rhs in
            if lhs.createdAt == rhs.createdAt { return lhs.id.rawValue < rhs.id.rawValue }
            return lhs.createdAt > rhs.createdAt
        }
        var entries: [BackupHistoryEntry] = []
        for backup in sorted {
            entries.append(await entry(for: backup))
        }
        return entries
    }

    private func entry(for backup: Backup) async -> BackupHistoryEntry {
        let context = await contextProvider(backup.instanceID)
        var protections: [String] = []
        if context.protectedBackupIDs.contains(backup.id) { protections.append("explicit_protection") }

        var manifest: BackupManifest?
        var integrity: BackupIntegrityStatus = .notRequired
        var failureCode: String?
        var reasons: [String] = []
        guard backup.state == .complete else {
            reasons.append("backup_not_complete")
            if backup.state == .restoring { reasons.append("backup_restoring") }
            return BackupHistoryEntry(backup: backup,
                                      manifest: nil,
                                      integrity: integrity,
                                      failureCode: nil,
                                      protectionReasons: protections,
                                      ineligibilityReasons: reasons,
                                      verifiedAt: nil)
        }

        do {
            let verified = try await backupManager.verify(backup.id)
            manifest = verified
            guard verified.backupID == backup.id,
                  verified.manifestHash == backup.manifestHash,
                  verified.totalBytes == backup.totalBytes,
                  verified.permissionsValidated,
                  verified.credentialsEncrypted == backup.credentialsEncrypted else {
                integrity = .failed
                failureCode = "backup.verification_mismatch"
                reasons.append(failureCode!)
                return BackupHistoryEntry(backup: backup,
                                          manifest: verified,
                                          integrity: integrity,
                                          failureCode: failureCode,
                                          protectionReasons: protections,
                                          ineligibilityReasons: reasons,
                                          verifiedAt: verified.verifiedAt)
            }
            integrity = .verified
        } catch {
            integrity = .failed
            failureCode = (error as? any DomainError)?.code ?? "backup.verification_failed"
            reasons.append(failureCode!)
        }

        if backup.scope.contains(.credentials), !backup.credentialsEncrypted {
            reasons.append("credentials_not_encrypted")
        }
        if let expiresAt = backup.expiresAt, now() >= expiresAt {
            reasons.append("backup_expired")
        }
        return BackupHistoryEntry(backup: backup,
                                  manifest: manifest,
                                  integrity: integrity,
                                  failureCode: failureCode,
                                  protectionReasons: protections,
                                  ineligibilityReasons: reasons,
                                  verifiedAt: manifest?.verifiedAt)
    }
}
