import XCTest
@testable import Thorbis

final class RecordLinkTests: XCTestCase {
    private let id = "11111111-1111-4111-8111-111111111111"

    func testCustomEstimateAndInvoiceLinksRoundTrip() throws {
        for record in [RecordLink.customer(id), .estimate(id), .invoice(id)] {
            XCTAssertEqual(RecordLink(url: try XCTUnwrap(record.url)), record)
        }
    }

    func testLinksInCapitalsNameTheServersSpelling() throws {
        // The screens match ids as text in the server's spelling, which is lower case; an id with
        // letters shows the difference, one of digits alone does not.
        let upper = "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D", lower = upper.lowercased()
        XCTAssertEqual(RecordLink(url: try XCTUnwrap(URL(string: "thorbis://customer/\(upper)"))), .customer(lower))
        XCTAssertEqual(RecordLink(url: try XCTUnwrap(URL(string: "thorbis://estimate/\(upper)"))), .estimate(lower))
        XCTAssertEqual(RecordLink(url: try XCTUnwrap(URL(string: "thorbis://invoice/\(upper)"))), .invoice(lower))
        XCTAssertEqual(RecordLink(url: try XCTUnwrap(URL(string: "thorbis://invoice/\(lower)"))), .invoice(lower))
    }

    func testOnlyThorbisSchemeAndRealIdsOpen() throws {
        XCTAssertNil(RecordLink(url: try XCTUnwrap(URL(string: "https://customer/\(id)"))))
        XCTAssertNil(RecordLink(url: try XCTUnwrap(URL(string: "thorbis://customer/not-an-id"))))
        XCTAssertNil(RecordLink(url: try XCTUnwrap(URL(string: "thorbis://payout/\(id)"))))
        XCTAssertNil(RecordLink(url: try XCTUnwrap(URL(string: "thorbis://job/\(id)"))), "jobs stay with JobActivityLink")
    }

    func testPushPayloadNamesOneRecord() {
        XCTAssertEqual(RecordLink(push: ["invoiceId": id]), .invoice(id))
        XCTAssertEqual(RecordLink(push: ["estimateId": id]), .estimate(id))
        XCTAssertNil(RecordLink(push: ["invoiceId": "x"]))
        XCTAssertNil(RecordLink(push: [:]))
    }
}
