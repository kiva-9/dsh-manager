import CryptoKit
import DSHManagerCore
import Foundation

public struct NativeCodeSignatureRecord: Sendable, Codable, Hashable {
    public let path: RelativePath
    public let cdhash: String
    public let signatureStatus: RuntimeSignatureStatus
    public let architecture: String
    public let size: Int64
    public let sha256: String
}

public struct NativeCodeSignatureInventory: Sendable, Hashable {
    public let records: [NativeCodeSignatureRecord]
    public let inventoryHash: String
    public let auditedAt: Date

    public func assertNoUnreviewedChanges(before: NativeCodeSignatureInventory,
                                         allowedNewPaths: Set<RelativePath> = []) throws {
        let old = Dictionary(uniqueKeysWithValues: before.records.map { ($0.path, $0) })
        let new = Dictionary(uniqueKeysWithValues: records.map { ($0.path, $0) })
        for path in old.keys where new[path] == nil {
            throw NodeSupport.error("node.native_binary_removed", "A native binary disappeared after lifecycle scripts: \(path.rawValue).")
        }
        for path in new.keys {
            guard let previous = old[path] else {
                guard allowedNewPaths.contains(path) else {
                    throw NodeSupport.error("node.native_binary_unreviewed", "An unaudited native binary appeared after lifecycle scripts: \(path.rawValue).")
                }
                continue
            }
            guard previous.cdhash == new[path]?.cdhash,
                  previous.sha256 == new[path]?.sha256,
                  previous.signatureStatus == new[path]?.signatureStatus else {
                throw NodeSupport.error("node.native_binary_changed", "A native binary changed after lifecycle scripts: \(path.rawValue).")
            }
        }
    }
}

public enum NativeCodeSignatureAuditor {
    public static func capture(root: AbsolutePath, now: Date = Date()) throws -> NativeCodeSignatureInventory {
        let paths = try nativePaths(root: root)
        let records = try paths.map { try inspect(path: $0, root: root) }.sorted { $0.path.rawValue < $1.path.rawValue }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let hash = SHA256.hash(data: try encoder.encode(records)).map { String(format: "%02x", $0) }.joined()
        return NativeCodeSignatureInventory(records: records, inventoryHash: hash, auditedAt: now)
    }

    public static func auditAndSign(root: AbsolutePath, now: Date = Date()) throws -> NativeCodeSignatureInventory {
        let paths = try nativePaths(root: root)
        for path in paths {
            let record = try inspect(path: path, root: root)
            if record.signatureStatus == .unverified {
                let result = NodeProcessRunner.run(executable: "/usr/bin/codesign",
                                                   arguments: ["--force", "--sign", "-", "--options", "runtime", "--timestamp=none", path.path])
                guard result.status == 0 else {
                    throw NodeSupport.error("node.native_signing_failed", "Ad-hoc signing failed for \(record.path.rawValue).")
                }
            }
        }
        let inventory = try capture(root: root, now: now)
        guard inventory.records.allSatisfy({ $0.signatureStatus != .unverified && !$0.cdhash.isEmpty }) else {
            throw NodeSupport.error("node.native_signature_incomplete", "The native signature inventory contains an unverified binary.")
        }
        return inventory
    }

    private static func nativePaths(root: AbsolutePath) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: root.url.path) else {
            throw NodeSupport.error("node.native_root_missing", "The native audit root does not exist.")
        }
        guard let enumerator = FileManager.default.enumerator(at: root.url,
                                                              includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey]) else {
            throw NodeSupport.error("node.native_enumeration_failed", "The native audit root could not be enumerated.")
        }
        let rootURL = root.url.standardizedFileURL
        var paths: [URL] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey])
            if values.isSymbolicLink == true {
                let destination = url.resolvingSymlinksInPath().standardizedFileURL
                guard destination.path == rootURL.path || destination.path.hasPrefix(rootURL.path + "/") else {
                    throw NodeSupport.error("node.native_symlink_escape", "A symlink in the native audit root escapes the managed directory.")
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            if isExplicitlyOtherPlatform(url) { continue }
            if try isNative(at: url) { paths.append(url) }
        }
        return paths.sorted { $0.path < $1.path }
    }

    private static func isExplicitlyOtherPlatform(_ url: URL) -> Bool {
        for component in url.pathComponents.map({ $0.lowercased() }) {
            let parts = component.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            let os = String(parts[0])
            let architecture = parts.dropFirst().joined(separator: "-")
            guard ["darwin", "macos", "osx", "linux", "win32", "freebsd", "openbsd"].contains(os) else { continue }
            let isAppleSilicon = ["darwin", "macos", "osx"].contains(os) && architecture.contains("arm64")
            if !isAppleSilicon { return true }
        }
        return false
    }

    private static func isNative(at url: URL) throws -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "node" || ext == "dylib" { return true }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 8) ?? Data()
        return isMachO(bytes)
    }

    private static func isMachO(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let magic = data.prefix(4).map { $0 }
        if magic == [0xCF, 0xFA, 0xED, 0xFE] || magic == [0xCE, 0xFA, 0xED, 0xFE] ||
            magic == [0xFE, 0xED, 0xFA, 0xCF] || magic == [0xFE, 0xED, 0xFA, 0xCE] ||
            magic == [0xCA, 0xFE, 0xBA, 0xBE] || magic == [0xBE, 0xBA, 0xFE, 0xCA] ||
            magic == [0xCA, 0xFE, 0xBA, 0xBF] || magic == [0xBF, 0xBA, 0xFE, 0xCA] {
            return true
        }
        return false
    }

    private static func inspect(path: URL, root: AbsolutePath) throws -> NativeCodeSignatureRecord {
        let relative = path.standardizedFileURL.path.replacingOccurrences(of: root.url.standardizedFileURL.path + "/", with: "")
        guard let relativePath = RelativePath(validating: relative) else {
            throw NodeSupport.error("node.native_path_invalid", "A native binary path is invalid.")
        }
        let architectureResult = NodeProcessRunner.run(executable: "/usr/bin/lipo", arguments: ["-archs", path.path])
        let architectures = architectureResult.output.split(whereSeparator: \.isWhitespace).map(String.init)
        guard architectureResult.status == 0, architectures == ["arm64"] else {
            throw NodeSupport.error("node.native_architecture_invalid", "A native binary is missing or is not exclusively arm64: \(relative).")
        }
        let details = NodeProcessRunner.run(executable: "/usr/bin/codesign", arguments: ["-d", "--verbose=4", path.path])
        var signatureStatus: RuntimeSignatureStatus = .unverified
        var cdhash = ""
        if details.status == 0 {
            let verified = NodeProcessRunner.run(executable: "/usr/bin/codesign", arguments: ["--verify", "--strict", "--verbose=2", path.path])
            guard verified.status == 0 else {
                throw NodeSupport.error("node.native_signature_invalid", "A native binary has an invalid signature: \(relative).")
            }
            cdhash = parseCDHash(details.output)
            guard cdhash.count == 40, cdhash.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
                throw NodeSupport.error("node.native_cdhash_missing", "A signed native binary has no valid CDHash: \(relative).")
            }
            if details.output.contains("Signature=adhoc") {
                signatureStatus = .adHocSigned
            } else if details.output.contains("Authority=Developer ID") {
                signatureStatus = .developerIDSigned
            } else {
                signatureStatus = .unverified
            }
        } else {
            let verified = NodeProcessRunner.run(executable: "/usr/bin/codesign", arguments: ["--verify", "--strict", "--verbose=2", path.path])
            guard verified.output.lowercased().contains("not signed") else {
                throw NodeSupport.error("node.native_signature_invalid", "A native binary signature could not be verified: \(relative).")
            }
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let sha256 = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return NativeCodeSignatureRecord(path: relativePath,
                                         cdhash: cdhash,
                                         signatureStatus: signatureStatus,
                                         architecture: "arm64",
                                         size: size,
                                         sha256: sha256)
    }

    private static func parseCDHash(_ output: String) -> String {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("CDHash=") { return String(trimmed.dropFirst("CDHash=".count)) }
            if let range = trimmed.range(of: #"CDHash=([0-9a-f]{40})"#, options: .regularExpression) {
                return String(trimmed[range].dropFirst("CDHash=".count))
            }
        }
        return ""
    }
}
