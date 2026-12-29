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
