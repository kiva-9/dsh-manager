import DSHManagerCore
import Darwin
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class LaunchRecordStoreTests: XCTestCase {
    func testIntentHelperReceiptAndManagerRecordRoundTrip() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root.url) }
        let store = LaunchRecordStore(root: root)
        let intent = LaunchIntent(instanceID: "instance-test",
                                  launchID: "launch-test",
                                  activationID: "activation-test",
                                  runtimeGenerationID: "runtime-test",
                                  dataGenerationID: "data-test",
                                  bootID: "boot-test",
                                  controlTokenKeychainRef: "control-token-account",
                                  helperPID: 52001,
                                  createdAt: Date(timeIntervalSince1970: 10))
        try await store.writeIntent(intent)
        let loadedIntent = try await store.loadIntent(instanceID: intent.instanceID, launchID: intent.launchID)
        XCTAssertEqual(loadedIntent, intent)

        var helperRecord = makeRecord(createdAt: Date(timeIntervalSince1970: 20))
        let helperURL = try await store.helperRecordURL(instanceID: helperRecord.instanceID,
                                                       launchID: helperRecord.launchID)
        try FileManager.default.createDirectory(at: helperURL.url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(helperRecord).write(to: helperURL.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: helperURL.rawValue)
        let loadedHelper = try await store.loadHelper(instanceID: helperRecord.instanceID,
                                                      launchID: helperRecord.launchID)
        XCTAssertEqual(loadedHelper, helperRecord)

        helperRecord.lastValidatedAt = Date(timeIntervalSince1970: 30)
        helperRecord.state = .detached
        try await store.save(helperRecord)
        let latest = try await store.latest(instanceID: helperRecord.instanceID)
        XCTAssertEqual(latest?.launchID, helperRecord.launchID)
        XCTAssertEqual(latest?.state, .detached)

        let attributes = try FileManager.default.attributesOfItem(atPath: helperURL.rawValue)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let managerURL = try await store.recordURL(instanceID: helperRecord.instanceID,
                                                   launchID: helperRecord.launchID)
        let managerAttributes = try FileManager.default.attributesOfItem(atPath: managerURL.rawValue)
        XCTAssertEqual((managerAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testRejectsSymlinkAndGroupReadableReceipt() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root.url) }
        let store = LaunchRecordStore(root: root)
        let record = makeRecord(createdAt: Date())
        let recordURL = try await store.recordURL(instanceID: record.instanceID, launchID: record.launchID)
        try FileManager.default.createDirectory(at: recordURL.url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let outside = root.url.appendingPathComponent("outside.json")
        try JSONEncoder().encode(record).write(to: outside)
        try FileManager.default.createSymbolicLink(atPath: recordURL.rawValue, withDestinationPath: outside.path)

        do {
            _ = try await store.load(instanceID: record.instanceID, launchID: record.launchID)
            XCTFail("Symlink receipt was accepted")
        } catch {
            XCTAssertTrue(error is StorageError)
        }

        try FileManager.default.removeItem(at: recordURL.url)
        try JSONEncoder().encode(record).write(to: recordURL.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: recordURL.rawValue)
        do {
            _ = try await store.load(instanceID: record.instanceID, launchID: record.launchID)
            XCTFail("Group-readable receipt was accepted")
        } catch {
            XCTAssertTrue(error is StorageError)
        }
    }

    private func makeTemporaryRoot() throws -> AbsolutePath {
        let url = URL(fileURLWithPath: "/tmp/dsh-record-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return AbsolutePath(url.path)!
    }

    private func makeRecord(createdAt: Date) -> HelperLaunchRecord {
        let child = HelperProcessIdentity(pid: 52002,
                                          pgid: 52002,
                                          sid: 52002,
                                          startTime: 2000,
                                          path: "/tmp/node",
                                          cdHash: String(repeating: "c", count: 64),
                                          teamID: nil)
        let supervisor = HelperProcessIdentity(pid: 52001,
                                               pgid: 52001,
                                               sid: 52001,
                                               startTime: 1000,
                                               path: "/tmp/DSHNodeHelper",
                                               cdHash: String(repeating: "b", count: 64),
                                               teamID: nil)
        return HelperLaunchRecord(schemaVersion: 1,
                                  protocolVersion: 1,
                                  instanceID: "instance-test",
                                  launchID: "launch-test",
                                  activationID: "activation-test",
                                  runtimeGenerationID: "runtime-test",
                                  dataGenerationID: "data-test",
                                  bootID: "boot-test",
                                  supervisor: supervisor,
                                  child: child,
                                  executablePath: AbsolutePath("/tmp/node")!,
                                  profile: "test-profile",
                                  requestedPort: 0,
                                  controlSocketPath: AbsolutePath("/tmp/control.sock")!,
                                  tokenKeychainRef: "control-token-account",
                                  createdAt: createdAt,
                                  lastValidatedAt: createdAt,
                                  detachedAt: nil,
                                  adoptedAt: nil,
                                  state: .running,
                                  stop: nil,
                                  exit: nil)
    }
}
