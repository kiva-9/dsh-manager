import DSHManagerCore
import DSHManagerStorage
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class ProcessReceiptSafetyTests: XCTestCase {
    func testChildOutputIsPublishedThroughTheLogStoreRedactor() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-log-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let root = try XCTUnwrap(AbsolutePath(validating: path.path))
        let logs = LogStore(root: root)
        let supervisor = ProcessSupervisor(root: root, helperExecutable: root.appending("helper")!,
                                           keychain: ReceiptFixtureKeychain(), logs: logs)
        let launchID = LaunchID(UUID().uuidString)
        let line = "dsh web: http://127.0.0.1:41340/"
        let entry = HelperLogEntry(sequence: 42, timestamp: Date(), source: .stdout, text: line, redactionVersion: 0)
        await supervisor.publishOutput(entry, launchID: launchID, message: line, level: .info)
        let stored = try await logs.search(LogSearchQuery())
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.source, .stdout)
        XCTAssertEqual(stored.first?.message, line)
        XCTAssertEqual(stored.first?.metadata["launch_id"], launchID.rawValue)
        XCTAssertEqual(stored.first?.metadata["sequence"], "42")
    }

    func testUnknownWriterCannotBeTreatedAsStopped() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-startup-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let root = try XCTUnwrap(AbsolutePath(validating: path.path))
        let store = LaunchRecordStore(root: root)
        let fixed = FixedEnvironment(root: root.appending("environment")!)
        let inspector = FixtureBootIdentity()
        let supervisor = ProcessSupervisor(root: root, helperExecutable: root.appending("helper")!,
                                           keychain: ReceiptFixtureKeychain(), logs: LogStore(root: root), inspector: inspector)
        var intent = LaunchIntent(launchID: LaunchID(UUID().uuidString), versionID: "1.0.0",
                                  bootID: inspector.bootID()!, helperPID: nil)
        try await store.write(intent)
        let beforeBootstrap = try await supervisor.reclaim(version: nil, environment: fixed)
        XCTAssertNil(beforeBootstrap)

        intent.helperPID = 65530
        try await store.write(intent)
        do {
            _ = try await supervisor.reclaim(version: nil, environment: fixed)
            XCTFail("A missing receipt cannot prove that the writer stopped.")
        } catch ProcessSupervisorError.launchNotConfirmed {
        }
    }
}

private struct FixtureBootIdentity: ProcessIdentityInspecting {
    func identity(for pid: Int32) -> HelperProcessIdentity? { nil }
    func bootID() -> String? { "fixture-boot" }
}

private struct ReceiptFixtureKeychain: KeychainStoring {
    func read(_ descriptor: KeychainDescriptor) async throws -> Data? { nil }
    func write(_ data: Data, for descriptor: KeychainDescriptor) async throws {}
    func delete(_ descriptor: KeychainDescriptor) async throws {}
}
