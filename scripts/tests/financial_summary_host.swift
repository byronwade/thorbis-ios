import Foundation
struct FieldMoney { let amount: Int; let currency: String }
struct FieldLineTax { let ratePercent: Double; let taxableAmount: Int }
struct FieldLine { var description = "Line"; let quantity: Int; let unitPrice: FieldMoney; var tax: FieldLineTax? = nil }
struct EstimateRecord { let status: String; let lines: [FieldLine] }
struct InvoiceRecord {
    let status: String
    let lines: [FieldLine]
    let amountPaid: Int
    let currency: String
    var dueDate: String? = nil
}
extension TimeZone {
    static var company: TimeZone { TimeZone(secondsFromGMT: 0)! }
}
// FINANCIAL_SOURCE
func line(_ amount: Int, quantity: Int = 1, currency: String = "USD") -> FieldLine {
    FieldLine(quantity: quantity, unitPrice: FieldMoney(amount: amount, currency: currency))
}
@main struct Probe {
    static func main() {
        let goodEstimate = EstimateRecord(status: "sent", lines: [line(12000)])
        let goodInvoice = InvoiceRecord(status: "issued", lines: [line(12000)], amountPaid: 2000, currency: "USD")
        precondition(estimatesSummary([goodEstimate]) == "1 open \u{00B7} $120 waiting on customers")
        precondition(invoicesSummary([goodInvoice]) == "$100\u{00A0}unpaid \u{00B7} 1 invoice")
        let now = Date(timeIntervalSince1970: 0)
        var late = goodInvoice
        late.dueDate = "1969-12-31"
        var today = goodInvoice
        today.dueDate = "1970-01-01"
        let settled = InvoiceRecord(status: "issued", lines: [line(100)], amountPaid: 100, currency: "USD", dueDate: late.dueDate)
        precondition(invoicesSummary([late, today, settled], now: now) == "$200\u{00A0}unpaid \u{00B7} 3 invoices \u{00B7} 1 late")
        precondition(estimatesSummary([EstimateRecord(status: "sent", lines: [line(12001)])]) == "1 open \u{00B7} $120.01 waiting on customers")
        precondition(estimatesSummary([]) == "Nothing open")
        precondition(invoicesSummary([]) == "Everything is paid")
        let hugeEstimate = EstimateRecord(status: "sent", lines: [line(Int.max)])
        let hugeInvoice = InvoiceRecord(status: "issued", lines: [line(Int.max)], amountPaid: 0, currency: "USD")
        precondition(estimatesSummary([hugeEstimate, hugeEstimate]).contains("unavailable"))
        precondition(invoicesSummary([hugeInvoice, hugeInvoice]).contains("unavailable"))
        precondition(invoicesSummary([InvoiceRecord(status: "issued", lines: [line(100)], amountPaid: -1, currency: "USD")]).contains("unavailable"))
        precondition(invoicesSummary([InvoiceRecord(status: "issued", lines: [line(100, currency: "EUR")], amountPaid: 0, currency: "USD")]).contains("unavailable"))
        precondition(estimatesSummary([EstimateRecord(status: "sent", lines: [line(Int.max, quantity: 2)])]).contains("unavailable"))
        precondition(invoicesSummary([InvoiceRecord(status: "issued", lines: [line(100)], amountPaid: Int.min, currency: "USD")]).contains("unavailable"))
        precondition(invoicesSummary([goodInvoice, InvoiceRecord(status: "draft", lines: [line(Int.max, quantity: 2)], amountPaid: 0, currency: "USD")]).contains("$100\u{00A0}unpaid"))
        precondition(estimatesSummary([goodEstimate, EstimateRecord(status: "draft", lines: [line(Int.max, quantity: 2)])]).contains("$120 waiting"))
        precondition(invoicesSummary([goodInvoice, InvoiceRecord(status: "issued", lines: [line(100, currency: "EUR")], amountPaid: 0, currency: "USD")]).contains("unavailable"))
        precondition(invoicesSummary([InvoiceRecord(status: "issued", lines: [line(100)], amountPaid: 200, currency: "USD")]).contains("$0\u{00A0}unpaid"))
        let creditLines = [line(12000), line(-2000)]
        precondition(estimatesSummary([EstimateRecord(status: "sent", lines: creditLines)]).contains("$100 waiting"))
        precondition(invoicesSummary([InvoiceRecord(status: "issued", lines: creditLines, amountPaid: 1000, currency: "USD")]).contains("$90\u{00A0}unpaid"))
        precondition(invoicesSummary([InvoiceRecord(status: "issued", lines: [line(100), line(-101)], amountPaid: 0, currency: "USD")]).contains("unavailable"))
        precondition(invoicesSummary([InvoiceRecord(status: "issued", lines: [line(100, quantity: 0)], amountPaid: 0, currency: "USD")]).contains("unavailable"))
        print("financial summaries checked")
    }
}
