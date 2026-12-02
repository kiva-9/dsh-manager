import Foundation
import XCTest

final class BrokerLogChannelTests: XCTestCase {
    func testBoundedRingBuffersWhileDetachedAndNeverPersistsRawLogs() throws {
        let fixture = try BrokerFixture(mode: .burst, burstLines: 400)
        let statusFD = try fixture.connect()
        let statusChallenge = try fixture.readChallenge(statusFD)
        let status = try fixture.sendRequest(statusFD, operation: "status", challenge: statusChallenge)
        XCTAssertTrue(status.ok)
        fixture.close(statusFD)
        _ = try fixture.waitForRecord(state: "detached")
        try Data().write(to: fixture.rootURL.appendingPathComponent("start-burst"))
        let finished = fixture.rootURL.appendingPathComponent("burst-finished")
        let deadline = Date().addingTimeInterval(12)
        while !FileManager.default.fileExists(atPath: finished.path), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))

        let fd = try fixture.connect()
        let challenge = try fixture.readChallenge(fd)
        let response = try fixture.sendRequest(fd,
                                               operation: "subscribeLogs",
                                               challenge: challenge,
                                               afterSequence: 0)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.logCapacity, 256)
        XCTAssertGreaterThan(response.droppedLogCount ?? 0, 0)
        XCTAssertTrue(try XCTUnwrap(response.initialLogs).isEmpty, "Oversized snapshots must use bounded log frames")
        let readiness = try fixture.readLogFrame(fd).entry
        XCTAssertTrue(readiness.text.hasPrefix("dsh web: http://127.0.0.1:3080/"))
        XCTAssertLessThanOrEqual(readiness.sequence, response.droppedLogCount ?? 0)
        let entries = try (0..<256).map { _ in try fixture.readLogFrame(fd).entry }
        XCTAssertEqual(entries.count, 256)
        XCTAssertGreaterThan(entries.first?.sequence ?? 0, 1)
        XCTAssertEqual(entries.last?.sequence, (response.droppedLogCount ?? 0) + UInt64(entries.count))
        // The child has flushed stdout, but its last pipe read may still be in flight.
        let marker = "line-400 "
        var tail = entries.map(\.text).joined()
        var previous = try XCTUnwrap(entries.last).sequence
        while !tail.contains(marker) {
            let next = try fixture.readLogFrame(fd).entry
            XCTAssertEqual(next.sequence, previous + 1)
            tail = String(tail.suffix(marker.count)) + next.text
            previous = next.sequence
        }
        for (left, right) in zip(entries, entries.dropFirst()) {
            XCTAssertLessThan(left.sequence, right.sequence)
        }
        fixture.close(fd)

        let recordData = try Data(contentsOf: fixture.recordURL)
        XCTAssertFalse(String(decoding: recordData, as: UTF8.self).contains("secret-canary"))
        let contents = try FileManager.default.contentsOfDirectory(at: fixture.rootURL,
                                                                   includingPropertiesForKeys: nil)
        XCTAssertFalse(contents.contains { $0.pathExtension == "log" || $0.pathExtension == "jsonl" })
    }
}
