import CryptoKit
import DSHManagerCore
import DSHManagerStorage
import Darwin
import Foundation
import Security

public enum ProcessEvent: Sendable {
    case launched(ProcessHandle)
    case log(LogEvent)
    case ready(launchID: LaunchID, url: URL)
    case exited(instanceID: InstanceID, launchID: LaunchID, ProcessExit)
    case detached(InstanceID)
    case identityRejected(InstanceID, reasonCode: String)
    case stopTimedOut(InstanceID)
    case logChannelUnavailable(InstanceID, reasonCode: String)
    case secretCleanupFailed(InstanceID, reasonCode: String)
}

public protocol LaunchGenerationProviding: Sendable {
    func currentActivation(instanceID: InstanceID) async throws -> ActivationRecord?
    func runtime(id: RuntimeGenerationID) async throws -> RuntimeGeneration
    func data(id: DataGenerationID) async throws -> DataGeneration
    func activation(id: ActivationID) async throws -> ActivationRecord
}

extension GenerationStore: LaunchGenerationProviding {}

public protocol ReadyEvidenceProviding: Sendable {
    func readyEvidence(for handle: ProcessHandle) async -> ReadyURL?
    func isAlive(_ handle: ProcessHandle) async -> Bool
}

public protocol SupervisorClock: Sendable {
    func now() -> ContinuousClock.Instant
    func sleep(for duration: Duration) async throws
}

public struct SystemSupervisorClock: SupervisorClock {
    public init() {}
    public func now() -> ContinuousClock.Instant { ContinuousClock.now }
    public func sleep(for duration: Duration) async throws { try await ContinuousClock().sleep(for: duration) }
}

enum ProcessSupervisorError: Error, Sendable {
    case invalidHelperConfiguration
    case helperSpawnFailed
    case invalidLaunchConfiguration
    case nodeRuntimeInvalid
    case dshCLIInvalid
    case helperExited(HelperStartupFailure?)
    case receiptTimeout
    case invalidReceipt
    case identityMismatch
    case bootIDUnavailable
    case keychainFailure
    case alreadyRunning
    case notRunning
    case invalidStopPolicy
    case stopTimeout
    case exitEvidenceUnavailable
    case helperProtocolIncompatible
    case recoveryRequired
}

public actor ProcessSupervisor: ProcessSupervising, ReadyEvidenceProviding {
    private struct ActiveLaunch: Sendable {
        var record: HelperLaunchRecord
        var handle: ProcessHandle
        var controlToken: Data
        var expectedHost: String
        var expectedPort: UInt16
        var logSession: (any HelperControlSession)?
        var logTask: Task<Void, Never>?
        var lineBuffers: [LogSource: String] = [:]
        var ready: ReadyURL?
        var startupFailure: String?
        var lastLogSequence: UInt64 = 0
    }

    private struct ResolvedLaunch: Sendable {
        let runtime: RuntimeGeneration
        let data: DataGeneration
        let nodePath: AbsolutePath
        let cliPath: AbsolutePath
        let port: UInt16
        let trustedHosts: [String]
    }

    private let root: AbsolutePath
    private let helperExecutable: AbsolutePath
    private let generations: any LaunchGenerationProviding
    private let keychain: any KeychainStoring
    private let startupTokens: any StartupTokenStoring
    private let records: LaunchRecordStore
    private let controlClient: any HelperControlConnecting
    private let launcher: any HelperLaunching
    private let identityInspector: any ProcessIdentityInspecting
    private let metricsSampler: any ProcessMetricsSampling
    private let clock: any SupervisorClock
    private let redactor: SecretRedactor
    public let events: EventBus<ProcessEvent>

    private var active: [InstanceID: ActiveLaunch] = [:]
    private var startTasks: [InstanceID: Task<ProcessHandle, Error>] = [:]
    private var stopTasks: [InstanceID: Task<ProcessExit, Error>] = [:]
    private var restartTasks: [InstanceID: Task<ProcessHandle, Error>] = [:]
    private var adoptTasks: [InstanceID: Task<ProcessHandle?, Error>] = [:]
    private var requestSequence: UInt64 = 0

    public init(root: AbsolutePath,
                helperExecutable: AbsolutePath,
                generations: any LaunchGenerationProviding,
                keychain: any KeychainStoring,
                startupTokens: (any StartupTokenStoring)? = nil,
                records: LaunchRecordStore? = nil,
                controlClient: any HelperControlConnecting = HelperControlClient(),
                launcher: any HelperLaunching = LiveHelperLauncher(),
                identityInspector: any ProcessIdentityInspecting = LiveProcessIdentityInspector(),
                metricsSampler: any ProcessMetricsSampling = ProcessMetricsSampler(),
                clock: any SupervisorClock = SystemSupervisorClock(),
                events: EventBus<ProcessEvent> = EventBus()) {
        self.root = root
        self.helperExecutable = helperExecutable
        self.generations = generations
        self.keychain = keychain
        self.startupTokens = startupTokens ?? StartupTokenKeychainStore(keychain: keychain)
        self.records = records ?? LaunchRecordStore(root: root)
        self.controlClient = controlClient
        self.launcher = launcher
        self.identityInspector = identityInspector
        self.metricsSampler = metricsSampler
        self.clock = clock
        self.redactor = SecretRedactor()
        self.events = events
    }

    public func start(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        try await validateLaunchRequest(instance: instance, activation: activation)
        if let task = startTasks[instance.id] {
            do {
                let handle = try await task.value
                guard handle.activationID == activation.id else { throw ProcessSupervisorError.alreadyRunning }
                return handle
            }
            catch { throw mapError(error, instanceID: instance.id) }
        }
        if let current = active[instance.id] {
            guard await isAlive(current.handle) else {
                await rejectIdentity(instance.id, reason: "identity_mismatch")
                throw processError("process.identity_mismatch", instanceID: instance.id)
            }
            guard current.handle.activationID == activation.id else {
                throw processError("process.already_running", instanceID: instance.id)
            }
            return current.handle
        }
        let task = Task { try await self.performStart(instance: instance, activation: activation, options: options) }
        startTasks[instance.id] = task
        defer { startTasks[instance.id] = nil }
        do { return try await task.value }
        catch { throw mapError(error, instanceID: instance.id) }
    }

    public func stop(instanceID: InstanceID, policy: StopPolicy) async throws -> ProcessExit {
        try await stop(instanceID: instanceID, expected: nil, policy: policy)
    }

    public func stop(handle: ProcessHandle, policy: StopPolicy) async throws -> ProcessExit {
        try await stop(instanceID: handle.instanceID, expected: handle, policy: policy)
    }

    private func stop(instanceID: InstanceID, expected: ProcessHandle?, policy: StopPolicy) async throws -> ProcessExit {
        if let expected, active[instanceID]?.handle != expected {
            throw processError("process.identity_mismatch", instanceID: instanceID)
        }
        if let task = stopTasks[instanceID] {
            do { return try await task.value }
            catch { throw mapError(error, instanceID: instanceID) }
        }
        let task = Task { try await self.performStop(instanceID: instanceID, policy: policy, expected: expected) }
        stopTasks[instanceID] = task
        defer { stopTasks[instanceID] = nil }
        do { return try await task.value }
        catch { throw mapError(error, instanceID: instanceID) }
    }

    public func restart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        try await validateLaunchRequest(instance: instance, activation: activation)
        if let task = restartTasks[instance.id] {
            do {
                let handle = try await task.value
                guard handle.activationID == activation.id else { throw ProcessSupervisorError.alreadyRunning }
                return handle
            }
            catch { throw mapError(error, instanceID: instance.id) }
        }
        let task = Task {
            guard let writer = try await self.adopt(instanceID: instance.id) else { throw ProcessSupervisorError.notRunning }
            guard writer.activationID == activation.id else { throw ProcessSupervisorError.identityMismatch }
            _ = try await self.performStop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)), expected: writer)
            return try await self.performStart(instance: instance, activation: activation, options: options)
        }
        restartTasks[instance.id] = task
        defer { restartTasks[instance.id] = nil }
        do { return try await task.value }
        catch { throw mapError(error, instanceID: instance.id) }
    }

    public func adopt(instanceID: InstanceID) async throws -> ProcessHandle? {
        if let current = active[instanceID] {
            guard await isAlive(current.handle) else {
                await rejectIdentity(instanceID, reason: "identity_mismatch")
                throw processError("process.identity_mismatch", instanceID: instanceID)
            }
            return current.handle
        }
        if let task = adoptTasks[instanceID] {
            do { return try await task.value }
            catch { throw mapError(error, instanceID: instanceID) }
        }
        let task = Task { try await self.performAdopt(instanceID: instanceID) }
        adoptTasks[instanceID] = task
        defer { adoptTasks[instanceID] = nil }
        do { return try await task.value }
        catch { throw mapError(error, instanceID: instanceID) }
    }

    public func detach(instanceID: InstanceID) async {
        guard var current = active.removeValue(forKey: instanceID) else { return }
        current.logTask?.cancel()
        if let session = current.logSession { await session.close() }
        if let record = try? await sendCommand(socketPath: current.record.controlSocketPath,
                                               launchID: current.record.launchID,
                                               token: current.controlToken,
                                               command: .init(operation: .detach)).record {
            current.record = record
            try? await records.save(record)
        }
        await events.publish(.detached(instanceID))
    }

    public func detachAll() async {
        for instanceID in Array(active.keys) { await detach(instanceID: instanceID) }
    }

    public func handle(for instanceID: InstanceID) async -> ProcessHandle? {
        guard let current = active[instanceID], await isAlive(current.handle) else { return nil }
        return current.handle
    }

    public func metrics(for instanceID: InstanceID) async -> ProcessMetrics? {
        guard let handle = await handle(for: instanceID) else { return nil }
        return await metricsSampler.sample(handle: handle)
    }

    public func readyEvidence(for handle: ProcessHandle) async -> ReadyURL? {
        guard let current = active[handle.instanceID],
              current.handle.launchID == handle.launchID,
              current.startupFailure == nil,
              current.ready?.launchID == handle.launchID,
              await isAlive(handle) else { return nil }
        return current.ready
    }

    public func isAlive(_ handle: ProcessHandle) async -> Bool {
        guard let current = active[handle.instanceID],
              current.handle == handle,
              Self.validateLiveRecord(current.record, inspector: identityInspector) else { return false }
        return true
    }
}

private extension ProcessSupervisor {
    func performStart(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ProcessHandle {
        if let adopting = adoptTasks[instance.id], let adopted = try await adopting.value {
            guard adopted.activationID == activation.id else {
                throw processError("process.already_running", instanceID: instance.id)
            }
            return adopted
        }
        if let adopted = try await performAdopt(instanceID: instance.id) {
            guard adopted.activationID == activation.id else {
                throw processError("process.already_running", instanceID: instance.id)
            }
            return adopted
        }
        let resolved = try await resolveLaunch(instance: instance, activation: activation, options: options)
        guard let bootID = identityInspector.bootID() else { throw ProcessSupervisorError.bootIDUnavailable }
        let sharedRoots = [instance.dshHome, instance.agentsHome, resolved.data.dshHome, resolved.data.agentsHome]
        try await SharedRootLockRegistry(managerRoot: root).withSharedRoots(roots: sharedRoots, profileName: instance.profileName) {
            try await self.initializeWebProfileIfNeeded(instance.profileName, launch: resolved)
        }
        let launchID = LaunchID(UUID().uuidString)
        let controlToken = try Self.randomToken()
        let controlDescriptor = RuntimeKeychainDescriptors.controlToken(instanceID: instance.id, launchID: launchID)
        try await keychain.write(controlToken, for: controlDescriptor)

        let socketPath = try controlSocketPath(for: launchID)
        let helperRecordPath = try await records.helperRecordURL(instanceID: instance.id, launchID: launchID)
        let intent = LaunchIntent(instanceID: instance.id,
                                  launchID: launchID,
                                  activationID: activation.id,
                                  runtimeGenerationID: activation.runtimeGenerationID,
                                  dataGenerationID: activation.dataGenerationID,
                                  bootID: bootID,
                                  controlTokenKeychainRef: controlDescriptor.account,
                                  helperPID: nil,
                                  createdAt: Date())
        try await records.writeIntent(intent)

        var arguments = ["--manager-root", root.rawValue,
                         "--configured-dsh-home", instance.dshHome.rawValue,
                         "--configured-agents-home", instance.agentsHome.rawValue,
                         "--socket", socketPath.rawValue,
                         "--record", helperRecordPath.rawValue,
                         "--bootstrap-fd", "__DSH_BOOTSTRAP_FD__",
                         "--launch-id", launchID.rawValue,
                         "--instance-id", instance.id.rawValue,
                         "--activation-id", activation.id.rawValue,
                         "--runtime-generation-id", activation.runtimeGenerationID.rawValue,
                         "--data-generation-id", activation.dataGenerationID.rawValue,
                         "--node", resolved.nodePath.rawValue,
                         "--dsh-cli", resolved.cliPath.rawValue,
                         "--dsh-home", resolved.data.dshHome.rawValue,
                         "--agents-home", resolved.data.agentsHome.rawValue,
                         "--profile", instance.profileName,
                         "--host", "127.0.0.1",
                         "--port", String(resolved.port),
                         "--token-keychain-ref", controlDescriptor.account]
        if options.noOpen { arguments.append("--no-open") }
        for host in resolved.trustedHosts {
            arguments.append("--trusted-host")
            arguments.append(host)
        }

        let spec = HelperLaunchSpec(executable: helperExecutable,
                                    arguments: arguments,
                                    environment: ProcessInfo.processInfo.environment,
                                    bootstrapToken: controlToken,
                                    socketPath: socketPath,
                                    recordPath: helperRecordPath)
        let helperPID: Int32
        do {
            try await validateLaunchRequest(instance: instance, activation: activation)
            helperPID = try await launcher.launch(spec)
        } catch {
            try? await keychain.delete(controlDescriptor)
            try? await records.removeIntent(instanceID: instance.id, launchID: launchID)
            throw ProcessSupervisorError.helperSpawnFailed
        }
        var spawnedIntent = intent
        spawnedIntent.helperPID = helperPID
        try await records.updateIntent(spawnedIntent)

        let receipt: HelperLaunchRecord
        do {
            receipt = try await waitForReceipt(instanceID: instance.id, launchID: launchID,
                                               helperPID: helperPID, timeout: options.startupTimeout)
        } catch ProcessSupervisorError.helperExited(let stage) where stage == .writerLeaseContended || stage == .writerLeaseUnavailable {
            // The broker acquires the writer lease before spawning Node.
            try? await keychain.delete(controlDescriptor)
            try? await records.removeIntent(instanceID: instance.id, launchID: launchID)
            throw ProcessSupervisorError.helperExited(stage)
        }
        let helperExit = DispatchSource.makeProcessSource(identifier: helperPID, eventMask: .exit, queue: .global(qos: .utility))
        helperExit.setEventHandler {
            var status: Int32 = 0
            while waitpid(helperPID, &status, WNOHANG) < 0 && errno == EINTR {}
            helperExit.cancel()
        }
        helperExit.resume()
        try validateReceipt(receipt,
                            instanceID: instance.id,
                            launchID: launchID,
                            activation: activation,
                            nodePath: resolved.nodePath,
                            socketPath: socketPath,
                            helperPID: helperPID,
                            profile: instance.profileName,
                            port: resolved.port,
                            controlTokenRef: controlDescriptor.account)
        try await records.save(receipt)
        try await records.removeIntent(instanceID: instance.id, launchID: launchID)

        let response = try await sendCommand(socketPath: socketPath,
                                             launchID: launchID,
                                             token: controlToken,
                                             command: .init(operation: .adopt, expectedLaunchID: launchID.rawValue))
        guard let adopted = response.record else { throw ProcessSupervisorError.invalidReceipt }
        try validateReceipt(adopted,
                            instanceID: instance.id,
                            launchID: launchID,
                            activation: activation,
                            nodePath: resolved.nodePath,
                            socketPath: socketPath,
                            helperPID: helperPID,
                            profile: instance.profileName,
                            port: resolved.port,
                            controlTokenRef: controlDescriptor.account)
        try await records.save(adopted)
        let handle = adopted.processHandle
        active[instance.id] = ActiveLaunch(record: adopted,
                                           handle: handle,
                                           controlToken: controlToken,
                                           expectedHost: "127.0.0.1",
                                           expectedPort: resolved.port)
        await startLogging(instanceID: instance.id, launchID: launchID)
        await events.publish(.launched(handle))
        return handle
    }

    private func validateLaunchRequest(instance: Instance, activation: ActivationRecord) async throws {
        try InstanceProfilePolicy.validate(instance.profileName)
        guard instance.id == activation.instanceID, try await generations.currentActivation(instanceID: instance.id) == activation else {
            throw mapError(ProcessSupervisorError.invalidLaunchConfiguration, instanceID: instance.id)
        }
    }

    private func resolveLaunch(instance: Instance, activation: ActivationRecord, options: LaunchOptions) async throws -> ResolvedLaunch {
        let runtime = try await generations.runtime(id: activation.runtimeGenerationID)
        let data = try await generations.data(id: activation.dataGenerationID)
        let storedActivation = try await generations.activation(id: activation.id)
        guard storedActivation == activation,
              runtime.instanceID == instance.id,
              data.instanceID == instance.id,
              runtime.state != .staging,
              runtime.state != .quarantined,
              data.state != .preparing,
              data.state != .quarantined else {
            throw ProcessSupervisorError.invalidLaunchConfiguration
        }
        let requirements = runtime.release.prepared.candidate.engines
        guard NodeRange.satisfies(version: runtime.node.version, range: requirements.nodeRange),
              runtime.node.os == "macos",
              runtime.node.arch == "arm64",
              runtime.node.signatureStatus != .unverified,
              runtime.node.sha256.count == 64,
              runtime.node.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw ProcessSupervisorError.nodeRuntimeInvalid
        }
        let nodePath = try append("node", to: try append("bin", to: runtime.node.directory))
        guard try isExecutableRegularFile(nodePath) else { throw ProcessSupervisorError.nodeRuntimeInvalid }
        let cliPath = try resolveDSHCLI(runtime: runtime)
        let dataHome = try append("dsh-home", to: data.directory)
        let agentsHome = try append("agents-home", to: data.directory)
        guard data.dshHome == dataHome, data.agentsHome == agentsHome,
              FileManager.default.fileExists(atPath: dataHome.rawValue),
              FileManager.default.fileExists(atPath: agentsHome.rawValue) else {
            throw ProcessSupervisorError.invalidLaunchConfiguration
        }

        let requestedPort: UInt16
        switch instance.portPolicy {
        case .automatic:
            requestedPort = options.requestedPort ?? 0
        case .fixed(let port):
            guard let overridePort = options.requestedPort, overridePort == 0 else {
                if let overridePort = options.requestedPort, overridePort != port {
                    throw ProcessSupervisorError.invalidLaunchConfiguration
                }
                requestedPort = port
                break
            }
            requestedPort = port
        }
        let typedArguments = instance.launchArguments + options.additionalAllowedArguments
        let trustedHosts = try LaunchArgumentPolicy.trustedHostLiterals(typedArguments)
        return ResolvedLaunch(runtime: runtime,
                              data: data,
                              nodePath: nodePath,
                              cliPath: cliPath,
                              port: requestedPort,
                              trustedHosts: trustedHosts)
    }

    private func initializeWebProfileIfNeeded(_ name: String, launch: ResolvedLaunch) async throws {
        let profiles = launch.data.dshHome.url.appendingPathComponent("profiles")
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let destination = profiles.appendingPathComponent(name)
        var info = stat()
        guard lstat(profiles.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw ProcessSupervisorError.invalidLaunchConfiguration
        }
        if lstat(destination.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else { throw ProcessSupervisorError.invalidLaunchConfiguration }
            return
        }
        guard errno == ENOENT else { throw ProcessSupervisorError.invalidLaunchConfiguration }
        if name == "web" { return } // DSH initializes its shipped Web profile on first launch.

        // The official template option replaces its target. Run it only in a fresh
        // private home and publish exclusively, preserving an existing user's profile.
        let staging = profiles.appendingPathComponent(".init-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let command = NpmCommand(executableURL: launch.nodePath.url,
                                 arguments: [launch.cliPath.rawValue, "--profile", name, "--from-default-profile", "web", "--help"],
                                 workingDirectory: staging,
                                 environment: ["HOME": staging.path, "DSH_HOME": staging.path,
                                               "DSH_AGENTS_HOME": staging.appendingPathComponent("agents").path,
                                               "PATH": launch.nodePath.url.deletingLastPathComponent().path + ":/usr/bin:/bin"],
                                 outputDirectory: staging, timeout: 30)
        let result = try await NpmCommandRunner().run(command)
        guard result.succeeded else { throw ProcessSupervisorError.invalidLaunchConfiguration }
        let source = staging.appendingPathComponent("profiles").appendingPathComponent(name)
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST, lstat(destination.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw ProcessSupervisorError.invalidLaunchConfiguration
            }
        }
    }

    func performAdopt(instanceID: InstanceID) async throws -> ProcessHandle? {
        guard let record = try await records.latest(instanceID: instanceID) else { return nil }
        if record.exit != nil || record.state == .exited || record.state == .stopped { return nil }
        guard let currentBootID = identityInspector.bootID() else { throw ProcessSupervisorError.bootIDUnavailable }
        guard record.bootID == currentBootID else { return nil }
        guard record.protocolVersion == 1, record.schemaVersion == 1 else {
            throw ProcessSupervisorError.helperProtocolIncompatible
        }
        let runtime = try await generations.runtime(id: record.runtimeGenerationID)
        let data = try await generations.data(id: record.dataGenerationID)
        let activation = try await generations.activation(id: record.activationID)
        guard runtime.instanceID == instanceID,
              data.instanceID == instanceID,
              activation.instanceID == instanceID,
              activation.runtimeGenerationID == record.runtimeGenerationID,
              activation.dataGenerationID == record.dataGenerationID else {
            throw ProcessSupervisorError.invalidReceipt
        }
        let nodePath = try append("node", to: try append("bin", to: runtime.node.directory))
        let legacySocket = try append("\(record.launchID.rawValue).sock",
                                        to: try append("control",
                                                      to: try append(instanceID.rawValue,
                                                                    to: try append("instances", to: root))))
        let expectedSocket = record.controlSocketPath == legacySocket ? legacySocket : try controlSocketPath(for: record.launchID)
        let liveChild = identityInspector.identity(for: record.child.pid)
        let liveSupervisor = record.supervisor.flatMap { identityInspector.identity(for: $0.pid) }
        if liveChild == nil, liveSupervisor == nil { return nil }
        let descriptor = RuntimeKeychainDescriptors.controlToken(instanceID: instanceID, launchID: record.launchID)
        guard let token = try await keychain.read(descriptor), token.count == 32 else {
            throw ProcessSupervisorError.keychainFailure
        }
        guard record.controlSocketPath == expectedSocket else { throw ProcessSupervisorError.invalidReceipt }
        try validateSocket(expectedSocket)
        guard let helperPID = record.supervisor?.pid else { throw ProcessSupervisorError.invalidReceipt }
        try validateReceipt(record,
                            instanceID: instanceID,
                            launchID: record.launchID,
                            activation: activation,
                            nodePath: nodePath,
                            socketPath: expectedSocket,
                            helperPID: helperPID,
                            profile: record.profile,
                            port: record.requestedPort ?? 0,
                            controlTokenRef: descriptor.account)
        let response = try await sendCommand(socketPath: expectedSocket,
                                             launchID: record.launchID,
                                             token: token,
                                             command: .init(operation: .adopt, expectedLaunchID: record.launchID.rawValue))
        guard let adopted = response.record else { throw ProcessSupervisorError.invalidReceipt }
        try validateReceipt(adopted,
                            instanceID: instanceID,
                            launchID: record.launchID,
                            activation: activation,
                            nodePath: nodePath,
                            socketPath: expectedSocket,
                            helperPID: helperPID,
                            profile: record.profile,
                            port: record.requestedPort ?? 0,
                            controlTokenRef: descriptor.account)
        try await records.save(adopted)
        let handle = adopted.processHandle
        active[instanceID] = ActiveLaunch(record: adopted,
                                          handle: handle,
                                          controlToken: token,
                                          expectedHost: "127.0.0.1",
                                          expectedPort: record.requestedPort ?? 0)
        await startLogging(instanceID: instanceID, launchID: record.launchID)
        await events.publish(.launched(handle))
        return handle
    }

    func performStop(instanceID: InstanceID, policy: StopPolicy, expected: ProcessHandle? = nil) async throws -> ProcessExit {
        let timeout: Duration
        switch policy {
        case .graceful(let value), .forceAfterGrace(let value):
            timeout = value
        }
        guard timeout == .seconds(10) else { throw ProcessSupervisorError.invalidStopPolicy }
        if active[instanceID] == nil { _ = try await performAdopt(instanceID: instanceID) }
        guard let launch = active[instanceID] else { throw ProcessSupervisorError.notRunning }
        if let expected, launch.handle != expected { throw ProcessSupervisorError.identityMismatch }
        try await validateControlState(launch)
        let stopResponse = try await sendCommand(socketPath: launch.record.controlSocketPath,
                                                 launchID: launch.record.launchID,
                                                 token: launch.controlToken,
                                                 command: .init(operation: .stop, reason: .userRequested))
        guard var stopped = stopResponse.record else { throw ProcessSupervisorError.invalidReceipt }
        active[instanceID]?.record = stopped
        try await records.save(stopped)

        if stopped.stop?.outcomeCode == "identityMismatch" {
            await rejectIdentity(instanceID, reason: "identity_mismatch")
            throw ProcessSupervisorError.identityMismatch
        }
        if stopped.stop?.outcomeCode == "recoveryRequired" {
            throw ProcessSupervisorError.recoveryRequired
        }
        if stopped.state == .stopTimedOut || stopped.stop?.outcomeCode == "timedOut" {
            await events.publish(.stopTimedOut(instanceID))
            guard case .forceAfterGrace = policy else { throw ProcessSupervisorError.stopTimeout }
            try await validateControlState(launch)
            let forceResponse = try await sendCommand(socketPath: launch.record.controlSocketPath,
                                                      launchID: launch.record.launchID,
                                                      token: launch.controlToken,
                                                      command: .init(operation: .forceStop, reason: .userRequested))
            guard let forced = forceResponse.record else { throw ProcessSupervisorError.invalidReceipt }
            stopped = forced
            active[instanceID]?.record = stopped
            try await records.save(stopped)
            if stopped.stop?.outcomeCode == "recoveryRequired" { throw ProcessSupervisorError.recoveryRequired }
            if stopped.stop?.outcomeCode == "identityMismatch" {
                await rejectIdentity(instanceID, reason: "identity_mismatch")
                throw ProcessSupervisorError.identityMismatch
            }
        }
        guard stopped.state == .stopped || stopped.exit != nil else {
            throw ProcessSupervisorError.recoveryRequired
        }
        let exit: ProcessExit?
        if let recordedExit = stopped.exit {
            exit = recordedExit
        } else {
            exit = await waitForExit(instanceID: instanceID, launchID: stopped.launchID)
        }
        guard let exit else {
            throw ProcessSupervisorError.exitEvidenceUnavailable
        }
        await finishExit(instanceID: instanceID, record: stopped, exit: exit)
        return exit
    }

    func waitForReceipt(instanceID: InstanceID,
                        launchID: LaunchID,
                        helperPID: Int32,
                        timeout: Duration) async throws -> HelperLaunchRecord {
        let deadline = clock.now().advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            if let record = try await records.loadHelper(instanceID: instanceID, launchID: launchID),
               FileManager.default.fileExists(atPath: record.controlSocketPath.rawValue) {
                return record
            }
            var status: Int32 = 0
            if helperPID > 1, waitpid(helperPID, &status, WNOHANG) == helperPID {
                let failure = status & 0x7f == 0 ? HelperStartupFailure(rawValue: (status >> 8) & 0xff) : nil
                throw ProcessSupervisorError.helperExited(failure)
            }
            if clock.now() >= deadline { throw ProcessSupervisorError.receiptTimeout }
            try await clock.sleep(for: .milliseconds(50))
        }
    }

    func waitForExit(instanceID: InstanceID, launchID: LaunchID) async -> ProcessExit? {
        let deadline = clock.now().advanced(by: .seconds(2))
        while clock.now() < deadline {
            if let record = try? await records.loadHelper(instanceID: instanceID, launchID: launchID),
               let exit = record.exit { return exit }
            if let record = try? await records.load(instanceID: instanceID, launchID: launchID),
               let exit = record.exit { return exit }
            try? await clock.sleep(for: .milliseconds(50))
        }
        return nil
    }

    private func validateControlState(_ launch: ActiveLaunch) async throws {
        guard launch.record.bootID == identityInspector.bootID(),
              let supervisor = launch.record.supervisor,
              let liveSupervisor = identityInspector.identity(for: supervisor.pid),
              liveSupervisor.matches(supervisor),
              let storedToken = try await keychain.read(RuntimeKeychainDescriptors.controlToken(instanceID: launch.handle.instanceID,
                                                                                               launchID: launch.handle.launchID)),
              Self.constantTimeEqual(storedToken, launch.controlToken) else {
            await rejectIdentity(launch.handle.instanceID, reason: "identity_mismatch")
            throw ProcessSupervisorError.identityMismatch
        }
        if let liveChild = identityInspector.identity(for: launch.record.child.pid) {
            guard liveChild.matches(launch.record.child) else {
                await rejectIdentity(launch.handle.instanceID, reason: "identity_mismatch")
                throw ProcessSupervisorError.identityMismatch
            }
        }
        try validateSocket(launch.record.controlSocketPath)
    }

    func sendCommand(socketPath: AbsolutePath,
                     launchID: LaunchID,
                     token: Data,
                     command: HelperControlCommand) async throws -> HelperControlResponse {
        requestSequence = max(requestSequence + 1, DispatchTime.now().uptimeNanoseconds)
        let requestID = requestSequence
        let session = try await controlClient.connect(socketPath: socketPath,
                                                      launchID: launchID,
                                                      token: token,
                                                      requestID: requestID)
        do {
            let response = try await session.command(command, requestID: requestID)
            await session.close()
            return response
        } catch {
            await session.close()
            throw mapControlError(error)
        }
    }

    func startLogging(instanceID: InstanceID, launchID: LaunchID) async {
        guard let launch = active[instanceID], launch.handle.launchID == launchID else { return }
        requestSequence = max(requestSequence + 1, DispatchTime.now().uptimeNanoseconds)
        let requestID = requestSequence
        let session: any HelperControlSession
        do {
            session = try await controlClient.connect(socketPath: launch.record.controlSocketPath,
                                                      launchID: launchID,
                                                      token: launch.controlToken,
                                                      requestID: requestID)
        } catch {
            await events.publish(.logChannelUnavailable(instanceID, reasonCode: "control_connect_failed"))
            return
        }
        guard active[instanceID]?.handle.launchID == launchID else {
            await session.close()
            return
        }
        active[instanceID]?.logSession = session
        let supervisor = self
        let task = Task {
            do {
                try await session.logs(after: 0, requestID: requestID) { entry in
                    await supervisor.processLogEntry(instanceID: instanceID, launchID: launchID, entry: entry)
                }
            } catch {
                await supervisor.logChannelClosed(instanceID: instanceID, launchID: launchID)
            }
        }
        active[instanceID]?.logTask = task
    }

    func processLogEntry(instanceID: InstanceID, launchID: LaunchID, entry: HelperLogEntry) async {
        guard var current = active[instanceID], current.handle.launchID == launchID else { return }
        current.lastLogSequence = max(current.lastLogSequence, entry.sequence)
        let buffer = (current.lineBuffers[entry.source] ?? "") + entry.text
        if buffer.count > 64 * 1024 {
            current.lineBuffers[entry.source] = ""
            current.startupFailure = "log_line_too_long"
            active[instanceID] = current
            return
        }
        let lines = buffer.components(separatedBy: "\n")
        current.lineBuffers[entry.source] = String(lines.last ?? "")
        active[instanceID] = current
        for rawLine in lines.dropLast() {
            await processLogLine(instanceID: instanceID,
                                 launchID: launchID,
                                 source: entry.source,
                                 sequence: entry.sequence,
                                 line: rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
        }
    }

    func processLogLine(instanceID: InstanceID,
                        launchID: LaunchID,
                        source: LogSource,
                        sequence: UInt64,
                        line: String) async {
        guard var current = active[instanceID], current.handle.launchID == launchID else { return }
        var safeLine = line
        var level = LogLevel.info
        if line.contains("dsh web:") {
            do {
                let ready = try ReadyURLParser.parse(line,
                                                     launchID: launchID,
                                                     expectedHost: current.expectedHost,
                                                     expectedPort: current.expectedPort)
                if let existing = current.ready {
                    guard existing.cleanURL == ready.cleanURL, existing.startupToken == ready.startupToken else {
                        current.ready = nil
                        current.startupFailure = "multiple_ready_urls"
                        safeLine = "dsh web: [REJECTED]"
                        level = .warning
                        active[instanceID] = current
                        await publishLog(instanceID: instanceID,
                                         launchID: launchID,
                                         source: source,
                                         sequence: sequence,
                                         message: safeLine,
                                         level: level)
                        return
                    }
                    safeLine = ready.redactedLogLine()
                } else {
                    redactor.registerSecret(ready.startupToken)
                    try await startupTokens.write(ready.startupToken, instanceID: instanceID, launchID: launchID)
                    current.ready = ready
                    current.startupFailure = nil
                    safeLine = ready.redactedLogLine()
                    active[instanceID] = current
                    await events.publish(.ready(launchID: launchID, url: ready.cleanURL))
                }
            } catch {
                current.ready = nil
                current.startupFailure = "invalid_ready_url"
                safeLine = "dsh web: [REJECTED]"
                level = .warning
            }
        } else {
            safeLine = redactor.redact(line)
            let lowered = line.lowercased()
            if lowered.contains("startup failed:") || lowered.contains("startup error") || lowered.contains("fatal:") {
                current.ready = nil
                current.startupFailure = "startup_failure_logged"
                level = .error
            }
        }
        active[instanceID] = current
        await publishLog(instanceID: instanceID,
                         launchID: launchID,
                         source: source,
                         sequence: sequence,
                         message: safeLine,
                         level: level)
    }

    func publishLog(instanceID: InstanceID,
                    launchID: LaunchID,
                    source: LogSource,
                    sequence: UInt64,
                    message: String,
                    level: LogLevel) async {
        let event = LogEvent(id: LogEventID(UUID().uuidString),
                             timestamp: Date(),
                             instanceID: instanceID,
                             generationID: nil,
                             transactionID: nil,
                             source: source,
                             level: level,
                             message: message,
                             metadata: ["launch_id": launchID.rawValue,
                                        "sequence": String(sequence),
                                        "redaction_version": String(SecretRedactor.currentVersion)],
                             redactionVersion: SecretRedactor.currentVersion)
        await events.publish(.log(event))
    }

    func logChannelClosed(instanceID: InstanceID, launchID: LaunchID) async {
        guard let current = active[instanceID], current.handle.launchID == launchID else { return }
        if let record = try? await records.loadHelper(instanceID: instanceID, launchID: launchID),
           let exit = record.exit {
            await finishExit(instanceID: instanceID, record: record, exit: exit)
            return
        }
        await events.publish(.logChannelUnavailable(instanceID, reasonCode: "log_channel_closed"))
    }

    func finishExit(instanceID: InstanceID, record: HelperLaunchRecord, exit: ProcessExit) async {
        if let current = active[instanceID], current.handle.launchID == record.launchID {
            active[instanceID] = nil
            current.logTask?.cancel()
            if let session = current.logSession { await session.close() }
        }
        do { try await startupTokens.delete(instanceID: instanceID, launchID: record.launchID) }
        catch { await events.publish(.secretCleanupFailed(instanceID, reasonCode: "startup_token_delete_failed")) }
        let descriptor = RuntimeKeychainDescriptors.controlToken(instanceID: instanceID, launchID: record.launchID)
        do { try await keychain.delete(descriptor) }
        catch { await events.publish(.secretCleanupFailed(instanceID, reasonCode: "control_token_delete_failed")) }
        try? await records.save(record)
        await events.publish(.exited(instanceID: instanceID, launchID: record.launchID, exit))
    }

    func rejectIdentity(_ instanceID: InstanceID, reason: String) async {
        await events.publish(.identityRejected(instanceID, reasonCode: reason))
    }

    func resolveDSHCLI(runtime: RuntimeGeneration) throws -> AbsolutePath {
        let packageDirectory = try append("dsh",
                                          to: try append("@deepseek-ai",
                                                         to: try append("node_modules",
                                                                to: try append("prefix", to: runtime.directory))))
        let manifestURL = packageDirectory.url.appendingPathComponent("package.json")
        let data = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(DSHPackageManifest.self, from: data)
        guard manifest.name == "@deepseek-ai/dsh",
              manifest.version == runtime.release.prepared.candidate.version.description else {
            throw ProcessSupervisorError.dshCLIInvalid
        }
        let bin: String?
        switch manifest.bin {
        case .string(let value): bin = value
        case .mapping(let values): bin = values["dsh"]
        case .none: bin = nil
        }
        guard let bin, let relative = RelativePath(validating: bin) else {
            throw ProcessSupervisorError.dshCLIInvalid
        }
        let cliPath = packageDirectory.appending(relative: relative)
        guard try isRegularFile(cliPath) else { throw ProcessSupervisorError.dshCLIInvalid }
        return cliPath
    }

    func validateReceipt(_ record: HelperLaunchRecord,
                         instanceID: InstanceID,
                         launchID: LaunchID,
                         activation: ActivationRecord,
                         nodePath: AbsolutePath,
                         socketPath: AbsolutePath,
                         helperPID: Int32,
                         profile: String,
                         port: UInt16,
                         controlTokenRef: String) throws {
        guard record.schemaVersion == 1,
              record.protocolVersion == 1,
              record.instanceID == instanceID,
              record.launchID == launchID,
              record.activationID == activation.id,
              record.runtimeGenerationID == activation.runtimeGenerationID,
              record.dataGenerationID == activation.dataGenerationID,
              record.bootID == identityInspector.bootID(),
              record.exit == nil,
              record.state != .exited,
              record.state != .stopped,
              record.child.pid > 1,
              record.child.pgid == record.child.pid,
              record.child.sid == record.child.pid,
              record.child.startTime > 0,
              record.child.cdHash?.isEmpty == false,
              HelperProcessIdentity.canonicalPath(record.child.path) == HelperProcessIdentity.canonicalPath(nodePath.rawValue),
              record.executablePath == nodePath,
              record.controlSocketPath == socketPath,
              record.tokenKeychainRef == controlTokenRef,
              record.profile == profile,
              record.requestedPort == port,
              let supervisor = record.supervisor,
              supervisor.pid == helperPID,
              supervisor.cdHash?.isEmpty == false,
              HelperProcessIdentity.canonicalPath(supervisor.path) == HelperProcessIdentity.canonicalPath(helperExecutable.rawValue),
              Self.validateLiveRecord(record, inspector: identityInspector) else {
            throw ProcessSupervisorError.invalidReceipt
        }
        try validateSocket(socketPath)
    }

    static func validateLiveRecord(_ record: HelperLaunchRecord, inspector: any ProcessIdentityInspecting) -> Bool {
        guard record.bootID == inspector.bootID(),
              let child = inspector.identity(for: record.child.pid),
              child.matches(record.child),
              let supervisor = record.supervisor,
              let liveSupervisor = inspector.identity(for: supervisor.pid),
              liveSupervisor.matches(supervisor) else { return false }
        return true
    }

    func validateSocket(_ path: AbsolutePath) throws {
        var info = stat()
        guard lstat(path.rawValue, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFSOCK,
              (info.st_mode & 0o777) == 0o600,
              info.st_uid == geteuid() else {
            throw ProcessSupervisorError.identityMismatch
        }
    }

    private func controlSocketPath(for launchID: LaunchID) throws -> AbsolutePath {
        let rootDigest = SHA256.hash(data: Data(root.url.standardizedFileURL.path.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(12)
        let directory = AbsolutePath(validating: "/tmp/dshm-\(geteuid())-\(rootDigest)")!
        var info = stat()
        if lstat(directory.rawValue, &info) != 0 {
            guard errno == ENOENT, mkdir(directory.rawValue, 0o700) == 0 || errno == EEXIST else {
                throw ProcessSupervisorError.invalidLaunchConfiguration
            }
            guard lstat(directory.rawValue, &info) == 0 else {
                throw ProcessSupervisorError.invalidLaunchConfiguration
            }
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR,
              (info.st_mode & 0o777) == 0o700,
              info.st_uid == geteuid() else {
            throw ProcessSupervisorError.invalidLaunchConfiguration
        }
        let path = directory.appending("\(launchID.rawValue).sock")!
        guard Array(path.rawValue.utf8).count < 104 else {
            throw ProcessSupervisorError.invalidLaunchConfiguration
        }
        return path
    }

    func ensurePrivateDirectory(_ path: AbsolutePath) throws {
        try FileManager.default.createDirectory(at: path.url,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.rawValue)
        var info = stat()
        guard lstat(path.rawValue, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              (info.st_mode & 0o777) == 0o700,
              info.st_uid == geteuid() else {
            throw ProcessSupervisorError.invalidLaunchConfiguration
        }
    }

    func append(_ component: String, to path: AbsolutePath) throws -> AbsolutePath {
        guard !component.isEmpty, component != ".", component != "..",
              !component.contains("/"), !component.contains("\\"),
              !component.contains("\0"), !component.contains("\n"), !component.contains("\r"),
              let result = path.appending(component) else {
            throw ProcessSupervisorError.invalidLaunchConfiguration
        }
        return result
    }

    func isExecutableRegularFile(_ path: AbsolutePath) throws -> Bool {
        guard try isRegularFile(path) else { return false }
        return access(path.rawValue, X_OK) == 0
    }

    func isRegularFile(_ path: AbsolutePath) throws -> Bool {
        var info = stat()
        guard lstat(path.rawValue, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG
    }

    static func randomToken() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, 32, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw ProcessSupervisorError.keychainFailure }
        return Data(bytes)
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }

    func mapControlError(_ error: Error) -> Error {
        switch error {
        case HelperControlError.helperRejected(let code):
            if code == "identity_mismatch" { return ProcessSupervisorError.identityMismatch }
            if code == "protocol_incompatible" { return ProcessSupervisorError.helperProtocolIncompatible }
            return ProcessSupervisorError.recoveryRequired
        case HelperControlError.incompatibleVersion:
            return ProcessSupervisorError.helperProtocolIncompatible
        case HelperControlError.authenticationFailed:
            return ProcessSupervisorError.identityMismatch
        default:
            return error
        }
    }

    func mapError(_ error: Error, instanceID: InstanceID) -> Error {
        if let error = error as? ProcessError { return error }
        if let error = error as? any DomainError { return error }
        guard let error = error as? ProcessSupervisorError else { return error }
        let code: String
        switch error {
        case .identityMismatch: code = "process.identity_mismatch"
        case .stopTimeout: code = "process.stop_timeout"
        case .notRunning: code = "process.not_running"
        case .alreadyRunning: code = "process.already_running"
        case .helperProtocolIncompatible: code = "process.helper_protocol_incompatible"
        case .recoveryRequired: code = "process.recovery_required"
        case .keychainFailure: code = "process.keychain_failed"
        case .helperExited(let failure): code = failure?.diagnosticCode ?? "process.helper_exited"
        case .receiptTimeout: code = "process.startup_receipt_timeout"
        case .invalidStopPolicy: code = "process.invalid_stop_policy"
        case .exitEvidenceUnavailable: code = "process.exit_evidence_unavailable"
        case .invalidReceipt: code = "process.invalid_receipt"
        case .nodeRuntimeInvalid: code = "process.node_runtime_invalid"
        case .dshCLIInvalid: code = "process.dsh_cli_invalid"
        case .bootIDUnavailable: code = "process.boot_id_unavailable"
        case .invalidLaunchConfiguration, .invalidHelperConfiguration, .helperSpawnFailed:
            code = "process.launch_failed"
        }
        return processError(code, instanceID: instanceID)
    }

    func processError(_ code: String, instanceID: InstanceID) -> ProcessError {
        ProcessError(code: code,
                     message: "The process operation was rejected or could not be confirmed.",
                     diagnosticContext: DiagnosticContext(operation: "process.supervisor",
                                                           instanceID: instanceID,
                                                           errorCategory: code),
                     isRetryable: false,
                     userImpact: "No unverified process signal was sent.",
                     recoveryActions: [.viewLogs, .exportDiagnostics, .manualRecovery])
    }
}

private struct DSHPackageManifest: Decodable {
    enum Bin: Decodable {
        case string(String)
        case mapping([String: String])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) {
                self = .string(value)
            } else {
                self = .mapping(try container.decode([String: String].self))
            }
        }
    }

    let name: String
    let version: String
    let bin: Bin?
}
