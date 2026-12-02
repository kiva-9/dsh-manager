import DSHManagerCore
import SwiftUI

struct InstanceListView: View {
    @Bindable var app: AppViewModel

    private var selection: Binding<InstanceID?> {
        Binding(get: { app.instanceList.selectedInstanceID },
                set: { app.instanceList.select($0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            PageToolbar(model: app,
                        primaryTitle: "新建实例",
                        primaryAction: { app.isNewInstanceSheetPresented = true },
                        primaryDisabledReason: nil)
            Divider()
            HSplitView {
                instanceList
                    .frame(minWidth: 300, idealWidth: 360, maxWidth: 520)
                detail
                    .frame(minWidth: 520, idealWidth: 760, maxWidth: .infinity)
            }
        }
        .background(DesignTokens.Surface.canvas)
        .task { await app.instanceList.load() }
        .onChange(of: app.instanceList.selectedInstanceID) { _, newValue in
            if let newValue { Task { await app.instanceDetail.load(instanceID: newValue) } }
        }
    }

    private var instanceList: some View {
        VStack(spacing: 0) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(DesignTokens.Text.tertiary)
                    .accessibilityHidden(true)
                TextField("搜索实例", text: $app.instanceList.searchText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("搜索实例")
                if app.instanceList.hasActiveFilters {
                    Button("清除过滤器") { app.instanceList.clearFilters() }
                        .buttonStyle(.borderless)
                        .font(DesignTokens.Typography.caption)
                }
            }
            .padding(DesignTokens.Spacing.sm)

            HStack {
                Picker("过滤器", selection: $app.instanceList.filter) {
                    ForEach(InstanceFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityLabel("实例过滤器")

                Spacer()

                Menu("排序") {
                    ForEach(InstanceSort.allCases) { sort in
                        Button(sort.title) { app.instanceList.sort = sort }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("实例排序")
            }
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.bottom, DesignTokens.Spacing.xs)

            Text("\(app.instanceList.resultCount) 个实例")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DesignTokens.Spacing.sm)
                .padding(.bottom, DesignTokens.Spacing.xxs)

            if app.instanceList.isLoading && app.instanceList.items.isEmpty {
                LoadingStateView(rows: 6)
            } else if case .failed(let error) = app.instanceList.loadState, app.instanceList.items.isEmpty {
                ErrorBanner(error: error) { Task { await app.instanceList.load() } }
            } else if app.instanceList.visibleItems.isEmpty {
                EmptyStateView(symbol: "line.3.horizontal.decrease.circle",
                               title: app.instanceList.hasActiveFilters ? "过滤器无结果" : "尚未管理实例",
                               message: app.instanceList.hasActiveFilters ? "清除过滤器后可重新查看全部实例。" : "新建一个隔离实例开始管理运行时。",
                               actionTitle: app.instanceList.hasActiveFilters ? "清除过滤器" : "新建实例") {
                    if app.instanceList.hasActiveFilters { app.instanceList.clearFilters() }
                    else { app.isNewInstanceSheetPresented = true }
                }
            } else {
                List(selection: selection) {
                    ForEach(app.instanceList.visibleItems) { item in
                        InstanceRow(item: item)
                            .tag(item.id)
                            .contextMenu {
                                Button("打开实例") { Task { await app.showInstance(item.id) } }
                                Button("启动实例") { Task { await start(item.id) } }
                                Button("停止实例") { Task { await requestStop(item.id) } }
                                Button("查看日志") { showLogs(item.id) }
                            }
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(DesignTokens.Surface.sidebar)
    }

    private var detail: some View {
        Group {
            if let item = app.instanceList.selectedItem {
                InstanceDetailView(app: app, item: item)
                    .id(item.id)
            } else {
                EmptyStateView(symbol: "sidebar.left",
                               title: "选择实例",
                               message: "选择稳定实例 ID 后查看进程、健康、任务与配置证据。")
            }
        }
    }

    private func start(_ id: InstanceID) async {
        await app.showInstance(id)
        await app.instanceDetail.start()
    }

    private func requestStop(_ id: InstanceID) async {
        await app.showInstance(id)
        app.requestStop()
    }

    private func showLogs(_ id: InstanceID) {
        app.logs.instanceFilter = id
        app.route = .logs
        Task { await app.select(.logs) }
    }
}

private struct InstanceRow: View {
    let item: InstanceListItem

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                HStack {
                    Text(item.instance.displayName)
                        .font(DesignTokens.Typography.control)
                        .lineLimit(1)
                    Spacer()
                    StatusBadge(state: item.displayState, compact: true)
                }
                Text(item.exactVersion ?? item.metadataIssue ?? "尚未解析")
                    .font(DesignTokens.Typography.technical)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("任务未确认")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Text.tertiary)
                    if item.hasSharedRoots {
                        Label("共享根", systemImage: "exclamationmark.triangle.fill")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Status.degraded)
                    }
                }
            }
        }
        .padding(.vertical, DesignTokens.Spacing.xs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(AccessibilityLabels.status(instanceName: item.instance.displayName,
                                                       state: item.displayState,
                                                       exactVersion: item.exactVersion,
                                                       taskEvidence: item.projection.task.evidence))
    }
}
