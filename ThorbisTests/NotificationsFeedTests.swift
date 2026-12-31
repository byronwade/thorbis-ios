import XCTest
@testable import Thorbis

final class NotificationsFeedTests: XCTestCase {
    private func notice(_ id: String, read: Bool, at: String? = "2026-11-17T17:00:00Z", job: String = "job-1") -> StaffNotice {
        StaffNotice(id: id, jobId: job, title: "Dispatch assigned you a job", meta: "JOB-002231", at: at, read: read)
    }

    func testCompanyHoldTakesPrecedenceOverAForbiddenStatus() {
        let hold = Problem(title: nil, status: 403, detail: nil, category: "feature_unavailable")
        let role = Problem(title: nil, status: 403, detail: nil, category: "authorization")
        XCTAssertEqual(NotificationsFeed.AccessIssue(hold), .company)
        XCTAssertEqual(NotificationsFeed.AccessIssue(role), .role)
        XCTAssertNil(NotificationsFeed.AccessIssue(Problem(title: nil, status: 503, detail: nil)))
        XCTAssertNil(NotificationsFeed.AccessIssue(URLError(.notConnectedToInternet)))
    }

    func testAPageReadTwiceShowsEachNoticeOnceWithTheNewerReadState() {
        let first = [notice("a", read: false), notice("b", read: false)]
        let second = [notice("b", read: true), notice("c", read: true)]
        let merged = NotificationsFeed.merged(first, adding: second)
        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(merged.map(\.read), [false, true, true])
        XCTAssertTrue(NotificationsFeed.merged([], adding: []).isEmpty)
    }

    func testANoticeOpensTheRecordItNames() throws {
        XCTAssertEqual(notice("a", read: false).route, .job("job-1"))
        let raw = #"{"id":"n","jobId":"","estimateId":"est-1","title":"Customer asked for changes","meta":"Use copper","at":null,"read":false}"#
        let changes = try JSONDecoder().decode(StaffNotice.self, from: Data(raw.utf8))
        XCTAssertEqual(changes.route, .estimate("est-1"))
        XCTAssertEqual(changes.opens, "Opens the estimate")
    }

    func testNewestFirstWithUndatedLast() {
        let list = [notice("old", read: true, at: "2026-11-10T10:00:00Z"), notice("undated", read: true, at: nil),
                    notice("new", read: false, at: "2026-11-17T10:00:00Z"), notice("same-1", read: true, at: "2026-11-12T10:00:00Z"),
                    notice("same-2", read: true, at: "2026-11-12T10:00:00Z")]
        XCTAssertEqual(NotificationsFeed.ordered(list).map(\.id), ["new", "same-1", "same-2", "old", "undated"])
    }

    func testUnreadNarrowsTheList() {
        let list = [notice("a", read: false, at: "2026-11-17T10:00:00Z"), notice("b", read: true, at: "2026-11-16T10:00:00Z"),
                    notice("c", read: false, at: "2026-11-15T10:00:00Z")]
        XCTAssertEqual(NotificationsFeed.visible(list, filter: .all).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(NotificationsFeed.visible(list, filter: .unread).map(\.id), ["a", "c"])
        XCTAssertEqual(NotificationsFeed.unreadCount(list), 2)
    }

    func testGroupsAreOneCardNewestFirst() {
        let mixed = [notice("a", read: false, at: "2026-11-17T10:00:00Z"), notice("b", read: true, at: "2026-11-16T10:00:00Z"),
                     notice("c", read: false, at: "2026-11-15T10:00:00Z")]
        let groups = NotificationsFeed.groups(mixed, filter: .all)
        // Paper 77: one card without a label, read and unread together in time order.
        XCTAssertEqual(groups.map(\.title), [""])
        XCTAssertEqual(groups.map { $0.notices.map(\.id) }, [["a", "b", "c"]])

        let allUnread = NotificationsFeed.groups([notice("a", read: false), notice("b", read: false)], filter: .all)
        XCTAssertEqual(allUnread.map(\.title), [""])
        XCTAssertEqual(allUnread.first?.notices.count, 2)
        XCTAssertEqual(NotificationsFeed.groups([notice("a", read: true)], filter: .all).map(\.title), [""])
        XCTAssertEqual(NotificationsFeed.groups(mixed, filter: .unread).map { $0.notices.map(\.id) }, [["a", "c"]])
        XCTAssertTrue(NotificationsFeed.groups([notice("a", read: true)], filter: .unread).isEmpty)
        XCTAssertTrue(NotificationsFeed.groups([], filter: .all).isEmpty)
    }

    func testAnEmptyPageIsNotNecessarilyAnEmptyFeed() {
        func mayShowEmpty(loaded: Bool = true, loading: Bool = false, failed: Bool = false,
                          hasMore: Bool = false, state: StaffUnreadState = .none) -> Bool {
            NotificationsFeed.canShowEmpty(loaded: loaded, loading: loading, failed: failed,
                                           hasMore: hasMore, unreadState: state)
        }
        XCTAssertTrue(mayShowEmpty())
        XCTAssertFalse(mayShowEmpty(loaded: false))
        XCTAssertFalse(mayShowEmpty(loading: true))
        XCTAssertFalse(mayShowEmpty(failed: true))
        XCTAssertFalse(mayShowEmpty(hasMore: true))
        XCTAssertFalse(mayShowEmpty(state: .present))
        XCTAssertFalse(mayShowEmpty(state: .unknown), "A partial unread scan cannot rule out more notices.")
    }

    func testAllCaughtUpNeedsACompleteRead() {
        let firstPage = [notice("a", read: true)]
        XCTAssertEqual(NotificationsFeed.subtitle(notices: firstPage, complete: false, unreadState: .none, loading: false), "Job updates")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: firstPage, complete: false, unreadState: .none, loading: true), "Checking for new notices\u{2026}")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: [], complete: false, unreadState: .none, loading: false), "Job updates")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: firstPage, complete: true, unreadState: .none, loading: false), "All caught up")
    }

    func testSubtitleCountsOnlyWhenEveryPageIsHere() {
        let list = [notice("a", read: false), notice("b", read: false), notice("c", read: true), notice("d", read: false)]
        XCTAssertEqual(NotificationsFeed.subtitle(notices: list, complete: true, unreadState: .present, loading: false), "3 unread")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: list, complete: false, unreadState: .present, loading: false), "3 unread so far")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: [notice("c", read: true)], complete: false, unreadState: .present, loading: false),
                       "Unread notices waiting")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: [notice("c", read: true)], complete: true, unreadState: .none, loading: false),
                       "All caught up")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: [], complete: false, unreadState: .unknown, loading: true),
                       "Checking for new notices\u{2026}")
        XCTAssertEqual(NotificationsFeed.subtitle(notices: [], complete: false, unreadState: .unknown, loading: false), "Job updates")
    }
}
