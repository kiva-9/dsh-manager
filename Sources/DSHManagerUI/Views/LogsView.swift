import AppKit
import DSHManagerCore
import SwiftUI

struct LogsView: View {
    @Bindable var app: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: LogsViewModel { app.logs }

    var body: some View {
        VStack(spacing: 0) {
            PageToolbar(model: app,
                        primaryTitle: "导出脱敏诊断",
                        primaryAction: { Task { _ = await model.exportDiagnostics() } },
                        primaryDisabledReason: model.events.isEmpty ? "没有可导出的日志" : nil)
            Divider()
            filterBar
            statusBar
            if case .failed(let error) = model.loadState {
                ErrorBanner(error: error) { Task { await model.refresh() } }
                    .padding(.horizontal, DesignTokens.Spacing.xl)
                    .padding(.top, DesignTokens.Spacing.xs)
            } else if case .degraded(let error) = model.loadState {
                ErrorBanner(error: error) { Task { await model.refresh() } }
                    .padding(.horizontal, DesignTokens.Spacing.xl)
                    .padding(.top, DesignTokens.Spacing.xs)
            }
            logContent
        }
        .background(DesignTokens.Surface.canvas)
        .task { await model.start() }
        .onDisappear { Task { await model.stop() } }
    }

    private var filterBar: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Picker("实例", selection: $app.logs.instanceFilter) {
                Text("全部实例").tag(Optional<InstanceID>.none)
                ForEach(model.instances) { instance in
                    Text(instance.displayName).tag(Optional(instance.id))
                }
            }
            .pickerStyle(.menu)
            .frame(width: 150)
            .accessibilityLabel("日志实例过滤器")

            levelMenu
            sourceMenu

            Picker("时间", selection: $app.logs.timeRange) {
                ForEach(LogTimeRange.allCases) { range in
                    Text(range.title).tag(range)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 140)
            .accessibilityLabel("日志时间过滤器")

            if model.hasActiveFilters {
                Button("清除过滤器") { model.clearFilters() }
            }
            Spacer()
            Text("\(model.events.count) 条渲染")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
        }
        .padding(.horizontal, DesignTokens.Spacing.xl)
        .padding(.vertical, DesignTokens.Spacing.xs)
    }

    private var levelMenu: some View {
        Menu {
            ForEach(LogLevel.allCases, id: \.self) { level in
                Button {
                    Self.toggle(level, in: $app.logs.levels)
                } label: {
                    if model.levels.contains(level) {
                        Label(level.rawValue, systemImage: "checkmark")
                    } else {
                        Text(level.rawValue)
                    }
                }
            }
        } label: {
            Label(model.levels.isEmpty ? "全部级别" : "\(model.levels.count) 个级别", systemImage: "line.3.horizontal.decrease")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("日志级别过滤器")
    }

    private var sourceMenu: some View {
        Menu {
            ForEach(LogSource.allCases, id: \.self) { source in
                Button {
                    Self.toggle(source, in: $app.logs.sources)
                } label: {
                    if model.sources.contains(source) {
                        Label(source.rawValue, systemImage: "checkmark")
                    } else {
                        Text(source.rawValue)
                    }
                }
            }
        } label: {
            Label(model.sources.isEmpty ? "全部来源" : "\(model.sources.count) 个来源", systemImage: "tray.and.arrow.down")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("日志来源过滤器")
    }

    private var statusBar: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: Self.connectionSymbol(model.connectionState))
                .foregroundStyle(Self.connectionColor(model.connectionState))
                .accessibilityHidden(true)
            Text(model.connectionState.label)
                .font(DesignTokens.Typography.caption)
            if let lastReceivedAt = model.lastReceivedAt {
                Text("最后接收 \(AccessibilityFormats.date(lastReceivedAt))")
                    .font(DesignTokens.Typography.metadata)
                    .foregroundStyle(DesignTokens.Text.tertiary)
            }
            if model.bufferedEventCount > 0 {
                Text("缓冲 \(model.bufferedEventCount)")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Status.degraded)
            }
            if model.omittedEventCount > 0 {
                Text("省略 \(model.omittedEventCount)")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Status.degraded)
            }
            if model.droppedEventCount > 0 {
                Text("EventBus 丢弃 \(model.droppedEventCount)")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Status.failed)
            }
            Spacer()
            Toggle("跟随", isOn: $app.logs.followLive)
                .toggleStyle(.checkbox)
                .accessibilityLabel("自动跟随最新日志")
            Button(model.isPaused ? "继续实时流" : "暂停实时流") { model.togglePause() }
                .accessibilityLabel(model.isPaused ? "继续实时日志流" : "暂停实时日志流")
        }
        .padding(.horizontal, DesignTokens.Spacing.xl)
        .padding(.bottom, DesignTokens.Spacing.xs)
    }

    private var logContent: some View {
        HSplitView {
            logList
                .frame(minWidth: 560, idealWidth: 820, maxWidth: .infinity)
            logDetail
                .frame(minWidth: 280, idealWidth: 340, maxWidth: 420)
        }
    }

    private var logList: some View {
        Group {
            if model.events.isEmpty {
                if model.loadState == .loading {
                    LoadingStateView(title: "正在连接并读取日志", rows: 8)
                } else if model.hasActiveFilters {
                    EmptyStateView(symbol: "line.3.horizontal.decrease.circle",
                                   title: "过滤器无结果",
                                   message: "结果数为 0；已加载内容不会因过滤被删除。",
                                   actionTitle: "清除过滤器") { model.clearFilters() }
                } else {
                    EmptyStateView(symbol: "list.bullet.rectangle",
                                   title: "尚未产生日志",
                                   message: "启动实例后，真实脱敏日志会出现在这里。")
                }
            } else {
                ScrollViewReader { proxy in
                    List(selection: $app.logs.selectedEventID) {
                        ForEach(model.events) { event in
                            LogRow(event: event, instanceName: model.instanceName(event.instanceID ?? InstanceID("manager")))
                                .tag(event.id)
                        }
                    }
                    .listStyle(.inset)
                    .onChange(of: model.events.count) { _, _ in
                        guard model.followLive, let last = model.events.last else { return }
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var logDetail: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            if let event = model.selectedEvent {
                SectionHeader("日志详情")
                KeyValueRow(label: "时间", value: AccessibilityFormats.date(event.timestamp))
                KeyValueRow(label: "实例", value: event.instanceID.map(model.instanceName) ?? "Manager")
                KeyValueRow(label: "级别", value: event.level.rawValue)
                KeyValueRow(label: "来源", value: event.source.rawValue)
                KeyValueRow(label: "脱敏版本", value: "\(event.redactionVersion)")
                Text(event.message)
                    .font(DesignTokens.Typography.technical)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !event.metadata.isEmpty {
                    DisclosureGroup("元数据") {
                        ForEach(event.metadata.keys.sorted(), id: \.self) { key in
                            KeyValueRow(label: key, value: event.metadata[key] ?? "", monospaced: true)
                        }
                    }
                }
                Button("复制脱敏日志") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(event.message, forType: .string)
                }
            } else {
                EmptyStateView(symbol: "text.cursor", title: "选择日志", message: "选择一行以查看完整脱敏内容与元数据。")
            }
        }
        .padding(DesignTokens.Spacing.md)
        .background(DesignTokens.Surface.inspector)
    }

    private static func toggle<T: Hashable>(_ value: T, in binding: Binding<Set<T>>) {
        if binding.wrappedValue.contains(value) {
            binding.wrappedValue.remove(value)
        } else {
            binding.wrappedValue.insert(value)
        }
    }

    private static func connectionSymbol(_ state: LogConnectionState) -> String {
        switch state {
        case .disconnected: return "circle"
        case .connecting: return "arrow.triangle.2.circlepath"
        case .live: return "dot.radiowaves.left.and.right"
        case .paused: return "pause.circle.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        }
    }

    private static func connectionColor(_ state: LogConnectionState) -> Color {
        switch state {
        case .live: return DesignTokens.Status.ready
        case .connecting, .paused: return DesignTokens.Status.busy
        case .degraded: return DesignTokens.Status.degraded
        case .disconnected: return DesignTokens.Text.tertiary
        }
    }
}

private struct LogRow: View {
    let event: LogEvent
    let instanceName: String

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Text(AccessibilityFormats.date(event.timestamp))
                .font(DesignTokens.Typography.metadata)
                .foregroundStyle(DesignTokens.Text.tertiary)
                .frame(width: 150, alignment: .leading)
            Text(instanceName)
                .font(DesignTokens.Typography.caption)
                .frame(width: 110, alignment: .leading)
                .lineLimit(1)
            levelBadge
            Text(event.source.rawValue)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
                .frame(width: 70, alignment: .leading)
            Text(event.message)
                .font(DesignTokens.Typography.technical)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(AccessibilityFormats.date(event.timestamp))，\(instanceName)，\(event.level.rawValue)，\(event.source.rawValue)，\(event.message)")
    }

    private var levelBadge: some View {
        Label(event.level.rawValue, systemImage: Self.symbol(event.level))
            .font(DesignTokens.Typography.caption)
            .foregroundStyle(Self.color(event.level))
            .frame(width: 70, alignment: .leading)
    }

    private static func symbol(_ level: LogLevel) -> String {
        switch level {
        case .debug: return "circle"
        case .info: return "info.circle"
        case .notice: return "bell"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.octagon"
        case .critical: return "exclamationmark.octagon"
        }
    }

    private static func color(_ level: LogLevel) -> Color {
        switch level {
        case .debug: return DesignTokens.Text.tertiary
        case .info, .notice: return DesignTokens.Status.info
        case .warning: return DesignTokens.Status.degraded
        case .error, .critical: return DesignTokens.Status.failed
        }
    }
}
