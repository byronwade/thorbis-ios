import Foundation

// Records made on this phone and changes to a customer, a visit's time or its tech, as the queue
// (`FieldOutbox`) keeps them. `OutboxEntry.id` is the id of the record a change makes: the server
// takes a version 7 id for its own (services/api create-once.ts), so everything queued on that
// record names the right one from the start. A server that gives it another id is followed too
// (`FieldOutbox.landed`).

/// `customers.create` input (createCustomerInputSchema, a strict object).
struct NewCustomerPayload: Codable, Equatable {
    var name: String
    var phone: String? = nil
    var email: String? = nil
    var address: String? = nil
    var accountType: String? = nil
    var preferredContact: String? = nil
    var industry: String? = nil
    var billingTerms: String? = nil
    var taxExempt: Bool? = nil
    var taxExemptId: String? = nil
    var referralSource: String? = nil
    var website: String? = nil
    var creditLimit: Int? = nil

    init(_ request: NewCustomerRequest, referralSource: String? = nil) {
        name = request.name
        phone = request.phone
        email = request.email
        address = request.address
        accountType = request.accountType
        preferredContact = request.preferredContact
        industry = request.industry
        billingTerms = request.billingTerms
        taxExempt = request.taxExempt
        taxExemptId = request.taxExemptId
        self.referralSource = referralSource
    }

    /// The customer as the edit leaves it, for one that has not been sent yet.
    func applying(_ edit: EditCustomerUpdate) -> NewCustomerPayload {
        var next = self
        if let name = edit.name { next.name = name }
        edit.email.apply(to: &next.email)
        edit.phone.apply(to: &next.phone)
        edit.address.apply(to: &next.address)
        edit.referralSource.apply(to: &next.referralSource)
        edit.preferredContact.apply(to: &next.preferredContact)
        edit.accountType.apply(to: &next.accountType)
        edit.industry.apply(to: &next.industry)
        edit.website.apply(to: &next.website)
        edit.billingTerms.apply(to: &next.billingTerms)
        edit.creditLimit.apply(to: &next.creditLimit)
        if let exempt = edit.taxExempt { next.taxExempt = exempt }
        edit.taxExemptId.apply(to: &next.taxExemptId)
        return next
    }
}

/// `POST /v1/customers/{id}/locations`. There is no offline command for it and the route can't tell
/// a repeat, so it goes through REST only and looks for an earlier try first.
struct NewPropertyPayload: Codable, Equatable {
    var customerId: String
    let location: FieldLocationCreate
}

/// `POST /v1/customers/{id}/contacts`, sent the same way as a property.
struct NewContactPayload: Codable, Equatable {
    var customerId: String
    let contact: FieldContactCreate
}

/// `jobs.create` input (createJobInputSchema).
struct NewJobPayload: Codable, Equatable {
    var customerId: String
    var title: String
    var locationId: String? = nil
    var teamId: String? = nil
    var notes: String? = nil

    init(_ request: FieldJobCreate) {
        customerId = request.customerId
        title = request.title
        locationId = request.locationId
        teamId = request.teamId
        notes = request.notes
    }

    var request: FieldJobCreate {
        FieldJobCreate(customerId: customerId, title: title, locationId: locationId, teamId: teamId, notes: notes)
    }

    func applying(_ edit: FieldJobUpdate) -> NewJobPayload {
        var next = self
        if let title = edit.title { next.title = title }
        if let notes = edit.notes { next.notes = notes.isEmpty ? nil : notes }
        if let locationId = edit.locationId { next.locationId = locationId }
        return next
    }
}

/// A new estimate: `estimates.create` input, or for a job `jobs.createRelatedEstimate` input, which
/// makes it and puts it on the job in one step. That is also what lets a tech make one. The server
/// gives a job's estimate an id of its own (`FieldOutbox.landed` follows it).
struct NewEstimatePayload: Codable, Equatable {
    var customerId: String
    let title: String
    let lines: [FieldEstimateLineInput]
    var locationId: String? = nil
    var jobId: String? = nil

    init(_ request: FieldEstimateCreate) {
        customerId = request.customerId
        title = request.title
        lines = request.lines
        locationId = request.locationId
        jobId = request.jobId
    }

    /// `POST /v1/estimates`, which takes the job too.
    var request: FieldEstimateCreate {
        FieldEstimateCreate(customerId: customerId, title: title, lines: lines, locationId: locationId, jobId: jobId)
    }

    /// The batch can contain unrelated work. Mark only this command's charges.
    /// Older servers ignore this field. REST uses a header and keeps its original body.
    private struct Command: Encodable {
        let automaticTaxLines = "excluded"
        let customerId: String?
        let locationId: String?
        let jobId: String?
        let title: String
        let lines: [FieldEstimateLineInput]
    }

    /// The command's own input: a job's estimate takes its customer and property from the job.
    func encodeCommand(to encoder: Encoder) throws {
        try Command(customerId: jobId == nil ? customerId : nil,
                    locationId: jobId == nil ? locationId : nil,
                    jobId: jobId, title: title, lines: lines).encode(to: encoder)
    }
}

/// `estimates.send` input (sendEstimateInputSchema): the draft this person read, by the revision it
/// was on and when it last changed. A draft someone changed since is refused, never sent. For an
/// estimate made here there is no such time yet: the server gives it one when it makes it.
///
/// It is shown as waiting, never as sent (OF-02): the server writes to the customer when it lands.
struct SendEstimatePayload: Codable, Equatable {
    var estimateId: String
    let expectedRevisionNumber: Int
    var expectedUpdatedAt: String? = nil
    /// What the review calls it, and what it is listed under. Not sent.
    var title = ""
    var customerId: String? = nil
    var jobId: String? = nil

    private struct Command: Encodable {
        let estimateId: String
        let expectedRevisionNumber: Int
        let expectedUpdatedAt: String?
    }

    func encodeCommand(to encoder: Encoder) throws {
        try Command(estimateId: estimateId, expectedRevisionNumber: expectedRevisionNumber, expectedUpdatedAt: expectedUpdatedAt).encode(to: encoder)
    }
}

extension SendEstimatePayload {
    /// - Parameter isOnlyHere: the draft was made on this phone and the server has not had it yet.
    init(_ draft: EstimateRecord, jobID: String?, isOnlyHere: Bool) {
        self.init(estimateId: draft.id, expectedRevisionNumber: draft.currentRevisionNumber ?? 0,
                  expectedUpdatedAt: isOnlyHere ? nil : draft.updatedAt, title: draft.title, customerId: draft.customerId, jobId: jobID)
    }
}

/// `POST /v1/invoices/{id}/issue` for the exact lines this person read. No offline command exists
/// for it; a repeat for the same lines answers with the invoice as it is.
struct IssueInvoicePayload: Codable, Equatable {
    var invoiceId: String
    var jobId: String? = nil
    var customerId: String? = nil
    let expectedLinesRevision: Int
}

/// `POST /v1/jobs/{id}/schedule`. No offline command exists for it. Sending the same time twice
/// leaves the job where it is, and `expected` refuses it when the office moved the visit meanwhile.
struct SchedulePayload: Codable, Equatable {
    var jobId: String
    var scheduledFor: String?
    var timeZone: String? = nil
    var window: FieldArrivalWindow = .preserve
    var expected: FieldExpectedSchedule = .omitted

    init(jobId: String, request: FieldScheduleRequest) {
        self.jobId = jobId
        scheduledFor = request.scheduledFor
        timeZone = request.timeZone
        window = request.arrivalWindow
        expected = request.expectedPrior
    }

    /// "Visit Tue, Jan 6, 9:00 AM", or that the time comes off.
    var words: String {
        guard let time = JobFiltering.date(scheduledFor) else { return "Visit time taken off" }
        return "Visit \(time.formatted(.companyTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))"
    }

    var request: FieldScheduleRequest {
        FieldScheduleRequest(scheduledFor: scheduledFor, timeZone: timeZone, arrivalWindow: window, expectedPrior: expected)
    }
}

/// `jobs.assign` input (assignJobInputSchema, a strict object). A nil `userId` takes the tech off.
struct AssignPayload: Codable, Equatable {
    var jobId: String
    var userId: String?
    var expected: FieldExpectedAssignee = .omitted

    var request: FieldAssignRequest { FieldAssignRequest(userId: userId, expected: expected) }
}

/// `customers.update` input (updateCustomerInputSchema, a strict object): only what changed, with
/// what this phone showed before in `expected`, so a change the office made meanwhile is never
/// written over.
struct CustomerEditPayload: Codable, Equatable {
    var customerId: String
    let update: EditCustomerUpdate
    var expected: CustomerEditExpectation? = nil
}

/// The fields `customers.update` can compare first. A nil value was empty on this phone.
struct CustomerEditExpectation: Codable, Equatable {
    var name: String?? = nil
    var email: String?? = nil
    var phone: String?? = nil
    var address: String?? = nil
    var preferredContact: String?? = nil

    private enum CodingKeys: String, CodingKey { case name, email, phone, address, preferredContact }

    init(name: String?? = nil, email: String?? = nil, phone: String?? = nil, address: String?? = nil, preferredContact: String?? = nil) {
        self.name = name
        self.email = email
        self.phone = phone
        self.address = address
        self.preferredContact = preferredContact
    }

    /// Only the fields the edit touches: a change to anything else is not this person's business.
    init(changing update: EditCustomerUpdate, of customer: CustomerRecord) {
        if update.name != nil { name = .some(customer.name) }
        if update.email != .unchanged { email = .some(customer.email) }
        if update.phone != .unchanged { phone = .some(customer.phone) }
        if update.address != .unchanged { address = .some(customer.address) }
        if update.preferredContact != .unchanged { preferredContact = .some(customer.preferredContact) }
    }

    var isEmpty: Bool { name == nil && email == nil && phone == nil && address == nil && preferredContact == nil }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys) throws -> String?? {
            guard fields.contains(key) else { return nil }
            return .some(try fields.decodeNil(forKey: key) ? nil : fields.decode(String.self, forKey: key))
        }
        self.init(name: try read(.name), email: try read(.email), phone: try read(.phone),
                  address: try read(.address), preferredContact: try read(.preferredContact))
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        func write(_ value: String??, _ key: CodingKeys) throws {
            guard let value else { return }
            if let value { try fields.encode(value, forKey: key) } else { try fields.encodeNil(forKey: key) }
        }
        try write(name, .name)
        try write(email, .email)
        try write(phone, .phone)
        try write(address, .address)
        try write(preferredContact, .preferredContact)
    }
}

/// `customers.addNote` input (addCustomerNoteInputSchema).
struct CustomerNotePayload: Codable, Equatable {
    var customerId: String
    let body: String
}

/// What an earlier try may have saved, compared by what the person typed.
private func sameWords(_ left: String?, _ right: String?) -> Bool {
    func words(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    return words(left) == words(right)
}

private func sameNumber(_ left: String?, _ right: String?) -> Bool {
    (left ?? "").filter(\.isNumber) == (right ?? "").filter(\.isNumber)
}

/// Nobody has changed the record since it was made.
private func untouched(_ createdAt: String, _ updatedAt: String) -> Bool {
    guard let made = JobFiltering.date(createdAt), let changed = JobFiltering.date(updatedAt) else { return false }
    return changed.timeIntervalSince(made) < 2
}

extension NewCustomerPayload {
    func matches(_ saved: CustomerRecord) -> Bool { change(from: saved) == nil }

    /// What the form says that an earlier try, which had saved this customer, did not say yet.
    func correction(of saved: CustomerRecord) -> EditCustomerUpdate? {
        untouched(saved.createdAt, saved.updatedAt) ? change(from: saved) : nil
    }

    private func change(from saved: CustomerRecord) -> EditCustomerUpdate? {
        func patch(_ value: String?, _ same: Bool) -> FieldContactPatch<String> { same ? .unchanged : value.map { .value($0) } ?? .clear }
        let change = EditCustomerUpdate(name: sameWords(saved.name, name) ? nil : name, email: patch(email, sameWords(saved.email, email)),
                                        phone: patch(phone, sameNumber(saved.phone, phone)), address: patch(address, sameWords(saved.address, address)))
        return change.isEmpty ? nil : change
    }
}

extension NewJobPayload {
    /// The words the form has now that the job an earlier try saved doesn't.
    func correction(of saved: JobRecord) -> OutboxEntry.EditPayload? {
        guard untouched(saved.createdAt, saved.updatedAt), !sameWords(saved.title, title) || !sameWords(saved.notes, notes) else { return nil }
        return OutboxEntry.EditPayload(jobId: saved.id, title: sameWords(saved.title, title) ? nil : title,
                                       notes: sameWords(saved.notes, notes) ? nil : notes ?? "")
    }
}

extension NewEstimatePayload {
    /// The same estimate as it was sent: nobody has sent it to the customer or changed it since.
    func matches(_ saved: EstimateRecord) -> Bool { EstimateCreationRecovery.matchesSubmittedTerms(request, created: saved) }

    /// An earlier try saved the form as it was then, and the person changed it before this one.
    func changed(since saved: EstimateRecord) -> Bool { untouched(saved.createdAt, saved.updatedAt) && !matches(saved) }
}

extension NewPropertyPayload {
    func matches(_ saved: ServiceLocationRecord) -> Bool {
        sameWords(saved.address, location.address) && sameWords(saved.label, location.label) && saved.kind == location.kind
    }
}

extension NewContactPayload {
    func matches(_ saved: CustomerContactRecord) -> Bool {
        sameWords(saved.name, contact.name) && sameWords(saved.email, contact.email) && sameNumber(saved.phone, contact.phone)
    }
}

extension FieldContactPatch {
    /// Puts the change into a value that is still on this phone.
    func apply(to value: inout Value?) {
        switch self {
        case .unchanged: break
        case .clear: value = nil
        case .value(let next): value = next
        }
    }
}

extension OutboxEntry {
    /// This change makes a record, and `id` is that record's id.
    var creates: Bool { Self.isRecord(action) }

    static func isRecord(_ action: Action) -> Bool {
        switch action {
        case .newCustomer, .newProperty, .newContact, .newJob, .newEstimate: true
        default: false
        }
    }

    /// Every record this change names, itself left out. One that still waits on this phone has to
    /// reach the server first.
    var needs: Set<String> {
        var named: Set<String?> = [jobID]
        switch action {
        case .newJob(let payload): named.formUnion([payload.customerId, payload.locationId])
        case .newEstimate(let payload): named.formUnion([payload.customerId, payload.locationId, payload.jobId])
        default: break
        }
        return Set(named.compactMap { $0 }).subtracting([id])
    }

    /// A change that goes into one still waiting here, so the server gets it once, as the person left
    /// it. Nil when it can't: the record may already have reached the server as it was.
    func taking(in change: Action) -> Action? {
        let open = attempted != true || isRefused
        switch (action, change) {
        case (.newCustomer(let customer), .customerEdit(let edit)) where edit.customerId == id && open:
            return .newCustomer(customer.applying(edit.update))
        case (.newJob(let job), .edit(let edit)) where edit.jobId == id && open:
            return .newJob(job.applying(edit.update))
        case (.schedule(let before), .schedule(var after)) where before.jobId == after.jobId && state == .pending:
            after.expected = before.expected
            return .schedule(after)
        case (.assign(let before), .assign(var after)) where before.jobId == after.jobId && state == .pending:
            after.expected = before.expected
            return .assign(after)
        // Pressed again, also after a refusal: the draft as it is read now.
        case (.sendEstimate(let before), .sendEstimate(let after)) where before.estimateId == after.estimateId && state != .held:
            return .sendEstimate(after)
        case (.issueInvoice(let before), .issueInvoice(let after)) where before.invoiceId == after.invoiceId && state != .held:
            return .issueInvoice(after)
        default:
            return nil
        }
    }

    var isRefused: Bool { if case .rejected = state { true } else { false } }

    /// The change is about a customer, not a job.
    var isAboutACustomer: Bool {
        switch action {
        case .newCustomer, .newProperty, .newContact, .customerEdit, .customerNote: true
        case .newEstimate(let payload): payload.jobId == nil
        case .sendEstimate(let payload): payload.jobId == nil
        case .issueInvoice(let payload): payload.jobId == nil
        default: false
        }
    }
}

extension [OutboxEntry] {
    /// The refused change a held one waits for: one to the same job or customer, or the record it
    /// was made for.
    func inFront(of entry: OutboxEntry) -> OutboxEntry? {
        guard entry.state == .held else { return nil }
        if let refused = first(where: { $0.isRefused && $0.jobID == entry.jobID }) { return refused }
        guard let missing = first(where: { $0.creates && $0.state != .pending && entry.needs.contains($0.id) }) else { return nil }
        return missing.isRefused ? missing : inFront(of: missing)
    }

    /// What goes with a change the person discards: a record that never reached the server takes
    /// everything made for it along, since none of it could ever be sent.
    func goingWith(_ entry: OutboxEntry) -> [OutboxEntry] {
        guard entry.creates else { return [] }
        var gone: Set<String> = [entry.id]
        return filter { other in
            guard other.id != entry.id, !other.needs.isDisjoint(with: gone) else { return false }
            if other.creates { gone.insert(other.id) }
            return true
        }
    }

    /// The question before a refused change goes.
    /// - Parameter files: photos and documents saved for a job that goes.
    func discardWords(_ entry: OutboxEntry, files: Int = 0) -> String {
        guard entry.creates else {
            return entry.isRefused
                ? "Only this phone\u{2019}s refused change is removed. The server stays unchanged; later eligible changes can retry."
                : OutboxRetry.discardWarning
        }
        let words = goingWith(entry).map(\.summary)
        var with = words.count > 3 ? [String](words.prefix(2)) + ["\(words.count - 2) more changes"] : words
        if files > 0 { with.append(files == 1 ? "1 photo or file" : "\(files) photos and files") }
        let start = entry.isRefused ? "\(entry.summary) was never saved in Thorbis and is removed from this phone."
            : "Thorbis may already have this, so check before you add it again."
        return with.isEmpty ? start : "\(start) What you saved for it goes too: \(with.count == 1 ? with[0] : with.dropLast().joined(separator: ", ") + " and " + with[with.count - 1])."
    }
}

extension OutboxEntry.Action {
    /// The record this change is to (`OutboxEntry.jobID`), or nil when it makes one.
    var recordID: String? {
        switch self {
        case .progress(let payload): payload.jobId
        case .note(let payload): payload.jobId
        case .acknowledgeCheck(let payload): payload.jobId
        case .complete(let payload): payload.jobId
        case .invoiceSignature(let payload): payload.jobId
        case .payment(let payload): payload.jobId ?? payload.invoiceId
        case .organizationFact: OutboxEntry.organizationRecord
        case .followUp(let payload): payload.jobId
        case .edit(let payload): payload.jobId
        case .newCustomer, .newJob, .newEstimate: nil
        case .newProperty(let payload): payload.customerId
        case .newContact(let payload): payload.customerId
        case .schedule(let payload): payload.jobId
        case .assign(let payload): payload.jobId
        case .customerEdit(let payload): payload.customerId
        case .customerNote(let payload): payload.customerId
        case .sendEstimate(let payload): payload.estimateId
        // With its job's work and its payments, which come after it.
        case .issueInvoice(let payload): payload.jobId ?? payload.invoiceId
        }
    }

    /// The same change with records named as the server knows them (`WaitingRecords.sentAs`). Ids are
    /// UUIDs, so replacing the text can't touch anything else.
    func naming(_ sent: [String: String]) -> OutboxEntry.Action {
        guard !sent.isEmpty, let data = try? JSONEncoder().encode(self), let text = String(data: data, encoding: .utf8),
              sent.keys.contains(where: text.contains) else { return self }
        let renamed = sent.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        return (try? JSONDecoder().decode(OutboxEntry.Action.self, from: Data(renamed.utf8))) ?? self
    }
}

extension FieldOutbox {
    /// What a form says when this phone can't keep what was typed either.
    static let notKeptWords = "This couldn\u{2019}t be saved on this phone. Free up some space, or try again when you have signal."

    /// Sends a change to a job or a customer, or keeps it on this phone: without signal, when the
    /// signal goes on the way, or while an earlier change to the same record still waits, so they
    /// arrive in the order they were made.
    /// - Parameter isCurrent: still the same person and workspace that made the change.
    /// - Returns: the server's answer, or nil when the change waits here.
    /// - Throws: the server's refusal, or that this phone couldn't keep the change either.
    func sendOrKeep<Answer: Sendable>(_ action: OutboxEntry.Action, label: String? = nil, policyVersion: Int, offline: Bool,
                                      isCurrent: @MainActor () -> Bool, send: @MainActor () async throws -> Answer) async throws -> Answer? {
        func keep(since: Date?) throws -> Answer? {
            guard enqueue(action, policyVersion: policyVersion, label: label, attemptedSince: since) != nil else {
                throw Problem(title: "Not saved", status: nil, detail: Self.notKeptWords)
            }
            return nil
        }
        let record = action.naming(waitingRecords.sentAs).recordID
        if offline || pending.contains(where: { $0.jobID == record }) { return try keep(since: nil) }
        let started = Date()
        do { return try await send() } catch {
            guard error.isConnectivityFailure, isCurrent() else { throw error }
            return try keep(since: started)
        }
    }

    /// The same for a screen, which then tries what it kept at once (`sendNow`).
    func sendOrKeep<Answer: Sendable>(_ action: OutboxEntry.Action, label: String? = nil, api: APIClient, session: SessionController,
                                      isCurrent: @MainActor () -> Bool, send: @MainActor () async throws -> Answer) async throws -> Answer? {
        let answer = try await sendOrKeep(action, label: label, policyVersion: session.policyVersion ?? 0, offline: session.isOffline,
                                          isCurrent: isCurrent, send: send)
        if answer == nil { sendNow(api: api, session: session) }
        return answer
    }

    /// Tries what was just kept at once, unless the phone is known to have no signal: then it goes
    /// as soon as there is some.
    func sendNow(api: APIClient, session: SessionController) {
        guard !session.isOffline else { return }
        Task { await drain(api: api, useCommandEndpoint: session.isFeatureOn("offline_sync")) }
    }

    /// Keeps a new customer until there is signal, with their address as their first property and
    /// the person typed with them. Those two go after the customer, who shows in the lists at once.
    /// - Parameters:
    ///   - key: the form's key (`NewRecordKey`), which is the customer's id.
    ///   - since: when the first try that may have reached the server started; nil when none was made.
    /// - Returns: the customer as they show on this phone, or nil when nothing could be kept.
    func keepCustomer(_ customer: NewCustomerPayload, property: FieldLocationCreate? = nil, person: FieldContactCreate? = nil,
                      key: String, policyVersion: Int, since: Date?) -> Customer? {
        let isNew = !entries.contains { $0.id == key.lowercased() }
        guard let entry = enqueue(.newCustomer(customer), policyVersion: policyVersion, attemptedSince: since, id: key) else { return nil }
        if isNew {
            if let property { enqueue(.newProperty(NewPropertyPayload(customerId: entry.id, location: property)), policyVersion: policyVersion) }
            if let person { enqueue(.newContact(NewContactPayload(customerId: entry.id, contact: person)), policyVersion: policyVersion) }
        }
        return waitingRecords.customers.first { $0.id == entry.id }.map(Customer.init)
    }

    /// Keeps a new job until there is signal. It opens like any other job, and its customer may be
    /// waiting here too.
    func keepJob(_ job: FieldJobCreate, key: String, policyVersion: Int, since: Date?) -> JobRecord? {
        guard let entry = enqueue(.newJob(NewJobPayload(job)), policyVersion: policyVersion, attemptedSince: since, id: key) else { return nil }
        return waitingRecords.jobs.first { $0.id == entry.id }
    }

    /// Keeps a new estimate until there is signal. It is a draft like any other, and its job and its
    /// customer may be waiting here too.
    func keepEstimate(_ estimate: FieldEstimateCreate, key: String, policyVersion: Int, since: Date?) -> EstimateRecord? {
        guard let entry = enqueue(.newEstimate(NewEstimatePayload(estimate)), policyVersion: policyVersion, attemptedSince: since, id: key) else { return nil }
        return waitingRecords.estimates.first { $0.id == entry.id }
    }
}
