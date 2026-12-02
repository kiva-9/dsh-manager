import DSHManagerCore
import SwiftUI

struct OverviewView: View {
    @Bindable var model: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            PageToolbar(model: model,
                        primaryTitle: "新建实例",
                        primaryAction: { model.isNewInstanceSheetPresented = true },
                        primaryDisabledReason: nil)
            Divider()
            Group {
                if model.instanceList.items.isEmpty {
                    if model.instanceList.isLoading {
                        LoadingStateView(title: "正在读取实例与真实状态", rows: 6)
                    } else if case .failed(let error) = model.instanceList.loadState {
                        ErrorBanner(error: error) { Task { await model.load() } }
                    } else {
                        EmptyStateView(symbol: "internaldrive",
                                       title: "尚未管理实例",
                                       message: "Manager 管理隔离的 Node/DSH 运行时，不会自动接管 ~/.dsh 或官方 Desktop Profile。",
                                       actionTitle: "新建实例") {
                            model.isNewInstanceSheetPresented = true
                        }
                    }
                } else {
                    overviewContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DesignTokens.Surface.canvas)
        .task { await model.load() }
    }

    private var overviewContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xl) {
                if !model.attentionItems.isEmpty {
                    attentionBanner
                }
                if case .degraded(let error) = model.instanceList.loadState {
                    ErrorBanner(error: error) { Task { await model.instanceList.load() } }
                }

                HStack(alignment: .top, spacing: DesignTokens.Spacing.lg) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                        SectionHeader("实例", subtitle: "\(model.instanceList.resultCount) 个结果 · 默认按需关注优先")
                        InstanceTable(items: model.instanceList.visibleItems,
                                      selection: instanceSelection,
                                      onOpen: { id in Task { await model.showInstance(id) } },
                                      onStart: { id in Task { await start(id) } },
                                      onStop: { id in Task { await requestStop(id) } },
                                      onOpenWeb: { id in Task { await openWeb(id) } },
                                      onLogs: { id in showLogs(id) },
                                      onMaintenance: { id in showMaintenance(id) })
                        .frame(minHeight: 360)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                        updateReadiness
                        recentOperations
                    }
                    .frame(width: 300)
                }

                storageSummary
            }
            .padding(DesignTokens.Spacing.xl)
        }
    }

    private var instanceSelection: Binding<InstanceID?> {
        Binding(get: { model.instanceList.selectedInstanceID },
                set: { model.instanceList.select($0) })
    }

    private var attentionBanner: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            Label("需要关注", systemImage: "exclamationmark.triangle.fill")
                .font(DesignTokens.Typography.control)
                .foregroundStyle(DesignTokens.Status.degraded)
            ForEach(model.attentionItems) { item in
                Button {
                    Task { await model.showInstance(item.id) }
                } label: {
                    HStack {
                        Text(item.instance.displayName)
                        Spacer()
                        Text(item.displayState.label)
                            .foregroundStyle(DesignTokens.Text.secondary)
                        Image(systemName: "chevron.right")
                    }
                    .font(DesignTokens.Typography.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.instance.displayName)，\(item.displayState.label)，打开详情")
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Status.degradedBackground, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
    }

    private var updateReadiness: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            SectionHeader("更新准备度")
            if let transaction = model.maintenance.activeTransactions.first {
                Text(transaction.phase.displayLabel)
                    .font(DesignTokens.Typography.control)
                Text(transaction.progress.message.isEmpty ? transaction.target.candidate.version.description : transaction.progress.message)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
                if transaction.progress.isIndeterminate {
                    ProgressView().controlSize(.small)
                } else if let fraction = transaction.progress.fractionCompleted {
                    ProgressView(value: fraction)
                }
            } else if let transaction = model.versions.preparedTransaction {
                Text("READY · \(transaction.target.candidate.version.description)")
                    .font(DesignTokens.Typography.technical)
                Text("等待显式确认未知任务风险后激活。")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            } else {
                Text("尚未检查")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
            Button("检查可用版本") {
                guard let instance = model.instanceList.items.first?.instance else { return }
                Task { await model.maintenance.checkUpdate(instanceID: instance.id, channel: instance.desiredChannel) }
            }
            .disabled(model.instanceList.items.isEmpty)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
    }

    private var recentOperations: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            SectionHeader("近期操作")
            if model.recentTransactions.isEmpty {
                Text("没有维护事务记录。")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            } else {
                ForEach(model.recentTransactions) { transaction in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(transaction.target.candidate.version.description)
                            .font(DesignTokens.Typography.technical)
                            .lineLimit(1)
                        Text("\(transaction.phase.displayLabel) · \(AccessibilityFormats.date(transaction.updatedAt))")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Text.secondary)
                    }
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                }
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
    }

    private var storageSummary: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            SectionHeader("存储与备份", subtitle: "只汇总已有证据；缺失来源不补 0")
            if model.storageSnapshots.isEmpty {
                Text("存储用量来源不可用。")
                    .foregroundStyle(DesignTokens.Text.secondary)
            } else {
                HStack(spacing: DesignTokens.Spacing.xl) {
                    storageMetric("运行时", category: .generations)
                    storageMetric("备份", category: .backups)
                    storageMetric("日志", category: .logs)
                    storageMetric("下载", category: .downloads)
                }
            }
        }
    }

    private func storageMetric(_ title: String, category: StorageCategory) -> some View {
        let values = model.storageSnapshots.compactMap { $0.bytes(for: category) }
        let complete = values.count == model.storageSnapshots.count && !values.isEmpty
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
            Text(complete ? AccessibilityFormats.bytes(values.reduce(0, +)) : "来源缺失")
                .font(DesignTokens.Typography.metadata)
                .foregroundStyle(complete ? DesignTokens.Text.primary : DesignTokens.Text.tertiary)
        }
        .accessibilityElement(children: .combine)
    }

    private func start(_ id: InstanceID) async {
        await model.showInstance(id)
        await model.instanceDetail.start()
    }

    private func requestStop(_ id: InstanceID) async {
        await model.showInstance(id)
        model.requestStop()
    }

    private func openWeb(_ id: InstanceID) async {
        await model.showInstance(id)
        await model.instanceDetail.openWeb()
    }

    private func showLogs(_ id: InstanceID) {
        model.logs.instanceFilter = id
        model.route = .logs
        Task { await model.select(.logs) }
    }

    private func showMaintenance(_ id: InstanceID) {
        model.route = .maintenance
        Task { await model.select(.maintenance) }
    }
}
