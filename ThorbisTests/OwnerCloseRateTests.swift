import XCTest
@testable import Thorbis

final class OwnerCloseRateTests: XCTestCase {
    private let day = DateInterval(start: Date(timeIntervalSince1970: 0), duration: 86_400)

    private func estimate(_ status: String, sentAt: String? = "1970-01-01T12:00:00.000Z") -> EstimateRecord {
        EstimateRecord(id: status, organizationId: "org", customerId: "customer", createdByUserId: "tech",
                       locationId: nil, status: status, currentRevisionNumber: 1, title: "Inspection",
                       lines: [], options: nil, createdAt: "", updatedAt: "", sentAt: sentAt, approvedAt: nil, declinedAt: nil)
    }

    func testNoDecisionInThePeriodDoesNotShowZeroPercent() {
        let pending = [estimate("sent"), estimate("draft"), estimate("declined", sentAt: nil),
                       estimate("approved", sentAt: "1970-01-02T00:00:00.000Z")]
        XCTAssertNil(DashboardBooks.closeRate(pending, in: day))
        XCTAssertNil(DashboardBooks.closeRate([], in: day))
    }

    func testAnActualDeclineCanShowZeroAndTheRateStillCountsPresentedEstimates() {
        XCTAssertEqual(DashboardBooks.closeRate([estimate("declined")], in: day), 0)
        XCTAssertEqual(DashboardBooks.closeRate([estimate("approved"), estimate("sent")], in: day), 50)
        XCTAssertEqual(DashboardBooks.closeRate([estimate("approved"), estimate("declined"), estimate("sent")], in: day), 33)
    }
}
