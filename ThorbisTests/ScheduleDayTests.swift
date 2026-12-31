import XCTest
@testable import Thorbis

/// Schedule on a day that isn't today, and the arrival estimate "On my way" sends.
final class ScheduleDayTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func job(_ id: String, _ status: String, _ time: String?, tech: String? = nil) -> Job {
        Job(id: id, customerId: nil, title: id, status: status, createdAt: nil, updatedAt: nil,
            allowedTransitions: nil, scheduledFor: time, assignedToUserId: tech)
    }

    private func date(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }

    @MainActor
    func testScheduleDropsBothCachedStreetsAndTheReadKeyWhenAccessOrTabChanges() {
        let book = JobAddressBook()
        let visits = [job("stop", "scheduled", "2027-01-08T10:00:00Z")]
        func key(_ tab: String, access: Bool) -> String? {
            ScheduleView.listAddresses(book, tab: tab, canReadCustomers: access)
                .map { _ in JobAddressBook.taskKey(visits, customerAddresses: [:]) }
        }
        let initial = key("Today", access: true)
        XCTAssertNotNil(initial)
        XCTAssertNil(key("Today", access: false))
        XCTAssertNil(key("Map", access: true))
        XCTAssertEqual(key("Today", access: true), initial)
        XCTAssertTrue(ScheduleView.listAddresses(book, tab: "Week", canReadCustomers: true) === book)
    }

    @MainActor
    func testDispatchReadsTodaysAddressesAheadOfTheVisibleWaitingPreview() {
        let booked = job("today", "scheduled", "2027-01-08T10:00:00Z")
        let waiting = (1...35).map { job("waiting-\($0)", "scheduled", nil) }
        let board = DispatchBoardView.addressRows(today: [booked], waiting: waiting, waitingOnly: false)
        XCTAssertEqual(board.map(\.id), ["today", "waiting-1", "waiting-2", "waiting-3"])
        let queue = DispatchBoardView.addressRows(today: [booked], waiting: waiting, waitingOnly: true)
        XCTAssertEqual(queue.map(\.id), waiting.map(\.id))
    }

    func testVisitLeadsWithTheStreetAndKeepsTheWorkAndCustomer() {
        let site = ScheduleVisitLabel(street: " 40 Alder Way ", work: "Check water heater", customer: "G. Soto")
        XCTAssertEqual(site.headline, "40 Alder Way")
        XCTAssertEqual(site.context, "Check water heater · G. Soto")
        XCTAssertEqual(site.spoken(caveat: "Only address on file"),
                       ["40 Alder Way", "Only address on file", "Check water heater", "G. Soto"])
    }

    func testMissingStreetCannotBorrowTheCustomerOrAnnounceAnAddressCaveat() {
        for street in [nil, "", "  \n "] as [String?] {
            let visit = ScheduleVisitLabel(street: street, work: "Find leak", customer: "G. Soto")
            XCTAssertEqual(visit.headline, "Find leak")
            XCTAssertEqual(visit.context, "G. Soto")
            XCTAssertEqual(visit.spoken(caveat: "Only address on file"), ["Find leak", "G. Soto"])
        }
    }

    func testAnOfflineDriveMovesTheBookedVisitToNowWithoutChangingTheJob() {
        let earlier = job("early", "scheduled", "2027-01-08T09:00:00Z")
        let driving = job("later", "dispatched", "2027-01-08T11:00:00Z")
        let later = [earlier, driving]
        let lead = ScheduleLead.activeVisit(in: later) { $0 == driving.id ? "en_route" : nil }
        XCTAssertEqual(lead, driving)
        XCTAssertEqual(lead?.status, "dispatched")
        XCTAssertEqual(ScheduleLead.remainingTitle(open: later, lead: driving), "Other visits")
        XCTAssertNil(ScheduleLead.activeVisit(in: later) { _ in "completed" })
        XCTAssertNil(ScheduleLead.activeVisit(in: later) { _ in nil })
    }

    func testAQueuedVisitNeverDisplacesConfirmedWorkOrReopensFinishedWork() {
        let booked = job("early", "scheduled", "2027-01-08T09:00:00Z")
        let active = job("active", "arrived", "2027-01-08T11:00:00Z")
        let done = job("done", "completed", "2027-01-08T07:00:00Z")
        XCTAssertEqual(ScheduleLead.activeVisit(in: [booked, active]) { _ in "en_route" }, active)
        XCTAssertNil(ScheduleLead.activeVisit(in: [done]) { _ in "en_route" })
    }

    func testEarlierBookingsDoNotAppearUnderLaterToday() {
        let early = job("early", "scheduled", "2027-01-08T10:00:00Z")
        let active = job("active", "in_progress", "2027-01-08T12:00:00Z")
        XCTAssertEqual(ScheduleLead.remainingTitle(open: [early, active], lead: active), "Other visits")
        XCTAssertEqual(ScheduleLead.remainingTitle(open: [early, active], lead: early), "Later today")
    }

    func testAChosenDayListsWhatWasBookedAndWhatWasDone() throws {
        let jobs = [
            job("late", "scheduled", "2027-01-08T15:00:00Z", tech: "a"),
            job("early", "completed", "2027-01-08T00:00:00Z", tech: "b"),
            job("called-off", "canceled", "2027-01-08T10:00:00Z", tech: "a"),
            job("next-day", "scheduled", "2027-01-09T00:00:00Z", tech: "a"),
            job("no-time", "scheduled", nil, tech: "a")
        ]
        let day = try date("2027-01-08T18:00:00Z")
        XCTAssertEqual(JobFiltering.booked(jobs, on: day, calendar: calendar).map(\.id), ["early", "late"])
        XCTAssertEqual(JobFiltering.booked(jobs, on: day, assignedTo: "a", calendar: calendar).map(\.id), ["late"])
        XCTAssertTrue(JobFiltering.booked(jobs, on: try date("2027-01-20T12:00:00Z"), calendar: calendar).isEmpty)
    }

    func testAWeekHoldsItsFirstMomentAndNotTheNextWeeks() throws {
        let span = DateInterval(start: try date("2027-01-03T00:00:00Z"), end: try date("2027-01-10T00:00:00Z"))
        let jobs = [job("first", "scheduled", "2027-01-03T00:00:00Z"), job("last", "completed", "2027-01-09T23:30:00Z"),
                    job("after", "scheduled", "2027-01-10T00:00:00Z")]
        XCTAssertEqual(JobFiltering.booked(jobs, in: span).map(\.id), ["first", "last"])
    }

    func testTheArrivalEstimateComesFromTheDriveUntilTheTechPicks() {
        // Rounded up to the next five, so the customer is not told a time that is already tight.
        XCTAssertEqual(ArrivalEstimate.drive.sent(drive: 18), 20)
        XCTAssertEqual(ArrivalEstimate.drive.sent(drive: 20), 20)
        XCTAssertEqual(ArrivalEstimate.drive.sent(drive: 1), 5)
        XCTAssertNil(ArrivalEstimate.drive.sent(drive: nil), "No drive time, no promise")
        XCTAssertNil(ArrivalEstimate.drive.sent(drive: 400), "The server takes at most four hours")
        XCTAssertEqual(ArrivalEstimate.minutes(45).sent(drive: 18), 45)
        XCTAssertNil(ArrivalEstimate.none.sent(drive: 18))
        XCTAssertEqual(ArrivalEstimate.drive.words(drive: 18), "20 min")
        XCTAssertEqual(ArrivalEstimate.none.words(drive: 18), "None")
    }
}
