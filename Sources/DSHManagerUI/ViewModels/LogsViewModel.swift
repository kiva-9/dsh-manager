import DSHManagerCore
import Foundation
import Observation

public enum LogTimeRange: String, CaseIterable, Identifiable, Sendable {
    case fifteenMinutes, oneHour, oneDay, all
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fifteenMinutes: return "最近 15 分钟"
        case .oneHour: return "最近 1 小时"
        case .oneDay: return "最近 24 小时"
        case .all: return "全部时间"
        }
    }
}

public enum LogConnectionState: String, Sendable {
    case disconnected, connecting, live, paused, degraded
    public var label: String {
        switch self {
        case .disconnected: return "未连接"
        case .connecting: return "正在连接"
        case .live: return "实时"
        case .paused: return "已暂停"
        case .degraded: return "连接降级"
        }
    }
}

@MainActor
@Observable
public final class LogsViewModel {
    private let services: ManagerServices
    public private(set) var events: [LogEvent] = []
    public private(set) var instances: [Instance] = []
    public private(set) var loadState: UILoadState = .idle
    public private(set) var connectionState: LogConnectionState = .disconnected
    public private(set) var lastReceivedAt: Date?
    public private(set) var bufferedEventCount = 0
    public private(set) var omittedEventCount = 0
    public private(set) var droppedEventCount: UInt64 = 0
    public private(set) var exportedURL: URL?
    public var selectedEventID: LogEventID?
    public var instanceFilter: InstanceID?
    public var levels: Set<LogLevel> = []
    public var sources: Set<LogSource> = []
    public var searchText = ""
    public var timeRange: LogTimeRange = .oneHour
    public var followLive = true
    public var renderLimit = 2_000

    private var subscription: EventSubscription<LogEvent>?
    private var streamTask: Task<Void, Never>?
    private var pendingEvents: [LogEvent] = []
    private var lastSequence: UInt64?
    private var seenIDs = Set<LogEventID>()

    public init(services: ManagerServices) {
        self.services = services
    }

    public var isPaused: Bool { connectionState == .paused }
    public var selectedEvent: LogEvent? { events.first { $0.id == selectedEventID } }
    public var hasActiveFilters: Bool {
        instanceFilter != nil || !levels.isEmpty || !sources.isEmpty || !searchText.isEmpty
    }
    public var instanceName: (InstanceID) -> String = { _ in "Manager" }

    public func load() async {
        if events.isEmpty { loadState = .loading }
        do {
            instances = try await services.instances.snapshot()
            instanceName = { [instances] id in instances.first { $0.id == id }?.displayName ?? "未知实例" }
            let loaded = try await services.logs.search(query(limit: max(renderLimit, 2_000)))
            events = loaded
            seenIDs.formUnion(loaded.map(\.id))
            lastReceivedAt = loaded.map(\.timestamp).max()
            loadState = .loaded
        } catch {
            loadState = events.isEmpty ? .failed(UIError(error, operation: "读取日志")) : .degraded(UIError(error, operation: "刷新日志"))
        }
    }

    public func start() async {
        guard streamTask == nil else { return }
        await load()
        guard let bus = services.logEvents else {
            connectionState = .disconnected
            return
        }
        connectionState = .connecting
        let stream = await bus.subscribe()
        subscription = stream
        streamTask = Task { @MainActor [weak self] in
            for await envelope in stream {
                guard let self else { return }
                let stats = await bus.stats(for: stream.id)
                self.droppedEventCount = stats.droppedCount
                if let lastSequence, envelope.gap(after: lastSequence) != nil {
                    self.connectionState = .degraded
                    self.loadState = .degraded(UIError(code: "log.sequence_gap",
                                                       problem: "实时日志序列出现缺口。",
                                                       impact: "当前视图可能不是完整实时流。",
                                                       nextStep: "已请求重新读取持久化日志。"))
                    await self.load()
                }
                self.lastSequence = envelope.sequence
                self.receive(envelope.event)
            }
            self?.connectionState = .disconnected
        }
        connectionState = .live
    }

    public func stop() async {
        streamTask?.cancel()
        streamTask = nil
        await subscription?.cancel()
        subscription = nil
        connectionState = .disconnected
    }

    public func togglePause() {
        if isPaused {
            resume()
        } else {
            connectionState = .paused
        }
    }

    public func resume() {
        connectionState = services.logEvents == nil ? .disconnected : .live
        guard !pendingEvents.isEmpty else { return }
        let buffered = pendingEvents
        pendingEvents.removeAll()
        bufferedEventCount = 0
        for event in buffered where matches(event) { append(event) }
    }

    public func clearFilters() {
        instanceFilter = nil
        levels = []
        sources = []
        searchText = ""
    }

    public func refresh() async { await load() }

    public func exportDiagnostics() async -> URL? {
        let previous = loadState
        loadState = .loading
        defer { if loadState == .loading { loadState = previous } }
        do {
            let range = dateRange
            let url = try await services.logs.export(instanceID: instanceFilter, range: range)
            exportedURL = url
            loadState = .loaded
            return url
        } catch {
            loadState = .failed(UIError(error, operation: "导出脱敏日志"))
            return nil
        }
    }

    public func matches(_ event: LogEvent) -> Bool {
        if let instanceFilter, event.instanceID != instanceFilter { return false }
        if !levels.isEmpty, !levels.contains(event.level) { return false }
        if !sources.isEmpty, !sources.contains(event.source) { return false }
        if let range = dateRange, !range.contains(event.timestamp) { return false }
        if !searchText.isEmpty, event.message.localizedCaseInsensitiveContains(searchText) == false { return false }
        return true
    }

    private var dateRange: DateInterval? {
        let now = services.now()
        let seconds: TimeInterval?
        switch timeRange {
        case .fifteenMinutes: seconds = 900
        case .oneHour: seconds = 3_600
        case .oneDay: seconds = 86_400
        case .all: seconds = nil
        }
        guard let seconds else { return nil }
        return DateInterval(start: now.addingTimeInterval(-seconds), end: now.addingTimeInterval(1))
    }

    private func query(limit: Int?) -> LogSearchQuery {
        LogSearchQuery(instanceID: instanceFilter,
                       levels: levels,
                       sources: sources,
                       from: dateRange?.start,
                       to: dateRange?.end,
                       text: searchText.isEmpty ? nil : searchText,
                       limit: limit)
    }

    private func receive(_ event: LogEvent) {
        lastReceivedAt = services.now()
        guard isPaused else {
            if matches(event) { append(event) }
            return
        }
        if pendingEvents.count >= 5_000 {
            pendingEvents.removeFirst()
            omittedEventCount += 1
        }
        pendingEvents.append(event)
        bufferedEventCount = pendingEvents.count + omittedEventCount
    }

    private func append(_ event: LogEvent) {
        guard seenIDs.insert(event.id).inserted else { return }
        events.append(event)
        if events.count > renderLimit {
            events.removeFirst(events.count - renderLimit)
            omittedEventCount += 1
        }
        events.sort {
            if $0.timestamp == $1.timestamp { return $0.id.rawValue < $1.id.rawValue }
            return $0.timestamp < $1.timestamp
        }
    }
}
