import Foundation
import Testing
@testable import DSHManagerCore

@Suite("EvidenceModels")
struct EvidenceModelsTests {
    @Test("Freshness fails closed for stale and missing sources")
    func freshnessFailsClosed() {
        let now = Fixtures.now
        let fresh = Fixtures.freshEvidence(now: now)
        #expect(fresh.isFresh(requiredSources: [.processSupervisor, .healthProbe], at: now))
        #expect(!fresh.isFresh(requiredSources: [.processSupervisor, .healthProbe], at: now.addingTimeInterval(61)))

        let missing = EvidenceFreshness.missing([.processSupervisor, .healthProbe])
        #expect(missing.observedAt == nil)
        #expect(Set(missing.missingSources) == [.processSupervisor, .healthProbe])
        #expect(!missing.isFresh(at: now))
        #expect(missing.unconfirmedReason == "missing_source:processSupervisor")
    }

    @Test("Partial coverage is visible rather than promoted to complete")
    func partialCoverage() {
        let status = EvidenceSourceStatus(
            source: .storage,
            observedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(60),
            coverage: .partial,
            failureReason: "one volume unavailable"
        )
        let freshness = EvidenceFreshness(sources: [status])
        #expect(status.isFresh(at: Fixtures.now))
        #expect(freshness.isFresh(at: Fixtures.now))
        #expect(freshness.unconfirmedReason == "storage")
    }

    @Test("Observed values carry source and expiry")
    func observedValues() {
        let value = ObservedValue(
            value: 42,
            observedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(10),
            source: .processSupervisor
        )
        #expect(value.isFresh(at: Fixtures.now))
        #expect(!value.isFresh(at: Fixtures.now.addingTimeInterval(11)))
        #expect(value.source == .processSupervisor)
    }

    @Test("Incomplete storage usage does not fabricate a zero total")
    func storageUsageDoesNotFabricateZero() {
        let incomplete = StorageUsage(
            instanceID: "instance",
            bytesByCategory: [.dshHome: 100],
            sampledAt: Fixtures.now,
            isComplete: false
        )
        #expect(incomplete.bytes(for: .dshHome) == 100)
        #expect(incomplete.bytes(for: .agentsHome) == nil)
        #expect(incomplete.totalBytes == nil)

        let complete = StorageUsage(
            instanceID: "instance",
            bytesByCategory: Dictionary(uniqueKeysWithValues: StorageCategory.allCases.map { ($0, Int64(10)) }),
            sampledAt: Fixtures.now,
            isComplete: true
        )
        #expect(complete.totalBytes == Int64(StorageCategory.allCases.count * 10))
    }
}
