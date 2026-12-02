import CryptoKit
import DSHManagerCore
import Foundation

public struct UpgradeGuideReading: Sendable, Hashable {
    public let entries: [UpgradeGuideEntry]
    public let compatibility: CompatibilityReport
}

public struct UpgradeGuideReader: Sendable {
    private let inspector: TarballInspector
    private let maximumBytesPerFile: Int
    private let maximumTotalBytes: Int

    public init(inspector: TarballInspector = TarballInspector(),
                maximumBytesPerFile: Int = 1024 * 1024,
                maximumTotalBytes: Int = 4 * 1024 * 1024) {
        self.inspector = inspector
        self.maximumBytesPerFile = max(1, maximumBytesPerFile)
        self.maximumTotalBytes = max(1, maximumTotalBytes)
    }

    public func read(from tarballURL: URL, version: SemanticVersion, now: Date = Date()) throws -> UpgradeGuideReading {
        _ = try inspector.inspect(at: tarballURL, rootPrefix: "package")
        let readmePath = "package/docs/upgrade-guide/README.md"
        let versionPrefixes = ["package/docs/upgrade-guide/v\(version.description)/",
                               "package/docs/upgrade-guide/\(version.description)/"]
        guard let archive = dshArchiveReadNew() else {
            throw RegistrySupport.integrityError("upgrade_guide.archive_open_failed", "Could not open the verified tarball.")
        }
        defer { _ = dshArchiveReadFree(archive) }
        guard dshArchiveReadSupportFilterAll(archive) == DSH_ARCHIVE_OK,
              dshArchiveReadSupportFormatTar(archive) == DSH_ARCHIVE_OK,
              dshArchiveReadOpenFilename(archive, tarballURL.path, 1024 * 1024) == DSH_ARCHIVE_OK else {
            throw RegistrySupport.integrityError("upgrade_guide.archive_open_failed", "Could not read the verified tarball.")
        }

        var documents: [String: Data] = [:]
        var total = 0
        while true {
            var entry: OpaquePointer?
            let result = dshArchiveReadNextHeader(archive, &entry)
            if result == DSH_ARCHIVE_EOF { break }
            guard result == DSH_ARCHIVE_OK, let entry, let pathPointer = dshArchiveEntryPathname(entry) else {
                throw RegistrySupport.integrityError("upgrade_guide.archive_read_failed", "Could not enumerate upgrade guides.")
            }
            let path = String(cString: pathPointer)
            let isReadme = path == readmePath
            let isVersionGuide = path.hasSuffix(".md") && versionPrefixes.contains(where: { path.hasPrefix($0) })
            guard isReadme || isVersionGuide else { continue }
            guard documents[path] == nil else {
                throw RegistrySupport.integrityError("upgrade_guide.duplicate", "The tarball contains duplicate upgrade-guide documents.")
            }
            let declaredSize = dshArchiveEntrySize(entry)
            guard declaredSize >= 0, declaredSize <= maximumBytesPerFile else {
                throw RegistrySupport.integrityError("upgrade_guide.file_too_large", "An upgrade guide exceeds the read limit.")
            }
            var data = Data()
            data.reserveCapacity(Int(declaredSize))
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = buffer.withUnsafeMutableBytes { bytes in
                    dshArchiveReadData(archive, bytes.baseAddress, bytes.count)
                }
                if count == 0 { break }
                guard count > 0 else {
                    throw RegistrySupport.integrityError("upgrade_guide.archive_read_failed", "An upgrade guide could not be read.")
                }
                guard data.count + count <= maximumBytesPerFile else {
                    throw RegistrySupport.integrityError("upgrade_guide.file_too_large", "An upgrade guide exceeds the read limit.")
                }
                data.append(contentsOf: buffer.prefix(count))
            }
            total += data.count
            guard total <= maximumTotalBytes else {
                throw RegistrySupport.integrityError("upgrade_guide.total_too_large", "Upgrade guides exceed the aggregate read limit.")
            }
            documents[path] = data
        }

        return try buildReading(documents: documents, version: version, now: now)
    }

    public func readInstalled(at packageDirectory: AbsolutePath,
                              version: SemanticVersion,
                              now: Date = Date()) throws -> UpgradeGuideReading {
        let guideRoot = packageDirectory.url.appendingPathComponent("docs/upgrade-guide")
        guard FileManager.default.fileExists(atPath: guideRoot.path) else {
            throw RegistrySupport.integrityError("upgrade_guide.missing", "The installed DSH package does not contain the upgrade-guide README.")
        }
        let versionPrefixes = ["docs/upgrade-guide/v\(version.description)/", "docs/upgrade-guide/\(version.description)/"]
        var documents: [String: Data] = [:]
        var total = 0
        guard let enumerator = FileManager.default.enumerator(at: guideRoot, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw RegistrySupport.integrityError("upgrade_guide.read_failed", "The installed upgrade guides could not be enumerated.")
        }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true, url.pathExtension == "md" else { continue }
            let relative = url.standardizedFileURL.path.replacingOccurrences(of: packageDirectory.url.standardizedFileURL.path + "/", with: "")
            let isReadme = relative == "docs/upgrade-guide/README.md"
            let isVersionGuide = versionPrefixes.contains(where: { relative.hasPrefix($0) })
            guard isReadme || isVersionGuide else { continue }
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
            guard size > 0, size <= maximumBytesPerFile else {
                throw RegistrySupport.integrityError("upgrade_guide.file_too_large", "An installed upgrade guide exceeds the read limit.")
            }
            let data = try Data(contentsOf: url)
            total += data.count
            guard total <= maximumTotalBytes else {
                throw RegistrySupport.integrityError("upgrade_guide.total_too_large", "Installed upgrade guides exceed the aggregate read limit.")
            }
            documents["package/" + relative] = data
        }
        return try buildReading(documents: documents, version: version, now: now)
    }

    private func buildReading(documents: [String: Data],
                              version: SemanticVersion,
                              now: Date) throws -> UpgradeGuideReading {
        let readmePath = "package/docs/upgrade-guide/README.md"
        let versionPrefixes = ["package/docs/upgrade-guide/v\(version.description)/",
                               "package/docs/upgrade-guide/\(version.description)/"]
        guard documents[readmePath] != nil else {
            throw RegistrySupport.integrityError("upgrade_guide.missing", "The exact DSH package does not contain the upgrade-guide README.")
        }
        let hasVersionGuide = versionPrefixes.contains { prefix in documents.keys.contains { $0.hasPrefix(prefix) } }

        let entries = try documents.keys.sorted().map { path in
            let data = documents[path]!
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                throw RegistrySupport.integrityError("upgrade_guide.invalid_text", "An upgrade guide is not valid UTF-8 text.")
            }
            let source = String(path.dropFirst("package/".count))
            guard let relative = RelativePath(validating: source) else {
                throw RegistrySupport.integrityError("upgrade_guide.invalid_path", "An upgrade guide path is invalid.")
            }
            return UpgradeGuideEntry(title: title(for: text, fallback: relative.lastPathComponent),
                                     summary: summary(for: text),
                                     sourcePath: relative,
                                     contentHash: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                                     risk: risk(for: text))
        }
        let hasIrreversible = entries.contains { $0.risk == .irreversible }
        let requiresBackup = entries.contains { $0.risk == .backupRequired || $0.risk == .irreversible }
        var issues = entries.filter { $0.risk == .irreversible }.map { "Irreversible migration documented in \($0.sourcePath.rawValue); data rollback requires backup restoration." }
        if !hasVersionGuide {
            issues.append("No version-specific upgrade guide was published for \(version.description); review the general upgrade-guide README before activation.")
        }
        let compatibility = CompatibilityReport(isCompatible: true,
                                                requiresBackup: requiresBackup,
                                                hasIrreversibleMigrations: hasIrreversible,
                                                issues: issues,
                                                evaluatedAt: now)
        return UpgradeGuideReading(entries: entries, compatibility: compatibility)
    }

    private func title(for text: String, fallback: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let title = trimmed.drop(while: { $0 == "#" || $0.isWhitespace }).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return String(title.prefix(200)) }
            }
        }
        return fallback
    }

    private func summary(for text: String) -> String {
        let paragraphs = text.components(separatedBy: "\n\n")
        for paragraph in paragraphs {
            let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let collapsed = trimmed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return String(collapsed.prefix(500))
        }
        return "No summary was provided by the upstream upgrade guide."
    }

    private func risk(for text: String) -> UpgradeRisk {
        let normalized = text.lowercased()
        let irreversible = ["irreversible", "cannot be rolled back", "can not be rolled back", "不可逆", "无法回滚", "不可回滚"]
        let backup = ["backup required", "requires a backup", "must back up", "需要备份", "必须备份", "先备份"]
        if irreversible.contains(where: { normalized.contains($0) }) { return .irreversible }
        if backup.contains(where: { normalized.contains($0) }) { return .backupRequired }
        return .reviewRequired
    }
}

private extension RelativePath {
    var lastPathComponent: String { rawValue.split(separator: "/").last.map(String.init) ?? rawValue }
}
