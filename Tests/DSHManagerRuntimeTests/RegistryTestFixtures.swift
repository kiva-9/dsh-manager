import CryptoKit
import DSHManagerCore
import Foundation
import Darwin
@testable import DSHManagerRuntime

struct RegistryFixtureRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
}

struct RegistryFixtureResponse: Sendable {
    var statusCode: Int = 200
    var headers: [String: String] = [:]
    var body: Data = Data()

    static func json(_ value: Any, headers: [String: String] = [:]) -> RegistryFixtureResponse {
        RegistryFixtureResponse(headers: headers.merging(["Content-Type": "application/json"]) { _, new in new },
                                body: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
    }

    static func text(_ value: String, headers: [String: String] = [:]) -> RegistryFixtureResponse {
        RegistryFixtureResponse(headers: headers.merging(["Content-Type": "text/plain"]) { _, new in new },
                                body: Data(value.utf8))
    }
}

final class RegistryFixtureServer: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "RegistryFixtureServer.accept")
    private let handlingQueue = DispatchQueue(label: "RegistryFixtureServer.handle", attributes: .concurrent)
    private var handler: @Sendable (RegistryFixtureRequest) -> RegistryFixtureResponse
    private var recorded: [RegistryFixtureRequest] = []
    private var clients: Set<Int32> = []
    private var listenFD: Int32 = -1
    private let port: UInt16

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
    var requests: [RegistryFixtureRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    init(handler: @escaping @Sendable (RegistryFixtureRequest) -> RegistryFixtureResponse) throws {
        self.handler = handler
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "RegistryFixtureServer", code: Int(errno)) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "RegistryFixtureServer", code: Int(errno))
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "RegistryFixtureServer", code: Int(errno))
        }
        port = UInt16(bigEndian: address.sin_port)
        listenFD = fd
        queue.async { self.acceptLoop() }
    }

    deinit { stop() }

    func setHandler(_ handler: @escaping @Sendable (RegistryFixtureRequest) -> RegistryFixtureResponse) {
        lock.lock(); self.handler = handler; lock.unlock()
    }

    func stop() {
        lock.lock()
        let listener = listenFD
        listenFD = -1
        let active = Array(clients)
        clients.removeAll()
        lock.unlock()
        if listener >= 0 {
            shutdown(listener, SHUT_RDWR)
            close(listener)
        }
        for client in active {
            shutdown(client, SHUT_RDWR)
            close(client)
        }
    }

    private func acceptLoop() {
        while true {
            lock.lock()
            let listener = listenFD
            lock.unlock()
            guard listener >= 0 else { return }
            let client = accept(listener, nil, nil)
            if client < 0 { return }
            lock.lock(); clients.insert(client); lock.unlock()
            handlingQueue.async { self.handle(client: client) }
        }
    }

    private func handle(client: Int32) {
        defer {
            shutdown(client, SHUT_RDWR)
            close(client)
            lock.lock(); clients.remove(client); lock.unlock()
        }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while received.count < 64 * 1024 {
            let count = recv(client, &buffer, buffer.count, 0)
            if count <= 0 { return }
            received.append(contentsOf: buffer.prefix(count))
            if let header = String(data: received, encoding: .utf8), header.contains("\r\n\r\n") { break }
        }
        guard let header = String(data: received, encoding: .utf8), let headerEnd = header.range(of: "\r\n\r\n") else { return }
        let lines = header[..<headerEnd.lowerBound].components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count >= 2 else { return }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased().trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let request = RegistryFixtureRequest(method: String(requestParts[0]), path: String(requestParts[1]), headers: headers)
        lock.lock(); recorded.append(request); let respond = handler; lock.unlock()
        let response = respond(request)
        let reason: String
        switch response.statusCode {
        case 200: reason = "OK"
        case 302: reason = "Found"
        case 304: reason = "Not Modified"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        case 503: reason = "Service Unavailable"
        default: reason = "Test"
        }
        var responseHeaders = response.headers
        responseHeaders["Content-Length"] = String(response.body.count)
        responseHeaders["Connection"] = "close"
        var wire = "HTTP/1.1 \(response.statusCode) \(reason)\r\n"
        for (key, value) in responseHeaders.sorted(by: { $0.key < $1.key }) {
            wire += "\(key): \(value)\r\n"
        }
        wire += "\r\n"
        var output = Data(wire.utf8)
        output.append(response.body)
        output.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = send(client, bytes.baseAddress!.advanced(by: sent), bytes.count - sent, 0)
                if count <= 0 { return }
                sent += count
            }
        }
    }
}

struct RegistryTarEntry {
    let name: String
    let typeflag: Character
    var mode: UInt32 = 0o644
    var data: Data = Data()
    var linkname: String = ""

    static func file(_ name: String, _ text: String, mode: UInt32 = 0o644) -> RegistryTarEntry {
        RegistryTarEntry(name: name, typeflag: "0", mode: mode, data: Data(text.utf8))
    }

    static func directory(_ name: String, mode: UInt32 = 0o755) -> RegistryTarEntry {
        RegistryTarEntry(name: name.hasSuffix("/") ? name : name + "/", typeflag: "5", mode: mode)
    }

    static func symlink(_ name: String, _ target: String, mode: UInt32 = 0o777) -> RegistryTarEntry {
        RegistryTarEntry(name: name, typeflag: "2", mode: mode, linkname: target)
    }

    static func hardlink(_ name: String, _ target: String, mode: UInt32 = 0o644) -> RegistryTarEntry {
        RegistryTarEntry(name: name, typeflag: "1", mode: mode, linkname: target)
    }

    static func fifo(_ name: String) -> RegistryTarEntry {
        RegistryTarEntry(name: name, typeflag: "6", mode: 0o644)
    }
}

enum RegistryTarFixture {
    static func archive(_ entries: [RegistryTarEntry]) -> Data {
        var data = Data()
        for entry in entries {
            data.append(header(entry))
            data.append(entry.data)
            let padding = (512 - entry.data.count % 512) % 512
            data.append(Data(repeating: 0, count: padding))
        }
        data.append(Data(repeating: 0, count: 1024))
        return data
    }

    private static func header(_ entry: RegistryTarEntry) -> Data {
        var bytes = [UInt8](repeating: 0, count: 512)
        put(entry.name, into: &bytes, at: 0, length: 100)
        put(String(format: "%06o", entry.mode & 0o7777), into: &bytes, at: 100, length: 8)
        put("0000000", into: &bytes, at: 108, length: 8)
        put("0000000", into: &bytes, at: 116, length: 8)
        put(String(format: "%011o", entry.data.count), into: &bytes, at: 124, length: 12)
        put("00000000000", into: &bytes, at: 136, length: 12)
        for index in 148..<156 { bytes[index] = 0x20 }
        bytes[156] = entry.typeflag.asciiValue!
        put(entry.linkname, into: &bytes, at: 157, length: 100)
        put("ustar", into: &bytes, at: 257, length: 6)
        bytes[263] = 0
        put("00", into: &bytes, at: 263, length: 2)
        put("root", into: &bytes, at: 265, length: 32)
        put("root", into: &bytes, at: 297, length: 32)
        let checksum = bytes.reduce(0) { $0 + Int($1) }
        put(String(format: "%06o", checksum) + "\0 ", into: &bytes, at: 148, length: 8)
        return Data(bytes)
    }

    private static func put(_ value: String, into bytes: inout [UInt8], at offset: Int, length: Int) {
        let encoded = Array(value.utf8.prefix(length))
        guard !encoded.isEmpty else { return }
        bytes.replaceSubrange(offset..<(offset + encoded.count), with: encoded)
    }
}

struct RegistryPackumentVersion {
    var version: String
    var nodeRange: String? = ">=1.0.0"
    var integrity: String?
    var shasum: String?
    var tarballURL: URL?
    var os: [String]? = ["darwin"]
    var cpu: [String]? = ["arm64"]
    var familyVersion: String?
    var includeVersion = true
    var includeIntegrity = true
}

enum RegistryPackumentFactory {
    static func data(versions: [RegistryPackumentVersion], tags: [String: String]) -> Data {
        var versionDictionary: [String: Any] = [:]
        for version in versions {
            let integrity = version.integrity ?? Self.integrity(Data("fixture-\(version.version)".utf8))
            var dist: [String: Any] = ["tarball": version.tarballURL?.absoluteString ?? "https://registry.npmjs.org/dsh/-/dsh-\(version.version).tgz",
                                       "shasum": version.shasum ?? Self.sha1(Data("fixture-\(version.version)".utf8))]
            if version.includeIntegrity { dist["integrity"] = integrity }
            var metadata: [String: Any] = ["dist": dist]
            if version.includeVersion { metadata["version"] = version.version }
            if let nodeRange = version.nodeRange { metadata["engines"] = ["node": nodeRange] }
            if let os = version.os { metadata["os"] = os }
            if let cpu = version.cpu { metadata["cpu"] = cpu }
            if let familyVersion = version.familyVersion { metadata["familyVersion"] = familyVersion }
            versionDictionary[version.version] = metadata
        }
        let value: [String: Any] = ["name": RegistryConfiguration.dshPackageName,
                                    "dist-tags": tags,
                                    "versions": versionDictionary]
        return try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    static func integrity(_ data: Data) -> String {
        "sha512-" + Data(SHA512.hash(data: data)).base64EncodedString()
    }

    static func sha1(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

final class RegistryTemporaryRoot {
    let url: URL
    var path: AbsolutePath { AbsolutePath(validating: url.path)! }

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-ws03-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        url = root
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

final class RegistryLockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) { stored = value }

    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

final class RegistryTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.value = value
    }

    func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func advance(_ interval: TimeInterval) {
        lock.lock(); value = value.addingTimeInterval(interval); lock.unlock()
    }
}

func registryCode(_ error: Error) -> String? {
    (error as? any DomainError)?.code
}

func makeRegistryCandidate(packumentURL: URL,
                           tarballURL: URL,
                           version: SemanticVersion,
                           integrity: String,
                           nodeRange: String = ">=1.0.0",
                           shasum: String = "",
                           channel: SourceChannel? = nil) throws -> RegistryCandidate {
    let data = RegistryPackumentFactory.data(versions: [RegistryPackumentVersion(version: version.description,
                                                                                  nodeRange: nodeRange,
                                                                                  integrity: integrity,
                                                                                  shasum: shasum,
                                                                                  tarballURL: tarballURL)],
                                             tags: [:])
    let origin = AllowedHTTPOrigin(url: tarballURL)!
    let configuration = RegistryConfiguration(packumentURL: packumentURL,
                                              allowedOrigins: [AllowedHTTPOrigin(url: packumentURL)!, origin],
                                              allowInsecureLoopback: true)
    return try RegistryCandidateMapper.map(packument: data,
                                           version: version,
                                           channel: channel ?? .exact(version),
                                           packumentURL: packumentURL,
                                           etag: nil,
                                           lastModified: nil,
                                           fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                           resolvedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                           configuration: configuration)
}
