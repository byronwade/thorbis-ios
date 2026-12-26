import XCTest
@testable import Thorbis

/// The paper block on a customer's estimate: who it is from and for, its dates, and the license line and terms
/// exactly as the server sends them.
final class CustomerPaperTests: XCTestCase {
    private func paper(_ json: String) throws -> CustomerPaper {
        try JSONDecoder().decode(CustomerPaper.self, from: Data(json.utf8))
    }

    func testEveryPartIsReadAsItWasSent() throws {
        let paper = try paper(#"""
        {"reference":"EST-1042-R2","sentOn":"December 26, 2026",
         "business":{"reference":"org","name":"Lone Star Plumbing","address":["12 Elm St","Austin, TX 78701"],
          "contact":[{"label":"Phone","value":"(512) 555-0134"},{"label":"Email","value":"office@example.com"}],
          "licenses":[{"label":"","value":"Texas Master Plumber License M-12345\nRegulated by the TSBPE, 512-555-0199"}]},
         "customer":{"name":"Dana Reyes","address":["9 Oak Ave"],"contact":[],"licenses":[]},
         "decidedOn":"December 27, 2026, 9:05 AM","signedBy":"Dana Reyes",
         "terms":"Payment is due on completion.\n\nWarranty: one year on labor."}
        """#)
        XCTAssertEqual(paper.business?.name, "Lone Star Plumbing")
        XCTAssertEqual(paper.business?.licenseText, "Texas Master Plumber License M-12345\nRegulated by the TSBPE, 512-555-0199")
        XCTAssertEqual(paper.terms, "Payment is due on completion.\n\nWarranty: one year on labor.")
        XCTAssertEqual(paper.forWords("Estimate"), "Estimate for Dana Reyes \u{00B7} 9 Oak Ave")
        XCTAssertEqual(paper.sentWords, "Sent December 26, 2026 \u{00B7} EST-1042-R2")
        XCTAssertEqual(paper.decidedOn, "December 27, 2026, 9:05 AM")
        XCTAssertEqual(paper.signedBy, "Dana Reyes")
    }

    func testAPartThatIsMissingEmptyOrUnreadableIsLeftOut() throws {
        let empty = try paper("{}")
        XCTAssertEqual(empty, CustomerPaper())
        XCTAssertNil(empty.forWords("Estimate"))
        XCTAssertNil(empty.sentWords)

        let odd = try paper(#"{"terms":"  \n ","business":{"name":"Lone Star","licenses":"none","address":7},"customer":"Dana","sentOn":42}"#)
        XCTAssertNil(odd.terms, "Blank terms leave no heading")
        XCTAssertEqual(odd.business, CustomerPaper.Party(name: "Lone Star"))
        XCTAssertNil(odd.business?.licenseText)
        XCTAssertNil(odd.customer)
        XCTAssertNil(odd.sentOn)
    }

    func testALabelStandsBeforeItsValueOnlyWhenThereIsOne() {
        let party = CustomerPaper.Party(name: "Lone Star", licenses: [.init(label: "License", value: "M-12345"), .init(label: "", value: "Bonded")])
        XCTAssertEqual(party.licenseText, "License M-12345\nBonded")
    }

    func testOnlyAPhoneNumberOrAnEmailCanBePressed() {
        XCTAssertEqual(CustomerPaper.Detail(label: "Phone", value: "(512) 555-0134").url?.absoluteString, "tel:5125550134")
        XCTAssertEqual(CustomerPaper.Detail(label: "Phone", value: "+1 512 555 0134").url?.absoluteString, "tel:+15125550134")
        XCTAssertEqual(CustomerPaper.Detail(label: "Email", value: "office@example.com").url?.absoluteString, "mailto:office@example.com")
        XCTAssertNil(CustomerPaper.Detail(label: "Hours", value: "8 to 5").url)
        XCTAssertNil(CustomerPaper.Detail(label: "Website", value: "example.com").url)
        XCTAssertNil(CustomerPaper.Detail(label: "Phone", value: "911").url)
    }
}
