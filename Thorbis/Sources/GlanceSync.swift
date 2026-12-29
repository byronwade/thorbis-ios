import SwiftUI

/// Keeps the out-of-app surfaces in step with the job list: writes today's snapshot for the
/// widgets and the Control Center control, with each job's street (from its own service location
/// only) and the same "mine or everyone's" scope the Today screen opens on, and hands the streets
/// to Spotlight so results read street first.
struct GlanceSnapshotWriter: ViewModifier {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @StateObject private var streets = JobAddressBook()
    @State private var writeTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onChange(of: store.jobs, initial: true) { scheduleWrite() }
            .onChange(of: store.customers) { scheduleWrite() }
            .onChange(of: store.workspaceRevision) { scheduleWrite() }
            .onChange(of: streets.streets) {
                scheduleWrite()
                guard store.workspaceRevision == session.authorityRevision,
                      session.can("customer.view", feature: "core_crm") else { return }
                SpotlightIndex.shared.update(streets: jobStreets(store.jobs))
            }
            .onChange(of: session.authorityRevision) {
                writeTask?.cancel()
                writeTask = nil
            }
            .task(id: session.authorityRevision) {
                guard let previous = store.workspaceRevision, previous != session.authorityRevision,
                      session.phase == .ready, !session.isOffline else { return }
                await store.refresh(api)
            }
            .onDisappear {
                writeTask?.cancel()
                writeTask = nil
            }
            .task(id: "glance|\(today.map { "\($0.id):\($0.locationId ?? "")" }.joined(separator: ","))|\(session.authorityRevision)|\(session.isOffline)") {
                guard session.can("customer.view", feature: "core_crm"), !today.isEmpty else { return }
                await streets.load(today, api: api, session: session)
            }
    }

    /// The Today screen's opening scope: a technician's own jobs, everyone's for the office.
    private var scoped: [Job] {
        let actor = session.user?.id
        let assignee = ScheduleScope.initial(schedulesOwnDay: WorkRole(session).schedulesOwnDay, actorID: actor)
            .assignee(actor, range: .today)
        return store.jobs.filter { assignee == nil || $0.assignedToUserId == assignee }
    }

    /// The jobs the widgets can show: under way, or booked today.
    private var today: [Job] {
        let calendar = Calendar.current
        return scoped.filter { job in
            guard job.status != "canceled" else { return false }
            return TodaySnapshot.liveStatuses.contains(job.status) ||
                (JobFiltering.date(job.scheduledFor).map { calendar.isDateInToday($0) } ?? false)
        }
    }

    private func jobStreets(_ jobs: [Job]) -> [String: String] {
        Dictionary(jobs.compactMap { job in streets.street(job).map { (job.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    private func scheduleWrite() {
        writeTask?.cancel()
        let read = SessionRead(session)
        writeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, read.isCurrent(session),
                  store.workspaceRevision == read.revision else { return }
            write()
        }
    }

    private func write() {
        guard session.phase == .ready, !store.jobs.isEmpty, session.can("job.view", feature: "jobs") else { return }
        let includeCustomers = session.can("customer.view", feature: "core_crm")
        let items = scoped.filter { $0.status != "canceled" }.map {
            TodaySnapshot.Item(id: $0.id, at: JobFiltering.date($0.scheduledFor), title: $0.title,
                               customer: includeCustomers ? store.customerName($0.customerId) : "",
                               status: $0.status, street: includeCustomers ? streets.street($0) : nil)
        }
        TodaySnapshot.saveAsync(TodaySnapshot(items: items, writtenAt: Date()))
    }
}
