import Foundation
import Testing
@testable import DSHManagerCore

@Suite("ReleaseModels")
struct ReleaseModelsTests {
    @Test("Registry candidates do not contain upgrade guide claims")
    func candidateHasNoUpgradeGuide() throws {
        let candidate = try Fixtures.candidate()
        let data = try JSONEncoder().encode(candidate)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["upgradeGuideEntries"] == nil)
        #expect(object["compatibility"] == nil)
    }

    @Test("Prepared releases contain tarball-derived guide and compatibility data")
    func preparedContainsGuide() throws {
        let prepared = try Fixtures.prepared()
        #expect(prepared.upgradeGuideEntries.count == 1)
        #expect(prepared.compatibility.requiresBackup)
        let decoded = try JSONDecoder().decode(PreparedRelease.self, from: JSONEncoder().encode(prepared))
        #expect(decoded == prepared)
    }

    @Test("A moved dist-tag does not change installation identity")
    func tagDoesNotChangeInstallIdentity() throws {
        let exact = try Fixtures.candidate(channel: .exact(try Fixtures.version("1.2.3")))
        let movedTag = try Fixtures.candidate(channel: .npmDistTag(name: "next"))
        let exactPrepared = try Fixtures.prepared(candidate: exact)
        let tagPrepared = try Fixtures.prepared(candidate: movedTag)

        #expect(exactPrepared.installIdentity == tagPrepared.installIdentity)
        #expect(exactPrepared.installIdentity.cacheKeyValue == tagPrepared.installIdentity.cacheKeyValue)
        #expect(exactPrepared.candidate.version == tagPrepared.candidate.version)

        let installed = try Fixtures.resolved(prepared: exactPrepared)
        let laterResolution = try Fixtures.resolved(prepared: tagPrepared)
        #expect(installed.installKey == laterResolution.installKey)
        #expect(installed.installIdentity == laterResolution.installIdentity)
        #expect(installed.prepared.candidate.channel == .exact(try Fixtures.version("1.2.3")))
    }

    @Test("Release models round-trip through Codable")
    func releaseCodableRoundTrip() throws {
        let resolved = try Fixtures.resolved()
        let decoded = try JSONDecoder().decode(ResolvedRelease.self, from: JSONEncoder().encode(resolved))
        #expect(decoded == resolved)
        #expect(decoded.installIdentity.packageName == "@deepseek-ai/dsh")
        #expect(decoded.installIdentity.architectures == ["arm64"])
    }
}
