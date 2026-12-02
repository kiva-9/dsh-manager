import CryptoKit
import Darwin
import DSHManagerCore
import Foundation

/// All acceptance commands allocate their own private, disposable state root.
struct TestRoot {
    let url: URL
    var path: AbsolutePath { AbsolutePath(url.path)! }

    init() throws {
        // A short pathname also fits Darwin's Unix socket address limit.
        url = URL(fileURLWithPath: "/private/tmp/dsh2-" + UUID().uuidString.prefix(12))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }
}

struct SmokeError: Error {
    let code: String
    let message: String
    init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

enum FileHasher {
    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1 << 20), !bytes.isEmpty {
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

actor MemoryKeychain: KeychainStoring {
    private var entries: [KeychainDescriptor: Data] = [:]
    func read(_ descriptor: KeychainDescriptor) -> Data? { entries[descriptor] }
    func write(_ data: Data, for descriptor: KeychainDescriptor) { entries[descriptor] = data }
    func delete(_ descriptor: KeychainDescriptor) { entries.removeValue(forKey: descriptor) }
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let root = try TestRoot()
    var clean = true
    defer {
        if clean { try? FileManager.default.removeItem(at: root.url) }
        else { print("Isolated failed run retained at " + root.url.path) }
    }
    switch arguments {
    case ["self-update"]:
        try await runSelfUpdate(root: root)
    case ["live"], ["live", "--open-browser"]:
        do { try await runLive(root: root, openBrowser: arguments.contains("--open-browser")) }
        catch { clean = false; throw error }
    default:
        throw SmokeError("usage", "dsh-smoke self-update | live [--open-browser]")
    }
} catch {
    // Registry/auth HTTP errors can contain URLs. Only emit safe error categories.
    if let failure = error as? SmokeError { print("FAIL", failure.code, failure.message) }
    else if let failure = error as? any DomainError { print("FAIL", failure.code) }
    else { print("FAIL", String(describing: type(of: error)), (error as NSError).code) }
    exit(1)
}
