import DSHManagerCore
import SwiftUI

struct MaintenanceView: View {
    @Bindable var app: AppViewModel

    private var model: MaintenanceViewModel { app.maintenance }

    var body: some View {
        VStack(spacing: 0) {
            PageToolbar(model: app,
                        primaryTitle: primaryTitle,
                        primaryAction: { Task { await performPrimaryAction() } },
                        primaryDisabledReason: primaryDisabledReason)
            Divider()
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                Picker("维护标签", selection: $app.maintenance.selectedTab) {
                    ForEach(MaintenanceTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, DesignTokens.Spacing.xl)
                .padding(.top, DesignTokens.Spacing.sm)

                if let message = model.operationMessage {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(DesignTokens.Status.ready)
                        .padding(.horizontal, DesignTokens.Spacing.xl)
                }
                if case .failed(let error) = model.operationState {
                    ErrorBanner(error: error) { Task { await model.load() } }
                        .padding(.horizontal, DesignTokens.Spacing.xl)
                }
                if case .degraded(let error) = model.loadState {
                    ErrorBanner(error: error) { Task { await model.load() } }
                        .padding(.horizontal, DesignTokens.Spacing.xl)
                }
            }
            Group {
                switch model.selectedTab {
                case .updates: updatesTab
                case .backups: backupsTab
                case .cache: cacheTab
                case .repair: repairTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DesignTokens.Surface.canvas)
        .task { await model.load() }
    }

    private var primaryTitle: String {
        switch model.selectedTab {
        case .updates: return "检查可用版本"
        case .backups: return "新建备份"
        case .cache: return "清理选中缓存"
        case .repair: return "重新检查"
        }
    }

    private var primaryDisabledReason: String? {
        if model.isBusy { return "正在执行维护操作" }
        switch model.selectedTab {
        case .updates:
            guard let instance = model.instances.first else { return "尚无实例" }
            _ = instance
            return nil
        case .backups:
            return model.instances.isEmpty ? "尚无实例" : nil
        case .cache:
            return model.selectedRuntime == nil ? "没有可清理运行时" : "清理前需确认保护引用"
        case .repair:
            return model.instances.isEmpty ? "尚无实例" : nil
        }
    }

    private func performPrimaryAction() async {
        switch model.selectedTab {
        case .updates:
            if let instance = model.instances.first {
                await model.checkUpdate(instanceID: instance.id, channel: instance.desiredChannel)
            }
        case .backups:
            if let instance = model.instances.first {
                await model.createBackup(instanceID: instance.id, scope: Self.backupScope)
            }
        case .cache:
            _ = await model.cleanCache()
        case .repair:
            await model.load()
        }
    }

    private var updatesTab: some View {
        HSplitView {
            transactionList
                .frame(minWidth: 280, idealWidth: 340, maxWidth: 440)
            transactionDetail
                .frame(minWidth: 520, idealWidth: 760, maxWidth: .infinity)
        }
    }

    private var transactionList: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            SectionHeader("事务", subtitle: "\(model.transactions.count) 条记录")
            if model.isBusy && model.transactions.isEmpty {
                LoadingStateView(rows: 5)
            } else if model.transactions.isEmpty {
                EmptyStateView(symbol: "wrench.and.screwdriver",
                               title: "当前没有维护操作",
                               message: "检查可用版本后，真实事务会显示在这里。")
            } else {
                List(selection: $app.maintenance.selectedTransactionID) {
                    ForEach(model.transactions) { transaction in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(transaction.target.candidate.version.description)
                                .font(DesignTokens.Typography.technical)
                                .lineLimit(1)
                            Text(transaction.phase.displayLabel)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(DesignTokens.Text.secondary)
                            Text(AccessibilityFormats.date(transaction.updatedAt))
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(DesignTokens.Text.tertiary)
                        }
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .tag(transaction.id)
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .background(DesignTokens.Surface.sidebar)
    }

    private var transactionDetail: some View {
        ScrollView {
            if let transaction = model.selectedTransaction {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                    SectionHeader("事务 \(transaction.id.rawValue)", subtitle: transaction.phase.displayLabel)
                    KeyValueRow(label: "目标精确版本", value: transaction.target.candidate.version.description, monospaced: true)
                    KeyValueRow(label: "当前阶段", value: transaction.phase.serializedName, monospaced: true)
                    KeyValueRow(label: "开始时间", value: AccessibilityFormats.date(transaction.createdAt))
                    KeyValueRow(label: "更新时间", value: AccessibilityFormats.date(transaction.updatedAt))
                    KeyValueRow(label: "Journal", value: transaction.journalPath.rawValue, monospaced: true)
                    if let backupID = transaction.backupID {
                        KeyValueRow(label: "备份", value: backupID.rawValue, monospaced: true)
                    }
                    progressView(transaction)
                    MaintenanceTimelineView(steps: model.timeline(for: transaction))
                    if model.canCancel(transaction) {
                        Button("取消事务") { Task { await model.cancel(transaction) } }
                        Text("只有进入 SWITCHING 之前才允许取消。")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Text.secondary)
                    } else if transaction.phase.isActive {
                        Text("当前阶段不可取消；必须完成提交、回滚或进入恢复流程。")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Status.degraded)
                    }
                }
                .padding(DesignTokens.Spacing.xl)
            } else {
                EmptyStateView(symbol: "clock", title: "选择事务", message: "选择记录以查看真实阶段、进度与诊断路径。")
            }
        }
    }

    private func progressView(_ transaction: UpdateTransaction) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(transaction.progress.message.isEmpty ? transaction.phase.displayLabel : transaction.progress.message)
                .font(DesignTokens.Typography.secondary)
            if transaction.progress.isIndeterminate {
                ProgressView().controlSize(.small)
            } else if let fraction = transaction.progress.fractionCompleted {
                ProgressView(value: fraction)
            } else {
                Text("进度总量未知")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
        }
    }

    private var backupsTab: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                SectionHeader("备份", subtitle: "\(model.backups.count) 条保护记录")
                if model.backups.isEmpty {
                    EmptyStateView(symbol: "shield", title: "尚无备份", message: "新建备份后才可验证完整性与预览恢复。",
                                   actionTitle: "新建备份") {
                        if let instance = model.instances.first {
                            Task { await model.createBackup(instanceID: instance.id, scope: Self.backupScope) }
                        }
                    }
                } else {
                    List(selection: $app.maintenance.selectedBackupID) {
                        ForEach(model.backups) { backup in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(backup.id.rawValue)
                                    .font(DesignTokens.Typography.technical)
                                    .lineLimit(1)
                                Text("\(backup.state.rawValue) · \(AccessibilityFormats.bytes(backup.totalBytes))")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(DesignTokens.Text.secondary)
                                Text(AccessibilityFormats.date(backup.createdAt))
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(DesignTokens.Text.tertiary)
                            }
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .tag(backup.id)
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 280, idealWidth: 340, maxWidth: 440)
            .padding(DesignTokens.Spacing.md)
            .background(DesignTokens.Surface.sidebar)

            ScrollView {
                if let backup = model.selectedBackup {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                        SectionHeader("保护记录 \(backup.id.rawValue)")
                        KeyValueRow(label: "实例", value: model.instances.first(where: { $0.id == backup.instanceID })?.displayName ?? backup.instanceID.rawValue)
                        KeyValueRow(label: "状态", value: backup.state.rawValue)
                        KeyValueRow(label: "范围", value: backup.scope.map(AccessibilityLabels.backupScope).joined(separator: "、"))
                        KeyValueRow(label: "大小", value: AccessibilityFormats.bytes(backup.totalBytes))
                        KeyValueRow(label: "凭据", value: backup.credentialsEncrypted ? "已加密" : "未加密")
                        KeyValueRow(label: "Manifest", value: backup.manifestHash, monospaced: true)
                        KeyValueRow(label: "创建时间", value: AccessibilityFormats.date(backup.createdAt))
                        HStack {
                            Button("验证完整性") { Task { _ = await model.verifyBackup(backup) } }
                            Button("预览恢复…") { app.restoreBackup = backup }
                                .disabled(backup.state != .complete)
                        }
                        BackupProtectionRecordView(backup: backup,
                                                   restoreEligibility: backup.state == .complete ? "需要恢复前再次验证" : "不可恢复")
                    }
                    .padding(DesignTokens.Spacing.xl)
                } else {
                    EmptyStateView(symbol: "shield.checkerboard", title: "选择备份", message: "选择保护记录以查看范围、完整性与恢复资格。")
                }
            }
        }
    }

    private var cacheTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                SectionHeader("存储证据", subtitle: "缺失来源不补 0")
                if model.storageSnapshots.isEmpty {
                    Text("存储用量来源不可用。")
                        .foregroundStyle(DesignTokens.Text.secondary)
                } else {
                    ForEach(model.storageSnapshots, id: \.instanceID) { snapshot in
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            Text(model.instances.first(where: { $0.id == snapshot.instanceID })?.displayName ?? snapshot.instanceID.rawValue)
                                .font(DesignTokens.Typography.control)
                            ForEach(StorageCategory.allCases, id: \.self) { category in
                                HStack {
                                    Text(category.rawValue)
                                    Spacer()
                                    Text(snapshot.bytes(for: category).map(AccessibilityFormats.bytes) ?? "来源缺失")
                                        .font(DesignTokens.Typography.metadata)
                                }
                            }
                            Text("采样于 \(AccessibilityFormats.date(snapshot.sampledAt))")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(DesignTokens.Text.tertiary)
                        }
                        .padding(DesignTokens.Spacing.sm)
                        .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
                    }
                }

                SectionHeader("Node 运行时", subtitle: "当前、上一代与未 retained 世代引用的 Node 保持保护")
                if model.runtimes.isEmpty {
                    Text("没有已安装 Node 运行时。")
                        .foregroundStyle(DesignTokens.Text.secondary)
                } else {
                    List(selection: $app.maintenance.selectedRuntimeID) {
                        ForEach(model.runtimes) { runtime in
                            HStack {
                                Text(runtime.version.description).font(DesignTokens.Typography.technical)
                                Spacer()
                                Text("ABI \(runtime.abi) · \(runtime.signatureStatus.rawValue)")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(DesignTokens.Text.secondary)
                            }
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .tag(runtime.id)
                        }
                    }
                    .listStyle(.inset)
                    .frame(height: 220)
                }
            }
            .padding(DesignTokens.Spacing.xl)
        }
    }

    private var repairTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                SectionHeader("诊断修复", subtitle: "不自动删除 Session、锁文件或未知 generation")
                if model.instances.isEmpty {
                    EmptyStateView(symbol: "stethoscope", title: "没有可诊断实例", message: "创建实例后，这里会显示真实的健康与锁证据。")
                } else {
                    ForEach(model.instances) { instance in
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            Text(instance.displayName).font(DesignTokens.Typography.control)
                            if let projection = model.projections.first(where: { $0.instanceID == instance.id }) {
                                FreshnessLabel(evidence: projection.evidence, requiredSources: [.processSupervisor, .healthProbe])
                                Text(DisplayStateProjection.project(projection).label)
                                    .font(DesignTokens.Typography.secondary)
                            } else {
                                Text("权威状态来源不可用。")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(DesignTokens.Text.secondary)
                            }
                            HStack {
                                Button("重新检查") { Task { await app.showInstance(instance.id); await app.instanceDetail.refresh() } }
                                Button("查看日志") {
                                    app.logs.instanceFilter = instance.id
                                    app.route = .logs
                                    Task { await app.select(.logs) }
                                }
                                Button("导出脱敏诊断") { Task { _ = await app.instanceDetail.exportDiagnostics() } }
                            }
                        }
                        .padding(DesignTokens.Spacing.sm)
                        .background(DesignTokens.Surface.inspector, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
                    }
                }
            }
            .padding(DesignTokens.Spacing.xl)
        }
    }

    private static let backupScope: [BackupScope] = [
        .dshHome, .agentsHome, .profile, .sessions, .storages, .attachments,
        .credentials, .environment, .managerMetadata
    ]
}

private struct MaintenanceTimelineView: View {
    let steps: [MaintenanceStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                    VStack(spacing: 0) {
                        marker(step)
                        if index < steps.count - 1 {
                            Rectangle()
                                .fill(step.status == .complete ? DesignTokens.Accent.primary : DesignTokens.Border.hairline)
                                .frame(width: 2, height: 28)
                                .accessibilityHidden(true)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(DesignTokens.Typography.secondary.weight(step.status == .active ? .semibold : .regular))
                        if let detail = step.detail {
                            Text(detail)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(DesignTokens.Text.secondary)
                        }
                        Text(Self.statusLabel(step.status))
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(Self.color(step.status))
                    }
                    Spacer()
                }
                .padding(.bottom, DesignTokens.Spacing.xs)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(step.title)，\(Self.statusLabel(step.status))\(step.detail.map { "，\($0)" } ?? "")")
            }
        }
    }

    private func marker(_ step: MaintenanceStep) -> some View {
        ZStack {
            Circle()
                .fill(Self.color(step.status).opacity(step.status == .upcoming ? 0.12 : 0.22))
            Image(systemName: Self.symbol(step.status))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Self.color(step.status))
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    private static func symbol(_ status: MaintenanceStep.Status) -> String {
        switch status {
        case .upcoming: return "circle"
        case .active: return "arrow.triangle.2.circlepath"
        case .complete: return "checkmark"
        case .failed: return "xmark"
        }
    }

    private static func statusLabel(_ status: MaintenanceStep.Status) -> String {
        switch status {
        case .upcoming: return "待执行"
        case .active: return "进行中"
        case .complete: return "已完成"
        case .failed: return "失败"
        }
    }

    private static func color(_ status: MaintenanceStep.Status) -> Color {
        switch status {
        case .upcoming: return DesignTokens.Text.tertiary
        case .active: return DesignTokens.Status.working
        case .complete: return DesignTokens.Status.ready
        case .failed: return DesignTokens.Status.failed
        }
    }
}
