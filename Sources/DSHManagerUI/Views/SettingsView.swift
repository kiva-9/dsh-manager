import SwiftUI

public struct SettingsView: View {
    let state: SettingsState
    let canRestore: Bool
    let canInstallManagerUpdate: Bool
    let perform: @MainActor (ManagerAction) -> Void

    public init(state: SettingsState, canRestore: Bool, canInstallManagerUpdate: Bool,
                perform: @escaping @MainActor (ManagerAction) -> Void) {
        self.state = state
        self.canRestore = canRestore
        self.canInstallManagerUpdate = canInstallManagerUpdate
        self.perform = perform
    }

    public var body: some View {
        Form {
            Section("DSH") {
                LabeledContent("更新渠道") {
                    ChannelPicker(selection: state.channel, channels: state.channels) { perform(.chooseChannel($0)) }
                }
                Stepper(value: binding(state.historyLimit) { perform(.historyLimit($0)) }, in: 0...20) {
                    LabeledContent("保留历史版本", value: "\(state.historyLimit) 个")
                }
                if canRestore {
                    LabeledContent("数据备份") {
                        Button("恢复备份…") { perform(.showWindow(.recovery)) }
                    }
                }
            }
            .disabled(state.busy)

            Section("启动") {
                Toggle("登录时启动 DSH Manager", isOn: binding(loginEnabled) { perform(.launchAtLogin($0)) })
                    .disabled(state.busy || state.launchStatus == .unsupported)
                if state.launchStatus == .requiresApproval {
                    LabeledContent("请在系统设置中批准") {
                        Button("打开登录项") { perform(.loginItems) }
                    }
                }
                Toggle("Manager 启动时运行 DSH", isOn: binding(state.autoStart) { perform(.autoStart($0)) })
                    .disabled(state.busy)
            }

            Section("DSH Manager") {
                LabeledContent("当前版本", value: state.managerVersion ?? "未知")
                LabeledContent("应用更新") { managerUpdateAction }
                    .disabled(state.busy)
                if let notificationStatus = state.notificationStatus {
                    Text(notificationStatus).font(.callout).foregroundStyle(.secondary)
                } else {
                    LabeledContent("DSH 更新提醒") {
                        Button("允许通知…") { perform(.requestNotifications) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var loginEnabled: Bool {
        state.launchStatus == .enabled || state.launchStatus == .requiresApproval
    }

    @ViewBuilder private var managerUpdateAction: some View {
        switch state.managerUpdate {
        case .unchecked:
            Button("检查 Manager 更新") { perform(.checkManagerUpdate) }
        case .current:
            Text("已是最新版本").foregroundStyle(.secondary)
            Button("再检查") { perform(.checkManagerUpdate) }
        case .available(let version):
            Button("下载 \(version)") { perform(.downloadManagerUpdate) }
        case .ready(let version):
            VStack(alignment: .trailing, spacing: 6) {
                Button("安装 \(version) 并重新打开…") { perform(.installManagerUpdate) }
                    .disabled(!canInstallManagerUpdate)
                if !canInstallManagerUpdate {
                    Text("请在菜单栏停止 DSH 后安装。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .working(let text):
            ActivityLine(text: text)
        case .failed:
            Button("重新检查") { perform(.checkManagerUpdate) }
        }
    }

    private func binding<Value: Sendable>(_ current: Value, set: @escaping @MainActor (Value) -> Void) -> Binding<Value> {
        Binding(get: { current }, set: { set($0) })
    }
}
