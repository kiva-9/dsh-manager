import DSHManagerCore
import Foundation

public enum RuntimeKeychainDescriptors {
    public static func service(bundle: Bundle = .main) -> String {
        let identifier = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(identifier?.isEmpty == false ? identifier! : "com.dshmanager").runtime.keychain"
    }

    public static func startupToken(instanceID: InstanceID,
                                    launchID: LaunchID,
                                    service serviceName: String? = nil,
                                    accessGroup: String? = nil) -> KeychainDescriptor {
        KeychainDescriptor(service: serviceName ?? service(),
                           account: account("startup-token.v1", instanceID: instanceID, launchID: launchID),
                           accessGroup: accessGroup)
    }

    public static func controlToken(instanceID: InstanceID,
                                    launchID: LaunchID,
                                    service serviceName: String? = nil,
                                    accessGroup: String? = nil) -> KeychainDescriptor {
        KeychainDescriptor(service: serviceName ?? service(),
                           account: account("control-token.v1", instanceID: instanceID, launchID: launchID),
                           accessGroup: accessGroup)
    }

    private static func account(_ kind: String, instanceID: InstanceID, launchID: LaunchID) -> String {
        let instance = instanceID.rawValue
        let launch = launchID.rawValue
        return "\(kind)|\(instance.utf8.count):\(instance)|\(launch.utf8.count):\(launch)"
    }
}

public protocol StartupTokenStoring: Sendable {
    func write(_ token: String, instanceID: InstanceID, launchID: LaunchID) async throws
    func read(instanceID: InstanceID, launchID: LaunchID) async throws -> String?
    func delete(instanceID: InstanceID, launchID: LaunchID) async throws
}

/// Stores only the current launch's DSH Web startup token. There is no
/// plaintext fallback and descriptors never contain token material.
public actor StartupTokenKeychainStore: StartupTokenStoring {
    private let keychain: any KeychainStoring
    private let service: String
    private let accessGroup: String?

    public init(keychain: any KeychainStoring,
                service: String = RuntimeKeychainDescriptors.service(),
                accessGroup: String? = nil) {
        self.keychain = keychain
        self.service = service
        self.accessGroup = accessGroup
    }

    public func write(_ token: String, instanceID: InstanceID, launchID: LaunchID) async throws {
        try validate(token)
        let descriptor = RuntimeKeychainDescriptors.startupToken(instanceID: instanceID,
                                                                 launchID: launchID,
                                                                 service: service,
                                                                 accessGroup: accessGroup)
        try await keychain.write(Data(token.utf8), for: descriptor)
    }

    public func read(instanceID: InstanceID, launchID: LaunchID) async throws -> String? {
        let descriptor = RuntimeKeychainDescriptors.startupToken(instanceID: instanceID,
                                                                 launchID: launchID,
                                                                 service: service,
                                                                 accessGroup: accessGroup)
        guard let data = try await keychain.read(descriptor) else { return nil }
        guard let token = String(data: data, encoding: .utf8) else {
            throw keychainError("keychain.startup_token_invalid", "The stored startup token is not valid UTF-8.")
        }
        do {
            try validate(token)
        } catch {
            throw keychainError("keychain.startup_token_invalid", "The stored startup token is invalid.")
        }
        return token
    }

    public func delete(instanceID: InstanceID, launchID: LaunchID) async throws {
        let descriptor = RuntimeKeychainDescriptors.startupToken(instanceID: instanceID,
                                                                 launchID: launchID,
                                                                 service: service,
                                                                 accessGroup: accessGroup)
        try await keychain.delete(descriptor)
    }

    private func validate(_ token: String) throws {
        guard !token.isEmpty, token.count <= 4096,
              token.allSatisfy({ !$0.isWhitespace && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }) else {
            throw keychainError("keychain.startup_token_invalid", "The startup token is empty or malformed.")
        }
    }

    private func keychainError(_ code: String, _ message: String) -> KeychainError {
        KeychainError(code: code,
                      message: message,
                      diagnosticContext: DiagnosticContext(operation: "keychain.startupToken",
                                                            errorCategory: "keychain"),
                      isRetryable: false,
                      userImpact: "The startup token was not persisted or accepted; no plaintext fallback was used.",
                      recoveryActions: [.unlockKeychain, .restartInstance])
    }
}
