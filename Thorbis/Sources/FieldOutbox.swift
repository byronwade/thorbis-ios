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
        /// Records made on this phone (OutboxRecords.swift). The entry's id is the record's id.
        case newCustomer(NewCustomerPayload)
        case newProperty(NewPropertyPayload)
        case newContact(NewContactPayload)
        case newJob(NewJobPayload)
        case newEstimate(NewEstimatePayload)
        /// A visit's time and its tech. The time has no offline command (REST only).
        case schedule(SchedulePayload)
        case assign(AssignPayload)
        /// A customer's own details (`customers.update`), and a note about one (`customers.addNote`).
        case customerEdit(CustomerEditPayload)
        case customerNote(CustomerNotePayload)
        /// A draft goes to the customer: an estimate sent (`estimates.send`), an invoice issued. The
        /// invoice has no offline command (REST only).
        case sendEstimate(SendEstimatePayload)
        case issueInvoice(IssueInvoicePayload)
    }

    /// `jobs.progress` input (domains/jobs progressJobInputSchema, a strict object).
    struct ProgressPayload: Codable, Equatable {
        struct Arrival: Codable, Equatable { let method: String }
        struct Pause: Codable, Equatable {
            let reason: String
            let nextAction: String
            var ownerUserId: String? = nil
        }
        let jobId: String
        let to: String
        var arrival: Arrival? = nil
        var etaMinutes: Int? = nil
        var pause: Pause? = nil
        /// Set when work starts again after a pause the server has: it refuses the step when the job
        /// was started and paused again meanwhile. A pause that still waits here has none.
        var expectedPauseAuditId: String? = nil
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
    var action: Action
    var state: State = .pending
    /// Set when the command endpoint answered policy_superseded, or refused a whole batch: the
    /// change is resent through the REST route, which authorizes against current policy itself.
    var restOnly: Bool? = nil
    /// What the person saw when they made it, for Review ("Confirmed: Area cleaned up").
    var label: String? = nil
    /// Set before a send that may have reached the server without an answer; the next send of
    /// a follow-up, a note or a new record through REST then checks the server first, since those
    /// routes cannot dedupe on their own.
    var attempted: Bool? = nil
    /// When the first of those sends started. The check accepts only a note or follow-up made from
    /// then on (less `clockAllowance` for the phone's clock), so the same words saved minutes
    /// earlier are not taken for this one. Entries saved before this was kept have none.
    var attemptedSince: Date? = nil
    /// Set while the server keeps failing on this change (`OutboxRetry`). It still waits to send.
    var retry: OutboxRetry? = nil
    /// Set while a completion waits for its job's photos (`OutboxPhotoHold`).
    var photoHold: OutboxPhotoHold? = nil

    /// Why a change that still waits needs the person to know about it: the server has failed on it
    /// for long, or the job can't close without photos that have not uploaded.
    var stuckReason: String? {
        guard state == .pending else { return nil }
        if photoHold?.needsPhotos == true { return OutboxPhotoHold.reason }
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

    /// The record whose changes land in order (OF-06): the job, the customer for work on a customer,
    /// or the invoice for a payment on an invoice with no job. A new record is its own.
    var jobID: String { action.recordID ?? id }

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
        case .newCustomer: "customers.create"
        case .newJob: "jobs.create"
        case .newEstimate(let payload): payload.jobId == nil ? "estimates.create" : "jobs.createRelatedEstimate"
        case .assign: "jobs.assign"
        case .customerEdit: "customers.update"
        case .customerNote: "customers.addNote"
        case .sendEstimate: "estimates.send"
        // Follow-ups are never sent to /v1/commands (restOnly).
        case .invoiceSignature, .payment, .organizationFact, .followUp, .newProperty, .newContact, .schedule, .issueInvoice: nil
        }
    }

    var viaCommand: Bool { command != nil && restOnly != true }

    /// Payments, signatures and new records have no other copy once their sheet closes, so they must
    /// reach disk.
    var isDurableOnly: Bool {
        switch action {
        case .invoiceSignature, .payment: true
        default: creates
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
            case "in_progress": payload.expectedPauseAuditId == nil ? "Started work" : "Back to work"
            case "paused": "Paused the job"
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
        case .newCustomer(let payload): "New customer \(payload.name)"
        case .newProperty(let payload): "New property \(payload.location.address)"
        case .newContact(let payload): "New contact \(payload.contact.name)"
        case .newJob(let payload): "New job \(payload.title)"
        case .newEstimate(let payload): "New estimate \(payload.title)"
        case .schedule(let payload): payload.words
        case .assign(let payload): payload.userId == nil ? "Tech taken off the job" : label.map { "Tech: \($0)" } ?? "Tech for the job"
        case .customerEdit: "Customer details"
        case .customerNote: "Customer note"
        case .sendEstimate(let payload): "Send estimate \(payload.title)"
        case .issueInvoice: label.map { "Issue \($0)" } ?? "Issue the invoice"
        }
    }
}

extension OutboxEntry.ProgressPayload {
    /// The steps a tech takes on site, a pause and its end included. Sending a job back to the
    /// office's board is not one of them.
    init?(jobID: String, request: FieldProgressRequest) {
        switch request {
        case .enRoute(let eta): self.init(jobId: jobID, to: "en_route", etaMinutes: eta)
        case .arrived(let method): self.init(jobId: jobID, to: "arrived", arrival: .init(method: method.rawValue))
        case .start: self.init(jobId: jobID, to: "in_progress")
        case .pause(let reason, let nextAction, let ownerUserId):
            self.init(jobId: jobID, to: "paused", pause: .init(reason: reason, nextAction: nextAction, ownerUserId: ownerUserId))
        case .resume(let auditID): self.init(jobId: jobID, to: "in_progress", expectedPauseAuditId: auditID)
        case .scheduled, .dispatched: return nil
        }
    }
}

/// The server's per-command answer (packages/sync CommandOutcome).
struct OutboxOutcome: Decodable {
    let commandId: String
    let status: String
    let category: String?
    let detail: String?
    /// The id of the record the command made, when its result is a record.
    let recordID: String?

    private enum CodingKeys: String, CodingKey { case commandId, status, category, detail, result }
    /// An estimate made for a job comes back as its place on that job: `id` is the link's.
    private struct Made: Decodable { let id: String; let jobId: String?; let estimateId: String? }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        commandId = try fields.decode(String.self, forKey: .commandId)
        status = try fields.decode(String.self, forKey: .status)
        category = try fields.decodeIfPresent(String.self, forKey: .category)
        detail = try fields.decodeIfPresent(String.self, forKey: .detail)
        let made = try? fields.decode(Made.self, forKey: .result)
        recordID = made?.jobId == nil ? made?.id : made?.estimateId ?? made?.id
    }

    /// The server doesn't take this command from the queue: an older one has never heard of it
    /// (validateEnvelope, "unknown command jobs.create"). The change itself was not looked at, so it
    /// goes through the ordinary route instead.
    var isUnknownCommand: Bool {
        guard status == "rejected", category == "validation", let detail else { return false }
        return detail.hasPrefix("unknown command") || detail.contains("may not be queued offline")
    }

    /// The server's two answers for work made under another company or by another person than this
    /// sign-in has open (packages/sync SESSION_MISMATCH_DETAILS). They say nothing about the work.
    var isForAnotherSession: Bool {
        status == "rejected" && category == "authorization"
            && ["command was composed for a different organization", "command was composed by a different user than the session"].contains(detail)
    }
}

@MainActor
final class FieldOutbox: ObservableObject {
    @Published private(set) var entries: [OutboxEntry] = [] { didSet { readWaitingRecords() } }
    /// The records those changes make and change, for the lists and screens that show them.
    @Published private(set) var waitingRecords = WaitingRecords()
    /// An accepted job or edit becomes part of the record before the pending overlay goes away.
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
    /// When the last sync stopped with work still here: no answer, or too many requests. The app
    /// then checks the signal and tries again (App.swift).
    @Published private(set) var stoppedAt: Date?
    /// Payments this session recorded from the queue. They keep holding their amount on an
    /// invoice screen until that screen has reloaded and sees them, so the same money can't
    /// look collectable again in between.
    private(set) var recordedPayments: [OutboxEntry.PaymentPayload] = []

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

    /// Told what waits here each time it changes, so every read and list shows it (App.swift).
    var onWaitingRecords: ((WaitingRecords) -> Void)?
    /// Told when a record made here is on the server, before it leaves the queue: the id it had here
    /// and the id the server keeps it under, nearly always the same.
    var onRecordSent: ((_ id: String, _ sentAs: String) -> Void)?
    /// Records the server keeps under another id than this phone gave them, by the id they had here.
    private var sentAs: [String: String] = [:] { didSet { readWaitingRecords() } }
    private weak var media: PendingMediaStore?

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
        identity.map { queueFile(actorID: $0.actorID, organizationID: $0.organizationID) }
    }

    private func queueFile(actorID: String, organizationID: String) -> URL {
        let safe = "\(actorID)_\(organizationID)".filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directory.appendingPathComponent("\(safe).json")
    }

    /// Payments recorded from the queue, kept on disk so a restart offline still holds them
    /// against the older saved invoice copy.
    private var recordedFile: URL? { file?.deletingPathExtension().appendingPathExtension("recorded") }

    /// The other ids, kept on disk: a photo or a screen can still name a record by the old one.
    private var sentAsFile: URL? { file?.deletingPathExtension().appendingPathExtension("sent-as") }

    private func readWaitingRecords() {
        let next = WaitingRecords(entries, sentAs: sentAs, steps: learnedTransitions["scheduled"])
        guard next != waitingRecords else { return }
        waitingRecords = next
        media?.jobsNotSent = Set(next.jobs.map(\.id))
        onWaitingRecords?(next)
    }

    private func persistRecorded() {
        guard let recordedFile else { return }
        try? JSONEncoder().encode(recordedPayments)
            .write(to: recordedFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
            .compactMap { try? JSONDecoder().decode([OutboxEntry].self, from: $0) }
            .reduce(0) { $0 + $1.count }
    }

    /// Changes one person has waiting for one company, refused ones too, whether it is open or not.
    func unsentCount(actorID: String, organizationID: String) -> Int {
        if identity?.actorID == actorID, identity?.organizationID == organizationID { return entries.count }
        guard let data = try? Data(contentsOf: queueFile(actorID: actorID, organizationID: organizationID)) else { return 0 }
        return (try? JSONDecoder().decode([OutboxEntry].self, from: data))?.count ?? 0
    }

    /// Bound to the verified actor and workspace; another identity never sees these changes.
    func bind(actorID: String?, organizationID: String?) {
        guard let actorID, let organizationID else {
            binding = UUID(); activeDrain = nil; syncing = false; lastSyncSent = 0
            identity = nil
            entries = []
            sentAs = [:]
            recordedPayments = []
            return
        }
        guard identity?.actorID != actorID || identity?.organizationID != organizationID else { return }
        binding = UUID(); activeDrain = nil; syncing = false; lastSyncSent = 0
        identity = (actorID, organizationID)
        sentAs = sentAsFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        if let file, let data = try? Data(contentsOf: file) {
            if let saved = try? JSONDecoder().decode([OutboxEntry].self, from: data) {
                entries = saved
            } else {
                // A queue this build can't read is set aside before the next save writes over it,
                // so waiting work is never silently destroyed. The first copy is the one kept.
                entries = []
                let aside = file.appendingPathExtension("unreadable")
                if !data.isEmpty, !FileManager.default.fileExists(atPath: aside.path) {
                    try? data.write(to: aside, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
        } else {
            entries = []
        }
        recordedPayments = recordedFile.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([OutboxEntry.PaymentPayload].self, from: $0) } ?? []
    }

    /// Set up once, when the app starts, so it also holds when no screen is open (a Lock Screen
    /// step wakes the app in the background). OF-03: photos on this phone count in the sync line
    /// and hold their job's Complete, and `sendHeld` runs when a send of files, started by any
    /// screen, leaves a Complete free to go.
    func follow(_ media: PendingMediaStore, sendHeld: @escaping @MainActor () async -> Void) {
        self.media = media
        media.jobsNotSent = Set(waitingRecords.jobs.map(\.id))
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
        sentAs = [:]
        recordedPayments = []
        waitingPhotos = 0
        photosToSend = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    /// The person left the open company: its queue can never be sent, so it goes. Changes waiting
    /// for another company stay.
    func clearWorkspace() {
        let files = [file, recordedFile].compactMap { $0 }
        bind(actorID: nil, organizationID: nil)
        for file in files { try? FileManager.default.removeItem(at: file) }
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
    ///   server before sending again. A new record is treated the way a note is.
    /// - Parameter id: a new record's id, the key its form sends on every try (`NewRecordKey`), so an
    ///   online try and this one can only ever make one record. Everything else gets an id here.
    /// - Returns: the change as it waits, or nil when it could not be kept. An edit to something that
    ///   waits here itself goes into it (`OutboxEntry.taking`), and that change is what comes back.
    @discardableResult
    func enqueue(_ named: OutboxEntry.Action, policyVersion: Int, label: String? = nil, attemptedSince: Date? = nil, id: String? = nil) -> OutboxEntry? {
        guard let identity else { return nil }
        // An open screen can still name a record by the id it had before it was sent.
        var action = named.naming(sentAs)
        // The same form saved twice is one record.
        if let id, let existing = entries.first(where: { $0.id == id.lowercased() }) { return existing }
        if let changed = putInto(action, label: label) { return changed }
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
        // A time or tech still on its way is what the job will have by the time this one is sent.
        if case .schedule(var visit) = action, let before = waitingRecords.visits[visit.jobId]?.schedule {
            visit.expected = before.scheduledFor.map(FieldExpectedSchedule.at) ?? .unscheduled
            action = .schedule(visit)
        }
        if case .assign(var tech) = action, let before = waitingRecords.visits[tech.jobId]?.assign {
            tech.expected = before.userId.map(FieldExpectedAssignee.user) ?? .unassigned
            action = .assign(tech)
        }
        let isRecord = OutboxEntry.isRecord(action)
        var entry = OutboxEntry(id: id?.lowercased() ?? (isRecord ? TimeOrderedUUID.string() : UUID().uuidString.lowercased()),
                                deviceId: deviceID, actorId: identity.actorID,
                                organizationId: identity.organizationID, policyVersion: policyVersion,
                                createdAt: Date(), action: action)
        entry.label = label
        if isRecord, let attemptedSince {
            entry.restOnly = true
            entry.attempted = true
            entry.attemptedSince = attemptedSince
        }
        // Work on a record the server refused waits with it, so the review can say why.
        if entries.contains(where: { $0.creates && $0.state != .pending && entry.needs.contains($0.id) }) { entry.state = .held }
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
        let isNote = switch action { case .note, .customerNote: true; default: false }
        if isNote, let attemptedSince {
            entry.restOnly = true
            entry.attempted = true
            entry.attemptedSince = attemptedSince
        }
        entries.append(entry)
        // Money and ink only count as saved once they are on disk; the caller keeps its own copy otherwise.
        if !persist(), entry.isDurableOnly {
            entries.removeAll { $0.id == entry.id }
            return nil
        }
        return entry
    }

    /// Puts a change into the one it belongs to while that still waits here. Not while a sync runs:
    /// what is being sent right now would arrive without it.
    private func putInto(_ change: OutboxEntry.Action, label: String?) -> OutboxEntry? {
        guard !syncing, let index = entries.firstIndex(where: { $0.taking(in: change) != nil }),
              let next = entries[index].taking(in: change) else { return nil }
        let before = entries
        entries[index].action = next
        if let label { entries[index].label = label }
        // Correcting what the server refused is how the person answers it, so it is sent again.
        if entries[index].isRefused {
            entries[index].state = .pending
            releaseHeld()
        }
        guard persist() || !entries[index].isDurableOnly else {
            entries = before
            return nil
        }
        return entries[index]
    }

    /// The value of a company detail that is still waiting here to be sent; nil when none is.
    func waitingFact(_ factKey: String) -> String? {
        for entry in entries.reversed() where entry.state == .pending {
            if case .organizationFact(let fact) = entry.action, fact.factKey == factKey { return fact.value }
        }
        return nil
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

    /// The invoice's issue waits here and nobody has refused it, so what is taken for it can wait behind it.
    func waitsToIssue(invoiceID: String) -> Bool {
        pending.contains { if case .issueInvoice(let payload) = $0.action { payload.invoiceId == invoiceID } else { false } }
    }

    func waitingSignature(invoiceID: String) -> OutboxEntry.SignaturePayload? {
        pending.lazy.compactMap { if case .invoiceSignature(let payload) = $0.action, payload.invoiceId == invoiceID { payload } else { nil } }.last
    }

    /// Checklist items confirmed on this phone and not yet on the server.
    func waitingChecks(jobID id: String) -> Set<String> {
        let jobID = waitingRecords.current(id)
        return Set(pending.compactMap { if case .acknowledgeCheck(let check) = $0.action, check.jobId == jobID { check.checkKey } else { nil } })
    }

    func learn(_ job: JobRecord) {
        guard let allowed = job.allowedTransitions, learnedTransitions[job.status] != allowed else { return }
        learnedTransitions[job.status] = allowed
        defaults.set(learnedTransitions, forKey: "thorbis.learned-transitions")
    }

    /// Steps this phone may queue for a job whose last known status is `status`: what the server
    /// last allowed from there, or its rule when this phone has never read such a job.
    func offlineSteps(from status: String) -> [String] { learnedTransitions[status] ?? Self.steps[status] ?? [] }

    /// The server's rule for a job on site (domains/jobs workflow.ts JOB_TRANSITIONS).
    private static let steps = [
        "en_route": ["dispatched", "arrived", "in_progress", "completed", "canceled"],
        "arrived": ["en_route", "in_progress", "completed", "canceled"],
        "in_progress": ["paused", "completed", "canceled"],
        "paused": ["in_progress", "completed", "canceled"],
    ]

    /// Drops a refused change, with what only makes sense together with it; the job's held changes go
    /// back in the queue.
    func dismiss(_ entry: OutboxEntry) {
        let gone = [entry] + entries.goingWith(entry)
        for id in gone.map(\.id) { finish(id) }
        media?.discard(jobs: Set(gone.compactMap { if case .newJob = $0.action { $0.id } else { nil } }))
        releaseHeld()
        persist()
    }

    /// Sends a refused change again, with the job's held changes after it. One the server kept
    /// failing on is tried at the next sync, without its wait.
    func retry(_ entry: OutboxEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }), entries[index].state != .held else { return }
        entries[index].state = .pending
        entries[index].retry = nil
        releaseHeld()
        persist()
    }

    /// Puts back in the queue whatever no refused change stands in front of any more.
    private func releaseHeld() {
        let refused = Set(entries.filter(\.isRefused).map(\.jobID))
        var missing = Set(entries.filter { $0.creates && $0.isRefused }.map(\.id))
        // A record is always queued before the work on it, so one pass in order is enough.
        for index in entries.indices where entries[index].state == .held {
            if refused.contains(entries[index].jobID) || !entries[index].needs.isDisjoint(with: missing) {
                if entries[index].creates { missing.insert(entries[index].id) }
            } else {
                entries[index].state = .pending
            }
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
            // Always the server's own answer, never the copy kept for offline. A detail taken away
            // is left out of the profile, which is what an empty value asked for.
            guard let profile = try? await api.organizationProfile(requireFresh: true) else { return false }
            applied = (profile.value(payload.factKey) ?? "") == payload.value
        case .schedule(let payload):
            guard let job = try? await api.fieldJob(payload.jobId) else { return false }
            applied = JobFiltering.date(job.scheduledFor) == JobFiltering.date(payload.scheduledFor)
        case .assign(let payload):
            guard let job = try? await api.fieldJob(payload.jobId) else { return false }
            applied = job.assignedToUserId == payload.userId
        case .customerEdit(let payload):
            guard let saved = try? await api.fieldCustomer(payload.customerId, requireFresh: true) else { return false }
            applied = saved.applying(payload.update) == saved
        case .sendEstimate(let payload):
            // Also when the customer has answered it since.
            guard let estimate = try? await api.fieldEstimate(payload.estimateId, requireFresh: true) else { return false }
            applied = estimate.status != "draft" && estimate.currentRevisionNumber == payload.expectedRevisionNumber + 1
        case .issueInvoice(let payload):
            guard let invoice = try? await api.fieldInvoice(payload.invoiceId) else { return false }
            applied = invoice.issuedAt != nil && invoice.linesRevision == payload.expectedLinesRevision
        case .note, .followUp, .edit, .newCustomer, .newProperty, .newContact, .newJob, .newEstimate, .customerNote:
            return false
        }
        return applied && current()
    }

    /// The status this phone expects a job to have once its queued changes land.
    func pendingStatus(for id: String) -> String? {
        let jobID = waitingRecords.current(id)
        return pending.last { $0.jobID == jobID && $0.expectedStatus != nil }?.expectedStatus
    }

    /// The job with the words, time and tech this phone still holds, so a title typed without signal
    /// does not read as lost. A refused change is left out; it waits in Review.
    func applyingEdits(to job: JobRecord) -> JobRecord {
        guard job.organizationId == identity?.organizationID else { return job }
        return waitingRecords.showing(waitingRecords.base(for: job))
    }

    /// Refused and held edits can still be released from Review.
    func holdsEdit(of id: String) -> Bool {
        let jobID = waitingRecords.current(id)
        return entries.contains { if case .edit(let payload) = $0.action { payload.jobId == jobID } else { false } }
    }

    /// A new time, or a new tech, for this job is waiting to be sent.
    func holdsVisit(of id: String) -> Bool {
        let jobID = waitingRecords.current(id)
        return pending.contains { entry in
            switch entry.action {
            case .schedule, .assign: entry.jobID == jobID
            default: false
            }
        }
    }

    /// Why a saved completion is still here, when it waits for this job's photos.
    func completionHold(for id: String) -> String? {
        let jobID = waitingRecords.current(id)
        guard let count = photosToSend[jobID], pendingStatus(for: jobID) == "completed" else { return nil }
        return Self.photoHoldWords(count)
    }

    nonisolated static func photoHoldWords(_ count: Int) -> String {
        count == 1 ? String(localized: "Waiting for 1 photo to send") : String(localized: "Waiting for \(count) photos to send")
    }

    func pendingNotes(for id: String) -> [OutboxEntry] {
        let jobID = waitingRecords.current(id)
        return entries.filter { $0.jobID == jobID && { if case .note = $0.action { true } else { false } }($0) }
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
        let waitedForTheirJob = media.jobsNotSent
        await drain(api: api, useCommandEndpoint: useCommandEndpoint, askNow: askNow, canSend: canSend)
        // Photos of a job this pass made could only go now, and what waits for them after that.
        guard waitedForTheirJob.contains(where: { id in
            !media.jobsNotSent.contains(id) && media.items.contains { $0.jobID == waitingRecords.current(id) }
        }) else { return }
        await media.drain(api: api, canUpload: canUpload, storageSession: storageSession)
        notePendingMedia(media.items, setAside: media.setAside)
        guard !pending.isEmpty else { return }
        let sent = lastSyncSent
        lastSyncSent = 0
        await drain(api: api, useCommandEndpoint: useCommandEndpoint, askNow: askNow, canSend: canSend)
        lastSyncSent += sent
    }

    /// Sends queued changes oldest first, in order (OF-06). Runs of offline commands go to the
    /// command endpoint when the workspace has it; signatures, payments and everything on a
    /// workspace without it go through the same REST routes the app uses online.
    ///
    /// Each job keeps its own order. A change the server fails on holds back only the later changes
    /// to its own job, and the other jobs' work, cash included, still goes (`OutboxSendFailure`).
    /// A record made on this phone goes before everything that names it: a job waits for its new
    /// customer, and work on a new job for that job. They never share a batch, because an older
    /// server gives the record an id of its own, and what follows must name that one.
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
        stoppedAt = nil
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
            let notMade = waitingRecords.ids
            return pending.filter { entry in
                if staysForPhotos.contains(entry.id), waitsOnPhotos(entry) { held.insert(entry.jobID) }
                return !held.contains(entry.jobID) && entry.needs.isDisjoint(with: notMade)
            }
        }
        // Set once the server failed on a batch: it does not say which change it failed on, so the
        // rest go one at a time. The command ids stay the same, so what it did apply is not repeated.
        var oneAtATime = false
        func noteStopped() { if current() { stoppedAt = clock() } }
        sending: while current(), let first = queue.first {
            var personAsked = retryNow
            if case .complete = first.action, askNow.contains(first.jobID) { personAsked = true }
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
                    noteStopped()
                    break sending
                }
            } else {
                let result = await WaitingRecords.$serverOnly.withValue(true, operation: { await sendREST(first, api: api, current: current) })
                switch result {
                case .sent: sent += 1
                case .refused: continue
                case .failed:
                    noteFailure(first.id)
                    heldJobs.insert(first.jobID)
                case .stop:
                    noteStopped()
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
                case .newCustomer(let payload): try payload.encode(to: encoder)
                case .newJob(let payload): try payload.encode(to: encoder)
                case .newEstimate(let payload): try payload.encodeCommand(to: encoder)
                case .assign(let payload):
                    try payload.request.encode(to: encoder)
                    var fields = encoder.container(keyedBy: Target.self)
                    try fields.encode(payload.jobId, forKey: .jobId)
                case .customerEdit(let payload):
                    try payload.update.encode(to: encoder)
                    var fields = encoder.container(keyedBy: Target.self)
                    try fields.encode(payload.customerId, forKey: .customerId)
                    try fields.encodeIfPresent(payload.expected, forKey: .expected)
                case .customerNote(let payload): try payload.encode(to: encoder)
                case .sendEstimate(let payload): try payload.encodeCommand(to: encoder)
                // Never batched: `command` is nil.
                case .invoiceSignature, .payment, .organizationFact, .followUp, .newProperty, .newContact, .schedule, .issueInvoice: break
                }
            }
            private enum Target: String, CodingKey { case jobId, customerId, expected }
        }
        struct Batch: Encodable { let commands: [Envelope] }
        struct Result: Decodable { let outcomes: [OutboxOutcome] }
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let envelopes = batch.compactMap { entry in
            entry.command.map {
                Envelope(commandId: entry.id, deviceId: entry.deviceId, actorId: entry.actorId, organizationId: entry.organizationId,
                         policyVersion: entry.policyVersion, command: $0, clientCreatedAt: stamp.string(from: entry.createdAt),
                         payload: AnyPayload(action: entry.action))
            }
        }
        var sent = 0
        // The answer can get lost on the way back. The command id covers a repeat of the command, but
        // not a later try through the ordinary route on a server that doesn't know that id there.
        for entry in batch where entry.creates { markAttempted(entry.id) }
        do {
            guard current() else { return .stop }
            let result: Result = try await api.send("POST", "/v1/commands", body: Batch(commands: envelopes))
            guard current() else { return .stop }
            if result.outcomes.contains(where: \.isForAnotherSession) {
                // This sign-in has another company open. Nothing was judged, so all of it stays, and
                // the next sync sends it once this company is open again.
                _ = await api.reopenOrganization()
                return .stop
            }
            let outcomes = Dictionary(result.outcomes.map { ($0.commandId, $0) }, uniquingKeysWith: { first, _ in first })
            var waiting: [OutboxEntry] = [], waitingJobs = Set<String>()
            func keep(_ entry: OutboxEntry) { waiting.append(entry); waitingJobs.insert(entry.jobID) }
            for entry in batch {
                guard current() else { return .stop }
                guard let outcome = outcomes[entry.id] else { keep(entry); continue }
                if outcome.status == "applied" || outcome.status == "duplicate" {
                    // A record whose new id didn't come back is looked for before anything names it.
                    if entry.creates, outcome.recordID == nil {
                        sendThroughREST(entry.id)
                        continue
                    }
                    landed(entry, as: outcome.recordID)
                    sent += 1
                } else if outcome.category == "policy_superseded" || outcome.isUnknownCommand {
                    noneMade(entry)
                    sendThroughREST(entry.id)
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
                        noneMade(entry)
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
                entries[index].restOnly = true
                // An earlier batch holding this note may have reached the server before its answer
                // was lost. The note route cannot spot a repeat, so it looks for the note first.
                let isNote = switch entries[index].action { case .note, .customerNote: true; default: false }
                if isNote {
                    entries[index].attempted = true
                    if entries[index].attemptedSince == nil { entries[index].attemptedSince = entries[index].createdAt }
                }
                // A new record keeps what was known of it before this batch.
                noneMade(entry)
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

    private func sendThroughREST(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].restOnly = true
        persist()
    }

    /// The server said this send of a new record made nothing. What was known before it (`entry` as it
    /// was read from the queue) still counts. A send with no answer is never taken for one that did
    /// not arrive: a second customer is worse than one more look.
    private func noneMade(_ entry: OutboxEntry) {
        guard entry.creates, entry.attempted != true, let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].attempted = nil
        entries[index].attemptedSince = nil
        persist()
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
        /// With the id the server keeps it under, for a new record, and what the form said after the
        /// try that saved it.
        case found(String?, correction: OutboxEntry.Action? = nil)
        case notFound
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
        case .found(let id, let correction):
            // An earlier send reached the server; it is done.
            landed(entry, as: id, correction: correction)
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
        case "in_progress": payload.expectedPauseAuditId.map { .resume(expectedPauseAuditId: $0) } ?? .start
        case "paused": .pause(reason: payload.pause?.reason ?? "", nextAction: payload.pause?.nextAction ?? "", ownerUserId: payload.pause?.ownerUserId)
        case "dispatched": .dispatched
        default: .scheduled
        }
    }

    private func sendREST(_ entry: OutboxEntry, api: APIClient, current: @MainActor () -> Bool) async -> RESTResult {
        guard current() else { return .stop }
        // The id the server keeps a new record under.
        var made: String?
        do {
            switch entry.action {
            case .newCustomer, .newProperty, .newContact, .newJob, .newEstimate:
                // A try that got no answer may have made the record. Look for it first, so a server
                // that doesn't know this phone's ids never makes a second one.
                if entry.attempted == true {
                    let earlier = await recordExists(entry, api: api)
                    guard current() else { return .stop }
                    if let result = settle(entry, after: earlier) { return result }
                }
                markAttempted(entry.id)
                made = try await makeRecord(entry, api: api)
            case .schedule(let payload):
                _ = try await api.scheduleFieldJob(payload.jobId, request: payload.request)
            case .assign(let payload):
                _ = try await api.assignFieldJob(payload.jobId, request: payload.request)
            case .customerEdit(let payload):
                _ = try await api.saveCustomerEdit(payload.customerId, request: payload.update, expected: payload.expected)
            // The server knows a repeat of either by the revision it names.
            case .sendEstimate(let payload):
                _ = try await api.sendFieldEstimate(payload.estimateId, expectedRevisionNumber: payload.expectedRevisionNumber,
                                                    expectedUpdatedAt: payload.expectedUpdatedAt)
            case .issueInvoice(let payload):
                _ = try await api.issueFieldInvoice(payload.invoiceId, expectedLinesRevision: payload.expectedLinesRevision)
            case .customerNote(let payload):
                if entry.attempted == true {
                    let earlier = await customerNoteExists(payload, since: entry.lookupStart, actorID: entry.actorId, api: api)
                    guard current() else { return .stop }
                    if let result = settle(entry, after: earlier) { return result }
                }
                markAttempted(entry.id)
                _ = try await api.addCustomerNote(payload.customerId, body: payload.body)
            case .progress(let payload):
                let request = Self.replayRequest(for: payload, capturedAt: entry.createdAt)
                _ = try await api.progressFieldJob(payload.jobId, request: request)
            case .note(let payload):
                // A send that timed out may still have reached the server. Before sending the same
                // note again, look for it there, so it is never posted twice.
                if entry.attempted == true {
                    let earlier = await noteExists(payload, since: entry.lookupStart, actorID: entry.actorId, api: api)
                    guard current() else { return .stop }
                    if let result = settle(entry, after: earlier) { return result }
                }
                markAttempted(entry.id)
                _ = try await api.addFieldNote(payload.jobId, body: payload.body)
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
            landed(entry, as: made)
            return .sent
        } catch is CancellationError {
            return .stop
        } catch {
            guard current() else { return .stop }
            let failure = Self.failure(error)
            if failure == .refused { noneMade(entry) }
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

    /// Sends a new record through the route its form uses, with its id as the key, and gives back the
    /// id the server keeps it under.
    private func makeRecord(_ entry: OutboxEntry, api: APIClient) async throws -> String? {
        switch entry.action {
        case .newCustomer(let payload): try await api.createCustomer(payload, key: entry.id).id
        case .newProperty(let payload): try await api.createFieldLocation(payload.customerId, request: payload.location).id
        case .newContact(let payload): try await api.createFieldContact(payload.customerId, request: payload.contact).id
        case .newJob(let payload): try await api.createFieldJob(payload.request, key: entry.id).id
        // The server puts it on its job in the same step.
        case .newEstimate(let payload): try await api.createFieldEstimate(payload.request, key: entry.id).id
        default: nil
        }
    }

    /// Whether an earlier try already made this record: under the id this phone gave it, or, on a
    /// server that gives its own, one that says the same and was made since that try.
    private func recordExists(_ entry: OutboxEntry, api: APIClient) async -> EarlierSend {
        func underThisID<Record: Sendable>(_ read: () async throws -> Record) async throws -> Record? {
            do { return try await read() } catch let problem as Problem where problem.status == 404 { return nil }
        }
        let since = entry.lookupStart
        func isNew(_ createdAt: String) -> Bool { JobFiltering.date(createdAt).map { $0 >= since } ?? true }
        do {
            let found: String?
            switch entry.action {
            case .newCustomer(let payload):
                if let saved = try await underThisID({ try await api.fieldCustomer(entry.id, requireFresh: true) }) {
                    return .found(saved.id, correction: payload.correction(of: saved).map { .customerEdit(CustomerEditPayload(customerId: saved.id, update: $0)) })
                }
                found = try await api.customersMade(since: since).first { isNew($0.createdAt) && payload.matches($0) }?.id
            case .newJob(let payload):
                if let saved = try await underThisID({ try await api.fieldJob(entry.id, requireFresh: true) }) {
                    guard payload.request.isFor(saved.customerId) else {
                        return .refused(Problem(title: "Conflict", status: 409, detail: Self.otherCustomerWords, wordsAreOurs: true))
                    }
                    return .found(saved.id, correction: payload.correction(of: saved).map { .edit($0) })
                }
                found = try await api.jobsMade(for: payload.customerId, since: since).first { isNew($0.createdAt) && payload.request.matches($0) }?.id
            case .newEstimate(let payload):
                // The server names a job's estimate itself, so there is nothing under this id.
                if payload.jobId == nil, let saved = try await underThisID({ try await api.fieldEstimate(entry.id, requireFresh: true) }) {
                    guard !payload.changed(since: saved) else {
                        return .refused(Problem(title: "Conflict", status: 409, detail: Self.earlierEstimateWords, wordsAreOurs: true))
                    }
                    return .found(saved.id)
                }
                found = try await api.estimatesMade(for: payload, since: since)
                    .first { isNew($0.createdAt) && $0.createdByUserId.lowercased() == entry.actorId.lowercased() && payload.matches($0) }?.id
            case .newProperty(let payload):
                found = try await api.allLocationsForRecovery(payload.customerId, currentAuthority: { true })
                    .last { isNew($0.createdAt) && payload.matches($0) }?.id
            case .newContact(let payload):
                found = try await api.allContactsForRecovery(payload.customerId, currentAuthority: { true })
                    .last { isNew($0.createdAt) && payload.matches($0) }?.id
            default:
                return .notFound
            }
            return found.map { .found($0) } ?? .notFound
        } catch { return EarlierSend(lookupError: error) }
    }

    /// The person changed the customer between two tries of one form, and the first one was saved.
    static let otherCustomerWords = "Your first try was saved as a job for another customer. Open that job to change it, then discard this one and book it again."

    /// The same for an estimate whose lines or name were changed in between.
    static let earlierEstimateWords = "Your first try was saved without your last changes. Make them on that estimate, then discard this one."

    /// Marks a note, follow-up or new record as about to be sent, keeping the start of its first such send.
    private func markAttempted(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].attempted = true
        if entries[index].attemptedSince == nil { entries[index].attemptedSince = Date() }
        persist()
    }

    /// The server has this change. Money keeps counting on its invoice until that screen has read it
    /// back, also when the person discarded the payment while it was being recorded.
    ///
    /// A new record may be kept under another id by a server that doesn't take this phone's. Everything
    /// still waiting that names it then names the new one, its photos too, and open screens are followed
    /// by `WaitingRecords.sentAs`.
    /// - Parameter correction: what is left to say about a record an earlier try had saved. It takes
    ///   the record's place in the queue.
    private func landed(_ entry: OutboxEntry, as recordID: String? = nil, correction: OutboxEntry.Action? = nil) {
        if entry.creates, let id = recordID?.lowercased() {
            onRecordSent?(entry.id, id)
            if id != entry.id {
                sentAs[entry.id] = id
                // Ids sort by when they were made, so the oldest go first.
                if sentAs.count > 200 { sentAs = sentAs.filter { sentAs.keys.sorted().suffix(200).contains($0.key) } }
                if let sentAsFile {
                    try? JSONEncoder().encode(sentAs).write(to: sentAsFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
                for index in entries.indices where entries[index].id != entry.id { entries[index].action = entries[index].action.naming([entry.id: id]) }
                media?.move(jobID: entry.id, to: id)
            }
        }
        if case .payment(let payment) = entry.action, !recordedPayments.contains(where: { $0.idempotencyKey == payment.idempotencyKey }) {
            recordedPayments.append(payment)
            persistRecorded()
        }
        let place = entries.firstIndex { $0.id == entry.id }
        finish(entry.id, delivered: true)
        if let correction, let place {
            entries.insert(OutboxEntry(id: UUID().uuidString.lowercased(), deviceId: entry.deviceId, actorId: entry.actorId, organizationId: entry.organizationId,
                                       policyVersion: entry.policyVersion, createdAt: entry.createdAt, action: correction), at: place)
        }
        persist()
    }

    /// Clears a change the server has, or one the person discarded, with the ink it no longer needs.
    private func finish(_ id: String, delivered: Bool = false) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if delivered {
            switch entries[index].action {
            case .newJob, .edit: deliveredEdit.send(entries[index])
            default: break
            }
        }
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
        return found ? .found(nil) : .notFound
    }

    /// Whether the job already has this note from this person, written at or after `earliest`
    /// (`OutboxEntry.lookupStart`). Unknown when there is no live answer. Refused when the server
    /// refuses the read for good.
    private func noteExists(_ payload: OutboxEntry.NotePayload, since earliest: Date, actorID: String, api: APIClient) async -> EarlierSend {
        let records: [JobNoteRecord]
        do { records = try await SavedCopies.$liveOnly.withValue(true, operation: { try await api.fieldNotes(payload.jobId) }) }
        catch { return EarlierSend(lookupError: error) }
        guard api.savedCopyDate("/v1/jobs/\(payload.jobId)/notes") == nil else { return .unknown }
        let found = records.contains { record in
            record.body == payload.body && record.authorUserId == actorID &&
                (JobFiltering.date(record.createdAt).map { $0 >= earliest } ?? true)
        }
        return found ? .found(nil) : .notFound
    }

    /// Whether the customer already has this note from this person, written at or after `earliest`.
    private func customerNoteExists(_ payload: CustomerNotePayload, since earliest: Date, actorID: String, api: APIClient) async -> EarlierSend {
        let records: [CustomerNoteRecord]
        do { records = try await SavedCopies.$liveOnly.withValue(true, operation: { try await api.customerNotes(payload.customerId) }) }
        catch { return EarlierSend(lookupError: error) }
        guard api.savedCopyDate("/v1/customers/\(payload.customerId)/notes") == nil else { return .unknown }
        let found = records.contains { record in
            record.body == payload.body && record.authorUserId == actorID && (JobFiltering.date(record.createdAt).map { $0 >= earliest } ?? true)
        }
        return found ? .found(nil) : .notFound
    }

    func pendingFollowUps(for id: String) -> [OutboxEntry] {
        let jobID = waitingRecords.current(id)
        return entries.filter { $0.jobID == jobID && { if case .followUp = $0.action { true } else { false } }($0) }
    }

    #if DEBUG
    func markRejectedForTesting(_ id: String, reason: String) { reject(id, reason: reason) }
    #endif

    /// A refused change holds every later change to the same job for review. A refused record also
    /// holds everything made for it: its jobs, and the work on those.
    private func reject(_ id: String, reason: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].state = .rejected(reason)
        let jobID = entries[index].jobID
        var missing: Set<String> = entries[index].creates ? [id] : []
        for later in entries.indices where later > index && entries[later].state == .pending
            && (entries[later].jobID == jobID || !entries[later].needs.isDisjoint(with: missing)) {
            entries[later].state = .held
            if entries[later].creates { missing.insert(entries[later].id) }
        }
    }
}
