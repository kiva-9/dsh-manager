import DSHManagerCore
import SwiftUI

public struct StatusBadgePresentation: Sendable {
    public enum Kind: Sendable, Equatable {
        case ready
        case busy
        case degraded
        case failed
        case stopped
        case working
        case info
        case unconfirmed

        var foreground: Color {
            switch self {
            case .ready: return DesignTokens.Status.ready
            case .busy, .info: return DesignTokens.Status.busy
            case .degraded: return DesignTokens.Status.degraded
            case .failed: return DesignTokens.Status.failed
            case .stopped, .unconfirmed: return DesignTokens.Status.stopped
            case .working: return DesignTokens.Status.working
            }
        }

        var background: Color {
            switch self {
            case .ready: return DesignTokens.Status.readyBackground
            case .busy, .info: return DesignTokens.Status.busyBackground
            case .degraded: return DesignTokens.Status.degradedBackground
            case .failed: return DesignTokens.Status.failedBackground
            case .stopped, .unconfirmed: return DesignTokens.Status.stoppedBackground
            case .working: return DesignTokens.Status.workingBackground
            }
        }
    }

    public let kind: Kind
    public let title: String
    public let symbolName: String
    public let accessibilityLabel: String

    public init(kind: Kind, title: String, symbolName: String, accessibilityLabel: String? = nil) {
        self.kind = kind
        self.title = title
        self.symbolName = symbolName
        self.accessibilityLabel = accessibilityLabel ?? title
    }

    public static func make(state: DisplayState) -> StatusBadgePresentation {
        switch state {
        case .stopped:
            return StatusBadgePresentation(kind: .stopped, title: "已停止", symbolName: "pause.circle.fill")
        case .starting:
            return StatusBadgePresentation(kind: .busy, title: "启动中", symbolName: "arrow.triangle.2.circlepath")
        case .ready:
            return StatusBadgePresentation(kind: .ready, title: "就绪", symbolName: "checkmark.circle.fill")
        case .busy:
            return StatusBadgePresentation(kind: .busy, title: "忙碌", symbolName: "bolt.horizontal.circle.fill")
        case .degraded:
            return StatusBadgePresentation(kind: .degraded, title: "降级", symbolName: "exclamationmark.triangle.fill")
        case .updating:
            return StatusBadgePresentation(kind: .working, title: "更新中", symbolName: "arrow.down.circle.fill")
        case .stopping:
            return StatusBadgePresentation(kind: .stopped, title: "停止中", symbolName: "pause.circle.fill")
        case .recovering:
            return StatusBadgePresentation(kind: .working, title: "恢复中", symbolName: "arrow.uturn.backward.circle.fill")
        case .failed:
            return StatusBadgePresentation(kind: .failed, title: "失败", symbolName: "xmark.octagon.fill")
        case .unconfirmed:
            return StatusBadgePresentation(kind: .unconfirmed, title: "状态未确认", symbolName: "questionmark.circle.fill")
        }
    }
}

public struct StatusBadge: View {
    private let presentation: StatusBadgePresentation
    private let compact: Bool

    public init(state: DisplayState, compact: Bool = false) {
        self.presentation = .make(state: state)
        self.compact = compact
    }

    public init(kind: StatusBadgePresentation.Kind, title: String, symbolName: String, compact: Bool = false) {
        self.presentation = StatusBadgePresentation(kind: kind,
                                                    title: title,
                                                    symbolName: symbolName,
                                                    accessibilityLabel: title)
        self.compact = compact
    }

    public var body: some View {
        Label {
            Text(presentation.title)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        } icon: {
            Image(systemName: presentation.symbolName)
                .accessibilityHidden(true)
        }
        .font(compact ? DesignTokens.Typography.caption : DesignTokens.Typography.secondary.weight(.medium))
        .foregroundStyle(presentation.kind.foreground)
        .padding(.horizontal, compact ? DesignTokens.Spacing.xxs : DesignTokens.Spacing.xs)
        .padding(.vertical, compact ? 2 : DesignTokens.Spacing.xxs)
        .background(presentation.kind.background, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control)
                .strokeBorder(DesignTokens.Border.hairline, lineWidth: 1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
    }
}
