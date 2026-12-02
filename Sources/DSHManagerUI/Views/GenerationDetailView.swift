import DSHManagerCore
import SwiftUI

struct GenerationDetailView: View {
    @Bindable var app: AppViewModel
    let node: LineageNode

    private var generation: RuntimeGeneration? { node.generation }
    private var isCurrent: Bool { node.role == .current }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                header
                if let issue = node.metadataIssue {
                    ErrorBanner(error: UIError(code: "generation.metadata_missing",
                                               problem: issue,
                                               impact: "完整性、来源与允许动作无法验证。",
                                               nextStep: "检查世代 manifest 后重新读取。",
                                               isRetryable: true)) {
                        Task { await app.versions.load(instanceID: app.versions.selectedInstanceID) }
                    }
                }

                section("身份与来源") {
                    KeyValueRow(label: "世代 ID", value: node.id.rawValue, monospaced: true)
                    KeyValueRow(label: "Activation", value: node.activationID?.rawValue ?? "尚未激活", monospaced: true)
                    KeyValueRow(label: "精确版本", value: node.exactVersion ?? "元数据缺失", monospaced: true)
                    KeyValueRow(label: "激活时间", value: node.activatedAt.map(AccessibilityFormats.date) ?? "尚未激活")
                    KeyValueRow(label: "创建时间", value: AccessibilityFormats.date(node.createdAt))
                    KeyValueRow(label: "Node", value: node.nodeVersion ?? "元数据缺失", monospaced: true)
                    KeyValueRow(label: "Node ABI", value: node.nodeABI ?? "元数据缺失", monospaced: true)
                    KeyValueRow(label: "解析来源", value: node.sourceChannel.map(Self.channelLabel) ?? "来源不可用")
                    KeyValueRow(label: "解析时间", value: node.resolvedAt.map(AccessibilityFormats.date) ?? "尚未解析")
                }

                section("完整性与安装身份") {
                    KeyValueRow(label: "Manifest SHA-256", value: node.manifestHash ?? "元数据缺失", monospaced: true)
                    if let prepared = generation?.release.prepared {
                        KeyValueRow(label: "SRI", value: prepared.candidate.registry.integrity, monospaced: true)
                        KeyValueRow(label: "SHA-1", value: prepared.candidate.registry.shasum, monospaced: true)
                        KeyValueRow(label: "Lockfile SHA-256", value: prepared.lockfile.lockfileHash, monospaced: true)
                        KeyValueRow(label: "Optional Set", value: prepared.optionalDependencySetHash, monospaced: true)
                        KeyValueRow(label: "Script Set", value: prepared.lockfile.scriptSetHash, monospaced: true)
                        KeyValueRow(label: "安装缓存键", value: generation?.release.installKey.rawValue ?? "缺失", monospaced: true)
                    }
                    if let verified = app.versions.lastVerification, verified.id == node.id {
                        Label("完整性验证于 \(AccessibilityFormats.date(verified.verifiedAt))", systemImage: "checkmark.shield")
                            .foregroundStyle(DesignTokens.Status.ready)
                    }
                }

                section("健康观察") {
                    if isCurrent, let detail = app.instanceDetail.projection,
                       app.instanceDetail.runtime?.id == node.id {
                        FreshnessLabel(evidence: detail.evidence, requiredSources: [.processSupervisor, .healthProbe])
                        if case .ready(let snapshot) = detail.health {
                            KeyValueRow(label: "认证", value: "HTTP \(snapshot.httpStatus) · Cookie \(snapshot.cookiePresent ? "存在" : "缺失")")
                            KeyValueRow(label: "API", value: snapshot.apiCapability.apiCapabilityLabel)
                        } else {
                            Text("当前世代没有完整就绪证据。")
                                .foregroundStyle(DesignTokens.Text.secondary)
                        }
                    } else {
                        Text("非当前世代没有运行中健康观察；不沿用旧快照。")
                            .foregroundStyle(DesignTokens.Text.secondary)
                    }
                }

                if let prepared = generation?.release.prepared {
                    section("迁移与兼容性") {
                        KeyValueRow(label: "兼容性", value: prepared.compatibility.isCompatible ? "通过" : "阻塞")
                        KeyValueRow(label: "需要备份", value: prepared.compatibility.requiresBackup ? "是" : "否")
                        KeyValueRow(label: "不可逆迁移", value: prepared.compatibility.hasIrreversibleMigrations ? "是" : "否")
                        ForEach(prepared.compatibility.issues, id: \.self) { issue in
                            Text(issue).font(DesignTokens.Typography.caption).foregroundStyle(DesignTokens.Status.degraded)
                        }
                        ForEach(prepared.upgradeGuideEntries, id: \.title) { entry in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                    Text(entry.summary)
                                    Text("来源 \(entry.sourcePath.rawValue) · SHA-256 \(entry.contentHash)")
                                        .font(DesignTokens.Typography.technical)
                                        .textSelection(.enabled)
                                }
                                .padding(.vertical, DesignTokens.Spacing.xxs)
                            } label: {
                                Text(entry.title)
                            }
                        }
                    }

                    section("Lifecycle Scripts") {
                        if prepared.lifecycleScripts.isEmpty {
                            Text("精确发布物未声明 lifecycle scripts。")
                                .foregroundStyle(DesignTokens.Text.secondary)
                        } else {
                            ForEach(Array(prepared.lifecycleScripts.enumerated()), id: \.offset) { _, script in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(script.packageName) · \(script.scriptName)")
                                    Text("\(script.entryFile.rawValue) · \(script.contentHash)")
                                        .font(DesignTokens.Typography.technical)
                                        .textSelection(.enabled)
                                    Text(Self.auditLabel(script.auditDecision))
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(DesignTokens.Text.secondary)
                                }
                                .padding(.vertical, DesignTokens.Spacing.xxs)
                            }
                        }
                    }
                }

                section("关联备份保护记录") {
                    if node.backups.isEmpty {
                        Text("没有关联备份；不伪造保护范围或恢复资格。")
                            .foregroundStyle(DesignTokens.Text.secondary)
                    } else {
                        ForEach(node.backups) { backup in
                            BackupProtectionRecordView(backup: backup,
                                                       restoreEligibility: backup.state == .complete ? "需要在恢复 Sheet 中重新验证" : "不可恢复")
                        }
                    }
                }

                HStack {
                    Button("与当前比较") {
                        app.globalMessage = app.versions.comparisonText
                    }
                    Button("验证完整性") {
                        Task { await app.versions.verify(node) }
                    }
                    .disabled(generation == nil || app.versions.isBusy)
                    Button("回滚到此 activation…", role: .destructive) {
                        requestRollback()
                    }
                    .disabled(node.activationID == nil || isCurrent || app.versions.isBusy)
                }
            }
            .padding(DesignTokens.Spacing.xl)
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(node.exactVersion ?? "元数据缺失")
                    .font(DesignTokens.Typography.pageTitle)
                    .textSelection(.enabled)
                Text(node.role.label)
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
            Spacer()
            if let state = generation?.state {
                Text(state.rawValue)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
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

    private func requestRollback() {
        guard let activationID = node.activationID,
              let current = app.versions.nodes.first(where: { $0.role == .current }) else { return }
        app.taskRiskRequest = TaskRiskRequest(
            kind: .activateHistorical(activationID),
            objectName: app.versions.selectedInstance?.displayName ?? "实例",
            currentVersion: current.exactVersion,
            targetVersion: node.exactVersion,
            impact: "回滚会切换 runtime 与 data activation，可能涉及数据兼容性；新数据世代会保留，不会覆盖旧数据。")
    }

    private static func channelLabel(_ channel: SourceChannel) -> String {
        switch channel {
        case .npmDistTag(let name): return "解析自 \(name)"
        case .exact(let version): return "精确版本 \(version.description)"
        }
    }

    private static func auditLabel(_ decision: LifecycleScriptAuditDecision) -> String {
        switch decision {
        case .approved: return "已审计并同意"
        case .pendingConsent: return "等待脚本同意"
        case .rejected(let reason): return "已拒绝：\(reason)"
        }
    }
}

private extension APICapability {
    var apiCapabilityLabel: String {
        switch self {
        case .unknown: return "未知"
        case .notProbed: return "未探测"
        case .available: return "可用"
        case .unavailable(let reason): return "不可用：\(reason)"
        }
    }
}
