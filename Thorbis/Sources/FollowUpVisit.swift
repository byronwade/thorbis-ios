import Foundation

/// Where a follow-up's return visit stands. The server keeps one outcome per follow-up: a booking
/// request either books a visit or goes to the office for review, and a second request for the same
/// follow-up is refused, also after the office has closed the review. So the job offers booking
/// only while nothing was asked, and its row says what came of it.
enum FollowUpVisit: Equatable {
    /// Nobody has asked for a visit yet.
    case notAsked
    /// The office has the request and hasn't decided.
    case withOffice
    case booked(FieldAppointmentWindow?)
    case done(FieldAppointmentWindow?)
    case canceled(FieldAppointmentWindow?)
    /// The office closed the request without a visit, for this reason.
    case closedByOffice(reasonCode: String?)

    init(_ scheduling: FieldFollowUpScheduling?) {
        guard let scheduling else { self = .notAsked; return }
        if let visit = scheduling.appointment {
            switch visit.status {
            case "canceled": self = .canceled(visit.plannedWindow)
            case "completed": self = .done(visit.plannedWindow)
            default: self = .booked(visit.plannedWindow)
            }
            return
        }
        guard let review = scheduling.officeReview else { self = .booked(nil); return }
        switch (review.status, review.resolution?.kind) {
        case (_, "appointment"), ("superseded", _): self = .booked(nil)
        case (_, "no_action"), ("resolved", _): self = .closedByOffice(reasonCode: review.resolution?.reasonCode)
        default: self = .withOffice
        }
    }

    /// The row's words; nil while there is nothing to say.
    func line(calendar: Calendar = .current, locale: Locale = .current) -> String? {
        func at(_ window: FieldAppointmentWindow?) -> String {
            let window = window.map { OfficeSlotWindow(startsAt: $0.startsAt, endsAt: $0.endsAt) }
            return OfficeSlotRules.windowLabel(window, calendar: calendar, locale: locale).map { " for \($0)" } ?? ""
        }
        switch self {
        case .notAsked: return nil
        case .withOffice: return "The office is picking a time"
        case .booked(let window): return "Visit booked\(at(window))"
        case .done(let window): return "Visit done, booked\(at(window))"
        case .canceled(let window): return "Visit canceled, was booked\(at(window))"
        case .closedByOffice(let code):
            guard let code, !code.isEmpty else { return "Closed by the office without a visit" }
            return "Closed by the office without a visit: \(OfficeSlotRules.noActionReason(code))"
        }
    }
}

extension FieldFollowUpRecord {
    var visit: FollowUpVisit { FollowUpVisit(scheduling) }

    var canBookVisit: Bool { status == "open" && kind == "office_scheduling" && visit == .notAsked }

    /// The server keeps a follow-up open while the office still has its request, so Resolve would
    /// only be refused then.
    var canResolve: Bool { status == "open" && visit != .withOffice }
}
