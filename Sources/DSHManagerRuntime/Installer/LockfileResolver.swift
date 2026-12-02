import DSHManagerCore
import Foundation

public struct LockfilePackage: Sendable, Hashable {
    public let path: String
    public let name: String
    public let version: SemanticVersion
    public let resolved: URL?
    public let integrity: String?
    public let isOptional: Bool
    public let hasInstallScript: Bool
    public let os: [String]?
    public let cpu: [String]?
    public let libc: [String]?
    public let isBundled: Bool

    public init(path: String,
                name: String,
                version: SemanticVersion,
                resolved: URL?,
                integrity: String?,
                isOptional: Bool,
                hasInstallScript: Bool,
                os: [String]?,
                cpu: [String]?,
                libc: [String]?,
                isBundled: Bool) {
        self.path = path
        self.name = name
        self.version = version
        self.resolved = resolved
        self.integrity = integrity
        self.isOptional = isOptional
        self.hasInstallScript = hasInstallScript
        self.os = os
        self.cpu = cpu
        self.libc = libc
        self.isBundled = isBundled
    }
}

public struct LockfileResolution: Sendable, Hashable {
    public let descriptor: LockfileDescriptor
    public let lockfileURL: URL
    public let packageJSONURL: URL
    public let packages: [LockfilePackage]
}

public struct LockfileResolver: Sendable {
    private let runner: NpmCommandRunner
    private let registryConfiguration: RegistryConfiguration
    private let clock: @Sendable () -> Date

    public init(runner: NpmCommandRunner = NpmCommandRunner(),
                registryConfiguration: RegistryConfiguration = .official,
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.runner = runner
        self.registryConfiguration = registryConfiguration
        self.clock = clock
    }

    public func resolve(candidate: RegistryCandidate,
                        node: NodeRuntimeIdentity,
                        workspace: NpmWorkspace,
                        npmCLI: URL) async throws -> LockfileResolution {
        try InstallerSupport.validateNode(node, candidate: candidate)
        let directory = workspace.root.appending("resolve")!
        try InstallerSupport.ensurePrivateDirectory(directory)
        let packageJSON = directory.url.appendingPathComponent("package.json")
        let manifest = InstallerPackageManifest(name: "dsh-manager-install",
                                                version: "0.0.0",
                                                isPrivate: true,
                                                dependencies: [candidate.packageName: candidate.version.description])
        try InstallerSupport.writePrivate(try JSONEncoder().encode(manifest), to: packageJSON)
        let npmVersionResult = try await runner.runChecked(workspace.command(node: node,
                                                                             npmCLI: npmCLI,
                                                                             arguments: ["--version"],
                                                                             workingDirectory: directory))
        guard let npmVersion = SemanticVersion(npmVersionResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw InstallerSupport.error("install.npm_version_invalid", "The bundled npm did not report a valid version.")
        }
        let registry = candidate.registry.packumentURL.deletingLastPathComponent()
        let arguments = [
            "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund",
            "--registry=" + registry.absoluteString,
            candidate.packageName + "@" + candidate.version.description
        ]
        _ = try await runner.runChecked(workspace.command(node: node,
                                                          npmCLI: npmCLI,
                                                          arguments: arguments,
                                                          workingDirectory: directory,
                                                          timeout: 600))
        let lockfileURL = directory.url.appendingPathComponent("package-lock.json")
        guard FileManager.default.fileExists(atPath: lockfileURL.path) else {
            throw InstallerSupport.error("install.lockfile_missing", "npm did not generate package-lock.json.")
        }
        let resolution = try validate(lockfileData: Data(contentsOf: lockfileURL),
                                      candidate: candidate,
                                      node: node,
                                      npmVersion: npmVersion,
                                      lockfileURL: lockfileURL,
                                      packageJSONURL: packageJSON,
                                      generatedAt: clock())
        return resolution
    }

    public func validate(lockfileData: Data,
                         candidate: RegistryCandidate,
                         node: NodeRuntimeIdentity,
                         npmVersion: SemanticVersion,
                         lockfileURL: URL,
                         packageJSONURL: URL,
                         generatedAt: Date = Date()) throws -> LockfileResolution {
        try InstallerSupport.validateNode(node, candidate: candidate)
        let decoded: NpmLockfile
        do {
            decoded = try JSONDecoder().decode(NpmLockfile.self, from: lockfileData)
        } catch {
            throw InstallerSupport.error("install.lockfile_invalid", "npm generated an invalid package-lock.json.")
        }
        guard decoded.lockfileVersion >= 2 else {
            throw InstallerSupport.error("install.lockfile_version_unsupported", "npm generated an unsupported lockfile version.")
        }
        var packages: [LockfilePackage] = []
        for (path, value) in decoded.packages.sorted(by: { $0.key < $1.key }) {
            guard !path.isEmpty else { continue }
            guard value.link != true else {
                throw InstallerSupport.error("install.lockfile_link_rejected", "The lockfile contains a local link instead of an immutable Registry package.")
            }
            let name = value.name ?? Self.packageName(from: path)
            guard let version = value.version.flatMap(SemanticVersion.init) else {
                throw InstallerSupport.error("install.lockfile_version_missing", "A lockfile package has no valid exact version.")
            }
            let resolved = try value.resolved.map { text -> URL in
                guard let url = URL(string: text) else {
                    throw InstallerSupport.error("install.lockfile_url_invalid", "A lockfile package has an invalid tarball URL.")
                }
                try RegistrySupport.validateURL(url, configuration: registryConfiguration)
                return url
            }
            if value.inBundle != true {
                guard let integrity = value.integrity, SHA512Integrity(parsing: integrity) != nil else {
                    throw InstallerSupport.error("install.lockfile_sri_missing", "A lockfile package is missing a valid SHA-512 SRI.")
                }
                guard resolved != nil else {
                    throw InstallerSupport.error("install.lockfile_tarball_missing", "A lockfile package is missing its immutable tarball URL.")
                }
            }
            let package = LockfilePackage(path: path,
                                          name: name,
                                          version: version,
                                          resolved: resolved,
                                          integrity: value.integrity,
                                          isOptional: value.optional ?? false,
                                          hasInstallScript: value.hasInstallScript ?? false,
                                          os: value.os,
                                          cpu: value.cpu,
                                          libc: value.libc,
                                          isBundled: value.inBundle ?? false)
            try validatePlatform(package, node: node)
            if Self.isFamilyPackage(name, family: candidate.packageName), package.version != candidate.version {
                throw InstallerSupport.error("install.family_version_mismatch", "A DSH family package does not match the exact top-level release version.")
            }
            packages.append(package)
        }
        guard let topLevel = packages.first(where: { $0.name == candidate.packageName && $0.path == "node_modules/" + candidate.packageName }) else {
            throw InstallerSupport.error("install.lockfile_root_missing", "The lockfile does not contain the exact top-level DSH package.")
        }
        guard topLevel.version == candidate.version,
              topLevel.resolved == candidate.registry.tarballURL,
              topLevel.integrity == candidate.registry.integrity else {
            throw InstallerSupport.error("install.lockfile_candidate_mismatch", "The lockfile DSH package does not match the resolved Registry candidate.")
        }
        if let declared = candidate.declaredFamilyVersion, declared != candidate.version {
            throw InstallerSupport.error("install.family_declaration_mismatch", "The candidate family declaration does not match its exact version.")
        }
        var dependencies = packages.map { package in
            LockfileDependency(name: package.name,
                               version: package.version,
                               integrity: package.integrity,
                               isOptional: package.isOptional)
        }
        dependencies.sort { left, right in
            if left.name == right.name { return left.version < right.version }
            return left.name < right.name
        }
        let descriptor = LockfileDescriptor(lockfileHash: InstallerSupport.sha256Hex(lockfileData),
                                            nodeVersion: node.version,
                                            nodeABI: node.abi,
                                            npmVersion: npmVersion,
                                            dependencies: dependencies,
                                            optionalDependencySetHash: InstallerSupport.optionalSetHash(packages),
                                            scriptSetHash: Self.provisionalScriptSetHash(packages),
                                            generatedAt: generatedAt)
        return LockfileResolution(descriptor: descriptor,
                                  lockfileURL: lockfileURL,
                                  packageJSONURL: packageJSONURL,
                                  packages: packages)
    }

    private func validatePlatform(_ package: LockfilePackage, node: NodeRuntimeIdentity) throws {
        let currentOS = InstallerSupport.normalizedOS(node.os)
        let osMatches = InstallerSupport.platformMatches(package.os, current: currentOS)
        let cpuMatches = InstallerSupport.platformMatches(package.cpu, current: node.arch)
        let libcMatches = InstallerSupport.platformMatches(package.libc, current: "")
        if !osMatches || !cpuMatches || !libcMatches {
            guard package.isOptional else {
                throw InstallerSupport.error("install.lockfile_platform_mismatch", "A required lockfile package is incompatible with the selected platform.")
            }
            return
        }
    }

    private static func packageName(from path: String) -> String {
        guard let range = path.range(of: "node_modules/", options: .backwards) else { return path }
        return String(path[range.upperBound...])
    }

    private static func isFamilyPackage(_ name: String, family: String) -> Bool {
        name == family || name.hasPrefix(family + "-")
    }

    private static func provisionalScriptSetHash(_ packages: [LockfilePackage]) -> String {
        let values = packages.filter(\.hasInstallScript).map { $0.path + "\0install" }.sorted().joined(separator: "\n")
        return InstallerSupport.sha256Hex(Data(values.utf8))
    }
}

struct InstallerPackageManifest: Encodable {
    let name: String
    let version: String
    let isPrivate: Bool
    let dependencies: [String: String]

    enum CodingKeys: String, CodingKey {
        case name, version, dependencies
        case isPrivate = "private"
    }
}

private struct NpmLockfile: Decodable {
    let lockfileVersion: Int
    let packages: [String: NpmLockPackage]

    enum CodingKeys: String, CodingKey {
        case lockfileVersion = "lockfileVersion"
        case packages
    }
}

private struct NpmLockPackage: Decodable {
    let name: String?
    let version: String?
    let resolved: String?
    let integrity: String?
    let optional: Bool?
    let hasInstallScript: Bool?
    let os: [String]?
    let cpu: [String]?
    let libc: [String]?
    let inBundle: Bool?
    let link: Bool?
}
