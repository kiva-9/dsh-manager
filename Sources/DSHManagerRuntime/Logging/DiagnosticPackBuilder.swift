import CryptoKit
import Darwin
import Foundation
import DSHManagerCore
import DSHManagerStorage

public struct DiagnosticProcessEvidence: Codable, Sendable, Hashable {
    public let instanceID: InstanceID?
    public let launchID: LaunchID?
    public let activationID: ActivationID?
    public let pid: Int32
    public let processGroupID: Int32
    public let processStartTime: UInt64
    public let executableIdentity: String
    public let observedAt: Date

    public init(instanceID: InstanceID? = nil,
                launchID: LaunchID? = nil,
                activationID: ActivationID? = nil,
                pid: Int32,
                processGroupID: Int32,
                processStartTime: UInt64,
                executableIdentity: String,
                observedAt: Date) {
        self.instanceID = instanceID
        self.launchID = launchID
        self.activationID = activationID
        self.pid = pid
        self.processGroupID = processGroupID
        self.processStartTime = processStartTime
        self.executableIdentity = executableIdentity
        self.observedAt = observedAt
    }
}

public struct DiagnosticLockEvidence: Codable, Sendable, Hashable {
    public let key: String
    public let state: String
    public let observedAt: Date

    public init(key: String, state: String, observedAt: Date) {
        self.key = key
        self.state = state
        self.observedAt = observedAt
    }
}

public protocol DiagnosticEvidenceProviding: Sendable {
    func processEvidence(instanceID: InstanceID?) async -> [DiagnosticProcessEvidence]
    func lockEvidence(instanceID: InstanceID?) async -> [DiagnosticLockEvidence]
}

public struct EmptyDiagnosticEvidenceProvider: DiagnosticEvidenceProviding {
    public init() {}
    public func processEvidence(instanceID: InstanceID?) async -> [DiagnosticProcessEvidence] { [] }
    public func lockEvidence(instanceID: InstanceID?) async -> [DiagnosticLockEvidence] { [] }
}

public struct DiagnosticPackManifest: Codable, Sendable, Hashable {
    public let schemaVersion: Int
    public let packageID: String
    public let createdAt: Date
    public let instanceID: InstanceID?
    public let transactionID: UpdateTransactionID?
    public let redactionVersion: Int
    public let includesLogs: Bool
    public let includesCredentials: Bool
    public let includesWebDataStore: Bool
    public let includesToken: Bool
    public let files: [DiagnosticPackFile]
}

public struct DiagnosticPackFile: Codable, Sendable, Hashable {
    public let path: String
    public let sha256: String
    public let size: Int64
}

public struct DiagnosticPackEvidence: Codable, Sendable, Hashable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let instances: [DiagnosticInstanceEvidence]
    public let processes: [DiagnosticProcessEvidence]
    public let locks: [DiagnosticLockEvidence]
    public let issues: [String]
}

public struct DiagnosticInstanceEvidence: Codable, Sendable, Hashable {
    public let id: InstanceID
    public let displayName: String
    public let currentActivationID: ActivationID?
    public let previousActivationID: ActivationID?
    public let revision: Int
    public let generations: [DiagnosticGenerationEvidence]
}

public struct DiagnosticGenerationEvidence: Codable, Sendable, Hashable {
    public let id: String
    public let kind: GenerationKind
    public let manifestHash: String?
    public let state: String?
    public let exactVersion: String?
    public let nodeVersion: String?
    public let nodeABI: String?
    public let createdAt: Date
    public let activatedAt: Date?
}

public enum DiagnosticPackError: Error, Sendable, LocalizedError {
    case userDataExportNotSupported
    case secretDetected([SecretScannerFinding])
    case outputRootUnavailable

    public var errorDescription: String? {
        switch self {
        case .userDataExportNotSupported:
            return "User-data export requires a separate confirmed credential-export flow."
        case .secretDetected:
            return "Diagnostic export refused because the secret scanner detected sensitive content."
        case .outputRootUnavailable:
            return "The diagnostic output directory is unavailable or has unsafe permissions."
        }
    }
}

/// Builds a text-only, secret-scanned diagnostic package. It never walks user data,
/// credential files, or WebWebsiteDataStore directories.
public actor DiagnosticPackBuilder {
    private let root: AbsolutePath
    private let logStore: LogStoring
    private let scanner: SecretScanner
    private let instanceStore: InstanceStoring?
    private let evidenceProvider: DiagnosticEvidenceProviding
    private let now: @Sendable () -> Date

    public init(root: AbsolutePath,
                logStore: LogStoring,
                scanner: SecretScanner = SecretScanner(),
                instanceStore: InstanceStoring? = nil,
                evidenceProvider: DiagnosticEvidenceProviding = EmptyDiagnosticEvidenceProvider(),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.root = root
        self.logStore = logStore
        self.scanner = scanner
        self.instanceStore = instanceStore
        self.evidenceProvider = evidenceProvider
        self.now = now
    }

    public func registerSecret(_ secret: String) {
        scanner.registerSecret(secret)
    }

    public func export(_ request: DiagnosticExportRequest) async throws -> DiagnosticExportReport {
        guard !request.includeUserData else { throw DiagnosticPackError.userDataExportNotSupported }
        let packageURL = try makePackageDirectory()
        var completed = false
        defer {
            if !completed { try? FileManager.default.removeItem(at: packageURL) }
        }

        var files: [DiagnosticPackFile] = []
        if request.includeLogs {
            let events = try await logStore.search(LogSearchQuery(instanceID: request.instanceID, limit: nil))
            let filtered = events.filter { event in
                guard let transactionID = request.transactionID else { return true }
                return event.transactionID == transactionID
            }
            let url = packageURL.appendingPathComponent("logs.jsonl")
            try writeLogs(filtered, to: url)
            files.append(try fileEntry(for: url, relativePath: "logs.jsonl"))
        }

        let evidence = try await collectEvidence(request: request)
        let evidenceURL = packageURL.appendingPathComponent("evidence.json")
        try writeJSON(evidence, to: evidenceURL, pretty: true)
        files.append(try fileEntry(for: evidenceURL, relativePath: "evidence.json"))

        let readmeURL = packageURL.appendingPathComponent("README.txt")
        try writePrivateFile(Data(Self.readme.utf8), to: readmeURL)
        files.append(try fileEntry(for: readmeURL, relativePath: "README.txt"))

        let manifest = DiagnosticPackManifest(
            schemaVersion: 1,
            packageID: packageURL.lastPathComponent,
            createdAt: now(),
            instanceID: request.instanceID,
            transactionID: request.transactionID,
            redactionVersion: SecretRedactor.currentVersion,
            includesLogs: request.includeLogs,
            includesCredentials: false,
            includesWebDataStore: false,
            includesToken: false,
            files: files.sorted { $0.path < $1.path }
        )
        let manifestURL = packageURL.appendingPathComponent("manifest.json")
        try writeJSON(manifest, to: manifestURL, pretty: true)

        for name in ["logs.jsonl", "evidence.json", "README.txt", "manifest.json"] {
            let url = packageURL.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let data = try Data(contentsOf: url)
            try scanner.assertNoSecrets(String(decoding: data, as: UTF8.self))
        }
        try Self.syncDirectory(packageURL)
        completed = true
        return DiagnosticExportReport(url: packageURL,
                                      createdAt: manifest.createdAt,
                                      redactionVersion: manifest.redactionVersion,
                                      includesCredentials: false)
    }

    private static let readme = """
        DSH Manager diagnostic package

        Contains sanitized logs, manifests, version identity, process identity, and lock state.
        Credentials, WebDataStore, startup tokens, cookies, and user data are intentionally excluded.
        """

    private func collectEvidence(request: DiagnosticExportRequest) async throws -> DiagnosticPackEvidence {
        var instances: [DiagnosticInstanceEvidence] = []
        var issues: [String] = []
        if let instanceStore {
            do {
                let snapshot: [Instance]
                if let instanceID = request.instanceID {
                    snapshot = try await instanceStore.instance(id: instanceID).map { [$0] } ?? []
                } else {
                    snapshot = try await instanceStore.snapshot()
                }
                for instance in snapshot {
                    try assertSafeText(instance.displayName)
                    let records: [GenerationRecord]
                    do {
                        records = try await instanceStore.generations(instanceID: instance.id)
                    } catch {
                        records = []
                        issues.append("generation.history_unreadable")
                    }
                    instances.append(DiagnosticInstanceEvidence(
                        id: instance.id,
                        displayName: scanner.redact(instance.displayName),
                        currentActivationID: instance.currentActivationID,
                        previousActivationID: instance.previousActivationID,
                        revision: instance.revision,
                        generations: records.map { generationEvidence($0, issues: &issues) }
                    ))
                }
            } catch {
                issues.append("instance.history_unreadable")
            }
        }

        let rawProcesses = await evidenceProvider.processEvidence(instanceID: request.instanceID)
        let processes = try rawProcesses.map { process in
            try assertSafeText(process.executableIdentity)
            return DiagnosticProcessEvidence(
                instanceID: process.instanceID,
                launchID: process.launchID,
                activationID: process.activationID,
                pid: process.pid,
                processGroupID: process.processGroupID,
                processStartTime: process.processStartTime,
                executableIdentity: scanner.redact(process.executableIdentity),
                observedAt: process.observedAt
            )
        }
        let rawLocks = await evidenceProvider.lockEvidence(instanceID: request.instanceID)
        let locks = try rawLocks.map { lock in
            try assertSafeText(lock.key)
            try assertSafeText(lock.state)
            return DiagnosticLockEvidence(key: scanner.redact(lock.key),
                                          state: scanner.redact(lock.state),
                                          observedAt: lock.observedAt)
        }
        return DiagnosticPackEvidence(schemaVersion: 1,
                                      generatedAt: now(),
                                      instances: instances,
                                      processes: processes,
                                      locks: locks,
                                      issues: issues.map(scanner.redact))
    }

    private func generationEvidence(_ record: GenerationRecord,
                                    issues: inout [String]) -> DiagnosticGenerationEvidence {
        let decoder = JSONDecoder()
        let url = record.manifestPath.url
        if let data = try? Data(contentsOf: url) {
            switch record.kind {
            case .runtime:
                if let manifest = try? decoder.decode(RuntimeGenerationManifest.self, from: data) {
                    let generation = manifest.generation
                    return DiagnosticGenerationEvidence(
                        id: record.id,
                        kind: record.kind,
                        manifestHash: generation.manifestHash,
                        state: generation.state.rawValue,
                        exactVersion: generation.release.prepared.candidate.version.description,
                        nodeVersion: generation.node.version.description,
                        nodeABI: generation.node.abi,
                        createdAt: generation.createdAt,
                        activatedAt: record.activatedAt
                    )
                }
            case .data:
                if let manifest = try? decoder.decode(DataGenerationManifest.self, from: data) {
                    let generation = manifest.generation
                    return DiagnosticGenerationEvidence(
                        id: record.id,
                        kind: record.kind,
                        manifestHash: generation.manifestHash,
                        state: generation.state.rawValue,
                        exactVersion: nil,
                        nodeVersion: nil,
                        nodeABI: nil,
                        createdAt: generation.createdAt,
                        activatedAt: record.activatedAt
                    )
                }
            case .activation:
                if let manifest = try? decoder.decode(ActivationManifest.self, from: data) {
                    let activation = manifest.activation
                    return DiagnosticGenerationEvidence(
                        id: record.id,
                        kind: record.kind,
                        manifestHash: activation.manifestHash,
                        state: nil,
                        exactVersion: nil,
                        nodeVersion: nil,
                        nodeABI: nil,
                        createdAt: activation.createdAt,
                        activatedAt: activation.activatedAt
                    )
                }
            }
        }
        issues.append("generation.manifest_unreadable:\(record.kind.rawValue):\(record.id)")
        return DiagnosticGenerationEvidence(id: record.id,
                                            kind: record.kind,
                                            manifestHash: nil,
                                            state: nil,
                                            exactVersion: nil,
                                            nodeVersion: nil,
                                            nodeABI: nil,
                                            createdAt: record.createdAt,
                                            activatedAt: record.activatedAt)
    }

    private func assertSafeText(_ text: String) throws {
        let findings = scanner.scan(text)
        guard findings.isEmpty else { throw DiagnosticPackError.secretDetected(findings) }
    }

    private func writeLogs(_ events: [LogEvent], to url: URL) throws {
        var data = Data()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for event in events {
            var rawText = event.message
            for key in event.metadata.keys.sorted() {
                rawText += "\n" + key + "=" + event.metadata[key]!
            }
            let findings = scanner.scan(rawText)
            guard findings.isEmpty else { throw DiagnosticPackError.secretDetected(findings) }
            let redacted = LogEvent(
                id: event.id,
                timestamp: event.timestamp,
                instanceID: event.instanceID,
                generationID: event.generationID,
                transactionID: event.transactionID,
                source: event.source,
                level: event.level,
                message: scanner.redact(event.message),
                metadata: scanner.redactMetadata(event.metadata),
                redactionVersion: SecretRedactor.currentVersion
            )
            var line = try encoder.encode(redacted)
            line.append(0x0A)
            data.append(line)
        }
        try writePrivateFile(data, to: url)
    }

    private func writeJSON<Value: Encodable>(_ value: Value, to url: URL, pretty: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if pretty { encoder.outputFormatting.insert(.prettyPrinted) }
        try writePrivateFile(try encoder.encode(value), to: url)
    }

    private func fileEntry(for url: URL, relativePath: String) throws -> DiagnosticPackFile {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return DiagnosticPackFile(path: relativePath, sha256: digest, size: Int64(data.count))
    }

    private func makePackageDirectory() throws -> URL {
        let diagnostics = root.appending("diagnostics") ?? root
        try Self.ensurePrivateDirectory(diagnostics.url)
        let package = diagnostics.url.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard mkdir(package.path, 0o700) == 0 else {
            throw DiagnosticPackError.outputRootUnavailable
        }
        return package
    }

    private static func ensurePrivateDirectory(_ url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            guard errno == ENOENT, mkdir(url.path, 0o700) == 0 else {
                throw DiagnosticPackError.outputRootUnavailable
            }
            guard lstat(url.path, &st) == 0 else {
                throw DiagnosticPackError.outputRootUnavailable
            }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, (st.st_mode & 0o077) == 0 else {
            throw DiagnosticPackError.outputRootUnavailable
        }
    }

    private func writePrivateFile(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DiagnosticPackError.outputRootUnavailable }
        var failure: Error?
        do {
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let count = write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw DiagnosticPackError.outputRootUnavailable
                    }
                    guard count > 0 else { throw DiagnosticPackError.outputRootUnavailable }
                    offset += count
                }
            }
            guard fsync(fd) == 0 else { throw DiagnosticPackError.outputRootUnavailable }
        } catch {
            failure = error
        }
        let closeResult = close(fd)
        if let failure {
            unlink(url.path)
            throw failure
        }
        guard closeResult == 0 else {
            unlink(url.path)
            throw DiagnosticPackError.outputRootUnavailable
        }
    }

    private static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard fd >= 0 else { throw DiagnosticPackError.outputRootUnavailable }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw DiagnosticPackError.outputRootUnavailable }
    }
}
