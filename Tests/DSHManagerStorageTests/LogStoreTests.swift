import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class LogStoreTests: XCTestCase {
    func testT34SecretsAreRedactedBeforeDiskAndExport() async throws {
        let temporary = try TemporaryRoot()
        let store = LogStore(root: temporary.path("manager"))
        let secret = "canary-token-123456789"
        await store.registerSecret(secret)
        await store.append(Fixtures.logEvent(message: "GET /?token=\(secret) Cookie: session=abc Authorization: Bearer xyz",
                                             metadata: ["Authorization": "Bearer raw", "safe": "value"]))
        let events = try await store.search(LogSearchQuery(instanceID: "instance"))
        XCTAssertEqual(events.count, 1)
        XCTAssertFalse(events[0].message.contains(secret))
        XCTAssertFalse(events[0].message.contains("abc"))
        XCTAssertFalse(events[0].message.contains("xyz"))
        XCTAssertEqual(events[0].metadata["Authorization"], "[REDACTED]")
        let segment = temporary.path("manager", "logs", "instance", "00000001.jsonl")
        let raw = try String(contentsOf: segment.url, encoding: .utf8)
        XCTAssertFalse(raw.contains(secret))
        XCTAssertFalse(raw.contains("Bearer raw"))
        let exported = try await store.export(instanceID: "instance", range: nil)
        let exportText = try String(contentsOf: exported, encoding: .utf8)
        XCTAssertFalse(exportText.contains(secret))
        XCTAssertEqual(try StorageSupport.permissions(exported), 0o600)
    }

    func testRotationSearchAndFilters() async throws {
        let temporary = try TemporaryRoot()
        let store = LogStore(root: temporary.path("manager"), maxSegmentBytes: 220, retainedSegments: 4)
        for index in 0..<20 {
            await store.append(Fixtures.logEvent(id: LogEventID("event-\(index)"),
                                                 message: "message \(index) " + String(repeating: "x", count: 80),
                                                 level: index % 2 == 0 ? .info : .error,
                                                 timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))))
        }
        let errors = try await store.search(LogSearchQuery(instanceID: "instance", levels: [.error], text: "message", limit: 3))
        XCTAssertFalse(errors.isEmpty)
        XCTAssertLessThanOrEqual(errors.count, 3)
        XCTAssertTrue(errors.allSatisfy { $0.level == .error })
        let directory = temporary.path("manager", "logs", "instance")
        let segments = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".jsonl") }
        XCTAssertLessThanOrEqual(segments.count, 4)
    }
}
