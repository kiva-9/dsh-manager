import DSHManagerCore
import Darwin
import Foundation

enum BrokerState: String, Codable, Sendable, Hashable {
    case running
    case detached
    case stopping
    case stopTimedOut
    case stopped
    case exited
}

struct StopEvidence: Codable, Sendable, Hashable {
    var reason: StoppedReason
    var termSentAt: Date?
    var graceDeadline: Date?
    var killSentAt: Date?
    var outcomeCode: String?
    var residualProcesses: [ProcessIdentity]
}

struct LaunchRecord: Codable, Sendable, Hashable {
    var schemaVersion = 1
    var protocolVersion: Int
    var instanceID: InstanceID
    var launchID: LaunchID
    var activationID: ActivationID
    var runtimeGenerationID: RuntimeGenerationID
    var dataGenerationID: DataGenerationID
    var bootID: String
    var supervisor: ProcessIdentity?
    var child: ProcessIdentity
    var executablePath: AbsolutePath
    var profile: String
    var requestedPort: UInt16?
    var controlSocketPath: AbsolutePath
    var tokenKeychainRef: String?
    var createdAt: Date
    var lastValidatedAt: Date
    var detachedAt: Date?
    var adoptedAt: Date?
    var state: BrokerState
    var stop: StopEvidence?
    var exit: ProcessExit?

    var processHandle: ProcessHandle {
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

actor LaunchRecordStore {
    private let path: AbsolutePath
    private var record: LaunchRecord

    init(record: LaunchRecord, path: AbsolutePath) throws {
        self.path = path
        self.record = record
        try Self.write(record, to: path)
    }

    func current() -> LaunchRecord { record }

    func update(_ mutate: (inout LaunchRecord) throws -> Void) throws -> LaunchRecord {
        var updated = record
        try mutate(&updated)
        try Self.write(updated, to: path)
        record = updated
        return updated
    }

    private static func write(_ record: LaunchRecord, to path: AbsolutePath) throws {
        let directory = URL(fileURLWithPath: path.rawValue).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(record)
        let temporary = directory.appendingPathComponent(".\(path.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var openFD: Int32? = fd
        do {
            var written = 0
            while written < data.count {
                let count = data.withUnsafeBytes { pointer in
                    Darwin.write(fd, pointer.baseAddress!.advanced(by: written), data.count - written)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if count == 0 { throw POSIXError(.EIO) }
                written += count
            }
            if fsync(fd) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if close(fd) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            openFD = nil
            if rename(temporary.path, path.rawValue) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let directoryFD = open(directory.path, O_RDONLY | O_CLOEXEC)
            if directoryFD >= 0 {
                _ = fsync(directoryFD)
                _ = close(directoryFD)
            }
        } catch {
            if let openFD { _ = close(openFD) }
            _ = unlink(temporary.path)
            throw error
        }
    }
}
