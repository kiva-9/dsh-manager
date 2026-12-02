import DSHManagerCore
import DSHManagerPlatform
import DSHManagerRuntime
import DSHManagerStorage
import Foundation

/// Creates the only production graph. All edges are replaceable in AppModelServices.
@MainActor
public struct CompositionRoot {
    public let managerRoot: AbsolutePath
    public let helperExecutable: AbsolutePath
    public let registryConfiguration: RegistryConfiguration
    public let processEvents: EventBus<DSHManagerRuntime.ProcessEvent>
    public let logEvents: EventBus<LogEvent>
    public let instances: InstanceStore
    public let generations: GenerationStore
    public let generationStore: any GenerationStoring
    public let startupEvidence: CurrentLaunchStartupEvidence
    public let backups: any BackupManaging
    public let logs: any LogStoring
    public let supervisor: any ProcessSupervising
    public let launchRecords: LaunchRecordStore
    public let health: any HealthProbing
    public let updates: any UpdateCoordinating
    public let installerFactory: (any InstanceInstallerFactoring)
    public let registry: any DSHManagerCore.RegistryClient
    public let nodes: any NodeRuntimeManaging
    public let keychain: any KeychainStoring
    public let launchAtLogin: any LaunchAtLoginManaging
    public let autoStart: AutoStartRestorer
    public let notifications: any ManagerNotificationCenter
    public let diagnostics: any DiagnosticExporting
    public let webOpening: any WebURLOpening
    public let managerUpdates: any ManagerUpdateServicing

    public init(managerRoot: AbsolutePath,
                helperExecutable: AbsolutePath,
                registryConfiguration: RegistryConfiguration,
                processEvents: EventBus<DSHManagerRuntime.ProcessEvent>,
                logEvents: EventBus<LogEvent>,
                instances: InstanceStore,
                generations: GenerationStore,
                generationStore: any GenerationStoring,
                startupEvidence: CurrentLaunchStartupEvidence,
                backups: any BackupManaging,
                logs: any LogStoring,
                supervisor: any ProcessSupervising,
                launchRecords: LaunchRecordStore,
                health: any HealthProbing,
                updates: any UpdateCoordinating,
                installerFactory: any InstanceInstallerFactoring,
                registry: any DSHManagerCore.RegistryClient,
                nodes: any NodeRuntimeManaging,
                keychain: any KeychainStoring,
                launchAtLogin: any LaunchAtLoginManaging,
                autoStart: AutoStartRestorer,
                notifications: any ManagerNotificationCenter,
                diagnostics: any DiagnosticExporting,
                webOpening: any WebURLOpening,
                managerUpdates: any ManagerUpdateServicing) {
        self.managerRoot = managerRoot
        self.helperExecutable = helperExecutable
        self.registryConfiguration = registryConfiguration
        self.processEvents = processEvents
        self.logEvents = logEvents
        self.instances = instances
        self.generations = generations
        self.generationStore = generationStore
        self.startupEvidence = startupEvidence
        self.backups = backups
        self.logs = logs
        self.supervisor = supervisor
        self.launchRecords = launchRecords
        self.health = health
        self.updates = updates
        self.installerFactory = installerFactory
        self.registry = registry
        self.nodes = nodes
        self.keychain = keychain
        self.launchAtLogin = launchAtLogin
        self.autoStart = autoStart
        self.notifications = notifications
        self.diagnostics = diagnostics
        self.webOpening = webOpening
        self.managerUpdates = managerUpdates
    }

    public static func make(managerRoot: AbsolutePath,
                            helperExecutable: AbsolutePath,
                            registryConfiguration: RegistryConfiguration = .official,
                            keychain: any KeychainStoring = KeychainStore()) throws -> CompositionRoot {
        let fileManager = FileManager.default
        for path in [managerRoot, managerRoot.appending("logs")!, managerRoot.appending("state")!] {
            try fileManager.createDirectory(at: path.url, withIntermediateDirectories: true)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.rawValue)
        }
        let processEvents = EventBus<DSHManagerRuntime.ProcessEvent>()
        let logEvents = EventBus<LogEvent>()
        let instances = InstanceStore(root: managerRoot)
        let generations = GenerationStore(root: managerRoot, instanceStore: instances)
        let cloner = DataGenerationCloner(root: managerRoot, generationStore: generations)
        let backups = BackupManager(root: managerRoot, instanceStore: instances,
                                    generationStore: generations, cloner: cloner, keychain: keychain)
        let logs = LogStore(root: managerRoot.appending("logs")!)
        let nodeIndex = NodeReleaseIndexClient()
        let node = NodeRuntimeManager(runtimesDirectory: managerRoot.appending("node")!,
                                      downloadsDirectory: managerRoot.appending("downloads")!, indexClient: nodeIndex)
        let supervisor = DSHManagerRuntime.ProcessSupervisor(root: managerRoot,
                                                             helperExecutable: helperExecutable,
                                                             generations: generations,
                                                             keychain: keychain,
                                                             events: processEvents)
        let generationStore = StorageGenerationStore(root: managerRoot, generations: generations, cloner: cloner, instances: instances)
        let startupEvidence = CurrentLaunchStartupEvidence(readyEvidence: supervisor)
        let health = HealthProbe(readyEvidence: supervisor)
        let registry = RegistryClient(configuration: registryConfiguration)
        let installerFactory = LiveInstanceInstallerFactory(managerRoot: managerRoot,
                                                            registryConfiguration: registryConfiguration)
        let archive = StorageUpdateTransactionArchive(root: managerRoot)
        let recoveryInstaller = RecoveryDSHInstaller(factory: installerFactory)
        let switcher = ActivationSwitcher(generations: generationStore, instances: instances)
        let diskSpace = ImportantUsageDiskSpaceProbe()
        let sizing = AppBackupSizing(generations: generationStore)
        let backupCoordinator = BackupCoordinator(backups: backups, instances: instances, supervisor: supervisor,
                                                  diskSpace: diskSpace, sizing: sizing, archive: archive)
        let restore = RestoreCoordinator(root: managerRoot, backups: backups, backupCoordinator: backupCoordinator, instances: instances,
                                         generations: generationStore, supervisor: supervisor, installer: recoveryInstaller,
                                         health: health, evidence: startupEvidence, switcher: switcher,
                                         diskSpace: diskSpace, sizing: sizing)
        let rollback = UpdateRollback(generations: generationStore, instances: instances, switcher: switcher,
                                      supervisor: supervisor, installer: recoveryInstaller, health: health,
                                      evidence: startupEvidence)
        let recovery = RecoveryCoordinator(archive: archive, instances: instances, generations: generationStore,
                                           supervisor: supervisor, backups: backups, installer: recoveryInstaller,
                                           health: health, evidence: startupEvidence, switcher: switcher,
                                           rollbackService: rollback, restoreCoordinator: restore)
        let updates = InstanceUpdateCoordinator(transactionOwner: { id in
            try await archive.transaction(id: id)?.instanceID
        }, activationOwner: { id in
            try await generations.activation(id: id).instanceID
        }, factory: { instanceID in
            UpdateCoordinator(root: managerRoot,
                              registry: registry,
                              node: node,
                              installer: installerFactory.makeInstaller(instanceID: instanceID),
                              instances: instances,
                              generations: generationStore,
                              supervisor: supervisor,
                              health: health,
                              evidence: startupEvidence,
                              backups: backups,
                              diskSpace: ImportantUsageDiskSpaceProbe(),
                              sizing: AppBackupSizing(generations: generationStore),
                              portChecking: AppPortChecker())
        }, readHistory: { id in
            try await archive.transactions(instanceID: id)
        }, recover: {
            try await recovery.recoverInterruptedTransactions()
        })
        let logger = StructuredLogger(store: logs, redactor: SecretRedactor())
        let router = LogEventRouter(processEvents: processEvents, logger: logger, output: logEvents)
        Task { await router.start() }
        let diagnostics = DiagnosticPackBuilder(root: managerRoot,
                                                logStore: logs, instanceStore: instances)
        return CompositionRoot(managerRoot: managerRoot,
                               helperExecutable: helperExecutable,
                               registryConfiguration: registryConfiguration,
                               processEvents: processEvents,
                               logEvents: logEvents,
                               instances: instances,
                               generations: generations,
                               generationStore: generationStore,
                               startupEvidence: startupEvidence,
                               backups: restore,
                               logs: logs,
                               supervisor: supervisor,
                               launchRecords: LaunchRecordStore(root: managerRoot),
                               health: health,
                               updates: updates,
                               installerFactory: installerFactory,
                                registry: registry,
                                nodes: node,
                               keychain: keychain,
                               launchAtLogin: SMAppServiceManager(),
                               autoStart: AutoStartRestorer(store: instances, supervisor: supervisor),
                               notifications: LiveNotificationCenter(),
                               diagnostics: AppDiagnosticExporter(builder: diagnostics),
                               webOpening: SystemBrowserOpener(),
                               managerUpdates: ManagerUpdateService(stateRoot: managerRoot.appending("manager-updates")!))
    }
}
