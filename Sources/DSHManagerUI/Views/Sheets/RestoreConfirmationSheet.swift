import DSHManagerCore
import SwiftUI

struct RestoreConfirmationSheet: View {
    @Bindable var app: AppViewModel
    let backup: Backup
    @Environment(\.dismiss) private var dismiss
    @State private var manifest: BackupManifest?
    @State private var isVerifying = true
    @State private var isRestoring = false
    @State private var acknowledgesDataLoss = false
    @State private var acknowledgesMigration = false

    @State private var targetVersion: String?

    private var canRestore: Bool {
        manifest != nil && backup.state == .complete && (backup.sourceGenerationID == nil || targetVersion != nil)
            && acknowledgesDataLoss && acknowledgesMigration && !isRestoring
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text("恢复备份")
                    .font(DesignTokens.Typography.pageTitle)
                Text(backup.id.rawValue)
                    .font(DesignTokens.Typography.technical)
                    .textSelection(.enabled)
                Text("请先在「实例」页停止目标实例。恢复会创建新的数据世代，启动服务并检查健康状态。")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }

            if isVerifying {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("正在验证 manifest、哈希与权限…")
                        .font(DesignTokens.Typography.secondary)
                }
            } else if let manifest {
                Label("完整性与权限验证通过", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(DesignTokens.Status.ready)
                KeyValueRow(label: "文件数", value: "\(manifest.fileCount)")
                KeyValueRow(label: "总大小", value: AccessibilityFormats.bytes(manifest.totalBytes))
                KeyValueRow(label: "验证时间", value: AccessibilityFormats.date(manifest.verifiedAt))
            }

            if case .failed(let error) = app.maintenance.operationState {
                ErrorBanner(error: error) { Task { await verify() } }
            }

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                SectionHeader("恢复预览")
                KeyValueRow(label: "目标实例", value: app.maintenance.instances.first(where: { $0.id == backup.instanceID })?.displayName ?? backup.instanceID.rawValue)
                KeyValueRow(label: "目标精确版本", value: targetVersion ?? (backup.sourceGenerationID == nil ? "备份未记录版本，将验证当前运行时" : "无法读取备份关联的运行时"))
                KeyValueRow(label: "范围", value: backup.scope.map(AccessibilityLabels.backupScope).joined(separator: "、"))
                KeyValueRow(label: "凭据", value: backup.credentialsEncrypted ? "已加密" : "未加密")
                KeyValueRow(label: "数据策略", value: "保留当前数据世代，恢复到新世代")
                KeyValueRow(label: "验证", value: "文件哈希与权限、CLI 版本与帮助、原生模块、Web 认证与启动健康")
            }
            .padding(DesignTokens.Spacing.sm)
            .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))

            Toggle("我了解恢复后服务将使用备份时的数据，新写入的内容保留在原数据世代", isOn: $acknowledgesDataLoss)
            Toggle("我已确认任务结束并停止目标实例，同意切换数据并启动服务", isOn: $acknowledgesMigration)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .keyboardShortcut(.defaultAction)
                Button("恢复备份", role: .destructive) {
                    isRestoring = true
                    Task {
                        let options = RestoreOptions(targetInstanceID: backup.instanceID,
                                                     createNewDataGeneration: true,
                                                     requireSmokeTest: true)
                        if await app.maintenance.restore(backup, options: options) != nil { dismiss() }
                        isRestoring = false
                    }
                }
                .disabled(!canRestore)
                .accessibilityLabel(canRestore ? "恢复备份" : "恢复备份不可用，需要先验证并确认数据风险")
            }
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(width: 580)
        .background(DesignTokens.Surface.elevated)
        .task { await verify() }
        .accessibilityElement(children: .contain)
    }

    private func verify() async {
        isVerifying = true
        targetVersion = await app.maintenance.restoreVersion(for: backup)
        manifest = await app.maintenance.verifyBackup(backup)
        isVerifying = false
    }
}
