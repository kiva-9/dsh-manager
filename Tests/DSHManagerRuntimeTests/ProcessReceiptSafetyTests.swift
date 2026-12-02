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

    func testStopWaitsForDurableExitAfterLosingLiveIdentity() async throws {
        let temporary = try RegistryTemporaryRoot()
        let root = temporary.path
        let environment = FixedEnvironment(root: root.appending("environment")!)
        let lease = try await SharedRootLockRegistry(managerRoot: root).acquire(
            roots: [environment.dshHome, environment.agentsHome], profileName: environment.profile
        )
        let version = try XCTUnwrap(SemanticVersion("1.0.0"))
        let candidate = try makeRegistryCandidate(packumentURL: RegistryConfiguration.officialPackumentURL,
                                                   tarballURL: URL(string: "https://registry.npmjs.org/fixture.tgz")!,
                                                   version: version,
                                                   integrity: RegistryPackumentFactory.integrity(Data("fixture".utf8)))
        let node = NodeRuntimeIdentity(id: NodeRuntimeID("fixture"), version: version, abi: "137",
                                       os: "macos", arch: "arm64", downloadURL: URL(string: "https://nodejs.org/fixture")!,
                                       sha256: String(repeating: "a", count: 64), signatureStatus: .adHocSigned,
                                       directory: root.appending("node")!)
        let installed = InstalledVersion(id: version.description, release: candidate, node: node,
                                         directory: root.appending("version")!, cliRelativePath: RelativePath("cli.js")!,
                                         installedAt: Date())
        let inspector = FixtureBootIdentity()
        let launchID = LaunchID(UUID().uuidString)
        let helper = HelperProcessIdentity(pid: 41, pgid: 41, sid: 41, startTime: 900, path: root.rawValue + "/helper", cdHash: "fixture")
        let child = HelperProcessIdentity(pid: 42, pgid: 42, sid: 42, startTime: 901,
                                          path: installed.nodeExecutable.rawValue, cdHash: "fixture")
        let intent = LaunchIntent(launchID: launchID, versionID: installed.id, bootID: inspector.bootID()!, helperPID: helper.pid)
        let records = LaunchRecordStore(root: root)
        try await records.write(intent)
        let receipt = try records.receiptURL(launchID)
        let writer = AtomicFileWriter()
        let created = Date()
        var record = HelperLaunchRecord(schemaVersion: 1, protocolVersion: 2, launchID: launchID, versionID: installed.id,
                                        bootID: intent.bootID, supervisor: helper, child: child, executablePath: installed.nodeExecutable,
                                        profile: environment.profile, requestedPort: 0, controlSocketPath: root.appending("closed.sock")!,
                                        createdAt: created, lastValidatedAt: created, state: .running)
        try await writer.writeAtomically(record, to: receipt, permissions: .privateFile)
        record.state = .exited
        record.exit = ProcessExit(kind: .normal, exitCode: 42, exitedAt: Date())
        let exited = record
        let (reads, onRead) = AsyncStream<Void>.makeStream()
        let publishExit = Task {
            for await _ in reads {
                try await Task.sleep(for: .milliseconds(150))
                await lease.release()
                try await writer.writeAtomically(exited, to: receipt, permissions: .privateFile)
                break
            }
        }
        defer {
            onRead.finish()
            publishExit.cancel()
        }
        let control = NoStopControl()
        let supervisor = ProcessSupervisor(root: root, helperExecutable: root.appending("helper")!,
                                           keychain: ReceiptFixtureKeychain(onRead: { onRead.yield(()) }),
                                           logs: LogStore(root: root), inspector: inspector, control: control)

        try await supervisor.stop(version: installed, environment: environment)
        try await publishExit.value
        let connectionAttempts = await control.connectionAttempts
        XCTAssertEqual(connectionAttempts, 0)
        XCTAssertEqual(try records.receipt(intent)?.exit?.exitCode, 42)
    }
}

private struct FixtureBootIdentity: ProcessIdentityInspecting {
    func identity(for pid: Int32) -> HelperProcessIdentity? { nil }
    func bootID() -> String? { "fixture-boot" }
}

private struct ReceiptFixtureKeychain: KeychainStoring {
    var onRead: (@Sendable () -> Void)?

    func read(_ descriptor: KeychainDescriptor) async throws -> Data? {
        guard let onRead else { return nil }
        onRead()
        return Data(repeating: 1, count: 32)
    }
    func write(_ data: Data, for descriptor: KeychainDescriptor) async throws {}
    func delete(_ descriptor: KeychainDescriptor) async throws {}
}

private actor NoStopControl: HelperControlConnecting {
    private(set) var connectionAttempts = 0

    func connect(socketPath: AbsolutePath, launchID: LaunchID, token: Data,
                 requestID: UInt64) async throws -> any HelperControlSession {
        connectionAttempts += 1
        throw HelperControlError.connectionClosed
    }
}
