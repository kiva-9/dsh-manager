import Foundation
import UserNotifications
import DSHManagerCore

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

public struct DeliveredNotificationRecord: Sendable, Hashable {
    public let id: String
    public let instanceID: InstanceID?
}

@MainActor
public protocol UserNotificationCentering: AnyObject {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest)
    func deliveredNotificationRecords() async -> [DeliveredNotificationRecord]
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
    func removeAllDeliveredNotifications()
}

public enum NotificationCenterError: Error, Sendable {
    case authorizationFailed
}

@MainActor
public final class LiveUserNotificationCenter: UserNotificationCentering {
    private let suppliedCenter: UNUserNotificationCenter?
    private var center: UNUserNotificationCenter { suppliedCenter ?? .current() }

    public init(center: UNUserNotificationCenter? = nil) {
        self.suppliedCenter = center
    }

    public func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            center.requestAuthorization(options: options) { granted, error in
                if error != nil {
                    continuation.resume(throwing: NotificationCenterError.authorizationFailed)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    public func add(_ request: UNNotificationRequest) {
        center.add(request) { _ in }
    }

    public func deliveredNotificationRecords() async -> [DeliveredNotificationRecord] {
        await withCheckedContinuation { continuation in
            center.getDeliveredNotifications { notifications in
                let records = notifications.map { notification in
                    DeliveredNotificationRecord(
                        id: notification.request.identifier,
                        instanceID: (notification.request.content.userInfo["instanceID"] as? String)
                            .map(InstanceID.init(rawValue:))
                    )
                }
                continuation.resume(returning: records)
            }
        }
    }

    public func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    public func removeAllDeliveredNotifications() {
        center.removeAllDeliveredNotifications()
    }
}

@MainActor
public final class LiveNotificationCenter: ManagerNotificationCenter {
    private let center: any UserNotificationCentering

    public init(center: any UserNotificationCentering = LiveUserNotificationCenter()) {
        self.center = center
    }

    public func requestAuthorization() async throws -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            throw NotificationCenterError.authorizationFailed
        }
    }

    public func notify(_ notification: ManagerNotification) async {
        let copy = NotificationSanitizer.sanitize(title: notification.title, body: notification.body)
        let content = UNMutableNotificationContent()
        content.title = copy.title
        content.body = copy.body
        content.sound = .default
        if let instanceID = notification.instanceID {
            content.userInfo = ["instanceID": instanceID.rawValue]
        }

        let request = UNNotificationRequest(
            identifier: notification.id,
            content: content,
            trigger: nil
        )
        center.add(request)
    }

    public func removeDeliveredNotifications(instanceID: InstanceID?) async {
        if instanceID == nil {
            center.removeAllDeliveredNotifications()
            return
        }
        let records = await center.deliveredNotificationRecords()
        let identifiers = records
            .filter { $0.instanceID == instanceID }
            .map(\.id)
        if !identifiers.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }
    }
}
