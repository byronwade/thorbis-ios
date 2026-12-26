import SwiftUI

// MARK: - Danger zone (Paper v2: the foot of 67 Account and data)
//
// App Store rule 5.1.1(v): an app that lets people sign up lets them start deleting the account in
// the app. The server says whether that can be done here, what stays and what is in the way. Where
// it can't, the way on is an email to Thorbis support, written for the person.

struct AccountDeletionSection: View {
    let name: String
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = AccountDeletionModel()
    @State private var confirming = false
    @State private var handoff: DeviceHandoff?

    /// Asked again only while there is something to wait for and somebody can see it.
    private var watching: Bool { model.asksAgain && scenePhase == .active }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaperSectionLabel(title: "Danger zone")
            switch model.reading {
            case .loading:
                ThorbisLoadingLine(message: "Checking if your account can be deleted here")
            case .didNotLoad(let words):
                paragraph(AccountDeletionWords.general)
                ErrorBanner(message: "This did not load. \(words)",
                            action: .init(title: String(localized: "Try again")) { await model.tryAgain(api: api, session: session) },
                            actionIdentifier: "account-delete-reload", outer: 0)
            case .supportOnly:
                askSupport
            case .known(let overview):
                known(overview)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: session.verificationRevision) { await model.open(api: api, session: session) }
        .task(id: watching) {
            guard watching else { return }
            await model.keepAsking(api: api, session: session)
        }
        // The request that got no answer arrived after all: the page tells how it goes from here.
        .onChange(of: model.unanswered) { _, unanswered in
            if !unanswered, model.problem == nil { confirming = false }
        }
        .deviceHandoffs($handoff)
        .sheet(isPresented: $confirming) { DeleteAccountSheet(name: name, model: model) }
    }

    @ViewBuilder private func known(_ overview: AccountDeletionOverview) -> some View {
        switch AccountDeletionStanding(overview) {
        case .underWay:
            state(AccountDeletionWords.underWay, AccountDeletionWords.underWayDetail, busy: true)
        case .waiting:
            state(AccountDeletionWords.waiting, AccountDeletionWords.nothingYet)
            supportRow.padding(.top, 12)
        case .canceled:
            state(AccountDeletionWords.canceled, AccountDeletionWords.nothingYet)
            supportRow.padding(.top, 12)
        case .askSupport(let failedBefore):
            if failedBefore { failed(offered: false, blocked: false) }
            askSupport
        case .blocked(let failedBefore):
            if failedBefore { failed(offered: false, blocked: true) }
            paragraph(AccountDeletionWords.general)
            AccountGroup(title: "Before you can delete it") {
                ForEach(Array(overview.blockers.enumerated()), id: \.offset) { index, blocker in
                    if index > 0 { WellDivider(leading: PaperCardMetrics.inset) }
                    AccountDeletionBlockerRow(blocker: blocker) { await model.read(api: api, session: session) }
                }
            }
            paragraph("Can\u{2019}t change this yourself? Write to Thorbis support. Nothing is deleted until support has answered you.")
                .padding(.top, 14)
            supportRow
        case .offered(let failedBefore):
            if failedBefore { failed(offered: true, blocked: false) }
            if model.unanswered { state(AccountDeletionProblem.noAnswer.title, AccountDeletionProblem.noAnswer.words).padding(.bottom, 14) }
            paragraph(AccountDeletionWords.general)
            Button { confirming = true } label: {
                HStack(spacing: 8) {
                    PaperIcon(.acctTrash, size: 15, color: Theme.destructive)
                    Text(model.unanswered ? "Try again" : "Delete my account")
                }
                .paperButton(.card, tone: .dangerQuiet, fills: true)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Asks for your password before anything is deleted")
            .accessibilityIdentifier("account-delete")
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(Theme.font(14)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4).padding(.bottom, 14)
    }

    private func failed(offered: Bool, blocked: Bool) -> some View {
        state(AccountDeletionWords.failed, AccountDeletionWords.failedDetail(offered: offered, blocked: blocked))
            .padding(.bottom, 14)
    }

    /// Where the person's own request stands: a bold line and what it means for them.
    private func state(_ title: String, _ detail: String, busy: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if busy { ProgressView().controlSize(.small).tint(Theme.muted).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.font(16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(Theme.font(14)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14).padding(.horizontal, 16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account-deletion-state")
        .onAppear { AccessibilityNotification.Announcement("\(title). \(detail)").post() }
    }

    @ViewBuilder private var askSupport: some View {
        paragraph(AccountDeletionWords.general)
        paragraph(AccountDeletionWords.support(address: SupportReport.address))
        supportButton("Ask us to delete my account")
    }

    private var supportRow: some View { supportButton("Email support") }

    private func supportButton(_ title: String) -> some View {
        Button { handoff = AccountDeletionSupport.draft(email: session.user?.email).map(DeviceHandoff.mail) } label: {
            Text(title).paperButton(.card, tone: .quiet, fills: true)
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("Starts an email to Thorbis support")
        .accessibilityIdentifier("account-delete-support")
    }
}

/// The email that asks Thorbis support to delete the account. The person reads it and sends it.
enum AccountDeletionSupport {
    static func draft(email: String?) -> MailDraft? {
        MailDraft(recipients: [SupportReport.address], cc: [], bcc: [], subject: AccountDeletionWords.supportSubject,
                  body: AccountDeletionWords.supportBody(email: email))
    }
}

/// One thing in the way, in the server's words, and where to change it when that is in the app.
private struct AccountDeletionBlockerRow: View {
    let blocker: AccountDeletionOverview.Blocker
    let onChanged: () async -> Void
    @EnvironmentObject private var session: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(blocker.title).font(Theme.font(16, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text(blocker.message).font(Theme.font(14)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let elsewhere = blocker.openCompanyFirst(openCompanyID: session.activeOrganization?.id) {
                    Text(elsewhere).font(Theme.font(14)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account-delete-blocker")
            if blocker.isAnsweredByOwnership(openCompanyID: session.activeOrganization?.id) {
                NavigationLink { AccountOwnershipPage(onChanged: onChanged).thorbisBackButton() } label: {
                    Text("Transfer ownership").paperButton(.secondary, tone: .tinted)
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Opens the page where you choose the new owner")
                .accessibilityIdentifier("account-delete-transfer")
                .padding(.top, 6)
            }
        }
        .padding(.vertical, 14).padding(.horizontal, PaperCardMetrics.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Team's Ownership page, reached from the account: it needs the team first, and with nobody else
/// on the team it says where to start instead of showing an owner and nothing to do.
struct AccountOwnershipPage: View {
    let onChanged: () async -> Void
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @State private var members: [RoleMember]?
    /// Decided once, when the team is read: handing the company over takes that right away, and the
    /// page must stay until it has closed itself.
    @State private var canHandOver = false
    @State private var problem: String?

    var body: some View {
        Group {
            if let members, canHandOver {
                OwnershipView(members: members, onChanged: onChanged)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        PaperPageTitle(title: "Ownership", subtitle: session.activeOrganization?.name)
                        if members != nil {
                            PaperEmptyState(symbol: "person.2", title: "Nobody to hand it to yet",
                                            message: "Invite someone in Team first. Once they have joined, you can make them the owner here.")
                        } else if let problem {
                            ErrorBanner(message: problem, action: .init(title: String(localized: "Try again")) { await load() },
                                        actionIdentifier: "account-ownership-reload")
                        } else {
                            SkeletonRows(count: 2)
                        }
                    }
                    .padding(.bottom, 44)
                }
                .foregroundStyle(Theme.foreground)
                .background(Theme.canvas)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard members == nil else { return }
        problem = nil
        do {
            let team = try await api.roleMembers()
            canHandOver = team.contains { OwnershipTransferRules.canOffer($0, session: session) }
            members = team
        } catch is CancellationError {
        } catch {
            problem = error.plainMessage(subject: "your team")
        }
    }
}

// MARK: - 68 Delete account

/// What goes and what stays, then the password; then the last question; then one request.
struct DeleteAccountSheet: View {
    let name: String
    @ObservedObject var model: AccountDeletionModel
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @EnvironmentObject private var pendingMedia: PendingMediaStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var password = ""
    @State private var missingPassword = false
    /// When the last question came up, so the second half of a double tap on Continue deletes nothing.
    @State private var askedAt = Date.distantPast
    @State private var handoff: DeviceHandoff?
    @FocusState private var passwordFocused: Bool
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch model.step {
                case .password: passwordStep
                case .lastQuestion: lastQuestion
                }
            }
            .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Theme.foreground)
        .thorbisSheetPresentation([.large])
        .interactiveDismissDisabled(model.busy)
        .deviceHandoffs($handoff)
        .onChange(of: model.step) { _, step in
            if step == .lastQuestion { askedAt = Date() }
            titleFocused = true
        }
        .onChange(of: model.problem) { _, problem in
            if let problem { AccessibilityNotification.Announcement("\(problem.title). \(problem.words)").post() }
        }
        .onDisappear {
            password = ""
            model.leave()
        }
    }

    // MARK: Password

    @ViewBuilder private var passwordStep: some View {
        title("Delete account?")
        Text("This deletes \(name)\u{2019}s Thorbis account.")
            .font(Theme.font(15)).foregroundStyle(Theme.subtle)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)

        label("Deleted")
        ForEach(["Your login and password", "Name, phone, email, photo", "Saved signature and preferences"], id: \.self) { item in
            HStack(spacing: 0) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: 26, alignment: .leading).accessibilityHidden(true)
                Text(item).font(Theme.font(16, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 34)
        }

        if let kept = model.reading.overview?.kept, !kept.isEmpty {
            label("What stays")
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(kept.enumerated()), id: \.offset) { _, line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.title).font(Theme.font(15, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(line.explanation).font(Theme.font(14)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("account-delete-kept")
                }
            }
            .padding(.vertical, 14).padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }

        label("Your password").accessibilityHidden(true)
        SecureField("Your password", text: $password, prompt: .placeholder("Password"))
            .font(Theme.font(16, weight: .medium))
            .textContentType(.password)
            .submitLabel(.continue)
            .focused($passwordFocused)
            .onSubmit { Task { await checkPassword() } }
            .onChange(of: password) { _, _ in missingPassword = false }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityLabel("Your password")
            .accessibilityHint("Checks that it is you. Nothing is deleted yet.")
            .accessibilityIdentifier("account-delete-password")
        if missingPassword {
            FieldProblem(message: "Enter your password to confirm it\u{2019}s you.").padding(.top, 6)
        }
        problem
        buttons(leave: "Keep my account", go: "Continue", tone: .dangerQuiet, id: "account-delete-continue") { await checkPassword() }
    }

    private func checkPassword() async {
        guard !model.busy else { return }
        guard !password.isEmpty else { missingPassword = true; passwordFocused = true; return }
        let typed = password
        password = ""
        passwordFocused = false
        await model.checkPassword(typed, api: api)
        if model.step == .password { passwordFocused = true }
    }

    // MARK: The last question

    @ViewBuilder private var lastQuestion: some View {
        title("Delete your account for good?")
        VStack(alignment: .leading, spacing: 12) {
            ForEach(AccountDeletionWords.lastQuestion(waitingVisits: model.reading.overview?.waitingVisits ?? 0,
                                                      unsentChanges: outbox.unsentCount,
                                                      unsentFiles: pendingMedia.totalPendingCount), id: \.self) { line in
                Text(line).font(Theme.font(16, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 14).padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warningSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account-delete-last-question")
        .padding(.top, 14)
        problem
        buttons(leave: model.unanswered ? "Close" : "Keep my account", go: model.unanswered ? "Try again" : "Delete now",
                tone: .danger, id: "account-delete-commit") { await deleteAccount() }
    }

    private func deleteAccount() async {
        guard Date().timeIntervalSince(askedAt) > 0.7 else { return }
        if await model.deleteAccount(api: api, session: session) { dismiss() }
    }

    // MARK: Parts

    private func title(_ text: String) -> some View {
        Text(text)
            .font(Theme.font(22, weight: .bold)).tracking(-0.44)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($titleFocused)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.muted)
            .padding(.top, 18).padding(.bottom, 8)
    }

    @ViewBuilder private var problem: some View {
        if let problem = model.problem {
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.title).font(Theme.font(15, weight: .semibold))
                    .foregroundStyle(problem == .noAnswer ? Theme.warning : Theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
                Text(problem.words).font(Theme.font(14)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4).padding(.top, 14)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account-delete-outcome")
        }
    }

    /// Leaving is always there. The way on goes when the same answer would only come back.
    @ViewBuilder
    private func buttons(leave: String, go: String, tone: PaperControl.Tone, id: String,
                         run: @escaping @MainActor () async -> Void) -> some View {
        let way = model.problem?.way
        let stuck = way == .close || way == .support
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Button { dismiss() } label: {
                Text(stuck ? "Close" : leave).paperButton(.commit, tone: .quiet, fills: true)
            }
            .buttonStyle(PressStyle())
            .disabled(model.busy)
            .accessibilityIdentifier("account-delete-keep")
            if way == .support {
                Button { handoff = AccountDeletionSupport.draft(email: session.user?.email).map(DeviceHandoff.mail) } label: {
                    Text("Email support").paperButton(.commit, tone: .tinted, fills: true)
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Starts an email to Thorbis support")
                .accessibilityIdentifier("account-delete-sheet-support")
            } else if !stuck {
                Button { Task { await run() } } label: {
                    HStack(spacing: 6) {
                        if model.busy { ProgressView().controlSize(.small).tint(tone == .danger ? Color.white : Theme.muted) }
                        Text(go)
                    }
                    .paperButton(.commit, tone: tone, fills: true)
                }
                .buttonStyle(PressStyle())
                .disabled(model.busy)
                .accessibilityIdentifier(id)
            }
        }
        .padding(.top, 20)
    }
}

#if DEBUG
extension AccountDeletionOverview {
    /// The preview person's answer once deletion is switched on, for `--paper-preview-screen acct-delete`.
    static let preview = AccountDeletionOverview(
        available: true,
        kept: [.init(id: "company_business_records", explanation: "Jobs, invoices and photos belong to your company and stay with it."),
               .init(id: "backups", explanation: "Copies in our backups are cleared as the backups expire.")],
        blockers: [], waitingVisits: 3, request: nil)
}
#endif
