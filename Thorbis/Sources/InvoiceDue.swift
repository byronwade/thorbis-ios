import Foundation

/// When an invoice is due and how late it is, counted the way the web and the server's reports
/// count it. The due date is a calendar day ("2027-01-24") the server fixed from the company's
/// terms when the invoice was issued, so this phone's time zone never moves it; the invoice is late
/// from the day after. An invoice issued before due dates were kept has none, and keeps reading by
/// its age (`InvoiceAge`).
enum InvoiceDue {
    /// Midday on the due day, on the company's calendar. Nil for anything that is not a real day.
    static func day(_ raw: String?, timeZone: TimeZone = .company) -> Date? {
        guard let raw, raw.count == 10 else { return nil }
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        let calendar = gregorian(timeZone)
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else { return nil }
        // "2027-02-31" would roll into March: that is not a day anyone wrote.
        let read = calendar.dateComponents([.year, .month, .day], from: date)
        return read.year == year && read.month == month && read.day == day ? date : nil
    }

    /// Days past due on the company's calendar; zero or less is not late. Nil without a due date.
    static func daysLate(_ raw: String?, now: Date = .now, timeZone: TimeZone = .company) -> Int? {
        guard let due = day(raw, timeZone: timeZone) else { return nil }
        let calendar = gregorian(timeZone)
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: due), to: calendar.startOfDay(for: now)).day
    }

    /// "Jan 24", with the year only when it isn't this year.
    static func label(_ raw: String?, now: Date = .now, timeZone: TimeZone = .company, locale: Locale = .current) -> String? {
        guard let due = day(raw, timeZone: timeZone) else { return nil }
        var style = Date.FormatStyle.companyTime.month(.abbreviated).day()
        if !gregorian(timeZone).isDate(due, equalTo: now, toGranularity: .year) { style = style.year() }
        style.timeZone = timeZone
        return due.formatted(style.locale(locale))
    }

    /// "1 day late", "3 days late".
    static func lateWords(_ days: Int) -> String { "\(days) \(days == 1 ? "day" : "days") late" }

    /// The company's terms as the invoice was issued ("Due on receipt", "Net 30 days"). Nil for
    /// none, and for terms this version of the app has no words for.
    static func terms(_ value: String?) -> String? {
        value.flatMap { PaymentTermsChoice.all.contains($0) ? PaymentTermsChoice.label($0) : nil }
    }

    private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

extension InvoiceRecord {
    /// Sent, not settled, and something is still owed: the only time a due date says anything.
    private var isWaitingToBePaid: Bool {
        guard status == "issued" else { return false }
        return lines.reduce(0) { $0.addingClamped($1.quantity, times: $1.unitPrice.amount) } > amountPaid
    }

    /// Days past its due date, zero or less while there is time. Nil when nothing is owed or the
    /// invoice carries no due date.
    func daysLate(now: Date = .now, timeZone: TimeZone = .company) -> Int? {
        isWaitingToBePaid ? InvoiceDue.daysLate(dueDate, now: now, timeZone: timeZone) : nil
    }

    /// "3 days late", else "Due Jan 24" ("due Jan 24" after other words on a line). Nil when nothing
    /// is owed or there is no due date.
    func dueWords(inLine: Bool = false, now: Date = .now, timeZone: TimeZone = .company) -> String? {
        guard let days = daysLate(now: now, timeZone: timeZone) else { return nil }
        if days > 0 { return InvoiceDue.lateWords(days) }
        return InvoiceDue.label(dueDate, now: now, timeZone: timeZone).map { "\(inLine ? "due" : "Due") \($0)" }
    }

    /// "Due Jan 24" and never how late, for a screen the customer reads.
    func dueDayWords(now: Date = .now, timeZone: TimeZone = .company) -> String? {
        guard isWaitingToBePaid else { return nil }
        return InvoiceDue.label(dueDate, now: now, timeZone: timeZone).map { "Due \($0)" }
    }

    /// Past its due date; one without a due date counts as it always has, 30 days after it was issued.
    func isLate(now: Date = .now, timeZone: TimeZone = .company) -> Bool {
        if InvoiceDue.day(dueDate, timeZone: timeZone) != nil { return (daysLate(now: now, timeZone: timeZone) ?? 0) > 0 }
        return InvoiceAge.isOver30Days(self, now: now)
    }
}

/// How long an unpaid invoice with no due date has waited, by the rule behind the company's overdue
/// figure on the server: more than 30 days since it was issued.
enum InvoiceAge {
    static func isOver30Days(_ record: InvoiceRecord, now: Date = .now) -> Bool {
        guard record.status == "issued", let issued = JobFiltering.date(record.issuedAt) else { return false }
        return now.timeIntervalSince(issued) > 30 * 86_400
    }
}

/// Which of the four aging groups an unpaid invoice is in, and what the groups are called. One with
/// no due date is placed by its age, 30 days behind: the same four groups, so old and new
/// invoices add up side by side.
enum InvoiceAging {
    static func group(_ invoice: InvoiceRecord, now: Date = .now, timeZone: TimeZone = .company) -> Int {
        let late: Int
        if let days = InvoiceDue.daysLate(invoice.dueDate, now: now, timeZone: timeZone) {
            late = days
        } else {
            let created = JobFiltering.date(invoice.createdAt) ?? now
            late = max(0, Calendar.company.dateComponents([.day], from: created, to: now).day ?? 0) - 30
        }
        switch late {
        case ...0: return 0
        case ...30: return 1
        case ...60: return 2
        default: return 3
        }
    }

    /// By days late once any of them has a due date; by days since they were made until then.
    static func labels(_ invoices: [InvoiceRecord]) -> [String] {
        countsFromDueDate(invoices)
            ? ["Not due yet", "1\u{2013}30 days late", "31\u{2013}60 days late", "61+ days late"]
            : ["0\u{2013}30 days", "31\u{2013}60 days", "61\u{2013}90 days", "90+ days"]
    }

    static func countsFromDueDate(_ invoices: [InvoiceRecord]) -> Bool {
        invoices.contains { InvoiceDue.day($0.dueDate) != nil }
    }

    /// Said under the groups when some of the invoices in them have no due date.
    static let noDueDateNote = "An invoice with no due date counts as late 30 days after it was made."

    static func needsNoDueDateNote(_ invoices: [InvoiceRecord]) -> Bool {
        countsFromDueDate(invoices) && invoices.contains { InvoiceDue.day($0.dueDate) == nil }
    }

    /// How late the latest of them is ("up to 12 days late"); nil when none is past a due date.
    static func latest(_ invoices: [InvoiceRecord], now: Date = .now, timeZone: TimeZone = .company) -> String? {
        let days = invoices.compactMap { $0.daysLate(now: now, timeZone: timeZone) }.max() ?? 0
        return days > 0 ? (invoices.count == 1 ? InvoiceDue.lateWords(days) : "up to \(InvoiceDue.lateWords(days))") : nil
    }
}
