import Foundation

// Where an invitation stands, read from its link before anything is asked of the person
// (POST /v1/public/invitation-links/read, signed out or in). A server without the route answers
// "missing"; then the join flow works as before: account first, and one refusal for every
// invitation that no longer works.

struct InvitationLinkReading: Decodable, Equatable {
    /// "pending", "accepted", "rejected", "canceled" or "expired".
    let status: String
    let organizationName: String
    /// The invited address with most of it hidden ("s\u{2022}\u{2022}\u{2022}@example.com").
    let emailHint: String?
    /// Whether it was sent to the signed-in account's address, or to the address asked about.
    /// Left out or null when neither is known.
    let forThisEmail: Bool?
    /// Sent only to the person it was made for, signed in.
    let organizationId: String?
}

/// An invitation that can't be answered here, and why.
enum InvitationEnding: Equatable {
    case canceled(company: String)
    case expired(company: String)
    case declined(company: String)
    /// The signed-in person joined with it already.
    case onTeam(company: String, organizationID: String?)
    /// Used, and nobody is signed in to say by whom.
    case used(company: String)
    case someoneElse(company: String, hint: String?)

    /// Nil when the invitation can still be answered. Canceled and expired come first: who it was
    /// for no longer matters then.
    static func from(_ reading: InvitationLinkReading, signedIn: Bool) -> InvitationEnding? {
        let named = reading.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let company = named.isEmpty ? "the company" : named
        switch reading.status {
        case "canceled": return .canceled(company: company)
        case "expired": return .expired(company: company)
        case "rejected": return .declined(company: company)
        default: break
        }
        if signedIn, reading.forThisEmail == false { return .someoneElse(company: company, hint: reading.emailHint) }
        guard reading.status == "accepted" else { return nil }
        return signedIn ? .onTeam(company: company, organizationID: reading.organizationId) : .used(company: company)
    }

    var title: String {
        switch self {
        case .canceled: "This invitation was canceled"
        case .expired: "This invitation has expired"
        case .declined: "You declined this invitation"
        case .onTeam: "You are on this team"
        case .used: "This invitation was already used"
        case .someoneElse: "This invitation is for someone else"
        }
    }

    /// - Parameter account: the signed-in address, for an invitation sent to another one.
    func message(account: String? = nil) -> String {
        switch self {
        case .canceled(let company):
            return "It was taken back. If you still need to join, ask \(company) to send a new one."
        case .expired(let company):
            return "Ask \(company) for a new one."
        case .declined(let company):
            return "You did not join \(company). If you changed your mind, ask them to invite you again."
        case .onTeam(let company, _):
            return "You already joined \(company)."
        case .used(let company):
            return "If you joined \(company) with it, sign in to open the company."
        case .someoneElse(let company, let hint):
            let sent = hint.map { "It went to \($0) from \(company)." } ?? "\(company) sent it to a different email address."
            return account.map { "\(sent) You are signed in as \($0)." } ?? sent
        }
    }
}

extension APIClient {
    /// Nil from a server that can't read invitation links yet. An invitation that never existed is
    /// a 404 with words, and is thrown.
    /// - Parameter email: an address typed on the form, to ask whether the invitation is for it.
    func invitationLink(id: String, email: String? = nil) async throws -> InvitationLinkReading? {
        struct Body: Encodable { let invitationId: String; let email: String? }
        do {
            return try await send("POST", "/v1/public/invitation-links/read",
                                  body: Body(invitationId: id, email: email), authed: false)
        } catch let problem as Problem where problem.isMissingRoute {
            return nil
        }
    }
}
