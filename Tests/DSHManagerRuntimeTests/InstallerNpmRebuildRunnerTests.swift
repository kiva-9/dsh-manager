import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class NpmRebuildRunnerTests: XCTestCase {
    func testRebuildUsesForegroundScriptsAndFailsOnNonzeroExit() async throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root, script: "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$HOME/rebuild-args\"\nexit 0\n")
        let npmCLI = root.url.appendingPathComponent("npm-cli.js")
        try Data().write(to: npmCLI)
        let workspace = try NpmWorkspace(root: AbsolutePath(validating: root.url.appendingPathComponent("workspace").path)!)
        let resolution = InstallerFixtures.resolution(candidate: candidate, packages: [], directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        let inventory = try await NpmRebuildRunner().rebuild(prepared: prepared,
                                                             resolution: resolution,
                                                             node: node,
                                                             workspace: workspace,
                                                             npmCLI: npmCLI)
        XCTAssertTrue(inventory.records.isEmpty)
        let args = try String(contentsOf: workspace.home.url.appendingPathComponent("rebuild-args"), encoding: .utf8)
        XCTAssertTrue(args.contains("rebuild\n--foreground-scripts\n--offline\n"))

        let failingNode = try InstallerFixtures.node(in: root, script: "#!/bin/sh\nexit 9\n")
        do {
            _ = try await NpmRebuildRunner().rebuild(prepared: prepared,
                                                     resolution: resolution,
                                                     node: failingNode,
                                                     workspace: workspace,
                                                     npmCLI: npmCLI)
            XCTFail("Failed lifecycle script must fail rebuild")
        } catch {
            XCTAssertEqual(installerCode(error), "install.command_failed")
        }
    }
}
