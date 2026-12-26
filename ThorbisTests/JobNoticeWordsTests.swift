import XCTest
@testable import Thorbis

/// What a job says about who was told, one sentence for each notice.
final class JobNoticeWordsTests: XCTestCase {
    private func notice(_ stage: String?, _ status: String = "sent", reason: String? = nil, role: String = "customer", at: String = "not a date") -> JobNoticeStatus {
        JobNoticeStatus(id: "n", role: role, channel: "email", stage: stage, status: status, reason: reason,
                        scheduledFor: at, currentCycle: true, createdAt: "2026-12-26T12:00:00.000Z")
    }

    func testTheTwoNewStagesReadAsSentences() {
        XCTAssertEqual(notice("taken_off", role: "technician").sentence, "Told this job is no longer theirs.")
        XCTAssertEqual(notice("reminder").sentence, "Reminded of the visit.")
        XCTAssertEqual(notice("reminder", "queued").sentence, "Will be reminded of the visit.")
        XCTAssertEqual(notice("reminder", "canceled", reason: "visit_under_way").sentence, "Not reminded of the visit: the visit had started.")
        XCTAssertEqual(notice("taken_off", "missing_contact", reason: "no_email").sentence, "Not told this job is no longer theirs: no email address.")
    }

    func testTheVisitIsNamedByItsDay() {
        let words = notice(nil, at: "2026-12-26T17:00:00.000Z").sentence
        XCTAssertTrue(words.hasPrefix("Told about the visit on Dec "), words)
        XCTAssertTrue(words.contains(" at "), words)
    }

    func testAnUnknownStageOrReasonNeverShowsItsCode() {
        let words = notice("some_new_stage", "failed", reason: "some_new_reason").sentence
        XCTAssertEqual(words, "Not told about the visit: it could not be sent.")
        XCTAssertEqual(notice("en_route", "unresolved").sentence, "May not have been told the technician is on the way.")
    }

    func testTheDeliveryLogSaysWhyANoticeWasHeldBack() {
        func log(_ status: String, _ reason: String?) -> NoticeDelivery {
            NoticeDelivery(id: "d", role: "customer", channel: "email", status: status, reason: reason, subject: "S", updatedAt: "2026-12-26T12:00:00.000Z")
        }
        XCTAssertEqual(log("canceled", "booking_changed").heldBackNote, "Not sent; the visit changed first")
        XCTAssertEqual(log("canceled", "already_told").heldBackNote, "Not sent; they already know this time")
        XCTAssertEqual(log("canceled", "visit_under_way").heldBackNote, "Not sent; the visit had already started")
        XCTAssertEqual(log("canceled", "preference_off").heldBackNote, "Stopped because this channel is off")
        XCTAssertNil(log("canceled", nil).heldBackNote)
        XCTAssertNil(log("sent", nil).heldBackNote)
    }
}
