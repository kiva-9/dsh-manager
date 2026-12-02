import DSHManagerCore
import SwiftUI

struct ErrorBanner: View {
    let error: UIError
    var retry: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DesignTokens.Status.degraded)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(error.problem)
                    .font(DesignTokens.Typography.control)
                    .foregroundStyle(DesignTokens.Text.primary)
                Text("影响：\(error.impact)")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
                Text("下一步：\(error.nextStep)")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
                if let technicalDetails = error.technicalDetails, !technicalDetails.isEmpty {
                    DisclosureGroup("技术详情") {
                        Text(technicalDetails)
                            .font(DesignTokens.Typography.technical)
                            .textSelection(.enabled)
                            .foregroundStyle(DesignTokens.Text.secondary)
                    }
                    .font(DesignTokens.Typography.caption)
                }
            }
            Spacer(minLength: 0)
            if let retry, error.isRetryable {
                Button("重试", action: retry)
                    .keyboardShortcut("r", modifiers: [.command])
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Status.degradedBackground, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.panel)
                .strokeBorder(DesignTokens.Status.degraded.opacity(0.35), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(error.problem) 影响：\(error.impact) 下一步：\(error.nextStep)")
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(DesignTokens.Text.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(DesignTokens.Text.primary)
            Text(message)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(DesignTokens.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, DesignTokens.Spacing.xxs)
            }
        }
        .frame(maxWidth: 460, maxHeight: .infinity)
        .padding(DesignTokens.Spacing.xl)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title)。\(message)")
    }
}

struct LoadingStateView: View {
    var title = "正在读取真实状态"
    var rows = 4

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(DesignTokens.Text.secondary)
            ForEach(0..<rows, id: \.self) { _ in
                RoundedRectangle(cornerRadius: DesignTokens.Radius.control)
                    .fill(DesignTokens.Surface.hover)
                    .frame(height: 28)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Spacing.xl)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String?
    var trailing: AnyView?

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> some View = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = AnyView(trailing())
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(DesignTokens.Text.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }
            Spacer()
            trailing
        }
    }
}

struct KeyValueRow: View {
    let label: String
    let value: String
    var monospaced = false
    var accessibilityValue: String?

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.md) {
            Text(label)
                .foregroundStyle(DesignTokens.Text.secondary)
                .frame(width: 132, alignment: .leading)
            Text(value)
                .foregroundStyle(DesignTokens.Text.primary)
                .font(monospaced ? DesignTokens.Typography.technical : DesignTokens.Typography.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue ?? value)
    }
}

struct TaskEvidenceView: View {
    let evidence: TaskEvidence

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Label("任务状态未确认", systemImage: "questionmark.circle.fill")
                .font(DesignTokens.Typography.secondary.weight(.medium))
                .foregroundStyle(DesignTokens.Status.stopped)
            Text("官方无第三方任务查询 API；不显示 0 或忙碌计数。")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
            Text("来源 \(evidence.source.rawValue) · \(AccessibilityFormats.date(evidence.observedAt))")
                .font(DesignTokens.Typography.metadata)
                .foregroundStyle(DesignTokens.Text.tertiary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(AccessibilityLabels.task(evidence))
    }
}

struct BackupProtectionRecordView: View {
    let backup: Backup
    var verifiedManifest: BackupManifest?
    var restoreEligibility: String = "未验证"

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack {
                Label(backup.id.rawValue, systemImage: "shield.checkerboard")
                    .font(DesignTokens.Typography.technical)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(backup.state.rawValue)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
            Text("范围：\(backup.scope.map(AccessibilityLabels.backupScope).joined(separator: "、"))")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text(AccessibilityFormats.bytes(backup.totalBytes))
                Text(backup.credentialsEncrypted ? "凭据已加密" : "凭据未加密")
                Text(verifiedManifest.map { $0.permissionsValidated ? "权限已验证" : "权限验证失败" } ?? "权限未验证")
            }
            .font(DesignTokens.Typography.metadata)
            .foregroundStyle(DesignTokens.Text.tertiary)
            Text("恢复资格：\(restoreEligibility)")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
            if let verifiedManifest {
                Text("SHA-256 \(verifiedManifest.manifestHash)")
                    .font(DesignTokens.Typography.technical)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.panel)
                .strokeBorder(DesignTokens.Border.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(AccessibilityLabels.backupProtection(
            backupID: backup.id,
            exactVersion: nil,
            scope: backup.scope,
            totalBytes: backup.totalBytes,
            integrity: verifiedManifest == nil ? "未验证" : "已验证",
            manifestHash: backup.manifestHash,
            credentialsEncrypted: backup.credentialsEncrypted,
            permissionsValidated: verifiedManifest?.permissionsValidated,
            createdAt: backup.createdAt,
            restoreEligibility: restoreEligibility))
    }
}
