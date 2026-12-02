import DSHManagerCore
import Darwin
import Foundation

final class ControlServer: @unchecked Sendable {
    typealias Handler = @Sendable (AuthenticatedRequest) async -> ControlResponse

    private let listenerFD: Int32
    private let credential: ControlCredential
    private let logChannel: LogChannel
    private let handler: Handler
    private let onDisconnect: @Sendable () async -> Void
    private let lock = NSLock()
    private var lastRequestID: UInt64 = 0
    private var activeSessions = 0
    private var running = false
    private var closed = false

    init(path: AbsolutePath,
         credential: ControlCredential,
         logChannel: LogChannel,
         handler: @escaping Handler,
         onDisconnect: @escaping @Sendable () async -> Void) throws {
        self.listenerFD = try Self.createListener(path: path)
        self.credential = credential
        self.logChannel = logChannel
        self.handler = handler
        self.onDisconnect = onDisconnect
    }

    deinit {
        lock.lock()
        let shouldClose = !closed
        closed = true
        lock.unlock()
        if shouldClose {
            Darwin.shutdown(listenerFD, SHUT_RDWR)
            _ = Darwin.close(listenerFD)
        }
    }

    func start() {
        lock.lock()
        guard !running else {
            lock.unlock()
            return
        }
        running = true
        lock.unlock()
        let fd = listenerFD
        DispatchQueue.global(qos: .utility).async { [self] in
            acceptLoop(fd)
        }
    }

    func shutdown() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        if !closed {
            closed = true
            Darwin.shutdown(listenerFD, SHUT_RDWR)
            _ = Darwin.close(listenerFD)
        }
        lock.unlock()
    }

    private nonisolated func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                let code = errno
                if code == EINTR { continue }
                if code == EBADF || code == EINVAL { return }
                continue
            }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            Task.detached { [self] in
                await handleConnection(client)
            }
        }
    }

    private func handleConnection(_ fd: Int32) async {
        defer { _ = Darwin.close(fd) }
        var countedSession = false
        defer {
            if countedSession { disconnectSession() }
        }
        var challenge = Self.newChallenge()
        var challengeExpiresAt = Self.challengeExpiry()
        var lastLine = Data()
        do {
            try await Self.send(ChallengeMessage(protocolVersion: BrokerProtocol.version,
                                           challenge: challenge.value,
                                           expiresAt: challengeExpiresAt), fd: fd)
        } catch {
            return
        }

        while true {
            do {
                let line = try await withBlockingIO { try Self.readLine(fd: fd) }
                lastLine = line
                let request = try NDJSON.decode(AuthenticatedRequest.self, from: line)
                guard request.type == "request" else { throw BrokerProtocolError.invalidFrame }
                try request.command.validate()
                try authenticate(request,
                                 expectedChallenge: challenge.value,
                                 challengeExpiresAt: challengeExpiresAt,
                                 now: Date())
                if !countedSession {
                    beginSession()
                    countedSession = true
                    var controlTimeout = timeval(tv_sec: 30, tv_usec: 0)
                    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &controlTimeout, socklen_t(MemoryLayout<timeval>.size))
                    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &controlTimeout, socklen_t(MemoryLayout<timeval>.size))
                }

                if request.command.operation == .subscribeLogs {
                    try await streamLogs(fd: fd,
                                         after: request.command.afterSequence ?? 0,
                                         requestID: request.requestID)
                    return
                }

                var response = await handler(request)
                response.lastRequestID = currentLastRequestID()
                try await Self.send(response, fd: fd)
                if request.command.operation == .detach { return }

                challenge = Self.newChallenge()
                challengeExpiresAt = Self.challengeExpiry()
                try await Self.send(ChallengeMessage(protocolVersion: BrokerProtocol.version,
                                               challenge: challenge.value,
                                               expiresAt: challengeExpiresAt), fd: fd)
            } catch ControlSocketError.eof {
                return
            } catch ControlSocketError.timeout {
                return
            } catch {
                let requestID = (try? NDJSON.decode(AuthenticatedRequest.self,
                                                   from: lastLine))?.requestID ?? 0
                let response = ControlResponse.failure(protocolVersion: BrokerProtocol.version,
                                                        requestID: requestID,
                                                        code: Self.errorCode(for: error),
                                                        message: Self.safeMessage(for: error))
                try? await Self.send(response, fd: fd)
                return
            }
        }
    }

    private func authenticate(_ request: AuthenticatedRequest,
                              expectedChallenge: String,
                              challengeExpiresAt: Date,
                              now: Date) throws {
        lock.lock()
        defer { lock.unlock() }
        try credential.validate(request,
                                expectedChallenge: expectedChallenge,
                                challengeExpiresAt: challengeExpiresAt,
                                lastRequestID: lastRequestID,
                                now: now)
        lastRequestID = request.requestID
    }

    private nonisolated func beginSession() {
        lock.lock()
        activeSessions += 1
        lock.unlock()
    }

    private nonisolated func currentLastRequestID() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return lastRequestID
    }

    private func disconnectSession() {
        lock.lock()
        activeSessions = max(0, activeSessions - 1)
        let shouldNotify = activeSessions == 0
        lock.unlock()
        guard shouldNotify else { return }
        Task.detached { [onDisconnect] in
            await onDisconnect()
        }
    }

    private func streamLogs(fd: Int32, after: UInt64, requestID: UInt64) async throws {
        let (subscriptionID, stream) = await logChannel.subscribe(after: after)
        defer { Task { await logChannel.unsubscribe(subscriptionID) } }
        let snapshot = await logChannel.snapshot(after: after)
        var response = ControlResponse(protocolVersion: BrokerProtocol.version,
                                       requestID: requestID,
                                       ok: true,
                                       logCapacity: snapshot.capacity,
                                       droppedLogCount: snapshot.droppedCount,
                                       lastRequestID: currentLastRequestID(),
                                       initialLogs: snapshot.entries,
                                       lastLogSequence: snapshot.entries.last?.sequence ?? after)
        do {
            try await Self.send(response, fd: fd)
        } catch BrokerProtocolError.invalidFrame {
            // A full ring can exceed one frame. Replay the retained entries as
            // normal log frames, then continue with newer subscription events.
            response.initialLogs = []
            response.lastLogSequence = after
            try await Self.send(response, fd: fd)
            for entry in snapshot.entries {
                try await Self.send(LogFrame(protocolVersion: BrokerProtocol.version, entry: entry), fd: fd)
            }
        }
        let lastInitial = snapshot.entries.last?.sequence ?? after

        await withTaskGroup(of: Void.self) { group in
            group.addTask { [self] in
                await waitForSocketClose(fd)
            }
            group.addTask {
                var lastSent = lastInitial
                for await entry in stream {
                    if entry.sequence <= lastSent { continue }
                    do {
                        try await Self.send(LogFrame(protocolVersion: BrokerProtocol.version,
                                               entry: entry), fd: fd)
                        lastSent = entry.sequence
                    } catch {
                        return
                    }
                }
            }
            await group.next()
            group.cancelAll()
            _ = Darwin.shutdown(fd, SHUT_RD)
        }
    }

    private nonisolated func waitForSocketClose(_ fd: Int32) async {
        await withBlockingIO {
            var byte: UInt8 = 0
            while true {
                let count = recv(fd, &byte, 1, 0)
                if count > 0 { continue }
                if count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
                return
            }
        }
    }

    private static func createListener(path: AbsolutePath) throws -> Int32 {
        let directory = URL(fileURLWithPath: path.rawValue).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var existing = stat()
        if lstat(path.rawValue, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK else { throw ControlSocketError.pathNotSocket }
            if unlink(path.rawValue) != 0 { throw ControlSocketError.posix(errno) }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlSocketError.posix(errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.rawValue.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            _ = close(fd)
            throw ControlSocketError.pathTooLong
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            for (index, byte) in pathBytes.enumerated() {
                destination[index] = byte
            }
            destination[pathBytes.count] = 0
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &address) { pointer in
            Darwin.bind(fd, pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 }, size)
        }
        guard bindResult == 0 else {
            let code = errno
            _ = close(fd)
            throw ControlSocketError.posix(code)
        }
        guard chmod(path.rawValue, 0o600) == 0, listen(fd, 16) == 0 else {
            let code = errno
            _ = close(fd)
            _ = unlink(path.rawValue)
            throw ControlSocketError.posix(code)
        }
        return fd
    }

    private static func newChallenge() -> (value: String, expiresAt: Date) {
        (ControlCredential.randomToken().base64EncodedString(), challengeExpiry())
    }

    private static func challengeExpiry() -> Date {
        Date().addingTimeInterval(Double(BrokerProtocol.challengeLifetime.components.seconds))
    }

    private static func send<T: Encodable>(_ value: T, fd: Int32) async throws {
        let data = try NDJSON.encode(value)
        try await withBlockingIO { try writeFrame(data, fd: fd) }
    }

    private static func writeFrame(_ data: Data, fd: Int32) throws {
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { pointer in
                Darwin.send(fd, pointer.baseAddress!.advanced(by: offset), data.count - offset, Int32(MSG_NOSIGNAL))
            }
            if count > 0 {
                offset += count
                continue
            }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { throw ControlSocketError.timeout }
            throw ControlSocketError.posix(errno)
        }
    }

    private static func readLine(fd: Int32) throws -> Data {
        var data = Data()
        var byte: UInt8 = 0
        // The payload limit excludes the terminating newline.
        while data.count <= BrokerProtocol.maxFrameBytes {
            let count = recv(fd, &byte, 1, 0)
            if count == 1 {
                if byte == 0x0A { return data }
                data.append(byte)
                continue
            }
            if count == 0 { throw ControlSocketError.eof }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { throw ControlSocketError.timeout }
            throw ControlSocketError.posix(errno)
        }
        throw BrokerProtocolError.invalidFrame
    }

    private static func errorCode(for error: Error) -> String {
        switch error {
        case BrokerProtocolError.incompatibleVersion: return "protocol_incompatible"
        case BrokerProtocolError.invalidCommand: return "invalid_command"
        case BrokerProtocolError.invalidFrame: return "invalid_frame"
        case BrokerProtocolError.authenticationFailed: return "authentication_failed"
        case BrokerProtocolError.challengeExpired: return "challenge_expired"
        case BrokerProtocolError.replayRejected: return "replay_rejected"
        case BrokerProtocolError.launchMismatch: return "launch_mismatch"
        case BrokerProtocolError.unauthorized: return "unauthorized"
        case ControlSocketError.pathNotSocket: return "socket_path_invalid"
        case ControlSocketError.pathTooLong: return "socket_path_too_long"
        default: return "control_error"
        }
    }

    private static func safeMessage(for error: Error) -> String {
        switch error {
        case BrokerProtocolError.incompatibleVersion: return "The control protocol version is not supported."
        case BrokerProtocolError.replayRejected: return "The request identifier was already used."
        case BrokerProtocolError.authenticationFailed: return "The request authentication failed."
        case BrokerProtocolError.challengeExpired: return "The authentication challenge expired."
        case BrokerProtocolError.launchMismatch: return "The launch identifier does not match this helper."
        default: return "The control request was rejected."
        }
    }
}

enum ControlSocketError: Error, Sendable {
    case eof
    case timeout
    case pathNotSocket
    case pathTooLong
    case posix(Int32)
}
