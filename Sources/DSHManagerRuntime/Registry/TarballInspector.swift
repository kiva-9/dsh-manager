import DSHManagerCore
import Darwin
import Foundation

internal let DSH_ARCHIVE_OK: Int32 = 0
internal let DSH_ARCHIVE_EOF: Int32 = 1
internal let DSH_ARCHIVE_EXTRACT_NO_OVERWRITE: Int32 = 0x0008
internal let DSH_ARCHIVE_EXTRACT_PERM: Int32 = 0x0002
internal let DSH_ARCHIVE_EXTRACT_SECURE_SYMLINKS: Int32 = 0x0800
internal let DSH_ARCHIVE_EXTRACT_SECURE_NODOTDOT: Int32 = 0x1000
internal let DSH_ARCHIVE_EXTRACT_NO_DEVICES: Int32 = 0x0200

@_silgen_name("archive_read_new")
internal func dshArchiveReadNew() -> OpaquePointer?
@_silgen_name("archive_read_free")
internal func dshArchiveReadFree(_ archive: OpaquePointer?) -> Int32
@_silgen_name("archive_read_support_filter_all")
internal func dshArchiveReadSupportFilterAll(_ archive: OpaquePointer?) -> Int32
@_silgen_name("archive_read_support_format_tar")
internal func dshArchiveReadSupportFormatTar(_ archive: OpaquePointer?) -> Int32
@_silgen_name("archive_read_open_filename")
internal func dshArchiveReadOpenFilename(_ archive: OpaquePointer?, _ filename: UnsafePointer<CChar>, _ blockSize: Int) -> Int32
@_silgen_name("archive_read_next_header")
internal func dshArchiveReadNextHeader(_ archive: OpaquePointer?, _ entry: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("archive_read_extract")
internal func dshArchiveReadExtract(_ archive: OpaquePointer?, _ entry: OpaquePointer?, _ flags: Int32) -> Int32
@_silgen_name("archive_read_data")
internal func dshArchiveReadData(_ archive: OpaquePointer?, _ buffer: UnsafeMutableRawPointer?, _ size: Int) -> Int
@_silgen_name("archive_entry_pathname")
internal func dshArchiveEntryPathname(_ entry: OpaquePointer?) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_hardlink")
internal func dshArchiveEntryHardlink(_ entry: OpaquePointer?) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_symlink")
internal func dshArchiveEntrySymlink(_ entry: OpaquePointer?) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_filetype")
internal func dshArchiveEntryFiletype(_ entry: OpaquePointer?) -> UInt32
@_silgen_name("archive_entry_mode")
internal func dshArchiveEntryMode(_ entry: OpaquePointer?) -> UInt32
@_silgen_name("archive_entry_size")
internal func dshArchiveEntrySize(_ entry: OpaquePointer?) -> Int64
@_silgen_name("archive_entry_set_pathname")
internal func dshArchiveEntrySetPathname(_ entry: OpaquePointer?, _ pathname: UnsafePointer<CChar>) -> Int32
@_silgen_name("archive_entry_set_hardlink")
internal func dshArchiveEntrySetHardlink(_ entry: OpaquePointer?, _ hardlink: UnsafePointer<CChar>) -> Int32
@_silgen_name("archive_error_string")
internal func dshArchiveErrorString(_ archive: OpaquePointer?) -> UnsafePointer<CChar>?

public enum ArchiveEntryKind: String, Sendable, Codable, Hashable {
    case regular
    case directory
    case symlink
    case hardlink
}

public struct ArchiveEntryDescriptor: Sendable, Codable, Hashable {
    public let path: RelativePath
    public let kind: ArchiveEntryKind
    public let size: UInt64
    public let permissions: UInt32
    public let linkTarget: String?
}

public struct TarballInspectionReport: Sendable, Hashable {
    public let entries: [ArchiveEntryDescriptor]
    public let rootPrefix: String
    public let totalUncompressedBytes: UInt64
}

public struct TarballInspectionLimits: Sendable, Hashable {
    public let maximumArchiveBytes: UInt64
    public let maximumEntries: Int
    public let maximumFileBytes: UInt64
    public let maximumTotalBytes: UInt64
    public let maximumLinks: Int

    public init(maximumArchiveBytes: UInt64 = 512 * 1024 * 1024,
                maximumEntries: Int = 100_000,
                maximumFileBytes: UInt64 = 512 * 1024 * 1024,
                maximumTotalBytes: UInt64 = 2 * 1024 * 1024 * 1024,
                maximumLinks: Int = 10_000) {
        self.maximumArchiveBytes = maximumArchiveBytes
        self.maximumEntries = maximumEntries
        self.maximumFileBytes = maximumFileBytes
        self.maximumTotalBytes = maximumTotalBytes
        self.maximumLinks = maximumLinks
    }
}

public struct TarballInspector: Sendable {
    private let limits: TarballInspectionLimits

    public init(limits: TarballInspectionLimits = TarballInspectionLimits()) {
        self.limits = limits
    }

    public func inspect(at url: URL, rootPrefix: String = "package") throws -> TarballInspectionReport {
        try validateRootPrefix(rootPrefix)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.uint64Value <= limits.maximumArchiveBytes else {
            throw inspectionError("archive.invalid_file", "The archive is not a regular file within the size limit.")
        }
        let archive = try openArchive(at: url)
        defer { _ = dshArchiveReadFree(archive) }

        var entries: [ArchiveEntryDescriptor] = []
        var seen = Set<String>()
        var total: UInt64 = 0
        var links = 0
        while true {
            var entry: OpaquePointer?
            let result = dshArchiveReadNextHeader(archive, &entry)
            if result == DSH_ARCHIVE_EOF { break }
            guard result == DSH_ARCHIVE_OK, let entry else { throw archiveFailure(archive, code: "archive.read_failed") }
            let descriptor = try validateEntry(entry, rootPrefix: rootPrefix)
            guard seen.insert(descriptor.path.rawValue).inserted else {
                throw inspectionError("archive.duplicate_entry", "The archive contains duplicate path \(descriptor.path.rawValue).")
            }
            guard entries.count < limits.maximumEntries else {
                throw inspectionError("archive.too_many_entries", "The archive exceeds the entry-count limit.")
            }
            if descriptor.kind == .symlink || descriptor.kind == .hardlink {
                links += 1
                guard links <= limits.maximumLinks else {
                    throw inspectionError("archive.too_many_links", "The archive exceeds the link-count limit.")
                }
            }
            let (newTotal, overflow) = total.addingReportingOverflow(descriptor.size)
            guard !overflow else {
                throw inspectionError("archive.expansion_limit", "The archive uncompressed-size total overflows.")
            }
            total = newTotal
            guard descriptor.size <= limits.maximumFileBytes, total <= limits.maximumTotalBytes else {
                throw inspectionError("archive.expansion_limit", "The archive exceeds the uncompressed-size limit.")
            }
            entries.append(descriptor)
        }
        guard !entries.isEmpty else {
            throw inspectionError("archive.empty", "The archive contains no entries.")
        }
        return TarballInspectionReport(entries: entries, rootPrefix: rootPrefix, totalUncompressedBytes: total)
    }

    /// Extracts a Node distribution after a complete preflight. DSH package tarballs must not use this as an install tree.
    public func extract(at url: URL, to destination: URL, rootPrefix: String) throws {
        let report = try inspect(at: url, rootPrefix: rootPrefix)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw inspectionError("archive.destination_exists", "The extraction destination already exists.")
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            var canonical = destination
            if let resolved = realpath(destination.path, nil) {
                canonical = URL(fileURLWithPath: String(cString: resolved))
                free(resolved)
            }
            let destination = canonical.standardizedFileURL
            let archive = try openArchive(at: url)
            defer { _ = dshArchiveReadFree(archive) }
            let expected = Dictionary(uniqueKeysWithValues: report.entries.map { ($0.path.rawValue, $0) })
            for descriptor in report.entries {
                var parent = destination
                let components = descriptor.path.rawValue.split(separator: "/").dropFirst().dropLast()
                for component in components {
                    parent.appendPathComponent(String(component))
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                }
                if descriptor.kind == .directory {
                    let directory = destination.appendingPathComponent(descriptor.path.rawValue.split(separator: "/").dropFirst().joined(separator: "/"))
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try FileManager.default.setAttributes([.posixPermissions: Int(descriptor.permissions)], ofItemAtPath: directory.path)
                }
            }
            let flags: Int32 = DSH_ARCHIVE_EXTRACT_NO_OVERWRITE | DSH_ARCHIVE_EXTRACT_PERM | DSH_ARCHIVE_EXTRACT_SECURE_SYMLINKS | DSH_ARCHIVE_EXTRACT_SECURE_NODOTDOT |
                DSH_ARCHIVE_EXTRACT_NO_DEVICES
            while true {
                var entry: OpaquePointer?
                let result = dshArchiveReadNextHeader(archive, &entry)
                if result == DSH_ARCHIVE_EOF { break }
                guard result == DSH_ARCHIVE_OK, let entry else { throw archiveFailure(archive, code: "archive.read_failed") }
                let descriptor = try validateEntry(entry, rootPrefix: rootPrefix)
                guard expected[descriptor.path.rawValue] == descriptor else {
                    throw inspectionError("archive.changed_during_extraction", "The archive changed after preflight.")
                }
                if descriptor.kind == .directory { continue }
                let stripped = descriptor.path.rawValue.split(separator: "/").dropFirst().joined(separator: "/")
                let extractedPath = stripped.isEmpty ? destination : destination.appendingPathComponent(stripped)
                _ = dshArchiveEntrySetPathname(entry, extractedPath.path)
                if let hardlink = descriptor.linkTarget, descriptor.kind == .hardlink {
                    let strippedHardlink = hardlink.split(separator: "/").dropFirst().joined(separator: "/")
                    _ = dshArchiveEntrySetHardlink(entry, destination.appendingPathComponent(strippedHardlink).path)
                }
                let extracted = dshArchiveReadExtract(archive, entry, flags)
                guard extracted == DSH_ARCHIVE_OK else { throw archiveFailure(archive, code: "archive.extract_failed") }
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private func openArchive(at url: URL) throws -> OpaquePointer {
        guard let archive = dshArchiveReadNew() else {
            throw inspectionError("archive.initialization_failed", "libarchive could not be initialized.")
        }
        var success = false
        defer { if !success { _ = dshArchiveReadFree(archive) } }
        guard dshArchiveReadSupportFilterAll(archive) == DSH_ARCHIVE_OK,
              dshArchiveReadSupportFormatTar(archive) == DSH_ARCHIVE_OK,
              dshArchiveReadOpenFilename(archive, url.path, 1024 * 1024) == DSH_ARCHIVE_OK else {
            throw archiveFailure(archive, code: "archive.open_failed")
        }
        success = true
        return archive
    }

    private func validateEntry(_ entry: OpaquePointer, rootPrefix: String) throws -> ArchiveEntryDescriptor {
        guard let pathPointer = dshArchiveEntryPathname(entry) else {
            throw inspectionError("archive.path_missing", "An archive entry has no path.")
        }
        let rawPath = String(cString: pathPointer)
        let path = try validatePath(rawPath, rootPrefix: rootPrefix)
        let hardlinkPointer = dshArchiveEntryHardlink(entry)
        let hardlink = hardlinkPointer.map { String(cString: $0) }
        let symlinkPointer = dshArchiveEntrySymlink(entry)
        let symlink = symlinkPointer.map { String(cString: $0) }
        let fileType = dshArchiveEntryFiletype(entry)
        let kind: ArchiveEntryKind
        if hardlink != nil {
            kind = .hardlink
        } else if symlink != nil || fileType == 0o120000 {
            kind = .symlink
        } else if fileType == 0o100000 || fileType == 0 {
            kind = .regular
        } else if fileType == 0o040000 {
            kind = .directory
        } else {
            throw inspectionError("archive.unsupported_type", "The archive contains a device, FIFO, socket, or other unsupported entry.")
        }
        let mode = UInt32(dshArchiveEntryMode(entry))
        let permissions = mode & 0o777
        if kind != .directory, path.rawValue.split(separator: "/").count < 2 {
            throw inspectionError("archive.path_escape", "A non-directory entry must be below the \(rootPrefix)/ root.")
        }
        guard mode & 0o7000 == 0 else {
            throw inspectionError("archive.abnormal_mode", "The archive contains setuid/setgid or other special permission bits.")
        }
        let safePermissions = permissions & ~0o022
        let normalizedPermissions = safePermissions == 0 ? (kind == .directory ? 0o755 : 0o644) : safePermissions
        let rawSize = dshArchiveEntrySize(entry)
        guard rawSize >= 0 else { throw inspectionError("archive.invalid_size", "The archive contains a negative entry size.") }
        let size = kind == .regular ? UInt64(rawSize) : 0
        let linkTarget: String?
        switch kind {
        case .symlink:
            guard let symlink, !symlink.isEmpty else { throw inspectionError("archive.link_missing", "A symlink has no target.") }
            _ = try resolveLink(symlink, from: path.rawValue, rootPrefix: rootPrefix, hardlink: false)
            linkTarget = symlink
        case .hardlink:
            guard let hardlink, !hardlink.isEmpty else { throw inspectionError("archive.link_missing", "A hardlink has no target.") }
            _ = try resolveLink(hardlink, from: path.rawValue, rootPrefix: rootPrefix, hardlink: true)
            linkTarget = hardlink
        case .regular, .directory:
            linkTarget = nil
        }
        return ArchiveEntryDescriptor(path: path, kind: kind, size: size, permissions: normalizedPermissions, linkTarget: linkTarget)
    }

    private func validatePath(_ rawPath: String, rootPrefix: String) throws -> RelativePath {
        guard !rawPath.isEmpty, !rawPath.contains("\0"), !rawPath.contains("\\"), !rawPath.hasPrefix("/"),
              !rawPath.hasPrefix("~"), !isWindowsDrive(rawPath) else {
            throw inspectionError("archive.path_escape", "The archive contains an absolute or unsafe path.")
        }
        let trimmed = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 1, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              components.first == Substring(rootPrefix) else {
            throw inspectionError("archive.path_escape", "The archive path '\(rawPath)' is outside the required \(rootPrefix)/ root or contains traversal.")
        }
        guard let path = RelativePath(validating: trimmed) else {
            throw inspectionError("archive.path_invalid", "The archive path is invalid.")
        }
        return path
    }

    private func resolveLink(_ target: String, from path: String, rootPrefix: String, hardlink: Bool) throws -> RelativePath {
        guard !target.isEmpty, !target.contains("\0"), !target.contains("\\"), !target.hasPrefix("/"),
              !target.hasPrefix("~"), !isWindowsDrive(target) else {
            throw inspectionError("archive.link_escape", "The archive contains an absolute or unsafe link target.")
        }
        var stack = hardlink ? [] : path.split(separator: "/").dropLast().map(String.init)
        for component in target.split(separator: "/", omittingEmptySubsequences: false) {
            if component == ".." {
                guard !stack.isEmpty else { throw inspectionError("archive.link_escape", "A link target escapes the archive root.") }
                stack.removeLast()
            } else if component != "." {
                guard !component.isEmpty else { throw inspectionError("archive.link_escape", "A link target contains an empty component.") }
                stack.append(String(component))
            }
        }
        guard stack.count >= 2, stack.first == rootPrefix, let resolved = RelativePath(validating: stack.joined(separator: "/")) else {
            throw inspectionError("archive.link_escape", "A link target escapes the \(rootPrefix)/ root.")
        }
        return resolved
    }

    private func validateRootPrefix(_ rootPrefix: String) throws {
        guard !rootPrefix.isEmpty, !rootPrefix.contains("/"), !rootPrefix.contains("\\"), rootPrefix != ".", rootPrefix != "..",
              !isWindowsDrive(rootPrefix) else {
            throw inspectionError("archive.root_invalid", "The archive root prefix is invalid.")
        }
    }

    private func isWindowsDrive(_ value: String) -> Bool {
        value.count >= 2 && value.first?.isLetter == true && value[value.index(value.startIndex, offsetBy: 1)] == ":"
    }

    private func inspectionError(_ code: String, _ message: String) -> IntegrityError {
        RegistrySupport.integrityError(code, message)
    }

    private func archiveFailure(_ archive: OpaquePointer, code: String) -> IntegrityError {
        let detail = dshArchiveErrorString(archive).map { String(cString: $0) } ?? "unknown libarchive error"
        return RegistrySupport.integrityError(code, "Archive preflight failed: \(detail)")
    }
}
