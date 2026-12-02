import AppKit
import SwiftUI

/// Semantic design tokens for the Manager shell. DSH Web content is never themed.
public enum DesignTokens {
    public enum Surface {
        public static let canvas = Color(nsColor: .dshSurfaceCanvas)
        public static let sidebar = Color(nsColor: .dshSurfaceSidebar)
        public static let elevated = Color(nsColor: .dshSurfaceElevated)
        public static let inspector = Color(nsColor: .dshSurfaceInspector)
        public static let field = Color(nsColor: .dshSurfaceField)
        public static let hover = Color(nsColor: .dshSurfaceHover)
        public static let pressed = Color(nsColor: .dshSurfacePressed)
        public static let selected = Color(nsColor: .dshSurfaceSelected)
        public static let selectedStrong = Color(nsColor: .dshSurfaceSelectedStrong)
    }

    public enum Border {
        public static let hairline = Color(nsColor: .separatorColor)
        public static let strong = Color(nsColor: .dshBorderStrong)
        public static let focus = Color(nsColor: .dshFocusRing)
    }

    public enum Text {
        public static let primary = Color(nsColor: .labelColor)
        public static let secondary = Color(nsColor: .secondaryLabelColor)
        public static let tertiary = Color(nsColor: .dshTextTertiary)
        public static let inverse = Color(nsColor: .dshTextInverse)
    }

    public enum Accent {
        public static let primary = Color(nsColor: .dshAccentPrimary)
        public static let hover = Color(nsColor: .dshAccentHover)
        public static let pressed = Color(nsColor: .dshAccentPressed)
        public static let onPrimary = Color(nsColor: .dshAccentOnPrimary)
    }

    public enum Status {
        public static let ready = Color(nsColor: .dshStatusReady)
        public static let readyBackground = Color(nsColor: .dshStatusReadyBackground)
        public static let busy = Color(nsColor: .dshStatusBusy)
        public static let busyBackground = Color(nsColor: .dshStatusBusyBackground)
        public static let degraded = Color(nsColor: .dshStatusDegraded)
        public static let degradedBackground = Color(nsColor: .dshStatusDegradedBackground)
        public static let failed = Color(nsColor: .dshStatusFailed)
        public static let failedBackground = Color(nsColor: .dshStatusFailedBackground)
        public static let stopped = Color(nsColor: .dshStatusStopped)
        public static let stoppedBackground = Color(nsColor: .dshStatusStoppedBackground)
        public static let working = Color(nsColor: .dshStatusWorking)
        public static let workingBackground = Color(nsColor: .dshStatusWorkingBackground)
        public static let info = Color(nsColor: .dshStatusInfo)
        public static let infoBackground = Color(nsColor: .dshStatusInfoBackground)
    }

    public enum Typography {
        public static let pageTitle = Font.title2.weight(.semibold)
        public static let sectionTitle = Font.headline.weight(.semibold)
        public static let body = Font.body
        public static let secondary = Font.subheadline
        public static let caption = Font.caption
        public static let metadata = Font.caption.monospacedDigit()
        public static let technical = Font.system(size: 11, design: .monospaced)
        public static let control = Font.body.weight(.medium)
    }

    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 12
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 20
        public static let xl: CGFloat = 24
        public static let xxl: CGFloat = 32
        public static let xxxl: CGFloat = 40
        public static let minimumHitTarget: CGFloat = 44
        public static let popoverWidth: CGFloat = 360
        public static let popoverMaxHeight: CGFloat = 600
    }

    public enum Radius {
        public static let control: CGFloat = 6
        public static let panel: CGFloat = 8
        public static let sheet: CGFloat = 10
    }

    public enum Icon {
        public static let small: CGFloat = 11
        public static let medium: CGFloat = 13
        public static let large: CGFloat = 16
    }

    public enum Motion {
        public static let hover = 0.12
        public static let selection = 0.18
        public static let lineage = 0.22
        public static let transaction = 0.15
        public static let reduced = 0.06

        public static func duration(_ value: Double, reduceMotion: Bool) -> Double {
            reduceMotion ? reduced : value
        }

        public static func animation(_ value: Double, reduceMotion: Bool) -> Animation? {
            reduceMotion ? .linear(duration: reduced) : .easeOut(duration: value)
        }
    }

    public struct ShadowToken: Sendable {
        public let color: Color
        public let radius: CGFloat
        public let x: CGFloat
        public let y: CGFloat

        public init(color: Color, radius: CGFloat, x: CGFloat, y: CGFloat) {
            self.color = color
            self.radius = radius
            self.x = x
            self.y = y
        }
    }

    public enum Shadow {
        public static let popover = ShadowToken(color: Color(nsColor: .dshShadow), radius: 16, x: 0, y: 12)
        public static let sheet = ShadowToken(color: Color(nsColor: .dshShadow), radius: 30, x: 0, y: 20)
        public static let drag = ShadowToken(color: Color(nsColor: .dshShadow), radius: 12, x: 0, y: 8)
    }
}

extension View {
    public func dshShadow(_ token: DesignTokens.ShadowToken) -> some View {
        shadow(color: token.color, radius: token.radius, x: token.x, y: token.y)
    }
}
