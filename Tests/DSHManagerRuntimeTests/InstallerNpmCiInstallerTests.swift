import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class NpmCiInstallerTests: XCTestCase {
    func testValidatesNpmGeneratedTreeAndBinLink() throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let prefix = AbsolutePath(validating: root.url.appendingPathComponent("prefix").path)!
        let resolution = InstallerFixtures.resolution(candidate: candidate,
                                                       packages: [InstallerFixtures.package(candidate)],
                                                       directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        try makeTree(prefix: prefix, candidate: candidate)
        let tree = try NpmCiInstaller().validateInstalledTree(prepared: prepared,
                                                              resolution: resolution,
                                                              node: node,
                                                              prefix: prefix)
        XCTAssertEqual(tree.cliRelativePath, RelativePath("node_modules/@deepseek-ai/dsh/bin/dsh.js"))
        XCTAssertEqual(tree.symlinks.count, 1)
    }

    func testMissingBinLinkFailsValidation() throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let prefix = AbsolutePath(validating: root.url.appendingPathComponent("prefix").path)!
        let resolution = InstallerFixtures.resolution(candidate: candidate,
                                                       packages: [InstallerFixtures.package(candidate)],
                                                       directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        try makeTree(prefix: prefix, candidate: candidate)
        try FileManager.default.removeItem(at: prefix.url.appendingPathComponent("node_modules/.bin/dsh"))
        do {
            _ = try NpmCiInstaller().validateInstalledTree(prepared: prepared,
                                                            resolution: resolution,
                                                            node: node,
                                                            prefix: prefix)
            XCTFail("Missing bin link must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.npm_tree_bin_link_missing")
        }
    }

    private func makeTree(prefix: AbsolutePath, candidate: RegistryCandidate) throws {
        try InstallerSupport.ensurePrivateDirectory(prefix)
        let project: [String: Any] = ["name": "dsh-manager-install", "version": "0.0.0", "dependencies": [candidate.packageName: candidate.version.description]]
        try JSONSerialization.data(withJSONObject: project).write(to: prefix.url.appendingPathComponent("package.json"))
        let packageDirectory = prefix.appending(relative: RelativePath("node_modules/@deepseek-ai/dsh")!)
        try InstallerSupport.ensurePrivateDirectory(packageDirectory)
        let manifest: [String: Any] = ["name": candidate.packageName,
                                       "version": candidate.version.description,
                                       "bin": ["dsh": "bin/dsh.js"]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: packageDirectory.url.appendingPathComponent("package.json"))
        try InstallerFixtures.writeExecutable("#!/bin/sh\nexit 0\n", to: packageDirectory.url.appendingPathComponent("bin/dsh.js"))
        let binDirectory = prefix.url.appendingPathComponent("node_modules/.bin")
        try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: binDirectory.appendingPathComponent("dsh").path,
                                                    withDestinationPath: "../@deepseek-ai/dsh/bin/dsh.js")
    }
}
