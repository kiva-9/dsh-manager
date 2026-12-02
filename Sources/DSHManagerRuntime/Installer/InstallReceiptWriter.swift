import CryptoKit
import DSHManagerCore
import DSHManagerStorage
import Darwin
import Foundation

public struct InstallNativeInventory: Sendable, Codable, Hashable {
    public let records: [NativeCodeSignatureRecord]
    public let inventoryHash: String
    public let auditedAt: Date

    public init(_ inventory: NativeCodeSignatureInventory) {
        records = inventory.records
        inventoryHash = inventory.inventoryHash
        auditedAt = inventory.auditedAt
    }
}

public struct InstallReceipt: Sendable, Codable, Hashable {
    public let schemaVersion: Int
    public let release: ResolvedRelease
    public let lockfile: LockfileDescriptor
    public let node: NodeRuntimeIdentity
    public let scripts: [LifecycleScriptDescriptor]
    public let nativeInventory: InstallNativeInventory
    public let cacheKey: InstallCacheKey
    public let cliRelativePath: RelativePath
    public let symlinks: [InstallSymlinkRecord]
    public let fileCount: Int
    public let prefixManifestHash: String
    public let createdAt: Date

    public init(schemaVersion: Int,
                release: ResolvedRelease,
                lockfile: LockfileDescriptor,
                node: NodeRuntimeIdentity,
                scripts: [LifecycleScriptDescriptor],
                nativeInventory: InstallNativeInventory,
                cacheKey: InstallCacheKey,
                cliRelativePath: RelativePath,
                symlinks: [InstallSymlinkRecord],
                fileCount: Int,
                prefixManifestHash: String,
                createdAt: Date) {
        self.schemaVersion = schemaVersion
        self.release = release
        self.lockfile = lockfile
        self.node = node
        self.scripts = scripts
        self.nativeInventory = nativeInventory
        self.cacheKey = cacheKey
        self.cliRelativePath = cliRelativePath
        self.symlinks = symlinks
        self.fileCount = fileCount
        self.prefixManifestHash = prefixManifestHash
        self.createdAt = createdAt
    }
}

public struct InstallReceiptWriter: Sendable {
    private let writer: AtomicFileWriter
    private let clock: @Sendable () -> Date

    public init(writer: AtomicFileWriter = AtomicFileWriter(),
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.writer = writer
        self.clock = clock
    }

    public func write(prepared: PreparedRelease,
                      node: NodeRuntimeIdentity,
                      resolution: LockfileResolution,
                      tree: InstalledTree,
                      nativeInventory: NativeCodeSignatureInventory,
                      stagingDirectory: AbsolutePath) async throws -> (receipt: InstallReceipt, resolvedRelease: ResolvedRelease) {
        let prefix = stagingDirectory.appending("prefix")!
        let files = try Self.enumerateRegularFiles(in: prefix)
        let prefixHash = try InstallerSupport.canonicalHash(PrefixPayload(files: files, symlinks: tree.symlinks))
        let manifestHash = try InstallerSupport.canonicalHash(StagedManifestPayload(prepared: prepared,
                                                                                     node: node,
                                                                                     cliRelativePath: tree.cliRelativePath,
                                                                                     prefixManifestHash: prefixHash,
                                                                                     nativeInventory: InstallNativeInventory(nativeInventory),
                                                                                     scripts: prepared.lifecycleScripts,
                                                                                     symlinks: tree.symlinks))
        let cacheKey = InstallerSupport.installKey(for: prepared)
        let resolved = ResolvedRelease(prepared: prepared,
                                       installKey: cacheKey,
                                       generationManifestHash: manifestHash)
        let receipt = InstallReceipt(schemaVersion: 1,
                                     release: resolved,
                                     lockfile: resolution.descriptor,
                                     node: node,
                                     scripts: prepared.lifecycleScripts,
                                     nativeInventory: InstallNativeInventory(nativeInventory),
                                     cacheKey: cacheKey,
                                     cliRelativePath: tree.cliRelativePath,
                                     symlinks: tree.symlinks,
                                     fileCount: files.count,
                                     prefixManifestHash: prefixHash,
                                     createdAt: clock())
        try await writer.writeAtomically(resolution.descriptor,
                                         to: stagingDirectory.url.appendingPathComponent("lockfile.json"),
                                         permissions: .privateFile)
        try await writer.writeAtomically(receipt.nativeInventory,
                                         to: stagingDirectory.url.appendingPathComponent("native-code-signatures.json"),
                                         permissions: .privateFile)
        try await writer.writeAtomically(receipt,
                                         to: stagingDirectory.url.appendingPathComponent("install-receipt.json"),
                                         permissions: .privateFile)
        try verify(receipt, stagingDirectory: stagingDirectory)
        return (receipt, resolved)
    }

    public func verify(_ receipt: InstallReceipt, stagingDirectory: AbsolutePath) throws {
        guard receipt.schemaVersion == 1,
              receipt.cacheKey == InstallerSupport.installKey(for: receipt.release.prepared),
              receipt.release.installKey == receipt.cacheKey,
              receipt.lockfile == receipt.release.prepared.lockfile,
              InstallerSupport.scriptSetHash(receipt.scripts) == receipt.release.prepared.lockfile.scriptSetHash else {
            throw InstallerSupport.error("install.receipt_invalid", "The install receipt identity is inconsistent.")
        }
        let lockfile = try InstallerSupport.readJSON(LockfileDescriptor.self,
                                                     from: stagingDirectory.url.appendingPathComponent("lockfile.json"))
        let nativeInventory = try InstallerSupport.readJSON(InstallNativeInventory.self,
                                                             from: stagingDirectory.url.appendingPathComponent("native-code-signatures.json"))
        guard lockfile == receipt.lockfile, nativeInventory == receipt.nativeInventory else {
            throw InstallerSupport.error("install.receipt_sidecar_mismatch", "The install receipt sidecars do not match the receipt.")
        }
        let prefix = stagingDirectory.appending("prefix")!
        let files = try Self.enumerateRegularFiles(in: prefix)
        let prefixHash = try InstallerSupport.canonicalHash(PrefixPayload(files: files, symlinks: receipt.symlinks))
        let manifestHash = try InstallerSupport.canonicalHash(StagedManifestPayload(prepared: receipt.release.prepared,
                                                                                     node: receipt.node,
                                                                                     cliRelativePath: receipt.cliRelativePath,
                                                                                     prefixManifestHash: prefixHash,
                                                                                     nativeInventory: receipt.nativeInventory,
                                                                                     scripts: receipt.scripts,
                                                                                     symlinks: receipt.symlinks))
        guard files.count == receipt.fileCount,
              prefixHash == receipt.prefixManifestHash,
              manifestHash == receipt.release.generationManifestHash else {
            throw InstallerSupport.error("install.receipt_tree_mismatch", "The staged install tree does not match its receipt.")
        }
    }

    public func read(from directory: AbsolutePath) throws -> InstallReceipt {
        let receipt = try InstallerSupport.readJSON(InstallReceipt.self,
                                                    from: directory.url.appendingPathComponent("install-receipt.json"))
        try verify(receipt, stagingDirectory: directory)
        return receipt
    }

    static func enumerateRegularFiles(in root: AbsolutePath) throws -> [GenerationFileEntry] {
        guard let enumerator = FileManager.default.enumerator(at: root.url,
                                                               includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw InstallerSupport.error("install.tree_enumeration_failed", "The staged install tree could not be enumerated.")
        }
        var entries: [GenerationFileEntry] = []
        let rootPath = root.url.standardizedFileURL.path
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            guard values.isRegularFile == true else { continue }
            let relative = url.standardizedFileURL.path.replacingOccurrences(of: rootPath + "/", with: "")
            guard let path = RelativePath(validating: relative) else {
                throw InstallerSupport.error("install.tree_path_invalid", "The staged install tree contains an invalid path.")
            }
            var status = stat()
            guard lstat(url.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
                throw InstallerSupport.error("install.tree_file_invalid", "The staged install tree contains an unsafe file.")
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while true {
                let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                hash.update(data: chunk)
            }
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            entries.append(GenerationFileEntry(path: path,
                                               sha256: digest,
                                               size: Int64(status.st_size),
                                               mode: UInt16(status.st_mode & 0o777)))
        }
        return entries.sorted { $0.path.rawValue < $1.path.rawValue }
    }

    private struct PrefixPayload: Codable {
        let files: [GenerationFileEntry]
        let symlinks: [InstallSymlinkRecord]
    }

    private struct StagedManifestPayload: Codable {
        let prepared: PreparedRelease
        let node: NodeRuntimeIdentity
        let cliRelativePath: RelativePath
        let prefixManifestHash: String
        let nativeInventory: InstallNativeInventory
        let scripts: [LifecycleScriptDescriptor]
        let symlinks: [InstallSymlinkRecord]
    }
}
