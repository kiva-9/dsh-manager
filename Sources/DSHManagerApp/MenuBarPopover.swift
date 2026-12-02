import DSHManagerCore
import SwiftUI

public struct StatusBarPopover: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedAction: Int?

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("DSH Manager").font(.headline)
                    overallStatus
                    FreshnessLabel(date: model.snapshot.observedAt, stale: model.snapshot.hasError)
                }
                Spacer()
                Button("打开管理窗口") { openManager() }
                    .focused($focusedAction, equals: 0)
            }
            Divider().padding(.vertical, 12)
            if model.isLoading {
                VStack(spacing: 12) {
                    ProgressView("正在读取状态…")
                    RoundedRectangle(cornerRadius: 6).fill(AppVisualLanguage.border.opacity(0.4)).frame(height: 44)
                    RoundedRectangle(cornerRadius: 6).fill(AppVisualLanguage.border.opacity(0.4)).frame(height: 44)
                }.padding(.vertical, 20).frame(maxWidth: .infinity)
            } else if model.snapshot.rows.isEmpty {
                ContentUnavailableView("尚未管理实例", systemImage: "list.bullet.rectangle",
                                       description: Text("打开管理窗口创建隔离实例。"))
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(model.snapshot.rows.prefix(5).enumerated()), id: \.element.id) { offset, row in instanceRow(row, focus: 4 + offset) }
                    }
                }.frame(maxHeight: 320)
            }
            if let message = model.lastActionMessage {
                Divider()
                Text(message).font(.caption).foregroundStyle(AppVisualLanguage.secondaryText)
                    .lineLimit(4).padding(.vertical, 10).accessibilityLabel(message)
            }
            Divider()
            HStack(spacing: 12) {
                Menu {
                    Button("检查可用版本") { Task { await model.checkUpdates() } }
                    Button("导出脱敏诊断") { Task { await model.exportDiagnostics(instanceID: nil) } }
                    Button("设置…") { openSettings() }.keyboardShortcut(",")
                } label: { Image(systemName: "ellipsis.circle") }
                    .focused($focusedAction, equals: 1)
                    .accessibilityLabel("全局操作")
                Spacer()
                Button("设置…") { openSettings() }.focused($focusedAction, equals: 2)
                Button("退出…") { NSApp.terminate(nil) }.focused($focusedAction, equals: 3)
            }.padding(.top, 10)
        }
        .padding(16)
        .frame(width: 360)
        .background(AppVisualLanguage.elevated)
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            let maximum = 3 + min(model.snapshot.rows.count, 5)
            focusedAction = min(maximum, max(0, (focusedAction ?? 0) + (press.key == .downArrow ? 1 : -1)))
            return .handled
        }
    }

    private var overallStatus: some View {
        HStack(spacing: 6) {
            if !model.recoveryCompleted {
                StatusBadge(state: .recovering(.manualIntervention("recovery_pending")))
            } else if model.snapshot.hasError {
                StatusBadge(state: .unconfirmed("snapshot_unavailable"))
            } else if model.snapshot.rows.isEmpty {
                StatusBadge(state: .stopped)
            } else if model.snapshot.rows.allSatisfy({ if case .ready = $0.state { true } else { false } }) {
                StatusBadge(state: .ready)
            } else {
                StatusBadge(state: .degraded(.healthEvidenceUnavailable("attention_required")))
            }
        }
    }

    private func instanceRow(_ row: AppSnapshot.Row, focus: Int) -> some View {
        HStack(spacing: 10) {
            Button { openManager(select: row.id) } label: {
                HStack(spacing: 8) {
                    StatusBadge(state: row.state)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.instance.displayName).lineLimit(1)
                        Text("\(row.exactVersion ?? "尚未安装") · 任务未确认")
                            .font(.caption.monospacedDigit()).foregroundStyle(AppVisualLanguage.secondaryText)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).focused($focusedAction, equals: focus)
            Menu {
                Button("启动") { Task { await model.start(instanceID: row.id) } }
                Button("停止…") { openManager(select: row.id) }
                Button("打开 Web") { Task { await model.openWeb(instanceID: row.id) } }
                Button("查看实例") { openManager(select: row.id) }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("\(row.instance.displayName) 的操作")
        }.padding(.vertical, 6)
    }

    private func openManager(select id: InstanceID? = nil) {
        if let id { UserDefaults.standard.set(id.rawValue, forKey: "manager.selectedInstanceID") }
        openWindow(id: "manager")
        NSApp.activate(ignoringOtherApps: true)
        dismiss()
    }
    private func openSettings() {
        openSettingsAction()
        NSApp.activate(ignoringOtherApps: true)
        dismiss()
    }
    @Environment(\.openSettings) private var openSettingsAction
}

public struct SettingsForm: View {
    @Bindable var model: AppModel
    let openSettings: () -> Void
    @AppStorage("manager.notificationsEnabled") private var notificationsEnabled = false
    @AppStorage("manager.appearance") private var appearance = "system"

    public init(model: AppModel, openSettings: @escaping () -> Void = {}) {
        self.model = model
        self.openSettings = openSettings
    }
    public var body: some View {
        Form {
            Section("通用") {
                Picker("外观", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                Toggle("启用操作通知", isOn: $notificationsEnabled)
                Text("安全且可逆的外观与通知开关会立即应用。")
                    .font(.caption).foregroundStyle(AppVisualLanguage.secondaryText)
            }
            Section("实例与自启") {
                Text("开机自启由系统设置中的登录项管理；运行中实例采用显式停止策略。")
            }
            Section("更新") {
                Text("DSH 渠道与精确版本均来自运行时 Registry 解析。")
                Text("Manager 不提供自更新；新版本由用户手动替换 .app。")
            }
            Section("隐私") {
                Text("所有管理操作均在本机处理，默认不收集遥测。")
                Text("凭据内容不会显示在状态、日志或诊断中。")
            }
            Section("关于") {
                LabeledContent("Manager 版本", value: Self.managerVersion)
                LabeledContent("构建", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "尚未注入")
                LabeledContent("架构", value: "arm64")
                Text("DSH Manager 是第三方本地管理工具，与 DeepSeek 无隶属或背书关系。")
                Button("在独立设置窗口中打开") { openSettings() }
            }
        }.formStyle(.grouped).frame(maxWidth: 720)
    }
    private static var managerVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "尚未注入"
    }
}
