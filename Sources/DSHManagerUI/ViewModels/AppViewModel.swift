import DSHManagerCore
import Foundation
import Observation

public enum TaskRiskKind: Equatable, Sendable {
    case stopInstance(InstanceID)
    case activatePrepared(UpdateTransactionID)
    case activateHistorical(ActivationID)
}

public struct TaskRiskRequest: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let kind: TaskRiskKind
    public let objectName: String
    public let currentVersion: String?
    public let targetVersion: String?
    public let impact: String
}

@MainActor
@Observable
public final class AppViewModel {
    public let services: ManagerServices
    public var instanceList: InstanceListViewModel
    public var instanceDetail: InstanceDetailViewModel
    public var versions: VersionLineageViewModel
    public var maintenance: MaintenanceViewModel
    public var logs: LogsViewModel
    public var settings: SettingsViewModel

    public var route: ManagerRoute = .overview
    public var sidebarVisible = true
    public var inspectorVisible = true
    public var isNewInstanceSheetPresented = false
    public var taskRiskRequest: TaskRiskRequest?
    public var restoreBackup: Backup?
    public var deleteInstance: Instance?
    public private(set) var globalObservedAt: Date?
    public var globalMessage: String?

    public init(services: ManagerServices) {
        self.services = services
        instanceList = InstanceListViewModel(services: services)
        instanceDetail = InstanceDetailViewModel(services: services)
        versions = VersionLineageViewModel(services: services)
        maintenance = MaintenanceViewModel(services: services)
        logs = LogsViewModel(services: services)
        settings = SettingsViewModel(services: services)
    }

    public var pageTitle: String { route.title }
    public var pageSearchText: String {
        get {
            switch route {
            case .overview, .instances: return instanceList.searchText
            case .versions: return versions.historicalVersionText
            case .logs: return logs.searchText
            case .maintenance: return ""
            case .settings: return settings.searchText
            }
        }
        set {
            switch route {
            case .overview, .instances: instanceList.searchText = newValue
            case .versions: versions.historicalVersionText = newValue
            case .logs: logs.searchText = newValue
            case .maintenance: break
            case .settings: settings.searchText = newValue
            }
        }
    }

    public var globalStatusLabel: String {
        if instanceList.isLoading { return "正在读取" }
        if instanceList.items.isEmpty { return "尚未管理实例" }
        if instanceList.items.allSatisfy({ $0.displayState == .ready }) { return "所有实例均已就绪" }
        if instanceList.items.contains(where: { $0.displayState.needsAttention }) { return "需要关注" }
        return "状态未确认"
    }

    public var attentionItems: [InstanceListItem] { instanceList.items.filter { $0.displayState.needsAttention } }
    public var recentTransactions: [UpdateTransaction] { Array(maintenance.transactions.prefix(5)) }
    public var storageSnapshots: [StorageUsage] { maintenance.storageSnapshots }

    public func load() async {
        await instanceList.load()
        await maintenance.load()
        globalObservedAt = instanceList.items.map(\.projection.observedAt).max()
    }

    public func select(_ route: ManagerRoute) async {
        self.route = route
        switch route {
        case .overview, .instances:
            await instanceList.load()
            if let selected = instanceList.selectedInstanceID {
                await instanceDetail.load(instanceID: selected)
            }
        case .versions:
            if versions.selectedInstanceID == nil { versions.selectedInstanceID = instanceList.selectedInstanceID }
            await versions.load(instanceID: versions.selectedInstanceID)
        case .logs:
            if logs.connectionState == .disconnected { await logs.start() }
        case .maintenance:
            await maintenance.load()
        case .settings:
            await settings.load()
        }
    }

    public func showInstance(_ instanceID: InstanceID) async {
        instanceList.select(instanceID)
        route = .instances
        inspectorVisible = true
        await instanceList.load()
        await instanceDetail.load(instanceID: instanceID)
    }

    public func refreshCurrentRoute() async {
        switch route {
        case .overview, .instances:
            await instanceList.load()
            if let id = instanceList.selectedInstanceID { await instanceDetail.load(instanceID: id) }
        case .versions: await versions.load(instanceID: versions.selectedInstanceID)
        case .logs: await logs.refresh()
        case .maintenance: await maintenance.load()
        case .settings: await settings.load()
        }
        globalObservedAt = services.now()
    }

    public func requestStop() {
        let item: InstanceListItem?
        if let selected = instanceList.selectedItem {
            item = selected
        } else if let instance = instanceDetail.instance, let projection = instanceDetail.projection {
            item = InstanceListItem(instance: instance,
                                    projection: projection,
                                    exactVersion: instanceDetail.runtime?.release.prepared.candidate.version.description,
                                    nodeVersion: instanceDetail.runtime?.node.version.description,
                                    uptime: instanceDetail.metrics?.uptime,
                                    metadataIssue: nil)
        } else {
            item = nil
        }
        guard let item else { return }
        guard item.displayState.isRunning else {
            globalMessage = "实例当前未运行，无需执行停止风险确认。"
            return
        }
        taskRiskRequest = TaskRiskRequest(kind: .stopInstance(item.id),
                                          objectName: item.instance.displayName,
                                          currentVersion: item.exactVersion,
                                          targetVersion: nil,
                                          impact: "停止会中断可能正在运行的 Agent 任务；官方没有第三方任务查询 API，Manager 无法证明空闲。")
    }

    public func confirmTaskRisk(_ confirmation: InstallConfirmation) async {
        guard let request = taskRiskRequest else { return }
        switch request.kind {
        case .stopInstance(let id):
            await instanceDetail.load(instanceID: id)
            await instanceDetail.stop(confirmation: confirmation)
            globalMessage = instanceDetail.actionMessage
        case .activatePrepared(let transactionID):
            await versions.activatePrepared(transactionID, confirmation: confirmation)
            globalMessage = versions.activationMessage
        case .activateHistorical(let id):
            await versions.activateHistorical(id, confirmation: confirmation)
            globalMessage = versions.activationMessage
        }
        taskRiskRequest = nil
        await load()
    }

    public func createInstance(draft: InstanceDraft, candidate: RegistryCandidate, node: NodeRuntimeIdentity) async -> Instance? {
        guard let creation = services.creation else {
            globalMessage = "实例安装协调器未注入；未创建实例。"
            return nil
        }
        do {
            let instance = try await LifecycleScriptReview.$request.withValue(LifecycleScriptReviewPanel.confirm) {
                try await creation.create(draft: draft, candidate: candidate, node: node)
            }
            isNewInstanceSheetPresented = false
            globalMessage = "已创建 \(instance.displayName)。"
            await showInstance(instance.id)
            return instance
        } catch {
            globalMessage = UIError(error, operation: "创建实例").problem
            return nil
        }
    }

    public func canDelete(_ instance: Instance) -> Bool {
        guard let projection = instanceList.items.first(where: { $0.id == instance.id })?.projection ?? instanceDetail.projection,
              projection.instanceID == instance.id else { return false }
        guard case .stopped = projection.process else { return false }
        guard projection.evidence.isFresh(requiredSources: [.processSupervisor], at: services.now()) else { return false }
        if projection.update.isActive { return false }
        if maintenance.transactions.contains(where: { $0.instanceID == instance.id && $0.phase.isActive }) { return false }
        return true
    }

    public func delete(_ instance: Instance, policy: InstanceDeletionPolicy) async -> Bool {
        guard canDelete(instance) else {
            globalMessage = "实例仍在运行或有活动事务，删除已拒绝。"
            return false
        }
        do {
            _ = try await services.deleteInstance(instance.id, policy)
            deleteInstance = nil
            globalMessage = "实例已 tombstone，数据按策略保留。"
            await load()
            return true
        } catch {
            globalMessage = UIError(error, operation: "删除实例").problem
            return false
        }
    }
}
