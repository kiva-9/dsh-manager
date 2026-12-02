import DSHManagerCore
import Foundation

public struct AllowedHTTPOrigin: Sendable, Hashable, Codable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else { return nil }
        self.scheme = scheme
        self.host = host
        self.port = components.port ?? (scheme == "https" ? 443 : 80)
    }

    public var originURL: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        return components.url!
    }
}

public struct RegistryConfiguration: Sendable, Hashable {
    public static let dshPackageName = "@deepseek-ai/dsh"
    public static let officialPackumentURL = URL(string: "https://registry.npmjs.org/@deepseek-ai%2Fdsh")!
    public static let officialOrigin = AllowedHTTPOrigin(url: officialPackumentURL)!

    public let packumentURL: URL
    public let allowedOrigins: Set<AllowedHTTPOrigin>
    public let allowInsecureLoopback: Bool
    public let cacheTTL: TimeInterval
    public let requestTimeout: TimeInterval
    public let maximumAttempts: Int

    public init(packumentURL: URL = RegistryConfiguration.officialPackumentURL,
                allowedOrigins: Set<AllowedHTTPOrigin>? = nil,
                allowInsecureLoopback: Bool = false,
                cacheTTL: TimeInterval = 30,
                requestTimeout: TimeInterval = 20,
                maximumAttempts: Int = 3) {
        self.packumentURL = packumentURL
        self.allowedOrigins = allowedOrigins ?? (AllowedHTTPOrigin(url: packumentURL).map { Set([$0]) } ?? [])
        self.allowInsecureLoopback = allowInsecureLoopback
        self.cacheTTL = max(0, cacheTTL)
        self.requestTimeout = max(1, requestTimeout)
        self.maximumAttempts = max(1, maximumAttempts)
    }

    public static var official: RegistryConfiguration {
        RegistryConfiguration(packumentURL: officialPackumentURL,
                              allowedOrigins: [officialOrigin])
    }
}

enum RegistrySupport {
    static func registryError(_ code: String, _ message: String, retryable: Bool = false) -> RegistryError {
        RegistryError(code: code,
                      message: message,
                      diagnosticContext: DiagnosticContext(operation: "registry", errorCategory: code),
                      isRetryable: retryable,
                      userImpact: "The requested DSH release was not accepted.",
                      recoveryActions: retryable ? [.retry, .refreshRegistry] : [.refreshRegistry, .selectOtherChannel])
    }

    static func integrityError(_ code: String, _ message: String) -> IntegrityError {
        IntegrityError(code: code,
                       message: message,
                       diagnosticContext: DiagnosticContext(operation: "artifact_verification", errorCategory: code),
                       isRetryable: false,
                       userImpact: "The downloaded artifact was not installed.",
                       recoveryActions: [.retry, .viewLogs])
    }

    static func validateURL(_ url: URL, configuration: RegistryConfiguration) throws {
        guard let origin = AllowedHTTPOrigin(url: url), configuration.allowedOrigins.contains(origin) else {
            throw registryError("registry.origin_not_allowed", "The URL origin is not in the approved Registry origin allowlist.")
        }
        guard url.user == nil, url.password == nil, url.fragment == nil else {
            throw registryError("registry.url_not_allowed", "Registry URLs must not contain userinfo or fragments.")
        }
        if origin.scheme != "https" {
            guard configuration.allowInsecureLoopback, origin.host == "127.0.0.1" || origin.host == "::1" || origin.host == "localhost" else {
                throw registryError("registry.insecure_origin", "Only HTTPS origins are allowed outside explicit loopback testing.")
            }
        }
    }

    static func validatePackageName(_ packageName: String) throws {
        guard packageName == RegistryConfiguration.dshPackageName else {
            throw registryError("registry.package_not_allowed", "Only the official @deepseek-ai/dsh package is permitted.")
        }
    }

    static func source(for url: URL) -> RegistrySource {
        AllowedHTTPOrigin(url: url) == RegistryConfiguration.officialOrigin ? .official : .approvedMirror(name: url.host ?? "mirror")
    }

    static func isRetryable(_ error: Error) -> Bool {
        if let domain = error as? any DomainError { return domain.isRetryable }
        guard let urlError = error as? URLError else { return false }
        return [URLError.Code.timedOut, .cannotConnectToHost, .networkConnectionLost, .cannotFindHost].contains(urlError.code)
    }

    static func makeSession(configuration: RegistryConfiguration) -> URLSession {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = configuration.requestTimeout
        sessionConfiguration.timeoutIntervalForResource = configuration.requestTimeout * 3
        sessionConfiguration.httpShouldSetCookies = false
        sessionConfiguration.httpAdditionalHeaders = ["Accept": "application/json"]
        return URLSession(configuration: sessionConfiguration,
                          delegate: RegistryRedirectDelegate(configuration: configuration),
                          delegateQueue: nil)
    }
}

private final class RegistryRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let configuration: RegistryConfiguration

    init(configuration: RegistryConfiguration) {
        self.configuration = configuration
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, (try? RegistrySupport.validateURL(url, configuration: configuration)) != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private struct PackumentTags: Decodable {
    let name: String
    let distTags: [String: String]

    enum CodingKeys: String, CodingKey {
        case name
        case distTags = "dist-tags"
    }
}

private struct CachedPackument: Sendable {
    let data: Data
    let etag: String?
    let lastModified: String?
    let fetchedAt: Date
}

public actor RegistryClient: DSHManagerCore.RegistryClient {
    private let configuration: RegistryConfiguration
    private let session: URLSession
    private let clock: @Sendable () -> Date
    private var cache: [URL: CachedPackument] = [:]

    public init(configuration: RegistryConfiguration = .official,
                session: URLSession? = nil,
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.configuration = configuration
        self.session = session ?? RegistrySupport.makeSession(configuration: configuration)
        self.clock = clock
    }

    public func availableChannels(packageName: String, forceRefresh: Bool) async throws -> [ChannelDescriptor] {
        let packument = try await fetchPackument(packageName: packageName, forceRefresh: forceRefresh)
        let decoded = try JSONDecoder().decode(PackumentTags.self, from: packument.data)
        guard decoded.name == packageName else {
            throw RegistrySupport.registryError("registry.package_mismatch", "The packument name does not match the requested package.")
        }
        let resolvedAt = clock()
        return try decoded.distTags.keys.sorted().map { name in
            guard let versionText = decoded.distTags[name], let version = SemanticVersion(versionText) else {
                throw RegistrySupport.registryError("registry.dist_tag_invalid", "Dist-tag \(name) does not contain a valid exact version.")
            }
            return ChannelDescriptor(id: name, name: name, resolvedVersion: version, resolvedAt: resolvedAt)
        }
    }

    public func resolve(_ channel: SourceChannel, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        try RegistrySupport.validatePackageName(packageName)
        switch channel {
        case .exact:
            return try await refreshMetadata(for: channel, packageName: packageName, forceRefresh: forceRefresh)
        case .npmDistTag(let name):
            let packument = try await fetchPackument(packageName: packageName, forceRefresh: forceRefresh)
            let decoded = try JSONDecoder().decode(PackumentTags.self, from: packument.data)
            guard let versionText = decoded.distTags[name], let version = SemanticVersion(versionText) else {
                throw RegistrySupport.registryError("registry.dist_tag_missing", "The requested dist-tag is absent or does not contain a valid exact version.")
            }
            return try RegistryCandidateMapper.map(packument: packument.data,
                                                   version: version,
                                                   channel: channel,
                                                   packumentURL: configuration.packumentURL,
                                                   etag: packument.etag,
                                                   lastModified: packument.lastModified,
                                                   fetchedAt: packument.fetchedAt,
                                                   resolvedAt: clock(),
                                                   configuration: configuration)
        }
    }

    public func refreshMetadata(for version: SemanticVersion, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        try await refreshMetadata(for: .exact(version), packageName: packageName, forceRefresh: forceRefresh)
    }

    private func refreshMetadata(for channel: SourceChannel, packageName: String, forceRefresh: Bool) async throws -> RegistryCandidate {
        let packument = try await fetchPackument(packageName: packageName, forceRefresh: forceRefresh)
        guard case .exact(let version) = channel else { return try await resolve(channel, packageName: packageName, forceRefresh: forceRefresh) }
        return try RegistryCandidateMapper.map(packument: packument.data,
                                               version: version,
                                               channel: channel,
                                               packumentURL: configuration.packumentURL,
                                               etag: packument.etag,
                                               lastModified: packument.lastModified,
                                               fetchedAt: packument.fetchedAt,
                                               resolvedAt: clock(),
                                               configuration: configuration)
    }

    public func invalidateMetadataCache() async {
        cache.removeAll()
    }

    private func fetchPackument(packageName: String, forceRefresh: Bool) async throws -> CachedPackument {
        try RegistrySupport.validatePackageName(packageName)
        try RegistrySupport.validateURL(configuration.packumentURL, configuration: configuration)
        let now = clock()
        if !forceRefresh, let cached = cache[configuration.packumentURL], now.timeIntervalSince(cached.fetchedAt) < configuration.cacheTTL {
            return cached
        }

        var lastError: Error = RegistrySupport.registryError("registry.request_failed", "The Registry request failed.", retryable: true)
        for attempt in 0..<configuration.maximumAttempts {
            try Task.checkCancellation()
            var request = URLRequest(url: configuration.packumentURL, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if forceRefresh { request.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
            if let cached = cache[configuration.packumentURL] {
                if let etag = cached.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
                if let modified = cached.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw RegistrySupport.registryError("registry.invalid_response", "The Registry did not return an HTTP response.", retryable: true)
                }
                if let responseURL = http.url { try RegistrySupport.validateURL(responseURL, configuration: configuration) }
                if http.statusCode == 304, let cached = cache[configuration.packumentURL] {
                    let revalidated = CachedPackument(data: cached.data,
                                                      etag: http.value(forHTTPHeaderField: "ETag") ?? cached.etag,
                                                      lastModified: http.value(forHTTPHeaderField: "Last-Modified") ?? cached.lastModified,
                                                      fetchedAt: clock())
                    cache[configuration.packumentURL] = revalidated
                    return revalidated
                }
                guard (200..<300).contains(http.statusCode) else {
                    let code = (300..<400).contains(http.statusCode) ? "registry.redirect_rejected" : "registry.http_error"
                    throw RegistrySupport.registryError(code, "The Registry returned HTTP \(http.statusCode).", retryable: http.statusCode >= 500)
                }
                _ = try JSONDecoder().decode(PackumentTags.self, from: data)
                let cached = CachedPackument(data: data,
                                             etag: http.value(forHTTPHeaderField: "ETag"),
                                             lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                                             fetchedAt: clock())
                cache[configuration.packumentURL] = cached
                return cached
            } catch {
                lastError = error
                let retryable = RegistrySupport.isRetryable(error)
                if attempt + 1 < configuration.maximumAttempts, retryable {
                    try await Task.sleep(nanoseconds: 50_000_000 * UInt64(attempt + 1))
                    continue
                }
                throw error
            }
        }
        throw lastError
    }
}
