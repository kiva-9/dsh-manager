import AppKit
import DSHManagerCore
import DSHManagerPlatform
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

enum LiveWebAcceptance {
    static func startLogging(events: EventBus<DSHManagerRuntime.ProcessEvent>, managerRoot: AbsolutePath) async -> LogStore {
        let logs = LogStore(root: managerRoot.appending("logs")!)
        let router = LogEventRouter(processEvents: events, logger: StructuredLogger(store: logs))
        await router.start()
        return logs
    }

    @MainActor
    static func verify(handle: ProcessHandle, evidence: CurrentLaunchStartupEvidence, health: any HealthProbing,
                       logs: LogStore, managerRoot: AbsolutePath, writer: JSONLWriter, openBrowser: Bool) async throws {
        guard let ready = await evidence.current(for: handle) else {
            throw SmokeError("live.web_ready_missing", "The current launch has no verified Web entry.")
        }
        writer.registerSecret(ready.startupToken)
        let transport = LiveHealthRequestPerformer()
        var wrongCredential = URLComponents(url: ready.cleanURL, resolvingAgainstBaseURL: false)!
        wrongCredential.queryItems = [URLQueryItem(name: "token", value: UUID().uuidString)]
        let missing = try await transport.perform(URLRequest(url: ready.cleanURL))
        let incorrect = try await transport.perform(URLRequest(url: wrongCredential.url!))
        let authorized = await health.probe(handle: handle, readyURL: ready.cleanURL, startupToken: ready.startupToken)
        guard missing.statusCode == 401, incorrect.statusCode == 401,
              authorized.coreReadyEvidenceSatisfied, let status = authorized.httpStatus else {
            throw SmokeError("live.browser_auth_matrix_failed", "The isolated DSH instance failed the browser authentication matrix.")
        }
        writer.emit(["missingTokenHTTP": missing.statusCode, "incorrectTokenHTTP": incorrect.statusCode,
                     "verifiedCookieHTTP": status], event: "live-browser-auth")
        if openBrowser {
            let changes = NSPasteboard.general.changeCount
            try await evidence.openWeb(for: handle, health: health, using: SystemBrowserOpener())
            guard NSPasteboard.general.changeCount == changes else {
                throw SmokeError("live.clipboard_changed", "The system pasteboard changed during the browser handoff.")
            }
            writer.emit(["defaultBrowserAccepted": true, "pasteboardUnchangedDuringHandoff": true], event: "live-browser")
        } else {
            writer.emit(["reason": "open-browser flag was omitted"], event: "live-browser", status: "SKIP")
        }

        // Require the actual current-launch ready line in storage before scanning exported material.
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while true {
            let records = try await logs.search(LogSearchQuery(instanceID: handle.instanceID, limit: nil))
            if records.contains(where: { $0.metadata["launch_id"] == handle.launchID.rawValue
                && $0.message == "dsh web: " + ready.cleanURL.absoluteString }) { break }
            guard ContinuousClock.now < deadline else {
                throw SmokeError("live.ready_log_missing", "The sanitized ready line was not persisted for this launch.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        let diagnostics = DiagnosticPackBuilder(root: managerRoot, logStore: logs, scanner: writer.scanner,
                                                instanceStore: InstanceStore(root: managerRoot))
        let report = try await diagnostics.export(DiagnosticExportRequest(instanceID: handle.instanceID))
        let result = try await RedactionScanCommand.scanInputs([managerRoot.appending("logs")!.rawValue, report.url.path],
                                                                scanner: writer.scanner)
        guard result.complete, result.inputs.allSatisfy({ $0.fileCount > 0 }), result.findings.isEmpty else {
            throw SmokeError("live.web_secret_scan_failed", "The logs or diagnostic package failed the startup secret scan.")
        }
        writer.emit(["logFilesScanned": result.inputs[0].fileCount, "diagnosticFilesScanned": result.inputs[1].fileCount,
                     "findings": result.findings.count], event: "live-web-redaction")
    }
}
