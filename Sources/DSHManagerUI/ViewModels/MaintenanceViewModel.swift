import DSHManagerCore
import Foundation
import Observation

public enum MaintenanceTab: String, CaseIterable, Identifiable, Sendable {
    case updates, backups, cache, repair
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .updates: return "更新与回滚"
        case .backups: return "备份与恢复"
        case .cache: return "缓存与存储"
        case .repair: return "诊断修复"
        }
    }
}

public struct MaintenanceStep: Identifiable, Equatable, Sendable {
    public enum Status: String, Sendable { case upcoming, active, complete, failed }
    public let id: String
    public let title: String
    public let status: Status
    public let detail: String?
}

@MainActor
@Observable
public final class MaintenanceViewModel {
    private let services: ManagerServices
    public private(set) var instances: [Instance] = []
    public private(set) var transactions: [UpdateTransaction] = []
    public private(set) var backups: [Backup] = []
    public private(set) var runtimes: [NodeRuntimeIdentity] = []
    public private(set) var projections: [InstanceStateProjection] = []
    public private(set) var loadState: UILoadState = .idle
    public private(set) var operationState: UILoadState = .idle
    public private(set) var operationMessage: String?
    public var selectedTab: MaintenanceTab = .updates
    public var selectedTransactionID: UpdateTransactionID?
    public var selectedBackupID: BackupID?
    public var selectedRuntimeID: NodeRuntimeID?

    public init(services: ManagerServices) {
        self.services = services
    }

    public var activeTransactions: [UpdateTransaction] { transactions.filter { $0.phase.isActive } }
    public var selectedTransaction: UpdateTransaction? {
        transactions.first { $0.id == selectedTransactionID } ?? activeTransactions.first ?? transactions.first
    }
    public var selectedBackup: Backup? { backups.first { $0.id == selectedBackupID } ?? backups.first }
    public var selectedRuntime: NodeRuntimeIdentity? { runtimes.first { $0.id == selectedRuntimeID } ?? runtimes.first }
    public var isBusy: Bool { operationState == .loading }
    public var storageSnapshots: [StorageUsage] { projections.compactMap(\.storage) }

    public func load() async {
        if loadState != .loaded { loadState = .loading }
        do {
            let loadedInstances = try await services.instances.snapshot()
            let loadedTransactions = try await services.updates.history(instanceID: nil)
            let loadedBackups = try await services.backups.list(instanceID: nil)
            let loadedRuntimes = try await services.nodes.installedRuntimes()
            instances = loadedInstances
            transactions = loadedTransactions.sorted { $0.updatedAt > $1.updatedAt }
            backups = loadedBackups.sorted { $0.createdAt > $1.createdAt }
            runtimes = loadedRuntimes.sorted { $0.version.description > $1.version.description }
            if let reader = services.states {
                projections = try await reader.projections()
            } else {
                projections = []
            }
            if selectedTransactionID == nil || !transactions.contains(where: { $0.id == selectedTransactionID }) {
                selectedTransactionID = activeTransactions.first?.id ?? transactions.first?.id
            }
            if selectedBackupID == nil || !backups.contains(where: { $0.id == selectedBackupID }) {
                selectedBackupID = backups.first?.id
            }
            if selectedRuntimeID == nil || !runtimes.contains(where: { $0.id == selectedRuntimeID }) {
                selectedRuntimeID = runtimes.first?.id
            }
            loadState = services.states == nil ? .degraded(UIError(
                code: "ui.state_source_unavailable",
                problem: "权威状态快照来源未注入。",
                impact: "维护页不推断实例健康或存储新鲜度。",
                nextStep: "注入 InstanceStateReading 后重新读取。",
                isRetryable: false)) : .loaded
        } catch {
            loadState = transactions.isEmpty && backups.isEmpty ? .failed(UIError(error, operation: "读取维护记录")) : .degraded(UIError(error, operation: "刷新维护记录"))
        }
    }

    public func checkUpdate(instanceID: InstanceID, channel: SourceChannel) async {
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            _ = try await services.updates.check(instanceID: instanceID, channel: channel, forceRefresh: true)
            operationMessage = "已完成动态更新检查。"
            operationState = .loaded
            await load()
        } catch {
            operationState = .failed(UIError(error, operation: "检查可用版本"))
        }
    }

    public func cancel(_ transaction: UpdateTransaction) async {
        guard canCancel(transaction) else { return }
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let updated = try await services.updates.cancel(transaction.id)
            operationMessage = "事务已回到安全阶段。"
            operationState = .loaded
            replace(updated)
        } catch {
            operationState = .failed(UIError(error, operation: "取消维护事务"))
        }
    }

    public func createBackup(instanceID: InstanceID, scope: [BackupScope]) async {
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let backup = try await services.backups.create(instanceID: instanceID, kind: .manual, scope: scope)
            selectedBackupID = backup.id
            selectedTab = .backups
            operationMessage = "备份保护记录已创建。"
            operationState = .loaded
            await load()
        } catch {
            operationState = .failed(UIError(error, operation: "创建备份"))
        }
    }

    public func verifyBackup(_ backup: Backup) async -> BackupManifest? {
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let manifest = try await services.backups.verify(backup.id)
            operationMessage = "备份完整性与权限已验证。"
            operationState = .loaded
            return manifest
        } catch {
            operationState = .failed(UIError(error, operation: "验证备份"))
            return nil
        }
    }

    public func restoreVersion(for backup: Backup) async -> String? {
        guard let id = backup.sourceGenerationID,
              let records = try? await services.instances.generations(instanceID: backup.instanceID),
              let record = records.first(where: { $0.kind == .runtime && $0.id == id.rawValue }),
              let runtime = try? await Task.detached(operation: { try GenerationManifestReader.runtime(record) }).value,
              runtime.instanceID == backup.instanceID else { return nil }
        return runtime.release.prepared.candidate.version.description
    }

    public func restore(_ backup: Backup, options: RestoreOptions) async -> RestoreReport? {
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            let report = try await services.backups.restore(backup.id, options: options)
            operationMessage = "恢复完成，数据世代 \(report.dataGenerationID.rawValue) 已保留。"
            operationState = .loaded
            await load()
            return report
        } catch {
            operationState = .failed(UIError(error, operation: "恢复备份"))
            return nil
        }
    }

    public func cleanCache() async -> PruneReport? {
        operationState = .loading
        defer { if operationState == .loading { operationState = .idle } }
        do {
            guard let cleaning = services.cacheCleaning else {
                throw UIError(code: "cache.cleaning_unavailable",
                              problem: "缓存清理服务未注入。",
                              impact: "未删除任何运行时、备份或缓存。",
                              nextStep: "在组合根注入 CacheCleaningServicing 后重试。",
                              isRetryable: false)
            }
            let protectedRuntimes = await protectedRuntimeIDs()
            let newestCompleteBackup = backups.filter { $0.state == .complete }.sorted { $0.createdAt > $1.createdAt }.first
            let report = try await cleaning.clean(protectedRuntimeIDs: protectedRuntimes,
                                                   protectedBackupIDs: newestCompleteBackup.map { [$0.id] } ?? [])
            operationMessage = "缓存清理完成；当前、上一代与回滚点保持保护。"
            operationState = .loaded
            await load()
            return report
        } catch {
            operationState = .failed(UIError(error, operation: "清理缓存"))
            return nil
        }
    }

    public func timeline(for transaction: UpdateTransaction) -> [MaintenanceStep] {
        if Self.isFailure(transaction.phase) {
            return [MaintenanceStep(id: "failure",
                                    title: transaction.phase.displayLabel,
                                    status: .failed,
                                    detail: transaction.progress.message.isEmpty ? transaction.phase.serializedName : transaction.progress.message)]
        }
        let steps: [(String, String)] = [
            ("resolving", "解析精确版本"),
            ("downloading", "下载并校验"),
            ("staging", "npm 安装与审计"),
            ("ready", "READY"),
            ("preflight", "预检与确认"),
            ("stopping", "停止实例"),
            ("backup", "创建备份"),
            ("data", "准备数据世代"),
            ("smoke", "Smoke 测试"),
            ("switching", "Activation 切换"),
            ("restarting", "重启"),
            ("health", "健康观察"),
            ("committed", "提交")
        ]
        let currentIndex = Self.stepIndex(for: transaction.phase)
        return steps.enumerated().map { index, step in
            let status: MaintenanceStep.Status
            if index < currentIndex {
                status = .complete
            } else if index == currentIndex {
                status = transaction.phase.isActive ? .active : .complete
            } else {
                status = .upcoming
            }
            return MaintenanceStep(id: step.0,
                                   title: step.1,
                                   status: status,
                                   detail: index == currentIndex ? transaction.progress.message.nilIfEmpty ?? transaction.phase.displayLabel : nil)
        }
    }

    public func canCancel(_ transaction: UpdateTransaction) -> Bool {
        transaction.phase.isUserCancellable
    }

    private func replace(_ transaction: UpdateTransaction) {
        if let index = transactions.firstIndex(where: { $0.id == transaction.id }) {
            transactions[index] = transaction
        } else {
            transactions.insert(transaction, at: 0)
        }
    }

    private static func stepIndex(for phase: UpdatePhase) -> Int {
        switch phase {
        case .idle, .checking, .updateAvailable: return 0
        case .downloading: return 1
        case .verifying, .stagingInstall: return 2
        case .ready: return 3
        case .preflight, .deferred: return 4
        case .stopping: return 5
        case .backingUp: return 6
        case .preparingData: return 7
        case .smokeTesting: return 8
        case .switching: return 9
        case .restarting: return 10
        case .healthObserving: return 11
        case .committed: return 12
        case .rollingBack: return 9
        case .retryableError, .recoveryRequired: return 4
        }
    }

    private static func isFailure(_ phase: UpdatePhase) -> Bool {
        if case .retryableError = phase { return true }
        if case .recoveryRequired = phase { return true }
        return false
    }

    private func protectedRuntimeIDs() async -> Set<NodeRuntimeID> {
        var protected: Set<NodeRuntimeID> = []
        for instance in instances {
            guard let records = try? await services.instances.generations(instanceID: instance.id) else {
                return Set(runtimes.map(\.id))
            }
            var requiredGenerationIDs: Set<RuntimeGenerationID> = []
            for activationID in [instance.currentActivationID, instance.previousActivationID].compactMap({ $0 }) {
                guard let record = records.first(where: { $0.kind == .activation && $0.id == activationID.rawValue }),
                      let activation = try? await Task.detached(operation: { try GenerationManifestReader.activation(record) }).value else {
                    return Set(runtimes.map(\.id))
                }
                requiredGenerationIDs.insert(activation.runtimeGenerationID)
            }
            for record in records where record.kind == .runtime {
                do {
                    let runtime = try await Task.detached { try GenerationManifestReader.runtime(record) }.value
                    if runtime.state != .retained || requiredGenerationIDs.contains(runtime.id) {
                        protected.insert(runtime.node.id)
                    }
                } catch {
                    return Set(runtimes.map(\.id))
                }
            }
        }
        return protected
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
