import Foundation
import XCTest
@testable import DSHManagerRuntime

final class SecretScannerTests: XCTestCase {
    func testScansRawPercentEncodedAndBase64Canaries() throws {
        let scanner = SecretScanner()
        let secret = "scanner-canary-1234567890"
        scanner.registerSecret(secret)
        let data = Data(secret.utf8)
        let base64 = data.base64EncodedString()
        let urlSafe = base64.replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let percentEncoded = try XCTUnwrap(secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics))

        for variant in [secret, percentEncoded, base64, urlSafe] {
            XCTAssertFalse(scanner.scan("prefix \(variant) suffix").isEmpty, "Variant should be detected")
        }
    }

    func testScansCommonSecretPatternsButAllowsPlaceholdersAndHashes() {
        let scanner = SecretScanner()
        XCTAssertFalse(scanner.scan("Authorization: Bearer header-canary").isEmpty)
        XCTAssertFalse(scanner.scan("Cookie: session=cookie-canary").isEmpty)
        XCTAssertFalse(scanner.scan(#"{"api_key":"sk-abcdefghijklmnop"}"#).isEmpty)
        XCTAssertFalse(scanner.scan("-----BEGIN PRIVATE KEY-----\nprivate\n-----END PRIVATE KEY-----").isEmpty)
        XCTAssertTrue(scanner.scan(#"{"token":"[REDACTED]"}"#).isEmpty)
        XCTAssertTrue(scanner.scan(String(repeating: "a", count: 64)).isEmpty)
        XCTAssertTrue(scanner.scan(UUID().uuidString).isEmpty)
    }

    func testScannerErrorDoesNotEchoSecret() throws {
        let scanner = SecretScanner()
        let secret = "error-canary-1234567890"
        scanner.registerSecret(secret)
        do {
            try scanner.assertNoSecrets(secret)
            XCTFail("Registered canary should be rejected")
        } catch let error as SecretScannerError {
            XCTAssertFalse(error.findings.isEmpty)
            XCTAssertFalse(error.errorDescription?.contains(secret) == true)
        }
    }
}
