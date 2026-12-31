import Foundation

enum JobScheduleSelection {
    static func day(_ date: Date, offset: Int, calendar: Calendar = .current) -> Date? {
        guard let target = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date)) else {
            return nil
        }
        return Self.date(on: target, preservingTimeFrom: date, calendar: calendar)
    }

    static func date(on day: Date, preservingTimeFrom selectedDate: Date,
                     calendar: Calendar = .current) -> Date? {
        if calendar.isDate(day, inSameDayAs: selectedDate) {
            return minutePrecision(selectedDate)
        }
        return Self.date(on: day,
                         hour: calendar.component(.hour, from: selectedDate),
                         minute: calendar.component(.minute, from: selectedDate),
                         calendar: calendar)
    }

    static func date(on day: Date, hour: Int, minute: Int, calendar: Calendar = .current) -> Date? {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        let dayComponents = calendar.dateComponents([.era, .year, .month, .day], from: day)
        var components = DateComponents()
        components.era = dayComponents.era
        components.year = dayComponents.year
        components.month = dayComponents.month
        components.day = dayComponents.day
        components.hour = hour
        components.minute = minute
        components.second = 0

        guard let startOfDay = calendar.date(from: DateComponents(
            era: dayComponents.era,
            year: dayComponents.year,
            month: dayComponents.month,
            day: dayComponents.day
        )),
        let result = calendar.nextDate(
            after: startOfDay.addingTimeInterval(-1),
            matching: components,
            matchingPolicy: .strict,
            repeatedTimePolicy: .first,
            direction: .forward
        ) else { return nil }
        let resolved = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute], from: result)
        guard resolved.era == components.era,
              resolved.year == components.year,
              resolved.month == components.month,
              resolved.day == components.day,
              resolved.hour == hour,
              resolved.minute == minute else { return nil }
        return result
    }

    static func minutePrecision(_ date: Date) -> Date {
        let minute = floor(date.timeIntervalSince1970 / 60) * 60
        return Date(timeIntervalSince1970: minute)
    }

    static func twoHourWindowEnd(from start: Date, calendar: Calendar = .current) -> Date? {
        calendar.date(byAdding: .hour, value: 2, to: start)
    }

    static func matchesPreset(_ date: Date, hour: Int, minute: Int, calendar: Calendar = .current) -> Bool {
        calendar.component(.hour, from: date) == hour && calendar.component(.minute, from: date) == minute
    }

    static func request(for job: JobRecord, selectedDate: Date, timeZone: TimeZone,
                        calendar: Calendar = .current) -> FieldScheduleRequest? {
        let start = minutePrecision(selectedDate)
        let formatter = ThorbisAPICoding.makeISO8601Formatter()
        let window: FieldArrivalWindow
        if job.scheduledFor != nil {
            // A moved visit keeps the length the customer was promised; only the server knows it.
            window = .preserve
        } else {
            guard let end = twoHourWindowEnd(from: start, calendar: calendar) else { return nil }
            window = .endsAt(formatter.string(from: end))
        }
        return FieldScheduleRequest(
            scheduledFor: formatter.string(from: start),
            timeZone: timeZone.identifier,
            arrivalWindow: window,
            expectedPrior: job.scheduledFor.map(FieldExpectedSchedule.at) ?? .unscheduled
        )
    }

    /// Whether "Clear the time" shows. The server takes a time off only before a tech is sent.
    static func canClear(_ job: JobRecord) -> Bool {
        job.scheduledFor != nil && job.status == "scheduled"
    }

    /// Takes the time off, refused if someone moved the visit since this sheet read it.
    static func clearRequest(for job: JobRecord) -> FieldScheduleRequest {
        FieldScheduleRequest(scheduledFor: nil, expectedPrior: job.scheduledFor.map(FieldExpectedSchedule.at) ?? .unscheduled)
    }

    /// What the sheet says when the server refuses to clear the time.
    static func clearRefusal(_ problem: Problem) -> String {
        switch problem.code {
        case "job_underway": "The tech is already on this job, so its time stays. Pause or cancel it instead."
        case "job_closed": "This job is finished or canceled, so its time stays."
        case "dispatch_changed", "schedule_changed": "The schedule changed. Close this sheet and reopen it to review the latest time."
        default: problem.localizedDescription
        }
    }
}
