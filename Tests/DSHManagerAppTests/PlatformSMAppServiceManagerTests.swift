import XCTest
import Foundation
import ServiceManagement
import DSHManagerCore
@testable import DSHManagerPlatform

private final class PlatformLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}

final class PlatformSMAppServiceManagerTests: XCTestCase {
    func testStatusMappingDoesNotPromoteRequiresApprovalToEnabled() {
        XCTAssertEqual(SMAppServiceManager.map(.enabled), .enabled)
        XCTAssertEqual(SMAppServiceManager.map(.requiresApproval), .requiresApproval)
        XCTAssertEqual(SMAppServiceManager.map(.notRegistered), .disabled)
        XCTAssertEqual(SMAppServiceManager.map(.notFound), .disabled)
    }

    func testRegisterReturnsApprovalRequiredWhenSystemRequiresApproval() async throws {
        let status = PlatformLockedBox(SMAppService.Status.notRegistered)
        let manager = SMAppServiceManager(
            statusProvider: { status.value },
            registerAction: { status.value = .requiresApproval },
            unregisterAction: { status.value = .notRegistered }
        )

        let result = try await manager.register()

        XCTAssertEqual(result, .requiresApproval)
        XCTAssertNotEqual(result, .enabled)
    }

    func testUnregisterSkipsAlreadyUnregisteredService() async throws {
        let didUnregister = PlatformLockedBox(false)
        let manager = SMAppServiceManager(
            statusProvider: { .notRegistered },
            registerAction: {},
            unregisterAction: { didUnregister.value = true }
        )

        try await manager.unregister()

        XCTAssertFalse(didUnregister.value)
    }

    func testIsolatedModeDoesNotRegisterLoginItems() async throws {
        let didRegister = PlatformLockedBox(false)
        let manager = SMAppServiceManager(enabled: false,
                                          statusProvider: { .notFound },
                                          registerAction: { didRegister.value = true })
        let initial = await manager.currentStatus()
        let result = try await manager.register()
        XCTAssertEqual(initial, .unsupported)
        XCTAssertEqual(result, .unsupported)
        XCTAssertFalse(didRegister.value)
    }

    func testRegistrationErrorDoesNotExposeUnderlyingSecretDescription() async {
        let canary = "platform-test-secret-canary"
        let manager = SMAppServiceManager(
            statusProvider: { .notRegistered },
            registerAction: {
                throw NSError(
                    domain: "PlatformTests",
                    code: 7,
                    userInfo: [NSLocalizedDescriptionKey: canary]
                )
            },
            unregisterAction: {}
        )

        do {
            _ = try await manager.register()
            XCTFail("Registration failure must propagate.")
        } catch let error as SMAppServiceManagerError {
            XCTAssertFalse(String(describing: error).contains(canary))
            XCTAssertFalse((error.errorDescription ?? "").contains(canary))
        } catch {
            XCTFail("Unexpected error type: \(type(of: error)).")
        }
    }
}
