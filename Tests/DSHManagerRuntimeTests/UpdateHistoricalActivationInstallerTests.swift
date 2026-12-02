import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class HistoricalActivationInstallerTests: XCTestCase {
    func testResolvesRetainedActivationThroughDynamicExactMetadata() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let registry = WS06FakeRegistry(candidate: WS06Fixtures.candidate(version: WS06Fixtures.oldVersion))
        let installer = HistoricalActivationInstaller(registry: registry, generations: harness.generations)

        let target = try await installer.resolve(harness.oldActivation.id)
        XCTAssertEqual(target.activation.id, harness.oldActivation.id)
        XCTAssertEqual(target.runtime.id, harness.oldRuntime.id)
        XCTAssertEqual(target.data.id, harness.oldData.id)
        XCTAssertEqual(target.refreshedCandidate.version, WS06Fixtures.oldVersion)
        let refreshCalls = await registry.refreshCalls
        XCTAssertEqual(refreshCalls, 1)
    }

    func testMetadataMismatchFailsClosed() async throws {
        let harness = try await WS06Harness(running: false)
        defer { harness.cleanup() }
        let registry = WS06FakeRegistry(candidate: WS06Fixtures.candidate(version: WS06Fixtures.newVersion))
        let installer = HistoricalActivationInstaller(registry: registry, generations: harness.generations)

        do {
            _ = try await installer.resolve(harness.oldActivation.id)
            XCTFail("Historical metadata mismatch should fail")
        } catch let error as UpdateOperationError {
            XCTAssertEqual(error.code, "update.historical_metadata_mismatch")
        }
    }
}
