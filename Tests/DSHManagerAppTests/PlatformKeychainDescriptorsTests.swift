import XCTest
import Foundation
import DSHManagerCore
@testable import DSHManagerPlatform

final class PlatformKeychainDescriptorsTests: XCTestCase {
    func testLaunchTokensAreIsolatedByInstanceAndLaunch() {
        let service = "DSHManager.PlatformTests.\(UUID().uuidString)"
        let first = KeychainDescriptors.launchToken(
            instanceID: "instance-a",
            launchID: "launch-a",
            service: service
        )
        let otherLaunch = KeychainDescriptors.launchToken(
            instanceID: "instance-a",
            launchID: "launch-b",
            service: service
        )
        let otherInstance = KeychainDescriptors.launchToken(
            instanceID: "instance-b",
            launchID: "launch-a",
            service: service
        )

        XCTAssertEqual(first.service, service)
        XCTAssertNotEqual(first, otherLaunch)
        XCTAssertNotEqual(first, otherInstance)
        XCTAssertNotEqual(first.account, otherLaunch.account)
        XCTAssertNotEqual(first.account, otherInstance.account)
    }

    func testTokenKindsAndBackupKeysUseSeparateAccounts() {
        let service = "DSHManager.PlatformTests.\(UUID().uuidString)"
        let launch = KeychainDescriptors.launchToken(instanceID: "instance", launchID: "launch", service: service)
        let startup = KeychainDescriptors.startupToken(instanceID: "instance", launchID: "launch", service: service)
        let control = KeychainDescriptors.controlToken(instanceID: "instance", launchID: "launch", service: service)
        let backup = KeychainDescriptors.backupKey(backupID: "backup", service: service)
        let wrapped = KeychainDescriptors.backupWrappingKey(backupID: "backup", service: service)

        XCTAssertEqual(launch, startup)
        XCTAssertNotEqual(launch, control)
        XCTAssertNotEqual(launch, backup)
        XCTAssertEqual(backup, wrapped)
    }

    func testLengthPrefixedAccountsAvoidDelimiterCollisions() {
        let service = "DSHManager.PlatformTests.\(UUID().uuidString)"
        let first = KeychainDescriptors.launchToken(
            instanceID: "instance|7:launch",
            launchID: "tail",
            service: service
        )
        let second = KeychainDescriptors.launchToken(
            instanceID: "instance",
            launchID: "7:launch|tail",
            service: service
        )

        XCTAssertNotEqual(first.account, second.account)
    }

    func testAccessGroupIsPreservedWithoutChangingService() {
        let service = "DSHManager.PlatformTests.\(UUID().uuidString)"
        let descriptor = KeychainDescriptors.controlToken(
            instanceID: "instance",
            launchID: "launch",
            service: service,
            accessGroup: "com.example.shared-keychain"
        )

        XCTAssertEqual(descriptor.service, service)
        XCTAssertEqual(descriptor.accessGroup, "com.example.shared-keychain")
    }
}
