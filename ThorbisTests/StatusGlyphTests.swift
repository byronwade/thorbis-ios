import XCTest
@testable import Thorbis

final class StatusGlyphTests: XCTestCase {
    func testEveryJobStatusMapsToALinearRing() {
        XCTAssertEqual(StatusTone(jobStatus: "draft"), .unscheduled)
        XCTAssertEqual(StatusTone(jobStatus: "scheduled"), .scheduled)
        XCTAssertEqual(StatusTone(jobStatus: "scheduled", hasTime: false), .unscheduled)
        XCTAssertEqual(StatusTone(jobStatus: "dispatched"), .dispatched)
        XCTAssertEqual(StatusTone(jobStatus: "en_route"), .dispatched)
        XCTAssertEqual(StatusTone(jobStatus: "arrived"), .inProgress)
        XCTAssertEqual(StatusTone(jobStatus: "in_progress"), .inProgress)
        XCTAssertEqual(StatusTone(jobStatus: "paused"), .paused)
        XCTAssertEqual(StatusTone(jobStatus: "completed"), .done)
        XCTAssertEqual(StatusTone(jobStatus: "canceled"), .cancelled)
    }

    func testRingFillsInLinearOrder() {
        XCTAssertEqual(StatusTone.unscheduled.fill, 0)
        XCTAssertEqual(StatusTone.scheduled.fill, 0)
        XCTAssertEqual(StatusTone.dispatched.fill, 0.25)
        XCTAssertEqual(StatusTone.inProgress.fill, 0.5)
        XCTAssertEqual(StatusTone.paused.fill, 0.5)
        XCTAssertEqual(StatusTone.done.fill, 1)
        XCTAssertEqual(StatusTone.done.mark, "checkmark")
        XCTAssertEqual(StatusTone.cancelled.mark, "xmark")
        XCTAssertEqual(StatusTone.attention.mark, "exclamationmark")
    }

    /// "Status is not a rainbow": work that is simply on its way is a word with no dot, and the
    /// accent is never a status.
    @MainActor
    func testOnlyAStateWorthALookGetsADot() {
        for status in ["draft", "scheduled", "dispatched", "en_route", "canceled"] {
            XCTAssertNil(StatusWord.jobTint(status), status)
        }
        XCTAssertEqual(StatusWord.jobTint("in_progress"), Theme.statusLive)
        XCTAssertEqual(StatusWord.jobTint("arrived"), Theme.statusLive)
        XCTAssertEqual(StatusWord.jobTint("paused"), Theme.statusPaused)
        XCTAssertEqual(StatusWord.jobTint("completed"), Theme.statusDone)
        XCTAssertNil(StatusTone(estimateStatus: "sent").dot)
        XCTAssertEqual(StatusTone(estimateStatus: "approved").dot, Theme.statusDone)
        for tone in StatusTone.allCases { XCTAssertNotEqual(tone.hue, Theme.brand) }
    }

    @MainActor
    func testBehindDropsTheMinutesAfterThreeHours() {
        func word(_ minutes: Int) -> String { DispatchBoardView.behindWord(minutes: minutes) }
        XCTAssertEqual(word(25), "25 min behind")
        XCTAssertEqual(word(60), "1 hr behind")
        XCTAssertEqual(word(72), "1 hr 12 min behind")
        XCTAssertEqual(word(12 * 60 + 53), "13 hr behind")
        XCTAssertEqual(word(7 * 60 + 23), "7 hr behind")
    }
}
