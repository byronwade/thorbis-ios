import Foundation

/// Reads today's jobs ahead, while there is signal, so each one opens later without it.
///
/// When the schedule loads, today's jobs (yours first; everyone's if none are yours), at most
/// twelve, are read one after another at utility priority through the same API calls their
/// screens make, so the saved copies (SavedCopies.swift) land under the same keys the screens
/// ask for: the job, notes, past visits, follow-ups, its estimates and invoices with their
/// lines, and the customer's record, contacts, addresses, equipment and recent history.
/// Then what the forms need to be filled in without signal: the team, for who takes a visit, and
/// the price book, for a new estimate.
/// Nothing runs offline or in Low Data Mode; an unchanged job is read again at most hourly.
/// Sign-out or a workspace change cancels it.
@MainActor
final class DayPrefetch {
    static let shared = DayPrefetch()
    /// Low Data Mode (set by ConnectivityMonitor): the phone asked apps to hold back.
    var constrained = false
    private var task: Task<Void, Never>?
    /// When each job was last read ahead, and the `updatedAt` it had then.
    private var readAt: [String: (at: Date, updatedAt: String?)] = [:]
    private var formListsReadAt: Date?
    private let maxJobs = 12
    /// An unchanged job is read again at most hourly; a job the server changed, after ten minutes.
    private let unchangedFor: TimeInterval = 3600
    private let changedFor: TimeInterval = 600

    func cancel() {
        task?.cancel()
        task = nil
        readAt = [:]
        formListsReadAt = nil
    }

    /// Lets a DEBUG preview wait for the read-ahead before it turns signal off.
    func waitUntilIdle() async { await task?.value }

    func start(jobs: [Job], api: APIClient, session: SessionController) {
        #if DEBUG
        // The legacy-route sample answers a job's first invoice read and refuses the rest. A
        // read-ahead would spend that first answer before the job screen asks.
        if ProcessInfo.processInfo.arguments.contains("--paper-preview-job-invoices-legacy") { return }
        #endif
        guard !constrained, !session.isOffline, session.phase == .ready, session.can("job.view", feature: "jobs") else { return }
        let actor = session.user?.id
        var today = JobFiltering.schedule(jobs, range: .today, assignedTo: actor)
        if today.isEmpty { today = JobFiltering.schedule(jobs, range: .today) }
        let now = Date()
        let due = today.prefix(maxJobs).filter { job in
            guard let last = readAt[job.id] else { return true }
            let age = now.timeIntervalSince(last.at)
            return last.updatedAt == job.updatedAt ? age > unchangedFor : age > changedFor
        }
        let readsFormLists = formListsReadAt.map { now.timeIntervalSince($0) > unchangedFor } ?? true
        guard !due.isEmpty || readsFormLists else { return }
        task?.cancel()
        let generation = session.generation
        task = Task(priority: .utility) { [weak self] in
            await PerfProbe.measure("day-prefetch") {
                var customersRead = Set<String>()
                for job in due {
                    guard !Task.isCancelled, session.generation == generation, !session.isOffline else { return }
                    await self?.read(job: job, api: api, session: session, customersRead: &customersRead)
                    self?.readAt[job.id] = (Date(), job.updatedAt)
                }
                if readsFormLists { await self?.readFormLists(api: api, session: session) }
            }
        }
    }

    /// The lists New job and New estimate pick from. Each only for a role that uses it.
    private func readFormLists(api: APIClient, session: SessionController) async {
        let generation = session.generation
        func current() -> Bool { !Task.isCancelled && session.generation == generation && !session.isOffline }
        guard current() else { return }
        if session.can("job.assign", feature: "jobs") { _ = try? await api.fieldAssignees() }
        guard current() else { return }
        if session.can("estimate.create", feature: "estimates"), let authority = session.priceBookAuthority {
            await PriceBookCatalog.shared.refresh(api: api, organizationID: session.activeOrganization?.id, sessionGeneration: generation, authority: authority)
        }
        guard current() else { return }
        formListsReadAt = Date()
    }

    private func read(job: Job, api: APIClient, session: SessionController, customersRead: inout Set<String>) async {
        let generation = session.generation
        func current() -> Bool { !Task.isCancelled && session.generation == generation && !session.isOffline }
        guard current(), let record = try? await api.fieldJob(job.id) else { return }
        guard current(), record.organizationId == session.activeOrganization?.id else { return }
        JobDetailCache.save(record)
        if let notes = try? await api.fieldNotes(job.id), current() { JobDetailCache.save(notes: notes, jobID: job.id) }
        guard current() else { return }
        _ = try? await api.fieldVisitHistory(job.id)
        guard current() else { return }
        _ = try? await api.fieldFollowUps(job.id)
        guard current() else { return }
        if ["arrived", "in_progress", "paused"].contains(record.status) { _ = try? await api.fieldCloseout(job.id) }
        if session.can("estimate.view", feature: "estimates") {
            var ids = record.estimateId.map { [$0] } ?? []
            if let links = try? await api.fieldJobEstimateLinks(job.id) { ids += links.map(\.estimateId) }
            for id in Array(Set(ids)).sorted() {
                guard current() else { return }
                _ = try? await api.fieldEstimate(id)
            }
        }
        if session.can("invoice.view", feature: "invoicing"), current(),
           let invoices = try? await api.fieldJobInvoices(job.id) {
            for invoice in invoices.prefix(6) {
                guard current() else { return }
                _ = try? await api.fieldInvoice(invoice.id)
            }
        }
        let customerID = record.customerId
        guard current(), customersRead.insert(customerID).inserted else { return }
        // What the job's Overview and the customer profile read.
        _ = try? await api.fieldContacts(customerID)
        guard current() else { return }
        _ = try? await api.fieldCustomer(customerID)
        guard current() else { return }
        _ = try? await api.fieldLocations(customerID)
        guard current() else { return }
        if session.isFeatureOn(AlphaFeature.equipmentMemberships) {
            _ = try? await api.customerEquipment(customerID)
            guard current() else { return }
            _ = try? await api.memberPricing(customerID)
        }
        guard current(), session.can("customer.view", feature: "core_crm") else { return }
        _ = try? await api.fieldCustomerHistory(customerID)
        guard current() else { return }
        _ = try? await api.fieldJobs(customerID: customerID)
    }
}
