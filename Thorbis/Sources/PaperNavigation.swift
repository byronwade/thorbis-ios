import SwiftUI

extension AppBottomBar.Sync {
    static func savedWork(_ snapshot: SavedWorkSnapshot?) -> Self? {
        guard let snapshot, snapshot.hasPendingWork else { return nil }
        if snapshot.hasListingWarning { return .needsChecking }
        if snapshot.attentionCount > 0 { return .needsReview(snapshot.attentionCount) }
        if snapshot.isSending { return .syncing(snapshot.totalCount) }
        return .waiting(snapshot.totalCount)
    }
}

struct RootView: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var outbox: FieldOutbox
    @EnvironmentObject private var pendingMedia: PendingMediaStore
    @EnvironmentObject private var layout: MenuLayout
    @EnvironmentObject private var whatsNew: WhatsNew
    @EnvironmentObject private var appUpdate: AppUpdateGate
    /// The place showing on the phone: a MenuItem id, or "local-<section>" for a record kept on this phone.
    @State private var selectedTab = PrimaryTab.initial.rawValue
    /// Paths for every place other than Schedule, Jobs and Customers, keyed by place id.
    @State private var customPaths: [String: NavigationPath] = [:]
    /// Set once the launch place is settled, so a later capability refresh never moves the person.
    @State private var settledLaunchPlace = false
    @State private var phoneShellVisible = false
    /// The side drawer (2026-10-31, after the Claude and ChatGPT apps): open, and a drag in progress.
    @State private var drawerOpen = false
    @State private var drawerDrag: CGFloat = 0
    /// True while the drawer slides shut (or springs back from a short edge drag). The state says
    /// closed the moment that motion starts, so the drawer's contents stay built until it lands.
    @State private var drawerSettling = false
    /// Place roots on screen now (a pushed page, even one not in the path, takes its root off).
    @State private var rootsShowing: Set<String> = []
    /// The bottom bar's measured height, for the room place roots leave under their content.
    @State private var tabBarHeight: CGFloat = 64
    /// The software keyboard is up: the bar steps aside.
    @State private var keyboardShown = false
    @AccessibilityFocusState private var drawerTitleFocus: Bool
    /// Whether Inbox holds unread notices, as the server last said. Unknown shows no dot.
    @State private var inboxUnread = false
    /// How many notices are unread, when one page holds them all; nil when only "some" is known.
    @State private var inboxUnreadCount: Int?
    /// iPhone search: a field floats low on the screen and results rise in a card above it.
    /// True while the Search route is the screen showing (v2: Search is a pushed route).
    @State private var barSearching = false
    @State private var searchCloser = SearchRouteCloser()
    /// The floating search's field and results share this.
    @StateObject private var searchModel = SearchModel()
    @State private var newCustomer = false
    @State private var newEstimate = false
    /// The create menu, and the choice that runs once it has closed.
    @State private var createMenuOpen = false
    @State private var pendingCreate: (() -> Void)?
    @State private var reviewScope: SavedWorkScope?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var showSettings = false
    @State private var schedulePath = NavigationPath()
    @State private var jobsPath = NavigationPath()
    @State private var customersPath = NavigationPath()
    @State private var search = false
    @State private var workspace = false
    @State private var createJob = false
    #if DEBUG
    @ObservedObject private var mediaDetailRetryProbe = MediaDetailRetryProbe.shared
    @State private var previewInvoiceEditor = false
    @State private var previewInvoiceDetail = false
    @State private var previewEstimateRevision = false
    @State private var previewNewEstimate = false
    @State private var previewNewCustomer = false
    @State private var previewSignature = false
    /// Screenshot-only sheets for the redesigned forms (job-schedule, equipment-editor).
    @State private var previewFormSheet: String?
    #endif

    var body: some View {
        GeometryReader { geometry in
            navigation(wide: usesTabletLayout(width: geometry.size.width))
                .background(Theme.canvas)
        }
        #if DEBUG
        .modifier(PreviewLandscape())
        .modifier(PreviewWindowWidth())
        .overlay(alignment: .bottom) {
            if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-media-detail-retry-leave") {
                Text(mediaDetailRetryProbe.status).accessibilityIdentifier("media-detail-retry-probe")
            }
        }
        #endif
        // Widgets, the Control Center control and Spotlight read today's jobs from here.
        .modifier(GlanceSnapshotWriter())
        // Saved favorites follow the signed-in scope for as long as the app's places are up. A job
        // or customer screen's favorite row reads them from here, so it knows what is saved while
        // the iPad sidebar or the phone drawer (which bind the same scope, a no-op) is closed.
        .onChange(of: ScopedRecordFavorites.currentScope(session: session, api: api), initial: true) { _, scope in
            ScopedRecordFavorites.shared.bind(scope)
        }
        // The owner's company-wide pinned places and menu, when one has been saved.
        .task(id: session.activeOrganization?.id) {
            guard session.activeOrganization != nil else { return }
            await refreshInboxDot()
            #if DEBUG
            if PaperPreview.enabled { return }
            #endif
            await layout.refreshCompanyLayout(api: api)
        }
        // With no company or saved phone layout, the drawer's pinned places start from the person's role.
        .onChange(of: session.capabilities, initial: true) { applyRoleDefaults() }
        // MA-19: once after an update, risen over the home screen rather than during launch.
        .task {
            #if DEBUG
            if PaperPreview.enabled, PaperPreview.screen != "whats-new" { return }
            #endif
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            // A link, notification or Live Activity opened the app for a reason, before or during
            // the pause; the notes wait for the next launch.
            if store.openedForRecord { whatsNew.skipThisLaunch = true }
            whatsNew.presentIfNeeded()
        }
        .sheet(item: $whatsNew.showing, onDismiss: { whatsNew.dismissed() }) { content in SheetSurface {
            WhatsNewSheet(content: content) { whatsNew.dismissed() }
        } }
        // MA-23: the office needs a newer build. Asked once a day, never over anything else.
        .modifier(AppUpdatePrompt())
    }

    private func applyRoleDefaults() {
        #if DEBUG
        // Screenshots and UI tests keep the standard layout (the owner Home screenshot sets its own);
        // the role screenshots (`--paper-preview-role`) start from that role's layout.
        if PaperPreview.enabled, PaperPreview.role == nil { return }
        #endif
        guard session.phase == .ready else { return }
        layout.applyRoleDefaults(WorkRole(session), permitted: { $0.permitted(session) })
        if phoneShellVisible { openHomeAtLaunch() }
    }

    /// Owners whose pinned places lead with Home open there; everyone else still opens on Today. Only
    /// at launch, only from the untouched first place, and never over a record a link asked for.
    private func openHomeAtLaunch() {
        guard !settledLaunchPlace, session.phase == .ready else { return }
        settledLaunchPlace = true
        guard store.consumeStartupSelection(session: session.generation) else { return }
        guard selectedTab == PrimaryTab.initial.rawValue, schedulePath.isEmpty,
              !store.hasStartupIntent(session: session.generation) else { return }
        if let scope = StartupDestination.scope(session: session, api: api) {
            let preference = StartupDestinationPreferences().get(for: scope)
            if let target = preference.launchTarget(isPermitted: preference.permitted(session), openedForReason: false) {
                selectedTab = target.rawValue
                return
            }
        }
        if layout.visibleTabs(session).first == .home { selectedTab = MenuItem.home.rawValue }
    }

    /// iPad at regular width gets the sidebar and split columns; compact width (Slide Over, a
    /// narrow Split View) and every iPhone get the phone layout.
    @ViewBuilder private func navigation(wide: Bool) -> some View {
        if wide { TabletRoot() } else {
            phoneShell()
                .onAppear {
                    phoneShellVisible = true
                    if store.requestedJobID == nil, store.requestedRecord == nil,
                       let saved = store.rememberedRoot(session: session.generation),
                       let destination = StartupDestination(rawValue: saved), destination.permitted(session) {
                        selectedTab = saved
                    }
                    applyRoleDefaults()
                }
                .onChange(of: selectedTab) { _, value in
                    if phoneShellVisible {
                        store.rememberRoot(value, session: session.generation)
                        _ = store.consumeStartupSelection(session: session.generation)
                    }
                }
                .onDisappear { phoneShellVisible = false }
        }
    }

    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Regular width on an iPad, and room for a list beside a detail. Below that the phone layout.
    private func usesTabletLayout(width: CGFloat) -> Bool {
        #if DEBUG
        if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-compact") { return false }
        if PreviewWindowWidth.width != nil { return false }
        #endif
        return UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular && width >= 700
    }

    // MARK: - The drawer shell

    /// The phone's navigation (Paper 29N / 57N / 58N): the place stays where it is and the drawer
    /// floats over it as a rounded panel, 8 from the left and bottom edges, sliding in from the
    /// left while the place dims. A tap or a drag on the dimmed place closes it. Reduce Motion
    /// fades the panel in. At accessibility sizes the drawer is the whole screen.
    private func phoneShell() -> some View {
        GeometryReader { geometry in
            let full = typeSize.isAccessibilitySize
            let width = DrawerMotion.panelWidth(screen: geometry.size.width, accessibilitySize: full)
            // How far the panel travels: its width and its 8pt gap from the edge.
            let travel = full ? width : width + DrawerPanel.inset
            let progress = DrawerMotion.progress(open: drawerOpen, drag: drawerDrag, width: travel)
            ZStack(alignment: .leading) {
                card(progress: progress, width: travel)
                // The panel's contents are built only while it can be seen — open, under a finger,
                // or sliding shut — so a closed drawer leaves nothing in the accessibility tree (not
                // even its empty scroll view). The edge swipe lives on the place, so it still opens
                // a drawer whose contents are not built yet.
                if !reduceMotion {
                    drawerPanel(drawer(width: width, full: full,
                                       rowsBuilt: drawerOpen || drawerDrag != 0 || drawerSettling,
                                       visible: drawerOpen || drawerDrag != 0),
                                width: width, full: full)
                        // It comes in from the left edge growing the last few percent and
                        // clearing as it lands, so it reads as arriving rather than being shoved.
                        .scaleEffect(0.96 + 0.04 * progress, anchor: .leading)
                        .offset(x: -travel * (1 - progress))
                        .simultaneousGesture(closeDrag(width: travel))
                        .opacity(Double(min(1, progress * 3)))
                        .accessibilityHidden(!drawerOpen)
                        .allowsHitTesting(drawerOpen)
                } else if drawerOpen {
                    drawerPanel(drawer(width: width, full: full), width: width, full: full)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Theme.canvas)
        }
        .onReceive(NotificationCenter.default.publisher(for: .thorbisStaffNoticesRead)) { _ in
            Task { await refreshInboxDot() }
        }
        .sheet(isPresented: $createMenuOpen, onDismiss: {
            let run = pendingCreate
            pendingCreate = nil
            run?()
        }) { createMenu }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            keyboardShown = frame.height > 80
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardShown = false }
        // Hardware keyboard (Slide Over, a narrow Split View, an iPhone with one): the scene's
        // ⌘F / ⌘K search, ⌘N new job and ⇧⌘N create (`KeyboardCommands`).
        .onReceive(NotificationCenter.default.publisher(for: KeyboardCommand.notification)) { note in
            switch KeyboardCommand(note) {
            case .search: closeDrawer(thenRun: { openBarSearch() })
            case .newJob: if session.can("job.create", feature: "jobs") { closeDrawer(thenRun: { createJob = true }) }
            case .create: if !createChoices.isEmpty { closeDrawer(thenRun: { createMenuOpen = true }) }
            case .toggleSidebar, .place, nil: break
            }
        }
    }

    /// Opening lands with a small settle; closing is quicker and has none, so the place is back
    /// under the thumb at once. A release mid-drag carries the finger's speed into the spring.
    private func drawerSpring(opening: Bool, velocity: CGFloat = 0) -> Animation {
        if reduceMotion { return .easeInOut(duration: 0.2) }
        if velocity != 0 {
            return .interpolatingSpring(mass: 1, stiffness: opening ? 260 : 320, damping: opening ? 27 : 34,
                                        initialVelocity: Double(max(-12, min(12, velocity))))
        }
        return opening ? .spring(duration: 0.3, bounce: 0) : .spring(duration: 0.26, bounce: 0)
    }

    /// The finger's speed at release as the spring wants it: points a second over the distance
    /// still to travel. `predictedEndTranslation` is roughly a quarter second ahead.
    private func releaseVelocity(translation: CGFloat, predicted: CGFloat, remaining: CGFloat) -> CGFloat {
        guard remaining > 1 else { return 0 }
        return abs((predicted - translation) * 4) / remaining
    }

    /// The drawer as Paper's panel: radius 30 on its own fill, a 1pt border and a deep shadow,
    /// under the status bar and 8 from the left and bottom edges of the screen.
    @ViewBuilder private func drawerPanel(_ content: some View, width: CGFloat, full: Bool) -> some View {
        if full {
            content.frame(width: width)
        } else {
            content
                .frame(width: width)
                .background(DrawerPanel.fill)
                .clipShape(DrawerPanel.shape(topInset: windowSafeTop))
                .overlay { DrawerPanel.shape(topInset: windowSafeTop).strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false) }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.14), radius: 25, y: 20)
                .padding(.leading, DrawerPanel.inset).padding(.bottom, DrawerPanel.inset)
                .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    /// The place showing, under the drawer's panel: it stays put and dims as the panel comes in.
    private func card(progress: CGFloat, width: CGFloat) -> some View {
        phonePlaces()
            // Paper 18A: the bottom bar floats over the place, dims with it under the drawer.
            .overlay(alignment: .bottom) { tabBarOverlay }
            // The place gives a little as the menu arrives: depth, without leaving its spot.
            .offset(x: reduceMotion ? 0 : 14 * progress)
            .accessibilityHidden(drawerOpen)
            .overlay {
                Color.black.opacity(DrawerPanel.scrim(dark: colorScheme == .dark) * progress)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .overlay {
                // While open the place only closes the drawer: a tap, or a drag back to the left.
                if drawerOpen {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { closeDrawer() }
                        .gesture(closeDrag(width: width))
                        .accessibilityLabel("Close menu")
                        .accessibilityAddTraits(.isButton)
                }
            }
            .overlay(alignment: .leading) {
                // A swipe from the left edge opens the drawer, on place roots only; pushed screens
                // keep the system back swipe.
                if atTabRoot, !drawerOpen, !barSearching {
                    Color.clear
                        .frame(width: 18)
                        .contentShape(Rectangle())
                        .gesture(openDrag(width: width))
                        .accessibilityHidden(true)
                }
            }
    }

    /// `rowsBuilt`: the rows stay through the slide shut so nothing pops. `visible`: the UIKit-hosted
    /// controls (New job's context menu, the gear's popover) leave the moment it starts closing, so
    /// VoiceOver returning to the place can never land on them behind the card.
    private func drawer(width: CGFloat, full: Bool, rowsBuilt: Bool = true, visible: Bool = true) -> some View {
        AppDrawer(
            title: session.activeOrganization?.name ?? "Thorbis",
            role: WorkRole(session),
            current: selectedTab,
            sections: drawerSections,
            hasMessages: placeOpens(.inbox),
            count: drawerCount,
            // Only Search shows recent records and resolves them against the current lists.
            recents: [],
            savedWork: barSync,
            create: drawerCreate,
            workspaceItems: workspaceItems,
            openSettings: { closeDrawer(thenRun: { showSettings = true }) },
            showsClose: full,
            showsControls: visible,
            showsRows: rowsBuilt,
            titleFocus: $drawerTitleFocus,
            search: { closeDrawer(thenRun: { openBarSearch() }) },
            close: { closeDrawer() },
            openPlace: { item in closeDrawer(thenRun: nil); open(item) },
            openLocal: { section in closeDrawer(thenRun: nil); openLocal(section) },
            openRecent: { item in
                closeDrawer(thenRun: nil)
                openRecent(item)
            },
            openFavorite: { item in
                closeDrawer(thenRun: nil)
                switch item.entry.kind {
                case .job: store.requestedJobID = item.entry.id
                case .customer: store.requestedRecord = .customer(item.entry.id)
                }
            },
            openSavedWork: { closeDrawer(thenRun: { reviewScope = savedWorkScope }) },
            // Paper 77: the bell opens Notifications over the place showing. Without access to job
            // notices there is nothing to show there, so the bell keeps opening Messages.
            openNotifications: CommsInboxAccess(session).notices
                ? { closeDrawer(thenRun: nil); openNotifications() } : nil,
            notificationsCount: showsInboxDot
                ? ((inboxUnreadCount ?? 0) > 0 ? PlaceCount.badge(inboxUnreadCount ?? 0, spoken: "\(inboxUnreadCount ?? 0) unread") : .unread)
                : nil
        )
        // VoiceOver: the drawer is a modal group while open; the escape gesture closes it. Closed, it
        // stays built under the card but is out of the accessibility tree: no modal trait to trap
        // focus and no rows for VoiceOver to land on behind the card (AppDrawer leaves out its
        // UIKit-hosted bottom controls while closed, which `accessibilityHidden` does not reach).
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(drawerOpen ? .isModal : [])
        .accessibilityAction(.escape) { closeDrawer() }
        .accessibilityIdentifier("drawer")
        .accessibilityHidden(!drawerOpen)
    }

    private func openDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                guard value.translation.width > 0 else { return }
                drawerDrag = min(width, value.translation.width)
            }
            .onEnded { value in
                let open = DrawerMotion.settlesOpen(wasOpen: false, translation: value.translation.width,
                                                    predicted: value.predictedEndTranslation.width, width: width)
                let moved = min(width, max(0, value.translation.width))
                let speed = releaseVelocity(translation: value.translation.width, predicted: value.predictedEndTranslation.width,
                                            remaining: open ? width - moved : moved)
                if open { openDrawer(velocity: speed) } else { settleShut(velocity: speed) { drawerDrag = 0 } }
            }
    }

    /// Runs the closing change on the drawer's spring and keeps the contents built until it lands.
    /// `.removed` never fires: rows stay in the tree while `drawerSettling` is true, so the
    /// completion that clears that flag would wait on a removal that cannot happen.
    private func settleShut(velocity: CGFloat = 0, _ change: () -> Void) {
        drawerSettling = true
        withAnimation(drawerSpring(opening: false, velocity: velocity), completionCriteria: .logicallyComplete) {
            change()
        } completion: {
            if !drawerOpen && drawerDrag == 0 { drawerSettling = false }
        }
    }

    private func closeDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .onChanged { value in
                guard drawerOpen, abs(value.translation.width) > abs(value.translation.height) else { return }
                drawerDrag = max(-width, min(0, value.translation.width))
            }
            .onEnded { value in
                guard drawerOpen else { return }
                let open = DrawerMotion.settlesOpen(wasOpen: true, translation: drawerDrag,
                                                    predicted: drawerDrag == 0 ? 0 : value.predictedEndTranslation.width, width: width)
                let speed = releaseVelocity(translation: value.translation.width, predicted: value.predictedEndTranslation.width,
                                            remaining: open ? abs(drawerDrag) : width - abs(drawerDrag))
                if open { withAnimation(drawerSpring(opening: true, velocity: speed)) { drawerDrag = 0 } }
                else { closeDrawer(velocity: speed) }
            }
    }

    private func openDrawer(velocity: CGFloat = 0) {
        if barSearching { closeBarSearch() }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(drawerSpring(opening: true, velocity: velocity)) {
            drawerOpen = true
            drawerDrag = 0
        }
        Task { await refreshInboxDot() }
        Task { await refreshDayMoney() }
        // VoiceOver lands on the drawer's title once it has slid in.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            drawerTitleFocus = true
        }
    }

    /// Closes the drawer, then runs `thenRun` (a sheet or search) once the card is back.
    private func closeDrawer(velocity: CGFloat = 0, thenRun: (() -> Void)? = nil) {
        guard drawerOpen else { thenRun?(); return }
        settleShut(velocity: velocity) {
            drawerOpen = false
            drawerDrag = 0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(thenRun == nil ? 350 : 280))
            thenRun?()
            // VoiceOver returns to the place, whose first element is the menu circle.
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    /// The menu circle: opens the drawer and wears its dot only for unread Inbox notices or saved
    /// work that needs the person.
    private var drawerControl: PaperDrawerControl {
        // One saved-work snapshot per read (it walks the outbox and the jobs).
        let sync = barSync
        return PaperDrawerControl(open: { Task { @MainActor in openDrawer() } },
                           hasNews: showsInboxDot || (sync?.needsPerson ?? false),
                           status: sync?.words,
                           showsCircle: !layout.usesBottomBar)
    }

    // MARK: - The bottom bar (Paper 18A)

    /// The bar's places for this person: the role's set, each only when the drawer would open it.
    private var phoneTabs: [MenuItem] {
        PhoneTabs.tabs(role: WorkRole(session), opens: { placeOpens($0) && !menuHidden.contains($0) })
    }

    /// A sheet the shell itself presents is up.
    private var shellSheetUp: Bool {
        showSettings || search || newCustomer || newEstimate || reviewScope != nil || workspace || createJob
            || createMenuOpen || whatsNew.showing != nil || appUpdate.asking
    }

    /// The bar shows on a place's root only: never over a pushed page, Search, a shell sheet, or
    /// the keyboard. Covers (field hand-off, cameras) and other sheets sit above it anyway.
    private var tabBarShown: Bool {
        layout.usesBottomBar && atTabRoot && rootsShowing.contains(selectedTab) && !barSearching
            && !keyboardShown && !shellSheetUp
    }

    /// The room a place root leaves at its bottom for the bar: from the bar's top down to the
    /// safe area's edge, and 8 more. Kept while a page is pushed so the root never jumps.
    private func tabBarClearance(safeBottom: CGFloat) -> CGFloat {
        guard layout.usesBottomBar, !keyboardShown else { return 0 }
        return max(0, tabBarHeight + tabBarBottomGap(safeBottom: safeBottom) - safeBottom + 8)
    }

    /// Paper 18A: the pill sits 28 above the screen's bottom edge on a phone with a home indicator.
    private func tabBarBottomGap(safeBottom: CGFloat) -> CGFloat { safeBottom > 0 ? 28 : 12 }

    @ViewBuilder private var tabBarOverlay: some View {
        if tabBarShown {
            let safeBottom = windowSafeBottom
            let tabs = phoneTabs
            PhoneTabBar(tabs: tabs, current: selectedTab,
                        messagesUnread: showsInboxDot, messagesUnreadCount: inboxUnreadCount,
                        moreHasNews: moreHasNews(tabs: tabs),
                        initials: barInitials,
                        select: selectTab,
                        openMore: { Task { @MainActor in openDrawer() } },
                        openSearch: { openBarSearch() },
                        openAccount: { showSettings = true })
                // The page fades out behind the bar and is solid below it, so list rows never
                // show as slivers under or beneath the floating pill.
                .background {
                    Rectangle().fill(Theme.canvas)
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)],
                                             startPoint: .top, endPoint: .bottom))
                        .padding(.top, -24).padding(.bottom, -80)
                        .allowsHitTesting(false)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tabBarHeight = $0 }
                // The overlay ends at the safe area; the pill sits its gap above the screen's edge.
                .offset(y: safeBottom - tabBarBottomGap(safeBottom: safeBottom))
                .transition(.opacity)
        }
    }

    /// The account button's initials: the first letters of the person's first two names.
    private var barInitials: String {
        let name = session.user?.name ?? session.user?.email ?? ""
        return name.split(separator: " ").prefix(2).map { String($0.prefix(1)) }.joined().uppercased()
    }

    /// More's dot: what the menu circle's dot said, less the unread Messages its own tab shows.
    private func moreHasNews(tabs: [MenuItem]) -> Bool {
        (showsInboxDot && !tabs.contains(.inbox)) || (barSync?.needsPerson ?? false)
    }

    /// A tab: picking another place selects it; the place showing goes back to its root, or to the
    /// top of its list when already there.
    private func selectTab(_ item: MenuItem) {
        UISelectionFeedbackGenerator().selectionChanged()
        if selectedTab == item.rawValue {
            if atTabRoot { ScrollToTop.run() } else { popToRoot(item.rawValue) }
        } else {
            selectedTab = item.rawValue
        }
    }

    /// Marks a place's root: it leaves room for the bar and reports when it is on screen.
    private func placeRoot(_ id: String, _ content: some View) -> some View {
        content
            .phoneTabBarRoot()
            .onAppear { rootsShowing.insert(id) }
            .onDisappear { rootsShowing.remove(id) }
    }

    // MARK: - Drawer content

    /// Paper's rows for this role (29N / 57N / 58N). A company layout only hides places; the order
    /// from Menu and start screen is this phone's own.
    private var drawerSections: DrawerSections {
        let own = layout.source == .phone
        let paper = DrawerSections.make(hidden: menuHidden, order: own ? layout.menuOrder : [],
                                        local: localSections, role: WorkRole(session), opens: placeOpens)
        // One place to look: nothing the bar already shows, and no places tucked into Settings.
        let orphans = PlaceDoors(session: session).places(behind: .settings).filter { entry in
            if case .place(let item) = entry { return placeOpens(item) && !menuHidden.contains(item) }
            return true
        }
        return paper.phoneMenu(also: orphans, inBar: layout.usesBottomBar ? phoneTabs : [])
    }

    /// Places a company layout turned off (this phone's own layout hides none).
    private var menuHidden: Set<MenuItem> { layout.source == .phone ? [] : layout.hidden }

    /// Whether this person can open a place: one check for the drawer and the bottom bar.
    private func placeOpens(_ item: MenuItem) -> Bool {
        switch item {
        case .schedule: primaryAccess.canOpen(.schedule)
        case .jobs: primaryAccess.canOpen(.jobs)
        case .customers: primaryAccess.canOpen(.customers)
        default: item.permitted(session)
        }
    }

    @ObservedObject private var dayMoney = DayMoney.shared

    /// The counts at a row's trailing edge, from what the phone already holds: stops left today,
    /// open jobs, unread Inbox (the accent dot) and what is owed once Today has read the invoices.
    private func drawerCount(_ item: MenuItem) -> PlaceCount? {
        switch item {
        case .schedule:
            let mine = ScheduleScope.initial(schedulesOwnDay: WorkRole(session).schedulesOwnDay, actorID: session.user?.id)
            let left = TodayNumbers.left(TodayNumbers.visits(store.jobs, assignee: mine.assignee(session.user?.id, range: .today)))
            return PlaceCount.number(left, spoken: "\(left) stop\(left == 1 ? "" : "s") left today")
        case .jobs:
            let open = TodayNumbers.open(store.jobs)
            return PlaceCount.number(open, spoken: "\(open) open")
        case .inbox:
            guard showsInboxDot else { return nil }
            // Paper 57N: the brand badge with the number when it is known; the dot otherwise.
            if let unread = inboxUnreadCount, unread > 0 {
                return PlaceCount.badge(unread, spoken: "\(unread) unread")
            }
            return .unread
        case .money:
            return PlaceCount.due(dayMoney.totalDue)
        default: return nil
        }
    }

    /// Records kept only on this phone (Fleet, Equipment, Agreements, Team), as More listed them.
    private var localSections: [LocalWorkspaceSection] {
        guard session.user?.id != nil, session.activeOrganization?.id != nil else { return [] }
        return LocalWorkspaceSection.allCases.filter { session.can($0.requiredCapability, feature: $0.requiredFeature) }
    }

    /// Inbox's dot, the drawer's only place dot: unread notices this person can open.
    private var showsInboxDot: Bool {
        inboxUnread && (CommsInboxAccess(session).notices || (MenuItem.inbox.permitted(session) && !menuHidden.contains(.inbox)))
    }

    /// What is owed on issued invoices, for Money's count: read once per session, only for people
    /// who may see invoices.
    private func refreshDayMoney() async {
        guard MenuItem.money.permitted(session) else { return }
        await DayMoney.shared.loadIfNeeded(api: api, organizationID: session.activeOrganization?.id,
                                           identity: "\(session.user?.id ?? "")|\(session.activeOrganization?.id ?? "")|\(session.generation)")
    }

    /// Asks the server whether Inbox holds unread notices, and how many when one page shows them all.
    private func refreshInboxDot() async {
        guard session.can("job.view", feature: "job_booking_notices") else {
            inboxUnread = false
            inboxUnreadCount = nil
            return
        }
        // One page: the server says whether anything is unread; the count is exact only when the
        // page is the whole feed (no cursor), so a longer feed keeps the dot.
        if let page = try? await api.staffNotices(limit: 50) {
            inboxUnread = page.unreadState == .present
            let unread = page.items.filter { !$0.read }.count
            inboxUnreadCount = page.nextCursor == nil && unread > 0 ? unread : nil
        }
    }

    /// Paper 29A, from the workspace name: every business (the open one checked), then Add a
    /// business (create one, or join another workspace). Settings is the gear's own.
    private var workspaceItems: [ThorbisMenuItem] {
        let businesses = session.organizations.map { organization in
            let current = organization.id == session.activeOrganization?.id
            let blockedOffline = !current && session.isOffline
            return ThorbisMenuItem(organization.name, icon: "building.2",
                                   subtitle: blockedOffline ? "Needs a connection" : nil,
                                   isSelected: current,
                                   isDisabled: blockedOffline) {
                guard !current, !session.isOffline else { return }
                closeDrawer()
                Task { await session.selectOrganization(id: organization.id) }
            }
        }
        return businesses + [
            ThorbisMenuItem("Add a business", icon: "plus") { closeDrawer(thenRun: { workspace = true }) },
        ]
    }

    /// The drawer's ink capsule: New job when this person may book one (a long press lists the
    /// other creates); otherwise the create menu, or nothing.
    private var drawerCreate: PaperCreateAction? {
        let choices = createChoices
        guard !choices.isEmpty else { return nil }
        if let job = choices.first(where: { $0.title == "New job" }) {
            return PaperCreateAction(label: "New job", run: { closeDrawer(thenRun: job.run) }, choices: choices.map { choice in
                AppBottomBar.QuickAction(title: choice.title, symbol: choice.symbol) { closeDrawer(thenRun: choice.run) }
            })
        }
        if choices.count == 1, let only = choices.first {
            return PaperCreateAction(label: only.title, run: { closeDrawer(thenRun: only.run) }, choices: [])
        }
        return PaperCreateAction(label: "Create", run: { closeDrawer(thenRun: { createMenuOpen = true }) }, choices: [])
    }

    // MARK: - Search

    /// v2: Search is a route pushed on the place showing (design.thorbis.com Places). The field
    /// starts empty each time it opens.
    private func openBarSearch() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        searchModel.query = ""
        searchModel.opened()
        pushOnCurrent(SearchRoute())
    }

    /// Closes the Search route (before a search action runs, or when the drawer opens).
    private func closeBarSearch() {
        searchCloser.close?()
        searchCloser.close = nil
        searchModel.query = ""
    }

    /// A picked result opens on top of Search, so Back returns to the results.
    private func openSearchResult(_ destination: SearchDestination) {
        switch destination {
        case .job(let job): pushOnCurrent(job)
        case .customer(let customer): pushOnCurrent(customer)
        case .route(let route): pushOnCurrent(route)
        }
    }

    /// What the Search route borrows from the shell.
    private var searchRouteHost: SearchRouteHost {
        SearchRouteHost(model: searchModel, open: openSearchResult, actions: searchCommands,
                        focus: .of(place: selectedTab), closer: searchCloser,
                        showing: { barSearching = $0 })
    }

    private func pushOnCurrent<V: Hashable>(_ value: V) {
        switch selectedTab {
        case PrimaryTab.schedule.rawValue: schedulePath.append(value)
        case PrimaryTab.jobs.rawValue: jobsPath.append(value)
        case PrimaryTab.customers.rawValue: customersPath.append(value)
        default: customPaths[selectedTab, default: NavigationPath()].append(value)
        }
    }

    /// What typing in search can start: the creates, Settings, and every place this person can
    /// open, from the same lists the drawer uses. Each closes search first.
    private var searchCommands: [SearchAction] {
        SearchAction.standard(
            creates: createChoices.map { choice in (choice.title, choice.symbol, { closeBarSearch(); choice.run() }) },
            settings: { closeBarSearch(); showSettings = true },
            places: SearchAction.everyPlace(permitted: { $0.permitted(session) }),
            openPlace: { place in closeBarSearch(); open(place) },
            records: localSections,
            openRecord: { section in closeBarSearch(); openLocal(section) })
    }

    private var savedWorkScope: SavedWorkScope? {
        .capture(session: session, api: api, media: pendingMedia, outbox: outbox)
    }

    private var savedWorkSnapshot: SavedWorkSnapshot? {
        guard let scope = savedWorkScope else { return nil }
        return .make(scope: scope, entries: outbox.entries, media: pendingMedia.items,
                     mediaErrors: pendingMedia.errors, unverifiedMediaIDs: pendingMedia.unverifiedIDs,
                     uploadingMediaID: pendingMedia.uploadingID, commandsSyncing: outbox.syncing,
                     jobs: store.jobs, listingWarning: pendingMedia.storageWarning ?? outbox.storageWarning)
    }

    private var barSync: AppBottomBar.Sync? { .savedWork(savedWorkSnapshot) }

    /// What this person may start from a header +, in a fixed order so + means the same on every screen.
    private var createChoices: [AppBottomBar.QuickAction] {
        var create: [AppBottomBar.QuickAction] = []
        if session.can("job.create", feature: "jobs") {
            create.append(.init(title: "New job", symbol: "briefcase") { createJob = true })
        }
        if session.can("estimate.create", feature: "estimates") {
            create.append(.init(title: "New estimate", symbol: "doc.text") { newEstimate = true })
        }
        if session.can("customer.create", feature: "core_crm") {
            create.append(.init(title: "New customer", symbol: "person.badge.plus") { newCustomer = true })
        }
        // Paper 18B's fourth row. It opens Receipts, where "Add receipt" starts the camera.
        if MenuItem.receipts.permitted(session) {
            create.append(.init(title: "Scan a receipt", symbol: "doc.viewfinder") { open(.receipts) })
        }
        return create
    }

    /// The header +: a small create menu. With one choice it starts that directly; with none it hides.
    /// A long press offers the same creates straight from the press.
    private var headerCreate: PaperCreateAction? {
        let choices = createChoices
        if choices.count == 1, let only = choices.first { return PaperCreateAction(label: only.title, run: only.run, choices: []) }
        guard !choices.isEmpty else { return nil }
        return PaperCreateAction(label: "Create", run: { createMenuOpen = true }, choices: choices)
    }

    /// The create menu's card. The picked sheet opens once this one has closed; presenting both in
    /// one pass would drop the second.
    private var createMenu: some View {
        ThorbisMenuCard(items: createChoices.map { choice in
            ThorbisMenuItem(choice.title, icon: choice.symbol, action: choice.run)
        }, title: "Create") { item in
            pendingCreate = item.action
            createMenuOpen = false
        }
    }

    private func openRecent(_ item: RecentItems.Item) {
        switch item.kind {
        case .job: store.requestedJobID = item.id
        case .customer: store.requestedRecord = .customer(item.id)
        }
    }

    // MARK: - Places

    /// Only the selected place is mounted. Each place's stack lives in RootView state, so its
    /// pushed screens survive a switch. Hidden-but-mounted places leaked into VoiceOver: a
    /// NavigationStack's UIKit tree ignores SwiftUI's accessibilityHidden.
    private func placeStack() -> some View {
        place(selectedTab).id(selectedTab)
        // Kept off phonePlaces' long modifier chain, which is at the type checker's limit.
        .onChange(of: store.requestedSearch, initial: true) { openRequestedSearch(phone: true) }
        // Roots carry the menu circle in their header or bar; pushed screens keep Back alone.
        .environment(\.paperDrawer, atTabRoot && !barSearching ? drawerControl : nil)
        .environment(\.searchRouteHost, searchRouteHost)
        .environment(\.paperSearch, PaperSearchAction(run: { openBarSearch() }))
        .environment(\.phoneTabBarClearance, tabBarClearance(safeBottom: windowSafeBottom))
    }

    /// The window's bottom safe area (the home indicator), for placing the bar.
    /// The status bar's height, which tells a Dynamic Island phone from a notched or Home-button one.
    private var windowSafeTop: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 0
    }

    private var windowSafeBottom: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.bottom ?? 0
    }

    /// The selected place, with the sheets and request handlers every place shares.
    private func phonePlaces() -> some View {
        placeStack()
        // The drawer is the way around. Anything that asked for "the menu" opens it; the floating
        // + pill stays off (paperMenuButton false), as New lives in the headers and the drawer.
        .environment(\.paperShowMenu, { Task { @MainActor in openDrawer() } })
        .environment(\.paperMenuButton, false)
        .environment(\.paperCreate, headerCreate)
        .sheet(isPresented: $showSettings) { SheetSurface { SettingsView() } }
        .sheet(isPresented: $search) { SheetSurface { PaperGlobalSearch() } }
        .sheet(isPresented: $newCustomer) { SheetSurface { NewCustomerSheet(offersBooking: true) } }
        .sheet(isPresented: $newEstimate) { SheetSurface { NewEstimateView() } }
        .sheet(item: $reviewScope) { value in SheetSurface { SavedWorkReviewView(scope: value) } }
        .onChange(of: reviewScope?.isCurrent(session: session, api: api, media: pendingMedia, outbox: outbox) ?? true) { _, valid in
            if !valid { reviewScope = nil }
        }
        .background(Theme.canvas)
        .onChange(of: store.requestedJobID, initial: true) { openRequestedJob(phone: true) }
        .onChange(of: store.jobs) { openRequestedJob(phone: true) }
        .onChange(of: store.requestedSchedule, initial: true) {
            guard store.consumeScheduleRequest(session: session.generation) else { return }
            if drawerOpen { closeDrawer() }
            schedulePath = NavigationPath()
            primaryTab = .schedule
        }
        .onChange(of: store.requestedRecord, initial: true) { openRequestedRecord(phone: true) }
        .sheet(isPresented: $workspace) { SheetSurface { WorkspaceSelectionView() } }
        .sheet(isPresented: $createJob) { SheetSurface { NewJobSheet() } }
        #if DEBUG
        .modifier(PreviewSheets(invoiceEditor: $previewInvoiceEditor, invoiceDetail: $previewInvoiceDetail,
                                estimateRevision: $previewEstimateRevision, newCustomer: $previewNewCustomer,
                                formSheet: $previewFormSheet, signature: $previewSignature, newEstimate: $previewNewEstimate))
        #endif
        .task {
            await store.refresh(api)
            #if DEBUG
            await runPreview()
            #endif
        }
    }

    #if DEBUG
    /// Screenshot and UI-test setups (`--paper-preview --paper-preview-screen <name>`).
    private func runPreview() async {
        guard PaperPreview.enabled else { return }
        defer {
            if ProcessInfo.processInfo.arguments.contains("--paper-preview-drawer-open") {
                seedPreviewRecents()
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    openDrawer()
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--perf-tab-cycle") {
            // Scripted place switching for the request-count measurement (PerfProbe).
            for tab in [PrimaryTab.customers, .schedule, .customers, .schedule, .customers] {
                try? await Task.sleep(for: .seconds(2))
                print("[perf] tab -> \(tab.rawValue)")
                primaryTab = tab
            }
            return
        }
        if PaperPreview.screen == "new-estimate" { previewNewEstimate = true; return }
        if PaperPreview.opensSheet("saved-work") {
            // Once the seeded saved work is listed, open its review the way the gear menu does.
            for _ in 0..<20 where savedWorkScope == nil { try? await Task.sleep(for: .milliseconds(500)) }
            reviewScope = savedWorkScope
        }
        if PaperPreview.screen == "offline" || PaperPreview.screen.hasPrefix("offline-") {
            // The day was opened with signal: let today's read-ahead finish, then lose signal.
            await DayPrefetch.shared.waitUntilIdle()
            // Forget reads from moments ago, as if the tech walked into the basement later.
            api.invalidateRequests()
            PaperPreviewProtocol.simulateNoSignal = true
            await session.revalidate()
            outbox.enqueue(.progress(.init(jobId: PaperPreview.jobID, to: "en_route", etaMinutes: 15)), policyVersion: session.policyVersion ?? 1)
            outbox.enqueue(.note(.init(jobId: PaperPreview.jobID, body: "Gate code 4417 — dog in the back yard.")), policyVersion: session.policyVersion ?? 1)
            let job = store.jobs.first(where: { $0.id == PaperPreview.jobID })
            switch PaperPreview.screen {
            case "offline-job", "offline-job-money":
                if let job { primaryTab = .jobs; jobsPath.append(job) }
            case "offline-followups":
                outbox.enqueue(.followUp(.init(jobId: PaperPreview.jobID, kind: FieldFollowUpRequest.Kind.notifyOffice.rawValue,
                                               reason: "Compressor on order, customer away until Friday",
                                               nextAction: "Call the customer to book the fit")), policyVersion: session.policyVersion ?? 1)
                primaryTab = .jobs
                jobsPath.append(PaperRoute.followUps(jobID: PaperPreview.jobID))
            case "offline-estimate":
                previewPlace(.estimates, then: .estimate(PaperPreview.estimate.id))
            case "offline-invoice":
                previewPlace(.invoices, then: .invoice(PaperPreview.invoice.id))
            case "offline-customer":
                if let customer = store.customers.first(where: { $0.id == PaperPreview.customerID }) {
                    primaryTab = .customers
                    customersPath.append(customer)
                }
            case "offline-customers": primaryTab = .customers
            default: break
            }
            return
        }
        if ["invoice-editor", "invoice-editor-line"].contains(PaperPreview.screen) { previewInvoiceEditor = true; return }
        if PaperPreview.screen == "invoice-detail" || PaperPreview.screen == "invoice-payment" || PaperPreview.isPaymentRefundPreview { previewInvoiceDetail = true; return }
        if ["estimate-revision", "estimate-draft", "builder-options", "builder-picker", "builder-line", "builder-text"].contains(PaperPreview.screen) { previewEstimateRevision = true; return }
        switch PaperPreview.screen {
        case "jobs", "jobs-filters": primaryTab = .jobs
        // The owner's layout leads with Home, where owners open.
        case "schedule" where PaperPreview.role == "owner": selectedTab = MenuItem.home.rawValue
        case "my-day", "schedule": primaryTab = .schedule
        case "customers": primaryTab = .customers
        // More became the drawer: these open it over Today.
        case "menu", "more", "app-menu":
            seedPreviewRecents()
            try? await Task.sleep(for: .seconds(1))
            openDrawer()
        // The Edit menu sheet is gone: menu editing is Settings › Menu and start screen.
        case "app-menu-edit": schedulePath.append(PaperRoute.customizeMenu)
        case "search", "search-typed", "search-customers":
            // `search-customers` opens the same search over Customers, where customers lead.
            if PaperPreview.screen == "search-customers" { primaryTab = .customers }
            RecentItems.shared.bind(actorID: session.user?.id ?? "preview", organizationID: session.activeOrganization?.id ?? "preview")
            RecentItems.shared.clear()
            RecentItems.shared.record(.customer, id: PaperPreview.customerID, title: "Danielle Marlowe", subtitle: "Customer")
            RecentItems.shared.record(.job, id: PaperPreview.jobID, title: "AC not cooling", subtitle: "JOB-002214 · Danielle Marlowe")
            searchModel.opened()
            pushOnCurrent(SearchRoute())
            if PaperPreview.screen == "search-typed" { searchModel.query = "AC" }
        case "search-empty", "search-phone", "search-actions", "search-street", "search-offline":
            // Recent searches and records on the empty field; the typed screens show each kind of match.
            RecentItems.shared.bind(actorID: session.user?.id ?? "preview", organizationID: session.activeOrganization?.id ?? "preview")
            RecentItems.shared.clear()
            RecentItems.shared.record(.customer, id: PaperPreview.customerID, title: "Danielle Marlowe", subtitle: "Customer")
            RecentItems.shared.record(.job, id: PaperPreview.jobID, title: "AC not cooling", subtitle: "JOB-002214 · Danielle Marlowe")
            RecentItems.shared.recordSearch("water heater")
            RecentItems.shared.recordSearch("INV-002240")
            RecentItems.shared.recordSearch("Petrov")
            primaryTab = .jobs
            if PaperPreview.screen == "search-offline" {
                // Search once with signal so the lists are saved on the phone, then lose it.
                searchModel.opened()
                await searchModel.loadRecords(api: api, session: session, store: store)
                api.invalidateRequests()
                PaperPreviewProtocol.simulateNoSignal = true
                await session.revalidate()
            }
            searchModel.opened()
            pushOnCurrent(SearchRoute())
            switch PaperPreview.screen {
            case "search-phone": searchModel.query = "555-0413"
            case "search-actions": searchModel.query = "new"
            case "search-street": searchModel.query = "birch"
            case "search-offline": searchModel.query = "chen"
            default: break
            }
            // `--paper-preview-search-query <words>`: any words, e.g. ones that match nothing.
            let args = ProcessInfo.processInfo.arguments
            if let index = args.firstIndex(of: "--paper-preview-search-query"), args.indices.contains(index + 1) {
                searchModel.query = args[index + 1]
            }
            if ProcessInfo.processInfo.arguments.contains("--paper-preview-search-submit") {
                // The same path as Return in the field: the top hit opens.
                try? await Task.sleep(for: .seconds(3))
                searchModel.submit()
            }
        case "inbox": previewPlace(.inbox)
        case "estimates": previewPlace(.estimates)
        case "invoices": previewPlace(.invoices)
        case "price-book": previewPlace(.priceBook)
        case "drafts": previewPlace(.drafts)
        case "local-fleet", "vehicle-detail": openLocal(.fleet)
        case "local-equipment", "equipment-detail": openLocal(.equipment)
        case "local-agreements": openLocal(.agreements)
        case "team", "role-editor", "member-access", "team-roles", "team-ownership", "team-invite-detail", "member-offboard": previewPlace(.team)
        case "payouts": previewPlace(.money, then: .payments)
        case "customize-menu": schedulePath.append(PaperRoute.customizeMenu)
        // Paper 87A / 77: top-level places, so they open as roots with the menu circle.
        case "properties", "property-detail": previewPlace(.properties)
        case "notifications": openNotifications()
        case "signature": previewSignature = true
        case "job-schedule", "equipment-editor", "equipment-sections": primaryTab = .jobs; previewFormSheet = PaperPreview.screen
        case "new-job", "book-job", "book-job-filled": createJob = true
        case "dispatch-board": primaryTab = .schedule
        case "create-menu": primaryTab = .jobs; createMenuOpen = true
        case "schedule-unscheduled": primaryTab = .schedule
        case "settings": showSettings = true
        case "bar-live", "bar-syncing":
            // A tech mid-job on Jobs, with two changes saved on the phone.
            RecentItems.shared.bind(actorID: session.user?.id ?? "preview", organizationID: session.activeOrganization?.id ?? "preview")
            RecentItems.shared.clear()
            RecentItems.shared.record(.customer, id: "preview-customer-2", title: "Riverstone HVAC", subtitle: "Customer")
            RecentItems.shared.record(.job, id: PaperPreview.jobID, title: "AC not cooling", subtitle: "JOB-002214")
            if PaperPreview.screen == "bar-live" { PaperPreviewProtocol.simulateNoSignal = true; await session.revalidate() }
            outbox.enqueue(.note(.init(jobId: PaperPreview.jobID, body: "Gate code 4417.")), policyVersion: session.policyVersion ?? 1)
            outbox.enqueue(.note(.init(jobId: PaperPreview.jobID, body: "Replaced the capacitor.")), policyVersion: session.policyVersion ?? 1)
            primaryTab = .jobs
        case "attention": previewPlace(.attention)
        case "owner-home":
            layout.tabs = [.home, .schedule, .money, .customers]
            selectedTab = MenuItem.home.rawValue
        case "estimate-detail", "estimate-draft-detail", "estimate-revisions": previewPlace(.estimates, then: .estimate(PaperPreview.estimate.id))
        case "reports", "export-report": previewPlace(.reports)
        case "scorecard": previewPlace(.scorecard)
        case "team-goals": previewPlace(.team, then: .teamGoals)
        case "billing": previewPlace(.billing)
        case "notices", "notice-log": previewPlace(.notices)
        case "time-clock", "time-clock-break", "time-clock-timeoff", "time-clock-fix", "time-clock-timesheet", "time-clock-date": previewPlace(.timeClock)
        case "receipts", "receipt-detail", "receipt-editor": previewPlace(.receipts)
        case "truck-stock", "truck-stock-item", "truck-stock-add", "truck-stock-restock": previewPlace(.truckStock)
        case "training", "training-license", "training-license-editor": previewPlace(.training)
        case "pipeline", "lead-detail", "lead-editor": previewPlace(.pipeline)
        case "vendors", "vendors-orders", "purchase-order", "vendor-detail", "vendor-editor", "purchase-order-receive": previewPlace(.vendors)
        case "marketing", "marketing-campaign", "marketing-sources", "checklist-templates", "checklist-template", "customer-display", "workflows": previewPlace(.marketing)
        case "business-settings": previewPlace(.businessSettings)
        case "help": schedulePath.append(PaperRoute.help)
        case "payments": schedulePath.append(PaperRoute.payments)
        case "billing-detail": previewPlace(.billing, then: .billingSchedule("00000000-0000-4000-8000-000000009501"))
        case "new-customer": primaryTab = .customers; previewNewCustomer = true
        case "revenue", "payments-list": previewPlace(.money)
        // Estimates opened from Money's own row (Paper: "from Money").
        case "money-estimates": previewPlace(.money, then: .estimates)
        case "job", "job-invoice", "job-estimates", "job-activity", "job-notes", "job-media", "job-closeout", "job-invoice-empty", "job-assign", "job-followups",
             "job-more", "job-time", "job-voice-note", "job-cancel", "job-add", "job-add-contact", "job-running-late", "job-cant-start", "job-checklist", "job-scan", "job-reschedule", "job-unpaid", "job-contact",
             "job-history", "job-history-empty", "job-onsite",
             "customer-view", "customer-view-estimates", "customer-view-invoice", "customer-view-details":
            // Another preview refresh may supersede the one awaited above. Wait for its real
            // job rather than silently leaving the test on Today when that read is still in flight.
            for _ in 0..<100 where !store.jobs.contains(where: { $0.id == PaperPreview.jobID }) {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            if let job = store.jobs.first(where: { $0.id == PaperPreview.jobID }) {
                primaryTab = .jobs
                jobsPath.append(job)
                if PaperPreview.screen == "job-media", ProcessInfo.processInfo.arguments.contains("--paper-preview-media-detail-test") {
                    jobsPath.append(PaperRoute.media(jobID: job.id, assetID: "00000000-0000-4000-8000-000000009301"))
                }
                if PaperPreview.screen == "job-closeout" || PaperPreview.screen == "job-unpaid" { jobsPath.append(PaperRoute.closeout(jobID: job.id)) }
                // v2: Assign tech is a sheet over the job (`--paper-preview-screen job-assign` opens it there).
                if PaperPreview.screen == "job-followups" { jobsPath.append(PaperRoute.followUps(jobID: job.id)) }
                if PaperPreview.screen == "job-contact", let customerID = job.customerId {
                    jobsPath.append(PaperRoute.contact(customerID: customerID, contactID: "00000000-0000-4000-8000-000000008002"))
                }
            }
        case "customer", "customer-activity", "customer-details", "customer-records", "customer-jobs", "customer-money", "customer-media", "customer-membership":
            if let customer = store.customers.first(where: { $0.id == PaperPreview.customerID }) {
                primaryTab = .customers
                customersPath.append(customer)
            }
        default: break
        }
    }

    /// Opens a place as its own root, with an optional screen pushed on it.
    private func previewPlace(_ item: MenuItem, then route: PaperRoute? = nil) {
        selectedTab = item.rawValue
        var path = NavigationPath()
        if let route { path.append(route) }
        customPaths[item.rawValue] = path
    }

    /// A few recent records so the drawer's Recents shows in screenshots.
    private func seedPreviewRecents() {
        RecentItems.shared.bind(actorID: session.user?.id ?? "preview", organizationID: session.activeOrganization?.id ?? "preview")
        guard RecentItems.shared.items.isEmpty else { return }
        RecentItems.shared.record(.customer, id: "preview-customer-2", title: "Riverstone HVAC", subtitle: "Customer")
        RecentItems.shared.record(.customer, id: PaperPreview.customerID, title: "Danielle Marlowe", subtitle: "Customer")
        if let other = store.jobs.first(where: { $0.id != PaperPreview.jobID && $0.status != "in_progress" }) {
            RecentItems.shared.record(.job, id: other.id, title: other.title, subtitle: other.shortRef)
        }
        // The job under way, so Recents shows its glyph.
        if let busy = store.jobs.first(where: { $0.status == "in_progress" && $0.id != PaperPreview.jobID }) {
            RecentItems.shared.record(.job, id: busy.id, title: busy.title, subtitle: busy.shortRef)
        }
        RecentItems.shared.record(.job, id: PaperPreview.jobID, title: store.jobs.first { $0.id == PaperPreview.jobID }?.title ?? "AC not cooling",
                                  subtitle: "JOB-002214 · Danielle Marlowe")
    }
    #endif

    private var primaryAccess: PrimaryTabAccess {
        PrimaryTabAccess(
            canViewJobs: session.can("job.view", feature: "jobs"),
            canViewCustomers: session.can("customer.view", feature: "core_crm")
        )
    }

    /// Whether the place showing is on its first screen (where the menu circle and edge swipe live).
    private var atTabRoot: Bool {
        switch selectedTab {
        case PrimaryTab.schedule.rawValue: schedulePath.isEmpty
        case PrimaryTab.jobs.rawValue: jobsPath.isEmpty
        case PrimaryTab.customers.rawValue: customersPath.isEmpty
        default: customPaths[selectedTab]?.isEmpty ?? true
        }
    }

    /// Every place opens as its own root. Picking the place already showing returns to its root.
    private func open(_ item: MenuItem) {
        if selectedTab == item.rawValue { popToRoot(item.rawValue) }
        selectedTab = item.rawValue
    }

    /// Paper 77: Notifications is a top-level place (the menu circle, never Back). It has no drawer
    /// row of its own; the drawer's bell opens it.
    static let notificationsPlace = "notifications"
    private func openNotifications() {
        if selectedTab == Self.notificationsPlace { popToRoot(Self.notificationsPlace) }
        selectedTab = Self.notificationsPlace
    }

    private func openLocal(_ section: LocalWorkspaceSection) {
        let id = "local-\(section.rawValue)"
        if selectedTab == id { popToRoot(id) }
        selectedTab = id
    }

    private func popToRoot(_ id: String) {
        switch id {
        case PrimaryTab.schedule.rawValue: schedulePath = NavigationPath()
        case PrimaryTab.jobs.rawValue: jobsPath = NavigationPath()
        case PrimaryTab.customers.rawValue: customersPath = NavigationPath()
        default: customPaths[id] = NavigationPath()
        }
    }

    /// Proxy so place switches can still be written as `primaryTab = .jobs`.
    private var primaryTab: PrimaryTab {
        get { PrimaryTab(rawValue: selectedTab) ?? .schedule }
        nonmutating set { selectedTab = newValue.rawValue }
    }

    private func customPath(_ id: String) -> Binding<NavigationPath> {
        Binding(get: { customPaths[id] ?? NavigationPath() }, set: { customPaths[id] = $0 })
    }

    @ViewBuilder private func place(_ id: String) -> some View {
        if let item = MenuItem(rawValue: id) {
            tabRoot(item)
        } else if id.hasPrefix("local-"), let section = LocalWorkspaceSection(rawValue: String(id.dropFirst(6))) {
            NavigationStack(path: customPath(id)) {
                placeRoot(id, PaperRouteView(route: .local(section)).modifier(DrawerCircleInBar())).paperDestinations()
            }
        } else if id == Self.notificationsPlace {
            NavigationStack(path: customPath(id)) {
                placeRoot(id, PaperRouteView(route: .notifications).modifier(DrawerCircleInBar())).paperDestinations()
            }
        } else {
            tabRoot(.schedule)
        }
    }

    @ViewBuilder private func tabRoot(_ item: MenuItem) -> some View {
        switch item {
        case .schedule: NavigationStack(path: $schedulePath) { placeRoot(item.rawValue, gated(.schedule) { ScheduleView() }).paperDestinations() }
        case .jobs: NavigationStack(path: $jobsPath) { placeRoot(item.rawValue, gated(.jobs) { JobsView() }).paperDestinations() }
        case .customers: NavigationStack(path: $customersPath) { placeRoot(item.rawValue, gated(.customers) { CustomersView() }).paperDestinations() }
        default:
            NavigationStack(path: customPath(item.rawValue)) {
                if let route = item.route {
                    // Places whose root shows a navigation bar carry the menu circle there, and
                    // their Paper header (Estimates, Invoices) then leaves it out.
                    placeRoot(item.rawValue, PaperRouteView(route: route)
                        .modifier(DrawerCircleInBar(enabled: !item.drawerCircleInHeader)))
                        .paperDestinations()
                }
            }
        }
    }

    /// Opens the job a Live Activity tap asked for, once the job list has it.
    private func openRequestedJob(phone: Bool) {
        guard let id = store.requestedJobID, session.can("job.view", feature: "jobs"),
              let job = id == JobActivityLink.nextJob ? PaperWorkGroups.next(store.jobs) : store.jobs.first(where: { $0.id == id })
        else { return }
        store.requestedJobID = nil
        if phone {
            if drawerOpen { closeDrawer() }
            let tabs = layout.visibleTabs(session)
            store.noteHandledNavigation(session: session.generation,
                root: tabs.contains(.schedule) || !tabs.contains(.jobs) ? "schedule" : "jobs")
            if tabs.contains(.schedule) || !tabs.contains(.jobs) {
                primaryTab = .schedule
                schedulePath = NavigationPath()
                schedulePath.append(job)
            } else {
                primaryTab = .jobs
                jobsPath = NavigationPath()
                jobsPath.append(job)
            }
        }
    }

    /// Opens search with the words a Siri or Shortcuts search asked for.
    private func openRequestedSearch(phone: Bool) {
        guard let query = store.requestedSearch else { return }
        let saved = store.rememberedRoot(session: session.generation)
        let permitted = saved.flatMap(StartupDestination.init(rawValue:))?.permitted(session) ?? false
        selectedTab = StartupDestination.searchRoot(current: selectedTab, remembered: saved,
                                                    phoneVisible: phoneShellVisible, rememberedAllowed: permitted)
        store.noteHandledNavigation(session: session.generation, root: selectedTab)
        store.requestedSearch = nil
        if phone {
            if drawerOpen { closeDrawer() }
            if !barSearching { openBarSearch() }
            searchModel.query = query
        }
    }

    /// Opens the customer, estimate or invoice a link or notification asked for (RecordLink), on
    /// the place it belongs to when this person can open it, else on the place showing.
    private func openRequestedRecord(phone: Bool) {
        guard let record = store.requestedRecord else { return }
        store.requestedRecord = nil
        let access = record.access
        guard session.can(access.capability, feature: access.feature) else { return }
        var target = NavigationPath()
        let home: MenuItem
        switch record {
        case .customer(let id):
            target.append(store.customers.first { $0.id == id } ?? Customer(id: id, name: "Customer", archived: nil, createdAt: nil))
            home = .customers
        case .estimate(let id): target.append(PaperRoute.estimate(id)); home = .estimates
        case .invoice(let id): target.append(PaperRoute.invoice(id)); home = .invoices
        }
        guard phone else { return }
        let root = home.permitted(session) ? home.rawValue : selectedTab
        store.noteHandledNavigation(session: session.generation, root: root)
        if drawerOpen { closeDrawer() }
        if home == .customers, MenuItem.customers.permitted(session) {
            primaryTab = .customers
            customersPath = target
        } else if home.permitted(session) {
            selectedTab = home.rawValue
            customPaths[home.rawValue] = target
        } else {
            // No list of its own to sit on: it opens over the place showing, so Back returns there.
            switch selectedTab {
            case PrimaryTab.schedule.rawValue: schedulePath = target
            case PrimaryTab.jobs.rawValue: jobsPath = target
            case PrimaryTab.customers.rawValue: customersPath = target
            default: customPaths[selectedTab] = target
            }
        }
    }

    @ViewBuilder private func gated<Content: View>(_ destination: PrimaryTab, @ViewBuilder content: () -> Content) -> some View {
        if primaryAccess.canOpen(destination) {
            content()
        } else {
            VStack(spacing: 0) {
                PaperHeader(title: destination.title, subtitle: "Access unavailable")
                PaperEmptyState(symbol: destination.symbol, title: "\(destination.title) unavailable",
                                message: primaryAccess.unavailableMessage(for: destination))
                Spacer()
            }
            .background(Theme.canvas)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

}

/// The menu circle in the navigation bar, for place roots that show one (Inbox, Estimates, Reports,
/// Team, …). The screen inside then gets no drawer of its own, so a Paper header there draws no
/// second circle. Shows only while the shell offers the drawer, so pushed screens keep Back.
private struct DrawerCircleInBar: ViewModifier {
    var enabled = true
    @Environment(\.paperDrawer) private var drawer

    func body(content: Content) -> some View {
        if enabled, let drawer, drawer.showsCircle {
            content
                .environment(\.paperDrawer, nil)
                .toolbar {
                    ThorbisToolbarItem(placement: .topBarLeading) { DrawerMenuCircle(control: drawer) }
                }
        } else if enabled, drawer != nil {
            // The bottom bar is on: More is the door, so the bar carries no circle.
            content.environment(\.paperDrawer, nil)
        } else {
            content
        }
    }
}

#if DEBUG
/// Screenshot-only sheets, kept off the shell's long modifier chain.
struct PreviewSheets: ViewModifier {
    @Binding var invoiceEditor: Bool
    @Binding var invoiceDetail: Bool
    @Binding var estimateRevision: Bool
    @Binding var newCustomer: Bool
    @Binding var formSheet: String?
    @Binding var signature: Bool
    @Binding var newEstimate: Bool
    @State private var createdEstimateID: String?
    @State private var openedEstimate: OpenedEstimate?
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var store: Store

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $invoiceEditor) { SheetSurface {
                NavigationStack { InvoiceLineEditorView(invoice: PaperPreview.invoice) { _ in } }
                    .presentationDetents([.large])
            } }
            .sheet(isPresented: $invoiceDetail) { SheetSurface {
                NavigationStack {
                    InvoiceDetailView(id: PaperPreview.invoiceDetailPreviewID).paperDestinations()
                        // `--paper-preview-sheet-pushed`: a screen pushed inside this sheet, which keeps
                        // the round Back alone (no drawer circle in sheets).
                        .thorbisDestination(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--paper-preview-sheet-pushed"))) {
                            EstimateDetailView(id: PaperPreview.estimate.id)
                        }
                }
            } }
            .sheet(isPresented: $estimateRevision) { SheetSurface {
                EstimateRevisionEditorView(estimate: PaperPreview.screen == "estimate-draft" ? PaperPreview.draftEstimate
                                           : PaperPreview.screen.hasPrefix("builder-") ? PaperPreview.optionsEstimate : PaperPreview.estimate) { _ in }
                    .environmentObject(api).environmentObject(session).environmentObject(store)
            } }
            .sheet(isPresented: $newCustomer) { SheetSurface { NewCustomerSheet(offersBooking: true) } }
            .modifier(PreviewFormSheet(screen: $formSheet))
            .sheet(isPresented: $signature) { SheetSurface {
                SignatureCaptureSheet(title: "Approve $970.00", summary: "By signing, Danielle Marlowe approves \"AC repair and compressor replacement\" as shown.",
                                      jobID: PaperPreview.jobID, suggestedName: "Danielle Marlowe", heading: "Sign estimate") { _ in nil }
            } }
            .sheet(isPresented: $newEstimate, onDismiss: {
                guard EstimateRecoveryPreview.enabled, let id = createdEstimateID else { return }
                createdEstimateID = nil
                openedEstimate = OpenedEstimate(id: id, present: false)
            }) { SheetSurface {
                NewEstimateView(customerID: PaperPreview.customerID,
                                jobID: ProcessInfo.processInfo.arguments.contains("--paper-preview-estimate-recovery-standalone") ? nil : PaperPreview.jobID,
                                title: "AC not cooling") { estimate in
                    if EstimateRecoveryPreview.enabled { createdEstimateID = estimate.id }
                }
            } }
            .sheet(item: $openedEstimate) { opened in SheetSurface {
                NavigationStack {
                    EstimateDetailView(id: opened.id, jobID: PaperPreview.jobID)
                        .safeAreaInset(edge: .top) {
                            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                                Text("Sample requests")
                                    .accessibilityIdentifier("estimate-recovery-detail-counts")
                                    .accessibilityValue(EstimateRecoveryPreview.shared.counts)
                            }
                        }
                }
            } }
    }
}
#endif

/// Secondary destinations pushed onto the current place's stack.
enum PaperRoute: Hashable {
    case inbox, estimates, invoices, priceBook, revenue, drafts
    case local(LocalWorkspaceSection)
    case closeout(jobID: String)
    case team
    case reports
    case scorecard
    case teamGoals
    /// Lists opened from the scorecard, filtered to the records behind a number (TG-19).
    case filteredInvoices(RecordFilter)
    case filteredEstimates(RecordFilter)
    case filteredJobs(RecordFilter)
    case assign(jobID: String)
    case billing
    case billingSchedule(String)
    case notices
    /// Paper 77: the bell's own screen, the person's staff notices.
    case notifications
    case estimate(String)
    case invoice(String)
    case followUps(jobID: String)
    case customizeMenu
    case whatsNew
    case attention
    /// The owner's Home and the lists behind its figures.
    case home
    case homeList(HomeList)
    case payments
    case businessSetup
    case timeClock, receipts, truckStock, training, pipeline, vendors, marketing, help
    case companyDetails
    case properties
    case importCustomers
    case job(String)
    case media(jobID: String, assetID: String)
    case note(jobID: String, noteID: String)
    case contact(customerID: String, contactID: String)
    case location(customerID: String, locationID: String)
    /// A property known only by its own id (a search result).
    case property(String)
}

private struct PaperDestinations: ViewModifier {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController

    func body(content: Content) -> some View {
        content
            // tabletReadable: iPad's detail column caps pushed screens at a readable width.
            .thorbisDestination(for: Job.self) { JobDetailView(jobId: $0.id).tabletReadable() }
            .thorbisDestination(for: Customer.self) { CustomerDetailView(customer: $0).tabletReadable() }
            .thorbisDestination(for: PaperRoute.self) { PaperRouteView(route: $0).tabletReadable() }
            .thorbisDestination(for: SearchRoute.self) { _ in SearchRoutePage() }
    }
}

/// The screen for a route, used both as a pushed destination and as a custom tab's root.
struct PaperRouteView: View {
    let route: PaperRoute
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController

    var body: some View {
        switch route {
        case .inbox:
            // A saved route cannot expose communications after release access changes.
            if MenuItem.inbox.permitted(session) {
                CommsInboxView(access: CommsInboxAccess(session), actorID: session.user?.id,
                               organizationID: session.activeOrganization?.id).id(session.generation)
            } else {
                NotificationsFeedView().id(session.generation)
            }
        case .estimates: EstimatesView()
        case .invoices: InvoicesView()
        case .priceBook:
            WorkspacePriceBookView(api: api, canList: true, canViewDetail: session.can("pricebook.edit", feature: "price_book")).id(session.generation)
        // Paper 59 / 54: Money is its own page; the reports are one row away (Paper 60).
        case .revenue: MoneyHomeView().id(session.generation)
        case .drafts:
            if MenuItem.drafts.permitted(session), let actor = session.user?.id, let org = session.activeOrganization?.id {
                InboxLocalDraftView(actorID: actor, organizationID: org)
            } else {
                NotificationsFeedView().id(session.generation)
            }
        case .closeout(let jobID): JobCloseoutView(jobID: jobID)
        case .team: TeamView()
        case .reports: ReportsSummaryView().id(session.generation)
        case .scorecard:
            if session.isFeatureOn(AlphaFeature.teamGoals) { ScorecardView() }
            else { AlphaFeatureUnavailableView(title: "Scorecard") }
        case .teamGoals:
            if session.isFeatureOn(AlphaFeature.teamGoals) { TeamGoalsView() }
            else { AlphaFeatureUnavailableView(title: "Team goals") }
        case .filteredInvoices(let filter): InvoicesView(filter: filter)
        case .filteredEstimates(let filter): EstimatesView(filter: filter)
        case .filteredJobs(let filter): FilteredJobsView(filter: filter)
        case .assign(let jobID): JobAssignmentView(jobID: jobID)
        case .billing:
            if session.can("invoice.view", feature: "progress_billing") { BillingSchedulesView() }
            else { AlphaFeatureUnavailableView(title: "Billing schedules") }
        case .billingSchedule(let id):
            if session.can("invoice.view", feature: "progress_billing") { BillingScheduleDetailView(scheduleID: id) }
            else { AlphaFeatureUnavailableView(title: "Billing schedules") }
        case .notices: NoticeSettingsView()
        case .notifications: NotificationsFeedView().id(session.generation)
        case .estimate(let id): EstimateDetailView(id: id)
        case .invoice(let id): InvoiceDetailView(id: id)
        case .followUps(let jobID): JobFollowUpsView(jobID: jobID)
        case .customizeMenu: CustomizeMenuView()
        case .whatsNew: WhatsNewHistoryView()
        case .attention: NeedsAttentionView()
        case .home: OwnerHomeView()
        case .homeList(let list): OwnerHomeListView(list: list)
        case .payments: PaymentsSetupView(showsPayouts: true)
        case .businessSetup: BusinessSetupView()
        case .timeClock:
            if session.isFeatureOn(AlphaFeature.deviceBooks) { TimeClockView().id(session.generation) }
            else { AlphaFeatureUnavailableView(title: "Time clock") }
        case .receipts:
            if session.isFeatureOn(AlphaFeature.deviceBooks) { ReceiptsView().id(session.generation) }
            else { AlphaFeatureUnavailableView(title: "Receipts") }
        case .truckStock:
            if session.isFeatureOn(AlphaFeature.deviceBooks) { TruckStockView().id(session.generation) }
            else { AlphaFeatureUnavailableView(title: "Truck stock") }
        case .training:
            if session.isFeatureOn(AlphaFeature.deviceBooks) { TrainingView().id(session.generation) }
            else { AlphaFeatureUnavailableView(title: "Training") }
        case .pipeline:
            if session.isFeatureOn(AlphaFeature.deviceBooks) { PipelineView().id(session.generation) }
            else { AlphaFeatureUnavailableView(title: "Pipeline") }
        case .vendors:
            if session.isFeatureOn(AlphaFeature.deviceBooks) { VendorsAndOrdersView().id(session.generation) }
            else { AlphaFeatureUnavailableView(title: "Vendors and POs") }
        case .marketing:
            if session.isFeatureOn(AlphaFeature.deviceBooks) { MarketingView().id(session.generation) }
            else { AlphaFeatureUnavailableView(title: "Marketing") }
        case .help: HelpView()
        case .companyDetails: CompanyDetailsView()
        case .properties: PropertiesView()
        case .importCustomers: CustomerImportView()
        case .job(let id): JobDetailView(jobId: id)
        case .media(let jobID, let assetID): JobMediaDetailView(jobID: jobID, assetID: assetID)
        case .note(let jobID, let noteID): JobNoteDetailView(jobID: jobID, noteID: noteID)
        case .contact(let customerID, let contactID): CustomerContactDetailView(customerID: customerID, contactID: contactID)
        case .location(let customerID, let locationID): ServiceLocationDetailView(customerID: customerID, locationID: locationID)
        case .property(let id): PropertyPage(locationID: id)
        case .local(let section):
            if let feature = section.requiredFeature, !session.isFeatureOn(feature) {
                AlphaFeatureUnavailableView(title: section.title)
            } else if let actor = session.user?.id, let org = session.activeOrganization?.id {
                LocalWorkspaceView(section: section, actorID: actor, organizationID: org)
            }
        }
    }
}

/// Fail-closed screen for direct routes whose feature is not enabled for this company.
private struct AlphaFeatureUnavailableView: View {
    let title: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PaperPageTitle(title: title, subtitle: "Not available for this company", columnInset: PaperCardMetrics.margin)
                Text("This feature isn\u{2019}t enabled for your workspace right now.")
                    .font(Theme.font(15)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, PaperCardMetrics.margin + 4)
            }
            .padding(.bottom, 32)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    func paperDestinations() -> some View { modifier(PaperDestinations()) }
}

#if DEBUG
/// Screenshot-only: presents a redesigned form sheet by preview screen name.
private struct PreviewFormSheet: ViewModifier {
    @Binding var screen: String?
    private var shown: Binding<Bool> { Binding(get: { screen != nil }, set: { if !$0 { screen = nil } }) }

    func body(content: Content) -> some View {
        content.sheet(isPresented: shown) { SheetSurface {
            if screen == "job-schedule" {
                QuickScheduleSheet(jobID: PaperPreview.jobID)
            } else if screen == "equipment-sections" {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        CustomerMembershipSection(customerID: PaperPreview.customerID)
                        CustomerEquipmentSection(customerID: PaperPreview.customerID, locations: [])
                    }
                    .padding(.horizontal, PaperCardMetrics.margin).padding(.vertical, 24)
                }
                .background(Theme.canvas)
            } else {
                EquipmentEditor(customerID: PaperPreview.customerID, locations: [], existing: nil) {}
            }
        } }
    }
}
#endif

#if DEBUG
/// Screenshot-only (`--paper-preview-landscape`): iPadOS's windowed mode refuses programmatic
/// rotation, so the app is laid out at the landscape size and turned a quarter. The capture is
/// turned back afterwards. Layout is real; safe areas are approximate.
/// `--paper-preview-window-width 375`: the app drawn in a narrow window at the leading edge, the
/// way Slide Over or a narrow Split View gives it compact width on iPad. Screenshot-only.
private struct PreviewWindowWidth: ViewModifier {
    static var width: CGFloat? {
        let args = ProcessInfo.processInfo.arguments
        guard PaperPreview.enabled, let index = args.firstIndex(of: "--paper-preview-window-width"), args.indices.contains(index + 1),
              let value = Double(args[index + 1]) else { return nil }
        return CGFloat(value)
    }

    func body(content: Content) -> some View {
        if let width = Self.width {
            HStack(spacing: 0) {
                content
                    .environment(\.horizontalSizeClass, .compact)
                    .frame(width: width)
                    .clipped()
                Color.black.opacity(0.5).ignoresSafeArea()
            }
        } else {
            content
        }
    }
}

private struct PreviewLandscape: ViewModifier {
    func body(content: Content) -> some View {
        if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-landscape") {
            GeometryReader { geometry in
                content
                    .frame(width: geometry.size.height, height: geometry.size.width)
                    .rotationEffect(.degrees(90))
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
        } else {
            content
        }
    }
}
#endif
