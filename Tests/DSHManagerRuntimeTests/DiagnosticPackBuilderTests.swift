import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class DiagnosticPackBuilderTests: XCTestCase {
    func testDefaultPackExcludesCredentialsWebDataAndTokens() async throws {
        let root = try LoggingTemporaryRoot()
        let instanceID = InstanceID("instance-a")
        let credentials = root.url.appendingPathComponent("credentials")
        try FileManager.default.createDirectory(at: credentials, withIntermediateDirectories: true)
        try Data("credential-canary".utf8).write(to: credentials.appendingPathComponent(".credentials.yaml"))
        let webData = root.url.appendingPathComponent("logs/web-data/\(instanceID.rawValue)")
        try FileManager.default.createDirectory(at: webData, withIntermediateDirectories: true)
        try Data("cookie-canary".utf8).write(to: webData.appendingPathComponent("Cookies"))

        let store = RecordingLogStore()
        await store.append(loggingEvent(message: "safe diagnostic log", instanceID: instanceID))
        let builder = DiagnosticPackBuilder(root: AbsolutePath(root.url.path)!, logStore: store)
        let report = try await builder.export(DiagnosticExportRequest(instanceID: instanceID, includeLogs: true))

        XCTAssertFalse(report.includesCredentials)
        let manifestData = try Data(contentsOf: report.url.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(DiagnosticPackManifest.self, from: manifestData)
        XCTAssertFalse(manifest.includesCredentials)
        XCTAssertFalse(manifest.includesWebDataStore)
        XCTAssertFalse(manifest.includesToken)
        XCTAssertTrue(manifest.includesLogs)

        let names = try FileManager.default.contentsOfDirectory(atPath: report.url.path).sorted()
        XCTAssertEqual(names, ["README.txt", "evidence.json", "logs.jsonl", "manifest.json"])
        var packageText = ""
        for name in names {
            let data = try Data(contentsOf: report.url.appendingPathComponent(name))
            packageText += String(decoding: data, as: UTF8.self)
        }
        XCTAssertFalse(packageText.contains("credential-canary"))
        XCTAssertFalse(packageText.contains("cookie-canary"))
        XCTAssertFalse(packageText.contains("web-data"))
    }

    func testSecretHitRefusesExportAndRemovesPartialPackage() async throws {
        let root = try LoggingTemporaryRoot()
        let secret = "diagnostic-canary-1234567890"
        let store = RecordingLogStore()
        await store.append(loggingEvent(message: "token=\(secret)"))
        let builder = DiagnosticPackBuilder(root: AbsolutePath(root.url.path)!, logStore: store)
        await builder.registerSecret(secret)

        do {
            _ = try await builder.export(DiagnosticExportRequest(includeLogs: true))
            XCTFail("A secret hit must refuse diagnostic export")
        } catch DiagnosticPackError.secretDetected(let findings) {
            XCTAssertFalse(findings.isEmpty)
        }
        let diagnostics = root.url.appendingPathComponent("diagnostics")
        let packages = try FileManager.default.contentsOfDirectory(atPath: diagnostics.path)
        XCTAssertTrue(packages.isEmpty)
    }

    func testUserDataExportRequiresSeparateFlow() async throws {
        let root = try LoggingTemporaryRoot()
        let builder = DiagnosticPackBuilder(root: AbsolutePath(root.url.path)!, logStore: RecordingLogStore())
        do {
            _ = try await builder.export(DiagnosticExportRequest(includeUserData: true))
            XCTFail("Diagnostic packages must not include user data")
        } catch DiagnosticPackError.userDataExportNotSupported {
        }
    }
}
