import XCTest
@testable import DSHManagerPlatform

final class PlatformNotificationCenterTests: XCTestCase {
    func testSanitizerKeepsVersionAndRemovesCredentialsAndPrivatePaths() {
        let token = "platform-test-token-canary"
        let cookie = "platform-test-cookie-canary"
        let copy = NotificationSanitizer.sanitize(
            title: "DSH 1.2.3-beta.4 token=\(token)",
            body: "Cookie: \(cookie) at /Users/example/private/token.txt; see https://example.test/?token=\(token)"
        )

        XCTAssertTrue(copy.title.contains("1.2.3-beta.4"))
        XCTAssertFalse(copy.title.contains(token))
        XCTAssertFalse(copy.body.contains(token))
        XCTAssertFalse(copy.body.contains(cookie))
        XCTAssertFalse(copy.body.contains("/Users/"))
        XCTAssertFalse(copy.body.contains("https://"))
    }

    @MainActor
    func testNotificationsAreUnavailableWithoutABundle() async {
        let center = LiveNotificationCenter(enabled: false, reveal: {})
        let permission = await center.permission()
        let request = await center.requestPermission()
        XCTAssertEqual(permission, .unavailable)
        XCTAssertEqual(request, .unavailable)
    }
}
