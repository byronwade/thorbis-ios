import SwiftUI

/// One company detail set from a control of its own (the Visit emails switch, the texts on papers):
/// read from the company profile, saved now, or kept in the outbox until there is signal. A server
/// that does not know the detail leaves it out of its catalog, and the control is then not shown.
@MainActor
final class CompanyFactSetting: ObservableObject {
    enum Outcome: Equatable { case saved, waiting, refused }

    let key: String
    @Published private(set) var offered = false
    @Published private(set) var loaded = false
    /// What this company has, with a change still waiting on this phone counted in. "" is none.
    @Published private(set) var value = ""
    @Published private(set) var label: String
    @Published private(set) var saving = false
    /// Why the last change was refused, in the server's words for the value.
    @Published var problem: String?
    @Published private(set) var loadError: String?

    init(key: String, label: String) {
        self.key = key
        self.label = label
    }

    func load(api: APIClient, session: SessionController, outbox: FieldOutbox) async {
        guard !saving else { return }
        let generation = session.generation
        do {
            let profile = try await api.organizationProfile()
            guard session.generation == generation, !saving else { return }
            guard profile.organizationId.lowercased() == session.activeOrganization?.id.lowercased() else { return }
            offered = profile.catalog.contains { $0.factKey == key }
            if let named = profile.catalog.first(where: { $0.factKey == key })?.label, !named.isEmpty { label = named }
            value = outbox.waitingFact(key) ?? profile.value(key) ?? ""
            loadError = nil
            loaded = true
        } catch is CancellationError {
        } catch {
            guard session.generation == generation else { return }
            if !loaded { loadError = error.plainMessage(subject: "company details") }
        }
    }

    @discardableResult
    func save(_ next: String, api: APIClient, session: SessionController, outbox: FieldOutbox) async -> Outcome {
        guard !saving, let actor = session.user?.id, let organization = session.activeOrganization?.id else { return .refused }
        let before = value
        saving = true
        defer { saving = false }
        problem = nil
        value = next
        do {
            try await api.confirmOrganizationFact(key, value: next, actorID: actor, organizationID: organization)
            outbox.discardPendingFact(key)
            return .saved
        } catch let error where error.isConnectivityFailure {
            guard outbox.enqueue(.organizationFact(.init(factKey: key, value: next, label: label)),
                                 policyVersion: session.policyVersion ?? 0) != nil else {
                value = before
                problem = "This couldn\u{2019}t be saved on this phone. Try again when you have signal."
                return .refused
            }
            return .waiting
        } catch {
            value = before
            if !(error is CancellationError) {
                problem = (error as? Problem)?.message(for: "value") ?? error.plainMessage(subject: "company details")
            }
            return .refused
        }
    }
}

/// "Saved on this phone", under a company detail whose change has not reached the server yet.
struct CompanyFactWaitingNote: View {
    var body: some View {
        Label("Saved on this phone. Sends when you're back online.", systemImage: "icloud.and.arrow.up")
            .font(Theme.font(13)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

/// The company's one switch for emails to customers about their visits (`visit_emails`, "on" or
/// "off", on until someone turns it off), with the web's words (Settings › Job notices › Customers).
struct VisitEmailsSection: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @StateObject private var setting = CompanyFactSetting(key: "visit_emails", label: "Visit emails to customers")

    private var canEdit: Bool { session.can("organization.settings.edit") }

    static func isOn(_ value: String) -> Bool { value != "off" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if setting.offered {
                PaperSection("Customers", count: nil) {
                    Toggle(isOn: Binding(get: { Self.isOn(setting.value) }, set: { next in
                        Task { await setting.save(next ? "on" : "off", api: api, session: session, outbox: outbox) }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Visit emails").font(Theme.font(16, weight: .medium))
                            Text("Tell customers when a visit is booked, moved or canceled, and when the technician is on the way, arrives, starts and finishes. A moved visit is emailed two minutes after the last change.")
                                .font(Theme.font(14)).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Theme.brand)
                    .disabled(setting.saving)
                    .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 12)
                    .frame(minHeight: 52)
                    .accessibilityLabel("Visit emails")
                    .accessibilityIdentifier("visit-emails-switch")
                }
                VStack(alignment: .leading, spacing: 6) {
                    if let problem = setting.problem { InlineProblem(message: problem).padding(.horizontal, 4) }
                    if outbox.waitingFact(setting.key) != nil { CompanyFactWaitingNote() }
                    CompanyProfileCopyNote()
                    Text("Estimates, invoices and receipts are sent whether this is on or off.")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                .padding(.top, 8).padding(.bottom, 20)
            }
        }
        // Again once a waiting change is sent or refused, so the switch shows what the server has.
        .task(id: outbox.waitingFact(setting.key)) {
            if canEdit { await setting.load(api: api, session: session, outbox: outbox) }
        }
    }
}

/// Where the license line and the terms are written (web Settings › Company › On your papers).
/// What is typed is checked by the server's own rule before it is sent (`PaperText`).
struct PaperTextSheet: View {
    let kind: PaperText
    /// Told what happened, so the page under the sheet can say it.
    let onSaved: (String) -> Void
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @Environment(\.dismiss) private var dismiss
    @StateObject private var setting: CompanyFactSetting
    @State private var typed = ""
    @State private var opened = false
    @State private var confirmDiscard = false
    @State private var showProblem = false
    @FocusState private var writing: Bool

    init(kind: PaperText, onSaved: @escaping (String) -> Void) {
        self.kind = kind
        self.onSaved = onSaved
        _setting = StateObject(wrappedValue: CompanyFactSetting(key: kind.factKey, label: kind.name))
    }

    private var canEdit: Bool { session.can("organization.settings.edit") }
    private var edit: PaperText.Edit { kind.edit(saved: setting.value, typed: typed) }

    var body: some View {
        let edit = self.edit
        VStack(spacing: 0) {
            PaperTaskBar(title: setting.label, cancelTitle: canEdit ? "Cancel" : "Close", cancelDisabled: setting.saving,
                         cancelIdentifier: "paper-text-cancel") {
                if opened, edit.changed { confirmDiscard = true } else { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if opened {
                        editor
                        if let problem = (showProblem || edit.text.unicodeScalars.count > kind.maxCharacters ? edit.problem : nil) ?? setting.problem {
                            FieldProblem(message: problem)
                        }
                        if let note = edit.note { quiet(note) }
                        quiet(kind.hint)
                        if outbox.waitingFact(kind.factKey) != nil { CompanyFactWaitingNote() }
                        CompanyProfileCopyNote()
                    } else if let error = setting.loadError {
                        ErrorBanner(message: error, action: .init(title: String(localized: "Try again")) { await load() }, outer: 0)
                    } else {
                        SkeletonRows(count: 3, leading: false, inset: 0)
                    }
                }
                .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 20).padding(.bottom, 32)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(Theme.foreground)
        .background(Theme.sidebar.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if canEdit, opened, edit.changed || setting.saving {
                PaperActionBar(title: edit.text.isEmpty ? kind.removeTitle : kind.saveTitle, busy: setting.saving,
                               identifier: "paper-text-save") { Task { await save() } }
            }
        }
        .thorbisSheetPresentation([.large])
        .discardChangesGuard(hasChanges: opened && edit.changed, busy: setting.saving, isPresented: $confirmDiscard) { dismiss() }
        .task { await load() }
    }

    private var editor: some View {
        TextEditor(text: $typed)
            .font(Theme.font(16))
            .lineSpacing(3)
            .scrollContentBackground(.hidden)
            .focused($writing)
            .disabled(!canEdit || setting.saving)
            .frame(minHeight: kind == .license ? 140 : 280)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .accessibilityLabel(kind == .license ? "License text" : "Terms text")
            .accessibilityIdentifier("paper-text-editor")
            .onChange(of: typed) { _, _ in
                setting.problem = nil
                showProblem = false
            }
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(Theme.font(13)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private func load() async {
        await setting.load(api: api, session: session, outbox: outbox)
        guard setting.loaded, !opened else { return }
        typed = setting.value
        opened = true
        if canEdit, typed.isEmpty { writing = true }
    }

    private func save() async {
        let edit = self.edit
        guard edit.changed, !setting.saving else { return }
        if edit.problem != nil { showProblem = true; return }
        writing = false
        switch await setting.save(edit.text, api: api, session: session, outbox: outbox) {
        case .saved:
            onSaved(edit.removes ? kind.removedWords : kind.savedWords)
            dismiss()
        case .waiting:
            onSaved("Saved on this phone. Sends when you\u{2019}re back online.")
            dismiss()
        case .refused:
            break
        }
    }
}
