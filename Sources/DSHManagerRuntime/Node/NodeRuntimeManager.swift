import CryptoKit
import DSHManagerCore
import Foundation

public protocol NodeArchiveDownloading: Sendable {
    func download(_ release: NodeRelease, to directory: AbsolutePath) async throws -> URL
}

public protocol NodeCodeSigning: Sendable {
    func sign(nodeURL: URL, stagingDirectory: AbsolutePath) async throws
}

public protocol NodeABIProviding: Sendable {
    func abi(nodeURL: URL) async throws -> String
}

public struct NodeRuntimeConfiguration: Sendable, Hashable {
    public let allowedDownloadOrigins: Set<AllowedHTTPOrigin>
    public let allowInsecureLoopback: Bool
    public let maximumDownloadBytes: Int
    public let platform: NodePlatform

    public init(allowedDownloadOrigins: Set<AllowedHTTPOrigin>? = nil,
                allowInsecureLoopback: Bool = false,
                maximumDownloadBytes: Int = 512 * 1024 * 1024,
                platform: NodePlatform = .appleSilicon) {
        self.allowedDownloadOrigins = allowedDownloadOrigins ?? [AllowedHTTPOrigin(url: NodeReleaseIndexConfiguration.officialIndexURL)!]
        self.allowInsecureLoopback = allowInsecureLoopback
        self.maximumDownloadBytes = max(1, maximumDownloadBytes)
        self.platform = platform
    }

    public static var official: NodeRuntimeConfiguration { NodeRuntimeConfiguration() }
}

public struct NodePruneReport: Sendable, Hashable {
    public let removedRuntimeIDs: [NodeRuntimeID]
    public let reclaimedBytes: Int64
}

public actor NodeRuntimeManager {
    private let runtimesDirectory: AbsolutePath
    private let downloadsDirectory: AbsolutePath
    private let indexClient: any NodeReleaseIndexing
    private let configuration: NodeRuntimeConfiguration
    private let downloader: any NodeArchiveDownloading
    private let signer: any NodeCodeSigning
    private let abiProvider: any NodeABIProviding
    private let clock: @Sendable () -> Date
    private var inFlight: [String: Task<NodeRuntimeIdentity, Error>] = [:]

    public init(runtimesDirectory: AbsolutePath,
                downloadsDirectory: AbsolutePath,
                indexClient: any NodeReleaseIndexing,
                configuration: NodeRuntimeConfiguration = .official,
                downloader: (any NodeArchiveDownloading)? = nil,
                signer: (any NodeCodeSigning)? = nil,
                abiProvider: (any NodeABIProviding)? = nil,
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.runtimesDirectory = runtimesDirectory
        self.downloadsDirectory = downloadsDirectory
        self.indexClient = indexClient
        self.configuration = configuration
        self.downloader = downloader ?? LiveNodeArchiveDownloader(configuration: configuration)
        self.signer = signer ?? LiveNodeCodeSigner()
        self.abiProvider = abiProvider ?? LiveNodeABIProvider()
        self.clock = clock
    }

    public func selectNode(for requirements: EngineRequirements, policy: NodeSelectionPolicy) async throws -> NodeRelease {
        let candidates = try await indexClient.candidates(for: configuration.platform)
        let compatible = candidates.filter { NodeRange.satisfies(version: $0.version, range: requirements.nodeRange) }
        let selected: NodeReleaseCandidate?
        switch policy {
        case .latestCompatible:
            selected = compatible.max { $0.version < $1.version }
        case .latestLTSCompatible:
            selected = compatible.filter(\.isLTS).max { $0.version < $1.version }
        case .exact(let version):
            guard NodeRange.satisfies(version: version, range: requirements.nodeRange),
                  let exact = compatible.first(where: { $0.version == version }) else {
                throw NodeSupport.error("node.exact_not_compatible", "Exact Node \(version.description) is absent or does not satisfy \(requirements.nodeRange).")
            }
            selected = exact
        }
        guard let selected else {
            throw NodeSupport.error("node.no_compatible_release", "No Node release satisfies \(requirements.nodeRange) under the selected policy.")
        }
        return try await indexClient.resolve(selected, for: configuration.platform)
    }

    public func ensureInstalled(_ release: NodeRelease) async throws -> NodeRuntimeIdentity {
        try validateRelease(release)
        let key = release.cacheKey
        if let task = inFlight[key] { return try await task.value }
        let task = Task { try await self.installIfNeeded(release) }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    private func installIfNeeded(_ release: NodeRelease) async throws -> NodeRuntimeIdentity {
        if let existing = try await installedRuntimes().first(where: {
            $0.version == release.version && $0.sha256 == release.sha256 && $0.downloadURL == release.downloadURL
        }) {
            return existing
        }
        return try await install(release)
    }

    public func installedRuntimes() async throws -> [NodeRuntimeIdentity] {
        guard FileManager.default.fileExists(atPath: runtimesDirectory.url.path) else { return [] }
        let contents = try FileManager.default.contentsOfDirectory(at: runtimesDirectory.url,
                                                                   includingPropertiesForKeys: [.isDirectoryKey],
                                                                   options: [.skipsHiddenFiles])
        var runtimes: [NodeRuntimeIdentity] = []
        for directory in contents {
            guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
            let manifestURL = directory.appendingPathComponent("runtime.json")
            guard FileManager.default.fileExists(atPath: manifestURL.path) else { continue }
            let identity = try JSONDecoder().decode(NodeRuntimeIdentity.self, from: Data(contentsOf: manifestURL))
            guard let managedPath = runtimesDirectory.appending(directory.lastPathComponent),
                  identity.directory.url.resolvingSymlinksInPath() == managedPath.url.resolvingSymlinksInPath(),
                  identity.id == runtimeID(version: identity.version, abi: identity.abi, sha256: identity.sha256, platform: configuration.platform),
                  identity.os == configuration.platform.identityOS,
                  identity.arch == configuration.platform.architecture,
                  isSHA256Hex(identity.sha256) else {
                throw NodeSupport.error("node.runtime_manifest_invalid", "An installed Node runtime manifest is inconsistent with its directory.")
            }
            let nodeURL = directory.appendingPathComponent("bin/node")
            guard FileManager.default.fileExists(atPath: nodeURL.path) else {
                throw NodeSupport.error("node.runtime_incomplete", "An installed Node runtime is missing bin/node.")
            }
            if identity.directory == managedPath {
                runtimes.append(identity)
            } else {
                // Older receipts could encode the same macOS volume via a filesystem alias.
                runtimes.append(NodeRuntimeIdentity(id: identity.id, version: identity.version, abi: identity.abi,
                                                    os: identity.os, arch: identity.arch, downloadURL: identity.downloadURL,
                                                    sha256: identity.sha256, signatureStatus: identity.signatureStatus,
                                                    directory: managedPath))
            }
        }
        return runtimes.sorted { $0.version > $1.version }
    }

    public func validate(_ identity: NodeRuntimeIdentity, for requirements: EngineRequirements) async throws {
        guard identity.os == configuration.platform.identityOS,
              identity.arch == configuration.platform.architecture,
              NodeRange.satisfies(version: identity.version, range: requirements.nodeRange) else {
            throw NodeSupport.error("node.incompatible_runtime", "Node \(identity.version.description) does not satisfy \(requirements.nodeRange) for \(identity.os)-\(identity.arch).")
        }
        guard isSHA256Hex(identity.sha256), identity.signatureStatus != .unverified else {
            throw NodeSupport.error("node.runtime_unverified", "The Node runtime identity is not verified.")
        }
        let nodeURL = identity.directory.url.appendingPathComponent("bin/node")
        guard FileManager.default.fileExists(atPath: nodeURL.path) else {
            throw NodeSupport.error("node.runtime_missing", "The Node runtime directory is missing bin/node.")
        }
    }

    public func pruneRuntimes(protectedRuntimeIDs: Set<NodeRuntimeID>) async throws -> NodePruneReport {
        guard inFlight.isEmpty else {
            throw NodeSupport.error("node.prune_busy", "Node runtimes cannot be pruned while an installation is in progress.")
        }
        let runtimes = try await installedRuntimes()
        let knownIDs = Set(runtimes.map(\.id))
        guard protectedRuntimeIDs.isSubset(of: knownIDs) else {
            throw NodeSupport.error("node.protected_runtime_missing", "A protected Node runtime is missing; pruning was refused.")
        }
        var removed: [NodeRuntimeID] = []
        var reclaimed: Int64 = 0
        for runtime in runtimes where !protectedRuntimeIDs.contains(runtime.id) {
            guard runtime.directory.url.deletingLastPathComponent().standardizedFileURL.path == runtimesDirectory.url.standardizedFileURL.path,
                  runtime.directory.lastPathComponent == directoryName(version: runtime.version, abi: runtime.abi, platform: configuration.platform) else {
                throw NodeSupport.error("node.prune_path_invalid", "A runtime directory is outside the managed Node root; pruning was refused.")
            }
            reclaimed += try allocatedBytes(at: runtime.directory.url)
            try FileManager.default.removeItem(at: runtime.directory.url)
            removed.append(runtime.id)
        }
        return NodePruneReport(removedRuntimeIDs: removed.sorted { $0.rawValue < $1.rawValue }, reclaimedBytes: reclaimed)
    }

    private func install(_ release: NodeRelease) async throws -> NodeRuntimeIdentity {
        try createPrivateDirectory(at: runtimesDirectory.url)
        try createPrivateDirectory(at: downloadsDirectory.url)
        let staging = runtimesDirectory.url.appendingPathComponent(".staging-" + UUID().uuidString)
        try createPrivateDirectory(at: staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        let archiveURL = try await downloader.download(release, to: AbsolutePath(validating: staging.path)!)
        let rootPrefix = "node-v\(release.version.description)-\(configuration.platform.artifactComponent)"
        let inspector = TarballInspector()
        _ = try inspector.inspect(at: archiveURL, rootPrefix: rootPrefix)
        let extracted = staging.appendingPathComponent("runtime")
        try inspector.extract(at: archiveURL, to: extracted, rootPrefix: rootPrefix)
        let nodeURL = extracted.appendingPathComponent("bin/node")
        guard FileManager.default.fileExists(atPath: nodeURL.path),
              try isExecutableRegularFile(at: nodeURL) else {
            throw NodeSupport.error("node.archive_missing_binary", "The Node archive does not contain an executable bin/node.")
        }
        let abi = try await abiProvider.abi(nodeURL: nodeURL)
        guard !abi.isEmpty, abi.count <= 16, abi.allSatisfy(\.isNumber) else {
            throw NodeSupport.error("node.abi_invalid", "Node reported an invalid ABI identifier.")
        }
        try await signer.sign(nodeURL: nodeURL, stagingDirectory: AbsolutePath(validating: staging.path)!)
        let finalDirectory = runtimesDirectory.url.appendingPathComponent(directoryName(version: release.version, abi: abi, platform: configuration.platform))
        let identity = NodeRuntimeIdentity(id: runtimeID(version: release.version, abi: abi, sha256: release.sha256, platform: configuration.platform),
                                           version: release.version,
                                           abi: abi,
                                           os: configuration.platform.identityOS,
                                           arch: configuration.platform.architecture,
                                           downloadURL: release.downloadURL,
                                           sha256: release.sha256,
                                           signatureStatus: .adHocSigned,
                                           directory: AbsolutePath(validating: finalDirectory.path)!)
        if FileManager.default.fileExists(atPath: finalDirectory.path) {
            if let existing = try? JSONDecoder().decode(NodeRuntimeIdentity.self, from: Data(contentsOf: finalDirectory.appendingPathComponent("runtime.json"))),
               existing.id == identity.id {
                return existing
            }
            throw NodeSupport.error("node.runtime_identity_conflict", "A different Node runtime already occupies the version/ABI directory.")
        }
        let manifest = try JSONEncoder().encode(identity)
        try manifest.write(to: extracted.appendingPathComponent("runtime.json"), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: extracted.appendingPathComponent("runtime.json").path)
        try FileManager.default.moveItem(at: extracted, to: finalDirectory)
        return identity
    }

    private func validateRelease(_ release: NodeRelease) throws {
        let configuration = RegistryConfiguration(packumentURL: release.downloadURL,
                                                  allowedOrigins: self.configuration.allowedDownloadOrigins,
                                                  allowInsecureLoopback: self.configuration.allowInsecureLoopback)
        try RegistrySupport.validateURL(release.downloadURL, configuration: configuration)
        guard isSHA256Hex(release.sha256) else {
            throw NodeSupport.error("node.sha256_invalid", "The Node release does not contain a valid SHA-256 digest.")
        }
    }

    private func runtimeID(version: SemanticVersion, abi: String, sha256: String, platform: NodePlatform) -> NodeRuntimeID {
        NodeRuntimeID("node-\(version.description)-\(abi)-\(platform.identityOS)-\(platform.architecture)-\(sha256.prefix(12))")
    }

    private func directoryName(version: SemanticVersion, abi: String, platform: NodePlatform) -> String {
        "\(version.description)-\(abi)-\(platform.identityOS)-\(platform.architecture)"
    }

    private func isExecutableRegularFile(at url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey])
        return values.isRegularFile == true && values.isExecutable == true
    }

    private func isSHA256Hex(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    private func allocatedBytes(at url: URL) throws -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }

    private func createPrivateDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

extension NodeRelease {
    var cacheKey: String {
        [version.description, sha256, downloadURL.absoluteString].map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }
}

extension NodeRuntimeIdentity {
    public var cacheKeyValue: String {
        [version.description, abi, os, arch, sha256, downloadURL.absoluteString].map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }
}

struct LiveNodeArchiveDownloader: NodeArchiveDownloading {
    private let configuration: NodeRuntimeConfiguration
    private let session: URLSession

    init(configuration: NodeRuntimeConfiguration) {
        self.configuration = configuration
        let registryConfiguration = RegistryConfiguration(packumentURL: NodeReleaseIndexConfiguration.officialIndexURL,
                                                          allowedOrigins: configuration.allowedDownloadOrigins,
                                                          allowInsecureLoopback: configuration.allowInsecureLoopback,
                                                          requestTimeout: 60)
        session = RegistrySupport.makeSession(configuration: registryConfiguration)
    }

    func download(_ release: NodeRelease, to directory: AbsolutePath) async throws -> URL {
        let registryConfiguration = RegistryConfiguration(packumentURL: release.downloadURL,
                                                          allowedOrigins: configuration.allowedDownloadOrigins,
                                                          allowInsecureLoopback: configuration.allowInsecureLoopback)
        try RegistrySupport.validateURL(release.downloadURL, configuration: registryConfiguration)
        guard release.sha256.count == 64, release.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw NodeSupport.error("node.sha256_invalid", "The Node release SHA-256 is invalid.")
        }
        try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = directory.url.appendingPathComponent("node-archive")
        var lastError: Error = NodeSupport.error("node.download_failed", "The Node archive download failed.", retryable: true)
        for attempt in 0..<2 {
            let request = URLRequest(url: release.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData)
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    throw NodeSupport.error("node.download_http_error", "The Node archive endpoint returned HTTP \(status).", retryable: status >= 500)
                }
                if let responseURL = http.url { try RegistrySupport.validateURL(responseURL, configuration: registryConfiguration) }
                guard data.count <= configuration.maximumDownloadBytes else {
                    throw NodeSupport.error("node.download_too_large", "The Node archive exceeds the configured size limit.")
                }
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard digest == release.sha256 else {
                    throw NodeSupport.error("node.sha256_mismatch", "The Node archive SHA-256 does not match the official checksum manifest.")
                }
                try data.write(to: destination, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                return destination
            } catch {
                lastError = error
                let retryable = RegistrySupport.isRetryable(error)
                if attempt == 0, retryable {
                    try await Task.sleep(for: .milliseconds(500))
                    continue
                }
                throw error
            }
        }
        throw lastError
    }
}

struct LiveNodeCodeSigner: NodeCodeSigning {
    func sign(nodeURL: URL, stagingDirectory: AbsolutePath) async throws {
        let entitlements = stagingDirectory.url.appendingPathComponent("node.entitlements")
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "com.apple.security.cs.allow-jit": true,
            "com.apple.security.cs.disable-library-validation": true
        ],
                                                       format: .xml, options: 0)
        try plist.write(to: entitlements, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entitlements.path)
        let result = NodeProcessRunner.run(executable: "/usr/bin/codesign",
                                           arguments: ["--force", "--sign", "-", "--options", "runtime", "--timestamp=none",
                                                       "--entitlements", entitlements.path, nodeURL.path])
        guard result.status == 0 else {
            throw NodeSupport.error("node.signing_failed", "Ad-hoc Hardened Runtime signing failed for Node.")
        }
        let verified = NodeProcessRunner.run(executable: "/usr/bin/codesign",
                                             arguments: ["--verify", "--strict", "--verbose=2", nodeURL.path])
        guard verified.status == 0 else {
            throw NodeSupport.error("node.signing_verification_failed", "The ad-hoc Node signature did not verify.")
        }
    }
}

struct LiveNodeABIProvider: NodeABIProviding {
    func abi(nodeURL: URL) async throws -> String {
        let result = NodeProcessRunner.run(executable: nodeURL.path,
                                           arguments: ["-p", "process.versions.modules"],
                                           environment: ["PATH": "/usr/bin:/bin", "LANG": "C"])
        guard result.status == 0 else {
            throw NodeSupport.error("node.abi_probe_failed", "Node did not report its ABI successfully.")
        }
        let abi = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !abi.isEmpty, abi.count <= 16, abi.allSatisfy(\.isNumber) else {
            throw NodeSupport.error("node.abi_invalid", "Node reported an invalid ABI identifier.")
        }
        return abi
    }
}

enum NodeProcessRunner {
    static func run(executable: String, arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval = 20) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate() }
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, "")
        }
    }
}
