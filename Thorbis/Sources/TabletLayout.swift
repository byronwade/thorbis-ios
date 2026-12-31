import SwiftUI

// MARK: - Keyboard

/// What a hardware-keyboard command asks the shell showing to do. Posted by `KeyboardCommands`;
/// the iPad layout and the phone layout each answer it with their own Search and creates.
enum KeyboardCommand: Equatable {
    case search, newJob, create
    /// iPad only: ⌃⌘S shows or hides the sidebar; ⌘1…⌘9 open the sidebar's places in order.
    case toggleSidebar, place(Int)
    static let notification = Notification.Name("ThorbisKeyboardCommand")
    @MainActor func post() { NotificationCenter.default.post(name: Self.notification, object: Box(command: self)) }
    init?(_ note: Notification) {
        guard let box = note.object as? Box else { return nil }
        self = box.command
    }
    private final class Box: NSObject {
        let command: KeyboardCommand
        init(command: KeyboardCommand) { self.command = command }
    }
}

/// The iPad sidebar's places, in order, while the iPad layout shows: the Go menu's ⌘1…⌘9.
struct TabletPlacesKey: FocusedValueKey { typealias Value = [String] }
extension FocusedValues {
    var tabletPlaces: [String]? {
        get { self[TabletPlacesKey.self] }
        set { self[TabletPlacesKey.self] = newValue }
    }
}

/// ⌘F / ⌘K search, ⌘N new job, ⇧⌘N create, at every window size (sidebar, Slide Over, Split View).
/// On the iPad layout a Go menu adds ⌃⌘S (sidebar) and ⌘1…⌘9 (places). Scene commands rather than
/// hidden buttons in the view, so nothing invisible lands in the accessibility tree.
struct KeyboardCommands: Commands {
    @FocusedValue(\.tabletPlaces) private var tabletPlaces

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New job") { KeyboardCommand.newJob.post() }.keyboardShortcut("n", modifiers: .command)
            Button("Create…") { KeyboardCommand.create.post() }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
        // Search sits in a menu of our own: placed after the system's text editing, ⌘F did not
        // reach the app in the simulator (⌘K beside it did). Here both do, on iPhone and iPad.
        CommandMenu("Go") {
            Button("Search") { KeyboardCommand.search.post() }.keyboardShortcut("f", modifiers: .command)
            Button("Search everything") { KeyboardCommand.search.post() }.keyboardShortcut("k", modifiers: .command)
            if let tabletPlaces {
                Divider()
                Button("Toggle sidebar") { KeyboardCommand.toggleSidebar.post() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                ForEach(Array(tabletPlaces.prefix(9).enumerated()), id: \.offset) { index, title in
                    Button(title) { KeyboardCommand.place(index).post() }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }
        }
    }
}

// MARK: - Split selection

/// Set by the iPad's split columns. When present, list rows select into the detail column
/// beside them instead of pushing; on iPhone it is nil and rows push as before.
struct PaperSplitSelection {
    var selectedID: String?
    var select: (_ id: String, _ value: AnyHashable) -> Void
}

extension EnvironmentValues {
    @Entry var paperSplit: PaperSplitSelection? = nil
    /// The iPad detail column's readable width. Nil on iPhone, where screens fill the width.
    @Entry var paperReadableWidth: CGFloat? = nil
}

/// The selection fill for a chosen row: the neutral step, inset inside the row's sheet.
private struct SplitSelectedFill: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        content.background {
            if selected { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.chosen).padding(3) }
        }
    }
}

/// A list row that pushes `value` on iPhone and selects it into the detail column on iPad.
struct PaperSplitLink<Value: Hashable, Label: View>: View {
    let id: String
    let value: Value
    @ViewBuilder var label: () -> Label
    @Environment(\.paperSplit) private var split

    var body: some View {
        if let split {
            let selected = split.selectedID == id
            Button { split.select(id, AnyHashable(value)) } label: {
                label().modifier(SplitSelectedFill(selected: selected))
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            NavigationLink(value: value) { label() }
        }
    }
}

/// The same for rows that push a destination view on iPhone (estimates, invoices).
struct PaperSplitDestinationLink<Destination: View, Label: View>: View {
    let id: String
    let value: AnyHashable
    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var label: () -> Label
    @Environment(\.paperSplit) private var split

    var body: some View {
        if let split {
            let selected = split.selectedID == id
            Button { split.select(id, value) } label: {
                label().modifier(SplitSelectedFill(selected: selected))
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            NavigationLink { destination() } label: { label() }
        }
    }
}

/// Caps a screen at the iPad's readable width, centred on the cream ground. No-op on iPhone.
struct TabletReadable: ViewModifier {
    @Environment(\.paperReadableWidth) private var width

    func body(content: Content) -> some View {
        if let width {
            content
                .frame(maxWidth: width)
                .frame(maxWidth: .infinity)
                .background(Theme.canvas)
        } else {
            content
        }
    }
}

extension View {
    func tabletReadable() -> some View { modifier(TabletReadable()) }
}

extension TabletSection {
    /// Places with a list column beside their detail.
    var isSplit: Bool {
        switch self {
        case .schedule, .jobs, .customers, .place(.estimates), .place(.invoices): true
        default: false
        }
    }
}

/// What the person picked in a split's list: the id keys the detail, the value builds it.
struct TabletPick: Equatable {
    let id: String
    let value: AnyHashable
}

// MARK: - Tablet root

/// The iPad layout at regular width: a sidebar of places, a list column and a detail column.
/// Each column has its own navigation bar. Only the detail column has a NavigationStack with a
/// path; the list column's stack never pushes (rows select), so stacks are siblings, never nested.
struct TabletRoot: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var layout: MenuLayout
    @EnvironmentObject private var outbox: FieldOutbox
    @EnvironmentObject private var pendingMedia: PendingMediaStore
    @ObservedObject private var dayMoney = DayMoney.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var tab: TabletSection = .schedule
    /// Saved work's review, opened from the sidebar's "Saved on this phone" (the phone's gear row).
    @State private var reviewScope: SavedWorkScope?
    @State private var path = NavigationPath()
    @State private var picks: [TabletSection: TabletPick] = [:]
    @State private var scheduleRange = "Today"
    @State private var scheduleSelection: String?
    @StateObject private var addresses = JobAddressBook()
    /// Landscape: the person folded the sidebar away. Portrait: the sidebar is drawn over the columns.
    @State private var sidebarFolded = false
    @State private var sidebarOpen = false
    @State private var settledLaunchPlace = false

    @State private var search = false
    @State private var searchSeed = ""
    /// What a search action starts once the search sheet has closed (a sheet can't open over one leaving).
    @State private var afterSearch: (() -> Void)?
    @State private var settings = false
    @State private var workspace = false
    @State private var createJob = false
    @State private var newEstimate = false
    @State private var newCustomer = false
    @State private var createMenuOpen = false
    @State private var pendingCreate: (() -> Void)?
    #if DEBUG
    /// Screenshot-only sheets, the same ones the phone shell opens for these preview screens.
    @State private var previewInvoiceEditor = false
    @State private var previewInvoiceDetail = false
    @State private var previewEstimateRevision = false
    @State private var previewNewCustomer = false
    @State private var previewFormSheet: String?
    @State private var previewSignature = false
    @State private var previewNewEstimate = false
    #endif

    static let sidebarWidth: CGFloat = 280
    static let readableWidth: CGFloat = 720
    /// Paper T12E: places laid out in columns of figures (Money) get this much instead.
    static let wideWidth: CGFloat = 1040
    /// Schedule ranges that take the whole width, with no list column beside them.
    static let wideRanges: Set<String> = ["Week", "Board"]
    /// From here the sidebar sits beside the columns (iPad landscape); narrower, it slides over them.
    static let inlineSidebarWidth: CGFloat = 1100

    var body: some View {
        savedWorkSheet(shell)
            // iPad: the sidebar holds Create and Settings, so no header menu circle or floating + pill.
            .environment(\.paperMenuButton, false)
            .environment(\.paperShowMenu, { Task { @MainActor in settings = true } })
            .focusedSceneValue(\.tabletPlaces, menuPlaces.map(\.title))
            .onReceive(NotificationCenter.default.publisher(for: KeyboardCommand.notification)) { note in
                switch KeyboardCommand(note) {
                case .search: search = true
                case .newJob: if canCreateJob { createJob = true }
                case .create: if !createChoices.isEmpty { createMenuOpen = true }
                case .toggleSidebar: withAnimation(motion) { sidebarFolded.toggle(); sidebarOpen.toggle() }
                case .place(let index): if menuPlaces.indices.contains(index) { show(section(for: menuPlaces[index])) }
                case nil: break
                }
            }
    }

    /// Saved work's review over the whole layout, retired the moment its scope stops being current.
    private func savedWorkSheet(_ content: some View) -> some View {
        content
            .sheet(item: $reviewScope) { value in SheetSurface { SavedWorkReviewView(scope: value) } }
            .onChange(of: reviewScope?.isCurrent(session: session, api: api, media: pendingMedia, outbox: outbox) ?? true) { _, valid in
                if !valid { reviewScope = nil }
            }
    }

    private var shell: some View {
        GeometryReader { geometry in
            let inline = geometry.size.width >= Self.inlineSidebarWidth && !sidebarFolded
            HStack(spacing: 0) {
                // The sidebar is the drawer's panel tone beside the cream columns: tone, not a rule.
                if inline {
                    sidebar(fold: { withAnimation(motion) { sidebarFolded = true } })
                }
                VStack(spacing: 0) {
                    if !inline { topBar(wide: geometry.size.width >= Self.inlineSidebarWidth) }
                    columns(width: geometry.size.width - (inline ? Self.sidebarWidth : 0), inlineSidebar: inline)
                        .overlay(alignment: .leading) {
                            // As on the phone, a swipe from the left edge brings the sidebar in when it
                            // is hidden, on a column's first screen only: a pushed screen keeps the back
                            // swipe. The strip starts below the top bar, so Show sidebar keeps its
                            // whole target.
                            if !inline && !sidebarOpen && path.isEmpty {
                                Color.clear
                                    .frame(width: 18)
                                    .contentShape(Rectangle())
                                    .gesture(sidebarEdgeDrag(wide: geometry.size.width >= Self.inlineSidebarWidth))
                                    .accessibilityHidden(true)
                            }
                        }
                }
            }
            .overlay(alignment: .leading) {
                if !inline && sidebarOpen {
                    ZStack(alignment: .leading) {
                        Color.black.opacity(0.22).ignoresSafeArea()
                            .onTapGesture { withAnimation(motion) { sidebarOpen = false } }
                            .accessibilityLabel("Close sidebar")
                            .accessibilityAddTraits(.isButton)
                        sidebar(fold: { withAnimation(motion) { sidebarOpen = false } })
                            .shadow(color: .black.opacity(0.18), radius: 24, x: 4)
                            .transition(.move(edge: .leading))
                    }
                    .transition(.opacity)
                }
            }
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        .sheet(isPresented: $search, onDismiss: {
            searchSeed = ""
            let run = afterSearch
            afterSearch = nil
            run?()
        }) { SheetSurface { PaperGlobalSearch(initialQuery: searchSeed, actions: searchActions) } }
        .sheet(isPresented: $settings) { SheetSurface { SettingsView() } }
        .sheet(isPresented: $workspace) { SheetSurface { WorkspaceSelectionView() } }
        .sheet(isPresented: $createJob) { SheetSurface { NewJobSheet() } }
        .sheet(isPresented: $newEstimate) { SheetSurface { NewEstimateView() } }
        .sheet(isPresented: $newCustomer) { SheetSurface { NewCustomerSheet(offersBooking: true) } }
        .sheet(isPresented: $createMenuOpen, onDismiss: {
            let run = pendingCreate
            pendingCreate = nil
            run?()
        }) {
            ThorbisMenuCard(items: createChoices, title: "Create") { item in
                pendingCreate = item.action
                createMenuOpen = false
            }
        }
        #if DEBUG
        .modifier(PreviewSheets(invoiceEditor: $previewInvoiceEditor, invoiceDetail: $previewInvoiceDetail,
                                estimateRevision: $previewEstimateRevision, newCustomer: $previewNewCustomer,
                                formSheet: $previewFormSheet, signature: $previewSignature, newEstimate: $previewNewEstimate))
        #endif
        .onChange(of: scheduleSelection) { path = NavigationPath() }
        .onChange(of: scheduleRange) { path = NavigationPath() }
        .onChange(of: store.requestedJobID, initial: true) { openRequestedJob() }
        .onChange(of: store.jobs) { openRequestedJob() }
        .onChange(of: store.requestedSchedule, initial: true) {
            guard store.consumeScheduleRequest(session: session.generation) else { return }
            show(.schedule); scheduleRange = "Today"
        }
        .onChange(of: store.requestedRecord, initial: true) { openRequestedRecord() }
        .onChange(of: store.requestedSearch, initial: true) {
            guard let query = store.requestedSearch else { return }
            store.noteHandledNavigation(session: session.generation)
            store.requestedSearch = nil
            searchSeed = query
            search = true
        }
        .task(id: "addr|\(store.jobs.map { "\($0.id):\($0.locationId ?? "")" }.joined(separator: ","))|\(session.authorityRevision)") {
            guard session.can("customer.view", feature: "core_crm") else { return }
            // The job you're on first: the sidebar's "On now" card leads with its street on every
            // place, however long the day's list is.
            await addresses.load([currentJob].compactMap { $0 } + store.jobs.prefix(60), api: api, session: session)
        }
        .onAppear {
            if store.requestedJobID == nil, store.requestedRecord == nil, store.requestedSearch == nil,
               let saved = store.rememberedRoot(session: session.generation),
               let destination = StartupDestination(rawValue: saved), destination.permitted(session) {
                if let item = destination.menuItem { tab = section(for: item) }
                else if let local = destination.localSection { tab = .local(local) }
            } else if session.can("job.view", feature: "jobs") { tab = .schedule }
            else if session.can("customer.view", feature: "core_crm") { tab = .customers }
            else if let first = menuPlaces.first { tab = section(for: first) }
            openHomeAtLaunch()
        }
        .onChange(of: tab) { _, value in
            let id: String?
            switch value {
            case .schedule: id = "schedule"
            case .jobs: id = "jobs"
            case .customers: id = "customers"
            case .place(let item): id = item.rawValue
            case .local(let local): id = "local-" + local.rawValue
            }
            if let id {
                store.rememberRoot(id, session: session.generation)
                _ = store.consumeStartupSelection(session: session.generation)
            }
        }
        // Owners whose places lead with Home open there, as on the phone (the role's places can
        // arrive just after launch).
        .onChange(of: layout.visibleTabs(session).first) { openHomeAtLaunch() }
        .task {
            await store.refresh(api)
            if MenuItem.money.permitted(session) {
                await DayMoney.shared.loadIfNeeded(api: api, organizationID: session.activeOrganization?.id,
                                                   identity: "\(session.user?.id ?? "")|\(session.activeOrganization?.id ?? "")|\(session.generation)")
            }
            #if DEBUG
            if PaperPreview.enabled { applyPreview() }
            #endif
        }
    }

    /// The left-edge swipe: far or fast enough to the right shows the sidebar (unfolds it when wide).
    private func sidebarEdgeDrag(wide: Bool) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onEnded { value in
                guard value.translation.width > 60 || value.predictedEndTranslation.width > 160 else { return }
                withAnimation(motion) { if wide { sidebarFolded = false } else { sidebarOpen = true } }
            }
    }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.88) }

    // MARK: Columns

    @ViewBuilder private func columns(width: CGFloat, inlineSidebar: Bool) -> some View {
        // Board is full width only for someone who can assign; anyone else keeps the list column.
        let wideRange = Self.wideRanges.contains(scheduleRange)
            && (scheduleRange != "Board" || session.can("job.assign", feature: "jobs"))
        if tab.isSplit && !(tab == .schedule && wideRange) {
            // Paper T01: a 332 list column, 8 from the sidebar and from the detail beside it.
            let listWidth: CGFloat = 332 + PaperTabletSchedule.margin * 2
            HStack(spacing: 0) {
                NavigationStack {
                    listColumn(inlineSidebar: inlineSidebar)
                        .environment(\.paperSplit, PaperSplitSelection(selectedID: picks[tab]?.id) { id, value in
                            picks[tab] = TabletPick(id: id, value: value)
                            path = NavigationPath()
                        })
                }
                .id(tab)
                .frame(width: listWidth)
                detailStack
            }
        } else if tab == .schedule {
            // Week and Board use the whole width.
            detailStack
        } else if tab == .place(.money) {
            // Paper T12E: Money's figures sit beside each other, so it takes a wider column.
            detailStack
                .frame(maxWidth: Self.wideWidth)
                .frame(maxWidth: .infinity)
                .background(Theme.canvas)
        } else {
            // A place with no list (Inbox, Money, Reports…): the whole column, bar included, keeps
            // the readable width, so its bar buttons sit at the edge of what they act on rather
            // than a long reach away on a 13-inch screen.
            detailStack
                .frame(maxWidth: Self.readableWidth)
                .frame(maxWidth: .infinity)
                .background(Theme.canvas)
        }
    }

    @ViewBuilder private func listColumn(inlineSidebar: Bool) -> some View {
        switch tab {
        case .schedule:
            // Both inline sidebar and folded topBar already render Create (+) and Search.
            PaperTabletSchedule(range: $scheduleRange, selectedID: $scheduleSelection, addresses: addresses,
                                newJob: nil, search: nil)
        case .jobs: JobsView()
        case .customers: CustomersView()
        case .place(let item): if let route = item.route { PaperRouteView(route: route) }
        default: EmptyView()
        }
    }

    private var detailStack: some View {
        NavigationStack(path: $path) {
            detailRoot
                .background(Theme.canvas)
                .paperDestinations()
        }
        .environment(\.paperReadableWidth, tab == .place(.money) ? Self.wideWidth : Self.readableWidth)
    }

    @ViewBuilder private var detailRoot: some View {
        switch tab {
        case .schedule:
            switch scheduleRange {
            case "Map":
                ScrollView {
                    ScheduleMapView(jobs: PaperTabletSchedule.todayJobs(store.jobs, canView: session.can("job.view", feature: "jobs"))
                        .filter { $0.status != "canceled" }, selection: $scheduleSelection)
                        .padding(.top, 16)
                }
                .toolbar(.hidden, for: .navigationBar)
            case "Week":
                TabletWeekBoard(range: $scheduleRange, addresses: addresses) { path.append($0) }
                    .toolbar(.hidden, for: .navigationBar)
            case "Board" where session.can("job.assign", feature: "jobs"):
                // Paper T12C: the dispatcher's day. It draws its own title, segments and scroll.
                DispatchBoardView(tabletRange: $scheduleRange)
            default:
                if let id = scheduleSelection {
                    jobDetail(id)
                } else if store.loading && store.jobs.isEmpty {
                    SkeletonRows(count: 8, leading: false).frame(maxHeight: .infinity, alignment: .top)
                } else {
                    placeholder("calendar", "Pick a job", "Choose a job on the left to see its details, notes and invoice here.")
                }
            }
        case .jobs:
            if let pick = picks[.jobs] { jobDetail(pick.id) }
            else { placeholder("briefcase", "Pick a job", "Choose a job on the left to open it here.") }
        case .customers:
            if let pick = picks[.customers], let customer = pick.value.base as? Customer {
                CustomerDetailView(customer: customer).id(pick.id).tabletReadable()
            } else {
                placeholder("person.2", "Pick a customer", "Choose a customer on the left to see their jobs, places and money.")
            }
        case .place(.estimates):
            if let pick = picks[tab] { EstimateDetailView(id: pick.id).id(pick.id).tabletReadable() }
            else { placeholder("doc.text", "Pick an estimate", "Choose an estimate on the left to read and send it here.") }
        case .place(.invoices):
            if let pick = picks[tab] { InvoiceDetailView(id: pick.id).id(pick.id).tabletReadable() }
            else { placeholder("doc.plaintext", "Pick an invoice", "Choose an invoice on the left to see what's owed and collect payment.") }
        case .place(let item):
            if let route = item.route { PaperRouteView(route: route).tabletReadable() }
        case .local(let section):
            PaperRouteView(route: .local(section)).tabletReadable()
        }
    }

    /// The phone's job screen, keyed so a store refresh never rebuilds it (the wrong-invoice fix).
    @ViewBuilder private func jobDetail(_ id: String) -> some View {
        let identity = store.jobs.first { $0.id == id }.map(PaperTabletSchedule.detailIdentity) ?? id
        JobDetailView(jobId: id, showsBack: false)
            .id(identity)
            .tabletReadable()
    }

    private func placeholder(_ symbol: String, _ title: String, _ message: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            PaperEmptyState(symbol: symbol, title: title, message: message)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: Top bar (sidebar hidden)

    /// Portrait or a folded sidebar: the same Search and Create, beside a button that brings the
    /// sidebar back. It sits above the columns, never over their rows.
    private func topBar(wide: Bool) -> some View {
        HStack(spacing: 10) {
            PaperCircleButton(symbol: "sidebar.left", label: "Show sidebar", fill: Theme.card, bordered: true) {
                withAnimation(motion) { if wide { sidebarFolded = false } else { sidebarOpen = true } }
            }
            .accessibilityIdentifier("sidebar-show")
            Text(title(of: tab)).font(Theme.font(16, weight: .medium)).lineLimit(1)
            Spacer(minLength: 12)
            TabletSearchField(compact: true) { search = true }.frame(maxWidth: 300)
            if !createChoices.isEmpty { createButton }
        }
        .padding(.horizontal, 12).frame(height: 56)
        .background(Theme.canvas)
    }

    private var createButton: some View {
        // The same create control as every phone list and Today: the cream sheet's ink circle.
        Button { createMenuOpen = true } label: {
            CreamCircleLabel(symbol: "plus", ink: true)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Create")
        .accessibilityHint("New job, estimate or customer")
        .accessibilityIdentifier("tablet-create")
    }

    // MARK: Sidebar

    private func sidebar(fold: @escaping () -> Void) -> some View {
        TabletSidebar(
            // The same rows as the phone drawer: Paper's for the role. A company layout only hides
            // places; the order from Menu and start screen is this device's own.
            sections: DrawerSections.make(hidden: layout.source == .phone ? [] : layout.hidden,
                                          order: layout.source == .phone ? layout.menuOrder : [],
                                          local: localSections, role: WorkRole(session), opens: { $0.permitted(session) }),
            current: tab,
            section: section(for:),
            count: sidebarCount,
            currentJob: currentJob,
            currentJobTitle: currentJob.map { addresses.street($0) ?? $0.title },
            currentJobCustomer: currentJob.map { store.customerName($0.customerId) },
            canCreate: !createChoices.isEmpty,
            savedWork: savedWorkSync,
            select: { target in
                withAnimation(motion) { sidebarOpen = false }
                show(target)
            },
            openJob: { job in
                withAnimation(motion) { sidebarOpen = false }
                store.requestedJobID = job.id
            },
            openFavorite: { item in
                withAnimation(motion) { sidebarOpen = false }
                switch item.entry.kind {
                case .job: store.requestedJobID = item.entry.id
                case .customer: store.requestedRecord = .customer(item.entry.id)
                }
            },
            search: { search = true },
            create: { createMenuOpen = true },
            workspace: { workspace = true },
            settings: { settings = true },
            notifications: CommsInboxAccess(session).notices ? {
                withAnimation(motion) { sidebarOpen = false }
                // Paper 77: the bell opens Notifications, over the place showing.
                path.append(PaperRoute.notifications)
            } : nil,
            reviewSavedWork: {
                withAnimation(motion) { sidebarOpen = false }
                reviewScope = savedWorkScope
            },
            fold: fold
        )
        .frame(width: Self.sidebarWidth)
    }

    /// Once, from the untouched first place, and never over a record a link asked for.
    private func openHomeAtLaunch() {
        guard !settledLaunchPlace, session.phase == .ready else { return }
        guard path.isEmpty, !store.hasStartupIntent(session: session.generation) else {
            settledLaunchPlace = true
            _ = store.consumeStartupSelection(session: session.generation)
            return
        }
        #if DEBUG
        if PaperPreview.enabled, PaperPreview.screen != "schedule" { return }
        #endif
        if let scope = StartupDestination.scope(session: session, api: api) {
            let preference = StartupDestinationPreferences().get(for: scope)
            if let target = preference.launchTarget(isPermitted: preference.permitted(session), openedForReason: false) {
                settledLaunchPlace = true
                guard store.consumeStartupSelection(session: session.generation) else { return }
                if let item = target.menuItem { show(section(for: item)); return }
                if let local = target.localSection { show(.local(local)); return }
            }
        }
        guard layout.visibleTabs(session).first == .home, tab == .schedule else { return }
        settledLaunchPlace = true
        guard store.consumeStartupSelection(session: session.generation) else { return }
        show(.place(.home))
    }

    private func show(_ target: TabletSection) {
        // Once the person (or a link) has gone somewhere, a later Home-first menu never moves them.
        settledLaunchPlace = true
        path = NavigationPath()
        tab = target
    }

    private var menuPlaces: [MenuItem] {
        AppMenuContent.places(tabs: layout.visibleTabs(session), hidden: layout.hidden, order: layout.menuOrder,
                              permitted: { $0.permitted(session) })
    }

    private var localSections: [LocalWorkspaceSection] {
        guard session.user?.id != nil, session.activeOrganization?.id != nil else { return [] }
        return LocalWorkspaceSection.allCases.filter { session.can($0.requiredCapability, feature: $0.requiredFeature) }
    }

    private func section(for item: MenuItem) -> TabletSection {
        switch item {
        case .schedule: .schedule
        case .jobs: .jobs
        case .customers: .customers
        default: .place(item)
        }
    }

    private func title(of section: TabletSection) -> String {
        switch section {
        case .schedule: "Schedule"
        case .jobs: "Jobs"
        case .customers: "Customers"
        case .place(let item): item.title
        case .local(let local): local.title
        }
    }

    /// The sidebar's counts, as the phone drawer says them: stops left today, open jobs.
    private func sidebarCount(_ item: MenuItem) -> PlaceCount? {
        switch item {
        case .schedule:
            let left = TodayNumbers.left(TodayNumbers.visits(store.jobs, assignee: nil))
            return PlaceCount.number(left, spoken: "\(left) stop\(left == 1 ? "" : "s") left today")
        case .jobs:
            let open = TodayNumbers.open(store.jobs)
            return PlaceCount.number(open, spoken: "\(open) open")
        case .money:
            return PlaceCount.due(dayMoney.totalDue)
        default: return nil
        }
    }

    /// The job this person is on now, pinned at the foot of the sidebar on every place.
    private var currentJob: Job? {
        guard session.can("job.view", feature: "jobs") else { return nil }
        let me = session.user?.id
        return PaperWorkGroups.inProgress(store.jobs).first { $0.assignedToUserId == nil || $0.assignedToUserId == me }
    }

    private var canCreateJob: Bool { session.can("job.create", feature: "jobs") }

    private var savedWorkScope: SavedWorkScope? {
        .capture(session: session, api: api, media: pendingMedia, outbox: outbox)
    }

    /// What is still on this iPad, as the phone's gear row says it; nil when nothing is waiting.
    private var savedWorkSync: AppBottomBar.Sync? {
        guard let scope = savedWorkScope else { return nil }
        return .savedWork(.make(scope: scope, entries: outbox.entries, media: pendingMedia.items,
                                mediaErrors: pendingMedia.errors, unverifiedMediaIDs: pendingMedia.unverifiedIDs,
                                uploadingMediaID: pendingMedia.uploadingID, commandsSyncing: outbox.syncing,
                                jobs: store.jobs, listingWarning: pendingMedia.storageWarning ?? outbox.storageWarning))
    }

    /// The same creates as the phone's +, in the same order.
    private var createChoices: [ThorbisMenuItem] {
        var items: [ThorbisMenuItem] = []
        if canCreateJob { items.append(ThorbisMenuItem("New job", icon: "briefcase", subtitle: "⌘N") { createJob = true }) }
        if session.can("estimate.create", feature: "estimates") {
            items.append(ThorbisMenuItem("New estimate", icon: "doc.text") { newEstimate = true })
        }
        if session.can("customer.create", feature: "core_crm") {
            items.append(ThorbisMenuItem("New customer", icon: "person.badge.plus") { newCustomer = true })
        }
        return items
    }

    /// What typing in search can start: the same creates, Settings and places as the sidebar.
    private var searchActions: [SearchAction] {
        let later: (@escaping () -> Void) -> () -> Void = { run in { afterSearch = run; search = false } }
        let creates = createChoices.map { item in (item.title, item.icon ?? "plus", later(item.action)) }
        return SearchAction.standard(creates: creates, settings: later { settings = true },
                                     places: SearchAction.everyPlace(permitted: { $0.permitted(session) }),
                                     openPlace: { place in afterSearch = nil; search = false; show(section(for: place)) },
                                     records: localSections,
                                     openRecord: { record in afterSearch = nil; search = false; show(.local(record)) })
    }

    // MARK: Deep links

    /// A link, notification or Live Activity asked for a job: select it where it is listed.
    private func openRequestedJob() {
        guard let id = store.requestedJobID, session.can("job.view", feature: "jobs"),
              let job = id == JobActivityLink.nextJob ? PaperWorkGroups.next(store.jobs) : store.jobs.first(where: { $0.id == id })
        else { return }
        store.requestedJobID = nil
        let isToday = JobFiltering.schedule(store.jobs, range: .today).contains(where: { $0.id == job.id })
        store.noteHandledNavigation(session: session.generation, root: isToday ? "schedule" : "jobs")
        if isToday {
            show(.schedule)
            scheduleRange = "Today"
            scheduleSelection = job.id
        } else {
            show(.jobs)
            picks[.jobs] = TabletPick(id: job.id, value: job)
        }
    }

    /// Opens the customer, estimate or invoice a link or notification asked for (RecordLink).
    private func openRequestedRecord() {
        guard let record = store.requestedRecord else { return }
        store.requestedRecord = nil
        let access = record.access
        guard session.can(access.capability, feature: access.feature) else { return }
        let root: String
        switch record {
        case .customer: root = "customers"
        case .estimate: root = "estimates"
        case .invoice: root = "invoices"
        }
        store.noteHandledNavigation(session: session.generation, root: root)
        switch record {
        case .customer(let id):
            let customer = store.customers.first { $0.id == id } ?? Customer(id: id, name: "Customer", archived: nil, createdAt: nil)
            show(.customers)
            picks[.customers] = TabletPick(id: id, value: customer)
        case .estimate(let id):
            show(.place(.estimates))
            picks[.place(.estimates)] = TabletPick(id: id, value: PaperRoute.estimate(id))
        case .invoice(let id):
            show(.place(.invoices))
            picks[.place(.invoices)] = TabletPick(id: id, value: PaperRoute.invoice(id))
        }
    }

    #if DEBUG
    /// Screenshot-only: the same preview screen names as the phone, laid out for iPad.
    private func applyPreview() {
        let job = store.jobs.first { $0.id == PaperPreview.jobID }
        let customer = store.customers.first { $0.id == PaperPreview.customerID }
        switch PaperPreview.screen {
        // The owner's layout leads with Home, where owners open (as on the phone).
        case "schedule" where PaperPreview.role == "owner": show(.place(.home))
        case "schedule", "my-day": show(.schedule)
        case "schedule-week": show(.schedule); scheduleRange = "Week"
        case "schedule-map": show(.schedule); scheduleRange = "Map"
        case "dispatch-board": show(.schedule); scheduleRange = "Board"
        case "jobs", "jobs-filters":
            show(.jobs)
            if let job { picks[.jobs] = TabletPick(id: job.id, value: job) }
        case "customers", "customer", "customer-activity", "customer-records", "customer-jobs", "customer-money":
            show(.customers)
            if let customer { picks[.customers] = TabletPick(id: customer.id, value: customer) }
        case "estimates", "estimate-detail":
            show(.place(.estimates))
            picks[.place(.estimates)] = TabletPick(id: PaperPreview.estimate.id, value: PaperRoute.estimate(PaperPreview.estimate.id))
        case "invoices":
            show(.place(.invoices))
            picks[.place(.invoices)] = TabletPick(id: PaperPreview.invoiceDetailPreviewID, value: PaperRoute.invoice(PaperPreview.invoiceDetailPreviewID))
        case "job", "job-invoice", "job-estimates", "job-activity", "job-notes", "job-media", "job-onsite", "job-history":
            if let job { store.requestedJobID = job.id }
        case "ipad-sidebar": sidebarOpen = true; sidebarFolded = true
        case "inbox": show(.place(.inbox))
        case "price-book": show(.place(.priceBook))
        case "team": show(.place(.team))
        case "drafts": show(.place(.drafts))
        case "billing": show(.place(.billing))
        case "notices": show(.place(.notices))
        case "billing-detail":
            show(.place(.billing))
            path.append(PaperRoute.billingSchedule("00000000-0000-4000-8000-000000009501"))
        case "local-fleet": show(.local(.fleet))
        case "local-equipment": show(.local(.equipment))
        case "local-agreements": show(.local(.agreements))
        case "attention": show(.place(.attention))
        case "reports": show(.place(.reports))
        case "revenue": show(.place(.money))
        case "owner-home": show(.place(.home))
        case "settings", "menu", "more": settings = true
        case "new-job": createJob = true
        case "create-menu": createMenuOpen = true
        case "search", "search-typed": search = true
        case "invoice-editor", "invoice-editor-line": show(.schedule); previewInvoiceEditor = true
        case "invoice-detail", "invoice-payment": show(.schedule); previewInvoiceDetail = true
        case "estimate-revision", "estimate-draft", "builder-options", "builder-picker", "builder-line", "builder-text":
            show(.schedule); previewEstimateRevision = true
        case "new-customer": show(.customers); previewNewCustomer = true
        case "new-estimate": previewNewEstimate = true
        case "signature": previewSignature = true
        case "job-schedule", "equipment-editor", "equipment-sections": show(.jobs); previewFormSheet = PaperPreview.screen
        default: break
        }
    }
    #endif
}

// MARK: - Sidebar

/// The iPad sidebar: business switcher, Search and Create, the places from the phone menu
/// (same order and grouping), Settings, then the job you're on and your account at the foot.
struct TabletSidebar: View {
    @EnvironmentObject private var session: SessionController
    /// Every place this role can reach, grouped as the phone drawer lists them.
    let sections: DrawerSections
    let current: TabletSection
    let section: (MenuItem) -> TabletSection
    let count: (MenuItem) -> PlaceCount?
    let currentJob: Job?
    let currentJobTitle: String?
    let currentJobCustomer: String?
    let canCreate: Bool
    /// Saved work still on this iPad; the row shows only while something is waiting.
    var savedWork: AppBottomBar.Sync? = nil
    let select: (TabletSection) -> Void
    let openJob: (Job) -> Void
    let openFavorite: (ScopedRecordFavorites.Visible) -> Void
    let search: () -> Void
    let create: () -> Void
    let workspace: () -> Void
    let settings: () -> Void
    /// Paper 77: opens Notifications. Nil without access to job notices; the bell then opens Messages.
    var notifications: (() -> Void)? = nil
    var reviewSavedWork: () -> Void = {}
    var fold: (() -> Void)? = nil

    var body: some View {
        // Paper v2 tablet sidebar (same grammar as the phone drawer, 29N/57N/58N): the company and the
        // + circle, Search, the role's places, then the job on now and the person at the foot.
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                businessSwitcher
                if let fold {
                    PaperCircleButton(symbol: "sidebar.left", label: "Hide sidebar", action: fold)
                }
                if canCreate {
                    Button(action: create) {
                        Image(systemName: "plus").font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Theme.foreground)
                            .frame(width: 44, height: 44)
                            .background(Theme.panel, in: Circle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Create")
                    .accessibilityHint("New job, estimate or customer")
                    .accessibilityIdentifier("sidebar-create")
                }
            }
            .padding(.bottom, 10)
            TabletSearchField(compact: false, action: search)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PlacesList(sections: sections, title: { DrawerPlaces.title($0, role: WorkRole(session)) }, isCurrent: { current == section($0) },
                               isCurrentLocal: { current == .local($0) }, count: count, idPrefix: "sidebar",
                               phoneHeading: "On this iPad", savedWork: savedWork, savedWorkTitle: "Saved on this iPad",
                               openPlace: { select(section($0)) }, openLocal: { select(.local($0)) },
                               openSavedWork: reviewSavedWork, openFavorite: openFavorite)
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            // Where the list continues, fade the edge.
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.92),
                                       .init(color: .black.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            if let currentJob { currentJobCard(currentJob).padding(.bottom, 8) }
            footer
        }
        .padding(.vertical, 12).padding(.horizontal, 8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar.ignoresSafeArea())
        .foregroundStyle(Theme.foreground)
    }

    private var personName: String { session.user?.name ?? session.user?.email ?? "You" }

    /// Paper v2: a hairline, the person (initials, name, role), the bell (Notifications, Paper 77) and the gear.
    private var footer: some View {
        HStack(spacing: 10) {
            Button(action: settings) {
                HStack(spacing: 10) {
                    Text(personName.split(separator: " ").prefix(2).map { String($0.prefix(1)) }.joined().uppercased())
                        .font(Theme.font(12, weight: .medium)).foregroundStyle(Theme.subtle)
                        .frame(width: 34, height: 34).background(Theme.fill, in: Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(personName).font(Theme.font(15, weight: .semibold)).lineLimit(1)
                        Text(roleWord).font(Theme.font(13)).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Settings, \(personName)")
            .accessibilityIdentifier("sidebar-settings")
            .accessibilityAddTraits(.isButton)
            if notifications != nil || sections.places.contains(.inbox) {
                Button {
                    if let notifications { notifications() } else { select(section(.inbox)) }
                } label: {
                    Image(systemName: "bell").font(.system(size: 17)).foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Notifications")
                .accessibilityIdentifier("sidebar-notifications")
            }
        }
        .padding(.horizontal, 6).padding(.top, 12)
    }

    private var roleWord: String {
        switch WorkRole(session) {
        case .technician: "Technician"
        case .office: "Office"
        case .owner: "Owner"
        }
    }

    private var businessSwitcher: some View {
        Button(action: workspace) {
            HStack(spacing: 10) {
                Text(String((session.activeOrganization?.name ?? "W").prefix(1)).uppercased())
                    .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.foreground)
                    .frame(width: 28, height: 28)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text(session.activeOrganization?.name ?? "Workspace")
                    .font(Theme.font(17, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("Business, \(session.activeOrganization?.name ?? "Workspace")")
        .accessibilityHint("Switch or manage businesses")
    }

    /// The job you're on, always one tap away — in the sidebar's foot, never floating over rows.
    private func currentJobCard(_ job: Job) -> some View {
        Button { openJob(job) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(StatusWord.jobTint(job.status) ?? Theme.muted).frame(width: 7, height: 7)
                    Text("On now · \(job.status.statusLabel)").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                }
                Text(currentJobTitle ?? job.title).font(Theme.font(15, weight: .medium)).lineLimit(2)
                if let currentJobCustomer {
                    Text(currentJobCustomer).font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Current job, \(currentJobTitle ?? job.title), \(job.status.statusLabel)")
        .accessibilityHint("Opens the job")
    }
}

/// The ⌘F search field: a rimmed row that opens search everywhere.
struct TabletSearchField: View {
    var compact: Bool
    let action: () -> Void

    var body: some View {
        // Paper v2: "Search" (sidebar) / "Search" (list column) on the card, radius 12, no rim.
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text(compact ? "Search" : "Search").lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(Theme.font(15))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: compact ? 44 : 42)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Search")
        .accessibilityHint("Jobs, customers, invoices. Command F")
        .accessibilityIdentifier(compact ? "tablet-search" : "sidebar-search")
    }
}

// MARK: - Week board

/// Schedule → Week on iPad: one column per day of this week, each a sheet of that day's jobs in
/// time order. Today's header is ink. A job opens full width in the detail column.
struct TabletWeekBoard: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @Binding var range: String
    @ObservedObject var addresses: JobAddressBook
    let open: (Job) -> Void
    /// A day in the week on screen.
    @State private var anchor = Date.now
    @State private var pickingDay: PlaceDatePick?

    private var week: DateInterval? { Calendar.current.dateInterval(of: .weekOfYear, for: anchor) }
    private var isThisWeek: Bool { week?.contains(.now) ?? true }

    private var days: [Date] {
        let calendar = Calendar.current
        guard let week else { return [] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week.start) }
    }

    /// This week and the ones ahead list what is still to do; a week gone by also lists what was done.
    private var jobs: [Job] {
        guard session.can("job.view", feature: "jobs"), let week else { return [] }
        let booked = JobFiltering.booked(store.jobs, in: week)
        return week.end <= .now ? booked : booked.filter { $0.status != "completed" }
    }

    private var subtitle: String {
        guard let first = days.first, let last = days.last else { return "" }
        let span = "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
        return "\(span) · \(jobs.count) \(jobs.count == 1 ? "job" : "jobs")\(isThisWeek ? " this week" : "")"
    }

    private var weekWords: String {
        if isThisWeek { return "This week" }
        guard let first = days.first else { return "Week" }
        return "Week of \(first.formatted(.dateTime.month(.abbreviated).day()))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Schedule").font(Theme.font(34, weight: .bold)).tracking(-0.36)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(Theme.font(15)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                ScheduleStepBar(title: weekWords, back: "Week before", forward: "Week after",
                                step: { weeks in
                                    if let next = Calendar.current.date(byAdding: .day, value: weeks * 7, to: anchor) { anchor = next }
                                },
                                pick: {
                                    pickingDay = PlaceDatePick(id: "schedule-week", title: "Pick a week", date: anchor) { anchor = $0 }
                                })
                    .frame(maxWidth: 260)
            }
            .padding(.horizontal, Theme.gutter).padding(.top, 12).padding(.bottom, 12)
            // Paper's segments: the card track with the raised pill, as in the Today column.
            PaperTabs(options: PaperTabletSchedule.rangeOptions(board: session.can("job.assign", feature: "jobs")), selection: $range)
                .frame(maxWidth: 480, alignment: .leading)
                .padding(.bottom, 12)
            OfflineBanner().padding(.bottom, 4)
            if let storeError = store.error {
                ErrorBanner(message: storeError) { _ = await store.refresh(api) }
                    .padding(.bottom, 8)
            }
            GeometryReader { geometry in
                let spacing: CGFloat = 10
                let fit = (geometry.size.width - Theme.gutter * 2 - spacing * 6) / 7
                let column = max(fit, 132)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: spacing) {
                        ForEach(days, id: \.self) { day in
                            dayColumn(day).frame(width: column)
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                    .frame(minHeight: geometry.size.height, alignment: .top)
                }
                .scrollIndicators(column > fit ? .visible : .hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        .refreshable { await store.refresh(api) }
        .placeDatePicker($pickingDay)
    }

    private func dayColumn(_ day: Date) -> some View {
        let calendar = Calendar.current
        let today = calendar.isDateInToday(day)
        let members = jobs.filter { JobFiltering.date($0.scheduledFor).map { calendar.isDate($0, inSameDayAs: day) } ?? false }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)))
                    .font(Theme.font(13, weight: .medium)).foregroundStyle(today ? Theme.foreground : Theme.muted)
                Text(day.formatted(.dateTime.day()))
                    .font(Theme.font(15, weight: .medium)).monospacedDigit()
                    .foregroundStyle(today ? Theme.onInk : Theme.foreground)
                    .frame(minWidth: 28, minHeight: 28)
                    .background { if today { Circle().fill(Theme.ink) } }
                Spacer(minLength: 0)
                if !members.isEmpty {
                    Text("\(members.count)").font(Theme.font(13, weight: .medium)).monospacedDigit().foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 0) {
                    if members.isEmpty {
                        Text("Nothing booked").font(Theme.font(13)).foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .padding(.horizontal, 12)
                    }
                    ForEach(members) { job in card(job) }
                }
                .padding(4)
                .panelBackground(cornerRadius: Theme.cardRadius)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func card(_ job: Job) -> some View {
        let street = addresses.street(job)
        let customer = store.customerName(job.customerId)
        let time = JobFiltering.date(job.scheduledFor)?.tradeTime ?? "No time"
        return Button { open(job) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(time).font(Theme.font(13, weight: .medium)).monospacedDigit().foregroundStyle(Theme.muted)
                Text(street ?? job.title).font(Theme.font(15, weight: .medium)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(street != nil ? job.title : customer).font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(2)
                StatusWord(jobStatus: job.status).padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .jobContextMenu(job, customer: customer)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(time), \(street ?? job.title), \(customer), \(job.status.statusLabel)")
    }
}
