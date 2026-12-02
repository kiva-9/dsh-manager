import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class InstallerTemporaryRoot {
    let url: URL
    var path: AbsolutePath { AbsolutePath(validating: url.path)! }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-ws04-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

enum InstallerFixtures {
    static func node(in root: InstallerTemporaryRoot, script: String? = nil) throws -> NodeRuntimeIdentity {
        let directory = root.url.appendingPathComponent("node")
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let executable = bin.appendingPathComponent("node")
        try writeExecutable(script ?? "#!/bin/sh\nexit 0\n", to: executable)
        return NodeRuntimeIdentity(id: NodeRuntimeID("node-fixture"),
                                   version: SemanticVersion(major: 22, minor: 1, patch: 0),
                                   abi: "127",
                                   os: "macos",
                                   arch: "arm64",
                                   downloadURL: URL(string: "https://nodejs.org/dist/fixture/node.tar.gz")!,
                                   sha256: String(repeating: "a", count: 64),
                                   signatureStatus: .adHocSigned,
                                   directory: AbsolutePath(validating: directory.path)!)
    }

    static func candidate(version: SemanticVersion = SemanticVersion(major: 1, minor: 2, patch: 3),
                          tarballURL: URL? = nil,
                          integrity: String? = nil,
                          channel: SourceChannel? = nil) throws -> RegistryCandidate {
        let url = tarballURL ?? URL(string: "https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-\(version.description).tgz")!
        let sri = integrity ?? RegistryPackumentFactory.integrity(Data("dsh-\(version.description)".utf8))
        return RegistryCandidate(packageName: RegistryConfiguration.dshPackageName,
                                 channel: channel ?? .exact(version),
                                 version: version,
                                 registry: RegistryProvenance(packumentURL: RegistryConfiguration.officialPackumentURL,
                                                               tarballURL: url,
                                                               integrity: sri,
                                                               shasum: "",
                                                               fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                                               source: .official),
                                 engines: EngineRequirements(nodeRange: ">=20"),
                                 platform: PlatformRequirements(os: "darwin", architectures: ["arm64"]),
                                 declaredFamilyVersion: version,
                                 resolvedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    static func package(_ candidate: RegistryCandidate,
                        path: String = "node_modules/@deepseek-ai/dsh",
                        hasInstallScript: Bool = false,
                        optional: Bool = false,
                        os: [String]? = nil,
                        cpu: [String]? = nil) -> LockfilePackage {
        LockfilePackage(path: path,
                        name: path.components(separatedBy: "node_modules/").last ?? path,
                        version: candidate.version,
                        resolved: candidate.registry.tarballURL,
                        integrity: candidate.registry.integrity,
                        isOptional: optional,
                        hasInstallScript: hasInstallScript,
                        os: os,
                        cpu: cpu,
                        libc: nil,
                        isBundled: false)
    }

    static func resolution(candidate: RegistryCandidate,
                           packages: [LockfilePackage],
                           npmVersion: SemanticVersion = SemanticVersion(major: 10, minor: 0, patch: 0),
                           directory: URL) -> LockfileResolution {
        let descriptor = LockfileDescriptor(lockfileHash: String(repeating: "b", count: 64),
                                            nodeVersion: SemanticVersion(major: 22, minor: 1, patch: 0),
                                            nodeABI: "127",
                                            npmVersion: npmVersion,
                                            dependencies: packages.map {
                                                LockfileDependency(name: $0.name, version: $0.version, integrity: $0.integrity, isOptional: $0.isOptional)
                                            },
                                            optionalDependencySetHash: InstallerSupport.optionalSetHash(packages),
                                            scriptSetHash: InstallerSupport.scriptSetHash([]),
                                            generatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        return LockfileResolution(descriptor: descriptor,
                                  lockfileURL: directory.appendingPathComponent("package-lock.json"),
                                  packageJSONURL: directory.appendingPathComponent("package.json"),
                                  packages: packages)
    }

    static func prepared(candidate: RegistryCandidate,
                         resolution: LockfileResolution,
                         scripts: [LifecycleScriptDescriptor] = []) -> PreparedRelease {
        let descriptor = LockfileDescriptor(lockfileHash: resolution.descriptor.lockfileHash,
                                            nodeVersion: resolution.descriptor.nodeVersion,
                                            nodeABI: resolution.descriptor.nodeABI,
                                            npmVersion: resolution.descriptor.npmVersion,
                                            dependencies: resolution.descriptor.dependencies,
                                            optionalDependencySetHash: resolution.descriptor.optionalDependencySetHash,
                                            scriptSetHash: InstallerSupport.scriptSetHash(scripts),
                                            generatedAt: resolution.descriptor.generatedAt)
        return PreparedRelease(candidate: candidate,
                               lockfile: descriptor,
                               familyVersion: candidate.version,
                               optionalDependencySetHash: descriptor.optionalDependencySetHash,
                               lifecycleScripts: scripts,
                               upgradeGuideEntries: [],
                               compatibility: CompatibilityReport(isCompatible: true,
                                                                   requiresBackup: false,
                                                                   hasIrreversibleMigrations: false,
                                                                   issues: [],
                                                                   evaluatedAt: Date(timeIntervalSince1970: 1_800_000_000)),
                               preparedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    static func dataGeneration(in root: InstallerTemporaryRoot) -> DataGeneration {
        let directory = root.url.appendingPathComponent("data-generation")
        return DataGeneration(id: DataGenerationID("data-fixture"),
                              instanceID: InstanceID("instance-fixture"),
                              parentID: nil,
                              directory: AbsolutePath(validating: directory.path)!,
                              dshHome: AbsolutePath(validating: directory.appendingPathComponent("dsh-home").path)!,
                              agentsHome: AbsolutePath(validating: directory.appendingPathComponent("agents-home").path)!,
                              manifestHash: String(repeating: "c", count: 64),
                              state: .verified,
                              createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    static func writeExecutable(_ contents: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    static func makeStaged(in root: InstallerTemporaryRoot,
                           prepared: PreparedRelease,
                           node: NodeRuntimeIdentity,
                           resolution: LockfileResolution) async throws -> StagedInstall {
        let staging = AbsolutePath(validating: root.url.appendingPathComponent("staged").path)!
        let prefix = staging.appending("prefix")!
        try InstallerSupport.ensurePrivateDirectory(prefix)
        let file = prefix.url.appendingPathComponent("fixture.txt")
        try Data("fixture".utf8).write(to: file)
        let dshDirectory = prefix.appending(relative: RelativePath("node_modules/@deepseek-ai/dsh")!)
        try InstallerSupport.ensurePrivateDirectory(dshDirectory)
        let cliRelative = RelativePath("node_modules/@deepseek-ai/dsh/bin/dsh.js")!
        let cliURL = prefix.url.appendingPathComponent(cliRelative.rawValue)
        try writeExecutable("#!/bin/sh\nexit 0\n", to: cliURL)
        let tree = InstalledTree(prefix: prefix,
                                 dshPackageDirectory: dshDirectory,
                                 cliRelativePath: cliRelative,
                                 cliExecutableURL: cliURL,
                                 symlinks: [])
        let native = try NativeCodeSignatureAuditor.capture(root: prefix)
        let writer = InstallReceiptWriter(clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        let written = try await writer.write(prepared: prepared,
                                             node: node,
                                             resolution: resolution,
                                             tree: tree,
                                             nativeInventory: native,
                                             stagingDirectory: staging)
        return StagedInstall(resolvedRelease: written.resolvedRelease,
                             lockfile: resolution.descriptor,
                             scriptAudit: prepared.lifecycleScripts,
                             stagingDirectory: staging,
                             cacheKey: written.resolvedRelease.installKey,
                             preparedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }
}

func installerCode(_ error: Error) -> String? {
    (error as? any DomainError)?.code
}
