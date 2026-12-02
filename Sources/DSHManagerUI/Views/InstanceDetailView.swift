import DSHManagerCore
import SwiftUI

struct InstanceDetailView: View {
    @Bindable var app: AppViewModel
    let item: InstanceListItem
    @State private var showingDelete = false

    private var detail: InstanceDetailViewModel { app.instanceDetail }
    private var instance: Instance { detail.instance ?? item.instance }
    private var tabBinding: Binding<InstanceDetailTab> {
        Binding(get: { detail.selectedTab }, set: { detail.selectedTab = $0 })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                header
                if case .degraded(let error) = detail.loadState {
                    ErrorBanner(error: error) { Task { await detail.refresh() } }
                }
                if case .failed(let error) = detail.loadState {
                    ErrorBanner(error: error) { Task { await detail.refresh() } }
                }
                if let message = detail.actionMessage {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(DesignTokens.Status.ready)
                }
                if case .failed(let error) = detail.actionState {
                    ErrorBanner(error: error) { Task { await detail.refresh() } }
                }

                Picker("详情标签", selection: tabBinding) {
                    ForEach(InstanceDetailTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("实例详情标签")

                switch detail.selectedTab {
                case .status: statusTab
                case .configuration: configurationTab
                case .dataSafety: dataSafetyTab
                }
            }
            .padding(DesignTokens.Spacing.xl)
        }
        .background(DesignTokens.Surface.canvas)
        .sheet(isPresented: $showingDelete) {
            DeleteInstanceSheet(app: app, instance: instance)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text(instance.displayName)
                        .font(DesignTokens.Typography.pageTitle)
                    Text(instance.profileName)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(DesignTokens.Text.secondary)
                    if let version = detail.runtime?.release.prepared.candidate.version.description {
                        Text(version)
                            .font(DesignTokens.Typography.technical)
                            .textSelection(.enabled)
                    }
                }
                Spacer()
                if let state = detail.displayState {
                    StatusBadge(state: state)
                }
            }

            HStack(spacing: DesignTokens.Spacing.sm) {
                Button(detail.primaryActionTitle) {
                    Task { await performPrimaryAction() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(detail.primaryActionDisabledReason != nil)
                .help(detail.primaryActionDisabledReason ?? detail.primaryActionTitle)
                .accessibilityLabel(detail.primaryActionDisabledReason.map {
                    AccessibilityLabels.disabledAction(detail.primaryActionTitle, reason: $0)
                } ?? detail.primaryActionTitle)

                Menu("更多操作") {
                    Button("重新检查健康") { Task { await detail.refresh() } }
                    Button("重启实例") { Task { await detail.restart() } }
                    Button("查看日志") { showLogs() }
                    Button("创建备份") { Task { await detail.createBackup(scope: Self.defaultBackupScope) } }
                    Button("检查更新") { showVersions() }
                    Button("导出脱敏诊断") { Task { _ = await detail.exportDiagnostics() } }
                    Divider()
                    Button("删除实例…", role: .destructive) { showingDelete = true }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if let reason = detail.primaryActionDisabledReason {
                Text(reason)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
            if let evidence = detail.taskEvidence {
                TaskEvidenceView(evidence: evidence)
            }
        }
    }

    private var statusTab: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            statusSection("进程证据") {
                if let projection = detail.projection {
                    processRows(projection)
                } else {
                    Text("进程来源不可用。")
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }
            statusSection("健康证据") {
                healthRows
            }
            statusSection("资源证据") {
                if let metrics = detail.metrics {
                    KeyValueRow(label: "CPU", value: String(format: "%.1f%%", metrics.cpuUsage * 100))
                    KeyValueRow(label: "内存", value: AccessibilityFormats.bytes(metrics.residentMemoryBytes))
                    KeyValueRow(label: "线程", value: "\(metrics.threadCount)")
                    KeyValueRow(label: "采样时间", value: AccessibilityFormats.date(metrics.sampledAt))
                } else {
                    Text("没有真实资源采样；不绘制图表，不补 0。")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }
            statusSection("诊断") {
                HStack {
                    Button("查看日志") { showLogs() }
                    Button("导出脱敏诊断") { Task { _ = await detail.exportDiagnostics() } }
                }
                if let path = detail.projection.flatMap({ projection -> AbsolutePath? in
                    if case .exited(let exit) = projection.process { return exit.diagnosticPath }
                    return nil
                }) {
                    KeyValueRow(label: "诊断路径", value: path.rawValue, monospaced: true)
                }
            }
        }
    }

    private func statusSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            SectionHeader(title)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                content()
            }
            .padding(DesignTokens.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
        }
    }

    private func processRows(_ projection: InstanceStateProjection) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            KeyValueRow(label: "进程状态", value: projection.process.displayLabel)
            if case .running = projection.process {
                if let handle = detail.handle {
                    KeyValueRow(label: "PID / PGID", value: "\(handle.pid) / \(handle.processGroupID)", monospaced: true)
                    KeyValueRow(label: "启动时间", value: AccessibilityFormats.date(handle.startedAt))
                    KeyValueRow(label: "Launch ID", value: handle.launchID.rawValue, monospaced: true)
                } else {
                    Text("ProcessSupervisor 未返回当前句柄；不推断 PID。")
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }
            if case .exited(let exit) = projection.process {
                KeyValueRow(label: "退出码", value: "\(exit.exitCode)")
                KeyValueRow(label: "信号", value: exit.signal.map(String.init) ?? "无")
                KeyValueRow(label: "退出时间", value: AccessibilityFormats.date(exit.exitedAt))
            }
            FreshnessLabel(evidence: projection.evidence, requiredSources: [.processSupervisor, .healthProbe])
        }
    }

    private var healthRows: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            if let projection = detail.projection {
                switch projection.health {
                case .unknown:
                    Text("健康来源不可用；端口开放不被视为就绪。")
                        .foregroundStyle(DesignTokens.Text.secondary)
                case .checking(let phase):
                    KeyValueRow(label: "启动阶段", value: phase.rawValue)
                case .ready(let snapshot):
                    KeyValueRow(label: "认证探测", value: "HTTP \(snapshot.httpStatus) · Cookie \(snapshot.cookiePresent ? "存在" : "缺失")")
                    KeyValueRow(label: "API 能力", value: snapshot.apiCapability.displayLabel)
                    KeyValueRow(label: "验证时间", value: AccessibilityFormats.date(snapshot.verifiedAt))
                    KeyValueRow(label: "Web 入口", value: snapshot.readyURL.absoluteString, monospaced: true)
                case .degraded(let reason):
                    KeyValueRow(label: "降级原因", value: reason.displayLabel)
                }
                FreshnessLabel(evidence: projection.evidence, requiredSources: [.healthProbe])
            } else {
                Text("尚未读取健康证据。")
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
        }
    }

    private var configurationTab: some View {
        InstanceConfigurationForm(instance: instance, viewModel: detail)
    }

    private var dataSafetyTab: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            statusSection("隔离与权限") {
                KeyValueRow(label: "DSH_HOME", value: instance.dshHome.rawValue, monospaced: true)
                KeyValueRow(label: "DSH_AGENTS_HOME", value: instance.agentsHome.rawValue, monospaced: true)
                KeyValueRow(label: "Profile", value: instance.profileName)
                KeyValueRow(label: "锁所有权", value: "来源未提供", accessibilityValue: "锁证据来源未提供")
                KeyValueRow(label: "凭据权限", value: "内容永不显示；权限证据来源未提供")
                if instance.sharedRoots.isEmpty {
                    Label("未发现共享根警告", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(DesignTokens.Status.ready)
                } else {
                    ForEach(instance.sharedRoots, id: \.kind) { warning in
                        Label("\(warning.kind.rawValue)：\(warning.risk)", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(DesignTokens.Status.degraded)
                    }
                }
            }

            statusSection("升级兼容性") {
                if let prepared = detail.runtime?.release.prepared {
                    KeyValueRow(label: "兼容性", value: prepared.compatibility.isCompatible ? "通过" : "阻塞")
                    KeyValueRow(label: "需要备份", value: prepared.compatibility.requiresBackup ? "是" : "否")
                    KeyValueRow(label: "不可逆迁移", value: prepared.compatibility.hasIrreversibleMigrations ? "是" : "否")
                    ForEach(prepared.upgradeGuideEntries, id: \.title) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).font(DesignTokens.Typography.control)
                            Text(entry.summary)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(DesignTokens.Text.secondary)
                        }
                    }
                } else {
                    Text("没有已安装世代的兼容性报告。")
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }

            statusSection("备份保护记录") {
                if detail.backups.isEmpty {
                    Text("尚无备份。创建备份后才可预览恢复。")
                        .foregroundStyle(DesignTokens.Text.secondary)
                } else {
                    ForEach(detail.backups) { backup in
                        BackupProtectionRecordView(backup: backup,
                                                   restoreEligibility: backup.state == .complete ? "需要在恢复 Sheet 中重新验证" : "不可恢复")
                    }
                }
                HStack {
                    Button("创建备份") {
                        Task { await detail.createBackup(scope: Self.defaultBackupScope) }
                    }
                    if let backup = detail.backups.first(where: { $0.state == .complete }) {
                        Button("预览恢复…") { app.restoreBackup = backup }
                    }
                }
            }
        }
    }

    private func performPrimaryAction() async {
        switch detail.displayState {
        case .ready, .busy:
            await detail.openWeb()
        case .stopped:
            await detail.start()
        default:
            await detail.refresh()
        }
    }

    private func showLogs() {
        app.logs.instanceFilter = instance.id
        app.route = .logs
        Task { await app.select(.logs) }
    }

    private func showVersions() {
        app.versions.selectedInstanceID = instance.id
        app.route = .versions
        Task { await app.select(.versions) }
    }

    private static let defaultBackupScope: [BackupScope] = [
        .dshHome, .agentsHome, .profile, .sessions, .storages, .attachments,
        .credentials, .environment, .managerMetadata
    ]
}

private struct InstanceConfigurationForm: View {
    let instance: Instance
    @Bindable var viewModel: InstanceDetailViewModel
    @State private var displayName: String
    @State private var profileName: String
    @State private var useFixedPort: Bool
    @State private var portText: String
    @State private var autoStart: Bool
    @State private var validationMessage: String?

    init(instance: Instance, viewModel: InstanceDetailViewModel) {
        self.instance = instance
        self.viewModel = viewModel
        _displayName = State(initialValue: instance.displayName)
        _profileName = State(initialValue: instance.profileName)
        if case .fixed(let port) = instance.portPolicy {
            _useFixedPort = State(initialValue: true)
            _portText = State(initialValue: String(port))
        } else {
            _useFixedPort = State(initialValue: false)
            _portText = State(initialValue: "")
        }
        _autoStart = State(initialValue: instance.autoStart)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            SectionHeader("实例配置", subtitle: "多字段显式保存；路径与认证参数不可在此覆盖")
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                TextField("实例名称", text: $displayName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("实例名称")
                TextField("Profile", text: $profileName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Profile 名称")
                Toggle("使用固定端口", isOn: $useFixedPort)
                if useFixedPort {
                    TextField("端口", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                        .accessibilityLabel("固定端口")
                }
                Toggle("登录后自动启动实例", isOn: $autoStart)
                if let validationMessage {
                    Text(validationMessage)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Status.failed)
                }
                HStack {
                    Button("保存配置") {
                        Task { await save() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isBusy)
                    Button("恢复当前值") { reset() }
                }
            }
            .padding(DesignTokens.Spacing.sm)
            .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))

            SectionHeader("隔离路径与启动参数")
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                KeyValueRow(label: "DSH_HOME", value: instance.dshHome.rawValue, monospaced: true)
                KeyValueRow(label: "DSH_AGENTS_HOME", value: instance.agentsHome.rawValue, monospaced: true)
                KeyValueRow(label: "端口策略", value: instance.portPolicy.displayLabel)
                KeyValueRow(label: "允许的启动参数", value: instance.launchArguments.isEmpty ? "无" : instance.launchArguments.map(\.displayLabel).joined(separator: "、"))
                Text("host、port、profile、认证与破坏性参数不能通过启动参数覆盖。")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
        }
    }

    private func save() async {
        do {
            try InstanceProfilePolicy.validate(profileName)
            guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                validationMessage = "实例名称不能为空。"
                return
            }
            let policy: PortPolicy
            if useFixedPort {
                guard let port = UInt16(portText), port > 0 else {
                    validationMessage = "固定端口必须是 1–65535。"
                    return
                }
                policy = .fixed(port: port)
            } else {
                policy = .automatic
            }
            validationMessage = nil
            await viewModel.apply(InstancePatch(displayName: displayName,
                                                profileName: profileName,
                                                portPolicy: policy,
                                                autoStart: autoStart))
        } catch {
            validationMessage = UIError(error, operation: "验证实例配置").problem
        }
    }

    private func reset() {
        displayName = instance.displayName
        profileName = instance.profileName
        if case .fixed(let port) = instance.portPolicy {
            useFixedPort = true
            portText = String(port)
        } else {
            useFixedPort = false
            portText = ""
        }
        autoStart = instance.autoStart
        validationMessage = nil
    }
}

private extension ProcessLiveness {
    var displayLabel: String {
        switch self {
        case .stopped(let reason): return reason.map { "已停止（\($0.rawValue)）" } ?? "已停止"
        case .starting: return "启动中"
        case .running: return "运行中"
        case .stopping: return "停止中"
        case .exited(let exit): return "已退出（\(exit.kind.rawValue)）"
        case .unknown: return "状态未确认"
        }
    }
}

private extension APICapability {
    var displayLabel: String {
        switch self {
        case .unknown: return "未知"
        case .notProbed: return "未探测"
        case .available: return "可用"
        case .unavailable(let reason): return "不可用：\(reason)"
        }
    }
}

private extension DegradationReason {
    var displayLabel: String {
        switch self {
        case .authentication(let reason), .apiCapability(let reason), .plugin(let reason),
             .nativeComponent(let reason), .healthEvidenceUnavailable(let reason):
            return reason
        }
    }
}

private extension PortPolicy {
    var displayLabel: String {
        switch self {
        case .automatic: return "自动"
        case .fixed(let port): return "固定 \(port)"
        }
    }
}

private extension AllowedLaunchArgument {
    var displayLabel: String {
        switch self {
        case .trustedHost(let literal): return "--trusted-host=\(literal)"
        }
    }
}
