import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class TarballInspectorTests: XCTestCase {
    func testValidArchivePreservesExecutableAndSafeLinks() throws {
        let root = try RegistryTemporaryRoot()
        let archiveURL = root.url.appendingPathComponent("valid.tgz")
        let archive = RegistryTarFixture.archive([
            .directory("package"),
            .file("package/bin/cli", "#!/bin/sh\nexit 0\n", mode: 0o755),
            .file("package/lib/index.js", "module.exports = 1;\n"),
            .symlink("package/bin/link", "../lib/index.js"),
            .hardlink("package/bin/hard", "package/lib/index.js")
        ])
        try archive.write(to: archiveURL)
        let inspector = TarballInspector()
        let report = try inspector.inspect(at: archiveURL)
        XCTAssertEqual(report.rootPrefix, "package")
        XCTAssertEqual(report.entries.count, 5)
        XCTAssertEqual(report.totalUncompressedBytes, report.entries.reduce(0) { $0 + $1.size })

        let destination = root.url.appendingPathComponent("extracted")
        try inspector.extract(at: archiveURL, to: destination, rootPrefix: "package")
        let cli = destination.appendingPathComponent("bin/cli")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: cli.path))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: cli.path)[.posixPermissions] as? Int, 0o755)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("bin/link").path), "../lib/index.js")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("bin/hard").path))
    }

    func testPathTraversalAbsolutePathsAndUnsafeTypesAreRejectedBeforeExtraction() throws {
        let root = try RegistryTemporaryRoot()
        let inspector = TarballInspector()
        let malicious: [[RegistryTarEntry]] = [
            [.file("../escape", "x")],
            [.file("/absolute", "x")],
            [.file("C:/escape", "x")],
            [.file("package/../escape", "x")],
            [.file("package-evil/escape", "x")],
            [.symlink("package/link", "../../escape")],
            [.hardlink("package/link", "../escape")],
            [.fifo("package/pipe")],
            [.file("package/setuid", "x", mode: 0o4755)],
            [.file("package/duplicate", "x"), .file("package/duplicate", "y")]
        ]
        for (index, entries) in malicious.enumerated() {
            let archiveURL = root.url.appendingPathComponent("malicious-\(index).tgz")
            try RegistryTarFixture.archive(entries).write(to: archiveURL)
            do {
                _ = try inspector.inspect(at: archiveURL)
                XCTFail("Malicious archive \(index) should be rejected")
            } catch {
                XCTAssertTrue(error is IntegrityError)
            }
        }
    }

    func testWorldWritablePermissionsAreNormalized() throws {
        let root = try RegistryTemporaryRoot()
        let archiveURL = root.url.appendingPathComponent("world-writable.tgz")
        try RegistryTarFixture.archive([.file("package/file", "x", mode: 0o777)]).write(to: archiveURL)
        let report = try TarballInspector().inspect(at: archiveURL)
        XCTAssertEqual(report.entries.first?.permissions, 0o755)
    }

    func testExpansionLimitsAndChangedArchiveFailClosed() throws {
        let root = try RegistryTemporaryRoot()
        let archiveURL = root.url.appendingPathComponent("large.tgz")
        try RegistryTarFixture.archive([.file("package/large", String(repeating: "x", count: 2048))]).write(to: archiveURL)
        let limited = TarballInspector(limits: TarballInspectionLimits(maximumFileBytes: 1024, maximumTotalBytes: 4096))
        do {
            _ = try limited.inspect(at: archiveURL)
            XCTFail("Oversized entry should be rejected")
        } catch {
            XCTAssertEqual(registryCode(error), "archive.expansion_limit")
        }

        let first = RegistryTarFixture.archive([.file("package/file", "first")])
        let second = RegistryTarFixture.archive([.file("package/file", "second")])
        let normal = TarballInspector()
        let report = try normal.inspect(at: archiveURL)
        XCTAssertEqual(report.entries.count, 1)
        XCTAssertEqual(try normal.inspect(at: archiveURL).entries, report.entries)
        XCTAssertNotEqual(first, second)
    }

    func testMissingRootAndExistingDestinationAreRejected() throws {
        let root = try RegistryTemporaryRoot()
        let inspector = TarballInspector()
        let archiveURL = root.url.appendingPathComponent("valid.tgz")
        try RegistryTarFixture.archive([.file("package/file", "x")]).write(to: archiveURL)
        do {
            _ = try inspector.inspect(at: archiveURL, rootPrefix: "other")
            XCTFail("Wrong root prefix should fail")
        } catch {
            XCTAssertTrue(error is IntegrityError)
        }
        let destination = root.url.appendingPathComponent("exists")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            try inspector.extract(at: archiveURL, to: destination, rootPrefix: "package")
            XCTFail("Existing destination should fail")
        } catch {
            XCTAssertEqual(registryCode(error), "archive.destination_exists")
        }
    }
}
