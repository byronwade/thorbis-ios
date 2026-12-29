import XCTest
@testable import Thorbis

/// A follow-up's row on the job: booking is offered once, and the row says what the office decided.
/// The bodies are GET /v1/jobs/{id}/followups as the server writes them (jobFollowUpSchedulingSchema).
final class FollowUpVisitTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func record(status: String = "open", kind: String = "office_scheduling", scheduling: String? = nil) throws -> FieldFollowUpRecord {
        let scheduling = scheduling.map { #","scheduling":\#($0)"# } ?? ""
        return try JSONDecoder().decode(FieldFollowUpRecord.self, from: Data(#"{"id":"00000000-0000-4000-8000-000000000005","organizationId":"00000000-0000-4000-8000-000000000002","jobId":"00000000-0000-4000-8000-000000000001","kind":"\#(kind)","reason":"Part on order","nextAction":"Fit it","ownerUserId":"00000000-0000-4000-8000-000000000004","status":"\#(status)","createdByUserId":"00000000-0000-4000-8000-000000000004","createdAt":"2026-12-20T12:00:00Z"\#(scheduling)}"#.utf8))
    }

    private let window = #"{"startsAt":"2026-12-30T18:00:00.000Z","endsAt":"2026-12-30T20:00:00.000Z"}"#

    private func review(_ status: String, resolution: String? = nil, appointment: String? = nil) -> String {
        let resolved = resolution.map { #","resolution":\#($0),"resolvedAt":"2026-12-22T12:00:00.000Z","resolvedByUserId":"00000000-0000-4000-8000-000000000004""# } ?? ""
        let visit = appointment.map { #","appointment":\#(self.appointment($0))"# } ?? ""
        return #"{"outcome":"office_review_required","officeReview":{"id":"00000000-0000-4000-8000-000000000009","status":"\#(status)","reasonCode":"capacity_unavailable","nextActionOwner":{"type":"queue","id":"office_scheduling"},"requestedWindow":\#(window),"timeZone":"America/New_York"\#(resolved)}\#(visit)}"#
    }

    private func appointment(_ status: String) -> String {
        #"{"id":"00000000-0000-4000-8000-00000000000a","status":"\#(status)","plannedWindow":\#(window),"timeZone":"America/New_York"}"#
    }

    private func line(_ record: FieldFollowUpRecord) -> String? {
        record.visit.line(calendar: calendar, locale: Locale(identifier: "en_US"))
    }

    func testBookingIsOfferedOnlyBeforeAnyoneAsked() throws {
        let fresh = try record()
        XCTAssertTrue(fresh.canBookVisit)
        XCTAssertTrue(fresh.canResolve)
        XCTAssertNil(line(fresh))
        XCTAssertFalse(try record(kind: "notify_office").canBookVisit)
        XCTAssertFalse(try record(status: "resolved").canBookVisit)
        XCTAssertFalse(try record(status: "resolved").canResolve)
    }

    func testWhileTheOfficeHasItNothingIsOfferedThatTheServerRefuses() throws {
        let waiting = try record(scheduling: review("open"))
        XCTAssertFalse(waiting.canBookVisit)
        XCTAssertFalse(waiting.canResolve, "The server answers 409 until the review is closed")
        XCTAssertEqual(line(waiting), "The office is picking a time")
    }

    func testTheOfficeBookedIt() throws {
        let booked = try record(scheduling: review("superseded", resolution: #"{"kind":"appointment","appointmentId":"00000000-0000-4000-8000-00000000000a"}"#, appointment: "scheduled"))
        XCTAssertFalse(booked.canBookVisit)
        XCTAssertTrue(booked.canResolve)
        let words = try XCTUnwrap(line(booked))
        XCTAssertTrue(words.hasPrefix("Visit booked for Wed"), words)
        XCTAssertTrue(words.contains("Dec 30"), words)
        // A server that doesn't send the visit beside the review still says it is booked.
        XCTAssertEqual(line(try record(scheduling: review("superseded"))), "Visit booked")
    }

    func testTheOfficeClosedItWithItsReason() throws {
        func closed(_ code: String) throws -> FieldFollowUpRecord {
            try record(scheduling: review("resolved", resolution: #"{"kind":"no_action","reasonCode":"\#(code)"}"#))
        }
        XCTAssertEqual(line(try closed("customer_declined")), "Closed by the office without a visit: Customer doesn\u{2019}t want the visit")
        XCTAssertEqual(line(try closed("already_done")), "Closed by the office without a visit: Already done")
        XCTAssertFalse(try closed("customer_declined").canBookVisit, "One outcome per follow-up: a second request is refused")
        XCTAssertTrue(try closed("customer_declined").canResolve)
        XCTAssertEqual(line(try record(scheduling: review("resolved"))), "Closed by the office without a visit")
    }

    func testABookedVisitSaysWhatBecameOfIt() throws {
        func direct(_ status: String) throws -> String {
            try XCTUnwrap(line(try record(scheduling: #"{"outcome":"booked","appointment":\#(appointment(status))}"#)))
        }
        XCTAssertTrue(try direct("scheduled").hasPrefix("Visit booked for "))
        XCTAssertTrue(try direct("completed").hasPrefix("Visit done, booked for "))
        XCTAssertTrue(try direct("canceled").hasPrefix("Visit canceled, was booked for "))
    }
}
