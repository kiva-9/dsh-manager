import Foundation
import UserNotifications

public struct SanitizedNotificationCopy: Sendable, Hashable {
    public let title: String
    public let body: String
}

public enum NotificationSanitizer {
    public static func sanitize(title: String, body: String) -> SanitizedNotificationCopy {
        SanitizedNotificationCopy(
            title: sanitize(title, fallback: "DSH Manager", limit: 120),
            body: sanitize(body, fallback: "", limit: 600)
        )
    }

    private static func sanitize(_ input: String, fallback: String, limit: Int) -> String {
        var value = replacingPattern(#"(?i)\b(?:https?|ftp)://[^\s<>]+"#, in: input, with: "[link]")
        value = replacingPattern(
            #"(?i)\b(authorization|proxy-authorization|cookie|set-cookie|token|access[_-]?token|refresh[_-]?token|api[_-]?key|password|passwd|secret|client[_-]?secret|grant)\b(\s*[:=]\s*)("(?:[^"\\]|\\.)*"|'[^']*'|[^\s,;]+)"#,
            in: value,
            with: "$1$2[redacted]"
        )
        value = replacingPattern(#"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"#, in: value, with: "Bearer [redacted]")
        value = replacingPattern(
            #"(?i)(?:/Users|/home|/private/var|/var|/tmp|/Volumes)/[^\r\n;]*"#,
            in: value,
            with: "[path]"
        )
        value = value.replacingOccurrences(of: "\u{00}", with: "")
        value = value.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if value.isEmpty { return fallback }
        if value.count > limit {
            return String(value.prefix(max(0, limit - 1))) + "…"
        }
        return value
    }

    private static func replacingPattern(
        _ pattern: String,
        in input: String,
        with template: String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }
}

public enum NotificationPermission: Sendable {
    case notRequested, enabled, disabled, unavailable
}

@MainActor
public final class LiveNotificationCenter: NSObject, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter?
    private let reveal: @MainActor () -> Void

    public init(enabled: Bool, reveal: @escaping @MainActor () -> Void) {
        center = enabled ? .current() : nil
        self.reveal = reveal
        super.init()
        center?.delegate = self
    }

    public func permission() async -> NotificationPermission {
        guard let center else { return .unavailable }
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return .notRequested
        case .authorized, .provisional, .ephemeral: return .enabled
        case .denied: return .disabled
        @unknown default: return .unavailable
        }
    }

    public func requestPermission() async -> NotificationPermission {
        guard let center else { return .unavailable }
        if let granted = try? await center.requestAuthorization(options: [.alert, .sound]) {
            return granted ? .enabled : .disabled
        }
        return await permission()
    }

    public func notify(id: String, title: String, body: String) async {
        guard let center, await permission() == .enabled else { return }
        let copy = NotificationSanitizer.sanitize(title: title, body: body)
        let message = UNMutableNotificationContent()
        message.title = copy.title
        message.body = copy.body
        message.sound = .default
        try? await center.add(UNNotificationRequest(identifier: id, content: message, trigger: nil))
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run { reveal() }
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
