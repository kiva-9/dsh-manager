import Darwin
import Foundation
import DSHManagerCore

struct EnvironmentTree {
    struct Entry: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case directory, file, symlink }
        let path: RelativePath
        let kind: Kind
        let mode: UInt16
        let linkTarget: String?
    }

    struct Homes: Equatable {
        let dsh: AbsolutePath
        let agents: AbsolutePath

        subscript(name: String) -> AbsolutePath? {
            switch name {
            case "dsh-home": dsh
            case "agents-home": agents
            default: nil
            }
        }
    }

    private static let roots = ["agents-home", "dsh-home"]
    private let homes: Homes
    private let metadata: [stat]
    let entries: [Entry]

    init(snapshotOf homes: Homes) throws {
        var entries: [Entry] = []
        var metadata: [stat] = []
        for name in Self.roots {
            let home = homes[name]!
            guard try ManagedFiles.directory(home) else {
                throw Self.unsafe("source_missing", home)
            }
            try Self.walk(home, home: home, relative: name, entries: &entries, metadata: &metadata)
        }
        self.homes = homes
        self.entries = entries
        self.metadata = metadata
    }

    func unchanged() throws -> Bool {
        let new = try Self(snapshotOf: homes)
        return entries == new.entries && metadata.count == new.metadata.count
            && zip(metadata, new.metadata).allSatisfy(ManagedFiles.sameFile)
    }

    func contents(of entry: Entry) throws -> Data {
        let path = Self.path(entry, in: homes)
        let home = homes[entry.path.rawValue.components(separatedBy: "/")[0]]!
        guard entry.kind == .file, try ManagedFiles.isRealDescendant(path, of: home, finalType: S_IFREG) else {
            throw Self.unsafe("source_changed", path)
        }
        return try ManagedFiles.readFile(path)
    }

    func copy(into environment: FixedEnvironment) throws {
        try Self.materialize(entries, into: environment, contents: contents)
    }

    static func materialize(_ entries: [Entry], into environment: FixedEnvironment,
                            contents: (Entry) throws -> Data) throws {
        let homes = Homes(dsh: environment.dshHome, agents: environment.agentsHome)
        try validate(entries, at: environment.root)
        let byPath = entries.sorted { $0.path < $1.path }
        let directories = byPath.filter { $0.kind == .directory }
        for entry in directories {
            let path = path(entry, in: homes)
            guard mkdir(path.rawValue, 0o700) == 0 else { throw unsafe("directory_create_failed", path) }
        }
        for entry in byPath {
            let destination = path(entry, in: homes)
            switch entry.kind {
            case .directory: break
            case .file:
                try ManagedFiles.writeFile(contents(entry), to: destination, mode: mode_t(entry.mode))
            case .symlink:
                guard let link = entry.linkTarget, symlink(link, destination.rawValue) == 0 else {
                    throw unsafe("link_create_failed", destination)
                }
            }
        }
        for entry in byPath where entry.kind == .symlink {
            let destination = path(entry, in: homes)
            try verifyLink(destination, containedIn: homes[entry.path.rawValue.components(separatedBy: "/")[0]]!)
        }
        for entry in directories.reversed() {
            let directory = path(entry, in: homes)
            guard chmod(directory.rawValue, mode_t(entry.mode)) == 0 else {
                throw unsafe("mode_restore_failed", directory)
            }
            try StorageSupport.fsyncDirectory(directory.url)
        }
        try StorageSupport.fsyncDirectory(environment.root.url)
    }

    static func validate(_ entries: [Entry], at root: AbsolutePath) throws {
        var directories = Set<String>()
        var seen = Set<String>()
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            let name = entry.path.rawValue
            let components = name.components(separatedBy: "/")
            guard let home = components.first, roots.contains(home),
                  components.allSatisfy(ManagedFiles.component),
                  seen.insert(name).inserted, entry.mode <= 0o777,
                  components.count > 1 ? directories.contains(components.dropLast().joined(separator: "/")) : entry.kind == .directory,
                  entry.kind == .symlink ? entry.linkTarget.map({ containedTarget($0, from: name) }) == true : entry.linkTarget == nil else {
                throw unsafe("invalid_archive_path", root)
            }
            if entry.kind == .directory { directories.insert(name) }
        }
        guard roots.allSatisfy(directories.contains) else { throw unsafe("incomplete_archive", root) }
    }

    private static func walk(_ path: AbsolutePath, home: AbsolutePath, relative: String,
                             entries: inout [Entry], metadata: inout [stat]) throws {
        guard let info = try ManagedFiles.metadata(path), let relativePath = RelativePath(relative) else {
            throw unsafe("source_missing", path)
        }
        let mode = UInt16(info.st_mode & 0o777)
        metadata.append(info)
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            entries.append(Entry(path: relativePath, kind: .file, mode: mode, linkTarget: nil))
        case S_IFDIR:
            entries.append(Entry(path: relativePath, kind: .directory, mode: mode, linkTarget: nil))
            for name in try ManagedFiles.children(of: path) {
                guard ManagedFiles.component(name), let child = path.appending(name) else {
                    throw unsafe("unsafe_path", path)
                }
                try walk(child, home: home, relative: relative + "/" + name, entries: &entries, metadata: &metadata)
            }
        case S_IFLNK:
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: path.rawValue)
            guard containedTarget(target, from: relative) else { throw unsafe("unsafe_link", path) }
            try verifyLink(path, containedIn: home)
            entries.append(Entry(path: relativePath, kind: .symlink, mode: 0, linkTarget: target))
        default:
            throw unsafe("unsafe_data_type", path)
        }
    }

    private static func path(_ entry: Entry, in homes: Homes) -> AbsolutePath {
        let parts = entry.path.rawValue.split(separator: "/", maxSplits: 1)
        let base = homes[String(parts[0])]!
        guard parts.count == 2 else { return base }
        return base.appending(relative: RelativePath(String(parts[1]))!)
    }

    private static func containedTarget(_ target: String, from relative: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\\"),
              !target.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        var depth = relative.split(separator: "/").count - 1
        for component in target.split(separator: "/") {
            if component == ".." {
                depth -= 1
                if depth < 1 { return false }
            } else if component != "." {
                depth += 1
            }
        }
        return true
    }

    private static func verifyLink(_ path: AbsolutePath, containedIn home: AbsolutePath) throws {
        guard let resolved = realpath(path.rawValue, nil) else { throw unsafe("unresolved_link", path) }
        defer { free(resolved) }
        guard let resolvedHome = realpath(home.rawValue, nil) else { throw unsafe("unresolved_link", home) }
        defer { free(resolvedHome) }
        let target = String(cString: resolved)
        let canonicalHome = String(cString: resolvedHome)
        guard target == canonicalHome || target.hasPrefix(canonicalHome + "/") else {
            throw unsafe("unsafe_link", path)
        }
    }

    private static func unsafe(_ code: String, _ path: AbsolutePath) -> StorageError {
        ManagedFiles.failure(code, "The DSH data tree contains a missing, changed, or unsafe entry.", path)
    }
}
