import DSHManagerCore
import Foundation
import Observation

public enum LineageRole: String, Sendable {
    case current, previous, staged, rollbackCandidate, failed, historical
    public var label: String {
        switch self {
        case .current: return "当前"
        case .previous: return "上一代"
        case .staged: return "已安装，未激活"
        case .rollbackCandidate: return "回滚候选"
        case .failed: return "失败"
        case .historical: return "历史"
        }
    }
}

public struct LineageNode: Identifiable, Equatable, Sendable {
    public let id: RuntimeGenerationID
    public let generation: RuntimeGeneration?
    public let activationID: ActivationID?
    public let exactVersion: String?
    public let activatedAt: Date?
    public let createdAt: Date
    public let nodeVersion: String?
    public let nodeABI: String?
    public let manifestHash: String?
    public let role: LineageRole
    public let backups: [Backup]
    public let sourceChannel: SourceChannel?
    public let resolvedAt: Date?
    public let metadataIssue: String?

    public var accessibilityLabel: String {
        let version = exactVersion ?? "元数据缺失"
        let activated = activatedAt.map(Self.formatter.string) ?? "尚未激活"
        return "世代 \(id.rawValue)，精确版本 \(version)，\(role.label)，激活于 \(activated)，关联 \(backups.count) 个备份"
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

@MainActor
@Observable
public final class VersionLineageViewModel {
    private let services: ManagerServices
    public private(set) var instances: [Instance] = []
    public private(set) var nodes: [LineageNode] = []
    public private(set) var backups: [Backup] = []
    public private(set) var channels: [ChannelDescriptor] = []
    public private(set) var loadState: UILoadState = .idle
    public private(set) var operationState: UILoadState = .idle
    public private(set) var preparedTransaction: UpdateTransaction?
    public private(set) var candidate: RegistryCandidate?
    public private(set) var historicalCandidate: RegistryCandidate?
    public private(set) var lastVerification: (id: RuntimeGenerationID, verifiedAt: Date)?
    private var latestLoad = UUID()
    public var selectedInstanceID: InstanceID? {
        didSet {
            guard selectedInstanceID != oldValue else { return }
            nodes = []
            selectedNodeID = nil
            preparedTransaction = nil
            historicalCandidate = nil
            candidate = nil
            operationState = .idle
        }
    }
    public var selectedNodeID: RuntimeGenerationID?
    public var selectedChannelID: String? {
        didSet { if selectedChannelID != oldValue { candidate = nil } }
    }
    public var historicalVersionText = "" {
        didSet { if historicalVersionText != oldValue { historicalCandidate = nil } }
    }

    public init(services: ManagerServices) {
        self.services = services
    }

    public var isLoading: Bool { loadState == .loading }
    public var selectedInstance: Instance? { instances.first { $0.id == selectedInstanceID } }
    public var selectedNode: LineageNode? { nodes.first { $0.id == selectedNodeID } ?? nodes.first }
    public var selectedChannel: ChannelDescriptor? { channels.first { $0.id == selectedChannelID } ?? channels.first }
    public var isBusy: Bool {
        if operationState == .loading { return true }
        guard let phase = preparedTransaction?.phase else { return false }
        switch phase {
        case .idle, .ready, .deferred, .retryableError, .committed, .recoveryRequired, .updateAvailable:
            return false
        default:
            return phase.isActive
        }
    }
    public var packageName: String? {
        if let name = services.registryPackageName { return name }
        return nodes.compactMap(\.generation).first?.release.prepared.candidate.packageName
    }

    public func load(instanceID: InstanceID? = nil) async {
        let request = UUID()
        latestLoad = request
        if let instanceID { selectedInstanceID = instanceID }
        if loadState != .loaded { loadState = .loading }
        do {
            let loadedInstances = try await services.instances.snapshot()
            guard request == latestLoad else { return }
            instances = loadedInstances
            if let instanceID {
                selectedInstanceID = instanceID
            } else if selectedInstanceID == nil || !loadedInstances.contains(where: { $0.id == selectedInstanceID }) {
                selectedInstanceID = loadedInstances.first?.id
            }
            guard let selectedInstanceID, let instance = loadedInstances.first(where: { $0.id == selectedInstanceID }) else {
                nodes = []
                backups = []
                channels = []
                loadState = .loaded
                return
            }
            let records = try await services.instances.generations(instanceID: instance.id)
            let loadedBackups = try await services.backups.list(instanceID: instance.id)
            let loadedNodes = try await buildNodes(instance: instance, records: records, backups: loadedBackups)
            let history = try await services.updates.history(instanceID: instance.id)
            guard request == latestLoad, self.selectedInstanceID == instance.id else { return }
            backups = loadedBackups
            nodes = loadedNodes
            preparedTransaction = history.max(by: { $0.updatedAt < $1.updatedAt })
            if selectedNodeID == nil || !nodes.contains(where: { $0.id == selectedNodeID }) {
                selectedNodeID = nodes.first { $0.role == .current }?.id ?? nodes.first?.id
            }
            loadState = .loaded
        } catch {
            guard request == latestLoad else { return }
            loadState = nodes.isEmpty ? .failed(UIError(error, operation: "读取版本世代")) : .degraded(UIError(error, operation: "刷新版本世代"))
        }
    }

    public func checkChannels(forceRefresh: Bool = false) async {
        guard let packageName else {
            operationState = .failed(UIError(code: "registry.package_unavailable",
                                             problem: "Registry 包名来源未注入，且当前没有已安装世代。",
                                             impact: "无法枚举动态渠道。",
                                             nextStep: "在组合根注入官方 Registry 包名后重试。",
                                             isRetryable: false))
            return
        }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let loaded = try await services.registry.availableChannels(packageName: packageName, forceRefresh: forceRefresh)
            channels = loaded.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if selectedChannelID == nil || !channels.contains(where: { $0.id == selectedChannelID }) {
                selectedChannelID = channels.first?.id
            }
            operationState = .loaded
        } catch {
            operationState = .failed(UIError(error, operation: "解析 Registry 渠道"))
        }
    }

    public func resolveSelectedChannel(forceRefresh: Bool = false) async {
        guard let channel = selectedChannel, let packageName, selectedInstanceID != nil else { return }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let resolved = try await services.registry.resolve(.npmDistTag(name: channel.name), packageName: packageName, forceRefresh: forceRefresh)
            guard selectedChannelID == channel.id else { return }
            candidate = resolved
            operationState = .loaded
        } catch {
            operationState = .failed(UIError(error, operation: "解析精确版本"))
        }
    }

    public func prepareSelectedChannel() async {
        guard let channel = selectedChannel else { return }
        await prepare(.npmDistTag(name: channel.name))
    }

    public func prepareHistoricalVersion() async {
        guard let version = SemanticVersion(historicalVersionText), historicalCandidate?.version == version else { return }
        await prepare(.exact(version))
    }

    private func prepare(_ source: SourceChannel) async {
        guard let instanceID = selectedInstanceID else { return }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let availability = try await services.updates.check(instanceID: instanceID, channel: source, forceRefresh: true)
            let refreshed = availability.candidate
            guard selectedInstanceID == instanceID else { return }
            switch source {
            case .npmDistTag(let name):
                guard selectedChannel?.name == name else { return }
                candidate = refreshed
            case .exact(let version):
                guard SemanticVersion(historicalVersionText) == version, refreshed.version == version else { return }
                historicalCandidate = refreshed
            }
            let transaction = try await LifecycleScriptReview.$request.withValue(LifecycleScriptReviewPanel.confirm) {
                try await services.updates.prepare(instanceID: instanceID, target: refreshed)
            }
            guard selectedInstanceID == instanceID else { return }
            preparedTransaction = transaction
            if case .ready = transaction.phase {
                operationState = .loaded
            } else {
                operationState = .failed(UIError(
                    code: "update.prepare_incomplete",
                    problem: "安装准备未进入 READY。",
                    impact: "没有可激活的精确目标。",
                    nextStep: "查看维护页中的真实事务阶段与诊断。"))
            }
        } catch {
            operationState = .failed(UIError(error, operation: "准备精确版本安装"))
        }
    }

    public var activationMessage: String {
        if case .failed(let error) = operationState { return error.problem }
        guard let transaction = preparedTransaction else { return "未找到已准备的事务。" }
        return transaction.phase.serializedName == "COMMITTED" ? "版本切换已完成。" : "当前事务阶段为 " + transaction.phase.serializedName
    }

    public func activatePrepared(_ transactionID: UpdateTransactionID, confirmation: InstallConfirmation) async {
        guard confirmation.canActivate, let transaction = preparedTransaction, transaction.id == transactionID,
              transaction.instanceID == selectedInstanceID else {
            operationState = .failed(UIError(code: "update.selection_changed", problem: "所选实例或安装事务已改变。", impact: "原确认已失效。", nextStep: "重新选择已准备的版本。"))
            return
        }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let updated = try await services.updates.install(transaction.id, confirmation: confirmation)
            preparedTransaction = updated
            operationState = .loaded
            await load(instanceID: selectedInstanceID)
        } catch {
            operationState = .failed(UIError(error, operation: "激活精确版本"))
        }
    }

    public func resolveHistoricalVersion() async {
        guard let version = SemanticVersion(historicalVersionText), let packageName else {
            operationState = .failed(UIError(code: "registry.invalid_exact_version",
                                             problem: historicalVersionText.isEmpty ? "请输入历史精确版本。" : "历史精确版本格式无效。",
                                             impact: "未解析任何安装目标。",
                                             nextStep: "输入包含预发布后缀的完整 semver。",
                                             isRetryable: false))
            return
        }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let resolved = try await services.registry.refreshMetadata(for: version, packageName: packageName, forceRefresh: true)
            guard SemanticVersion(historicalVersionText) == version else { return }
            historicalCandidate = resolved
            operationState = .loaded
        } catch {
            operationState = .failed(UIError(error, operation: "解析历史精确版本"))
        }
    }

    public func activateHistorical(_ activationID: ActivationID, confirmation: InstallConfirmation) async {
        guard confirmation.canActivate, let instance = selectedInstance, instance.currentActivationID != activationID,
              nodes.contains(where: { $0.activationID == activationID }) else {
            operationState = .failed(UIError(code: "update.selection_changed", problem: "历史激活已不属于当前选择。", impact: "原确认已失效。", nextStep: "重新选择可回滚的世代。"))
            return
        }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let transaction = try await services.updates.activateHistorical(activationID, confirmation: confirmation)
            preparedTransaction = transaction
            operationState = .loaded
            await load(instanceID: selectedInstanceID)
        } catch {
            operationState = .failed(UIError(error, operation: "激活历史世代"))
        }
    }

    public func verify(_ node: LineageNode) async {
        guard let generation = node.generation, let verification = services.verification else {
            operationState = .failed(UIError(code: "verification.source_unavailable",
                                             problem: "世代完整性验证服务未注入。",
                                             impact: "界面没有把本地元数据读取冒充完整性验证。",
                                             nextStep: "在组合根注入 GenerationVerificationServicing。",
                                             isRetryable: false))
            return
        }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let verifiedAt = try await verification.verify(generation.id)
            lastVerification = (generation.id, verifiedAt)
            operationState = .loaded
        } catch {
            operationState = .failed(UIError(error, operation: "验证世代完整性"))
        }
    }

    public var comparisonText: String? {
        guard let selectedNode, let current = nodes.first(where: { $0.role == .current }) else { return nil }
        if selectedNode.id == current.id { return "当前世代" }
        return "版本 \(current.exactVersion ?? "缺失") → \(selectedNode.exactVersion ?? "缺失")；" +
            "Node \(current.nodeVersion ?? "缺失") → \(selectedNode.nodeVersion ?? "缺失")；" +
            "锁文件 \(current.manifestHash ?? "缺失") → \(selectedNode.manifestHash ?? "缺失")"
    }

    private func buildNodes(instance: Instance,
                            records: [GenerationRecord],
                            backups: [Backup]) async throws -> [LineageNode] {
        var activations: [ActivationRecord] = []
        for record in records where record.kind == .activation {
            activations.append(try await Task.detached { try GenerationManifestReader.activation(record) }.value)
        }
        let currentID = instance.currentActivationID.flatMap { id in activations.first { $0.id == id } }
        let previousID = instance.previousActivationID.flatMap { id in activations.first { $0.id == id } }
        var result: [LineageNode] = []
        for record in records where record.kind == .runtime {
            let generationID = RuntimeGenerationID(record.id)
            let relatedActivations = activations.filter { $0.runtimeGenerationID == generationID }
                .sorted { ($0.activatedAt ?? $0.createdAt) > ($1.activatedAt ?? $1.createdAt) }
            let activation = relatedActivations.first { $0.id == currentID?.id }
                ?? relatedActivations.first { $0.id == previousID?.id }
                ?? relatedActivations.first
            let generation: RuntimeGeneration?
            let issue: String?
            do {
                generation = try await Task.detached { try GenerationManifestReader.runtime(record) }.value
                issue = nil
            } catch {
                generation = nil
                issue = "运行时元数据缺失或不可读"
            }
            let role: LineageRole
            if generation?.state == .quarantined {
                role = .failed
            } else if let currentID, activation?.id == currentID.id {
                role = .current
            } else if let previousID, activation?.id == previousID.id {
                role = .previous
            } else if activation == nil {
                role = .staged
            } else if record.isProtected || !backups.filter({ $0.sourceGenerationID == generationID && $0.state == .complete }).isEmpty {
                role = .rollbackCandidate
            } else {
                role = .historical
            }
            result.append(LineageNode(id: generationID,
                                      generation: generation,
                                      activationID: activation?.id,
                                      exactVersion: generation?.release.prepared.candidate.version.description,
                                      activatedAt: activation?.activatedAt ?? record.activatedAt,
                                      createdAt: generation?.createdAt ?? record.createdAt,
                                      nodeVersion: generation?.node.version.description,
                                      nodeABI: generation?.node.abi,
                                      manifestHash: generation?.manifestHash,
                                      role: role,
                                      backups: backups.filter { $0.sourceGenerationID == generationID },
                                      sourceChannel: generation?.release.prepared.candidate.channel,
                                      resolvedAt: generation?.release.prepared.candidate.resolvedAt,
                                      metadataIssue: issue))
        }
        return LineageOrdering.sorted(result)
    }
}

enum LineageOrdering {
    static func sorted(_ nodes: [LineageNode]) -> [LineageNode] {
        nodes.sorted { lhs, rhs in
            switch (lhs.activatedAt, rhs.activatedAt) {
            case let (left?, right?):
                if left == right { return lhs.id.rawValue < rhs.id.rawValue }
                return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                if lhs.createdAt == rhs.createdAt { return lhs.id.rawValue < rhs.id.rawValue }
                return lhs.createdAt > rhs.createdAt
            }
        }
    }
}
