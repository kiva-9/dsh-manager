import Darwin
import Foundation
import XCTest

final class BrokerFakeChildTests: XCTestCase {
    func testFakeChildGetsSanitizedEnvironmentAndNoInheritedCanaryFD() throws {
        let fixture = try BrokerFixture()
        Thread.sleep(forTimeInterval: 0.2)
        let fd = try fixture.connect()
        let challenge = try fixture.readChallenge(fd)
        let response = try fixture.sendRequest(fd,
                                               operation: "subscribeLogs",
                                               challenge: challenge,
                                               afterSequence: 0)
        XCTAssertTrue(response.ok)
        var text = (response.initialLogs ?? []).map(\.text).joined()
        let deadline = Date().addingTimeInterval(3)
        while !text.contains("canaryfd=") && Date() < deadline {
            let frame = try fixture.readLogFrame(fd)
            text += frame.entry.text
        }
        fixture.close(fd)
        XCTAssertTrue(text.contains("profile=test-profile"))
        XCTAssertTrue(text.contains("node_options=unset"))
        XCTAssertTrue(text.contains("dyld=unset"))
        XCTAssertTrue(text.contains("canaryfd=0"))

        let recordData = try Data(contentsOf: fixture.recordURL)
        XCTAssertFalse(String(decoding: recordData, as: UTF8.self).contains("secret-canary"))
        let contents = try FileManager.default.contentsOfDirectory(at: fixture.rootURL,
                                                                   includingPropertiesForKeys: nil)
        XCTAssertFalse(contents.contains { $0.pathExtension == "log" || $0.pathExtension == "jsonl" })
    }

    func testDescendantIsStoppedWithVerifiedProcessGroup() throws {
        let fixture = try BrokerFixture(mode: .descendant)
        let descendantURL = fixture.rootURL.appendingPathComponent("descendant.pid")
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: descendantURL.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        let descendantText = try String(contentsOf: descendantURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let descendantPID = try XCTUnwrap(Int32(descendantText))
        XCTAssertGreaterThan(descendantPID, 1)

        let fd = try fixture.connect()
        let challenge = try fixture.readChallenge(fd)
        let response = try fixture.sendRequest(fd,
                                               operation: "stop",
                                               challenge: challenge,
                                               reason: "userRequested")
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.record?.state, "stopped")
        fixture.close(fd)
        XCTAssertNotEqual(fixture.waitForHelperExit(), -1)

        let descendantDeadline = Date().addingTimeInterval(2)
        while kill(descendantPID, 0) == 0 && Date() < descendantDeadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertNotEqual(kill(descendantPID, 0), 0)
    }
}
