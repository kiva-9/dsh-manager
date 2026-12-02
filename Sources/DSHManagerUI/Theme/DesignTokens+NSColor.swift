import AppKit

extension NSColor {
    static let dshSurfaceInspector = dynamic(light: 0xF0F3F7, dark: 0x242A33)
    static let dshAccentPrimary = dynamic(light: 0x2F5D8C, dark: 0x8AB4E6)
    static let dshStatusReady = dynamic(light: 0x276C4F, dark: 0x85D6AA)
    static let dshStatusReadyBackground = dynamic(light: 0xE6F2EC, dark: 0x213A30)
    static let dshStatusDegraded = dynamic(light: 0x8A5A00, dark: 0xE5B85C)
    static let dshStatusDegradedBackground = dynamic(light: 0xFFF3D6, dark: 0x382F1C)
    static let dshStatusStopped = dynamic(light: 0x556172, dark: 0xBAC4D0)
    static let dshStatusStoppedBackground = dynamic(light: 0xE9EDF3, dark: 0x303741)

    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                           green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255,
                           alpha: 1)
        }
    }
}
