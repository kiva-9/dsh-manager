import Foundation
import Security
import DSHManagerCore

public struct KeychainBackendFailure: Error, Sendable {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }
}

public protocol KeychainBackend: Sendable {
    func read(_ descriptor: KeychainDescriptor) throws -> Data?
    func write(_ data: Data, for descriptor: KeychainDescriptor) throws
    func delete(_ descriptor: KeychainDescriptor) throws
}

public actor KeychainStore: KeychainStoring {
    private let backend: any KeychainBackend
    private let queue = DispatchQueue(label: "com.dshmanager.platform.keychain", qos: .utility)

    public init(backend: any KeychainBackend = SecurityKeychainBackend()) {
        self.backend = backend
    }

    public func read(_ descriptor: KeychainDescriptor) async throws -> Data? {
        try await perform(operation: "read") {
            try self.backend.read(descriptor)
        }
    }

    public func write(_ data: Data, for descriptor: KeychainDescriptor) async throws {
        try await perform(operation: "write") {
            try self.backend.write(data, for: descriptor)
        }
    }

    public func delete(_ descriptor: KeychainDescriptor) async throws {
        try await perform(operation: "delete") {
            try self.backend.delete(descriptor)
        }
    }

    private func perform<T: Sendable>(
        operation: String,
        _ body: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            queue.async {
                do {
                    continuation.resume(returning: try body())
                } catch {
                    continuation.resume(throwing: Self.map(error, operation: operation))
                }
            }
        }
    }

    private static func map(_ error: any Error, operation: String) -> KeychainError {
        let status = (error as? KeychainBackendFailure)?.status
        let accessDenied = status == errSecInteractionNotAllowed
            || status == errSecAuthFailed
            || status == errSecMissingEntitlement
        let code = accessDenied ? "keychain.access_denied" : "keychain.\(operation)_failed"
        let technical = status.map { "osstatus=\($0)" } ?? "error_type=\(String(describing: type(of: error)))"
        return KeychainError(
            code: code,
            message: accessDenied ? "Keychain access was denied." : "The Keychain operation failed.",
            diagnosticContext: DiagnosticContext(
                operation: "keychain.\(operation)",
                errorCategory: accessDenied ? "access_denied" : "keychain",
                underlyingErrorDescription: technical
            ),
            isRetryable: !accessDenied,
            userImpact: "The secret was not read or written, and no plaintext fallback was used.",
            recoveryActions: accessDenied ? [.unlockKeychain] : [.retry]
        )
    }
}

public struct SecurityKeychainBackend: KeychainBackend {
    private let useDataProtectionKeychain: Bool

    public init() {
        // Data Protection requires a signed access group. Source-built and ad-hoc
        // apps use the current user's login Keychain and its application ACL.
        guard let task = SecTaskCreateFromSelf(nil) else {
            useDataProtectionKeychain = false
            return
        }
        let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String]
        let appID = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String
        useDataProtectionKeychain = groups?.isEmpty == false || appID?.isEmpty == false
    }

    public init(useDataProtectionKeychain: Bool) {
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    public func read(_ descriptor: KeychainDescriptor) throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(
            KeychainQueryFactory.readQuery(
                for: descriptor,
                useDataProtectionKeychain: useDataProtectionKeychain
            ) as CFDictionary,
            &result
        )
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainBackendFailure(status: status) }
        guard let data = result as? Data else {
            throw KeychainBackendFailure(status: errSecDecode)
        }
        return data
    }

    public func write(_ data: Data, for descriptor: KeychainDescriptor) throws {
        var addQuery = KeychainQueryFactory.addQuery(
            for: descriptor,
            useDataProtectionKeychain: useDataProtectionKeychain
        )
        addQuery[kSecValueData as String] = data
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess { return }
        guard status == errSecDuplicateItem else {
            throw KeychainBackendFailure(status: status)
        }

        let updateStatus = SecItemUpdate(
            KeychainQueryFactory.identityQuery(
                for: descriptor,
                useDataProtectionKeychain: useDataProtectionKeychain
            ) as CFDictionary,
            KeychainQueryFactory.updateAttributes(
                data: data,
                useDataProtectionKeychain: useDataProtectionKeychain
            ) as CFDictionary
        )
        guard updateStatus == errSecSuccess else {
            throw KeychainBackendFailure(status: updateStatus)
        }
    }

    public func delete(_ descriptor: KeychainDescriptor) throws {
        let status = SecItemDelete(
            KeychainQueryFactory.identityQuery(
                for: descriptor,
                useDataProtectionKeychain: useDataProtectionKeychain
            ) as CFDictionary
        )
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess else {
            throw KeychainBackendFailure(status: status)
        }
    }
}

enum KeychainQueryFactory {
    static func identityQuery(
        for descriptor: KeychainDescriptor,
        useDataProtectionKeychain: Bool = false
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: descriptor.service,
            kSecAttrAccount as String: descriptor.account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any
        }
        if let accessGroup = descriptor.accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    static func readQuery(
        for descriptor: KeychainDescriptor,
        useDataProtectionKeychain: Bool = false
    ) -> [String: Any] {
        var query = identityQuery(
            for: descriptor,
            useDataProtectionKeychain: useDataProtectionKeychain
        )
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    static func addQuery(
        for descriptor: KeychainDescriptor,
        useDataProtectionKeychain: Bool = false
    ) -> [String: Any] {
        var query = writeAttributes(useDataProtectionKeychain: useDataProtectionKeychain)
        query.merge(identityQuery(
            for: descriptor,
            useDataProtectionKeychain: useDataProtectionKeychain
        )) { _, new in new }
        return query
    }

    static func updateAttributes(
        data: Data,
        useDataProtectionKeychain: Bool = false
    ) -> [String: Any] {
        var attributes = writeAttributes(useDataProtectionKeychain: useDataProtectionKeychain)
        attributes[kSecValueData as String] = data
        return attributes
    }

    private static func writeAttributes(useDataProtectionKeychain: Bool) -> [String: Any] {
        // SecItemAdd gives generic-password items an ACL for the creating signed app.
        // Do not synthesize a shared ACL; an access group is only used when explicitly configured.
        var attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        if useDataProtectionKeychain {
            attributes[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any
        }
        return attributes
    }
}
