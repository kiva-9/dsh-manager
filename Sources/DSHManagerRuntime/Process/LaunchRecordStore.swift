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

    public var executableIdentity: String {
        if let cdHash { return "cdhash-sha256-\(cdHash)" }
        return "unverified:\(path)"
    }

    public func matches(_ expected: HelperProcessIdentity, requireCDHash: Bool = true) -> Bool {
        guard pid == expected.pid,
              pgid == expected.pgid,
              sid == expected.sid,
              startTime == expected.startTime,
              Self.canonicalPath(path) == Self.canonicalPath(expected.path) else { return false }
        guard requireCDHash else { return true }
        guard let expectedHash = expected.cdHash else { return true }
        return cdHash == expectedHash
    }

    static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

public enum HelperBrokerState: String, Codable, Sendable, Hashable {
    case running
    case detached
    case stopping
    case stopTimedOut
    case stopped
    case exited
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
    public var instanceID: InstanceID
    public var launchID: LaunchID
    public var activationID: ActivationID
    public var runtimeGenerationID: RuntimeGenerationID
    public var dataGenerationID: DataGenerationID
    public var bootID: String
    public var supervisor: HelperProcessIdentity?
    public var child: HelperProcessIdentity
    public var executablePath: AbsolutePath
    public var profile: String
    public var requestedPort: UInt16?
    public var controlSocketPath: AbsolutePath
    public var tokenKeychainRef: String?
    public var createdAt: Date
    public var lastValidatedAt: Date
    public var detachedAt: Date?
    public var adoptedAt: Date?
    public var state: HelperBrokerState
    public var stop: HelperStopEvidence?
    public var exit: ProcessExit?

    public var processHandle: ProcessHandle {
        ProcessHandle(instanceID: instanceID,
                      launchID: launchID,
                      activationID: activationID,
                      runtimeGenerationID: runtimeGenerationID,
                      dataGenerationID: dataGenerationID,
                      pid: child.pid,
                      processGroupID: child.pgid,
                      processStartTime: child.startTime,
                      executableIdentity: child.executableIdentity,
                      startedAt: createdAt)
    }
}

public struct LaunchIntent: Codable, Sendable, Hashable {
    public var instanceID: InstanceID
    public var launchID: LaunchID
    public var activationID: ActivationID
    public var runtimeGenerationID: RuntimeGenerationID
    public var dataGenerationID: DataGenerationID
    public var bootID: String
    public var controlTokenKeychainRef: String
    public var helperPID: Int32?
    public var createdAt: Date
}

/// Manager-side persistence for helper receipts and pre-spawn intents. The
/// receipt schema is the helper's wire schema so a post-spawn crash remains
/// reconcilable without a second source of process identity.
public actor LaunchRecordStore {
    private let root: AbsolutePath
    private let writer: AtomicFileWriter

    public init(root: AbsolutePath, writer: AtomicFileWriter = AtomicFileWriter()) {
        self.root = root
        self.writer = writer
    }

    public func processDirectory(instanceID: InstanceID) throws -> AbsolutePath {
        let instances = try append("instances", to: root)
        let instance = try append(instanceID.rawValue, to: instances)
        return try append("process", to: instance)
    }

    public func recordURL(instanceID: InstanceID, launchID: LaunchID) throws -> AbsolutePath {
        try append("\(launchID.rawValue).json", to: processDirectory(instanceID: instanceID))
    }

    public func helperRecordURL(instanceID: InstanceID, launchID: LaunchID) throws -> AbsolutePath {
        try append("\(launchID.rawValue).helper.json", to: processDirectory(instanceID: instanceID))
    }

    public func intentURL(instanceID: InstanceID, launchID: LaunchID) throws -> AbsolutePath {
        try append("\(launchID.rawValue).intent.json", to: processDirectory(instanceID: instanceID))
    }

    public func writeIntent(_ intent: LaunchIntent) async throws {
        let url = try intentURL(instanceID: intent.instanceID, launchID: intent.launchID)
        try await writer.writeAtomically(intent, to: url.url, permissions: .privateFile)
    }

    public func updateIntent(_ intent: LaunchIntent) async throws {
        try await writeIntent(intent)
    }

    public func loadIntent(instanceID: InstanceID, launchID: LaunchID) async throws -> LaunchIntent? {
        let url = try intentURL(instanceID: instanceID, launchID: launchID)
        guard let data = try readFile(url) else { return nil }
        return try JSONDecoder().decode(LaunchIntent.self, from: data)
    }

    public func removeIntent(instanceID: InstanceID, launchID: LaunchID) async throws {
        let url = try intentURL(instanceID: instanceID, launchID: launchID)
        if unlink(url.rawValue) != 0, errno != ENOENT {
            throw storageError("process.intent_cleanup_failed", url)
        }
    }

    public func save(_ record: HelperLaunchRecord) async throws {
        let url = try recordURL(instanceID: record.instanceID, launchID: record.launchID)
        try await writer.writeAtomically(record, to: url.url, permissions: .privateFile)
    }

    public func load(instanceID: InstanceID, launchID: LaunchID) async throws -> HelperLaunchRecord? {
        let url = try recordURL(instanceID: instanceID, launchID: launchID)
        guard let data = try readFile(url) else { return nil }
        let record = try JSONDecoder().decode(HelperLaunchRecord.self, from: data)
        guard record.instanceID == instanceID, record.launchID == launchID else {
            throw storageError("process.record_identity_mismatch", url)
        }
        return record
    }

    public func loadHelper(instanceID: InstanceID, launchID: LaunchID) async throws -> HelperLaunchRecord? {
        let url = try helperRecordURL(instanceID: instanceID, launchID: launchID)
        guard let data = try readFile(url) else { return nil }
        let record = try JSONDecoder().decode(HelperLaunchRecord.self, from: data)
        guard record.instanceID == instanceID, record.launchID == launchID else {
            throw storageError("process.record_identity_mismatch", url)
        }
        return record
    }

    public func latest(instanceID: InstanceID) async throws -> HelperLaunchRecord? {
        let directory = try processDirectory(instanceID: instanceID)
        return try latestRecord(instanceID: instanceID, directory: directory, names: recordNames(in: directory))
    }

    /// An instance with no launch evidence has never started. A pending launch or unreadable record is inconclusive.
    public func unattachedLiveness(instanceID: InstanceID) throws -> ProcessLiveness {
        let directory = try processDirectory(instanceID: instanceID)
        let names = try recordNames(in: directory)
        let record = try latestRecord(instanceID: instanceID, directory: directory, names: names)
        for name in names where name.hasSuffix(".intent.json") {
            let url = try append(name, to: directory)
            guard let data = try readFile(url) else { continue }
            let intent = try JSONDecoder().decode(LaunchIntent.self, from: data)
            guard intent.instanceID == instanceID else { throw storageError("process.intent_identity_mismatch", url) }
            guard let record, intent.createdAt <= record.createdAt else { return .unknown }
        }
        guard let record else { return .stopped(nil) }
        if let exit = record.exit { return .exited(exit) }
        return record.state == .stopped ? .stopped(record.stop?.reason) : .unknown
    }

    private func recordNames(in directory: AbsolutePath) throws -> [String] {
        var info = stat()
        guard lstat(directory.rawValue, &info) == 0 else {
            if errno == ENOENT { return [] }
            throw storageError("process.record_directory_unavailable", directory)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw storageError("process.record_directory_invalid", directory) }
        return try FileManager.default.contentsOfDirectory(atPath: directory.rawValue)
    }

    private func latestRecord(instanceID: InstanceID, directory: AbsolutePath, names: [String]) throws -> HelperLaunchRecord? {
        var records: [(record: HelperLaunchRecord, isHelper: Bool)] = []
        for name in names where name.hasSuffix(".json") && !name.hasSuffix(".intent.json") {
            let url = try append(name, to: directory)
            guard let data = try readFile(url) else { continue }
            let record = try JSONDecoder().decode(HelperLaunchRecord.self, from: data)
            guard record.instanceID == instanceID else {
                throw storageError("process.record_instance_mismatch", url)
            }
            records.append((record, name.hasSuffix(".helper.json")))
        }
        return records.sorted {
            if $0.record.createdAt == $1.record.createdAt {
                if $0.record.launchID == $1.record.launchID {
                    if $0.isHelper != $1.isHelper { return !$0.isHelper }
                    return $0.record.lastValidatedAt > $1.record.lastValidatedAt
                }
                return $0.record.launchID.rawValue < $1.record.launchID.rawValue
            }
            return $0.record.createdAt > $1.record.createdAt
        }.first?.record
    }

    private func append(_ component: String, to path: AbsolutePath) throws -> AbsolutePath {
        guard !component.isEmpty, component != ".", component != "..",
              !component.contains("/"), !component.contains("\\"),
              !component.contains("\0"), !component.contains("\n"), !component.contains("\r"),
              let result = path.appending(component) else {
            throw storageError("process.invalid_record_path", path)
        }
        return result
    }

    private func readFile(_ path: AbsolutePath) throws -> Data? {
        var info = stat()
        let result = lstat(path.rawValue, &info)
        guard result == 0 else {
            if errno == ENOENT { return nil }
            throw storageError("process.record_lstat_failed", path)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw storageError("process.record_not_regular_file", path)
        }
        guard (info.st_mode & 0o077) == 0 else {
            throw storageError("process.record_permissions_invalid", path)
        }
        return try Data(contentsOf: path.url)
    }

    private func storageError(_ code: String, _ path: AbsolutePath) -> StorageError {
        StorageError(code: code,
                     message: "The launch record could not be read or written safely.",
                     diagnosticContext: DiagnosticContext(operation: "process.launchRecord",
                                                           redactedPath: path,
                                                           errorCategory: "storage"),
                     isRetryable: false,
                     userImpact: "Process state remains unconfirmed; no signal was sent.",
                     recoveryActions: [.exportDiagnostics, .manualRecovery])
    }
}
