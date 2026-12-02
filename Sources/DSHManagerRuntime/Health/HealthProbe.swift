import Foundation

public struct HealthHTTPResponse: Sendable, Hashable {
    public let statusCode: Int
    public let headers: [String: String]
    public let url: URL?

    public init(statusCode: Int, headers: [String: String], url: URL? = nil) {
        self.statusCode = statusCode
        self.headers = headers
        self.url = url
    }

    func header(_ name: String) -> String? {
        headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
    }
}

public protocol HealthRequestPerforming: Sendable {
    func perform(_ request: URLRequest) async throws -> HealthHTTPResponse
}

struct HealthProbe: Sendable {
    private let transport: any HealthRequestPerforming

    init(transport: any HealthRequestPerforming = LiveHealthRequestPerformer()) {
        self.transport = transport
    }

    func authenticate(_ ready: ReadyURL) async -> Bool {
        var request = URLRequest(url: ready.authenticationURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 2)
        request.httpMethod = "GET"
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        guard let response = try? await transport.perform(request), response.statusCode == 303,
              let location = response.header("Location"),
              URL(string: location, relativeTo: ready.cleanURL)?.absoluteURL == ready.cleanURL,
              Self.hasValidSignedCookie(response.header("Set-Cookie")) else { return false }
        return true
    }

    static func hasValidSignedCookie(_ header: String?) -> Bool {
        guard let header, !header.isEmpty else { return false }
        let separator = try? NSRegularExpression(pattern: #",(?=\s*[^=;,\s]+=)"#)
        let range = NSRange(header.startIndex..., in: header)
        let cookies = separator.map {
            $0.stringByReplacingMatches(in: header, range: range, withTemplate: "\n")
                .components(separatedBy: "\n")
        } ?? [header]
        let valuePattern = #"^[^=;,\s]+=v[0-9]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\s*;"#
        let maxAgePattern = #"(?i)max-age\s*=\s*[1-9][0-9]*\s*;"#
        return cookies.contains { cookie in
            let lowered = cookie.lowercased()
            return lowered.contains("httponly") && lowered.contains("samesite=strict") && lowered.contains("path=/")
                && cookie.range(of: valuePattern, options: .regularExpression) != nil
                && cookie.range(of: maxAgePattern, options: .regularExpression) != nil
        }
    }
}
