import DSHManagerCore
import Foundation

public struct LifecycleScriptAuditor: Sendable {
    public static let lifecycleScriptNames = ["preinstall", "install", "postinstall"]

    public init() {}

    public func auditInstalledTree(prefix: AbsolutePath,
                                   resolution: LockfileResolution,
                                   node: NodeRuntimeIdentity,
                                   expectedScripts: [LifecycleScriptDescriptor]) throws -> [LifecycleScriptDescriptor] {
        let disclosed = try discloseInstalledTree(prefix: prefix, resolution: resolution, node: node)
        guard InstallerSupport.scriptSetHash(disclosed) == InstallerSupport.scriptSetHash(expectedScripts) else {
            throw InstallerSupport.error("install.script_set_changed", "The installed lifecycle script set differs from the disclosed set.")
        }
        return descriptorsByApproving(disclosed)
    }

    public func discloseInstalledTree(prefix: AbsolutePath,
                                      resolution: LockfileResolution,
                                      node: NodeRuntimeIdentity) throws -> [LifecycleScriptDescriptor] {
        var actual: [LifecycleScriptDescriptor] = []
        for package in resolution.packages {
            let packageDirectory = prefix.appending(relative: RelativePath(validating: package.path)!)
            let manifestURL = packageDirectory.url.appendingPathComponent("package.json")
            guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                if package.isOptional, !Self.isCompatible(package, node: node) { continue }
                continue
            }
            let manifest: InstallerPackageJSON
            do {
                manifest = try InstallerSupport.readJSON(InstallerPackageJSON.self, from: manifestURL)
            } catch {
                throw InstallerSupport.error("install.installed_package_manifest_invalid", "An installed package has an invalid package.json at \(manifestURL.path).")
            }
            guard manifest.name == package.name, manifest.version == package.version.description else {
                throw InstallerSupport.error("install.installed_package_mismatch", "An installed package identity does not match the lockfile.")
            }
            let scripts = Self.scripts(in: manifest)
            guard !scripts.isEmpty || !package.hasInstallScript else {
                throw InstallerSupport.error("install.script_flag_mismatch", "An installed package lost its declared install script.")
            }
            guard scripts.isEmpty || package.hasInstallScript else {
                throw InstallerSupport.error("install.script_undisclosed", "Installed package \(package.name) at \(package.path) contains an undisclosed install script.")
            }
            for name in Self.lifecycleScriptNames {
                guard let command = scripts[name], !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                actual.append(LifecycleScriptDescriptor(packageName: package.name,
                                                        scriptName: name,
                                                        entryFile: RelativePath("package.json")!,
                                                        command: command,
                                                        contentHash: InstallerSupport.sha256Hex(Data(command.utf8)),
                                                        auditDecision: .pendingConsent))
            }
        }
        try rejectUnknownScriptPackages(prefix: prefix, resolution: resolution)
        return actual.sorted { $0.packageName == $1.packageName ? $0.scriptName < $1.scriptName : $0.packageName < $1.packageName }
    }

    private func rejectUnknownScriptPackages(prefix: AbsolutePath, resolution: LockfileResolution) throws {
        let nodeModules = prefix.url.appendingPathComponent("node_modules")
        guard FileManager.default.fileExists(atPath: nodeModules.path),
              let enumerator = FileManager.default.enumerator(at: nodeModules, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        let knownPaths = Set(resolution.packages.map { package in
            package.path.hasPrefix("node_modules/") ? String(package.path.dropFirst("node_modules/".count)) : package.path
        })
        let rootPath = nodeModules.standardizedFileURL.path + "/"
        for case let url as URL in enumerator where url.lastPathComponent == "package.json" {
            let directory = url.deletingLastPathComponent().standardizedFileURL.path
            guard directory.hasPrefix(rootPath) else { continue }
            let relative = String(directory.dropFirst(rootPath.count))
            if knownPaths.contains(relative) { continue }
            let manifest: InstalledLifecycleManifest
            do {
                manifest = try InstallerSupport.readJSON(InstalledLifecycleManifest.self, from: url)
            } catch {
                throw InstallerSupport.error("install.unlisted_package_manifest_invalid", "An installed package outside the lockfile has an invalid package.json at \(url.path).")
            }
            guard Self.scripts(in: manifest.scripts).isEmpty else {
                throw InstallerSupport.error("install.script_undisclosed", "Installed package outside the lockfile at \(relative) contains a lifecycle script.")
            }
        }
    }

    public func descriptorsByApproving(_ scripts: [LifecycleScriptDescriptor]) -> [LifecycleScriptDescriptor] {
        scripts.map(\.recordingApproval)
    }

    private static func scripts(in manifest: InstallerPackageJSON) -> [String: String] {
        scripts(in: manifest.scripts)
    }

    private static func scripts(in scripts: [String: String]?) -> [String: String] {
        guard let scripts else { return [:] }
        return scripts.filter { lifecycleScriptNames.contains($0.key) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func isCompatible(_ package: LockfilePackage, node: NodeRuntimeIdentity) -> Bool {
        InstallerSupport.platformMatches(package.os, current: InstallerSupport.normalizedOS(node.os))
            && InstallerSupport.platformMatches(package.cpu, current: node.arch)
            && InstallerSupport.platformMatches(package.libc, current: "")
    }
}

struct InstalledLifecycleManifest: Decodable, Sendable {
    let scripts: [String: String]?
}

public struct InstallerPackageJSON: Decodable, Sendable, Hashable {
    public let name: String
    public let version: String
    public let scripts: [String: String]?
    public let bin: BinField?
    public let dependencies: [String: String]?

    public enum BinField: Sendable, Hashable, Decodable {
        case string(String)
        case dictionary([String: String])

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) {
                self = .string(value)
            } else {
                self = .dictionary(try container.decode([String: String].self))
            }
        }

        public var commands: [(name: String, path: String)] {
            switch self {
            case .string(let path):
                return [(name: nameFromPath(path), path: path)]
            case .dictionary(let values):
                return values.keys.sorted().map { (name: $0, path: values[$0]!) }
            }
        }

        private func nameFromPath(_ path: String) -> String {
            URL(fileURLWithPath: path).lastPathComponent
        }
    }
}
