import XCTest
@testable import Thorbis

final class AlphaAuditRegressionTests: XCTestCase {
    @MainActor
    func testPublicEstimateOptionChangeResetsConsentAndError() {
        let model = PublicEstimateActionModel()
        model.selectedOptionID = "opt-a"
        model.consent = true
        model.selectedOptionID = "opt-b"
        XCTAssertFalse(model.consent, "Switching options must require fresh consent")
        XCTAssertNil(model.actionError)
    }

    func testInvoiceDiscountParserUsesStrictPOSIXMinorUnits() {
        XCTAssertEqual(InvoiceDiscountSheet.parseCents("150"), 15_000)
        XCTAssertEqual(InvoiceDiscountSheet.parseCents("150.5"), 15_050)
        XCTAssertEqual(InvoiceDiscountSheet.parseCents("$1,250.00"), 125_000)
        XCTAssertNil(InvoiceDiscountSheet.parseCents("12,50"))
        XCTAssertNil(InvoiceDiscountSheet.parseCents("12.345"))
        XCTAssertNil(InvoiceDiscountSheet.parseCents("0"))
        XCTAssertNil(InvoiceDiscountSheet.parseCents("-5"))
        XCTAssertNil(InvoiceDiscountSheet.parseCents("999999999999999999999"))
    }

    @MainActor
    func testDayMoneyResetClearsBalances() {
        DayMoney.shared.reset()
        XCTAssertTrue(DayMoney.shared.dueByJob.isEmpty)
        XCTAssertNil(DayMoney.shared.totalDue)
    }

    func testScorecardCacheProtectedFileRoundtripAndClearAll() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScorecardCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaultsName = "ScorecardLegacy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        let person = Scorecard.Person(userId: "u1", sold: 10_000, collected: 9_000, invoices: 2, averageTicket: 5_000,
                                      jobsDone: 2, estimatesPresented: 1, estimatesApproved: 1, closeRateBps: 10_000)
        let card = Scorecard(generatedAt: "2026-12-27T12:00:00Z", reportVersion: 1, from: "a", to: "b", currency: "USD",
                             me: person, people: [person], truncated: false)
        let cache = ScorecardCache(directory: tempDir)
        let savedAt = Date(timeIntervalSince1970: 1_766_836_800)
        cache.save(card, user: "u1", org: "o1", period: .week, at: savedAt)
        defaults.set(Data("legacy".utf8), forKey: "thorbis.scorecard.v1.o1.u1.week")

        XCTAssertEqual(cache.load(user: "u1", org: "o1", period: .week)?.card, card)
        ScorecardCache.clearAll(directory: tempDir, defaults: defaults)
        XCTAssertNil(cache.load(user: "u1", org: "o1", period: .week))
        XCTAssertNil(defaults.data(forKey: "thorbis.scorecard.v1.o1.u1.week"))
    }

    func testAlphaGatingAndDeduplication() {
        XCTAssertEqual(LocalWorkspaceSection.equipment.requiredFeature, AlphaFeature.equipmentMemberships)
        XCTAssertEqual(LocalWorkspaceSection.agreements.requiredFeature, AlphaFeature.equipmentMemberships)
        XCTAssertEqual(LocalWorkspaceSection.fleet.requiredFeature, AlphaFeature.deviceBooks)
        XCTAssertEqual(LocalWorkspaceSection.team.requiredFeature, AlphaFeature.deviceBooks)

        let noticesOnly = CommsInboxAccess(workspace: false, notices: true, calls: false)
        XCTAssertTrue(noticesOnly.notices)
        XCTAssertFalse(noticesOnly.visible, "Notifications cannot expose the held communications workspace")

        let withCalls = CommsInboxAccess(workspace: false, notices: true, calls: true)
        XCTAssertTrue(withCalls.calls)
        XCTAssertFalse(withCalls.visible, "Call history does not enable Messages or Drafts")
        XCTAssertTrue(CommsInboxAccess(workspace: true, notices: false, calls: false).visible)

        let workflows = WorkflowAutomations.items(.init(canEditSettings: true, reviewTextsEnabled: false))
        XCTAssertFalse(workflows.contains { $0.id == "review-request" })
    }

    func testRetainageBasisPointFormatting() {
        XCTAssertEqual(BillingSchedulesView.formatBps(250), "2.5")
        XCTAssertEqual(BillingSchedulesView.formatBps(200), "2")
        XCTAssertEqual(BillingSchedulesView.formatBps(125), "1.25")
    }
}
