import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class RegistryClientTests: XCTestCase {
    func testDynamicTagsUseETagAndShortTTLWithoutMutatingResolvedCandidate() async throws {
        let firstVersion = try XCTUnwrap(SemanticVersion("9.4.0"))
        let secondVersion = try XCTUnwrap(SemanticVersion("9.5.1"))
        let state = RegistryLockedBox((data: Data(), etag: "\"etag-one\""))
        let server = try RegistryFixtureServer { request in
            let current = state.value
            if request.headers["if-none-match"] == current.etag {
                return RegistryFixtureResponse(statusCode: 304, headers: ["ETag": current.etag])
            }
            return RegistryFixtureResponse.jsonData(current.data, headers: ["ETag": current.etag])
        }
        defer { server.stop() }
        let packumentURL = server.baseURL.appendingPathComponent("packument")
        let tarballURL = server.baseURL.appendingPathComponent("dsh.tgz")
        state.value = (RegistryPackumentFactory.data(versions: [
            RegistryPackumentVersion(version: firstVersion.description, tarballURL: tarballURL),
            RegistryPackumentVersion(version: secondVersion.description, tarballURL: tarballURL)
        ], tags: ["channel-a": firstVersion.description, "channel-b": firstVersion.description]), "\"etag-one\"")
        let clock = RegistryTestClock()
        let configuration = RegistryConfiguration(packumentURL: packumentURL,
                                                  allowedOrigins: [AllowedHTTPOrigin(url: packumentURL)!],
                                                  allowInsecureLoopback: true,
                                                  cacheTTL: 30)
        let client = RegistryClient(configuration: configuration, clock: clock.now)

        let initialChannels = try await client.availableChannels(packageName: RegistryConfiguration.dshPackageName, forceRefresh: false)
        XCTAssertEqual(initialChannels.map(\.name), ["channel-a", "channel-b"])
        XCTAssertTrue(initialChannels.allSatisfy { $0.resolvedVersion == firstVersion })
        let candidate = try await client.resolve(.npmDistTag(name: "channel-a"), packageName: RegistryConfiguration.dshPackageName, forceRefresh: false)
        XCTAssertEqual(candidate.version, firstVersion)
        XCTAssertEqual(server.requests.count, 1)

        state.value = (RegistryPackumentFactory.data(versions: [
            RegistryPackumentVersion(version: firstVersion.description, tarballURL: tarballURL),
            RegistryPackumentVersion(version: secondVersion.description, tarballURL: tarballURL)
        ], tags: ["channel-a": secondVersion.description, "channel-b": secondVersion.description]), "\"etag-two\"")
        clock.advance(10)
        let cachedChannels = try await client.availableChannels(packageName: RegistryConfiguration.dshPackageName, forceRefresh: false)
        XCTAssertTrue(cachedChannels.allSatisfy { $0.resolvedVersion == firstVersion })
        XCTAssertEqual(server.requests.count, 1)

        let refreshedChannels = try await client.availableChannels(packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
        XCTAssertTrue(refreshedChannels.allSatisfy { $0.resolvedVersion == secondVersion })
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(server.requests.last?.headers["if-none-match"], "\"etag-one\"")
        XCTAssertEqual(candidate.version, firstVersion)
    }

    func testExactResolutionRejectsMissingSRIAndEngines() async throws {
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        for missing in ["integrity", "engines"] {
            let response = RegistryLockedBox(Data())
            let server = try RegistryFixtureServer { _ in .jsonData(response.value) }
            defer { server.stop() }
            let metadata = RegistryPackumentVersion(version: version.description,
                                                    nodeRange: missing == "engines" ? nil : ">=1.0.0",
                                                    integrity: RegistryPackumentFactory.integrity(Data("tarball".utf8)),
                                                    tarballURL: server.baseURL.appendingPathComponent("dsh.tgz"),
                                                    includeIntegrity: missing != "integrity")
            response.value = RegistryPackumentFactory.data(versions: [metadata], tags: [:])
            let url = server.baseURL.appendingPathComponent("packument")
            let client = RegistryClient(configuration: RegistryConfiguration(packumentURL: url,
                                                                              allowedOrigins: [AllowedHTTPOrigin(url: url)!],
                                                                              allowInsecureLoopback: true))
            do {
                _ = try await client.refreshMetadata(for: version, packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
                XCTFail("Missing \(missing) should fail closed")
            } catch {
                XCTAssertEqual(registryCode(error), missing == "integrity" ? "registry.integrity_missing" : "registry.engines_node_invalid")
            }
        }
    }

    func testRejectsUnofficialPackageWithoutNetworkRequest() async throws {
        var requestCount = 0
        let state = RegistryLockedBox(0)
        let server = try RegistryFixtureServer { _ in
            state.value += 1
            return .json([:])
        }
        defer { server.stop() }
        let url = server.baseURL.appendingPathComponent("packument")
        let client = RegistryClient(configuration: RegistryConfiguration(packumentURL: url,
                                                                          allowedOrigins: [AllowedHTTPOrigin(url: url)!],
                                                                          allowInsecureLoopback: true))
        do {
            _ = try await client.availableChannels(packageName: "@other/package", forceRefresh: true)
            XCTFail("Unofficial package should be rejected")
        } catch {
            XCTAssertEqual(registryCode(error), "registry.package_not_allowed")
        }
        XCTAssertEqual(state.value, 0)
        requestCount = state.value
        XCTAssertEqual(requestCount, 0)
    }

    func testRedirectToDisallowedOriginFailsClosed() async throws {
        let target = try RegistryFixtureServer { _ in .json([:]) }
        defer { target.stop() }
        let source = try RegistryFixtureServer { _ in
            RegistryFixtureResponse(statusCode: 302, headers: ["Location": target.baseURL.appendingPathComponent("packument").absoluteString])
        }
        defer { source.stop() }
        let url = source.baseURL.appendingPathComponent("packument")
        let client = RegistryClient(configuration: RegistryConfiguration(packumentURL: url,
                                                                          allowedOrigins: [AllowedHTTPOrigin(url: url)!],
                                                                          allowInsecureLoopback: true))
        do {
            _ = try await client.availableChannels(packageName: RegistryConfiguration.dshPackageName, forceRefresh: true)
            XCTFail("Cross-origin redirect should be rejected")
        } catch {
            XCTAssertTrue(error is RegistryError || error is URLError)
        }
        XCTAssertEqual(target.requests.count, 0)
    }
}

private extension RegistryFixtureResponse {
    static func jsonData(_ data: Data, headers: [String: String] = [:]) -> RegistryFixtureResponse {
        RegistryFixtureResponse(headers: headers.merging(["Content-Type": "application/json"]) { _, new in new }, body: data)
    }
}
