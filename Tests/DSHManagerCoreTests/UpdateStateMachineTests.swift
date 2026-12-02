import Foundation
import Testing
@testable import DSHManagerCore

@Suite("UpdateStateMachine")
struct UpdateStateMachineTests {
    @Test("T24 follows the exact architecture happy path with one staging install")
    func happyPath() throws {
        let candidate = try Fixtures.candidate()
        let prepared = try Fixtures.prepared(candidate: candidate)
        let resolved = try Fixtures.resolved(prepared: prepared)
        let stop = StopRequest(reason: .update, requestedAt: Fixtures.now)
        var machine = UpdateStateMachine()
        var names: [String] = []

        let phases: [UpdatePhase] = [
            .checking, .updateAvailable(candidate), .downloading(candidate), .verifying(candidate),
            .stagingInstall(prepared), .ready(resolved), .preflight(resolved), .stopping(stop),
            .backingUp("backup"), .preparingData(old: "old-data", new: "new-data"),
            .smokeTesting("new-activation"), .switching(old: "old-activation", new: "new-activation"),
            .restarting("new-activation"), .healthObserving("new-activation"),
            .committed("new-activation", .updated)
        ]
        for phase in phases {
            try machine.transition(to: phase)
            names.append(machine.phase.serializedName)
        }

        #expect(names == [
            "CHECKING", "UPDATE_AVAILABLE", "DOWNLOADING", "VERIFYING", "STAGING_INSTALL",
            "READY", "PREFLIGHT", "STOPPING", "BACKING_UP", "PREPARING_DATA", "SMOKE_TESTING",
            "SWITCHING", "RESTARTING", "HEALTH_OBSERVING", "COMMITTED"
        ])
        #expect(machine.stagingInstallCount == 1)
        #expect(names.filter { $0 == "STAGING_INSTALL" }.count == 1)
    }

    @Test("Illegal jumps are rejected without changing state")
    func illegalTransitions() throws {
        var machine = UpdateStateMachine()
        #expect(machine.canTransition(to: .checking))
        #expect(!machine.canTransition(to: .committed("activation", .updated)))
        #expect(throws: DSHManagerError.self) {
            try machine.transition(to: .committed("activation", .updated))
        }
        #expect(machine.phase == .idle)
        #expect(machine.history.isEmpty)
    }

    @Test("Candidate and prepared release identities cannot change mid-flight")
    func identitiesAreFixed() throws {
        let candidate = try Fixtures.candidate()
        let otherCandidate = try Fixtures.candidate(channel: .exact(try Fixtures.version("9.9.9")))
        var machine = UpdateStateMachine(phase: .updateAvailable(candidate))
        #expect(!machine.canTransition(to: .downloading(otherCandidate)))

        let prepared = try Fixtures.prepared(candidate: candidate)
        let otherPrepared = try Fixtures.prepared(candidate: otherCandidate)
        machine = UpdateStateMachine(phase: .stagingInstall(prepared))
        #expect(!machine.canTransition(to: .ready(try Fixtures.resolved(prepared: otherPrepared))))
    }

    @Test("T25 staging install cannot be executed twice in one transaction")
    func stagingInstallOnlyOnce() throws {
        let candidate = try Fixtures.candidate()
        let prepared = try Fixtures.prepared(candidate: candidate)
        var machine = UpdateStateMachine()
        try machine.transition(to: .checking)
        try machine.transition(to: .updateAvailable(candidate))
        try machine.transition(to: .downloading(candidate))
        try machine.transition(to: .verifying(candidate))
        try machine.transition(to: .stagingInstall(prepared))
        let error = UpdateError.invalidTransition(from: .verifying(candidate), to: .stagingInstall(prepared))
        try machine.transition(to: .retryableError(error))
        try machine.transition(to: .checking)
        try machine.transition(to: .updateAvailable(candidate))
        try machine.transition(to: .downloading(candidate))
        try machine.transition(to: .verifying(candidate))
        #expect(!machine.canTransition(to: .stagingInstall(prepared)))
        #expect(throws: DSHManagerError.self) { try machine.transition(to: .stagingInstall(prepared)) }
        #expect(machine.stagingInstallCount == 1)
    }

    @Test("Preflight can defer for unknown tasks and later resume")
    func deferAndResume() throws {
        let resolved = try Fixtures.resolved()
        var machine = UpdateStateMachine(phase: .ready(resolved))
        try machine.transition(to: .preflight(resolved))
        try machine.transition(to: .deferred(.taskStateUnknown))
        try machine.transition(to: .preflight(resolved))
        try machine.transition(to: .stopping(StopRequest(reason: .update, requestedAt: Fixtures.now)))
        try machine.transition(to: .ready(resolved))
        #expect(machine.phase == .ready(resolved))
    }

    @Test("T49 post-switch failure can roll back or require recovery")
    func rollbackAndRecovery() throws {
        let plan = RollbackPlan(
            oldActivationID: "old-activation",
            newActivationID: "new-activation",
            retainedDataGenerationID: "new-data",
            backupID: "backup",
            reason: "health observation failed"
        )
        var rollback = UpdateStateMachine(phase: .switching(old: "old-activation", new: "new-activation"))
        try rollback.transition(to: .rollingBack(plan))
        try rollback.transition(to: .committed("old-activation", .restoredPrevious))
        #expect(rollback.phase == .committed("old-activation", .restoredPrevious))

        var recovery = UpdateStateMachine(phase: .healthObserving("new-activation"))
        try recovery.transition(to: .recoveryRequired(.switchOutcomeUnknown))
        #expect(!recovery.canTransition(to: .idle))
        #expect(recovery.phase == .recoveryRequired(.switchOutcomeUnknown))
    }
}
