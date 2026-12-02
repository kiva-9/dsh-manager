import DSHManagerCore
import SwiftUI

struct InstanceTable: View {
    let items: [InstanceListItem]
    @Binding var selection: InstanceID?
    var onOpen: (InstanceID) -> Void
    var onStart: (InstanceID) -> Void
    var onStop: (InstanceID) -> Void
    var onOpenWeb: (InstanceID) -> Void
    var onLogs: (InstanceID) -> Void
    var onMaintenance: (InstanceID) -> Void

    var body: some View {
        Table(items, selection: selectionBinding) {
            TableColumn("实例") { item in nameCell(item) }
                .width(min: 160, ideal: 220, max: 320)
            TableColumn("状态") { item in statusCell(item) }
                .width(min: 110, ideal: 130)
            TableColumn("精确版本") { item in versionCell(item) }
                .width(min: 130, ideal: 170)
            TableColumn("任务证据") { _ in
                Text("未确认")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .accessibilityLabel("任务状态未确认，官方无查询 API")
            }
            .width(min: 90, ideal: 110)
            TableColumn("运行时长") { item in uptimeCell(item) }
                .width(min: 90, ideal: 110)
            TableColumn("最后验证") { item in verifiedCell(item) }
                .width(min: 130, ideal: 160)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: InstanceID.self) { ids in
            if let id = ids.first {
                Button("打开实例") { onOpen(id) }
                Button("启动实例") { onStart(id) }
                Button("停止实例") { onStop(id) }
                Button("打开 Web") { onOpenWeb(id) }
                Button("查看日志") { onLogs(id) }
                Button("查看维护") { onMaintenance(id) }
            }
        }
        .accessibilityLabel("实例表，\(items.count) 个实例")
    }

    private var selectionBinding: Binding<InstanceID?> {
        Binding(
            get: { selection },
            set: { newValue in
                selection = newValue
                if let newValue { onOpen(newValue) }
            }
        )
    }

    private func nameCell(_ item: InstanceListItem) -> some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.instance.displayName)
                    .foregroundStyle(DesignTokens.Text.primary)
                    .lineLimit(1)
                Text(item.instance.profileName)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.tertiary)
                    .lineLimit(1)
            }
            if item.hasSharedRoots {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DesignTokens.Status.degraded)
                    .accessibilityLabel("存在共享数据根警告")
            }
        }
    }

    private func statusCell(_ item: InstanceListItem) -> some View {
        StatusBadge(state: item.displayState, compact: true)
    }

    private func versionCell(_ item: InstanceListItem) -> some View {
        Text(item.exactVersion ?? item.metadataIssue ?? "尚未解析")
            .font(DesignTokens.Typography.technical)
            .foregroundStyle(item.exactVersion == nil ? DesignTokens.Text.tertiary : DesignTokens.Text.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help(item.exactVersion ?? item.metadataIssue ?? "尚未解析")
    }

    private func uptimeCell(_ item: InstanceListItem) -> some View {
        Text(item.uptime.map(Self.formatDuration) ?? "未采样")
            .font(DesignTokens.Typography.metadata)
            .foregroundStyle(item.uptime == nil ? DesignTokens.Text.tertiary : DesignTokens.Text.primary)
    }

    private func verifiedCell(_ item: InstanceListItem) -> some View {
        Text(AccessibilityFormats.date(item.projection.observedAt))
            .font(DesignTokens.Typography.caption)
            .foregroundStyle(DesignTokens.Text.secondary)
            .lineLimit(1)
    }

    static func formatDuration(_ duration: Duration) -> String {
        let total = max(0, Int(duration.components.seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days)天 \(hours)小时" }
        if hours > 0 { return "\(hours)小时 \(minutes)分" }
        return "\(minutes)分"
    }
}
