import SwiftUI

public enum ManagerMark {
    public static let symbol = "list.bullet.circle"
}

enum DesignTokens {
    static let inset = Color(nsColor: .dshSurfaceInspector)
    static let accent = Color(nsColor: .dshAccentPrimary)

    static let ready = Color(nsColor: .dshStatusReady)
    static let readyBackground = Color(nsColor: .dshStatusReadyBackground)
    static let warning = Color(nsColor: .dshStatusDegraded)
    static let warningBackground = Color(nsColor: .dshStatusDegradedBackground)
    static let neutral = Color(nsColor: .dshStatusStopped)
    static let neutralBackground = Color(nsColor: .dshStatusStoppedBackground)

    static let popoverWidth: CGFloat = 376
    static let insetRadius: CGFloat = 10
    static let edge: CGFloat = 18
    static let version = Font.system(.callout, design: .monospaced)
}
