import CryptoKit
import Darwin
import Foundation
import DSHManagerCore

public struct CanonicalPath: Sendable, Hashable {
    public let path: AbsolutePath
    public let nearestExistingAncestor: AbsolutePath
    public let isCaseSensitive: Bool
}

public struct CanonicalPathResolver: Sendable {
    public init() {}

    public func resolve(_ path: AbsolutePath) -> CanonicalPath? {
        let standardized = path.url.standardizedFileURL
        var ancestor = standardized
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return nil }
            ancestor = parent
        }
        guard let resolved = realpath(ancestor.path, nil) else { return nil }
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true).standardizedFileURL
        free(resolved)
        guard let basePath = AbsolutePath(base.path) else { return nil }

        let suffix = standardized.pathComponents.dropFirst(ancestor.pathComponents.count)
        var current = base
        let volume = try? base.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let caseSensitive = volume?.volumeSupportsCaseSensitiveNames ?? false
        for component in suffix {
            let resolvedComponent: String
            if let actual = actualName(of: component, in: current, caseSensitive: caseSensitive) {
                resolvedComponent = actual
            } else {
                resolvedComponent = caseSensitive ? component : component.lowercased()
            }
            current.appendPathComponent(resolvedComponent, isDirectory: true)
        }
        guard let canonical = AbsolutePath(current.path) else { return nil }
        return CanonicalPath(path: canonical,
                             nearestExistingAncestor: basePath,
                             isCaseSensitive: caseSensitive)
    }

    public func lockKey(_ paths: [AbsolutePath]) throws -> String {
        let canonical = try Set(paths.map { path in
            guard let resolved = resolve(path) else {
                throw DSHManagerError.storage(StorageSupport.storageError(
                    "storage.path_unresolved", "The lock path cannot be canonicalized.",
                    operation: "path.lockKey", path: path))
            }
            let path = resolved.path.rawValue.precomposedStringWithCanonicalMapping
            return resolved.isCaseSensitive ? path : path.lowercased()
        }).sorted()
        let joined = canonical.joined(separator: "\0")
        return StorageSupport.sha256(Data(joined.utf8))
    }

    private func actualName(of component: String,
                            in directory: URL,
                            caseSensitive: Bool) -> String? {
        let exact = directory.appendingPathComponent(component)
        if FileManager.default.fileExists(atPath: exact.path) { return component }
        guard !caseSensitive,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        return names.first { $0.caseInsensitiveCompare(component) == .orderedSame }
    }
}

extension AbsolutePath {
    public var path: String { rawValue }

    public func appendingPathComponent(_ component: String) -> URL {
        url.appendingPathComponent(component)
    }
}

public enum SharedRootLockKey {
    public static func fileName(paths: [AbsolutePath], resolver: CanonicalPathResolver = .init()) throws -> String {
        try "root-" + resolver.lockKey(paths) + ".lock"
    }
}
