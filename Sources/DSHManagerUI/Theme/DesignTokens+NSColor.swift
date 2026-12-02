import AppKit
import Foundation

extension NSColor {
    static let dshSurfaceCanvas = windowBackgroundColor
    static let dshSurfaceSidebar = dynamic(light: 0xEEF1F5, dark: 0x111419)
    static let dshSurfaceElevated = controlBackgroundColor
    static let dshSurfaceInspector = dynamic(light: 0xF3F5F8, dark: 0x1B2027)
    static let dshSurfaceField = textBackgroundColor
    static let dshSurfaceHover = dynamic(light: 0xE9EDF3, dark: 0x262C35)
    static let dshSurfacePressed = dynamic(light: 0xDDE4ED, dark: 0x303944)
    static let dshSurfaceSelected = dynamic(light: 0xE2EAF5, dark: 0x26364A)
    static let dshSurfaceSelectedStrong = dynamic(light: 0xD4E0F0, dark: 0x304865)

    static let dshBorderStrong = dynamic(light: 0x8692A2, dark: 0x687687)
    static let dshFocusRing = dynamic(light: 0x2F5D8C, dark: 0x8AB4E6)
    static let dshTextTertiary = dynamic(light: 0x5E6979, dark: 0x98A3B2)
    static let dshTextInverse = dynamic(light: 0xFFFFFF, dark: 0x111419)

    static let dshAccentPrimary = dynamic(light: 0x2F5D8C, dark: 0x8AB4E6)
    static let dshAccentHover = dynamic(light: 0x264E74, dark: 0xA4C6EE)
    static let dshAccentPressed = dynamic(light: 0x1E4163, dark: 0xBBD5F4)
    static let dshAccentOnPrimary = dynamic(light: 0xFFFFFF, dark: 0x111419)

    static let dshStatusReady = dynamic(light: 0x276C4F, dark: 0x71C79D)
    static let dshStatusReadyBackground = dynamic(light: 0xE6F2EC, dark: 0x1E332A)
    static let dshStatusBusy = dynamic(light: 0x3B6EA5, dark: 0x86B7EA)
    static let dshStatusBusyBackground = dynamic(light: 0xE7EFF8, dark: 0x1E2D40)
    static let dshStatusDegraded = dynamic(light: 0x8A5A00, dark: 0xE5B85C)
    static let dshStatusDegradedBackground = dynamic(light: 0xFFF3D6, dark: 0x382F1C)
    static let dshStatusFailed = dynamic(light: 0xB42318, dark: 0xFF8A80)
    static let dshStatusFailedBackground = dynamic(light: 0xFDE8E7, dark: 0x3D2424)
    static let dshStatusStopped = dynamic(light: 0x5E6979, dark: 0x98A2B3)
    static let dshStatusStoppedBackground = dynamic(light: 0xE9EDF3, dark: 0x252B33)
    static let dshStatusWorking = dynamic(light: 0x5B4B8A, dark: 0xB6A6E8)
    static let dshStatusWorkingBackground = dynamic(light: 0xEEEAF8, dark: 0x2B263D)
    static let dshStatusInfo = dynamic(light: 0x2F5D8C, dark: 0x86B7EA)
    static let dshStatusInfoBackground = dynamic(light: 0xE7EFF8, dark: 0x1E2D40)

    static let dshShadow = dynamic(light: 0x000000, dark: 0x000000, alpha: 0.18)

    private static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                           green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255,
                           alpha: alpha)
        }
    }
}
