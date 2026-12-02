import Foundation

public struct SecretScanFinding: Sendable, Hashable {
    public let ruleID: String
    public let count: Int
}

public struct SecretScanError: Error, Sendable {
    public let findings: [SecretScanFinding]
}

public struct SecretRedactor: Sendable {
    public static let currentVersion = 1
    public static let placeholder = "[REDACTED]"

    private let storage: SecretStorage

    public init() {
        self.storage = SecretStorage()
    }

    public func registerSecret(_ secret: String) {
        guard !secret.isEmpty else { return }
        storage.register(secret)
    }

    public func redact(_ text: String) -> String {
        var output = storage.replaceRegistered(in: text)
        output = replace(output, rule: "private_key", pattern: "-----BEGIN [^-]*PRIVATE KEY-----[\\s\\S]*?-----END [^-]*PRIVATE KEY-----", template: "[REDACTED_PRIVATE_KEY]")
        output = replace(output, rule: "url_userinfo", pattern: "(https?://)(?!\\[REDACTED\\]@)[^/@\\s]+@", template: "$1[REDACTED]@")
        output = replace(output, rule: "cookie_header", pattern: "(?i)(set-cookie|cookie)(\\s*[:=]\\s*)(?!\\[REDACTED)[^\\r\\n\"]+", template: "$1$2[REDACTED]")
        output = replace(output, rule: "authorization_header", pattern: "(?i)(authorization|proxy-authorization)(\\s*[:=]\\s*)(?!\\[REDACTED)[^\\r\\n\"]+", template: "$1$2[REDACTED]")
        output = replace(output,
                         rule: "url_query_secret",
                         pattern: "(?i)([?&](?:access_token|refresh_token|id_token|token|api[_-]?key|apikey|key|secret|password|passwd|pwd|code|grant|auth)=)(?!\\[REDACTED)[^&\\s#\"]+",
                         template: "$1[REDACTED]")
        output = replace(output,
                         rule: "key_value_secret",
                         pattern: "(?i)(x-api-key|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|password|passwd|secret|grant|token)(\\s*[:=]\\s*)(?:bearer\\s+|basic\\s+)?(?!\\[REDACTED)[^\\s,;\"\\\\]+",
                         template: "$1$2[REDACTED]")
        output = replace(output,
                         rule: "json_secret",
                         pattern: "(?i)(\"(?:token|access_token|refresh_token|id_token|api[_-]?key|apikey|password|passwd|secret|client_secret|authorization|cookie|grant|private_key)\"\\s*:\\s*)\"(?:\\\\.|[^\"\\\\])*\"",
                         template: "$1\"[REDACTED]\"")
        output = replace(output, rule: "jwt", pattern: "\\beyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\b", template: "[REDACTED_JWT]")
        output = replace(output, rule: "provider_token", pattern: "\\b(?:sk|pk|rk|gho|ghp|github_pat|xox[baprs])[-_][A-Za-z0-9_-]{12,}\\b", template: "[REDACTED_TOKEN]")
        output = replace(output, rule: "aws_access_key", pattern: "\\bAKIA[0-9A-Z]{16}\\b", template: "[REDACTED_AWS_KEY]")
        output = replace(output, rule: "google_api_key", pattern: "\\bAIza[0-9A-Za-z_-]{35}\\b", template: "[REDACTED_API_KEY]")
        output = replace(output, rule: "npm_token", pattern: "\\bnpm_[A-Za-z0-9]{36}\\b", template: "[REDACTED_NPM_TOKEN]")
        output = redactHighEntropy(output)
        if let json = redactJSON(output) { output = json }
        return output
    }

    public func redactMetadata(_ metadata: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in metadata {
            result[key] = SecretRedactor.isSensitiveKey(key) ? SecretRedactor.placeholder : redact(value)
        }
        return result
    }

    public func scan(_ text: String) -> [SecretScanFinding] {
        var counts: [String: Int] = [:]
        for variant in storage.variants() where !variant.isEmpty {
            let count = text.components(separatedBy: variant).count - 1
            if count > 0 { counts["registered_secret"] = (counts["registered_secret"] ?? 0) + count }
        }
        let rules: [(String, String)] = [
            ("private_key", "-----BEGIN [^-]*PRIVATE KEY-----[\\s\\S]*?-----END [^-]*PRIVATE KEY-----"),
            ("url_userinfo", "(https?://)(?!\\[REDACTED\\]@)[^/@\\s]+@"),
            ("cookie_header", "(?i)(set-cookie|cookie)(\\s*[:=]\\s*)(?!\\[REDACTED)[^\\r\\n\"]+"),
            ("authorization_header", "(?i)(authorization|proxy-authorization)(\\s*[:=]\\s*)(?!\\[REDACTED)[^\\r\\n\"]+"),
            ("url_query_secret", "(?i)([?&](?:access_token|refresh_token|id_token|token|api[_-]?key|apikey|key|secret|password|passwd|pwd|code|grant|auth)=)(?!\\[REDACTED)[^&\\s#\"]+"),
            ("key_value_secret", "(?i)(x-api-key|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|password|passwd|secret|grant|token)(\\s*[:=]\\s*)(?:bearer\\s+|basic\\s+)?(?!\\[REDACTED)[^\\s,;\"\\\\]+"),
            ("json_secret", "(?i)(\"(?:token|access_token|refresh_token|id_token|api[_-]?key|apikey|password|passwd|secret|client_secret|authorization|cookie|grant|private_key)\"\\s*:\\s*)\"(?:\\\\.|[^\"\\\\])*\""),
            ("jwt", "\\beyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\b"),
            ("provider_token", "\\b(?:sk|pk|rk|gho|ghp|github_pat|xox[baprs])[-_][A-Za-z0-9_-]{12,}\\b"),
            ("aws_access_key", "\\bAKIA[0-9A-Z]{16}\\b"),
            ("google_api_key", "\\bAIza[0-9A-Za-z_-]{35}\\b"),
            ("npm_token", "\\bnpm_[A-Za-z0-9]{36}\\b")
        ]
        for (ruleID, pattern) in rules {
            let matches = regex(pattern).matches(in: text, range: NSRange(text.startIndex..., in: text))
            let count = matches.filter { match in
                guard let range = Range(match.range, in: text) else { return false }
                return !isPlaceholderOnly(String(text[range]))
            }.count
            if count > 0 { counts[ruleID] = count }
        }
        for match in regex("\\b(?=[A-Za-z0-9+/_-]{24,}={0,2}\\b)(?=[A-Za-z0-9+/_-]*[A-Za-z])(?=[A-Za-z0-9+/_-]*[0-9])[A-Za-z0-9+/_-]{24,}={0,2}\\b")
            .matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let value = String(text[range])
            if isPreservedIdentifier(value) { continue }
            counts["high_entropy"] = (counts["high_entropy"] ?? 0) + 1
        }
        return counts.keys.sorted().map { SecretScanFinding(ruleID: $0, count: counts[$0]!) }
    }

    public func assertNoSecrets(_ text: String) throws {
        let findings = scan(text)
        guard findings.isEmpty else { throw SecretScanError(findings: findings) }
    }

    static func isSensitiveKey(_ key: String) -> Bool {
        let normalized = key.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: "_", with: "")
        return ["token", "accesstoken", "refreshtoken", "idtoken", "cookie", "setcookie", "authorization",
                "proxyauthorization", "apikey", "xapikey", "password", "passwd", "secret", "clientsecret",
                "grant", "credential", "credentials", "privatekey"].contains(normalized)
    }

    private func replace(_ text: String, rule: String, pattern: String, template: String) -> String {
        regex(pattern).stringByReplacingMatches(in: text,
                                                 range: NSRange(text.startIndex..., in: text),
                                                 withTemplate: template)
    }

    private func redactHighEntropy(_ text: String) -> String {
        let expression = regex("\\b(?=[A-Za-z0-9+/_-]{24,}={0,2}\\b)(?=[A-Za-z0-9+/_-]*[A-Za-z])(?=[A-Za-z0-9+/_-]*[0-9])[A-Za-z0-9+/_-]{24,}={0,2}\\b")
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
        let output = NSMutableString(string: text)
        for match in matches {
            let value = output.substring(with: match.range)
            if isPreservedIdentifier(value) { continue }
            output.replaceCharacters(in: match.range, with: SecretRedactor.placeholder)
        }
        return output as String
    }

    private func redactJSON(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "{" || first == "[",
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        let redacted = redactJSONValue(object)
        guard let output = try? JSONSerialization.data(withJSONObject: redacted, options: [.sortedKeys]) else { return nil }
        return String(decoding: output, as: UTF8.self)
    }

    private func redactJSONValue(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, child) in dictionary {
                if SecretRedactor.isSensitiveKey(key) {
                    result[key] = SecretRedactor.placeholder
                } else if let string = child as? String {
                    result[key] = redact(string)
                } else {
                    result[key] = redactJSONValue(child)
                }
            }
            return result
        }
        if let array = value as? [Any] { return array.map { redactJSONValue($0) } }
        if let string = value as? String { return redact(string) }
        return value
    }

    private func isPlaceholderOnly(_ value: String) -> Bool {
        guard let placeholderRange = value.range(of: SecretRedactor.placeholder) else { return false }
        let suffix = value[placeholderRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return suffix.isEmpty
    }

    private func isPreservedIdentifier(_ value: String) -> Bool {
        if value.range(of: "^[0-9a-fA-F]{40}$|^[0-9a-fA-F]{64}$|^[0-9a-fA-F]{128}$", options: .regularExpression) != nil { return true }
        if value.range(of: "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return false
    }

    private func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [])
    }
}

private final class SecretStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String] = []

    func register(_ secret: String) {
        var variants = [secret]
        if let encoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { variants.append(encoded) }
        if let lowerEncoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics)?.lowercased() { variants.append(lowerEncoded) }
        variants.append(Data(secret.utf8).base64EncodedString())
        lock.lock()
        defer { lock.unlock() }
        for variant in variants where !variant.isEmpty && !secrets.contains(variant) { secrets.append(variant) }
    }

    func variants() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return secrets
    }

    func replaceRegistered(in text: String) -> String {
        lock.lock()
        let values = secrets
        lock.unlock()
        var output = text
        for value in values.sorted(by: { $0.count > $1.count }) {
            output = output.replacingOccurrences(of: value, with: SecretRedactor.placeholder)
        }
        return output
    }
}
