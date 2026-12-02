import DSHManagerCore
import XCTest

@testable import DSHManagerUI

@MainActor
final class UIViewModelTests: XCTestCase {
    func testReadyWithUnknownTaskDoesNotBecomeBusyOrZero() {
        let instance = uiTestInstance()
        let projection = uiTestProjection(instance.id)
        let state = DisplayStateProjection.project(projection)

        XCTAssertEqual(state, .ready)
        XCTAssertTrue(projection.task.label.contains("未确认"))
        XCTAssertFalse(projection.task.label.contains("0"))
        XCTAssertTrue(AccessibilityLabels.task(projection.task.evidence).contains("官方无查询 API"))
    }

    func testLineageUsesActivationTimeNotSemanticVersion() {
        let early = Date(timeIntervalSince1970: 100)
        let late = Date(timeIntervalSince1970: 200)
        let highVersionEarlier = uiTestLineageNode(id: "generation-high",
                                                   version: SemanticVersion("9.0.0")!,
                                                   activatedAt: early)
        let lowVersionLater = uiTestLineageNode(id: "generation-low",
                                                version: SemanticVersion("1.0.0")!,
                                                activatedAt: late)
        let staged = uiTestLineageNode(id: "generation-staged",
                                       version: SemanticVersion("10.0.0")!,
                                       activatedAt: nil)

        let ordered = LineageOrdering.sorted([staged, highVersionEarlier, lowVersionLater])
        XCTAssertEqual(ordered.map(\.id.rawValue), ["generation-low", "generation-high", "generation-staged"])
    }

    func testCancellationBoundaryStopsAtSwitching() {
        XCTAssertTrue(UpdatePhase.deferred(.taskStateUnknown).isUserCancellable)
        XCTAssertTrue(UpdatePhase.smokeTesting("activation").isUserCancellable)
        XCTAssertFalse(UpdatePhase.switching(old: "old", new: "new").isUserCancellable)
        XCTAssertFalse(UpdatePhase.healthObserving("activation").isUserCancellable)
        XCTAssertFalse(UpdatePhase.recoveryRequired(.switchOutcomeUnknown).isUserCancellable)
    }

    func testInstanceListRefreshPreservesStableSelection() async {
        let first = uiTestInstance(id: "first", name: "First")
        let second = uiTestInstance(id: "second", name: "Second")
        let environment = UIFakeEnvironment(instances: [first, second],
                                            projections: [uiTestProjection(first.id), uiTestProjection(second.id)])
        let model = InstanceListViewModel(services: environment.services)
        model.select(first.id)

        await model.load()
        await model.load()

        XCTAssertEqual(model.selectedInstanceID, first.id)
        XCTAssertEqual(model.items.count, 2)
        XCTAssertTrue(model.items.allSatisfy { $0.projection.task.label.contains("未确认") })
    }

    func testSettingsSaveFailurePreservesUnsavedInput() async {
        let environment = UIFakeEnvironment()
        let model = SettingsViewModel(services: environment.services)
        await model.load()
        model.settings.appearance = .dark
        await environment.settingsStore.setShouldFail(true)

        await model.save()

        XCTAssertEqual(model.settings.appearance, .dark)
        if case .failed = model.saveState {} else { XCTFail("Expected failed save state") }
    }

    func testTaskRiskConfirmationRequiresEveryAcknowledgement() {
        let incomplete = InstallConfirmation(confirmsStopInstance: true,
                                             acknowledgesTaskStateUnknown: false,
                                             acknowledgesDataMigration: true,
                                             acknowledgesRollbackLimits: true,
                                             confirmedAt: Date())
        XCTAssertFalse(incomplete.canActivate)

        let complete = InstallConfirmation(confirmsStopInstance: true,
                                           acknowledgesTaskStateUnknown: true,
                                           acknowledgesDataMigration: true,
                                           acknowledgesRollbackLimits: true,
                                           confirmedAt: Date())
        XCTAssertTrue(complete.canActivate)
    }

    func testErrorContainsProblemImpactAndNextStep() {
        let error = UIError(code: "fixture", problem: "问题", impact: "影响", nextStep: "下一步")
        XCTAssertEqual(error.problem, "问题")
        XCTAssertEqual(error.impact, "影响")
        XCTAssertEqual(error.nextStep, "下一步")
    }

    func testDeleteIsBlockedWhileInstanceIsRunning() async {
        let instance = uiTestInstance()
        let environment = UIFakeEnvironment(instances: [instance], projections: [uiTestProjection(instance.id)])
        let app = AppViewModel(services: environment.services)
        await app.instanceList.load()

        XCTAssertFalse(app.canDelete(instance))
    }

    func testChannelsComeOnlyFromInjectedRegistry() async {
        let channel = ChannelDescriptor(id: "dynamic-channel",
                                        name: "runtime-tag",
                                        resolvedVersion: SemanticVersion("3.4.5-beta.1")!,
                                        resolvedAt: Date(timeIntervalSince1970: 10))
        let environment = UIFakeEnvironment(channels: [channel])
        let model = VersionLineageViewModel(services: environment.services)

        await model.checkChannels(forceRefresh: true)

        XCTAssertEqual(model.channels.map(\.name), ["runtime-tag"])
        XCTAssertEqual(model.channels.first?.resolvedVersion.description, "3.4.5-beta.1")
    }

    func testFallbackProjectionDoesNotInventStoppedOrReady() async {
        let instance = uiTestInstance()
        let environment = UIFakeEnvironment()
        let projection = await UIStateFactory.fallbackProjection(instance: instance, services: environment.services)

        guard case .unknown = projection.process else {
            XCTFail("Missing process evidence must remain unknown")
            return
        }
        XCTAssertEqual(DisplayStateProjection.project(projection), .unconfirmed("missing_source:processSupervisor"))
    }

    func testLogFiltersUseOnlyCurrentRedactedEvents() {
        let environment = UIFakeEnvironment(events: [
            LogEvent(id: "error", timestamp: Date(), instanceID: nil, generationID: nil,
                     transactionID: nil, source: .manager, level: .error,
                     message: "needle redacted", metadata: [:], redactionVersion: 1),
            LogEvent(id: "info", timestamp: Date(), instanceID: nil, generationID: nil,
                     transactionID: nil, source: .manager, level: .info,
                     message: "needle redacted", metadata: [:], redactionVersion: 1)
        ])
        let model = LogsViewModel(services: environment.services)
        model.timeRange = .all
        model.levels = [.error]
        model.searchText = "needle"

        XCTAssertTrue(model.matches(LogEvent(id: "error", timestamp: Date(), instanceID: nil,
                                             generationID: nil, transactionID: nil, source: .manager,
                                             level: .error, message: "needle redacted",
                                             metadata: [:], redactionVersion: 1)))
        XCTAssertFalse(model.matches(LogEvent(id: "info", timestamp: Date(), instanceID: nil,
                                              generationID: nil, transactionID: nil, source: .manager,
                                              level: .info, message: "needle redacted",
                                              metadata: [:], redactionVersion: 1)))
    }
}

private func uiTestLineageNode(id: RuntimeGenerationID,
                       version: SemanticVersion,
                       activatedAt: Date?,
                       createdAt: Date = Date(timeIntervalSince1970: 1)) -> LineageNode {
    LineageNode(id: id,
                generation: nil,
                activationID: nil,
                exactVersion: version.description,
                activatedAt: activatedAt,
                createdAt: createdAt,
                nodeVersion: nil,
                nodeABI: nil,
                manifestHash: nil,
                role: activatedAt == nil ? .staged : .historical,
                backups: [],
                sourceChannel: nil,
                resolvedAt: nil,
                metadataIssue: nil)
}
