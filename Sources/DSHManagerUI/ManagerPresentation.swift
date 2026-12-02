import DSHManagerCore
import Foundation

public enum ServiceDisplay: Equatable {
    case loading, unavailable, migrationRequired, notInstalled, stopped, starting, running, attention

    public var label: String {
        switch self {
        case .loading: "正在检查"
        case .unavailable: "暂不可用"
        case .migrationRequired: "需要迁移"
        case .notInstalled: "尚未安装"
        case .stopped: "已停止"
        case .starting: "启动中"
        case .running: "运行中"
        case .attention: "需要检查"
        }
    }
}

public enum ReleaseDisplay: Equatable {
    case unchecked
    case checking
    case current
    case available
    case preparing
    case prepared(downgrade: Bool)
    case olderChannelVersion
}

public struct MenuState {
    public var service: ServiceDisplay
    public var currentVersion: String?
    public var channel: String
    public var channels: [ChannelDescriptor]
    public var latestVersion: String?
    public var release: ReleaseDisplay
    public var activity: String?
    public var notice: String?
    public var recoveryPending: Bool

    public init(service: ServiceDisplay = .loading, currentVersion: String? = nil, channel: String = "alpha",
                channels: [ChannelDescriptor] = [], latestVersion: String? = nil, release: ReleaseDisplay = .unchecked,
                activity: String? = nil, notice: String? = nil, recoveryPending: Bool = false) {
        self.service = service
        self.currentVersion = currentVersion
        self.channel = channel
        self.channels = channels
        self.latestVersion = latestVersion
        self.release = release
        self.activity = activity
        self.notice = notice
        self.recoveryPending = recoveryPending
    }
}

public enum ManagerWindow: String, CaseIterable, Identifiable {
    case versions, logs, settings, recovery, migration

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .versions: "历史版本"
        case .logs: "DSH 日志"
        case .settings: "设置"
        case .recovery: "恢复数据"
        case .migration: "迁移 DSH 数据"
        }
    }
}

public struct InstalledVersionRow: Identifiable {
    public let id: String
    public let version: String
    public let installedAt: Date
    public let isCurrent: Bool

    public init(id: String, version: String, installedAt: Date, isCurrent: Bool) {
        self.id = id
        self.version = version
        self.installedAt = installedAt
        self.isCurrent = isCurrent
    }
}

public struct BackupRow: Identifiable {
    public let id: BackupID
    public let version: String?
    public let createdAt: Date

    public init(id: BackupID, version: String?, createdAt: Date) {
        self.id = id
        self.version = version
        self.createdAt = createdAt
    }
}

public struct MigrationRow: Identifiable {
    public let id: String
    public let name: String
    public let path: String
    public let version: String?
    public let lastUsed: Date?

    public init(id: String, name: String, path: String, version: String?, lastUsed: Date?) {
        self.id = id
        self.name = name
        self.path = path
        self.version = version
        self.lastUsed = lastUsed
    }
}

public enum ManagerReleaseDisplay: Equatable {
    case unchecked, current
    case available(String), ready(String)
    case working(String), failed(String)
}

public struct SettingsState {
    public let channel: String
    public let channels: [ChannelDescriptor]
    public let historyLimit: Int
    public let autoStart: Bool
    public let launchStatus: LaunchAtLoginStatus
    public let managerVersion: String?
    public let managerUpdate: ManagerReleaseDisplay
    public let busy: Bool
    public let notificationStatus: String?

    public init(channel: String, channels: [ChannelDescriptor], historyLimit: Int, autoStart: Bool,
                launchStatus: LaunchAtLoginStatus, managerVersion: String?, managerUpdate: ManagerReleaseDisplay,
                busy: Bool = false, notificationStatus: String? = nil) {
        self.channel = channel
        self.channels = channels
        self.historyLimit = historyLimit
        self.autoStart = autoStart
        self.launchStatus = launchStatus
        self.managerVersion = managerVersion
        self.managerUpdate = managerUpdate
        self.busy = busy
        self.notificationStatus = notificationStatus
    }
}

public enum ManagerAction {
    case retryStartup, install, chooseChannel(String), migrate(String)
    case open, start, stop, restart, checkUpdates, prepareUpdate, applyUpdate
    case switchVersion(InstalledVersionRow), restoreBackup(BackupRow), recoverDSH
    case showWindow(ManagerWindow), exportDiagnostics
    case historyLimit(Int), autoStart(Bool), launchAtLogin(Bool), loginItems, requestNotifications
    case checkManagerUpdate, downloadManagerUpdate, installManagerUpdate
    case dismissNotice, quit
}
