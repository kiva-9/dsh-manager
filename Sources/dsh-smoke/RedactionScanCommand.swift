import CryptoKit
import Darwin
import DSHManagerCore
import DSHManagerRuntime
import Foundation

enum RedactionScanCommand {
    private static let maximumFileBytes = 32 * 1024 * 1024
    private static let maximumArchiveEntries = 10_000

    static func run(options: CLIOptions, writer: JSONLWriter) async throws -> Int32 {
        let inputs = options.allValues("input")
        guard !inputs.isEmpty else {
            throw SmokeError("redaction.input_required", "At least one --input path is required.", exitCode: 2)
        }
        let summary = try await scanInputs(inputs, scanner: writer.scanner)
        for (index, result) in summary.inputs.enumerated() {
            writer.emit(result, event: "redaction-input", status: result.findings.isEmpty ? "PASS" : "FAIL", testId: "T34")
            _ = index
        }
        writer.emit(summary, event: "redaction-summary", status: summary.status, testId: "T34")
        if !summary.complete { return 2 }
        return summary.findings.isEmpty ? 0 : 1
    }

    static func scanInputs(_ paths: [String], scanner: SecretScanner) async throws -> RedactionScanSummary {
        var inputs: [RedactionInputResult] = []
        var aggregate: [String: Int] = [:]
        var complete = true
        for path in paths {
            let url = URL(fileURLWithPath: path)
            var status = stat()
            guard lstat(url.path, &status) == 0, (status.st_mode & S_IFMT) != S_IFLNK else {
                throw SmokeError("redaction.input_missing", "An input path is missing or is a symbolic link.")
            }
            if (status.st_mode & S_IFMT) == S_IFDIR {
                let result = try scanDirectory(url, scanner: scanner, inputIndex: inputs.count)
                inputs.append(result.input)
                complete = complete && result.complete
                for finding in result.input.findings { aggregate[finding.ruleID, default: 0] += finding.count }
            } else if url.pathExtension.lowercased() == "zip" {
                let result = try await scanArchive(url, scanner: scanner, inputIndex: inputs.count)
                inputs.append(result.input)
                complete = complete && result.complete
                for finding in result.input.findings { aggregate[finding.ruleID, default: 0] += finding.count }
            } else {
                let result = try scanFile(url, scanner: scanner)
                let input = RedactionInputResult(inputIndex: inputs.count, sha256: result.sha256, fileCount: 1,
                                                 archiveEntries: nil, findings: result.findings, complete: result.complete)
                inputs.append(input)
                complete = complete && result.complete
                for finding in result.findings { aggregate[finding.ruleID, default: 0] += finding.count }
            }
        }
        let findings = aggregate.keys.sorted().map { SecretScannerFinding(ruleID: $0, count: aggregate[$0]!) }
        let scanComplete = complete
        let status = !scanComplete ? "FAIL" : (findings.isEmpty ? "PASS" : "FAIL")
        return RedactionScanSummary(status: status, inputCount: inputs.count, inputs: inputs,
                                    findings: findings, complete: scanComplete,
                                    maximumFileBytes: maximumFileBytes)
    }

    private static func scanDirectory(_ url: URL, scanner: SecretScanner, inputIndex: Int) throws -> (input: RedactionInputResult, complete: Bool) {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw SmokeError("redaction.directory_unreadable", "An input directory could not be enumerated.")
        }
        var findings: [String: Int] = [:]
        var fileHashes: [String] = []
        var fileCount = 0
        var complete = true
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            guard values.isRegularFile == true else { continue }
            let result = try scanFile(file, scanner: scanner)
            fileCount += 1
            fileHashes.append(result.sha256)
            complete = complete && result.complete
            for finding in result.findings { findings[finding.ruleID, default: 0] += finding.count }
        }
        let sorted = fileHashes.sorted()
        var hash = SHA256()
        for value in sorted { hash.update(data: Data(value.utf8)) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let input = RedactionInputResult(inputIndex: inputIndex, sha256: digest, fileCount: fileCount, archiveEntries: nil,
                                         findings: findings.keys.sorted().map { SecretScannerFinding(ruleID: $0, count: findings[$0]!) },
                                         complete: complete)
        return (input, complete)
    }

    private static func scanFile(_ url: URL, scanner: SecretScanner) throws -> (sha256: String, findings: [SecretScannerFinding], complete: Bool) {
        let digest = try FileHasher.sha256(url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maximumFileBytes else {
            return (digest, [], false)
        }
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        return (digest, scanner.scan(maskIntegrity(text)), true)
    }

    private static func scanArchive(_ url: URL, scanner: SecretScanner, inputIndex: Int) async throws -> (input: RedactionInputResult, complete: Bool) {
        let archiveHash = try FileHasher.sha256(url)
        let listing = try runCaptured(executable: "/usr/bin/unzip", arguments: ["-Z1", url.path], maximumBytes: 4 * 1024 * 1024)
        guard listing.status == 0, !listing.truncated else { throw SmokeError("redaction.zip_list_failed", "The ZIP central directory could not be read completely.") }
        let entries = String(decoding: listing.data, as: UTF8.self).components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard entries.count <= maximumArchiveEntries else {
            return (RedactionInputResult(inputIndex: inputIndex, sha256: archiveHash, fileCount: 0, archiveEntries: entries.count,
                                         findings: [], complete: false), false)
        }
        var findings: [String: Int] = [:]
        var fileHashes: [String] = []
        var complete = true
        var fileCount = 0
        for entry in entries {
            guard !entry.hasPrefix("/"), !entry.split(separator: "/").contains(".."), !entry.contains("\0") else {
                throw SmokeError("redaction.zip_path_rejected", "The ZIP contains an unsafe entry path.")
            }
            if entry.hasSuffix("/") { continue }
            let output = try runCaptured(executable: "/usr/bin/unzip", arguments: ["-p", url.path, entry],
                                         maximumBytes: maximumFileBytes + 1)
            guard output.status == 0 else { throw SmokeError("redaction.zip_read_failed", "A ZIP entry could not be read.") }
            fileCount += 1
            guard !output.truncated, output.data.count <= maximumFileBytes else {
                complete = false
                continue
            }
            let digest = SHA256.hash(data: output.data).map { String(format: "%02x", $0) }.joined()
            fileHashes.append(digest)
            let text = String(decoding: output.data, as: UTF8.self)
            for finding in scanner.scan(maskIntegrity(text)) { findings[finding.ruleID, default: 0] += finding.count }
        }
        var hash = SHA256()
        hash.update(data: Data(archiveHash.utf8))
        for value in fileHashes.sorted() { hash.update(data: Data(value.utf8)) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let input = RedactionInputResult(inputIndex: inputIndex, sha256: digest, fileCount: fileCount, archiveEntries: entries.count,
                                         findings: findings.keys.sorted().map { SecretScannerFinding(ruleID: $0, count: findings[$0]!) },
                                         complete: complete)
        return (input, complete)
    }

    static func maskIntegrity(_ text: String) -> String {
        var output = text
        if let regex = try? NSRegularExpression(pattern: #"sha512-[^"]+"#) {
            output = regex.stringByReplacingMatches(in: output, range: NSRange(output.startIndex..., in: output),
                                                     withTemplate: "sha512-[INTEGRITY]")
        }
        if let regex = try? NSRegularExpression(pattern: #"("etag"\s*:\s*)"(?:\\.|[^"\\])*""#) {
            output = regex.stringByReplacingMatches(in: output, range: NSRange(output.startIndex..., in: output),
                                                     withTemplate: #"$1"[ETAG]""#)
        }
        if let regex = try? NSRegularExpression(pattern: #"(?im)(etag\s*:\s*)[^\r\n]+"#) {
            output = regex.stringByReplacingMatches(in: output, range: NSRange(output.startIndex..., in: output),
                                                     withTemplate: "$1[ETAG]")
        }
        return output
    }
}

struct RedactionInputResult: Encodable, Sendable {
    let inputIndex: Int
    let sha256: String
    let fileCount: Int
    let archiveEntries: Int?
    let findings: [SecretScannerFinding]
    let complete: Bool
}

struct RedactionScanSummary: Encodable, Sendable {
    let status: String
    let inputCount: Int
    let inputs: [RedactionInputResult]
    let findings: [SecretScannerFinding]
    let complete: Bool
    let maximumFileBytes: Int
}

struct CapturedOutput: Sendable {
    let status: Int32
    let data: Data
    let truncated: Bool
}

func runCaptured(executable: String, arguments: [String], maximumBytes: Int = 1024 * 1024) throws -> CapturedOutput {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        throw SmokeError("redaction.command_launch_failed", "A local scanning command could not be launched.")
    }
    let handle = pipe.fileHandleForReading
    var data = Data()
    var truncated = false
    while true {
        let chunk = try handle.read(upToCount: min(64 * 1024, maximumBytes + 1 - data.count)) ?? Data()
        if chunk.isEmpty { break }
        data.append(chunk)
        if data.count > maximumBytes {
            data.removeLast(data.count - maximumBytes)
            truncated = true
            if process.isRunning { process.terminate() }
            break
        }
    }
    process.waitUntilExit()
    try? handle.close()
    return CapturedOutput(status: process.terminationStatus, data: data, truncated: truncated)
}
