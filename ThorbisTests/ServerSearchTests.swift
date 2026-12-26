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

    // MARK: - Results that lead nowhere

    /// The server's index also holds the website's commands, settings, help and lists, and records
    /// this app has no screen for.
    func testResultsWithNoScreenHereAreLeftOut() {
        let found = results("open", server: [
            result("commands", "commands.search", "Open search"), result("commands", "commands.sidebar", "Toggle sidebar"),
            result("settings", "settings.appearance", "Appearance"), result("help", "help.offline", "Work offline"),
            result("collections", "collections.invoices", "Invoices"), result("location", "loc-1", "214 Oak St"),
            result("payment", "pay-1", "Payment"), result("file", "file-1", "after.jpg"), result("appointment", "appt-1", "Visit"),
            result("something_new", "x", "Something new"),
        ])
        XCTAssertTrue(found.isEmpty, "Nothing here opens, so search says it found no matches")
        XCTAssertTrue(found.groups.isEmpty)
    }

    func testResultsThatOpenSomethingKeepTheirOrderAndPlace() {
        let found = results("pump", server: [
            result("help", "help.offline", "Pump help"), result("job", "job-2", "Replace sump pump"),
            result("commands", "commands.search", "Pump search"), result("job", "job-1", "Pump check"),
            result("customer", "cus-1", "Pump House"), result("estimate", "est-1", "Pump estimate"),
            result("invoice", "inv-1", "Pump invoice"), result("billing_schedule", "sch-1", "Pump plan"),
        ])
        XCTAssertEqual(found.groups.map(\.title), ["Jobs", "Customers", "Estimates", "Invoices", "Billing schedules"])
        XCTAssertEqual(found.all.map(\.id), ["job:job-2", "job:job-1", "customer:cus-1", "estimate:est-1", "invoice:inv-1", "billing_schedule:sch-1"])
        for hit in found.all {
            if case .open = hit.target { continue }
            XCTFail("\(hit.id) can't be opened")
        }
    }

    /// The one result that opens is the certain match, whatever dead results came with it.
    func testTheOnlyResultThatOpensLeads() {
        let found = results("pump", server: [result("commands", "commands.search", "Pump search"), result("job", "job-1", "Pump check")])
        XCTAssertEqual(found.top?.id, "job:job-1")
        XCTAssertTrue(found.groups.isEmpty)
    }

    func testAJobWithoutVerifiedTimeInTheGatewayDoesNotPromiseAnAppointment() {
        for status in [nil, "", "scheduled"] {
            let hit = ServerSearchResult(sourceId: "job", resultType: "job", entityId: "j", title: "Pump",
                                         subtitle: nil, status: status)
            let row = results("pump", server: [hit]).top
            XCTAssertEqual(row?.id, "job:j")
            XCTAssertNil(row?.jobStatus, "A search summary without a time can show the Jobs mark")
        }
        let completed = ServerSearchResult(sourceId: "job", resultType: "job", entityId: "j", title: "Pump",
                                           subtitle: nil, status: "completed")
        XCTAssertEqual(results("pump", server: [completed]).top?.jobStatus?.status, "completed")
    }

    func testLocalSearchUsesTheJobsActualTimeAndKeepsTheStreetFirst() throws {
        for date in [nil, "", "not-a-date", "2026-12-26T12:00:00.000Z"] {
            let job = Job(id: "j", customerId: nil, title: "Pump", status: "scheduled", createdAt: nil,
                          updatedAt: nil, allowedTransitions: nil, scheduledFor: date)
            let builder = SearchResultsBuilder(terms: SearchTerms("pump"), jobs: [job], customers: [], customerRecords: [],
                                                estimates: [], invoices: [], street: { _ in "10 Main St" },
                                                server: [result("job", "j", "Pump")], phoneMatch: nil, actions: [],
                                                canJobs: true, canCustomers: false, canEstimates: false, canInvoices: false)
            let row = try XCTUnwrap(builder.build().top)
            let status = try XCTUnwrap(row.jobStatus)
            XCTAssertEqual(row.title, "10 Main St")
            let glyph = StatusGlyph(jobStatus: status.status, hasTime: status.hasTime)
            XCTAssertEqual(glyph.label, date?.hasPrefix("2026-") == true ? "Scheduled" : "Unscheduled")
        }
    }

    private func result(_ type: String, _ id: String, _ title: String) -> ServerSearchResult {
        ServerSearchResult(sourceId: type, resultType: type, entityId: id, title: title, subtitle: nil, status: nil)
    }

    private func results(_ text: String, server: [ServerSearchResult]) -> SearchResults {
        SearchResultsBuilder(terms: SearchTerms(text), jobs: [], customers: [], customerRecords: [], estimates: [], invoices: [],
                             street: { _ in nil }, server: server, phoneMatch: nil, actions: [],
                             canJobs: true, canCustomers: true, canEstimates: true, canInvoices: true).build()
    }

    // MARK: - Results that open the record they are read on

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
