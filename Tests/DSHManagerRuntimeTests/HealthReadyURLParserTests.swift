import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class ReadyURLParserTests: XCTestCase {
    func testParsesOnlyCurrentLaunchDynamicURLAndRedactsDescription() throws {
        let launchID = LaunchID("launch-current")
        let ready = try ReadyURLParser.parse(
            "loader settled\ndsh web: http://127.0.0.1:49152/?token=token-canary\n",
            launchID: launchID,
            expectedHost: "127.0.0.1",
            expectedPort: 0
        )

        XCTAssertEqual(ready.launchID, launchID)
        XCTAssertEqual(ready.cleanURL.absoluteString, "http://127.0.0.1:49152/")
        XCTAssertEqual(ready.startupToken, "token-canary")
        XCTAssertTrue(ready.authenticationURL.absoluteString.contains("token=token-canary"))
        XCTAssertFalse(ready.description.contains("token-canary"))
        XCTAssertFalse(ready.debugDescription.contains("token-canary"))
        XCTAssertFalse(ready.redactedLogLine().contains("token-canary"))
    }

    func testRejectsMultipleReadyURLsInsteadOfGuessing() {
        let text = """
        dsh web: http://127.0.0.1:43123/?token=one
        dsh web: http://127.0.0.1:43124/?token=two
        """
        assertParseError(text, expected: .multipleReadyURLs)
    }

    func testRejectsWrongHostPortSchemePathAndUnexpectedQuery() {
        assertParseError("dsh web: http://127.0.0.2:43123/?token=one",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .invalidHost)
        assertParseError("dsh web: http://127.0.0.1:43124/?token=one",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .invalidPort)
        assertParseError("dsh web: https://127.0.0.1:43123/?token=one",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .unsupportedScheme)
        assertParseError("dsh web: http://127.0.0.1:43123/not-root?token=one",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .invalidPath)
        assertParseError("dsh web: http://127.0.0.1:43123/?token=one&next=two",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .unexpectedQuery)
    }

    func testRejectsUserInfoFragmentMissingTokenAndMalformedURL() {
        assertParseError("dsh web: http://user:pass@127.0.0.1:43123/?token=one",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .userInfoRejected)
        assertParseError("dsh web: http://127.0.0.1:43123/?token=one#fragment",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .fragmentRejected)
        assertParseError("dsh web: http://127.0.0.1:43123/",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .missingToken)
        assertParseError("dsh web: not-a-url",
                         expectedHost: "127.0.0.1",
                         expectedPort: 43123,
                         expected: .invalidURL)
    }

    private func assertParseError(_ text: String,
                                  expectedHost: String = "127.0.0.1",
                                  expectedPort: UInt16 = 43123,
                                  expected: ReadyURLParseError,
                                  file: StaticString = #filePath,
                                  line: UInt = #line) {
        XCTAssertThrowsError(try ReadyURLParser.parse(text,
                                                      launchID: "launch-test",
                                                      expectedHost: expectedHost,
                                                      expectedPort: expectedPort),
                             file: file,
                             line: line) { error in
            XCTAssertEqual(error as? ReadyURLParseError, expected, file: file, line: line)
        }
    }
}
