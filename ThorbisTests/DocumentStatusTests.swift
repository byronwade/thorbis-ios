import XCTest
@testable import Thorbis

/// Redesign phase 3: estimate and invoice statuses map onto the job glyph's tones, and the
/// words come only from the record (no derived "overdue" or "viewed").
final class DocumentStatusTests: XCTestCase {
    func testEstimateStatusesMapToLinearRings() {
        XCTAssertEqual(DocumentStatus(estimateStatus: "draft"), DocumentStatus(tone: .unscheduled, word: "Draft"))
        XCTAssertEqual(DocumentStatus(estimateStatus: "sent"), DocumentStatus(tone: .scheduled, word: "Sent"))
        XCTAssertEqual(DocumentStatus(estimateStatus: "viewed"), DocumentStatus(tone: .dispatched, word: "Viewed"))
        XCTAssertEqual(DocumentStatus(estimateStatus: "approved"), DocumentStatus(tone: .done, word: "Approved"))
        XCTAssertEqual(DocumentStatus(estimateStatus: "declined"), DocumentStatus(tone: .cancelled, word: "Declined"))
        XCTAssertEqual(StatusTone(estimateStatus: "approved"), .done)
    }

    func testInvoiceStatusesReadFromTheRecordOnly() {
        XCTAssertEqual(DocumentStatus(invoice: invoice("draft")), DocumentStatus(tone: .unscheduled, word: "Draft"))
        XCTAssertEqual(DocumentStatus(invoice: invoice("issued")), DocumentStatus(tone: .scheduled, word: "Unpaid"))
        XCTAssertEqual(DocumentStatus(invoice: invoice("issued", paid: 10_000)), DocumentStatus(tone: .inProgress, word: "Partly paid"))
        XCTAssertEqual(DocumentStatus(invoice: invoice("paid", paid: 48_000)), DocumentStatus(tone: .invoiced, word: "Paid"))
        XCTAssertEqual(DocumentStatus(invoice: invoice("void")), DocumentStatus(tone: .cancelled, word: "Void"))
        // Overdue only when the server says so: the record has no due date to work it out from.
        XCTAssertEqual(DocumentStatus(invoiceStatus: "overdue", amountPaid: 0, balance: 100).tone, .attention)
        XCTAssertEqual(StatusTone(invoice: invoice("issued", paid: 10_000)), .inProgress)
    }

    /// A bare status word (job Money, search) takes the same tone as the document's own page.
    func testStatusWordToneMatchesTheDocumentPage() {
        XCTAssertEqual(StatusWord.documentTone("sent"), DocumentStatus(estimateStatus: "sent").tone)
        XCTAssertEqual(StatusWord.documentTone("issued"), DocumentStatus(invoice: invoice("issued")).tone)
        XCTAssertEqual(StatusWord.documentTone("approved"), .done)
        XCTAssertNil(StatusWord.documentTone("active"), "Not a document status: no dot")
    }

    func testFullyPaidIssuedInvoiceReadsPaidNotPartPaid() {
        XCTAssertEqual(DocumentStatus(invoice: invoice("issued", paid: 48_000)), DocumentStatus(tone: .invoiced, word: "Paid"))
    }

    /// Search and the job's rows read the record, not the bare status: part paid reads "Partly paid".
    @MainActor
    func testInvoiceStatusWordReadsTheAmountPaid() {
        XCTAssertEqual(StatusWord(invoice: invoice("issued")).text, "Unpaid")
        XCTAssertEqual(StatusWord(invoice: invoice("issued", paid: 10_000)).text, "Partly paid")
        XCTAssertEqual(StatusWord(invoice: invoice("paid", paid: 48_000)).text, "Paid")
        XCTAssertNil(StatusWord(invoice: invoice("issued")).tint)
        XCTAssertNil(StatusWord(documentStatus: "issued").tint)
        XCTAssertEqual(StatusWord(invoice: invoice("issued", paid: 10_000)).tint, Theme.statusLive)
        XCTAssertEqual(StatusWord(documentStatus: "partially_paid").tint, Theme.statusLive)
        XCTAssertEqual(StatusWord(invoice: invoice("issued", paid: 48_000)).tint, Theme.statusInvoiced)
        XCTAssertEqual(JobDocumentRow(invoice: invoice("issued", paid: 10_000), fresh: true).invoiceWord, "Partly paid")
    }

    func testAnUnpaidInvoiceIsLateAfterThirtyDays() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-25T12:00:00Z"))
        XCTAssertTrue(InvoiceAge.isOver30Days(invoice("issued", issuedAt: "2026-11-20T12:00:00Z"), now: now))
        XCTAssertFalse(InvoiceAge.isOver30Days(invoice("issued", issuedAt: "2026-12-01T12:00:00Z"), now: now))
        XCTAssertFalse(InvoiceAge.isOver30Days(invoice("paid", issuedAt: "2026-11-20T12:00:00Z"), now: now), "Paid is never late")
        XCTAssertFalse(InvoiceAge.isOver30Days(invoice("issued"), now: now), "No issue date to count from")
    }

    private func invoice(_ status: String, total: Int = 48_000, paid: Int = 0, issuedAt: String? = nil) -> InvoiceRecord {
        InvoiceRecord(id: "i", organizationId: "o", customerId: "c", jobId: "j", createdByUserId: "u", locationId: nil, scheduleId: nil,
                      origin: "job_completion", sourceOperationKey: "k", sourceEstimateId: nil, sourceEstimateRevisionNumber: nil,
                      manualPhysicalServiceEvidence: nil, status: status,
                      lines: [FieldLine(id: "l", description: "Work", quantity: 1,
                                        unitPrice: FieldMoney(amount: total, currency: "USD"), source: nil)],
                      linesRevision: 1, amountPaid: paid, currency: "USD", issuedAt: issuedAt, paidAt: nil, voidedAt: nil,
                      createdAt: "2026-10-28T00:00:00Z", updatedAt: "2026-10-28T00:00:00Z")
    }
}
