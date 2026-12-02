import CryptoKit
import DSHManagerCore
import Darwin
import Foundation

enum InstallerSupport {
    static func error(_ code: String,
                       _ message: String,
                       operation: String = "installer",
                       retryable: Bool = false) -> InstallError {
        InstallError(code: code,
                     message: message,
                     diagnosticContext: DiagnosticContext(operation: operation,
                                                           errorCategory: code),
                     isRetryable: retryable,
                     userImpact: "The candidate release was not published.",
                     recoveryActions: retryable ? [.retry, .viewLogs] : [.viewLogs, .manualRecovery])
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func canonicalHash<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return sha256Hex(try encoder.encode(value))
    }

    static func scriptSetHash(_ scripts: [LifecycleScriptDescriptor]) -> String {
        let values = scripts.map {
            "\($0.packageName)\0\($0.scriptName)\0\($0.entryFile.rawValue)\0\($0.contentHash)"
        }.sorted().joined(separator: "\n")
        return sha256Hex(Data(values.utf8))
    }

    static func optionalSetHash(_ packages: [LockfilePackage]) -> String {
        let values = packages.filter(\.isOptional).map {
            "\($0.path)\0\($0.name)\0\($0.version.description)\0\($0.integrity ?? "")"
        }.sorted().joined(separator: "\n")
        return sha256Hex(Data(values.utf8))
    }

    static func installKey(for prepared: PreparedRelease) -> InstallCacheKey {
        InstallCacheKey("dsh-install-v1|" + prepared.installIdentity.cacheKeyValue)
    }

    static func ensurePrivateDirectory(_ path: AbsolutePath) throws {
        let url = path.url.standardizedFileURL
        var ancestor = url
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else {
                throw error("install.path_unresolved", "An installer directory has no resolvable ancestor.")
            }
            ancestor = parent
        }
        guard let resolved = realpath(ancestor.path, nil) else {
            throw error("install.path_unresolved", "An installer directory ancestor could not be resolved.")
        }
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        let baseComponents = base.standardizedFileURL.pathComponents
        let components = url.pathComponents.dropFirst(baseComponents.count)
        var current = base.standardizedFileURL
        for component in components {
            current.appendPathComponent(component, isDirectory: true)
            var status = stat()
            if lstat(current.path, &status) == 0 {
                guard (status.st_mode & S_IFMT) == S_IFDIR else {
                    throw error("install.path_not_directory", "An installer path component is not a real directory.")
                }
            } else {
                guard mkdir(current.path, 0o700) == 0 || errno == EEXIST else {
                    throw error("install.directory_create_failed", "An isolated installer directory could not be created.")
                }
                guard lstat(current.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else {
                    throw error("install.directory_unsafe", "An isolated installer directory failed its real-directory check.")
                }
            }
            guard chmod(current.path, 0o700) == 0 else {
                throw error("install.chmod_failed", "An isolated installer directory permission could not be set.")
            }
        }
    }

    static func writePrivate(_ data: Data, to url: URL) throws {
        try ensurePrivateDirectory(AbsolutePath(validating: url.deletingLastPathComponent().path)!)
        try data.write(to: url, options: .atomic)
        guard chmod(url.path, 0o600) == 0 else {
            throw error("install.chmod_failed", "An installer file permission could not be set.")
        }
    }

    static func readJSON<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            throw InstallerSupport.error("install.json_invalid", "An installer JSON artifact is invalid.")
        }
    }

    static func normalizedOS(_ value: String) -> String {
        value.lowercased() == "darwin" ? "macos" : value.lowercased()
    }

    static func platformMatches(_ allowed: [String]?, current: String) -> Bool {
        guard let allowed, !allowed.isEmpty else { return true }
        let normalizedCurrent = normalizedOS(current)
        let normalized = allowed.map { normalizedOS($0.lowercased()) }
        let positives = normalized.filter { !$0.hasPrefix("!") }
        let negatives = normalized.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
        if negatives.contains(normalizedCurrent) { return false }
        if positives.isEmpty { return true }
        return positives.contains(normalizedCurrent)
    }

    static func validateNode(_ node: NodeRuntimeIdentity, candidate: RegistryCandidate) throws {
        guard normalizedOS(node.os) == normalizedOS(candidate.platform.os),
              candidate.platform.architectures.contains(node.arch) else {
            throw error("install.node_platform_mismatch", "The selected Node runtime does not match the candidate platform.")
        }
        guard NodeRange.satisfies(version: node.version, range: candidate.engines.nodeRange) else {
            throw error("install.node_range_mismatch", "The selected Node runtime does not satisfy the candidate engines.node range.")
        }
        guard node.signatureStatus != .unverified, node.sha256.count == 64,
              node.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw error("install.node_unverified", "The selected Node runtime identity is not verified.")
        }
    }
}

final class InstallerLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }

    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&stored)
    }
}
