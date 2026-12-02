import Foundation
import Testing
@testable import DSHManagerCore

@Test("Exact registry metadata preserves the release and its source")
func registryRoundTrip() throws {
    let release = try Fixtures.candidate()
    let encoded = try JSONEncoder().encode(release)
    #expect(try JSONDecoder().decode(RegistryCandidate.self, from: encoded) == release)
}
