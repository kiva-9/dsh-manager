import Foundation
import XCTest
@testable import DSHManagerStorage

final class SecretRedactorTests: XCTestCase {
    func testURLHeadersNestedJSONAndPrivateKeysAreRedacted() {
        let redactor = SecretRedactor()
        let input = """
        {"token":"json-secret","nested":{"password":"nested-secret"},"message":"https://user:pass@example.test/?token=url-secret&safe=ok"}
        Cookie: session=cookie-secret
        Authorization: Bearer header-secret
        -----BEGIN PRIVATE KEY-----
        private-key-body
        -----END PRIVATE KEY-----
        """
        let output = redactor.redact(input)
        for secret in ["json-secret", "nested-secret", "url-secret", "cookie-secret", "header-secret", "private-key-body", "user:pass"] {
            XCTAssertFalse(output.contains(secret), "Secret remained in redacted output: \(secret)")
        }
        XCTAssertTrue(redactor.scan(output).isEmpty, "Remaining findings: \(redactor.scan(output))")
        XCTAssertFalse(redactor.scan(input).isEmpty)
    }

    func testRegisteredCanaryCoversEncodedAndBase64Forms() {
        let redactor = SecretRedactor()
        let secret = "canary+/secret value"
        redactor.registerSecret(secret)
        let encoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let base64 = Data(secret.utf8).base64EncodedString()
        let output = redactor.redact("raw=\(secret) encoded=\(encoded) base64=\(base64)")
        XCTAssertFalse(output.contains(secret))
        XCTAssertFalse(output.contains(encoded))
        XCTAssertFalse(output.contains(base64))
        XCTAssertTrue(redactor.scan(output).isEmpty, "Remaining findings: \(redactor.scan(output))")
        XCTAssertTrue(redactor.scan("\(secret) \(encoded) \(base64)").contains { $0.ruleID == "registered_secret" })
    }
}
