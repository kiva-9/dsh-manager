import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class InstallerSmokeRunnerTests: XCTestCase {
    func testVersionHelpNativeInventoryAndWebEvidencePass() async throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root, script: """
        #!/bin/sh
        case "$2" in
          --version) printf '1.2.3\\n' ;;
          --help) printf 'Usage: dsh\\n' ;;
          *) exit 1 ;;
        esac
        """)
        let resolution = InstallerFixtures.resolution(candidate: candidate,
                                                       packages: [InstallerFixtures.package(candidate)],
                                                       directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        let staged = try await InstallerFixtures.makeStaged(in: root, prepared: prepared, node: node, resolution: resolution)
        let generation = RuntimeGeneration(id: RuntimeGenerationID("runtime-fixture"),
                                           instanceID: InstanceID("instance-fixture"),
                                           release: staged.resolvedRelease,
                                           node: node,
                                           installKey: staged.cacheKey,
                                           directory: staged.stagingDirectory,
                                           manifestHash: String(repeating: "d", count: 64),
                                           state: .verified,
                                           createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let data = InstallerFixtures.dataGeneration(in: root)
        let runner = InstallerSmokeRunner(webProber: StubWebProber(),
                                          clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        let report = try await runner.run(generation: generation, dataGeneration: data)
        XCTAssertTrue(report.passed)
        XCTAssertTrue(report.versionPassed)
        XCTAssertTrue(report.helpPassed)
        XCTAssertTrue(report.nativePassed)
        XCTAssertTrue(report.webPassed)
    }

    func test303WithoutSignedCookieDoesNotPassWebSmoke() async throws {
        let root = try InstallerTemporaryRoot()
        let candidate = try InstallerFixtures.candidate()
        let node = try InstallerFixtures.node(in: root, script: "#!/bin/sh\nif [ \"$2\" = \"--version\" ]; then echo 1.2.3; else echo 'Usage: dsh'; fi\n")
        let resolution = InstallerFixtures.resolution(candidate: candidate,
                                                       packages: [InstallerFixtures.package(candidate)],
                                                       directory: root.url)
        let prepared = InstallerFixtures.prepared(candidate: candidate, resolution: resolution)
        let staged = try await InstallerFixtures.makeStaged(in: root, prepared: prepared, node: node, resolution: resolution)
        let generation = RuntimeGeneration(id: RuntimeGenerationID("runtime-fixture"),
                                           instanceID: InstanceID("instance-fixture"),
                                           release: staged.resolvedRelease,
                                           node: node,
                                           installKey: staged.cacheKey,
                                           directory: staged.stagingDirectory,
                                           manifestHash: String(repeating: "d", count: 64),
                                           state: .verified,
                                           createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let runner = InstallerSmokeRunner(webProber: StubWebProber(cookiePresent: false))
        do {
            _ = try await runner.run(generation: generation, dataGeneration: InstallerFixtures.dataGeneration(in: root))
            XCTFail("303 without Set-Cookie must fail")
        } catch {
            XCTAssertEqual(installerCode(error), "install.smoke_web_failed")
        }
    }
}

private struct StubWebProber: WebSmokeProbing {
    var cookiePresent = true

    func probe(generation: RuntimeGeneration,
               dataGeneration: DataGeneration,
               node: NodeRuntimeIdentity,
               cliExecutableURL: URL) async throws -> WebSmokeEvidence {
        WebSmokeEvidence(readyLogObserved: true,
                         authenticationStatus: 303,
                         signedCookiePresent: cookiePresent,
                         stoppedCleanly: true)
    }
}
