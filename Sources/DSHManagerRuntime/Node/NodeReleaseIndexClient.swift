import DSHManagerCore
import Foundation

public struct NodePlatform: Sendable, Hashable {
    public let os: String
    public let architecture: String

    public init(os: String, architecture: String) {
        self.os = os
        self.architecture = architecture
    }

    public static let appleSilicon = NodePlatform(os: "darwin", architecture: "arm64")

    public var artifactComponent: String { "\(os)-\(architecture)" }
    public var identityOS: String { "macos" }

    var indexFileNames: [String] {
        if os == "darwin", architecture == "arm64" {
            return [artifactComponent, "osx-arm64-tar"]
        }
        return [artifactComponent]
    }
}

public struct NodeReleaseCandidate: Sendable, Hashable {
    public let version: SemanticVersion
    public let isLTS: Bool
    public let ltsName: String?
    public let indexedAt: Date
}

public protocol NodeReleaseIndexing: Sendable {
    func candidates(for platform: NodePlatform) async throws -> [NodeReleaseCandidate]
    func resolve(_ candidate: NodeReleaseCandidate, for platform: NodePlatform) async throws -> NodeRelease
}

public struct NodeReleaseIndexConfiguration: Sendable, Hashable {
    public static let officialIndexURL = URL(string: "https://nodejs.org/dist/index.json")!

    public let indexURL: URL
    public let allowedOrigins: Set<AllowedHTTPOrigin>
    public let allowInsecureLoopback: Bool
    public let cacheTTL: TimeInterval
    public let requestTimeout: TimeInterval
    public let maximumAttempts: Int

    public init(indexURL: URL = NodeReleaseIndexConfiguration.officialIndexURL,
                allowedOrigins: Set<AllowedHTTPOrigin>? = nil,
                allowInsecureLoopback: Bool = false,
                cacheTTL: TimeInterval = 300,
                requestTimeout: TimeInterval = 20,
                maximumAttempts: Int = 3) {
        self.indexURL = indexURL
        self.allowedOrigins = allowedOrigins ?? (AllowedHTTPOrigin(url: indexURL).map { Set([$0]) } ?? [])
        self.allowInsecureLoopback = allowInsecureLoopback
        self.cacheTTL = max(0, cacheTTL)
        self.requestTimeout = max(1, requestTimeout)
        self.maximumAttempts = max(1, maximumAttempts)
    }

    public var registryConfiguration: RegistryConfiguration {
        RegistryConfiguration(packumentURL: indexURL,
                              allowedOrigins: allowedOrigins,
                              allowInsecureLoopback: allowInsecureLoopback,
                              cacheTTL: cacheTTL,
                              requestTimeout: requestTimeout,
                              maximumAttempts: maximumAttempts)
    }

    public static var official: NodeReleaseIndexConfiguration {
        NodeReleaseIndexConfiguration(indexURL: officialIndexURL,
                                      allowedOrigins: [AllowedHTTPOrigin(url: officialIndexURL)!])
    }
}

public actor NodeReleaseIndexClient: NodeReleaseIndexing {
    private struct IndexEntry: Decodable {
        let version: String
        let files: [String]
        let ltsName: String?

        enum CodingKeys: String, CodingKey { case version, files, lts }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(String.self, forKey: .version)
            files = try container.decodeIfPresent([String].self, forKey: .files) ?? []
            if container.contains(.lts) {
                if let name = try? container.decode(String.self, forKey: .lts) {
                    ltsName = name
                } else if let flag = try? container.decode(Bool.self, forKey: .lts), flag == false {
                    ltsName = nil
                } else {
                    throw DecodingError.dataCorruptedError(forKey: .lts, in: container, debugDescription: "Invalid Node LTS field")
                }
            } else {
                ltsName = nil
            }
        }
    }

    private struct CachedIndex: Sendable {
        let data: Data
        let etag: String?
        let lastModified: String?
        let fetchedAt: Date
    }

    private let configuration: NodeReleaseIndexConfiguration
    private let session: URLSession
    private let clock: @Sendable () -> Date
    private var cache: CachedIndex?

    public init(configuration: NodeReleaseIndexConfiguration = .official,
                session: URLSession? = nil,
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.configuration = configuration
        self.session = session ?? RegistrySupport.makeSession(configuration: configuration.registryConfiguration)
        self.clock = clock
    }

    public func candidates(for platform: NodePlatform) async throws -> [NodeReleaseCandidate] {
        let index = try await fetchIndex()
        let entries = try JSONDecoder().decode([IndexEntry].self, from: index.data)
        let fetchedAt = index.fetchedAt
        let result = entries.compactMap { entry -> NodeReleaseCandidate? in
            guard let version = SemanticVersion(entry.version),
                  entry.files.contains(where: platform.indexFileNames.contains) else { return nil }
            return NodeReleaseCandidate(version: version, isLTS: entry.ltsName != nil, ltsName: entry.ltsName, indexedAt: fetchedAt)
        }
        guard !result.isEmpty else {
            throw NodeSupport.error("node.index_no_candidates", "The official Node index has no releases for \(platform.artifactComponent).")
        }
        return result.sorted { $0.version > $1.version }
    }

    public func resolve(_ candidate: NodeReleaseCandidate, for platform: NodePlatform) async throws -> NodeRelease {
        let versionDirectory = "v\(candidate.version.description)"
        let checksumURL = configuration.indexURL.deletingLastPathComponent()
            .appendingPathComponent(versionDirectory, isDirectory: true)
            .appendingPathComponent("SHASUMS256.txt")
        try RegistrySupport.validateURL(checksumURL, configuration: configuration.registryConfiguration)
        let text = try await fetchText(checksumURL)
        let gzName = "node-\(versionDirectory)-\(platform.artifactComponent).tar.gz"
        let xzName = "node-\(versionDirectory)-\(platform.artifactComponent).tar.xz"
        var checksums: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let digest = String(parts[0]).lowercased()
            let filename = String(parts[1])
            guard digest.count == 64, digest.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { continue }
            if let existing = checksums[filename], existing != digest {
                throw NodeSupport.error("node.checksum_conflict", "The Node checksum manifest contains conflicting entries.")
            }
            checksums[filename] = digest
        }
        let filename: String
        if checksums[gzName] != nil {
            filename = gzName
        } else if checksums[xzName] != nil {
            filename = xzName
        } else {
            throw NodeSupport.error("node.checksum_missing", "SHASUMS256.txt has no checksum for \(platform.artifactComponent).")
        }
        guard let sha256 = checksums[filename] else {
            throw NodeSupport.error("node.checksum_missing", "The selected Node archive checksum is missing.")
        }
        let downloadURL = checksumURL.deletingLastPathComponent().appendingPathComponent(filename)
        try RegistrySupport.validateURL(downloadURL, configuration: configuration.registryConfiguration)
        return NodeRelease(version: candidate.version,
                           downloadURL: downloadURL,
                           sha256: sha256,
                           isLTS: candidate.isLTS,
                           ltsName: candidate.ltsName,
                           resolvedAt: clock())
    }

    private func fetchIndex() async throws -> CachedIndex {
        try RegistrySupport.validateURL(configuration.indexURL, configuration: configuration.registryConfiguration)
        if let cache, clock().timeIntervalSince(cache.fetchedAt) < configuration.cacheTTL { return cache }
        var lastError: Error = NodeSupport.error("node.index_request_failed", "The Node release index request failed.", retryable: true)
        for attempt in 0..<configuration.maximumAttempts {
            try Task.checkCancellation()
            var request = URLRequest(url: configuration.indexURL, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let cache {
                if let etag = cache.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
                if let modified = cache.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw NodeSupport.error("node.index_invalid_response", "The Node index did not return HTTP.", retryable: true)
                }
                if let responseURL = http.url { try RegistrySupport.validateURL(responseURL, configuration: configuration.registryConfiguration) }
                guard data.count <= 16 * 1024 * 1024 else {
                    throw NodeSupport.error("node.index_too_large", "The Node release index exceeds the read limit.")
                }
                if http.statusCode == 304, let cache {
                    let revalidated = CachedIndex(data: cache.data,
                                                  etag: http.value(forHTTPHeaderField: "ETag") ?? cache.etag,
                                                  lastModified: http.value(forHTTPHeaderField: "Last-Modified") ?? cache.lastModified,
                                                  fetchedAt: clock())
                    self.cache = revalidated
                    return revalidated
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw NodeSupport.error("node.index_http_error", "The Node index returned HTTP \(http.statusCode).", retryable: http.statusCode >= 500)
                }
                _ = try JSONDecoder().decode([IndexEntry].self, from: data)
                let cached = CachedIndex(data: data,
                                         etag: http.value(forHTTPHeaderField: "ETag"),
                                         lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                                         fetchedAt: clock())
                cache = cached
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

    private func fetchText(_ url: URL) async throws -> String {
        var lastError: Error = NodeSupport.error("node.checksum_request_failed", "The Node checksum request failed.", retryable: true)
        for attempt in 0..<configuration.maximumAttempts {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    throw NodeSupport.error("node.checksum_http_error", "The Node checksum endpoint returned HTTP \(status).", retryable: status >= 500)
                }
                if let responseURL = http.url { try RegistrySupport.validateURL(responseURL, configuration: configuration.registryConfiguration) }
                guard data.count <= 1024 * 1024 else {
                    throw NodeSupport.error("node.checksum_too_large", "The Node checksum manifest exceeds the read limit.")
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    throw NodeSupport.error("node.checksum_invalid", "The Node checksum manifest is not UTF-8.")
                }
                return text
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

extension NodeRelease {
    public var signatureStatus: RuntimeSignatureStatus { .httpsAndSha256Only }
}

enum NodeSupport {
    static func error(_ code: String, _ message: String, retryable: Bool = false) -> NodeRuntimeError {
        NodeRuntimeError(code: code,
                         message: message,
                         diagnosticContext: DiagnosticContext(operation: "node_runtime", errorCategory: code),
                         isRetryable: retryable,
                         userImpact: "The requested Node runtime was not installed or accepted.",
                         recoveryActions: retryable ? [.retry, .installNode] : [.installNode, .viewLogs])
    }
}
