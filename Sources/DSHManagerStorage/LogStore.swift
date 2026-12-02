import Darwin
import Foundation
import DSHManagerCore

public actor LogStore: LogStoring {
    private let root: AbsolutePath
    private let maxSegmentBytes: Int
    private let retainedSegments: Int
    private let indexLimit: Int
    private let redactor: SecretRedactor
    private var segmentStates: [String: SegmentState] = [:]
    private var index: [LogEvent] = []

    private struct SegmentState {
        var number: Int
        var size: Int
    }

    public init(root: AbsolutePath,
                maxSegmentBytes: Int = 10 * 1024 * 1024,
                retainedSegments: Int = 7,
                indexLimit: Int = 2048,
                redactor: SecretRedactor = SecretRedactor()) {
        precondition(maxSegmentBytes > 0 && retainedSegments > 0 && indexLimit > 0)
        self.root = root
        self.maxSegmentBytes = maxSegmentBytes
        self.retainedSegments = retainedSegments
        self.indexLimit = indexLimit
        self.redactor = redactor
        self.index = Array(Self.loadRecentEvents(root: root, limit: indexLimit).suffix(indexLimit))
    }

    public func registerSecret(_ secret: String) async {
        redactor.registerSecret(secret)
    }

    public func append(_ event: LogEvent) async {
        let redacted = Self.redact(event, using: redactor)
        do {
            var data = try StorageSupport.jsonEncoder.encode(redacted)
            data.append(0x0A)
            guard redactor.scan(String(decoding: data, as: UTF8.self)).isEmpty else { return }
            let directory = try directory(for: redacted.instanceID)
            var state = try state(for: redacted.instanceID, directory: directory)
            if state.size > 0, state.size + data.count > maxSegmentBytes {
                try rotate(directory: directory, state: &state)
            }
            let url = segmentURL(directory: directory, number: state.number)
            let fd = open(url.path, O_CREAT | O_APPEND | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                return
            }
            do {
                try StorageSupport.writeAll(data, to: fd)
            } catch {
                close(fd)
                return
            }
            close(fd)
            state.size += data.count
            segmentStates[directory.path] = state
            index.append(redacted)
            if index.count > indexLimit { index.removeFirst(index.count - indexLimit) }
        } catch {
            return
        }
    }

    public func recent(limit: Int = 300) -> [LogEvent] {
        guard limit > 0 else { return [] }
        let latest = index.sorted {
            if $0.timestamp == $1.timestamp { return $0.id.rawValue < $1.id.rawValue }
            return $0.timestamp < $1.timestamp
        }.suffix(limit)
        return latest.map { Self.redact($0, using: redactor) }
    }

    public func search(_ query: LogSearchQuery) async throws -> [LogEvent] {
        var matches: [LogEvent] = []
        for directory in try logDirectories() {
            for (_, url) in try segmentFiles(in: directory) {
                try readLines(url) { line in
                    guard let event = try? StorageSupport.jsonDecoder.decode(LogEvent.self, from: line) else { return }
                    let redacted = Self.redact(event, using: redactor)
                    guard matchesQuery(redacted, query: query) else { return }
                    matches.append(redacted)
                }
            }
        }
        matches.sort {
            if $0.timestamp == $1.timestamp { return $0.id.rawValue < $1.id.rawValue }
            return $0.timestamp < $1.timestamp
        }
        if let limit = query.limit, limit >= 0 { return Array(matches.prefix(limit)) }
        return matches
    }

    public func export(instanceID: InstanceID?, range: DateInterval?) async throws -> URL {
        let events = try await search(LogSearchQuery(instanceID: instanceID,
                                                     from: range?.start,
                                                     to: range?.end,
                                                     limit: nil))
        var data = Data()
        for event in events {
            var line = try StorageSupport.jsonEncoder.encode(Self.redact(event, using: redactor))
            line.append(0x0A)
            data.append(line)
        }
        let text = String(decoding: data, as: UTF8.self)
        let findings = redactor.scan(text)
        guard findings.isEmpty else {
            throw StorageSupport.storageError("log.secret_detected",
                                               "The log export was refused because a secret pattern was detected.",
                                               operation: "log.export")
        }
        let exports = try StorageSupport.ensurePrivateDirectory(
            (root.appending("logs") ?? root).appending("exports") ?? root
        )
        let url = exports.url.appendingPathComponent("\(UUID().uuidString).jsonl")
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw StorageSupport.storageError("log.export_failed", "The log export file cannot be created.",
                                               operation: "log.export", cause: String(cString: strerror(errno)))
        }
        do {
            try StorageSupport.writeAll(data, to: fd)
            guard fsync(fd) == 0 else {
                throw StorageSupport.storageError("log.export_sync_failed", "The log export could not be synchronized.",
                                                   operation: "log.export")
            }
        } catch {
            close(fd)
            unlink(url.path)
            throw error
        }
        close(fd)
        let exported = try Data(contentsOf: url)
        guard redactor.scan(String(decoding: exported, as: UTF8.self)).isEmpty else {
            unlink(url.path)
            throw StorageSupport.storageError("log.secret_detected",
                                               "The exported log failed its secret scan.",
                                               operation: "log.export")
        }
        return url
    }

    public func rotateIfNeeded() async throws {
        for directory in try logDirectories() {
            var state: SegmentState
            if let cached = segmentStates[directory.path] {
                state = cached
            } else {
                guard let latest = try segmentFiles(in: directory).last else { continue }
                let size = (try? FileManager.default.attributesOfItem(atPath: latest.url.path)[.size] as? Int) ?? 0
                state = SegmentState(number: latest.number, size: size)
            }
            if state.size >= maxSegmentBytes {
                try rotate(directory: directory, state: &state)
            }
        }
    }

    private func directory(for instanceID: InstanceID?) throws -> AbsolutePath {
        let logs = try StorageSupport.ensurePrivateDirectory(root.appending("logs") ?? root)
        guard let instanceID else { return try StorageSupport.ensurePrivateDirectory(logs.appending("manager") ?? logs) }
        guard LogStore.isValidComponent(instanceID.rawValue) else {
            throw StorageSupport.storageError("log.invalid_instance_id", "The log instance ID is invalid.",
                                               operation: "log.directory")
        }
        return try StorageSupport.ensurePrivateDirectory(logs.appending(instanceID.rawValue) ?? logs)
    }

    private func state(for instanceID: InstanceID?, directory: AbsolutePath) throws -> SegmentState {
        if let state = segmentStates[directory.path] { return state }
        let files = try segmentFiles(in: directory)
        guard let latest = files.last else {
            let state = SegmentState(number: 1, size: 0)
            segmentStates[directory.path] = state
            return state
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: latest.url.path)[.size] as? Int) ?? 0
        let state = SegmentState(number: latest.number, size: size)
        segmentStates[directory.path] = state
        return state
    }

    private func rotate(directory: AbsolutePath, state: inout SegmentState) throws {
        state.number += 1
        state.size = 0
        let url = segmentURL(directory: directory, number: state.number)
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw StorageSupport.storageError("log.rotate_failed", "A new log segment cannot be created.",
                                               operation: "log.rotate", cause: String(cString: strerror(errno)))
        }
        fsync(fd)
        close(fd)
        segmentStates[directory.path] = state
        try StorageSupport.fsyncDirectory(directory.url)
        let cutoff = state.number - retainedSegments
        for (number, oldURL) in try segmentFiles(in: directory) where number <= cutoff {
            try FileManager.default.removeItem(at: oldURL)
        }
    }

    private func segmentURL(directory: AbsolutePath, number: Int) -> URL {
        directory.url.appendingPathComponent(String(format: "%08d.jsonl", number))
    }

    private func segmentFiles(in directory: AbsolutePath) throws -> [(number: Int, url: URL)] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory.url, includingPropertiesForKeys: nil)
            .compactMap { url -> (number: Int, url: URL)? in
                guard url.lastPathComponent.hasSuffix(".jsonl") else { return nil }
                let stem = String(url.lastPathComponent.dropLast(".jsonl".count))
                guard stem.count == 8, let number = Int(stem) else { return nil }
                return (number, url)
            }
            .sorted { $0.number < $1.number }
    }

    private func logDirectories() throws -> [AbsolutePath] {
        let logs = root.appending("logs") ?? root
        guard FileManager.default.fileExists(atPath: logs.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: logs.url.path)
            .filter { $0 != "exports" }
            .compactMap { name -> AbsolutePath? in
                let url = logs.url.appendingPathComponent(name)
                var st = stat()
                guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
                return AbsolutePath(url.path)
            }
            .sorted()
    }

    private func readLines(_ url: URL, process: (Data) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var pending = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.subdata(in: 0..<newline)
                pending.removeSubrange(0...newline)
                if !line.isEmpty { try process(line) }
            }
        }
        if !pending.isEmpty { try process(pending) }
    }

    private func matchesQuery(_ event: LogEvent, query: LogSearchQuery) -> Bool {
        if let instanceID = query.instanceID, event.instanceID != instanceID { return false }
        if !query.levels.isEmpty, !query.levels.contains(event.level) { return false }
        if !query.sources.isEmpty, !query.sources.contains(event.source) { return false }
        if let from = query.from, event.timestamp < from { return false }
        if let to = query.to, event.timestamp > to { return false }
        if let text = query.text, !text.isEmpty,
           event.message.range(of: text, options: [.caseInsensitive]) == nil { return false }
        return true
    }

    private static func redact(_ event: LogEvent, using redactor: SecretRedactor) -> LogEvent {
        LogEvent(id: event.id,
                 timestamp: event.timestamp,
                 instanceID: event.instanceID,
                 generationID: event.generationID,
                 transactionID: event.transactionID,
                 source: event.source,
                 level: event.level,
                 message: redactor.redact(event.message),
                 metadata: redactor.redactMetadata(event.metadata),
                 redactionVersion: SecretRedactor.currentVersion)
    }

    private static func loadRecentEvents(root: AbsolutePath, limit: Int) -> [LogEvent] {
        let logs = root.appending("logs") ?? root
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: logs.path) else { return [] }
        var events: [LogEvent] = []
        for name in names where name != "exports" {
            let directory = logs.appending(name) ?? logs
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            let segments = files.filter { $0.hasSuffix(".jsonl") }.sorted()
            guard let latest = segments.last else { continue }
            let url = directory.url.appendingPathComponent(latest)
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            var tail = Data()
            while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                tail.append(chunk)
                if tail.count > 1024 * 1024 { tail.removeFirst(tail.count - 1024 * 1024) }
            }
            try? handle.close()
            for line in tail.split(separator: 0x0A) {
                if let event = try? StorageSupport.jsonDecoder.decode(LogEvent.self, from: Data(line)) { events.append(event) }
            }
        }
        return events.sorted { $0.timestamp < $1.timestamp }.suffix(limit).map { $0 }
    }

    private static func isValidComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\") &&
            !value.contains("\0") && !value.contains("\n") && !value.contains("\r")
    }
}
