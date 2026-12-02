import XCTest
import Foundation
import DSHManagerCore
@testable import DSHManagerPlatform

final class PlatformAutoStartRestorerTests: XCTestCase {
    func testOnlyAutoStartInstancesAreAdoptedOrStarted() async throws {
        let disabled = try Self.instance(id: "a-disabled", autoStart: false)
        let enabled = try Self.instance(id: "b-enabled", autoStart: true, portPolicy: .fixed(port: 4_321))
        let store = AutoStartFakeStore(instances: [disabled, enabled])
        let supervisor = AutoStartFakeSupervisor()
        let restorer = AutoStartRestorer(
            store: store,
            supervisor: supervisor,
            activationReader: { _ in try Self.activation(id: "activation", instanceID: "b-enabled") }
        )

        let results = try await restorer.restore()

        XCTAssertEqual(results.map(\.action), [.skippedAutoStartDisabled, .started])
        let adoptCalls = await supervisor.adoptCalls
        XCTAssertEqual(adoptCalls, [InstanceID("b-enabled")])
        let startCalls = await supervisor.startCalls
        XCTAssertEqual(startCalls.count, 1)
        XCTAssertEqual(startCalls[0].options.noOpen, true)
        XCTAssertEqual(startCalls[0].options.requestedPort, 4_321)
    }

    func testAdoptTakesPrecedenceAndRepeatedRestoreDoesNotSpawnAgain() async throws {
        let instance = try Self.instance(id: "instance", autoStart: true)
        let store = AutoStartFakeStore(instances: [instance])
        let supervisor = AutoStartFakeSupervisor()
        await supervisor.setAdoptedHandle(Self.handle(instanceID: instance.id))
        let restorer = AutoStartRestorer(
            store: store,
            supervisor: supervisor,
            activationReader: { _ in
                throw AutoStartRestoreError.activationNotFound
            }
        )

        let first = try await restorer.restore()
        let second = try await restorer.restore()

        XCTAssertEqual(first.map(\.action), [.adopted])
        XCTAssertEqual(second.map(\.action), [.alreadyRestored])
        let adoptCalls = await supervisor.adoptCalls
        let startCalls = await supervisor.startCalls
        XCTAssertEqual(adoptCalls, [instance.id])
        XCTAssertTrue(startCalls.isEmpty)
    }

    func testAdoptFailureDoesNotStartAnUnverifiedProcess() async throws {
        let instance = try Self.instance(id: "instance", autoStart: true)
        let store = AutoStartFakeStore(instances: [instance])
        let supervisor = AutoStartFakeSupervisor()
        await supervisor.setAdoptError(AutoStartTestError.adoptFailed)
        let restorer = AutoStartRestorer(
            store: store,
            supervisor: supervisor,
            activationReader: { _ in try Self.activation(id: "activation", instanceID: instance.id) }
        )

        let results = try await restorer.restore()

        XCTAssertEqual(results.map(\.action), [.failed])
        XCTAssertEqual(results.first?.errorCode, "autostart.operation_failed")
        let startCalls = await supervisor.startCalls
        XCTAssertTrue(startCalls.isEmpty)
    }

    func testMissingCurrentActivationDoesNotStart() async throws {
        let instance = try Self.instance(id: "instance", autoStart: true, activationID: nil)
        let store = AutoStartFakeStore(instances: [instance])
        let supervisor = AutoStartFakeSupervisor()
        let restorer = AutoStartRestorer(
            store: store,
            supervisor: supervisor,
            activationReader: { _ in
                throw AutoStartRestoreError.activationNotFound
            }
        )

        let results = try await restorer.restore()

        XCTAssertEqual(results.map(\.action), [.skippedMissingActivation])
        let startCalls = await supervisor.startCalls
        XCTAssertTrue(startCalls.isEmpty)
    }

    func testMismatchedActivationFailsClosed() async throws {
        let instance = try Self.instance(id: "instance", autoStart: true, activationID: "current")
        let store = AutoStartFakeStore(instances: [instance])
        let supervisor = AutoStartFakeSupervisor()
        let restorer = AutoStartRestorer(
            store: store,
            supervisor: supervisor,
            activationReader: { _ in try Self.activation(id: "other", instanceID: instance.id) }
        )

        let results = try await restorer.restore()

        XCTAssertEqual(results.map(\.action), [.failed])
        XCTAssertEqual(results.first?.errorCode, "autostart.activation_invalid")
        let startCalls = await supervisor.startCalls
        XCTAssertTrue(startCalls.isEmpty)
    }

    private static func instance(
        id: InstanceID,
        autoStart: Bool,
        activationID: ActivationID? = "activation",
        portPolicy: PortPolicy = .automatic
    ) throws -> Instance {
        let now = Date(timeIntervalSince1970: 1_000)
        return Instance(
            id: id,
            displayName: id.rawValue,
            profileName: "work",
            dshHome: try XCTUnwrap(AbsolutePath(validating: "/tmp/dsh-manager-platform-tests/\(id.rawValue)/dsh-home")),
            agentsHome: try XCTUnwrap(AbsolutePath(validating: "/tmp/dsh-manager-platform-tests/\(id.rawValue)/agents-home")),
            portPolicy: portPolicy,
            launchArguments: [],
            autoStart: autoStart,
            desiredChannel: .exact(try XCTUnwrap(SemanticVersion("1.2.3"))),
            currentActivationID: activationID,
            previousActivationID: nil,
            sharedRoots: [],
            revision: 1,
            createdAt: now,
            updatedAt: now
        )
    }

    private static func activation(id: ActivationID, instanceID: InstanceID) throws -> ActivationRecord {
        let now = Date(timeIntervalSince1970: 1_000)
        return ActivationRecord(
            id: id,
            instanceID: instanceID,
            runtimeGenerationID: "runtime",
            dataGenerationID: "data",
            manifestHash: "manifest",
            createdAt: now,
            activatedAt: now
        )
    }

    fileprivate static func handle(instanceID: InstanceID) -> ProcessHandle {
        ProcessHandle(
            instanceID: instanceID,
            launchID: "launch",
            activationID: "activation",
            runtimeGenerationID: "runtime",
            dataGenerationID: "data",
            pid: 123,
            processGroupID: 123,
            processStartTime: 456,
            executableIdentity: "test-cdhash",
            startedAt: Date(timeIntervalSince1970: 1_000)
        )
    }
}

private enum AutoStartTestError: Error {
    case adoptFailed
    case unimplemented
}

private struct AutoStartStartCall: Sendable {
    let instance: Instance
    let activation: ActivationRecord
    let options: LaunchOptions
}

private actor AutoStartFakeStore: InstanceStoring {
    let instances: [Instance]

    init(instances: [Instance]) {
        self.instances = instances
    }

    func snapshot() async throws -> [Instance] { instances }
    func instance(id: InstanceID) async throws -> Instance? { instances.first { $0.id == id } }
    func create(_ draft: InstanceDraft) async throws -> Instance { throw AutoStartTestError.unimplemented }
    func apply(_ patch: InstancePatch, to instanceID: InstanceID, expectedRevision: Int) async throws -> Instance { throw AutoStartTestError.unimplemented }
    func activate(
        _ activationID: ActivationID,
        previousActivationID: ActivationID?,
        instanceID: InstanceID,
        expectedRevision: Int
    ) async throws -> Instance { throw AutoStartTestError.unimplemented }
    func generations(instanceID: InstanceID) async throws -> [GenerationRecord] { [] }
    func protectGeneration(_ generationID: RuntimeGenerationID, protected: Bool) async throws {}
    func delete(_ instanceID: InstanceID, policy: InstanceDeletionPolicy) async throws -> DeletionReport {
        throw AutoStartTestError.unimplemented
    }
}

private actor AutoStartFakeSupervisor: ProcessSupervising {
    private(set) var adoptCalls: [InstanceID] = []
    private(set) var startCalls: [AutoStartStartCall] = []
    private var adoptedHandles: [InstanceID: ProcessHandle] = [:]
    private var adoptError: (any Error)?

    func setAdoptedHandle(_ handle: ProcessHandle) {
        adoptedHandles[handle.instanceID] = handle
    }

    func setAdoptError(_ error: any Error) {
        adoptError = error
    }

    func adopt(instanceID: InstanceID) async throws -> ProcessHandle? {
        adoptCalls.append(instanceID)
        if let adoptError { throw adoptError }
        return adoptedHandles[instanceID]
    }

    func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        startCalls.append(AutoStartStartCall(instance: instance, activation: activation, options: options))
        let handle = PlatformAutoStartRestorerTests.handle(instanceID: instance.id)
        adoptedHandles[instance.id] = handle
        return handle
    }

    func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit { throw AutoStartTestError.unimplemented }
    func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        throw AutoStartTestError.unimplemented
    }
    func detach(instanceID: InstanceID) async {}
    func handle(for instanceID: InstanceID) async -> ProcessHandle? { adoptedHandles[instanceID] }
    func metrics(for instanceID: InstanceID) async -> ProcessMetrics? { nil }
}
