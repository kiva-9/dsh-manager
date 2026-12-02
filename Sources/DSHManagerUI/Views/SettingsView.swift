import DSHManagerCore
import SwiftUI

public struct SettingsView: View {
    @Bindable var app: AppViewModel
    @State private var fixedPortText = ""

    public init(app: AppViewModel) {
        self.app = app
    }

    private var model: SettingsViewModel { app.settings }
    private var settings: Binding<ManagerSettings> { $app.settings.settings }

    public var body: some View {
        VStack(spacing: 0) {
            PageToolbar(model: app,
                        primaryTitle: "保存更改",
                        primaryAction: { Task { await model.save() } },
                        primaryDisabledReason: model.hasChanges ? nil : "没有未保存更改",
                        showsPrimaryAction: model.hasChanges)
            Divider()
            if case .failed(let error) = model.loadState {
                ErrorBanner(error: error) { Task { await model.load() } }
                    .padding(DesignTokens.Spacing.xl)
            } else if case .degraded(let error) = model.loadState {
                ErrorBanner(error: error) { Task { await model.load() } }
                    .padding(DesignTokens.Spacing.xl)
            }
            if case .failed(let error) = model.saveState {
                ErrorBanner(error: error) { Task { await model.save() } }
                    .padding(.horizontal, DesignTokens.Spacing.xl)
            }
            if let savedAt = model.lastSavedAt {
                Label("已保存于 \(AccessibilityFormats.date(savedAt))", systemImage: "checkmark.circle.fill")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Status.ready)
                    .padding(.horizontal, DesignTokens.Spacing.xl)
                    .padding(.top, DesignTokens.Spacing.xs)
            }
            settingsForm
        }
        .background(DesignTokens.Surface.canvas)
        .task { await model.load() }
        .onChange(of: model.settings.defaultPortPolicy) { _, policy in
            if case .fixed(let port) = policy { fixedPortText = String(port) }
        }
    }

    private var settingsForm: some View {
        Form {
            if visible(["通用", "外观", "启动", "通知", "appearance"]) {
                Section("通用") {
                    Picker("外观", selection: settings.appearance) {
                        Text("跟随系统").tag(ManagerAppearance.system)
                        Text("浅色").tag(ManagerAppearance.light)
                        Text("深色").tag(ManagerAppearance.dark)
                    }
                    Toggle("登录时打开 Manager", isOn: settings.openManagerAtLogin)
                        .onChange(of: model.settings.openManagerAtLogin) { _, enabled in
                            Task { await model.setLaunchAtLogin(enabled: enabled) }
                        }
                    if let status = model.launchAtLoginStatus {
                        Text("SMAppService：\(Self.launchStatusLabel(status))")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Text.secondary)
                    }
                    Toggle("允许 Manager 通知", isOn: settings.notificationsEnabled)
                }
            }

            if visible(["实例", "路径", "端口", "自启", "停止"]) {
                Section("实例与自启") {
                    TextField("默认 DSH_HOME", text: settings.defaultDSHHome)
                    TextField("默认 DSH_AGENTS_HOME", text: settings.defaultAgentsHome)
                    Picker("默认端口策略", selection: fixedPortBinding) {
                        Text("自动").tag(false)
                        Text("固定端口").tag(true)
                    }
                    if fixedPortBinding.wrappedValue {
                        TextField("端口", text: $fixedPortText)
                            .frame(width: 120)
                            .onChange(of: fixedPortText) { _, value in
                                if let port = UInt16(value) { settings.defaultPortPolicy.wrappedValue = .fixed(port: port) }
                            }
                    }
                    Toggle("新实例默认自启", isOn: settings.autoStartNewInstances)
                    Picker("停止策略", selection: settings.stopStrategy) {
                        Text("仅优雅停止").tag(ManagerStopStrategy.gracefulOnly)
                        Text("超时前询问强制停止").tag(ManagerStopStrategy.askBeforeForce)
                    }
                }
            }

            if visible(["更新", "Registry", "后台安装", "Manager"]) {
                Section("DSH 运行时更新") {
                    TextField("DSH Registry 来源", text: settings.registrySource)
                    Toggle("自动检查 DSH 更新", isOn: settings.automaticUpdateChecks)
                    Toggle("后台安装至 READY", isOn: settings.backgroundInstallToReady)
                    HStack {
                        Button("检查 DSH Registry") { Task { await model.checkRegistry() } }
                        if let checkedAt = model.registryCheckedAt {
                            Text("检查于 \(AccessibilityFormats.date(checkedAt))")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(DesignTokens.Text.secondary)
                        }
                    }
                    if !model.registryChannels.isEmpty {
                        ForEach(model.registryChannels) { channel in
                            Text("\(channel.name) → \(channel.resolvedVersion.description) · \(AccessibilityFormats.date(channel.resolvedAt))")
                                .font(DesignTokens.Typography.caption)
                        }
                    }
                }

                Section("Manager 更新") {
                    HStack {
                        Button("检查 Manager 更新") { Task { await model.checkManagerUpdate() } }
                            .disabled(model.managerUpdateState == .checking)
                        if let checkedAt = model.managerUpdateCheckedAt {
                            Text("检查于 \(AccessibilityFormats.date(checkedAt))")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(DesignTokens.Text.secondary)
                        }
                    }
                    managerUpdateStatus
                    Text("Manager 更新只替换 DSH Manager.app，不修改 DSH 运行时、实例数据、Profile 或凭据。")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }

            if visible(["存储", "备份", "缓存", "保留", "共享"]) {
                Section("存储与备份") {
                    TextField("缓存位置", text: settings.cacheDirectory)
                    Stepper("最少备份数：\(settings.minimumBackupCount.wrappedValue)",
                            value: settings.minimumBackupCount, in: 0...100)
                    if let maximum = settings.maximumBackupCount.wrappedValue {
                        Stepper("最多备份数：\(maximum)", value: maximumBackupBinding,
                                in: settings.minimumBackupCount.wrappedValue...1_000)
                    } else {
                        Button("设置最多备份数") {
                            settings.maximumBackupCount.wrappedValue = max(settings.minimumBackupCount.wrappedValue + 1, 10)
                        }
                    }
                    Toggle("默认纳入共享 Agent 根", isOn: settings.backupIncludesSharedAgentsHome)
                }
            }

            if visible(["日志", "诊断", "脱敏", "缓冲", "保留"]) {
                Section("日志与诊断") {
                    Stepper("日志保留天数：\(settings.logRetentionDays.wrappedValue)",
                            value: settings.logRetentionDays, in: 1...365)
                    Stepper("实时缓冲上限：\(settings.liveLogBufferLimit.wrappedValue)",
                            value: settings.liveLogBufferLimit, in: 100...20_000, step: 100)
                    Toggle("诊断默认脱敏", isOn: settings.redactDiagnosticsByDefault)
                    Button("导出脱敏诊断") { Task { _ = await model.exportDiagnostics() } }
                }
            }

            if visible(["隐私", "遥测", "凭据", "Keychain"]) {
                Section("隐私") {
                    Text("Manager 在本地处理实例、日志与诊断；默认不收集遥测。")
                        .font(DesignTokens.Typography.secondary)
                    Toggle("允许匿名遥测", isOn: settings.telemetryEnabled)
                    Text("凭据由 Keychain 保存；界面、日志与诊断包不显示凭据内容。")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }

            if visible(["高级", "重置", "锁", "路径"]) {
                Section("高级") {
                    Text("锁诊断与 generation 清理通过维护页执行；不提供一键删除用户数据。")
                        .font(DesignTokens.Typography.secondary)
                    Button("恢复安全默认值") { model.restoreDefaults() }
                        .disabled(!model.hasChanges)
                }
            }

            if visible(["关于", "版本", "构建", "架构"]) {
                Section("关于") {
                    KeyValueRow(label: "Manager 版本", value: model.managerVersion.version ?? "未提供")
                    KeyValueRow(label: "构建", value: model.managerVersion.build ?? "未提供")
                    KeyValueRow(label: "架构", value: model.managerVersion.architecture ?? "未提供")
                    KeyValueRow(label: "版本来源", value: model.managerVersion.source)
                    Text("DSH Manager 是第三方本地管理工具，与 DeepSeek 无隶属或背书关系。")
                        .font(DesignTokens.Typography.secondary)
                    Link("DSH 官方仓库", destination: URL(string: "https://github.com/deepseek-ai/deepseek-harness")!)
                }
            }

            if !model.validationMessages.isEmpty {
                Section("需要修正") {
                    ForEach(model.validationMessages, id: \.self) { message in
                        Text(message).foregroundStyle(DesignTokens.Status.failed)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .searchable(text: $app.settings.searchText, prompt: "搜索设置项")
    }

    @ViewBuilder
    private var managerUpdateStatus: some View {
        switch model.managerUpdateState {
        case .idle:
            Text("尚未检查 Manager 更新。")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(DesignTokens.Text.secondary)
        case .checking:
            ProgressView("正在检查 Manager 更新…")
        case .upToDate:
            Label("当前 Manager 已是最新版本。", systemImage: "checkmark.circle.fill")
                .foregroundStyle(DesignTokens.Status.ready)
        case .available(let release):
            VStack(alignment: .leading, spacing: 8) {
                Text("可用版本 \(release.version.description)")
                    .font(.headline)
                Text(release.releaseNotes.isEmpty ? "发布说明未提供。" : release.releaseNotes)
                    .font(DesignTokens.Typography.secondary)
                    .textSelection(.enabled)
                Text("SHA-256 \(release.sha256.prefix(12))… · \(Self.byteCount(release.sizeBytes))")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
                Button("下载 Manager 更新") { Task { await model.downloadManagerUpdate() } }
            }
        case .downloading(let release):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView("正在下载 \(release.version.description)…")
                Text("更新包会在安装前验证 SHA-256。")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
        case .ready(let staged):
            VStack(alignment: .leading, spacing: 8) {
                Label("更新包已验证，可以安装。", systemImage: "seal.fill")
                    .foregroundStyle(DesignTokens.Status.ready)
                Text("目标版本 \(staged.release.version.description) · \(Self.byteCount(staged.release.sizeBytes))")
                    .font(DesignTokens.Typography.caption)
                Button("安装并重新启动 Manager") { Task { await model.installManagerUpdate() } }
            }
        case .installing(let release):
            ProgressView("正在安装 \(release.version.description)…")
        case .installed(let result):
            VStack(alignment: .leading, spacing: 8) {
                Label("Manager 更新已安装。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(DesignTokens.Status.ready)
                Text("正在重新启动 \(result.appURL.lastPathComponent)。")
                    .font(DesignTokens.Typography.secondary)
            }
        case .failed(let error):
            VStack(alignment: .leading, spacing: 8) {
                Label(error.message, systemImage: "exclamationmark.octagon.fill")
                    .foregroundStyle(DesignTokens.Status.failed)
                if error.isRetryable {
                    Button("重试检查") { Task { await model.checkManagerUpdate() } }
                }
            }
        }
    }

    private static func byteCount(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private var maximumBackupBinding: Binding<Int> {
        Binding(get: { settings.maximumBackupCount.wrappedValue ?? max(10, settings.minimumBackupCount.wrappedValue + 1) },
                set: { settings.maximumBackupCount.wrappedValue = $0 })
    }

    private var fixedPortBinding: Binding<Bool> {
        Binding(get: {
            if case .fixed = model.settings.defaultPortPolicy { return true }
            return false
        }, set: { useFixed in
            if useFixed {
                settings.defaultPortPolicy.wrappedValue = .fixed(port: UInt16(fixedPortText) ?? 0)
            } else {
                settings.defaultPortPolicy.wrappedValue = .automatic
            }
        })
    }

    private func visible(_ keywords: [String]) -> Bool {
        guard !model.searchText.isEmpty else { return true }
        let query = model.searchText.lowercased()
        return keywords.contains { $0.lowercased().contains(query) }
    }

    private static func launchStatusLabel(_ status: LaunchAtLoginStatus) -> String {
        switch status {
        case .enabled: return "已启用"
        case .disabled: return "已关闭"
        case .requiresApproval: return "需要系统设置批准"
        case .unsupported: return "不支持"
        }
    }
}
