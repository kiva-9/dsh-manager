import Foundation

public enum EvidenceSource: String, Codable, Hashable, Sendable, CaseIterable {
    case processSupervisor
    case healthProbe
    case instanceStore
    case registry
    case taskActivityUnsupported
    case storage
    case backup
    case updateCoordinator
    case unknown
}

public enum EvidenceCoverage: String, Codable, Hashable, Sendable {
    case none
    case partial
    case complete
}

public struct EvidenceSourceStatus: Sendable, Codable, Hashable {
    public let source: EvidenceSource
    public let observedAt: Date?
    public let expiresAt: Date?
    public let coverage: EvidenceCoverage
    public let failureReason: String?

    public init(source: EvidenceSource,
                observedAt: Date? = nil,
                expiresAt: Date? = nil,
                coverage: EvidenceCoverage = .none,
                failureReason: String? = nil) {
        self.source = source
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.coverage = coverage
        self.failureReason = failureReason
    }

    public func isFresh(at now: Date) -> Bool {
        guard observedAt != nil, coverage != .none else { return false }
        if let expiresAt { return now < expiresAt }
        return true
    }
}

public struct EvidenceFreshness: Sendable, Codable, Hashable {
    public let sources: [EvidenceSourceStatus]

    public init(sources: [EvidenceSourceStatus]) {
        self.sources = sources
    }

    public static func missing(_ sources: [EvidenceSource]) -> EvidenceFreshness {
        EvidenceFreshness(sources: sources.map { EvidenceSourceStatus(source: $0) })
    }

    public var observedAt: Date? {
        sources.compactMap(\.observedAt).max()
    }

    public var missingSources: [EvidenceSource] {
        sources.filter { $0.observedAt == nil || $0.coverage == .none }.map(\.source)
    }

    public func isFresh(requiredSources: Set<EvidenceSource>, at now: Date) -> Bool {
        for source in requiredSources {
            guard let status = sources.first(where: { $0.source == source }), status.isFresh(at: now) else {
                return false
            }
            if source == .taskActivityUnsupported, status.coverage != .none {
                return false
            }
        }
        return true
    }

    public func isFresh(at now: Date) -> Bool {
        guard !sources.isEmpty else { return false }
        return sources.allSatisfy { $0.isFresh(at: now) }
    }

    public var unconfirmedReason: String? {
        if let missing = missingSources.first {
            return "missing_source:\(missing.rawValue)"
        }
        return sources.first(where: { $0.coverage == .partial })?.source.rawValue
    }
}

public struct ObservedValue<T: Sendable>: Sendable {
    public let value: T
    public let observedAt: Date
    public let expiresAt: Date?
    public let source: EvidenceSource
    public let coverage: EvidenceCoverage

    public init(value: T,
                observedAt: Date,
                expiresAt: Date? = nil,
                source: EvidenceSource,
                coverage: EvidenceCoverage = .complete) {
        self.value = value
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.source = source
        self.coverage = coverage
    }

    public func isFresh(at now: Date) -> Bool {
        coverage != .none && (expiresAt.map { now < $0 } ?? true)
    }
}

extension ObservedValue: Codable where T: Codable {}
extension ObservedValue: Equatable where T: Equatable {}
extension ObservedValue: Hashable where T: Hashable {}

public enum StorageCategory: String, Codable, Hashable, Sendable, CaseIterable {
    case dshHome
    case agentsHome
    case generations
    case backups
    case logs
    case downloads
}

public struct StorageUsage: Sendable, Codable, Hashable {
    public let instanceID: InstanceID
    public let bytesByCategory: [StorageCategory: Int64]
    public let sampledAt: Date
    public let isComplete: Bool

    public init(instanceID: InstanceID,
                bytesByCategory: [StorageCategory: Int64],
                sampledAt: Date,
                isComplete: Bool) {
        self.instanceID = instanceID
        self.bytesByCategory = bytesByCategory
        self.sampledAt = sampledAt
        self.isComplete = isComplete
    }

    public func bytes(for category: StorageCategory) -> Int64? {
        bytesByCategory[category]
    }

    public var totalBytes: Int64? {
        guard isComplete, bytesByCategory.count == StorageCategory.allCases.count else { return nil }
        return StorageCategory.allCases.reduce(0) { $0 + (bytesByCategory[$1] ?? 0) }
    }
}
