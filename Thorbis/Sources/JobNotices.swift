import SwiftUI

/// One booking or travel notice for a job (`GET /v1/jobs/:id/notices`, web job-detail JobNoticeSection).
struct JobNoticeStatus: Decodable, Identifiable, Hashable {
    let id: String
    let role: String
    let channel: String
    let stage: String?
    let status: String
    let reason: String?
    let scheduledFor: String
    let currentCycle: Bool?
    let createdAt: String

    /// The web's words (NOTICE_ROLE_LABELS).
    var who: String {
        let role = ["customer": "Customer", "technician": "Tech", "owner": "Owner", "dispatcher": "Dispatcher"][role] ?? role.capitalized
        return "\(role) \u{00B7} \(channel == "in_app" ? "In app" : "Email")"
    }

    /// What this notice was for and what came of it, as one sentence: "Told this job is no longer
    /// theirs.", "Not reminded of the visit on Dec 26 at 9:00 AM: the visit had started."
    var sentence: String {
        let news = self.news
        let because = reason.map { ": \(Self.reasonWords[$0] ?? "it could not be sent")" } ?? ""
        switch status {
        case "sent", "delivered": return "\(news.prefix(1).uppercased())\(news.dropFirst())."
        case "queued", "processing": return "Will be \(news)."
        case "unresolved": return "May not have been \(news)\(because)."
        default: return "Not \(news)\(because)."
        }
    }

    /// The news itself, in the past tense: "told the technician is on the way". A stage this app
    /// does not know yet still reads as news about the visit.
    private var news: String {
        let visit = JobFiltering.date(scheduledFor).map {
            "the visit on \($0.formatted(.companyTime.month(.abbreviated).day())) at \($0.tradeTime)"
        } ?? "the visit"
        switch stage {
        case "en_route": return "told the technician is on the way"
        case "arrived": return "told the technician has arrived"
        case "started": return "told work has started"
        case "completed": return "told the work is complete"
        case "canceled": return "told \(visit) is canceled"
        case "taken_off": return "told this job is no longer theirs"
        case "reminder": return "reminded of \(visit)"
        default: return "told about \(visit)"
        }
    }

    /// Why it did not reach them, in the web's words (NOTICE_REASON_WORDS).
    private static let reasonWords = [
        "no_email": "no email address", "no_member": "nobody is assigned", "admission_incomplete": "it could not be prepared",
        "email_not_ready": "sender email is not set up", "booking_changed": "the booking changed",
        "template_unavailable": "it could not be written", "sender_changed": "the sender email changed",
        "connection_changed": "the email account changed", "provider_context_refused": "the email service refused it",
        "recipient_rejected": "the address does not accept email", "provider_rejected": "the email service refused it",
        "retry_window_elapsed": "it took too long to send", "delivery_abandoned": "it could not be delivered",
        "not_authorized": "they cannot see this job", "recipient_changed": "the email address changed",
        "feature_held": "visit emails are not on yet", "preference_off": "it is turned off in Settings",
        "already_told": "they already have this news", "visit_under_way": "the visit had started",
    ]
}

extension APIClient {
    /// The newest 100 notices. `more` is true when the server has older ones past this page.
    func jobNotices(_ jobID: String) async throws -> (admission: String?, items: [JobNoticeStatus], more: Bool) {
        struct Page: Decodable { let admission: String?; let items: [JobNoticeStatus]; let nextCursor: String? }
        let key = try Self.pathSegment(jobID)
        let page: Page = try await send("GET", "/v1/jobs/\(key)/notices",
                                        queryItems: [URLQueryItem(name: "limit", value: "100")])
        return (page.admission, page.items, page.nextCursor != nil)
    }
}
