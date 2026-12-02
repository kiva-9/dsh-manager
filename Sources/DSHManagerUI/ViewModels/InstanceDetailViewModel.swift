import DSHManagerCore
import Foundation
import Observation

public enum InstanceDetailTab: String, CaseIterable, Identifiable, Sendable {
    case status, configuration, dataSafety
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .status: return "状态"
        case .configuration: return "配置"
        case .dataSafety: return "数据与安全"
        }
    }
}

@MainActor
@Observable
public final class InstanceDetailViewModel {
    private let services: ManagerServices
    public private(set) var instanceID: InstanceID?
    public private(set) var instance: Instance?
    public private(set) var projection: InstanceStateProjection?
    public private(set) var records: [GenerationRecord] = []
    public private(set) var backups: [Backup] = []
    public private(set) var metrics: ProcessMetrics?
    public private(set) var handle: ProcessHandle?
    public private(set) var activation: ActivationRecord?
    public private(set) var runtime: RuntimeGeneration?
    public private(set) var loadState: UILoadState = .idle
    public private(set) var actionState: UILoadState = .idle
    public private(set) var actionMessage: String?
    public var selectedTab: InstanceDetailTab = .status

    public init(services: ManagerServices) {
        self.services = services
    }

    public var displayState: DisplayState? { projection.map { DisplayStateProjection.project($0) } }
    public var isBusy: Bool { actionState == .loading }
    public var taskEvidence: TaskEvidence? { projection?.task.evidence }
    public var requiresTaskRiskConfirmation: Bool {
        guard let projection else { return true }
        return projection.task.evidence.source == .unsupported && displayState?.isRunning == true
    }

    public var primaryActionTitle: String {
        guard let displayState else { return "读取状态" }
        switch displayState {
        case .ready, .busy: return "打开 Web"
        case .starting, .stopping, .updating, .recovering: return "处理中"
        case .degraded: return "重新检查健康"
        case .failed, .unconfirmed: return "重新检查健康"
        case .stopped: return "启动实例"
        }
    }

    public var primaryActionDisabledReason: String? {
        if isBusy { return "正在执行操作" }
        guard let displayState else { return "尚未读取实例状态" }
        switch displayState {
        case .starting, .stopping, .updating, .recovering: return "当前事务或生命周期操作尚未完成"
        case .ready, .busy:
            guard case .ready = projection?.health else { return "缺少当前健康证据" }
            guard services.openInstanceWeb != nil else { return "系统浏览器打开服务未注入" }
            return nil
        case .stopped:
            guard activation != nil else { return "尚未安装并激活精确版本" }
            return nil
        case .degraded, .failed, .unconfirmed: return "需要重新检查健康或状态来源"
        }
    }

    public func load(instanceID: InstanceID) async {
        self.instanceID = instanceID
        if instance == nil { loadState = .loading }
        do {
            guard let loadedInstance = try await services.instances.instance(id: instanceID) else {
                throw UIError(code: "instance.not_found", problem: "实例不存在。", impact: "没有可显示的实例详情。", nextStep: "返回实例列表重新选择。", isRetryable: false)
            }
            instance = loadedInstance
            let loadedRecords = try await services.instances.generations(instanceID: instanceID)
            records = loadedRecords
            let loadedBackups = try await services.backups.list(instanceID: instanceID)
            backups = loadedBackups.sorted { $0.createdAt > $1.createdAt }
            metrics = await services.supervisor.metrics(for: instanceID)
            handle = await services.supervisor.handle(for: instanceID)

            var projectionIssue: UIError?
            let loadedProjection: InstanceStateProjection
            do {
                if let reader = services.states, let value = try await reader.projection(for: instanceID) {
                    loadedProjection = value
                } else {
                    let transactions = (try? await services.updates.history(instanceID: instanceID)) ?? []
                    loadedProjection = await UIStateFactory.fallbackProjection(instance: loadedInstance,
                                                                                services: services,
                                                                                transactions: transactions)
                    projectionIssue = UIError(code: "ui.state_source_unavailable",
                                              problem: "权威状态快照来源未注入。",
                                              impact: "健康与任务证据保持未确认，未根据端口或进程存在推断就绪。",
                                              nextStep: "在组合根注入 InstanceStateReading 后重新读取。",
                                              isRetryable: false)
                }
            } catch {
                if let cached = projection {
                    loadedProjection = cached
                } else {
                    loadedProjection = await UIStateFactory.fallbackProjection(instance: loadedInstance,
                                                                                services: services,
                                                                                transactions: [])
                }
                projectionIssue = UIError(error, operation: "读取实例状态")
            }
            projection = loadedProjection
            await loadActivation(instance: loadedInstance, records: loadedRecords)
            loadState = projectionIssue.map(UILoadState.degraded) ?? .loaded
        } catch {
            loadState = instance == nil ? .failed(UIError(error, operation: "读取实例详情")) : .degraded(UIError(error, operation: "刷新实例详情"))
        }
    }

    public func refresh() async {
        if let instanceID { await load(instanceID: instanceID) }
    }

    public func start() async {
        await performAction("实例已启动，等待当前批次健康证据。") {
            guard let instance, let activation else { throw actionError("activation.missing", "尚未激活精确版本。") }
            let port: UInt16? = if case .fixed(let value) = instance.portPolicy { value } else { nil }
            _ = try await services.supervisor.start(instance: instance,
                                                     activation: activation,
                                                     options: LaunchOptions(requestedPort: port, noOpen: true))
        }
    }

    public func stop(confirmation: InstallConfirmation) async {
        guard confirmation.canActivate, let instanceID else { return }
        await performAction("实例已按请求停止。") {
            _ = try await services.supervisor.stop(instanceID: instanceID, policy: .graceful(timeout: .seconds(10)))
        }
    }

    public func restart() async {
        await performAction("实例已重启，等待当前批次健康证据。") {
            guard let instance, let activation else { throw actionError("activation.missing", "尚未激活精确版本。") }
            let port: UInt16? = if case .fixed(let value) = instance.portPolicy { value } else { nil }
            _ = try await services.supervisor.restart(instance: instance,
                                                       activation: activation,
                                                       options: LaunchOptions(requestedPort: port, noOpen: true))
        }
    }

    public func openWeb() async {
        await performAction("已在系统默认浏览器打开 DSH Web 入口。") {
            guard case .ready = projection?.health else {
                throw actionError("web.not_ready", "当前没有可验证的就绪证据。")
            }
            guard let instanceID, let open = services.openInstanceWeb else { throw actionError("web.opener_missing", "系统浏览器打开服务未注入。") }
            try await open(instanceID)
        }
    }

    public func apply(_ patch: InstancePatch) async {
        await performAction("实例配置已保存。") {
            guard let instance else { throw actionError("instance.missing", "实例不存在。") }
            _ = try await services.instances.apply(patch, to: instance.id, expectedRevision: instance.revision)
        }
    }

    public func createBackup(scope: [BackupScope]) async {
        await performAction("备份保护记录已创建。") {
            guard let instance else { throw actionError("instance.missing", "实例不存在。") }
            _ = try await services.backups.create(instanceID: instance.id, kind: .manual, scope: scope)
        }
    }

    public func exportDiagnostics() async -> URL? {
        guard let instanceID, let diagnostics = services.diagnostics else { return nil }
        actionState = .loading
        defer { if actionState == .loading { actionState = .idle } }
        do {
            let report = try await diagnostics.export(DiagnosticExportRequest(instanceID: instanceID,
                                                                               includeLogs: true,
                                                                               includeUserData: false))
            actionMessage = "已导出脱敏诊断：\(report.url.lastPathComponent)"
            return report.url
        } catch {
            actionState = .failed(UIError(error, operation: "导出脱敏诊断"))
            return nil
        }
    }

    private func loadActivation(instance: Instance, records: [GenerationRecord]) async {
        activation = nil
        runtime = nil
        guard let activationID = instance.currentActivationID,
              let record = records.first(where: { $0.kind == .activation && $0.id == activationID.rawValue }) else { return }
        do {
            let loadedActivation = try await Task.detached { try GenerationManifestReader.activation(record) }.value
            activation = loadedActivation
            if let runtimeRecord = records.first(where: { $0.kind == .runtime && $0.id == loadedActivation.runtimeGenerationID.rawValue }) {
                runtime = try await Task.detached { try GenerationManifestReader.runtime(runtimeRecord) }.value
            }
        } catch {
            loadState = .degraded(UIError(code: "generation.metadata_unreadable",
                                          problem: "当前 activation 或运行时元数据不可读。",
                                          impact: "精确版本与启动动作保持不可用。",
                                          nextStep: "查看日志并检查世代 manifest。",
                                          technicalDetails: String(describing: error)))
        }
    }

    private func performAction(_ successMessage: String, operation: @MainActor () async throws -> Void) async {
        actionState = .loading
        actionMessage = nil
        do {
            try await operation()
            actionMessage = successMessage
            actionState = .loaded
            if let instanceID { await load(instanceID: instanceID) }
        } catch {
            actionState = .failed(UIError(error, operation: "实例操作"))
        }
    }

    private func actionError(_ code: String, _ message: String) -> UIError {
        UIError(code: code, problem: message, impact: "操作未执行。", nextStep: "修正前置条件后重试。", isRetryable: false)
    }
}
