import CArchive
import Darwin
import DSHManagerCore
import Foundation

/// Extract verified ZIP bytes into a fresh private directory. libarchive's
/// seekable ZIP reader uses the central directory, including Unix file types.
enum ManagerUpdateArchive {
    static func extract(_ data: Data, to root: URL) throws -> URL {
        let invalid = ManagerUpdateFailure(code: "manager_update.invalid_archive",
                                           message: "更新 ZIP 包含无效路径、文件类型或应用结构。", isRetryable: false)
        // Darwin aliases /var and /tmp through symlinks. Give libarchive the
        // actual private root so its secure-symlink check stays enabled.
        guard let canonical = realpath(root.path, nil) else { throw invalid }
        let destination = String(cString: canonical)
        free(canonical)
        try data.withUnsafeBytes { bytes in
            guard let archive = archive_read_new() else { throw invalid }
            defer { archive_read_free(archive) }
            guard archive_read_support_format_zip_seekable(archive) == ARCHIVE_OK,
                  archive_read_set_format_option(archive, "zip", "mac-ext", "1") == ARCHIVE_OK,
                  archive_read_open_memory(archive, bytes.baseAddress, bytes.count) == ARCHIVE_OK else { throw invalid }
            var paths: Set<String> = []
            var expandedBytes: Int64 = 0
            var entry: OpaquePointer?
            while true {
                let status = archive_read_next_header(archive, &entry)
                if status == ARCHIVE_EOF { break }
                guard status == ARCHIVE_OK, let entry,
                      let cName = archive_entry_pathname_utf8(entry),
                      let name = String(validatingCString: cName),
                      archive_entry_hardlink(entry) == nil, archive_entry_symlink(entry) == nil else { throw invalid }
                let type = archive_entry_filetype(entry)
                let path = type == S_IFDIR && name.hasSuffix("/") ? String(name.dropLast()) : name
                let components = path.split(separator: "/", omittingEmptySubsequences: false)
                guard type == S_IFREG || type == S_IFDIR,
                      components.first == "DSHManager.app",
                      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                      !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil,
                      paths.count < 10_000, paths.insert(path.lowercased()).inserted else { throw invalid }
                let size = archive_entry_size(entry)
                guard size >= 0, size <= 512 * 1024 * 1024 - expandedBytes else { throw invalid }
                expandedBytes += size
                archive_entry_set_perm(entry, archive_entry_perm(entry) & 0o755)
                archive_entry_set_pathname(entry, destination + "/" + path)
                let flags = ARCHIVE_EXTRACT_NO_OVERWRITE | ARCHIVE_EXTRACT_SECURE_SYMLINKS |
                    ARCHIVE_EXTRACT_SECURE_NODOTDOT | ARCHIVE_EXTRACT_PERM | ARCHIVE_EXTRACT_MAC_METADATA
                guard archive_read_extract(archive, entry, flags) == ARCHIVE_OK else { throw invalid }
            }
            guard paths.contains("dshmanager.app/contents/info.plist") else { throw invalid }
        }
        return root.appendingPathComponent("DSHManager.app")
    }
}
