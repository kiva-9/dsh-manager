import DSHManagerCore
import DSHManagerStorage
import Foundation

enum EvidenceCommand {
    static func run(options: CLIOptions, writer: JSONLWriter, runId: String) async throws -> Int32 {
        guard let output = options.value("out") else {
            throw SmokeError("evidence.output_required", "The --out option requires an evidence directory.", exitCode: 2)
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        let directoryExisted = FileManager.default.fileExists(atPath: directory.path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if !directoryExisted {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        var directoryStatus = stat()
        guard lstat(directory.path, &directoryStatus) == 0, (directoryStatus.st_mode & S_IFMT) == S_IFDIR else {
            throw SmokeError("evidence.output_unsafe", "The evidence output is not a real directory.")
        }

        let environment = collectEnvironment(writer: writer)
        writer.emit(environment, event: "evidence-environment")
        let packageRoot = URL(fileURLWithPath: options.value("package-root") ?? FileManager.default.currentDirectoryPath,
                              isDirectory: true)
        let inputs = options.allValues("input")
        let hashes = try collectHashes(packageRoot: packageRoot, inputs: inputs)
        writer.emit(hashes, event: "evidence-hashes")
        let environmentURL = directory.appendingPathComponent("environment.json")
        let hashesURL = directory.appendingPathComponent("hashes.json")
        let atomic = AtomicFileWriter()
        try await atomic.writeAtomically(environment, to: environmentURL, permissions: .privateFile)
        try await atomic.writeAtomically(hashes, to: hashesURL, permissions: .privateFile)

        let scanPaths = [environmentURL.path, hashesURL.path] + inputs
        let scan = try await RedactionScanCommand.scanInputs(scanPaths, scanner: writer.scanner)
        let scanURL = directory.appendingPathComponent("secret-scan.json")
        try await atomic.writeAtomically(scan, to: scanURL, permissions: .privateFile)

        var blockers = environment.issues + hashes.issues
        if !scan.complete { blockers.append("One or more evidence inputs exceeded the safe scanning limit.") }
        if !scan.findings.isEmpty { blockers.append("The evidence secret scan detected sensitive patterns.") }
        var status = blockers.isEmpty ? "PASS" : "FAIL"
        let summary = EvidenceSummary(runId: runId, status: status, collectedAt: Date(),
                                      environmentCommandCount: environment.commands.count,
                                      hashedFileCount: hashes.entries.count, inputCount: inputs.count,
                                      secretFindingCount: scan.findings.reduce(0) { $0 + $1.count },
                                      scanComplete: scan.complete, blockers: blockers)
        let summaryURL = directory.appendingPathComponent("summary.jsonl")
        try writeJSONLine(summary, to: summaryURL)
        writer.emit(summary, event: "evidence-summary", status: status)

        var files = try [environmentURL, hashesURL, scanURL, summaryURL].map { try hashEntry(url: $0, label: $0.lastPathComponent) }
        let manifest = EvidenceManifest(schemaVersion: 1, runId: runId, createdAt: Date(), status: status,
                                        files: files, secretScan: scan)
        let manifestURL = directory.appendingPathComponent("manifest.json")
        try await atomic.writeAtomically(manifest, to: manifestURL, permissions: .privateFile)
        files.append(try hashEntry(url: manifestURL, label: manifestURL.lastPathComponent))
        let manifestScan = try await RedactionScanCommand.scanInputs([manifestURL.path], scanner: writer.scanner)
        if !manifestScan.findings.isEmpty || !manifestScan.complete {
            blockers.append("The final evidence manifest did not pass the secret scan.")
            status = "FAIL"
        }
        let result = EvidenceResult(status: status, directory: AbsolutePath(validating: directory.path)!,
                                    manifestPath: AbsolutePath(validating: manifestURL.path)!,
                                    manifestSHA256: try FileHasher.sha256(manifestURL),
                                    fileCount: files.count, secretFindingCount: scan.findings.reduce(0) { $0 + $1.count },
                                    blockers: blockers)
        writer.emit(result, event: "evidence-result", status: status)
        try writer.throwIfFailed()
        return status == "PASS" ? 0 : 1
    }

    private static func collectEnvironment(writer: JSONLWriter) -> EnvironmentEvidence {
        let commands: [(String, String, [String])] = [
            ("macos", "/usr/bin/sw_vers", []),
            ("architecture", "/usr/bin/uname", ["-m"]),
            ("hardware", "/usr/sbin/sysctl", ["-n", "hw.model"]),
            ("swift", "/usr/bin/swift", ["--version"]),
            ("developer_directory", "/usr/bin/xcode-select", ["-p"]),
            ("sdk", "/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"])
        ]
        var results: [EnvironmentCommand] = []
        var issues: [String] = []
        for (id, executable, arguments) in commands {
            do {
                let output = try runCaptured(executable: executable, arguments: arguments, maximumBytes: 1024 * 1024)
                let raw = String(decoding: output.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let redacted = writer.scanner.redact(raw)
                let safe = writer.scanner.scan(redacted).isEmpty ? redacted : "[WITHHELD]"
                results.append(EnvironmentCommand(id: id, exitStatus: output.status, output: safe))
                if output.status != 0 { issues.append("Environment command \(id) exited with status \(output.status).") }
            } catch {
                issues.append("Environment command \(id) could not be executed.")
                results.append(EnvironmentCommand(id: id, exitStatus: -1, output: "[UNAVAILABLE]"))
            }
        }
        return EnvironmentEvidence(collectedAt: Date(), commands: results, issues: issues)
    }

    private static func collectHashes(packageRoot: URL, inputs: [String]) throws -> HashEvidence {
        var entries: [HashEntry] = []
        var issues: [String] = []
        let packageURL = packageRoot.appendingPathComponent("Package.swift")
        if FileManager.default.fileExists(atPath: packageURL.path) {
            entries.append(try hashEntry(url: packageURL, label: "Package.swift"))
        } else {
            issues.append("Package.swift was not found at the selected package root.")
        }
        let sourceRoot = packageRoot.appendingPathComponent("Sources/dsh-smoke", isDirectory: true)
        if FileManager.default.fileExists(atPath: sourceRoot.path) {
            guard let enumerator = FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: [.isRegularFileKey]) else {
                throw SmokeError("evidence.source_unreadable", "The dsh-smoke source directory could not be enumerated.")
            }
            let files = enumerator.compactMap { $0 as? URL }.filter { url in
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.sorted { $0.path < $1.path }
            for file in files {
                let relative = String(file.path.dropFirst(sourceRoot.path.count + 1))
                entries.append(try hashEntry(url: file, label: "Sources/dsh-smoke/" + relative))
            }
        } else {
            issues.append("Sources/dsh-smoke was not found at the selected package root.")
        }
        for (index, input) in inputs.enumerated() {
            let url = URL(fileURLWithPath: input)
            var status = stat()
            guard lstat(url.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
                issues.append("Input \(index) is not a regular file and was not hashed.")
                continue
            }
            entries.append(try hashEntry(url: url, label: "input-\(index)"))
        }
        return HashEvidence(entries: entries, issues: issues)
    }

    private static func hashEntry(url: URL, label: String) throws -> HashEntry {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return HashEntry(path: label, sha256: try FileHasher.sha256(url), sizeBytes: size,
                         mode: try FileHasher.permissions(url))
    }

    private static func writeJSONLine<Value: Encodable>(_ value: Value, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(value)
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

private struct EnvironmentCommand: Encodable {
    let id: String
    let exitStatus: Int32
    let output: String
}

private struct EnvironmentEvidence: Encodable {
    let collectedAt: Date
    let commands: [EnvironmentCommand]
    let issues: [String]
}

private struct HashEntry: Encodable {
    let path: String
    let sha256: String
    let sizeBytes: Int64
    let mode: UInt16
}

private struct HashEvidence: Encodable {
    let entries: [HashEntry]
    let issues: [String]
}

private struct EvidenceSummary: Encodable {
    let runId: String
    let status: String
    let collectedAt: Date
    let environmentCommandCount: Int
    let hashedFileCount: Int
    let inputCount: Int
    let secretFindingCount: Int
    let scanComplete: Bool
    let blockers: [String]
}

private struct EvidenceManifest: Encodable {
    let schemaVersion: Int
    let runId: String
    let createdAt: Date
    let status: String
    let files: [HashEntry]
    let secretScan: RedactionScanSummary
}

private struct EvidenceResult: Encodable {
    let status: String
    let directory: AbsolutePath
    let manifestPath: AbsolutePath
    let manifestSHA256: String
    let fileCount: Int
    let secretFindingCount: Int
    let blockers: [String]
}
