import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class LifecycleScriptAuditorTests: XCTestCase {
    func testInstalledScriptsAreDisclosedAndChangesFail() throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let manifest = """
        {"name":"@deepseek-ai/dsh","version":"1.2.3","scripts":{"install":"node install.js","postinstall":"node post.js"}}
        """
        let package = InstallerFixtures.package(candidate, hasInstallScript: true)
        let prefix = AbsolutePath(validating: root.url.appendingPathComponent("prefix").path)!
        let packageDirectory = prefix.appending(relative: RelativePath(package.path)!)
        try InstallerSupport.ensurePrivateDirectory(packageDirectory)
        try manifest.write(to: packageDirectory.url.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let resolution = InstallerFixtures.resolution(candidate: candidate, packages: [package], directory: root.url)
        let node = try InstallerFixtures.node(in: root)

        let scripts = try LifecycleScriptAuditor().discloseInstalledTree(prefix: prefix, resolution: resolution, node: node)
        XCTAssertEqual(scripts.map(\.scriptName), ["install", "postinstall"])
        XCTAssertTrue(scripts.allSatisfy { $0.auditDecision == .pendingConsent })

        let audited = try LifecycleScriptAuditor().auditInstalledTree(prefix: prefix,
                                                                      resolution: resolution,
                                                                      node: node,
                                                                      expectedScripts: scripts)
        XCTAssertEqual(audited.count, 2)
        XCTAssertTrue(audited.allSatisfy { $0.auditDecision == .approved })

        let changed = manifest.replacingOccurrences(of: "node install.js", with: "node changed.js")
        try changed.write(to: packageDirectory.url.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        do {
            _ = try LifecycleScriptAuditor().auditInstalledTree(prefix: prefix,
                                                                 resolution: resolution,
                                                                 node: node,
                                                                 expectedScripts: scripts)
            XCTFail("Changed script set must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.script_set_changed")
        }
    }

    func testScriptAbsentFromLockfileFlagIsRejected() throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let manifest = "{\"name\":\"@deepseek-ai/dsh\",\"version\":\"1.2.3\",\"scripts\":{\"install\":\"node install.js\"}}"
        let package = InstallerFixtures.package(candidate, hasInstallScript: false)
        let prefix = AbsolutePath(validating: root.url.appendingPathComponent("prefix").path)!
        let packageDirectory = prefix.appending(relative: RelativePath(package.path)!)
        try InstallerSupport.ensurePrivateDirectory(packageDirectory)
        try manifest.write(to: packageDirectory.url.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let resolution = InstallerFixtures.resolution(candidate: candidate, packages: [package], directory: root.url)
        let node = try InstallerFixtures.node(in: root)
        do {
            _ = try LifecycleScriptAuditor().discloseInstalledTree(prefix: prefix, resolution: resolution, node: node)
            XCTFail("Undisclosed script must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.script_undisclosed")
        }
    }
}
