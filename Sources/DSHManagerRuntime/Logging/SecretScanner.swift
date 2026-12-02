import Foundation
import DSHManagerStorage

public struct SecretScannerFinding: Sendable, Hashable, Codable {
    public let ruleID: String
    public let count: Int

    public init(ruleID: String, count: Int) {
        self.ruleID = ruleID
        self.count = count
    }
}

/// Detects registered canaries and common secret encodings without retaining match values.
public struct SecretScanner: Sendable {
    private let redactor: SecretRedactor
    private let canaries: CanaryStorage

    public init(redactor: SecretRedactor = SecretRedactor()) {
        self.redactor = redactor
        self.canaries = CanaryStorage()
    }

    public func registerSecret(_ secret: String) {
        redactor.registerSecret(secret)
        canaries.register(secret)
    }

    public func redact(_ text: String) -> String {
        redactor.redact(text)
    }

    public func redactMetadata(_ metadata: [String: String]) -> [String: String] {
        redactor.redactMetadata(metadata)
    }

    public func scan(_ text: String) -> [SecretScannerFinding] {
        var counts: [String: Int] = [:]
        for finding in redactor.scan(text) { counts[finding.ruleID] = finding.count }
        for variant in canaries.variants() where !variant.isEmpty {
            let count = text.components(separatedBy: variant).count - 1
            if count > 0 { counts["registered_secret"] = (counts["registered_secret"] ?? 0) + count }
        }
        return counts.keys.sorted().map { SecretScannerFinding(ruleID: $0, count: counts[$0]!) }
    }

    public func assertNoSecrets(_ text: String) throws {
        let findings = scan(text)
        guard findings.isEmpty else { throw SecretScannerError(findings: findings) }
    }
}

public struct SecretScannerError: Error, Sendable, LocalizedError {
    public let findings: [SecretScannerFinding]

    public init(findings: [SecretScannerFinding]) {
        self.findings = findings
    }

    public var errorDescription: String? {
        "Export refused because the secret scanner detected \(findings.count) secret pattern(s)."
    }
}

private final class CanaryStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func register(_ secret: String) {
        guard !secret.isEmpty else { return }
        var variants = [secret]
        if let encoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            variants.append(encoded)
        }
        if let encoded = secret.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "-._~")) {
            variants.append(encoded)
        }
        let data = Data(secret.utf8)
        variants.append(data.base64EncodedString())
        let urlSafe = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        variants.append(urlSafe)
        lock.lock()
        defer { lock.unlock() }
        for variant in variants where !variant.isEmpty && !values.contains(variant) {
            values.append(variant)
        }
    }

    func variants() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
