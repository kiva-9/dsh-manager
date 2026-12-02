import DSHManagerCore
import SwiftUI

struct DeleteInstanceSheet: View {
    @Bindable var app: AppViewModel
    let instance: Instance
    @Environment(\.dismiss) private var dismiss
    @State private var policy: InstanceDeletionPolicy = .tombstoneRetainData
    @State private var acknowledged = false
    @State private var isDeleting = false

    private var allowed: Bool { app.canDelete(instance) }
    private var blockerText: String {
        allowed ? "" : "实例仍在运行、状态未确认或存在活动事务。删除已拒绝。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Text("删除实例")
                    .font(DesignTokens.Typography.pageTitle)
                Text(instance.displayName)
                    .font(DesignTokens.Typography.sectionTitle)
                Text("默认只创建 tombstone 并保留数据；MVP 不提供物理清除。")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }

            if !allowed {
                ErrorBanner(error: UIError(code: "instance.delete_blocked",
                                           problem: "实例当前不可删除。",
                                           impact: blockerText,
                                           nextStep: "先停止实例并等待活动事务结束，然后重新检查。",
                                           isRetryable: false))
            }

            Picker("删除策略", selection: $policy) {
                Text("Tombstone 并保留数据").tag(InstanceDeletionPolicy.tombstoneRetainData)
                Text("导出备份后 Tombstone").tag(InstanceDeletionPolicy.exportBackupThenTombstone)
            }
            .pickerStyle(.radioGroup)

            Toggle("我了解实例会从活动列表移除，数据按上述策略保留", isOn: $acknowledged)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .keyboardShortcut(.defaultAction)
                Button("删除实例", role: .destructive) {
                    isDeleting = true
                    Task {
                        if await app.delete(instance, policy: policy) { dismiss() }
                        isDeleting = false
                    }
                }
                .disabled(!allowed || !acknowledged || isDeleting)
                .accessibilityLabel(allowed ? "删除实例" : "删除实例不可用，\(blockerText)")
            }
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(width: 520)
        .background(DesignTokens.Surface.elevated)
        .accessibilityElement(children: .contain)
    }
}
