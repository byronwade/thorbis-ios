import SwiftUI

/// When "Edit job" shows, what it sends and what it says when the server refuses.
enum EditJob {
    static let titleLimit = 200
    static let notesLimit = 10_000

    /// The server refuses a finished or canceled job: its title is on the paperwork by then.
    static func canOffer(status: String, canEdit: Bool) -> Bool {
        canEdit && !["completed", "canceled", "cancelled"].contains(status)
    }

    /// Why the address can't change here; nil when it can.
    static func addressLock(estimateID: String?, hasEstimates: Bool?, hasInvoices: Bool?, isOffline: Bool,
                            locationsReady: Bool = true, permitted: Bool = true, failed: Bool = false) -> String? {
        if estimateID != nil || hasEstimates == true || hasInvoices == true { return onPaper }
        if isOffline { return needsSignal }
        if !permitted { return cannotCheck }
        if failed { return readFailed }
        if !locationsReady || hasEstimates == nil || hasInvoices == nil { return checking }
        return nil
    }

    struct Addresses {
        let locations: [ServiceLocationRecord]
        let lock: String?
        let currentBilling: ServiceLocationRecord?

        init(locations: [ServiceLocationRecord], lock: String?, currentID: String? = nil) {
            self.locations = locations.filter(\.isJobSite)
            self.lock = lock
            currentBilling = locations.first { $0.id == currentID && $0.kind == "billing" }
        }

        func canChange(to id: String?) -> Bool {
            lock == nil && locations.contains { $0.id == id }
        }
    }

    static let onPaper = "The address is on this job\u{2019}s estimate or invoice, so it stays. Book a new job for another address."
    static let needsSignal = "Changing the address needs signal."
    static let cannotCheck = "Changing the address needs access to the customer, estimates and invoices."
    static let readFailed = "We couldn\u{2019}t check the addresses and paperwork. The current address stays for now."
    static let checking = "Checking the customer\u{2019}s addresses, estimates and invoices\u{2026}"

    static func refusal(_ problem: Problem) -> String {
        switch problem.code {
        case "job_closed": "This job is finished or canceled, so it can\u{2019}t be edited."
        case "job_address_on_paper": onPaper
        default: problem.localizedDescription
        }
    }
}

/// The three answers on the Edit job sheet, and what changed from the job as it was opened.
struct EditJobDraft: Equatable {
    var title: String
    var notes: String
    var locationID: String?
    private let before: Before

    private struct Before: Equatable {
        let title: String
        let notes: String
        let locationID: String?
    }

    init(job: JobRecord) {
        title = job.title
        notes = job.notes ?? ""
        locationID = job.locationId
        before = Before(title: job.title, notes: job.notes ?? "", locationID: job.locationId)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var titleProblem: String? {
        if trimmedTitle.isEmpty { return "Give the job a title." }
        return trimmedTitle.count > EditJob.titleLimit ? "Keep the job title to 200 characters." : nil
    }

    var notesProblem: String? { notes.count > EditJob.notesLimit ? "Keep notes to 10,000 characters." : nil }

    /// Only what changed, so a save never writes over someone else's change to another field.
    var update: FieldJobUpdate {
        FieldJobUpdate(title: trimmedTitle == before.title ? nil : trimmedTitle,
                       notes: notes == before.notes ? nil : notes.trimmingCharacters(in: .whitespacesAndNewlines),
                       locationId: locationID == before.locationID ? nil : locationID)
    }

    var isChanged: Bool { !update.isEmpty }
}

extension Job {
    func withTitle(_ title: String) -> Job {
        Job(id: id, customerId: customerId, title: title, status: status,
            createdAt: createdAt, updatedAt: updatedAt, allowedTransitions: allowedTransitions,
            scheduledFor: scheduledFor, assignedToUserId: assignedToUserId, locationId: locationId)
    }
}

/// Keep the server's last answer separate from changes the crew can still discard in Review.
struct JobDetailRecord {
    var confirmed: JobRecord?

    @MainActor func shown(in outbox: FieldOutbox) -> JobRecord? {
        confirmed.map { outbox.applyingEdits(to: $0) }
    }

    mutating func accept(_ entry: OutboxEntry, actorID: String?, organizationID: String?, waiting: WaitingRecords = .init()) {
        guard let job = confirmed, entry.actorId == actorID, entry.organizationId == organizationID,
              job.organizationId == organizationID else { return }
        switch entry.action {
        case .newJob where entry.id == job.id:
            confirmed = waiting.base(for: job)
        case .edit(let edit) where waiting.same(edit.jobId, job.id):
            confirmed = job.applying(edit.update)
        default: break
        }
    }
}

extension JobRecord {
    /// The job as it reads with a change this phone still holds.
    func applying(_ update: FieldJobUpdate) -> JobRecord {
        var shownNotes = notes
        if let changed = update.notes { shownNotes = changed.isEmpty ? nil : changed }
        return JobRecord(id: id, organizationId: organizationId, customerId: customerId, estimateId: estimateId,
                  estimateRevisionNumber: estimateRevisionNumber, locationId: update.locationId ?? locationId, teamId: teamId,
                  title: update.title ?? title, notes: shownNotes, status: status,
                  assignedToUserId: assignedToUserId, scheduledFor: scheduledFor, createdAt: createdAt, updatedAt: updatedAt,
                  dispatchedAt: dispatchedAt, enRouteAt: enRouteAt, arrivedAt: arrivedAt, arrivalMethod: arrivalMethod,
                  startedAt: startedAt, pausedAt: pausedAt, pauseReason: pauseReason, pauseNextAction: pauseNextAction,
                  pauseOwnerUserId: pauseOwnerUserId, pauseCycleAuditId: pauseCycleAuditId, lastResumeAuditId: lastResumeAuditId,
                  scheduleCycleAuditId: scheduleCycleAuditId, completedAt: completedAt, canceledAt: canceledAt,
                  allowedTransitions: allowedTransitions)
    }
}

/// "Edit job" from the job's ••• menu: what it is called, what the crew should know and which of the
/// customer's addresses it is at. The tech and the time keep their own sheets. Without signal the
/// title and notes are saved on the phone and sent in order.
struct EditJobSheet: View {
    let job: JobRecord
    /// The job page may still be loading the customer or the paperwork when this sheet opens.
    @Binding private var addresses: EditJob.Addresses
    let retryReads: () async -> Void
    let onSaved: (JobRecord) -> Void

    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var outbox: FieldOutbox
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EditJobDraft
    @State private var titleProblem: String?
    @State private var problem: String?
    @State private var busy = false
    @State private var retrying = false

    init(job: JobRecord, addresses: Binding<EditJob.Addresses>, retryReads: @escaping () async -> Void,
         onSaved: @escaping (JobRecord) -> Void) {
        self.job = job
        _addresses = addresses
        self.retryReads = retryReads
        self.onSaved = onSaved
        _draft = State(initialValue: EditJobDraft(job: job))
    }

    var body: some View {
        ThorbisModalSheet(title: "Edit job", subtitle: "JOB-\(RecordReference.tail(job.id))", closeLabel: "Cancel",
                          onClose: busy ? nil : { dismiss() }, detents: [.large], commitTitle: "Save changes", busy: busy,
                          commitIdentifier: "edit-job-save", commit: { attemptSave() }) {
            ThorbisSheetField(label: "Job title", error: titleProblem) {
                TextField("Job title", text: $draft.title, prompt: .placeholder("Water heater leaking"), axis: .vertical)
                    .font(Theme.font(17, weight: .medium)).lineLimit(1...3)
                    .fieldWell()
                    .onChange(of: draft.title) { _, _ in titleProblem = nil }
                    .accessibilityLabel("Job title")
                    .accessibilityIdentifier("edit-job-title")
            }
            ThorbisSheetField(label: "Description", error: draft.notesProblem) {
                TextField("Description", text: $draft.notes,
                          prompt: .placeholder("What\u{2019}s the problem, where, anything the tech should know"), axis: .vertical)
                    .font(Theme.font(17)).lineLimit(3...10)
                    .fieldWell()
                    .accessibilityLabel("Description")
                    .accessibilityIdentifier("edit-job-notes")
            }
            address
            if let problem { FieldProblem(message: problem) }
        }
        .interactiveDismissDisabled(busy || draft.isChanged)
    }

    /// One row per address on file. Locked, it shows the one the job is at and says why it stays.
    private var address: some View {
        let read = addresses
        return ThorbisSheetField(label: "Address", help: read.lock) {
            ThorbisSheetGroup {
                let shown = read.lock == nil ? read.locations : read.locations.filter { $0.id == job.locationId }
                if let billing = read.currentBilling {
                    PaperListRow(title: billing.address, subtitle: "Billing address already on this job") { EmptyView() }
                    if !shown.isEmpty { ThorbisSheetDivider() }
                } else if shown.isEmpty {
                    PaperListRow(title: job.locationId == nil ? "No address on this job" : "Current address unavailable",
                                 subtitle: nil) { EmptyView() }
                }
                ForEach(shown) { place in
                    let chosen = draft.locationID == place.id
                    if place.id != shown.first?.id { ThorbisSheetDivider() }
                    Button { draft.locationID = place.id } label: {
                        PaperListRow(title: place.address, subtitle: place.label) {
                            if chosen {
                                Image(systemName: "checkmark").font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(Theme.brandText).accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(RowPressStyle())
                    .disabled(busy || read.lock != nil)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            if read.lock == EditJob.readFailed {
                Button {
                    guard !retrying else { return }
                    retrying = true
                    Task { await retryReads(); retrying = false }
                } label: {
                    Text(retrying ? "Checking\u{2026}" : "Try again").paperButton(.secondary, tone: .quiet)
                }
                .buttonStyle(PressStyle())
                .disabled(busy || retrying)
                .accessibilityIdentifier("edit-job-check-address")
            }
            if draft.locationID != job.locationId && (read.currentBilling != nil || !read.canChange(to: draft.locationID)) {
                Button { draft.locationID = job.locationId; problem = nil } label: {
                    Text("Keep current address").paperButton(.secondary, tone: .quiet)
                }
                .buttonStyle(PressStyle())
                .disabled(busy)
            }
        }
    }

    private func attemptSave() {
        titleProblem = draft.titleProblem
        guard titleProblem == nil, draft.notesProblem == nil, !busy else { return }
        let update = draft.update
        guard !update.isEmpty else { dismiss(); return }
        if session.isOffline { keep(update); return }
        // An edit of this job still waiting here goes first, so the later words win.
        if outbox.holdsEdit(of: job.id) {
            if update.locationId == nil { keep(update) } else { problem = "Your last change to this job is still sending. Try again in a moment." }
            return
        }
        Task { await save(update) }
    }

    private func save(_ update: FieldJobUpdate) async {
        if let newSite = update.locationId, !addresses.canChange(to: newSite) {
            problem = "We can\u{2019}t use that address now. Keep the current address to save the other changes."
            return
        }
        let generation = session.generation
        busy = true
        defer { busy = false }
        do {
            let updated = try await api.updateFieldJob(job.id, request: update)
            guard session.generation == generation, updated.id == job.id else { return }
            onSaved(updated)
            _ = await store.refresh(api)
            dismiss()
        } catch is CancellationError {
        } catch let refused as Problem where refused.status == 409 {
            problem = EditJob.refusal(refused)
        } catch {
            guard session.generation == generation else { return }
            // Sending the same values twice changes nothing, so a lost answer is safe to resend.
            if error.isConnectivityFailure { keep(update) } else { problem = error.localizedDescription }
        }
    }

    /// Saves the change on the phone. An address waits for signal: only the server knows whether
    /// it is on paper, and a refusal later would hold back everything else done on the job.
    private func keep(_ update: FieldJobUpdate) {
        guard update.locationId == nil else {
            problem = "\(EditJob.needsSignal) Nothing was saved."
            return
        }
        let payload = OutboxEntry.EditPayload(jobId: job.id, title: update.title, notes: update.notes)
        guard outbox.enqueue(.edit(payload), policyVersion: session.policyVersion ?? 0) != nil else {
            problem = "These changes couldn\u{2019}t be saved on this phone. Try again when you have signal."
            return
        }
        // The detail screen reads this change from the outbox until the server accepts it.
        if !session.isOffline {
            Task {
                await outbox.drain(api: api, useCommandEndpoint: session.isFeatureOn("offline_sync"))
                if outbox.lastSyncSent > 0 { await store.refresh(api) }
            }
        }
        dismiss()
    }
}
