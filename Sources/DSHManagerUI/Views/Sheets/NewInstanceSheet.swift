import DSHManagerCore
import SwiftUI

/// Keeps an exact release preview tied to the picker choice and its most recent lookup.
package struct NewInstanceReleaseSelection {
    package var channelID: String? {
        didSet { if channelID != oldValue { invalidate() } }
    }
    package private(set) var candidate: RegistryCandidate?
    package private(set) var node: NodeRelease?
    private var requestID = UUID()

    package init() {}

    @discardableResult package mutating func invalidate() -> UUID {
        candidate = nil
        node = nil
        requestID = UUID()
        return requestID
    }

    package func isCurrent(_ request: UUID, channel: ChannelDescriptor) -> Bool {
        requestID == request && channelID == channel.id
    }

    @discardableResult package mutating func accept(_ candidate: RegistryCandidate, node: NodeRelease,
                                                    request: UUID, channel: ChannelDescriptor) -> Bool {
        guard isCurrent(request, channel: channel), candidate.channel == .npmDistTag(name: channel.name) else { return false }
        self.candidate = candidate
        self.node = node
        return true
    }
}

struct NewInstanceSheet: View {
    @Bindable var app: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var displayName = "新实例"
    @State private var profileName = "managed"
    @State private var useFixedPort = false
    @State private var portText = ""
    @State private var autoStart = false
    @State private var channels: [ChannelDescriptor] = []
    @State private var selection = NewInstanceReleaseSelection()
    private var candidate: RegistryCandidate? { selection.candidate }
    private var nodeRelease: NodeRelease? { selection.node }
    @State private var loadState: UILoadState = .idle
    @State private var isCreating = false
    @State private var validationMessage: String?

    private var services: ManagerServices { app.services }
    private var selectedChannel: ChannelDescriptor? { channels.first { $0.id == selection.channelID } }
    private var packageName: String? { services.registryPackageName }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text("新建隔离实例")
                    .font(DesignTokens.Typography.pageTitle)
                Text("官方 npm 包是唯一 DSH 来源；渠道与精确版本均在运行时解析。")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }

            if loadState == .loading {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 Registry 渠道…")
                        .font(DesignTokens.Typography.secondary)
                }
            }
            if case .failed(let error) = loadState {
                ErrorBanner(error: error) { Task { await loadChannels() } }
            }
            if case .degraded(let error) = loadState {
                ErrorBanner(error: error) { Task { await loadChannels() } }
            }

            form.disabled(isCreating)
            channelSection.disabled(isCreating)
            resolutionPreview

            if let validationMessage {
                Text(validationMessage)
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Status.failed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCreating)
                Button("解析并安装实例") {
                    Task { await create() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCreate || isCreating)
                .accessibilityLabel(canCreate ? "解析并安装实例" : "解析并安装实例不可用，需要有效表单、动态渠道与精确版本预览")
            }
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(width: 640, height: 720)
        .background(DesignTokens.Surface.elevated)
        .task { await loadChannels() }
        .task(id: selection.channelID) { await resolveSelectedChannel() }
        .interactiveDismissDisabled(isCreating)
        .accessibilityElement(children: .contain)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            SectionHeader("实例配置")
            TextField("实例名称", text: $displayName)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("实例名称")
            TextField("Profile", text: $profileName)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Profile 名称")
            Text("实例数据目录")
                .font(DesignTokens.Typography.secondary)
            Text("创建后可在实例详情查看实际路径")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
            Text("Manager 会为每个实例创建独立 DSH_HOME 与 DSH_AGENTS_HOME，不与官方 Desktop 共享。")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
            Toggle("使用固定端口", isOn: $useFixedPort)
            if useFixedPort {
                TextField("端口", text: $portText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .accessibilityLabel("固定端口")
            }
            Toggle("登录后自动启动实例", isOn: $autoStart)
        }
    }

    private var channelSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            SectionHeader("动态渠道", subtitle: packageName == nil ? "Registry 包名来源未注入" : "渠道列表来自 Registry dist-tags")
            if channels.isEmpty {
                Text("尚未解析渠道。")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
            } else {
                Picker("渠道", selection: Binding(get: { selection.channelID }, set: { value in
                    validationMessage = nil
                    selection.channelID = value
                })) {
                    ForEach(channels) { channel in
                        Text("\(channel.name) → \(channel.resolvedVersion.description)").tag(Optional(channel.id))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                Button("重新解析精确版本") {
                    selection.invalidate()
                    Task { await resolveSelectedChannel() }
                }
                .disabled(selectedChannel == nil || loadState == .loading)
            }
        }
    }

    @ViewBuilder
    private var resolutionPreview: some View {
        if let candidate {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                SectionHeader("精确版本预览")
                KeyValueRow(label: "精确版本", value: candidate.version.description, monospaced: true)
                KeyValueRow(label: "Node 要求", value: candidate.engines.nodeRange, monospaced: true)
                KeyValueRow(label: "平台", value: "\(candidate.platform.os) · \(candidate.platform.architectures.joined(separator: ","))")
                KeyValueRow(label: "SRI", value: candidate.registry.integrity, monospaced: true)
                KeyValueRow(label: "解析时间", value: AccessibilityFormats.date(candidate.resolvedAt))
                if let nodeRelease {
                    KeyValueRow(label: "选定 Node", value: nodeRelease.version.description, monospaced: true)
                    KeyValueRow(label: "Node SHA-256", value: nodeRelease.sha256, monospaced: true)
                }
                if candidate.version.isPrerelease {
                    Label("预发布版本", systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Status.degraded)
                }
            }
            .padding(DesignTokens.Spacing.sm)
            .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
        }
    }

    private var canCreate: Bool {
        guard let channel = selectedChannel, candidate?.channel == .npmDistTag(name: channel.name),
              nodeRelease != nil, !isCreating, loadState == .loaded else { return false }
        return Self.validate(displayName: displayName, profileName: profileName, useFixedPort: useFixedPort, portText: portText) == nil
    }

    private func loadChannels() async {
        guard let packageName else {
            loadState = .failed(UIError(code: "registry.package_unavailable",
                                        problem: "Registry 包名来源未注入。",
                                        impact: "无法枚举动态渠道或解析精确版本。",
                                        nextStep: "在组合根注入官方 Registry 包名。",
                                        isRetryable: false))
            return
        }
        loadState = .loading
        do {
            channels = try await services.registry.availableChannels(packageName: packageName, forceRefresh: true)
            if selection.channelID == nil || !channels.contains(where: { $0.id == selection.channelID }) {
                selection.channelID = channels.first?.id
            }
            loadState = .loaded
        } catch {
            loadState = .failed(UIError(error, operation: "读取 Registry 渠道"))
        }
    }

    private func resolveSelectedChannel() async {
        guard let channel = selectedChannel, let packageName else { return }
        let request = selection.invalidate()
        loadState = .loading
        do {
            let resolved = try await services.registry.resolve(.npmDistTag(name: channel.name),
                                                                packageName: packageName,
                                                                forceRefresh: true)
            let node = try await services.nodes.selectNode(for: resolved.engines, policy: .latestCompatible)
            guard !Task.isCancelled, selection.accept(resolved, node: node, request: request, channel: channel) else { return }
            loadState = .loaded
        } catch {
            guard selection.isCurrent(request, channel: channel), !Task.isCancelled else { return }
            loadState = .failed(UIError(error, operation: "解析精确版本与 Node"))
        }
    }

    private func create() async {
        validationMessage = Self.validate(displayName: displayName,
                                          profileName: profileName,
                                          useFixedPort: useFixedPort,
                                          portText: portText)
        guard canCreate, let candidate, let nodeRelease else { return }
        isCreating = true
        defer { isCreating = false }
        do {
            let node = try await services.nodes.ensureInstalled(nodeRelease)
            let portPolicy: PortPolicy = useFixedPort ? .fixed(port: UInt16(portText)!) : .automatic
            let draft = InstanceDraft(displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                                      profileName: profileName.trimmingCharacters(in: .whitespacesAndNewlines),
                                      dshHome: AbsolutePath(Self.defaultHome("dsh-home"))!,
                                      agentsHome: AbsolutePath(Self.defaultHome("agents-home"))!,
                                      portPolicy: portPolicy,
                                      launchArguments: [],
                                      autoStart: autoStart,
                                      desiredChannel: candidate.channel)
            if await app.createInstance(draft: draft, candidate: candidate, node: node) != nil {
                dismiss()
            } else {
                validationMessage = app.globalMessage
            }
        } catch {
            validationMessage = UIError(error, operation: "安装 Node 或创建实例").problem
        }
    }

    private static func validate(displayName: String,
                                 profileName: String,
                                 useFixedPort: Bool,
                                 portText: String) -> String? {
        if displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "实例名称不能为空。" }
        do { try InstanceProfilePolicy.validate(profileName) } catch { return UIError(error, operation: "验证 Profile").problem }
        if useFixedPort, UInt16(portText).map({ $0 > 0 }) != true { return "固定端口必须是 1–65535。" }
        return nil
    }

    private static func defaultHome(_ component: String) -> String {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DSHManager/instances", isDirectory: true)
        return root.appendingPathComponent("new-instance/\(component)", isDirectory: true).path
    }
}
