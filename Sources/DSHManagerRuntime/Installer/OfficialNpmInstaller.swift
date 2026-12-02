import DSHManagerCore
import DSHManagerStorage
import Foundation

struct OfficialNpmInstaller: Sendable {
    private let root: AbsolutePath
    private let versions: VersionStore
    private let node: NodeRuntimeManager
    private let logs: LogStore
    private let runner = NpmCommandRunner()

    init(root: AbsolutePath, versions: VersionStore, node: NodeRuntimeManager, logs: LogStore) {
        self.root = root
        self.versions = versions
        self.node = node
        self.logs = logs
    }

    func prepare(_ candidate: RegistryCandidate) async throws -> InstalledVersion {
        let exact = candidate.version.description
        guard candidate.packageName == RegistryConfiguration.dshPackageName,
              candidate.registry.source == .official,
              AllowedHTTPOrigin(url: candidate.registry.tarballURL) == RegistryConfiguration.officialOrigin else {
            throw InstallerSupport.error("install.registry_mismatch", "The package is missing official npm Registry metadata.")
        }
        if let existing = try await versions.installed().first(where: { $0.id == exact }) {
            guard existing.release.registry.integrity == candidate.registry.integrity else {
                throw InstallerSupport.error("install.integrity_changed", "The installed version differs from its official npm integrity.")
            }
            try Self.validateInstalled(existing)
            return existing
        }

        let runtime: NodeRuntimeIdentity
        if let compatible = try await node.installedRuntimes().first(where: {
            NodeRange.satisfies(version: $0.version, range: candidate.engines.nodeRange)
                && $0.signatureStatus != .unverified
        }) {
            runtime = compatible
        } else {
            let release = try await node.selectNode(for: candidate.engines, policy: .latestCompatible)
            runtime = try await node.ensureInstalled(release)
        }
        try await node.validate(runtime, for: candidate.engines)

        let stage = root.appending("staging")!.appending(UUID().uuidString)!
        let workspace = try NpmWorkspace(root: stage, sharedCache: root.appending("npm-cache"))
        defer { try? FileManager.default.removeItem(at: stage.url) }
        let npmCLI = runtime.directory.url.appendingPathComponent("lib/node_modules/npm/bin/npm-cli.js")
        let command = try workspace.command(node: runtime, npmCLI: npmCLI,
                                            arguments: Self.npmArguments(for: candidate.version),
                                            workingDirectory: workspace.prefix, timeout: 900)
        let result = try await runner.run(command)
        if !result.succeeded {
            let details = result.stderr.isEmpty ? result.stdout : result.stderr
            await log(.error, String(details.prefix(4000)))
            throw InstallerSupport.error(result.timedOut ? "install.npm_timeout" : "install.npm_failed",
                                         "Official npm installation of DSH \(exact) failed. Check Logs.", retryable: true)
        }
        try Self.verifyLockfile(in: workspace.prefix, candidate: candidate)
        let relative = try Self.readCLI(in: workspace.prefix, candidate: candidate, legacyPrefix: false)
        let executable = workspace.prefix.appending(relative: relative)
        try await smoke(executable: executable, version: candidate.version, node: runtime, workspace: workspace)
        let installed = InstalledVersion(id: exact, release: candidate, node: runtime,
                                         directory: versions.versionsDirectory.appending(exact)!,
                                         cliRelativePath: relative, installedAt: Date())
        let published = try await versions.publish(installed, from: workspace.prefix)
        await log(.info, "Prepared official DSH \(exact) with Node \(runtime.version).")
        return published
    }

    static func npmArguments(for version: SemanticVersion) -> [String] {
        ["install", "--ignore-scripts", "--save-exact", "--omit=dev", "--include=optional",
         "--registry", "https://registry.npmjs.org", "\(RegistryConfiguration.dshPackageName)@\(version)"]
    }

    static func validateInstalled(_ version: InstalledVersion) throws {
        let relative = try readCLI(in: version.directory, candidate: version.release,
                                   legacyPrefix: version.cliRelativePath.rawValue.hasPrefix("prefix/"))
        guard relative == version.cliRelativePath, version.release.version.description == version.id,
              version.node.os == "macos", version.node.arch == "arm64", version.node.signatureStatus != .unverified,
              NodeRange.satisfies(version: version.node.version, range: version.release.engines.nodeRange),
              FileManager.default.isExecutableFile(atPath: version.nodeExecutable.rawValue) else {
            throw InstallerSupport.error("install.invalid_program", "The installed DSH program or its Node runtime failed verification.")
        }
    }

    private static func readCLI(in directory: AbsolutePath, candidate: RegistryCandidate, legacyPrefix: Bool) throws -> RelativePath {
        let prefix = (legacyPrefix ? "prefix/" : "") + "node_modules/@deepseek-ai/dsh"
        let package = directory.url.appendingPathComponent(prefix, isDirectory: true)
        let manifest = try InstallerSupport.readJSON(PackageManifest.self, from: package.appendingPathComponent("package.json"))
        guard manifest.name == candidate.packageName, manifest.version == candidate.version.description,
              let bin = manifest.bin.path, RelativePath(validating: bin) != nil,
              let relative = RelativePath(validating: prefix + "/" + bin) else {
            throw InstallerSupport.error("install.package_mismatch", "The installed DSH package does not match its exact npm version.")
        }
        let executable = directory.appending(relative: relative).url
        let file = executable.resolvingSymlinksInPath().standardizedFileURL
        let root = directory.url.resolvingSymlinksInPath().standardizedFileURL.path
        let value = try executable.resourceValues(forKeys: [.isRegularFileKey])
        guard file.path.hasPrefix(root + "/"), value.isRegularFile == true else {
            throw InstallerSupport.error("install.invalid_cli", "The official DSH CLI path is outside its install or is missing.")
        }
        return relative
    }

    private static func verifyLockfile(in prefix: AbsolutePath, candidate: RegistryCandidate) throws {
        let lockfile = try InstallerSupport.readJSON(PackageLock.self, from: prefix.url.appendingPathComponent("package-lock.json"))
        guard let dsh = lockfile.packages["node_modules/@deepseek-ai/dsh"],
              dsh.version == candidate.version.description,
              dsh.integrity == candidate.registry.integrity, dsh.resolved == candidate.registry.tarballURL.absoluteString else {
            throw InstallerSupport.error("install.integrity_mismatch", "The npm lockfile does not match the official DSH release.")
        }
    }

    private func smoke(executable: AbsolutePath, version: SemanticVersion, node: NodeRuntimeIdentity,
                       workspace: NpmWorkspace) async throws {
        let environment = ["PATH": node.directory.rawValue + "/bin:/usr/bin:/bin",
                           "HOME": workspace.home.rawValue, "TMPDIR": workspace.temporary.rawValue,
                           "DSH_HOME": workspace.home.rawValue + "/dsh", "DSH_AGENTS_HOME": workspace.home.rawValue + "/agents"]
        for argument in ["--version", "--help"] {
            let command = NpmCommand(executableURL: node.directory.url.appendingPathComponent("bin/node"),
                                     arguments: [executable.rawValue, argument], workingDirectory: workspace.home.url,
                                     environment: environment, outputDirectory: workspace.temporary.url, timeout: 30)
            let result = try await runner.run(command)
            guard result.succeeded, argument != "--version" || result.stdout.contains(version.description) else {
                await log(.error, String(result.stderr.prefix(3000)))
                throw InstallerSupport.error("install.cli_smoke_failed", "The official CLI verification failed for DSH \(version).")
            }
        }
    }

    private func log(_ level: LogLevel, _ message: String) async {
        guard !message.isEmpty else { return }
        await logs.append(LogEvent(id: LogEventID(UUID().uuidString), timestamp: Date(),
                                  instanceID: nil, generationID: nil, transactionID: nil,
                                  source: .installer, level: level, message: message, metadata: [:],
                                  redactionVersion: SecretRedactor.currentVersion))
    }
}

private struct PackageManifest: Decodable {
    let name: String
    let version: String
    let bin: Bin

    struct Bin: Decodable {
        let path: String?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let executable = try? value.decode(String.self) {
                path = executable
            } else {
                path = try value.decode([String: String].self)["dsh"]
            }
        }
    }
}

private struct PackageLock: Decodable {
    let packages: [String: Entry]

    struct Entry: Decodable {
        let version: String?
        let integrity: String?
        let resolved: String?
    }
}
