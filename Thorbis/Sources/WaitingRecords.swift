import Foundation

/// The customers, properties, contacts, jobs and estimates made on this phone that the server doesn't have
/// yet, read out of the queue (`FieldOutbox.entries`), so they show in their lists and open like
/// any other record while they wait to send.
///
/// The rule:
/// - `APIClient` asks here first. A read of a record that is only on this phone is answered from
///   here, as a copy saved on this phone, and never reaches the server. Anything else about it (a
///   payment, a text, a file) gets the answer no signal gives, because the server would say there
///   is no such record. Screens then keep the change for later, or say it needs a connection, the
///   way they already do.
/// - A list the server sent gains the records of its kind that wait here. What is kept on this phone
///   (`SavedCopyStore`, `WorkspaceCache`) stays the server's own answer.
/// - A server that made a record under another id than this phone gave it: screens already open keep
///   the id they opened with, and `sentAs` turns it into the server's one on the way out and back.
struct WaitingRecords: Equatable, Sendable {
    private(set) var customers: [CustomerRecord] = []
    private(set) var properties: [ServiceLocationRecord] = []
    private(set) var contacts: [CustomerContactRecord] = []
    /// What creation alone will send, without a later edit or appointment still in the queue.
    private(set) var createdJobs: [JobRecord] = []
    private(set) var jobs: [JobRecord] = []
    private(set) var estimates: [EstimateRecord] = []
    /// The job each of those estimates was made for.
    private var estimateJobs: [String: String] = [:]
    /// Notes about a customer, on any customer.
    private(set) var customerNotes: [CustomerNoteRecord] = []
    /// What waits for a job, by job: also for one the server has.
    private(set) var visits: [String: Visit] = [:]
    /// Edits that wait for a customer the server has, by customer, in the order they were made.
    private(set) var customerEdits: [String: [EditCustomerUpdate]] = [:]
    /// Drafts on their way to the customer: estimates to send and invoices to issue, by their id.
    private(set) var going: [String: Draft] = [:]
    /// Records and customer notes the server refused, and those that wait behind one: they wait for
    /// the person.
    private(set) var refused: Set<String> = []
    /// Every record above that the server doesn't have.
    private(set) var ids: Set<String> = []
    /// Records sent from this phone that the server keeps under another id, by the id they had here.
    private(set) var sentAs: [String: String] = [:]

    /// What waits for one job: a new time, a new tech, new words.
    struct Visit: Equatable, Sendable {
        var schedule: SchedulePayload?
        var assign: AssignPayload?
        var edits: [FieldJobUpdate] = []
        fileprivate var isEmpty: Bool { schedule == nil && assign == nil && edits.isEmpty }
    }

    /// Where a draft that is on its way belongs.
    struct Draft: Equatable, Sendable {
        let job: String?
        let customer: String?
        /// What is said at its top.
        let words: String
        let isRefused: Bool
    }

    /// Set where the server's own answer is wanted, without what waits here: the queue's requests,
    /// which ask about these very records, and the lists the app keeps as the server's.
    @TaskLocal static var serverOnly = false

    init() {}

    /// - Parameter steps: what the server lets a booked job do next, as this phone last heard it.
    init(_ entries: [OutboxEntry], sentAs: [String: String] = [:], steps: [String]? = nil) {
        self.sentAs = sentAs
        for entry in entries {
            if entry.creates {
                ids.insert(entry.id)
                if entry.state != .pending { refused.insert(entry.id) }
            }
            let made = Self.stamp(entry.createdAt)
            switch entry.action {
            case .newCustomer(let customer):
                customers.append(CustomerRecord(
                    id: entry.id, organizationId: entry.organizationId, name: customer.name, locationId: nil, email: customer.email,
                    phone: customer.phone, address: customer.address, accountType: customer.accountType, industry: customer.industry,
                    referralSource: customer.referralSource, website: customer.website, preferredContact: customer.preferredContact,
                    billingTerms: customer.billingTerms, creditLimit: customer.creditLimit, taxExempt: customer.taxExempt,
                    taxExemptId: customer.taxExemptId, archived: false, archiveCycleAuditId: nil, createdAt: made, updatedAt: made))
            case .newProperty(let payload):
                let place = payload.location
                properties.append(ServiceLocationRecord(
                    id: entry.id, organizationId: entry.organizationId, customerId: payload.customerId, label: place.label, kind: place.kind,
                    address: place.address, notes: place.notes, coordinates: place.coordinates, gateCode: place.gateCode,
                    alarmCode: place.alarmCode, dogOnSite: place.dogOnSite, parking: place.parking, createdAt: made, updatedAt: made))
            case .newContact(let payload):
                let person = payload.contact
                contacts.append(CustomerContactRecord(
                    id: entry.id, organizationId: entry.organizationId, customerId: payload.customerId, name: person.name, role: person.role,
                    email: person.email, phone: person.phone, primary: person.primary ?? false, createdAt: made, updatedAt: made))
            case .newJob(let job):
                createdJobs.append(JobRecord(
                    id: entry.id, organizationId: entry.organizationId, customerId: job.customerId, estimateId: nil, estimateRevisionNumber: nil,
                    locationId: job.locationId, teamId: job.teamId, title: job.title, notes: job.notes, status: "scheduled",
                    assignedToUserId: nil, scheduledFor: nil, createdAt: made, updatedAt: made, dispatchedAt: nil, enRouteAt: nil, arrivedAt: nil,
                    arrivalMethod: nil, startedAt: nil, pausedAt: nil, pauseReason: nil, pauseNextAction: nil, pauseOwnerUserId: nil,
                    pauseCycleAuditId: nil, lastResumeAuditId: nil, scheduleCycleAuditId: nil, completedAt: nil, canceledAt: nil,
                    allowedTransitions: steps ?? Self.newJobSteps))
            case .newEstimate(let estimate):
                estimateJobs[entry.id] = estimate.jobId
                estimates.append(EstimateRecord(
                    id: entry.id, organizationId: entry.organizationId, customerId: estimate.customerId, createdByUserId: entry.actorId,
                    locationId: estimate.locationId, status: "draft", currentRevisionNumber: nil, title: estimate.title,
                    lines: estimate.lines.enumerated().map { index, line in
                        FieldLine(id: "\(entry.id)-\(index)", description: line.description, quantity: line.quantity, unitPrice: line.unitPrice,
                                  source: nil, group: line.group, showToCustomer: line.showToCustomer, taxable: line.taxable)
                    },
                    options: nil, createdAt: made, updatedAt: made, sentAt: nil, approvedAt: nil, declinedAt: nil))
            case .customerNote(let payload):
                if entry.state != .pending { refused.insert(entry.id) }
                customerNotes.append(CustomerNoteRecord(id: entry.id, customerId: payload.customerId, authorUserId: entry.actorId,
                                                        body: payload.body, createdAt: made))
            case .customerEdit(let payload) where !entry.isRefused:
                if let index = customers.firstIndex(where: { $0.id == payload.customerId }) {
                    customers[index] = customers[index].applying(payload.update)
                } else {
                    customerEdits[payload.customerId, default: []].append(payload.update)
                }
            case .schedule(let payload) where !entry.isRefused:
                visits[payload.jobId, default: Visit()].schedule = payload
            case .assign(let payload) where !entry.isRefused:
                visits[payload.jobId, default: Visit()].assign = payload
            case .edit(let payload) where !entry.isRefused:
                visits[payload.jobId, default: Visit()].edits.append(payload.update)
            case .sendEstimate(let payload):
                going[payload.estimateId] = Draft(job: payload.jobId, customer: payload.customerId, words: "Waiting to go to your customer",
                                                  isRefused: entry.state != .pending)
            case .issueInvoice(let payload):
                going[payload.invoiceId] = Draft(job: payload.jobId, customer: payload.customerId, words: "Waiting to be issued",
                                                 isRefused: entry.state != .pending)
            default:
                break
            }
        }
        jobs = createdJobs.map(showing)
    }

    /// The steps a job nobody has started can take (domains/jobs workflow.ts), for a phone that has
    /// never read a booked job from the server.
    static let newJobSteps = ["dispatched", "en_route", "arrived", "in_progress", "completed", "canceled"]

    var isEmpty: Bool { self == WaitingRecords() }

    /// Whether this record is only on this phone.
    func holds(_ id: String?) -> Bool { id.map { ids.contains($0) } ?? false }

    /// The id the server knows this record by.
    func current(_ id: String) -> String { sentAs[id] ?? id }

    /// The estimates that wait here for one job, in the order they were made. The job's own list
    /// (`JobDocumentCollections`) stays the server's: what the customer signs is read out of it.
    func estimates(forJob id: String) -> [EstimateRecord] {
        let job = current(id)
        return estimates.filter { estimateJobs[$0.id] == job }
    }

    /// Both ids are the same record: a screen opened before it was sent, and what was saved for it since.
    func same(_ left: String, _ right: String) -> Bool { left == right || current(left) == current(right) }

    /// Text on its way to the server (a path, a body) with every record named the way the server does.
    func asSent(_ text: String) -> String {
        sentAs.isEmpty ? text : sentAs.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    /// An answer on its way back to a screen that asked with older ids, naming those records as the
    /// screen does. `asked` is what it asked: a record it did not name keeps the server's id.
    func asAsked(_ data: Data, asked: String) -> Data {
        let named = sentAs.filter { asked.contains($0.key) }
        guard !named.isEmpty, let text = String(data: data, encoding: .utf8) else { return data }
        return Data(named.reduce(text) { $0.replacingOccurrences(of: $1.value, with: $1.key) }.utf8)
    }

    /// The words at the top of a record that is only here, or whose shown time, tech or details are:
    /// it is on its way, or it needs the person.
    func note(for id: String?) -> String? {
        guard let id else { return nil }
        guard !ids.contains(id), !customerNotes.contains(where: { $0.id == id }) else {
            return refused.contains(id) ? Self.reviewWords : Self.waitingWords
        }
        if let draft = going[current(id)] { return draft.isRefused ? Self.reviewWords : draft.words }
        if customerEdits[current(id)] != nil { return "Your changes are waiting to send" }
        guard let visit = visits[current(id)] else { return nil }
        switch (visit.schedule, visit.assign, visit.edits.isEmpty) {
        case (_?, nil, true): return "The new time is waiting to send"
        case (nil, _?, true): return "The new tech is waiting to send"
        case (nil, nil, true): return nil
        default: return "Your changes are waiting to send"
        }
    }

    /// The same for a list row, where there is room for two words.
    func mark(for id: String?) -> String? {
        note(for: id).map { $0 == Self.reviewWords ? "Not sent" : Self.waitingWords }
    }

    /// What waits here for one customer. When it changes the customer's screen reads them again: a
    /// person just added shows, and what was sent becomes the server's own record.
    func parts(of customer: String) -> [String] {
        let id = current(customer)
        var parts: [String] = customers.filter { $0.id == id }.map(\.id)
        parts += properties.filter { $0.customerId == id }.map(\.id)
        parts += contacts.filter { $0.customerId == id }.map(\.id)
        parts += customerNotes.filter { $0.customerId == id }.map(\.id)
        parts += estimates.filter { $0.customerId == id }.map(\.id)
        parts += going.filter { $0.value.customer == id }.keys.sorted()
        parts += (customerEdits[id] ?? []).map { _ in "edit" }
        return parts
    }

    /// The same for one job: the job itself, its estimates, a new time, tech or words.
    func parts(ofJob job: String) -> [String] {
        let id = current(job)
        var parts: [String] = ids.contains(id) ? [id] : []
        parts += estimates(forJob: id).map(\.id)
        parts += going.filter { $0.value.job == id }.keys.sorted()
        if visits[id] != nil { parts.append("visit") }
        return parts
    }

    /// This draft is on its way to the customer from here, and nothing has refused it.
    func isGoing(_ id: String) -> Bool { going[current(id)]?.isRefused == false }

    static let waitingWords = "Waiting to send"
    static let reviewWords = "Not sent. Open Saved work to see why."
    static let notSentWords = "This is still waiting to send from this phone. Do this once it has been sent."

    // MARK: Showing

    /// Opening a local job returns the projected row. Keep only its original creation as the
    /// starting point, including edits folded into it before its first attempt.
    func base(for job: JobRecord) -> JobRecord {
        createdJobs.first { $0.id == job.id && $0.organizationId == job.organizationId } ?? job
    }

    /// The job with the time, tech and words this phone still has to send.
    func showing(_ job: JobRecord) -> JobRecord {
        guard let visit = visits[current(job.id)], !visit.isEmpty else { return job }
        let worded = visit.edits.reduce(job) { $0.applying($1) }
        return worded.at(visit.schedule.map(\.scheduledFor) ?? worded.scheduledFor, by: visit.assign.map(\.userId) ?? worded.assignedToUserId)
    }

    func showing(_ job: Job) -> Job {
        guard let visit = visits[job.id], !visit.isEmpty else { return job }
        let title = visit.edits.compactMap(\.title).last ?? job.title
        return Job(id: job.id, customerId: job.customerId, title: title, status: job.status, createdAt: job.createdAt, updatedAt: job.updatedAt,
                   allowedTransitions: job.allowedTransitions, scheduledFor: visit.schedule.map(\.scheduledFor) ?? job.scheduledFor,
                   assignedToUserId: visit.assign.map(\.userId) ?? job.assignedToUserId, locationId: job.locationId)
    }

    /// The server's jobs with this phone's changes, and the jobs that are only here first: the
    /// server lists the newest first too.
    func showing(_ listed: [Job]) -> [Job] {
        let known = Set(listed.map(\.id))
        return jobs.reversed().filter { !known.contains($0.id) }.map(Job.init) + (visits.isEmpty ? listed : listed.map { showing($0) })
    }

    func showing(_ listed: [Customer]) -> [Customer] {
        let known = Set(listed.map(\.id))
        let named = customerEdits.isEmpty ? listed : listed.map { customer in
            guard let name = customerEdits[customer.id]?.compactMap(\.name).last else { return customer }
            return Customer(id: customer.id, name: name, archived: customer.archived, createdAt: customer.createdAt, address: customer.address, phone: customer.phone)
        }
        return customers.reversed().filter { !known.contains($0.id) }.map(Customer.init) + named
    }

    // MARK: Answering reads

    enum Answer {
        case saved(Data, Date)
        case refused(Problem)
    }

    /// What `APIClient` gets for a request that names a record the server doesn't have, or nil when
    /// the server can answer it.
    /// - Parameters:
    ///   - fresh: the caller only takes the server's own answer (a signature, a payment, a document).
    ///   - body: what the request sends.
    func answer(_ method: String, _ path: String, query: [URLQueryItem], fresh: Bool, body: Data?) -> Answer? {
        guard !ids.isEmpty, !Self.serverOnly, path != "/v1/commands" else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard method == "GET" else {
            let named = parts.contains(where: ids.contains)
                || body.flatMap { String(data: $0, encoding: .utf8) }.map { text in ids.contains { text.contains($0) } } ?? false
            return named ? .refused(Self.notSent) : nil
        }
        if let asked = query.first(where: { $0.name == "customerId" })?.value, ids.contains(asked) {
            return fresh ? .refused(Self.notSent) : emptyList(under: asked)
        }
        guard parts.contains(where: ids.contains) else { return nil }
        guard !fresh, parts.count >= 3, parts[0] == "v1", ids.contains(parts[2]) else { return .refused(Self.notSent) }
        let id = parts[2]
        if parts.count == 3 {
            switch parts[1] {
            case "customers": return customers.first { $0.id == id }.flatMap { record($0, made: $0.createdAt) } ?? .refused(Self.notSent)
            case "jobs": return jobs.first { $0.id == id }.flatMap { record($0, made: $0.createdAt) } ?? .refused(Self.notSent)
            case "estimates": return estimates.first { $0.id == id }.flatMap { record($0, made: $0.createdAt) } ?? .refused(Self.notSent)
            default: return .refused(Self.notSent)
            }
        }
        // A record nobody else has seen has nothing under it yet but what this phone adds.
        return parts.count == 4 && Self.lists.contains(parts[3]) ? emptyList(under: id) : .refused(Self.notSent)
    }

    /// The lists under a customer or a job that a new one has none of.
    private static let lists: Set<String> = ["contacts", "equipment", "history", "locations", "memberships", "notes", "checklist-runs",
                                             "estimates", "followups", "invoices", "media", "notices", "photos"]

    /// The server's answer with what waits here: a list gains the records of its kind (its first page
    /// only), and a customer reads as the edits that wait leave it. A job's own changes are shown by
    /// its screen (`FieldOutbox.applyingEdits`), which keeps the server's job apart from them.
    func adding(to data: Data, _ path: String, query: [URLQueryItem], cursor: String?) -> Data {
        guard !Self.serverOnly else { return data }
        let rows = cursor == nil ? rows(path, query: query) : (items: [], newestFirst: false)
        let changes = changes(path)
        guard !rows.items.isEmpty || !changes.isEmpty, var page = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        if let listed = page["items"] as? [Any] {
            let known = Set(listed.compactMap { ($0 as? [String: Any])?["id"] as? String })
            let waiting = rows.items.filter { !known.contains($0.key) }.compactMap { try? JSONSerialization.jsonObject(with: $0.value) }
            let shown: [Any] = changes.isEmpty ? listed : listed.map { row in
                guard var record = row as? [String: Any], let id = record["id"] as? String, let change = changes[id] else { return row }
                Self.put(change, into: &record)
                return record
            }
            page["items"] = rows.newestFirst ? waiting.reversed() + shown : shown + waiting
        } else if let id = page["id"] as? String, let change = changes[id] {
            Self.put(change, into: &page)
        } else {
            return data
        }
        return (try? JSONSerialization.data(withJSONObject: page)) ?? data
    }

    /// The fields that wait to change on the records one path answers with, by record. A null clears.
    private func changes(_ path: String) -> [String: [String: Any]] {
        if path == "/v1/customers" || customerEdits.keys.contains(where: { path == "/v1/customers/\($0)" }) {
            return customerEdits.mapValues { edits in
                edits.reduce(into: [String: Any]()) { fields, edit in
                    guard let data = try? JSONEncoder().encode(edit),
                          let next = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                    fields.merge(next) { _, latest in latest }
                }
            }
        }
        guard path == "/v1/jobs" else { return [:] }
        return visits.filter { !ids.contains($0.key) }.mapValues { visit in
            var fields: [String: Any] = [:]
            if let title = visit.edits.compactMap(\.title).last { fields["title"] = title }
            if let schedule = visit.schedule { fields["scheduledFor"] = schedule.scheduledFor as Any? ?? NSNull() }
            if let assign = visit.assign { fields["assignedToUserId"] = assign.userId as Any? ?? NSNull() }
            return fields
        }
    }

    private static func put(_ change: [String: Any], into record: inout [String: Any]) {
        for (field, value) in change { record[field] = value is NSNull ? nil : value }
    }

    /// The waiting records one list would hold, in the order they were made.
    private func rows(_ path: String, query: [URLQueryItem]) -> (items: [(key: String, value: Data)], newestFirst: Bool) {
        func rows<Record: Encodable & Identifiable>(_ records: [Record]) -> [(key: String, value: Data)] where Record.ID == String {
            records.compactMap { record in (try? JSONEncoder().encode(record)).map { (record.id, $0) } }
        }
        func asked(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let parts = path.split(separator: "/").map(String.init)
        switch path {
        case "/v1/customers":
            guard let phone = asked("phone") else { return (rows(customers), true) }
            let digits = phone.filter(\.isNumber).suffix(10)
            return (rows(customers.filter { ($0.phone ?? "").filter(\.isNumber).suffix(10) == digits }), true)
        case "/v1/jobs":
            let customer = asked("customerId")
            return (rows(jobs.filter { customer == nil || $0.customerId == customer }), true)
        case "/v1/estimates":
            let customer = asked("customerId")
            return (rows(estimates.filter { customer == nil || $0.customerId == customer }), true)
        default:
            break
        }
        guard parts.count == 4, parts[0] == "v1" else { return ([], false) }
        switch (parts[1], parts[3]) {
        case ("customers", "locations"): return (rows(properties.filter { $0.customerId == parts[2] }), false)
        case ("customers", "contacts"): return (rows(contacts.filter { $0.customerId == parts[2] }), false)
        case ("customers", "notes"): return (rows(customerNotes.filter { $0.customerId == parts[2] }), true)
        default: return ([], false)
        }
    }

    private func record(_ value: some Encodable, made: String) -> Answer? {
        (try? JSONEncoder().encode(value)).map { .saved($0, JobFiltering.date(made) ?? .now) }
    }

    private func emptyList(under id: String) -> Answer {
        let made = customers.first { $0.id == id }?.createdAt ?? jobs.first { $0.id == id }?.createdAt
        return .saved(Data(#"{"items":[],"nextCursor":null}"#.utf8), JobFiltering.date(made) ?? .distantPast)
    }

    static let notSent = Problem(title: "Network error", status: nil, detail: notSentWords, neverSent: true, transportFailure: true)

    /// The server's own way of writing a time.
    static func stamp(_ date: Date) -> String { JobFiltering.isoFractional.string(from: date) }
}

extension Job {
    init(_ record: JobRecord) {
        self.init(id: record.id, customerId: record.customerId, title: record.title, status: record.status, createdAt: record.createdAt,
                  updatedAt: record.updatedAt, allowedTransitions: record.allowedTransitions, scheduledFor: record.scheduledFor,
                  assignedToUserId: record.assignedToUserId, locationId: record.locationId)
    }
}

extension Customer {
    init(_ record: CustomerRecord) {
        self.init(id: record.id, name: record.name, archived: record.archived, createdAt: record.createdAt, address: record.address, phone: record.phone)
    }
}

extension JobRecord {
    /// The same job at another time with another tech.
    func at(_ scheduledFor: String?, by assignedToUserId: String?) -> JobRecord {
        JobRecord(id: id, organizationId: organizationId, customerId: customerId, estimateId: estimateId, estimateRevisionNumber: estimateRevisionNumber,
                  locationId: locationId, teamId: teamId, title: title, notes: notes, status: status, assignedToUserId: assignedToUserId,
                  scheduledFor: scheduledFor, createdAt: createdAt, updatedAt: updatedAt, dispatchedAt: dispatchedAt, enRouteAt: enRouteAt,
                  arrivedAt: arrivedAt, arrivalMethod: arrivalMethod, startedAt: startedAt, pausedAt: pausedAt, pauseReason: pauseReason,
                  pauseNextAction: pauseNextAction, pauseOwnerUserId: pauseOwnerUserId, pauseCycleAuditId: pauseCycleAuditId,
                  lastResumeAuditId: lastResumeAuditId, scheduleCycleAuditId: scheduleCycleAuditId, completedAt: completedAt, canceledAt: canceledAt,
                  allowedTransitions: allowedTransitions)
    }
}

extension CustomerRecord {
    /// The customer as an edit that still waits leaves it.
    func applying(_ edit: EditCustomerUpdate) -> CustomerRecord {
        func next<Value>(_ patch: FieldContactPatch<Value>, _ value: Value?) -> Value? {
            var value = value
            patch.apply(to: &value)
            return value
        }
        return CustomerRecord(id: id, organizationId: organizationId, name: edit.name ?? name, locationId: locationId, email: next(edit.email, email),
                              phone: next(edit.phone, phone), address: next(edit.address, address), accountType: next(edit.accountType, accountType),
                              industry: next(edit.industry, industry), referralSource: next(edit.referralSource, referralSource),
                              website: next(edit.website, website), preferredContact: next(edit.preferredContact, preferredContact),
                              billingTerms: next(edit.billingTerms, billingTerms), creditLimit: next(edit.creditLimit, creditLimit),
                              taxExempt: edit.taxExempt ?? taxExempt, taxExemptId: next(edit.taxExemptId, taxExemptId), archived: archived,
                              archiveCycleAuditId: archiveCycleAuditId, createdAt: createdAt, updatedAt: updatedAt)
    }
}
