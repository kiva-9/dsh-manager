import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerStorage

final class TemporaryRoot: @unchecked Sendable {
    let root: AbsolutePath

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-storage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.root = AbsolutePath(url.path)!
    }

    func path(_ components: String...) -> AbsolutePath {
        components.reduce(root) { $0.appending($1)! }
    }

    func file(_ components: String, contents: Data) throws -> URL {
        let path = components.split(separator: "/").map(String.init).reduce(root) { $0.appending($1)! }
        try FileManager.default.createDirectory(at: path.url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try contents.write(to: path.url)
        return path.url
    }

    deinit {
        try? FileManager.default.removeItem(at: root.url)
    }
}

extension Error {
    var dshCode: String {
        if let error = self as? any DomainError { return error.code }
        return String(describing: self)
    }
}

actor FakeKeychain: KeychainStoring {
    private var values: [KeychainDescriptor: Data] = [:]

    func read(_ descriptor: KeychainDescriptor) async throws -> Data? {
        return values[descriptor]
    }

    func write(_ data: Data, for descriptor: KeychainDescriptor) async throws {
        values[descriptor] = data
    }

    func delete(_ descriptor: KeychainDescriptor) async throws {
        values[descriptor] = nil
    }
}

enum Fixtures {
    static func logEvent(id: LogEventID = "event",
                         instanceID: InstanceID? = "instance",
                         message: String = "hello",
                         metadata: [String: String] = [:],
                         level: LogLevel = .info,
                         source: LogSource = .manager,
                         timestamp: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> LogEvent {
        LogEvent(id: id,
                 timestamp: timestamp,
                 instanceID: instanceID,
                 generationID: nil,
                 transactionID: nil,
                 source: source,
                 level: level,
                 message: message,
                 metadata: metadata,
                 redactionVersion: 0)
    }
}
