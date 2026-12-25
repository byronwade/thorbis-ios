import XCTest
@testable import Thorbis

@MainActor
final class ServerSearchTests: XCTestCase {
    func testSearchSendsTheQueryAndDecodesGatewayResults() async throws {
        let body = #"{"items":[{"schemaVersion":1,"sourceId":"jobs","resultType":"job","icon":"briefcase","entityId":"019f0000-0000-7000-8000-0000000000a1","title":"AC not cooling","subtitle":"Danielle Marlowe","status":"en_route","highlights":[],"score":3.2,"scoreExplanation":[],"freshnessClass":"live","localMode":"online_required","completeness":"complete","route":"/jobs/x","peek":null,"commands":[]}],"nextCursor":null,"facets":[],"completeness":"complete","freshness":{"liveGeneration":1,"asOf":"2026-10-27T12:00:00Z","cache":"miss"}}"#
        let api = APIClient(session: URLProtocolFixture.session([.init(200, body)]), baseURL: "https://app.thorbis.com")
        let page = try await api.search("water heat")
        XCTAssertEqual(page.items.first?.resultType, "job")
        XCTAssertEqual(page.items.first?.subtitle, "Danielle Marlowe")
        let url = try XCTUnwrap(URLProtocolFixture.recorded.first?.url)
        XCTAssertEqual(url.path, "/v1/search")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "water heat")
    }

    func testSearchFollowsTheNextCursorAndIncludesEveryPage() async throws {
        let first = #"{"items":[{"sourceId":"jobs","resultType":"job","entityId":"job-1","title":"First"}],"nextCursor":"page-2","completeness":"complete"}"#
        let second = #"{"items":[{"sourceId":"invoices","resultType":"invoice","entityId":"inv-2","title":"Second"}],"nextCursor":null,"completeness":"complete"}"#
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, first), .init(200, second),
        ]), baseURL: "https://app.thorbis.com")

        let page = try await api.search("water heat")

        XCTAssertEqual(page.items.map(\.entityId), ["job-1", "inv-2"])
        XCTAssertEqual(page.items.map(\.resultType), ["job", "invoice"])
        XCTAssertNil(page.nextCursor)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.absoluteString }, [
            "https://app.thorbis.com/v1/search?q=water%20heat&limit=25",
            "https://app.thorbis.com/v1/search?q=water%20heat&limit=25&cursor=page-2",
        ])
    }

    func testSearchRejectsARepeatedCursor() async {
        let body = #"{"items":[{"sourceId":"jobs","resultType":"job","entityId":"job-1","title":"First"}],"nextCursor":"same"}"#
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, body), .init(200, body),
        ]), baseURL: "https://app.thorbis.com")

        do {
            _ = try await api.search("pump")
            XCTFail("Expected cursor loop rejection")
        } catch let problem as Problem {
            XCTAssertEqual(problem.title, "Pagination cursor loop")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }

    func testSearchRejectsAnEmptyCursor() async {
        let body = #"{"items":[{"sourceId":"jobs","resultType":"job","entityId":"job-1","title":"First"}],"nextCursor":""}"#
        let api = APIClient(session: URLProtocolFixture.session([.init(200, body)]), baseURL: "https://app.thorbis.com")

        do {
            _ = try await api.search("pump")
            XCTFail("Expected cursor loop rejection")
        } catch let problem as Problem {
            XCTAssertEqual(problem.title, "Pagination cursor loop")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
    }

    private let recordID = "019f0000-0000-7000-8000-0000000000a1"

    private func result(_ type: String, route: String?) -> ServerSearchResult {
        ServerSearchResult(sourceId: type, resultType: type, entityId: "019f0000-0000-7000-8000-0000000000b2", title: "Row",
                           subtitle: nil, status: nil, highlights: nil, route: route)
    }

    private func groups(_ server: [ServerSearchResult]) -> [SearchGroup] {
        SearchResultsBuilder(terms: SearchTerms("row"), jobs: [], customers: [], customerRecords: [], estimates: [], invoices: [],
                             street: { _ in nil }, server: server, phoneMatch: nil, actions: [], canJobs: true, canCustomers: true,
                             canEstimates: true, canInvoices: true).build().groups
    }

    private func route(_ hit: SearchHit?) -> PaperRoute? {
        guard let hit, case .open(.route(let route)) = hit.target else { return nil }
        return route
    }

    func testAResultWithoutItsOwnPageOpensTheRecordItIsReadOn() {
        let found = groups([result("payment", route: "/invoices/\(recordID)"), result("location", route: "/properties/\(recordID)"),
                            result("file", route: "/jobs/\(recordID)"), result("appointment", route: "/jobs/\(recordID)")])
        var byID: [String: SearchGroup] = [:]
        for group in found { byID[group.id] = group }
        XCTAssertEqual(route(byID["payment"]?.hits.first), .invoice(recordID))
        XCTAssertEqual(route(byID["location"]?.hits.first), .property(recordID))
        XCTAssertEqual(route(byID["file"]?.hits.first), .job(recordID))
        XCTAssertEqual(route(byID["appointment"]?.hits.first), .job(recordID))
        XCTAssertEqual(byID["location"]?.title, "Properties")
        XCTAssertEqual(byID["appointment"]?.title, "Visits")
    }

    func testAResultThePhoneCannotOpenIsLeftOut() {
        XCTAssertTrue(groups([result("help", route: "/agent"), result("settings", route: "/settings/appearance"),
                              result("commands", route: "/search"), result("payment", route: nil),
                              result("file", route: "/jobs/not-an-id")]).isEmpty)
    }

    func testAPropertyFindsItsCustomerByItsOwnID() async throws {
        let body = #"{"items":[{"id":"l1","label":"Home","fields":{"locations.customer_id":"c1","locations.label":"Home"}}],"nextCursor":null}"#
        let api = APIClient(session: URLProtocolFixture.session([.init(200, body)]), baseURL: "https://app.thorbis.com")
        let customer = try await api.customerID(ofLocation: recordID)
        XCTAssertEqual(customer, "c1")
        let url = try XCTUnwrap(URLProtocolFixture.recorded.first?.url)
        XCTAssertEqual(url.path, "/v1/query")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "resourceId" }?.value, "locations")
        XCTAssertEqual(items.first { $0.name == "filter" }?.value, APIClient.relationFilter("locations.id", ids: [recordID]))
    }
}
