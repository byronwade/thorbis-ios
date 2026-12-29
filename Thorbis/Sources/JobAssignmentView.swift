import SwiftUI

/// The API filters this list to members in the caller's assignment reach.
/// It intentionally exposes no role, contact, or policy fields.
struct FieldAssignee: Decodable, Identifiable, Hashable, Sendable {
    let userId: String
    let displayName: String
    var id: String { userId }
}

private struct FieldAssigneePage: Decodable {
    let items: [FieldAssignee]
    let nextCursor: String?
}

extension APIClient {
    /// Complete keyset scan of the scoped roster. A page may contain
    /// fewer than 200 rows because the API filters by the caller's reach.
    func fieldAssignees() async throws -> [FieldAssignee] {
        let requestGeneration = self.requestGeneration
        var people: [FieldAssignee] = []
        var cursor: String?
        var seen: Set<String> = []
        while true {
            try Task.checkCancellation()
            guard requestGeneration == self.requestGeneration else { throw CancellationError() }
            let page: FieldAssigneePage = try await send(
                "GET", "/v1/organization/assignees",
                queryItems: [URLQueryItem(name: "limit", value: "200")], cursor: cursor
            )
            guard requestGeneration == self.requestGeneration else { throw CancellationError() }
            people.append(contentsOf: page.items)
            guard let next = page.nextCursor else { return people }
            guard !next.isEmpty, seen.insert(next).inserted else {
                throw Problem(title: "Invalid roster page", status: nil,
                              detail: "The assignee list returned a repeated cursor.")
            }
            cursor = next
        }
    }
}

/// What the assign sheet says when the server refuses an assignment with a 409. POST
/// /v1/jobs/{id}/assign answers 409 two ways (domains/jobs commands.ts assignJob): code
/// "dispatch_changed" when the job's tech changed since the sheet loaded it, and no code with
/// "cannot assign job in status completed|canceled" when the job is closed.
enum JobAssignmentRefusal {
    static let assignmentChanged = "This job's assignment changed. Review the latest assignment before saving."
    static let completed = "This job is completed, so it can\u{2019}t be assigned."
    static let canceled = "This job was canceled, so it can\u{2019}t be assigned."

    /// Taking the tech off (`userId: null`) is refused once they were sent.
    static let underway = "The tech is already on this job. Assign someone else, or pause or cancel it."

    static func message(for problem: Problem) -> String {
        if problem.code == "dispatch_changed" { return assignmentChanged }
        if problem.code == "job_underway" { return underway }
        if problem.code == nil {
            switch problem.detail?.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "cannot assign job in status completed"?: return completed
            case "cannot assign job in status canceled"?: return canceled
            default: break
            }
        }
        // Any other refusal: the server's own reason, as the rest of this screen shows one.
        return problem.localizedDescription
    }

    /// The dispatch board moves a job through the same route. It keeps its own words for a tech
    /// someone else changed, and says the same as the sheet for a closed job.
    static let boardChanged = "Someone changed this job's tech meanwhile. Pull to refresh and try again."

    static func boardMessage(for problem: Problem) -> String {
        problem.code == "dispatch_changed" ? boardChanged : message(for: problem)
    }
}

/// Paper 53A's radio: a 22pt ring that fills brand when chosen.
private struct AssigneeRadio: View {
    let selected: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(selected ? Theme.brand : Theme.foreground.opacity(0.4), lineWidth: selected ? 2 : 1.5)
                .frame(width: 22, height: 22)
            if selected { Circle().fill(Theme.brand).frame(width: 11, height: 11) }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}

/// Live assignment is kept separate from the device's demonstration dispatch board.
struct JobAssignmentView: View {
    let jobID: String
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var job: JobRecord?
    @State private var assignees: [FieldAssignee] = []
    @State private var loadedGeneration: UUID?
    @State private var selectedUserID: String?
    /// "No one for now" is picked: saving takes the tech off the job.
    @State private var takesOff = false
    @State private var loading = false
    @State private var loadID = UUID()
    @State private var saving = false
    @State private var error: String?
    /// The job's street, for the line under the title; nil until read (or with no address on file).
    @State private var street: String?

    private var isCurrent: Bool {
        loadedGeneration == session.generation && session.can("job.assign", feature: "jobs")
            && job?.organizationId == session.activeOrganization?.id
    }

    /// What is missing when they press Save (v2: the commit is never pre-disabled).
    @State private var missing: String?

    /// A modal (design.thorbis.com Places: "Assign a tech" is one task): who has it now, then the
    /// roster on the panel; one tap picks a tech, the ink commit saves it.
    var body: some View {
        // Paper 53A: the job under the title, the roster on one card, the commit, then Cancel as a pill.
        ThorbisModalSheet(title: "Assign a technician", subtitle: isCurrent ? jobLine : nil,
                          closeLabel: "Cancel", onClose: { dismiss() },
                          detents: [.medium, .large],
                          commitTitle: isCurrent && job != nil ? commitTitle : nil,
                          busy: saving, commitIdentifier: "assign-save",
                          commit: { attemptSave() }) {
            if !session.can("job.assign", feature: "jobs") {
                PaperEmptyState(symbol: "person.crop.circle.badge.xmark", title: "Assignment unavailable", message: "Your role can't assign jobs in this workspace.")
            } else {
                if let error { ErrorBanner(message: error).padding(.horizontal, -PaperCardMetrics.margin) }
                if loading { SkeletonRows(count: 4, inset: 0) }
                if isCurrent, let job {
                    // Who has it now is said on that tech's row. Only a tech outside this roster, who
                    // has no row, is named here.
                    if let current = job.assignedToUserId, !assignees.contains(where: { $0.userId == current }) {
                        Text("Assigned now: someone outside your roster").font(Theme.font(15)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        if canTakeOff(job) { noOneRow(job) }
                        if assignees.isEmpty {
                            Text("No one can be assigned right now. Ask your office to add a tech.").font(Theme.font(15)).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            // Paper 53A: the suggested tech leads the roster with a brand chip. The
                            // pick is the least-booked tech on the visit's day, as New job offers it.
                            let load = dayLoad(job)
                            let suggestion = Self.suggestion(for: job, among: assignees, load: load)
                            let sorted = assignees.sorted { lhs, rhs in
                                if lhs == suggestion { return true }
                                if rhs == suggestion { return false }
                                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
                            }
                            VStack(spacing: 0) {
                                ForEach(sorted) { person in
                                    let chosen = !takesOff && selectedUserID == person.userId
                                    let detail = rowDetail(person, job: job, load: load)
                                    if person.userId != sorted.first?.userId { WellDivider(leading: PaperCardMetrics.inset + 36) }
                                    Button { selectedUserID = person.userId; takesOff = false; missing = nil } label: {
                                        HStack(spacing: 12) {
                                            AssigneeRadio(selected: chosen)
                                            VStack(alignment: .leading, spacing: 0) {
                                                Text(person.displayName).font(Theme.font(16, weight: .medium))
                                                    .foregroundStyle(Theme.foreground)
                                                if let detail {
                                                    Text(detail).font(Theme.font(14)).monospacedDigit().foregroundStyle(Theme.muted)
                                                }
                                            }
                                            Spacer(minLength: 8)
                                            if person == suggestion {
                                                Text("Suggested").font(Theme.font(12, weight: .medium)).foregroundStyle(Theme.muted)
                                            }
                                        }
                                        .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 11)
                                        .frame(minHeight: 56)
                                        // Paper 53A: the chosen row sits on brand at 12%.
                                        .background(chosen ? Theme.chosen : Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(RowPressStyle())
                                    .accessibilityLabel([person.displayName, detail,
                                                         person == suggestion ? "Suggested, fewest jobs that day" : nil]
                                        .compactMap { $0 }.joined(separator: ", "))
                                    .accessibilityAddTraits(chosen ? .isSelected : [])
                                }
                            }
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                        }
                        if let missing { FieldProblem(message: missing) }
                    }
                }
            }
        }
        .task(id: session.generation) { await load() }
        .refreshable { await load() }
    }

    /// The server takes a tech off only before they are sent; after that someone else gets the job.
    private func canTakeOff(_ job: JobRecord) -> Bool {
        job.assignedToUserId != nil && job.status == "scheduled"
    }

    /// "No one for now": the job goes back to the unassigned list. Same row as a tech's, on its own card.
    private func noOneRow(_ job: JobRecord) -> some View {
        Button { takesOff = true; missing = nil } label: {
            HStack(spacing: 12) {
                AssigneeRadio(selected: takesOff)
                VStack(alignment: .leading, spacing: 0) {
                    Text("No one for now").font(Theme.font(16, weight: .medium)).tracking(-0.16).foregroundStyle(Theme.foreground)
                    Text("The job goes back to unassigned").font(Theme.font(14)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 11)
            .frame(minHeight: 56)
            .background(takesOff ? Theme.brand.opacity(0.12) : Color.clear)
            .background(Theme.fill)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("No one for now, the job goes back to unassigned")
        .accessibilityAddTraits(takesOff ? .isSelected : [])
        .accessibilityIdentifier("assign-no-one")
    }

    /// Paper 53A: "Drain backup · 214 Maple St · Today, 1:00 p.m." under the title; the street once
    /// it is read, the time once the job has one.
    private var jobLine: String? {
        guard let job else { return nil }
        return [job.title, street, JobFiltering.date(job.scheduledFor).map { $0.visitLabel() }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Jobs booked per tech on this visit's day, not counting this job; empty until it has a day.
    private func dayLoad(_ job: JobRecord) -> [String: Int] {
        guard let day = JobFiltering.date(job.scheduledFor) else { return [:] }
        return BookJobSearch.load(store.jobs.filter { $0.id != job.id }, on: day)
    }

    /// The least-booked tech that day; nil until the job has a day.
    private static func suggestion(for job: JobRecord, among people: [FieldAssignee], load: [String: Int]) -> FieldAssignee? {
        guard JobFiltering.date(job.scheduledFor) != nil else { return nil }
        return BookJobSearch.suggested(people, load: load)
    }

    /// "Has this job now · 3 jobs that day": who holds it, and how full their day is.
    private func rowDetail(_ person: FieldAssignee, job: JobRecord, load: [String: Int]) -> String? {
        var parts: [String] = []
        if person.userId == job.assignedToUserId { parts.append("Has this job now") }
        if JobFiltering.date(job.scheduledFor) != nil {
            let count = load[person.userId] ?? 0
            parts.append("\(count) other job\(count == 1 ? "" : "s") that day")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Paper 53A: "Assign Dana Reyes" once someone is picked.
    private var commitTitle: String {
        if takesOff {
            guard let current = job?.assignedToUserId, let person = assignees.first(where: { $0.userId == current }) else { return "Take the tech off" }
            return "Take \(person.displayName) off"
        }
        guard let selectedUserID, let person = assignees.first(where: { $0.userId == selectedUserID }) else { return "Save assignment" }
        return "Assign \(person.displayName)"
    }

    /// Press first, then say what is missing under the list.
    private func attemptSave() {
        guard let job else { return }
        if takesOff {
            missing = nil
            Task { await save() }
            return
        }
        guard let selectedUserID else {
            missing = "Pick a tech to assign this job."
            return
        }
        if selectedUserID == job.assignedToUserId {
            let name = assignees.first(where: { $0.userId == selectedUserID })?.displayName ?? "This tech"
            missing = "\(name) already has this job. Pick someone else."
            return
        }
        missing = nil
        Task { await save() }
    }

    private func prefetchLocations(_ customerID: String?) async -> [ServiceLocationRecord]? {
        guard let customerID, !customerID.isEmpty else { return nil }
        return try? await api.fieldLocations(customerID)
    }

    private func load(keepError: Bool = false) async {
        let generation = session.generation
        let operation = UUID()
        loadID = operation
        job = nil
        assignees = []
        selectedUserID = nil
        takesOff = false
        loadedGeneration = nil
        street = nil
        guard session.can("job.assign", feature: "jobs"),
              let organizationID = session.activeOrganization?.id else { return }
        let canViewCustomer = session.can("customer.view", feature: "core_crm")
        let knownCustomerID = canViewCustomer ? store.jobs.first(where: { $0.id == jobID })?.customerId : nil
        let api = self.api
        let targetJobID = jobID
        loading = true
        defer { if loadID == operation { loading = false } }
        do {
            async let jobTask = api.fieldJob(targetJobID)
            async let rosterTask = api.fieldAssignees()
            async let prefetchedPlaces = prefetchLocations(knownCustomerID)
            let freshJob = try await jobTask
            guard !Task.isCancelled, operation == loadID, generation == session.generation,
                  session.can("job.assign", feature: "jobs"),
                  session.activeOrganization?.id == organizationID else { return }
            guard freshJob.organizationId == organizationID else {
                error = "This job is unavailable in the current workspace."
                return
            }
            let roster = try await rosterTask
            guard !Task.isCancelled, operation == loadID, generation == session.generation,
                  session.can("job.assign", feature: "jobs"),
                  session.activeOrganization?.id == organizationID else { return }
            job = freshJob
            assignees = roster
            // Paper 53A: an unassigned job opens on the suggested tech; a reassignment on who has it.
            selectedUserID = freshJob.assignedToUserId
                ?? Self.suggestion(for: freshJob, among: roster, load: dayLoad(freshJob))?.userId
            loadedGeneration = generation
            if !keepError { error = nil }
            // The street for the line under the title; the sheet is already usable without it.
            if canViewCustomer {
                let places: [ServiceLocationRecord]?
                if knownCustomerID == freshJob.customerId {
                    places = await prefetchedPlaces
                } else {
                    places = try? await api.fieldLocations(freshJob.customerId)
                }
                guard !Task.isCancelled, operation == loadID, generation == session.generation,
                      session.can("customer.view", feature: "core_crm"),
                      session.activeOrganization?.id == organizationID else { return }
                if let places {
                    let mine = places.filter { $0.customerId == freshJob.customerId && $0.organizationId == organizationID }
                    let place = JobLocationPolicy.serviceSite(for: freshJob.locationId, in: mine)
                    street = place.flatMap {
                        NextStopPlace(jobID: freshJob.id, organizationID: organizationID, customerID: freshJob.customerId,
                                      address: $0.address).firstLine
                    }
                }
            }
        } catch is CancellationError {
        } catch {
            guard operation == loadID, generation == session.generation else { return }
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard isCurrent, let job, !saving else { return }
        let next: String?
        if takesOff {
            guard canTakeOff(job) else { return }
            next = nil
        } else {
            guard let selectedUserID, assignees.contains(where: { $0.userId == selectedUserID }) else { return }
            next = selectedUserID
        }
        let generation = session.generation
        let organizationID = job.organizationId
        saving = true
        defer { saving = false }
        do {
            let expected: FieldExpectedAssignee = job.assignedToUserId.map(FieldExpectedAssignee.user) ?? .unassigned
            _ = try await api.assignFieldJob(jobID,
                                             request: .init(userId: next, expected: expected))
            guard generation == session.generation,
                  session.can("job.assign", feature: "jobs"),
                  session.activeOrganization?.id == organizationID else { return }
            await store.refresh(api)
            guard generation == session.generation else { return }
            dismiss()
        } catch is CancellationError {
        } catch let problem as Problem where problem.status == 409 {
            guard generation == session.generation else { return }
            error = JobAssignmentRefusal.message(for: problem)
            await load(keepError: true)
        } catch {
            guard generation == session.generation else { return }
            self.error = error.localizedDescription
        }
    }
}
