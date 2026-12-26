import Foundation
struct EstimateRecord {
    let id: String; let organizationId: String; let customerId: String; let locationId: String?
    let status: String; let currentRevisionNumber: Int?
}
enum Failure: Error { case invalid }
func customerReviewUnavailable() -> Error { Failure.invalid }
struct FieldMoney { let amount: Int; let currency: String }
struct FieldLineTax { let ratePercent: Double; let taxableAmount: Int }
struct FieldLine { var description = "Line"; let quantity: Int; let unitPrice: FieldMoney; var tax: FieldLineTax? = nil }
struct FieldEstimateOption { let lines: [FieldLine]; let currency: String; let totalAmount: Int }
struct CustomerIssuedEstimateAmountsUnavailable: Error {}
// ACTUAL_AMOUNTS
struct CustomerIssuedEstimateRevision {
    let id: String; let estimateId: String; let organizationId: String; let customerId: String
    let locationId: String?; let revisionNumber: Int; let status: String
    let lines = [FieldLine(quantity: 1, unitPrice: .init(amount: 12000, currency: "USD"))]
    var totalAmount = 12000
    var options: [FieldEstimateOption]?
    let currency = "USD"
    // ACTUAL_VALIDATOR
}
@main struct Probe {
    static func main() throws {
        let amounts = CustomerDocumentAmounts(lines: [
            FieldLine(quantity: 1, unitPrice: .init(amount: 10_000, currency: "USD")),
            FieldLine(quantity: 1, unitPrice: .init(amount: -1_000, currency: "USD")),
            FieldLine(description: "Sales tax (10%)", quantity: 1, unitPrice: .init(amount: 900, currency: "USD"),
                      tax: .init(ratePercent: 10, taxableAmount: 9_000))
        ], currency: "USD")
        precondition(amounts?.subtotal == 10_000 && amounts?.taxes.first?.amount == 900 && amounts?.total == 9_900)
        let uuid = "00000000-0000-4000-8000-000000000011"
        func record(_ status: String) -> EstimateRecord { .init(id: uuid, organizationId: "org", customerId: "customer", locationId: nil, status: status, currentRevisionNumber: 2) }
        func revision(_ status: String) -> CustomerIssuedEstimateRevision { .init(id: uuid, estimateId: uuid, organizationId: "org", customerId: "customer", locationId: nil, revisionNumber: 2, status: status) }
        try revision("issued").validate(for: record("sent"))
        try revision("approved").validate(for: record("approved"), allowApprovedForReading: true)
        var mismatched = revision("issued")
        mismatched.totalAmount += 1
        do { try mismatched.validate(for: record("sent")); fatalError("mismatched amount accepted") }
        catch is CustomerIssuedEstimateAmountsUnavailable { }
        mismatched = revision("issued")
        mismatched.options = [.init(lines: mismatched.lines, currency: "USD", totalAmount: 12001)]
        do { try mismatched.validate(for: record("sent")); fatalError("mismatched option amount accepted") }
        catch is CustomerIssuedEstimateAmountsUnavailable { }
        for pair in [("sent", "approved"), ("approved", "issued"), ("draft", "issued"), ("approved", "declined")] {
            do { try revision(pair.1).validate(for: record(pair.0), allowApprovedForReading: true); fatalError("mismatched lifecycle accepted: \(pair)") }
            catch Failure.invalid { }
        }
        do { try revision("approved").validate(for: record("approved")); fatalError("approved revision accepted in signing mode") }
        catch Failure.invalid { }
        let wrongTenant = EstimateRecord(id: uuid, organizationId: "other", customerId: "customer", locationId: nil, status: "approved", currentRevisionNumber: 2)
        do { try revision("approved").validate(for: wrongTenant, allowApprovedForReading: true); fatalError("foreign tenant accepted") }
        catch Failure.invalid { }
        let changedRevision = EstimateRecord(id: uuid, organizationId: "org", customerId: "customer", locationId: nil, status: "approved", currentRevisionNumber: 3)
        do { try revision("approved").validate(for: changedRevision, allowApprovedForReading: true); fatalError("stale revision accepted") }
        catch Failure.invalid { }
        print("PASS actual revision lifecycle validator")
    }
}
