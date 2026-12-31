import XCTest
@testable import Thorbis

@MainActor
final class AppWidePolishTests: XCTestCase {
    func testOnlyMultiRowGroupsUsePanels() {
        XCTAssertFalse(PaperGroupFraming.framed(rowCount: 0))
        XCTAssertFalse(PaperGroupFraming.framed(rowCount: 1))
        XCTAssertTrue(PaperGroupFraming.framed(rowCount: 2))
        XCTAssertTrue(PaperGroupFraming.framed(rowCount: 20))
    }

    private func makeEstimate(
        id: String = "00000000-0000-4000-8000-000000000101",
        status: String = "sent",
        title: String = "Water heater options",
        lines: [FieldLine] = [],
        options: [FieldEstimateOption]? = nil
    ) -> EstimateRecord {
        EstimateRecord(
            id: id,
            organizationId: "org-1",
            customerId: "cust-1",
            createdByUserId: "user-1",
            locationId: nil,
            status: status,
            currentRevisionNumber: 1,
            title: title,
            lines: lines,
            options: options,
            createdAt: "2026-12-20T10:00:00Z",
            updatedAt: "2026-12-20T10:00:00Z",
            sentAt: "2026-12-20T11:00:00Z",
            approvedAt: nil,
            declinedAt: nil
        )
    }

    func testSummaryMoneyAlwaysShowsTwoDecimalPlaces() {
        XCTAssertEqual(summaryMoney(12500, currency: "USD"), "$125.00")
        XCTAssertEqual(summaryMoney(124050, currency: "USD"), "$1,240.50")
        XCTAssertEqual(summaryMoney(0, currency: "USD"), "$0.00")
    }

    func testEstimatesSummaryUsesMultiOptionMinimumWhenLinesEmpty() {
        let optionA = FieldEstimateOption(id: "opt-1", title: "Good", description: "", lines: [], totalAmount: 48000, currency: "USD")
        let optionB = FieldEstimateOption(id: "opt-2", title: "Better", description: "", lines: [], totalAmount: 72000, currency: "USD")
        let estimate = makeEstimate(options: [optionB, optionA])

        let summary = estimatesSummary([estimate])
        XCTAssertEqual(summary, "1 open · $480.00 waiting on customers")
    }

    func testSearchResultsBuilderComputesMultiOptionEstimateTotal() {
        let optionA = FieldEstimateOption(id: "opt-1", title: "Standard", description: "", lines: [], totalAmount: 35000, currency: "USD")
        let optionB = FieldEstimateOption(id: "opt-2", title: "Premium", description: "", lines: [], totalAmount: 55000, currency: "USD")
        let estimate = makeEstimate(options: [optionB, optionA])
        let single = makeEstimate(id: "00000000-0000-4000-8000-000000000102", options: [optionA])
        let builder = SearchResultsBuilder(
            terms: SearchTerms("water"),
            jobs: [],
            customers: [],
            customerRecords: [],
            estimates: [estimate, single],
            invoices: [],
            street: { _ in nil },
            server: nil,
            phoneMatch: nil,
            actions: [],
            canJobs: true,
            canCustomers: true,
            canEstimates: true,
            canInvoices: true
        )

        XCTAssertEqual(builder.estimateHit(estimate).amount, "From $350.00")
        XCTAssertEqual(builder.estimateHit(single).amount, "$350.00")
    }

    func testSearchJobSubtitleDeduplicatesCustomerLastName() {
        let deduped = SearchResultsBuilder.jobSubtitle(
            title: "Marlowe water heater leak",
            street: "412 Birchwood Ln",
            customer: "Danielle Marlowe",
            shortRef: "JOB-002214"
        )
        XCTAssertEqual(deduped, "Marlowe water heater leak · JOB-002214")

        let retained = SearchResultsBuilder.jobSubtitle(
            title: "Water heater leak",
            street: "412 Birchwood Ln",
            customer: "Danielle Marlowe",
            shortRef: "JOB-002214"
        )
        XCTAssertEqual(retained, "Water heater leak · Danielle Marlowe · JOB-002214")
    }

    func testDispatchBoardSortedRosterPrioritizesLateActiveAndBookedOverIdle() {
        let now = Date(timeIntervalSince1970: 1_766_850_000)
        let formatter = ISO8601DateFormatter()
        let pastTime = formatter.string(from: now.addingTimeInterval(-3_600))
        let futureTime = formatter.string(from: now.addingTimeInterval(3_600))

        let idle = FieldAssignee(userId: "u-idle", displayName: "Aaron Idle")
        let booked = FieldAssignee(userId: "u-booked", displayName: "Zoe Booked")
        let active = FieldAssignee(userId: "u-active", displayName: "Maya Active")
        let late = FieldAssignee(userId: "u-late", displayName: "Leo Late")

        let jobs = [
            Job(id: "j-booked", customerId: nil, title: "Tune-up", status: "scheduled", createdAt: nil, updatedAt: nil, allowedTransitions: nil, scheduledFor: futureTime, assignedToUserId: "u-booked"),
            Job(id: "j-active", customerId: nil, title: "Leak fix", status: "in_progress", createdAt: nil, updatedAt: nil, allowedTransitions: nil, scheduledFor: futureTime, assignedToUserId: "u-active"),
            Job(id: "j-late", customerId: nil, title: "No heat", status: "scheduled", createdAt: nil, updatedAt: nil, allowedTransitions: nil, scheduledFor: pastTime, assignedToUserId: "u-late"),
        ]

        let sorted = DispatchBoardView.sortedRoster([idle, booked, active, late], today: jobs, now: now)
        XCTAssertEqual(sorted.map(\.userId), ["u-late", "u-active", "u-booked", "u-idle"])
    }

    func testPayLinkCommitTitleReflectsTextOrScanSelection() {
        XCTAssertEqual(InvoicePaymentCollectionSheet.payLinkCommitTitle(linkByText: true), "Create & text pay link")
        XCTAssertEqual(InvoicePaymentCollectionSheet.payLinkCommitTitle(linkByText: false), "Show scan code")
    }

    func testOfflineBannerWaitingTextAndSavedWorkAttentionCount() throws {
        XCTAssertEqual(OfflineBanner.trailingText(totalCount: 3, needsAttention: false, isOffline: true, isSending: false), "3 waiting")
        XCTAssertEqual(OfflineBanner.trailingText(totalCount: 2, needsAttention: false, isOffline: false, isSending: true), "2 left")
        XCTAssertEqual(OfflineBanner.trailingText(totalCount: 1, needsAttention: true, isOffline: true, isSending: false), "1 item")
        XCTAssertEqual(OfflineBanner.trailingText(totalCount: 0, needsAttention: false, isOffline: true, isSending: false), "Review")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let owner = PendingMediaScope(actorID: "u-1", organizationID: "org-1", origin: "https://app.thorbis.com")
        let mediaStore = PendingMediaStore(directory: root)
        mediaStore.bind(owner)
        let box = FieldOutbox(directory: root, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        box.bind(actorID: "u-1", organizationID: "org-1")
        let scope = SavedWorkScope(
            id: UUID(),
            actorID: "u-1",
            organizationID: "org-1",
            normalizedOrigin: owner.origin,
            sessionGeneration: UUID(),
            requestGeneration: UUID(),
            mediaContext: try XCTUnwrap(mediaStore.captureContext),
            outboxContext: try XCTUnwrap(box.captureContext(matchingActorID: "u-1", organizationID: "org-1"))
        )
        let media = PendingMedia(id: "m-1", jobID: "j-1", filename: "before.jpg", tags: ["Before"], capturedAt: Date(), kind: "photo", mime: "image/jpeg")
        let snapshot = SavedWorkSnapshot.make(
            scope: scope,
            entries: [],
            media: [media],
            mediaErrors: ["m-1": "Upload failed"],
            unverifiedMediaIDs: [],
            uploadingMediaID: nil,
            commandsSyncing: false,
            jobs: [],
            listingWarning: nil
        )
        XCTAssertEqual(snapshot.attentionCount, 1)
        XCTAssertEqual(snapshot.totalCount, 1)
    }
}
