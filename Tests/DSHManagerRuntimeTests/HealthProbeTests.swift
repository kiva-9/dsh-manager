import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class HealthProbeTests: XCTestCase {
    private let validCookie = "dsh_session=v1.eyJ0ZXN0In0.c2lnbmF0dXJl; Max-Age=3600; Path=/; Expires=Wed, 09 Jun 2038 10:18:14 GMT; HttpOnly; SameSite=Strict"

    func testRequiresCurrentLaunchEvidenceAndMatchingToken() async throws {
        let handle = makeProcessTestHandle()
        let ready = try makeProcessTestReadyURL(handle: handle)
        let provider = FakeReadyEvidenceProvider(ready: ready, alive: true)
        let transport = FakeHealthTransport([.success(HealthHTTPResponse(statusCode: 303,
                                                                         headers: ["Set-Cookie": validCookie]))])
        let probe = HealthProbe(readyEvidence: provider,
                                transport: transport,
                                configuration: .init(enableAPIEnhancement: false),
                                clock: TestSupervisorClock())

        let wrongToken = await probe.probe(handle: handle,
                                           readyURL: ready.cleanURL,
                                           startupToken: "wrong-token")
        XCTAssertFalse(wrongToken.coreReadyEvidenceSatisfied)
        XCTAssertEqual(wrongToken.failureReason, "current_ready_evidence_mismatch")
        let rejectedRequests = await transport.requests()
        XCTAssertTrue(rejectedRequests.isEmpty)

        let wrongURL = await probe.probe(handle: handle,
                                         readyURL: URL(string: "http://127.0.0.1:43124/")!,
                                         startupToken: ready.startupToken)
        XCTAssertFalse(wrongURL.coreReadyEvidenceSatisfied)

        let report = await probe.probe(handle: handle,
                                       readyURL: ready.authenticationURL,
                                       startupToken: ready.startupToken)
        XCTAssertTrue(report.coreReadyEvidenceSatisfied)
        XCTAssertEqual(report.readyURL, ready.cleanURL)
        XCTAssertFalse(report.readyURL?.absoluteString.contains("token=") ?? true)
        let requests = await transport.requests()
        XCTAssertEqual(requests.count, 1)
    }

    func test303RequiresValidCookieAndRedirectStatusIsNotReady() async throws {
        let handle = makeProcessTestHandle()
        let ready = try makeProcessTestReadyURL(handle: handle)
        let provider = FakeReadyEvidenceProvider(ready: ready, alive: true)

        let noCookieTransport = FakeHealthTransport([.success(HealthHTTPResponse(statusCode: 303, headers: [:]))])
        let noCookieProbe = HealthProbe(readyEvidence: provider,
                                        transport: noCookieTransport,
                                        configuration: .init(enableAPIEnhancement: false),
                                        clock: TestSupervisorClock())
        let noCookie = await noCookieProbe.probe(handle: handle,
                                                 readyURL: ready.cleanURL,
                                                 startupToken: ready.startupToken)
        XCTAssertFalse(noCookie.coreReadyEvidenceSatisfied)
        XCTAssertEqual(noCookie.failureReason, "set_cookie_missing_or_invalid")

        let redirectTransport = FakeHealthTransport([.success(HealthHTTPResponse(statusCode: 302,
                                                                                 headers: ["Set-Cookie": validCookie]))])
        let redirectProbe = HealthProbe(readyEvidence: provider,
                                        transport: redirectTransport,
                                        configuration: .init(enableAPIEnhancement: false),
                                        clock: TestSupervisorClock())
        let redirect = await redirectProbe.probe(handle: handle,
                                                 readyURL: ready.cleanURL,
                                                 startupToken: ready.startupToken)
        XCTAssertFalse(redirect.coreReadyEvidenceSatisfied)
        XCTAssertEqual(redirect.failureReason, "http_303_required")
    }

    func testAPIEnhancementFailureDoesNotRevokeCoreReady() async throws {
        let handle = makeProcessTestHandle()
        let ready = try makeProcessTestReadyURL(handle: handle)
        let provider = FakeReadyEvidenceProvider(ready: ready, alive: true)
        let transport = FakeHealthTransport([.success(HealthHTTPResponse(statusCode: 303,
                                                                         headers: ["Set-Cookie": validCookie]))])
        let apiProbe = FakeAPIHealthProbe(result: .unavailable(reason: "api_handshake_failed"))
        let probe = HealthProbe(readyEvidence: provider,
                                transport: transport,
                                apiProbe: apiProbe,
                                configuration: .init(enableAPIEnhancement: true),
                                clock: TestSupervisorClock())

        let report = await probe.probe(handle: handle,
                                       readyURL: ready.cleanURL,
                                       startupToken: ready.startupToken)
        XCTAssertTrue(report.coreReadyEvidenceSatisfied)
        XCTAssertEqual(report.apiCapability, .unavailable(reason: "api_handshake_failed"))
        guard case .ready(let snapshot) = await probe.state(for: handle.instanceID) else {
            return XCTFail("Core-ready state was revoked by API enhancement failure")
        }
        XCTAssertEqual(snapshot.apiCapability, .unavailable(reason: "api_handshake_failed"))
    }

    func testConsecutiveAuthenticationFailuresDegradeWithoutFailedState() async throws {
        let handle = makeProcessTestHandle()
        let ready = try makeProcessTestReadyURL(handle: handle)
        let provider = FakeReadyEvidenceProvider(ready: ready, alive: true)
        let transport = FakeHealthTransport([
            .success(HealthHTTPResponse(statusCode: 401, headers: [:])),
            .success(HealthHTTPResponse(statusCode: 401, headers: [:]))
        ])
        let probe = HealthProbe(readyEvidence: provider,
                                transport: transport,
                                configuration: .init(degradedFailureThreshold: 2,
                                                     enableAPIEnhancement: false),
                                clock: TestSupervisorClock())

        _ = await probe.probe(handle: handle, readyURL: ready.cleanURL, startupToken: ready.startupToken)
        _ = await probe.probe(handle: handle, readyURL: ready.cleanURL, startupToken: ready.startupToken)
        guard case .degraded(.authentication) = await probe.state(for: handle.instanceID) else {
            return XCTFail("Expected degraded authentication state")
        }
    }

    func testObserveRetriesTransientFailureAndTimesOutWithoutFailedState() async throws {
        let handle = makeProcessTestHandle()
        let ready = try makeProcessTestReadyURL(handle: handle)
        let provider = FakeReadyEvidenceProvider(ready: ready, alive: true)
        let transport = FakeHealthTransport([
            .failure(.noResponse),
            .success(HealthHTTPResponse(statusCode: 303, headers: ["Set-Cookie": validCookie]))
        ])
        let probe = HealthProbe(readyEvidence: provider,
                                transport: transport,
                                configuration: .init(retryInterval: .milliseconds(1),
                                                     enableAPIEnhancement: false),
                                clock: TestSupervisorClock())
        let report = try await probe.observe(handle: handle,
                                             readyURL: ready.cleanURL,
                                             startupToken: ready.startupToken,
                                             timeout: .seconds(1))
        XCTAssertTrue(report.coreReadyEvidenceSatisfied)

        let failingTransport = FakeHealthTransport([
            .success(HealthHTTPResponse(statusCode: 401, headers: [:])),
            .success(HealthHTTPResponse(statusCode: 401, headers: [:])),
            .success(HealthHTTPResponse(statusCode: 401, headers: [:]))
        ])
        let failingProbe = HealthProbe(readyEvidence: provider,
                                       transport: failingTransport,
                                       configuration: .init(retryInterval: .milliseconds(1),
                                                            degradedFailureThreshold: 3,
                                                            enableAPIEnhancement: false),
                                       clock: TestSupervisorClock())
        do {
            _ = try await failingProbe.observe(handle: handle,
                                               readyURL: ready.cleanURL,
                                               startupToken: ready.startupToken,
                                               timeout: .milliseconds(3))
            XCTFail("Expected observation timeout")
        } catch let error as HealthError {
            XCTAssertEqual(error.code, "health.observation_timeout")
        }
        guard case .degraded = await failingProbe.state(for: handle.instanceID) else {
            return XCTFail("Timeout must not produce failed state")
        }
    }
}

private actor FakeReadyEvidenceProvider: ReadyEvidenceProviding {
    private var ready: ReadyURL?
    private var alive: Bool

    init(ready: ReadyURL?, alive: Bool) {
        self.ready = ready
        self.alive = alive
    }

    func readyEvidence(for handle: ProcessHandle) async -> ReadyURL? { ready }
    func isAlive(_ handle: ProcessHandle) async -> Bool { alive }
}

private enum FakeHealthError: Error, Sendable {
    case noResponse
}

private actor FakeHealthTransport: HealthRequestPerforming {
    private var queue: [Result<HealthHTTPResponse, FakeHealthError>]
    private var recordedRequests: [URLRequest] = []

    init(_ responses: [Result<HealthHTTPResponse, FakeHealthError>]) {
        queue = responses
    }

    func perform(_ request: URLRequest) async throws -> HealthHTTPResponse {
        recordedRequests.append(request)
        guard !queue.isEmpty else { throw FakeHealthError.noResponse }
        return try queue.removeFirst().get()
    }

    func requests() -> [URLRequest] { recordedRequests }
}

private actor FakeAPIHealthProbe: APIHealthProbing {
    let result: APICapability

    init(result: APICapability) { self.result = result }

    func probe(ready: ReadyURL) async -> APICapability { result }
}
