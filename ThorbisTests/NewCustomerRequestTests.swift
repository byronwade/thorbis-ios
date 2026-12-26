import XCTest
@testable import Thorbis

final class NewCustomerRequestTests: XCTestCase {
    func testIntakeEncodesOnlyFilledFieldsForTheStrictServerSchema() throws {
        let minimal = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(NewCustomerRequest(name: "Ray Osei"))) as? [String: String])
        XCTAssertEqual(minimal, ["name": "Ray Osei"])

        let full = NewCustomerRequest(name: "Danielle Marlowe", phone: "(555) 014-2276", email: "d@example.com",
                                      address: "412 Birchwood Ln", accountType: "residential", preferredContact: "sms")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: String])
        XCTAssertEqual(Set(json.keys), ["name", "phone", "email", "address", "accountType", "preferredContact"])
        XCTAssertEqual(json["preferredContact"], "sms")
    }

    func testABusinessSendsWhatWasAgreed() throws {
        var request = NewCustomerRequest(name: "Blue Ridge Diner", accountType: "commercial")
        request.industry = "Restaurant"
        request.billingTerms = "net_30"
        request.taxExempt = true
        request.taxExemptId = "EX-4471"
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["name", "accountType", "industry", "billingTerms", "taxExempt", "taxExemptId"])
        XCTAssertEqual(json["billingTerms"] as? String, "net_30")
        XCTAssertEqual(json["taxExempt"] as? Bool, true)
    }
}
