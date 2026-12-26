import XCTest
@testable import Thorbis

@MainActor
final class InvoiceTotalReviewTests: XCTestCase {
    private let invoiceID = "00000000-0000-4000-8000-00000000000a"
    private let permit = #"{"id":"00000000-0000-4000-8000-00000000000b","description":"Permit","quantity":1,"unitPrice":{"amount":10000,"currency":"USD"},"taxable":false,"source":{"kind":"manual"}}"#
    private let valve = #"{"id":"00000000-0000-4000-8000-00000000000c","description":"Valve","quantity":1,"unitPrice":{"amount":20000,"currency":"USD"},"source":{"kind":"manual"}}"#
    private let tax = #"{"id":"00000000-0000-4000-8000-00000000000d","description":"Sales tax (8.25%)","quantity":1,"unitPrice":{"amount":1650,"currency":"USD"},"tax":{"ratePercent":8.25,"taxableAmount":20000}}"#
    private var replacePath: String { "/v2/invoices/\(invoiceID)/lines" }
    private var issuePath: String { "/v1/invoices/\(invoiceID)/issue" }
    private var paths: [String] { URLProtocolFixture.recorded.compactMap { $0.url?.path } }
    private var currentTax: String {
        tax.replacingOccurrences(of: "8.25", with: "9").replacingOccurrences(of: "1650", with: "1800")
    }

    private func body(_ index: Int) throws -> [String: Any] {
        let request = try XCTUnwrap(URLProtocolFixture.recorded.dropFirst(index).first)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: Any])
    }

    private func refusal(_ amount: String) -> String {
        #"{"status":409,"title":"conflict","category":"conflict","code":"invoice_total_changed","calculatedTotalAmount":\#(amount),"detail":"No amount in the text"}"#
    }

    private func record(_ lines: [String], status: String = "draft", revision: Int = 4) -> String {
        #"""
        {"id":"\#(invoiceID)","organizationId":"00000000-0000-4000-8000-000000000002",
         "customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004",
         "origin":"job_completion","sourceOperationKey":"completion:test","status":"\#(status)","linesRevision":\#(revision),
         "amountPaid":0,"currency":"USD","lines":[\#(lines.joined(separator: ","))],
         "createdAt":"2026-12-26T12:00:00Z","updatedAt":"2026-12-26T12:00:00Z"}
        """#
    }

    private func editingPermit(status: String = "draft") throws -> InvoiceLineEditorState {
        let raw = record([permit], status: status, revision: 3)
        let invoice = try JSONDecoder().decode(InvoiceRecord.self, from: Data(raw.utf8))
        var editor = InvoiceLineEditorState(invoice: invoice, revisable: status != "draft")
        editor.addManualLine()
        editor.lines[1].description = "Valve"
        editor.lines[1].quantity = "1"
        editor.lines[1].unitPrice = "200"
        XCTAssertEqual(editor.total, 30_000)
        return editor
    }

    func testSavingAnExemptPermitWithANewTaxableValveStopsBeforeIssue() async throws {
        let editor = try editingPermit()
        let lines = [permit, valve, tax]
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, record(lines)), .init(200, record(lines, status: "issued"))
        ]), baseURL: "https://app.thorbis.com")
        var saved: [InvoiceLineEditorState] = []
        let review = try await editor.submit(issuing: true, api: api) { saved.append($0) }
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [replacePath])
        XCTAssertEqual(saved.map(\.invoice.status), ["draft"])
        let draft = try XCTUnwrap(saved.first)
        XCTAssertEqual(draft.total, 31_650)
        XCTAssertFalse(draft.hasChanges)
        let choice = try XCTUnwrap(review)
        XCTAssertEqual(choice.step, .saved)
        XCTAssertTrue(choice.needsConfirmation)
        XCTAssertEqual(choice.reviewed, 30_000)
        XCTAssertEqual(choice.calculated, 31_650)
        XCTAssertEqual(choice.editor, draft)
        XCTAssertEqual(try body(0)["expectedTotalAmount"] as? Int, 30_000)
        XCTAssertEqual(try body(0)["expectedLinesRevision"] as? Int, 3)
        XCTAssertEqual((try body(0)["lines"] as? [[String: Any]])?.count, 2)
        let result = try await draft.submit(issuing: true, api: api, accepting: choice) { saved.append($0) }
        XCTAssertNil(result)
        XCTAssertEqual(paths, [replacePath, issuePath])
        XCTAssertEqual(saved.map(\.invoice.status), ["draft", "issued"])
        XCTAssertEqual(try body(1)["expectedTotalAmount"] as? Int, 31_650)
        XCTAssertEqual(try body(1)["expectedLinesRevision"] as? Int, 4)
    }

    func testAnExemptionAlsoRequiresReviewWhenTheSavedTotalDrops() async throws {
        let work = valve.replacingOccurrences(of: "20000", with: "120000")
        let salesTax = tax.replacingOccurrences(of: "20000", with: "120000").replacingOccurrences(of: "1650", with: "9900")
        let start = record([permit, work, salesTax], revision: 3)
        var editor = InvoiceLineEditorState(invoice: try JSONDecoder().decode(InvoiceRecord.self, from: Data(start.utf8)))
        editor.lines[1].description = "Replaced valve"
        XCTAssertEqual(editor.total, 139_900)
        let updated = work.replacingOccurrences(of: "Valve", with: "Replaced valve")
        let api = APIClient(session: URLProtocolFixture.session([.init(200, record([permit, updated]))]), baseURL: "https://app.thorbis.com")
        let review = try await editor.submit(issuing: true, api: api) { _ in }
        XCTAssertEqual(review?.reviewed, 139_900)
        XCTAssertEqual(review?.calculated, 130_000)
        XCTAssertEqual(review?.needsConfirmation, true)
        XCTAssertEqual(paths, [replacePath])
    }

    func testIssuedEditRetriesOnlyTheSameLinesAtTheNewAmountAfterConfirmation() async throws {
        let editor = try editingPermit(status: "issued")
        let api = APIClient(session: URLProtocolFixture.session([
            .init(409, refusal("31800")), .init(200, record([permit, valve, currentTax], status: "issued"))
        ]), baseURL: "https://app.thorbis.com")
        var saved: [InvoiceLineEditorState] = []
        let decision = try await editor.submit(issuing: false, api: api) { saved.append($0) }
        let review = try XCTUnwrap(decision)
        XCTAssertEqual(review.step, .saveRefused)
        XCTAssertEqual(review.reviewed, 30_000)
        XCTAssertEqual(review.calculated, 31_800)
        XCTAssertEqual(review.editor, editor)
        XCTAssertTrue(saved.isEmpty)
        var changed = editor
        changed.lines[1].description = "Different part"
        do {
            _ = try await changed.submit(issuing: false, api: api, accepting: review) { _ in XCTFail() }
            XCTFail("A new edit cannot reuse this approval")
        } catch { XCTAssertEqual(error as? InvoiceLineEditorError, .reviewExpired) }
        XCTAssertEqual(paths, [replacePath])
        let result = try await editor.submit(issuing: false, api: api, accepting: review) { saved.append($0) }
        XCTAssertNil(result)
        XCTAssertEqual(paths, [replacePath, replacePath])
        XCTAssertEqual(saved.first?.total, 31_800)
        var before = try body(0), after = try body(1)
        XCTAssertEqual(before.removeValue(forKey: "expectedTotalAmount") as? Int, 30_000)
        XCTAssertEqual(after.removeValue(forKey: "expectedTotalAmount") as? Int, 31_800)
        XCTAssertEqual(before["expectedStatus"] as? String, "issued")
        XCTAssertEqual(before["expectedLinesRevision"] as? Int, 3)
        XCTAssertEqual(before as NSDictionary, after as NSDictionary)
    }

    func testSaveAndIssueRefusalsEachNeedTheirOwnApprovalAndNeverRepeatASavedEdit() async throws {
        let editor = try editingPermit()
        let api = APIClient(session: URLProtocolFixture.session([
            .init(409, refusal("31650")), .init(200, record([permit, valve, tax])),
            .init(409, refusal("31800")), .init(200, record([permit, valve, currentTax], status: "issued"))
        ]), baseURL: "https://app.thorbis.com")
        var saved: [InvoiceLineEditorState] = []
        let first = try await editor.submit(issuing: true, api: api) { saved.append($0) }
        let saveReview = try XCTUnwrap(first)
        XCTAssertEqual(saveReview.step, .saveRefused)
        XCTAssertEqual(paths, [replacePath])
        let second = try await editor.submit(issuing: true, api: api, accepting: saveReview) { saved.append($0) }
        let issueReview = try XCTUnwrap(second)
        XCTAssertEqual(issueReview.step, .issueRefused)
        XCTAssertEqual(issueReview.reviewed, 31_650)
        XCTAssertEqual(issueReview.calculated, 31_800)
        XCTAssertEqual(paths, [replacePath, replacePath, issuePath])
        let draft = try XCTUnwrap(saved.first)
        let result = try await draft.submit(issuing: true, api: api, accepting: issueReview) { saved.append($0) }
        XCTAssertNil(result)
        XCTAssertEqual(paths, [replacePath, replacePath, issuePath, issuePath])
        XCTAssertEqual(saved.map(\.invoice.status), ["draft", "issued"])
        XCTAssertEqual(try paths.indices.map { try body($0)["expectedTotalAmount"] as? Int }, [30_000, 31_650, 31_650, 31_800])
        XCTAssertEqual(try paths.indices.map { try body($0)["expectedLinesRevision"] as? Int }, [3, 3, 4, 4])
    }

    func testSameTotalCanIssueAndAnOlderSaveOnlyResponseNeverCausesASecondWrite() async throws {
        let editor = try editingPermit()
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, record([permit, valve])), .init(200, record([permit, valve], status: "issued")),
            .init(200, record([permit, valve, tax]))
        ]), baseURL: "https://app.thorbis.com")
        var saved: [String] = []
        let result = try await editor.submit(issuing: true, api: api) { saved.append($0.invoice.status) }
        XCTAssertNil(result)
        XCTAssertEqual(paths, [replacePath, issuePath])
        XCTAssertEqual(try body(1)["expectedTotalAmount"] as? Int, 30_000)
        let notice = try await editor.submit(issuing: false, api: api) { saved.append($0.invoice.status) }
        XCTAssertEqual(notice?.step, .saved)
        XCTAssertEqual(notice?.needsConfirmation, false)
        XCTAssertEqual(paths, [replacePath, issuePath, replacePath])
        XCTAssertEqual(saved, ["draft", "issued", "draft"])
    }

    func testUnusableOrUnrelatedAmountsNeverOfferAnAutomaticRetry() async throws {
        for value in ["null", "-1", "30000", "12.34", "9007199254740992", #""31650""#] {
            let editor = try editingPermit()
            let api = APIClient(session: URLProtocolFixture.session([.init(409, refusal(value))]), baseURL: "https://app.thorbis.com")
            do {
                _ = try await editor.submit(issuing: true, api: api) { _ in XCTFail() }
                XCTFail("A malformed refusal cannot become a new total")
            } catch { XCTAssertEqual((error as? Problem)?.status, 409) }
            XCTAssertEqual(paths, [replacePath])
        }
        XCTAssertNil(Problem(title: nil, status: 409, detail: nil, code: "stale_revision", calculatedTotalAmount: 31_650)
            .changedInvoiceTotal(from: 30_000))
    }

    func testAChangedAuthorityAfterSavingNeverIssuesTheDraft() async throws {
        let editor = try editingPermit()
        let api = APIClient(session: URLProtocolFixture.session([.init(200, record([permit, valve]))]), baseURL: "https://app.thorbis.com")
        var saved: [InvoiceLineEditorState] = []
        do {
            _ = try await editor.submit(issuing: true, api: api, mayIssue: { false }) { saved.append($0) }
            XCTFail("A fresh permission check is required before issuing")
        } catch { XCTAssertEqual(error as? InvoiceLineEditorError, .reviewExpired) }
        XCTAssertEqual(paths, [replacePath])
        XCTAssertEqual(saved.first?.invoice.linesRevision, 4)
    }

    func testAnUnrelatedSaveResponseCannotIssueOrReplaceThisInvoice() async throws {
        let editor = try editingPermit()
        let other = record([permit, valve]).replacingOccurrences(of: invoiceID, with: "00000000-0000-4000-8000-00000000000f")
        let api = APIClient(session: URLProtocolFixture.session([.init(200, other)]), baseURL: "https://app.thorbis.com")
        do {
            _ = try await editor.submit(issuing: true, api: api) { _ in XCTFail() }
            XCTFail("The returned invoice must match the reviewed one")
        } catch { XCTAssertEqual(error as? InvoiceLineEditorError, .unexpectedInvoice) }
        XCTAssertEqual(paths, [replacePath])
    }

    func testChangedTotalOnLegacyIssueIsDisclosedWithoutOfferingARepeat() async throws {
        let raw = record([permit, valve])
        let original = try JSONDecoder().decode(InvoiceRecord.self, from: Data(raw.utf8))
        let editor = InvoiceLineEditorState(invoice: original)
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, record([permit, valve, tax], status: "issued"))
        ]), baseURL: "https://app.thorbis.com")
        var saved: [InvoiceLineEditorState] = []
        let notice = try await editor.submit(issuing: true, api: api) { saved.append($0) }
        XCTAssertEqual(notice?.step, .issued)
        XCTAssertEqual(notice?.needsConfirmation, false)
        XCTAssertEqual(notice?.reviewed, 30_000)
        XCTAssertEqual(notice?.calculated, 31_650)
        XCTAssertEqual(paths, [issuePath])
        XCTAssertEqual(saved.first?.invoice.status, "issued")
        XCTAssertEqual(try body(0)["expectedTotalAmount"] as? Int, 30_000)
    }
}
