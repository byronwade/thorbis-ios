import SwiftUI

// The owner's guided setup, one job per screen (design.thorbis.com GuidedFlow). It carries the
// web panel's onboarding wizard (old Thorbis OS: welcome, company, communication, data import,
// services, team, payments, complete) onto what today's API serves:
// - facts:      GET /v1/organization/profile, POST /v1/organization/facts (queued when offline)
// - customers:  POST /v1/customer-imports
// - services:   price book items
// - team:       /v1/organization/invitations
// - get paid:   Stripe hosted onboarding (it, not Thorbis, takes owner ID, SSN, EIN and bank documents)

extension EnvironmentValues {
    /// The setup step a pushed or covered screen belongs to ("Step 2 / 10"), for a screen that
    /// shows it in its own top bar (Paper 09B, the logo crop). Nil outside guided setup.
    @Entry var setupStepLabel: String? = nil
}

enum SetupStep: String, CaseIterable, Identifiable {
    // Paper 08-17 order: welcome, company, communication, import, services, team, payments,
    // operations, ready. Legal details (no Paper screen) follows the company.
    case trade, company, legal, messages, customers, services, team, payments, hours, done
    var id: String { rawValue }

    var title: String {
        switch self {
        case .trade: "Welcome to Thorbis"
        case .company: "Tell us about the business"
        case .legal: "Legal details"
        case .messages: "How customers hear from you"
        case .customers: "Import customers"
        case .services: "Services and pricing"
        case .team: "Invite your team"
        case .payments: "Payments"
        case .hours: "Operations defaults"
        case .done: "You’re ready."
        }
    }

    /// Why we ask (GuidedFlow: reason-for-data on every step).
    var reason: String {
        switch self {
        case .trade: "Choose the work you do. You can change your trade later in Settings."
        case .company: "Add your business name, address and phone number for estimates and invoices."
        case .legal: "Optional. Payment providers and lenders ask for these, so you only type them once."
        case .messages: "Estimates and invoices are emailed in your company’s name, and replies come back to you."
        case .customers: "Bring your customers over now, or skip and add them as you go."
        case .services: "Add the services and parts you sell with prices. These become line items on estimates and invoices."
        case .team: "Choose each person’s role and invite them by email. You can finish setup before they join."
        case .payments: "Accept customer payments by card. Stripe handles sensitive details; Thorbis never stores them."
        case .hours: "Set your hours, time zone, sales tax and payment terms. Tweak what matters."
        case .done: "Your workspace is live. Pick a first action. Anything you skipped stays in Settings until you finish it."
        }
    }

    /// How a finished step reads in "Done during setup" (Paper 17).
    var doneTitle: String {
        switch self {
        case .trade: "Your trade"
        case .company: "Business profile"
        case .legal: "Legal details"
        case .messages: "Customer emails"
        case .customers: "Customer import"
        case .services: "Services and pricing"
        case .team: "Team invites"
        case .payments: "Customer payments"
        case .hours: "Hours, tax and terms"
        case .done: ""
        }
    }

    var symbol: String {
        switch self {
        case .trade: "wrench.and.screwdriver"
        case .company: "building.2"
        case .legal: "doc.text"
        case .messages: "envelope"
        case .hours: "clock"
        case .customers: "person.2"
        case .services: "book.closed"
        case .team: "person.badge.plus"
        case .payments: "creditcard"
        case .done: "checkmark.circle"
        }
    }

    /// Fact keys this step confirms, and which of them must be filled to continue.
    var facts: [String] {
        switch self {
        case .trade: ["industry", "service_areas", "business_description"]
        case .company: ["legal_name", "dba_names", "primary_phone", "primary_email", "website", "business_address", "mailing_address"]
        case .legal: ["entity_type", "formation_jurisdiction", "formation_date"]
        case .messages: ["email_sender_name", "email_sender_address"]
        case .hours: OperatingFacts.keys
        default: []
        }
    }

    var required: [String] {
        self == .company ? ["legal_name", "primary_phone", "business_address"] : []
    }

    @MainActor func permitted(_ session: SessionController) -> Bool {
        switch self {
        case .trade, .company, .legal, .messages, .hours, .payments: session.can("organization.settings.edit")
        case .customers: CustomerImportModel.permitted { session.can($0, feature: "core_crm") }
        case .services: session.can("pricebook.edit", feature: "price_book") || session.can("organization.settings.edit", feature: "price_book")
        case .team: session.can("organization.members.manage")
        case .done: true
        }
    }

    @MainActor static func steps(_ session: SessionController) -> [SetupStep] {
        allCases.filter { $0.permitted(session) }
    }
}

/// The trades the web onboarding offered (old Thorbis INDUSTRIES).
enum SetupTrades {
    static let all = ["HVAC", "Plumbing", "Electrical", "Roofing", "Landscaping", "Cleaning", "Pest control",
                      "Appliance repair", "Garage doors", "Locksmith", "General contracting", "Other"]

    static func parse(_ value: String?) -> Set<String> {
        Set((value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Known trades in list order, then anything typed elsewhere.
    static func join(_ picked: Set<String>) -> String {
        (all.filter(picked.contains) + picked.subtracting(all).sorted()).joined(separator: ", ")
    }
}

enum SetupEntityTypes {
    static let all = ["Sole proprietor", "LLC", "S corporation", "C corporation", "Partnership", "Nonprofit"]
}

/// Where this phone left setup, per company, so Later picks up on the same step.
enum SetupProgress {
    private static func key(_ organizationID: String) -> String { "thorbis.setup.step.\(organizationID)" }

    static func load(_ organizationID: String?, defaults: UserDefaults = .standard) -> SetupStep? {
        guard let organizationID, let raw = defaults.string(forKey: key(organizationID)) else { return nil }
        return SetupStep(rawValue: raw)
    }

    static func save(_ step: SetupStep, organizationID: String?, defaults: UserDefaults = .standard) {
        guard let organizationID else { return }
        defaults.set(step.rawValue, forKey: key(organizationID))
    }

    /// Steps the owner skipped, so the last screen still offers Finish after setup is reopened.
    static func skipped(_ organizationID: String?, defaults: UserDefaults = .standard) -> Set<SetupStep> {
        guard let organizationID else { return [] }
        return Set((defaults.stringArray(forKey: key(organizationID) + ".skipped") ?? []).compactMap(SetupStep.init(rawValue:)))
    }

    static func saveSkipped(_ steps: Set<SetupStep>, organizationID: String?, defaults: UserDefaults = .standard) {
        guard let organizationID else { return }
        defaults.set(steps.map(\.rawValue).sorted(), forKey: key(organizationID) + ".skipped")
    }
}

struct SetupWizardView: View {
    var start: SetupStep? = nil
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @Environment(\.dismiss) private var dismiss
    @StateObject private var facts = CompanyDetailsModel()
    @StateObject private var importer = CustomerImportModel()
    @State private var step: SetupStep = .trade
    @State private var skipped: Set<SetupStep> = []
    @State private var finished: Set<SetupStep> = []
    /// True while Continue is working, so a double tap can't finish two steps.
    @State private var advancing = false
    @State private var priceItems: [PriceBookListItem] = []
    /// The price book has rows past the first page the wizard read.
    @State private var priceMore = false
    @State private var invites: [TeamInvitation] = []
    @State private var openingInvite: TeamInvitation?
    /// The server had more open invitations than the wizard read.
    @State private var invitesMore = false
    @State private var addingItem = false
    @State private var inviting = false
    @State private var showStripe = false
    @State private var startingJob = false
    @State private var startingCustomer = false
    @State private var mailingSame = true
    @State private var formedOn = Date()
    @State private var hasFormedOn = false
    @State private var week = SetupWeek.standard
    @State private var stepError: String?
    @State private var advanced = 0
    @FocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Hours, tax and terms shows once the server knows those facts.
    private var steps: [SetupStep] {
        SetupStep.steps(session).filter { $0 != .hours || OperatingFacts.offered(facts.profile) }
    }
    private var busy: Bool { advancing || facts.saving || facts.loading || importer.phase == .checking || importer.phase == .importing }
    private var index: Int { steps.firstIndex(of: step) ?? 0 }
    /// Paper's step count, from the steps this person really has: "Step 2 / 10" on a phone
    /// (08-17), "Step 2 of 10" on iPad (T08-T17).
    private var stepLabel: String {
        sizeClass == .regular ? "Step \(index + 1) of \(steps.count)" : "Step \(index + 1) / \(steps.count)"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Paper 08-17: the 34 Bold title and its reason, 20 from the edge.
                    VStack(alignment: .leading, spacing: 4) {
                        if step == .done {
                            // The finished step's own mark: the done tick, no tile behind it.
                            PaperIcon(.setupTick, size: 28, color: Theme.success)
                                .padding(.bottom, 8)
                                .accessibilityHidden(true)
                        }
                        Text(step.title).font(Theme.font(34, weight: .bold)).tracking(-0.6)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(step.reason).font(Theme.font(15)).lineSpacing(2).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 4)
                    content.padding(.top, 24)
                    if let stepError { InlineProblem(message: stepError).padding(.horizontal, 4).padding(.top, 14) }
                }
                .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 20).padding(.bottom, 20)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .id(step)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        .safeAreaInset(edge: .bottom) { footer }
        .toolbar(.hidden, for: .navigationBar)
        .sensoryFeedback(.success, trigger: advanced)
        .sheet(isPresented: $addingItem) {
            PriceBookItemEditor(api: api, existing: nil) { Task { await loadItems() } }
        }
        .sheet(isPresented: $inviting) {
            InviteMemberSheet { invitation in
                invites.removeAll { $0.id == invitation.id }
                invites.insert(invitation, at: 0)
            }.paperPageGround()
        }
        .sheet(item: $openingInvite) { invitation in
            NavigationStack {
                TeamInviteDetailView(invitation: invitation, onResent: { old, sent in
                    invites = TeamInvitationRules.replacing(old.id, with: sent, in: invites)
                }) { revokedID in
                    invites.removeAll { $0.id == revokedID }
                    await loadInvitations()
                }
                .toolbar {
                    ThorbisToolbarItem(placement: .confirmationAction, prominent: true) {
                        Button("Done") { openingInvite = nil }
                    }
                }
            }
            .paperPageGround()
        }
        .sheet(isPresented: $startingJob) { SheetSurface { NewJobSheet() } }
        .sheet(isPresented: $startingCustomer) { SheetSurface { NewCustomerSheet() } }
        .sheet(isPresented: $showStripe, onDismiss: { Task { await loadPayments() } }) {
            NavigationStack {
                PaymentsSetupView()
                    .toolbar { ThorbisToolbarItem(placement: .confirmationAction, prominent: true) { Button("Done") { showStripe = false } } }
            }
        }
        .task {
            let resume = start ?? SetupProgress.load(session.activeOrganization?.id)
            if let resume, SetupStep.steps(session).contains(resume) { step = resume } else { step = steps.first ?? .done }
            skipped = SetupProgress.skipped(session.activeOrganization?.id)
            await facts.load(api: api)
            if facts.profile != nil { prefill() } else if !step.facts.isEmpty { stepError = facts.loadError }
            // A server without hours, tax and terms yet: go on to the step after it.
            if step == .hours, facts.profile != nil, !steps.contains(.hours) {
                step = SetupStep.allCases.drop { $0 != .hours }.dropFirst().first(where: steps.contains) ?? .done
            }
            await loadPayments()
        }
        .onChange(of: step) { _, next in
            stepError = nil
            SetupProgress.save(next, organizationID: session.activeOrganization?.id)
            Task {
                if next == .services { await loadItems() }
                if next == .team { await loadInvitations() }
            }
        }
    }

    // MARK: Chrome

    /// Paper 08-17: the back circle, "Step 2 / 10" in the middle, the step's state as a pill, and
    /// a thin brand progress line under them.
    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            // One row, so the step count, the pill and Later never overlap at large text.
            HStack(spacing: 8) {
                // Paper 08-17: the back circle is on every step. On the first one it leaves setup
                // (answers so far are saved; setup stays in Settings).
                Button {
                    if index > 0 { withAnimation(.easeOut(duration: 0.2)) { step = steps[index - 1] } } else { dismiss() }
                } label: {
                    PaperIcon(.setupBack, size: 20, color: Theme.foreground)
                        .frame(width: 44, height: 44)
                        .background(Theme.panel, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(index > 0 ? "Back" : "Close setup")
                .accessibilityIdentifier("setup-back")
                .disabled(busy)
                Spacer(minLength: 4)
                Text(stepLabel)
                    .font(Theme.font(14, weight: sizeClass == .regular ? .semibold : .medium))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                // The pill only says what is true; with none, the count stays in the middle.
                ZStack(alignment: .trailing) {
                    Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                    if !typeSize.isAccessibilitySize { statePill }
                }
            }
            .accessibilityAction(named: "Finish later") { dismiss() }
            SetupProgressLine(fraction: Double(index + 1) / Double(max(steps.count, 1)))
                .padding(.horizontal, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(index + 1) of \(steps.count)")
        }
        .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 2).padding(.bottom, 4)
        .foregroundStyle(Theme.foreground)
    }

    /// The step's own state, only from real evidence: fields the server refused, values waiting
    /// on this phone, or a step already saved.
    @ViewBuilder private var statePill: some View {
        let toFix = step.facts.filter { facts.fieldErrors[$0] != nil }.count
        if toFix > 0 {
            StatusWord(text: "\(toFix) to fix", tint: Theme.statusInProgress)
        } else if step.facts.contains(where: { facts.queued[$0] != nil }) {
            StatusWord(text: "To sync", tint: Theme.statusInProgress)
        } else if finished.contains(step) && step != .done {
            StatusWord(text: "Saved", tint: Theme.statusDone)
        }
    }

    /// Paper 08-17: the 50pt brand commit, 12 above one quiet line: the first step's promise,
    /// "Skip for now" (14 Medium, secondary), or the last step's note.
    private var footer: some View {
        VStack(spacing: 0) {
            Button {
                // Captured at tap time, so a second tap queued behind the first can't advance again.
                let from = step
                Task { await advance(from: from) }
            } label: {
                HStack(spacing: 8) {
                    if facts.saving { ProgressView() }
                    Text(step == .done ? "Open workspace" : "Continue")
                }
                .inkCommit()
            }
            .buttonStyle(PressStyle())
            .disabled(busy)
            .accessibilityIdentifier("setup-continue")
            if step == .done {
                Text("You can finish setup later from Settings")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12).padding(.bottom, 8)
            } else if index == 0 {
                Text("Answers save as you go. You can finish later in Settings.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12).padding(.bottom, 8)
            } else if step.required.isEmpty {
                Button { skip() } label: {
                    Text("Skip for now").font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.subtle)
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
        .paperActionBarGround(maxWidth: 600)
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .trade:
            // Paper 08: "What's your primary trade?" as one field. (Paper's team-size card has no
            // fact on the server, so it is not shown. Where you work and the description are in
            // Settings › Company details.)
            tradePicker
        case .company:
            // Paper 09: logo, name, address, phone. Also known as, email, website and the mailing
            // address are in Settings › Company details.
            VStack(alignment: .leading, spacing: 16) {
                if facts.profile?.catalog.contains(where: { $0.factKey == "logo" }) == true {
                    // Paper 09B: the logo's crop screen carries this step's count in its top bar
                    // ("Step 2 / 10"; iPad "Step 2 of 10 · Company").
                    CompanyLogoPicker()
                        .environment(\.setupStepLabel, sizeClass == .regular ? "\(stepLabel) · Company" : stepLabel)
                }
                factField("legal_name", "Business name", placeholder: "Wade's Plumbing", required: true)
                factField("business_address", "Business address", placeholder: "Street, city, state, ZIP", required: true, multiline: true)
                factField("primary_phone", "Phone", placeholder: "(555) 000-0000", required: true)
            }
        case .legal:
            VStack(alignment: .leading, spacing: 16) {
                PaperFormField("Business type") {
                    let current = facts.drafts["entity_type"] ?? ""
                    let options = SetupEntityTypes.all + (current.isEmpty || SetupEntityTypes.all.contains(current) ? [] : [current])
                    ThorbisMenu(items: options.map { option in
                        ThorbisMenuItem(option, isSelected: option == current) { draft("entity_type").wrappedValue = option }
                    }, title: "Business type", accessibilityLabel: "Business type") {
                        HStack {
                            Text(current.isEmpty ? "Choose" : current).font(Theme.font(16))
                                .foregroundStyle(current.isEmpty ? Theme.muted : Theme.foreground)
                            Spacer()
                            Image(systemName: "chevron.down").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                        }
                        .fieldWell()
                        .contentShape(Rectangle())
                    }
                }
                factField("formation_jurisdiction", "State where it was formed", placeholder: "Texas")
                PaperSection("Date formed") {
                    Toggle("I know the date", isOn: $hasFormedOn)
                        .font(Theme.font(16, weight: .medium)).tint(Theme.brand)
                        .padding(.horizontal, PaperCardMetrics.inset)
                        .frame(minHeight: 56)
                    if hasFormedOn {
                        WellDivider()
                        HStack {
                            Text("Date").font(Theme.font(16, weight: .medium)).accessibilityHidden(true)
                            Spacer()
                            DatePicker("Date formed", selection: $formedOn, in: ...Date(), displayedComponents: .date)
                                .datePickerStyle(.compact).labelsHidden()
                        }
                        .padding(.horizontal, PaperCardMetrics.inset)
                        .frame(minHeight: 56)
                    }
                }
                note("Owner ID, SSN, EIN, ownership and bank documents are collected by Stripe in Payments, encrypted and never stored in Thorbis.")
            }
        case .messages:
            VStack(alignment: .leading, spacing: 16) {
                factField("email_sender_name", "Name on emails", placeholder: "Wade Plumbing")
                factField("email_sender_address", "Replies go to", placeholder: "office@company.com")
                if session.can("organization.settings.edit", feature: "job_booking_notices") {
                    PaperCard {
                        NavigationLink { NoticeSettingsView() } label: {
                            PaperMenuRow("Who hears about jobs", symbol: "bell.badge", subtitle: "Email and in-app alerts for booked, changed and canceled jobs")
                        }
                        .buttonStyle(RowPressStyle())
                    }
                }
            }
        case .hours:
            VStack(alignment: .leading, spacing: 12) {
                OperatingFactsFields(model: facts, week: $week, setup: true)
                if !facts.queued.isEmpty {
                    Label("Saved on this phone. It syncs when you're back online.", systemImage: "icloud.and.arrow.up")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 4)
                }
            }
        case .customers:
            CustomerImportPanel(model: importer) { finished.insert(.customers) }
        case .services:
            // Paper 13: the quick-add well, then the price book as one card of rows.
            VStack(alignment: .leading, spacing: 0) {
                Button { addingItem = true } label: {
                    HStack(spacing: 10) {
                        PaperIcon(.setupPlus, size: 18, color: Theme.muted)
                        Text("Quick add: name · price").font(Theme.font(16)).foregroundStyle(Theme.muted)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Add").paperButton(.secondary, tone: .quiet)
                    }
                    .padding(.leading, 16).padding(.trailing, 8)
                    .frame(minHeight: 50)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(priceItems.isEmpty ? "Add your first service" : "Add another service")
                groupLabel("Your price book", trailing: priceItems.isEmpty ? nil : SetupPriceBookCount.total(priceItems.count, more: priceMore))
                PaperCard {
                    if priceItems.isEmpty {
                        Text("Nothing in your price book yet.").font(Theme.font(15)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, PaperCardMetrics.inset)
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    } else {
                        ForEach(Array(priceItems.prefix(8).enumerated()), id: \.offset) { index, item in
                            if index > 0 { WellDivider(leading: PaperCardMetrics.inset + 36) }
                            // Paper 13: the name, its unit under it, the price at the trailing edge.
                            HStack(spacing: 12) {
                                PaperIcon(.priceBook, size: 20, color: Theme.subtle).frame(width: 24)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(item.description).font(Theme.font(16, weight: .medium))
                                        .foregroundStyle(Theme.foreground)
                                    Text(item.unit).font(Theme.font(14)).foregroundStyle(Theme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(money(item.sellPrice.amount, currency: item.sellPrice.currency))
                                    .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.foreground)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 11)
                            .frame(minHeight: 56)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                if let line = SetupPriceBookCount.moreLine(count: priceItems.count, shown: 8, more: priceMore) {
                    Text(line)
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 4).padding(.top, 10)
                }
            }
        case .team:
            // Paper 14/14A: who has been invited, then "Add another teammate" and the role note.
            // (Paper types the name and contact in place; inviting needs an email and a role, so
            // the row opens the invite sheet.)
            let now = Date()
            let visible = TeamInvitationRules.shown(invites, now: now)
            VStack(alignment: .leading, spacing: 0) {
                if !visible.isEmpty {
                    groupLabel("Invitations", trailing: SetupPriceBookCount.total(visible.count, more: invitesMore)).padding(.top, -24)
                    PaperCard {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { index, invite in
                            if index > 0 { WellDivider() }
                            Button { openingInvite = invite } label: {
                                PaperListRow(title: invite.email,
                                             subtitle: "\(invite.roleLabel) · \(TeamInvitationRules.setupStatus(invite, now: now))",
                                             subtitleLines: 2)
                            }
                            .buttonStyle(RowPressStyle())
                            .accessibilityElement(children: .combine)
                            .accessibilityHint("Opens the invitation and its available actions")
                        }
                    }
                    .padding(.bottom, 10)
                    if invitesMore {
                        Text(PartialList.note(shown: visible.count, of: "invitations"))
                            .font(Theme.font(13)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 4).padding(.bottom, 10)
                    }
                }
                addRow(visible.isEmpty ? "Invite a teammate" : "Add another teammate") { inviting = true }
                note(visible.isEmpty ? "You choose each person’s role when you invite them. Change roles and permissions anytime from Business settings."
                                     : "Tap an invitation to check the link or send it again.")
            }
        case .payments:
            // Paper 15/15A: "Customer payments" with its state, what it does, then the way into Stripe.
            // (Paper's "Thorbis subscription" card and "Add payment method" are not here: the plan
            // is read-only in the app, under Settings › Subscription.)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    Text("Customer payments").font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    if finished.contains(.payments) {
                        StatusWord(text: "Cards on", tint: Theme.statusDone)
                    } else {
                        StatusWord(text: "Stripe Connect")
                    }
                }
                .padding(.horizontal, 4).padding(.top, -2).padding(.bottom, 4)
                Text(finished.contains(.payments) ? "Card payments are on. Open Stripe to check payouts."
                                                  : "Customers pay invoices by card, and Stripe pays you out to your bank. Identity verification usually finishes in minutes.")
                    .font(Theme.font(14)).lineSpacing(2).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.bottom, 12)
                Button { showStripe = true } label: {
                    HStack(spacing: 8) {
                        Text(finished.contains(.payments) ? "Manage payouts" : "Set up payouts")
                        PaperIcon(.setupArrow, size: 18, color: Theme.muted).accessibilityHidden(true)
                    }
                    .paperButton(.card, tone: .quiet, fills: true)
                }
                .buttonStyle(PressStyle())
            }
        case .done:
            doneContent
        }
    }

    /// Paper 17: what got done, a first action, then what was skipped, each one tap from finishing.
    private var doneContent: some View {
        let items = steps.filter { $0 != .done }
        let completed = items.filter { !skipped.contains($0) }
        let later = items.filter { skipped.contains($0) }
        let canBook = session.can("job.create", feature: "jobs")
        let canAddCustomer = session.can("customer.create", feature: "core_crm")
        return VStack(alignment: .leading, spacing: 0) {
            if !completed.isEmpty {
                groupLabel("Done during setup", trailing: "\(completed.count) / \(items.count)").padding(.top, -24)
                PaperCard {
                    ForEach(Array(completed.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { WellDivider(leading: PaperCardMetrics.inset + 36) }
                        HStack(spacing: 12) {
                            PaperIcon(.setupDone, size: 20, color: Theme.statusDone).frame(width: 24)
                                .accessibilityHidden(true)
                            Text(item.doneTitle).font(Theme.font(16, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, PaperCardMetrics.inset)
                        .frame(minHeight: 56)
                        .accessibilityElement(children: .combine)
                        .accessibilityValue("Done")
                    }
                }
            }
            if canBook || canAddCustomer {
                groupLabel("Start here", trailing: nil).padding(.top, completed.isEmpty ? -24 : 0)
                PaperCard {
                    if canBook {
                        startRow("Create your first job", "Put it on the schedule", glyph: .setupCalendar) { startingJob = true }
                    }
                    if canBook && canAddCustomer { WellDivider(leading: PaperCardMetrics.inset + 36) }
                    if canAddCustomer {
                        startRow("Add a customer", "Build the book you’ll bill from", glyph: .setupAddPerson) { startingCustomer = true }
                    }
                }
            }
            if !later.isEmpty {
                groupLabel("Finish later", trailing: nil)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(later) { item in
                            Button { step = item } label: {
                                Text(item.doneTitle).font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.foreground)
                                    .factChip()
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Finish \(item.doneTitle)")
                        }
                    }
                }
            }
        }
    }

    /// Paper 17's "Start here" row: a 20 glyph in a 24 slot, 16 Medium over 14 muted, a chevron.
    private func startRow(_ title: String, _ subtitle: String, glyph: PaperGlyph, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                PaperIcon(glyph, size: 20, color: Theme.subtle).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                    Text(subtitle).font(Theme.font(14)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                PaperIcon(.setupChevron, size: 18, color: Theme.muted).accessibilityHidden(true)
            }
            .padding(.leading, PaperCardMetrics.inset).padding(.trailing, 14).padding(.vertical, 11)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    /// Paper 08-17's group label: 13 Semibold muted, 4 in from the card, 22 above and 8 below,
    /// with an optional count at the trailing edge.
    private func groupLabel(_ title: String, trailing: String?) -> some View {
        PaperSectionLabel(title: title, countText: trailing)
            .padding(.top, 22)
            .accessibilityElement(children: .combine)
    }

    /// Paper 08: "What's your primary trade?" over one 50pt well with the chosen trade and a
    /// chevron. The list keeps more than one trade possible, as the server stores them.
    private var tradePicker: some View {
        let picked = SetupTrades.parse(facts.drafts["industry"])
        let shown = SetupTrades.join(picked)
        return VStack(alignment: .leading, spacing: 8) {
            fieldTitle("What’s your primary trade?")
            ThorbisMenu(items: SetupTrades.all.map { trade in
                ThorbisMenuItem(trade, isSelected: picked.contains(trade)) {
                    var next = picked
                    if next.contains(trade) { next.remove(trade) } else { next.insert(trade) }
                    facts.drafts["industry"] = SetupTrades.join(next)
                }
            }, title: "Your trades", accessibilityLabel: "Primary trade") {
                HStack(spacing: 12) {
                    Text(shown.isEmpty ? "Choose your trade" : shown)
                        .font(Theme.font(16, weight: shown.isEmpty ? .regular : .medium))
                        .foregroundStyle(shown.isEmpty ? Theme.muted : Theme.foreground)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PaperIcon(.setupChevronDown, size: 16, color: Theme.muted).accessibilityHidden(true)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("setup-trade")
            .accessibilityValue(shown.isEmpty ? "Not set" : shown)
            .sensoryFeedback(.selection, trigger: facts.drafts["industry"])
        }
    }

    // MARK: Pieces

    private func draft(_ key: String) -> Binding<String> {
        Binding(get: { facts.drafts[key] ?? "" }, set: { facts.drafts[key] = $0; facts.fieldErrors[key] = nil })
    }

    /// Paper v2: a 13 Semibold label 4 in from its field.
    private func fieldTitle(_ title: String) -> some View {
        Text(title).font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.muted)
            .padding(.horizontal, 4)
    }

    private func factField(_ key: String, _ title: String, placeholder: String, required: Bool = false, multiline: Bool = false) -> some View {
        PaperFormField(title, error: facts.fieldErrors[key]) {
            TextField(placeholder, text: draft(key), prompt: .placeholder(placeholder), axis: multiline ? .vertical : .horizontal)
                .lineLimit(multiline ? 1...4 : 1...1)
                .textFieldStyle(.plain)
                .font(Theme.font(16))
                .foregroundStyle(Theme.foreground)
                .keyboardType(CompanyFact.keyboard(key))
                .textContentType(CompanyFact.content(key))
                .textInputAutocapitalization(CompanyFact.keyboard(key) == .default ? .words : .never)
                .autocorrectionDisabled(CompanyFact.keyboard(key) != .default)
                .focused($focused, equals: key)
                .fieldWell()
                .accessibilityLabel(title + (required ? ", required" : ""))
                .accessibilityIdentifier("setup-" + key)
        }
    }

    /// Paper 14's quiet info line: an 18 muted "i" in a 24 slot, 8 from 13pt muted words, no box.
    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            PaperIcon(.setupInfo, size: 18, color: Theme.muted).frame(width: 24).padding(.top, 1).accessibilityHidden(true)
            Text(text).font(Theme.font(13)).lineSpacing(2).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4).padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Paper 14: "+ Add another teammate", an 18 plus in a 24 slot and 16 Medium words, 48 tall.
    private func addRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                PaperIcon(.setupPlus, size: 18, color: Theme.foreground).frame(width: 24).accessibilityHidden(true)
                Text(title).font(Theme.font(16, weight: .medium))
            }
            .foregroundStyle(Theme.foreground)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    // MARK: Flow

    /// Fills obvious defaults the owner can still change: the email sender from the company.
    private func prefill() {
        let company = facts.drafts["legal_name"].flatMap { $0.isEmpty ? nil : $0 } ?? session.activeOrganization?.name ?? ""
        if (facts.drafts["legal_name"] ?? "").isEmpty { facts.drafts["legal_name"] = company }
        if (facts.drafts["email_sender_name"] ?? "").isEmpty { facts.drafts["email_sender_name"] = facts.drafts["dba_names"].flatMap { $0.isEmpty ? nil : $0 } ?? company }
        if (facts.drafts["primary_email"] ?? "").isEmpty, let email = session.user?.email { facts.drafts["primary_email"] = email }
        if let raw = facts.profile?.value("formation_date"), let date = SetupDates.parse(raw) { formedOn = date; hasFormedOn = true }
        let mailing = facts.profile?.value("mailing_address") ?? ""
        if let saved = SetupWeek.parse(facts.profile?.value("business_hours")) { week = saved }
        if (facts.drafts["timezone"] ?? "").isEmpty { facts.drafts["timezone"] = TimeZone.current.identifier } // phone time
        mailingSame = mailing.isEmpty || mailing == facts.profile?.value("business_address")
    }

    private func advance(from origin: SetupStep) async {
        guard step == origin, !advancing else { return }
        advancing = true
        defer { advancing = false }
        focused = nil
        stepError = nil
        if step == .done { dismiss(); return }
        if !step.facts.isEmpty, facts.profile == nil {
            // The first load failed (offline, say): try again here instead of a dead end.
            await facts.load(api: api)
            guard facts.profile != nil else {
                stepError = facts.loadError ?? "Your company details did not load. Check your connection and tap Continue again."
                return
            }
            prefill()
        }
        if !step.facts.isEmpty {
            if step == .messages, (facts.drafts["email_sender_address"] ?? "").isEmpty, let email = facts.drafts["primary_email"], !email.isEmpty {
                facts.drafts["email_sender_address"] = email
            }
            if step == .company, mailingSame { facts.drafts["mailing_address"] = facts.drafts["business_address"] }
            if step == .legal, hasFormedOn { facts.drafts["formation_date"] = SetupDates.format(formedOn) }
            if step == .hours {
                if let problem = week.problem { stepError = problem; return }
                facts.drafts["business_hours"] = week.json
            }
            let missing = step.required.filter { (facts.drafts[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !missing.isEmpty {
                for key in missing { facts.fieldErrors[key] = "Needed to finish setup." }
                stepError = missing.count == 1 ? "Fill in the field marked above." : "Fill in the \(missing.count) fields marked above."
                return
            }
            guard await facts.save(api: api, session: session, only: Set(step.facts), outbox: outbox) else {
                stepError = facts.loadError ?? "Some details were not saved. Check the fields marked above."
                return
            }
        }
        guard step == origin else { return }
        if step == .customers, importer.phase == .preview || importer.phase == .map {
            stepError = "Import the file first, or tap Skip for now."
            return
        }
        if step == .payments {
            // Only Stripe's own answer finishes Get paid; otherwise it stays open to come back to.
            await loadPayments()
            guard step == origin else { return }
            if !finished.contains(.payments) { skip(); return }
        }
        finished.insert(step)
        skipped.remove(step)
        SetupProgress.saveSkipped(skipped, organizationID: session.activeOrganization?.id)
        advanced += 1
        moveOn()
    }

    private func skip() {
        skipped.insert(step)
        SetupProgress.saveSkipped(skipped, organizationID: session.activeOrganization?.id)
        moveOn()
    }

    private func moveOn() {
        let next = steps.indices.contains(index + 1) ? steps[index + 1] : .done
        withAnimation(.easeOut(duration: 0.2)) { step = next }
    }

    private func loadInvitations() async {
        let generation = session.generation
        let previous = invites
        guard let open = try? await api.openInvitations(),
              session.generation == generation, step == .team, SetupStep.team.permitted(session),
              invites == previous else { return }
        invites = TeamInvitationRules.refreshed(open.items, previous: previous)
        invitesMore = open.more
    }

    private func loadItems() async {
        // One page is enough to show the first rows; when the server has more, the count says "at least".
        guard let page = try? await api.priceBookItems(limit: 50) else { return }
        priceItems = page.items.filter { $0.archivedAt == nil }
        priceMore = page.nextCursor != nil
    }

    private func loadPayments() async {
        if (try? await api.merchantReadiness())?.chargesReady == true { finished.insert(.payments) }
    }
}

/// The Services step's price book counts. The wizard reads one page, so when the server has more
/// rows the numbers are a floor, not the total.
enum SetupPriceBookCount {
    /// The count beside "Your price book": "12", or "50+" when more rows exist.
    static func total(_ count: Int, more: Bool) -> String { more ? "\(count)+" : "\(count)" }

    /// The line under the first `shown` rows, or nil when every row is already on screen.
    static func moreLine(count: Int, shown: Int, more: Bool) -> String? {
        let extra = count - shown
        if more { return extra > 0 ? "+ at least \(extra) more in your price book · edit any price" : "+ more in your price book · edit any price" }
        return extra > 0 ? "+ \(extra) more in your price book · edit any price" : nil
    }
}

/// Paper 08-17's progress: a 4pt card track with the done part in brand blue.
private struct SetupProgressLine: View {
    let fraction: Double

    var body: some View {
        Capsule().fill(Theme.card)
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Theme.brand)
                        .frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)), height: 4)
                }
            }
            .animation(.easeOut(duration: 0.2), value: fraction)
    }
}

enum SetupDates {
    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
    static func format(_ date: Date) -> String {
        let local = Calendar.company.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", local.year ?? 0, local.month ?? 1, local.day ?? 1)
    }
    static func parse(_ raw: String) -> Date? {
        guard let utc = formatter().date(from: raw) else { return nil }
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: utc)
        return Calendar.company.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12))
    }
}

/// Paper 08-17's own marks (24-box line icons at stroke 2), from the artboards' SVG.
extension PaperGlyph {
    static let setupBack = PaperGlyph(box: 24, [.stroke("M15 18l-6-6 6-6", 2)])
    static let setupChevron = PaperGlyph(box: 24, [.stroke("M9 18l6-6-6-6", 2)])
    static let setupChevronDown = PaperGlyph(box: 16, [.stroke("M4 6l4 4 4-4", 1.5)])
    static let setupArrow = PaperGlyph(box: 24, [.stroke("M5 12h14M12 5l7 7-7 7", 2)])
    static let setupTick = PaperGlyph(box: 24, [.stroke("M20 6L9 17l-5-5", 2.5)])
    static let setupPlus = PaperGlyph(box: 24, [.stroke("M12 5v14M5 12h14", 2)])
    static let setupInfo = PaperGlyph(box: 24, [.circle(12, 12, 10, 2), .stroke("M12 16v-4M12 8h.01", 2)])
    static let setupDone = PaperGlyph(box: 24, [.circle(12, 12, 10, 2), .stroke("M8 12.5l2.7 2.7L16 9.5", 2)])
    static let setupClock = PaperGlyph(box: 24, [.circle(12, 12, 10, 2), .stroke("M12 6v6l4 2", 2)])
    static let setupCalendar = PaperGlyph(box: 24, [.rect(3, 4, 18, 18, rx: 2, 2), .stroke("M16 2v4M8 2v4M3 10h18", 2)])
    static let setupAddPerson = PaperGlyph(box: 24, [.stroke("M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2", 2), .circle(9, 7, 4, 2),
                                                     .stroke("M19 8v6M22 11h-6", 2)])
}

#if DEBUG
extension SetupStep {
    /// `--paper-preview-setup-step services`: the step the wizard preview opens on.
    static var previewStart: SetupStep? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--paper-preview-setup-step"), args.indices.contains(index + 1) else { return nil }
        return SetupStep(rawValue: args[index + 1])
    }
}
#endif
