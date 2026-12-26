import Foundation
import XCTest
@testable import Thorbis

/// When an invoice is due and how late it is: the web's rule (`invoice-due.ts`), and the old reading
/// for an invoice with no due date.
final class InvoiceDueTests: XCTestCase {
    private let honolulu = TimeZone(identifier: "Pacific/Honolulu")!
    private let auckland = TimeZone(identifier: "Pacific/Auckland")!
    private let utc = TimeZone(identifier: "UTC")!
    private let american = Locale(identifier: "en_US")

    private func date(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text)) }

    // MARK: The day

    func testTheDueDayIsNeverMovedByThisPhonesTimeZone() throws {
        for zone in [honolulu, auckland, utc] {
            XCTAssertEqual(InvoiceDue.label("2026-12-24", now: try date("2026-12-26T12:00:00Z"), timeZone: zone, locale: american), "Dec 24", zone.identifier)
        }
    }

    func testTheYearIsSaidOnlyWhenItIsNotThisYear() throws {
        let now = try date("2026-12-26T12:00:00Z")
        XCTAssertEqual(InvoiceDue.label("2027-01-24", now: now, timeZone: utc, locale: american), "Jan 24, 2027")
        XCTAssertEqual(InvoiceDue.label("2027-01-24", now: try date("2027-01-02T12:00:00Z"), timeZone: utc, locale: american), "Jan 24")
    }

    func testADayThatIsNotADaySaysNothing() {
        for raw in [nil, "", "2027-02-31", "2027-1-4", "24 Jan 2027", "2027-01-24T00:00:00Z", "2027-01-2x"] as [String?] {
            XCTAssertNil(InvoiceDue.day(raw), raw ?? "nil")
            XCTAssertNil(InvoiceDue.daysLate(raw), raw ?? "nil")
        }
    }

    func testLateIsCountedInCalendarDaysFromTheDayAfter() throws {
        let morning = try date("2026-12-26T00:30:00Z"), night = try date("2026-12-26T23:30:00Z")
        XCTAssertEqual(InvoiceDue.daysLate("2026-12-26", now: night, timeZone: utc), 0, "Due today is not late")
        XCTAssertEqual(InvoiceDue.daysLate("2026-12-25", now: morning, timeZone: utc), 1)
        XCTAssertEqual(InvoiceDue.daysLate("2026-12-23", now: night, timeZone: utc), 3)
        XCTAssertEqual(InvoiceDue.daysLate("2027-01-24", now: night, timeZone: utc), -29)
        // The reader's own day: still the 25th in Honolulu, already the 27th in Auckland.
        XCTAssertEqual(InvoiceDue.daysLate("2026-12-25", now: morning, timeZone: honolulu), 0)
        XCTAssertEqual(InvoiceDue.daysLate("2026-12-25", now: night, timeZone: auckland), 2)
    }

    func testDaysAreWholeAcrossAClockChange() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(InvoiceDue.daysLate("2027-03-13", now: try date("2027-03-15T04:30:00Z"), timeZone: newYork), 2)
        XCTAssertEqual(InvoiceDue.daysLate("2026-10-31", now: try date("2026-11-02T05:30:00Z"), timeZone: newYork), 2)
    }

    func testLateWordsAndTermsReadPlainly() {
        XCTAssertEqual(InvoiceDue.lateWords(1), "1 day late")
        XCTAssertEqual(InvoiceDue.lateWords(3), "3 days late")
        XCTAssertEqual(InvoiceDue.terms("due_on_receipt"), "Due on receipt")
        XCTAssertEqual(InvoiceDue.terms("net_30"), "Net 30 days")
        XCTAssertNil(InvoiceDue.terms("net_90"), "Terms this version has no words for are left out, never shown as a code")
        XCTAssertNil(InvoiceDue.terms(nil))
    }

    // MARK: The invoice

    func testAnUnpaidInvoiceSaysWhenItIsDueOrHowLateItIs() throws {
        let now = try date("2026-12-26T12:00:00Z")
        let ahead = try XCTUnwrap(InvoiceDue.label("2026-12-30", now: now, timeZone: utc))
        let behind = try XCTUnwrap(InvoiceDue.label("2026-12-23", now: now, timeZone: utc))
        XCTAssertEqual(try invoice(due: "2026-12-30").dueWords(now: now, timeZone: utc), "Due \(ahead)")
        XCTAssertEqual(try invoice(due: "2026-12-30").dueWords(inLine: true, now: now, timeZone: utc), "due \(ahead)")
        XCTAssertEqual(try invoice(due: "2026-12-23").dueWords(now: now, timeZone: utc), "3 days late")
        XCTAssertEqual(try invoice(due: "2026-12-23").dueDayWords(now: now, timeZone: utc), "Due \(behind)", "A customer is told the day, not how late")
        XCTAssertTrue(try invoice(due: "2026-12-23").isLate(now: now, timeZone: utc))
        XCTAssertFalse(try invoice(due: "2026-12-26").isLate(now: now, timeZone: utc))
    }

    func testNothingIsDueOnADraftAPaidOrAVoidedInvoice() throws {
        let now = try date("2026-12-26T12:00:00Z")
        for status in ["draft", "paid", "void"] {
            XCTAssertNil(try invoice(status, due: "2026-12-01").dueWords(now: now, timeZone: utc), status)
            XCTAssertFalse(try invoice(status, due: "2026-12-01").isLate(now: now, timeZone: utc), status)
        }
        XCTAssertNil(try invoice(due: "2026-12-01", paid: 48_000).dueWords(now: now, timeZone: utc), "Nothing left to pay")
    }

    func testAnOlderInvoiceReadsByItsAgeAsItAlwaysHas() throws {
        let now = try date("2026-12-26T12:00:00Z")
        let old = try invoice(due: nil, issuedAt: "2026-11-20T12:00:00Z"), young = try invoice(due: nil, issuedAt: "2026-12-10T12:00:00Z")
        XCTAssertNil(old.dueWords(now: now, timeZone: utc))
        XCTAssertNil(old.paymentTerms)
        XCTAssertTrue(old.isLate(now: now, timeZone: utc))
        XCTAssertFalse(young.isLate(now: now, timeZone: utc))
        // With a due date the age no longer counts: 36 days old, not due for another month.
        XCTAssertFalse(try invoice(due: "2027-01-24", issuedAt: "2026-11-20T12:00:00Z").isLate(now: now, timeZone: utc))
    }

    // MARK: Aging

    func testAgingCountsFromTheDueDateAndOldInvoicesKeepTheirGroups() throws {
        let now = try date("2026-12-26T12:00:00Z")
        let due = ["2027-01-24": 0, "2026-12-26": 0, "2026-12-25": 1, "2026-11-26": 1, "2026-11-25": 2, "2026-10-27": 2, "2026-10-26": 3]
        for (day, group) in due { XCTAssertEqual(InvoiceAging.group(try invoice(due: day), now: now, timeZone: utc), group, day) }
        let made = ["2026-12-20T12:00:00Z": 0, "2026-11-20T12:00:00Z": 1, "2026-10-20T12:00:00Z": 2, "2026-09-01T12:00:00Z": 3]
        for (day, group) in made { XCTAssertEqual(InvoiceAging.group(try invoice(due: nil, createdAt: day), now: now, timeZone: utc), group, day) }
    }

    func testAgingSpeaksOfLatenessOnlyOnceAnInvoiceHasADueDate() throws {
        let old = try invoice(due: nil), dated = try invoice(due: "2027-01-24")
        XCTAssertEqual(InvoiceAging.labels([old]).first, "0\u{2013}30 days")
        XCTAssertEqual(InvoiceAging.labels([old, dated]), ["Not due yet", "1\u{2013}30 days late", "31\u{2013}60 days late", "61+ days late"])
        XCTAssertFalse(InvoiceAging.needsNoDueDateNote([old]))
        XCTAssertTrue(InvoiceAging.needsNoDueDateNote([old, dated]))
        XCTAssertFalse(InvoiceAging.needsNoDueDateNote([dated]))
    }

    func testTheLatestInvoiceIsNamedForTheWholeList() throws {
        let now = try date("2026-12-26T12:00:00Z")
        let three = try invoice(due: "2026-12-23"), twelve = try invoice(due: "2026-12-14"), ahead = try invoice(due: "2027-01-24")
        XCTAssertEqual(InvoiceAging.latest([three, twelve, ahead], now: now, timeZone: utc), "up to 12 days late")
        XCTAssertEqual(InvoiceAging.latest([three], now: now, timeZone: utc), "3 days late")
        XCTAssertNil(InvoiceAging.latest([ahead, try invoice(due: nil)], now: now, timeZone: utc))
    }

    // MARK: Record

    /// Decoded, so the server's own names for the two facts are what is tested.
    private func invoice(_ status: String = "issued", due: String?, paid: Int = 0,
                         issuedAt: String = "2026-12-25T12:00:00Z", createdAt: String = "2026-12-25T11:00:00Z") throws -> InvoiceRecord {
        var fields: [String: Any] = [
            "id": "i", "organizationId": "o", "customerId": "c", "createdByUserId": "u", "origin": "job_completion",
            "sourceOperationKey": "k", "status": status, "linesRevision": 1, "amountPaid": paid, "currency": "USD",
            "createdAt": createdAt, "updatedAt": createdAt, "issuedAt": issuedAt,
            "lines": [["id": "l", "description": "Water heater", "quantity": 1, "unitPrice": ["amount": 48_000, "currency": "USD"]]],
        ]
        if let due { fields["dueDate"] = due; fields["paymentTerms"] = "net_30" }
        return try JSONDecoder().decode(InvoiceRecord.self, from: JSONSerialization.data(withJSONObject: fields))
    }
}
