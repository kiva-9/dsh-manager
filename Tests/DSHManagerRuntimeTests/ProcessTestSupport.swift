import DSHManagerCore
import DSHManagerStorage
import Darwin
import Foundation
import os
@testable import DSHManagerRuntime

let processTestVersion = SemanticVersion(major: 9, minor: 8, patch: 7)
let processTestNodeVersion = SemanticVersion(major: 99, minor: 1, patch: 2)

func makeProcessTestInstance(dshHome: AbsolutePath,
                             agentsHome: AbsolutePath,
                             currentActivationID: ActivationID? = nil) -> Instance {
    Instance(id: "instance-test",
             displayName: "Process Test",
             profileName: "test-profile",
             dshHome: dshHome,
             agentsHome: agentsHome,
             portPolicy: .automatic,
             launchArguments: [],
             autoStart: false,
             desiredChannel: .exact(processTestVersion),
             currentActivationID: currentActivationID,
             previousActivationID: nil,
             sharedRoots: [],
             revision: 1,
             createdAt: Date(timeIntervalSince1970: 1),
             updatedAt: Date(timeIntervalSince1970: 1))
}

func makeProcessTestActivation(instanceID: InstanceID,
                               runtimeGenerationID: RuntimeGenerationID,
                               dataGenerationID: DataGenerationID) -> ActivationRecord {
    ActivationRecord(id: "activation-test",
                     instanceID: instanceID,
                     runtimeGenerationID: runtimeGenerationID,
                     dataGenerationID: dataGenerationID,
                     manifestHash: "activation-manifest-hash",
                     createdAt: Date(timeIntervalSince1970: 1),
                     activatedAt: nil)
}

func makeProcessTestRuntime(instanceID: InstanceID,
                            directory: AbsolutePath,
                            nodeDirectory: AbsolutePath) -> RuntimeGeneration {
    let candidate = RegistryCandidate(
        packageName: "@deepseek-ai/dsh",
        channel: .exact(processTestVersion),
        version: processTestVersion,
        registry: RegistryProvenance(
            packumentURL: URL(string: "https://registry.npmjs.org/@deepseek-ai%2Fdsh")!,
            tarballURL: URL(string: "https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-test.tgz")!,
            integrity: "sha512-test",
            shasum: "shasum-test",
            fetchedAt: Date(timeIntervalSince1970: 1),
            source: .official
        ),
        engines: EngineRequirements(nodeRange: "^99.0.0"),
        platform: PlatformRequirements(os: "macos", architectures: ["arm64"], libc: nil),
        declaredFamilyVersion: processTestVersion,
        resolvedAt: Date(timeIntervalSince1970: 1)
    )
    let lockfile = LockfileDescriptor(
        lockfileHash: "lockfile-hash",
        nodeVersion: processTestNodeVersion,
        nodeABI: "1",
        npmVersion: SemanticVersion(major: 1, minor: 0, patch: 0),
        dependencies: [],
        optionalDependencySetHash: "optional-hash",
        scriptSetHash: "script-hash",
        generatedAt: Date(timeIntervalSince1970: 1)
    )
    let prepared = PreparedRelease(
        candidate: candidate,
        lockfile: lockfile,
        familyVersion: processTestVersion,
        optionalDependencySetHash: "optional-hash",
        lifecycleScripts: [],
        upgradeGuideEntries: [],
        compatibility: CompatibilityReport(isCompatible: true,
                                           requiresBackup: false,
                                           hasIrreversibleMigrations: false,
                                           issues: [],
                                           evaluatedAt: Date(timeIntervalSince1970: 1)),
        preparedAt: Date(timeIntervalSince1970: 1)
    )
    let release = ResolvedRelease(prepared: prepared,
                                  installKey: "install-key",
                                  generationManifestHash: "generation-hash")
    let node = NodeRuntimeIdentity(
        id: "node-test",
        version: processTestNodeVersion,
        abi: "1",
        os: "macos",
        arch: "arm64",
        downloadURL: URL(string: "https://nodejs.org/download/release/test.tar.gz")!,
        sha256: String(repeating: "a", count: 64),
        signatureStatus: .adHocSigned,
        directory: nodeDirectory
    )
    return RuntimeGeneration(id: "runtime-test",
                             instanceID: instanceID,
                             release: release,
                             node: node,
                             installKey: "install-key",
                             directory: directory,
                             manifestHash: "generation-hash",
                             state: .verified,
                             createdAt: Date(timeIntervalSince1970: 1))
}

func makeProcessTestDataGeneration(instanceID: InstanceID, directory: AbsolutePath) -> DataGeneration {
    DataGeneration(id: "data-test",
                   instanceID: instanceID,
                   parentID: nil,
                   directory: directory,
                   dshHome: directory.appending(relative: RelativePath("dsh-home")!),
                   agentsHome: directory.appending(relative: RelativePath("agents-home")!),
                   manifestHash: "data-hash",
                   state: .verified,
                   createdAt: Date(timeIntervalSince1970: 1))
}

func makeProcessTestHandle(instanceID: InstanceID = "instance-test",
                           launchID: LaunchID = "launch-test") -> ProcessHandle {
    ProcessHandle(instanceID: instanceID,
                  launchID: launchID,
                  activationID: "activation-test",
                  runtimeGenerationID: "runtime-test",
                  dataGenerationID: "data-test",
                  pid: 1234,
                  processGroupID: 1234,
                  processStartTime: 1000,
                  executableIdentity: "cdhash-sha256-test",
                  startedAt: Date(timeIntervalSince1970: 1))
}

func makeProcessTestReadyURL(handle: ProcessHandle, token: String = "startup-token-canary") throws -> ReadyURL {
    try ReadyURLParser.parse("dsh web: http://127.0.0.1:43123/?token=\(token)",
                             launchID: handle.launchID,
                             expectedHost: "127.0.0.1",
                             expectedPort: 43123)
}

actor FakeProcessKeychain: KeychainStoring {
    private var values: [KeychainDescriptor: Data] = [:]
    var failReads = false
    var failWrites = false
    var failDeletes = false

    func read(_ descriptor: KeychainDescriptor) throws -> Data? {
        if failReads { throw FakeProcessError.keychainFailure }
        return values[descriptor]
    }

    func write(_ data: Data, for descriptor: KeychainDescriptor) throws {
        if failWrites { throw FakeProcessError.keychainFailure }
        values[descriptor] = data
    }

    func delete(_ descriptor: KeychainDescriptor) throws {
        if failDeletes { throw FakeProcessError.keychainFailure }
        values[descriptor] = nil
    }

    func contains(_ descriptor: KeychainDescriptor) -> Bool { values[descriptor] != nil }

    func setFailReads(_ value: Bool) { failReads = value }
    func setFailWrites(_ value: Bool) { failWrites = value }
    func setFailDeletes(_ value: Bool) { failDeletes = value }
}

enum FakeProcessError: Error, Sendable {
    case keychainFailure
    case noResponse
    case invalidSpec
    case socketFailed
}

final class FakeProcessIdentityInspector: ProcessIdentityInspecting {
    private let identities = OSAllocatedUnfairLock(initialState: [Int32: HelperProcessIdentity]())
    private let boot: OSAllocatedUnfairLock<String?>
    init(bootID: String?) { boot = OSAllocatedUnfairLock(initialState: bootID) }
    func identity(for pid: Int32) -> HelperProcessIdentity? { identities.withLock { $0[pid] } }
    func bootID() -> String? { boot.withLock { $0 } }
    func setIdentity(_ identity: HelperProcessIdentity) { identities.withLock { $0[identity.pid] = identity } }
    func removeIdentity(pid: Int32) { identities.withLock { $0[pid] = nil } }
    func setBootID(_ value: String?) { boot.withLock { $0 = value } }
}

struct FakeGenerationProvider: LaunchGenerationProviding {
    let runtimeGeneration: RuntimeGeneration
    let dataGeneration: DataGeneration
    let activationRecord: ActivationRecord

    func currentActivation(instanceID: InstanceID) async throws -> ActivationRecord? {
        activationRecord.instanceID == instanceID ? activationRecord : nil
    }

    func runtime(id: RuntimeGenerationID) async throws -> RuntimeGeneration {
        guard id == runtimeGeneration.id else { throw FakeProcessError.invalidSpec }
        return runtimeGeneration
    }

    func data(id: DataGenerationID) async throws -> DataGeneration {
        guard id == dataGeneration.id else { throw FakeProcessError.invalidSpec }
        return dataGeneration
    }

    func activation(id: ActivationID) async throws -> ActivationRecord {
        guard id == activationRecord.id else { throw FakeProcessError.invalidSpec }
        return activationRecord
    }
}

struct TestSupervisorClock: SupervisorClock {
    private let instant = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

    func now() -> ContinuousClock.Instant { instant.withLock { $0 } }

    func sleep(for duration: Duration) async throws {
        instant.withLock { $0 = $0.advanced(by: duration) }
    }
}

actor FakeProcessMetricsSampler: ProcessMetricsSampling {
    var result: ProcessMetrics?

    func sample(handle: ProcessHandle) async -> ProcessMetrics? { result }

    func setResult(_ value: ProcessMetrics?) {
        result = value
    }
}

actor FakeSupervisorState {
    enum StopOutcome: Sendable {
        case stopped
        case timedOut
    }

    private var records: [LaunchID: HelperLaunchRecord] = [:]
    private var recordedCommands: [(LaunchID, HelperControlCommand)] = []
    private var outcome: StopOutcome = .stopped
    private var readyLine: String?

    func setRecord(_ record: HelperLaunchRecord) {
        records[record.launchID] = record
    }

    func record(for launchID: LaunchID) -> HelperLaunchRecord? {
        records[launchID]
    }

    func appendCommand(_ command: HelperControlCommand, launchID: LaunchID) {
        recordedCommands.append((launchID, command))
    }

    func commands() -> [(LaunchID, HelperControlCommand)] {
        recordedCommands
    }

    func setStopOutcome(_ value: StopOutcome) {
        outcome = value
    }

    func setReadyLine(_ value: String?) {
        readyLine = value
    }

    func response(to command: HelperControlCommand,
                  launchID: LaunchID,
                  requestID: UInt64) throws -> HelperControlResponse {
        guard var record = records[launchID] else { throw FakeProcessError.noResponse }
        switch command.operation {
        case .status:
            break
        case .adopt:
            record.adoptedAt = Date()
            if record.state == .detached { record.state = .running }
        case .detach:
            record.detachedAt = Date()
            if record.state == .running || record.state == .detached { record.state = .detached }
        case .stop:
            let evidence = HelperStopEvidence(reason: command.reason ?? .userRequested,
                                              termSentAt: Date(),
                                              graceDeadline: Date().addingTimeInterval(10),
                                              killSentAt: nil,
                                              outcomeCode: outcome == .timedOut ? "timedOut" : "stopped",
                                              residualProcesses: [])
            record.stop = evidence
            if outcome == .timedOut {
                record.state = .stopTimedOut
                record.exit = nil
            } else {
                record.state = .stopped
                record.exit = Self.normalExit()
            }
        case .forceStop:
            let evidence = HelperStopEvidence(reason: command.reason ?? .userRequested,
                                              termSentAt: record.stop?.termSentAt,
                                              graceDeadline: record.stop?.graceDeadline,
                                              killSentAt: Date(),
                                              outcomeCode: "stopped",
                                              residualProcesses: [])
            record.stop = evidence
            record.state = .stopped
            record.exit = Self.signalExit()
        case .subscribeLogs:
            break
        }
        record.lastValidatedAt = Date()
        records[launchID] = record
        return HelperControlResponse(type: "response",
                                     protocolVersion: 1,
                                     requestID: requestID,
                                     ok: true,
                                     errorCode: nil,
                                     message: nil,
                                     record: record,
                                     logCapacity: 256,
                                     droppedLogCount: 0,
                                     lastRequestID: requestID,
                                     initialLogs: nil,
                                     lastLogSequence: nil)
    }

    func logEntries() async -> [HelperLogEntry] {
        guard let readyLine else { return [] }
        return [HelperLogEntry(sequence: 1,
                               timestamp: Date(),
                               source: .stdout,
                               text: readyLine + "\n",
                               redactionVersion: 0)]
    }

    private static func normalExit() -> ProcessExit {
        ProcessExit(kind: .normal,
                    exitCode: 0,
                    signal: nil,
                    reason: .userRequested,
                    diagnosticPath: nil,
                    exitedAt: Date(),
                    isExpected: true)
    }

    private static func signalExit() -> ProcessExit {
        ProcessExit(kind: .signal,
                    exitCode: 0,
                    signal: SIGKILL,
                    reason: .userRequested,
                    diagnosticPath: nil,
                    exitedAt: Date(),
                    isExpected: true)
    }
}

actor FakeHelperControlSession: HelperControlSession {
    private let state: FakeSupervisorState
    private let launchID: LaunchID

    init(state: FakeSupervisorState, launchID: LaunchID) {
        self.state = state
        self.launchID = launchID
    }

    func command(_ command: HelperControlCommand, requestID: UInt64) async throws -> HelperControlResponse {
        await state.appendCommand(command, launchID: launchID)
        return try await state.response(to: command, launchID: launchID, requestID: requestID)
    }

    func logs(after sequence: UInt64,
              requestID: UInt64,
              onEntry: @escaping @Sendable (HelperLogEntry) async -> Void) async throws {
        await state.appendCommand(.init(operation: .subscribeLogs, afterSequence: sequence), launchID: launchID)
        for entry in await state.logEntries() {
            await onEntry(entry)
        }
    }

    func close() async {}
}

struct FakeHelperControlClient: HelperControlConnecting {
    let state: FakeSupervisorState

    func connect(socketPath: AbsolutePath,
                 launchID: LaunchID,
                 token: Data,
                 requestID: UInt64) async throws -> any HelperControlSession {
        guard token.count == 32 else { throw FakeProcessError.invalidSpec }
        return FakeHelperControlSession(state: state, launchID: launchID)
    }
}

actor FakeHelperLauncher: HelperLaunching {
    private let state: FakeSupervisorState
    private let inspector: FakeProcessIdentityInspector
    private let helperPID: Int32
    private let childPID: Int32
    private let bootID: String
    private let helperHash = String(repeating: "b", count: 64)
    private let childHash = String(repeating: "c", count: 64)
    private var launchedSpecs: [HelperLaunchSpec] = []

    init(state: FakeSupervisorState,
         inspector: FakeProcessIdentityInspector,
         helperPID: Int32 = 52001,
         childPID: Int32 = 52002,
         bootID: String = "boot-test") {
        self.state = state
        self.inspector = inspector
        self.helperPID = helperPID
        self.childPID = childPID
        self.bootID = bootID
    }

    func launch(_ spec: HelperLaunchSpec) async throws -> Int32 {
        launchedSpecs.append(spec)
        let values = try parse(spec.arguments)
        guard let instanceID = values["--instance-id"],
              let launchID = values["--launch-id"],
              let activationID = values["--activation-id"],
              let runtimeGenerationID = values["--runtime-generation-id"],
              let dataGenerationID = values["--data-generation-id"],
              let nodePath = values["--node"],
              let profile = values["--profile"],
              let portText = values["--port"],
              let port = UInt16(portText),
              let tokenRef = values["--token-keychain-ref"],
              let socketPath = values["--socket"] else {
            throw FakeProcessError.invalidSpec
        }
        try createParent(for: spec.recordPath)
        try createParent(for: spec.socketPath)
        let child = HelperProcessIdentity(pid: childPID,
                                          pgid: childPID,
                                          sid: childPID,
                                          startTime: 2000,
                                          path: nodePath,
                                          cdHash: childHash,
                                          teamID: nil)
        let supervisor = HelperProcessIdentity(pid: helperPID,
                                               pgid: helperPID,
                                               sid: helperPID,
                                               startTime: 1000,
                                               path: spec.executable.rawValue,
                                               cdHash: helperHash,
                                               teamID: nil)
        let now = Date()
        let record = HelperLaunchRecord(schemaVersion: 1,
                                        protocolVersion: 1,
                                        instanceID: InstanceID(instanceID),
                                        launchID: LaunchID(launchID),
                                        activationID: ActivationID(activationID),
                                        runtimeGenerationID: RuntimeGenerationID(runtimeGenerationID),
                                        dataGenerationID: DataGenerationID(dataGenerationID),
                                        bootID: bootID,
                                        supervisor: supervisor,
                                        child: child,
                                        executablePath: AbsolutePath(nodePath)!,
                                        profile: profile,
                                        requestedPort: port,
                                        controlSocketPath: AbsolutePath(socketPath)!,
                                        tokenKeychainRef: tokenRef,
                                        createdAt: now,
                                        lastValidatedAt: now,
                                        detachedAt: nil,
                                        adoptedAt: nil,
                                        state: .running,
                                        stop: nil,
                                        exit: nil)
        let data = try JSONEncoder().encode(record)
        try data.write(to: spec.recordPath.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: spec.recordPath.rawValue)
        try createSocket(at: spec.socketPath)
        inspector.setIdentity(child)
        inspector.setIdentity(supervisor)
        await state.setRecord(record)
        return helperPID
    }

    func launchCount() -> Int { launchedSpecs.count }

    func lastSpec() -> HelperLaunchSpec? { launchedSpecs.last }

    private func parse(_ arguments: [String]) throws -> [String: String] {
        var values: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--no-open" || argument.hasPrefix("--trusted-host=") {
                index += 1
                continue
            }
            guard index + 1 < arguments.count else { throw FakeProcessError.invalidSpec }
            values[argument] = arguments[index + 1]
            index += 2
        }
        return values
    }

    private func createParent(for path: AbsolutePath) throws {
        let parent = path.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
    }

    private func createSocket(at path: AbsolutePath) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FakeProcessError.socketFailed }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.rawValue.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            _ = close(fd)
            throw FakeProcessError.socketFailed
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            for (index, byte) in bytes.enumerated() { destination[index] = byte }
            destination[bytes.count] = 0
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            Darwin.bind(fd,
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 },
                        size)
        }
        guard result == 0, chmod(path.rawValue, 0o600) == 0 else {
            _ = close(fd)
            throw FakeProcessError.socketFailed
        }
        _ = close(fd)
    }
}

final class SupervisorTestFixture {
    static let readyToken = "startup-token-canary"
    static let helperPID: Int32 = 52001
    static let childPID: Int32 = 52002

    let rootURL: URL
    let root: AbsolutePath
    let runtimeDirectory: AbsolutePath
    let nodeDirectory: AbsolutePath
    let dataDirectory: AbsolutePath
    let nodePath: AbsolutePath
    let cliPath: AbsolutePath
    let helperExecutable: AbsolutePath
    let instance: Instance
    let activation: ActivationRecord
    let runtime: RuntimeGeneration
    let data: DataGeneration
    let keychain = FakeProcessKeychain()
    let inspector: FakeProcessIdentityInspector
    let state = FakeSupervisorState()
    let clock = TestSupervisorClock()
    let metricsSampler = FakeProcessMetricsSampler()
    let generations: FakeGenerationProvider
    let launcher: FakeHelperLauncher
    let controlClient: FakeHelperControlClient
    let supervisor: ProcessSupervisor

    init() async throws {
        rootURL = URL(fileURLWithPath: "/tmp/dsh-ws05-\(UUID().uuidString)", isDirectory: true)
        root = AbsolutePath(rootURL.path)!
        runtimeDirectory = root.appending(relative: RelativePath("runtime")!)
        nodeDirectory = root.appending(relative: RelativePath("node")!)
        dataDirectory = root.appending(relative: RelativePath("data")!)
        nodePath = nodeDirectory.appending(relative: RelativePath("bin/node")!)
        let packageDirectory = runtimeDirectory.appending(relative: RelativePath("prefix/node_modules/@deepseek-ai/dsh")!)
        cliPath = packageDirectory.appending(relative: RelativePath("lib/bin.js")!)
        helperExecutable = root.appending(relative: RelativePath("DSHNodeHelper")!)

        try Self.createPrivateDirectory(root)
        try Self.createPrivateDirectory(runtimeDirectory)
        try Self.createPrivateDirectory(nodeDirectory)
        try Self.createPrivateDirectory(nodeDirectory.appending(relative: RelativePath("bin")!))
        try Self.createPrivateDirectory(dataDirectory)
        try Self.createPrivateDirectory(dataDirectory.appending(relative: RelativePath("dsh-home")!))
        try Self.createPrivateDirectory(dataDirectory.appending(relative: RelativePath("agents-home")!))
        try Self.createPrivateDirectory(dataDirectory.appending(relative: RelativePath("dsh-home/profiles/test-profile")!))
        try Self.createPrivateDirectory(packageDirectory)
        try Self.createPrivateDirectory(packageDirectory.appending(relative: RelativePath("lib")!))
        try Self.writeExecutable("#!/bin/sh\nexit 0\n", to: nodePath)
        try Self.writeExecutable("#!/bin/sh\nexit 0\n", to: helperExecutable)
        try Data("// fake DSH CLI\n".utf8).write(to: cliPath.url)
        let manifest: [String: Any] = ["name": "@deepseek-ai/dsh",
                                       "version": processTestVersion.description,
                                       "bin": ["dsh": "lib/bin.js"]]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest)
        try manifestData.write(to: packageDirectory.url.appendingPathComponent("package.json"))

        data = makeProcessTestDataGeneration(instanceID: "instance-test", directory: dataDirectory)
        runtime = makeProcessTestRuntime(instanceID: "instance-test",
                                         directory: runtimeDirectory,
                                         nodeDirectory: nodeDirectory)
        activation = makeProcessTestActivation(instanceID: "instance-test",
                                               runtimeGenerationID: runtime.id,
                                               dataGenerationID: data.id)
        instance = makeProcessTestInstance(dshHome: data.dshHome,
                                           agentsHome: data.agentsHome,
                                           currentActivationID: activation.id)
        inspector = FakeProcessIdentityInspector(bootID: "boot-test")
        generations = FakeGenerationProvider(runtimeGeneration: runtime,
                                             dataGeneration: data,
                                             activationRecord: activation)
        launcher = FakeHelperLauncher(state: state,
                                      inspector: inspector,
                                      helperPID: Self.helperPID,
                                      childPID: Self.childPID,
                                      bootID: "boot-test")
        controlClient = FakeHelperControlClient(state: state)
        supervisor = ProcessSupervisor(root: root,
                                       helperExecutable: helperExecutable,
                                       generations: generations,
                                       keychain: keychain,
                                       records: LaunchRecordStore(root: root),
                                       controlClient: controlClient,
                                       launcher: launcher,
                                       identityInspector: inspector,
                                       metricsSampler: metricsSampler,
                                       clock: clock)
        await state.setReadyLine("dsh web: http://127.0.0.1:43123/?token=\(Self.readyToken)")
    }

    deinit {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func start() async throws -> ProcessHandle {
        try await supervisor.start(instance: instance, activation: activation, options: LaunchOptions())
    }

    func waitForReady(_ handle: ProcessHandle) async throws -> ReadyURL {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            if let ready = await supervisor.readyEvidence(for: handle) { return ready }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw FakeProcessError.noResponse
    }

    func operations() async -> [HelperControlOperation] {
        await state.commands().map { $0.1.operation }
    }

    func launchCount() async -> Int {
        await launcher.launchCount()
    }

    func setStopOutcome(_ outcome: FakeSupervisorState.StopOutcome) async {
        await state.setStopOutcome(outcome)
    }

    func mismatchChild(launchID: LaunchID) async {
        guard var record = await state.record(for: launchID) else { return }
        record.child.startTime &+= 1
        inspector.setIdentity(record.child)
    }

    func startupToken(handle: ProcessHandle) async throws -> String? {
        let descriptor = RuntimeKeychainDescriptors.startupToken(instanceID: handle.instanceID,
                                                                 launchID: handle.launchID)
        guard let data = try await keychain.read(descriptor) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func hasControlToken(handle: ProcessHandle) async throws -> Bool {
        let descriptor = RuntimeKeychainDescriptors.controlToken(instanceID: handle.instanceID,
                                                                 launchID: handle.launchID)
        return await keychain.contains(descriptor)
    }

    private static func createPrivateDirectory(_ path: AbsolutePath) throws {
        try FileManager.default.createDirectory(at: path.url,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.rawValue)
    }

    private static func writeExecutable(_ contents: String, to path: AbsolutePath) throws {
        try Data(contents.utf8).write(to: path.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.rawValue)
    }
}
