import DSHManagerCore
import SwiftUI

public struct MenuPopover: View {
    let state: MenuState
    let perform: @MainActor (ManagerAction) -> Void

    public init(state: MenuState, perform: @escaping @MainActor (ManagerAction) -> Void) {
        self.state = state
        self.perform = perform
    }

    public var body: some View {
        VStack(spacing: 14) {
            heading
            if let notice = state.notice {
                NoticeBanner(text: notice) { perform(.dismissNotice) }
            }
            switch state.service {
            case .loading:
                ActivityLine(text: state.activity ?? "正在读取 DSH 状态")
            case .unavailable:
                primary("重试", icon: "arrow.clockwise", action: .retryStartup)
            case .migrationRequired:
                Text("选择要继续使用的数据，Manager 会保留原有目录。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                primary("选择现有数据", icon: "folder", action: .showWindow(.migration))
            case .notInstalled:
                installation
            default:
                installed
            }
            Divider()
            footer
        }
        .padding(DesignTokens.edge)
        .frame(width: DesignTokens.popoverWidth)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Image(systemName: ManagerMark.symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(DesignTokens.accent)
                .frame(width: 34, height: 34)
                .background(DesignTokens.inset, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("DSH Manager")
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let version = state.currentVersion {
                    Text(version)
                        .font(DesignTokens.version)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel("当前版本 \(version)")
                }
            }
            Spacer(minLength: 8)
            serviceBadge
        }
    }

    private var serviceBadge: some View {
        let running = state.service == .running
        let warning = [.attention, .unavailable, .migrationRequired].contains(state.service)
        let foreground = running ? DesignTokens.ready : warning ? DesignTokens.warning : DesignTokens.neutral
        let background = running ? DesignTokens.readyBackground : warning ? DesignTokens.warningBackground : DesignTokens.neutralBackground
        return Label(state.service.label, systemImage: warning ? "exclamationmark.circle.fill" : "circle.fill")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(background, in: Capsule())
            .fixedSize()
    }

    private var installation: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("选择官方 npm 渠道，安装后即可在浏览器中使用 DSH。")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Text("更新渠道").font(.callout)
                Spacer()
                ChannelPicker(selection: state.channel, channels: state.channels) { perform(.chooseChannel($0)) }
                    .disabled(state.activity != nil)
            }
            if let activity = state.activity {
                ActivityLine(text: activity)
            } else if state.latestVersion != nil {
                primary("安装 DSH", icon: "arrow.down.to.line", action: .install)
            } else {
                primary("检查可用版本", icon: "arrow.clockwise", action: .checkUpdates)
            }
        }
    }

    private var installed: some View {
        VStack(spacing: 10) {
            if state.recoveryPending {
                primary("恢复 DSH…", icon: "arrow.counterclockwise", action: .recoverDSH, disabled: state.activity != nil)
            } else if state.service == .stopped {
                primary("启动 DSH", icon: "play.fill", action: .start, disabled: state.activity != nil)
            } else {
                primary("打开 DSH", icon: "arrow.up.right", action: .open, disabled: state.service != .running)
            }
            if !state.recoveryPending && [.running, .attention].contains(state.service) {
                HStack(spacing: 8) {
                    actionButton("停止", icon: "stop", action: .stop)
                    actionButton("重启", icon: "arrow.clockwise", action: .restart)
                }
                .disabled(state.activity != nil)
            }
            if let activity = state.activity {
                ActivityLine(text: activity)
            }
            releaseCard
        }
    }

    private var releaseCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("最新版本")
                Spacer(minLength: 12)
                Text(state.latestVersion ?? "待检查")
                    .font(state.latestVersion == nil ? .callout : DesignTokens.version)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.callout.weight(.medium))
            HStack(spacing: 6) {
                Text("更新渠道")
                Text(state.channel).monospaced()
                Spacer(minLength: 0)
                if let message = releaseMessage { Text(message) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                switch state.release {
                case .prepared(let downgrade):
                    Button(downgrade ? "切换到此版本…" : "应用更新…") { perform(.applyUpdate) }
                case .available:
                    Button("准备更新") { perform(.prepareUpdate) }
                case .olderChannelVersion:
                    Button("准备此版本") { perform(.prepareUpdate) }
                default: EmptyView()
                }
                Spacer(minLength: 0)
                Button("检查更新") { perform(.checkUpdates) }
            }
            .font(.callout)
            .controlSize(.small)
            .disabled(state.activity != nil || [.checking, .preparing].contains(state.release) || state.recoveryPending)
        }
        .padding(11)
        .background(DesignTokens.inset, in: RoundedRectangle(cornerRadius: DesignTokens.insetRadius))
    }

    private var releaseMessage: String? {
        switch state.release {
        case .unchecked: nil
        case .checking: "正在检查"
        case .current: "已是当前渠道最新版"
        case .available: "有可用更新"
        case .preparing: "正在后台准备"
        case .prepared: "已准备好"
        case .olderChannelVersion: "低于当前版本"
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            footerButton("历史版本", icon: "clock.arrow.circlepath", window: .versions)
            footerButton("日志", icon: "text.alignleft", window: .logs)
            footerButton("设置", icon: "gearshape", window: .settings)
            Spacer(minLength: 4)
            Menu {
                Button("退出 DSH Manager") { perform(.quit) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 15))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("更多操作")
        }
        .font(.callout)
    }

    private func footerButton(_ title: String, icon: String, window: ManagerWindow) -> some View {
        Button { perform(.showWindow(window)) } label: {
            Label(title, systemImage: icon)
                .padding(.horizontal, 6)
                .frame(minHeight: 28)
        }
        .buttonStyle(.borderless)
        .tint(.primary)
    }

    private func primary(_ title: String, icon: String, action: ManagerAction, disabled: Bool = false) -> some View {
        Button { perform(action) } label: {
            Label(title, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity)
                .font(.body.weight(.semibold))
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(disabled)
    }

    private func actionButton(_ title: String, icon: String, action: ManagerAction) -> some View {
        Button { perform(action) } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}

private struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let tint: Color = colorScheme == .dark ? Color(red: 0.54, green: 0.71, blue: 0.90)
                                               : Color(red: 0.18, green: 0.36, blue: 0.55)
        let label: Color = colorScheme == .dark ? Color(red: 0.07, green: 0.08, blue: 0.10) : .white
        return configuration.label
            .frame(minHeight: 36)
            .foregroundStyle(enabled ? label : .secondary)
            .background(enabled ? tint.opacity(configuration.isPressed ? 0.80 : 1) : DesignTokens.inset,
                        in: RoundedRectangle(cornerRadius: 8))
    }
}
