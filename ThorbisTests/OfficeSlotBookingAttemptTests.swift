import XCTest
@testable import Thorbis

/// One booking id per waiting follow-up, kept by the queue across Schedule sheets until the server
/// books it, and the words each answer shows. One test per state change. The server behaviour
/// these follow is in domains/scheduling authority.ts bookAppointment and resolveNoAction.
final class OfficeSlotBookingAttemptTests: XCTestCase {
    private let intent = UUID(uuidString: "018F0000-0000-7000-8000-0000000000C7")!
    private let id = "018f0000-0000-7000-8000-0000000000c7"
    private let two = OfficeSlotWindow(startsAt: "2026-11-25T14:00:00.000Z", endsAt: "2026-11-25T16:00:00.000Z")
    private let four = OfficeSlotWindow(startsAt: "2026-11-25T16:00:00.000Z", endsAt: "2026-11-25T18:00:00.000Z")
    private let six = OfficeSlotWindow(startsAt: "2026-11-25T18:00:00.000Z", endsAt: "2026-11-25T20:00:00.000Z")
    private func label(_ window: OfficeSlotWindow) -> String { window == two ? "2 PM" : window == four ? "4 PM" : "6 PM" }
    private let lost = "This follow-up was already booked. Your first try was for 2 PM. This try, for 4 PM, didn\u{2019}t book another visit. The list has been read again."
    private let alreadyBooked = "This follow-up was already booked. The list has been read again."

    private func attempt() -> OfficeSlotBookingAttempt { OfficeSlotBookingAttempt(intent: intent) }

    func testBookSendsTheAttemptsIdAndASecondTapSendsNothing() throws {
        var a = attempt()
        let request = a.request(decisionVersion: 2, window: two)
        XCTAssertEqual(request, OfficeSlotBookRequest(expectedDecisionVersion: 2, intentId: id, plannedWindow: two))
        XCTAssertNil(a.request(decisionVersion: 2, window: two))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(XCTUnwrap(request))) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["expectedDecisionVersion", "intentId", "plannedWindow"])
    }

    func testBookedEndsTheSheet() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        XCTAssertNil(a.settle(.booked, label: label))
        XCTAssertEqual(a.phase, .booked)
        XCTAssertNil(a.request(decisionVersion: 2, window: two))
    }

    func testNoAnswerIsUnconfirmedAndNeverSaysItFailed() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        XCTAssertEqual(a.settle(.noAnswer, label: label), OfficeSlotBookingAttempt.noAnswerMessage)
        XCTAssertEqual(a.phase, .unconfirmed(first: two))
        XCTAssertFalse((a.words ?? "").contains("Could not"))
    }

    func testBookingAgainAfterNoAnswerSendsTheSameRequestAndAReplaySaysBooked() {
        var a = attempt()
        let first = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        XCTAssertEqual(a.request(decisionVersion: 2, window: two), first)
        XCTAssertNil(a.settle(.booked, label: label))
        XCTAssertEqual(a.phase, .booked)
    }

    func testAnotherNoAnswerKeepsTheFirstTime() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        XCTAssertEqual(a.request(decisionVersion: 2, window: four)?.intentId, id)
        XCTAssertEqual(a.settle(.noAnswer, label: label), OfficeSlotBookingAttempt.noAnswerMessage)
        XCTAssertEqual(a.phase, .unconfirmed(first: two))
        XCTAssertEqual(a.request(decisionVersion: 2, window: six)?.intentId, id)
        XCTAssertEqual(a.settle(.alreadyUsed, label: label),
                       "This follow-up was already booked. Your first try was for 2 PM. This try, for 6 PM, didn\u{2019}t book another visit. The list has been read again.")
    }

    func testANewTimeAfterNoAnswerThatWasAlreadyUsedNamesTheFirstTime() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        _ = a.request(decisionVersion: 2, window: four)
        let words = a.settle(.alreadyUsed, label: label)
        XCTAssertEqual(words, lost)
        XCTAssertFalse((words ?? "").contains("Booked:"))
        XCTAssertEqual(a.phase, .alreadyBooked)
    }

    func testTheSameTimeAfterNoAnswerThatWasAlreadyUsedSaysOnlyThatItWasAlreadyBooked() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        _ = a.request(decisionVersion: 2, window: two)
        // The visit may well be at 2 PM (another person booked that time), so no time is named.
        let words = a.settle(.alreadyUsed, label: label)
        XCTAssertEqual(words, alreadyBooked)
        XCTAssertFalse((words ?? "").contains("2 PM"))
        XCTAssertEqual(a.phase, .alreadyBooked)
    }

    func testAFirstTryThatWasAlreadyUsedSaysItWasAlreadyBookedAndNamesNoTime() {
        // Two people opened the same follow-up and both kept the asked-for 2 PM; the other booked it.
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        let words = a.settle(.alreadyUsed, label: label)
        XCTAssertEqual(words, alreadyBooked)
        XCTAssertFalse((words ?? "").contains("2 PM"))
        XCTAssertFalse((words ?? "").contains("was not"))
        XCTAssertEqual(a.phase, .alreadyBooked)
    }

    func testAnAttemptKeptByTheQueueSurvivesClosingTheSheet() {
        var store = OfficeSlotBookingAttempts()
        // First sheet: Book at 2 PM, no answer.
        var first = store.attempt(for: "review-1")
        let sentFirst = first.request(decisionVersion: 2, window: two)
        store.keep(first, for: "review-1")
        var settled = first
        XCTAssertEqual(settled.settle(.noAnswer, label: label), OfficeSlotBookingAttempt.noAnswerMessage)
        store.keep(settled, for: "review-1")
        // Cancel, then Schedule on the same row: the new sheet reads the same attempt.
        var second = store.attempt(for: "review-1")
        XCTAssertEqual(second.phase, .unconfirmed(first: two))
        XCTAssertEqual(second.request(decisionVersion: 2, window: two), sentFirst)
        // The server replays the booking the first try made: the sheet says Booked.
        XCTAssertNil(second.settle(.booked, label: label))
        // Another follow-up gets its own id.
        let other = store.attempt(for: "review-2")
        XCTAssertNotEqual(other.intentId, sentFirst?.intentId)
    }

    func testTheQueueDropsItsAttemptsWhenTheWorkspaceChanges() {
        var store = OfficeSlotBookingAttempts()
        var a = store.attempt(for: "review-1")
        _ = a.request(decisionVersion: 2, window: two)
        store.keep(a, for: "review-1")
        store.removeAll()
        // A late answer for the old workspace is not put back.
        a.settle(.noAnswer, label: label)
        store.keep(a, for: "review-1")
        let fresh = store.attempt(for: "review-1")
        XCTAssertNotEqual(fresh.intentId, a.intentId)
        XCTAssertEqual(fresh.phase, .fresh)
        XCTAssertNil(fresh.sending)
    }

    func testARefusedFirstTryLeavesTheNextTryFresh() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        XCTAssertEqual(a.settle(.refused("appointment capacity is unavailable for this office review"), label: label),
                       "Could not book this follow-up: appointment capacity is unavailable for this office review. The list has been read again.")
        XCTAssertEqual(a.phase, .fresh)
        // The server writes nothing for a refused request, so the same id is free again.
        XCTAssertEqual(a.request(decisionVersion: 2, window: four),
                       OfficeSlotBookRequest(expectedDecisionVersion: 2, intentId: id, plannedWindow: four))
        a.settle(.noAnswer, label: label)
        XCTAssertEqual(a.phase, .unconfirmed(first: four))
    }

    func testARefusalAfterNoAnswerStaysUnconfirmed() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        _ = a.request(decisionVersion: 2, window: four)
        XCTAssertEqual(a.settle(.refused("appointment capacity is unavailable for this office review"), label: label),
                       "Thorbis turned down this try: appointment capacity is unavailable for this office review. Your first try, for 2 PM, may still have gone through. Use the original time and tap Book visit to check.")
        XCTAssertEqual(a.phase, .unconfirmed(first: two))
    }

    // A refusal while unconfirmed reads the follow-up once: the refusal may have come before the
    // server looked for the booking the first try made. On the server deployed now that includes
    // any change to the job; after the replay change (BYR-1878) an exact retry is answered with the
    // booking, and only the rights, the version, a close or a missing job still come first.
    private let reviewId = "018f0000-0000-7000-8000-000000000066"
    private let jobChanged = "office review job facts are no longer current"
    private func review(_ status: String, _ kind: String? = nil, id: String? = nil) -> OfficeSlotReview {
        OfficeSlotReview(id: id ?? reviewId, sourceJobId: "018f0000-0000-7000-8000-000000002214", serviceNeed: "Capacitor check",
                         status: status, resolutionKind: kind)
    }
    private func refusedAfterNoAnswer() -> OfficeSlotBookingAttempt {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.refused(jobChanged), label: label)
        return a
    }
    private var refusedWords: String {
        "Thorbis turned down this try: \(jobChanged). Your first try, for 2 PM, may still have gone through. Use the original time and tap Book visit to check."
    }

    func testARefusalWhileUnconfirmedNeedsOneCheckAndNothingElseDoes() {
        XCTAssertTrue(refusedAfterNoAnswer().needsCheck)
        var a = attempt()
        XCTAssertFalse(a.needsCheck)
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        _ = a.request(decisionVersion: 2, window: two)
        // While a request is in flight there is nothing to check.
        XCTAssertFalse(a.needsCheck)
        var booked = refusedAfterNoAnswer()
        booked.check(.read(review("superseded", "appointment")), reviewId: reviewId)
        XCTAssertFalse(booked.needsCheck)
    }

    func testACheckThatFindsItBookedSaysAlreadyBookedNamesNoTimeAndSendsNothing() {
        var a = refusedAfterNoAnswer()
        a.check(.read(review("superseded", "appointment")), reviewId: reviewId)
        XCTAssertEqual(a.phase, .alreadyBooked)
        XCTAssertEqual(a.words, alreadyBooked)
        XCTAssertFalse((a.words ?? "").contains("2 PM"))
        XCTAssertTrue(a.isDone)
        XCTAssertNil(a.request(decisionVersion: 2, window: two))
        XCTAssertEqual(a.words, alreadyBooked)
    }

    func testACheckThatFindsItClosedSaysClosedAndSendsNothing() {
        var a = refusedAfterNoAnswer()
        a.check(.read(review("resolved", "no_action")), reviewId: reviewId)
        XCTAssertEqual(a.phase, .closed)
        XCTAssertEqual(a.words, "This follow-up was closed without a visit. The list has been read again.")
        XCTAssertEqual(a.words, OfficeSlotBookingAttempt.checkedClosedMessage)
        XCTAssertTrue(a.isDone)
        XCTAssertNil(a.request(decisionVersion: 2, window: two))
        // Nothing can be in flight once it is closed, so a stray settle changes nothing.
        XCTAssertNil(a.settle(.noAnswer, label: label))
        XCTAssertEqual(a.phase, .closed)
    }

    func testACheckThatFindsItStillOpenKeepsTheRefusalWords() {
        var a = refusedAfterNoAnswer()
        a.check(.read(review("open")), reviewId: reviewId)
        XCTAssertEqual(a.phase, .unconfirmed(first: two))
        XCTAssertEqual(a.words, refusedWords)
        // The same id is sent again on the next tap.
        XCTAssertEqual(a.request(decisionVersion: 2, window: two)?.intentId, id)
    }

    func testACheckThatCannotReadTheFollowUpSaysSoAndStaysUnconfirmed() {
        let unread = "\(refusedWords) The follow-up couldn\u{2019}t be read to check."
        // 403, 404 or no answer.
        var a = refusedAfterNoAnswer()
        a.check(.unread, reviewId: reviewId)
        XCTAssertEqual(a.phase, .unconfirmed(first: two))
        XCTAssertEqual(a.words, unread)
        // An answer about another review.
        var b = refusedAfterNoAnswer()
        b.check(.read(review("superseded", "appointment", id: "018f0000-0000-7000-8000-000000000099")), reviewId: reviewId)
        XCTAssertEqual(b.phase, .unconfirmed(first: two))
        XCTAssertEqual(b.words, unread)
        // A closed review whose resolution could not be read says nothing about how it was closed.
        var c = refusedAfterNoAnswer()
        c.check(.read(review("superseded")), reviewId: reviewId)
        XCTAssertEqual(c.phase, .unconfirmed(first: two))
        XCTAssertEqual(c.words, unread)
        XCTAssertEqual(c.request(decisionVersion: 2, window: two)?.intentId, id)
    }

    func testCheckingTheSameRefusalTwiceSaysCouldntReadOnce() {
        let unread = "\(refusedWords) The follow-up couldn\u{2019}t be read to check."
        var a = refusedAfterNoAnswer()
        a.check(.unread, reviewId: reviewId)
        a.check(.unread, reviewId: reviewId)
        XCTAssertEqual(a.words, unread)
        // The next refusal starts from its own words and is checked afresh.
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.refused(jobChanged), label: label)
        XCTAssertEqual(a.words, refusedWords)
        a.check(.unread, reviewId: reviewId)
        XCTAssertEqual(a.words, unread)
    }

    func testACheckChangesNothingUnlessUnconfirmed() {
        var fresh = attempt()
        _ = fresh.request(decisionVersion: 2, window: two)
        fresh.settle(.refused(jobChanged), label: label)
        let before = fresh
        fresh.check(.read(review("superseded", "appointment")), reviewId: reviewId)
        XCTAssertEqual(fresh, before)
        var used = attempt()
        _ = used.request(decisionVersion: 2, window: two)
        used.settle(.alreadyUsed, label: label)
        used.check(.read(review("resolved", "no_action")), reviewId: reviewId)
        XCTAssertEqual(used.phase, .alreadyBooked)
        XCTAssertEqual(used.words, alreadyBooked)
    }

    func testACheckThatFindsItClosedSaysTheFollowUpOnTheJobIsStillOpen() {
        // The web's words for the same state (office-review-dialog.tsx): closing without a visit
        // leaves the job's follow-up open, so the sheet says where to resolve it.
        var a = refusedAfterNoAnswer()
        a.check(.read(review("resolved", "no_action")), reviewId: reviewId)
        XCTAssertEqual(a.sheetWords,
                       "This follow-up was closed without a visit. The list has been read again. The follow-up on the job is still open. Resolve it on the job.")
        a.noteReread(listRead: false)
        XCTAssertEqual(a.sheetWords,
                       "This follow-up was closed without a visit. The list couldn\u{2019}t be read again. The follow-up on the job is still open. Resolve it on the job.")
        // Every other state shows its words as they are.
        var booked = refusedAfterNoAnswer()
        booked.check(.read(review("superseded", "appointment")), reviewId: reviewId)
        XCTAssertEqual(booked.sheetWords, alreadyBooked)
        XCTAssertEqual(refusedAfterNoAnswer().sheetWords, refusedWords)
        XCTAssertNil(attempt().sheetWords)
        // While a request is in flight the last answer's words are not this try's.
        var sending = refusedAfterNoAnswer()
        _ = sending.request(decisionVersion: 2, window: two)
        XCTAssertNil(sending.sheetWords)
    }

    // The Schedule sheet opened again after no answer (the web's officeReviewDialogPlan).
    private let askedReview = OfficeSlotReview(
        id: "018f0000-0000-7000-8000-000000000066", sourceJobId: "018f0000-0000-7000-8000-000000002214",
        requestedWindow: OfficeSlotWindow(startsAt: "2026-11-26T09:00:00.000Z", endsAt: "2026-11-26T10:00:00.000Z"),
        serviceNeed: "Capacitor check")
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    private let now = ISO8601DateFormatter().date(from: "2026-11-25T12:10:00Z")!

    func testASheetOpenedAgainAfterNoAnswerStartsOnTheFirstTrysTimeAndLength() throws {
        var store = OfficeSlotBookingAttempts()
        var first = store.attempt(for: askedReview.id)
        // A fresh attempt opens where the follow-up asks: its own time and length.
        let asked = first.openingPlan(for: askedReview, now: now, calendar: utc)
        XCTAssertEqual(asked.start, ISO8601DateFormatter().date(from: "2026-11-26T09:00:00Z"))
        XCTAssertEqual(asked.minutes, 60)
        // Book 2 PM for two hours; no answer.
        let sent = try XCTUnwrap(first.request(decisionVersion: 2, window: two))
        store.keep(first, for: askedReview.id)
        first.settle(.noAnswer, label: label)
        store.keep(first, for: askedReview.id)
        // Cancel, then Schedule again: the sheet opens on 2 PM and two hours, not the asked-for time.
        var again = store.attempt(for: askedReview.id)
        let plan = again.openingPlan(for: askedReview, now: now, calendar: utc)
        XCTAssertEqual(plan.start, ISO8601DateFormatter().date(from: "2026-11-25T14:00:00Z"))
        XCTAssertEqual(plan.minutes, 120)
        XCTAssertEqual(again.sheetWords, OfficeSlotBookingAttempt.noAnswerMessage)
        let original = try XCTUnwrap(again.firstAttemptPlan)
        XCTAssertEqual(original.window, two)
        XCTAssertEqual(original.start, plan.start)
        XCTAssertEqual(original.minutes, plan.minutes)
        // So Book visit, untouched, sends exactly the first request: the same id and the same window.
        let window = try XCTUnwrap(OfficeSlotRules.plannedWindow(start: plan.start, minutes: plan.minutes))
        XCTAssertEqual(window, two)
        XCTAssertEqual(again.request(decisionVersion: 2, window: window), sent)
        again.settle(.booked, label: label)
        XCTAssertNil(again.firstAttemptPlan, "A confirmed visit no longer offers to restore the proposal")
    }

    func testTheFirstTrysTimeStaysAfterARefusalAndGoesOnceItIsSettled() {
        // Refused while unconfirmed, and the read found it still open: still the first try's time.
        var open = refusedAfterNoAnswer()
        open.check(.read(review("open")), reviewId: reviewId)
        XCTAssertEqual(open.openingPlan(for: askedReview, now: now, calendar: utc).start,
                       ISO8601DateFormatter().date(from: "2026-11-25T14:00:00Z"))
        // Already booked: nothing more is sent, so the sheet opens where the follow-up asks.
        var booked = refusedAfterNoAnswer()
        booked.check(.read(review("superseded", "appointment")), reviewId: reviewId)
        XCTAssertEqual(booked.openingPlan(for: askedReview, now: now, calendar: utc).start,
                       ISO8601DateFormatter().date(from: "2026-11-26T09:00:00Z"))
        // A refused first try kept nothing to check.
        var refused = attempt()
        _ = refused.request(decisionVersion: 2, window: four)
        refused.settle(.refused("appointment capacity is unavailable for this office review"), label: label)
        XCTAssertEqual(refused.openingPlan(for: askedReview, now: now, calendar: utc).minutes, 60)
        // A first try whose window can't be read falls back to the follow-up's own plan.
        var unreadable = attempt()
        _ = unreadable.request(decisionVersion: 2, window: OfficeSlotWindow(startsAt: "soon", endsAt: "later"))
        unreadable.settle(.noAnswer, label: { _ in "the time you picked" })
        XCTAssertEqual(unreadable.openingPlan(for: askedReview, now: now, calendar: utc).start,
                       ISO8601DateFormatter().date(from: "2026-11-26T09:00:00Z"))
    }

    func testNoVisitNeededIsOffOnceTheFollowUpIsKnownBookedOrClosed() {
        // Open while nothing is settled, after no answer and after a refusal.
        XCTAssertTrue(attempt().offersNoVisit(busy: false, offline: false))
        XCTAssertTrue(refusedAfterNoAnswer().offersNoVisit(busy: false, offline: false))
        // Never while a request is out or offline.
        XCTAssertFalse(attempt().offersNoVisit(busy: true, offline: false))
        XCTAssertFalse(attempt().offersNoVisit(busy: false, offline: true))
        // Already booked (by the server's answer or by the read) or closed: the server would only refuse.
        var used = attempt()
        _ = used.request(decisionVersion: 2, window: two)
        used.settle(.alreadyUsed, label: label)
        XCTAssertFalse(used.offersNoVisit(busy: false, offline: false))
        var booked = refusedAfterNoAnswer()
        booked.check(.read(review("superseded", "appointment")), reviewId: reviewId)
        XCTAssertFalse(booked.offersNoVisit(busy: false, offline: false))
        var closed = refusedAfterNoAnswer()
        closed.check(.read(review("resolved", "no_action")), reviewId: reviewId)
        XCTAssertFalse(closed.offersNoVisit(busy: false, offline: false))
        var made = attempt()
        _ = made.request(decisionVersion: 2, window: two)
        made.settle(.booked, label: label)
        XCTAssertFalse(made.offersNoVisit(busy: false, offline: false))
    }

    func testTheWordsSayTheListWasReadAgainOnlyWhenItWas() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.refused("appointment capacity is unavailable for this office review"), label: label)
        var read = a
        read.noteReread(listRead: true)
        XCTAssertEqual(read.words, "Could not book this follow-up: appointment capacity is unavailable for this office review. The list has been read again.")
        a.noteReread(listRead: false)
        XCTAssertEqual(a.words, "Could not book this follow-up: appointment capacity is unavailable for this office review. The list couldn\u{2019}t be read again.")
        var closed = refusedAfterNoAnswer()
        closed.check(.read(review("resolved", "no_action")), reviewId: reviewId)
        closed.noteReread(listRead: false)
        XCTAssertEqual(closed.words, "This follow-up was closed without a visit. The list couldn\u{2019}t be read again.")
        // Words that never said the list was read stay as they are.
        var unconfirmed = refusedAfterNoAnswer()
        unconfirmed.noteReread(listRead: false)
        XCTAssertEqual(unconfirmed.words, refusedWords)
        XCTAssertEqual(OfficeSlotBookingAttempt.wordsAfterReread(OfficeSlotBookingAttempt.noAnswerMessage, listRead: false),
                       OfficeSlotBookingAttempt.noAnswerMessage)
    }

    func testTheStoreSaysWhetherItKeptTheAttempt() {
        var store = OfficeSlotBookingAttempts()
        var a = store.attempt(for: "review-1")
        _ = a.request(decisionVersion: 2, window: two)
        XCTAssertTrue(store.keep(a, for: "review-1"))
        store.removeAll()
        // A late answer for a store that was cleared is not put back, so nothing is read for it.
        a.settle(.noAnswer, label: label)
        XCTAssertFalse(store.keep(a, for: "review-1"))
    }

    func testOnceAlreadyBookedNothingMoreIsSent() {
        var a = attempt()
        _ = a.request(decisionVersion: 2, window: two)
        a.settle(.noAnswer, label: label)
        _ = a.request(decisionVersion: 2, window: four)
        a.settle(.alreadyUsed, label: label)
        XCTAssertNil(a.request(decisionVersion: 2, window: four))
        XCTAssertEqual(a.words, lost)
    }

    func testAnAnswerWithNothingInFlightChangesNothing() {
        var a = attempt()
        XCTAssertNil(a.settle(.booked, label: label))
        XCTAssertEqual(a.phase, .fresh)
    }

    func testEachAttemptMakesItsOwnLowercaseId() {
        XCTAssertNotEqual(OfficeSlotBookingAttempt().intentId, OfficeSlotBookingAttempt().intentId)
        let made = OfficeSlotBookingAttempt().intentId
        XCTAssertEqual(made, made.lowercased())
        XCTAssertNotNil(UUID(uuidString: made))
    }

    func testSortsTheErrorsTheAPIClientThrows() {
        let used = Problem(title: "conflict", status: 409, detail: OfficeSlotBookingAttempt.alreadyUsedDetail, category: "conflict")
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: used), .alreadyUsed)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "conflict", status: 409, detail: "office review is already closed", category: "conflict")),
                       .refused("office review is already closed"))
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "authorization", status: 403, detail: "not permitted: job.assign (no_grant)", category: "authorization")),
                       .refused("Your role can\u{2019}t do this. Ask your office for access."))
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "validation", status: 400, detail: "invalid office appointment request", category: "validation")),
                       .refused("invalid office appointment request"))
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "not found", status: 404, detail: nil, category: "not_found")), .refused("This was moved or deleted. Go back and refresh."))
        for status in [408, 429, 500, 502, 503] {
            XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "x", status: status, detail: "y")), .noAnswer, "\(status)")
        }
        // The book route answers 201 only for a booking it made or replayed. A 200 that can't be read
        // could be a Wi-Fi sign-in page, so it is no answer.
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "Invalid API response", status: 201, detail: "x")), .booked)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "Invalid API response", status: 200, detail: "x")), .noAnswer)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "Network error", status: nil, detail: "x")), .noAnswer)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "Network error", status: nil, detail: "x", neverSent: true)), .noAnswer)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: URLError(.timedOut)), .noAnswer)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: URLError(.notConnectedToInternet)), .noAnswer)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: CancellationError()), .noAnswer)
        XCTAssertEqual(OfficeSlotBookingAttempt.answer(for: Problem(title: "x", status: 500, detail: OfficeSlotBookingAttempt.alreadyUsedDetail)), .noAnswer)
    }

    func testNoVisitNeededWords() {
        XCTAssertEqual(OfficeSlotCloseWords.answer(for: Problem(title: "conflict", status: 409, detail: "office review is already closed", category: "conflict")),
                       .refused("office review is already closed"))
        XCTAssertEqual(OfficeSlotCloseWords.answer(for: URLError(.networkConnectionLost)), .noAnswer)
        XCTAssertEqual(OfficeSlotCloseWords.answer(for: CancellationError()), .noAnswer)
        XCTAssertEqual(OfficeSlotCloseWords.words(.noAnswer, stillWaiting: true), OfficeSlotCloseWords.noAnswerMessage)
        XCTAssertEqual(OfficeSlotCloseWords.words(.noAnswer, stillWaiting: false), OfficeSlotCloseWords.noAnswerMessage)
        XCTAssertEqual(OfficeSlotCloseWords.words(.refused("office review decision version is no longer current"), stillWaiting: false),
                       "This follow-up is no longer waiting. The list has been read again.")
        XCTAssertEqual(OfficeSlotCloseWords.words(.refused("office review job is no longer current"), stillWaiting: true),
                       "Could not close this follow-up: office review job is no longer current. The list has been read again.")
        XCTAssertEqual(OfficeSlotCloseWords.words(.refused("office review job is no longer current"), stillWaiting: true, listRead: false),
                       "Could not close this follow-up: office review job is no longer current. The list couldn\u{2019}t be read again.")
        XCTAssertEqual(OfficeSlotCloseWords.words(.noAnswer, stillWaiting: true, listRead: false), OfficeSlotCloseWords.noAnswerMessage)
    }
}
