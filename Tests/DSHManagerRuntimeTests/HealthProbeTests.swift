import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class HealthProbeTests: XCTestCase {
    func testHealthRequiresOfficialCookieAndCleanLoopbackRedirect() async throws {
        let ready = try ReadyURLParser.parse("dsh web: http://127.0.0.1:45678/?token=sample", launchID: LaunchID("test"),
                                            expectedHost: "127.0.0.1", expectedPort: 45678)
        let cookie = "dsh-auth-fixture=v1.payload.sig; Max-Age=3600; Path=/; HttpOnly; SameSite=Strict"
        let transport = FixtureHealthTransport(expectedURL: ready.authenticationURL,
                                               response: .init(statusCode: 303, headers: ["Location": "./", "Set-Cookie": cookie]))
        let authenticated = await HealthProbe(transport: transport).authenticate(ready)
        XCTAssertTrue(authenticated)

        for response in [
            HealthHTTPResponse(statusCode: 200, headers: ["Location": "./", "Set-Cookie": cookie]),
            HealthHTTPResponse(statusCode: 303, headers: ["Location": "https://example.invalid/", "Set-Cookie": cookie]),
            HealthHTTPResponse(statusCode: 303, headers: ["Location": "./"])
        ] {
            let transport = FixtureHealthTransport(expectedURL: ready.authenticationURL, response: response)
            let accepted = await HealthProbe(transport: transport).authenticate(ready)
            XCTAssertFalse(accepted)
        }
    }
}

private struct FixtureHealthTransport: HealthRequestPerforming {
    let expectedURL: URL
    let response: HealthHTTPResponse

    func perform(_ request: URLRequest) async throws -> HealthHTTPResponse {
        guard request.url == expectedURL, request.httpMethod == "GET" else {
            throw URLError(.unsupportedURL)
        }
        return response
    }
}
