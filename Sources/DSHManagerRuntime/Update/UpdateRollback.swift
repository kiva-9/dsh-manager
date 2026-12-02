import Foundation
import DSHManagerCore

public struct RollbackVerification: Sendable, Hashable {
    public let instance: Instance
    public let process: ProcessHandle
    public let smoke: SmokeReport
    public let health: HealthReport

    public init(instance: Instance, process: ProcessHandle, smoke: SmokeReport, health: HealthReport) {
        self.instance = instance
        self.process = process
        self.smoke = smoke
        self.health = health
    }
}

public struct UpdateRollback: Sendable {
    private let generations: any GenerationStoring
    private let instances: any InstanceStoring
    private let switcher: ActivationSwitcher
    private let supervisor: any ProcessSupervising
    private let installer: any DSHInstalling
    private let health: any HealthProbing
    private let evidence: any StartupEvidenceProviding

    public init(generations: any GenerationStoring,
                instances: any InstanceStoring,
                switcher: ActivationSwitcher,
                supervisor: any ProcessSupervising,
                installer: any DSHInstalling,
                health: any HealthProbing,
                evidence: any StartupEvidenceProviding) {
        self.generations = generations
        self.instances = instances
        self.switcher = switcher
        self.supervisor = supervisor
        self.installer = installer
        self.health = health
        self.evidence = evidence
    }

    public func restore(instanceID: InstanceID, plan: RollbackPlan, wasRunning: Bool?) async throws {
        guard let wasRunning else { throw RecoveryRequiredError(reason: .manualIntervention("previous_process_state_unknown")) }
        if wasRunning { _ = try await rollback(instanceID: instanceID, plan: plan) }
        else { _ = try await restoreActivation(instanceID: instanceID, plan: plan) }
    }

    private func restoreActivation(instanceID: InstanceID, plan: RollbackPlan) async throws -> (Instance, ActivationRecord) {
        guard let instance = try await instances.instance(id: instanceID) else {
            throw UpdateOperationError(code: UpdateCode.transactionNotFound, message: "The instance is missing.")
        }
        var running = await supervisor.handle(for: instanceID)
        if running == nil { running = try await supervisor.adopt(instanceID: instanceID) }
        if let running {
            guard running.activationID == plan.newActivationID else { throw RecoveryRequiredError(reason: .processIdentityLost) }
            do {
                _ = try await supervisor.stop(instanceID: instanceID, policy: .graceful(timeout: .seconds(10)))
            } catch {
                throw RecoveryRequiredError(reason: .rollbackFailed(reason: "new_process_stop_failed"))
            }
            if await supervisor.handle(for: instanceID) != nil {
                throw RecoveryRequiredError(reason: .processIdentityLost)
            }
        }

        let oldActivation = try await generations.activation(id: plan.oldActivationID)
        let outcome = try await switcher.restore(oldActivation,
                                                expectedCurrent: plan.newActivationID,
                                                instanceID: instanceID,
                                                expectedRevision: instance.revision)
        switch outcome {
        case .unknown:
            throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
        case .switched:
            break
        case .unchanged:
            throw RecoveryRequiredError(reason: .switchOutcomeUnknown)
        }

        return (instance, oldActivation)
    }

    public func rollback(instanceID: InstanceID,
                         plan: RollbackPlan,
                         observationTimeout: Duration = .seconds(60)) async throws -> RollbackVerification {
        let (instance, oldActivation) = try await restoreActivation(instanceID: instanceID, plan: plan)
        let runtime = try await generations.runtime(id: oldActivation.runtimeGenerationID)
        let data = try await generations.data(id: oldActivation.dataGenerationID)
        let smoke = try await installer.smokeTest(runtime, dataGeneration: data)
        guard smoke.passed else {
            throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_version_smoke_failed"))
        }

        let process: ProcessHandle
        do {
            process = try await supervisor.start(instance: instance,
                                                 activation: oldActivation,
                                                 options: launchOptions(for: instance))
        } catch {
            throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_process_start_failed"))
        }
        guard process.activationID == oldActivation.id,
              process.runtimeGenerationID == oldActivation.runtimeGenerationID,
              process.dataGenerationID == oldActivation.dataGenerationID else {
            throw RecoveryRequiredError(reason: .processIdentityLost)
        }
        let startup = try await evidence.evidence(for: process)
        guard let readyURL = startup.readyURL, let token = startup.startupToken else {
            throw RecoveryRequiredError(reason: .processIdentityLost)
        }
        let report: HealthReport
        do {
            report = try await health.observe(handle: process,
                                              readyURL: readyURL,
                                              startupToken: token,
                                              timeout: observationTimeout)
        } catch {
            throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_health_observation_failed"))
        }
        guard report.coreReadyEvidenceSatisfied else {
            throw RecoveryRequiredError(reason: .rollbackFailed(reason: "old_ready_evidence_missing"))
        }
        guard let restoredInstance = try await instances.instance(id: instanceID) else {
            throw RecoveryRequiredError(reason: .rollbackFailed(reason: "instance_missing_after_rollback"))
        }
        _ = plan.retainedDataGenerationID
        _ = plan.backupID
        return RollbackVerification(instance: restoredInstance, process: process, smoke: smoke, health: report)
    }

    private func launchOptions(for instance: Instance) -> LaunchOptions {
        let port: UInt16?
        if case .fixed(let value) = instance.portPolicy { port = value } else { port = nil }
        return LaunchOptions(requestedPort: port,
                             noOpen: true,
                             startupTimeout: .seconds(120),
                             additionalAllowedArguments: instance.launchArguments)
    }
}
