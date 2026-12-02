import DSHManagerCore
import SwiftUI

struct TaskRiskConfirmationSheet: View {
    @Bindable var app: AppViewModel
    let request: TaskRiskRequest
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsStop = false
    @State private var acknowledgesUnknown = false
    @State private var acknowledgesMigration = false
    @State private var acknowledgesRollback = false

    private var canConfirm: Bool {
        confirmsStop && acknowledgesUnknown && acknowledgesMigration && acknowledgesRollback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Text("确认未知任务风险")
                    .font(DesignTokens.Typography.pageTitle)
                Text(request.objectName)
                    .font(DesignTokens.Typography.sectionTitle)
                Text(request.impact)
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                if let current = request.currentVersion {
                    KeyValueRow(label: "当前精确版本", value: current, monospaced: true)
                }
                if let target = request.targetVersion {
                    KeyValueRow(label: "目标精确版本", value: target, monospaced: true)
                }
                KeyValueRow(label: "任务证据", value: "unknown / unsupported")
                KeyValueRow(label: "覆盖边界", value: "仅已加载计划提醒；不承诺阻止新任务或确认竞态保护")
            }
            .padding(DesignTokens.Spacing.sm)
            .background(DesignTokens.Status.degradedBackground, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Toggle("我确认停止此实例", isOn: $confirmsStop)
                Toggle("我了解官方无任务查询 API，任务状态始终未确认", isOn: $acknowledgesUnknown)
                Toggle("我了解数据迁移与兼容性影响", isOn: $acknowledgesMigration)
                Toggle("我了解回滚只切回旧 activation，不覆盖旧数据", isOn: $acknowledgesRollback)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .keyboardShortcut(.defaultAction)
                Button("确认风险并继续", role: .destructive) {
                    let confirmation = InstallConfirmation(
                        confirmsStopInstance: confirmsStop,
                        acknowledgesTaskStateUnknown: acknowledgesUnknown,
                        acknowledgesDataMigration: acknowledgesMigration,
                        acknowledgesRollbackLimits: acknowledgesRollback,
                        confirmedAt: app.services.now())
                    Task {
                        await app.confirmTaskRisk(confirmation)
                        dismiss()
                    }
                }
                .disabled(!canConfirm)
                .accessibilityLabel(canConfirm ? "确认风险并继续" : "确认风险并继续不可用，需要确认全部四项")
            }
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(width: 560)
        .background(DesignTokens.Surface.elevated)
        .accessibilityElement(children: .contain)
    }
}
