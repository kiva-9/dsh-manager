import DSHManagerCore
import SwiftUI

public struct FreshnessPresentation: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case fresh
        case partial
        case stale
        case missing
    }

    public let state: State
    public let title: String
    public let symbolName: String
    public let accessibilityLabel: String
    public let missingSources: [EvidenceSource]

    public static func make(observedAt: Date?,
                            expiresAt: Date?,
                            coverage: EvidenceCoverage,
                            missingSources: [EvidenceSource],
                            now: Date) -> FreshnessPresentation {
        let state: State
        if observedAt == nil || coverage == .none {
            state = .missing
        } else if let expiresAt, now >= expiresAt {
            state = .stale
        } else if coverage == .partial || !missingSources.isEmpty {
            state = .partial
        } else {
            state = .fresh
        }

        let title: String
        let symbolName: String
        switch state {
        case .fresh:
            title = "观测于 \(AccessibilityFormats.date(observedAt!))"
            symbolName = "clock"
        case .partial:
            title = "部分数据缺失"
            symbolName = "clock.badge.exclamationmark"
        case .stale:
            title = "数据陈旧"
            symbolName = "clock.arrow.circlepath"
        case .missing:
            title = "来源不可用"
            symbolName = "questionmark.circle"
        }

        let accessibility = AccessibilityLabels.freshness(summary: title,
                                                          observedAt: observedAt,
                                                          missingSources: missingSources)
        return FreshnessPresentation(state: state,
                                     title: title,
                                     symbolName: symbolName,
                                     accessibilityLabel: accessibility,
                                     missingSources: missingSources)
    }

    public static func make(evidence: EvidenceFreshness,
                            requiredSources: Set<EvidenceSource> = [],
                            now: Date) -> FreshnessPresentation {
        let relevant = evidence.sources.filter { $0.source != .taskActivityUnsupported }
        let observedAt = evidence.observedAt
        let expiresAt = relevant.compactMap(\.expiresAt).min()
        let coverage: EvidenceCoverage
        if relevant.isEmpty || relevant.allSatisfy({ $0.observedAt == nil || $0.coverage == .none }) {
            coverage = .none
        } else if relevant.contains(where: { $0.coverage == .partial }) {
            coverage = .partial
        } else {
            coverage = .complete
        }
        let missing = requiredSources.isEmpty
            ? evidence.missingSources.filter { $0 != .taskActivityUnsupported }
            : requiredSources.filter { source in
                guard let status = evidence.sources.first(where: { $0.source == source }) else { return true }
                return status.observedAt == nil || status.coverage == .none
            }
        return make(observedAt: observedAt,
                    expiresAt: expiresAt,
                    coverage: coverage,
                    missingSources: missing,
                    now: now)
    }
}

public struct FreshnessLabel: View {
    private let observedAt: Date?
    private let expiresAt: Date?
    private let coverage: EvidenceCoverage
    private let missingSources: [EvidenceSource]

    public init(observedAt: Date?, expiresAt: Date? = nil,
                coverage: EvidenceCoverage = .complete, missingSources: [EvidenceSource] = []) {
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.coverage = coverage
        self.missingSources = missingSources
    }

    public init(evidence: EvidenceFreshness, requiredSources: Set<EvidenceSource> = []) {
        self.init(observedAt: evidence.observedAt,
                  expiresAt: evidence.sources.filter { $0.source != .taskActivityUnsupported }.compactMap(\.expiresAt).min(),
                  coverage: evidence.sources.filter { $0.source != .taskActivityUnsupported }.allSatisfy({ $0.coverage == .complete })
                    ? .complete : (evidence.sources.contains(where: { $0.coverage == .partial }) ? .partial : .none),
                  missingSources: requiredSources.isEmpty
                    ? evidence.missingSources.filter { $0 != .taskActivityUnsupported }
                    : requiredSources.filter { source in
                        guard let status = evidence.sources.first(where: { $0.source == source }) else { return true }
                        return status.observedAt == nil || status.coverage == .none
                    })
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let presentation = FreshnessPresentation.make(observedAt: observedAt,
                                                          expiresAt: expiresAt,
                                                          coverage: coverage,
                                                          missingSources: missingSources,
                                                          now: context.date)
            Label {
                Text(presentation.title)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: presentation.symbolName)
                    .accessibilityHidden(true)
            }
            .font(DesignTokens.Typography.caption)
            .foregroundStyle(StatusBadgePresentation.Kind.unconfirmed.foreground)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(presentation.accessibilityLabel)
            .help(presentation.accessibilityLabel)
        }
    }
}
