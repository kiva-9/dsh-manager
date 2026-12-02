import Foundation
import Testing
@testable import DSHManagerCore

@Suite("Identifiers")
struct IdentifiersTests {
    @Test("Domain IDs retain raw values and string-literal ergonomics")
    func domainIDs() {
        let instanceID: InstanceID = "instance"
        let activationID = ActivationID(rawValue: "activation")
        #expect(instanceID.rawValue == "instance")
        #expect(activationID.description == "activation")
        #expect(Set([instanceID, InstanceID(rawValue: "instance")]).count == 1)
    }

    @Test("Domain IDs encode as stable strings")
    func identifierCodableRoundTrip() throws {
        let id: UpdateTransactionID = "transaction"
        let data = try JSONEncoder().encode(id)
        #expect(String(decoding: data, as: UTF8.self) == "\"transaction\"")
        #expect(try JSONDecoder().decode(UpdateTransactionID.self, from: data) == id)
    }
}
