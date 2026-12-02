import CryptoKit
import DSHManagerCore
import Darwin
import Foundation

public enum HelperControlOperation: String, Codable, Sendable, Hashable {
    case status
    case adopt
    case detach
    case stop
    case forceStop
    case subscribeLogs
}

public struct HelperControlCommand: Codable, Sendable, Hashable {
    public var operation: HelperControlOperation
    public var reason: StoppedReason?
    public var expectedLaunchID: String?
    public var afterSequence: UInt64?

    public init(operation: HelperControlOperation,
                reason: StoppedReason? = nil,
                expectedLaunchID: String? = nil,
                afterSequence: UInt64? = nil) {
        self.operation = operation
        self.reason = reason
        self.expectedLaunchID = expectedLaunchID
        self.afterSequence = afterSequence
    }

    func validate() throws {
        switch operation {
        case .status, .detach:
            guard reason == nil, expectedLaunchID == nil, afterSequence == nil else {
                throw HelperControlError.invalidCommand
            }
        case .adopt:
            guard reason == nil, expectedLaunchID?.isEmpty == false, afterSequence == nil else {
                throw HelperControlError.invalidCommand
            }
        case .stop, .forceStop:
            guard reason != nil, expectedLaunchID == nil, afterSequence == nil else {
                throw HelperControlError.invalidCommand
            }
        case .subscribeLogs:
            guard reason == nil, expectedLaunchID == nil else {
                throw HelperControlError.invalidCommand
            }
        }
    }
}

public struct HelperLogEntry: Codable, Sendable, Hashable {
    public var sequence: UInt64
    public var timestamp: Date
    public var source: LogSource
    public var text: String
    public var redactionVersion: Int
}

public struct HelperControlResponse: Codable, Sendable, Hashable {
    public var type: String
    public var protocolVersion: Int
    public var requestID: UInt64
    public var ok: Bool
    public var errorCode: String?
    public var message: String?
    public var record: HelperLaunchRecord?
    public var logCapacity: Int?
    public var droppedLogCount: UInt64?
    public var lastRequestID: UInt64?
    public var initialLogs: [HelperLogEntry]?
    public var lastLogSequence: UInt64?
}

public protocol HelperControlSession: Sendable {
    func command(_ command: HelperControlCommand, requestID: UInt64) async throws -> HelperControlResponse
    func logs(after sequence: UInt64,
              requestID: UInt64,
              onEntry: @escaping @Sendable (HelperLogEntry) async -> Void) async throws
    func close() async
}

public protocol HelperControlConnecting: Sendable {
    func connect(socketPath: AbsolutePath,
                 launchID: LaunchID,
                 token: Data,
                 requestID: UInt64) async throws -> any HelperControlSession
}

public struct HelperControlClient: HelperControlConnecting {
    public init() {}

    public func connect(socketPath: AbsolutePath,
                        launchID: LaunchID,
                        token: Data,
                        requestID: UInt64) async throws -> any HelperControlSession {
        guard token.count == 32 else { throw HelperControlError.invalidCredential }
        return try LiveHelperControlSession(socketPath: socketPath,
                                            launchID: launchID,
                                            token: token,
                                            initialRequestID: requestID)
    }
}

public enum HelperControlError: Error, Sendable, Equatable {
    case invalidCredential
    case invalidCommand
    case invalidFrame
    case incompatibleVersion
    case challengeExpired
    case authenticationFailed
    case socketFailed(Int32)
    case connectionClosed
    case helperRejected(code: String)
}

private struct HelperSignedPayload: Codable, Sendable, Hashable {
    var protocolVersion: Int
    var launchID: String
    var requestID: UInt64
    var command: HelperControlCommand
    var challenge: String
}

private struct HelperAuthenticatedRequest: Codable, Sendable, Hashable {
    var type = "request"
    var protocolVersion: Int
    var launchID: String
    var requestID: UInt64
    var command: HelperControlCommand
    var challenge: String
    var mac: String
}

private struct HelperChallenge: Decodable, Sendable {
    var type: String
    var protocolVersion: Int
    var challenge: String
    var expiresAt: Date
}

private struct HelperLogFrame: Decodable, Sendable {
    var type: String
    var protocolVersion: Int
    var entry: HelperLogEntry
}

/// Locked FD wrapper. A session executes one control operation at a time;
/// close() may interrupt a blocking log read from another task.
private final class LiveHelperControlSession: HelperControlSession, @unchecked Sendable {
    private static let protocolVersion = 1
    private static let maximumFrameBytes = 64 * 1024

    private let fd: Int32
    private let launchID: LaunchID
    private let token: Data
    private var initialChallenge: HelperChallenge?
    private let requestLock = NSLock()
    private let lock = NSLock()
    private var closed = false

    init(socketPath: AbsolutePath, launchID: LaunchID, token: Data, initialRequestID: UInt64) throws {
        _ = initialRequestID
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HelperControlError.socketFailed(errno) }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.rawValue.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            _ = Darwin.close(fd)
            throw HelperControlError.socketFailed(ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            for (index, byte) in bytes.enumerated() { destination[index] = byte }
            destination[bytes.count] = 0
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            Darwin.connect(fd,
                           pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 },
                           size)
        }
        guard result == 0 else {
            let code = errno
            _ = Darwin.close(fd)
            throw HelperControlError.socketFailed(code)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        do {
            self.initialChallenge = try Self.readChallenge(fd)
            self.fd = fd
            self.launchID = launchID
            self.token = token
        } catch {
            _ = Darwin.close(fd)
            throw error
        }
    }

    deinit {
        lock.lock()
        let shouldClose = !closed
        closed = true
        lock.unlock()
        if shouldClose {
            Darwin.shutdown(fd, SHUT_RDWR)
            _ = Darwin.close(fd)
        }
    }

    func command(_ command: HelperControlCommand, requestID: UInt64) async throws -> HelperControlResponse {
        try command.validate()
        let response = try await perform(command, requestID: requestID)
        guard response.type == "response", response.protocolVersion == Self.protocolVersion,
              response.requestID == requestID else {
            throw HelperControlError.invalidFrame
        }
        guard response.ok else {
            throw HelperControlError.helperRejected(code: response.errorCode ?? "helper_rejected")
        }
        return response
    }

    func logs(after sequence: UInt64,
              requestID: UInt64,
              onEntry: @escaping @Sendable (HelperLogEntry) async -> Void) async throws {
        let command = HelperControlCommand(operation: .subscribeLogs, afterSequence: sequence)
        let response = try await perform(command, requestID: requestID)
        guard response.type == "response", response.protocolVersion == Self.protocolVersion,
              response.requestID == requestID, response.ok else {
            throw HelperControlError.helperRejected(code: response.errorCode ?? "log_subscription_failed")
        }
        var timeout = timeval(tv_sec: 0, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        for entry in response.initialLogs ?? [] {
            try Task.checkCancellation()
            await onEntry(entry)
        }
        while true {
            try Task.checkCancellation()
            let data = try Self.readLine(fd)
            let frame = try JSONDecoder().decode(HelperLogFrame.self, from: data)
            guard frame.type == "log", frame.protocolVersion == Self.protocolVersion else {
                throw HelperControlError.invalidFrame
            }
            await onEntry(frame.entry)
        }
    }

    nonisolated func close() async {
        closeSynchronously()
    }

    private nonisolated func closeSynchronously() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        Darwin.shutdown(fd, SHUT_RDWR)
        _ = Darwin.close(fd)
        lock.unlock()
    }

    private func perform(_ command: HelperControlCommand, requestID: UInt64) async throws -> HelperControlResponse {
        try requestLock.withLock {
            try sendRequest(command, requestID: requestID)
        }
    }

    private static func readChallenge(_ fd: Int32) throws -> HelperChallenge {
        let value = try JSONDecoder().decode(HelperChallenge.self, from: readLine(fd))
        guard value.type == "challenge", value.protocolVersion == protocolVersion, !value.challenge.isEmpty else {
            throw HelperControlError.invalidFrame
        }
        return value
    }

    private func sendRequest(_ command: HelperControlCommand, requestID: UInt64) throws -> HelperControlResponse {
        try command.validate()
        let next = try initialChallenge ?? Self.readChallenge(fd)
        initialChallenge = nil
        guard Date() <= next.expiresAt else { throw HelperControlError.challengeExpired }
        let challenge = next.challenge
        let payload = HelperSignedPayload(protocolVersion: Self.protocolVersion,
                                          launchID: launchID.rawValue,
                                          requestID: requestID,
                                          command: command,
                                          challenge: challenge)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payloadData = try encoder.encode(payload)
        let digest = HMAC<SHA256>.authenticationCode(for: payloadData, using: SymmetricKey(data: token))
        let request = HelperAuthenticatedRequest(type: "request",
                                                 protocolVersion: Self.protocolVersion,
                                                 launchID: launchID.rawValue,
                                                 requestID: requestID,
                                                 command: command,
                                                 challenge: challenge,
                                                 mac: Data(digest).base64EncodedString())
        var data = try JSONEncoder().encode(request)
        data.append(0x0A)
        try Self.writeAll(data, to: fd)
        let line = try Self.readLine(fd)
        return try JSONDecoder().decode(HelperControlResponse.self, from: line)
    }

    private static func readLine(_ fd: Int32) throws -> Data {
        var data = Data()
        var byte: UInt8 = 0
        // The payload limit excludes the terminating newline.
        while data.count <= maximumFrameBytes {
            let count = recv(fd, &byte, 1, 0)
            if count == 1 {
                if byte == 0x0A { return data }
                data.append(byte)
                continue
            }
            if count == 0 { throw HelperControlError.connectionClosed }
            if errno == EINTR { continue }
            throw HelperControlError.socketFailed(errno)
        }
        throw HelperControlError.invalidFrame
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { pointer in
                Darwin.send(fd,
                            pointer.baseAddress!.advanced(by: offset),
                            data.count - offset,
                            Int32(MSG_NOSIGNAL))
            }
            if count > 0 {
                offset += count
                continue
            }
            if count < 0 && errno == EINTR { continue }
            throw HelperControlError.socketFailed(errno)
        }
    }
}
