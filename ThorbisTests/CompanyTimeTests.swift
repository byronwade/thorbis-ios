import XCTest
@testable import Thorbis

/// A visit belongs to the company, so a phone in another time zone shows and books it by the
/// company's clock and says so. Each test that sets the zone runs start to end on the main actor,
/// so nothing else in the app sees it.
@MainActor
final class CompanyTimeTests: XCTestCase {
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let english = Locale(identifier: "en_US")
    /// 10:30 PM on Saturday in Los Angeles, 1:30 AM on Sunday in New York.
    private let late = "2026-12-27T06:30:00Z"

    override func tearDown() {
        CompanyTime.use(nil)
        super.tearDown()
    }

    private func date(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }
    private func zone(_ name: String) throws -> TimeZone { try XCTUnwrap(TimeZone(identifier: name)) }
    private func freshDefaults() throws -> UserDefaults { try XCTUnwrap(UserDefaults(suiteName: "thorbis.clock.tests.\(UUID().uuidString)")) }

    // MARK: The clock

    func testWithoutACompanyZoneThePhoneDecides() throws {
        CompanyTime.use(nil)
        XCTAssertNil(CompanyTime.known)
        XCTAssertEqual(Calendar.company.timeZone, TimeZone.current)
        XCTAssertFalse(CompanyTime.differs())
        XCTAssertNil(CompanyTime.note())
        XCTAssertEqual(try date(late).clockTime, try date(late).phoneTime)
    }

    func testDaysAndTimesFollowTheCompany() throws {
        let visit = try date(late)
        CompanyTime.use(try zone("America/Los_Angeles"))
        XCTAssertEqual(Calendar.company.component(.day, from: visit), 26)
        XCTAssertTrue(visit.columnTime == "10:30" || visit.columnTime == "22:30")
        XCTAssertTrue(visit.visitLabel(now: visit).hasPrefix("Today"))
        CompanyTime.use(try zone("America/New_York"))
        XCTAssertEqual(Calendar.company.component(.day, from: visit), 27)
        XCTAssertTrue(visit.columnTime == "1:30" || visit.columnTime == "01:30")
    }

    func testTodayIsTheCompanysDay() throws {
        let job = Job(id: "a", customerId: nil, title: "Late call", status: "scheduled", createdAt: nil, updatedAt: nil,
                      allowedTransitions: nil, scheduledFor: late)
        let noonSaturday = try date("2026-12-26T20:00:00Z")
        CompanyTime.use(try zone("America/Los_Angeles"))
        XCTAssertEqual(JobFiltering.schedule([job], range: .today, now: noonSaturday).map(\.id), ["a"])
        CompanyTime.use(try zone("America/New_York"))
        XCTAssertEqual(JobFiltering.schedule([job], range: .today, now: noonSaturday).map(\.id), [])
    }

    func testAPickedTimeIsBookedInTheCompanysTime() throws {
        CompanyTime.use(try zone("America/Los_Angeles"))
        let start = try XCTUnwrap(JobScheduleSelection.date(on: try date("2026-12-26T20:00:00Z"), hour: 8, minute: 0))
        let job = try JSONDecoder().decode(JobRecord.self, from: Data(#"{"id":"\#(actor)","organizationId":"\#(org)","customerId":"\#(actor)","title":"Repair","status":"scheduled","scheduledFor":null,"createdAt":"2026-10-26T12:00:00Z","updatedAt":"2026-10-26T12:00:00Z"}"#.utf8))
        let request = try XCTUnwrap(JobScheduleSelection.request(for: job, selectedDate: start, timeZone: .company))
        XCTAssertEqual(request.scheduledFor, "2026-12-26T16:00:00Z", "8:00 AM in Los Angeles, wherever the phone is")
        XCTAssertEqual(request.timeZone, "America/Los_Angeles")
    }

    func testADayWithoutATimeStaysThatDayInEveryZone() throws {
        for name in ["Pacific/Honolulu", "America/New_York", "Asia/Tokyo", "Pacific/Kiritimati"] {
            CompanyTime.use(try zone(name))
            let day = try XCTUnwrap(EquipmentRecord.day("2026-10-29"))
            XCTAssertEqual(EquipmentRecord.dayString(day), "2026-10-29", name)
            XCTAssertEqual(Calendar.company.component(.day, from: day), 29, name)
        }
        XCTAssertNil(CompanyTime.day("2026-02-30"))
        XCTAssertNil(CompanyTime.day("soon"))
    }

    // MARK: Saying so

    func testTheNoteNamesBothClocksOnlyWhileTheyDiffer() throws {
        let day = try date(late)
        CompanyTime.use(try zone("America/Los_Angeles"))
        XCTAssertEqual(CompanyTime.note(phone: try zone("America/New_York"), at: day, locale: english),
                       "Visit times are in Pacific Time, your company\u{2019}s time. This phone is in Eastern Time.")
        XCTAssertNil(CompanyTime.note(phone: try zone("America/Vancouver"), at: day, locale: english), "Another name for the same time")
    }

    // MARK: Where the zone comes from

    func testTheZoneIsKeptForEachCompany() throws {
        let defaults = try freshDefaults()
        let clock = CompanyClock(defaults: defaults)
        clock.open(org)
        XCTAssertNil(clock.zone)
        XCTAssertTrue(clock.isDue(org))
        clock.heard("America/Denver", for: org)
        XCTAssertEqual(clock.zone?.identifier, "America/Denver")
        XCTAssertEqual(CompanyTime.known?.identifier, "America/Denver")
        XCTAssertFalse(clock.isDue(org))
        XCTAssertTrue(clock.isDue(org, now: Date().addingTimeInterval(CompanyClock.keptFor + 1)))

        let next = CompanyClock(defaults: defaults)
        next.open(org)
        XCTAssertEqual(next.zone?.identifier, "America/Denver", "A cold start without signal")
        next.open("another")
        XCTAssertNil(next.zone)
        XCTAssertNil(CompanyTime.known)
    }

    func testAnAnswerForAnotherCompanyOrAnUnknownZoneChangesNothingOnScreen() throws {
        let clock = CompanyClock(defaults: try freshDefaults())
        clock.open(org)
        clock.heard("America/Denver", for: org)
        clock.heard("Asia/Tokyo", for: "another")
        clock.heard("Moon/Crater", for: org)
        XCTAssertEqual(clock.zone?.identifier, "America/Denver")
        clock.heard(nil, for: org)
        XCTAssertNil(clock.zone, "The company has no zone any more")
        clock.heard("America/Denver", for: org)
        clock.forgetAll()
        XCTAssertNil(clock.zone)
        XCTAssertTrue(clock.isDue(org))
    }

    func testScreensAreDrawnAgainOnlyWhenAForeignZoneIsFirstLearned() throws {
        // One of these is never the phone's own time.
        let here = TimeZone.current.secondsFromGMT()
        let far = try zone(here == 14 * 3600 ? "Pacific/Honolulu" : "Pacific/Kiritimati")
        let clock = CompanyClock(defaults: try freshDefaults())
        clock.open(org)
        clock.heard(far.identifier, for: org)
        XCTAssertEqual(clock.redraws, 1)
        clock.heard(far.identifier, for: org)
        clock.heard("Asia/Tokyo", for: org)
        XCTAssertEqual(clock.redraws, 1, "A later change never takes away what someone is typing")
    }

    // MARK: Asking the server

    private func signedIn(_ capabilities: String, _ replies: [URLProtocolFixture.Reply]) async throws -> (APIClient, SessionController) {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"user":{"id":"\#(actor)","name":"Fixture","email":"fixture@example.invalid"},"session":{"userId":"\#(actor)","activeOrganizationId":"\#(org)","expiresAt":"2099-10-27T12:00:00.000Z"}}"#),
            .init(200, #"[{"id":"\#(org)","name":"Rossi Plumbing"}]"#),
            .init(200, #"{"authority":{"actorId":"\#(actor)","organizationId":"\#(org)","policyVersion":1,"generation":"g"},"capabilities":[\#(capabilities)],"resources":[],"views":[]}"#),
            .init(200, #"{"organizationId":"\#(org)","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{}}"#),
        ] + replies), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: try freshDefaults())
        await session.restore()
        return (api, session)
    }

    private func schedule(_ periods: String) -> URLProtocolFixture.Reply {
        .init(200, #"{"generatedAt":"2026-12-26T12:00:00.000Z","reportVersion":2,"days":[],"backlog":{"unscheduledOpenJobs":0,"overdueScheduledJobs":0},"truncated":false\#(periods)}"#)
    }

    func testATechnicianLearnsTheZoneFromTheScheduleReport() async throws {
        let (api, session) = try await signedIn(#""job.view""#, [schedule(#","timeZone":"America/Denver","periodBasis":"company-day""#)])
        let kept = try freshDefaults(), clock = CompanyClock(defaults: kept)
        clock.open(org)
        await clock.refresh(api: api, session: session)
        XCTAssertEqual(URLProtocolFixture.recorded.last?.url?.path, "/v1/reports/schedule")
        XCTAssertEqual(clock.zone?.identifier, "America/Denver")
        let asked = URLProtocolFixture.recorded.count
        await clock.refresh(api: api, session: session)
        XCTAssertEqual(URLProtocolFixture.recorded.count, asked, "Once a day is enough")
    }

    func testACompanyWithoutAZoneKeepsThePhonesTime() async throws {
        let (api, session) = try await signedIn(#""job.view""#, [schedule(#","timeZone":"UTC","periodBasis":"utc-day""#)])
        let clock = CompanyClock(defaults: try freshDefaults())
        clock.open(org)
        await clock.refresh(api: api, session: session)
        XCTAssertNil(clock.zone)
        XCTAssertFalse(clock.isDue(org))
    }

    func testAServerThatNamesNoZoneChangesNothing() async throws {
        let (api, session) = try await signedIn(#""job.view""#, [schedule("")])
        let clock = CompanyClock(defaults: try freshDefaults())
        clock.open(org)
        await clock.refresh(api: api, session: session)
        XCTAssertNil(clock.zone)
        XCTAssertTrue(clock.isDue(org))
    }

    func testReadingOrSavingTheCompanysSettingsTellsTheClock() async throws {
        let (api, _) = try await signedIn(#""organization.settings.edit""#, [
            .init(200, #"{"organizationId":"\#(org)","facts":[{"factKey":"timezone","label":"Time zone","value":"America/Chicago"}],"catalog":[],"coreReady":true,"missingCore":[]}"#),
            .init(200, "{}"),
        ])
        var heard: [String?] = []
        api.onCompanyTimeZone = { _, name in heard.append(name) }
        _ = try await api.organizationProfile()
        try await api.confirmOrganizationFact("timezone", value: "America/Denver", actorID: actor, organizationID: org)
        XCTAssertEqual(heard, ["America/Chicago", "America/Denver"])
    }

    // MARK: Reports

    func testReportsSayWhatTheirMonthsFollow() {
        func phrase(_ zone: String?, _ basis: String?) -> String { ReportPeriods.phrase("months", timeZone: zone, basis: basis, locale: english) }
        XCTAssertEqual(phrase("America/Los_Angeles", "company-month"), "months in Pacific Time")
        XCTAssertEqual(phrase("UTC", "utc-month"), "months in UTC until you set your time zone in Settings")
        XCTAssertEqual(phrase("UTC", "company-month"), "months in UTC")
        XCTAssertEqual(phrase(nil, nil), "months in UTC", "An older server names no zone")
        XCTAssertEqual(ReportPeriods.phrase("days", timeZone: "America/Denver", basis: "company-day", locale: english), "days in Mountain Time")
    }

    // MARK: Widgets

    func testTheWidgetsFileCarriesTheZoneAndOldFilesStillOpen() throws {
        let snapshot = TodaySnapshot(items: [], writtenAt: Date(timeIntervalSince1970: 0), timeZone: "America/Denver")
        XCTAssertEqual(try JSONDecoder().decode(TodaySnapshot.self, from: JSONEncoder().encode(snapshot)).timeZone, "America/Denver")
        XCTAssertNil(try JSONDecoder().decode(TodaySnapshot.self, from: Data(#"{"items":[],"writtenAt":0}"#.utf8)).timeZone)
    }

    func testTheLockScreenCardShowsTheBookedTimeByTheCompanysClock() throws {
        let booked = try date("2026-12-26T18:30:00Z")
        let card = JobActivityAttributes(jobID: "1", jobNumber: "JOB-1", title: "Leak", customer: "Ann", address: nil,
                                         scheduledFor: booked, timeZone: "America/Los_Angeles")
        XCTAssertTrue(try XCTUnwrap(card.bookedTime).hasPrefix("10:30"))
    }
}
