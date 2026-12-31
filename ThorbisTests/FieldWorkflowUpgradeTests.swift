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

    func testRecoveryVerifiesGroupsBeyondTheFirstOption() {
        let price = FieldMoney(amount: 1_500, currency: "USD")
        let input = FieldEstimateLineInput(description: "Valve", quantity: 1, unitPrice: price)
        let grouped = FieldEstimateLineInput(description: "Valve", quantity: 1, unitPrice: price,
                                             source: .manual, group: "material")
        let request = FieldEstimateCreate(customerId: "customer", title: "Repair", lines: [input], options: [
            FieldEstimateOptionRequest(id: "a", title: "Standard", description: "", lines: [input]),
            FieldEstimateOptionRequest(id: "b", title: "Plus", description: "", lines: [grouped])
        ])
        let line = FieldLine(id: "a1", description: "Valve", quantity: 1, unitPrice: price, source: nil)
        func saved(secondGroup: String?) -> EstimateRecord {
            var other = line
            other.group = secondGroup
            return EstimateRecord(
                id: "estimate", organizationId: "org", customerId: "customer", createdByUserId: "u",
                locationId: nil, status: "draft", currentRevisionNumber: nil, title: "Repair", lines: [line],
                options: [
                    .init(id: "a", title: "Standard", description: "", lines: [line], totalAmount: 1_500, currency: "USD"),
                    .init(id: "b", title: "Plus", description: "", lines: [other], totalAmount: 1_500, currency: "USD")
                ],
                createdAt: "2026-12-27T00:00:00Z", updatedAt: "2026-12-27T00:00:00Z",
                sentAt: nil, approvedAt: nil, declinedAt: nil
            )
        }
        XCTAssertEqual(EstimateCreationRecovery.groupResult(request, created: saved(secondGroup: nil)), .missing)
        XCTAssertEqual(EstimateCreationRecovery.groupResult(request, created: saved(secondGroup: "work")), .conflicting)
        XCTAssertEqual(EstimateCreationRecovery.groupResult(request, created: saved(secondGroup: "material")), .preserved)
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
