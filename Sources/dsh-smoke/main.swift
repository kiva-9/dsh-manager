import CryptoKit
import Darwin
import DSHManagerCore
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

exit(await SmokeCLI.run())

struct SmokeError: Error, CustomStringConvertible {
    let code: String
    let message: String
    let exitCode: Int32
    let rules: [String]

    init(_ code: String, _ message: String, exitCode: Int32 = 1, rules: [String] = []) {
        self.code = code
        self.message = message
        self.exitCode = exitCode
        self.rules = rules
    }

    var description: String { "\(code): \(message)" }
}

struct CLIOptions {
    let positionals: [String]
    private let values: [String: [String]]

    init(_ arguments: [String]) throws {
        var positionals: [String] = []
        var values: [String: [String]] = [:]
        var index = 0
        var parseOptions = true
        while index < arguments.count {
            let argument = arguments[index]
            if parseOptions && argument == "--" {
                parseOptions = false
                index += 1
                continue
            }
            if parseOptions && argument.hasPrefix("--") {
                let body = String(argument.dropFirst(2))
                guard !body.isEmpty else { throw SmokeError("cli.option_invalid", "An option name is empty.", exitCode: 2) }
                if let separator = body.firstIndex(of: "=") {
                    let name = String(body[..<separator])
                    let value = String(body[body.index(after: separator)...])
                    guard !name.isEmpty, !value.isEmpty else {
                        throw SmokeError("cli.option_invalid", "An option has an empty name or value.", exitCode: 2)
                    }
                    values[name, default: []].append(value)
                } else if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
                    values[body, default: []].append(arguments[index + 1])
                    index += 1
                } else {
                    values[body, default: []].append("true")
                }
            } else if parseOptions && argument.hasPrefix("-"), argument != "-" {
                throw SmokeError("cli.option_invalid", "Short options are not supported; use a long option.", exitCode: 2)
            } else {
                positionals.append(argument)
            }
            index += 1
        }
        self.positionals = positionals
        self.values = values
    }

    func value(_ name: String) -> String? {
        guard let value = values[name]?.last else { return nil }
        return value == "true" ? nil : value
    }

    func requireValue(_ name: String) throws -> String {
        guard let value = value(name), !value.isEmpty else {
            throw SmokeError("cli.missing_option", "The --\(name) option requires a value.", exitCode: 2)
        }
        return value
    }

    func allValues(_ name: String) -> [String] {
        (values[name] ?? []).filter { $0 != "true" }
    }

    func flag(_ name: String) -> Bool { values[name]?.last == "true" }

    func validate(allowed: Set<String>) throws {
        for name in values.keys where !allowed.contains(name) {
            throw SmokeError("cli.unknown_option", "The --\(name) option is not valid for this command.", exitCode: 2)
        }
    }
}

struct EmptyPayload: Encodable {}

struct JSONLEvent<Payload: Encodable>: Encodable {
    let schemaVersion: Int
    let runId: String
    let command: String
    let event: String
    let status: String
    let testId: String?
    let data: Payload
}

struct ErrorPayload: Encodable {
    let code: String
    let message: String
    let userImpact: String?
    let recoveryActions: [String]
    let operation: String?
    let rules: [String]
}

final class JSONLWriter: @unchecked Sendable {
    let runId: String
    let command: String
    let scanner: SecretScanner
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let stdout = FileHandle.standardOutput
    private var file: FileHandle?
    private var failure: SmokeError?

    init(runId: String, command: String, outputPath: String?) throws {
        self.runId = runId
        self.command = command
        self.scanner = SecretScanner()
        self.encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let outputPath {
            let url = URL(fileURLWithPath: outputPath, isDirectory: false)
            let parent = url.deletingLastPathComponent()
            let parentExisted = FileManager.default.fileExists(atPath: parent.path)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if !parentExisted {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            }
            guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw SmokeError("cli.output_create_failed", "The JSONL output file could not be created.")
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            file = try FileHandle(forWritingTo: url)
        }
    }

    func registerSecret(_ secret: String) {
        scanner.registerSecret(secret)
    }

    func emit<Payload: Encodable>(_ payload: Payload, event: String, status: String = "PASS", testId: String? = nil) {
        let event = JSONLEvent(schemaVersion: 1, runId: runId, command: command, event: event,
                               status: status, testId: testId, data: payload)
        do {
            let data = try encoder.encode(event)
            try write(data)
        } catch {
            lock.lock()
            failure = error as? SmokeError ?? SmokeError("output.encode_failed", "A JSONL record could not be encoded.")
            lock.unlock()
            writeFailure()
        }
    }

    func emit(error: Error) {
        let domain = error as? any DomainError
        let code = (error as? SmokeError)?.code ?? domain?.code ?? "smoke.unexpected_error"
        let rawMessage = (error as? SmokeError)?.message ?? domain?.message
            ?? (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        let redacted = scanner.redact(rawMessage)
        let message = scanner.scan(scanView(redacted)).isEmpty ? redacted : "Sensitive error details were withheld."
        let payload = ErrorPayload(code: code,
                                   message: message,
                                   userImpact: domain?.userImpact,
                                   recoveryActions: (domain?.recoveryActions ?? []).map(\.rawValue),
                                   operation: domain?.diagnosticContext.operation,
                                   rules: (error as? SmokeError)?.rules ?? [])
        emit(payload, event: "error", status: "FAIL")
        if let smoke = error as? SmokeError {
            lock.lock()
            if failure == nil { failure = smoke }
            lock.unlock()
        } else {
            lock.lock()
            if failure == nil { failure = SmokeError(code, message) }
            lock.unlock()
        }
    }

    func writeRawJSON<Value: Encodable>(_ value: Value) {
        do {
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            defer { encoder.outputFormatting = [.sortedKeys] }
            try write(try encoder.encode(value))
        } catch {
            lock.lock()
            failure = error as? SmokeError ?? SmokeError("output.encode_failed", "A JSON value could not be encoded.")
            lock.unlock()
            writeFailure()
        }
    }

    func throwIfFailed() throws {
        lock.lock()
        let current = failure
        lock.unlock()
        if let current { throw current }
    }

    func close() {
        lock.lock()
        file?.closeFile()
        file = nil
        lock.unlock()
    }

    private func write(_ data: Data) throws {
        let text = String(decoding: data, as: UTF8.self)
        var output = data
        let findings = scanner.scan(scanView(text))
        if !findings.isEmpty {
            let redacted = scanner.redact(text)
            let remaining = scanner.scan(scanView(redacted))
            guard remaining.isEmpty else {
                throw SmokeError("output.secret_detected", "A JSONL record was withheld because the secret scanner found sensitive content.",
                                 rules: remaining.map(\.ruleID))
            }
            output = Data(redacted.utf8)
        }
        lock.lock()
        defer { lock.unlock() }
        var line = output
        line.append(0x0A)
        stdout.write(line)
        file?.write(line)
        try? file?.synchronize()
    }

    private func writeFailure() {
        lock.lock()
        let rules = failure?.rules ?? []
        lock.unlock()
        let payload = ErrorPayload(code: "output.secret_detected",
                                   message: "A JSONL record was withheld because the secret scanner found sensitive content.",
                                   userImpact: nil, recoveryActions: ["exportDiagnostics"], operation: "output.write",
                                   rules: rules)
        let event = JSONLEvent(schemaVersion: 1, runId: runId, command: command, event: "error",
                               status: "FAIL", testId: nil, data: payload)
        guard let data = try? encoder.encode(event) else { return }
        lock.lock()
        defer { lock.unlock() }
        var line = data
        line.append(0x0A)
        stdout.write(line)
        file?.write(line)
    }

    private func scanView(_ text: String) -> String {
        var output = RedactionScanCommand.maskIntegrity(text)
        let safeFieldPatterns = [
            #""(?:currentPackage|packageName)"\s*:\s*"[^"]+""#,
            #""installKey"\s*:\s*"[^"]+""#,
            #""(?:lockfileHash|optionalDependencySetHash|scriptSetHash|manifestHash|generationManifestHash|sha256|shasum)"\s*:\s*"[^"]+""#
        ]
        for pattern in safeFieldPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                output = regex.stringByReplacingMatches(in: output,
                                                         range: NSRange(output.startIndex..., in: output),
                                                         withTemplate: "\"[SAFE_IDENTIFIER]\"")
            }
        }
        return output
    }
}

final class TemporaryRoot: @unchecked Sendable {
    let url: URL
    let ownsRoot: Bool
    private let retainRoot: Bool

    init(explicitPath: String?, keepRoot: Bool) throws {
        if let explicitPath {
            guard explicitPath.hasPrefix("/"), !explicitPath.contains("\0") else {
                throw SmokeError("smoke.root_invalid", "The explicit root must be an absolute path.", exitCode: 2)
            }
            url = URL(fileURLWithPath: explicitPath, isDirectory: true)
            ownsRoot = false
            retainRoot = true
        } else {
            url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            ownsRoot = true
            retainRoot = keepRoot
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        var status = stat()
        guard lstat(url.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else {
            throw SmokeError("smoke.root_unsafe", "The smoke root is not a real directory.")
        }
    }

    var path: AbsolutePath { AbsolutePath(validating: url.path)! }
    var isRetained: Bool { !ownsRoot || retainRoot }

    func cleanup() {
        guard ownsRoot, !retainRoot else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

actor MemoryKeychain: KeychainStoring {
    private var storage: [KeychainDescriptor: Data] = [:]

    func read(_ descriptor: KeychainDescriptor) throws -> Data? { storage[descriptor] }

    func write(_ data: Data, for descriptor: KeychainDescriptor) throws {
        storage[descriptor] = data
    }

    func delete(_ descriptor: KeychainDescriptor) throws {
        storage.removeValue(forKey: descriptor)
    }
}

enum FileHasher {
    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func permissions(_ url: URL) throws -> UInt16 {
        var status = stat()
        guard lstat(url.path, &status) == 0 else {
            throw SmokeError("smoke.stat_failed", "A file could not be inspected.")
        }
        return UInt16(status.st_mode & 0o777)
    }
}

struct SmokeCLI {
    static func run() async -> Int32 {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let runId = UUID().uuidString.lowercased()
        var activeWriter: JSONLWriter?
        do {
            if arguments.isEmpty {
                throw SmokeError("cli.command_required", "A subcommand is required.", exitCode: 2)
            }
            if arguments[0] == "--help" || arguments[0] == "help" {
                return printHelp(runId: runId)
            }
            let command = arguments[0]
            let options = try CLIOptions(Array(arguments.dropFirst()))
            let writer = try JSONLWriter(runId: runId, command: command,
                                         outputPath: command == "evidence" ? nil : options.value("out"))
            activeWriter = writer
            let status: Int32
            switch command {
            case "selftest":
                try options.validate(allowed: ["out", "root", "keep-root", "help"])
                status = await runSelftest(options: options, writer: writer)
            case "catalog":
                try options.validate(allowed: ["out", "format", "help"])
                status = runCatalog(options: options, writer: writer)
            case "registry":
                try options.validate(allowed: ["out", "root", "channel", "exact", "list", "all", "registry-url", "help"])
                status = try await RegistryCommand.run(options: options, writer: writer)
            case "install":
                try options.validate(allowed: ["out", "root", "keep-root", "release", "channel", "exact", "registry-url", "fault", "approve-scripts", "help"])
                status = try await InstallCommand.run(options: options, writer: writer)
            case "lifecycle":
                try options.validate(allowed: ["out", "root", "keep-root", "scenario", "force", "help"])
                status = try await LifecycleCommand.run(options: options, writer: writer)
            case "auth":
                try options.validate(allowed: ["out", "scenario", "help"])
                status = try await AuthCommand.run(options: options, writer: writer)
            case "update":
                try options.validate(allowed: ["out", "root", "keep-root", "scenario", "from", "to", "fault", "help"])
                status = try await UpdateCommand.run(options: options, writer: writer)
            case "evidence":
                try options.validate(allowed: ["out", "input", "package-root", "help"])
                status = try await EvidenceCommand.run(options: options, writer: writer, runId: runId)
            case "redaction-scan":
                try options.validate(allowed: ["out", "input", "help"])
                status = try await RedactionScanCommand.run(options: options, writer: writer)
            case "self-update":
                try options.validate(allowed: ["out", "app", "feed", "help"])
                status = await runSelfUpdate(options: options, writer: writer)
            case "live":
                try options.validate(allowed: ["out", "root", "keep-root", "helper", "open-browser", "help"])
                status = try await LiveCommand.run(options: options, writer: writer)
            default:
                throw SmokeError("cli.unknown_command", "The requested subcommand is not supported.", exitCode: 2)
            }
            try writer.throwIfFailed()
            writer.close()
            activeWriter = nil
            return status
        } catch {
            if let writer = activeWriter {
                writer.emit(error: error)
                writer.close()
            } else {
                emitFallback(error: error, runId: runId, command: arguments.first ?? "dsh-smoke")
            }
            return (error as? SmokeError)?.exitCode ?? 1
        }
    }

    private static func printHelp(runId: String) -> Int32 {
        struct Help: Encodable {
            let schemaVersion = 1
            let runId: String
            let command: String
            let event = "help"
            let status = "PASS"
            let commands: [String]
            let output: String
        }
        let value = Help(runId: runId, command: "dsh-smoke",
                         commands: ["selftest", "catalog", "registry", "install", "lifecycle", "auth", "update", "evidence", "redaction-scan", "self-update", "live"],
                         output: "JSONL on stdout; --out mirrors records to a 0600 file")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        if let data = try? encoder.encode(value) { FileHandle.standardOutput.write(data + Data([0x0A])) }
        return 0
    }
}

private func emitFallback(error: Error, runId: String, command: String) {
    let domain = error as? any DomainError
    let smoke = error as? SmokeError
    let payload = ErrorPayload(code: smoke?.code ?? domain?.code ?? "smoke.unexpected_error",
                               message: smoke?.message ?? "The command failed before a safe diagnostic context was available.",
                               userImpact: domain?.userImpact,
                               recoveryActions: (domain?.recoveryActions ?? []).map(\.rawValue),
                               operation: domain?.diagnosticContext.operation,
                               rules: smoke?.rules ?? [])
    let event = JSONLEvent(schemaVersion: 1, runId: runId, command: command, event: "error",
                           status: "FAIL", testId: nil, data: payload)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if var data = try? encoder.encode(event) {
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}

private struct SelftestResult: Encodable {
    let testId: String
    let status: String
    let durationMs: Double
    let assertions: [String]
    let errorCode: String?
    let message: String?
}

private struct SelftestSummary: Encodable {
    let status: String
    let passed: Int
    let failed: Int
    let fixture: String
    let temporaryRootRetained: Bool
}

func runSelftest(options: CLIOptions, writer: JSONLWriter) async -> Int32 {
    let root: TemporaryRoot
    do {
        root = try TemporaryRoot(explicitPath: options.value("root"), keepRoot: options.flag("keep-root"))
    } catch {
        writer.emit(error: error)
        return 1
    }
    defer { root.cleanup() }
    var passed = 0
    var failed = 0

    func check(_ id: String, _ body: @escaping @Sendable () async throws -> [String]) async {
        let started = ContinuousClock.now
        do {
            let assertions = try await body()
            let elapsed = started.duration(to: ContinuousClock.now)
            let milliseconds = Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1e15
            writer.emit(SelftestResult(testId: id, status: "PASS", durationMs: milliseconds,
                                       assertions: assertions, errorCode: nil, message: nil),
                        event: "selftest-result", testId: id)
            passed += 1
        } catch {
            let elapsed = started.duration(to: ContinuousClock.now)
            let milliseconds = Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1e15
            let domain = error as? any DomainError
            let message = writer.scanner.redact((error as? SmokeError)?.message ?? domain?.message ?? "The fixture check failed.")
            let safeMessage = writer.scanner.scan(message).isEmpty ? message : "Sensitive fixture details were withheld."
            writer.emit(SelftestResult(testId: id, status: "FAIL", durationMs: milliseconds,
                                       assertions: [], errorCode: domain?.code ?? (error as? SmokeError)?.code ?? "selftest.failed",
                                       message: safeMessage),
                        event: "selftest-result", status: "FAIL", testId: id)
            failed += 1
        }
    }

    await check("SELFTEST-01") {
        let sample = SelftestSample(value: UUID().uuidString, observedAt: Date())
        let url = root.url.appendingPathComponent("atomic.json")
        try await AtomicFileWriter().writeAtomically(sample, to: url, permissions: .privateFile)
        let decoded = try JSONDecoder().decode(SelftestSample.self, from: Data(contentsOf: url))
        guard decoded.value == sample.value, try FileHasher.permissions(url) == 0o600 else {
            throw SmokeError("selftest.atomic_failed", "Atomic write/readback or file permissions were incorrect.")
        }
        return ["unique temporary root", "atomic JSON readback", "0600 evidence file"]
    }

    await check("SELFTEST-02") {
        let descriptor = LockDescriptor(path: root.path.appending("contention.lock")!, key: "selftest.lock", owner: "selftest")
        let first = FileLockRegistry()
        let second = FileLockRegistry()
        let lease = try await first.acquire(descriptor, mode: .exclusive)
        var contended = false
        do {
            _ = try await second.acquire(descriptor, mode: .exclusive)
        } catch {
            contended = true
        }
        await first.release(lease)
        guard contended else { throw SmokeError("selftest.lock_failed", "The second lock registrar did not contend.") }
        let retry = try await second.acquire(descriptor, mode: .exclusive)
        await second.release(retry)
        return ["kernel lock contention", "lock release and reacquire"]
    }

    await check("SELFTEST-03") {
        let bus = EventBus<Int>(capacity: 2)
        var subscriptions: [EventSubscription<Int>] = []
        for _ in 0..<3 { subscriptions.append(await bus.subscribe()) }
        for value in 0..<8 { await bus.publish(value) }
        let metrics = await bus.metrics
        guard metrics.subscriberCount == 3, metrics.droppedEventCount > 0 else {
            throw SmokeError("selftest.event_bus_failed", "The bounded event bus did not report independent subscribers and drops.")
        }
        for subscription in subscriptions { await subscription.cancel() }
        return ["three independent subscribers", "bounded drop accounting", "subscription cancellation"]
    }

    await check("SELFTEST-04") {
        return try await RegistryCommand.selftest()
    }

    await check("SELFTEST-05") {
        return try await AuthCommand.selftest(writer: writer)
    }

    await check("SELFTEST-06") {
        return try await LifecycleCommand.selftest(root: root)
    }

    await check("SELFTEST-07") {
        let token = "smoke-token-" + UUID().uuidString
        let cookie = "smoke-cookie-" + UUID().uuidString
        let key = "sk-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let grant = "grant-" + UUID().uuidString
        for secret in [token, cookie, key, grant] { writer.registerSecret(secret) }
        let raw = "token=\(token)\nCookie: \(cookie)\napi_key=\(key)\ngrant=\(grant)"
        let redacted = writer.scanner.redact(raw)
        guard writer.scanner.scan(raw).count >= 4, writer.scanner.scan(redacted).isEmpty else {
            throw SmokeError("selftest.redaction_failed", "Canary detection or redaction was incomplete.")
        }
        return ["registered canary variants", "structured secret redaction", "zero redacted canary hits"]
    }

    let status = failed == 0 ? "PASS" : "FAIL"
    writer.emit(SelftestSummary(status: status, passed: passed, failed: failed,
                                fixture: "synthetic", temporaryRootRetained: root.isRetained),
                event: "selftest-summary", status: status)
    return failed == 0 ? 0 : 1
}

private struct SelftestSample: Codable, Sendable {
    let value: String
    let observedAt: Date
}

func runCatalog(options: CLIOptions, writer: JSONLWriter) -> Int32 {
    do {
        let entries = try TestCatalog.entries()
        if options.value("format") == "json" {
            writer.writeRawJSON(entries)
        } else if options.value("format") == nil || options.value("format") == "jsonl" {
            for entry in entries {
                writer.emit(entry, event: "catalog-entry", testId: entry.id)
            }
            let summary = CatalogSummary(status: "PASS", testCount: entries.filter { $0.kind == "test" }.count,
                                         manualCount: entries.filter { $0.kind == "manual" }.count,
                                         evidenceCount: entries.filter { $0.kind == "evidence" }.count,
                                         postMVPCount: entries.filter { $0.postMVP }.count)
            writer.emit(summary, event: "catalog-summary")
        } else {
            throw SmokeError("catalog.format_invalid", "Catalog format must be json or jsonl.", exitCode: 2)
        }
        return 0
    } catch {
        writer.emit(error: error)
        return (error as? SmokeError)?.exitCode ?? 1
    }
}

private struct CatalogSummary: Encodable {
    let status: String
    let testCount: Int
    let manualCount: Int
    let evidenceCount: Int
    let postMVPCount: Int
}
