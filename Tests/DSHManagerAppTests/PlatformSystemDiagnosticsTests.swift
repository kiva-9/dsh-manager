import XCTest
import Foundation
import DSHManagerCore
@testable import DSHManagerPlatform

final class PlatformSystemDiagnosticsTests: XCTestCase {
    func testOperatingSystemParserKeepsOnlyAllowlistedFields() {
        let evidence = OperatingSystemEvidence.parse(
            "ProductName:\tmacOS\nProductVersion:\t14.0\nBuildVersion:\t23A000\nSecret=platform-test-secret-canary\n"
        )

        XCTAssertEqual(evidence.productName, "macOS")
        XCTAssertEqual(evidence.productVersion, "14.0")
        XCTAssertEqual(evidence.buildVersion, "23A000")
    }

    func testProcessParserExcludesArgumentsAndUnknownExecutables() {
        let evidence = ProcessEvidence.parse(
            """
            100 1 DSHManager
            101 100 /Applications/DSH Manager.app/Contents/MacOS/DSHNodeHelper
            102 1 /usr/bin/platform-test-secret-canary --token=platform-test-token-canary
            """
        )

        XCTAssertEqual(evidence.map(\.pid), [100, 101])
        XCTAssertEqual(evidence.map(\.executableName), ["DSHManager", "DSHNodeHelper"])
        XCTAssertFalse(String(describing: evidence).contains("platform-test-secret-canary"))
    }

    func testSignatureMappingDistinguishesDeveloperIDAdHocAndFailure() {
        let developer = CodeSignatureEvidence.parse(
            exitStatus: 0,
            output: "Identifier=com.example.manager\nTeamIdentifier=TEAM123\nAuthority=Developer ID Application: Example (TEAM123)\nCDHash=abc123\nSecret=platform-test-secret-canary\n"
        )
        let adHoc = CodeSignatureEvidence.parse(
            exitStatus: 0,
            output: "Identifier=com.example.manager\nAuthority=adhoc\nCDHash=def456\n"
        )
        let failed = CodeSignatureEvidence.parse(exitStatus: 1, output: "platform-test-secret-canary")

        XCTAssertEqual(developer.status, .developerID)
        XCTAssertEqual(developer.teamIdentifier, "TEAM123")
        XCTAssertEqual(developer.cdHash, "abc123")
        XCTAssertFalse(String(describing: developer).contains("platform-test-secret-canary"))
        XCTAssertEqual(adHoc.status, .adHoc)
        XCTAssertEqual(failed.status, .unavailable)
        XCTAssertNil(failed.identifier)
    }

    func testDiagnosticRedactorRemovesURLsHomePathsAndControlCharacters() {
        let redacted = DiagnosticRedactor.redact(
            "https://example.test/?token=platform-test-secret-canary\n/Users/example/private/file\u{00}"
        )

        XCTAssertFalse(redacted.contains("platform-test-secret-canary"))
        XCTAssertFalse(redacted.contains("https://"))
        XCTAssertFalse(redacted.contains("/Users/"))
        XCTAssertFalse(redacted.contains("\u{00}"))
        XCTAssertTrue(redacted.contains("[link]"))
        XCTAssertTrue(redacted.contains("[path]"))
    }

    func testCollectionProducesReproducibleRedactedSnapshot() async throws {
        let runner = PlatformFakeDiagnosticRunner()
        let diagnostics = SystemDiagnostics(
            runner: runner,
            now: { Date(timeIntervalSince1970: 2_000) }
        )

        let snapshot = await diagnostics.collect(bundleURL: URL(fileURLWithPath: "/tmp/Test.app"))
        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)

        XCTAssertEqual(snapshot.collectedAt, Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(snapshot.operatingSystem.productVersion, "14.0")
        XCTAssertEqual(snapshot.toolchain.sdkVersion, "14.0")
        XCTAssertEqual(snapshot.architecture, "arm64")
        XCTAssertEqual(snapshot.processes.map(\.pid), [100])
        XCTAssertEqual(snapshot.signature?.status, .developerID)
        XCTAssertEqual(snapshot.commands.count, 9)
        XCTAssertTrue(snapshot.warnings.isEmpty)
        XCTAssertFalse(encoded.contains("platform-test-secret-canary"))
        XCTAssertFalse(encoded.contains("--token"))
        let commands = await runner.commands
        XCTAssertTrue(commands.allSatisfy { !$0.executable.contains("sh") })
        XCTAssertTrue(commands.contains { $0.executable == "/usr/bin/codesign" })
    }

    func testCollectionReportsUnavailableCommandsWithoutThrowing() async {
        let runner = PlatformFailingDiagnosticRunner()
        let diagnostics = SystemDiagnostics(runner: runner)

        let snapshot = await diagnostics.collect(bundleURL: URL(fileURLWithPath: "/tmp/Test.app"))

        XCTAssertEqual(snapshot.commands.count, 9)
        XCTAssertTrue(snapshot.commands.allSatisfy { $0.exitStatus == -1 })
        XCTAssertEqual(snapshot.warnings.count, 9)
        XCTAssertNil(snapshot.toolchain.swiftVersion)
        XCTAssertNil(snapshot.signature)
        XCTAssertTrue(snapshot.processes.isEmpty)
    }
}

private actor PlatformFakeDiagnosticRunner: DiagnosticCommandRunning {
    private(set) var commands: [DiagnosticCommand] = []

    func run(_ command: DiagnosticCommand) async throws -> DiagnosticCommandOutput {
        commands.append(command)
        switch command.executable {
        case "/usr/bin/sw_vers":
            return output("ProductName:\tmacOS\nProductVersion:\t14.0\nBuildVersion:\t23A000\n")
        case "/usr/bin/xcode-select":
            return output("/Library/Developer/CommandLineTools\n")
        case "/usr/bin/xcrun":
            if command.arguments.contains("--show-sdk-path") {
                return output("/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk\n")
            }
            if command.arguments.contains("--show-sdk-version") {
                return output("14.0\n")
            }
            return output("Apple Swift version 6.2\nTarget: arm64-apple-macosx14.0\n")
        case "/usr/bin/uname":
            return output("arm64\n")
        case "/usr/sbin/sysctl":
            return output("Mac16,10\n")
        case "/bin/ps":
            return output("100 1 DSHManager\n101 1 /usr/bin/platform-test-secret-canary --token=platform-test-token-canary\n")
        case "/usr/bin/codesign":
            return DiagnosticCommandOutput(
                exitStatus: 0,
                standardOutput: "",
                standardError: "Identifier=com.example.manager\nTeamIdentifier=TEAM123\nAuthority=Developer ID Application: Example (TEAM123)\nCDHash=abc123\nSecret=platform-test-secret-canary\n"
            )
        default:
            throw DiagnosticCommandError.launchFailed
        }
    }

    private func output(_ value: String) -> DiagnosticCommandOutput {
        DiagnosticCommandOutput(exitStatus: 0, standardOutput: value, standardError: "")
    }
}

private actor PlatformFailingDiagnosticRunner: DiagnosticCommandRunning {
    func run(_ command: DiagnosticCommand) async throws -> DiagnosticCommandOutput {
        throw DiagnosticCommandError.launchFailed
    }
}
