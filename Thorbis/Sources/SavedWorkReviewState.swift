import Foundation

/// A presentation lease, not a new authorization or persistence owner.
@MainActor
struct SavedWorkScope: Identifiable, Equatable {
    let id: UUID
    let actorID: String
    let organizationID: String
    let normalizedOrigin: String
    let sessionGeneration: UUID
    let requestGeneration: UUID
    let mediaContext: PendingMediaStore.CaptureContext
    let outboxContext: FieldOutbox.CaptureContext

    static func capture(session: SessionController, api: APIClient, media: PendingMediaStore, outbox: FieldOutbox) -> SavedWorkScope? {
        guard session.can("job.view", feature: "jobs"), let actor = session.user?.id,
              let organization = session.activeOrganization?.id, let origin = api.normalizedOrigin,
              let context = media.captureContext(matching: .init(actorID: actor, organizationID: organization, origin: origin)),
              let commands = outbox.captureContext(matchingActorID: actor, organizationID: organization) else { return nil }
        return .init(id: UUID(), actorID: actor, organizationID: organization, normalizedOrigin: origin,
                     sessionGeneration: session.generation, requestGeneration: api.requestGeneration, mediaContext: context, outboxContext: commands)
    }

    func isCurrent(session: SessionController, api: APIClient, media: PendingMediaStore, outbox: FieldOutbox) -> Bool {
        session.can("job.view", feature: "jobs") && session.user?.id == actorID && session.activeOrganization?.id == organizationID &&
        session.generation == sessionGeneration && api.requestGeneration == requestGeneration && api.normalizedOrigin == normalizedOrigin &&
        media.captureContext(matching: .init(actorID: actorID, organizationID: organizationID, origin: normalizedOrigin)) == mediaContext &&
        outbox.captureContext(matchingActorID: actorID, organizationID: organizationID) == outboxContext
    }

    func canEdit(session: SessionController, api: APIClient, media: PendingMediaStore, outbox: FieldOutbox) -> Bool {
        isCurrent(session: session, api: api, media: media, outbox: outbox) && session.can("job.edit", feature: "jobs")
    }

    /// The confirmation retains an ID only; the current refused or stuck row is fetched again.
    @discardableResult
    func discardCommand(_ id: String, session: SessionController, api: APIClient, media: PendingMediaStore, outbox: FieldOutbox) -> Bool {
        guard let entry = reviewableCommand(id, session: session, api: api, media: media, outbox: outbox) else { return false }
        outbox.dismiss(entry)
        return true
    }

    @discardableResult
    func retryCommand(_ id: String, session: SessionController, api: APIClient, media: PendingMediaStore, outbox: FieldOutbox) -> Bool {
        guard let entry = reviewableCommand(id, session: session, api: api, media: media, outbox: outbox) else { return false }
        outbox.retry(entry)
        return true
    }

    /// A change the person can act on: one the server refused, or one that has not gone through for
    /// long (`OutboxEntry.stuckReason`). Anything else is still sending by itself.
    private func reviewableCommand(_ id: String, session: SessionController, api: APIClient, media: PendingMediaStore, outbox: FieldOutbox) -> OutboxEntry? {
        guard canEdit(session: session, api: api, media: media, outbox: outbox),
              let entry = outbox.entries.first(where: { $0.id == id && $0.actorId == actorID && $0.organizationId == organizationID })
        else { return nil }
        if case .rejected = entry.state { return entry }
        return entry.stuckReason == nil ? nil : entry
    }
}

enum SavedWorkRowState: Equatable {
    case waitingToSync, waitingToUpload, uploading, held, needsChecking
    /// A completion that waits for this many of its job's photos.
    case waitingForPhotos(Int)
    case rejected(String), needsAttention(String)
    /// Still sending by itself, but it has not gone through for long; the reason says what holds it.
    case stuck(String)

    var needsReview: Bool {
        switch self {
        case .rejected, .held, .needsChecking, .needsAttention, .stuck: true
        default: false
        }
    }
    var isRefused: Bool {
        if case .rejected = self { return true }
        return false
    }
    /// The person can send it again now, or discard it.
    var canRecover: Bool {
        switch self {
        case .rejected, .stuck: true
        default: false
        }
    }
    var title: String {
        switch self {
        case .waitingToSync, .waitingForPhotos: String(localized: "Waiting to sync")
        case .waitingToUpload: String(localized: "Waiting to upload")
        case .uploading: String(localized: "Uploading")
        case .held: String(localized: "On hold")
        case .needsChecking: String(localized: "Needs checking")
        case .rejected, .needsAttention: String(localized: "Needs attention")
        case .stuck: String(localized: "Not sent yet")
        }
    }
    var reason: String? {
        switch self {
        case .rejected(let reason), .needsAttention(let reason), .stuck(let reason): reason
        case .held: String(localized: "Waiting on an earlier refused change to this job.")
        case .needsChecking: String(localized: "This file will be checked before upload.")
        case .waitingForPhotos(let count): FieldOutbox.photoHoldWords(count)
        default: nil
        }
    }
}

struct SavedWorkRow: Identifiable, Equatable {
    let id: String
    let originalID: String
    let title: String
    let date: Date
    let state: SavedWorkRowState
    let isMedia: Bool
    let symbol: String
    /// Why it waits, when that is another change: "Waiting for New customer Daniele Marlowe".
    var waitsFor: String? = nil

    var reason: String? { waitsFor ?? state.reason }
}
struct SavedWorkGroup: Identifiable, Equatable {
    /// What the rows are about, which decides where the group's link goes.
    enum Kind: Equatable { case job, customer, company }

    var id: String { jobID }
    /// The job's id, or the customer's.
    let jobID: String
    var kind = Kind.job
    let title: String
    let shortReference: String
    let rows: [SavedWorkRow]
}

/// Metadata only. No note bodies, file bytes or global-warning text enter the projection.
struct SavedWorkSnapshot: Equatable {
    let groups: [SavedWorkGroup]
    let totalCount: Int
    let attentionCount: Int
    let pendingCount: Int
    let isSending: Bool
    let hasListingWarning: Bool
    var hasPendingWork: Bool { totalCount > 0 || isSending || hasListingWarning }

    /// The one sync line, naming what waits: "New customer Daniele Marlowe and 2 more".
    func line(offline: Bool) -> String {
        if hasListingWarning { return String(localized: "Saved work needs checking") }
        let rows = groups.flatMap(\.rows)
        if let refused = Self.names(rows.filter(\.state.needsReview)) { return String(localized: "Needs attention: \(refused)") }
        guard let names = Self.names(rows) else {
            return offline ? String(localized: "Offline — changes save on this phone") : String(localized: "Back online — syncing changes…")
        }
        if offline { return String(localized: "Offline — saved here: \(names)") }
        return isSending ? String(localized: "Back online — sending \(names)") : String(localized: "Waiting to send: \(names)")
    }

    /// The oldest one by name and how many more there are. A long job title is cut, not the count.
    private static func names(_ rows: [SavedWorkRow]) -> String? {
        guard let first = rows.min(by: { $0.date < $1.date }) else { return nil }
        let title = first.title.count > 48 ? first.title.prefix(47).trimmingCharacters(in: .whitespaces) + "…" : first.title
        return rows.count == 1 ? title : String(localized: "\(title) and \(rows.count - 1) more")
    }

    @MainActor
    static func make(scope: SavedWorkScope, entries: [OutboxEntry], media: [PendingMedia], mediaErrors: [String: String], unverifiedMediaIDs: Set<String>, uploadingMediaID: String?, commandsSyncing: Bool, jobs: [Job], customers: [Customer] = [], listingWarning: String?, photosToSend: [String: Int] = [:]) -> SavedWorkSnapshot {
        var rowsByJob: [String: [SavedWorkRow]] = [:]
        let entries = entries.filter { $0.actorId == scope.actorID && $0.organizationId == scope.organizationID }
        // The customer's name, as it is typed here or as the list has it.
        let customerNames = Dictionary(customers.map { ($0.id, $0.name) } + entries.compactMap { entry in
            if case .newCustomer(let customer) = entry.action { (entry.id, customer.name) } else { nil }
        }, uniquingKeysWith: { _, typed in typed })
        // An estimate and an invoice are listed with the job they are for, or with their customer.
        func group(_ entry: OutboxEntry) -> String {
            switch entry.action {
            case .newEstimate(let estimate): estimate.jobId ?? estimate.customerId
            case .sendEstimate(let estimate): estimate.jobId ?? estimate.customerId ?? entry.jobID
            case .issueInvoice(let invoice): invoice.jobId ?? invoice.customerId ?? entry.jobID
            default: entry.jobID
            }
        }
        let customerWork = Set(entries.filter(\.isAboutACustomer).map(group))
        let newJobs = Dictionary(entries.compactMap { entry in
            if case .newJob(let job) = entry.action { (entry.id, job.title) } else { nil }
        }, uniquingKeysWith: { _, typed in typed })
        for entry in entries {
            // A completion says which photos it waits for.
            var photos: Int?
            if case .complete = entry.action { photos = photosToSend[entry.jobID] }
            let state: SavedWorkRowState = switch entry.state {
            case .pending: entry.stuckReason.map(SavedWorkRowState.stuck) ?? photos.map(SavedWorkRowState.waitingForPhotos) ?? .waitingToSync
            case .rejected(let reason): .rejected(reason)
            case .held: .held
            }
            let symbol: String = switch entry.action {
            case .note: "note.text"
            case .followUp: "bell"
            case .edit: "pencil"
            case .progress: "arrow.triangle.2.circlepath"
            case .acknowledgeCheck: "checklist"
            case .complete: "checkmark.circle"
            case .invoiceSignature: "signature"
            case .payment: "dollarsign.circle"
            case .organizationFact: "building.2"
            case .newCustomer, .customerEdit: "person"
            case .newContact: "person.crop.circle"
            case .newProperty: "house"
            case .newJob: "briefcase"
            case .newEstimate, .issueInvoice: "doc.text"
            case .sendEstimate: "paperplane"
            case .schedule: "calendar"
            case .assign: "person.badge.plus"
            case .customerNote: "note.text"
            }
            rowsByJob[group(entry), default: []].append(.init(id: "command:\(entry.id)", originalID: entry.id,
                title: entry.summary, date: entry.createdAt, state: state, isMedia: false, symbol: symbol,
                waitsFor: entries.inFront(of: entry).map { String(localized: "Waiting for \($0.summary), which was not accepted.") }))
        }
        for item in media {
            let state: SavedWorkRowState
            if uploadingMediaID == item.id { state = .uploading }
            else if let error = mediaErrors[item.id] { state = .needsAttention(error) }
            else if unverifiedMediaIDs.contains(item.id) { state = .needsChecking }
            else { state = .waitingToUpload }
            rowsByJob[item.jobID, default: []].append(.init(id: "media:\(item.id)", originalID: item.id,
                title: item.title, date: item.capturedAt, state: state, isMedia: true,
                symbol: item.kind == "document" ? "doc" : "photo"))
        }
        let groups = rowsByJob.map { jobID, rows -> SavedWorkGroup in
            // Company details typed offline share one group; they belong to no job.
            if jobID == OutboxEntry.organizationRecord {
                return .init(jobID: jobID, kind: .company, title: String(localized: "Company details"), shortReference: String(localized: "Company"),
                             rows: rows.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date })
            }
            if customerWork.contains(jobID) {
                return .init(jobID: jobID, kind: .customer, title: customerNames[jobID] ?? String(localized: "Customer"),
                             shortReference: String(localized: "Customer"),
                             rows: rows.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date })
            }
            let title = (newJobs[jobID] ?? jobs.first(where: { $0.id == jobID })?.title)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(jobID: jobID, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Job"),
                         shortReference: newJobs[jobID] == nil ? "JOB-" + RecordReference.tail(jobID) : String(localized: "New job"),
                         rows: rows.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date })
        }.sorted { lhs, rhs in
            let first = lhs.rows.first?.date ?? .distantFuture, second = rhs.rows.first?.date ?? .distantFuture
            return first == second ? lhs.jobID < rhs.jobID : first < second
        }
        let rows = groups.flatMap(\.rows), attention = rows.filter { $0.state.needsReview }.count
        return .init(groups: groups, totalCount: rows.count, attentionCount: attention, pendingCount: rows.count - attention,
                     isSending: commandsSyncing || uploadingMediaID != nil, hasListingWarning: listingWarning != nil)
    }
}
