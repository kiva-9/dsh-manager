import Foundation

/// A lexical absolute path. Filesystem canonicalization remains a storage concern.
public struct AbsolutePath: Sendable, Codable, Hashable, Comparable, CustomStringConvertible {
    public let rawValue: String

    private init(normalized rawValue: String) {
        self.rawValue = rawValue
    }

    public init?(validating path: String) {
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("\n"), !path.contains("\r") else { return nil }
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        self.init(normalized: "/" + components.joined(separator: "/"))
    }

    public init?(_ path: String) {
        self.init(validating: path)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let path = AbsolutePath(validating: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid absolute path")
        }
        self = path
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }
    public var url: URL { URL(fileURLWithPath: rawValue, isDirectory: true) }
    public var lastPathComponent: String { url.lastPathComponent }

    public func appending(_ component: String) -> AbsolutePath? {
        guard !component.contains("/"), !component.isEmpty, component != ".", component != "..", !component.contains("\0") else { return nil }
        return AbsolutePath(validating: rawValue + "/" + component)
    }

    public func appending(relative: RelativePath) -> AbsolutePath {
        guard !relative.rawValue.isEmpty else { return self }
        return AbsolutePath(normalized: rawValue + "/" + relative.rawValue)
    }

    public static func < (lhs: AbsolutePath, rhs: AbsolutePath) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A validated relative path that cannot escape its parent when appended.
public struct RelativePath: Sendable, Codable, Hashable, Comparable, CustomStringConvertible {
    public let rawValue: String

    private init(normalized rawValue: String) {
        self.rawValue = rawValue
    }

    public init?(validating path: String) {
        guard !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\n"), !path.contains("\r") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        self.init(normalized: components.joined(separator: "/"))
    }

    public init?(_ path: String) {
        self.init(validating: path)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let path = RelativePath(validating: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid relative path")
        }
        self = path
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    public static func < (lhs: RelativePath, rhs: RelativePath) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
