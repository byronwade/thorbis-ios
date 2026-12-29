import Foundation
import UIKit

/// One request the server refused or that never got through: what a support report carries.
struct RequestFailure: Equatable {
    let at: Date
    /// nil when no answer came back at all.
    let status: Int?
    let method: String
    let path: String
    let title: String?

    /// "- 2026-12-25T15:04:05Z · 403 · GET /v1/jobs/… · Not allowed".
    var line: String {
        let parts: [String?] = [at.ISO8601Format(), status.map { String($0) } ?? "no answer", "\(method) \(Self.plainPath(path))", title]
        return "- " + parts.compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    /// The path with anything that could be a secret taken out: plain words, the version and record
    /// ids stay; every other part (an invitation or a customer link's code) becomes "…".
    static func plainPath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { part -> String in
            let text = String(part)
            let isWord = text.allSatisfy { ($0.isASCII && $0.isLowercase) || $0 == "-" || $0 == "_" }
            return isWord || text == "v1" || UUID(uuidString: text) != nil ? text : "\u{2026}"
        }.joined(separator: "/")
    }
}

/// What a person sends when something went wrong: the app's version, who is signed in, what is still
/// waiting on this phone and the last few failures. Ids only: no customer, job or money words.
struct SupportReport: Equatable {
    /// The one address for help and feedback, the same one thorbis.com lists.
    static let address = "hello@thorbis.com"

    var version: String
    var device: String
    var userID: String?
    var companyID: String?
    var offline = false
    var waiting = 0
    var needsReview = 0
    var filesWaiting = 0
    var failures: [RequestFailure] = []

    var details: String {
        var lines = ["Thorbis \(version)", device]
        if let userID { lines.append("User: \(userID)") }
        if let companyID { lines.append("Company: \(companyID)") }
        lines.append("Signal: \(offline ? "none right now" : "connected")")
        lines.append("Changes waiting to send: \(waiting)")
        lines.append("Changes that need a look: \(needsReview)")
        lines.append("Photos and files waiting to send: \(filesWaiting)")
        if failures.isEmpty {
            lines.append("No recent problems on this phone.")
        } else {
            lines.append("Recent problems on this phone:")
            lines += failures.map(\.line)
        }
        return lines.joined(separator: "\n")
    }

    /// The support email: two questions to answer, then the details.
    var ticket: String {
        "What were you trying to do?\n\n\nWhat happened instead?\n\n\nDetails for support, added by the app:\n" + details
    }

    /// The feedback email: room to write, then only what tells us which app it is about.
    var feedback: String { "\n\n\nThorbis \(version)\n\(device)" }

    var supportDraft: MailDraft? {
        MailDraft(recipients: [Self.address], cc: [], bcc: [], subject: "Thorbis support", body: ticket)
    }

    var feedbackDraft: MailDraft? {
        MailDraft(recipients: [Self.address], cc: [], bcc: [], subject: "Thorbis feedback", body: feedback)
    }
}

extension SupportReport {
    /// The report as this phone stands now.
    @MainActor
    static func current(api: APIClient, session: SessionController, outbox: FieldOutbox, media: PendingMediaStore) -> SupportReport {
        let info = Bundle.main.infoDictionary ?? [:]
        let number = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let phone = UIDevice.current
        let review = outbox.needsReview.count
        return SupportReport(version: "\(number) (build \(build))",
                             device: "\(phone.model), \(phone.systemName) \(phone.systemVersion)",
                             userID: session.user?.id,
                             companyID: session.activeOrganization?.id,
                             offline: session.isOffline,
                             waiting: outbox.entries.count - review,
                             needsReview: review,
                             filesWaiting: media.items.count,
                             failures: api.recentFailures)
    }
}
