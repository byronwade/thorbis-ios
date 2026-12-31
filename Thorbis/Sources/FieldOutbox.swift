import Combine
import Foundation

/// A field change made without signal (design.thorbis.com/offline, OF-01). It is saved to disk
/// before it is ever sent, so a killed app or a dropped connection resends the same id
/// (`commandId`, payment `idempotencyKey`, media `clientAssetId`), which the server answers
/// as a duplicate instead of applying it twice (OF-05).
struct OutboxEntry: Codable, Identifiable, Equatable {
    enum Action: Codable, Equatable {
        case progress(ProgressPayload)
        case note(NotePayload)
        case acknowledgeCheck(CheckPayload)
        case complete(CompletePayload)
        case invoiceSignature(SignaturePayload)
        case payment(PaymentPayload)
        case organizationFact(FactPayload)
        /// A follow-up for the office (`POST /v1/jobs/{id}/followups`). That route takes no
        /// idempotency key and the command endpoint has no such command, so it is sent through
        /// REST only, and any resend first checks the job's follow-ups for one already made.
        case followUp(FollowUpPayload)
        /// The job's title or notes, changed in Edit job (`jobs.update`).
        case edit(EditPayload)
    }

    /// `jobs.progress` input (domains/jobs progressJobInputSchema, a strict object).
    struct ProgressPayload: Codable, Equatable {
        struct Arrival: Codable, Equatable { let method: String }
        let jobId: String
        let to: String
        var arrival: Arrival? = nil
        var etaMinutes: Int? = nil
    }

    /// `jobs.addNote` input (addJobNoteInputSchema).
    struct NotePayload: Codable, Equatable {
        let jobId: String
        let body: String
    }

    /// `jobs.update` input (updateJobInputSchema, a strict object). A field left nil is not sent and
    /// stays as it is; empty notes clear them. The address is never queued (`EditJobSheet.keep`).
    struct EditPayload: Codable, Equatable {
        let jobId: String
        var title: String? = nil
        var notes: String? = nil

        var update: FieldJobUpdate { FieldJobUpdate(title: title, notes: notes) }
    }

    /// `POST /v1/jobs/{id}/followups` input (FieldFollowUpRequest), kind as its wire value.
    struct FollowUpPayload: Codable, Equatable {
        let jobId: String
        let kind: String
        let reason: String
        let nextAction: String
    }

    /// `jobs.acknowledgeCheck` input (acknowledgeCloseoutCheckInputSchema).
    struct CheckPayload: Codable, Equatable {
        let jobId: String
        let checkKey: String
    }

    /// `jobs.complete` input (completeJobInputSchema); replays are a natural key on the job.
    struct CompletePayload: Codable, Equatable {
        struct Disposition: Codable, Equatable {
            let reasonCode: String
            let reason: String
            let followUpNextAction: String
        }
        let jobId: String
        var unpaidDisposition: Disposition? = nil
    }

    /// A customer's sign-on-glass for an invoice. Not an offline command: the ink stays on the
    /// phone under `clientAssetId`, then uploads and authorizes the exact line revision the
    /// customer saw through the REST routes.
    struct SignaturePayload: Codable, Equatable {
        let jobId: String
        let invoiceId: String
        let expectedLinesRevision: Int
        let signerName: String
        let signedAt: String
        let clientAssetId: String
    }

    /// Cash or check taken without signal (OF-08). Never a `/v1/commands` entry: packages/sync
    /// keeps `payments.record` online-only, so this waits as a record and goes through the normal
    /// payment route once online, where the server checks the balance. The idempotency key is the
    /// one the collect sheet minted, so a retry can never record it twice.
    struct PaymentPayload: Codable, Equatable {
        let invoiceId: String
        var jobId: String? = nil
        let amountCents: Int
        let method: String
        let idempotencyKey: String
    }

    /// A company detail typed in setup or Company details without signal. It goes through the
    /// same `POST /v1/organization/facts` with the identity it was typed under; facts are
    /// append-only versions, so sending the same value twice only adds a matching version.
    struct FactPayload: Codable, Equatable {
        let factKey: String
        let value: String
        let label: String
    }

    enum State: Codable, Equatable {
        case pending
        /// The server refused it; the reason is shown and nothing is resent.
        case rejected(String)
        /// An earlier change to the same job was refused, so this one waits for review.
        case held
    }

    let id: String
    let deviceId: String
    let actorId: String
    let organizationId: String
    let policyVersion: Int
    let createdAt: Date
    let action: Action
    var state: State = .pending
    /// Set when the command endpoint answered policy_superseded, or refused a whole batch: the
    /// change is resent through the REST route, which authorizes against current policy itself.
    var restOnly: Bool? = nil
    /// What the person saw when they made it, for Review ("Confirmed: Area cleaned up").
    var label: String? = nil
    /// Set before a send that may have reached the server without an answer; the next send of
    /// a follow-up or a note then checks the server first, since those routes cannot dedupe on their own.
    var attempted: Bool? = nil
    /// When the first of those sends started. The check accepts only a note or follow-up made from
    /// then on (less `clockAllowance` for the phone's clock), so the same words saved minutes
    /// earlier are not taken for this one. Entries saved before this was kept have none.
    var attemptedSince: Date? = nil
    /// REST appends have no idempotency key. New guarded composers can check a
    /// dispatched note, but an empty read cannot authorize a second append.
    /// Optional so entries saved by older clients keep their recovery policy.
    var protectNoteRetry: Bool? = nil
    /// A last live match helps the person check the job. It is not a delivery
    /// receipt. Two phones for the same author can save identical notes.
    var matchingNoteSeen: Bool? = nil
    var checksNoteOnly: Bool { protectNoteRetry == true && attempted == true && restOnly == true }
    /// Set while the server keeps failing on this change (`OutboxRetry`). It still waits to send.
    var retry: OutboxRetry? = nil
    /// Set while a completion waits for its job's photos (`OutboxPhotoHold`).
    var photoHold: OutboxPhotoHold? = nil

    /// Why a change that still waits needs the person to know about it: the server has failed on it
    /// for long, or the job can't close without photos that have not uploaded.
    var stuckReason: String? {
        guard state == .pending else { return nil }
        if photoHold?.needsPhotos == true { return OutboxPhotoHold.reason }
        if protectNoteRetry == true, attempted == true, checksNoteOnly || retry != nil {
            if !checksNoteOnly { return "This note is waiting for the office to confirm its original request." }
            switch matchingNoteSeen {
            case .some(true): return "A matching note is on the job. Check with the office before discarding this copy."
            case .some(false): return "No matching note appeared at the last check. Check with the office before adding it again."
            case nil: return "Delivery is uncertain. Check the job with the office before discarding this copy."
            }
        }
        return retry.flatMap { $0.isLong ? $0.reason : nil }
    }

    /// How far the phone's clock may run ahead of the server's for the check above.
    static let clockAllowance: TimeInterval = 60
    /// The window entries without `attemptedSince` keep: ten minutes before they were queued.
    static let legacyLookback: TimeInterval = 600

    /// The earliest server time a matching note or follow-up may carry to count as this one.
    var lookupStart: Date {
        attemptedSince.map { $0.addingTimeInterval(-Self.clockAllowance) } ?? createdAt.addingTimeInterval(-Self.legacyLookback)
    }

    /// The record whose changes land in order (OF-06): the job, or the invoice for a payment
    /// on an invoice with no job.
    var jobID: String {
        switch action {
        case .progress(let payload): payload.jobId
        case .note(let payload): payload.jobId
        case .acknowledgeCheck(let payload): payload.jobId
        case .complete(let payload): payload.jobId
        case .invoiceSignature(let payload): payload.jobId
        case .payment(let payload): payload.jobId ?? payload.invoiceId
        case .organizationFact: Self.organizationRecord
        case .followUp(let payload): payload.jobId
        case .edit(let payload): payload.jobId
        }
    }

    /// The ordering key company details share: they land in the order they were typed.
    static let organizationRecord = "organization"

    /// The registered offline command, or nil for changes that only replay through REST.
    var command: String? {
        switch action {
        case .progress: "jobs.progress"
        case .note: "jobs.addNote"
        case .acknowledgeCheck: "jobs.acknowledgeCheck"
        case .complete: "jobs.complete"
        case .edit: "jobs.update"
        // Follow-ups are never sent to /v1/commands (restOnly).
        case .invoiceSignature, .payment, .organizationFact, .followUp: nil
        }
    }

    var viaCommand: Bool { command != nil && restOnly != true }

    /// Only for the response to this entry's own append, never a list result.
    func confirmsNote(_ saved: JobNoteRecord) -> Bool {
        guard case .note(let payload) = action else { return false }
        return !saved.id.isEmpty && saved.jobId == payload.jobId && saved.organizationId == organizationId &&
            saved.authorUserId == actorId && saved.body == payload.body
    }

    /// Payments and signatures have no other copy once their sheet closes, so they must reach disk.
    var isDurableOnly: Bool {
        switch action {
        case .invoiceSignature, .payment: true
        default: false
        }
    }

    /// The job status this change moves to, for showing the step as waiting (OF-02).
    var expectedStatus: String? {
        switch action {
        case .progress(let payload): payload.to
        case .complete: "completed"
        default: nil
        }
    }

    var summary: String {
        switch action {
        case .progress(let payload):
            switch payload.to {
            case "en_route": "On my way"
            case "arrived": "Arrived"
            case "in_progress": "Started work"
            default: "Status → \(payload.to.statusLabel)"
            }
        case .note: "Note"
        case .acknowledgeCheck: label.map { "Confirmed: \($0)" } ?? "Checklist item confirmed"
        case .complete: "Completed job"
        case .invoiceSignature(let payload): "Signature from \(payload.signerName)"
        case .payment(let payload): "\(payload.method.capitalized) \(money(payload.amountCents, currency: "USD"))"
        case .organizationFact(let payload): payload.label
        case .followUp(let payload): payload.kind == FieldFollowUpRequest.Kind.officeScheduling.rawValue
            ? "Follow-up for scheduling" : "Notify office"
        case .edit: "Job details"
        }
    }
}

extension OutboxEntry.ProgressPayload {
    /// Only forward field steps are queued offline; pause and resume need the server's audit state.
    init?(jobID: String, request: FieldProgressRequest) {
        switch request {
        case .enRoute(let eta): self.init(jobId: jobID, to: "en_route", etaMinutes: eta)
        case .arrived(let method): self.init(jobId: jobID, to: "arrived", arrival: .init(method: method.rawValue))
        case .start: self.init(jobId: jobID, to: "in_progress")
        default: return nil
        }
    }
}

/// The server's per-command answer (packages/sync CommandOutcome).
struct OutboxOutcome: Decodable {
    let commandId: String
    let status: String
    let category: String?
    let detail: String?
}

@MainActor
final class FieldOutbox: ObservableObject {
    @Published private(set) var entries: [OutboxEntry] = []
    /// An accepted edit becomes part of the job before the pending overlay goes away.
    /// Refusing or discarding an edit must never make it part of the confirmed record.
    private let deliveredEdit = PassthroughSubject<OutboxEntry, Never>()
    var deliveredEdits: AnyPublisher<OutboxEntry, Never> { deliveredEdit.eraseToAnyPublisher() }
    @Published private(set) var syncing = false
    /// True while the queue on disk is behind what is held in memory.
    @Published private(set) var storageFailed = false
    /// How many changes the last sync sent, for the "back online" banner.
    @Published private(set) var lastSyncSent = 0
    /// Photos and files waiting in `PendingMediaStore`, counted in the one sync line (OF-03).
    @Published private(set) var waitingPhotos = 0
    /// By job, the photos its closeout counts that can still be sent; a queued Complete waits for
    /// them. A document, a video or a file refused for good never holds one.
    @Published private(set) var photosToSend: [String: Int] = [:]
    /// Bumped after a sync sends anything, so open screens reload what the server now has.
    @Published private(set) var syncGeneration = 0
    /// Payments this session recorded from the queue. They keep holding their amount on an
    /// invoice screen until that screen has reloaded and sees them, so the same money can't
    /// look collectable again in between.
    private(set) var recordedPayments: [OutboxEntry.PaymentPayload] = []

    @Published private var composingNotes = Set<String>()
    func isComposingNote(_ id: String) -> Bool { composingNotes.contains(id) }
    var pending: [OutboxEntry] { entries.filter { $0.state == .pending } }
    /// Everything on this phone that hasn't reached the server yet.
    var waitingCount: Int { pending.count + waitingPhotos }
    var needsReview: [OutboxEntry] { entries.filter { $0.state != .pending } }

    /// design.thorbis.com MA-17: signing out deletes this phone's saved work, so the dialog says
    /// what would be lost.
    var signOutWarning: String {
        let waiting = entries.count + otherWorkspaceEntryCount
        return waiting == 0
            ? "Jobs and customers saved on this phone are removed. You can sign back in at any time."
            : "\(waiting) change\(waiting == 1 ? "" : "s") on this phone \(waiting == 1 ? "hasn't" : "haven't") synced yet. Signing out deletes \(waiting == 1 ? "it" : "them")."
    }

    private let directory: URL
    private var identity: (actorID: String, organizationID: String)?
    private var binding = UUID()
    private var activeDrain: UUID?
    private var mediaLink: AnyCancellable?
    /// Opaque read-only proof of the current verified queue binding.
    struct CaptureContext: Equatable {
        fileprivate let actorID: String
        fileprivate let organizationID: String
        fileprivate let binding: UUID
    }
    func captureContext(matchingActorID actorID: String, organizationID: String) -> CaptureContext? {
        guard identity?.actorID == actorID, identity?.organizationID == organizationID else { return nil }
        return .init(actorID: actorID, organizationID: organizationID, binding: binding)
    }
    private let deviceID: String
    private let defaults: UserDefaults
    /// The time on this phone, for how long a failing change waits. Tests set it.
    private let clock: () -> Date
    /// Server-served legal moves seen per status, so an offline chain (On my way, then
    /// Arrived) only offers steps the server has actually allowed from that status.
    private(set) var learnedTransitions: [String: [String]] = [:]

    init(directory: URL? = nil, defaults: UserDefaults = .standard, clock: @escaping () -> Date = { Date() }) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = base.appendingPathComponent("Outbox", isDirectory: true)
        self.defaults = defaults
        self.clock = clock
        learnedTransitions = (defaults.dictionary(forKey: "thorbis.learned-transitions") as? [String: [String]]) ?? [:]
        if let saved = defaults.string(forKey: "thorbis.device-id"), UUID(uuidString: saved) != nil {
            deviceID = saved
        } else {
            deviceID = UUID().uuidString.lowercased()
            defaults.set(deviceID, forKey: "thorbis.device-id")
        }
    }

    private var file: URL? {
        guard let identity else { return nil }
        let safe = "\(identity.actorID)_\(identity.organizationID)".filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directory.appendingPathComponent("\(safe).json")
    }

    /// Payments recorded from the queue, kept on disk so a restart offline still holds them
    /// against the older saved invoice copy.
    private var recordedFile: URL? { file?.deletingPathExtension().appendingPathExtension("recorded") }

    private func persistRecorded() {
        guard let recordedFile else { return }
        do {
            try JSONEncoder().encode(recordedPayments)
                .write(to: recordedFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if !storageFailed { storageFailed = true }
        }
    }

    /// An invoice's history from the server now holds these payments, and that history is
    /// saved on the phone, so they no longer need holding.
    func forgetRecorded(seen keys: Set<String>) {
        let before = recordedPayments.count
        recordedPayments.removeAll { keys.contains($0.idempotencyKey) }
        if recordedPayments.count != before { persistRecorded() }
    }

    /// Changes queued in other workspaces on this phone; `clearAll()` deletes those too, so the
    /// sign-out warning has to count them.
    private var otherWorkspaceEntryCount: Int {
        let current = file?.lastPathComponent
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != current }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? ThorbisAPICoding.makeDecoder().decode([OutboxEntry].self, from: $0) }
            .reduce(0) { $0 + $1.count }
    }

    /// Bound to the verified actor and workspace; another identity never sees these changes.
    func bind(actorID: String?, organizationID: String?) {
        guard let actorID, let organizationID else {
            binding = UUID(); activeDrain = nil; syncing = false; lastSyncSent = 0
            identity = nil
            entries = []
            recordedPayments = []
            return
        }
        guard identity?.actorID != actorID || identity?.organizationID != organizationID else { return }
        binding = UUID(); activeDrain = nil; syncing = false; lastSyncSent = 0
        identity = (actorID, organizationID)
        if let file, let data = try? Data(contentsOf: file) {
            if let saved = try? ThorbisAPICoding.makeDecoder().decode([OutboxEntry].self, from: data) {
                entries = saved
            } else {
                // A queue this build can't read is set aside before the next save writes over it,
                // so waiting work is never silently destroyed. The first copy is the one kept.
                entries = []
                let aside = file.appendingPathExtension("unreadable")
                if !data.isEmpty, !FileManager.default.fileExists(atPath: aside.path) {
                    try? data.write(to: aside, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
                if !data.isEmpty { storageFailed = true }
            }
        } else {
            entries = []
        }
        recordedPayments = recordedFile.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? ThorbisAPICoding.makeDecoder().decode([OutboxEntry.PaymentPayload].self, from: $0) } ?? []
    }

    /// Set up once, when the app starts, so it also holds when no screen is open (a Lock Screen
    /// step wakes the app in the background). OF-03: photos on this phone count in the sync line
    /// and hold their job's Complete, and `sendHeld` runs when a send of files, started by any
    /// screen, leaves a Complete free to go.
    func follow(_ media: PendingMediaStore, sendHeld: @escaping @MainActor () async -> Void) {
        mediaLink = media.$items.combineLatest(media.$setAside).sink { [weak self] items, setAside in
            self?.notePendingMedia(items, setAside: setAside)
        }
        media.onDrainEnded = { [weak self] in
            guard let self, self.pending.contains(where: { entry in
                if case .complete = entry.action { self.photosToSend[entry.jobID] == nil } else { false }
            }) else { return }
            Task { await sendHeld() }
        }
    }

    /// Takes in what the media store holds (`PendingMediaStore.items` and `setAside`).
    func notePendingMedia(_ items: [PendingMedia], setAside: Set<String> = []) {
        var toSend: [String: Int] = [:]
        for item in items where item.holdsCompletion(setAside: setAside) { toSend[item.jobID, default: 0] += 1 }
        if photosToSend != toSend { photosToSend = toSend }
        // Photos left the phone: open screens reload, so a closeout sees the server's photo count.
        if items.count < waitingPhotos { syncGeneration += 1 }
        if waitingPhotos != items.count { waitingPhotos = items.count }
    }

    /// Sign-out: unsent changes for this phone are deleted with the session.
    func clearAll() {
        binding = UUID(); activeDrain = nil; syncing = false; lastSyncSent = 0
        identity = nil
        entries = []
        recordedPayments = []
        waitingPhotos = 0
        photosToSend = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func persist() -> Bool {
        guard let file else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if storageFailed { storageFailed = false }
            return true
        } catch {
            // The change is still held in memory and will send; it just would not survive the app closing.
            if !storageFailed { storageFailed = true }
            return false
        }
    }

    /// Says so when the last change could not be written to the phone's storage.
    var storageWarning: String? {
        storageFailed ? "This phone could not save the latest change. Keep Thorbis open until it sends." : nil
    }

    /// - Parameter attemptedSince: when an online send that may have reached the server started (a
    ///   timeout or a dropped connection). Nil when the send is taken to have never left the phone
    ///   (`neverReachedServer`, which is not certain for no connection). Its first replay then has
    ///   no lookup. A note goes through /v1/commands when offline sync is on, which dedupes on the
    ///   entry id, and otherwise through REST. A follow-up has no command, so it always goes
    ///   through REST. A REST send is marked attempted first, so a retry after it looks on the
    ///   server before sending again.
    @discardableResult
    func enqueue(_ action: OutboxEntry.Action, policyVersion: Int, label: String? = nil, attemptedSince: Date? = nil,
                 requirePersistence: Bool = false, protectNoteRetry: Bool = false) -> OutboxEntry? {
        guard let identity else { return nil }
        // A second tap on the same collected payment is the same payment, not another one.
        if case .payment(let payment) = action,
           let existing = entries.first(where: { if case .payment(let other) = $0.action { other.idempotencyKey == payment.idempotencyKey } else { false } }) {
            return existing
        }
        // A newer value for the same company detail replaces the one still waiting.
        if case .organizationFact(let fact) = action {
            entries.removeAll {
                if case .organizationFact(let other) = $0.action { other.factKey == fact.factKey && $0.state == .pending } else { false }
            }
        }
        var entry = OutboxEntry(id: UUID().uuidString.lowercased(), deviceId: deviceID, actorId: identity.actorID,
                                organizationId: identity.organizationID, policyVersion: policyVersion,
                                createdAt: Date(), action: action)
        entry.label = label
        if case .note = action, protectNoteRetry { entry.protectNoteRetry = true }
        // A change saved after a refusal must wait just like one already in the queue when the
        // refusal arrived. Otherwise Review can replay older words over a newer save.
        if case .edit(let edit) = action, entries.contains(where: { $0.jobID == edit.jobId && $0.state != .pending }) {
            entry.state = .held
        }
        if case .followUp = action {
            entry.restOnly = true
            entry.attempted = attemptedSince == nil ? nil : true
            entry.attemptedSince = attemptedSince
        }
        // A note queued after an online send that may have arrived could already be on the server.
        // Replay it through REST, which looks for it first, so it is never posted twice.
        if case .note = action, let attemptedSince {
            entry.restOnly = true
            entry.attempted = true
            entry.attemptedSince = attemptedSince
        }
        entries.append(entry)
        // A composer that dismisses after enqueue needs a durable receipt. Remove
        // the in-memory attempt on failure so a retry cannot leave two entries.
        if !persist(), entry.isDurableOnly || requirePersistence {
            entries.removeAll { $0.id == entry.id }
            return nil
        }
        return entry
    }

    /// A company detail saved online wins over an older value still waiting here.
    func discardPendingFact(_ factKey: String) {
        let before = entries.count
        entries.removeAll {
            if case .organizationFact(let fact) = $0.action { fact.factKey == factKey && $0.state == .pending } else { false }
        }
        if entries.count != before { persist() }
    }

    private var signatureDirectory: URL { directory.appendingPathComponent("Signatures", isDirectory: true) }

    /// Keeps a customer's ink on the phone and queues the invoice authorization that uses it.
    @discardableResult
    func enqueueSignature(_ png: Data, payload: OutboxEntry.SignaturePayload, policyVersion: Int) -> OutboxEntry? {
        guard identity != nil, UUID(uuidString: payload.clientAssetId) != nil else { return nil }
        do {
            try FileManager.default.createDirectory(at: signatureDirectory, withIntermediateDirectories: true)
            try png.write(to: signatureDirectory.appendingPathComponent("\(payload.clientAssetId).png"),
                          options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { return nil }
        guard let entry = enqueue(.invoiceSignature(payload), policyVersion: policyVersion) else {
            try? FileManager.default.removeItem(at: signatureDirectory.appendingPathComponent("\(payload.clientAssetId).png"))
            return nil
        }
        return entry
    }

    func signatureData(_ clientAssetID: String) -> Data? {
        try? Data(contentsOf: signatureDirectory.appendingPathComponent("\(clientAssetID).png"))
    }

    /// Cash and check waiting to record on an invoice (OF-08). Never counted as paid.
    /// Refused ones still hold their money against the invoice (the cash is in hand), but only
    /// replayable ones count toward a closeout (`replayableOnly`).
    func waitingPayments(invoiceID: String, replayableOnly: Bool = false) -> [OutboxEntry.PaymentPayload] {
        (replayableOnly ? pending : entries).compactMap { if case .payment(let payment) = $0.action, payment.invoiceId == invoiceID { payment } else { nil } }
    }

    func waitingSignature(invoiceID: String) -> OutboxEntry.SignaturePayload? {
        pending.lazy.compactMap { if case .invoiceSignature(let payload) = $0.action, payload.invoiceId == invoiceID { payload } else { nil } }.last
    }

    /// Checklist items confirmed on this phone and not yet on the server.
    func waitingChecks(jobID: String) -> Set<String> {
        Set(pending.compactMap { if case .acknowledgeCheck(let check) = $0.action, check.jobId == jobID { check.checkKey } else { nil } })
    }

    func learn(_ job: JobRecord) {
        guard let allowed = job.allowedTransitions, learnedTransitions[job.status] != allowed else { return }
        learnedTransitions[job.status] = allowed
        defaults.set(learnedTransitions, forKey: "thorbis.learned-transitions")
    }

    /// Steps this phone may queue for a job whose last known status is `status`.
    func offlineSteps(from status: String) -> [String] { learnedTransitions[status] ?? [] }

    /// Drops a refused change; the job's held changes go back in the queue.
    func dismiss(_ entry: OutboxEntry) {
        finish(entry.id)
        release(jobID: entry.jobID)
        persist()
    }

    /// Sends a refused change again, with the job's held changes after it. One the server kept
    /// failing on is tried at the next sync, without its wait.
    func retry(_ entry: OutboxEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }), entries[index].state != .held else { return }
        entries[index].state = .pending
        entries[index].retry = nil
        entries[index].matchingNoteSeen = nil
        release(jobID: entry.jobID)
        persist()
    }

    private func release(jobID: String) {
        guard !entries.contains(where: { $0.jobID == jobID && { if case .rejected = $0.state { true } else { false } }($0) }) else { return }
        for index in entries.indices where entries[index].jobID == jobID && entries[index].state == .held {
            entries[index].state = .pending
        }
    }

    private static let lifecycleRank = ["scheduled": 0, "dispatched": 1, "en_route": 2, "arrived": 3, "in_progress": 4, "completed": 5]

    /// A change that timed out on the phone may still have reached the server. If the server
    /// already shows it, the change is done, not refused.
    private func alreadyApplied(_ entry: OutboxEntry, api: APIClient, current: @MainActor () -> Bool) async -> Bool {
        guard current() else { return false }
        let applied: Bool
        switch entry.action {
        case .progress(let payload):
            guard let target = Self.lifecycleRank[payload.to], let job = try? await api.fieldJob(payload.jobId),
                  let rank = Self.lifecycleRank[job.status] else { return false }
            applied = rank >= target
        case .complete(let payload):
            applied = (try? await api.fieldJob(payload.jobId))?.status == "completed"
        case .acknowledgeCheck(let payload):
            applied = (try? await api.fieldCloseout(payload.jobId))?.facts.acknowledgedCheckKeys.contains(payload.checkKey) == true
        case .invoiceSignature(let payload):
            applied = (try? await api.fieldInvoice(payload.invoiceId))?.customerAuthorization?.linesRevision == payload.expectedLinesRevision
        case .payment(let payload):
            applied = (try? await api.fieldPayments(payload.invoiceId))?.contains { $0.idempotencyKey == payload.idempotencyKey } == true
        case .organizationFact(let payload):
            applied = (try? await api.organizationProfile())?.value(payload.factKey) == payload.value
        case .note, .followUp, .edit:
            return false
        }
        return applied && current()
    }

    /// The status this phone expects a job to have once its queued changes land.
    func pendingStatus(for jobID: String) -> String? {
        pending.last { $0.jobID == jobID && $0.expectedStatus != nil }?.expectedStatus
    }

    /// The job with the edits this phone still holds, so a title typed without signal does not read
    /// as lost. A refused edit is left out; it waits in Review.
    func applyingEdits(to job: JobRecord) -> JobRecord {
        entries.reduce(job) { current, entry in
            guard entry.organizationId == job.organizationId,
                  case .edit(let payload) = entry.action, payload.jobId == job.id else { return current }
            if case .rejected = entry.state { return current }
            return current.applying(payload.update)
        }
    }

    /// Include refused and held edits: either may be released from Review later.
    func holdsEdit(of jobID: String) -> Bool {
        entries.contains { if case .edit(let payload) = $0.action { payload.jobId == jobID } else { false } }
    }

    /// Why a saved completion is still here, when it waits for this job's photos.
    func completionHold(for jobID: String) -> String? {
        guard let count = photosToSend[jobID], pendingStatus(for: jobID) == "completed" else { return nil }
        return Self.photoHoldWords(count)
    }

    nonisolated static func photoHoldWords(_ count: Int) -> String {
        count == 1 ? String(localized: "Waiting for 1 photo to send") : String(localized: "Waiting for \(count) photos to send")
    }

    func pendingNotes(for jobID: String) -> [OutboxEntry] {
        entries.filter { $0.jobID == jobID && { if case .note = $0.action { true } else { false } }($0) }
    }

    /// When the next held change may be tried again, so the app can sync then without waiting for
    /// the person to come back to it. Nil when nothing is held.
    var nextRetry: Date? {
        pending.compactMap { entry in entry.retry?.nextTry ?? entry.photoHold?.nextAsk }.min()
    }

    /// Photos first, then the queued changes: a completion is judged only after its photos have had
    /// their try, so a file refused in this same pass no longer holds it, also after a restart.
    func drain(after media: PendingMediaStore, jobID: String? = nil, api: APIClient, useCommandEndpoint: Bool, askNow: Set<String> = [],
               canUpload: @MainActor () -> Bool, canSend: @MainActor () -> Bool = { true }, storageSession: URLSession? = nil) async {
        await media.drain(api: api, jobID: jobID, canUpload: canUpload, storageSession: storageSession)
        notePendingMedia(media.items, setAside: media.setAside)
        await drain(api: api, useCommandEndpoint: useCommandEndpoint, askNow: askNow, canSend: canSend)
    }

    /// Sends queued changes oldest first, in order (OF-06). Runs of offline commands go to the
    /// command endpoint when the workspace has it; signatures, payments and everything on a
    /// workspace without it go through the same REST routes the app uses online.
    ///
    /// Each job keeps its own order. A change the server fails on holds back only the later changes
    /// to its own job, and the other jobs' work, cash included, still goes (`OutboxSendFailure`).
    /// - Parameters:
    ///   - retryNow: the person asked (Send now), so a held change is tried without its wait.
    ///   - askNow: the same, but only for the Complete of these jobs, which an earlier pass kept back
    ///     for their files. Whatever else just failed keeps its wait.
    ///   - jobs: keep their Complete for a later pass: their files are about to be tried again.
    func drain(api: APIClient, useCommandEndpoint: Bool, retryNow: Bool = false, askNow: Set<String> = [], holding jobs: Set<String> = [],
               canSend: @MainActor () -> Bool = { true }) async {
        guard !syncing, !pending.isEmpty, let owner = identity, let origin = api.normalizedOrigin, canSend(), !Task.isCancelled else { return }
        let token = binding, generation = api.requestGeneration, operation = UUID()
        func current() -> Bool {
            binding == token && identity?.actorID == owner.actorID && identity?.organizationID == owner.organizationID &&
            api.requestGeneration == generation && api.normalizedOrigin == origin && canSend() && !Task.isCancelled
        }
        activeDrain = operation; syncing = true
        defer {
            if activeDrain == operation {
                activeDrain = nil; syncing = false
                if lastSyncSent > 0 { syncGeneration += 1 }
            }
        }
        var sent = 0
        // Completions the server's closeout said need none of the photos still here.
        var goesWithoutPhotos = Set<String>()
        // Completions this pass has already looked at and left waiting.
        var staysForPhotos = Set<String>()
        // Judged again before every send: a photo can be saved, or finish sending, in between.
        func waitsOnPhotos(_ entry: OutboxEntry) -> Bool {
            guard case .complete = entry.action else { return false }
            return jobs.contains(entry.jobID) || (photosToSend[entry.jobID] != nil && !goesWithoutPhotos.contains(entry.id))
        }
        // A held job keeps its later changes in order; other jobs keep syncing.
        var heldJobs = Set<String>()
        var queue: [OutboxEntry] {
            var held = heldJobs
            return pending.filter { entry in
                if composingNotes.contains(entry.id) { held.insert(entry.jobID) }
                if staysForPhotos.contains(entry.id), waitsOnPhotos(entry) { held.insert(entry.jobID) }
                return !held.contains(entry.jobID)
            }
        }
        // Set once the server failed on a batch: it does not say which change it failed on, so the
        // rest go one at a time. The command ids stay the same, so what it did apply is not repeated.
        var oneAtATime = false
        sending: while current(), let first = queue.first {
            var personAsked = retryNow
            if case .complete = first.action, askNow.contains(first.jobID) { personAsked = true }
            // A live result is guidance for the owner, never proof of which
            // phone posted it. Read it again only when the person asks.
            if !personAsked, first.checksNoteOnly, first.matchingNoteSeen != nil {
                heldJobs.insert(first.jobID)
                continue
            }
            if !personAsked, let retry = first.retry, !retry.isDue(at: clock()) { heldJobs.insert(first.jobID); continue }
            if waitsOnPhotos(first) {
                // One that failed after it was let go has done its own wait already.
                if !jobs.contains(first.jobID),
                   await mayCompleteWithoutPhotos(first, personAsked: personAsked || first.retry != nil, api: api, current: current) {
                    goesWithoutPhotos.insert(first.id)
                } else { staysForPhotos.insert(first.id) }
                continue
            }
            // Its photos are up, so they are no longer why it waits.
            if first.photoHold != nil, photosToSend[first.jobID] == nil { updatePhotoHold(first.id, nil) }
            if useCommandEndpoint && first.viaCommand {
                let run = oneAtATime || first.retry != nil ? [first]
                    : Array(queue.prefix { $0.viaCommand && !waitsOnPhotos($0) && $0.retry == nil }.prefix(50))
                switch await sendCommands(run, api: api, current: current) {
                case .answered(let applied, let waiting):
                    sent += applied
                    // Hold their jobs rather than spin; the first of each job is the one that failed.
                    for entry in waiting where heldJobs.insert(entry.jobID).inserted { noteFailure(entry.id) }
                case .failed where run.count > 1:
                    oneAtATime = true
                case .failed:
                    noteFailure(first.id)
                    heldJobs.insert(first.jobID)
                case .stop:
                    break sending
                }
            } else {
                switch await sendREST(first, api: api, current: current) {
                case .sent: sent += 1
                case .refused: continue
                case .failed:
                    noteFailure(first.id)
                    heldJobs.insert(first.jobID)
                case .stop:
                    break sending
                }
            }
        }
        guard current() else { return }
        lastSyncSent = sent
    }

    /// The server failed on this change. It keeps its place in the queue and waits a little longer
    /// before each try.
    private func noteFailure(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let now = clock()
        if entries[index].retry == nil { entries[index].retry = OutboxRetry(at: now) }
        else { entries[index].retry?.failedAgain(at: now) }
        persist()
    }

    /// Whether a completion held for its job's photos may go now (`OutboxPhotoHold` has the rule).
    /// Only a live answer from the server counts, never a copy saved on this phone.
    private func mayCompleteWithoutPhotos(_ entry: OutboxEntry, personAsked: Bool, api: APIClient, current: @MainActor () -> Bool) async -> Bool {
        let now = clock()
        guard var hold = entry.photoHold else {
            updatePhotoHold(entry.id, OutboxPhotoHold(at: now))
            return false
        }
        guard hold.shouldAsk(at: now, personAsked: personAsked) else { return false }
        var closeout: FieldCloseout?
        do {
            closeout = try await SavedCopies.$liveOnly.withValue(true, operation: { try await api.fieldCloseout(entry.jobID) })
        } catch {
            guard current() else { return false }
            if Self.failure(error) == .refused { return true }
        }
        guard current() else { return false }
        guard let closeout, api.savedCopyDate("/v1/jobs/\(entry.jobID)/closeout") == nil else {
            hold.noteNoAnswer(at: now)
            updatePhotoHold(entry.id, hold)
            return false
        }
        let needsPhotos = closeout.needsMorePhotos
        hold.noteAnswer(needsPhotos: needsPhotos, at: now)
        updatePhotoHold(entry.id, hold)
        return !needsPhotos
    }

    private func updatePhotoHold(_ id: String, _ hold: OutboxPhotoHold?) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].photoHold = hold
        persist()
    }

    private enum BatchResult {
        /// The server answered: how many changes it now has, and those that still wait, in order. It
        /// failed on them, left them out of its answer, or refused them behind one of those.
        case answered(applied: Int, waiting: [OutboxEntry])
        /// A server error. It does not say which change caused it.
        case failed
        /// No signal, the sign-in ended or too many requests: everything stays queued.
        case stop
    }

    /// A command can be replayed by ID. A switch to REST after a lost reply
    /// must keep that same note lookup-only, including after an app restart.
    private func prepareNoteCommands(_ batch: [OutboxEntry]) -> Bool {
        let fresh = Set(batch.filter { $0.protectNoteRetry == true && $0.attempted != true }.map(\.id))
        guard !fresh.isEmpty else { return true }
        let before = entries
        let started = Date()
        for index in entries.indices where fresh.contains(entries[index].id) {
            entries[index].attempted = true
            entries[index].attemptedSince = started
        }
        guard persist() else {
            entries = before
            return false
        }
        return true
    }

    /// An explicit command refusal permits a first REST attempt only when
    /// there was no earlier uncertain command for this same note.
    private func allowRESTFallback(_ entry: OutboxEntry, index: Int) {
        entries[index].restOnly = true
        if entry.protectNoteRetry == true {
            entries[index].attempted = entry.attempted
            entries[index].attemptedSince = entry.attemptedSince
        }
    }

    /// Sends one batch and settles each change the server answered for.
    private func sendCommands(_ batch: [OutboxEntry], api: APIClient, current: @MainActor () -> Bool) async -> BatchResult {
        struct Envelope: Encodable {
            let commandId, deviceId, actorId, organizationId: String
            let policyVersion: Int
            let command: String
            let clientCreatedAt: String
            let payload: AnyPayload
        }
        struct AnyPayload: Encodable {
            let action: OutboxEntry.Action
            func encode(to encoder: Encoder) throws {
                switch action {
                case .progress(let payload): try payload.encode(to: encoder)
                case .note(let payload): try payload.encode(to: encoder)
                case .acknowledgeCheck(let payload): try payload.encode(to: encoder)
                case .complete(let payload): try payload.encode(to: encoder)
                case .edit(let payload): try payload.encode(to: encoder)
                case .invoiceSignature, .payment, .organizationFact, .followUp: break // Never batched: `command` is nil.
                }
            }
        }
        struct Batch: Encodable { let commands: [Envelope] }
        struct Result: Decodable { let outcomes: [OutboxOutcome] }
        let stamp = ThorbisAPICoding.makeISO8601Formatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let envelopes = batch.compactMap { entry in
            entry.command.map {
                Envelope(commandId: entry.id, deviceId: entry.deviceId, actorId: entry.actorId, organizationId: entry.organizationId,
                         policyVersion: entry.policyVersion, command: $0, clientCreatedAt: stamp.string(from: entry.createdAt),
                         payload: AnyPayload(action: entry.action))
            }
        }
        var sent = 0
        do {
            guard current() else { return .stop }
            guard prepareNoteCommands(batch) else { return .failed }
            let result: Result = try await api.send("POST", "/v1/commands", body: Batch(commands: envelopes))
            guard current() else { return .stop }
            let outcomes = Dictionary(result.outcomes.map { ($0.commandId, $0) }, uniquingKeysWith: { first, _ in first })
            var waiting: [OutboxEntry] = [], waitingJobs = Set<String>()
            func keep(_ entry: OutboxEntry) { waiting.append(entry); waitingJobs.insert(entry.jobID) }
            for entry in batch {
                guard current() else { return .stop }
                guard let outcome = outcomes[entry.id] else { keep(entry); continue }
                if outcome.status == "applied" || outcome.status == "duplicate" {
                    finish(entry.id, delivered: true)
                    sent += 1
                } else if outcome.category == "policy_superseded" {
                    if let index = entries.firstIndex(where: { $0.id == entry.id }) { allowRESTFallback(entry, index: index) }
                } else if waitingJobs.contains(entry.jobID) || !OutboxSendFailure.isRefusal(category: outcome.category) {
                    // The server failed on this change, or on an earlier one of the same job that this
                    // one needs ("Arrived" is refused while "On my way" is missing). Neither is an
                    // answer about this change, so both are sent again.
                    keep(entry)
                } else {
                    var applied = false
                    if outcome.category == "conflict" {
                        applied = await alreadyApplied(entry, api: api, current: current)
                        guard current() else { return .stop }
                    }
                    if applied {
                        finish(entry.id)
                        sent += 1
                    } else {
                        reject(entry.id, reason: ServerWords.plain(category: outcome.category, detail: outcome.detail))
                    }
                }
            }
            guard current() else { return .stop }
            persist()
            return .answered(applied: sent, waiting: waiting)
        } catch let problem as Problem where Self.isRefusal(status: problem.status) {
            // The server refused the whole batch before running any of it, so one bad entry would
            // hold back the rest forever. Each REST route refuses only its own entry, with the
            // server's words, so send these one by one there instead.
            guard current() else { return .stop }
            for entry in batch {
                guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { continue }
                allowRESTFallback(entry, index: index)
                // An earlier batch holding this note may have reached the server before its answer
                // was lost. The note route cannot spot a repeat, so it looks for the note first.
                if case .note = entries[index].action, entry.protectNoteRetry != true {
                    entries[index].attempted = true
                    if entries[index].attemptedSince == nil { entries[index].attemptedSince = entries[index].createdAt }
                }
            }
            persist()
            return .answered(applied: 0, waiting: [])
        } catch is CancellationError {
            return .stop
        } catch {
            guard current() else { return .stop }
            return Self.failure(error) == .stopsEverything ? .stop : .failed
        }
    }

    /// A server answer that refuses the change itself: any 4xx except 401 (the session ended),
    /// 408 (the body did not arrive in time) and 429 (too many requests). Those, a server error
    /// and no answer at all mean try again later.
    nonisolated static func isRefusal(status: Int?) -> Bool {
        OutboxSendFailure.of(status: status, lostConnection: false) == .refused
    }

    /// What a failed send means for the rest of the queue.
    private static func failure(_ error: Error) -> OutboxSendFailure {
        let problem = error as? Problem
        return .of(status: problem?.status, lostConnection: error.isConnectivityFailure,
                   pictureStorage: problem?.title == MediaTransfer.storageUploadFailureTitle)
    }

    private enum RESTResult {
        case sent, refused
        /// The server failed on this one change: its job waits, other jobs go on.
        case failed
        /// Nothing else would get through either: the whole queue waits.
        case stop
    }

    /// What a look on the server for an earlier send of a note or follow-up found.
    private enum EarlierSend {
        case found, notFound
        /// No live answer for want of signal, 401, 408, 429, or only the copy saved on this phone.
        case unknown
        /// The server failed on this look (5xx), so nobody can say yet whether the change is there.
        case failed
        /// The server refused the read itself for good, for example 403 after a role change or 404
        /// because the job is gone. Sending the change would be refused the same way.
        case refused(Problem)

        @MainActor init(lookupError error: Error) {
            let failure = FieldOutbox.failure(error)
            if let problem = error as? Problem, failure == .refused { self = .refused(problem) }
            else if error is CancellationError || failure == .stopsEverything { self = .unknown }
            else { self = .failed }
        }
    }

    /// Acts on what the look for an earlier send found. Nil means nothing is there yet, so send it.
    private func settle(_ entry: OutboxEntry, after earlier: EarlierSend) -> RESTResult? {
        switch earlier {
        case .notFound:
            return nil
        case .found:
            // An earlier send reached the server; it is done.
            finish(entry.id)
            persist()
            return .sent
        case .unknown:
            // Keep it queued rather than risk sending it twice.
            return .stop
        case .failed:
            // The same, and other jobs' work still goes.
            return .failed
        case .refused(let problem):
            // Refuse only this change, with the server's words, so the changes behind it are sent.
            return refuse(entry, problem)
        }
    }

    /// Marks a change refused with the server's words. Later changes to the same job wait for review.
    /// A company detail keeps the server's words for its value, as the web shows them under the field.
    private func refuse(_ entry: OutboxEntry, _ problem: Problem) -> RESTResult {
        var fieldWords: String? = nil
        if case .organizationFact = entry.action { fieldWords = problem.message(for: "value") }
        reject(entry.id, reason: fieldWords ?? problem.errorDescription ?? "The server refused this change.")
        persist()
        return .refused
    }

    /// The server keeps a queued arrival estimate only when it is applied within five minutes of
    /// when it was captured (services/api OFFLINE_ETA_FRESHNESS_MS). REST replays follow the same rule.
    static let offlineETAFreshness: TimeInterval = 5 * 60

    /// The REST request a queued job step replays as: a stale estimate is dropped and the arrival
    /// keeps how it was recorded (on the spot, or by the geofence).
    static func replayRequest(for payload: OutboxEntry.ProgressPayload, capturedAt: Date, now: Date = Date()) -> FieldProgressRequest {
        switch payload.to {
        case "en_route":
            .enRoute(etaMinutes: abs(now.timeIntervalSince(capturedAt)) <= offlineETAFreshness ? payload.etaMinutes : nil)
        case "arrived":
            .arrived(method: payload.arrival.flatMap { FieldProgressRequest.ArrivalMethod(rawValue: $0.method) } ?? .manual)
        case "in_progress": .start
        case "dispatched": .dispatched
        default: .scheduled
        }
    }

    private func sendREST(_ entry: OutboxEntry, api: APIClient, current: @MainActor () -> Bool) async -> RESTResult {
        guard current() else { return .stop }
        do {
            switch entry.action {
            case .progress(let payload):
                let request = Self.replayRequest(for: payload, capturedAt: entry.createdAt)
                _ = try await api.progressFieldJob(payload.jobId, request: request)
            case .note(let payload):
                if entry.attempted == true {
                    let earlier = await noteExists(payload, entry: entry, api: api, current: current)
                    guard current() else { return .stop }
                    if entry.protectNoteRetry == true {
                        recordNoteCheck(entry.id, earlier)
                        return .failed
                    }
                    if let result = settle(entry, after: earlier) { return result }
                }
                guard markAttempted(entry.id) else { return .failed }
                let saved = try await api.addFieldNote(payload.jobId, body: payload.body)
                guard current() else { return .stop }
                if entry.protectNoteRetry == true, !entry.confirmsNote(saved) { return .failed }
            case .acknowledgeCheck(let payload):
                _ = try await api.acknowledgeFieldCheck(payload.jobId, checkKey: payload.checkKey)
            case .complete(let payload):
                let disposition = payload.unpaidDisposition.map {
                    FieldUnpaidDisposition(reasonCode: $0.reasonCode, reason: $0.reason, followUpNextAction: $0.followUpNextAction)
                }
                _ = try await api.completeFieldJob(payload.jobId, request: .init(unpaidDisposition: disposition))
            case .edit(let payload):
                _ = try await api.updateFieldJob(payload.jobId, request: payload.update)
            case .invoiceSignature(let payload):
                guard let png = signatureData(payload.clientAssetId) else {
                    reject(entry.id, reason: "The signature is no longer on this phone. Ask the customer to sign again.")
                    persist()
                    return .refused
                }
                let asset = try await MediaTransfer(api: api).upload(jobID: payload.jobId, clientAssetID: payload.clientAssetId,
                                                                     kind: "photo", mime: "image/png", originalFilename: "signature.png",
                                                                     data: png, tags: ["signature"])
                _ = try await api.authorizeFieldInvoice(payload.invoiceId, expectedLinesRevision: payload.expectedLinesRevision,
                                                        signature: .init(signerName: payload.signerName, signedAt: payload.signedAt,
                                                                         imageMediaId: asset.id))
            case .organizationFact(let payload):
                try await api.confirmOrganizationFact(payload.factKey, value: payload.value,
                                                      actorID: entry.actorId, organizationID: entry.organizationId)
            case .followUp(let payload):
                if entry.attempted == true {
                    let earlier = await followUpExists(payload, since: entry.lookupStart, actorID: entry.actorId, api: api)
                    guard current() else { return .stop }
                    if let result = settle(entry, after: earlier) { return result }
                }
                markAttempted(entry.id)
                guard let kind = FieldFollowUpRequest.Kind(rawValue: payload.kind) else {
                    reject(entry.id, reason: "This follow-up type is not supported.")
                    persist()
                    return .refused
                }
                _ = try await api.requestFieldFollowUp(payload.jobId, request: .init(kind: kind, reason: payload.reason,
                                                                                   nextAction: payload.nextAction))
            case .payment(let payload):
                guard let method = FieldPaymentMethod(rawValue: payload.method) else {
                    reject(entry.id, reason: "This payment method can't be recorded from the phone.")
                    persist()
                    return .refused
                }
                _ = try await api.recordFieldPayment(payload.invoiceId, request: .init(
                    amount: .init(amount: payload.amountCents, currency: "USD"), method: method, idempotencyKey: payload.idempotencyKey))
            }
            guard current() else { return .stop }
            landed(entry)
            return .sent
        } catch is CancellationError {
            return .stop
        } catch {
            guard current() else { return .stop }
            let failure = Self.failure(error)
            if entry.protectNoteRetry == true, entry.attempted != true,
               RetryKey<String>.isDefinite(error) || (error as? Problem)?.status == 429,
               let index = entries.firstIndex(where: { $0.id == entry.id }) {
                // A proven non-delivery may be retried normally.
                entries[index] = entry
                persist()
            }
            if let problem = error as? Problem, failure == .refused {
                let applied = problem.status == 409 ? await alreadyApplied(entry, api: api, current: current) : false
                guard current() else { return .stop }
                if applied {
                    landed(entry)
                    return .sent
                }
                return refuse(entry, problem)
            }
            // Try again later. A lost connection, 401, 408 and a rate limit stop everything; a 5xx,
            // picture storage or an answer this app can't read is about this change only.
            return failure == .stopsEverything ? .stop : .failed
        }
    }

    /// Keep a direct append out of the automatic drain, together with
    /// later changes for its job. Other jobs can still sync during a save.
    func whileComposingNote<T>(_ receipt: OutboxEntry, perform: @MainActor () async -> T) async -> T {
        composingNotes.insert(receipt.id)
        defer { composingNotes.remove(receipt.id) }
        return await perform()
    }

    /// Record the attempt on disk before the direct POST can leave the phone.
    func prepareNoteAppend(_ entry: OutboxEntry) -> Bool {
        guard case .note = entry.action, !Task.isCancelled,
              let queued = entries.first(where: { $0.id == entry.id }),
              queued.state == .pending, queued.attempted != true else { return false }
        return markAttempted(entry.id)
    }

    /// Marks a note or follow-up as about to be sent, keeping the start of its first such send.
    @discardableResult
    private func markAttempted(_ id: String) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        let before = entries[index]
        entries[index].attempted = true
        if entries[index].protectNoteRetry == true { entries[index].restOnly = true }
        if entries[index].attemptedSince == nil { entries[index].attemptedSince = Date() }
        if !persist(), before.protectNoteRetry == true {
            // The queue on disk must not show an unsent note after it was sent.
            entries[index] = before
            return false
        }
        return true
    }

    /// The server has this change. Money keeps counting on its invoice until that screen has read it
    /// back, also when the person discarded the payment while it was being recorded.
    private func landed(_ entry: OutboxEntry) {
        if case .payment(let payment) = entry.action, !recordedPayments.contains(where: { $0.idempotencyKey == payment.idempotencyKey }) {
            recordedPayments.append(payment)
            persistRecorded()
        }
        finish(entry.id, delivered: true)
        persist()
    }

    /// Clears a change the server has, or one the person discarded, with the ink it no longer needs.
    private func finish(_ id: String, delivered: Bool = false) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if delivered, case .edit = entries[index].action { deliveredEdit.send(entries[index]) }
        if case .invoiceSignature(let payload) = entries[index].action {
            try? FileManager.default.removeItem(at: signatureDirectory.appendingPathComponent("\(payload.clientAssetId).png"))
        }
        entries.remove(at: index)
    }

    /// Whether the job already has this follow-up from this person, made at or after `earliest`
    /// (`OutboxEntry.lookupStart`). Unknown when there is no live answer: a failed read, or one
    /// answered by the copy saved on this phone. Refused when the server refuses the read for good.
    private func followUpExists(_ payload: OutboxEntry.FollowUpPayload, since earliest: Date, actorID: String, api: APIClient) async -> EarlierSend {
        let records: [FieldFollowUpRecord]
        do { records = try await SavedCopies.$liveOnly.withValue(true, operation: { try await api.fieldFollowUps(payload.jobId) }) }
        catch { return EarlierSend(lookupError: error) }
        guard api.savedCopyDate("/v1/jobs/\(payload.jobId)/followups") == nil else { return .unknown }
        let found = records.contains { record in
            record.kind == payload.kind && record.reason == payload.reason && record.nextAction == payload.nextAction &&
                record.createdByUserId == actorID && (JobFiltering.date(record.createdAt).map { $0 >= earliest } ?? true)
        }
        return found ? .found : .notFound
    }

    /// Check just this receipt. A note author need not be a job editor,
    /// and reading a note must not send other work from the queue.
    func checkNoteDelivery(_ id: String, api: APIClient, canCheck: @MainActor () -> Bool) async {
        guard canCheck(), !Task.isCancelled, !syncing, !isComposingNote(id),
              let entry = entries.first(where: { $0.id == id }), entry.state == .pending,
              entry.checksNoteOnly, case .note(let payload) = entry.action else { return }
        let token = binding, generation = api.requestGeneration, origin = api.normalizedOrigin
        func current() -> Bool {
            binding == token && api.requestGeneration == generation && api.normalizedOrigin == origin &&
                !Task.isCancelled && canCheck()
        }
        let result = await noteExists(payload, entry: entry, api: api, current: current)
        guard current() else { return }
        recordNoteCheck(id, result)
        persist()
    }

    /// REST has no attempt ID. Another phone can create an identical row.
    /// A failed lookup is not a refusal of the original write, either.
    private func recordNoteCheck(_ id: String, _ result: EarlierSend) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .found: entries[index].matchingNoteSeen = true
        case .notFound: entries[index].matchingNoteSeen = false
        case .unknown, .failed, .refused: entries[index].matchingNoteSeen = nil
        }
    }

    /// Live evidence for manual checks. Only legacy entries infer delivery from a match.
    private func noteExists(_ payload: OutboxEntry.NotePayload, entry: OutboxEntry, api: APIClient,
                            current: @MainActor () -> Bool) async -> EarlierSend {
        let records: [JobNoteRecord]
        do {
            records = try await SavedCopies.$liveOnly.withValue(true) {
                try await api.fieldNotesForReconciliation(payload.jobId, isCurrent: current)
            }
        } catch { return EarlierSend(lookupError: error) }
        guard current(), api.savedCopyDate("/v1/jobs/\(payload.jobId)/notes") == nil else { return .unknown }
        let found = records.contains { record in
            return record.organizationId == entry.organizationId && record.jobId == payload.jobId &&
                record.body == payload.body && record.authorUserId == entry.actorId &&
                (JobFiltering.date(record.createdAt).map { $0 >= entry.lookupStart } ?? false)
        }
        return found ? .found : .notFound
    }

    func pendingFollowUps(for jobID: String) -> [OutboxEntry] {
        entries.filter { $0.jobID == jobID && { if case .followUp = $0.action { true } else { false } }($0) }
    }

    #if DEBUG
    func markRejectedForTesting(_ id: String, reason: String) { reject(id, reason: reason) }
    #endif

    /// A refused change holds every later change to the same job for review.
    private func reject(_ id: String, reason: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].state = .rejected(reason)
        let jobID = entries[index].jobID
        for later in entries.indices where later > index && entries[later].jobID == jobID && entries[later].state == .pending {
            entries[later].state = .held
        }
    }
}
