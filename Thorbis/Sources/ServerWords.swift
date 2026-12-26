import Foundation

/// The one place that turns a server's answer into words for a person. `Problem.errorDescription`
/// and `Error.plainMessage` both read it, so every screen says the same thing.
///
/// - An outage, an ended sign-in, a refused permission, a missing record, too many tries and a
///   timeout each have one plain sentence, whatever the server wrote.
/// - A sentence written for people passes through ("This photo was archived.").
/// - The server's developer sentences (packages/validation, packages/permissions and the domains'
///   ConflictErrors) are rewritten: what is wrong, in dollars and in the app's own words for
///   statuses, and what to do next.
/// - Any other refusal keeps its words, without record ids or `snake_case`.
enum ServerWords {
    static let signedOut = "Your session expired. Sign in again."
    static let roleRefused = "Your role can\u{2019}t do this. Ask your office for access."
    static let notTurnedOn = "This isn\u{2019}t turned on for your company. Ask your office."
    static let missing = "This was moved or deleted. Go back and refresh."
    static let tooSlow = "That took too long to send. Check your signal and try again."
    static let tooMany = "Too many tries. Wait a minute, then try again."
    static let outage = "Thorbis couldn\u{2019}t answer just now. Try again in a minute."
    static let changed = "Someone else changed this. Refresh to see the latest, then try again."
    static let checkForm = "Something here isn\u{2019}t right. Check what you typed and try again."
    static let general = "That didn\u{2019}t go through. Try again."
    static let emailNotSetUp = "Your company\u{2019}s email isn\u{2019}t set up yet, so this can\u{2019}t be emailed. Ask your office to set it up."
    static let visitAlreadySent = "This visit was already sent. Go back to see where it stands."

    /// - Parameter subject: what was being opened ("jobs", "this invoice"), for the access line.
    static func plain(_ problem: Problem, subject: String? = nil) -> String {
        let detail = text(problem.detail)
        if problem.wordsAreOurs, let detail { return detail }
        // System text (an answer this version can't read, a bad server address). A refusal's status
        // says more than either, so it is read below.
        if (problem.status ?? 200) < 400 {
            if problem.title == "Invalid API response" { return Problem.unreadableAnswerWords }
            if problem.title == "Bad API URL" { return Problem.noServerWords }
        }
        // No status: this app's own problem, in its own words.
        guard let status = problem.status else { return detail ?? text(problem.title) ?? general }
        switch status {
        case ..<400:
            return detail ?? text(problem.title) ?? general
        case 401:
            // At sign-in a 401 carries the reason ("Invalid email or password"); keep it.
            return sentence(detail) ?? sentence(problem.title) ?? signedOut
        case 403:
            if let subject { return "Ask your office for access to \(subject)." }
            if problem.category == "feature_unavailable" || detail.map(isSwitchedOff) == true { return sentence(detail) ?? notTurnedOn }
            return sentence(detail) ?? roleRefused
        case 404: return sentence(detail) ?? missing
        case 408: return tooSlow
        case 429: return tooMany
        case 500...: return outage
        default: break
        }
        let fields = issues(detail, listed: problem.errors)
        if !fields.isEmpty, problem.category == "validation" || problem.title == "validation" || detail?.hasPrefix(validationPrefix) == true {
            return validation(fields)
        }
        if let detail { return rewritten(detail) ?? cleaned(detail) }
        if let title = text(problem.title), !isMachineTitle(title) { return cleaned(title) }
        return status == 409 ? changed : status == 400 || status == 422 ? checkForm : general
    }

    /// The answer to one saved change (`/v1/commands`), which names the kind of refusal and no status.
    static func plain(category: String?, detail: String?) -> String {
        let status = switch category {
        case "authorization", "feature_unavailable": 403
        case "not_found": 404
        case "conflict": 409
        case "rate_limited": 429
        case "timeout": 408
        case "internal", "dependency", "capacity": 500
        default: 400
        }
        return plain(Problem(title: category, status: status, detail: detail, category: category))
    }

    // MARK: Whose words

    private static func text(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// The words when they are a sentence for a person: it starts like one, has more than one word,
    /// and holds no permission name, code or record id.
    private static func sentence(_ value: String?) -> String? {
        guard let value = text(value), let first = value.first, first.isUppercase || first.isNumber,
              value.contains(" "), !isMachineTitle(value) else { return nil }
        let machine = value.split(whereSeparator: \.isWhitespace).contains { isCode($0) || isRecordID($0) || isPermission($0) }
        return machine ? nil : value
    }

    /// Titles that only name the kind of problem (services/api problems.ts), or an HTTP phrase.
    private static func isMachineTitle(_ title: String) -> Bool {
        let title = title.lowercased()
        return title.hasPrefix("http ") || ["internal", "conflict", "validation", "authorization", "authentication", "dependency", "capacity",
                                            "timeout", "not found", "feature unavailable", "rate limited", "bad request", "forbidden",
                                            "unauthorized", "internal server error", "service unavailable", "too many requests",
                                            "request timeout", "unprocessable entity", "unprocessable content", "invalid api response", "bad api url"].contains(title)
    }

    private static func bare(_ word: Substring) -> Substring {
        var word = word
        while let last = word.last, !last.isLetter, !last.isNumber { word.removeLast() }
        while let first = word.first, !first.isLetter, !first.isNumber { word.removeFirst() }
        return word
    }
    /// `sender_not_configured`, `en_route`.
    private static func isCode(_ word: Substring) -> Bool { bare(word).wholeMatch(of: #/[a-z0-9]+(_[a-z0-9]+)+/#) != nil }
    private static let permissionVerbs: Set<Substring> = ["view", "edit", "create", "assign", "refund", "discount", "void", "send",
                                                          "manage", "delete", "approve", "record", "note"]
    /// `invoice.refund`, `organization.settings.edit`; never an address like app.thorbis.com.
    private static func isPermission(_ word: Substring) -> Bool {
        let parts = bare(word).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, let verb = parts.last, permissionVerbs.contains(verb) else { return false }
        return parts.allSatisfy { $0.wholeMatch(of: #/[a-z_]+/#) != nil }
    }
    private static func isRecordID(_ word: Substring) -> Bool { UUID(uuidString: String(bare(word))) != nil }

    /// packages/features gate.ts words it one of these two ways.
    private static func isSwitchedOff(_ detail: String) -> Bool {
        detail.hasSuffix(" is not released to this organization") || detail.hasPrefix("this organization is not entitled to ")
    }

    /// A refusal this file doesn't know, without what only a developer reads.
    private static func cleaned(_ detail: String) -> String {
        guard detail.contains("_") || detail.contains("-") else { return detail }
        return detail.split(separator: " ", omittingEmptySubsequences: false).compactMap { word -> String? in
            if isRecordID(word) { return nil }
            return isCode(word) ? word.replacingOccurrences(of: "_", with: " ") : String(word)
        }.joined(separator: " ")
    }

    // MARK: The server's developer sentences

    private static func rewritten(_ detail: String) -> String? {
        if let match = detail.firstMatch(of: #/^overpayment: total (\d+), already paid (\d+), attempted (\d+)/#),
           let total = Int(match.1), let paid = Int(match.2), let tried = Int(match.3) {
            return overpayment(total: total, paid: paid, tried: tried)
        }
        if detail.hasPrefix(closeoutPrefix) { return closeout(detail) }
        if let match = detail.firstMatch(of: #/^cannot move job from (\w+) to (\w+)/#) {
            let status = statusWords(match.1)
            if ["completed", "canceled"].contains(match.1) { return "This job is already \(status), so it can\u{2019}t change now. Refresh to see the latest." }
            return "This job is \(status) now, so it can\u{2019}t go to \(statusWords(match.2)). Refresh to see the latest."
        }
        if let match = detail.firstMatch(of: #/^cannot .*\b(job|estimate|invoice|payment)\b.* in status (\w+)/#) {
            return "This \(match.1) is \(statusWords(match.2)) now, so that can\u{2019}t be done. Refresh to see the latest."
        }
        if let match = detail.firstMatch(of: #/^cannot .* an? (completed|canceled|created|draft|issued|paid|void) (job|invoice)\b/#) {
            return "This \(match.2) is \(statusWords(match.1)) now, so that can\u{2019}t be done. Refresh to see the latest."
        }
        if detail.hasPrefix("cannot dispatch an unassigned job") { return "Assign a technician first, then dispatch this job." }
        if detail.hasPrefix("email sending is not ready for this organization") { return emailNotSetUp }
        if detail == "booking intent was already used with different facts" { return visitAlreadySent }
        if let match = detail.firstMatch(of: #/^stale (invoice|estimate)\b.*: expected \d+, current \d+/#) {
            return "Someone else changed this \(match.1). Please review the current \(match.1), then try again."
        }
        if let match = detail.firstMatch(of: #/^(invoice|estimate)\b.* changed: expected \d+, current \d+/#) {
            return "Someone else changed this \(match.1). Please review the current \(match.1), then try again."
        }
        if detail.hasPrefix("estimate draft changed since it was read") {
            return "Someone else changed this estimate. Please review the current estimate, then try again."
        }
        if detail.hasPrefix("not permitted: ") { return roleRefused }
        if isSwitchedOff(detail) { return notTurnedOn }
        if detail.firstMatch(of: #/^[a-z][a-z -]* not found: /#) != nil { return missing }
        return nil
    }

    /// Cents become dollars, and the amount that can still be taken is said.
    private static func overpayment(total: Int, paid: Int, tried: Int) -> String {
        let left = max(0, total - paid)
        guard left > 0 else { return "This invoice is already paid in full, so no more can be taken." }
        return "\(dollars(tried)) is more than what\u{2019}s owed. The most you can take is \(dollars(left))."
    }

    private static func dollars(_ cents: Int) -> String {
        (Decimal(cents) / 100).formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    /// The app's own words for a status, inside a sentence.
    private static func statusWords(_ status: Substring) -> String {
        switch status {
        case "created": "not scheduled"
        case "en_route": "on the way"
        case "completed": "finished"
        case "paused": "on hold"
        default: status.replacingOccurrences(of: "_", with: " ")
        }
    }

    // MARK: Finishing a job

    private static let closeoutPrefix = "closeout policy blocks completion: "

    /// Each missing thing comes as "<what> (next: <action>)", joined by "; " (jobs.complete).
    private static func closeout(_ detail: String) -> String {
        var steps: [String] = []
        for match in detail.dropFirst(closeoutPrefix.count).matches(of: #/(.*?) \(next: ([a-z_]+)(?::([^)]*))?\)(?:; )?/#) {
            let step = closeoutStep(what: match.1, action: match.2, key: match.3)
            if !steps.contains(step) { steps.append(step) }
        }
        guard !steps.isEmpty else { return "This job isn\u{2019}t ready to finish. Refresh it to see what\u{2019}s left." }
        return "Before you finish this job: \(steps.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."
    }

    private static func closeoutStep(what: Substring, action: Substring, key: Substring?) -> String {
        switch action {
        case "add_job_note": return "add a note"
        case "add_job_photo":
            guard let match = what.firstMatch(of: #/requires (\d+) photo\(s\); the job has (\d+)/#),
                  let needed = Int(match.1), let have = Int(match.2), needed > have else { return "add a photo" }
            let more = have == 0 ? "" : " more"
            return needed - have == 1 ? "add 1\(more) photo" : "add \(needed - have)\(more) photos"
        case "collect_customer_authorization": return "get the customer\u{2019}s signature"
        case "collect_payment": return "collect what\u{2019}s owed"
        case "record_unpaid_disposition": return "say why it isn\u{2019}t paid"
        case "reconcile_commercial_state": return "ask your office to check its invoice"
        case "acknowledge_check":
            if let label = what.firstMatch(of: #/^required check not acknowledged: (.+)$/#)?.1 { return "check off \u{201C}\(label)\u{201D}" }
            return "check off \u{201C}\((key ?? "the checklist").replacingOccurrences(of: "_", with: " "))\u{201D}"
        default: return action.replacingOccurrences(of: "_", with: " ")
        }
    }

    // MARK: A form with something wrong in it

    private static let validationPrefix = "validation failed: "

    /// The fields a validation refusal names: `errors[]` when the server sends it, else the detail
    /// ("validation failed: email: Invalid email: Received …; name: …").
    private static func issues(_ detail: String?, listed: [ProblemIssue]?) -> [(path: String, message: String)] {
        if let listed, !listed.isEmpty { return listed.map { ($0.path ?? "", $0.message ?? "") } }
        guard let detail, detail.hasPrefix(validationPrefix) else { return [] }
        return detail.dropFirst(validationPrefix.count).components(separatedBy: "; ").compactMap { part in
            guard let colon = part.range(of: ": ") else { return nil }
            return (String(part[..<colon.lowerBound]), String(part[colon.upperBound...]))
        }
    }

    private static func validation(_ issues: [(path: String, message: String)]) -> String {
        var said: [String] = [], toCheck: [String] = []
        for issue in issues {
            if let words = sentence(issue.message), !words.hasPrefix("Invalid "), !words.hasPrefix("Expected ") {
                // A reason written for the person who typed it.
                if !said.contains(words) { said.append(words) }
            } else if let field = fieldWords(issue.path) {
                if let most = issue.message.firstMatch(of: #/^Invalid length: Expected <=(\d+)/#).flatMap({ Int($0.1) }) {
                    said.append("Keep the \(field) to \(most.formatted(.number.locale(Locale(identifier: "en_US")))) characters.")
                } else if !toCheck.contains(field) { toCheck.append(field) }
            }
        }
        if !toCheck.isEmpty {
            said.append("Check the \(toCheck.prefix(3).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) and try again.")
        }
        return said.isEmpty ? checkForm : said.prefix(3).joined(separator: " ")
    }

    /// The field's name on the form; nil for one the person never sees (an id, a revision, a key).
    private static func fieldWords(_ path: String) -> String? {
        guard let last = path.split(separator: ".").last(where: { Int($0) == nil }) else { return nil }
        switch last {
        case "email", "customerEmail", "recipientEmail", "to": return "email address"
        case "phone", "phoneNumber", "customerPhone": return "phone number"
        case "displayName", "firstName", "lastName", "legalName": return "name"
        case "body", "note", "notes": return "note"
        case "nextAction": return "next step"
        case "amount", "unitPrice", "price", "byAmount": return "amount"
        case "startsAt", "endsAt", "scheduledFor", "requestedFor", "plannedWindow", "requestedWindow": return "date and time"
        case "lines": return "items"
        case "name", "title", "address", "reason", "description", "quantity", "message", "website", "city", "state", "label", "percent": return String(last)
        case "postalCode", "zip": return "ZIP code"
        default: return nil
        }
    }
}
