import CryptoKit
import Darwin
import Foundation
import XCTest

enum FakeChildMode: Equatable {
    case running
    case ignoreTerm
    case termCounter
    case descendant
    case burst
    case exitImmediately
}

struct BrokerWireCommand: Encodable {
    var operation: String
    var reason: String?
    var expectedLaunchID: String?
    var afterSequence: UInt64?
}

struct BrokerWirePayload: Encodable {
    var protocolVersion: Int
    var launchID: String
    var requestID: UInt64
    var command: BrokerWireCommand
    var challenge: String
}

struct BrokerWireRequest: Encodable {
    var type = "request"
    var protocolVersion: Int
    var launchID: String
    var requestID: UInt64
    var command: BrokerWireCommand
    var challenge: String
    var mac: String
}

struct BrokerWireChallenge: Decodable {
    var type: String
    var protocolVersion: Int
    var challenge: String
    var expiresAt: Date
}

struct BrokerWireIdentity: Decodable {
    var pid: Int32
    var pgid: Int32
    var sid: Int32
    var startTime: UInt64
    var path: String
    var cdHash: String?
    var teamID: String?
}

struct BrokerWireStop: Decodable {
    var reason: String
    var termSentAt: Date?
    var graceDeadline: Date?
    var killSentAt: Date?
    var outcomeCode: String?
    var residualProcesses: [BrokerWireIdentity]
}

struct BrokerWireExit: Decodable {
    var kind: String
    var exitCode: Int32
    var signal: Int32?
    var reason: String?
    var isExpected: Bool
}

struct BrokerWireRecord: Decodable {
    var schemaVersion: Int
    var protocolVersion: Int
    var instanceID: String
    var launchID: String
    var activationID: String
    var runtimeGenerationID: String
    var dataGenerationID: String
    var bootID: String
    var supervisor: BrokerWireIdentity?
    var child: BrokerWireIdentity
    var executablePath: String
    var profile: String
    var requestedPort: UInt16?
    var controlSocketPath: String
    var tokenKeychainRef: String?
    var createdAt: Date
    var lastValidatedAt: Date
    var detachedAt: Date?
    var adoptedAt: Date?
    var state: String
    var stop: BrokerWireStop?
    var exit: BrokerWireExit?
}

struct BrokerWireLogEntry: Decodable {
    var sequence: UInt64
    var timestamp: Date
    var source: String
    var text: String
    var redactionVersion: Int
}

struct BrokerWireResponse: Decodable {
    var type: String
    var protocolVersion: Int
    var requestID: UInt64
    var ok: Bool
    var errorCode: String?
    var message: String?
    var record: BrokerWireRecord?
    var logCapacity: Int?
    var droppedLogCount: UInt64?
    var lastRequestID: UInt64?
    var initialLogs: [BrokerWireLogEntry]?
    var lastLogSequence: UInt64?
}

struct BrokerWireLogFrame: Decodable {
    var type: String
    var protocolVersion: Int
    var entry: BrokerWireLogEntry
}

final class BrokerFixture {
    let rootURL: URL
    let socketURL: URL
    let recordURL: URL
    let fakeChildURL: URL
    let launchID = "11111111-1111-1111-1111-111111111111"
    let token: Data
    let helperPID: pid_t
    private let canaryFD: Int32
    private var nextRequestID: UInt64 = 1
    private var helperExitStatus: Int32?

    init(mode: FakeChildMode = .running, burstLines: Int = 270) throws {
        rootURL = URL(fileURLWithPath: "/tmp/dsh-bt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        socketURL = rootURL.appendingPathComponent("control.sock")
        recordURL = rootURL.appendingPathComponent("launch.json")
        fakeChildURL = rootURL.appendingPathComponent("fake-child")
        let generatedToken = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        token = generatedToken

        let canary = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard canary >= 0 else { throw BrokerFixtureError.pipeFailed }
        let sourceURL = rootURL.appendingPathComponent("fake-child.c")
        try Self.writeFakeChildSource(mode: mode,
                                      burstLines: burstLines,
                                      canaryFD: canary,
                                      root: rootURL,
                                      to: sourceURL)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        compiler.arguments = [sourceURL.path, "-o", fakeChildURL.path]
        try compiler.run()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw BrokerFixtureError.compilerFailed }

        var bootstrapPipe: [Int32] = [-1, -1]
        guard pipe(&bootstrapPipe) == 0 else { throw BrokerFixtureError.pipeFailed }
        let writeResult = generatedToken.withUnsafeBytes { pointer in
            Darwin.write(bootstrapPipe[1], pointer.baseAddress, generatedToken.count)
        }
        guard writeResult == generatedToken.count else { throw BrokerFixtureError.pipeFailed }
        _ = Darwin.close(bootstrapPipe[1])
        canaryFD = canary

        let helperURL = Self.helperExecutableURL()
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw BrokerFixtureError.helperNotFound(helperURL.path)
        }
        let arguments = [helperURL.path,
                         "--manager-root", rootURL.path,
                         "--configured-dsh-home", rootURL.path,
                         "--configured-agents-home", rootURL.path,
                         "--socket", socketURL.path,
                         "--record", recordURL.path,
                         "--bootstrap-fd", String(bootstrapPipe[0]),
                         "--launch-id", launchID,
                         "--instance-id", "instance-test",
                         "--activation-id", "activation-test",
                         "--runtime-generation-id", "runtime-test",
                         "--data-generation-id", "data-test",
                         "--node", fakeChildURL.path,
                         "--dsh-cli", fakeChildURL.path,
                         "--dsh-home", rootURL.path,
                         "--agents-home", rootURL.path,
                         "--profile", "test-profile",
                         "--host", "127.0.0.1",
                         "--port", "0",
                         "--no-open"]
        var environment = ProcessInfo.processInfo.environment
        environment["NODE_OPTIONS"] = "secret-canary"
        environment["DYLD_TEST"] = "secret-canary"
        let argv = arguments.map { strdup($0) } + [nil]
        let envValues = environment.map { "\($0.key)=\($0.value)" }.sorted()
        let envp = envValues.map { strdup($0) } + [nil]
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        defer {
            if actions != nil { posix_spawn_file_actions_destroy(&actions) }
            if attributes != nil { posix_spawnattr_destroy(&attributes) }
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        guard posix_spawn_file_actions_init(&actions) == 0,
              posix_spawnattr_init(&attributes) == 0 else { throw BrokerFixtureError.spawnFailed }
        guard posix_spawn_file_actions_addinherit_np(&actions, bootstrapPipe[0]) == 0,
              posix_spawn_file_actions_addinherit_np(&actions, canaryFD) == 0,
              posix_spawn_file_actions_addopen(&actions,
                                               STDERR_FILENO,
                                               rootURL.appendingPathComponent("helper.stderr").path,
                                               O_WRONLY | O_CREAT | O_TRUNC,
                                               0o600) == 0 else {
            throw BrokerFixtureError.spawnFailed
        }
        let flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attributes, flags) == 0 else { throw BrokerFixtureError.spawnFailed }
        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, helperURL.path, &actions, &attributes, argv, envp)
        guard spawnResult == 0 else { throw BrokerFixtureError.spawnFailed }
        helperPID = pid
        _ = Darwin.close(bootstrapPipe[0])

        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: socketURL.path) {
            if Date() > deadline { throw BrokerFixtureError.socketNotReady }
            if pollHelperExit() != nil {
                let stderr = (try? String(contentsOf: rootURL.appendingPathComponent("helper.stderr"), encoding: .utf8)) ?? ""
                throw BrokerFixtureError.helperExited(status: helperExitStatus, stderr: stderr)
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        if mode != .exitImmediately {
            let readyURL = rootURL.appendingPathComponent("ready")
            let readyDeadline = Date().addingTimeInterval(3)
            while !FileManager.default.fileExists(atPath: readyURL.path) {
                if Date() > readyDeadline { throw BrokerFixtureError.childNotReady }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    deinit { cleanup() }

    func connect() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BrokerFixtureError.socketFailed }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketURL.path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            _ = Darwin.close(fd)
            throw BrokerFixtureError.socketFailed
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            for (index, byte) in bytes.enumerated() { destination[index] = byte }
            destination[bytes.count] = 0
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            Darwin.connect(fd, pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 }, size)
        }
        guard result == 0 else {
            _ = Darwin.close(fd)
            throw BrokerFixtureError.socketFailed
        }
        var timeout = timeval(tv_sec: 20, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    func close(_ fd: Int32) { _ = Darwin.close(fd) }

    func readChallenge(_ fd: Int32) throws -> BrokerWireChallenge {
        try readFrame(fd, as: BrokerWireChallenge.self)
    }

    func sendRequest(_ fd: Int32,
                     operation: String,
                     challenge: BrokerWireChallenge,
                     reason: String? = nil,
                     expectedLaunchID: String? = nil,
                     afterSequence: UInt64? = nil,
                     protocolVersion: Int = 1,
                     requestID: UInt64? = nil,
                     invalidMAC: Bool = false,
                     paddedPayloadBytes: Int = 0) throws -> BrokerWireResponse {
        let selectedRequestID = requestID ?? nextRequestID
        if requestID == nil { nextRequestID += 1 }
        let command = BrokerWireCommand(operation: operation,
                                        reason: reason,
                                        expectedLaunchID: expectedLaunchID,
                                        afterSequence: afterSequence)
        let payload = BrokerWirePayload(protocolVersion: protocolVersion,
                                        launchID: launchID,
                                        requestID: selectedRequestID,
                                        command: command,
                                        challenge: challenge.challenge)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payloadData = try encoder.encode(payload)
        let digest = HMAC<SHA256>.authenticationCode(for: payloadData, using: SymmetricKey(data: token))
        let macData = invalidMAC ? Data(repeating: 0, count: 32) : Data(digest)
        let request = BrokerWireRequest(type: "request",
                                        protocolVersion: protocolVersion,
                                        launchID: launchID,
                                        requestID: selectedRequestID,
                                        command: command,
                                        challenge: challenge.challenge,
                                        mac: macData.base64EncodedString())
        var data = try JSONEncoder().encode(request)
        if paddedPayloadBytes > data.count {
            data.append(Data(repeating: 0x20, count: paddedPayloadBytes - data.count))
        }
        data.append(0x0A)
        try writeAll(data, to: fd)
        return try readFrame(fd, as: BrokerWireResponse.self)
    }

    func readLogFrame(_ fd: Int32) throws -> BrokerWireLogFrame {
        try readFrame(fd, as: BrokerWireLogFrame.self)
    }

    func currentRecord() throws -> BrokerWireRecord {
        let data = try Data(contentsOf: recordURL)
        return try JSONDecoder().decode(BrokerWireRecord.self, from: data)
    }

    func waitForRecord(state: String, timeout: TimeInterval = 3) throws -> BrokerWireRecord {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let record = try? currentRecord(), record.state == state { return record }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw BrokerFixtureError.recordStateMissing(state)
    }

    func pollHelperExit() -> Int32? {
        if let helperExitStatus { return helperExitStatus }
        var status: Int32 = 0
        let result = waitpid(helperPID, &status, WNOHANG)
        guard result == helperPID else { return nil }
        helperExitStatus = status
        return status
    }

    func waitForHelperExit(timeout: TimeInterval = 5) -> Int32 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let status = pollHelperExit() { return status }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return -1
    }

    func childIsAlive(_ record: BrokerWireRecord) -> Bool {
        kill(record.child.pid, 0) == 0
    }

    private func readFrame<T: Decodable>(_ fd: Int32, as type: T.Type) throws -> T {
        var data = Data()
        var byte: UInt8 = 0
        while data.count < 64 * 1024 {
            let count = recv(fd, &byte, 1, 0)
            if count == 1 {
                if byte == 0x0A { return try JSONDecoder().decode(type, from: data) }
                data.append(byte)
                continue
            }
            if count < 0 && errno == EINTR { continue }
            throw BrokerFixtureError.socketReadFailed
        }
        throw BrokerFixtureError.socketReadFailed
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { pointer in
                Darwin.write(fd, pointer.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if count > 0 { offset += count; continue }
            if count < 0 && errno == EINTR { continue }
            throw BrokerFixtureError.socketWriteFailed
        }
    }

    private func cleanup() {
        // The broker survives Manager exit while its child runs. Reap the unique
        // compiled fixture child first so a detached broker can finish normally.
        if let record = try? currentRecord(), record.launchID == launchID,
           Self.currentBootID() == record.bootID, groupHasLiveMember(record.child) {
            _ = kill(-record.child.pgid, SIGKILL)
        }
        if waitForHelperExit(timeout: 2) == -1 && pollHelperExit() == nil {
            _ = kill(helperPID, SIGKILL)
            _ = waitpid(helperPID, nil, 0)
        }
        try? FileManager.default.removeItem(at: rootURL)
    }

    private func groupHasLiveMember(_ child: BrokerWireIdentity) -> Bool {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count))
        let used = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard used > 0 else { return false }
        for pid in pids.prefix(Int(used)) where pid > 1 {
            var info = proc_bsdinfo()
            let size = MemoryLayout<proc_bsdinfo>.size
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size)) == Int32(size) else { continue }
            let start = UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
            guard getpgid(pid) == child.pgid, getsid(pid) == child.sid, start >= child.startTime else { continue }
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            var actual = stat(), expected = stat()
            if stat(String(cString: path), &actual) == 0, stat(fakeChildURL.path, &expected) == 0,
               actual.st_dev == expected.st_dev, actual.st_ino == expected.st_ino { return true }
        }
        return false
    }

    private static func currentBootID() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        var size = buffer.count
        let result = buffer.withUnsafeMutableBytes { pointer in
            sysctlbyname("kern.bootsessionuuid", pointer.baseAddress, &size, nil, 0)
        }
        guard result == 0, size > 1 else { return nil }
        return String(decoding: buffer.prefix(Int(size - 1)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func helperExecutableURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["DSH_NODE_HELPER"] {
            return URL(fileURLWithPath: path)
        }
        let testBundle = Bundle(for: BrokerFixture.self).bundleURL
        let buildDirectory = testBundle.deletingLastPathComponent()
        return buildDirectory.appendingPathComponent("DSHNodeHelper")
    }

    private static func writeFakeChildSource(mode: FakeChildMode,
                                             burstLines: Int,
                                             canaryFD: Int32,
                                             root: URL,
                                             to url: URL) throws {
        let termFile = root.appendingPathComponent("term-count.txt").path
        let descendantFile = root.appendingPathComponent("descendant.pid").path
        let readyFile = root.appendingPathComponent("ready").path
        var body = """
        #include <fcntl.h>
        #include <signal.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <unistd.h>
        static volatile sig_atomic_t term_count = 0;
        static void on_term(int signo) {
            term_count++;
            FILE *file = fopen("\(termFile)", "w");
            if (file) { fprintf(file, "%d\\n", (int)term_count); fclose(file); }
            _exit(0);
        }
        int main(void) {
        """
        switch mode {
        case .running:
            body += "signal(SIGTERM, on_term);\n"
        case .ignoreTerm:
            body += "signal(SIGTERM, SIG_IGN);\n"
        case .termCounter:
            body += "signal(SIGTERM, on_term);\n"
        case .descendant:
            body += """
            signal(SIGTERM, on_term);
            pid_t child = fork();
            if (child == 0) { signal(SIGTERM, SIG_DFL); for (;;) pause(); }
            FILE *descendant = fopen("\(descendantFile)", "w");
            if (descendant) { fprintf(descendant, "%d\\n", (int)child); fclose(descendant); }
            """
        case .burst:
            body += "signal(SIGTERM, on_term);\n"
        case .exitImmediately:
            body += "return 0;\n"
        }
        body += """
        FILE *ready = fopen("\(readyFile)", "w");
        if (ready) fclose(ready);
        printf("profile=%s node_options=%s dyld=%s\\n",
               getenv("DSH_PROFILE") ? getenv("DSH_PROFILE") : "unset",
               getenv("NODE_OPTIONS") ? getenv("NODE_OPTIONS") : "unset",
               getenv("DYLD_TEST") ? getenv("DYLD_TEST") : "unset");
        printf("canaryfd=%d\\n", fcntl(\(canaryFD), F_GETFD) != -1 ? 1 : 0);
        """
        if mode == .burst {
            let start = root.appendingPathComponent("start-burst").path
            body += "while (access(\"\(start)\", F_OK) != 0) usleep(5000);\n"
            // One write exceeds the helper's 4096-byte pipe read, regardless of timer coalescing.
            let padding = String(repeating: "x", count: 4096)
            body += "for (int i = 1; i <= \(burstLines); i++) { printf(\"line-%d token=secret-canary \(padding)\\n\", i); fflush(stdout); }\n"
            let finished = root.appendingPathComponent("burst-finished").path
            body += "FILE *done = fopen(\"\(finished)\", \"w\"); if (done) fclose(done);\n"
        }
        if mode != .exitImmediately {
            body += "fflush(stdout); for (;;) pause();\n"
        }
        body += "}\n"
        try body.write(to: url, atomically: true, encoding: .utf8)
    }
}

enum BrokerFixtureError: Error, CustomStringConvertible {
    case compilerFailed
    case pipeFailed
    case spawnFailed
    case socketNotReady
    case helperExited(status: Int32?, stderr: String)
    case childNotReady
    case helperNotFound(String)
    case socketFailed
    case socketReadFailed
    case socketWriteFailed
    case recordStateMissing(String)

    var description: String {
        switch self {
        case .compilerFailed: return "fake child compilation failed"
        case .pipeFailed: return "pipe creation failed"
        case .spawnFailed: return "helper spawn failed"
        case .socketNotReady: return "helper socket was not ready"
        case .helperExited(let status, let stderr): return "helper exited before accepting connections (status=\(String(describing: status)), stderr=\(stderr))"
        case .childNotReady: return "fake child did not signal readiness"
        case .helperNotFound(let path): return "helper executable not found at \(path)"
        case .socketFailed: return "Unix socket operation failed"
        case .socketReadFailed: return "control socket read failed"
        case .socketWriteFailed: return "control socket write failed"
        case .recordStateMissing(let state): return "launch record did not reach \(state)"
        }
    }
}
