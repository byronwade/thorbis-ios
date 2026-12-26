import XCTest
@testable import Thorbis

final class RelatedRecordsTests: XCTestCase {
    private let first = "00000000-0000-4000-8000-000000000001"
    private let second = "00000000-0000-4000-8000-000000000002"

    private func value(_ filter: String?) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(filter).utf8)) as? [String: Any]
        return try XCTUnwrap(object?["root"] as? [String: Any])
    }

    func testOneRecordIsAskedForByNameAndSeveralAsAList() throws {
        let one = try value(APIClient.relationFilter("jobs.estimate_id", ids: [first]))
        XCTAssertEqual(one["field"] as? String, "jobs.estimate_id")
        XCTAssertEqual(one["operator"] as? String, "is")
        XCTAssertEqual(one["value"] as? String, first)
        let several = try value(APIClient.relationFilter("payments.invoice_id", ids: [second, first, first]))
        XCTAssertEqual(several["operator"] as? String, "is_any_of")
        XCTAssertEqual(several["value"] as? [String], [first, second], "Each record once")
    }

    func testOnlyRecordIDsAreEverSent() throws {
        XCTAssertNil(APIClient.relationFilter("jobs.estimate_id", ids: []))
        XCTAssertNil(APIClient.relationFilter("jobs.estimate_id", ids: ["\"},{\""]))
        let mixed = try value(APIClient.relationFilter("jobs.estimate_id", ids: ["not an id", first]))
        XCTAssertEqual(mixed["value"] as? String, first)
    }

    func testAnApprovedEstimateReadsWhoSignedAndWhatTheyChose() throws {
        let receipt = #"{"id":"r1","estimateId":"e1","revisionNumber":2,"optionId":"o2","optionTitle":"Heat pump","signerName":"Danielle Marlowe","acceptedAt":"2026-12-20T17:00:00.000Z","totalAmount":940000,"currency":"USD"}"#
        let read = try JSONDecoder().decode(JobEstimateAccepted.self, from: Data(receipt.utf8))
        XCTAssertEqual(read.signerName, "Danielle Marlowe")
        XCTAssertEqual(read.optionId, "o2")
        XCTAssertEqual(read.optionTitle, "Heat pump")
        // An older answer without them still gives the amount.
        let bare = #"{"estimateId":"e1","revisionNumber":2,"totalAmount":940000,"currency":"USD"}"#
        XCTAssertNil(try JSONDecoder().decode(JobEstimateAccepted.self, from: Data(bare.utf8)).signerName)
    }
}
