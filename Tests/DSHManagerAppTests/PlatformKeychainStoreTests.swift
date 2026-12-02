import XCTest
import Foundation
import Security
import DSHManagerCore
@testable import DSHManagerPlatform

final class PlatformKeychainStoreTests: XCTestCase {
    private var service: String!
    private var store: KeychainStore!
    private var descriptors: [KeychainDescriptor] = []

    override func setUp() {
        super.setUp()
        service = "DSHManager.PlatformTests.\(UUID().uuidString)"
        store = KeychainStore(backend: SecurityKeychainBackend(useDataProtectionKeychain: false))
        descriptors = []
        _ = makeDescriptor(account: "primary")
    }

    override func tearDown() {
        for descriptor in descriptors {
            let status = SecItemDelete(KeychainQueryFactory.identityQuery(for: descriptor) as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                XCTFail("Isolated Keychain cleanup failed with OSStatus \(status).")
            }
        }
        descriptors = []
        store = nil
        service = nil
        super.tearDown()
    }

    func testIsolatedKeychainRoundTripOverwriteAndDelete() async throws {
        let descriptor = descriptors[0]
        let first = Data("platform-test-canary-a".utf8)
        let second = Data("platform-test-canary-b".utf8)

        try await store.write(first, for: descriptor)
        let firstRead = try await store.read(descriptor)
        XCTAssertEqual(firstRead, first)

        try await store.write(second, for: descriptor)
        let secondRead = try await store.read(descriptor)
        XCTAssertEqual(secondRead, second)

        try await store.delete(descriptor)
        let deletedRead = try await store.read(descriptor)
        XCTAssertNil(deletedRead)
        try await store.delete(descriptor)
    }

    func testAccountsWithinOneServiceAreIsolated() async throws {
        let primary = descriptors[0]
        let other = makeDescriptor(account: "other")
        let value = Data("platform-test-canary".utf8)

        try await store.write(value, for: primary)
        let isolatedRead = try await store.read(other)
        XCTAssertNil(isolatedRead)
        try await store.write(value, for: other)
        let otherRead = try await store.read(other)
        XCTAssertEqual(otherRead, value)
    }

    func testStoredItemDoesNotSyncInIsolatedKeychain() async throws {
        let descriptor = descriptors[0]
        try await store.write(Data("platform-test-canary".utf8), for: descriptor)

        var query = KeychainQueryFactory.identityQuery(for: descriptor)
        query[kSecReturnAttributes as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        XCTAssertEqual(status, errSecSuccess)
        let attributes = result as? [String: Any]
        XCTAssertEqual(attributes?[kSecAttrService as String] as? String, descriptor.service)
        XCTAssertEqual(attributes?[kSecAttrAccount as String] as? String, descriptor.account)
        XCTAssertFalse(attributes?[kSecAttrSynchronizable as String] as? Bool ?? false)
    }

    func testQueryFactoryNeverPlacesSecretDataInIdentityQueries() {
        let descriptor = descriptors[0]
        let identity = KeychainQueryFactory.identityQuery(for: descriptor)
        let read = KeychainQueryFactory.readQuery(for: descriptor)
        let add = KeychainQueryFactory.addQuery(for: descriptor)

        XCTAssertNil(identity[kSecValueData as String])
        XCTAssertNil(read[kSecValueData as String])
        XCTAssertNil(add[kSecValueData as String])
        XCTAssertNil(identity[kSecAttrAccessible as String])
        XCTAssertEqual(read[kSecReturnData as String] as? Bool, true)
        XCTAssertEqual(
            add[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertNil(add[kSecUseDataProtectionKeychain as String])

        let appAdd = KeychainQueryFactory.addQuery(for: descriptor, useDataProtectionKeychain: true)
        XCTAssertEqual(appAdd[kSecUseDataProtectionKeychain as String] as? Bool, true)
        XCTAssertEqual(
            appAdd[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }

    func testAccessDenialThrowsWithoutPlaintextFallback() async throws {
        let failingStore = KeychainStore(backend: DeniedKeychainBackend())
        let descriptor = descriptors[0]

        do {
            try await failingStore.write(Data("platform-test-canary".utf8), for: descriptor)
            XCTFail("A denied Keychain write must fail closed.")
        } catch let error as KeychainError {
            XCTAssertEqual(error.code, "keychain.access_denied")
            XCTAssertTrue(error.userImpact.contains("no plaintext fallback"))
            XCTAssertEqual(error.recoveryActions, [.unlockKeychain])
        } catch {
            XCTFail("Unexpected error type: \(type(of: error)).")
        }
    }

    private func makeDescriptor(account: String) -> KeychainDescriptor {
        let descriptor = KeychainDescriptor(service: service, account: account)
        descriptors.append(descriptor)
        return descriptor
    }
}

private struct DeniedKeychainBackend: KeychainBackend {
    func read(_ descriptor: KeychainDescriptor) throws -> Data? {
        throw KeychainBackendFailure(status: errSecInteractionNotAllowed)
    }

    func write(_ data: Data, for descriptor: KeychainDescriptor) throws {
        throw KeychainBackendFailure(status: errSecInteractionNotAllowed)
    }

    func delete(_ descriptor: KeychainDescriptor) throws {
        throw KeychainBackendFailure(status: errSecInteractionNotAllowed)
    }
}
