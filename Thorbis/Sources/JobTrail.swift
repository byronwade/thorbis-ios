import Foundation

/// One line of a job's Activity, in the words a tech would use.
struct JobTrailLine: Equatable {
    /// What happened: "Arrived", "Moved to Thu, Oct 30, 9:00 AM".
    let title: String
    /// The mark beside it: "status" for a step of the visit, else what the entry is about.
    let kind: String
    /// For a step of the visit, the status word its mark follows.
    var step: String? = nil
    /// A quiet second line: what it was before, or why.
    var detail: String? = nil
}

/// Turns the server's audit trail (`GET /v1/activity/job/:id` and `/invoice/:id`) into the job's
/// Activity. The trail knows who did each step; the job's own time stamps never do.
enum JobTrail {
    /// nil for an entry Activity already shows its own way (notes, photos, estimates) or that says
    /// nothing to a person on the job.
    static func line(_ item: RecordActivityItem, people: TeamNames) -> JobTrailLine? {
        switch item.action {
        case "job.created":
            return step("Job created")
        case "job.progressed":
            return moved(item)
        case "job.completed":
            return step("Completed", detail: item.reason)
        case "job.canceled":
            return step("Canceled", detail: item.reason)
        case "job.reopened":
            return JobTrailLine(title: "Job reopened", kind: "status", step: "Work started", detail: item.reason)
        case "job.scheduled":
            return scheduled(item)
        case "job.unscheduled":
            return JobTrailLine(title: "Visit time cleared", kind: "schedule", detail: time(item, \.from).map { "Was \($0)" })
        case "job.assigned":
            return JobTrailLine(title: assigned(item, people: people), kind: "assign")
        case "job.unassigned":
            let left = people.name(change("assignedToUserId", in: item)?.from) ?? "Technician"
            return JobTrailLine(title: "\(left) taken off the job", kind: "assign")
        case "job.updated":
            return JobTrailLine(title: "Job details changed", kind: "audit")
        case "job.followup_requested":
            return JobTrailLine(title: "Follow-up requested", kind: "audit", detail: item.reason)
        case "job.followup_resolved":
            return JobTrailLine(title: "Follow-up done", kind: "audit")
        case "job.estimate_linked":
            return JobTrailLine(title: "Estimate added to the job", kind: "audit")
        case "job.closeout_check_acknowledged":
            return JobTrailLine(title: "Wrap-up check done", kind: "audit")
        case "job.note_added", "job.photo_added", "job.schedule_timezone_noted", "job.checklist_answers_saved",
             "media.registered", "media.tagged":
            return nil
        default:
            // Estimates are told from the estimates themselves, bills from the invoices.
            if item.action.hasPrefix("estimate.") || item.action.hasPrefix("invoice.") || item.action.hasPrefix("payment") { return nil }
            return JobTrailLine(title: sentence(item.description), kind: "audit", detail: item.reason)
        }
    }

    /// What happened to one of the job's invoices, from that invoice's own trail.
    static func moneyLine(_ item: RecordActivityItem) -> JobTrailLine? {
        switch item.action {
        case "invoice.issued":
            return JobTrailLine(title: "Invoice issued", kind: "invoice")
        case "invoice.voided":
            return JobTrailLine(title: "Invoice voided", kind: "invoice", detail: item.reason)
        case "document_dispatch.provider_accepted":
            return JobTrailLine(title: "Invoice emailed to the customer", kind: "invoice")
        case "payment.recorded":
            return JobTrailLine(title: sentence(item.description), kind: "payment", detail: item.reason)
        case "payment.refunded", "payment.partially_refunded", "payment.refund_requested",
             "payment.refund_refused", "payment.refund_failed":
            return JobTrailLine(title: sentence(item.description), kind: "refund", detail: item.reason)
        case "payment.disputed", "payment.dispute_closed":
            return JobTrailLine(title: sentence(item.description), kind: "dispute")
        default:
            return nil
        }
    }

    /// Who did it. Work done by the system on its own is nobody's.
    static func who(_ item: RecordActivityItem, people: TeamNames) -> String? {
        guard item.actorType == nil || item.actorType == "user" else { return nil }
        return people.who(item.actorUserId)
    }

    /// When it was done: the phone's own time for work done without signal and synced later.
    static func date(_ item: RecordActivityItem) -> Date? {
        JobFiltering.date(item.clientOccurredAt) ?? JobFiltering.date(item.occurredAt)
    }

    /// "Arrived · Jorge Alvarez".
    static func title(_ title: String, who: String?) -> String {
        guard let who else { return title }
        return "\(title) \u{00B7} \(who)"
    }

    /// The job's own time stamps the trail has no entry for: a step on an earlier page, or a trail
    /// this person can't read.
    static func stampsLeft(_ stamps: [(String, Date)], lines: [JobTrailLine]) -> [(String, Date)] {
        let told = Set(lines.compactMap(\.step))
        return stamps.filter { !told.contains($0.0) }
    }

    // MARK: Words

    private static func step(_ word: String, detail: String? = nil) -> JobTrailLine {
        JobTrailLine(title: word, kind: "status", step: word, detail: detail)
    }

    /// "Job moved from dispatched to en_route (arrival: gps)".
    private static func moved(_ item: RecordActivityItem) -> JobTrailLine {
        let words = item.description.split(separator: " ").map(String.init)
        guard words.count >= 6, words[0] == "Job", words[1] == "moved", words[2] == "from", words[4] == "to" else {
            return JobTrailLine(title: sentence(item.description), kind: "audit", detail: item.reason)
        }
        switch words[5] {
        case "scheduled": return JobTrailLine(title: "Back to scheduled", kind: "status", step: "Scheduled", detail: item.reason)
        case "dispatched": return step("Dispatched", detail: item.reason)
        case "en_route": return step("En route", detail: item.reason)
        case "arrived": return step("Arrived", detail: item.reason)
        case "in_progress":
            guard words[3] == "paused" else { return step("Work started", detail: item.reason) }
            return JobTrailLine(title: "Work resumed", kind: "status", step: "Work started", detail: item.reason)
        case "paused": return step("Paused", detail: item.reason)
        case "completed": return step("Completed", detail: item.reason)
        case "canceled": return step("Canceled", detail: item.reason)
        default: return step(words[5].statusLabel, detail: item.reason)
        }
    }

    private static func scheduled(_ item: RecordActivityItem) -> JobTrailLine {
        guard let to = time(item, \.to) else {
            return JobTrailLine(title: sentence(item.description), kind: "schedule", detail: item.reason)
        }
        let was = time(item, \.from)
        let verb = item.compensatesActivityId != nil ? "Put back to" : (was == nil ? "Scheduled for" : "Moved to")
        return JobTrailLine(title: "\(verb) \(to)", kind: "schedule", detail: was.map { "Was \($0)" })
    }

    private static func assigned(_ item: RecordActivityItem, people: TeamNames) -> String {
        guard let to = change("assignedToUserId", in: item)?.to, !to.isEmpty else { return "Technician assigned" }
        if to == people.me { return "Assigned to you" }
        return people.name(to).map { "Assigned to \($0)" } ?? "Technician assigned"
    }

    private static func change(_ field: String, in item: RecordActivityItem) -> RecordActivityChange? {
        item.changes.first { $0.field == field }
    }

    /// The visit's time on one side of a schedule change; nil when there was none.
    private static func time(_ item: RecordActivityItem, _ side: KeyPath<RecordActivityChange, String?>) -> String? {
        guard let move = change("scheduledFor", in: item) else { return nil }
        return JobFiltering.date(move[keyPath: side])?.weekdayStampLabel
    }

    private static func sentence(_ words: String) -> String {
        words.prefix(1).uppercased() + words.dropFirst()
    }
}
