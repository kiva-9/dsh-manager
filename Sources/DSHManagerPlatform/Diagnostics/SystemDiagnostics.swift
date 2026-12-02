import Foundation
import AppKit

public struct OperatingSystemEvidence: Sendable, Codable, Hashable {
    public let productName: String?
    public let productVersion: String?
    public let buildVersion: String?

    static func parse(_ output: String) -> OperatingSystemEvidence {
        var values: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            values[key] = DiagnosticRedactor.redact(value)
        }
        return OperatingSystemEvidence(
            productName: values["ProductName"],
            productVersion: values["ProductVersion"],
            buildVersion: values["BuildVersion"]
        )
    }
}

public struct ToolchainEvidence: Sendable, Codable, Hashable {
    public let swiftVersion: String?
    public let developerDirectory: String?
    public let sdkPath: String?
    public let sdkVersion: String?
}

public struct DiskEvidence: Sendable, Codable, Hashable {
    public let totalBytes: Int64?
    public let availableBytes: Int64?
    public let importantUsageAvailableBytes: Int64?
}

public struct ProcessEvidence: Sendable, Codable, Hashable {
    public let pid: Int32
    public let parentPID: Int32
    public let executableName: String

    static func parse(_ output: String) -> [ProcessEvidence] {
        let allowedNames: Set<String> = ["DSHManager", "DSHNodeHelper", "node", "dsh"]
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3,
                  let pid = Int32(fields[0]),
                  let parentPID = Int32(fields[1]) else { return nil }
            let executable = fields.dropFirst(2).joined(separator: " ")
            let name = URL(fileURLWithPath: executable).lastPathComponent
            guard allowedNames.contains(name) else { return nil }
            return ProcessEvidence(pid: pid, parentPID: parentPID, executableName: DiagnosticRedactor.redact(name))
        }
        .sorted { $0.pid < $1.pid }
    }
}

public enum CodeSignatureStatus: String, Sendable, Codable, Hashable {
    case signed
    case adHoc
    case developerID
    case unavailable
}

public struct CodeSignatureEvidence: Sendable, Codable, Hashable {
    public let status: CodeSignatureStatus
    public let identifier: String?
    public let teamIdentifier: String?
    public let cdHash: String?
    public let authorities: [String]

    static func parse(exitStatus: Int32, output: String) -> CodeSignatureEvidence {
        guard exitStatus == 0 else {
            return CodeSignatureEvidence(
                status: .unavailable,
                identifier: nil,
                teamIdentifier: nil,
                cdHash: nil,
                authorities: []
            )
        }

        var identifier: String?
        var teamIdentifier: String?
        var cdHash: String?
        var authorities: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let value = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard value.count == 2 else { continue }
            let key = value[0].trimmingCharacters(in: .whitespaces)
            let field = DiagnosticRedactor.redact(String(value[1]).trimmingCharacters(in: .whitespaces))
            switch key {
            case "Identifier": identifier = field
            case "TeamIdentifier": teamIdentifier = field
            case "CDHash": cdHash = field
            case "Authority": authorities.append(field)
            default: break
            }
        }

        let status: CodeSignatureStatus
        if authorities.contains(where: { $0.lowercased().contains("developer id application") }) {
            status = .developerID
        } else if authorities.contains(where: { $0.lowercased() == "adhoc" }) {
            status = .adHoc
        } else if identifier != nil || cdHash != nil {
            status = .signed
        } else {
            status = .unavailable
        }
        return CodeSignatureEvidence(
            status: status,
            identifier: identifier,
            teamIdentifier: teamIdentifier,
            cdHash: cdHash,
            authorities: authorities
        )
    }
}

public struct DiagnosticCommandResult: Sendable, Codable, Hashable {
    public let id: String
    public let exitStatus: Int32
    public let durationMilliseconds: Int64
}

public struct SystemDiagnosticsSnapshot: Sendable, Codable, Hashable {
    public let collectedAt: Date
    public let operatingSystem: OperatingSystemEvidence
    public let toolchain: ToolchainEvidence
    public let disk: DiskEvidence
    public let architecture: String?
    public let hardwareModel: String?
    public let processes: [ProcessEvidence]
    public let signature: CodeSignatureEvidence?
    public let commands: [DiagnosticCommandResult]
    public let warnings: [String]
}

public struct DiagnosticCommand: Sendable, Hashable {
    public let executable: String
    public let arguments: [String]
    public let timeout: TimeInterval

    public init(executable: String, arguments: [String] = [], timeout: TimeInterval = 15) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
    }
}

public struct DiagnosticCommandOutput: Sendable, Hashable {
    public let exitStatus: Int32
    public let standardOutput: String
    public let standardError: String
}

public protocol DiagnosticCommandRunning: Sendable {
    func run(_ command: DiagnosticCommand) async throws -> DiagnosticCommandOutput
}

public enum DiagnosticCommandError: Error, Sendable {
    case launchFailed
    case timedOut
}

enum DiagnosticRedactor {
    static func redact(_ input: String) -> String {
        var value = input.replacingOccurrences(
            of: #"(?i)\b(?:https?|ftp)://[^\s<>]+"#,
            with: "[link]",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"(?i)(/Users|/home)/[^\s,;]+"#,
            with: "[path]",
            options: .regularExpression
        )
        value = value.components(separatedBy: .controlCharacters)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(value.prefix(1_000))
    }
}

public struct LiveDiagnosticCommandRunner: DiagnosticCommandRunning {
    public init() {}

    public func run(_ command: DiagnosticCommand) async throws -> DiagnosticCommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let standardOutput = Pipe()
                let standardError = Pipe()
                let capture = CommandCapture()
                let finished = DispatchSemaphore(value: 0)

                process.executableURL = URL(fileURLWithPath: command.executable)
                process.arguments = command.arguments
                process.currentDirectoryURL = URL(fileURLWithPath: "/")
                process.environment = [
                    "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                    "LANG": "C",
                    "LC_ALL": "C"
                ]
                process.standardOutput = standardOutput
                process.standardError = standardError
                process.terminationHandler = { _ in finished.signal() }
                standardOutput.fileHandleForReading.readabilityHandler = { handle in
                    capture.append(handle.availableData, stream: .standardOutput)
                }
                standardError.fileHandleForReading.readabilityHandler = { handle in
                    capture.append(handle.availableData, stream: .standardError)
                }

                do {
                    try process.run()
                } catch {
                    standardOutput.fileHandleForReading.readabilityHandler = nil
                    standardError.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: DiagnosticCommandError.launchFailed)
                    return
                }

                if finished.wait(timeout: .now() + command.timeout) == .timedOut {
                    process.terminate()
                    _ = finished.wait(timeout: .now() + 1)
                    standardOutput.fileHandleForReading.readabilityHandler = nil
                    standardError.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: DiagnosticCommandError.timedOut)
                    return
                }

                standardOutput.fileHandleForReading.readabilityHandler = nil
                standardError.fileHandleForReading.readabilityHandler = nil
                capture.append(standardOutput.fileHandleForReading.readDataToEndOfFile(), stream: .standardOutput)
                capture.append(standardError.fileHandleForReading.readDataToEndOfFile(), stream: .standardError)
                let output = capture.snapshot()
                continuation.resume(returning: DiagnosticCommandOutput(
                    exitStatus: process.terminationStatus,
                    standardOutput: String(decoding: output.standardOutput, as: UTF8.self),
                    standardError: String(decoding: output.standardError, as: UTF8.self)
                ))
            }
        }
    }
}

private enum DiagnosticStream: Sendable {
    case standardOutput
    case standardError
}

/// Both readability handlers may append concurrently; every buffer access is protected by `lock`.
private final class CommandCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var standardOutput = Data()
    private var standardError = Data()

    func append(_ data: Data, stream: DiagnosticStream) {
        lock.lock()
        switch stream {
        case .standardOutput: standardOutput.append(data)
        case .standardError: standardError.append(data)
        }
        lock.unlock()
    }

    func snapshot() -> (standardOutput: Data, standardError: Data) {
        lock.lock()
        defer { lock.unlock() }
        return (standardOutput, standardError)
    }
}

public actor SystemDiagnostics {
    private let runner: any DiagnosticCommandRunning
    private let now: @Sendable () -> Date

    public init(
        runner: any DiagnosticCommandRunning = LiveDiagnosticCommandRunner(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.runner = runner
        self.now = now
    }

    public func collect(bundleURL: URL? = nil) async -> SystemDiagnosticsSnapshot {
        let collectedAt = now()
        var commands: [DiagnosticCommandResult] = []
        var warnings: [String] = []

        let osOutput = await execute(
            DiagnosticCommand(executable: "/usr/bin/sw_vers"),
            id: "sw_vers",
            commands: &commands,
            warnings: &warnings
        )
        let developerOutput = await execute(
            DiagnosticCommand(executable: "/usr/bin/xcode-select", arguments: ["-p"]),
            id: "developer_directory",
            commands: &commands,
            warnings: &warnings
        )
        let sdkPathOutput = await execute(
            DiagnosticCommand(executable: "/usr/bin/xcrun", arguments: ["--sdk", "macosx", "--show-sdk-path"]),
            id: "sdk_path",
            commands: &commands,
            warnings: &warnings
        )
        let sdkVersionOutput = await execute(
            DiagnosticCommand(executable: "/usr/bin/xcrun", arguments: ["--sdk", "macosx", "--show-sdk-version"]),
            id: "sdk_version",
            commands: &commands,
            warnings: &warnings
        )
        let swiftOutput = await execute(
            DiagnosticCommand(executable: "/usr/bin/xcrun", arguments: ["swift", "--version"]),
            id: "swift_version",
            commands: &commands,
            warnings: &warnings
        )
        let architectureOutput = await execute(
            DiagnosticCommand(executable: "/usr/bin/uname", arguments: ["-m"]),
            id: "architecture",
            commands: &commands,
            warnings: &warnings
        )
        let hardwareOutput = await execute(
            DiagnosticCommand(executable: "/usr/sbin/sysctl", arguments: ["-n", "hw.model"]),
            id: "hardware_model",
            commands: &commands,
            warnings: &warnings
        )
        let processOutput = await execute(
            DiagnosticCommand(executable: "/bin/ps", arguments: ["-axo", "pid=,ppid=,comm="]),
            id: "processes",
            commands: &commands,
            warnings: &warnings
        )
        let targetBundleURL = bundleURL ?? NSRunningApplication.current.bundleURL ?? Bundle.main.bundleURL
        let signatureOutput = await execute(
            DiagnosticCommand(
                executable: "/usr/bin/codesign",
                arguments: ["-d", "--verbose=4", targetBundleURL.path]
            ),
            id: "signature",
            commands: &commands,
            warnings: &warnings
        )

        let toolchain = ToolchainEvidence(
            swiftVersion: swiftOutput.flatMap(Self.firstLine),
            developerDirectory: developerOutput.flatMap(Self.firstLine),
            sdkPath: sdkPathOutput.flatMap(Self.firstLine),
            sdkVersion: sdkVersionOutput.flatMap(Self.firstLine)
        )
        let signature = signatureOutput.map { output in
            CodeSignatureEvidence.parse(exitStatus: output.exitStatus, output: Self.combinedOutput(output))
        }

        return SystemDiagnosticsSnapshot(
            collectedAt: collectedAt,
            operatingSystem: OperatingSystemEvidence.parse(osOutput.map(Self.combinedOutput) ?? ""),
            toolchain: toolchain,
            disk: diskEvidence(),
            architecture: architectureOutput.flatMap(Self.firstLine),
            hardwareModel: hardwareOutput.flatMap(Self.firstLine),
            processes: processOutput.map { ProcessEvidence.parse(Self.combinedOutput($0)) } ?? [],
            signature: signature,
            commands: commands,
            warnings: Array(Set(warnings)).sorted()
        )
    }

    private func execute(
        _ command: DiagnosticCommand,
        id: String,
        commands: inout [DiagnosticCommandResult],
        warnings: inout [String]
    ) async -> DiagnosticCommandOutput? {
        let startedAt = now()
        do {
            let output = try await runner.run(command)
            let duration = max(0, now().timeIntervalSince(startedAt))
            commands.append(DiagnosticCommandResult(
                id: id,
                exitStatus: output.exitStatus,
                durationMilliseconds: Int64((duration * 1_000).rounded())
            ))
            if output.exitStatus != 0 { warnings.append("\(id).failed") }
            return output
        } catch {
            let duration = max(0, now().timeIntervalSince(startedAt))
            commands.append(DiagnosticCommandResult(
                id: id,
                exitStatus: -1,
                durationMilliseconds: Int64((duration * 1_000).rounded())
            ))
            warnings.append("\(id).unavailable")
            return nil
        }
    }

    private func diskEvidence() -> DiskEvidence {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: home.path)
        let total = (attributes?[.systemSize] as? NSNumber)?.int64Value
        let available = (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        let importantAvailable = try? home.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage
        return DiskEvidence(
            totalBytes: total,
            availableBytes: available,
            importantUsageAvailableBytes: importantAvailable
        )
    }

    private static func combinedOutput(_ output: DiagnosticCommandOutput) -> String {
        [output.standardOutput, output.standardError]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func firstLine(_ output: DiagnosticCommandOutput) -> String? {
        let line = combinedOutput(output)
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)
        return line.map { DiagnosticRedactor.redact($0) }
    }
}
