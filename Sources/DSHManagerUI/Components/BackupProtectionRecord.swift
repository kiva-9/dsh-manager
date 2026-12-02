import DSHManagerCore
import SwiftUI

public struct BackupProtectionPresentation: Sendable {
    public enum Integrity: Sendable, Equatable {
        case verified
        case mismatch
        case unverified
    }

    public let backupID: BackupID
    public let exactVersion: String?
    public let scope: [BackupScope]
    public let scopeText: String
    public let sizeText: String
    public let createdAt: Date
    public let expiresAt: Date?
    public let manifestHash: String
    public let shortHash: String
    public let integrity: Integrity
    public let integrityText: String
    public let credentialsText: String
    public let permissionsValidated: Bool?
    public let restoreText: String
    public let restoreEligible: Bool?
    public let statusKind: StatusBadgePresentation.Kind
    public let statusTitle: String
    public let statusSymbol: String
    public let accessibilityLabel: String

    public static func make(backup: Backup,
                            manifest: BackupManifest?,
                            exactVersion: String?,
                            restoreEligible: Bool?,
                            now: Date) -> BackupProtectionPresentation {
        let integrity: Integrity
        if backup.state == .complete {
            if let manifest, manifest.backupID == backup.id, manifest.manifestHash == backup.manifestHash {
                integrity = .verified
            } else if manifest != nil {
                integrity = .mismatch
            } else {
                integrity = .unverified
            }
        } else {
            integrity = .unverified
        }

        let permissions = manifest?.permissionsValidated
        let expired = backup.expiresAt.map { now >= $0 } ?? false
        let eligibility: Bool?
        let restoreText: String
        if backup.state != .complete {
            eligibility = false
            restoreText = "不可用（备份未完成）"
        } else if integrity != .verified {
            eligibility = false
            restoreText = "不可用（完整性未验证）"
        } else if permissions == false {
            eligibility = false
            restoreText = "不可用（权限验证失败）"
        } else if expired {
            eligibility = false
            restoreText = "不可用（备份已过期）"
        } else if permissions == nil {
            eligibility = nil
            restoreText = "未确认（权限未验证）"
        } else if let restoreEligible {
            eligibility = restoreEligible
            restoreText = restoreEligible ? "可恢复" : "不可恢复"
        } else {
            eligibility = nil
            restoreText = "未确认"
        }

        let statusKind: StatusBadgePresentation.Kind
        let statusTitle: String
        let statusSymbol: String
        switch backup.state {
        case .creating:
            statusKind = .busy; statusTitle = "正在创建"; statusSymbol = "clock.badge.plus"
        case .verifying:
            statusKind = .busy; statusTitle = "正在验证"; statusSymbol = "checkmark.circle.badge.clock"
        case .restoring:
            statusKind = .working; statusTitle = "正在恢复"; statusSymbol = "arrow.uturn.backward.circle.fill"
        case .failed:
            statusKind = .failed; statusTitle = "备份失败"; statusSymbol = "xmark.octagon.fill"
        case .complete:
            switch integrity {
            case .verified where !expired && permissions != false:
                statusKind = .ready; statusTitle = "保护有效"; statusSymbol = "checkmark.shield.fill"
            case .verified where permissions == false:
                statusKind = .degraded; statusTitle = "权限验证失败"; statusSymbol = "exclamationmark.triangle.fill"
            case .mismatch:
                statusKind = .failed; statusTitle = "完整性不匹配"; statusSymbol = "xmark.octagon.fill"
            default:
                statusKind = .degraded; statusTitle = expired ? "备份已过期" : "完整性未确认"
                statusSymbol = "exclamationmark.triangle.fill"
            }
        }

        let orderedScope = BackupScope.allCases.filter { backup.scope.contains($0) }
        let scopeText = orderedScope.map(AccessibilityLabels.backupScope).joined(separator: "、")
        let integrityText: String
        switch integrity {
        case .verified: integrityText = "已验证"
        case .mismatch: integrityText = "哈希不匹配"
        case .unverified: integrityText = "未验证"
        }
        let includesCredentials = backup.scope.contains(.credentials)
        let credentialsText = includesCredentials
            ? (backup.credentialsEncrypted ? "凭据已加密" : "凭据未加密")
            : "不包含凭据"
        let hash = backup.manifestHash
        let shortHash = hash.count <= 18 ? hash : "\(hash.prefix(8))…\(hash.suffix(8))"
        let accessibility = AccessibilityLabels.backupProtection(
            backupID: backup.id,
            exactVersion: exactVersion,
            scope: orderedScope,
            totalBytes: backup.totalBytes,
            integrity: integrityText,
            manifestHash: hash,
            credentialsEncrypted: backup.credentialsEncrypted,
            permissionsValidated: permissions,
            createdAt: backup.createdAt,
            restoreEligibility: restoreText
        )

        return BackupProtectionPresentation(
            backupID: backup.id,
            exactVersion: exactVersion,
            scope: orderedScope,
            scopeText: scopeText,
            sizeText: AccessibilityFormats.bytes(backup.totalBytes),
            createdAt: backup.createdAt,
            expiresAt: backup.expiresAt,
            manifestHash: hash,
            shortHash: shortHash,
            integrity: integrity,
            integrityText: integrityText,
            credentialsText: credentialsText,
            permissionsValidated: permissions,
            restoreText: restoreText,
            restoreEligible: eligibility,
            statusKind: statusKind,
            statusTitle: statusTitle,
            statusSymbol: statusSymbol,
            accessibilityLabel: accessibility
        )
    }
}

public struct BackupProtectionRecord: View {
    private let presentation: BackupProtectionPresentation
    private let compact: Bool

    public init(backup: Backup, manifest: BackupManifest? = nil, exactVersion: String? = nil,
                restoreEligible: Bool? = nil, compact: Bool = false, now: Date = Date()) {
        self.presentation = .make(backup: backup,
                                   manifest: manifest,
                                   exactVersion: exactVersion,
                                   restoreEligible: restoreEligible,
                                   now: now)
        self.compact = compact
    }

    public init(presentation: BackupProtectionPresentation, compact: Bool = false) {
        self.presentation = presentation
        self.compact = compact
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                StatusBadge(kind: presentation.statusKind,
                            title: presentation.statusTitle,
                            symbolName: presentation.statusSymbol,
                            compact: true)
                Text(presentation.backupID.rawValue)
                    .font(DesignTokens.Typography.technical)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(presentation.backupID.rawValue)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }

            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.sm) {
                Text(presentation.scopeText)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(presentation.sizeText)
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize()
            }

            if !compact {
                if let exactVersion = presentation.exactVersion, !exactVersion.isEmpty {
                    Text(exactVersion)
                        .font(DesignTokens.Typography.technical)
                        .foregroundStyle(DesignTokens.Text.primary)
                        .textSelection(.enabled)
                }

                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("完整性 \(presentation.integrityText)")
                    Text(presentation.credentialsText)
                    if let permissions = presentation.permissionsValidated {
                        Text(permissions ? "权限已验证" : "权限验证失败")
                    }
                }
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)

                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(presentation.shortHash)
                        .font(DesignTokens.Typography.technical)
                        .foregroundStyle(DesignTokens.Text.tertiary)
                        .textSelection(.enabled)
                    Text("· \(AccessibilityFormats.date(presentation.createdAt))")
                        .font(DesignTokens.Typography.metadata)
                        .foregroundStyle(DesignTokens.Text.tertiary)
                }
            }

            Text("恢复资格：\(presentation.restoreText)")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(presentation.restoreEligible == true
                                 ? DesignTokens.Status.ready
                                 : DesignTokens.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.panel)
                .strokeBorder(DesignTokens.Border.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
    }
}
