import DSHManagerCore
import Darwin
import Foundation

enum InstallerSupport {
    static func error(_ code: String,
                       _ message: String,
                       operation: String = "installer",
                       retryable: Bool = false) -> InstallError {
        InstallError(code: code,
                     message: message,
                     diagnosticContext: DiagnosticContext(operation: operation,
                                                           errorCategory: code),
                     isRetryable: retryable,
                     userImpact: "The candidate release was not published.",
                     recoveryActions: retryable ? [.retry, .viewLogs] : [.viewLogs, .manualRecovery])
    }

    static func ensurePrivateDirectory(_ path: AbsolutePath) throws {
        let url = path.url.standardizedFileURL
        var ancestor = url
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else {
                throw error("install.path_unresolved", "An installer directory has no resolvable ancestor.")
            }
            ancestor = parent
        }
        var ancestorInfo = stat()
        guard lstat(ancestor.path, &ancestorInfo) == 0,
              ancestorInfo.st_mode & S_IFMT == S_IFDIR,
              let resolved = realpath(ancestor.path, nil) else {
            throw error("install.path_unresolved", "An installer directory ancestor could not be resolved.")
        }
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        let components = url.pathComponents.dropFirst(ancestor.pathComponents.count)
        var current = base.standardizedFileURL
        for component in components {
            current.appendPathComponent(component, isDirectory: true)
            var status = stat()
            if lstat(current.path, &status) == 0 {
                guard (status.st_mode & S_IFMT) == S_IFDIR else {
                    throw error("install.path_not_directory", "An installer path component is not a real directory.")
                }
            } else {
                guard mkdir(current.path, 0o700) == 0 || errno == EEXIST else {
                    throw error("install.directory_create_failed", "An isolated installer directory could not be created.")
                }
                guard lstat(current.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else {
                    throw error("install.directory_unsafe", "An isolated installer directory failed its real-directory check.")
                }
            }
            guard chmod(current.path, 0o700) == 0 else {
                throw error("install.chmod_failed", "An isolated installer directory permission could not be set.")
            }
        }
    }

    static func writePrivate(_ data: Data, to url: URL) throws {
        try ensurePrivateDirectory(AbsolutePath(validating: url.deletingLastPathComponent().path)!)
        try data.write(to: url, options: .atomic)
        guard chmod(url.path, 0o600) == 0 else {
            throw error("install.chmod_failed", "An installer file permission could not be set.")
        }
    }

    static func readJSON<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            throw InstallerSupport.error("install.json_invalid", "An installer JSON artifact is invalid.")
        }
    }
}

final class InstallerLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }

    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&stored)
    }
}
