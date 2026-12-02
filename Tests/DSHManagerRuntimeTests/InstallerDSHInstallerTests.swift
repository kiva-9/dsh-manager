import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class DSHInstallerTests: XCTestCase {
    func testPublishReturnsVerifiedRuntimeGenerationWithReceipt() async throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let resolution = InstallerFixtures.resolution(candidate: candidate,
                                                       packages: [InstallerFixtures.package(candidate)],
                                                       directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        let sourceStaged = try await InstallerFixtures.makeStaged(in: root, prepared: prepared, node: node, resolution: resolution)
        let managerRoot = AbsolutePath(validating: root.url.appendingPathComponent("manager").path)!
        let staged = try managedStaged(sourceStaged, managerRoot: managerRoot)
        let installer = DSHInstaller(instanceID: InstanceID("instance-fixture"),
                                     managerRoot: managerRoot,
                                     clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        let generation = try await installer.publish(staged)
        XCTAssertEqual(generation.state, .verified)
        XCTAssertEqual(generation.release, staged.resolvedRelease)
        XCTAssertEqual(generation.node, node)
        XCTAssertTrue(FileManager.default.fileExists(atPath: generation.directory.url.appendingPathComponent("manifest.json").path))
        let receipt = try InstallReceiptWriter().read(from: generation.directory)
        XCTAssertEqual(receipt.release, generation.release)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managerRoot.appending("instances")!.url.path))
    }

    func testFailedPublishDoesNotCreateGenerationOrCurrentPointer() async throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let resolution = InstallerFixtures.resolution(candidate: candidate,
                                                       packages: [InstallerFixtures.package(candidate)],
                                                       directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        let sourceStaged = try await InstallerFixtures.makeStaged(in: root, prepared: prepared, node: node, resolution: resolution)
        let managerRoot = AbsolutePath(validating: root.url.appendingPathComponent("manager").path)!
        let staged = try managedStaged(sourceStaged, managerRoot: managerRoot)
        try Data("tampered".utf8).write(to: staged.stagingDirectory.appending("prefix")!.url.appendingPathComponent("fixture.txt"))
        let installer = DSHInstaller(instanceID: InstanceID("instance-fixture"), managerRoot: managerRoot)
        do {
            _ = try await installer.publish(staged)
            XCTFail("Tampered stage must not publish")
        } catch {
            XCTAssertEqual(installerCode(error), "install.receipt_tree_mismatch")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: managerRoot.appending("generations")!.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: managerRoot.appending("instances")!.url.path))
    }

    private func managedStaged(_ staged: StagedInstall, managerRoot: AbsolutePath) throws -> StagedInstall {
        let stagingRoot = managerRoot.appending("staging")!
        try InstallerSupport.ensurePrivateDirectory(stagingRoot)
        let destination = stagingRoot.appending("candidate")!
        try FileManager.default.copyItem(at: staged.stagingDirectory.url, to: destination.url)
        return StagedInstall(resolvedRelease: staged.resolvedRelease,
                             lockfile: staged.lockfile,
                             scriptAudit: staged.scriptAudit,
                             stagingDirectory: destination,
                             cacheKey: staged.cacheKey,
                             preparedAt: staged.preparedAt)
    }
}
