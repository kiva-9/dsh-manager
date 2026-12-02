import DSHManagerCore
import SwiftUI

public struct StatusBarActionAvailability: Sendable, Equatable {
    public let isEnabled: Bool
    public let disabledReason: String?

    public static func enabled() -> StatusBarActionAvailability {
        StatusBarActionAvailability(isEnabled: true, disabledReason: nil)
    }

    public static func disabled(_ reason: String) -> StatusBarActionAvailability {
        StatusBarActionAvailability(isEnabled: false, disabledReason: reason)
    }

    public static func availability(for state: DisplayState) -> StatusBarActionAvailability {
        switch state {
        case .ready, .busy:
            return .disabled("实例已在运行")
        case .stopped, .failed:
            return .enabled()
        case .starting, .stopping, .updating, .recovering:
            return .disabled("实例正在处理生命周期操作")
        case .degraded:
            return .disabled("请先重新检查健康状态")
        case .unconfirmed:
            return .disabled("状态未确认，请先重新检查健康")
        }
    }
}

public struct StatusBarInstance: Identifiable, Sendable, Equatable {
    public let id: InstanceID
    public let displayName: String
    public let state: DisplayState
    public let exactVersion: String?
    public let taskEvidence: TaskEvidence
    public let observedAt: Date?
    public let expiresAt: Date?
    public let coverage: EvidenceCoverage
    public let start: StatusBarActionAvailability
    public let stop: StatusBarActionAvailability
    public let openWeb: StatusBarActionAvailability
    public let viewLogs: StatusBarActionAvailability

    public init(id: InstanceID,
                displayName: String,
                state: DisplayState,
                exactVersion: String?,
                taskEvidence: TaskEvidence,
                observedAt: Date?,
                expiresAt: Date? = nil,
                coverage: EvidenceCoverage = .complete,
                start: StatusBarActionAvailability? = nil,
                stop: StatusBarActionAvailability? = nil,
                openWeb: StatusBarActionAvailability? = nil,
                viewLogs: StatusBarActionAvailability = .enabled()) {
        self.id = id
        self.displayName = displayName
        self.state = state
        self.exactVersion = exactVersion
        self.taskEvidence = taskEvidence
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.coverage = coverage
        self.start = start ?? .availability(for: state)
        self.stop = stop ?? Self.stopAvailability(for: state)
        self.openWeb = openWeb ?? Self.webAvailability(for: state)
        self.viewLogs = viewLogs
    }

    private static func stopAvailability(for state: DisplayState) -> StatusBarActionAvailability {
        switch state {
        case .ready, .busy:
            return .enabled()
        case .stopped, .failed:
            return .disabled("实例未在运行")
        case .starting, .stopping, .updating, .recovering:
            return .disabled("实例正在处理生命周期操作")
        case .degraded, .unconfirmed:
            return .disabled("状态未确认，请先重新检查健康")
        }
    }

    private static func webAvailability(for state: DisplayState) -> StatusBarActionAvailability {
        switch state {
        case .ready, .busy, .degraded:
            return .enabled()
        case .stopped, .failed:
            return .disabled("实例未在运行")
        case .starting, .stopping, .updating, .recovering:
            return .disabled("实例尚未就绪")
        case .unconfirmed:
            return .disabled("健康状态未确认")
        }
    }
}

public struct StatusBarActivity: Sendable, Equatable {
    public let instanceID: InstanceID
    public let instanceName: String
    public let phase: String
    public let currentExactVersion: String?
    public let targetExactVersion: String?
    public let progress: TransactionProgress

    public init(instanceID: InstanceID,
                instanceName: String,
                phase: String,
                currentExactVersion: String?,
                targetExactVersion: String?,
                progress: TransactionProgress) {
        self.instanceID = instanceID
        self.instanceName = instanceName
        self.phase = phase
        self.currentExactVersion = currentExactVersion
        self.targetExactVersion = targetExactVersion
        self.progress = progress
    }
}

public struct StatusBarPopoverModel: Sendable, Equatable {
    public let instances: [StatusBarInstance]
    public let observedAt: Date?
    public let expiresAt: Date?
    public let coverage: EvidenceCoverage
    public let isLoading: Bool
    public let errorMessage: String?
    public let lastSuccessfulObservationAt: Date?
    public let activity: StatusBarActivity?

    public init(instances: [StatusBarInstance],
                observedAt: Date?,
                expiresAt: Date? = nil,
                coverage: EvidenceCoverage = .complete,
                isLoading: Bool = false,
                errorMessage: String? = nil,
                lastSuccessfulObservationAt: Date? = nil,
                activity: StatusBarActivity? = nil) {
        self.instances = instances
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.coverage = coverage
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.lastSuccessfulObservationAt = lastSuccessfulObservationAt
        self.activity = activity
    }
}

public struct StatusBarSummary: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case loading
        case empty
        case error
        case attention
        case active
        case ready
        case stopped
    }

    public let kind: Kind
    public let title: String
    public let attentionCount: Int
    public let state: DisplayState?
    public let hasStaleData: Bool

    public static func make(model: StatusBarPopoverModel, now: Date = Date()) -> StatusBarSummary {
        if model.isLoading, model.instances.isEmpty {
            return StatusBarSummary(kind: .loading, title: "正在读取实例状态", attentionCount: 0, state: nil, hasStaleData: false)
        }
        if let error = model.errorMessage, !error.isEmpty, model.instances.isEmpty {
            return StatusBarSummary(kind: .error, title: "状态读取失败", attentionCount: 0, state: nil, hasStaleData: false)
        }
        guard !model.instances.isEmpty else {
            return StatusBarSummary(kind: .empty, title: "尚未管理实例", attentionCount: 0, state: nil, hasStaleData: false)
        }

        let stale = model.instances.contains {
            $0.observedAt == nil || $0.coverage != .complete || ($0.expiresAt.map { now >= $0 } ?? false)
        }
        let attention = model.instances.filter {
            switch $0.state {
            case .failed, .degraded, .recovering, .unconfirmed: return true
            default: return false
            }
        }
        let active = model.instances.filter {
            switch $0.state {
            case .starting, .stopping, .updating, .recovering, .busy: return true
            default: return false
            }
        }
        let state = model.instances.map(\.state).max { lhs, rhs in
            Self.rank(lhs) < Self.rank(rhs)
        }

        if !attention.isEmpty {
            return StatusBarSummary(kind: .attention,
                                    title: "\(attention.count) 个实例需关注",
                                    attentionCount: attention.count,
                                    state: state,
                                    hasStaleData: stale)
        }
        if !active.isEmpty {
            return StatusBarSummary(kind: .active,
                                    title: "\(active.count) 个实例正在处理",
                                    attentionCount: 0,
                                    state: state,
                                    hasStaleData: stale)
        }
        if stale {
            return StatusBarSummary(kind: .attention,
                                    title: "部分状态未确认",
                                    attentionCount: model.instances.count,
                                    state: .unconfirmed("stale_or_incomplete_evidence"),
                                    hasStaleData: true)
        }
        if model.instances.allSatisfy({ if case .ready = $0.state { return true }; return false }) {
            return StatusBarSummary(kind: .ready, title: "所有实例均已就绪", attentionCount: 0, state: .ready, hasStaleData: false)
        }
        if model.instances.allSatisfy({ if case .stopped = $0.state { return true }; return false }) {
            return StatusBarSummary(kind: .stopped, title: "所有实例均已停止", attentionCount: 0, state: .stopped, hasStaleData: false)
        }
        return StatusBarSummary(kind: .active,
                                title: "\(model.instances.count) 个实例受管理",
                                attentionCount: 0,
                                state: state,
                                hasStaleData: stale)
    }

    private static func rank(_ state: DisplayState) -> Int {
        switch state {
        case .recovering: return 9
        case .updating: return 8
        case .failed: return 7
        case .stopping: return 6
        case .starting: return 5
        case .degraded: return 4
        case .busy: return 3
        case .ready: return 2
        case .stopped: return 1
        case .unconfirmed: return 0
        }
    }
}

public struct StatusBarPopoverActions {
    public let onOpenManager: @MainActor () -> Void
    public let onSelectInstance: @MainActor (InstanceID) -> Void
    public let onStart: @MainActor (InstanceID) -> Void
    public let onStop: @MainActor (InstanceID) -> Void
    public let onOpenWeb: @MainActor (InstanceID) -> Void
    public let onViewLogs: @MainActor (InstanceID) -> Void
    public let onNewInstance: @MainActor () -> Void
    public let onCheckUpdates: @MainActor () -> Void
    public let onOpenMaintenance: @MainActor (InstanceID) -> Void
    public let onSettings: @MainActor () -> Void
    public let onQuit: @MainActor () -> Void
    public let onRetry: @MainActor () -> Void
    public let onClose: @MainActor () -> Void

    public init(onOpenManager: @escaping @MainActor () -> Void = {},
                onSelectInstance: @escaping @MainActor (InstanceID) -> Void = { _ in },
                onStart: @escaping @MainActor (InstanceID) -> Void = { _ in },
                onStop: @escaping @MainActor (InstanceID) -> Void = { _ in },
                onOpenWeb: @escaping @MainActor (InstanceID) -> Void = { _ in },
                onViewLogs: @escaping @MainActor (InstanceID) -> Void = { _ in },
                onNewInstance: @escaping @MainActor () -> Void = {},
                onCheckUpdates: @escaping @MainActor () -> Void = {},
                onOpenMaintenance: @escaping @MainActor (InstanceID) -> Void = { _ in },
                onSettings: @escaping @MainActor () -> Void = {},
                onQuit: @escaping @MainActor () -> Void = {},
                onRetry: @escaping @MainActor () -> Void = {},
                onClose: @escaping @MainActor () -> Void = {}) {
        self.onOpenManager = onOpenManager
        self.onSelectInstance = onSelectInstance
        self.onStart = onStart
        self.onStop = onStop
        self.onOpenWeb = onOpenWeb
        self.onViewLogs = onViewLogs
        self.onNewInstance = onNewInstance
        self.onCheckUpdates = onCheckUpdates
        self.onOpenMaintenance = onOpenMaintenance
        self.onSettings = onSettings
        self.onQuit = onQuit
        self.onRetry = onRetry
        self.onClose = onClose
    }
}

public struct StatusBarPopover: View {
    private let model: StatusBarPopoverModel
    private let actions: StatusBarPopoverActions
    @State private var selectedID: InstanceID?

    public init(model: StatusBarPopoverModel, actions: StatusBarPopoverActions = StatusBarPopoverActions()) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            if let activity = model.activity {
                Divider()
                activityRow(activity)
            }
            if model.instances.count > 5 {
                Text("还有 \(model.instances.count - 5) 个实例，请在管理窗口中查看")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.vertical, DesignTokens.Spacing.xs)
            }
            Divider()
            footer
        }
        .frame(width: DesignTokens.Spacing.popoverWidth)
        .frame(maxHeight: DesignTokens.Spacing.popoverMaxHeight)
        .background(DesignTokens.Surface.elevated)
        .onAppear { if selectedID == nil { selectedID = model.instances.first?.id } }
        .onChange(of: model.instances.prefix(5).map(\.id)) { oldValue, newValue in
            if let selectedID, !newValue.contains(selectedID) { self.selectedID = newValue.first }
        }
        .onMoveCommand { direction in moveSelection(direction) }
        .onKeyPress(.return) {
            guard let selectedID else { return .ignored }
            actions.onSelectInstance(selectedID)
            return .handled
        }
        .onExitCommand { actions.onClose() }
    }

    private var summary: StatusBarSummary {
        StatusBarSummary.make(model: model)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text("DSH Manager")
                    .font(DesignTokens.Typography.sectionTitle)
                Spacer(minLength: 0)
                summaryBadge
            }
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text(summary.title)
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("打开管理窗口", action: actions.onOpenManager)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            }
            if model.observedAt != nil || model.lastSuccessfulObservationAt != nil {
                FreshnessLabel(observedAt: model.observedAt ?? model.lastSuccessfulObservationAt,
                               expiresAt: model.expiresAt,
                               coverage: model.errorMessage == nil ? model.coverage : .partial)
            }
        }
        .padding(DesignTokens.Spacing.md)
    }

    @ViewBuilder
    private var summaryBadge: some View {
        if let state = summary.state {
            StatusBadge(state: state, compact: true)
        } else {
            switch summary.kind {
            case .loading:
                StatusBadge(kind: .busy, title: "加载中", symbolName: "arrow.triangle.2.circlepath", compact: true)
            case .empty:
                StatusBadge(kind: .stopped, title: "空", symbolName: "pause.circle.fill", compact: true)
            case .error:
                StatusBadge(kind: .failed, title: "读取失败", symbolName: "xmark.octagon.fill", compact: true)
            case .attention, .active, .ready, .stopped:
                StatusBadge(kind: .info, title: summary.title, symbolName: "info.circle.fill", compact: true)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch summary.kind {
        case .loading:
            loadingList
        case .empty:
            StatusBarMessage(title: "尚未管理实例",
                             message: "创建一个隔离实例后，可在这里执行高频操作。",
                             symbolName: "rectangle.stack.badge.plus",
                             actionTitle: "新建实例",
                             action: actions.onNewInstance)
        case .error:
            StatusBarMessage(title: "状态读取失败",
                             message: model.errorMessage ?? "无法读取实例状态。",
                             symbolName: "exclamationmark.octagon.fill",
                             actionTitle: "重试",
                             action: actions.onRetry)
        case .attention, .active, .ready, .stopped:
            instanceList
        }
    }

    private var loadingList: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: DesignTokens.Radius.control)
                    .fill(DesignTokens.Surface.hover)
                    .frame(height: 52)
                    .accessibilityHidden(true)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .accessibilityLabel("正在加载实例状态")
    }

    private var instanceList: some View {
        List(selection: $selectedID) {
            ForEach(Array(model.instances.prefix(5))) { instance in
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Button {
                        actions.onSelectInstance(instance.id)
                    } label: {
                        instanceRow(instance)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(AccessibilityLabels.status(instanceName: instance.displayName,
                                                                   state: instance.state,
                                                                   exactVersion: instance.exactVersion,
                                                                   taskEvidence: instance.taskEvidence))
                    Menu {
                        actionMenu(instance)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(DesignTokens.Text.secondary)
                            .frame(width: DesignTokens.Spacing.minimumHitTarget,
                                   height: DesignTokens.Spacing.minimumHitTarget)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("\(instance.displayName) 的更多操作")
                }
                .tag(instance.id)
                .listRowInsets(EdgeInsets(top: DesignTokens.Spacing.xxs,
                                          leading: DesignTokens.Spacing.sm,
                                          bottom: DesignTokens.Spacing.xxs,
                                          trailing: DesignTokens.Spacing.xs))
                .listRowBackground(summary.state == nil ? Color.clear : DesignTokens.Surface.elevated)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .frame(minHeight: 132, maxHeight: .infinity)
        .accessibilityLabel("实例状态列表")
    }

    private func instanceRow(_ instance: StatusBarInstance) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text(instance.displayName)
                    .font(DesignTokens.Typography.body.weight(.medium))
                    .foregroundStyle(DesignTokens.Text.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                StatusBadge(state: instance.state, compact: true)
            }
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text(instance.exactVersion ?? "版本未知")
                    .font(DesignTokens.Typography.technical)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .lineLimit(1)
                    .help(instance.exactVersion ?? "版本未知")
                Spacer(minLength: 0)
                Text(instance.taskEvidence.source == .unsupported ? "任务未确认" : "任务证据已更新")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.tertiary)
                    .fixedSize()
            }
            FreshnessLabel(observedAt: instance.observedAt,
                           expiresAt: instance.expiresAt,
                           coverage: instance.coverage)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func actionMenu(_ instance: StatusBarInstance) -> some View {
        Button("启动实例") { actions.onStart(instance.id) }
            .disabled(!instance.start.isEnabled)
        if let reason = instance.start.disabledReason {
            Text(reason).font(DesignTokens.Typography.caption)
        }
        Button("停止实例") { actions.onStop(instance.id) }
            .disabled(!instance.stop.isEnabled)
        if let reason = instance.stop.disabledReason {
            Text(reason).font(DesignTokens.Typography.caption)
        }
        Button("打开 Web") { actions.onOpenWeb(instance.id) }
            .disabled(!instance.openWeb.isEnabled)
        if let reason = instance.openWeb.disabledReason {
            Text(reason).font(DesignTokens.Typography.caption)
        }
        Divider()
        Button("查看日志") { actions.onViewLogs(instance.id) }
        Button("在 Manager 中显示") { actions.onSelectInstance(instance.id) }
    }

    private func activityRow(_ activity: StatusBarActivity) -> some View {
        Button {
            actions.onOpenMaintenance(activity.instanceID)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack {
                    Text(activity.instanceName)
                        .font(DesignTokens.Typography.secondary.weight(.medium))
                    Spacer()
                    Text(activity.phase)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Status.working)
                }
                if activity.currentExactVersion != nil || activity.targetExactVersion != nil {
                    Text("\(activity.currentExactVersion ?? "未知") → \(activity.targetExactVersion ?? "未知")")
                        .font(DesignTokens.Typography.technical)
                        .lineLimit(1)
                        .help("当前 \(activity.currentExactVersion ?? "未知")，目标 \(activity.targetExactVersion ?? "未知")")
                }
                if let fraction = activity.progress.fractionCompleted {
                    ProgressView(value: fraction)
                        .accessibilityLabel("事务进度 \(Int(fraction * 100))%")
                } else {
                    ProgressView()
                        .accessibilityLabel("事务进度未知")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DesignTokens.Spacing.md)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Button {
                    actions.onNewInstance()
                } label: {
                    Label("新建实例", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                Button {
                    actions.onCheckUpdates()
                } label: {
                    Label("检查可用版本", systemImage: "arrow.triangle.2.circlepath")
                }
                .keyboardShortcut("u", modifiers: .command)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            HStack {
                Button {
                    actions.onSettings()
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
                .keyboardShortcut(",", modifiers: .command)
                Spacer()
                Button {
                    actions.onQuit()
                } label: {
                    Label("退出", systemImage: "power")
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(DesignTokens.Spacing.md)
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let ids = Array(model.instances.prefix(5).map(\.id))
        guard !ids.isEmpty else { return }
        let current = selectedID.flatMap { ids.firstIndex(of: $0) } ?? -1
        switch direction {
        case .up:
            selectedID = ids[max(0, current - 1)]
        case .down:
            selectedID = ids[min(ids.count - 1, current + 1)]
        default:
            break
        }
    }
}

private struct StatusBarMessage: View {
    let title: String
    let message: String
    let symbolName: String
    let actionTitle: String
    let action: @MainActor () -> Void

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: symbolName)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(DesignTokens.Text.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(DesignTokens.Typography.sectionTitle)
            Text(message)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(DesignTokens.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(maxWidth: .infinity)
    }
}
