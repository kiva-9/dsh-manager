import DSHManagerCore
import Foundation

public struct InstallSymlinkRecord: Sendable, Codable, Hashable {
    public let path: RelativePath
    public let target: String
}

public struct InstalledTree: Sendable, Hashable {
    public let prefix: AbsolutePath
    public let dshPackageDirectory: AbsolutePath
    public let cliRelativePath: RelativePath
    public let cliExecutableURL: URL
    public let symlinks: [InstallSymlinkRecord]
}

public struct NpmCiInstaller: Sendable {
    private let runner: NpmCommandRunner

    public init(runner: NpmCommandRunner = NpmCommandRunner()) {
        self.runner = runner
    }

    public func install(prepared: PreparedRelease,
                        resolution: LockfileResolution,
                        node: NodeRuntimeIdentity,
                        workspace: NpmWorkspace,
                        npmCLI: URL,
                         registryURL: URL) async throws -> InstalledTree {
        try InstallerSupport.writePrivate(Data(contentsOf: resolution.packageJSONURL), to: workspace.prefix.url.appendingPathComponent("package.json"))
        try InstallerSupport.writePrivate(Data(contentsOf: resolution.lockfileURL), to: workspace.prefix.url.appendingPathComponent("package-lock.json"))
        _ = try await runner.runChecked(workspace.command(node: node,
                                                          npmCLI: npmCLI,
                                                          arguments: ["ci", "--ignore-scripts", "--no-audit", "--no-fund", "--loglevel=error", "--registry=" + registryURL.absoluteString],
                                                          workingDirectory: workspace.prefix,
                                                          timeout: 900))
        let tree = try validateInstalledTree(prepared: prepared,
                                             resolution: resolution,
                                             node: node,
                                             prefix: workspace.prefix)
        return tree
    }

    public func validateInstalledTree(prepared: PreparedRelease,
                                      resolution: LockfileResolution,
                                      node: NodeRuntimeIdentity,
                                      prefix: AbsolutePath) throws -> InstalledTree {
        let projectURL = prefix.url.appendingPathComponent("package.json")
        guard FileManager.default.fileExists(atPath: projectURL.path) else {
            throw InstallerSupport.error("install.npm_tree_missing", "npm ci did not produce the project manifest.")
        }
        let project: InstallerPackageJSON
        do {
            project = try InstallerSupport.readJSON(InstallerPackageJSON.self, from: projectURL)
        } catch {
            throw InstallerSupport.error("install.npm_tree_project_manifest_invalid", "npm produced an invalid project package.json at \(projectURL.path).")
        }
        guard let dependencyRange = project.dependencies?[prepared.candidate.packageName],
              NodeRange.satisfies(version: prepared.candidate.version, range: dependencyRange) else {
            throw InstallerSupport.error("install.npm_tree_root_mismatch", "npm ci did not install a dependency range that resolves to the exact DSH candidate.")
        }
        guard let dshPackage = resolution.packages.first(where: {
            $0.name == prepared.candidate.packageName && $0.path == "node_modules/" + prepared.candidate.packageName
        }) else {
            throw InstallerSupport.error("install.npm_tree_dsh_missing", "The lockfile has no top-level DSH package.")
        }
        guard let dshRelative = RelativePath(validating: dshPackage.path) else {
            throw InstallerSupport.error("install.npm_tree_path_invalid", "The DSH package path is invalid.")
        }
        let dshDirectory = prefix.appending(relative: dshRelative)
        let dshManifestURL = dshDirectory.url.appendingPathComponent("package.json")
        guard FileManager.default.fileExists(atPath: dshManifestURL.path) else {
            throw InstallerSupport.error("install.npm_tree_dsh_missing", "npm ci did not install the DSH package.")
        }
        let dshManifest: InstallerPackageJSON
        do {
            dshManifest = try InstallerSupport.readJSON(InstallerPackageJSON.self, from: dshManifestURL)
        } catch {
            throw InstallerSupport.error("install.npm_tree_dsh_manifest_invalid", "npm produced an invalid DSH package.json at \(dshManifestURL.path).")
        }
        guard dshManifest.name == prepared.candidate.packageName,
              dshManifest.version == prepared.candidate.version.description else {
            throw InstallerSupport.error("install.npm_tree_version_mismatch", "The installed DSH package identity is incorrect.")
        }
        guard let bin = dshManifest.bin, !bin.commands.isEmpty else {
            throw InstallerSupport.error("install.npm_tree_bin_missing", "The installed DSH package does not declare a CLI binary.")
        }
        let command = bin.commands.first(where: { $0.name == "dsh" }) ?? bin.commands[0]
        guard let binRelative = RelativePath(validating: command.path),
              let cliRelative = RelativePath(validating: dshRelative.rawValue + "/" + binRelative.rawValue) else {
            throw InstallerSupport.error("install.npm_tree_path_invalid", "The DSH CLI path is invalid.")
        }
        let cliURL = prefix.url.appendingPathComponent(cliRelative.rawValue)
        guard FileManager.default.fileExists(atPath: cliURL.path),
              FileManager.default.isExecutableFile(atPath: cliURL.path) else {
            throw InstallerSupport.error("install.npm_tree_cli_missing", "The installed DSH CLI is missing or not executable.")
        }
        let binLink = prefix.url.appendingPathComponent("node_modules/.bin/" + command.name)
        guard FileManager.default.fileExists(atPath: binLink.path) else {
            throw InstallerSupport.error("install.npm_tree_bin_link_missing", "npm ci did not create the DSH CLI bin link.")
        }
        for package in resolution.packages where !package.isBundled && Self.isCompatible(package, node: node) {
            guard let relative = RelativePath(validating: package.path) else {
                throw InstallerSupport.error("install.npm_tree_path_invalid", "A lockfile package path is invalid.")
            }
            let directory = prefix.appending(relative: relative)
            let manifestURL = directory.url.appendingPathComponent("package.json")
            guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                guard package.isOptional else {
                    throw InstallerSupport.error("install.npm_tree_package_missing", "npm ci omitted a required lockfile package.")
                }
                continue
            }
            let manifest: InstallerPackageJSON
            do {
                manifest = try InstallerSupport.readJSON(InstallerPackageJSON.self, from: manifestURL)
            } catch {
                throw InstallerSupport.error("install.npm_tree_package_manifest_invalid", "npm produced an invalid package.json at \(manifestURL.path).")
            }
            guard manifest.name == package.name, manifest.version == package.version.description else {
                throw InstallerSupport.error("install.npm_tree_package_mismatch", "An installed dependency does not match the lockfile.")
            }
        }
        let symlinks = try validateSymlinks(in: prefix)
        return InstalledTree(prefix: prefix,
                             dshPackageDirectory: dshDirectory,
                             cliRelativePath: cliRelative,
                             cliExecutableURL: cliURL,
                             symlinks: symlinks)
    }

    private func validateSymlinks(in prefix: AbsolutePath) throws -> [InstallSymlinkRecord] {
        guard let enumerator = FileManager.default.enumerator(at: prefix.url,
                                                               includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            throw InstallerSupport.error("install.npm_tree_enumeration_failed", "The npm install tree could not be enumerated.")
        }
        let root = prefix.url.standardizedFileURL.path
        var records: [InstallSymlinkRecord] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink == true else { continue }
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            let resolved = url.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL.resolvingSymlinksInPath().path
            guard resolved == root || resolved.hasPrefix(root + "/") else {
                throw InstallerSupport.error("install.npm_tree_symlink_escape", "The npm install tree contains a symlink escaping its prefix.")
            }
            let relative = url.standardizedFileURL.path.replacingOccurrences(of: root + "/", with: "")
            guard let path = RelativePath(validating: relative) else {
                throw InstallerSupport.error("install.npm_tree_path_invalid", "The npm install tree contains an invalid symlink path.")
            }
            records.append(InstallSymlinkRecord(path: path, target: target))
        }
        return records.sorted { $0.path.rawValue < $1.path.rawValue }
    }

    private static func isCompatible(_ package: LockfilePackage, node: NodeRuntimeIdentity) -> Bool {
        InstallerSupport.platformMatches(package.os, current: InstallerSupport.normalizedOS(node.os))
            && InstallerSupport.platformMatches(package.cpu, current: node.arch)
            && InstallerSupport.platformMatches(package.libc, current: "")
    }
}
