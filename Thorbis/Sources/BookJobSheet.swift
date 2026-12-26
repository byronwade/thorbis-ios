import SwiftUI

/// A customer as the booking search shows them: the full record (phone, address) when the role
/// can read customers, otherwise only the name the job list already carries.
struct CallerMatch: Identifiable, Hashable {
    let id: String
    let name: String
    var phone: String? = nil
    var address: String? = nil

    /// A customer from the app's own list, as it is saved on this phone.
    init(_ customer: Customer) {
        self.init(id: customer.id, name: customer.name, phone: customer.phone, address: customer.address)
    }

    init(id: String, name: String, phone: String? = nil, address: String? = nil) {
        self.id = id
        self.name = name
        self.phone = phone
        self.address = address
    }

    /// The quiet line under the name: where they are, else how to reach them.
    var detail: String? {
        [address, phone].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
}

/// Pure helpers behind "Book a job": search, quick picks and the suggested tech.
enum BookJobSearch {
    /// Name, phone or address, as typed. Digits match a phone however it is formatted.
    static func matches(_ query: String, in people: [CallerMatch], limit: Int = 6) -> [CallerMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let digits = trimmed.filter(\.isNumber)
        let compact = trimmed.filter { !$0.isWhitespace && !"()-+.".contains($0) }
        let phoneLike = digits.count >= 3 && digits.count == compact.count
        let lowered = trimmed.lowercased()
        let found = people.filter { person in
            if person.name.localizedCaseInsensitiveContains(trimmed) { return true }
            if let address = person.address, address.localizedCaseInsensitiveContains(trimmed) { return true }
            if phoneLike, let phone = person.phone, phone.filter(\.isNumber).contains(digits) { return true }
            return false
        }
        return Array(found.sorted { lhs, rhs in
            let left = lhs.name.lowercased().hasPrefix(lowered), right = rhs.name.lowercased().hasPrefix(lowered)
            if left != right { return left }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }.prefix(limit))
    }

    /// The most recent job per customer (by visit time, else when it was created).
    static func lastJobs(_ jobs: [Job]) -> [String: Job] {
        jobs.reduce(into: [:]) { result, job in
            guard let customerID = job.customerId, job.status != "canceled" else { return }
            if let current = result[customerID], activity(current) >= activity(job) { return }
            result[customerID] = job
        }
    }

    static func activity(_ job: Job) -> Date {
        JobFiltering.date(job.scheduledFor) ?? JobFiltering.date(job.createdAt) ?? .distantPast
    }

    /// Jobs booked on `day` per technician, from the jobs this person can see. Canceled ones don't count.
    static func load(_ jobs: [Job], on day: Date, calendar: Calendar = .company) -> [String: Int] {
        jobs.reduce(into: [:]) { result, job in
            guard job.status != "canceled", let tech = job.assignedToUserId,
                  let when = JobFiltering.date(job.scheduledFor), calendar.isDate(when, inSameDayAs: day) else { return }
            result[tech, default: 0] += 1
        }
    }

    /// The least-booked technician that day; ties go by name so the pick is stable.
    static func suggested(_ people: [FieldAssignee], load: [String: Int]) -> FieldAssignee? {
        people.min { lhs, rhs in
            let left = load[lhs.userId] ?? 0, right = load[rhs.userId] ?? 0
            return left != right ? left < right : lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }
}

/// Book a job while the customer is still on the phone (CSR flow): who's calling, what's wrong,
/// where, when and who goes — one sheet, one commit. Every entry point (Schedule, Jobs, the
/// create menu, a customer's New job) opens this.
struct NewJobSheet: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: FieldJobDraft
    @State private var busy = false
    @State private var error: String?
    @State private var createdJobID: String?

    // Who's calling
    @State private var query = ""
    @State private var records: [CustomerRecord] = []
    /// A list that didn't load says so where it would show, with Try again; it never looks empty.
    @State private var recordsProblem: Error?
    /// A customer the server's phone lookup found for the typed number.
    @State private var phoneMatch: Customer?
    /// Names learned outside the lists (lookups, a customer created here).
    @State private var knownNames: [String: String] = [:]
    @State private var addingCustomer = false
    @State private var newName = ""
    @State private var newPhone = ""
    @State private var newAddress = ""
    @State private var newLookup: CustomerPhoneLookup = .notApplicable
    @State private var showFullCustomer = false
    @State private var browsing = false

    // Where
    @State private var locations: [ServiceLocationRecord] = []
    @State private var locationsLoaded = false
    @State private var locationsProblem: Error?
    @State private var loadedSiteContext: String?
    @State private var needsSiteChoice = false

    // When
    enum DayChoice: Hashable { case notYet, today, tomorrow, pick }
    @State private var dayChoice: DayChoice = .notYet
    @State private var pickedDay = Calendar.company.date(byAdding: .day, value: 2, to: Calendar.company.startOfDay(for: .now)) ?? .now
    @State private var preset: Int?
    @State private var showsCustomTime = false
    @State private var customTime = NewJobSheet.nextHour()

    // Who goes
    @State private var tech: FieldAssignee?
    @State private var people: [FieldAssignee] = []
    @State private var peopleProblem: Error?

    /// The one key of this form's job, and of the customer added in it, the same on every try
    /// (`NewRecordKey`). A customer that was saved spends their key: the next one added gets a new one.
    @State private var jobKey = NewRecordKey<FieldJobCreate>()
    @State private var customerKey = NewRecordKey<NewCustomerRequest>()
    /// Set once each part is saved, so a retry never creates a second customer or job.
    @State private var savedJob: JobRecord?
    @State private var timeSaved = false
    @State private var techSaved = false
    /// The saved job is from an earlier try whose answer never came, and says something else than
    /// the form: the person is shown that job, and told so.
    @State private var savedEarlier: SavedEarlier?
    private enum SavedEarlier { case sameCustomer, otherCustomer }
    /// A new caller saved before their address became a property; Try again adds only that.
    @State private var owedProperty: NewCustomerSave.Owed?
    /// Customers made in this sheet, or just before it opened (`justCreated`). The property made
    /// from their address is never picked for the job on its own: which field holds a job's site
    /// waits on BYR-1593.
    @State private var createdCustomers: Set<String> = []

    /// Problems shown under their fields after Book job is pressed (design.thorbis.com Forms:
    /// validate on commit, the error takes help's place). Cleared as soon as the field changes.
    @State private var callerProblem: String?
    @State private var titleProblem: String?
    @State private var timeProblem: String?

    @FocusState private var focus: Focus?
    private enum Focus: Hashable { case caller, newName, newPhone, newAddress, title, notes }

    private static let presets: [(hour: Int, minute: Int)] = [(8, 0), (10, 30), (13, 0), (15, 30)]

    private var canAssign: Bool { session.can("job.assign", feature: "jobs") }
    private var canReadCustomers: Bool { session.can("customer.view", feature: "core_crm") }
    private var canCreateCustomer: Bool { session.can("customer.create", feature: "core_crm") }
    private var locked: Bool { busy || savedJob != nil }

    /// - Parameters:
    ///   - locationID: one of the preselected customer's service locations (a property's
    ///     "New job here", a unit's "Start a job for this unit"). Dropped when it isn't theirs.
    ///   - justCreated: the preselected customer was made just now (New customer's "Save and book a
    ///     job"), so the property made from their address is not picked as the job's site.
    ///   - owedProperty: that property, when it didn't save; booking tries it again and says how.
    init(preselected: Customer? = nil, locationID: String? = nil, justCreated: Bool = false,
         owedProperty: NewCustomerSave.Owed? = nil) {
        var initial = FieldJobDraft(customerID: preselected?.id ?? "")
        if preselected != nil { initial.locationID = locationID }
        _draft = State(initialValue: initial)
        if let preselected {
            _knownNames = State(initialValue: [preselected.id: preselected.name])
            if justCreated { _createdCustomers = State(initialValue: [preselected.id]) }
            if owedProperty?.customer.id == preselected.id { _owedProperty = State(initialValue: owedProperty) }
        }
    }

    /// A place handed in must match a service address. Never substitute another one.
    /// Without a selection, take the customer's only service address. A customer made just now gets
    /// none: their one place is the property made from their address, and which field holds a job's
    /// site waits on BYR-1593 (their job shows it as the customer's only address on file).
    static func chosenLocation(_ chosen: String?, among locations: [ServiceLocationRecord], justCreated: Bool) -> String? {
        let sites = locations.filter(\.isJobSite)
        if let chosen { return sites.contains { $0.id == chosen } ? chosen : nil }
        return sites.count == 1 && !justCreated ? sites.first?.id : nil
    }

    static func canBook(_ request: FieldJobCreate, among locations: [ServiceLocationRecord], organizationID: String?) -> Bool {
        guard let id = request.locationId else { return true }
        return locations.contains {
            $0.id == id && $0.isJobSite && $0.customerId == request.customerId && $0.organizationId == organizationID
        }
    }

    private var siteContext: String? {
        guard !draft.customerID.isEmpty, canReadCustomers, let organizationID = session.activeOrganization?.id else { return nil }
        return JobLocationPolicy.context(generation: session.generation, authorityRevision: session.authorityRevision,
                                         policyVersion: session.policyVersion ?? 0, canView: true,
                                         organizationID: organizationID, customerID: draft.customerID)
    }

    /// Something booked part-way can still be sent again: a time or technician that didn't save, or
    /// a property that trying again can add.
    private var retryLeft: Bool {
        guard savedEarlier != .otherCustomer else { return false }
        return (canAssign && when != nil && !timeSaved) || (canAssign && tech != nil && !techSaved) || owedProperty?.retryable == true
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                topBar
                ScrollViewReader { reader in
                ScrollView {
                    // Paper 75: the job's title and description lead, then a chip for each thing still
                    // to set (customer, schedule, assignee), then each one's own section.
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(alignment: .leading, spacing: 10) {
                            composerHead
                            composerChips(reader)
                        }
                        .padding(.top, 6)
                        KeptWithoutSignalNote(words: "No signal. The job is kept on this phone and booked when you\u{2019}re back online.")
                        callerSection.id("book-job-caller-section")
                        if !draft.customerID.isEmpty || addingCustomer { addressSection }
                        if canAssign {
                            whenSection.id("book-job-when")
                            techSection.id("book-job-tech")
                        }
                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(Theme.font(13))
                                .foregroundStyle(Theme.destructive)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("new-job-error")
                            if savedJob != nil && retryLeft {
                                Button("Try again") { Task { await book() } }
                                    .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.brandText)
                                    .frame(minHeight: 44)
                                    .disabled(busy)
                            }
                            if let savedJob, session.can("job.view", feature: "jobs") {
                                Button("Open the job") { createdJobID = savedJob.id }
                                    .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.brandText)
                                    .frame(minHeight: 44)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.gutter).padding(.vertical, 8).padding(.bottom, 12)
                    // Redesign phase 3: result lists and the chosen customer sit on grouped wells.
                    .environment(\.paperGroupedWells, true)
                }
                .scrollDismissesKeyboard(.interactively)
                #if DEBUG
                .task {
                    // Design preview: `--paper-preview-scroll-end` shows the When and Tech sections.
                    guard PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-scroll-end") else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    reader.scrollTo("book-job-tech", anchor: .bottom)
                }
                #endif
                }
            }
            .foregroundStyle(Theme.foreground).background(Theme.canvas).buttonStyle(.plain)
            // Paper 75: the one commit is the brand circle in the header, so typing never hides it.
            .toolbar(.hidden, for: .navigationBar)
            .onAppear(perform: start)
            .onChange(of: draft.customerID) { _, _ in callerProblem = nil; needsSiteChoice = false }
            .onChange(of: newName) { _, _ in callerProblem = nil }
            .onChange(of: draft.title) { _, _ in titleProblem = nil }
            .onChange(of: dayChoice) { _, _ in timeProblem = nil }
            .onChange(of: preset) { _, _ in timeProblem = nil }
            .task(id: session.generation) { await loadLists() }
            .task(id: siteContext) { await loadLocations() }
            .task(id: CustomerPhoneLookup.digits(query)) { phoneMatch = await lookup(query) }
            .task(id: CustomerPhoneLookup.digits(newPhone)) {
                let found = await lookup(newPhone)
                newLookup = found.map(CustomerPhoneLookup.found) ?? .notApplicable
            }
            .sheet(isPresented: $browsing) { SheetSurface {
                CustomerPickerSheet(selectedID: draft.customerID, canCreate: false, onNew: { _ in }) { id in
                    select(id); browsing = false
                }
            } }
            .sheet(isPresented: $showFullCustomer) { SheetSurface {
                NewCustomerSheet(initialName: newName, initialPhone: newPhone, initialAddress: newAddress) { customer in
                    knownNames[customer.id] = customer.name
                    // Not in the list read when this sheet opened: made just now ("Use" an existing one is listed).
                    if !records.contains(where: { $0.id == customer.id }) { createdCustomers.insert(customer.id) }
                    select(customer.id)
                }
            } }
            .thorbisDestination(isPresented: createdJobRoute) {
                if let createdJobID { JobDetailView(jobId: createdJobID) }
            }
            .thorbisDestination(for: Customer.self) { CustomerDetailView(customer: $0) }
            .thorbisDestination(for: Job.self) { JobDetailView(jobId: $0.id) }
            .thorbisDestination(for: PaperRoute.self) { PaperRouteView(route: $0) }
        }
        .paperPageGround()
        // A swipe never throws away what was typed (MA-16).
        .interactiveDismissDisabled(busy || (savedJob == nil && hasTypedAnything))
    }

    private var hasTypedAnything: Bool {
        !draft.title.isEmpty || !draft.notes.isEmpty || !query.isEmpty || !newName.isEmpty || !newPhone.isEmpty || !newAddress.isEmpty
    }

    /// Paper 75's header: close on a card circle, the workspace on a 44pt card pill (its initial on
    /// a brand tile), and the commit as the brand circle with an up arrow.
    private var topBar: some View {
        let workspace = session.activeOrganization?.name ?? "Workspace"
        return HStack(spacing: 8) {
            Button { dismiss() } label: { CreamCircleLabel(symbol: "xmark") }
            .accessibilityLabel("Cancel new job").disabled(busy)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text(String(workspace.prefix(1)).uppercased())
                    .font(Theme.font(12, weight: .medium)).foregroundStyle(Theme.foreground)
                    .frame(width: 22, height: 22)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                Text(workspace).font(Theme.font(14, weight: .semibold)).lineLimit(1)
            }
            .padding(.leading, 8).padding(.trailing, 12).frame(height: 44)
            .background(Theme.panel, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("New job in \(workspace)")
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            commit
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
    }

    // MARK: Title, description and chips (Paper 75)

    /// The job's title in 28 Bold and its description in 16, both typed straight onto the canvas.
    private var composerHead: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $draft.title, prompt: .placeholder("Water heater leaking"), axis: .vertical)
                .font(Theme.heading()).tracking(-0.36)
                .lineLimit(1...3)
                .focused($focus, equals: .title)
                .accessibilityLabel("Job title")
                .disabled(locked)
            if draft.titleIsTooLong {
                FieldProblem(message: "Keep the job title to 200 characters.")
            } else if let titleProblem {
                FieldProblem(message: titleProblem)
            }
            TextField(text: $draft.notes,
                      prompt: .placeholder("What's the problem, where, anything the tech should know\u{2026}"),
                      axis: .vertical) { Text("Job description") }
                .font(Theme.font(16))
                .lineLimit(1...8)
                .focused($focus, equals: .notes)
                .accessibilityLabel("Job description")
                .disabled(locked)
            if draft.notesAreTooLong { FieldProblem(message: "Keep notes to 10,000 characters.") }
        }
    }

    /// One 40pt card chip per thing the job can carry. A set chip reads its value in the brand ink;
    /// a tap goes to that part of the form.
    private func composerChips(_ reader: ScrollViewProxy) -> some View {
        let customerName = draft.customerID.isEmpty ? nil : (match(for: draft.customerID)?.name ?? "Customer")
        return FlowRow(spacing: 8, lineSpacing: 4) {
            composerChip(customerName ?? "Customer", symbol: "person", isSet: customerName != nil,
                         spoken: customerName.map { "Customer, \($0)" } ?? "Customer, not chosen") {
                withAnimation { reader.scrollTo("book-job-caller-section", anchor: .top) }
                if draft.customerID.isEmpty && !addingCustomer { focus = .caller }
            }
            if canAssign {
                composerChip(scheduleChipTitle ?? "Schedule", symbol: "clock", isSet: scheduleChipTitle != nil,
                             spoken: scheduleChipTitle.map { "Schedule, \($0)" } ?? "Schedule, not set") {
                    focus = nil
                    withAnimation { reader.scrollTo("book-job-when", anchor: .top) }
                }
                composerChip(tech?.displayName ?? "Assignee", symbol: "person.badge.plus", isSet: tech != nil,
                             spoken: tech.map { "Assignee, \($0.displayName)" } ?? "Assignee, nobody yet") {
                    focus = nil
                    withAnimation { reader.scrollTo("book-job-tech", anchor: .top) }
                }
            }
        }
        // Paper sets the chips on the 16pt card margin; the title sits on the 20pt gutter.
        .padding(.horizontal, 16 - Theme.gutter)
    }

    /// "Today 10:30 AM", "Tomorrow", "Nov 21 1:00 PM"; nil until a day is chosen.
    private var scheduleChipTitle: String? {
        let dayWord: String
        switch dayChoice {
        case .notYet: return nil
        case .today: dayWord = "Today"
        case .tomorrow: dayWord = "Tomorrow"
        case .pick: dayWord = pickedDay.formatted(.companyTime.month(.abbreviated).day())
        }
        guard let when else { return dayWord }
        return "\(dayWord) \(when.clockTime)"
    }

    private func composerChip(_ title: String, symbol: String, isSet: Bool, spoken: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                PaperIcon(symbol == "clock" ? .newJobClock : symbol == "person" ? .newJobPerson : .newJobAssignee,
                          size: 14, color: isSet ? Theme.foreground : Theme.muted)
                Text(title).lineLimit(1)
            }
            .choiceChip(isOn: isSet)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(spoken)
    }

    // MARK: Who's calling

    private var everyone: [CallerMatch] {
        if !records.isEmpty {
            return records.filter { !$0.archived }.map { CallerMatch(id: $0.id, name: $0.name, phone: $0.phone, address: $0.address) }
        }
        return store.customers.filter { $0.archived != true }.map(CallerMatch.init)
    }

    private func match(for id: String) -> CallerMatch? {
        if let record = records.first(where: { $0.id == id }) {
            return CallerMatch(id: record.id, name: record.name, phone: record.phone, address: record.address)
        }
        if let customer = store.customers.first(where: { $0.id == id }) { return CallerMatch(customer) }
        return knownNames[id].map { CallerMatch(id: id, name: $0) }
    }

    private var lastJobs: [String: Job] { BookJobSearch.lastJobs(store.jobs) }

    /// Typed: up to six matches, a phone-lookup hit first. Empty: the customers with the latest jobs.
    private var shownMatches: [CallerMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let recentIDs = lastJobs.values.sorted { BookJobSearch.activity($0) > BookJobSearch.activity($1) }.compactMap(\.customerId)
            let recent = recentIDs.compactMap(match(for:)).prefix(4)
            if !recent.isEmpty { return Array(recent) }
            return Array(store.customers.filter { $0.archived != true }
                .sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") }.prefix(4).map(CallerMatch.init))
        }
        var found = BookJobSearch.matches(trimmed, in: everyone)
        if let phoneMatch, !found.contains(where: { $0.id == phoneMatch.id }) {
            found.insert(match(for: phoneMatch.id) ?? CallerMatch(id: phoneMatch.id, name: phoneMatch.name), at: 0)
        }
        return found
    }

    @ViewBuilder private var callerSection: some View {
        if let chosen = draft.customerID.isEmpty ? nil : (match(for: draft.customerID) ?? CallerMatch(id: draft.customerID, name: "Customer")) {
            PaperFormField("Who's calling?") { chosenCustomer(chosen) }
        } else if addingCustomer {
            newCustomerForm
        } else {
            VStack(alignment: .leading, spacing: 10) {
                PaperFormField("Who's calling?") {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.muted)
                            .accessibilityHidden(true)
                        TextField("", text: $query, prompt: .placeholder("Mike Reyes or (916) 555-0142"))
                            .font(Theme.font(16))
                            .textContentType(.name)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($focus, equals: .caller)
                            .accessibilityLabel("Who's calling? Search by name, phone or address")
                            .accessibilityIdentifier("book-job-caller")
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(Theme.muted)
                                    .frame(width: 32, height: 32).contentShape(Rectangle())
                            }
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .fieldWell()
                    if let callerProblem { FieldProblem(message: callerProblem) }
                    else { Text("Search by name, phone or street.").font(Theme.font(13)).foregroundStyle(Theme.muted) }
                }
                if let recordsProblem {
                    if recordsProblem.isConnectivityFailure {
                        // The customers saved on this phone stand in; what is not here is said.
                        Text(store.customers.isEmpty ? "No customers are saved on this phone yet. You can still add a new one."
                                                     : "No signal. These are the customers saved on this phone.")
                            .font(Theme.font(13)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        loadProblem("The customer list didn't load.", recordsProblem) { await loadCustomers() }
                    }
                }
                callerResults
            }
        }
    }

    @ViewBuilder private var callerResults: some View {
        let matches = shownMatches
        let typed = !query.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(typed ? (matches.isEmpty ? "No match" : "Matches") : "Recent customers")
                    .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.muted)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if canReadCustomers && !store.customers.isEmpty {
                    // A 44pt target for a gloved thumb; the words stay quiet.
                    Button { browsing = true } label: {
                        Text("All customers").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.brandText)
                            .frame(minHeight: 44).padding(.horizontal, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 4)
            PaperCard {
                VStack(spacing: 0) {
                    ForEach(matches) { person in
                        // The Customers list's row: tinted initials, the name in semibold, where and the last job.
                        Button { select(person.id) } label: {
                            CustomerListRowContent(name: person.name, detail: person.detail, meta: lastJobLine(person.id))
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityHint("Books the job for \(person.name)")
                        if canCreateCustomer || person.id != matches.last?.id {
                            WellDivider(leading: CustomerListRowContent.dividerInset)
                        }
                    }
                    if canCreateCustomer {
                        Button { startNewCustomer() } label: {
                            PaperListRow(leading: .icon("person.badge.plus"),
                                         title: typed ? "New customer \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D}" : "New customer",
                                         subtitle: "Name, phone and address, right here")
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityIdentifier("book-job-new-customer")
                    } else if matches.isEmpty {
                        Text(typed ? "No customer matches \u{201C}\(query)\u{201D}." : "No customers yet.")
                            .font(Theme.font(14)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 14)
                    }
                }
                .padding(.vertical, PaperCardMetrics.edge)
            }
        }
    }

    private func lastJobLine(_ customerID: String) -> String? {
        guard let job = lastJobs[customerID] else { return nil }
        let when = relativeDay(job.scheduledFor ?? job.createdAt)
        return when.isEmpty ? "Last job: \(job.title)" : "Last job: \(job.title) · \(when)"
    }

    private func chosenCustomer(_ person: CallerMatch) -> some View {
        // At accessibility sizes Change sits under the caller so the name and street keep the width.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return PaperCard(padding: 0) {
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(Theme.font(16, weight: .medium)).lineLimit(stacked ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    // Phone · street on one line when both fit; otherwise each on its own, so a street
                    // never breaks between its number and its name.
                    let parts = [person.phone, person.address].compactMap({ $0 }).filter({ !$0.isEmpty })
                    if !parts.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(parts.joined(separator: " · ")).fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(parts, id: \.self) { Text($0).lineLimit(stacked ? nil : 2).fixedSize(horizontal: false, vertical: true) }
                            }
                        }
                        .font(Theme.font(14)).foregroundStyle(Theme.muted)
                    }
                    if let last = lastJobLine(person.id) {
                        Text(last).font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(stacked ? nil : 1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !stacked { Spacer(minLength: 8) }
                if savedJob == nil {
                    Button {
                        draft.customerID = ""
                        draft.locationID = nil
                        locations = []
                        locationsLoaded = false
                        focus = .caller
                    } label: {
                        // The frame sits on the label so the whole 44pt is the target (was the 17pt word).
                        Text("Change").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.brandText)
                    .disabled(busy)
                    .accessibilityLabel("Change customer")
                }
            }
            .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 10)
            .accessibilityElement(children: .contain)
        }
    }

    private var newCustomerForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("New customer").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                Spacer()
                Button("Search instead") { addingCustomer = false; focus = .caller }
                    .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.brandText).frame(minHeight: 32)
                    .disabled(busy)
            }
            .padding(.horizontal, 4).padding(.bottom, -6)
            inlineField("Name", text: $newName, prompt: "Danielle Marlowe", focus: .newName, problem: callerProblem)
                .textContentType(.name).submitLabel(.next).onSubmit { focus = .newPhone }
            inlineField("Phone", text: $newPhone, prompt: "(555) 014-2276", focus: .newPhone)
                .textContentType(.telephoneNumber).keyboardType(.phonePad)
            if case .found(let existing) = newLookup { existingCustomerNotice(existing) }
            inlineField("Service address", text: $newAddress, prompt: "412 Birchwood Ln, Sacramento", focus: .newAddress)
                .textContentType(.fullStreetAddress).submitLabel(.next).onSubmit { focus = .title }
            // Email, account type and how they like to be reached stay one tap away.
            Button { showFullCustomer = true } label: {
                Text("More details (email, account, prefers)…").font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.brandText)
                    .frame(minHeight: 36)
            }
            .disabled(busy)
            if !NewCustomerSave.nameFits(newName) {
                FieldProblem(message: "Keep the name to 200 characters.")
            }
        }
        .disabled(locked)
    }

    private func inlineField(_ label: String, text: Binding<String>, prompt: String, focus field: Focus, problem: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField("", text: text, prompt: .placeholder(prompt))
                .font(Theme.font(16))
                .focused($focus, equals: field)
                .accessibilityLabel(label)
                .fieldWell()
            if let problem { FieldProblem(message: problem) }
        }
    }

    /// This number already belongs to someone: offer them instead of a duplicate.
    private func existingCustomerNotice(_ existing: Customer) -> some View {
        PaperCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(existing.name) already has this number").font(Theme.font(14, weight: .medium))
                Text("Use their record so the job and history stay in one place.").font(Theme.font(13)).foregroundStyle(Theme.muted)
                Button {
                    knownNames[existing.id] = existing.name
                    addingCustomer = false
                    select(existing.id)
                } label: {
                    Text("Use \(existing.name)").font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.foreground)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    // MARK: Where

    @ViewBuilder private var addressSection: some View {
        PaperFormField("Service address") {
            if draft.customerID.isEmpty {
                // A new customer: the typed address is saved with them, as their first property.
                Text(newAddress.trimmingCharacters(in: .whitespaces).isEmpty
                     ? "Add an address above, or set it on the job later."
                     : "\(newAddress.trimmingCharacters(in: .whitespaces)). Saved with the new customer.")
                    .font(Theme.font(14)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 4)
            } else if !canReadCustomers {
                Text("Your role can't read customer addresses; the job is booked without one.")
                    .font(Theme.font(14)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
            } else if let locationsProblem, locationsProblem.isConnectivityFailure {
                Text("This customer\u{2019}s addresses aren\u{2019}t on this phone. Book the job now and set its address when you have signal.")
                    .font(Theme.font(14)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let locationsProblem {
                loadProblem("This customer's addresses didn't load.", locationsProblem) { await loadLocations() }
            } else if !locationsLoaded {
                SkeletonRows(count: 1, inset: 0)
            } else if locations.isEmpty {
                Text("No service address on file. Add one on the customer and set it on the job.")
                    .font(Theme.font(14)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
            } else {
                PaperCard {
                    VStack(spacing: 0) {
                        ForEach(locations) { place in
                            let chosen = draft.locationID == place.id
                            Button {
                                draft.locationID = chosen ? nil : place.id
                                needsSiteChoice = false
                            } label: {
                                PaperListRow(title: place.address, subtitle: place.label) {
                                    if chosen {
                                        Image(systemName: "checkmark").font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.brandText).accessibilityHidden(true)
                                    }
                                }
                            }
                            .buttonStyle(RowPressStyle())
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .disabled(locked)
                        }
                    }
                    .padding(.vertical, PaperCardMetrics.edge)
                }
            }
            if needsSiteChoice || (draft.locationID != nil && (locationsProblem != nil || !canReadCustomers)) {
                FieldProblem(message: "We can\u{2019}t verify that job site. Choose a service address or leave it off this job.")
                Button("Leave address off this job") {
                    draft.locationID = nil
                    needsSiteChoice = false
                    error = nil
                }
                .frame(minHeight: 44)
                .disabled(locked)
            }
        }
    }

    // MARK: When

    private var day: Date? {
        let calendar = Calendar.company
        switch dayChoice {
        case .notYet: return nil
        case .today: return calendar.startOfDay(for: .now)
        case .tomorrow: return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now))
        case .pick: return calendar.startOfDay(for: pickedDay)
        }
    }

    private var when: Date? {
        guard let day else { return nil }
        if showsCustomTime {
            let parts = Calendar.company.dateComponents([.hour, .minute], from: customTime)
            return JobScheduleSelection.date(on: day, hour: parts.hour ?? 9, minute: parts.minute ?? 0)
        }
        guard let preset, Self.presets.indices.contains(preset) else { return nil }
        return JobScheduleSelection.date(on: day, hour: Self.presets[preset].hour, minute: Self.presets[preset].minute)
    }

    private var whenSection: some View {
        PaperFormField("When", note: "Optional") {
            ThorbisSegmented(options: [(DayChoice.notYet, "Not yet"), (.today, "Today"), (.tomorrow, "Tomorrow"), (.pick, "Pick day")],
                             selection: Binding(get: { dayChoice }, set: { dayChoice = $0; timeSaved = false; dropPastPreset() }))
                .disabled(busy || timeSaved)
            if let timeProblem { FieldProblem(message: timeProblem) }
            if dayChoice == .pick {
                DatePicker("Day", selection: $pickedDay, in: Calendar.company.startOfDay(for: .now)..., displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(Theme.brand)
                    .accessibilityLabel("Choose the day")
                    .disabled(busy || timeSaved)
            }
            if let day {
                Text("Arrival · 2 hr window").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                    .padding(.top, 6).accessibilityHidden(true)
                CompanyTimeNote()
                PaperCard {
                    VStack(spacing: 0) {
                        ForEach(Self.presets.indices, id: \.self) { index in timeRow(index, on: day) }
                        if showsCustomTime {
                            HStack {
                                Text("Other time").font(Theme.font(16, weight: .medium))
                                Spacer()
                                DatePicker("Other time", selection: $customTime, displayedComponents: .hourAndMinute)
                                    .labelsHidden().datePickerStyle(.compact)
                                    .accessibilityLabel("Choose a start time")
                                Image(systemName: "checkmark").font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(Theme.brandText).accessibilityHidden(true)
                            }
                            .padding(.horizontal, PaperCardMetrics.inset).frame(minHeight: 52)
                        } else {
                            Button { showsCustomTime = true; preset = nil; timeSaved = false } label: {
                                Text("Other time…").font(Theme.font(16, weight: .medium))
                                    .padding(.horizontal, PaperCardMetrics.inset)
                                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                        }
                    }
                    .padding(.vertical, PaperCardMetrics.edge)
                }
                .disabled(busy || timeSaved)
                if when == nil {
                    Text("Pick an arrival time, or choose Not yet.").font(Theme.font(13)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                }
            }
        }
    }

    private func timeRow(_ index: Int, on day: Date) -> some View {
        let option = Self.presets[index]
        let start = JobScheduleSelection.date(on: day, hour: option.hour, minute: option.minute)
        let past = start.map { $0 < .now } ?? true
        let chosen = preset == index && !showsCustomTime
        let label = start?.tradeTime ?? "\(option.hour):\(String(format: "%02d", option.minute))"
        return Button { preset = index; showsCustomTime = false; timeSaved = false } label: {
            HStack {
                Text(label).font(Theme.font(16, weight: .medium)).monospacedDigit()
                    .foregroundStyle(past ? Theme.muted : Theme.foreground)
                if past { Text("· passed").font(Theme.font(14)).foregroundStyle(Theme.muted) }
                Spacer()
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.brandText).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, PaperCardMetrics.inset).frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(past)
        .accessibilityLabel("\(label), two hour arrival window")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// Switching to Today drops a chosen time that has already gone by.
    private func dropPastPreset() {
        guard let day, let preset, let start = JobScheduleSelection.date(on: day, hour: Self.presets[preset].hour,
                                                                          minute: Self.presets[preset].minute), start < .now else { return }
        self.preset = nil
    }

    // MARK: Who goes

    @ViewBuilder private var techSection: some View {
        let load = day.map { BookJobSearch.load(store.jobs, on: $0) } ?? [:]
        let suggestion = day == nil ? nil : BookJobSearch.suggested(people, load: load)
        let ordered = people.sorted { lhs, rhs in
            if lhs == suggestion { return true }
            if rhs == suggestion { return false }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
        PaperFormField("Tech", note: day == nil ? "Optional · pick a day to see who's free" : "Optional") {
            PaperCard {
                VStack(spacing: 0) {
                    techRow(name: "No tech yet", detail: nil, suggested: false, chosen: tech == nil, placeholder: true) { tech = nil; techSaved = false }
                    ForEach(ordered) { person in
                        let count = load[person.userId] ?? 0
                        techRow(name: person.displayName,
                                detail: day == nil ? nil : count == 0 ? "Free that day" : "\(count) job\(count == 1 ? "" : "s") that day",
                                suggested: person == suggestion, chosen: tech == person) { tech = person; techSaved = false }
                    }
                }
                .padding(.vertical, PaperCardMetrics.edge)
            }
            .disabled(busy || techSaved)
            if let peopleProblem, peopleProblem.isConnectivityFailure {
                Text("The team isn\u{2019}t saved on this phone yet. Pick a tech on the job when you have signal.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let peopleProblem {
                loadProblem("The team list didn't load.", peopleProblem) { await loadPeople() }
            } else if people.isEmpty {
                Text("Loading the team…").font(Theme.font(13)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
            }
        }
    }

    private func techRow(name: String, detail: String?, suggested: Bool, chosen: Bool, placeholder: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if placeholder {
                    Image(systemName: "person.crop.circle.badge.questionmark").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.muted).frame(width: 30, height: 30).background(Theme.fill, in: Circle())
                        .accessibilityHidden(true)
                } else {
                    Avatar(name: name, size: 30)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                    if let detail { Text(detail).font(Theme.font(14)).foregroundStyle(Theme.muted).monospacedDigit() }
                }
                Spacer(minLength: 8)
                if suggested {
                    Text("Suggested").font(Theme.font(12, weight: .medium)).foregroundStyle(Theme.muted)
                }
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.brandText).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, PaperCardMetrics.inset).frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel([name, detail, suggested ? "Suggested, fewest jobs that day" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    // MARK: Commit

    private var newCustomerValid: Bool {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && NewCustomerSave.nameFits(name) && NewCustomerSave.phoneFits(newPhone)
            && NewCustomerSave.addressFits(newAddress)
    }

    private var canBook: Bool {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = !draft.customerID.isEmpty || (addingCustomer && newCustomerValid && canCreateCustomer)
        let timeOK = !canAssign || dayChoice == .notYet || when != nil
        return who && !title.isEmpty && !draft.titleIsTooLong && !draft.notesAreTooLong && timeOK
            && session.can("job.create", feature: "jobs")
    }

    /// The one commit is never pre-disabled (design.thorbis.com "Don't lock the commit"): pressed
    /// with something missing, it says what under the field. Paper 75 draws it as the header's
    /// brand circle with an up arrow; while saving the arrow gives way to a turning mark.
    private var commit: some View {
        let allowed = session.can("job.create", feature: "jobs")
        return Button {
            if savedJob == nil && !canBook { showProblems(); return }
            Task { await book() }
        } label: {
            ZStack {
                CreamCircleLabel(symbol: savedJob == nil ? "arrow.up" : "arrow.clockwise", ink: true)
                    .opacity(busy ? 0 : 1)
                if busy {
                    ProgressView()
                        .frame(width: 44, height: 44)
                        .tint(Theme.onInk).background(Theme.ink, in: Circle())
                }
            }
            .opacity(allowed ? 1 : 0.4)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(savedJob == nil ? "Book job" : "Try saving again")
        .accessibilityIdentifier("book-job-commit")
        .disabled(busy || !allowed)
    }

    /// Says what's missing under each field, and moves to the first one.
    private func showProblems() {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.customerID.isEmpty {
            if addingCustomer {
                callerProblem = !canCreateCustomer ? "Your role can't add customers. Search for one instead."
                    : newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Add the caller's name, like Danielle Marlowe." : nil
            } else {
                callerProblem = "Pick who's calling, or add them as a new customer."
            }
        } else { callerProblem = nil }
        titleProblem = title.isEmpty ? "Say what's wrong, like \u{201C}AC not cooling.\u{201D}" : nil
        timeProblem = canAssign && dayChoice != .notYet && when == nil ? "Pick an arrival time, or choose Not yet." : nil
        if callerProblem == nil, draft.customerID.isEmpty, addingCustomer {
            if !NewCustomerSave.phoneFits(newPhone) { callerProblem = "Keep the phone number to 30 characters." }
            else if !NewCustomerSave.addressFits(newAddress) { callerProblem = "Keep the address to 500 characters." }
        }
        if callerProblem == nil, titleProblem == nil, timeProblem == nil, !draft.titleIsTooLong, !draft.notesAreTooLong {
            // Nothing in a field explains it: say so where the page's problems go.
            error = session.can("job.create", feature: "jobs") ? "This job can't be booked yet. Check each field above." : "Your role can't book jobs."
        }
        if callerProblem != nil { focus = addingCustomer ? .newName : .caller }
        else if titleProblem != nil { focus = .title }
    }

    // MARK: Actions

    private func start() {
        // Paper 75: the composer opens with the caret in the title.
        if draft.title.isEmpty { focus = .title } else if draft.customerID.isEmpty { focus = .caller }
        #if DEBUG
        if PaperPreview.enabled && PaperPreview.screen == "book-job" { query = "Mar" }
        // `--paper-preview-form-errors`: Book job pressed with the form blank, so the field errors show.
        if PaperPreview.enabled && ProcessInfo.processInfo.arguments.contains("--paper-preview-form-errors") {
            query = ""
            showProblems()
            focus = nil
        }
        if PaperPreview.enabled && PaperPreview.screen == "book-job-filled" {
            select(PaperPreview.customerID)
            draft.title = "AC not cooling"
            dayChoice = .today
            showsCustomTime = true
            customTime = Calendar.company.date(byAdding: .hour, value: 2, to: NewJobSheet.nextHour()) ?? customTime
            focus = nil
        }
        #endif
    }

    private func select(_ id: String) {
        draft.customerID = id
        draft.locationID = nil
        addingCustomer = false
        locations = []
        locationsLoaded = false
        query = ""
        error = nil
        focus = draft.title.isEmpty ? .title : nil
    }

    private func startNewCustomer() {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // A typed number seeds the phone; anything else seeds the name.
        if !typed.isEmpty && typed.filter(\.isNumber).count >= 7 && typed.filter(\.isLetter).isEmpty {
            newPhone = typed
        } else if !typed.isEmpty {
            newName = typed
        }
        addingCustomer = true
        focus = newName.isEmpty ? .newName : .newPhone
    }

    private func loadLists() async {
        async let team: Void = loadPeople()
        async let customers: Void = loadCustomers()
        _ = await (team, customers)
    }

    private func loadPeople() async {
        peopleProblem = nil
        guard canAssign else { people = []; return }
        let generation = session.generation
        do {
            let team = try await api.fieldAssignees()
            guard session.generation == generation, !Task.isCancelled else { return }
            people = team
        } catch {
            guard session.generation == generation, !Task.isCancelled else { return }
            people = []
            peopleProblem = error
        }
    }

    private func loadCustomers() async {
        recordsProblem = nil
        guard canReadCustomers else { records = []; return }
        let generation = session.generation
        do {
            let customers = try await api.fieldCustomers()
            guard session.generation == generation, !Task.isCancelled else { return }
            let organizationID = session.activeOrganization?.id
            records = customers.filter { $0.organizationId == organizationID }
        } catch {
            guard session.generation == generation, !Task.isCancelled else { return }
            records = []
            recordsProblem = error
        }
    }

    /// A property or unit can suggest a site, but only this customer's current read can confirm it.
    private func loadLocations() async {
        locationsProblem = nil
        loadedSiteContext = nil
        locations = []
        locationsLoaded = false
        let customerID = draft.customerID
        guard let context = siteContext else { return }
        let organizationID = session.activeOrganization?.id
        do {
            let places = try await api.fieldLocations(customerID)
            guard siteContext == context, !Task.isCancelled else { return }
            locations = places.filter { $0.customerId == customerID && $0.organizationId == organizationID && $0.isJobSite }
            loadedSiteContext = context
            locationsLoaded = true
            if !needsSiteChoice {
                let chosen = Self.chosenLocation(draft.locationID, among: locations, justCreated: createdCustomers.contains(customerID))
                needsSiteChoice = draft.locationID != nil && chosen == nil
                draft.locationID = chosen
            }
        } catch {
            guard siteContext == context, !Task.isCancelled else { return }
            locationsProblem = error
        }
    }

    /// What didn't load, why, and Try again. Trying a refused permission again only refuses again.
    private func loadProblem(_ what: String, _ error: Error, retry: @escaping () async -> Void) -> some View {
        ErrorBanner(message: "\(what) \(error.plainMessage())",
                    action: ProblemKind(error) == .forbidden ? nil : ErrorBanner.Action(title: "Try again", run: retry), outer: 0)
    }

    /// The server's phone lookup for a typed number (7+ digits). Never blocks booking.
    private func lookup(_ phone: String) async -> Customer? {
        guard CustomerPhoneLookup.digits(phone).count >= 7, canReadCustomers else { return nil }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return nil }
        if case .found(let customer) = (try? await api.lookupCustomer(phone: phone)) ?? .unknown {
            knownNames[customer.id] = customer.name
            return customer
        }
        // Without signal the customers saved on this phone can still tell.
        return CustomerPhoneLookup.saved(phone, in: store.customers)
    }

    private static func nextHour() -> Date {
        let calendar = Calendar.company
        let next = calendar.date(byAdding: .hour, value: 1, to: .now) ?? .now
        return calendar.date(bySetting: .minute, value: 0, of: next) ?? next
    }

    private var createdJobRoute: Binding<Bool> {
        Binding(
            get: { createdJobID != nil },
            set: { isPresented in
                guard !isPresented, createdJobID != nil else { return }
                createdJobID = nil
                dismiss()
            }
        )
    }

    private func book() async {
        guard !busy, session.can("job.create", feature: "jobs") else { return }
        let sessionGeneration = session.generation
        let organizationID = session.activeOrganization?.id
        func stillHere() -> Bool { session.generation == sessionGeneration && session.activeOrganization?.id == organizationID }
        // Without signal, or once it is lost on the way, the rest of the booking waits on this phone:
        // the queue sends the customer, then the job, then its time and tech.
        let policyVersion = session.policyVersion ?? 0
        var waits = session.isOffline || outbox.waitingRecords.holds(draft.customerID) || outbox.waitingRecords.holds(savedJob?.id)
        error = nil
        busy = true
        defer { busy = false }
        focus = nil
        do {
            // 1. A new caller becomes a customer first (once; a retry reuses them), and their address
            //    their first property. The job is booked either way, without that property as its
            //    site (BYR-1593); a property that didn't save is said at the end and tried again.
            if draft.customerID.isEmpty {
                guard addingCustomer, newCustomerValid, canCreateCustomer else { return }
                func clean(_ value: String) -> String? {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
                let body = NewCustomerRequest(name: newName.trimmingCharacters(in: .whitespacesAndNewlines),
                                              phone: clean(newPhone), address: clean(newAddress), accountType: "residential")
                let access = NewCustomerSave.Access(session: session)
                var outcome: NewCustomerSave.Outcome
                if waits {
                    outcome = try NewCustomerSave.keep(body, key: customerKey.value, since: customerKey.mayBeSavedSince, outbox: outbox,
                                                       policyVersion: policyVersion, access: access)
                } else {
                    let started = Date()
                    customerKey.sending(body, now: started)
                    do {
                        outcome = try await NewCustomerSave.run(body, key: customerKey, api: api, access: access, currentAuthority: { stillHere() })
                        outcome = NewCustomerSave.keepingOwed(outcome, outbox: outbox, policyVersion: policyVersion)
                    } catch {
                        // Looked for first even when it seems never to have left: a phone can't be sure of that.
                        let since = customerKey.mayBeSavedSince ?? started
                        customerKey.failed(with: error)
                        guard error.isConnectivityFailure, stillHere() else { throw error }
                        outcome = try NewCustomerSave.keep(body, key: customerKey.value, since: since, outbox: outbox,
                                                           policyVersion: policyVersion, access: access)
                        waits = true
                    }
                }
                guard stillHere() else { return }
                customerKey = NewRecordKey()
                let customer = outcome.customer
                createdCustomers.insert(customer.id)
                knownNames[customer.id] = customer.name
                draft.customerID = customer.id
                addingCustomer = false
                owedProperty = outcome.owed
                if outcome.savedEarlier {
                    // They are the caller now, as saved. The job waits until the person has seen that.
                    self.error = NewCustomerSave.savedEarlierNotice(customer) + " If they\u{2019}re the right customer, book the job. If not, tap Change."
                    return
                }
            } else if let owed = owedProperty, owed.customer.id == draft.customerID, owed.retryable {
                let outcome = try await NewCustomerSave.add(owed, api: api, access: NewCustomerSave.Access(session: session),
                                                            currentAuthority: { stillHere() })
                owedProperty = NewCustomerSave.keepingOwed(outcome, outbox: outbox, policyVersion: policyVersion).owed
                guard stillHere() else { return }
            }
            // 2. The job (once; a failed time or tech retries on the same job).
            let job: JobRecord
            if let savedJob {
                job = savedJob
            } else {
                guard let request = draft.request else { return }
                let verified = loadedSiteContext != nil && loadedSiteContext == siteContext ? locations : []
                guard !needsSiteChoice, Self.canBook(request, among: verified, organizationID: organizationID) else {
                    error = "Check the service address before booking this job."
                    return
                }
                func keep(since: Date?) throws -> JobRecord {
                    guard let kept = outbox.keepJob(request, key: jobKey.value, policyVersion: policyVersion, since: since) else {
                        throw Problem(title: "Not saved", status: nil, detail: FieldOutbox.notKeptWords)
                    }
                    waits = true
                    return kept
                }
                if waits {
                    job = try keep(since: jobKey.mayBeSavedSince)
                } else {
                    let started = Date()
                    do {
                        job = try await api.createFieldJob(request, key: jobKey.sending(request, now: started))
                    } catch {
                        // Looked for first even when it seems never to have left: a phone can't be sure of that.
                        let since = jobKey.mayBeSavedSince ?? started
                        jobKey.failed(with: error)
                        guard error.isConnectivityFailure, stillHere() else { throw error }
                        job = try keep(since: since)
                    }
                }
                savedJob = job
                if jobKey.mayHoldEarlierFacts(than: request), !request.matches(job) {
                    // An earlier try saved this job before the form changed (`NewRecordKey`).
                    savedEarlier = request.isFor(job.customerId) ? .sameCustomer : .otherCustomer
                }
            }
            guard stillHere() else { return }
            if savedEarlier == .otherCustomer {
                // The time and technician are for the customer in the form, not for the saved job's.
                let name = match(for: job.customerId)?.name
                error = "A job for \(name ?? "another customer") was already saved from your first try, before you changed the customer. Open it to change or cancel it, then book this one from a new form."
                return
            }
            // 3. When and who, each only when chosen.
            var failed: [String] = []
            if canAssign, let when, !timeSaved,
               let request = JobScheduleSelection.request(for: job, selectedDate: when, timeZone: .company) {
                func keep() -> Bool {
                    waits = true
                    return outbox.enqueue(.schedule(SchedulePayload(jobId: job.id, request: request)), policyVersion: policyVersion) != nil
                }
                do {
                    if waits { timeSaved = keep() } else {
                        _ = try await api.scheduleFieldJob(job.id, request: request)
                        timeSaved = true
                    }
                } catch is CancellationError { return } catch { timeSaved = error.isConnectivityFailure && stillHere() && keep() }
                if !timeSaved { failed.append("time") }
            }
            if canAssign, let tech, !techSaved {
                func keep() -> Bool {
                    waits = true
                    return outbox.enqueue(.assign(AssignPayload(jobId: job.id, userId: tech.userId, expected: .unassigned)), policyVersion: policyVersion,
                                          label: tech.displayName) != nil
                }
                do {
                    if waits { techSaved = keep() } else {
                        _ = try await api.assignFieldJob(job.id, request: FieldAssignRequest(userId: tech.userId, expected: .unassigned))
                        techSaved = true
                    }
                } catch is CancellationError { return } catch { techSaved = error.isConnectivityFailure && stillHere() && keep() }
                if !techSaved { failed.append("technician") }
            }
            if !waits { _ = await store.refresh(api) } else { outbox.sendNow(api: api, session: session) }
            guard stillHere() else { return }
            let owedNotice = owedProperty.flatMap { $0.customer.id == job.customerId ? $0.notice : nil }
            let earlierNotice = savedEarlier == nil ? nil
                : "This job was already saved from your first try. What you changed after that in its title, address or notes isn\u{2019}t on it. Open the job to change it."
            if !failed.isEmpty || owedNotice != nil || earlierNotice != nil {
                let parts: [String?] = [failed.isEmpty ? nil : "The job was booked, but the \(failed.joined(separator: " and ")) didn't save. Tap Try again, or open the job to set it there.",
                                        owedNotice, earlierNotice]
                error = parts.compactMap { $0 }.joined(separator: " ")
                // Said once, with nothing left to save: pressing again opens the job.
                if failed.isEmpty && owedNotice == nil { savedEarlier = nil }
                return
            }
            if session.can("job.view", feature: "jobs") { createdJobID = job.id } else { dismiss() }
        } catch is CancellationError {} catch {
            // The server's words for the job's title, as the web shows them; the sheet has one error line.
            // A refusal of the form never shows "validation failed:"; any other refusal keeps its own words.
            self.error = NewCustomerSave.refusalMessage(error, field: "title")
        }
    }
}
