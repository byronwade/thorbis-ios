import SwiftUI
import UIKit

/// Customer intake as on the web: a name is all that's required, the rest helps the
/// technician call, text and find the place.
struct NewCustomerSheet: View {
    /// Seeds the name, e.g. with what was typed into a customer search before tapping New.
    var initialName: String = ""
    /// Seeds the phone and address, e.g. from the inline new-customer fields in a booking.
    var initialPhone: String = ""
    var initialAddress: String = ""
    var onCreated: (Customer) -> Void = { _ in }
    /// Paper 47A's "Save and book a job" under the cards. Off where the sheet is already part of a
    /// booking (New job's own "new customer").
    var offersBooking = false
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @Environment(\.dismiss) private var dismiss
    @State private var request = NewCustomerRequest(name: "", accountType: "residential")
    @State private var phone = ""
    @State private var email = ""
    @State private var address = ""
    /// "How they found us": free words, up to 120 UTF-16 units once trimmed (customers.create referralSource).
    @State private var referral = ""
    @State private var editingReferral = false
    /// The way in at the service address, kept on the property it becomes.
    @State private var gateCode = ""
    @State private var accessNotes = ""
    /// A business's own details, sent only for a commercial account.
    @State private var industry = ""
    @State private var billingTerms = ""
    @State private var taxExempt = false
    @State private var taxExemptId = ""
    /// Someone else to reach: who is on site at a home, or who pays the bills at a business.
    @State private var personName = ""
    @State private var personPhone = ""
    @State private var personEmail = ""
    /// Said when the customer is saved but that person isn't: the sheet then only closes.
    @State private var missedPerson: String?
    @State private var savedCustomer: Customer?
    /// The saved customer whose new job is open ("Save and book a job").
    @State private var bookFor: Customer?
    /// Set once the customer is saved while their address is not a property yet: Save then tries
    /// only the property again and never makes a second customer.
    @State private var owed: NewCustomerSave.Owed?
    /// The one key of this form's customer, the same on every try (`NewRecordKey`).
    @State private var key = NewRecordKey<NewCustomerRequest>()
    /// The customer an earlier try had already saved, when their record says something else than
    /// the form does now. Nothing more is sent; the person is shown that record.
    @State private var savedEarlier: Customer?
    @State private var seeing: Customer?
    @State private var busy = false
    @State private var error: String?
    @State private var lookup: CustomerPhoneLookup = .notApplicable
    @FocusState private var focused: Field?
    @State private var commitPressed = false
    @State private var keyboardShown = false
    /// The email is checked once they leave the field or press Save.
    @State private var emailChecked = false

    private enum Field { case name, phone, email, address, gate, access, industry, exempt, person, personPhone, personEmail }

    private var trimmedName: String { request.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailValid: Bool { Self.looksLikeEmail(email) }
    private static func looksLikeEmail(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespaces)
        return value.isEmpty || (value.contains("@") && value.contains(".") && !value.contains(" "))
    }
    private var valid: Bool {
        guard !trimmedName.isEmpty, NewCustomerSave.nameFits(trimmedName), emailValid, NewCustomerSave.phoneFits(phone),
              NewCustomerSave.addressFits(address) else { return false }
        return [gateProblem, accessProblem, industryProblem, exemptProblem, personProblem, personReachProblem].allSatisfy { $0 == nil }
    }

    private var commercial: Bool { request.accountType == "commercial" }
    /// A property and a contact are added to the saved customer, which takes the right to edit them.
    private var canAddDetails: Bool { session.can("customer.edit", feature: "core_crm") }
    private var hasAddress: Bool { !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Saved, with nothing left that Try again could help.
    private var finished: Bool { missedPerson != nil && owed == nil }

    var body: some View {
        let canCreate = session.can("customer.create", feature: "core_crm")
        // Paper 47A: Cancel and Save customer in the title row, then the form as grouped cards on
        // the canvas. Save is never pre-disabled unless the role can't add customers (and says so).
        VStack(spacing: 0) {
            header(canCreate: canCreate)
            ScrollView {
                VStack(spacing: 12) {
                    if !canCreate {
                        Text("Your role can't add customers. Ask your office.")
                            .font(Theme.font(13)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    KeptWithoutSignalNote()
                    if let savedEarlier {
                        ErrorBanner(message: NewCustomerSave.savedEarlierNotice(savedEarlier), symbol: "person.crop.circle.badge.checkmark",
                                    tint: Theme.muted,
                                    action: session.can("customer.view", feature: "core_crm")
                                        ? ErrorBanner.Action(title: "Open their record") { seeing = savedEarlier } : nil,
                                    actionIdentifier: "new-customer-saved-earlier", outer: 0)
                    } else if let error { ErrorBanner(message: error, tint: Theme.destructive, outer: 0) }
                    Group {
                        card {
                            field("Name", text: $request.name, prompt: "Danielle Marlowe", focus: .name, error: nameProblem)
                                .textContentType(.name).submitLabel(.next).onSubmit { focused = .phone }
                            WellDivider(leading: 16)
                            field("Mobile", text: $phone, prompt: "(916) 555-0142", focus: .phone, error: phoneProblem)
                                .textContentType(.telephoneNumber).keyboardType(.phonePad)
                            WellDivider(leading: 16)
                            field("Email", text: $email, prompt: "danielle@example.com", focus: .email,
                                  error: emailChecked && !emailValid ? "Check the email address, like danielle@example.com." : nil)
                                .textContentType(.emailAddress).keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .submitLabel(.next).onSubmit { focused = .address }
                        }
                        if case .found(let existing) = lookup { existingCustomerCard(existing) }
                        card {
                            HStack(alignment: .center, spacing: 12) {
                                field("Service address", text: $address, prompt: "412 Birchwood Ln, Sacramento", focus: .address,
                                      error: addressProblem, padded: false)
                                    .textContentType(.fullStreetAddress).submitLabel(canAddDetails ? .next : .done)
                                    .onSubmit {
                                        if canAddDetails { focused = hasAddress ? .gate : nil } else { Task { await commit() } }
                                    }
                                PaperIcon(.formPin, size: 20, color: Theme.muted)
                                    .frame(width: 20, height: 20).accessibilityHidden(true)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            if hasAddress && canAddDetails { accessFields }
                            WellDivider(leading: 16)
                            choice("Account type") {
                                ThorbisSegmented(options: [("residential", "Residential"), ("commercial", "Commercial")],
                                                 selection: Binding(get: { request.accountType ?? "residential" }, set: { request.accountType = $0 }))
                            }
                        }
                        if commercial { businessCard }
                        if canAddDetails { personCard }
                        // Paper 47A: how they found us, then how they like to be reached, on one card.
                        card {
                            referralRow
                            WellDivider(leading: 16)
                            VStack(alignment: .leading, spacing: 8) {
                                PreferredContactLabel(isSet: request.preferredContact != nil) { request.preferredContact = nil }
                                ThorbisSegmented(options: [("sms", "Text"), ("phone", "Call"), ("email", "Email")],
                                                 selection: Binding(get: { request.preferredContact ?? "" }, set: { request.preferredContact = $0.isEmpty ? nil : $0 }))
                            }
                            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    // Saved: what they typed is on the record now; only the property is left to add.
                    .disabled(owed != nil || savedEarlier != nil || missedPerson != nil)
                    if offersBooking && canCreate && session.can("job.create", feature: "jobs") { bookingAction }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // MA-16: number pads and accessibility sizes have no Return; Done puts the keyboard away.
            if keyboardShown {
                HStack {
                    Spacer(minLength: 0)
                    Button("Done") {
                        focused = nil
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .buttonStyle(ThorbisBarButtonStyle(prominent: true))
                    .accessibilityIdentifier("keyboard-done")
                }
                .padding(.horizontal, Theme.gutter).padding(.vertical, 8)
                .background(Theme.canvas)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardShown = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardShown = false }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.canvas)
        .thorbisSheetPresentation([.large])
            .foregroundStyle(Theme.foreground)
            .sheet(isPresented: $editingReferral) { ReferralSourceSheet(value: $referral) }
            // "Save and book a job": the new job opens over this sheet; closing it closes both.
            .sheet(item: $bookFor, onDismiss: { dismiss() }) { customer in
                SheetSurface { NewJobSheet(preselected: customer, justCreated: true, owedProperty: owed) }
            }
            // The record an earlier try saved, where its details can be changed.
            .sheet(item: $seeing) { customer in
                SheetSurface {
                    NavigationStack {
                        CustomerDetailView(customer: customer).paperDestinations()
                            .toolbar { ThorbisToolbarItem(placement: .topBarLeading) { Button("Done") { seeing = nil } } }
                    }
                }
            }
            .onAppear {
                if request.name.isEmpty { request.name = initialName.trimmingCharacters(in: .whitespacesAndNewlines) }
                if phone.isEmpty { phone = initialPhone.trimmingCharacters(in: .whitespacesAndNewlines) }
                if address.isEmpty { address = initialAddress.trimmingCharacters(in: .whitespacesAndNewlines) }
                focused = .name
            }
            .task(id: CustomerPhoneLookup.digits(phone)) { await checkPhone() }
            .onChange(of: focused) { old, _ in if old == .email { emailChecked = true } }
            .onChange(of: email) { _, _ in if focused == .email { emailChecked = false } }
            #if DEBUG
            .task {
                // `--paper-preview-form-errors`: Save pressed with the name blank and a bad email.
                guard PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-form-errors") else { return }
                try? await Task.sleep(for: .milliseconds(300))
                request.name = ""
                email = "danielle@"
                await commit()
                try? await Task.sleep(for: .milliseconds(600))
                focused = nil
            }
            #endif
            // MA-16: typed details aren't lost to a stray swipe; Cancel still leaves.
            .interactiveDismissDisabled(busy || !trimmedName.isEmpty || !phone.isEmpty || !email.isEmpty || !address.isEmpty)
    }

    /// Paper's title row: Cancel on a card pill, the title, Save customer on the brand pill.
    private func header(canCreate: Bool) -> some View {
        // Once the customer is saved without their property, the way out keeps them ("Close") and
        // the commit tries only the property again, or is gone when trying again can't help.
        PaperTaskBar(title: "New customer", cancelTitle: owed == nil && savedEarlier == nil && missedPerson == nil ? "Cancel" : "Close", cancelDisabled: busy,
                     commit: savedEarlier != nil || owed?.retryable == false || finished ? nil : commitAction(canCreate: canCreate),
                     onCancel: { dismiss() })
        // A title row is a bar: it stops growing at xLarge so the pills never break mid-word and
        // the title keeps its room. The form under it follows the reader's text size in full.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// Save customer, or Try again (the property only) once the customer is saved without it. The
    /// spoken name is the visible words, so Voice Control's "Tap Try again" finds it.
    private func commitAction(canCreate: Bool) -> ThorbisSheetHeaderAction {
        if owed != nil {
            return ThorbisSheetHeaderAction(title: "Try again", busy: busy, identifier: "sheet-commit",
                                            hint: "Adds their address as a property", action: { Task { await commit() } })
        }
        return ThorbisSheetHeaderAction(title: "Save customer", busy: busy, enabled: canCreate, identifier: "sheet-commit",
                                        hint: canCreate ? nil : "Your role can't add customers. Ask your office.",
                                        action: { Task { await commit() } })
    }

    /// Under the address once there is one: the gate code and what to know on the way in.
    @ViewBuilder private var accessFields: some View {
        WellDivider(leading: 16)
        field("Gate code", text: $gateCode, prompt: "4482#", focus: .gate, error: commitPressed ? gateProblem : nil)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
        WellDivider(leading: 16)
        field("Access notes", text: $accessNotes, prompt: "Side gate, dog in the yard", focus: .access,
              error: commitPressed ? accessProblem : nil)
    }

    /// What the office agrees with a business: its trade, when it pays and whether it pays tax.
    private var businessCard: some View {
        card {
            field("Industry", text: $industry, prompt: "Property management", focus: .industry,
                  error: commitPressed ? industryProblem : nil)
            WellDivider(leading: 16)
            CustomerTermsRow(terms: $billingTerms)
            WellDivider(leading: 16)
            CustomerTaxExemptRow(isOn: $taxExempt)
            if taxExempt {
                WellDivider(leading: 16)
                field("Tax exemption certificate", text: $taxExemptId, prompt: "Certificate ID", focus: .exempt,
                      error: commitPressed ? exemptProblem : nil)
            }
        }
    }

    /// Who is on site at a home, or who the invoices go to at a business. How to reach them shows
    /// once they have a name.
    private var personCard: some View {
        card {
            field(commercial ? "Billing contact" : "Person on site", text: $personName, prompt: commercial ? "Dana Ortiz" : "Mike Reyes",
                  focus: .person, error: commitPressed ? personProblem : nil)
                .textContentType(.name)
            if !personName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                WellDivider(leading: 16)
                if commercial {
                    field("Billing email", text: $personEmail, prompt: "ap@example.com", focus: .personEmail,
                          error: commitPressed ? personReachProblem : nil)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                } else {
                    field("Their mobile", text: $personPhone, prompt: "(916) 555-0142", focus: .personPhone,
                          error: commitPressed ? personReachProblem : nil)
                        .keyboardType(.phonePad)
                }
            }
        }
    }

    /// The person as a contact on the customer, with the role the web intake gives them.
    private var person: FieldContactCreate? {
        let name = personName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, canAddDetails else { return nil }
        let reach = (commercial ? personEmail : personPhone).trimmingCharacters(in: .whitespacesAndNewlines)
        let known: String? = reach.isEmpty ? nil : reach
        return commercial ? FieldContactCreate(name: name, role: "Billing", email: known)
                          : FieldContactCreate(name: name, role: "On site", phone: known)
    }

    /// "How they found us" with the answer trailing in the muted ink and a quiet chevron, 56 tall.
    private var referralRow: some View {
        let source = referral.trimmingCharacters(in: .whitespacesAndNewlines)
        return Button { editingReferral = true } label: {
            HStack(spacing: 8) {
                Text("How they found us").font(Theme.font(16)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(source.isEmpty ? "Add" : source).font(Theme.font(16)).foregroundStyle(Theme.muted)
                    .lineLimit(1)
                PaperChevron()
                    .foregroundStyle(Theme.muted).accessibilityHidden(true)
            }
            .padding(.horizontal, 16).frame(minHeight: 56).contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("How they found us")
        .accessibilityValue(source.isEmpty ? "Not set" : source)
        .accessibilityIdentifier("new-customer-referral")
    }

    /// Paper 47A: an outlined "Save and book a job" (50 tall, 16 Semibold) over one line saying
    /// what it does.
    private var bookingAction: some View {
        let first = trimmedName.split(separator: " ").first.map(String.init)
        return VStack(spacing: 6) {
            Button { Task { await commit(thenBook: true) } } label: {
                Text("Save and book a job").font(Theme.font(16, weight: .semibold)).foregroundStyle(Theme.foreground)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .overlay(Capsule().strokeBorder(Theme.muted, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .disabled(busy)
            .accessibilityIdentifier("new-customer-save-and-book")
            Text("Saves \(first ?? "the customer"), then opens a new job for them.")
                .font(Theme.font(13)).foregroundStyle(Theme.subtle)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }

    /// One Paper card: the card tone, radius 20, rows separated by an inset hairline.
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// A label above its answer (13 muted over 17 Medium), typed in place; the problem under it.
    private func field(_ label: String, text: Binding<String>, prompt: String, focus: Field,
                       error: String? = nil, padded: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Theme.font(13)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField("", text: text, prompt: .placeholder(prompt))
                .font(Theme.font(17, weight: .medium))
                .focused($focused, equals: focus)
                .accessibilityLabel(label)
            if let error { FieldProblem(message: error) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, padded ? 16 : 0).padding(.vertical, padded ? 12 : 0)
    }

    /// A small label over a segmented choice, inside a card.
    private func choice<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(Theme.font(13)).foregroundStyle(Theme.muted)
            content()
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The name's problem, shown once they've pressed Save (validate on commit, not on every key).
    private var nameProblem: String? {
        guard commitPressed else { return nil }
        if trimmedName.isEmpty { return "Add a name, like Danielle Marlowe." }
        if !NewCustomerSave.nameFits(trimmedName) { return "Keep the name to 200 characters." }
        return nil
    }

    /// Phone and address limits, said under their fields after Save is pressed.
    private var phoneProblem: String? { commitPressed && !NewCustomerSave.phoneFits(phone) ? "Keep the phone number to 30 characters." : nil }
    private var addressProblem: String? { commitPressed && !NewCustomerSave.addressFits(address) ? "Keep the address to 500 characters." : nil }

    /// Limits the server keeps, said under the field after Save is pressed.
    private static func tooLong(_ value: String, _ limit: Int) -> String? {
        value.trimmingCharacters(in: .whitespacesAndNewlines).count > limit ? "Keep this to \(limit.formatted()) characters." : nil
    }
    private var gateProblem: String? { Self.tooLong(gateCode, 40) }
    private var accessProblem: String? { Self.tooLong(accessNotes, 2000) }
    private var industryProblem: String? { commercial ? Self.tooLong(industry, 120) : nil }
    private var exemptProblem: String? { commercial && taxExempt ? Self.tooLong(taxExemptId, 120) : nil }
    private var personProblem: String? { Self.tooLong(personName, 200) }
    private var personReachProblem: String? {
        guard person != nil else { return nil }
        if commercial { return Self.looksLikeEmail(personEmail) ? nil : "Check the email address, like ap@example.com." }
        return Self.tooLong(personPhone, 30)
    }

    private func commit(thenBook: Bool = false) async {
        // Saved, and only a person is missing, who is added on the customer's page.
        if finished, let savedCustomer {
            if thenBook { focused = nil; bookFor = savedCustomer } else { dismiss() }
            return
        }
        // Saved, with a property that trying again can't add: nothing is sent again.
        if let owed, !owed.retryable {
            if thenBook { focused = nil; bookFor = owed.customer } else { dismiss() }
            return
        }
        // An earlier try saved them: the booking opens for that customer, and nothing is sent again.
        if let savedEarlier {
            if thenBook { focused = nil; bookFor = savedEarlier } else { dismiss() }
            return
        }
        commitPressed = true
        emailChecked = true
        guard valid else {
            focused = nameProblem != nil ? .name : (!emailValid ? .email : nil)
            return
        }
        await save(thenBook: thenBook)
    }

    /// Paper's quiet notice: this number already belongs to someone, so offer them instead.
    private func existingCustomerCard(_ existing: Customer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(existing.name) already has this number", systemImage: "person.crop.circle.badge.checkmark")
                .font(Theme.font(14, weight: .medium))
            Text("Use their record so the job and history stay in one place.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted)
            Button {
                onCreated(existing)
                dismiss()
            } label: {
                Text("Use \(existing.name)").font(Theme.font(14, weight: .medium))
                    .frame(maxWidth: .infinity).frame(minHeight: 44)
                    .foregroundStyle(Theme.foreground)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .panelBackground(cornerRadius: Theme.cardRadius)
        .accessibilityElement(children: .contain)
    }

    private func checkPhone() async {
        let number = phone
        guard CustomerPhoneLookup.digits(number).count >= 7, session.can("customer.view", feature: "core_crm") else {
            lookup = .notApplicable
            return
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        // A refused or failed check never blocks intake; it just shows nothing. Without signal the
        // customers saved on this phone can still tell.
        let result = (try? await api.lookupCustomer(phone: number)) ?? .unknown
        guard !Task.isCancelled, number == phone else { return }
        if case .found = result { lookup = result; return }
        lookup = CustomerPhoneLookup.saved(number, in: store.customers).map(CustomerPhoneLookup.found) ?? result
    }

    private func save(thenBook: Bool = false) async {
        guard valid, !busy else { return }
        busy = true
        defer { busy = false }
        var body = request
        body.name = trimmedName
        func clean(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        body.phone = clean(phone)
        body.email = clean(email)
        body.address = clean(address)
        if commercial {
            body.industry = clean(industry)
            body.billingTerms = billingTerms.isEmpty ? nil : billingTerms
            if taxExempt {
                body.taxExempt = true
                body.taxExemptId = clean(taxExemptId)
            }
        }
        let person = self.person
        let session = self.session
        let access = NewCustomerSave.Access(session: session)
        let generation = session.generation
        let organizationID = session.activeOrganization?.id
        let current: @MainActor () -> Bool = {
            session.generation == generation && session.activeOrganization?.id == organizationID
        }
        let outbox = self.outbox, policyVersion = session.policyVersion ?? 0
        let referralSource = NewCustomerSave.cleanReferral(referral)
        /// No signal: the customer, their address and the person wait on this phone.
        func keep(since: Date?) throws -> NewCustomerSave.Outcome {
            try NewCustomerSave.keep(body, referralSource: referralSource, gateCode: clean(gateCode), accessNotes: clean(accessNotes),
                                     person: person, key: key.value, since: since, outbox: outbox, policyVersion: policyVersion, access: access)
        }
        let personAlreadySaid = missedPerson
        do {
            var outcome: NewCustomerSave.Outcome
            if let owed {
                // The customer is saved; only their address is left to add as a property.
                outcome = try await NewCustomerSave.add(owed, api: api, access: access, currentAuthority: current)
                outcome = NewCustomerSave.keepingOwed(outcome, outbox: outbox, policyVersion: policyVersion)
            } else {
                if session.isOffline {
                    outcome = try keep(since: key.mayBeSavedSince)
                } else {
                    let started = Date()
                    key.sending(body, now: started)
                    do {
                        outcome = try await NewCustomerSave.run(body, referralSource: referralSource,
                                                                gateCode: clean(gateCode), accessNotes: clean(accessNotes), key: key, api: api,
                                                                access: access, currentAuthority: current)
                        outcome = NewCustomerSave.keepingOwed(outcome, outbox: outbox, policyVersion: policyVersion)
                    } catch {
                        // Looked for first even when it seems never to have left: a phone can't be sure of that.
                        let since = key.mayBeSavedSince ?? started
                        key.failed(with: error)
                        guard error.isConnectivityFailure, current() else { throw error }
                        outcome = try keep(since: since)
                    }
                }
                savedCustomer = outcome.customer
                // A record that says something else than the form is shown first; nothing is added to it.
                if let person, !outcome.savedEarlier, !outcome.waits {
                    missedPerson = await NewCustomerSave.addPerson(person, to: outcome.customer, api: api, access: access) { since in
                        outbox.enqueue(.newContact(NewContactPayload(customerId: outcome.customer.id, contact: person)),
                                       policyVersion: policyVersion, attemptedSince: since) != nil
                    }
                }
                if !outcome.waits { await store.refresh(api) } else { outbox.sendNow(api: api, session: session) }
                onCreated(outcome.customer)
                if outcome.savedEarlier {
                    // Their record says something else than the form: show it before anything else.
                    error = nil
                    focused = nil
                    savedEarlier = outcome.customer
                    return
                }
            }
            owed = outcome.owed
            // The customer is kept either way; a property that didn't save is said in the error line.
            let notices = [outcome.owed?.notice, missedPerson].compactMap { $0 }
            error = notices.isEmpty ? nil : notices.joined(separator: " ")
            if thenBook, missedPerson == personAlreadySaid {
                // The booking still opens: Book job tries an owed property again and says how it went.
                // It says nothing about a person who was not added, so this form stays to say that
                // first, and the next press opens the booking.
                focused = nil
                bookFor = outcome.customer
            } else if notices.isEmpty {
                dismiss()
            }
        } catch is CancellationError {} catch {
            // The server's words for the name, as the web shows them under the field; a refusal of the
            // form never shows "validation failed:", and any other refusal keeps its own words.
            self.error = NewCustomerSave.refusalMessage(error, field: "name")
        }
    }
}

/// Saving a customer typed on the phone (New customer, Book a job's new caller): the customer,
/// then, when they gave an address, that address as their first property (a service location),
/// as the web intake and the server import do. `customers.create` keeps the address on the account
/// only, so the property is a second call. The customer is kept when only that call fails, and a
/// retry adds only the property, so it never makes a second customer.
enum NewCustomerSave {
    /// What the role may do with the property: `customers.addLocation` needs customer.edit, and the
    /// look for one already there (after a try that got no answer) needs customer.view.
    struct Access: Equatable {
        var canAdd: Bool
        var canCheck: Bool

        init(canAdd: Bool, canCheck: Bool) {
            self.canAdd = canAdd
            self.canCheck = canCheck
        }

        @MainActor init(session: SessionController) {
            self.init(canAdd: session.can("customer.edit", feature: "core_crm"),
                      canCheck: session.can("customer.view", feature: "core_crm"))
        }
    }

    /// A customer saved without their property yet: what the next press tries again.
    struct Owed {
        enum Reason: Equatable {
            /// It didn't save; trying again may.
            case failed
            /// The role can't add a property: trying again won't help.
            case refused
            /// A try got no answer and the role can't look whether it made one: trying again could
            /// add a second copy.
            case unchecked
        }

        let customer: Customer
        let property: FieldLocationCreate
        /// The last try got no answer, so the property may already be there.
        let uncertain: Bool
        var reason: Reason = .failed
        /// When the first try started, once there was one.
        var since: Date? = nil
        /// The last try lost its signal: the property can wait on this phone (`keepingOwed`).
        var lostSignal = false

        /// Whether Try again can still help. A refused or unchecked property is never sent again.
        var retryable: Bool { reason == .failed }

        /// What the sheet says, in its own error line.
        var notice: String {
            switch reason {
            case .failed:
                "\(customer.name) is saved, but their address wasn\u{2019}t added as a property. Tap Try again, or add it on their record."
            case .refused:
                "\(customer.name) is saved, but your role can\u{2019}t add their address as a property. Ask your office to add it."
            case .unchecked:
                "\(customer.name) is saved, but their address may not have been added as a property. Ask your office to check their record."
            }
        }

        func because(_ reason: Reason) -> Owed {
            Owed(customer: customer, property: property, uncertain: uncertain, reason: reason, since: since)
        }
    }

    struct Outcome {
        let customer: Customer
        /// Set while the customer is saved but their address is not a property yet.
        let owed: Owed?
        /// An earlier try, whose answer never came, saved this customer with other details than the
        /// form has now (`NewRecordKey`). Nothing was added to their record since.
        var savedEarlier = false
        /// Kept on this phone until there is signal, with their address and the person beside them.
        var waits = false
    }

    static func savedEarlierNotice(_ customer: Customer) -> String {
        "\(customer.name) was already saved from your first try. Their record doesn\u{2019}t have what you changed after that, or any property or contact you typed here."
    }

    /// The saved customer, with the details the form can be compared with.
    private struct Saved: Decodable {
        let id: String
        let name: String
        let archived: Bool?
        let createdAt: String?
        let phone: String?
        let email: String?
        let address: String?
        let accountType: String?
        let preferredContact: String?
        let industry: String?
        let billingTerms: String?
        let taxExempt: Bool?
        let taxExemptId: String?

        var customer: Customer { Customer(id: id, name: name, archived: archived, createdAt: createdAt, address: address, phone: phone) }

        /// Whether the record says what the form says. The server may write a phone or an email its
        /// own way, so those are compared by what they reach.
        func matches(_ request: NewCustomerRequest) -> Bool {
            func text(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            func number(_ value: String?) -> String { String(CustomerPhoneLookup.digits(value ?? "").suffix(10)) }
            return text(name) == text(request.name) && number(phone) == number(request.phone) && text(email) == text(request.email)
                && JobFallbackAddress.sameAddress(address ?? "", request.address ?? "")
                && (accountType == nil || accountType == request.accountType)
                && (preferredContact ?? request.preferredContact) == request.preferredContact
                && text(industry) == text(request.industry) && text(billingTerms) == text(request.billingTerms)
                && (taxExempt ?? false) == (request.taxExempt ?? false) && text(taxExemptId) == text(request.taxExemptId)
        }
    }

    /// `customers.addLocation`'s body for the typed address: "Home" for a residential account and
    /// "Site" for a commercial one, as the web intake names them. Nil without an address.
    /// The gate code and access notes typed beside the address go with it.
    static func property(address: String?, accountType: String?, gateCode: String? = nil, accessNotes: String? = nil) -> FieldLocationCreate? {
        guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else { return nil }
        return FieldLocationCreate(label: accountType == "commercial" ? "Site" : "Home", kind: "service", address: address,
                                   notes: accessNotes, gateCode: gateCode)
    }

    /// `POST /v1/customers`, then `POST /v1/customers/{id}/locations` when the request carries an
    /// address. Throws only while the customer is not saved, or when the work was cancelled.
    /// - Parameters:
    ///   - key: the open form's key, the same on every try, with this try noted on it. When an
    ///     earlier try had saved the customer with other details, they come back `savedEarlier` and
    ///     no property is added.
    ///   - currentAuthority: still the same session and workspace that started the save.
    @MainActor
    static func run(_ request: NewCustomerRequest, referralSource: String? = nil, gateCode: String? = nil,
                    accessNotes: String? = nil, key: NewRecordKey<NewCustomerRequest>? = nil,
                    api: APIClient, access: Access, currentAuthority: @escaping @MainActor () -> Bool) async throws -> Outcome {
        let saved: Saved
        if let referralSource {
            // The same create, with "How they found us" beside the request's own fields.
            saved = try await api.send("POST", "/v1/customers", body: NewCustomerIntake(request: request, referralSource: referralSource),
                                       idempotencyKey: key?.value)
        } else {
            saved = try await api.send("POST", "/v1/customers", body: request, idempotencyKey: key?.value)
        }
        let customer = saved.customer
        if let key, key.mayHoldEarlierFacts(than: request), !saved.matches(request) {
            return Outcome(customer: customer, owed: nil, savedEarlier: true)
        }
        guard let property = property(address: request.address, accountType: request.accountType, gateCode: gateCode,
                                      accessNotes: accessNotes) else {
            return Outcome(customer: customer, owed: nil)
        }
        return try await add(Owed(customer: customer, property: property, uncertain: false), api: api, access: access,
                             currentAuthority: currentAuthority)
    }

    /// The same customer without signal: they wait on this phone, then their address as their first
    /// property and the person, each once the customer is on the server.
    /// - Parameter since: when the first try that may have saved them started.
    /// - Throws: when this phone can't keep them.
    @MainActor
    static func keep(_ request: NewCustomerRequest, referralSource: String? = nil, gateCode: String? = nil, accessNotes: String? = nil,
                     person: FieldContactCreate? = nil, key: String, since: Date?, outbox: FieldOutbox, policyVersion: Int,
                     access: Access) throws -> Outcome {
        let place = property(address: request.address, accountType: request.accountType, gateCode: gateCode, accessNotes: accessNotes)
        guard let customer = outbox.keepCustomer(NewCustomerPayload(request, referralSource: referralSource), property: access.canAdd ? place : nil,
                                                 person: access.canAdd ? person : nil, key: key, policyVersion: policyVersion, since: since) else {
            throw Problem(title: "Not saved", status: nil, detail: FieldOutbox.notKeptWords)
        }
        let refused = access.canAdd ? nil : place.map { Owed(customer: customer, property: $0, uncertain: false, reason: .refused) }
        return Outcome(customer: customer, owed: refused, waits: true)
    }

    /// A property whose try lost its signal goes by itself once there is some, so nothing is owed.
    @MainActor
    static func keepingOwed(_ outcome: Outcome, outbox: FieldOutbox, policyVersion: Int) -> Outcome {
        guard let owed = outcome.owed, owed.lostSignal, owed.retryable,
              outbox.enqueue(.newProperty(NewPropertyPayload(customerId: owed.customer.id, location: owed.property)),
                             policyVersion: policyVersion, attemptedSince: owed.since) != nil else { return outcome }
        return Outcome(customer: outcome.customer, owed: nil, savedEarlier: outcome.savedEarlier, waits: outcome.waits)
    }

    /// Adds the person on site or the billing contact to a saved customer. Tried once: the route
    /// takes no idempotency key, so a second try after a lost answer could leave two. Nil once they
    /// are added; otherwise what the sheet says.
    /// - Parameter keep: takes them when the signal is lost, with when the try started; the queue
    ///   looks for them on the server before it adds them.
    @MainActor
    static func addPerson(_ person: FieldContactCreate, to customer: Customer, api: APIClient, access: Access,
                          keep: @MainActor (_ since: Date) -> Bool = { _ in false }) async -> String? {
        if access.canAdd {
            let started = Date()
            do {
                _ = try await api.createFieldContact(customer.id, request: person)
                return nil
            } catch {
                if error.isConnectivityFailure, keep(started) { return nil }
            }
        }
        return "\(customer.name) is saved, but \(person.name) wasn\u{2019}t added as a contact. Check the customer\u{2019}s page and add them there."
    }

    /// Adds an owed property. After a try that got no answer it reads the customer's locations
    /// first, from the server only, and keeps the one already there: the route takes no idempotency
    /// key, so this is what stops a lost answer from leaving two copies. A property that can't be
    /// helped by trying again comes back as it was, with nothing sent. Throws only when the work was
    /// cancelled.
    @MainActor
    static func add(_ owed: Owed, api: APIClient, access: Access,
                    currentAuthority: @escaping @MainActor () -> Bool) async throws -> Outcome {
        guard owed.retryable else { return Outcome(customer: owed.customer, owed: owed) }
        // Not sent when the role is known not to be allowed; the server would refuse it.
        guard access.canAdd else { return Outcome(customer: owed.customer, owed: owed.because(.refused)) }
        let customerID = owed.customer.id
        var owed = owed
        owed.since = owed.since ?? Date()
        owed.lostSignal = false
        if owed.uncertain {
            guard access.canCheck else { return Outcome(customer: owed.customer, owed: owed.because(.unchecked)) }
            do {
                // Never a copy saved on this phone: it may predate the try that got no answer.
                let places = try await SavedCopies.$liveOnly.withValue(true) {
                    try await api.allLocationsForRecovery(customerID, currentAuthority: currentAuthority)
                }
                guard currentAuthority() else { throw CancellationError() }
                if places.contains(where: { $0.customerId == customerID && $0.kind == owed.property.kind
                                            && JobFallbackAddress.sameAddress($0.address, owed.property.address) }) {
                    return Outcome(customer: owed.customer, owed: nil)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Not known whether it is there, so nothing is sent; a refused look can't be tried again.
                owed.lostSignal = error.isConnectivityFailure
                return Outcome(customer: owed.customer, owed: (error as? Problem)?.status == 403 ? owed.because(.unchecked) : owed)
            }
        }
        do {
            _ = try await api.createFieldLocation(customerID, request: owed.property)
            return Outcome(customer: owed.customer, owed: nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A refusal, or a request that never left the phone, made nothing; anything else may have.
            let madeNothing = RetryKey<String>.isDefinite(error) || (error as? Problem)?.neverSent == true
            return Outcome(customer: owed.customer,
                           owed: Owed(customer: owed.customer, property: owed.property, uncertain: owed.uncertain || !madeNothing,
                                      reason: (error as? Problem)?.status == 403 ? .refused : .failed, since: owed.since,
                                      lostSignal: error.isConnectivityFailure))
        }
    }
}

/// The limits New customer and Book a job's new caller check before sending, counted the way the
/// server counts them: customers.create trims each field, then valibot's maxLength counts UTF-16
/// units (name 200, phone 30, address 500, "How they found us" 120). Swift's count is whole
/// characters, and an emoji is one character but two units.
extension NewCustomerSave {
    static func nameFits(_ name: String) -> Bool { ServerTextLength.fitsUTF16(trimmed(name), limit: 200) }
    static func phoneFits(_ phone: String) -> Bool { ServerTextLength.fitsUTF16(trimmed(phone), limit: 30) }
    static func addressFits(_ address: String) -> Bool { ServerTextLength.fitsUTF16(trimmed(address), limit: 500) }

    /// "How they found us" as sent: trimmed first, so leading spaces don't use up the limit, cut on
    /// whole characters to 120 UTF-16 units, trimmed again, and nil when nothing is left.
    static func cleanReferral(_ typed: String) -> String? {
        let cut = trimmed(ServerTextLength.cutUTF16(trimmed(typed), limit: 120))
        return cut.isEmpty ? nil : cut
    }

    /// The words for a refused save, for the sheet's one error line. The server's words for `field`
    /// win. A validation refusal (its category, or a detail that starts "validation failed:") shows
    /// the first words it has for any field, else "Check each field above.", so the server's
    /// "validation failed: path: message" never shows. Any other refusal keeps its own words.
    static func refusalMessage(_ error: Error, field: String) -> String {
        guard let problem = error as? Problem else { return error.localizedDescription }
        if let words = problem.message(for: field) { return words }
        guard problem.category == "validation" || problem.detail?.hasPrefix("validation failed:") == true else {
            return error.localizedDescription
        }
        let said = (problem.errors ?? []).first { $0.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
        return said?.message ?? "Check each field above."
    }

    private static func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// `customers.create` with "How they found us": the request's own fields, then `referralSource`
/// (createCustomerInputSchema accepts it; up to 120 UTF-16 units once trimmed).
struct NewCustomerIntake: Encodable {
    let request: NewCustomerRequest
    let referralSource: String

    private enum CodingKeys: String, CodingKey { case referralSource }

    func encode(to encoder: Encoder) throws {
        try request.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(referralSource, forKey: .referralSource)
    }
}

/// "Preferred contact" over its segments. Nothing is chosen until the person picks; once they
/// have, a quiet "No preference" beside the label takes the choice back (the server keeps it
/// optional), so a mis-tap never becomes a fact.
struct PreferredContactLabel: View {
    let isSet: Bool
    let clear: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Preferred contact").font(Theme.font(13)).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            if isSet {
                Button(action: clear) {
                    Text("No preference").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.brandText)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                // The label row stays one line tall; the tap target still reaches 44.
                .padding(.vertical, -13)
                .accessibilityLabel("No contact preference")
                .accessibilityIdentifier("preferred-contact-clear")
            }
        }
    }
}
