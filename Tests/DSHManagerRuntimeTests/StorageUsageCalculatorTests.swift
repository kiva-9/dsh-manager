import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class StorageUsageCalculatorTests: XCTestCase {
    func testMissingSharedCacheIsUnknownRatherThanZero() async throws {
        let root = try HistoryTemporaryRoot()
        let instance = HistoryModelFixtures.instance()
        let runtimeDirectory = root.url.appendingPathComponent("generations/runtime-a")
        let dataDirectory = root.url.appendingPathComponent("data-generations/data-a")
        try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: runtimeDirectory.appendingPathComponent("payload"))
        try Data("12345".utf8).write(to: dataDirectory.appendingPathComponent("payload"))
        let logsDirectory = root.url.appendingPathComponent("logs/\(instance.id.rawValue)")
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        try Data("1234567".utf8).write(to: logsDirectory.appendingPathComponent("segment.jsonl"))

        let runtime = HistoryModelFixtures.runtimeGeneration(
            id: RuntimeGenerationID("runtime-a"),
            instanceID: instance.id,
            version: SemanticVersion(major: 1, minor: 2, patch: 3),
            directory: AbsolutePath(runtimeDirectory.path)!
        )
        let data = HistoryModelFixtures.dataGeneration(
            id: DataGenerationID("data-a"),
            instanceID: instance.id,
            directory: AbsolutePath(dataDirectory.path)!
        )
        let runtimeRecord = try writeHistoryRuntimeManifest(
            runtime,
            at: root.url.appendingPathComponent("manifests/runtime-a.json")
        )
        let dataRecord = try writeHistoryDataManifest(
            data,
            at: root.url.appendingPathComponent("manifests/data-a.json")
        )
        let store = HistoryFakeInstanceStore(instances: [instance], records: [instance.id: [runtimeRecord, dataRecord]])
        let backup = HistoryModelFixtures.backup(instanceID: instance.id, totalBytes: 11)
        let backups = HistoryFakeBackupManager(backups: [backup])
        let calculator = StorageUsageCalculator(root: AbsolutePath(root.url.path)!,
                                                instanceStore: store,
                                                backupManager: backups)

        let snapshot = try await calculator.calculate(instanceID: instance.id)
        XCTAssertEqual(snapshot.bytes(for: .runtime), 3)
        XCTAssertEqual(snapshot.bytes(for: .data), 5)
        XCTAssertEqual(snapshot.bytes(for: .backups), 11)
        XCTAssertEqual(snapshot.bytes(for: .logs), 7)
        XCTAssertNil(snapshot.bytes(for: .cache))
        XCTAssertEqual(snapshot.unavailableReasons[.cache], "cache.shared_scope")
        XCTAssertFalse(snapshot.isComplete)
        XCTAssertNil(snapshot.totalBytes)
    }

    func testAuthoritativeEmptyListsAreZeroButMissingDirectoriesStayUnknown() async throws {
        let root = try HistoryTemporaryRoot()
        let instance = HistoryModelFixtures.instance()
        let logsDirectory = root.url.appendingPathComponent("logs/\(instance.id.rawValue)")
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let store = HistoryFakeInstanceStore(instances: [instance])
        let backups = HistoryFakeBackupManager(backups: [])
        let calculator = StorageUsageCalculator(root: AbsolutePath(root.url.path)!,
                                                instanceStore: store,
                                                backupManager: backups)

        let emptySnapshot = try await calculator.calculate(instanceID: instance.id)
        XCTAssertEqual(emptySnapshot.bytes(for: .runtime), 0)
        XCTAssertEqual(emptySnapshot.bytes(for: .data), 0)
        XCTAssertEqual(emptySnapshot.bytes(for: .backups), 0)
        XCTAssertEqual(emptySnapshot.bytes(for: .logs), 0)
        XCTAssertNil(emptySnapshot.bytes(for: .cache))

        try FileManager.default.removeItem(at: logsDirectory)
        let missingLogsSnapshot = try await calculator.calculate(instanceID: instance.id)
        XCTAssertNil(missingLogsSnapshot.bytes(for: .logs))
        XCTAssertEqual(missingLogsSnapshot.unavailableReasons[.logs], "logs.directory_missing")
    }
}
