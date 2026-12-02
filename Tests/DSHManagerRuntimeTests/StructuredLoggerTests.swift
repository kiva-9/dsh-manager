import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class StructuredLoggerTests: XCTestCase {
    func testLogRedactsBeforeAppendAndDropsUnknownMetadata() async throws {
        let store = RecordingLogStore()
        let logger = StructuredLogger(store: store)
        let secret = "logging-canary-1234567890"
        await logger.registerSecret(secret)

        let event = try await logger.log(
            source: .stdout,
            level: .info,
            message: "ready token=\(secret) Cookie: session=cookie-canary",
            instanceID: InstanceID("instance-a"),
            metadata: ["pid": "42", "token": secret, "unknown_field": "must-be-dropped"]
        )

        let stored = await store.events
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.id, event.id)
        XCTAssertFalse(event.message.contains(secret))
        XCTAssertFalse(event.message.contains("cookie-canary"))
        XCTAssertTrue(event.message.contains("[REDACTED]"))
        XCTAssertEqual(event.metadata["pid"], "42")
        XCTAssertNil(event.metadata["token"])
        XCTAssertNil(event.metadata["unknown_field"])
        XCTAssertEqual(event.redactionVersion, 1)
    }

    func testRecordUsesStructuredSchemaAndFieldAllowlist() async {
        let store = RecordingLogStore()
        let logger = StructuredLogger(store: store)
        let instanceID = InstanceID("instance-a")
        let transactionID = UpdateTransactionID("transaction-a")
        let launchID = LaunchID("launch-a")
        let backupID = BackupID("backup-a")

        let record = await logger.record(
            source: .update,
            level: .notice,
            message: "phase changed",
            instanceID: instanceID,
            transactionID: transactionID,
            launchID: launchID,
            backupID: backupID,
            phaseFrom: "VERIFYING",
            phaseTo: "READY",
            reasonCode: "fixture.ready",
            durationMs: 12,
            metadata: ["pid": "7", "argv": "must-not-be-logged"]
        )

        XCTAssertEqual(record.schemaVersion, 1)
        XCTAssertEqual(record.severity, "notice")
        XCTAssertEqual(record.component, "update")
        XCTAssertEqual(record.instanceId, instanceID.rawValue)
        XCTAssertEqual(record.transactionId, transactionID.rawValue)
        XCTAssertEqual(record.launchId, launchID.rawValue)
        XCTAssertEqual(record.backupId, backupID.rawValue)
        XCTAssertEqual(record.phaseFrom, "VERIFYING")
        XCTAssertEqual(record.phaseTo, "READY")
        XCTAssertEqual(record.reasonCode, "fixture.ready")
        XCTAssertEqual(record.durationMs, 12)
        XCTAssertEqual(record.evidence["pid"], "7")
        XCTAssertNil(record.evidence["argv"])
    }
}
