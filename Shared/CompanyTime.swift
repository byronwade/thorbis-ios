import Foundation

/// The clock the work runs on. A visit, a day on the schedule, an invoice's date and a report's
/// month all belong to the company, so the app counts and shows them in the company's time zone,
/// also on a phone that is set to another one. Until the company's zone is known (or when it has
/// none) this is the phone's own zone.
///
/// Use `Calendar.company`, `.companyTime` and `companyFormatted` for anything about the company.
/// `Calendar.current` and `.dateTime` are left for what is about the phone itself, such as when a
/// copy was saved on it; scripts/company_time.py finds the others.
enum CompanyTime {
    /// Read from views, background work and the widgets, so it is behind a lock.
    private final class Held: @unchecked Sendable {
        private let lock = NSLock()
        private var calendar: Calendar?

        func read() -> Calendar? { lock.withLock { calendar } }
        func write(_ next: Calendar?) { lock.withLock { calendar = next } }
    }

    private static let held = Held()

    /// The company's own zone, or nil while it is unknown or not set.
    static var known: TimeZone? { held.read()?.timeZone }
    static var zone: TimeZone { known ?? .current }

    static func use(_ zone: TimeZone?) {
        held.write(zone.map { zone in
            var calendar = Calendar.current
            calendar.timeZone = zone
            return calendar
        })
    }

    static var calendar: Calendar { held.read() ?? .current }

    /// True when the company's clock shows another time than this phone's. Two names for the same
    /// time (Detroit and New York) are no difference.
    static func differs(from phone: TimeZone = .current, at date: Date = Date()) -> Bool {
        guard let known else { return false }
        return known.secondsFromGMT(for: date) != phone.secondsFromGMT(for: date)
    }

    /// True when two zones show the same time all year. Phoenix and Denver do only in winter.
    static func sameClock(_ one: TimeZone, _ other: TimeZone, around date: Date = Date()) -> Bool {
        (0..<12).allSatisfy { month in
            let day = date.addingTimeInterval(Double(month) * 30 * 86_400)
            return one.secondsFromGMT(for: day) == other.secondsFromGMT(for: day)
        }
    }

    /// "Pacific Time".
    static func name(_ zone: TimeZone, locale: Locale = .current) -> String {
        zone.localizedName(for: .generic, locale: locale) ?? zone.identifier
    }

    /// Both clocks in words, while they show different times; nil when they agree.
    static func note(phone: TimeZone = .current, at date: Date = Date(), locale: Locale = .current) -> String? {
        guard let known, differs(from: phone, at: date) else { return nil }
        let company = name(known, locale: locale), here = name(phone, locale: locale)
        let first = "Visit times are in \(company), your company\u{2019}s time."
        return company == here ? "\(first) This phone is set to another time zone." : "\(first) This phone is in \(here)."
    }

    // MARK: Days with no time

    /// "2026-10-29", a day the server keeps without a time, as the start of that day in the
    /// company's calendar, so it is written out as the same day again. Nil when it is not a day.
    static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        let wanted = DateComponents(year: year, month: month, day: day)
        guard let date = days.date(from: wanted), days.dateComponents([.year, .month, .day], from: date) == wanted else { return nil }
        return date
    }

    /// The company's day `date` falls on, as "2026-10-29".
    static func dayText(_ date: Date) -> String {
        let parts = days.dateComponents([.year, .month, .day], from: date)
        func padded(_ value: Int?, _ width: Int) -> String {
            let digits = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "\(padded(parts.year, 4))-\(padded(parts.month, 2))-\(padded(parts.day, 2))"
    }

    /// The server's days are Gregorian, whatever calendar the phone shows.
    private static var days: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

extension Calendar {
    /// The phone's calendar, its days cut in the company's time zone.
    static var company: Calendar { CompanyTime.calendar }
}

extension TimeZone {
    static var company: TimeZone { CompanyTime.zone }
}

extension FormatStyle where Self == Date.FormatStyle {
    /// `.dateTime`, in the company's time zone.
    static var companyTime: Date.FormatStyle { Date.FormatStyle(timeZone: CompanyTime.zone) }
}

extension Date {
    /// `formatted(date:time:)`, in the company's time zone.
    func companyFormatted(date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle) -> String {
        formatted(Date.FormatStyle(date: date, time: time, timeZone: CompanyTime.zone))
    }
}
