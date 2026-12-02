import DSHManagerCore
import Foundation

@MainActor
public enum UILoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(UIError)
    case degraded(UIError)
}

public struct UIError: Identifiable, Equatable, Sendable, Error {
    public let id: String
    public let code: String
    public let problem: String
    public let impact: String
    public let nextStep: String
    public let technicalDetails: String?
    public let isRetryable: Bool

    public init(code: String,
                problem: String,
                impact: String,
                nextStep: String,
                technicalDetails: String? = nil,
                isRetryable: Bool = true) {
        self.id = code
        self.code = code
        self.problem = problem
        self.impact = impact
        self.nextStep = nextStep
        self.technicalDetails = technicalDetails
        self.isRetryable = isRetryable
    }

    public init(_ error: any Error, operation: String) {
        if let uiError = error as? UIError {
            self = uiError
            return
        }
        if let domain = error as? any DomainError {
            self.init(code: domain.code,
                      problem: domain.message,
                      impact: domain.userImpact,
                      nextStep: domain.recoveryActions.first.map(Self.recoveryText) ?? "重试该操作。",
                      technicalDetails: domain.diagnosticContext.underlyingErrorDescription,
                      isRetryable: domain.isRetryable)
        } else if error is CancellationError || (error as? DSHManagerError)?.code == "manager.cancelled" {
            self.init(code: "manager.cancelled",
                      problem: "操作已取消。",
                      impact: "受管状态未被该操作更改。",
                      nextStep: "需要时重新执行。",
                      isRetryable: true)
        } else {
            self.init(code: "ui.operation_failed",
                      problem: "\(operation)失败。",
                      impact: "界面保留了最后一次成功读取的数据；未获得新结果。",
                      nextStep: "检查本地服务后重试，或导出脱敏诊断。",
                      technicalDetails: String(describing: error),
                      isRetryable: true)
        }
    }

    private static func recoveryText(_ action: RecoveryAction) -> String {
        switch action {
        case .retry: return "重试该操作。"
        case .openWeb: return "健康证据通过后打开 Web。"
        case .repairPermissions: return "检查并修复本地权限。"
        case .installNode: return "重新解析并安装兼容 Node。"
        case .restoreBackup: return "选择可用备份并预览恢复范围。"
        case .exportDiagnostics: return "导出脱敏诊断。"
        case .contactSupportWithDiagnostics: return "附带脱敏诊断寻求支持。"
        case .selectOtherChannel: return "选择 Registry 返回的其他渠道。"
        case .refreshRegistry: return "重新检查 Registry。"
        case .freeSpace: return "释放空间后重试。"
        case .reduceBackupScope: return "缩小备份范围后重试。"
        case .unlockKeychain: return "解锁 Keychain 后重试。"
        case .restartInstance: return "重新启动实例。"
        case .viewLogs: return "查看日志中的真实失败证据。"
        case .closeOtherManager: return "关闭另一个 Manager 实例后重试。"
        case .manualRecovery: return "保留诊断并执行手动恢复。"
        }
    }
}

public enum ManagerRoute: String, CaseIterable, Identifiable, Sendable {
    case overview, instances, versions, logs, maintenance, settings
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .overview: return "总览"
        case .instances: return "实例"
        case .versions: return "版本"
        case .logs: return "日志"
        case .maintenance: return "维护"
        case .settings: return "设置"
        }
    }
    public var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .instances: return "internaldrive"
        case .versions: return "clock.arrow.circlepath"
        case .logs: return "list.bullet.rectangle"
        case .maintenance: return "wrench.and.screwdriver"
        case .settings: return "gearshape"
        }
    }
}

public enum ManagerAppearance: String, CaseIterable, Codable, Sendable { case system, light, dark }

public enum ManagerStopStrategy: String, CaseIterable, Codable, Sendable {
    case gracefulOnly
    case askBeforeForce
}

public struct ManagerSettings: Codable, Equatable, Sendable {
    public var appearance: ManagerAppearance
    public var openManagerAtLogin: Bool
    public var notificationsEnabled: Bool
    public var defaultDSHHome: String
    public var defaultAgentsHome: String
    public var defaultPortPolicy: PortPolicy
    public var autoStartNewInstances: Bool
    public var stopStrategy: ManagerStopStrategy
    public var registrySource: String
    public var automaticUpdateChecks: Bool
    public var backgroundInstallToReady: Bool
    public var cacheDirectory: String
    public var minimumBackupCount: Int
    public var maximumBackupCount: Int?
    public var backupIncludesSharedAgentsHome: Bool
    public var logRetentionDays: Int
    public var liveLogBufferLimit: Int
    public var redactDiagnosticsByDefault: Bool
    public var telemetryEnabled: Bool

    public init(appearance: ManagerAppearance = .system,
                openManagerAtLogin: Bool = false,
                notificationsEnabled: Bool = false,
                defaultDSHHome: String = "",
                defaultAgentsHome: String = "",
                defaultPortPolicy: PortPolicy = .automatic,
                autoStartNewInstances: Bool = false,
                stopStrategy: ManagerStopStrategy = .gracefulOnly,
                registrySource: String = "",
                automaticUpdateChecks: Bool = true,
                backgroundInstallToReady: Bool = true,
                cacheDirectory: String = "",
                minimumBackupCount: Int = 1,
                maximumBackupCount: Int? = nil,
                backupIncludesSharedAgentsHome: Bool = false,
                logRetentionDays: Int = 7,
                liveLogBufferLimit: Int = 2_000,
                redactDiagnosticsByDefault: Bool = true,
                telemetryEnabled: Bool = false) {
        self.appearance = appearance
        self.openManagerAtLogin = openManagerAtLogin
        self.notificationsEnabled = notificationsEnabled
        self.defaultDSHHome = defaultDSHHome
        self.defaultAgentsHome = defaultAgentsHome
        self.defaultPortPolicy = defaultPortPolicy
        self.autoStartNewInstances = autoStartNewInstances
        self.stopStrategy = stopStrategy
        self.registrySource = registrySource
        self.automaticUpdateChecks = automaticUpdateChecks
        self.backgroundInstallToReady = backgroundInstallToReady
        self.cacheDirectory = cacheDirectory
        self.minimumBackupCount = minimumBackupCount
        self.maximumBackupCount = maximumBackupCount
        self.backupIncludesSharedAgentsHome = backupIncludesSharedAgentsHome
        self.logRetentionDays = logRetentionDays
        self.liveLogBufferLimit = liveLogBufferLimit
        self.redactDiagnosticsByDefault = redactDiagnosticsByDefault
        self.telemetryEnabled = telemetryEnabled
    }

    public var hasInvalidValues: Bool {
        minimumBackupCount < 0 || (maximumBackupCount.map { $0 < minimumBackupCount } ?? false) ||
            logRetentionDays <= 0 || liveLogBufferLimit < 100
    }
}

public protocol ManagerSettingsStoring: Sendable {
    func load() async throws -> ManagerSettings
    func save(_ settings: ManagerSettings) async throws
}

public struct ManagerVersionInfo: Equatable, Sendable {
    public let version: String?
    public let build: String?
    public let architecture: String?
    public let source: String

    public init(version: String? = nil, build: String? = nil, architecture: String? = nil, source: String = "未提供") {
        self.version = version
        self.build = build
        self.architecture = architecture
        self.source = source
    }

    public static let unavailable = ManagerVersionInfo()
}

public protocol InstanceStateReading: Sendable {
    func projections() async throws -> [InstanceStateProjection]
    func projection(for instanceID: InstanceID) async throws -> InstanceStateProjection?
}

extension InstanceStateReading {
    public func projection(for instanceID: InstanceID) async throws -> InstanceStateProjection? {
        try await projections().first { $0.instanceID == instanceID }
    }
}

public protocol InstanceCreationCoordinating: Sendable {
    func create(draft: InstanceDraft, candidate: RegistryCandidate, node: NodeRuntimeIdentity) async throws -> Instance
}

public protocol GenerationVerificationServicing: Sendable {
    func verify(_ generationID: RuntimeGenerationID) async throws -> Date
}

public protocol CacheCleaningServicing: Sendable {
    func clean(protectedRuntimeIDs: Set<NodeRuntimeID>, protectedBackupIDs: Set<BackupID>) async throws -> PruneReport
}

@MainActor
public final class ManagerServices {
    public let deleteInstance: @Sendable (InstanceID, InstanceDeletionPolicy) async throws -> DeletionReport
    public let instances: any InstanceStoring
    public let supervisor: any ProcessSupervising
    public let health: any HealthProbing
    public let updates: any UpdateCoordinating
    public let backups: any BackupManaging
    public let registry: any RegistryClient
    public let nodes: any NodeRuntimeManaging
    public let installer: any DSHInstalling
    public let logs: any LogStoring
    public let taskActivity: any TaskActivityProbe
    public let launchAtLogin: (any LaunchAtLoginManaging)?
    public let diagnostics: (any DiagnosticExporting)?
    public let openInstanceWeb: (@MainActor (InstanceID) async throws -> Void)?
    public let states: (any InstanceStateReading)?
    public let settingsStore: (any ManagerSettingsStoring)?
    public let creation: (any InstanceCreationCoordinating)?
    public let verification: (any GenerationVerificationServicing)?
    public let cacheCleaning: (any CacheCleaningServicing)?
    public let logEvents: EventBus<LogEvent>?
    public let registryPackageName: String?
    public let managerVersion: ManagerVersionInfo
    public let managerUpdates: (any ManagerUpdateServicing)?
    public let now: @Sendable () -> Date

    public init(instances: any InstanceStoring,
                deleteInstance: @escaping @Sendable (InstanceID, InstanceDeletionPolicy) async throws -> DeletionReport,
                supervisor: any ProcessSupervising,
                health: any HealthProbing,
                updates: any UpdateCoordinating,
                backups: any BackupManaging,
                registry: any RegistryClient,
                nodes: any NodeRuntimeManaging,
                installer: any DSHInstalling,
                logs: any LogStoring,
                taskActivity: any TaskActivityProbe,
                launchAtLogin: (any LaunchAtLoginManaging)? = nil,
                diagnostics: (any DiagnosticExporting)? = nil,
                openInstanceWeb: (@MainActor (InstanceID) async throws -> Void)? = nil,
                states: (any InstanceStateReading)? = nil,
                settingsStore: (any ManagerSettingsStoring)? = nil,
                creation: (any InstanceCreationCoordinating)? = nil,
                verification: (any GenerationVerificationServicing)? = nil,
                cacheCleaning: (any CacheCleaningServicing)? = nil,
                logEvents: EventBus<LogEvent>? = nil,
                registryPackageName: String? = nil,
                managerVersion: ManagerVersionInfo = .unavailable,
                managerUpdates: (any ManagerUpdateServicing)? = nil,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.instances = instances
        self.deleteInstance = deleteInstance
        self.supervisor = supervisor
        self.health = health
        self.updates = updates
        self.backups = backups
        self.registry = registry
        self.nodes = nodes
        self.installer = installer
        self.logs = logs
        self.taskActivity = taskActivity
        self.launchAtLogin = launchAtLogin
        self.diagnostics = diagnostics
        self.openInstanceWeb = openInstanceWeb
        self.states = states
        self.settingsStore = settingsStore
        self.creation = creation
        self.verification = verification
        self.cacheCleaning = cacheCleaning
        self.logEvents = logEvents
        self.registryPackageName = registryPackageName
        self.managerVersion = managerVersion
        self.managerUpdates = managerUpdates
        self.now = now
    }
}

@MainActor
public enum UIStateFactory {
    public static func fallbackProjection(instance: Instance,
                                          services: ManagerServices,
                                          transactions: [UpdateTransaction] = []) async -> InstanceStateProjection {
        let handle = await services.supervisor.handle(for: instance.id)
        let task = await services.taskActivity.evidence(for: instance.id)
        let phase = transactions.first { $0.instanceID == instance.id && $0.phase.isActive }?.phase ??
            transactions.first { $0.instanceID == instance.id }?.phase ?? .idle
        let process: ProcessLiveness = handle == nil ? .unknown : .running
        let health: HealthState = .unknown
        let evidence = EvidenceFreshness(sources: [
            EvidenceSourceStatus(source: .processSupervisor,
                                 observedAt: handle == nil ? nil : services.now(),
                                 coverage: handle == nil ? .none : .complete,
                                 failureReason: handle == nil ? "process_identity_unavailable" : nil),
            EvidenceSourceStatus(source: .healthProbe, coverage: .none, failureReason: "health_source_unavailable"),
            EvidenceSourceStatus(source: .taskActivityUnsupported, observedAt: task.observedAt, coverage: task.coverage)
        ])
        return InstanceStateProjection(instanceID: instance.id,
                                       process: process,
                                       health: health,
                                       task: .unknown(task),
                                       update: phase,
                                       evidence: evidence,
                                       observedAt: services.now())
    }
}
