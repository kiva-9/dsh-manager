import DSHManagerCore
import SwiftUI

struct VersionLineageView: View {
    @Bindable var app: AppViewModel

    private var model: VersionLineageViewModel { app.versions }

    var body: some View {
        VStack(spacing: 0) {
            PageToolbar(model: app,
                        primaryTitle: "检查可用版本",
                        primaryAction: { Task { await model.checkChannels(forceRefresh: true) } },
                        primaryDisabledReason: model.packageName == nil ? "Registry 包名来源未注入" : (model.isBusy ? "正在解析或安装" : nil),
                        showsInspectorToggle: false)
            Divider()
            HSplitView {
                sidebar
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 420)
                detail
                    .frame(minWidth: 560, idealWidth: 820, maxWidth: .infinity)
            }
        }
        .background(DesignTokens.Surface.canvas)
        .task { await model.load(instanceID: model.selectedInstanceID) }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                SectionHeader("实例")
                if model.instances.isEmpty {
                    Text("尚无实例。先新建隔离实例。")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(DesignTokens.Text.secondary)
                } else {
                    Picker("实例", selection: $app.versions.selectedInstanceID) {
                        ForEach(model.instances) { instance in
                            Text(instance.displayName).tag(Optional(instance.id))
                        }
                    }
                    .disabled(model.isBusy)
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .onChange(of: model.selectedInstanceID) { _, id in
                        Task { await model.load(instanceID: id) }
                    }
                }

                if case .failed(let error) = model.operationState {
                    ErrorBanner(error: error) { Task { await model.checkChannels(forceRefresh: true) } }
                }
                if case .degraded(let error) = model.loadState {
                    ErrorBanner(error: error) { Task { await model.load(instanceID: model.selectedInstanceID) } }
                }

                SectionHeader("Registry 返回的渠道", subtitle: "渠道不是安装身份；版本均为当次解析结果")
                if model.channels.isEmpty {
                    Text(model.packageName == nil ? "Registry 包名来源不可用。" : "尚未解析渠道。")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(DesignTokens.Text.secondary)
                } else {
                    ForEach(model.channels) { channel in
                        Button {
                            model.selectedChannelID = channel.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(channel.name)
                                        .font(DesignTokens.Typography.control)
                                    Text(channel.resolvedVersion.description)
                                        .font(DesignTokens.Typography.technical)
                                    Text(AccessibilityFormats.date(channel.resolvedAt))
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(DesignTokens.Text.tertiary)
                                }
                                Spacer()
                                if channel.resolvedVersion.isPrerelease {
                                    Text("预发布")
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(DesignTokens.Status.degraded)
                                }
                            }
                            .padding(DesignTokens.Spacing.xs)
                            .background(model.selectedChannelID == channel.id ? DesignTokens.Surface.selected : Color.clear,
                                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isBusy)
                    }
                    HStack {
                        Button("重新解析") { Task { await model.resolveSelectedChannel(forceRefresh: true) } }
                        Button("准备安装") { Task { await model.prepareSelectedChannel() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.selectedChannel == nil || model.isBusy)
                    }
                }

                if let candidate = model.candidate {
                    candidatePreview(candidate)
                }

                if let transaction = model.preparedTransaction {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        SectionHeader("安装事务")
                        Text(transaction.phase.displayLabel)
                            .font(DesignTokens.Typography.control)
                        Text(transaction.target.candidate.version.description)
                            .font(DesignTokens.Typography.technical)
                        Text("自动安装只到 READY；激活需要显式确认未知任务风险。")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Text.secondary)
                        if model.isBusy {
                            ProgressView().controlSize(.small)
                        }
                        Button("激活此精确版本…") { requestPreparedActivation(transaction) }
                            .disabled(model.isBusy || !(["READY", "DEFERRED"].contains(transaction.phase.serializedName)))
                    }
                    .padding(DesignTokens.Spacing.sm)
                    .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
                }

                SectionHeader("历史精确版本", subtitle: "输入完整 semver；安装前强制重新解析")
                TextField("输入完整 semver（含预发布后缀）", text: $app.versions.historicalVersionText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("历史精确版本")
                    .disabled(model.isBusy)
                Button("解析历史版本") { Task { await model.resolveHistoricalVersion() } }
                    .disabled(model.historicalVersionText.isEmpty || model.isBusy)
                if let candidate = model.historicalCandidate {
                    candidatePreview(candidate)
                    Button("准备安装此精确版本") { Task { await model.prepareHistoricalVersion() } }
                        .disabled(model.selectedInstanceID == nil || model.isBusy)
                }
            }
            .padding(DesignTokens.Spacing.lg)
        }
        .background(DesignTokens.Surface.sidebar)
    }

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                if model.isLoading && model.nodes.isEmpty {
                    LoadingStateView(title: "正在读取 runtime lineage", rows: 5)
                } else if model.nodes.isEmpty {
                    EmptyStateView(symbol: "clock.arrow.circlepath",
                                   title: "尚未安装任何 DSH",
                                   message: "从 Registry 返回的渠道解析并准备第一个精确版本。")
                } else {
                    SectionHeader("Runtime lineage", subtitle: "按 activation 时间排列，不按 semver 排序")
                    RuntimeLineageView(nodes: model.nodes,
                                       selection: model.selectedNodeID,
                                       onSelect: { model.selectedNodeID = $0 })
                    if let node = model.selectedNode {
                        GenerationDetailView(app: app, node: node)
                            .id(node.id)
                    }
                }
            }
            .padding(DesignTokens.Spacing.xl)
        }
    }

    private func candidatePreview(_ candidate: RegistryCandidate) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text("精确版本 \(candidate.version.description)")
                .font(DesignTokens.Typography.technical)
                .textSelection(.enabled)
            KeyValueRow(label: "Node 要求", value: candidate.engines.nodeRange, monospaced: true)
            KeyValueRow(label: "平台", value: "\(candidate.platform.os) · \(candidate.platform.architectures.joined(separator: ","))")
            KeyValueRow(label: "SRI", value: candidate.registry.integrity, monospaced: true)
            KeyValueRow(label: "解析时间", value: AccessibilityFormats.date(candidate.resolvedAt))
            if candidate.version.isPrerelease {
                Label("预发布版本", systemImage: "exclamationmark.triangle.fill")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Status.degraded)
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
    }

    private func requestPreparedActivation(_ transaction: UpdateTransaction) {
        guard let instance = model.selectedInstance, transaction.instanceID == instance.id,
              let current = model.nodes.first(where: { $0.role == .current }) else { return }
        app.taskRiskRequest = TaskRiskRequest(
            kind: .activatePrepared(transaction.id),
            objectName: instance.displayName,
            currentVersion: current.exactVersion,
            targetVersion: transaction.target.candidate.version.description,
            impact: "激活会停止实例、创建备份、准备新数据世代并切换 activation。任务状态未知，可能中断 Agent 任务。")
    }
}
