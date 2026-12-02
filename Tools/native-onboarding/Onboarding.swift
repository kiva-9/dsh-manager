import AppKit
import DSHManagerApp
import DSHManagerCore
import DSHManagerUI
import Foundation

private actor IsolatedKeychain: KeychainStoring {
    private var values: [KeychainDescriptor: Data] = [:]
    func read(_ key: KeychainDescriptor) -> Data? { values[key] }
    func write(_ value: Data, for key: KeychainDescriptor) { values[key] = value }
    func delete(_ key: KeychainDescriptor) { values[key] = nil }
}

private struct CheckFailed: Error { let stage: String }

@main
private struct Onboarding {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        do { try await run() }
        catch {
            let stage = (error as? CheckFailed)?.stage ?? (error as? any DomainError)?.code ?? "unclassified"
            emit("failed", ["stage": stage])
            exit(1)
        }
    }

    static func emit(_ event: String, _ fields: [String: String] = [:]) {
        let json = try! JSONSerialization.data(withJSONObject: fields.merging(["event": event]) { _, new in new }, options: [.sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
    }

    @MainActor private static func run() async throws {
        let args = CommandLine.arguments
        guard (args.count == 3 || args.count == 4 && args[3] == "--picker-only"), let state = AbsolutePath(args[1]), let helper = AbsolutePath(args[2]),
              !FileManager.default.fileExists(atPath: state.rawValue) else { throw CheckFailed(stage: "fresh-state-required") }
        let root = try CompositionRoot.make(managerRoot: state, helperExecutable: helper, keychain: IsolatedKeychain())
        let app = AppViewModel(services: AppBootstrap.managerServices(root: root, appServices: LiveAppModelServices(root: root)))
        let source = "@deepseek-ai/dsh"
        let alpha = try await root.registry.resolve(.npmDistTag(name: "alpha"), packageName: source, forceRefresh: true)
        let latest = try await root.registry.resolve(.npmDistTag(name: "latest"), packageName: source, forceRefresh: true)
        guard alpha.version != latest.version else { throw CheckFailed(stage: "channels-currently-identical") }
        emit("resolved", ["from": alpha.version.description, "to": latest.version.description])
        let release = try await root.nodes.selectNode(for: alpha.engines, policy: .latestCompatible)
        let channels = try await root.registry.availableChannels(packageName: source, forceRefresh: false)
        guard let first = channels.first(where: { $0.name == "alpha" }),
              let second = channels.first(where: { $0.name == "latest" }) else { throw CheckFailed(stage: "picker-channels") }
        var selection = NewInstanceReleaseSelection()
        selection.channelID = first.id
        let oldRequest = selection.invalidate()
        guard selection.accept(alpha, node: release, request: oldRequest, channel: first) else { throw CheckFailed(stage: "picker-first") }
        selection.channelID = second.id
        let secondRequest = selection.invalidate()
        guard selection.candidate == nil, selection.node == nil,
              !selection.accept(alpha, node: release, request: oldRequest, channel: first) else { throw CheckFailed(stage: "picker-stale") }
        selection.channelID = first.id
        let newRequest = selection.invalidate()
        guard !selection.accept(latest, node: release, request: secondRequest, channel: second),
              !selection.accept(alpha, node: release, request: oldRequest, channel: first),
              selection.accept(alpha, node: release, request: newRequest, channel: first) else { throw CheckFailed(stage: "picker-stale-return") }
        emit("channel-race-passed")
        app.versions.historicalVersionText = "0.0.0-manager-acceptance-unpublished"
        await app.versions.resolveHistoricalVersion()
        guard case .failed = app.versions.operationState, app.versions.historicalCandidate == nil else { throw CheckFailed(stage: "visible-registry-error") }
        app.versions.historicalVersionText = latest.version.description
        await app.versions.resolveHistoricalVersion()
        guard app.versions.historicalCandidate?.version == latest.version else { throw CheckFailed(stage: "historical-registry-retry") }
        emit("exact-version-retry-passed")
        if args.count == 4 { return }
        let node = try await root.nodes.ensureInstalled(release)
        emit("node-ready", ["version": node.version.description])
        var reviewed = 0
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated {
                // Only press the production disclosure in this isolated test process.
                guard let window = NSApp.modalWindow, let content = window.contentView else { return }
                var controls = [content]
                while let control = controls.popLast() {
                    if let button = control as? NSButton, button.title == "同意并运行脚本", button.isEnabled {
                        reviewed += 1
                        button.performClick(nil)
                        return
                    }
                    controls.append(contentsOf: control.subviews)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        let draft = InstanceDraft(displayName: "Onboarding QA", profileName: "qa-" + UUID().uuidString.lowercased(),
                                  dshHome: state.appending("draft-home")!, agentsHome: state.appending("draft-agents")!,
                                  portPolicy: .automatic, launchArguments: [], autoStart: false, desiredChannel: alpha.channel)
        guard let instance = await app.createInstance(draft: draft, candidate: alpha, node: node),
              let original = instance.currentActivationID else { throw CheckFailed(stage: "create-first-instance") }
        do {
            emit("created", ["instance": instance.id.rawValue])
            await app.select(.versions)
            await app.versions.load(instanceID: instance.id)
            guard let current = app.versions.nodes.first(where: { $0.role == .current }), current.activationID == original,
                  current.exactVersion == alpha.version.description else { throw CheckFailed(stage: "initial-lineage") }
            if current.generation?.release.prepared.lifecycleScripts.isEmpty == false, reviewed == 0 {
                throw CheckFailed(stage: "creation-required-a-visible-review")
            }
            let creationReviews = reviewed
            await app.versions.checkChannels(forceRefresh: true)
            guard let target = app.versions.channels.first(where: { $0.name == "latest" }) else { throw CheckFailed(stage: "channel-list") }
            app.versions.selectedChannelID = target.id
            await app.versions.resolveSelectedChannel(forceRefresh: true)
            guard app.versions.candidate?.version == latest.version else { throw CheckFailed(stage: "channel-exact-preview") }
            app.versions.historicalVersionText = latest.version.description
            await app.versions.resolveHistoricalVersion()
            await app.versions.prepareHistoricalVersion()
            guard let tx = app.versions.preparedTransaction, tx.phase.serializedName == "READY",
                  tx.target.candidate.version == latest.version,
                  try await root.instances.instance(id: instance.id)?.currentActivationID == original else {
                if case .failed(let problem) = app.versions.operationState { emit("ui-error", ["code": problem.code]) }
                throw CheckFailed(stage: "update-to-ready")
            }
            if !tx.target.lifecycleScripts.isEmpty, reviewed == creationReviews {
                throw CheckFailed(stage: "new-release-required-a-visible-review")
            }
            emit("ready", ["reviews": String(reviewed)])
            let confirmation = InstallConfirmation(confirmsStopInstance: true, acknowledgesTaskStateUnknown: true,
                                                  acknowledgesDataMigration: true, acknowledgesRollbackLimits: true, confirmedAt: Date())
            await app.versions.activatePrepared(tx.id, confirmation: confirmation)
            guard let updated = app.versions.preparedTransaction, updated.phase.serializedName == "COMMITTED",
                  updated.target.candidate.version == latest.version, let activated = updated.targetActivationID, activated != original else {
                if case .failed(let problem) = app.versions.operationState { emit("ui-error", ["code": problem.code]) }
                throw CheckFailed(stage: "ui-activate")
            }
            emit("activated", ["version": latest.version.description])
            guard let historyNode = app.versions.nodes.first(where: { $0.activationID == original }),
                  historyNode.role == .previous else { throw CheckFailed(stage: "initial-activation-is-rollback-target") }
            await app.versions.activateHistorical(original, confirmation: confirmation)
            guard app.versions.preparedTransaction?.phase.serializedName == "COMMITTED",
                  try await root.instances.instance(id: instance.id)?.currentActivationID == original else {
                if case .failed(let problem) = app.versions.operationState { emit("ui-error", ["code": problem.code]) }
                throw CheckFailed(stage: "ui-rollback")
            }
            emit("rolled-back", ["version": alpha.version.description])
            if await root.supervisor.handle(for: instance.id) != nil {
                _ = try await root.supervisor.stop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)))
            }
            emit("passed", ["keychain": "isolated-memory", "entry": "production-app-view-model", "consentPanels": String(reviewed)])
        } catch {
            if await root.supervisor.handle(for: instance.id) != nil {
                _ = try await root.supervisor.stop(instanceID: instance.id, policy: .graceful(timeout: .seconds(10)))
            }
            throw error
        }
    }
}
