import AppKit
import DSHManagerCore
import SwiftUI

public enum AppVisualLanguage {
    public static let canvas = Color(nsColor: .windowBackgroundColor)
    public static let sidebar = Color(nsColor: .underPageBackgroundColor)
    public static let elevated = Color(nsColor: .controlBackgroundColor)
    public static let border = Color(nsColor: .separatorColor)
    public static let primaryText = Color(nsColor: .labelColor)
    public static let secondaryText = Color(nsColor: .secondaryLabelColor)
    public static let accent = Color.accentColor
    public static let ready = Color(nsColor: .systemGreen)
    public static let working = Color(nsColor: .systemPurple)
    public static let warning = Color(nsColor: .systemOrange)
    public static let failure = Color(nsColor: .systemRed)
    public static let neutral = Color(nsColor: .secondaryLabelColor)
}

public struct StatusBadge: View {
    let state: DisplayState
    public init(state: DisplayState) { self.state = state }

    private var label: String {
        switch state {
        case .stopped: "已停止"
        case .starting: "启动中"
        case .ready: "就绪"
        case .busy: "忙碌"
        case .degraded: "降级"
        case .updating: "更新中"
        case .recovering: "恢复中"
        case .failed: "失败"
        case .stopping: "已停止"
        case .unconfirmed: "状态未确认"
        }
    }
    private var symbol: String {
        switch state {
        case .stopped, .stopping: "pause.circle.fill"
        case .starting: "arrow.triangle.2.circlepath"
        case .ready: "checkmark.circle.fill"
        case .busy, .updating: "arrow.down.circle.fill"
        case .degraded: "exclamationmark.triangle.fill"
        case .recovering: "arrow.uturn.backward.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .unconfirmed: "questionmark.circle.fill"
        }
    }
    private var tint: Color {
        switch state {
        case .ready: AppVisualLanguage.ready
        case .busy, .updating, .recovering: AppVisualLanguage.working
        case .degraded: AppVisualLanguage.warning
        case .failed: AppVisualLanguage.failure
        default: AppVisualLanguage.neutral
        }
    }
    public var body: some View {
        Label(label, systemImage: symbol)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tint)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("状态：\(label)")
    }
}

public struct FreshnessLabel: View {
    let date: Date
    let stale: Bool
    public init(date: Date, stale: Bool = false) { self.date = date; self.stale = stale }
    public var body: some View {
        Label(stale ? "陈旧 · \(date.formatted(date: .omitted, time: .standard))" : "观测于 \(date.formatted(date: .omitted, time: .standard))",
              systemImage: stale ? "clock.arrow.circlepath" : "clock")
            .font(.caption.monospacedDigit())
            .foregroundStyle(stale ? AppVisualLanguage.warning : AppVisualLanguage.secondaryText)
            .accessibilityLabel(stale ? "数据陈旧，上次观测时间 \(date.formatted())" : "观测时间 \(date.formatted())")
    }
}
