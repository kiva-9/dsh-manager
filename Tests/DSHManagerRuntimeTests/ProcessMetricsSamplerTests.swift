import DSHManagerCore
import Darwin
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class ProcessMetricsSamplerTests: XCTestCase {
    func testInvalidOrReusedPIDReturnsNilInsteadOfZeroMetrics() async throws {
        let sampler = ProcessMetricsSampler()
        let base = makeProcessTestHandle()
        let invalid = ProcessHandle(instanceID: base.instanceID,
                                    launchID: base.launchID,
                                    activationID: base.activationID,
                                    runtimeGenerationID: base.runtimeGenerationID,
                                    dataGenerationID: base.dataGenerationID,
                                    pid: Int32.max,
                                    processGroupID: Int32.max,
                                    processStartTime: 1,
                                    executableIdentity: "cdhash-sha256-test",
                                    startedAt: Date())
        let missing = await sampler.sample(handle: invalid)
        XCTAssertNil(missing)

        let inspector = LiveProcessIdentityInspector()
        let identity = try XCTUnwrap(inspector.identity(for: getpid()))
        let reused = ProcessHandle(instanceID: base.instanceID,
                                   launchID: base.launchID,
                                   activationID: base.activationID,
                                   runtimeGenerationID: base.runtimeGenerationID,
                                   dataGenerationID: base.dataGenerationID,
                                   pid: getpid(),
                                   processGroupID: identity.pgid,
                                   processStartTime: identity.startTime &+ 1,
                                   executableIdentity: identity.executableIdentity,
                                   startedAt: Date())
        let mismatched = await sampler.sample(handle: reused)
        XCTAssertNil(mismatched)
    }

    func testCurrentProcessReturnsReadOnlyResourceSample() async throws {
        let inspector = LiveProcessIdentityInspector()
        let identity = try XCTUnwrap(inspector.identity(for: getpid()))
        let handle = ProcessHandle(instanceID: "instance-test",
                                   launchID: "launch-test",
                                   activationID: "activation-test",
                                   runtimeGenerationID: "runtime-test",
                                   dataGenerationID: "data-test",
                                   pid: getpid(),
                                   processGroupID: identity.pgid,
                                   processStartTime: identity.startTime,
                                   executableIdentity: identity.executableIdentity,
                                   startedAt: Date().addingTimeInterval(-1))
        let sampler = ProcessMetricsSampler()
        let sample = await sampler.sample(handle: handle)
        let metrics = try XCTUnwrap(sample)

        XCTAssertEqual(metrics.instanceID, handle.instanceID)
        XCTAssertGreaterThanOrEqual(metrics.uptime, .zero)
        XCTAssertGreaterThanOrEqual(metrics.cpuUsage, 0)
        XCTAssertTrue(metrics.cpuUsage.isFinite)
        XCTAssertGreaterThan(metrics.residentMemoryBytes, 0)
        XCTAssertGreaterThan(metrics.threadCount, 0)
    }
}
