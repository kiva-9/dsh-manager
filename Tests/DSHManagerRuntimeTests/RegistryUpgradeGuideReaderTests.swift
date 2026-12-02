import CryptoKit
import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class UpgradeGuideReaderTests: XCTestCase {
    func testReadsOnlyExactVersionGuidesAndFlagsIrreversibleMigration() throws {
        let root = try RegistryTemporaryRoot()
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let readme = "# Upgrade guide\n\nRead the guide for the exact target release.\n"
        let guide = "# Data migration\n\nThis migration is irreversible and cannot be rolled back without restoring a backup.\n"
        let archiveURL = root.url.appendingPathComponent("guides.tgz")
        try RegistryTarFixture.archive([
            .file("package/docs/upgrade-guide/README.md", readme),
            .file("package/docs/upgrade-guide/v9.4.0/data/guide.md", guide),
            .file("package/docs/upgrade-guide/v9.3.0/other/guide.md", "# Other release\n\nMust not be read.\n")
        ]).write(to: archiveURL)
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let reading = try UpgradeGuideReader().read(from: archiveURL, version: version, now: now)
        XCTAssertEqual(reading.entries.count, 2)
        XCTAssertTrue(reading.entries.allSatisfy { !$0.sourcePath.rawValue.contains("9.3.0") })
        let irreversible = try XCTUnwrap(reading.entries.first { $0.sourcePath.rawValue.hasSuffix("data/guide.md") })
        XCTAssertEqual(irreversible.risk, .irreversible)
        XCTAssertEqual(irreversible.title, "Data migration")
        XCTAssertEqual(irreversible.contentHash, SHA256.hash(data: Data(guide.utf8)).map { String(format: "%02x", $0) }.joined())
        XCTAssertTrue(reading.compatibility.hasIrreversibleMigrations)
        XCTAssertTrue(reading.compatibility.requiresBackup)
        XCTAssertEqual(reading.compatibility.evaluatedAt, now)
        XCTAssertFalse(reading.compatibility.issues.isEmpty)
    }

    func testMissingReadmeFailsButMissingVersionGuideIsReported() throws {
        let root = try RegistryTemporaryRoot()
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let missingReadme = root.url.appendingPathComponent("missing-readme.tgz")
        try RegistryTarFixture.archive([.file("package/docs/upgrade-guide/v9.4.0/guide.md", "# Guide\n")]).write(to: missingReadme)
        do {
            _ = try UpgradeGuideReader().read(from: missingReadme, version: version)
            XCTFail("Missing README should fail")
        } catch {
            XCTAssertEqual(registryCode(error), "upgrade_guide.missing")
        }

        let generalOnly = root.url.appendingPathComponent("general-only.tgz")
        try RegistryTarFixture.archive([.file("package/docs/upgrade-guide/README.md", "# General guide\n")]).write(to: generalOnly)
        let reading = try UpgradeGuideReader().read(from: generalOnly, version: version)
        XCTAssertEqual(reading.entries.count, 1)
        XCTAssertTrue(reading.compatibility.issues.contains { $0.contains("No version-specific upgrade guide") })
    }

    func testChangedTarballChangesGuideHashAndRisk() throws {
        let root = try RegistryTemporaryRoot()
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let firstURL = root.url.appendingPathComponent("first.tgz")
        let secondURL = root.url.appendingPathComponent("second.tgz")
        try RegistryTarFixture.archive([
            .file("package/docs/upgrade-guide/README.md", "# Guide\n"),
            .file("package/docs/upgrade-guide/v9.4.0/guide.md", "# Safe\n\nNo migration is required.\n")
        ]).write(to: firstURL)
        try RegistryTarFixture.archive([
            .file("package/docs/upgrade-guide/README.md", "# Guide\n"),
            .file("package/docs/upgrade-guide/v9.4.0/guide.md", "# Changed\n\nThis change is irreversible.\n")
        ]).write(to: secondURL)
        let reader = UpgradeGuideReader()
        let first = try reader.read(from: firstURL, version: version)
        let second = try reader.read(from: secondURL, version: version)
        XCTAssertNotEqual(first.entries.map(\.contentHash), second.entries.map(\.contentHash))
        XCTAssertFalse(first.compatibility.hasIrreversibleMigrations)
        XCTAssertTrue(second.compatibility.hasIrreversibleMigrations)
    }

    func testInvalidUTF8GuideIsRejected() throws {
        let root = try RegistryTemporaryRoot()
        let version = try XCTUnwrap(SemanticVersion("9.4.0"))
        let invalid = RegistryTarEntry(name: "package/docs/upgrade-guide/v9.4.0/guide.md", typeflag: "0", data: Data([0xFF, 0xFE]))
        let url = root.url.appendingPathComponent("invalid.tgz")
        try RegistryTarFixture.archive([
            .file("package/docs/upgrade-guide/README.md", "# Guide\n"),
            invalid
        ]).write(to: url)
        do {
            _ = try UpgradeGuideReader().read(from: url, version: version)
            XCTFail("Invalid UTF-8 should fail")
        } catch {
            XCTAssertEqual(registryCode(error), "upgrade_guide.invalid_text")
        }
    }
}
