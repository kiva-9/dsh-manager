import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class NodeReleaseIndexClientTests: XCTestCase {
    func testIndexSelectionIsDynamicAndChecksumComesFromSHASUMS() async throws {
        let older = try XCTUnwrap(SemanticVersion("9.3.1"))
        let newer = try XCTUnwrap(SemanticVersion("9.4.0"))
        let binaryChecksum = String(repeating: "a", count: 64)
        let indexChecksum = String(repeating: "b", count: 64)
        let index: [[String: Any]] = [
            ["version": "v\(older.description)", "date": "2026-01-01", "files": ["darwin-arm64"], "lts": false, "sha256": indexChecksum],
            ["version": "v\(newer.description)", "date": "2026-02-01", "files": ["darwin-arm64"], "lts": "FixtureLTS", "sha256": indexChecksum]
        ]
        let indexData = try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys])
        let server = try RegistryFixtureServer { request in
            if request.path == "/dist/index.json" {
                return RegistryFixtureResponse(headers: ["ETag": "\"node-index\"", "Content-Type": "application/json"], body: indexData)
            }
            if request.path == "/dist/v\(newer.description)/SHASUMS256.txt" {
                return .text("\(binaryChecksum)  node-v\(newer.description)-darwin-arm64.tar.gz\n")
            }
            return RegistryFixtureResponse(statusCode: 404)
        }
        defer { server.stop() }
        let configuration = NodeReleaseIndexConfiguration(indexURL: server.baseURL.appendingPathComponent("dist/index.json"),
                                                          allowedOrigins: [AllowedHTTPOrigin(url: server.baseURL)!],
                                                          allowInsecureLoopback: true)
        let client = NodeReleaseIndexClient(configuration: configuration)
        let candidates = try await client.candidates(for: NodePlatform.appleSilicon)
        XCTAssertEqual(candidates.map(\.version), [newer, older])
        XCTAssertEqual(candidates.first?.ltsName, "FixtureLTS")
        let release = try await client.resolve(candidates[0], for: NodePlatform.appleSilicon)
        XCTAssertEqual(release.version, newer)
        XCTAssertEqual(release.sha256, binaryChecksum)
        XCTAssertNotEqual(release.sha256, indexChecksum)
        XCTAssertEqual(release.downloadURL.lastPathComponent, "node-v\(newer.description)-darwin-arm64.tar.gz")
        XCTAssertEqual(release.signatureStatus, RuntimeSignatureStatus.httpsAndSha256Only)
    }

    func testAppleSiliconAcceptsLegacyOSXIndexName() async throws {
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let index: [[String: Any]] = [["version": "v\(version.description)", "files": ["osx-arm64-tar"], "lts": false]]
        let indexData = try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys])
        let server = try RegistryFixtureServer { request in
            if request.path == "/dist/index.json" {
                return RegistryFixtureResponse(headers: ["Content-Type": "application/json"], body: indexData)
            }
            return RegistryFixtureResponse(statusCode: 404)
        }
        defer { server.stop() }
        let configuration = NodeReleaseIndexConfiguration(indexURL: server.baseURL.appendingPathComponent("dist/index.json"),
                                                          allowedOrigins: [AllowedHTTPOrigin(url: server.baseURL)!],
                                                          allowInsecureLoopback: true)
        let candidates = try await NodeReleaseIndexClient(configuration: configuration).candidates(for: .appleSilicon)
        XCTAssertEqual(candidates.map(\.version), [version])
    }

    func testMissingOrConflictingChecksumFailsClosed() async throws {
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let index: [[String: Any]] = [["version": "v\(version.description)", "files": ["darwin-arm64"], "lts": false]]
        let indexData = try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys])
        for checksumText in ["", "\(String(repeating: "a", count: 64))  other.tar.gz\n",
                             "\(String(repeating: "a", count: 64))  node-v\(version.description)-darwin-arm64.tar.gz\n\(String(repeating: "b", count: 64))  node-v\(version.description)-darwin-arm64.tar.gz\n"] {
            let server = try RegistryFixtureServer { request in
                request.path == "/dist/index.json" ? RegistryFixtureResponse(headers: ["Content-Type": "application/json"], body: indexData) : .text(checksumText)
            }
            defer { server.stop() }
            let configuration = NodeReleaseIndexConfiguration(indexURL: server.baseURL.appendingPathComponent("dist/index.json"),
                                                              allowedOrigins: [AllowedHTTPOrigin(url: server.baseURL)!],
                                                              allowInsecureLoopback: true)
            let client = NodeReleaseIndexClient(configuration: configuration)
            let candidate = try await client.candidates(for: NodePlatform.appleSilicon)[0]
            do {
                _ = try await client.resolve(candidate, for: NodePlatform.appleSilicon)
                XCTFail("Missing/conflicting checksum should fail")
            } catch {
                XCTAssertTrue(registryCode(error) == "node.checksum_missing" || registryCode(error) == "node.checksum_conflict")
            }
        }
    }

    func testNodeIndexRejectsCrossOriginRedirect() async throws {
        let target = try RegistryFixtureServer { _ in .json([]) }
        defer { target.stop() }
        let source = try RegistryFixtureServer { _ in
            RegistryFixtureResponse(statusCode: 302, headers: ["Location": target.baseURL.appendingPathComponent("dist/index.json").absoluteString])
        }
        defer { source.stop() }
        let configuration = NodeReleaseIndexConfiguration(indexURL: source.baseURL.appendingPathComponent("dist/index.json"),
                                                          allowedOrigins: [AllowedHTTPOrigin(url: source.baseURL)!],
                                                          allowInsecureLoopback: true)
        let client = NodeReleaseIndexClient(configuration: configuration)
        do {
            _ = try await client.candidates(for: NodePlatform.appleSilicon)
            XCTFail("Cross-origin redirect should fail")
        } catch {
            XCTAssertTrue(error is NodeRuntimeError || error is URLError)
        }
        XCTAssertEqual(target.requests.count, 0)
    }
}
