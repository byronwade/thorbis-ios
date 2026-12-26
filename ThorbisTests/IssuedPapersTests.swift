import XCTest
@testable import Thorbis

/// The company's license line and terms on the paper a customer reads and signs on a technician's phone: the words
/// it was issued with, and what a screen does when they can't be read.
@MainActor
final class IssuedPapersTests: XCTestCase {
    private let organizationID = "00000000-0000-4000-8000-000000000002"
    private let estimateID = "00000000-0000-4000-8000-0000000000a1"
    private let invoiceID = "00000000-0000-4000-8000-0000000000b1"

    override func setUp() async throws { IssuedPapers.clearAll() }

    func testASentEstimateReadsItsOwnPaperAndADraftIsNeverAskedFor() async throws {
        XCTAssertNil(printed(try estimate(status: "draft")), "The customer doesn't have a draft yet")
        XCTAssertNil(printed(try estimate(status: "sent", revision: nil)))
        let source = try XCTUnwrap(printed(estimate(status: "sent")))

        let api = client([.init(200, answer("estimate", estimateID, 2, terms: "Due on completion."))])
        let paper = try await IssuedPapers.paper(source, api: api, organizationID: organizationID, required: true)
        XCTAssertEqual(paper?.business?.licenseText, "License M-12345\nBonded and insured")
        XCTAssertEqual(paper?.terms, "Due on completion.")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), ["/v1/estimates/\(estimateID)/commercial-documents/preview"],
                       "Reading never issues the paper: that writes \"Final copy saved\" and needs permission to send")
        XCTAssertEqual(URLProtocolFixture.recorded.first?.method, "POST")

        // Going back and forth reads nothing twice, and another company never sees it.
        _ = try await IssuedPapers.paper(source, api: api, organizationID: organizationID, required: true)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        XCTAssertNotNil(IssuedPapers.known(source, organizationID: organizationID))
        XCTAssertNil(IssuedPapers.known(source, organizationID: "another"))
        IssuedPapers.clearAll()
        XCTAssertNil(IssuedPapers.known(source, organizationID: organizationID))
    }

    /// The server that is live today prints no terms, so opening a customer screen asks it nothing and waits for nothing.
    func testAServerThatPrintsNoTermsIsNeverAsked() async throws {
        for status in ["sent", "approved", "declined"] {
            XCTAssertNil(IssuedPaperSource(estimate: try estimate(status: status), serverPrintsTerms: false))
        }
        XCTAssertNil(IssuedPaperSource(invoice: try invoice(), serverPrintsTerms: false))

        let api = client([])
        let paper = try await IssuedPapers.paper(nil, api: api, organizationID: organizationID, required: true)
        XCTAssertNil(paper)
        let reader = IssuedPaperReader()
        await reader.load(nil, api: api, organizationID: organizationID, required: true)
        XCTAssertTrue(reader.settled, "A paper that isn't there has no words to wait for")
        XCTAssertFalse(reader.failed)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
    }

    /// The server opens an invoice's terms with its own sentence about the due day, which the screen already says.
    func testAnInvoiceShowsTheCompanysTermsAndNotTheDueDayTwice() async throws {
        let due = "Payment is due by January 25, 2027 (Net 30)."
        let both = client([.init(200, answer("invoice", invoiceID, 1, terms: due + "\n\nPayment is due in full.\n\nWarranty: one year."))])
        let source = printed(try invoice(terms: "net_30", due: "2027-01-25"))
        let paper = try await IssuedPapers.paper(source, api: both, organizationID: organizationID, required: true)
        XCTAssertEqual(paper?.terms, "Payment is due in full.\n\nWarranty: one year.")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), ["/v1/invoices/\(invoiceID)/commercial-documents/preview"])

        IssuedPapers.clearAll()
        let onlyDue = client([.init(200, answer("invoice", invoiceID, 1, terms: due))])
        let none = try await IssuedPapers.paper(source, api: onlyDue, organizationID: organizationID, required: true)
        XCTAssertNil(none?.terms, "A company without terms gets no heading")

        IssuedPapers.clearAll()
        let undated = client([.init(200, answer("invoice", invoiceID, 1, terms: "Payment is due in full."))])
        let kept = try await IssuedPapers.paper(printed(try invoice()), api: undated, organizationID: organizationID, required: true)
        XCTAssertEqual(kept?.terms, "Payment is due in full.", "Without a due day the server adds no sentence")
    }

    /// The office may still change its terms before a draft goes out, so a draft is read each time.
    func testADraftInvoiceIsAskedForEachTime() async throws {
        let api = client([.init(200, answer("invoice", invoiceID, 1, terms: "Due on completion.")),
                          .init(200, answer("invoice", invoiceID, 1, terms: "Due in ten days."))])
        let draft = printed(try invoice(status: "draft"))
        let first = try await IssuedPapers.paper(draft, api: api, organizationID: organizationID, required: true)
        let second = try await IssuedPapers.paper(draft, api: api, organizationID: organizationID, required: true)
        XCTAssertEqual([first?.terms, second?.terms], ["Due on completion.", "Due in ten days."])
    }

    func testAPaperWithoutTheTextsShowsNothingAndAScreenThatIsOnlyReadNeverStops() async throws {
        let old = client([.init(200, #"{"source":{"type":"estimate","id":"\#(estimateID)"},"contentHash":"h","snapshot":{"content":{"revision":{"number":2},"organization":{"reference":"o","name":"","address":[],"contact":[],"licenses":[]},"terms":""}}}"#)])
        let source = printed(try estimate(status: "sent"))
        let paper = try await IssuedPapers.paper(source, api: old, organizationID: organizationID, required: false)
        XCTAssertNil(paper?.terms)
        XCTAssertNil(paper?.business?.licenseText)

        IssuedPapers.clearAll()
        let down = client([.init(503, #"{"title":"Unavailable","status":503}"#)])
        let missing = try await IssuedPapers.paper(source, api: down, organizationID: organizationID, required: false)
        XCTAssertNil(missing)
    }

    func testWhereTermsArePrintedASignatureWaitsUntilTheyCanBeRead() async throws {
        let source = printed(try estimate(status: "sent"))
        let reader = IssuedPaperReader()
        let api = client([.init(503, #"{"title":"Unavailable","status":503}"#),
                          .init(200, answer("estimate", estimateID, 2, terms: "Due on completion."))])
        await reader.load(source, api: api, organizationID: organizationID, required: true)
        XCTAssertTrue(reader.failed)
        XCTAssertFalse(reader.settled)
        XCTAssertNil(reader.paper)

        await reader.load(source, api: api, organizationID: organizationID, required: true)
        XCTAssertFalse(reader.failed)
        XCTAssertTrue(reader.settled)
        XCTAssertEqual(reader.paper?.terms, "Due on completion.")
    }

    func testARoleThatMayNotReadThePaperIsNotHeldUp() async throws {
        let reader = IssuedPaperReader()
        await reader.load(printed(try estimate(status: "sent")),
                          api: client([.init(403, #"{"title":"Forbidden","status":403}"#)]), organizationID: organizationID, required: true)
        XCTAssertTrue(reader.settled)
        XCTAssertFalse(reader.failed)
        XCTAssertNil(reader.paper)
    }

    func testThePaperOfAnotherRecordOrVersionIsNeverShown() async throws {
        let source = printed(try estimate(status: "sent"))
        for body in [answer("estimate", invoiceID, 2, terms: "Other"), answer("invoice", estimateID, 2, terms: "Other"), answer("estimate", estimateID, 3, terms: "Other")] {
            IssuedPapers.clearAll()
            let paper = try await IssuedPapers.paper(source, api: client([.init(200, body)]), organizationID: organizationID, required: true)
            XCTAssertNil(paper)
        }
    }

    func testOneSignatureForSeveralEstimatesShowsEachSetOfWordsOnce() {
        let old = CustomerPaper(business: .init(name: "Lone Star", licenses: [.init(label: "", value: "M-1")]), terms: "Old terms")
        let new = CustomerPaper(business: .init(name: "Lone Star", licenses: [.init(label: "", value: "M-1")]), terms: "New terms")
        let groups = JobEstimateBatchTerms.each([("EST-1", new), ("EST-2", old), ("EST-3", new), ("EST-4", nil), ("EST-5", CustomerPaper())])
        XCTAssertEqual(groups.map(\.references), [["EST-1", "EST-3"], ["EST-2"]])
        XCTAssertEqual(groups.map(\.paper.terms), ["New terms", "Old terms"])
        XCTAssertTrue(JobEstimateBatchTerms.each([("EST-4", nil)]).isEmpty)
    }

    // MARK: Helpers

    /// The paper on a server that prints terms.
    private func printed(_ estimate: EstimateRecord) -> IssuedPaperSource? { IssuedPaperSource(estimate: estimate, serverPrintsTerms: true) }
    private func printed(_ invoice: InvoiceRecord) -> IssuedPaperSource? { IssuedPaperSource(invoice: invoice, serverPrintsTerms: true) }

    private func client(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    private func answer(_ type: String, _ id: String, _ revision: Int, terms: String) -> String {
        let words = terms.replacingOccurrences(of: "\n", with: "\\n")
        return #"{"status":"preview","source":{"type":"\#(type)","id":"\#(id)"},"contentHash":"sha256:abc","snapshot":{"content":{"schemaVersion":1,"revision":{"number":\#(revision),"sourceReference":"x"},"organization":{"reference":"o","name":"Lone Star Plumbing","address":["12 Elm St"],"contact":[],"licenses":[{"label":"","value":"License M-12345\nBonded and insured"}]},"terms":"\#(words)"},"contentHash":"sha256:abc","artifacts":[]}}"#
    }

    private func estimate(status: String, revision: Int? = 2) throws -> EstimateRecord {
        let number = revision.map { #""currentRevisionNumber":\#($0),"# } ?? ""
        return try JSONDecoder().decode(EstimateRecord.self, from: Data(#"{"id":"\#(estimateID)","organizationId":"\#(organizationID)","customerId":"c","createdByUserId":"u","status":"\#(status)",\#(number)"title":"Repipe","lines":[],"createdAt":"2026-12-20T10:00:00Z","updatedAt":"2026-12-26T10:00:00Z"}"#.utf8))
    }

    private func invoice(status: String = "issued", terms: String? = nil, due: String? = nil) throws -> InvoiceRecord {
        let extra = [terms.map { #","paymentTerms":"\#($0)""# }, due.map { #","dueDate":"\#($0)""# }].compactMap { $0 }.joined()
        return try JSONDecoder().decode(InvoiceRecord.self, from: Data(#"{"id":"\#(invoiceID)","organizationId":"\#(organizationID)","customerId":"c","createdByUserId":"u","origin":"manual","sourceOperationKey":"k","status":"\#(status)","lines":[],"linesRevision":1,"amountPaid":0,"currency":"USD","issuedAt":"2026-12-26T10:00:00Z","createdAt":"2026-12-20T10:00:00Z","updatedAt":"2026-12-26T10:00:00Z"\#(extra)}"#.utf8))
    }
}
