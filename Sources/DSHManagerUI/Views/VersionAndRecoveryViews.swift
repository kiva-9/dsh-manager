import SwiftUI

public struct VersionsView: View {
    let versions: [InstalledVersionRow]
    let hasBackups: Bool
    let busy: Bool
    let perform: @MainActor (ManagerAction) -> Void

    public init(versions: [InstalledVersionRow], hasBackups: Bool, busy: Bool = false,
                perform: @escaping @MainActor (ManagerAction) -> Void) {
        self.versions = versions
        self.hasBackups = hasBackups
        self.busy = busy
        self.perform = perform
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if versions.isEmpty {
                EmptyWindowState(title: "暂无已安装版本", detail: "在菜单栏安装 DSH 后，版本会列在这里。",
                                 icon: "clock.arrow.circlepath")
            } else {
                Text("切换版本会先保护当前数据。旧版能否读取现有数据取决于 DSH。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(versions) { version in
                            if version.id != versions.first?.id { Divider().padding(.leading, 12) }
                            versionRow(version)
                        }
                    }
                    .roundedRows()
                }
                if hasBackups {
                    Divider()
                    Button("恢复备份…") { perform(.showWindow(.recovery)) }
                        .disabled(busy)
                }
            }
        }
        .padding(DesignTokens.edge)
    }

    private func versionRow(_ version: InstalledVersionRow) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(version.version)
                    .font(DesignTokens.version.weight(.semibold))
                    .textSelection(.enabled)
                Text("安装于 \(version.installedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if version.isCurrent {
                Label("当前使用", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(DesignTokens.ready)
            } else {
                Button("切换到此版本…") { perform(.switchVersion(version)) }
                    .disabled(busy)
                    .accessibilityLabel("切换到 \(version.version)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }
}

public struct RecoveryView: View {
    let backups: [BackupRow]
    let busy: Bool
    let perform: @MainActor (ManagerAction) -> Void

    public init(backups: [BackupRow], busy: Bool = false, perform: @escaping @MainActor (ManagerAction) -> Void) {
        self.backups = backups
        self.busy = busy
        self.perform = perform
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if backups.isEmpty {
                EmptyWindowState(title: "暂无可恢复的备份",
                                 detail: "应用更新或切换版本前，Manager 会保护 DSH 数据。",
                                 icon: "externaldrive")
            } else {
                Text("恢复会用所选备份替换当前数据。请选取与当前程序版本兼容的备份。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(backups) { backup in
                            if backup.id != backups.first?.id { Divider().padding(.leading, 12) }
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(backup.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.callout.weight(.medium))
                                    Text(backup.version.map { "来自 DSH \($0)" } ?? "原程序版本未知")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复…") { perform(.restoreBackup(backup)) }
                                    .disabled(busy)
                                    .accessibilityLabel("恢复 \(backup.createdAt.formatted(date: .abbreviated, time: .shortened)) 的备份")
                            }
                            .padding(12)
                        }
                    }
                    .roundedRows()
                }
            }
        }
        .padding(DesignTokens.edge)
    }
}

public struct MigrationView: View {
    let candidates: [MigrationRow]
    let activity: String?
    let perform: @MainActor (ManagerAction) -> Void
    @State private var selection: String?

    public init(candidates: [MigrationRow], activity: String? = nil, perform: @escaping @MainActor (ManagerAction) -> Void) {
        self.candidates = candidates
        self.activity = activity
        self.perform = perform
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择要继续使用的 DSH 数据。Manager 会复制所选数据并保留所有原有目录。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if candidates.isEmpty {
                EmptyWindowState(title: "待迁移数据已处理", detail: "可在菜单栏查看 DSH 状态。",
                                 icon: "checkmark.circle")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(candidates) { candidate in
                            if candidate.id != candidates.first?.id { Divider().padding(.leading, 12) }
                            Button { selection = candidate.id } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: selection == candidate.id ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(selection == candidate.id ? DesignTokens.accent : .secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(candidate.name).font(.callout.weight(.semibold))
                                            Spacer(minLength: 6)
                                            if let version = candidate.version {
                                                Text(version).font(DesignTokens.version)
                                            }
                                        }
                                        Text(candidate.path)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                            .truncationMode(.middle)
                                        if let lastUsed = candidate.lastUsed {
                                            Text("最近使用 \(lastUsed.formatted(date: .abbreviated, time: .shortened))")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection == candidate.id ? .isSelected : [])
                        }
                    }
                    .roundedRows()
                }
                .accessibilityLabel("可迁移数据来源")
                .disabled(activity != nil)
                HStack {
                    if let activity { ActivityLine(text: activity) }
                    Spacer()
                    Button("使用所选数据") {
                        if let selection { perform(.migrate(selection)) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || activity != nil)
                }
            }
        }
        .padding(DesignTokens.edge)
    }
}
