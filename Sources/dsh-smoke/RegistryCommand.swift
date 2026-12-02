import CryptoKit
import DSHManagerCore
import DSHManagerRuntime
import Foundation

enum RegistryCommand {
    static func run(options: CLIOptions, writer: JSONLWriter) async throws -> Int32 {
        let action = options.positionals.first ?? "list"
        guard action == "list" || action == "resolve" || options.positionals.isEmpty else {
            throw SmokeError("registry.action_invalid", "Registry action must be list or resolve.", exitCode: 2)
        }
        let listOnly = action == "list" || (options.value("channel") == nil && options.value("exact") == nil && !options.flag("all"))
        let configuration = try registryConfiguration(options: options)
        let client = DSHManagerRuntime.RegistryClient(configuration: configuration)
        let packageName = RegistryConfiguration.dshPackageName

        if listOnly {
            let channels = try await client.availableChannels(packageName: packageName, forceRefresh: true)
            let payload = RegistryChannelList(packageName: packageName, resolvedAt: Date(), channels: channels,
                                              source: sourceName(configuration.packumentURL), fixture: false)
            writer.emit(payload, event: "registry-channels")
            writer.emit(RegistrySummary(status: "PASS", channelCount: channels.count, resolvedCount: 0),
                        event: "registry-summary")
            return 0
        }

        guard !(options.value("channel") != nil && options.value("exact") != nil) else {
            throw SmokeError("registry.selection_conflict", "Choose either --channel or --exact, not both.", exitCode: 2)
        }

        var resolutions: [(String, RegistryCandidate)] = []
        if options.flag("all") {
            let channels = try await client.availableChannels(packageName: packageName, forceRefresh: true)
            guard !channels.isEmpty else { throw SmokeError("registry.no_channels", "The Registry returned no dist-tags.") }
            for channel in channels {
                let candidate = try await client.resolve(.npmDistTag(name: channel.name), packageName: packageName, forceRefresh: true)
                resolutions.append((channel.name, candidate))
            }
        } else {
            let channel: SourceChannel
            let label: String
            if let exact = options.value("exact") {
                guard let version = SemanticVersion(exact) else {
                    throw SmokeError("registry.exact_invalid", "The exact version is not valid semver.", exitCode: 2)
                }
                channel = .exact(version)
                label = version.description
            } else {
                let name = try options.requireValue("channel")
                guard !name.isEmpty else { throw SmokeError("registry.channel_invalid", "The channel name is empty.", exitCode: 2) }
                channel = .npmDistTag(name: name)
                label = name
            }
            let candidate = try await client.resolve(channel, packageName: packageName, forceRefresh: true)
            resolutions.append((label, candidate))
        }

        for (label, candidate) in resolutions {
            let fields: [(String, String)] = [
                ("packageName", candidate.packageName), ("channel", label),
                ("exactVersion", candidate.version.description), ("etag", candidate.registry.etag ?? ""),
                ("lastModified", candidate.registry.lastModified ?? ""), ("integrity", candidate.registry.integrity),
                ("shasum", candidate.registry.shasum), ("nodeRange", candidate.engines.nodeRange),
                ("packumentURL", candidate.registry.packumentURL.absoluteString),
                ("tarballURL", candidate.registry.tarballURL.absoluteString)
            ]
            for (field, value) in fields {
                let scanValue = field == "etag" ? "ETag: \(value)" : value
                let findings = writer.scanner.scan(RedactionScanCommand.maskIntegrity(scanValue))
                if !findings.isEmpty {
                    throw SmokeError("registry.output_field_rejected",
                                     "Registry field \(field) triggered output rule \(findings.map(\.ruleID).joined(separator: ",")).",
                                     rules: findings.map(\.ruleID))
                }
            }
            let payload = RegistryResolution(packageName: candidate.packageName,
                                              channel: label,
                                              exactVersion: candidate.version.description,
                                              isPrerelease: candidate.version.isPrerelease,
                                              resolvedAt: candidate.resolvedAt,
                                              etag: candidate.registry.etag,
                                              lastModified: candidate.registry.lastModified,
                                              integrity: candidate.registry.integrity,
                                              shasum: candidate.registry.shasum,
                                              nodeRange: candidate.engines.nodeRange,
                                              platformOS: candidate.platform.os,
                                              architectures: candidate.platform.architectures,
                                              libc: candidate.platform.libc,
                                              packumentURL: writer.scanner.redact(candidate.registry.packumentURL.absoluteString),
                                              tarballURL: writer.scanner.redact(candidate.registry.tarballURL.absoluteString),
                                              source: sourceName(candidate.registry.packumentURL),
                                              fixture: false)
            writer.emit(payload, event: "registry-resolution")
        }
        writer.emit(RegistrySummary(status: "PASS", channelCount: resolutions.count, resolvedCount: resolutions.count),
                    event: "registry-summary")
        return 0
    }

    static func selftest() async throws -> [String] {
        let tagA = "fixture-" + String(UUID().uuidString.prefix(8)).lowercased()
        let tagB = "fixture-" + String(UUID().uuidString.prefix(8)).lowercased()
        let first = SemanticVersion(major: 1, minor: 0, patch: 0)
        let second = SemanticVersion(major: 1, minor: 1, patch: 0)
        let packumentURL = URL(string: "http://127.0.0.1:43121/@deepseek-ai%2Fdsh")!
        let origin = AllowedHTTPOrigin(url: packumentURL)!
        let makePackument: @Sendable (SemanticVersion, SemanticVersion) -> Data = { a, b in
            let metadata: [String: Any] = [
                "name": RegistryConfiguration.dshPackageName,
                "dist-tags": [tagA: a.description, tagB: b.description],
                "versions": [
                    a.description: Self.metadata(version: a, tarball: "http://127.0.0.1:43121/a.tgz"),
                    b.description: Self.metadata(version: b, tarball: "http://127.0.0.1:43121/b.tgz")
                ]
            ]
            return try! JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
        }
        HandlerBox.shared.set { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["ETag": "\"fixture-1\"", "Content-Type": "application/json"])!
            return (response, makePackument(first, second))
        }
        defer { HandlerBox.shared.set { _ in (HTTPURLResponse(url: packumentURL, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data()) } }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let configuration = RegistryConfiguration(packumentURL: packumentURL, allowedOrigins: [origin],
                                                   allowInsecureLoopback: true, cacheTTL: 0, maximumAttempts: 1)
        let client = DSHManagerRuntime.RegistryClient(configuration: configuration, session: session)
        let channels = try await client.availableChannels(packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
        guard channels.count == 2, channels.contains(where: { $0.name == tagA && $0.resolvedVersion == first }) else {
            throw SmokeError("selftest.registry_channels", "Synthetic Registry channels were not enumerated dynamically.")
        }
        let oldCandidate = try await client.resolve(.npmDistTag(name: tagA), packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
        HandlerBox.shared.set { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["ETag": "\"fixture-2\"", "Content-Type": "application/json"])!
            return (response, makePackument(second, first))
        }
        await client.invalidateMetadataCache()
        let newCandidate = try await client.resolve(.npmDistTag(name: tagA), packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
        guard oldCandidate.version == first, newCandidate.version == second, newCandidate.registry.etag == "\"fixture-2\"" else {
            throw SmokeError("selftest.registry_remap", "A dist-tag remap did not produce a new immutable candidate.")
        }
        return ["runtime-generated packument", "dynamic channel enumeration", "ETag capture", "tag remap preserves old candidate"]
    }

    private static func metadata(version: SemanticVersion, tarball: String) -> [String: Any] {
        let payload = Data((version.description + tarball).utf8)
        let integrity = "sha512-" + Data(SHA512.hash(data: payload)).base64EncodedString()
        let shasum = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined().prefix(40)
        return [
            "version": version.description,
            "familyVersion": version.description,
            "engines": ["node": ">=18.0.0 <19.0.0"],
            "os": ["darwin"],
            "cpu": ["arm64"],
            "dist": ["tarball": tarball, "integrity": integrity, "shasum": String(shasum)]
        ]
    }

    static func registryConfiguration(options: CLIOptions) throws -> RegistryConfiguration {
        guard let raw = options.value("registry-url") else { return .official }
        guard let url = URL(string: raw), let origin = AllowedHTTPOrigin(url: url), url.user == nil, url.password == nil else {
            throw SmokeError("registry.url_invalid", "The Registry URL is invalid or contains userinfo.", exitCode: 2)
        }
        let loopback = origin.host == "127.0.0.1" || origin.host == "::1" || origin.host == "localhost"
        guard url.scheme?.lowercased() == "https" || (loopback && url.scheme?.lowercased() == "http") else {
            throw SmokeError("registry.origin_rejected", "Only HTTPS or explicit loopback fixture Registries are allowed.", exitCode: 2)
        }
        return RegistryConfiguration(packumentURL: url, allowedOrigins: [origin], allowInsecureLoopback: loopback)
    }

    static func sourceName(_ url: URL) -> String {
        AllowedHTTPOrigin(url: url) == RegistryConfiguration.officialOrigin ? "official" : "approvedMirror"
    }
}

private struct RegistryChannelList: Encodable {
    let packageName: String
    let resolvedAt: Date
    let channels: [ChannelDescriptor]
    let source: String
    let fixture: Bool
}

private struct RegistryResolution: Encodable {
    let packageName: String
    let channel: String
    let exactVersion: String
    let isPrerelease: Bool
    let resolvedAt: Date
    let etag: String?
    let lastModified: String?
    let integrity: String
    let shasum: String
    let nodeRange: String
    let platformOS: String
    let architectures: [String]
    let libc: String?
    let packumentURL: String
    let tarballURL: String
    let source: String
    let fixture: Bool
}

private struct RegistrySummary: Encodable {
    let status: String
    let channelCount: Int
    let resolvedCount: Int
}

private final class HandlerBox: @unchecked Sendable {
    static let shared = HandlerBox()
    private let lock = NSLock()
    private var handler: (@Sendable (URLRequest) -> (HTTPURLResponse, Data))?

    func set(_ handler: @escaping @Sendable (URLRequest) -> (HTTPURLResponse, Data)) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func call(_ request: URLRequest) -> (HTTPURLResponse, Data)? {
        lock.lock()
        let handler = handler
        lock.unlock()
        return handler?(request)
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let (response, data) = HandlerBox.shared.call(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
