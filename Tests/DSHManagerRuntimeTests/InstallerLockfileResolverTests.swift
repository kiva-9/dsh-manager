import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class LockfileResolverTests: XCTestCase {
    func testValidLockfileCapturesFamilyPlatformSRIAndScriptInventory() throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let data = lockfileData(candidate: candidate,
                                familyVersion: candidate.version.description,
                                includeSRI: true,
                                requiredWrongPlatform: false,
                                hasInstallScript: true)
        let resolution = try LockfileResolver().validate(lockfileData: data,
                                                          candidate: candidate,
                                                          node: node,
                                                          npmVersion: SemanticVersion(major: 10, minor: 0, patch: 0),
                                                          lockfileURL: root.url.appendingPathComponent("package-lock.json"),
                                                          packageJSONURL: root.url.appendingPathComponent("package.json"))
        XCTAssertEqual(resolution.packages.count, 3)
        XCTAssertEqual(resolution.descriptor.dependencies.filter { $0.name.hasPrefix("@deepseek-ai/dsh") }.count, 2)
        XCTAssertFalse(resolution.descriptor.optionalDependencySetHash.isEmpty)
        XCTAssertFalse(resolution.descriptor.scriptSetHash.isEmpty)
    }

    func testFamilyVersionMismatchFailsClosed() throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let data = lockfileData(candidate: candidate,
                                familyVersion: SemanticVersion(major: 9, minor: 0, patch: 0).description,
                                includeSRI: true,
                                requiredWrongPlatform: false,
                                hasInstallScript: false)
        do {
            _ = try LockfileResolver().validate(lockfileData: data,
                                                 candidate: candidate,
                                                 node: node,
                                                 npmVersion: SemanticVersion(major: 10, minor: 0, patch: 0),
                                                 lockfileURL: root.url.appendingPathComponent("package-lock.json"),
                                                 packageJSONURL: root.url.appendingPathComponent("package.json"))
            XCTFail("Family mismatch must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.family_version_mismatch")
        }
    }

    func testMissingSRIAndRequiredPlatformMismatchFailClosed() throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root)
        let missingSRI = lockfileData(candidate: candidate,
                                      familyVersion: candidate.version.description,
                                      includeSRI: false,
                                      requiredWrongPlatform: false,
                                      hasInstallScript: false)
        do {
            _ = try LockfileResolver().validate(lockfileData: missingSRI,
                                                 candidate: candidate,
                                                 node: node,
                                                 npmVersion: SemanticVersion(major: 10, minor: 0, patch: 0),
                                                 lockfileURL: root.url.appendingPathComponent("package-lock.json"),
                                                 packageJSONURL: root.url.appendingPathComponent("package.json"))
            XCTFail("Missing SRI must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.lockfile_sri_missing")
        }

        let wrongPlatform = lockfileData(candidate: candidate,
                                         familyVersion: candidate.version.description,
                                         includeSRI: true,
                                         requiredWrongPlatform: true,
                                         hasInstallScript: false)
        do {
            _ = try LockfileResolver().validate(lockfileData: wrongPlatform,
                                                 candidate: candidate,
                                                 node: node,
                                                 npmVersion: SemanticVersion(major: 10, minor: 0, patch: 0),
                                                 lockfileURL: root.url.appendingPathComponent("package-lock.json"),
                                                 packageJSONURL: root.url.appendingPathComponent("package.json"))
            XCTFail("Required platform mismatch must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.lockfile_platform_mismatch")
        }
    }

    private func lockfileData(candidate: RegistryCandidate,
                              familyVersion: String,
                              includeSRI: Bool,
                              requiredWrongPlatform: Bool,
                              hasInstallScript: Bool) -> Data {
        var dsh: [String: Any] = [
            "version": candidate.version.description,
            "resolved": candidate.registry.tarballURL.absoluteString,
            "hasInstallScript": hasInstallScript
        ]
        if includeSRI { dsh["integrity"] = candidate.registry.integrity }
        var family: [String: Any] = [
            "version": familyVersion,
            "resolved": "https://registry.npmjs.org/@deepseek-ai/dsh-subprocess-local/-/subprocess.tgz",
            "integrity": RegistryPackumentFactory.integrity(Data("family".utf8))
        ]
        family["name"] = "@deepseek-ai/dsh-subprocess-local"
        var dependency: [String: Any] = [
            "version": "2.0.0",
            "resolved": "https://registry.npmjs.org/dependency/-/dependency-2.0.0.tgz",
            "integrity": RegistryPackumentFactory.integrity(Data("dependency".utf8)),
            "optional": !requiredWrongPlatform,
            "os": requiredWrongPlatform ? ["win32"] : ["darwin"],
            "cpu": requiredWrongPlatform ? ["x64"] : ["arm64"]
        ]
        dependency["name"] = "dependency"
        let packages: [String: Any] = [
            "": ["name": "dsh-manager-install", "version": "0.0.0"],
            "node_modules/@deepseek-ai/dsh": dsh,
            "node_modules/@deepseek-ai/dsh-subprocess-local": family,
            "node_modules/dependency": dependency
        ]
        return try! JSONSerialization.data(withJSONObject: ["lockfileVersion": 3, "packages": packages], options: [.sortedKeys])
    }
}
