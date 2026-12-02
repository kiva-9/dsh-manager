import DSHManagerCore
import DSHManagerStorage
import Darwin
import Foundation

public struct HelperProcessIdentity: Codable, Sendable, Hashable {
    public var pid: Int32
    public var pgid: Int32
    public var sid: Int32
    public var startTime: UInt64
    public var path: String
    public var cdHash: String?
    public var teamID: String?

    public func matches(_ expected: HelperProcessIdentity) -> Bool {
        pid == expected.pid && pgid == expected.pgid && sid == expected.sid && startTime == expected.startTime
            && Self.canonicalPath(path) == Self.canonicalPath(expected.path)
            && cdHash != nil && cdHash == expected.cdHash
    }

    static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

public enum HelperBrokerState: String, Codable, Sendable, Hashable {
    case running, detached, stopping, stopTimedOut, stopped, exited
}

public struct HelperStopEvidence: Codable, Sendable, Hashable {
    public var reason: StoppedReason
    public var termSentAt: Date?
    public var graceDeadline: Date?
    public var killSentAt: Date?
    public var outcomeCode: String?
    public var residualProcesses: [HelperProcessIdentity]
}

public struct HelperLaunchRecord: Codable, Sendable, Hashable {
    public var schemaVersion: Int
    public var protocolVersion: Int
    public var launchID: LaunchID
    public var versionID: String
    public var bootID: String
    public var supervisor: HelperProcessIdentity?
    public var child: HelperProcessIdentity
    public var executablePath: AbsolutePath
    public var profile: String
    public var requestedPort: UInt16?
    public var controlSocketPath: AbsolutePath
    public var createdAt: Date
    public var lastValidatedAt: Date
    public var detachedAt: Date?
    public var adoptedAt: Date?
    public var state: HelperBrokerState
    public var stop: HelperStopEvidence?
    public var exit: ProcessExit?

    var launch: ServiceLaunch {
        ServiceLaunch(id: launchID, versionID: versionID, pid: child.pid, startedAt: createdAt)
    }
}

struct ServiceLaunch: Sendable, Hashable {
    let id: LaunchID
    let versionID: String
    let pid: Int32
    let startedAt: Date
}

struct LaunchIntent: Codable, Sendable {
    let launchID: LaunchID
    let versionID: String
    let bootID: String
    var helperPID: Int32?
}

/// The intent is durable before the helper receives its bootstrap credential.
/// The helper owns the receipt and writes it atomically on each status change.
struct LaunchRecordStore: Sendable {
    private let directory: AbsolutePath
    private let writer = AtomicFileWriter()

    init(root: AbsolutePath) {
        directory = root.appending("runner")!
    }

    func write(_ intent: LaunchIntent) async throws {
        try await writer.writeAtomically(intent, to: intentURL, permissions: .privateFile)
    }

    func current() throws -> LaunchIntent? {
        try read(LaunchIntent.self, from: intentURL)
    }

    func receiptURL(_ id: LaunchID) throws -> URL {
        guard UUID(uuidString: id.rawValue) != nil else { throw ProcessSupervisorError.invalidReceipt }
        return directory.url.appendingPathComponent(id.rawValue + ".json", isDirectory: false)
    }

    func receipt(_ intent: LaunchIntent) throws -> HelperLaunchRecord? {
        guard let record = try read(HelperLaunchRecord.self, from: receiptURL(intent.launchID)) else { return nil }
        guard record.schemaVersion == 1, record.protocolVersion == 2,
              record.launchID == intent.launchID, record.versionID == intent.versionID,
              record.bootID == intent.bootID, record.supervisor?.pid == intent.helperPID else {
            throw ProcessSupervisorError.invalidReceipt
        }
        return record
    }

    func retirePrevious(_ intent: LaunchIntent?) {
        guard let intent, let url = try? receiptURL(intent.launchID) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private var intentURL: URL { directory.url.appendingPathComponent("current.json", isDirectory: false) }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw ProcessSupervisorError.invalidReceipt
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0, info.st_size <= 128 * 1024 else {
            throw ProcessSupervisorError.invalidReceipt
        }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
