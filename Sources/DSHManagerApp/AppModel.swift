import DSHManagerCore
import DSHManagerRuntime
import Foundation
import Observation

public protocol AppModelServicing: Sendable {
    func snapshot() async throws -> AppSnapshot
    func start(instanceID: InstanceID) async throws
    func stop(instanceID: InstanceID, policy: StopPolicy) async throws
    func restart(instanceID: InstanceID) async throws
    func openWeb(instanceID: InstanceID) async throws
    func recover() async throws -> [RecoveryReport]
    func runningInstanceIDs() async throws -> [InstanceID]
    func detachAll() async
    func processEvent(_ event: DSHManagerRuntime.ProcessEvent) async
    func exportDiagnostics(instanceID: InstanceID?) async throws -> DiagnosticExportReport
    func checkUpdates() async throws
}

public extension AppModelServicing {
    func processEvent(_ event: DSHManagerRuntime.ProcessEvent) async {}
    func checkUpdates() async throws {}
}

public struct AppSnapshot: Sendable, Hashable {
    public struct Row: Sendable, Hashable, Identifiable {
        public let instance: Instance
        public let state: DisplayState
        public let observedAt: Date
        public let uptime: Duration?
        public let exactVersion: String?
        public let taskEvidence: TaskEvidence
        public var id: InstanceID { instance.id }
    }
    public let rows: [Row]
    public let observedAt: Date
    public let hasError: Bool
    public let errorSummary: String?
}

@MainActor
public final class LiveAppModelServices: AppModelServicing {
    let root: CompositionRoot
    private var exits: [InstanceID: ProcessExit] = [:]
    private var displayVersions: [ActivationID: String] = [:]
    private var launchedHandles: [InstanceID: ProcessHandle] = [:]
    public init(root: CompositionRoot) { self.root = root }

    public func processEvent(_ event: DSHManagerRuntime.ProcessEvent) async {
        switch event {
        case .launched(let handle):
            launchedHandles[handle.instanceID] = handle
            exits[handle.instanceID] = nil
        case .exited(let instanceID, let launchID, let exit):
            guard launchedHandles[instanceID]?.launchID == launchID else { return }
            exits[instanceID] = exit
            launchedHandles[instanceID] = nil
        case .detached(let id):
            launchedHandles[id] = nil
        default: break
        }
    }

    public func snapshot() async throws -> AppSnapshot {
        let instances = try await root.instances.snapshot()
        let now = Date()
        let reader = LiveInstanceStateReader(root: root)
        let phases = try await reader.updatePhases()
        let currentActivations = Set(instances.compactMap(\.currentActivationID))
        displayVersions = displayVersions.filter { currentActivations.contains($0.key) }
        var rows: [AppSnapshot.Row] = []
        for instance in instances {
            let handle = await observedHandle(for: instance.id)
            let metrics = await root.supervisor.metrics(for: instance.id)
            let projection = await reader.projection(for: instance, handle: handle, lastExit: exits[instance.id],
                                                     phase: phases[instance.id] ?? .idle, at: now)
            let state = DisplayStateProjection.project(projection, now: now)
            let exactVersion: String?
            if let activationID = instance.currentActivationID, let cached = displayVersions[activationID] {
                exactVersion = cached
            } else if let activationID = instance.currentActivationID,
                      let activation = try? await root.generations.activation(id: activationID),
                      let runtime = try? await root.generations.runtime(id: activation.runtimeGenerationID) {
                let version = runtime.release.prepared.candidate.version.description
                displayVersions[activationID] = version
                exactVersion = version
            } else { exactVersion = nil }
            rows.append(AppSnapshot.Row(instance: instance, state: state, observedAt: now,
                                        uptime: metrics?.uptime, exactVersion: exactVersion,
                                        taskEvidence: .unsupported(observedAt: now)))
        }
        return AppSnapshot(rows: rows, observedAt: now, hasError: false, errorSummary: nil)
    }

    public func start(instanceID: InstanceID) async throws {
        let instance = try await instance(instanceID)
        guard let activationID = instance.currentActivationID else {
            throw WebError(code: "instance.activation_missing", message: "The instance has no installed activation.",
                           diagnosticContext: .empty, isRetryable: false,
                           userImpact: "The instance was not started.", recoveryActions: [.manualRecovery])
        }
        let activation = try await root.generations.activation(id: activationID)
        _ = try await root.supervisor.start(instance: instance, activation: activation, options: launchOptions(instance))
    }

    public func stop(instanceID: InstanceID, policy: StopPolicy) async throws {
        _ = try await root.supervisor.stop(instanceID: instanceID, policy: policy)
    }

    public func restart(instanceID: InstanceID) async throws {
        let instance = try await instance(instanceID)
        guard let activationID = instance.currentActivationID else {
            throw WebError(code: "instance.activation_missing", message: "The instance has no installed activation.",
                           diagnosticContext: .empty, isRetryable: false,
                           userImpact: "The instance was not restarted.", recoveryActions: [.manualRecovery])
        }
        let activation = try await root.generations.activation(id: activationID)
        _ = try await root.supervisor.restart(instance: instance, activation: activation, options: launchOptions(instance))
    }

    public func openWeb(instanceID: InstanceID) async throws {
        _ = try await instance(instanceID)
        guard let handle = await root.supervisor.handle(for: instanceID) else {
            throw WebError(code: "web.instance_stopped", message: "Start the instance before opening Web.",
                           diagnosticContext: .empty, isRetryable: false,
                           userImpact: "No Web window was opened.", recoveryActions: [.retry])
        }
        try await root.startupEvidence.openWeb(for: handle, health: root.health, using: root.webOpening)
    }

    public func recover() async throws -> [RecoveryReport] {
        let reports = try await root.updates.recoverInterruptedTransactions()
        await root.autoStart.preserveStoppedAfterRecovery(reports.compactMap(\.preservedStoppedInstanceID))
        guard !reports.contains(where: { $0.outcome == .recoveryRequired }) else { return reports }
        _ = try await root.autoStart.restore()
        return reports
    }
    public func runningInstanceIDs() async throws -> [InstanceID] {
        let instances = try await root.instances.snapshot()
        var result: [InstanceID] = []
        for instance in instances {
            if await observedHandle(for: instance.id) != nil { result.append(instance.id); continue }
            switch try await root.launchRecords.unattachedLiveness(instanceID: instance.id) {
            case .exited, .stopped: continue
            default: result.append(instance.id)
            }
        }
        return result
    }
    private func observedHandle(for id: InstanceID) async -> ProcessHandle? {
        if let handle = await root.supervisor.handle(for: id) { return handle }
        return try? await root.supervisor.adopt(instanceID: id)
    }
    public func detachAll() async {
        let instances = (try? await root.instances.snapshot()) ?? []
        for instance in instances { await root.supervisor.detach(instanceID: instance.id) }
    }
    public func exportDiagnostics(instanceID: InstanceID?) async throws -> DiagnosticExportReport {
        try await root.diagnostics.export(DiagnosticExportRequest(instanceID: instanceID))
    }
    public func checkUpdates() async throws {
        let instances = try await root.instances.snapshot()
        for instance in instances {
            _ = try await root.updates.check(instanceID: instance.id, channel: instance.desiredChannel, forceRefresh: true)
        }
    }
    private func instance(_ id: InstanceID) async throws -> Instance {
        guard let value = try await root.instances.instance(id: id) else {
            throw WebError(code: "instance.missing", message: "The instance no longer exists.",
                           diagnosticContext: .empty, isRetryable: false,
                           userImpact: "The action was not performed.", recoveryActions: [.retry])
        }
        return value
    }
    private func launchOptions(_ instance: Instance) -> LaunchOptions {
        let port: UInt16? = if case .fixed(let value) = instance.portPolicy { value } else { nil }
        return LaunchOptions(requestedPort: port, noOpen: true)
    }
}

@MainActor
@Observable
public final class AppModel {
    public private(set) var snapshot = AppSnapshot(rows: [], observedAt: .distantPast, hasError: false, errorSummary: nil)
    public private(set) var isLoading = true
    public private(set) var recoveryCompleted = false
    public private(set) var recoveryReports: [RecoveryReport] = []
    public private(set) var isRecovering = false
    public private(set) var busyInstanceIDs: Set<InstanceID> = []
    public private(set) var lastActionMessage: String?
    private var services: any AppModelServicing
    private var bootstrap: RecoveryBootstrap
    private var processTask: Task<Void, Never>?
    private var logTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var lastProcessSequence: UInt64 = 0
    private var lastLogSequence: UInt64 = 0

    public init(services: any AppModelServicing,
                processEvents: EventBus<DSHManagerRuntime.ProcessEvent> = EventBus(),
                logEvents: EventBus<LogEvent> = EventBus(),
                bootstrap: RecoveryBootstrap? = nil) {
        self.services = services
        self.processEventSource = processEvents
        self.logEventSource = logEvents
        self.bootstrap = bootstrap ?? RecoveryBootstrap(recover: { try await services.recover() })
    }

    public func start() async {
        await performRecovery()
        await subscribe()
    }
    public func stop() {
        refreshTask?.cancel()
        processTask?.cancel()
        logTask?.cancel()
        refreshTask = nil
        processTask = nil
        logTask = nil
    }
    public func refresh() async { await performRecoveryIfNeeded(); await loadSnapshot() }

    public func performRecoveryIfNeeded() async {
        guard !recoveryCompleted else { return }
        await performRecovery()
    }
    private func performRecovery() async {
        guard !isRecovering else { return }
        isRecovering = true
        defer { isRecovering = false }
        do {
            recoveryReports = try await bootstrap.recover()
            recoveryCompleted = !recoveryReports.contains { $0.outcome == .recoveryRequired }
            if let reason = recoveryReports.first(where: { $0.outcome == .recoveryRequired })?.reason {
                lastActionMessage = "恢复需要处理：\(reason)"
            }
            await loadSnapshot()
        } catch {
            recoveryCompleted = false
            record(error)
            await loadSnapshot()
        }
    }

    public func start(instanceID: InstanceID) async {
        await command(instanceID: instanceID, { try await self.services.start(instanceID: instanceID) })
    }
    public func stop(instanceID: InstanceID, policy: StopPolicy = .graceful(timeout: .seconds(10))) async {
        await command(instanceID: instanceID, { try await self.services.stop(instanceID: instanceID, policy: policy) })
    }
    public func restart(instanceID: InstanceID) async {
        await command(instanceID: instanceID, { try await self.services.restart(instanceID: instanceID) })
    }
    public func openWeb(instanceID: InstanceID) async {
        await command(instanceID: instanceID, { try await self.services.openWeb(instanceID: instanceID) })
    }
    public func report(_ message: String) { lastActionMessage = message }
    func replaceWith(_ replacement: AppModel) {
        snapshot = replacement.snapshot
        isLoading = replacement.isLoading
        recoveryCompleted = replacement.recoveryCompleted
        recoveryReports = replacement.recoveryReports
        lastActionMessage = replacement.lastActionMessage
        services = replacement.services
        processEventSource = replacement.processEventSource
        logEventSource = replacement.logEventSource
        bootstrap = replacement.bootstrap
    }
    public func exportDiagnostics(instanceID: InstanceID?) async {
        do {
            let report = try await services.exportDiagnostics(instanceID: instanceID)
            lastActionMessage = "诊断已导出：\(report.url.lastPathComponent)"
        } catch { record(error) }
    }
    public func checkUpdates() async {
        do {
            try await services.checkUpdates()
            lastActionMessage = "已检查所有实例的动态 Registry 更新。"
        } catch { record(error) }
    }

    private func command(instanceID: InstanceID, _ operation: @escaping @Sendable () async throws -> Void) async {
        guard recoveryCompleted else {
            lastActionMessage = recoveryReports.contains { $0.outcome == .recoveryRequired }
                ? "请先在维护页检查待恢复事务，再操作实例。" : "正在恢复实例状态，请稍后再试。"
            return
        }
        guard !busyInstanceIDs.contains(instanceID) else { return }
        busyInstanceIDs.insert(instanceID)
        defer { busyInstanceIDs.remove(instanceID) }
        do { try await operation(); await loadSnapshot() } catch { record(error) }
    }
    private func subscribe() async {
        guard processTask == nil, logTask == nil else { return }
        let processBus = processEventSource!
        let processSubscription = await processBus.subscribe()
        processTask = Task { [weak self] in
            for await envelope in processSubscription {
                guard !Task.isCancelled else { return }
                await self?.consumeProcess(envelope)
            }
        }
        let logBus = logEventSource!
        let logSubscription = await logBus.subscribe()
        logTask = Task { [weak self] in
            for await envelope in logSubscription {
                guard !Task.isCancelled else { return }
                await self?.consumeLog(envelope)
            }
        }
    }
    private var processEventSource: EventBus<DSHManagerRuntime.ProcessEvent>?
    private var logEventSource: EventBus<LogEvent>?

    private func consumeProcess(_ envelope: EventEnvelope<DSHManagerRuntime.ProcessEvent>) async {
        await services.processEvent(envelope.event)
        if let gap = envelope.gap(after: lastProcessSequence) {
            lastActionMessage = "事件序号存在缺口，正在重新读取权威快照（缺失 \(gap.missingCount) 条）。"
        }
        lastProcessSequence = envelope.sequence
        scheduleRefresh()
    }
    private func consumeLog(_ envelope: EventEnvelope<LogEvent>) async {
        if let gap = envelope.gap(after: lastLogSequence) {
            lastActionMessage = "日志事件存在缺口，正在重新读取权威快照（缺失 \(gap.missingCount) 条）。"
        }
        lastLogSequence = envelope.sequence
    }
    private func scheduleRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            await self?.loadSnapshot()
            self?.refreshTask = nil
        }
    }
    private func loadSnapshot() async {
        do {
            let next = try await services.snapshot()
            guard !Task.isCancelled else { return }
            snapshot = next
            isLoading = false
        } catch {
            snapshot = AppSnapshot(rows: snapshot.rows, observedAt: snapshot.observedAt,
                                   hasError: true, errorSummary: Self.safeSummary(error))
            isLoading = false
        }
    }
    private func record(_ error: any Error) {
        if let domain = error as? any DomainError { lastActionMessage = "\(domain.userImpact) \(domain.recoveryActions.map(\.rawValue).joined(separator: "、"))" }
        else { lastActionMessage = "操作未完成；状态未改变。请重试或导出诊断。" }
    }
    private static func safeSummary(_ error: any Error) -> String {
        if let domain = error as? any DomainError { return "\(domain.message) \(domain.userImpact)" }
        return "无法读取实例状态。已保留上次快照。请重试或导出诊断。"
    }
}
