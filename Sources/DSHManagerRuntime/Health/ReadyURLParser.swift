import DSHManagerCore
import Foundation

public enum ReadyURLParseError: Error, Sendable, Equatable {
    case noReadyURL
    case multipleReadyURLs
    case invalidURL
    case unsupportedScheme
    case invalidHost
    case invalidPort
    case invalidPath
    case userInfoRejected
    case fragmentRejected
    case unexpectedQuery
    case missingToken
    case invalidToken
}

/// A current-launch readiness result. The token is memory-only and is never
/// included in descriptions, log events, or health reports.
public struct ReadyURL: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public let launchID: LaunchID
    public let cleanURL: URL
    public let authenticationURL: URL
    public let startupToken: String
    public let host: String
    public let port: UInt16

    public var description: String {
        "ReadyURL(launch=\(launchID.rawValue), url=\(cleanURL.absoluteString), token=[REDACTED])"
    }

    public var debugDescription: String { description }

    func redactedLogLine() -> String {
        "dsh web: \(cleanURL.absoluteString)"
    }
}

public enum ReadyURLParser {
    public static func parse(_ text: String,
                             launchID: LaunchID,
                             expectedHost: String,
                             expectedPort: UInt16? = nil) throws -> ReadyURL {
        guard ["127.0.0.1", "::1"].contains(normalizeHost(expectedHost)) else {
            throw ReadyURLParseError.invalidHost
        }
        let lines = text.components(separatedBy: .newlines)
        let readyLines = lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix("dsh web:")
        }
        guard !readyLines.isEmpty else { throw ReadyURLParseError.noReadyURL }
        guard readyLines.count == 1, readyLines[0].components(separatedBy: "dsh web:").count == 2 else {
            throw ReadyURLParseError.multipleReadyURLs
        }

        let line = readyLines[0].trimmingCharacters(in: .whitespaces)
        let candidate = String(line.dropFirst("dsh web:".count)).trimmingCharacters(in: .whitespaces)
        guard !candidate.isEmpty,
              !candidate.contains(where: { $0.isWhitespace || $0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }),
              let components = URLComponents(string: candidate), let scheme = components.scheme,
              let url = components.url else {
            throw ReadyURLParseError.invalidURL
        }
        guard scheme.lowercased() == "http" else {
            throw ReadyURLParseError.unsupportedScheme
        }
        guard components.user == nil, components.password == nil else {
            throw ReadyURLParseError.userInfoRejected
        }
        guard components.fragment == nil else { throw ReadyURLParseError.fragmentRejected }
        guard let host = components.host, normalizeHost(host) == normalizeHost(expectedHost) else {
            throw ReadyURLParseError.invalidHost
        }
        guard components.path.isEmpty || components.path == "/" else {
            throw ReadyURLParseError.invalidPath
        }
        guard let port = components.port, port > 0, port <= Int(UInt16.max) else {
            throw ReadyURLParseError.invalidPort
        }
        if let expectedPort, expectedPort > 0, port != Int(expectedPort) {
            throw ReadyURLParseError.invalidPort
        }

        let queryItems = components.queryItems ?? []
        guard queryItems.allSatisfy({ $0.name == "token" }) else {
            throw ReadyURLParseError.unexpectedQuery
        }
        guard queryItems.count == 1, let token = queryItems.first?.value, !token.isEmpty else {
            throw ReadyURLParseError.missingToken
        }
        guard token.count <= 4096,
              token.allSatisfy({ !$0.isWhitespace && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }) else {
            throw ReadyURLParseError.invalidToken
        }

        var cleanComponents = components
        cleanComponents.queryItems = nil
        cleanComponents.fragment = nil
        cleanComponents.path = "/"
        guard let cleanURL = cleanComponents.url else { throw ReadyURLParseError.invalidURL }

        return ReadyURL(launchID: launchID,
                        cleanURL: cleanURL,
                        authenticationURL: url,
                        startupToken: token,
                        host: normalizeHost(host),
                        port: UInt16(port))
    }

    private static func normalizeHost(_ host: String) -> String {
        var value = host.lowercased()
        if value.hasPrefix("["), value.hasSuffix("]") {
            value.removeFirst()
            value.removeLast()
        }
        return value
    }
}
