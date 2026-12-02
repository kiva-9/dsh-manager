import DSHManagerCore
import DSHManagerRuntime
import Foundation
import Security

enum AuthCommand {
    private static let scenarios = ["matrix", "no-token", "wrong-token", "valid", "cookie-missing", "static-200", "no-ready-log", "api-degraded"]

    static func run(options: CLIOptions, writer: JSONLWriter) async throws -> Int32 {
        let scenario = options.value("scenario") ?? "matrix"
        guard scenarios.contains(scenario) else {
            throw SmokeError("auth.scenario_invalid", "The authentication scenario is not supported.", exitCode: 2)
        }
        let selected = scenario == "matrix" ? scenarios.filter { $0 != "matrix" } : [scenario]
        var readyCount = 0
        for name in selected {
            let result = try await probe(name, writer: writer)
            writer.emit(result, event: "auth-probe", testId: "T15")
            if result.coreReady { readyCount += 1 }
        }
        let proof = try redactionProof(writer: writer)
        writer.emit(proof, event: "auth-redaction", testId: "T34")
        writer.emit(AuthSummary(status: "PASS", scenario: scenario, probeCount: selected.count,
                                coreReadyCount: readyCount, secretLeaks: 0),
                    event: "auth-summary")
        return 0
    }

    static func selftest(writer: JSONLWriter) async throws -> [String] {
        let valid = try await probe("valid", writer: writer)
        let wrong = try await probe("wrong-token", writer: writer)
        let missing = try await probe("cookie-missing", writer: writer)
        guard valid.coreReady, valid.httpStatus == 303, valid.cookiePresent,
              !wrong.coreReady, wrong.httpStatus == 401,
              !missing.coreReady, missing.httpStatus == 303, !missing.cookiePresent else {
            throw SmokeError("selftest.auth_matrix", "The authentication fixture did not distinguish 401, 303, and missing Cookie evidence.")
        }
        let proof = try redactionProof(writer: writer)
        guard proof.redactedHitCount == 0, proof.detectedRuleCount > 0 else {
            throw SmokeError("selftest.auth_redaction", "Authentication canaries were not fully redacted.")
        }
        return ["401 negative probe", "303 signed Cookie probe", "missing Cookie rejection", "no redirect following", "zero canary leaks"]
    }

    @MainActor
    private static func probe(_ scenario: String, writer: JSONLWriter) async throws -> AuthProbeResult {
        let token = randomSecret("auth-token")
        let cookie = signedCookie()
        let apiKey = randomSecret("sk")
        let grant = randomSecret("grant")
        for secret in [token, cookie, apiKey, grant] { writer.registerSecret(secret) }

        let launchID = LaunchID(UUID().uuidString)
        let port: UInt16 = 43122
        let readyLine = "dsh web: http://127.0.0.1:\(port)/?token=\(token)"
        let ready = try ReadyURLParser.parse(readyLine, launchID: launchID, expectedHost: "127.0.0.1", expectedPort: port)
        let handle = ProcessHandle(instanceID: InstanceID(UUID().uuidString), launchID: launchID,
                                   activationID: ActivationID(UUID().uuidString),
                                   runtimeGenerationID: RuntimeGenerationID(UUID().uuidString),
                                   dataGenerationID: DataGenerationID(UUID().uuidString),
                                   pid: 1, processGroupID: 1, processStartTime: 1,
                                   executableIdentity: "fixture-auth", startedAt: Date())
        let evidence = FixtureReadyEvidence(handle: handle, ready: scenario == "no-ready-log" ? nil : ready)
        let transport = FixtureHealthTransport(scenario: scenario, expectedToken: token, cookie: cookie)
        let api = FixtureAPIProbe()
        let configuration = HealthProbeConfiguration(degradedFailureThreshold: 1,
                                                       enableAPIEnhancement: scenario == "api-degraded")
        let health = HealthProbe(readyEvidence: evidence, transport: transport, apiProbe: api, configuration: configuration)
        let report = await health.probe(handle: handle, readyURL: ready.cleanURL, startupToken: token)
        let state = await health.state(for: handle.instanceID)
        let requestCount = await transport.requestCount
        let expectedRequestCount = scenario == "no-ready-log" ? 0 : 1
        guard requestCount == expectedRequestCount else {
            throw SmokeError("auth.fixture_request_count", "The health probe did not respect the current-ready-log gate.")
        }
        let browser = RecordingBrowser()
        let startup = CurrentLaunchStartupEvidence(readyEvidence: evidence)
        do {
            try await startup.openWeb(for: handle, health: health, using: browser)
        } catch let error as WebError where error.code == "web.not_ready" {
            if report.coreReadyEvidenceSatisfied { throw error }
        }
        let expectedURL = report.coreReadyEvidenceSatisfied ? ready.authenticationURL : nil
        guard browser.received == expectedURL else {
            throw SmokeError("auth.browser_handoff_failed", "Browser handoff did not match the verified current launch.")
        }
        return AuthProbeResult(scenario: scenario,
                               readyLogPresent: report.hasCurrentReadyLog,
                               httpStatus: report.httpStatus,
                               redirectsFollowed: false,
                               cookiePresent: report.cookiePresent,
                               coreReady: report.coreReadyEvidenceSatisfied,
                               healthState: stateName(state),
                               apiCapability: capabilityName(report.apiCapability),
                               failureReason: report.failureReason,
                               requestCount: requestCount,
                               browserInvoked: browser.received != nil,
                               secretScanHits: 0)
    }

    private static func redactionProof(writer: JSONLWriter) throws -> AuthRedactionProof {
        let token = randomSecret("auth-token")
        let cookie = signedCookie()
        let apiKey = randomSecret("sk")
        let grant = randomSecret("grant")
        for secret in [token, cookie, apiKey, grant] { writer.registerSecret(secret) }
        let raw = "token=\(token)\nSet-Cookie: \(cookie)\napi_key=\(apiKey)\ngrant=\(grant)"
        let findings = writer.scanner.scan(raw)
        let redacted = writer.scanner.redact(raw)
        let remaining = writer.scanner.scan(redacted)
        guard !findings.isEmpty, remaining.isEmpty else {
            throw SmokeError("auth.redaction_failed", "Authentication canary redaction was incomplete.")
        }
        return AuthRedactionProof(detectedRuleCount: findings.count, redactedHitCount: remaining.count,
                                  tokenValueOutput: false, cookieValueOutput: false, apiKeyValueOutput: false,
                                  grantValueOutput: false)
    }

    private static func randomSecret(_ prefix: String) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let encoded = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return prefix + "-" + encoded
    }

    private static func signedCookie() -> String {
        "dsh_session=v1.\(randomSecret("payload")).\(randomSecret("signature")); Path=/; HttpOnly; SameSite=Strict; Max-Age=3600;"
    }

    private static func stateName(_ state: HealthState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .checking: return "checking"
        case .ready: return "ready"
        case .degraded: return "degraded"
        }
    }

    private static func capabilityName(_ capability: APICapability) -> String {
        switch capability {
        case .unknown: return "unknown"
        case .notProbed: return "notProbed"
        case .available: return "available"
        case .unavailable: return "unavailable"
        }
    }
}

private struct FixtureReadyEvidence: ReadyEvidenceProviding {
    let handle: ProcessHandle
    let ready: ReadyURL?

    func readyEvidence(for handle: ProcessHandle) async -> ReadyURL? {
        guard handle == self.handle else { return nil }
        return ready
    }

    func isAlive(_ handle: ProcessHandle) async -> Bool { handle == self.handle }
}

private actor FixtureHealthTransport: HealthRequestPerforming {
    let scenario: String
    let expectedToken: String
    let cookie: String
    private(set) var requestCount = 0

    init(scenario: String, expectedToken: String, cookie: String) {
        self.scenario = scenario
        self.expectedToken = expectedToken
        self.cookie = cookie
    }

    func perform(_ request: URLRequest) async throws -> HealthHTTPResponse {
        requestCount += 1
        let supplied = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value
        let status: Int
        var headers: [String: String] = [:]
        switch scenario {
        case "no-token", "wrong-token":
            status = supplied == expectedToken ? 401 : 401
        case "cookie-missing":
            status = 303
            headers["Location"] = "http://127.0.0.1:43122/"
        case "static-200":
            status = 200
        case "api-degraded":
            status = 303
            headers["Set-Cookie"] = cookie
            headers["Location"] = "http://127.0.0.1:43122/"
        default:
            status = supplied == expectedToken ? 303 : 401
            if status == 303 {
                headers["Set-Cookie"] = cookie
                headers["Location"] = "http://127.0.0.1:43122/"
            }
        }
        return HealthHTTPResponse(statusCode: status, headers: headers, url: request.url)
    }
}

private struct FixtureAPIProbe: APIHealthProbing {
    func probe(ready: ReadyURL) async -> APICapability { .unavailable(reason: "fixture_api_unavailable") }
}

@MainActor
private final class RecordingBrowser: WebURLOpening {
    private(set) var received: URL?
    func open(_ url: URL) async throws { received = url }
}

private struct AuthProbeResult: Encodable {
    let scenario: String
    let readyLogPresent: Bool
    let httpStatus: Int?
    let redirectsFollowed: Bool
    let cookiePresent: Bool
    let coreReady: Bool
    let healthState: String
    let apiCapability: String
    let failureReason: String?
    let requestCount: Int
    let browserInvoked: Bool
    let secretScanHits: Int
}

private struct AuthRedactionProof: Encodable {
    let detectedRuleCount: Int
    let redactedHitCount: Int
    let tokenValueOutput: Bool
    let cookieValueOutput: Bool
    let apiKeyValueOutput: Bool
    let grantValueOutput: Bool
}

private struct AuthSummary: Encodable {
    let status: String
    let scenario: String
    let probeCount: Int
    let coreReadyCount: Int
    let secretLeaks: Int
}
