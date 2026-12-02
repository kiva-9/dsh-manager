import Foundation

public struct SemanticVersion: Sendable, Codable, Hashable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [PrereleaseIdentifier]
    public let buildMetadata: [String]

    public enum PrereleaseIdentifier: Sendable, Codable, Hashable, Comparable, CustomStringConvertible {
        case number(Int)
        case text(String)

        public var description: String {
            switch self {
            case .number(let value): return String(value)
            case .text(let value): return value
            }
        }
    }

    public init(major: Int, minor: Int, patch: Int, prerelease: [PrereleaseIdentifier] = [], buildMetadata: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
        self.buildMetadata = buildMetadata
    }

    public init?(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") { value.removeFirst() }
        guard !value.isEmpty, !value.contains(where: { $0.isWhitespace }) else { return nil }

        let buildParts = value.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        guard buildParts.count <= 2 else { return nil }
        let metadata: [String]
        if buildParts.count == 2 {
            metadata = Self.parseIdentifiers(String(buildParts[1]), numericLeadingZerosAllowed: true)
            guard buildParts[1].split(separator: ".", omittingEmptySubsequences: false).count == metadata.count else { return nil }
        } else {
            metadata = []
        }

        let coreAndPre = String(buildParts[0])
        let prereleaseParts: [String]
        let core: String
        if let dash = coreAndPre.firstIndex(of: "-") {
            core = String(coreAndPre[..<dash])
            let rawPrerelease = String(coreAndPre[coreAndPre.index(after: dash)...])
            prereleaseParts = rawPrerelease.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let parsed = Self.parseIdentifiers(rawPrerelease, numericLeadingZerosAllowed: false)
            guard parsed.count == prereleaseParts.count else { return nil }
        } else {
            core = coreAndPre
            prereleaseParts = []
        }

        let coreParts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 3 else { return nil }
        let numbers = coreParts.map { String($0) }
        guard numbers.allSatisfy(Self.isValidNumericCore) else { return nil }
        guard let major = Int(numbers[0]), let minor = Int(numbers[1]), let patch = Int(numbers[2]) else { return nil }

        var prerelease: [PrereleaseIdentifier] = []
        for part in prereleaseParts {
            if part.allSatisfy(\.isNumber) {
                guard Self.isValidNumericIdentifier(part), let value = Int(part) else { return nil }
                prerelease.append(.number(value))
            } else {
                prerelease.append(.text(part))
            }
        }
        self.init(major: major, minor: minor, patch: patch, prerelease: prerelease, buildMetadata: metadata)
    }

    private static func parseIdentifiers(_ value: String, numericLeadingZerosAllowed: Bool) -> [String] {
        guard !value.isEmpty else { return [] }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return [] }
        if !numericLeadingZerosAllowed {
            guard parts.allSatisfy({ !$0.allSatisfy(\.isNumber) || Self.isValidNumericIdentifier($0) }) else { return [] }
        }
        return parts
    }

    static func isValidNumericCore(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy(\.isNumber) && (value == "0" || value.first != "0")
    }

    private static func isValidNumericIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy(\.isNumber) && (value == "0" || value.first != "0")
    }

    public var description: String {
        var value = "\(major).\(minor).\(patch)"
        if !prerelease.isEmpty { value += "-" + prerelease.map(\.description).joined(separator: ".") }
        if !buildMetadata.isEmpty { value += "+" + buildMetadata.joined(separator: ".") }
        return value
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        lhs.major == rhs.major && lhs.minor == rhs.minor && lhs.patch == rhs.patch && lhs.prerelease == rhs.prerelease
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
        hasher.combine(prerelease)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty { return !lhs.prerelease.isEmpty }
        for (left, right) in zip(lhs.prerelease, rhs.prerelease) {
            if left == right { continue }
            switch (left, right) {
            case (.number(let a), .number(let b)): return a < b
            case (.number, .text): return true
            case (.text, .number): return false
            case (.text(let a), .text(let b)): return a < b
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

public enum NodeRange {
    private struct PartialVersion {
        let major: Int?
        let minor: Int?
        let patch: Int?
        let prerelease: [SemanticVersion.PrereleaseIdentifier]
        let componentCount: Int

        var lower: SemanticVersion {
            SemanticVersion(major: major ?? 0, minor: minor ?? 0, patch: patch ?? 0, prerelease: prerelease)
        }

        var isFull: Bool { major != nil && minor != nil && patch != nil }

        var upperExclusive: SemanticVersion? {
            if major == nil { return nil }
            if minor == nil || componentCount == 1 { return SemanticVersion(major: major! + 1, minor: 0, patch: 0) }
            if patch == nil || componentCount == 2 { return SemanticVersion(major: major!, minor: minor! + 1, patch: 0) }
            return nil
        }

        init?(_ text: String) {
            var value = text
            if value.hasPrefix("v") || value.hasPrefix("V") { value.removeFirst() }
            guard !value.isEmpty, !value.contains(where: { $0.isWhitespace }) else { return nil }
            let buildParts = value.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
            guard buildParts.count <= 2 else { return nil }
            if buildParts.count == 2 {
                guard SemanticVersion(value) != nil else { return nil }
            }
            let coreAndPre = String(buildParts[0])
            var prerelease: [SemanticVersion.PrereleaseIdentifier] = []
            let core: String
            if let dash = coreAndPre.firstIndex(of: "-") {
                core = String(coreAndPre[..<dash])
                let raw = String(coreAndPre[coreAndPre.index(after: dash)...])
                guard let parsed = SemanticVersion("0.0.0-" + raw) else { return nil }
                prerelease = parsed.prerelease
            } else {
                core = coreAndPre
            }
            let parts = core.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard (1...3).contains(parts.count) else { return nil }
            var numbers: [Int?] = []
            var sawWildcard = false
            for part in parts {
                if part == "x" || part == "X" || part == "*" {
                    sawWildcard = true
                    numbers.append(nil)
                } else {
                    guard !sawWildcard, SemanticVersion.isValidNumericCore(part), let number = Int(part) else { return nil }
                    numbers.append(number)
                }
            }
            while numbers.count < 3 { numbers.append(sawWildcard ? nil : 0) }
            if prerelease.isEmpty == false, numbers.contains(where: { $0 == nil }) { return nil }
            self.major = numbers[0]
            self.minor = numbers[1]
            self.patch = numbers[2]
            self.prerelease = prerelease
            self.componentCount = parts.count
        }
    }

    private struct Comparator {
        let operation: Operation
        let version: SemanticVersion

        enum Operation { case equal, less, lessEqual, greater, greaterEqual }

        func matches(_ version: SemanticVersion) -> Bool {
            switch operation {
            case .equal: return version == self.version
            case .less: return version < self.version
            case .lessEqual: return version <= self.version
            case .greater: return version > self.version
            case .greaterEqual: return version >= self.version
            }
        }
    }

    public static func satisfies(version: SemanticVersion, range: String) -> Bool {
        let normalized = range.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        let branches = normalized.components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard branches.allSatisfy({ !$0.isEmpty }) else { return false }
        return branches.contains { satisfiesBranch(version: version, branch: $0) }
    }

    private static func satisfiesBranch(version: SemanticVersion, branch: String) -> Bool {
        guard !branch.isEmpty else { return false }
        if branch == "*" || branch == "x" || branch == "X" || branch == "latest" {
            return !version.isPrerelease
        }
        let tokens = branch.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.count == 3 && tokens[1] == "-" {
            guard let lower = PartialVersion(tokens[0]), let upper = PartialVersion(tokens[2]) else { return false }
            var comparators = [Comparator(operation: .greaterEqual, version: lower.lower)]
            if upper.isFull {
                comparators.append(Comparator(operation: .lessEqual, version: upper.lower))
            } else if let upperExclusive = upper.upperExclusive {
                comparators.append(Comparator(operation: .less, version: upperExclusive))
            }
            return matches(version, comparators: comparators)
        }

        var atoms: [String] = []
        var index = 0
        while index < tokens.count {
            if [">=", "<=", ">", "<", "=", "^", "~"].contains(tokens[index]) {
                guard index + 1 < tokens.count else { return false }
                atoms.append(tokens[index] + tokens[index + 1])
                index += 2
            } else {
                atoms.append(tokens[index])
                index += 1
            }
        }
        guard !atoms.isEmpty else { return false }
        var comparators: [Comparator] = []
        for atom in atoms {
            guard let parsed = parseComparators(for: atom) else { return false }
            comparators.append(contentsOf: parsed)
        }
        return matches(version, comparators: comparators)
    }

    private static func parseComparators(for atom: String) -> [Comparator]? {
        if atom == "*" || atom == "x" || atom == "X" { return [] }
        if atom.hasPrefix("^") {
            guard let lower = PartialVersion(String(atom.dropFirst())), lower.major != nil else { return nil }
            let upper = caretUpper(lower)
            return [Comparator(operation: .greaterEqual, version: lower.lower), Comparator(operation: .less, version: upper)]
        }
        if atom.hasPrefix("~") {
            guard let lower = PartialVersion(String(atom.dropFirst())), lower.major != nil else { return nil }
            let upper: SemanticVersion
            if lower.componentCount == 1 || lower.minor == nil {
                upper = SemanticVersion(major: lower.major! + 1, minor: 0, patch: 0)
            } else {
                upper = SemanticVersion(major: lower.major!, minor: lower.minor! + 1, patch: 0)
            }
            return [Comparator(operation: .greaterEqual, version: lower.lower), Comparator(operation: .less, version: upper)]
        }
        let operators = [">=", "<=", ">", "<", "="]
        if let operation = operators.first(where: { atom.hasPrefix($0) }) {
            guard let partial = PartialVersion(String(atom.dropFirst(operation.count))) else { return nil }
            switch operation {
            case ">=": return [Comparator(operation: .greaterEqual, version: partial.lower)]
            case ">":
                if let upper = partial.upperExclusive { return [Comparator(operation: .greaterEqual, version: upper)] }
                return [Comparator(operation: .greater, version: partial.lower)]
            case "<=":
                if let upper = partial.upperExclusive { return [Comparator(operation: .less, version: upper)] }
                return [Comparator(operation: .lessEqual, version: partial.lower)]
            case "<": return [Comparator(operation: .less, version: partial.lower)]
            default:
                if let upper = partial.upperExclusive {
                    return [Comparator(operation: .greaterEqual, version: partial.lower), Comparator(operation: .less, version: upper)]
                }
                return [Comparator(operation: .equal, version: partial.lower)]
            }
        }
        guard let partial = PartialVersion(atom) else { return nil }
        if let upper = partial.upperExclusive {
            return [Comparator(operation: .greaterEqual, version: partial.lower), Comparator(operation: .less, version: upper)]
        }
        return [Comparator(operation: .equal, version: partial.lower)]
    }

    private static func caretUpper(_ lower: PartialVersion) -> SemanticVersion {
        if lower.major! > 0 || lower.componentCount == 1 { return SemanticVersion(major: lower.major! + 1, minor: 0, patch: 0) }
        if lower.minor == nil { return SemanticVersion(major: lower.major! + 1, minor: 0, patch: 0) }
        if lower.minor! > 0 { return SemanticVersion(major: 0, minor: lower.minor! + 1, patch: 0) }
        if lower.componentCount >= 3 { return SemanticVersion(major: 0, minor: 0, patch: lower.patch! + 1) }
        return SemanticVersion(major: 0, minor: lower.minor! + 1, patch: 0)
    }

    private static func matches(_ version: SemanticVersion, comparators: [Comparator]) -> Bool {
        guard comparators.allSatisfy({ $0.matches(version) }) else { return false }
        if version.isPrerelease {
            return comparators.contains {
                $0.version.isPrerelease && $0.version.major == version.major && $0.version.minor == version.minor && $0.version.patch == version.patch
            }
        }
        return true
    }
}
