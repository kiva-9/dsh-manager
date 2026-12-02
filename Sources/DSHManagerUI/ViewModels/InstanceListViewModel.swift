import DSHManagerCore
import Foundation
import Observation

public enum InstanceFilter: String, CaseIterable, Identifiable, Sendable {
    case all, attention, running, stopped
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: return "全部"
        case .attention: return "需关注"
        case .running: return "运行中"
        case .stopped: return "已停止"
        }
    }
}

public enum InstanceSort: String, CaseIterable, Identifiable, Sendable {
    case attentionThenName, name, lastVerified
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .attentionThenName: return "需关注 → 名称"
        case .name: return "名称"
        case .lastVerified: return "最后验证"
        }
    }
}

public struct InstanceListItem: Identifiable, Equatable, Sendable {
    public let instance: Instance
    public let projection: InstanceStateProjection
    public let exactVersion: String?
    public let nodeVersion: String?
    public let uptime: Duration?
    public let metadataIssue: String?
    public var id: InstanceID { instance.id }
    public var displayState: DisplayState { DisplayStateProjection.project(projection) }
    public var hasSharedRoots: Bool { !instance.sharedRoots.isEmpty }
}

@MainActor
@Observable
public final class InstanceListViewModel {
    private let services: ManagerServices
    public private(set) var items: [InstanceListItem] = []
    public private(set) var loadState: UILoadState = .idle
    public var selectedInstanceID: InstanceID?
    public var searchText = ""
    public var filter: InstanceFilter = .all
    public var sort: InstanceSort = .attentionThenName

    public init(services: ManagerServices) {
        self.services = services
    }

    public var isLoading: Bool { loadState == .loading }
    public var hasLoadedData: Bool { !items.isEmpty }
    public var resultCount: Int { visibleItems.count }
    public var hasActiveFilters: Bool { !searchText.isEmpty || filter != .all }

    public var visibleItems: [InstanceListItem] {
        items.filter { item in
            let matchesText = searchText.isEmpty || [
                item.instance.displayName,
                item.instance.profileName,
                item.exactVersion ?? "",
                item.instance.dshHome.rawValue,
                item.instance.agentsHome.rawValue,
                item.instance.id.rawValue
            ].contains { $0.localizedCaseInsensitiveContains(searchText) }
            guard matchesText else { return false }
            switch filter {
            case .all: return true
            case .attention: return item.displayState.needsAttention
            case .running: return item.displayState.isRunning
            case .stopped: return item.displayState.isStopped
            }
        }.sorted { lhs, rhs in
            switch sort {
            case .attentionThenName:
                if lhs.displayState.needsAttention != rhs.displayState.needsAttention {
                    return lhs.displayState.needsAttention
                }
                return lhs.instance.displayName.localizedStandardCompare(rhs.instance.displayName) == .orderedAscending
            case .name:
                return lhs.instance.displayName.localizedStandardCompare(rhs.instance.displayName) == .orderedAscending
            case .lastVerified:
                let left = lhs.projection.evidence.observedAt ?? .distantPast
                let right = rhs.projection.evidence.observedAt ?? .distantPast
                if left == right { return lhs.instance.id.rawValue < rhs.instance.id.rawValue }
                return left > right
            }
        }
    }

    public var selectedItem: InstanceListItem? {
        visibleItems.first { $0.id == selectedInstanceID } ?? visibleItems.first
    }

    public func select(_ instanceID: InstanceID?) {
        selectedInstanceID = instanceID
    }

    public func clearFilters() {
        searchText = ""
        filter = .all
    }

    public func load() async {
        loadState = .loading
        do {
            let instances = try await services.instances.snapshot()
            let transactions = (try? await services.updates.history(instanceID: nil)) ?? []
            var projections: [InstanceID: InstanceStateProjection]
            var stateIssue: UIError?
            do {
                if let reader = services.states {
                    projections = Dictionary(uniqueKeysWithValues: try await reader.projections().map { ($0.instanceID, $0) })
                } else {
                    var fallback: [InstanceID: InstanceStateProjection] = [:]
                    for instance in instances {
                        fallback[instance.id] = await UIStateFactory.fallbackProjection(instance: instance,
                                                                                          services: services,
                                                                                          transactions: transactions)
                    }
                    projections = fallback
                    stateIssue = UIError(code: "ui.state_source_unavailable",
                                         problem: "权威状态快照来源未注入。",
                                         impact: "列表只显示已读取的实例与有限进程证据，健康状态保持未确认。",
                                         nextStep: "在组合根注入 InstanceStateReading 后重新读取。",
                                         isRetryable: false)
                }
            } catch {
                projections = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.projection) })
                stateIssue = UIError(error, operation: "读取实例状态")
            }

            var loaded: [InstanceListItem] = []
            for instance in instances {
                let projection: InstanceStateProjection
                if let cached = projections[instance.id] {
                    projection = cached
                } else {
                    projection = await UIStateFactory.fallbackProjection(instance: instance,
                                                                         services: services,
                                                                         transactions: transactions)
                }
                let metadata = await Self.metadata(for: instance, services: services)
                let metrics = await services.supervisor.metrics(for: instance.id)
                loaded.append(InstanceListItem(instance: instance,
                                               projection: projection,
                                               exactVersion: metadata.version,
                                               nodeVersion: metadata.nodeVersion,
                                               uptime: metrics?.uptime,
                                               metadataIssue: metadata.issue))
            }
            items = loaded
            if let selectedInstanceID, !instances.contains(where: { $0.id == selectedInstanceID }) {
                self.selectedInstanceID = nil
            }
            loadState = stateIssue.map(UILoadState.degraded) ?? .loaded
        } catch {
            loadState = items.isEmpty ? .failed(UIError(error, operation: "读取实例列表")) : .degraded(UIError(error, operation: "刷新实例列表"))
        }
    }

    private static func metadata(for instance: Instance, services: ManagerServices) async -> (version: String?, nodeVersion: String?, issue: String?) {
        do {
            let records = try await services.instances.generations(instanceID: instance.id)
            guard let activationID = instance.currentActivationID,
                  let activationRecord = records.first(where: { $0.kind == .activation && $0.id == activationID.rawValue }) else {
                return (nil, nil, "尚未激活精确版本")
            }
            let activation = try await Task.detached { try GenerationManifestReader.activation(activationRecord) }.value
            guard let runtimeRecord = records.first(where: { $0.kind == .runtime && $0.id == activation.runtimeGenerationID.rawValue }) else {
                return (nil, nil, "运行时世代缺失")
            }
            let runtime = try await Task.detached { try GenerationManifestReader.runtime(runtimeRecord) }.value
            return (runtime.release.prepared.candidate.version.description, runtime.node.version.description, nil)
        } catch {
            return (nil, nil, "世代元数据不可读")
        }
    }
}
