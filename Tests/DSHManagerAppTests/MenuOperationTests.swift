import AppKit
import DSHManagerCore
import DSHManagerPlatform
import DSHManagerStorage
import DSHManagerUI
import XCTest
@testable import DSHManagerApp

final class MenuOperationTests: XCTestCase {
    func testInterruptingOperationsAskUserToSaveWork() throws {
        let version = InstalledVersionRow(id: "prior", version: "1.2.3-alpha.1",
                                          installedAt: Date(timeIntervalSince1970: 0), isCurrent: false)
        let backup = BackupRow(id: "backup", version: version.version, createdAt: version.installedAt)
        let menu = MenuState(service: .running, release: .prepared(downgrade: false))
        for action in [ManagerAction.stop, .restart, .applyUpdate, .switchVersion(version), .restoreBackup(backup), .recoverDSH] {
            let prompt = try XCTUnwrap(OperationConfirmation.forAction(action, menu: menu, targetVersion: "1.2.3-alpha.2"))
            XCTAssertTrue(prompt.explanation.contains("保存工作"))
        }
        XCTAssertNil(OperationConfirmation.forAction(.prepareUpdate, menu: menu, targetVersion: nil))
    }

    func testUpdateConfirmationNamesReviewedVersionAndWarnsOnDowngrade() throws {
        let menu = MenuState(service: .running, latestVersion: "1.2.3", release: .prepared(downgrade: true))
        let prompt = try XCTUnwrap(OperationConfirmation.forAction(.applyUpdate, menu: menu, targetVersion: "1.2.3"))
        XCTAssertTrue(prompt.title.contains("1.2.3"))
        XCTAssertTrue(prompt.explanation.contains("无法确认所选版本能否读取当前数据"))
        XCTAssertNil(OperationConfirmation.forAction(.applyUpdate, menu: menu, targetVersion: nil))
    }

    @MainActor
    func testSecondManagerSignalsExistingOwner() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try XCTUnwrap(AbsolutePath(directory.path))
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = ManagerInstanceCoordinator(acquire: { try await ManagerLease.acquire(managerRoot: $0) })
        var revealed: String?
        let other = ManagerInstanceCoordinator(acquire: { _ in nil }, postActivation: { revealed = $0 })
        let first = try await owner.start(managerRoot: root)
        let second = try await other.start(managerRoot: root)
        XCTAssertEqual(first, .acquired)
        XCTAssertEqual(second, .activatedExisting)
        XCTAssertEqual(revealed, root.rawValue)
        await owner.release()
    }

    @MainActor
    func testBrowserHandoffUsesSystemOpener() async throws {
        let ready = try XCTUnwrap(URL(string: "http://127.0.0.1:43123/onboarding"))
        var opened: [URL] = []
        let opener = SystemBrowserOpener(openURL: { opened.append($0); return true })
        try await opener.open(ready)
        XCTAssertEqual(opened, [ready])
        do {
            try await opener.open(URL(fileURLWithPath: "/tmp/unused.html"))
            XCTFail("Non-HTTP URLs must be rejected.")
        } catch let error as WebError {
            XCTAssertEqual(error.code, "web.invalid_url")
        }
        XCTAssertEqual(opened, [ready])
    }
}
