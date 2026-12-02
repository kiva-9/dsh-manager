import DSHManagerCore
import XCTest
@testable import DSHManagerUI

final class ComponentBackupProtectionRecordTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testVerifiedProtectionRecordIsRecoverableAndFullyDescribed() {
        let backup = makeBackup()
        let manifest = makeManifest(for: backup)
        let presentation = BackupProtectionPresentation.make(backup: backup,
                                                             manifest: manifest,
                                                             exactVersion: "1.2.3-beta.4",
                                                             restoreEligible: true,
                                                             now: now)
        XCTAssertEqual(presentation.integrity, .verified)
        XCTAssertEqual(presentation.restoreEligible, true)
        XCTAssertEqual(presentation.restoreText, "可恢复")
        XCTAssertEqual(presentation.statusKind, .ready)
        XCTAssertTrue(presentation.scopeText.contains("DSH_HOME"))
        XCTAssertTrue(presentation.scopeText.contains("凭据"))
        XCTAssertTrue(presentation.credentialsText.contains("已加密"))
        XCTAssertTrue(presentation.accessibilityLabel.contains(backup.manifestHash))
        XCTAssertTrue(presentation.accessibilityLabel.contains("1.2.3-beta.4"))
        XCTAssertTrue(presentation.accessibilityLabel.contains("恢复资格"))
    }

    func testManifestMismatchBlocksRestore() {
        let backup = makeBackup()
        var manifest = makeManifest(for: backup)
        manifest = BackupManifest(backupID: manifest.backupID,
                                  manifestHash: "different-hash",
                                  fileCount: manifest.fileCount,
                                  totalBytes: manifest.totalBytes,
                                  credentialsEncrypted: manifest.credentialsEncrypted,
                                  permissionsValidated: manifest.permissionsValidated,
                                  verifiedAt: manifest.verifiedAt)
        let presentation = BackupProtectionPresentation.make(backup: backup,
                                                             manifest: manifest,
                                                             exactVersion: nil,
                                                             restoreEligible: true,
                                                             now: now)
        XCTAssertEqual(presentation.integrity, .mismatch)
        XCTAssertEqual(presentation.restoreEligible, false)
        XCTAssertEqual(presentation.statusKind, .failed)
        XCTAssertTrue(presentation.restoreText.contains("完整性未验证"))
    }

    func testIncompleteBackupNeverClaimsProtection() {
        let backup = makeBackup(state: .creating)
        let presentation = BackupProtectionPresentation.make(backup: backup,
                                                             manifest: nil,
                                                             exactVersion: nil,
                                                             restoreEligible: true,
                                                             now: now)
        XCTAssertEqual(presentation.integrity, .unverified)
        XCTAssertEqual(presentation.restoreEligible, false)
        XCTAssertEqual(presentation.statusKind, .busy)
        XCTAssertTrue(presentation.restoreText.contains("备份未完成"))
    }

    private func makeBackup(state: BackupState = .complete) -> Backup {
        Backup(id: BackupID("backup-7"),
               instanceID: InstanceID("instance-a"),
               kind: .manual,
               sourceGenerationID: RuntimeGenerationID("generation-3"),
               scope: [.dshHome, .sessions, .credentials],
               manifestPath: AbsolutePath("/tmp/backup-7/manifest.json")!,
               manifestHash: "sha256:0123456789abcdef0123456789abcdef",
               totalBytes: 4_096,
               credentialsEncrypted: true,
               state: state,
               createdAt: now.addingTimeInterval(-100),
               expiresAt: nil)
    }

    private func makeManifest(for backup: Backup) -> BackupManifest {
        BackupManifest(backupID: backup.id,
                       manifestHash: backup.manifestHash,
                       fileCount: 3,
                       totalBytes: backup.totalBytes,
                       credentialsEncrypted: backup.credentialsEncrypted,
                       permissionsValidated: true,
                       verifiedAt: now.addingTimeInterval(-50))
    }
}
