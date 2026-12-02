import CryptoKit
import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

private struct StubNodeIndex: NodeReleaseIndexing {
    let releases: [NodeRelease]

    func candidates(for platform: NodePlatform) async throws -> [NodeReleaseCandidate] {
        releases.map { NodeReleaseCandidate(version: $0.version, isLTS: $0.isLTS, ltsName: $0.ltsName, indexedAt: $0.resolvedAt) }
    }

    func resolve(_ candidate: NodeReleaseCandidate, for platform: NodePlatform) async throws -> NodeRelease {
        guard let release = releases.first(where: { $0.version == candidate.version }) else {
            throw NodeSupport.error("node.index_missing", "Missing stub release.")
        }
        return release
    }
}

private struct NoopNodeSigner: NodeCodeSigning {
    func sign(nodeURL: URL, stagingDirectory: AbsolutePath) async throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: nodeURL.path))
    }
}

private struct StubNodeABI: NodeABIProviding {
    var value: String = "127"
    func abi(nodeURL: URL) async throws -> String { value }
}

final class NodeRuntimeManagerTests: XCTestCase {
    func testDownloadsVerifiesInstallsAndReusesExactRuntime() async throws {
        let root = try RegistryTemporaryRoot()
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let archive = RegistryTarFixture.archive([
            .file("node-v\(version.description)-darwin-arm64/bin/node", "#!/bin/sh\nexit 0\n", mode: 0o755)
        ])
        let count = RegistryLockedBox(0)
        let server = try RegistryFixtureServer { _ in
            count.value += 1
            return RegistryFixtureResponse(body: archive)
        }
        defer { server.stop() }
        let release = NodeRelease(version: version,
                                  downloadURL: server.baseURL.appendingPathComponent("node.tgz"),
                                  sha256: SHA256Hex.hash(archive),
                                  isLTS: true,
                                  ltsName: "Fixture",
                                  resolvedAt: Date())
        let configuration = NodeRuntimeConfiguration(allowedDownloadOrigins: [AllowedHTTPOrigin(url: server.baseURL)!],
                                                     allowInsecureLoopback: true)
        let manager = NodeRuntimeManager(runtimesDirectory: root.path,
                                         downloadsDirectory: AbsolutePath(validating: root.url.appendingPathComponent("downloads").path)!,
                                         indexClient: StubNodeIndex(releases: [release]),
                                         configuration: configuration,
                                         signer: NoopNodeSigner(),
                                         abiProvider: StubNodeABI())
        let identity = try await manager.ensureInstalled(release)
        XCTAssertEqual(identity.version, version)
        XCTAssertEqual(identity.abi, "127")
        XCTAssertEqual(identity.os, "macos")
        XCTAssertEqual(identity.arch, "arm64")
        XCTAssertEqual(identity.signatureStatus, .adHocSigned)
        XCTAssertTrue(FileManager.default.fileExists(atPath: identity.directory.url.appendingPathComponent("bin/node").path))
        let reused = try await manager.ensureInstalled(release)
        XCTAssertEqual(reused.id, identity.id)
        XCTAssertEqual(count.value, 1)
        try await manager.validate(identity, for: EngineRequirements(nodeRange: "^9.4.0"))

        let reopened = NodeRuntimeManager(runtimesDirectory: root.path,
                                          downloadsDirectory: AbsolutePath(validating: root.url.appendingPathComponent("downloads").path)!,
                                          indexClient: StubNodeIndex(releases: [release]),
                                          configuration: configuration,
                                          signer: NoopNodeSigner(),
                                          abiProvider: StubNodeABI())
        let reopenedRuntimes = try await reopened.installedRuntimes()
        XCTAssertEqual(reopenedRuntimes.map(\.id), [identity.id])
    }

    func testTamperedNodeArchiveFailsSHA256AndIsNotInstalled() async throws {
        let root = try RegistryTemporaryRoot()
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let original = RegistryTarFixture.archive([.file("node-v\(version.description)-darwin-arm64/bin/node", "original", mode: 0o755)])
        var tampered = original
        tampered[tampered.startIndex] ^= 1
        let tamperedData = tampered
        let server = try RegistryFixtureServer { _ in RegistryFixtureResponse(body: tamperedData) }
        defer { server.stop() }
        let release = NodeRelease(version: version,
                                  downloadURL: server.baseURL.appendingPathComponent("node.tgz"),
                                  sha256: SHA256Hex.hash(original),
                                  isLTS: false,
                                  ltsName: nil,
                                  resolvedAt: Date())
        let manager = NodeRuntimeManager(runtimesDirectory: root.path,
                                         downloadsDirectory: AbsolutePath(validating: root.url.appendingPathComponent("downloads").path)!,
                                         indexClient: StubNodeIndex(releases: [release]),
                                         configuration: NodeRuntimeConfiguration(allowedDownloadOrigins: [AllowedHTTPOrigin(url: server.baseURL)!],
                                                                                  allowInsecureLoopback: true),
                                         signer: NoopNodeSigner(),
                                         abiProvider: StubNodeABI())
        do {
            _ = try await manager.ensureInstalled(release)
            XCTFail("Tampered Node archive should fail")
        } catch {
            XCTAssertEqual(registryCode(error), "node.sha256_mismatch")
        }
        let installed = try await manager.installedRuntimes()
        XCTAssertTrue(installed.isEmpty)
    }

    func testSemverSelectionBoundariesAndLTSPolicy() async throws {
        let versions = ["9.3.1", "9.4.0", "9.5.2", "10.0.0", "10.1.0-rc.1"].compactMap(SemanticVersion.init)
        let releases = versions.map { version in
            NodeRelease(version: version,
                        downloadURL: URL(string: "https://nodejs.org/dist/v\(version.description)/node-v\(version.description)-darwin-arm64.tar.gz")!,
                        sha256: String(repeating: "a", count: 64),
                        isLTS: version.description == "9.4.0" || version.description == "10.0.0",
                        ltsName: version.description == "10.0.0" ? "FixtureLTS" : nil,
                        resolvedAt: Date())
        }
        let manager = NodeRuntimeManager(runtimesDirectory: AbsolutePath("/tmp/unused-node-runtimes")!,
                                         downloadsDirectory: AbsolutePath("/tmp/unused-node-downloads")!,
                                         indexClient: StubNodeIndex(releases: releases),
                                         signer: NoopNodeSigner(),
                                         abiProvider: StubNodeABI())
        let caret = try await manager.selectNode(for: EngineRequirements(nodeRange: "^9.4.0"), policy: .latestCompatible)
        XCTAssertEqual(caret.version, SemanticVersion(major: 9, minor: 5, patch: 2))
        let tilde = try await manager.selectNode(for: EngineRequirements(nodeRange: "~9.4.0"), policy: .latestCompatible)
        XCTAssertEqual(tilde.version, SemanticVersion(major: 9, minor: 4, patch: 0))
        let upper = try await manager.selectNode(for: EngineRequirements(nodeRange: ">=9.4.0 <10.0.0"), policy: .latestCompatible)
        XCTAssertEqual(upper.version, SemanticVersion(major: 9, minor: 5, patch: 2))
        let lts = try await manager.selectNode(for: EngineRequirements(nodeRange: ">=9.0.0 <11.0.0"), policy: .latestLTSCompatible)
        XCTAssertEqual(lts.version, SemanticVersion(major: 10, minor: 0, patch: 0))
        let prerelease = try await manager.selectNode(for: EngineRequirements(nodeRange: "^10.1.0-rc.1"), policy: .latestCompatible)
        XCTAssertEqual(prerelease.version, SemanticVersion(major: 10, minor: 1, patch: 0, prerelease: [.text("rc"), .number(1)]))
        do {
            _ = try await manager.selectNode(for: EngineRequirements(nodeRange: "^9.4.0"), policy: .exact(SemanticVersion(major: 9, minor: 3, patch: 1)))
            XCTFail("Exact Node below the range should fail")
        } catch {
            XCTAssertEqual(registryCode(error), "node.exact_not_compatible")
        }
    }

    func testMultipleRuntimesCoexistAndPruneProtectsReferences() async throws {
        let root = try RegistryTemporaryRoot()
        let firstVersion = try XCTUnwrap(SemanticVersion("9.4.0"))
        let secondVersion = try XCTUnwrap(SemanticVersion("9.5.0"))
        let archives = [
            firstVersion: RegistryTarFixture.archive([.file("node-v\(firstVersion.description)-darwin-arm64/bin/node", "first", mode: 0o755)]),
            secondVersion: RegistryTarFixture.archive([.file("node-v\(secondVersion.description)-darwin-arm64/bin/node", "second", mode: 0o755)])
        ]
        let server = try RegistryFixtureServer { request in
            let name = request.path.replacingOccurrences(of: "/node-v", with: "").replacingOccurrences(of: ".tgz", with: "")
            guard let version = SemanticVersion(name), let data = archives[version] else { return RegistryFixtureResponse(statusCode: 404) }
            return RegistryFixtureResponse(body: data)
        }
        defer { server.stop() }
        let releases = [firstVersion, secondVersion].map { version in
            NodeRelease(version: version,
                        downloadURL: server.baseURL.appendingPathComponent("node-v\(version.description).tgz"),
                        sha256: SHA256Hex.hash(archives[version]!),
                        isLTS: false,
                        ltsName: nil,
                        resolvedAt: Date())
        }
        let configuration = NodeRuntimeConfiguration(allowedDownloadOrigins: [AllowedHTTPOrigin(url: server.baseURL)!],
                                                     allowInsecureLoopback: true)
        let manager = NodeRuntimeManager(runtimesDirectory: root.path,
                                         downloadsDirectory: AbsolutePath(validating: root.url.appendingPathComponent("downloads").path)!,
                                         indexClient: StubNodeIndex(releases: releases),
                                         configuration: configuration,
                                         signer: NoopNodeSigner(),
                                         abiProvider: StubNodeABI())
        let first = try await manager.ensureInstalled(releases[0])
        let second = try await manager.ensureInstalled(releases[1])
        let installed = try await manager.installedRuntimes()
        XCTAssertEqual(installed.count, 2)
        let report = try await manager.pruneRuntimes(protectedRuntimeIDs: [first.id])
        XCTAssertEqual(report.removedRuntimeIDs, [second.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.directory.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.directory.url.path))
        do {
            _ = try await manager.pruneRuntimes(protectedRuntimeIDs: [NodeRuntimeID("missing")])
            XCTFail("Unknown protected runtime should block pruning")
        } catch {
            XCTAssertEqual(registryCode(error), "node.protected_runtime_missing")
        }
    }

    func testRuntimeCacheKeyIncludesABIAndChecksum() throws {
        let version = SemanticVersion(major: 9, minor: 4, patch: 0)
        let url = URL(string: "https://nodejs.org/dist/node.tgz")!
        func identity(abi: String, sha: String) -> NodeRuntimeIdentity {
            NodeRuntimeIdentity(id: NodeRuntimeID("node-\(abi)-\(sha.prefix(4))"),
                                version: version,
                                abi: abi,
                                os: "macos",
                                arch: "arm64",
                                downloadURL: url,
                                sha256: sha,
                                signatureStatus: .adHocSigned,
                                directory: AbsolutePath("/tmp/node")!)
        }
        let first = identity(abi: "127", sha: String(repeating: "a", count: 64))
        XCTAssertNotEqual(first.cacheKeyValue, identity(abi: "128", sha: first.sha256).cacheKeyValue)
        XCTAssertNotEqual(first.cacheKeyValue, identity(abi: "127", sha: String(repeating: "b", count: 64)).cacheKeyValue)
    }
}

private enum SHA256Hex {
    static func hash(_ data: Data) -> String {
        CryptoKit.SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
