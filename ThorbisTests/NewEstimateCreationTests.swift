import XCTest
@testable import Thorbis

@MainActor
final class NewEstimateCreationTests: XCTestCase {
    #if DEBUG
    func testRecoveryCountsOnlyExplicitFreshReads() throws {
        let url = try XCTUnwrap(URL(string: "https://app.thorbis.com/v1/jobs/sample"))
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        XCTAssertFalse(PaperPreviewProtocol.requestsFreshRead(request))
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        XCTAssertTrue(PaperPreviewProtocol.requestsFreshRead(request))
        request.cachePolicy = .useProtocolCachePolicy
        XCTAssertFalse(PaperPreviewProtocol.requestsFreshRead(request))
    }
    #endif

    func testJobEstimateRequestCarriesJobCustomerAndLocation() throws {
        let view = NewEstimateView(customerID: "customer-1", jobID: "job-1", locationID: "location-1", title: " Repair ")
        let request = view.creationRequest(storesGroups: true)
        XCTAssertEqual(request.customerId, "customer-1")
        XCTAssertEqual(request.locationId, "location-1")
        XCTAssertEqual(request.title, "Repair")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(json["locationId"] as? String, "location-1")
    }

    func testJobWithoutLocationDoesNotInventOne() throws {
        let request = NewEstimateView(customerID: "customer-1", jobID: "job-1", title: "Repair").creationRequest(storesGroups: false)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertNil(json["locationId"])
    }

    func testStandaloneEstimateDoesNotInheritAJobLocation() throws {
        let request = NewEstimateView(customerID: "customer-1", locationID: "location-1", title: "Repair").creationRequest(storesGroups: false)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertNil(json["locationId"])
    }

    func testMissingItemsAndIncompleteChoicesHaveSpecificGuidance() {
        let line = EstimateRevisionLineDraft(description: "Repair", quantity: "1", unitPrice: "75.00")
        var option = EstimateRevisionOptionDraft(id: "a", title: "Good", description: "", lines: [])
        XCTAssertEqual(NewEstimateView.itemRequirement(lines: [], options: []), "Add at least one item.")
        XCTAssertNil(NewEstimateView.itemRequirement(lines: [line], options: []))
        XCTAssertEqual(NewEstimateView.itemRequirement(lines: [line], options: [option]), "Add at least one item to every option.")
        option.lines = [line]
        XCTAssertNil(NewEstimateView.itemRequirement(lines: [], options: [option]))
        option.title = " \n"
        XCTAssertEqual(NewEstimateView.itemRequirement(lines: [], options: [option]), "Give every option a name.")
    }

    func testSubtitleSeparatesIdentityFromDraftTime() {
        XCTAssertEqual(NewEstimateView.subtitle(jobID: "job-002214", customer: "Sam Hill", draftTime: "3:15 PM"),
                       "JOB-002214 · Sam Hill\nDraft · Today, 3:15 PM")
        XCTAssertEqual(NewEstimateView.subtitle(jobID: nil, customer: nil, draftTime: "3:15 PM"), "Draft · Today, 3:15 PM")
        XCTAssertEqual(NewEstimateView.subtitle(jobID: nil, customer: "Sam Hill", draftTime: nil), "Sam Hill")
        XCTAssertNil(NewEstimateView.subtitle(jobID: nil, customer: nil, draftTime: nil))
    }
}
