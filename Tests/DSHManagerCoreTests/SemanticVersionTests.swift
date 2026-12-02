import Foundation
import Testing
@testable import DSHManagerCore

@Suite("SemanticVersion")
struct SemanticVersionTests {
    @Test("T05 parses and renders strict semantic versions")
    func parsesStrictVersions() throws {
        let version = try Fixtures.version("v37.4.2-rc.1+build.007")
        #expect(version.major == 37)
        #expect(version.minor == 4)
        #expect(version.patch == 2)
        #expect(version.prerelease == [.text("rc"), .number(1)])
        #expect(version.buildMetadata == ["build", "007"])
        #expect(version.description == "37.4.2-rc.1+build.007")
    }

    @Test("T05 rejects malformed and ambiguous versions")
    func rejectsMalformedVersions() {
        let invalid = [
            "", "1.2", "1.2.3.4", "01.2.3", "1.02.3", "1.2.03", "-1.2.3",
            "1.2.3-", "1.2.3-alpha..1", "1.2.3-01", "1.2.3-alpha_1",
            "1.2.3+", "1.2.3+build..1", "1.2.3+build_1", "1.2.3+a+b",
            "999999999999999999999999999999.0.0"
        ]
        for value in invalid {
            #expect(SemanticVersion(value) == nil, "Expected rejection: \(value)")
        }
    }

    @Test("T05 follows SemVer precedence")
    func followsPrecedence() throws {
        let ordered = try [
            "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta",
            "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0"
        ].map { try Fixtures.version($0) }
        for index in 1..<ordered.count {
            #expect(ordered[index - 1] < ordered[index])
        }
        #expect(try Fixtures.version("2.0.0") > Fixtures.version("1.99.99"))
    }

    @Test("T05 build metadata does not affect precedence or equality")
    func buildMetadataDoesNotAffectPrecedence() throws {
        let left = try Fixtures.version("1.2.3+one")
        let right = try Fixtures.version("1.2.3+two")
        #expect(left == right)
        #expect(left.hashValue == right.hashValue)
        #expect(!(left < right))
        #expect(!(right < left))
        #expect(left.description == "1.2.3+one")
    }

    @Test("T05 evaluates caret ranges at major and zero-major boundaries")
    func caretRanges() throws {
        let satisfies = { try NodeRange.satisfies(version: Fixtures.version($0), range: $1) }
        #expect(try satisfies("37.4.2", "^37.4.0 || ^38.0.0"))
        #expect(try !satisfies("38.0.0", "^37.4.0"))
        #expect(try satisfies("0.2.9", "^0.2.3"))
        #expect(try !satisfies("0.3.0", "^0.2.3"))
        #expect(try satisfies("0.0.3", "^0.0.3"))
        #expect(try !satisfies("0.0.4", "^0.0.3"))
        #expect(try satisfies("0.9.9", "^0"))
        #expect(try !satisfies("1.0.0", "^0"))
    }

    @Test("T05 evaluates tilde, comparator, wildcard, hyphen, and OR ranges")
    func otherRanges() throws {
        let cases: [(String, String, Bool)] = [
            ("37.4.9", "~37.4.0", true), ("37.5.0", "~37.4.0", false),
            ("37.9.9", "~37", true), ("38.0.0", "~37", false),
            ("37.4.2", ">=37.4.0 <38.0.0", true), ("38.0.0", ">=37.4.0 <38.0.0", false),
            ("37.4.2", "37.4.x", true), ("37.5.0", "37.4.*", false),
            ("37.4.2", "37", true), ("38.0.0", "37", false),
            ("37.5.0", "37.4.0 - 37.5.0", true), ("37.5.1", "37.4.0 - 37.5.0", false),
            ("38.1.0", "<38.0.0 || >=38.1.0", true), ("38.0.1", "<38.0.0 || >=38.1.0", false)
        ]
        for (version, range, expected) in cases {
            #expect(try NodeRange.satisfies(version: Fixtures.version(version), range: range) == expected)
        }
    }

    @Test("T05 prereleases require an explicit matching comparator")
    func prereleaseRanges() throws {
        #expect(try NodeRange.satisfies(version: Fixtures.version("1.2.3-beta.2"), range: ">=1.2.3-beta.1 <1.2.3"))
        #expect(try !NodeRange.satisfies(version: Fixtures.version("1.2.4-beta.1"), range: ">=1.2.3-beta.1 <2.0.0"))
        #expect(try !NodeRange.satisfies(version: Fixtures.version("1.2.3-beta.1"), range: "*"))
        #expect(try NodeRange.satisfies(version: Fixtures.version("1.2.3+build.9"), range: "=1.2.3+other"))
    }

    @Test("T05 invalid ranges fail closed")
    func invalidRanges() throws {
        for range in ["", "not-a-range", ">=", "^x", "1.2.3 ||", "1..2"] {
            #expect(try !NodeRange.satisfies(version: Fixtures.version("1.2.3"), range: range))
        }
    }
}
