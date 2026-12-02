import Foundation
import DSHManagerCore

public enum KeychainDescriptors {
    public static let fallbackService = "com.dshmanager.platform.keychain"

    public static func service(bundle: Bundle = .main) -> String {
        guard let identifier = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !identifier.isEmpty else {
            return fallbackService
        }
        return "\(identifier).platform.keychain"
    }

    public static func launchToken(
        instanceID: InstanceID,
        launchID: LaunchID,
        service serviceName: String? = nil,
        accessGroup: String? = nil
    ) -> KeychainDescriptor {
        KeychainDescriptor(
            service: serviceName ?? service(),
            account: account("launch-token.v1", components: [instanceID.rawValue, launchID.rawValue]),
            accessGroup: accessGroup
        )
    }

    public static func startupToken(
        instanceID: InstanceID,
        launchID: LaunchID,
        service serviceName: String? = nil,
        accessGroup: String? = nil
    ) -> KeychainDescriptor {
        launchToken(instanceID: instanceID, launchID: launchID, service: serviceName, accessGroup: accessGroup)
    }

    public static func controlToken(
        instanceID: InstanceID,
        launchID: LaunchID,
        service serviceName: String? = nil,
        accessGroup: String? = nil
    ) -> KeychainDescriptor {
        KeychainDescriptor(
            service: serviceName ?? service(),
            account: account("control-token.v1", components: [instanceID.rawValue, launchID.rawValue]),
            accessGroup: accessGroup
        )
    }

    public static func backupKey(
        backupID: BackupID,
        service serviceName: String? = nil,
        accessGroup: String? = nil
    ) -> KeychainDescriptor {
        KeychainDescriptor(
            service: serviceName ?? service(),
            account: account("backup-key.v1", components: [backupID.rawValue]),
            accessGroup: accessGroup
        )
    }

    public static func backupWrappingKey(
        backupID: BackupID,
        service serviceName: String? = nil,
        accessGroup: String? = nil
    ) -> KeychainDescriptor {
        backupKey(backupID: backupID, service: serviceName, accessGroup: accessGroup)
    }

    private static func account(_ kind: String, components: [String]) -> String {
        let encoded = components.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
        return "\(kind)|\(encoded)"
    }
}
