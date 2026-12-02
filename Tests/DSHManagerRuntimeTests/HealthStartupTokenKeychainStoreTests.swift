import DSHManagerCore
import Foundation
import XCTest
@testable import DSHManagerRuntime

final class StartupTokenKeychainStoreTests: XCTestCase {
    func testRoundTripIsolatedByInstanceAndLaunchAndDeleteIsIdempotent() async throws {
        let keychain = FakeProcessKeychain()
        let store = StartupTokenKeychainStore(keychain: keychain, service: "test-startup-token-service")

        try await store.write("token-one", instanceID: "instance-one", launchID: "launch-one")
        try await store.write("token-two", instanceID: "instance-one", launchID: "launch-two")

        let first = try await store.read(instanceID: "instance-one", launchID: "launch-one")
        let second = try await store.read(instanceID: "instance-one", launchID: "launch-two")
        let otherInstance = try await store.read(instanceID: "instance-two", launchID: "launch-one")
        XCTAssertEqual(first, "token-one")
        XCTAssertEqual(second, "token-two")
        XCTAssertNil(otherInstance)

        let descriptor = RuntimeKeychainDescriptors.startupToken(instanceID: "instance-one",
                                                                 launchID: "launch-one",
                                                                 service: "test-startup-token-service")
        XCTAssertFalse(descriptor.account.contains("token-one"))
        XCTAssertFalse(descriptor.service.contains("token-one"))

        try await store.delete(instanceID: "instance-one", launchID: "launch-one")
        try await store.delete(instanceID: "instance-one", launchID: "launch-one")
        let deleted = try await store.read(instanceID: "instance-one", launchID: "launch-one")
        XCTAssertNil(deleted)
    }

    func testInvalidTokenIsRejectedBeforeKeychainWrite() async throws {
        let keychain = FakeProcessKeychain()
        let store = StartupTokenKeychainStore(keychain: keychain, service: "test-startup-token-service")

        for invalid in ["", "token with spaces", "token\nline", String(repeating: "x", count: 4097)] {
            do {
                try await store.write(invalid, instanceID: "instance-one", launchID: "launch-one")
                XCTFail("Invalid token was accepted")
            } catch {
                XCTAssertTrue(error is KeychainError)
            }
        }
        let stored = try await store.read(instanceID: "instance-one", launchID: "launch-one")
        XCTAssertNil(stored)
    }

    func testKeychainFailureDoesNotFallBackToPlaintext() async throws {
        let keychain = FakeProcessKeychain()
        let store = StartupTokenKeychainStore(keychain: keychain, service: "test-startup-token-service")
        await keychain.setFailWrites(true)

        do {
            try await store.write("token-canary", instanceID: "instance-one", launchID: "launch-one")
            XCTFail("Expected Keychain write failure")
        } catch FakeProcessError.keychainFailure {
            // The backend error must propagate to the caller.
        }

        await keychain.setFailWrites(false)
        await keychain.setFailReads(true)
        do {
            _ = try await store.read(instanceID: "instance-one", launchID: "launch-one")
            XCTFail("Expected Keychain read failure")
        } catch FakeProcessError.keychainFailure {
            // The backend error must propagate to the caller.
        }
        await keychain.setFailReads(false)
        let recovered = try await store.read(instanceID: "instance-one", launchID: "launch-one")
        XCTAssertNil(recovered)
    }
}
