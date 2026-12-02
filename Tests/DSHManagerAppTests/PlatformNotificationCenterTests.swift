import XCTest
import Foundation
import UserNotifications
import DSHManagerCore
@testable import DSHManagerPlatform

final class PlatformNotificationCenterTests: XCTestCase {
    func testSanitizerRedactsSecretsPathsAndURLs() {
        let token = "platform-test-token-canary"
        let cookie = "platform-test-cookie-canary"
        let copy = NotificationSanitizer.sanitize(
            title: "Update token=\(token)",
            body: "Cookie: \(cookie) at /Users/example/private/token.txt; see https://example.test/?token=\(token)"
        )

        XCTAssertFalse(copy.title.contains(token))
        XCTAssertFalse(copy.body.contains(token))
        XCTAssertFalse(copy.body.contains(cookie))
        XCTAssertFalse(copy.body.contains("/Users/"))
        XCTAssertFalse(copy.body.contains("https://"))
        XCTAssertTrue(copy.title.contains("[redacted]"))
        XCTAssertTrue(copy.body.contains("[redacted]"))
        XCTAssertTrue(copy.body.contains("[path]"))
        XCTAssertTrue(copy.body.contains("[link]"))
    }

    func testSanitizerPreservesExactVersionAndBoundsLength() {
        let copy = NotificationSanitizer.sanitize(
            title: String(repeating: "t", count: 200),
            body: "Installed 1.2.3-beta.4. " + String(repeating: "x", count: 1_000)
        )

        XCTAssertEqual(copy.title.count, 120)
        XCTAssertLessThanOrEqual(copy.body.count, 600)
        XCTAssertTrue(copy.body.contains("1.2.3-beta.4"))
    }

    @MainActor
    func testLiveCenterRequestsAlertAndSoundAuthorization() async throws {
        let backend = PlatformFakeNotificationBackend()
        let center = LiveNotificationCenter(center: backend)

        let granted = try await center.requestAuthorization()

        XCTAssertTrue(granted)
        XCTAssertEqual(backend.authorizationOptions, [.alert, .sound])
    }

    @MainActor
    func testNotifyUsesSanitizedCopyAndInstanceMetadata() async throws {
        let backend = PlatformFakeNotificationBackend()
        let center = LiveNotificationCenter(center: backend)
        let notification = ManagerNotification(
            id: "notification-1",
            instanceID: "instance-a",
            kind: .failure,
            title: "Failure token=platform-test-secret",
            body: "Password=platform-test-password at /tmp/private/file"
        )

        await center.notify(notification)

        let request = try XCTUnwrap(backend.requests.first)
        XCTAssertEqual(request.identifier, notification.id)
        XCTAssertFalse(request.content.title.contains("platform-test-secret"))
        XCTAssertFalse(request.content.body.contains("platform-test-password"))
        XCTAssertFalse(request.content.body.contains("/tmp/"))
        XCTAssertEqual(request.content.userInfo["instanceID"] as? String, "instance-a")
    }

    @MainActor
    func testRemovalFiltersDeliveredNotificationsByInstance() async {
        let backend = PlatformFakeNotificationBackend()
        backend.delivered = [
            DeliveredNotificationRecord(id: "a-1", instanceID: "instance-a"),
            DeliveredNotificationRecord(id: "b-1", instanceID: "instance-b"),
            DeliveredNotificationRecord(id: "global-1", instanceID: nil)
        ]
        let center = LiveNotificationCenter(center: backend)

        await center.removeDeliveredNotifications(instanceID: "instance-a")
        XCTAssertEqual(backend.removedIdentifiers, ["a-1"])
        XCTAssertFalse(backend.removedAll)

        await center.removeDeliveredNotifications(instanceID: nil)
        XCTAssertTrue(backend.removedAll)
    }

    @MainActor
    func testAuthorizationErrorIsMappedWithoutLeakingDescription() async {
        let backend = PlatformFakeNotificationBackend()
        backend.authorizationError = NSError(
            domain: "PlatformTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "platform-test-secret-canary"]
        )
        let center = LiveNotificationCenter(center: backend)

        do {
            _ = try await center.requestAuthorization()
            XCTFail("Authorization failure must propagate.")
        } catch let error as NotificationCenterError {
            XCTAssertFalse(String(describing: error).contains("platform-test-secret-canary"))
        } catch {
            XCTFail("Unexpected error type: \(type(of: error)).")
        }
    }
}

@MainActor
private final class PlatformFakeNotificationBackend: UserNotificationCentering {
    private(set) var authorizationOptions: UNAuthorizationOptions = []
    private(set) var requests: [UNNotificationRequest] = []
    private(set) var removedIdentifiers: [String] = []
    private(set) var removedAll = false
    var delivered: [DeliveredNotificationRecord] = []
    var authorizationError: (any Error)?

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        authorizationOptions = options
        if let authorizationError { throw authorizationError }
        return true
    }

    func add(_ request: UNNotificationRequest) {
        requests.append(request)
    }

    func deliveredNotificationRecords() async -> [DeliveredNotificationRecord] {
        delivered
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        removedIdentifiers.append(contentsOf: identifiers)
    }

    func removeAllDeliveredNotifications() {
        removedAll = true
    }
}
