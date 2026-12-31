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
}
