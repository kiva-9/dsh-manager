import Foundation
import Testing
@testable import DSHManagerCore

@Suite("Identifiers")
struct IdentifiersTests {
    @Test("Domain IDs retain raw values and string-literal ergonomics")
    func domainIDs() {
        let instanceID: InstanceID = "instance"
        let launchID = LaunchID(rawValue: "launch")
        #expect(instanceID.rawValue == "instance")
        #expect(launchID.description == "launch")
        #expect(Set([instanceID, InstanceID(rawValue: "instance")]).count == 1)
    }

    @Test("Domain IDs encode as stable strings")
    func identifierCodableRoundTrip() throws {
        let id: BackupID = "backup"
        let data = try JSONEncoder().encode(id)
        #expect(String(decoding: data, as: UTF8.self) == "\"backup\"")
        #expect(try JSONDecoder().decode(BackupID.self, from: data) == id)
    }
}
