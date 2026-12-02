import CryptoKit
import Foundation
import DSHManagerCore

enum BrokerProtocol {
    static let version = 1
    static let maxFrameBytes = 64 * 1024
    static let challengeLifetime: Duration = .seconds(10)
}

enum ControlOperation: String, Codable, Sendable, Hashable {
    case status
    case adopt
    case detach
    case stop
    case forceStop
    case subscribeLogs
}

struct ControlCommand: Codable, Sendable, Hashable {
    var operation: ControlOperation
    var reason: StoppedReason?
    var expectedLaunchID: String?
    var afterSequence: UInt64?

    init(operation: ControlOperation,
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
        case .status, .adopt, .detach, .subscribeLogs:
            if reason != nil { throw BrokerProtocolError.invalidCommand }
            if operation == .adopt && expectedLaunchID == nil {
                throw BrokerProtocolError.invalidCommand
            }
        case .stop, .forceStop:
            if reason == nil { throw BrokerProtocolError.invalidCommand }
            if expectedLaunchID != nil || afterSequence != nil {
                throw BrokerProtocolError.invalidCommand
            }
        }
        if afterSequence != nil && operation != .subscribeLogs {
            throw BrokerProtocolError.invalidCommand
        }
    }
}

struct SignedRequestPayload: Codable, Sendable, Hashable {
    var protocolVersion: Int
    var launchID: String
    var requestID: UInt64
    var command: ControlCommand
    var challenge: String
}

struct AuthenticatedRequest: Codable, Sendable, Hashable {
    var type = "request"
    var protocolVersion: Int
    var launchID: String
    var requestID: UInt64
    var command: ControlCommand
    var challenge: String
    var mac: String

    var payload: SignedRequestPayload {
        SignedRequestPayload(protocolVersion: protocolVersion,
                             launchID: launchID,
                             requestID: requestID,
                             command: command,
                             challenge: challenge)
    }
}

struct ChallengeMessage: Codable, Sendable, Hashable {
    var type = "challenge"
    var protocolVersion: Int
    var challenge: String
    var expiresAt: Date
}

struct ControlResponse: Codable, Sendable, Hashable {
    var type = "response"
    var protocolVersion: Int
    var requestID: UInt64
    var ok: Bool
    var errorCode: String?
    var message: String?
    var record: LaunchRecord?
    var logCapacity: Int?
    var droppedLogCount: UInt64?
    var lastRequestID: UInt64?
    var initialLogs: [LogEntry]?
    var lastLogSequence: UInt64?

    init(protocolVersion: Int,
         requestID: UInt64,
         ok: Bool,
         errorCode: String? = nil,
         message: String? = nil,
         record: LaunchRecord? = nil,
         logCapacity: Int? = nil,
         droppedLogCount: UInt64? = nil,
         lastRequestID: UInt64? = nil,
         initialLogs: [LogEntry]? = nil,
         lastLogSequence: UInt64? = nil) {
        self.type = "response"
        self.protocolVersion = protocolVersion
        self.requestID = requestID
        self.ok = ok
        self.errorCode = errorCode
        self.message = message
        self.record = record
        self.logCapacity = logCapacity
        self.droppedLogCount = droppedLogCount
        self.lastRequestID = lastRequestID
        self.initialLogs = initialLogs
        self.lastLogSequence = lastLogSequence
    }

    static func failure(protocolVersion: Int,
                        requestID: UInt64,
                        code: String,
                        message: String) -> ControlResponse {
        ControlResponse(protocolVersion: protocolVersion,
                        requestID: requestID,
                        ok: false,
                        errorCode: code,
                        message: message)
    }
}

struct LogFrame: Codable, Sendable, Hashable {
    var type = "log"
    var protocolVersion: Int
    var entry: LogEntry
}

enum BrokerProtocolError: Error, Sendable {
    case incompatibleVersion
    case invalidCommand
    case invalidFrame
    case authenticationFailed
    case challengeExpired
    case replayRejected
    case launchMismatch
    case unauthorized
}

enum NDJSON {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        var data = try JSONEncoder().encode(value)
        guard data.count <= BrokerProtocol.maxFrameBytes else { throw BrokerProtocolError.invalidFrame }
        data.append(0x0A)
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard !data.isEmpty, data.count <= BrokerProtocol.maxFrameBytes else {
            throw BrokerProtocolError.invalidFrame
        }
        return try JSONDecoder().decode(type, from: data)
    }

    static func decodeLine<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let line = data.first == 0x0A ? data.dropFirst() : data[...]
        return try decode(type, from: Data(line))
    }
}

struct ControlCredential: Sendable {
    let token: Data
    let launchID: String

    func mac(for payload: SignedRequestPayload) throws -> String {
        let encoder = JSONEncoder()
        // The wire MAC uses canonical JSON; do not escape slashes in base64 challenges.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(payload)
        let digest = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: token))
        return Data(digest).base64EncodedString()
    }

    func validate(_ request: AuthenticatedRequest,
                  expectedChallenge: String,
                  challengeExpiresAt: Date,
                  lastRequestID: UInt64,
                  now: Date) throws {
        guard request.protocolVersion == BrokerProtocol.version else {
            throw BrokerProtocolError.incompatibleVersion
        }
        guard request.launchID == launchID else { throw BrokerProtocolError.launchMismatch }
        guard request.challenge == expectedChallenge else { throw BrokerProtocolError.authenticationFailed }
        guard now <= challengeExpiresAt else { throw BrokerProtocolError.challengeExpired }
        guard request.requestID > lastRequestID else { throw BrokerProtocolError.replayRejected }
        let expected = try mac(for: request.payload)
        guard constantTimeEqual(Data(base64Encoded: request.mac) ?? Data(), Data(base64Encoded: expected) ?? Data()) else {
            throw BrokerProtocolError.authenticationFailed
        }
    }

    static func randomToken() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        return Data(bytes)
    }

    private func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }
}
