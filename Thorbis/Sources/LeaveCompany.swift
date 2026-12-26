import SwiftUI

// Ending your own place in the company you have open (GET then POST /v1/organization/leave). The
// server says whether you can and why not. The account stays, and so does the past work. A server
// without the route offers nothing here.

/// What leaving would mean right now.
struct LeaveOverview: Decodable, Equatable {
    let organizationId: String
    let allowed: Bool
    /// Why not yet, in words to show; there exactly when `allowed` is false.
    let reason: String?
    /// Visits not started yet. They go back to the office without a technician.
    let waiting: Int
}

struct LeftCompany: Decodable, Equatable {
    let organizationId: String
    let releasedVisits: Int
}

extension APIClient {
    /// Nil from a server that has no way to leave yet.
    func leaveOverview() async throws -> LeaveOverview? {
        do {
            return try await send("GET", "/v1/organization/leave", requireFresh: true)
        } catch let problem as Problem where problem.isMissingRoute {
            return nil
        }
    }

    /// The company is named, so one that was switched on another screen is never the one left.
    func leaveCompany(organizationID: String) async throws -> LeftCompany {
        struct Body: Encodable { let organizationId: String }
        return try await send("POST", "/v1/organization/leave", body: Body(organizationId: organizationID))
    }
}

/// What the screen says. Pure, so the words are tested.
enum LeaveCompanyWords {
    static let about = "Ends your membership in the company you have open. Your Thorbis account stays."
    static let needsConnection = "Leaving a company needs a connection."

    /// What leaving changes, said before it happens.
    static func consequences(waiting: Int) -> String {
        let visits = switch waiting {
        case ...0: ""
        case 1: " The visit you have not started goes back to the office."
        default: " The \(waiting) visits you have not started go back to the office."
        }
        return "You lose access right away on every device.\(visits) Your past work stays with the company. To come back, you need a new invitation."
    }

    /// Work still on this phone for this company. Once you are out it can never be sent, so it is
    /// said before, and deleted after.
    static func unsent(_ work: UnsentWork) -> String? {
        var parts: [String] = []
        if work.changes > 0 { parts.append("\(work.changes) change\(work.changes == 1 ? "" : "s")") }
        if work.files > 0 { parts.append("\(work.files) photo\(work.files == 1 ? " or document" : "s or documents")") }
        if work.checklists > 0 { parts.append("\(work.checklists) checklist\(work.checklists == 1 ? "" : "s")") }
        guard let last = parts.popLast() else { return nil }
        let named = parts.isEmpty ? last : "\(parts.joined(separator: ", ")) and \(last)"
        let one = work.total == 1
        return "\(named) on this phone \(one ? "is" : "are") not sent yet. Leaving deletes \(one ? "it" : "them")."
    }

    static func left(_ company: String) -> String { "You left \(company)" }

    static func released(_ visits: Int) -> String? {
        switch visits {
        case ...0: nil
        case 1: "1 visit went back to the office."
        default: "\(visits) visits went back to the office."
        }
    }

    static func message(for error: Error) -> String {
        // Without an answer nobody knows yet whether it arrived.
        if error.isConnectivityFailure {
            return "Thorbis didn\u{2019}t answer, so you may still be in the company. Check your connection and try again."
        }
        return error.plainMessage()
    }
}

/// Said once, over whichever screen opens after leaving.
struct LeftCompanyNotice: Equatable {
    let company: String
    let releasedVisits: Int
}

/// Which servers can end a membership, kept so that with no signal the row says it needs one, and
/// only where it would work.
enum LeaveCompanyOffer {
    private static let key = "thorbis.leave-company.origin"
    static func remember(_ offered: Bool, origin: String?, defaults: UserDefaults = .standard) {
        if offered { defaults.set(origin, forKey: key) } else if defaults.string(forKey: key) == origin { defaults.removeObject(forKey: key) }
    }
    static func isKnown(origin: String?, defaults: UserDefaults = .standard) -> Bool {
        origin != nil && defaults.string(forKey: key) == origin
    }
}

/// The rows on Account and data. Nothing at all until the server says it can do this.
struct LeaveCompanySection: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @State private var overview: LeaveOverview?
    @State private var noSignal = false
    @State private var confirming = false

    private var company: String { session.activeOrganization?.name ?? "this company" }

    var body: some View {
        // A task needs something to hang on before there is a row to show.
        VStack(alignment: .leading, spacing: 0) {
            if let overview {
                AccountGroup(title: "Company") {
                    if overview.allowed {
                        Button { confirming = true } label: {
                            AccountRow(glyph: .setSignOut, glyphColor: Theme.destructive, title: "Leave \(company)",
                                       titleColor: Theme.destructive, end: .none)
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityHint("Asks once more before anything happens")
                        .accessibilityIdentifier("leave-company")
                    } else {
                        AccountRow(glyph: .setSignOut, title: "You can\u{2019}t leave \(company) yet", subtitle: overview.reason, end: .none)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("leave-company-refused")
                    }
                }
                note(LeaveCompanyWords.about)
            } else if noSignal {
                AccountGroup(title: "Company") {
                    AccountRow(glyph: .setSignOut, title: "Leave \(company)", subtitle: LeaveCompanyWords.needsConnection, end: .none)
                        .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, overview == nil && !noSignal ? 0 : 22)
        .task(id: session.verificationRevision) { await read() }
        .sheet(isPresented: $confirming) {
            if let overview {
                LeaveCompanySheet(company: company, overview: overview) { fresh in self.overview = fresh }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.font(13)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4).padding(.top, 8)
    }

    private func read() async {
        do {
            overview = try await api.leaveOverview()
            noSignal = false
            LeaveCompanyOffer.remember(overview != nil, origin: api.normalizedOrigin)
        } catch is CancellationError {
        } catch {
            noSignal = overview == nil && error.isConnectivityFailure && LeaveCompanyOffer.isKnown(origin: api.normalizedOrigin)
        }
    }
}

/// Asked once more: what is lost, what comes back to the office, and work not sent yet.
struct LeaveCompanySheet: View {
    let company: String
    let overview: LeaveOverview
    /// The server's newer answer, when it no longer lets them go.
    let onChanged: (LeaveOverview) -> Void
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @EnvironmentObject private var media: PendingMediaStore
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var problem: String?
    @State private var height: CGFloat = 360

    private var unsent: String? {
        guard let actorID = session.user?.id else { return nil }
        return LeaveCompanyWords.unsent(.waiting(actorID: actorID, organizationIDs: [overview.organizationId], origin: api.normalizedOrigin,
                                                 outbox: outbox, media: media))
    }

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .interactiveDismissDisabled(busy)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Leave \(company) now?")
                    .font(Theme.font(22, weight: .bold)).tracking(-0.22).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(LeaveCompanyWords.consequences(waiting: overview.waiting))
                    .font(Theme.font(15)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)
            if let unsent {
                HStack(alignment: .top, spacing: 10) {
                    PaperIcon(.signOutSync, size: 20, color: Theme.warning).accessibilityHidden(true)
                    Text(unsent).font(Theme.font(15, weight: .semibold)).foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .background(Theme.warningSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if let problem {
                FieldProblem(message: problem).accessibilityIdentifier("leave-company-problem")
            }
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Text("Stay").paperButton(.commit, tone: .quiet, fills: true)
                }
                .buttonStyle(PressStyle())
                .disabled(busy)
                .accessibilityIdentifier("leave-company-stay")
                Button { Task { await leave() } } label: {
                    HStack(spacing: 6) {
                        if busy { ProgressView().tint(.white) }
                        Text("Leave now")
                    }
                    .paperButton(.commit, tone: .danger, fills: true)
                }
                .buttonStyle(PressStyle())
                .disabled(busy)
                .accessibilityIdentifier("leave-company-confirm")
            }
        }
        .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func leave() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            // Asked again first: a job may have started since the page opened.
            if let latest = try await api.leaveOverview(), !latest.allowed {
                onChanged(latest)
                dismiss()
                return
            }
            // On success the session opens another company, or the screen for people with none,
            // and this sheet goes with the old one.
            try await session.leaveCompany(overview.organizationId)
        } catch is CancellationError {
        } catch {
            problem = LeaveCompanyWords.message(for: error)
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
    }
}

/// "You left X", over whichever screen the session opened next.
private struct LeftCompanyPresenter: ViewModifier {
    @EnvironmentObject private var session: SessionController

    func body(content: Content) -> some View {
        content.thorbisConfirm(session.leftCompany.map { LeaveCompanyWords.left($0.company) } ?? "",
                               message: session.leftCompany.flatMap { LeaveCompanyWords.released($0.releasedVisits) },
                               isPresented: Binding(get: { session.leftCompany != nil },
                                                    set: { if !$0 { session.leftCompany = nil } }),
                               actions: [])
    }
}

extension View {
    func leftCompanyNotice() -> some View { modifier(LeftCompanyPresenter()) }
}
