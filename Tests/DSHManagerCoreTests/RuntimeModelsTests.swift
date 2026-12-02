import Foundation
import Testing
@testable import DSHManagerCore

@Suite("RuntimeModels")
struct RuntimeModelsTests {
    @Test("Activation fixes both runtime and data generation identities")
    func activationFixesBothGenerations() throws {
        let activation = try Fixtures.activation(runtimeID: "runtime-a", dataID: "data-b")
        #expect(activation.runtimeGenerationID == "runtime-a")
        #expect(activation.dataGenerationID == "data-b")
        #expect(activation.instanceID == "instance")
        #expect(activation.manifestHash == "activation-manifest")
    }

    @Test("Generation paths are absolute and distinct")
    func generationPathsAreUnambiguous() throws {
        let runtime = try Fixtures.runtimeGeneration()
        let data = try Fixtures.dataGeneration()
        #expect(runtime.directory.rawValue.hasPrefix("/"))
        #expect(data.directory.rawValue.hasPrefix("/"))
        #expect(data.dshHome.rawValue.hasPrefix(data.directory.rawValue + "/"))
        #expect(data.agentsHome.rawValue.hasPrefix(data.directory.rawValue + "/"))
        #expect(data.dshHome != data.agentsHome)
        #expect(runtime.directory != data.directory)
    }

    @Test("Runtime identity records checksum-only signature evidence honestly")
    func runtimeSignatureEvidence() throws {
        let node = try Fixtures.node()
        #expect(node.signatureStatus == .httpsAndSha256Only)
        #expect(node.abi == "127")
        #expect(node.os == "macos")
        #expect(node.arch == "arm64")
    }

    @Test("Staged install and smoke results are Codable values")
    func stagedInstallAndSmokeRoundTrip() throws {
        let resolved = try Fixtures.resolved()
        let staged = StagedInstall(
            resolvedRelease: resolved,
            lockfile: resolved.prepared.lockfile,
            scriptAudit: resolved.prepared.lifecycleScripts,
            stagingDirectory: try Fixtures.path("/tmp/dsh-manager-tests/staging"),
            cacheKey: resolved.installKey,
            preparedAt: Fixtures.now
        )
        let smoke = SmokeReport(
            generationID: "runtime-generation",
            dataGenerationID: "data-generation",
            versionPassed: true,
            helpPassed: true,
            webPassed: true,
            nativePassed: false,
            testedAt: Fixtures.now,
            diagnostics: ["native addon failed"]
        )
        #expect(!smoke.passed)
        let decodedStaged = try JSONDecoder().decode(StagedInstall.self, from: JSONEncoder().encode(staged))
        let decodedSmoke = try JSONDecoder().decode(SmokeReport.self, from: JSONEncoder().encode(smoke))
        #expect(decodedStaged == staged)
        #expect(decodedSmoke == smoke)
    }
}
