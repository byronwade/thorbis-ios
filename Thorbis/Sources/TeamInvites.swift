import SwiftUI

// Team invitations (GET/POST /v1/organization/invitations, POST .../{id}/cancel, .../{id}/resend).
// Needs organization.members.manage; the invitee accepts from the email on the web.

struct TeamInvitation: Codable, Identifiable, Hashable {
    let id: String
    let email: String
    let role: String
    let status: String
    let createdAt: String
    let expiresAt: String
    var delivery: String? = nil

    static let roles: [(id: String, label: String)] = [
        ("technician", "Technician"), ("apprentice", "Apprentice"), ("dispatcher", "Dispatcher"),
        ("csr", "Customer service"), ("office_manager", "Office manager"), ("accountant", "Accountant"),
        ("admin", "Admin"),
    ]

    /// The server's role ids (packages/permissions ROLE_IDS). An invite sent as "customer_service"
    /// was refused; older rows may still carry it, so it keeps its label.
    var roleLabel: String {
        if role == "customer_service" { return "Customer service" }
        return Self.roles.first { $0.id == role }?.label ?? role.statusLabel
    }

    /// Whether the link has run out. A newer server says so in `status`; the date says it on any.
    func isExpired(now: Date = Date()) -> Bool {
        if status == "expired" { return true }
        return JobFiltering.date(expiresAt).map { $0 <= now } ?? false
    }

    var emailFailed: Bool { delivery == "not_sent" || delivery == "not_configured" }
}

/// What the invited list shows, and what it says after an email was asked for.
enum TeamInvitationRules {
    /// An invitation that ran out is left out once the same address has a newer one that works.
    static func shown(_ invitations: [TeamInvitation], now: Date = Date()) -> [TeamInvitation] {
        let visible = invitations.filter { $0.status == "pending" || $0.status == "expired" }
        let open = Set(visible.filter { !$0.isExpired(now: now) }.map { $0.email.lowercased() })
        return visible.filter { !$0.isExpired(now: now) || !open.contains($0.email.lowercased()) }
    }

    /// The list can omit the email result returned by Create or Send again. Keep that
    /// result only for the same invitation. The current list decides which links exist.
    static func refreshed(_ fresh: [TeamInvitation], previous: [TeamInvitation]) -> [TeamInvitation] {
        let receipts = Dictionary(previous.filter { $0.delivery != nil }.map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        return fresh.map { item in
            guard item.delivery == nil || item.delivery == "already_open",
                  let receipt = receipts[item.id], receipt.email == item.email,
                  receipt.role == item.role else { return item }
            var updated = item
            updated.delivery = receipt.delivery
            return updated
        }
    }

    /// A listed invitation can be expired or have no delivery receipt.
    static func setupStatus(_ invitation: TeamInvitation, now: Date = Date()) -> String {
        if invitation.isExpired(now: now) { return "Invite expired" }
        if invitation.emailFailed { return "Email not sent" }
        return invitation.delivery == "sent" ? "Invite sent" : "Invite pending"
    }

    static func nextStep(_ invitation: TeamInvitation, canResend: Bool, canShare: Bool, now: Date = Date()) -> String? {
        if invitation.isExpired(now: now) {
            return canResend ? "Choose Send again to give them a new link." : "Ask an admin to invite this person again."
        }
        guard invitation.emailFailed else { return nil }
        if invitation.delivery == "not_configured" {
            return canShare ? "Email isn’t set up. Share the link directly." : "Ask an admin to set up email and send a new invite."
        }
        if canShare && canResend { return "Share the link directly or choose Send again to retry the email." }
        if canShare { return "Share the link directly so they can join." }
        return canResend ? "Choose Send again to retry the email." : "Ask an admin to send a new invite."
    }

    /// The list after Send again: the old invitation ended, so its row becomes the one that came back.
    static func replacing(_ id: String, with sent: TeamInvitation, in invitations: [TeamInvitation]) -> [TeamInvitation] {
        var list = invitations.filter { $0.id != sent.id }
        guard let row = list.firstIndex(where: { $0.id == id }) else { return [sent] + list }
        list[row] = sent
        return list
    }

    /// Said after a new invitation was made.
    static func createdWords(_ invitation: TeamInvitation) -> String {
        switch invitation.delivery {
        case "sent": "Invite sent to \(invitation.email)."
        case "not_configured": "Invite created for \(invitation.email). Email isn\u{2019}t set up, so no email went out. Open it below to share the link."
        case "not_sent": "Invite created for \(invitation.email), but the email didn\u{2019}t go out. Open it below to send it again or share the link."
        default: "Invite created for \(invitation.email). Email delivery was not confirmed. Open the invite to share the link."
        }
    }

    /// Said after Send again. `wentOut` is false when no email is on its way.
    static func resentWords(_ invitation: TeamInvitation) -> (text: String, wentOut: Bool?) {
        switch invitation.delivery {
        case "sent": ("New email sent to \(invitation.email). The old link no longer works.", true)
        case "already_open": ("This invitation already has a new link. No second email was sent.", nil)
        case "not_configured": ("Email isn\u{2019}t set up, so no email went out. Share the link instead.", false)
        case "not_sent": ("The new email to \(invitation.email) didn\u{2019}t go out. Send it again, or share the link.", false)
        default: ("Your new link is ready. Email delivery was not confirmed.", nil)
        }
    }

    /// An invitation to be an Admin is sent again only by somebody who may change permissions, as
    /// the server checks.
    static func canResend(_ invitation: TeamInvitation, managesPermissions: Bool) -> Bool {
        invitation.role != "admin" || managesPermissions
    }
}

private struct InvitationPage: Decodable { let items: [TeamInvitation]; let nextCursor: String? }

extension APIClient {
    func pendingInvitations(requireComplete: Bool = false, whileCurrent: (() -> Bool)? = nil) async throws -> [TeamInvitation] {
        try await invitationPages(requireComplete: requireComplete, whileCurrent: whileCurrent).items
    }

    /// The open invitations up to `cap`, and whether the server still had a page the loop did not
    /// read, so the Team screen can say its list is not the whole set.
    func openInvitations(cap: Int = 500) async throws -> (items: [TeamInvitation], more: Bool) {
        try await invitationPages(requireComplete: false, whileCurrent: nil, cap: cap)
    }

    private func invitationPages(requireComplete: Bool, whileCurrent: (() -> Bool)?, cap: Int = 500) async throws -> (items: [TeamInvitation], more: Bool) {
        var items: [TeamInvitation] = []
        var cursor: String?
        var seen: Set<String> = []
        var pages = 0
        repeat {
            let page: InvitationPage = try await send("GET", "/v1/organization/invitations",
                                                      queryItems: [URLQueryItem(name: "limit", value: "100")], cursor: cursor, requireFresh: requireComplete)
            guard whileCurrent?() ?? true else {
                throw CancellationError()
            }
            pages += 1
            items += requireComplete ? page.items.filter { $0.status == "pending" && !$0.isExpired() } : page.items
            if requireComplete && !items.isEmpty { return (items, page.nextCursor != nil) }
            if let next = page.nextCursor, requireComplete {
                guard pages < 500, seen.insert(next).inserted, items.count < 500 else {
                    throw Problem(title: "Incomplete invitations", status: nil, detail: "Could not check every invitation.")
                }
            }
            guard page.nextCursor != cursor else { break }
            // A cursor seen before means the server is going in circles; stop with what we have.
            if let next = page.nextCursor, !requireComplete, !seen.insert(next).inserted { break }
            cursor = page.nextCursor
        } while cursor != nil && items.count < cap && pages < 500
        // Every stop above leaves `cursor` set while the server still had a page to give.
        return (items, cursor != nil)
    }

    func invite(email: String, role: String) async throws -> TeamInvitation {
        struct Body: Encodable { let email: String; let role: String }
        return try await send("POST", "/v1/organization/invitations", body: Body(email: email, role: role))
    }

    func cancelInvitation(_ id: String) async throws -> TeamInvitation {
        let safe = try Self.pathSegment(id, invalid: "Invalid invitation ID")
        return try await send("POST", "/v1/organization/invitations/\(safe)/cancel")
    }

    /// Ends this invitation, makes a new one for the same person and role, and emails it. The
    /// answer is the new invitation, with what became of the email in `delivery`.
    func resendInvitation(_ id: String) async throws -> TeamInvitation {
        let safe = try Self.pathSegment(id, invalid: "Invalid invitation ID")
        return try await send("POST", "/v1/organization/invitations/\(safe)/resend")
    }

    /// Whether this server can send an invitation again. It is asked about an id that can't exist:
    /// a server with the route refuses the id, one without it has no such page, and neither changes
    /// anything. The answer is kept for this server.
    func canResendInvitations() async -> Bool {
        let origin = normalizedOrigin ?? ""
        if let known = InvitationResend.known[origin] { return known }
        do { _ = try await resendInvitation("none") } catch let problem as Problem {
            guard let status = problem.status, (400..<500).contains(status), ![401, 408, 429].contains(status) else { return false }
            InvitationResend.known[origin] = !problem.isMissingRoute
        } catch { return false }
        return InvitationResend.known[origin] ?? false
    }
}

/// Which servers can send an invitation again, asked once each while the app runs.
@MainActor private enum InvitationResend {
    static var known: [String: Bool] = [:]
}

/// Invite someone by email with a starting role. Admin needs both owner capabilities.
struct InviteMemberSheet: View {
    let onSent: (TeamInvitation) async -> Void
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.noSignal) private var noSignal
    @State private var email = ""
    @State private var role = "technician"
    @State private var busy = false
    @State private var error: String?
    @State private var emailProblem: String?
    @FocusState private var emailFocused: Bool

    private var roles: [(id: String, label: String)] {
        TeamInvitation.roles.filter { $0.id != "admin" || session.can("organization.permissions.manage") }
    }
    private var valid: Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("@") && trimmed.contains(".") && trimmed.count <= 254
    }

    private var roleLabel: String {
        RolePickerSheet.name(for: role) ?? roles.first { $0.id == role }?.label ?? role.statusLabel
    }
    @State private var pickingRole = false
    private var companyName: String { session.activeOrganization?.name ?? "your company" }

    private var roleDetail: String? {
        RolePickerSheet.roles.first { $0.serverID == role }?.detail
    }

    /// Paper 62C: Cancel, the title and the blue "Send invite" pill over two cards: who it goes to
    /// (the server invites by email only, so Paper's name and mobile fields are left out), then
    /// the role with what it can do and how the invite is sent. The commit is never pre-disabled.
    var body: some View {
        VStack(spacing: 0) {
            PaperTaskBar(title: "Invite member", cancelDisabled: busy,
                         commit: ThorbisSheetHeaderAction(title: "Send invite", busy: busy, identifier: "team-invite-send",
                                                          needsSignal: "Inviting someone needs a connection.") {
                             Task { await press() }
                         }) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TeamCard {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Email").font(Theme.font(13)).foregroundStyle(Theme.muted).accessibilityHidden(true)
                            TextField("", text: $email, prompt: .placeholder("mike@reyesplumbing.com"))
                                .font(Theme.font(17, weight: .medium))
                                .keyboardType(.emailAddress).textContentType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .focused($emailFocused)
                                .submitLabel(.send)
                                .onSubmit { if !noSignal { Task { await press() } } }
                                .onChange(of: email) { _, _ in emailProblem = nil }
                                .accessibilityLabel("Email")
                        }
                        .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let emailProblem { FieldProblem(message: emailProblem).padding(.horizontal, 4) }
                    TeamCard {
                        // Paper 14B: the role is chosen on its own sheet, each with what it can do.
                        Button { ThorbisKeyboard.dismiss { pickingRole = true } } label: {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Role").font(Theme.font(13)).foregroundStyle(Theme.muted)
                                    Text(roleLabel).font(Theme.font(17, weight: .medium)).foregroundStyle(Theme.foreground)
                                    if let roleDetail {
                                        Text(roleDetail).font(Theme.font(14)).foregroundStyle(Theme.muted)
                                            .multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                PaperIcon(.chevronRight, size: 16, color: Theme.muted).accessibilityHidden(true)
                            }
                            .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityLabel("Role, \(roleLabel)")
                        .accessibilityHint("Chooses the role")
                        .accessibilityIdentifier("team-invite-role")
                        WellDivider(leading: 0)
                        HStack(spacing: 8) {
                            Text("Send invite by").font(Theme.font(16)).foregroundStyle(Theme.foreground)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("Email").font(Theme.font(16)).foregroundStyle(Theme.muted)
                        }
                        .padding(.horizontal, PaperCardMetrics.inset)
                        .frame(minHeight: 56)
                        .accessibilityElement(children: .combine)
                    }
                    Text("They get a link to join \(companyName). It works for 7 days. You can change the role any time.")
                        .font(Theme.font(13)).foregroundStyle(Theme.subtleForeground)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                    if let error { ErrorBanner(message: error).padding(.horizontal, -PaperCardMetrics.margin) }
                }
                .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 20).padding(.bottom, 24)
            }
        }
        .foregroundStyle(Theme.foreground)
        .background(Theme.canvas)
        .presentationDetents([.large])
        .onAppear {
            emailFocused = true
            #if DEBUG
            if PaperPreview.opensSheet("team-role-picker") { emailFocused = false; pickingRole = true }
            #endif
        }
        .sheet(isPresented: $pickingRole) {
            RolePickerSheet(current: role, allowed: Set(roles.map(\.id))) { role = $0 }
        }
        // MA-16: a typed address is not lost to a stray swipe.
        .interactiveDismissDisabled(busy || !email.isEmpty)
    }

    /// Validate on commit: say what's wrong under the email instead of locking Send.
    private func press() async {
        guard valid else {
            emailProblem = email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Add their email, like mike@reyesplumbing.com." : "Check the email address, like mike@reyesplumbing.com."
            return
        }
        await send()
    }

    private func send() async {
        // Return and the bar button both land here; one invite per press.
        guard !busy, valid else { return }
        busy = true
        defer { busy = false }
        do {
            let invitation = try await api.invite(email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), role: role)
            await onSent(invitation)
            dismiss()
        } catch is CancellationError {
        } catch let problem as Problem where problem.status == 409 && problem.code != "invitation_limit" {
            // At the limit of 50 the server says which limit it is and what to do.
            error = "That email already belongs to someone on the team or has an open invite."
        } catch {
            self.error = error.isConnectivityFailure ? "Inviting needs a connection." : error.localizedDescription
        }
    }
}
