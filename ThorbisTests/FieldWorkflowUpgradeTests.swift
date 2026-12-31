import XCTest
@testable import Thorbis

final class FieldWorkflowUpgradeTests: XCTestCase {
    func testFieldVisitStageStaysWorkingUntilExplicitWrapUpOrPaid() {
        XCTAssertEqual(FieldVisitStage.resolve(paid: false, wrapUpOpen: false), .working)
        XCTAssertEqual(FieldVisitStage.resolve(paid: false, wrapUpOpen: true), .wrapUp)
        XCTAssertEqual(FieldVisitStage.resolve(paid: true, wrapUpOpen: false), .paid)
        XCTAssertEqual(FieldVisitStage.resolve(paid: true, wrapUpOpen: true), .paid)
    }

    func testJobAddOfferIncludesMaterialOnlyWhenEnabled() {
        let off = JobAddOffer.Inputs(status: "in_progress", canCreateEstimate: true, canOpenInvoice: true)
        XCTAssertFalse(JobAddOffer.rows(off).billing.contains(.material))

        var on = off
        on.canAddMaterial = true
        XCTAssertEqual(JobAddOffer.rows(on).billing, [.estimate, .openInvoice, .material])
    }

    func testCustomerSafeJobPhotosExcludesUnsafeOrForeignAssets() {
        func asset(
            id: String,
            org: String = "org-1",
            job: String = "job-1",
            kind: String = "photo",
            state: String = "stored",
            tags: [String] = ["After"],
            archived: Bool = false
        ) -> MediaAssetRecord {
            MediaAssetRecord(
                id: id, organizationId: org, jobId: job, uploaderUserId: "user-1",
                kind: kind, mime: kind == "photo" ? "image/jpeg" : "application/pdf",
                sizeBytes: 100, originalFilename: "\(id).jpg", contentHash: "hash",
                storageKey: id, capturedAt: "2026-12-27T12:00:00Z", uploadState: state,
                tags: tags, caption: "Condenser coil", archived: archived, sourceAssetId: nil,
                createdAt: "2026-12-27T12:00:00Z", updatedAt: "2026-12-27T12:00:00Z"
            )
        }

        let items = [
            asset(id: "ok"),
            asset(id: "sig", tags: ["signature"]),
            asset(id: "archived", archived: true),
            asset(id: "doc", kind: "document"),
            asset(id: "video", kind: "video"),
            asset(id: "pending", state: "pending"),
            asset(id: "other-job", job: "job-2"),
            asset(id: "other-org", org: "org-2"),
        ]
        XCTAssertEqual(CustomerSafeJobPhotos.filter(items, jobID: "job-1", organizationID: "org-1").map(\.id), ["ok"])
    }

    func testEstimateCreateWithOptionsOmitsJobIdAndVerifiesOptions() {
        let jobID = "00000000-0000-4000-8000-000000000001"
        let customerID = "00000000-0000-4000-8000-000000000003"
        let optionID = "00000000-0000-4000-8000-000000000010"

        XCTAssertNil(FieldEstimateCreate.linkedJobID(jobID: jobID, customerID: customerID, jobCustomerID: customerID, hasOptions: true))

        let lineInput = FieldEstimateLineInput(description: "Capacitor", quantity: 1, unitPrice: .init(amount: 14_500, currency: "USD"))
        let optReq = FieldEstimateOptionRequest(id: optionID, title: "Good", description: "Repair", lines: [lineInput])
        let request = FieldEstimateCreate(customerId: customerID, title: "AC repair", lines: [lineInput], jobId: nil, options: [optReq])

        let savedLine = FieldLine(id: "l1", description: "Capacitor", quantity: 1, unitPrice: .init(amount: 14_500, currency: "USD"), source: nil)
        let matching = EstimateRecord(
            id: "est-1", organizationId: "org", customerId: customerID, createdByUserId: "u",
            locationId: nil, status: "draft", currentRevisionNumber: nil, title: "AC repair",
            lines: [savedLine],
            options: [FieldEstimateOption(id: optionID, title: "Good", description: "Repair", lines: [savedLine], totalAmount: 14_500, currency: "USD")],
            createdAt: "2026-12-27T00:00:00Z", updatedAt: "2026-12-27T00:00:00Z",
            sentAt: nil, approvedAt: nil, declinedAt: nil
        )
        XCTAssertTrue(EstimateCreationRecovery.matchesSubmittedTerms(request, created: matching))

        let mismatched = EstimateRecord(
            id: "est-1", organizationId: "org", customerId: customerID, createdByUserId: "u",
            locationId: nil, status: "draft", currentRevisionNumber: nil, title: "AC repair",
            lines: [savedLine],
            options: [FieldEstimateOption(id: optionID, title: "Wrong", description: "Repair", lines: [savedLine], totalAmount: 14_500, currency: "USD")],
            createdAt: "2026-12-27T00:00:00Z", updatedAt: "2026-12-27T00:00:00Z",
            sentAt: nil, approvedAt: nil, declinedAt: nil
        )
        XCTAssertFalse(EstimateCreationRecovery.matchesSubmittedTerms(request, created: mismatched))
    }
}
