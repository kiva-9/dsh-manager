import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class InstallReceiptWriterTests: XCTestCase {
    func testReceiptRoundTripAndTamperDetection() async throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let resolution = InstallerFixtures.resolution(candidate: candidate,
                                                       packages: [InstallerFixtures.package(candidate)],
                                                       directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        let staged = try await InstallerFixtures.makeStaged(in: root, prepared: prepared, node: node, resolution: resolution)
        let receipt = try InstallReceiptWriter().read(from: staged.stagingDirectory)
        XCTAssertEqual(receipt.release, staged.resolvedRelease)
        XCTAssertEqual(receipt.cacheKey, staged.cacheKey)
        XCTAssertEqual(receipt.node, node)
        XCTAssertEqual(receipt.fileCount, 2)
        let json = try String(contentsOf: staged.stagingDirectory.url.appendingPathComponent("install-receipt.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("token="))
        XCTAssertFalse(json.contains("Set-Cookie"))

        let tampered = staged.stagingDirectory.appending("prefix")!.url.appendingPathComponent("fixture.txt")
        try Data("tampered".utf8).write(to: tampered)
        do {
            _ = try InstallReceiptWriter().read(from: staged.stagingDirectory)
            XCTFail("Tampered staged tree must fail receipt verification")
        } catch {
            XCTAssertEqual(installerCode(error), "install.receipt_tree_mismatch")
        }
    }

    func testInstallKeyUsesExactIdentityNotMutableChannel() throws {
        let root = try InstallerTemporaryRoot()
        let version = SemanticVersion(major: 1, minor: 2, patch: 3)
        let exact = try InstallerFixtures.candidate(version: version, channel: .exact(version))
        let tag = try InstallerFixtures.candidate(version: version, channel: .npmDistTag(name: "next"))
        let node = try InstallerFixtures.node(in: root)
        let exactResolution = InstallerFixtures.resolution(candidate: exact, packages: [InstallerFixtures.package(exact)], directory: root.url)
        let tagResolution = InstallerFixtures.resolution(candidate: tag, packages: [InstallerFixtures.package(tag)], directory: root.url)
        let exactPrepared = InstallerFixtures.prepared(candidate: exact, resolution: exactResolution)
        let tagPrepared = InstallerFixtures.prepared(candidate: tag, resolution: tagResolution)
        _ = node
        XCTAssertEqual(InstallerSupport.installKey(for: exactPrepared), InstallerSupport.installKey(for: tagPrepared))
    }
}
