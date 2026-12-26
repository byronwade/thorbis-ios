import CoreSpotlight
import Combine
import SwiftUI

@main
struct ThorbisApp: App {
    @UIApplicationDelegateAdaptor(ThorbisAppDelegate.self) private var appDelegate
    @AppStorage("thorbis.appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var api: APIClient
    @StateObject private var store: Store
    @StateObject private var session: SessionController
    @StateObject private var inboxBoard: InboxLocalDrafts
    @StateObject private var connectivity = ConnectivityMonitor()
    @StateObject private var pendingMedia: PendingMediaStore
    @StateObject private var outbox: FieldOutbox
    @StateObject private var live: LiveChanges
    @StateObject private var menuLayout = MenuLayout()
    @StateObject private var whatsNew: WhatsNew
    @StateObject private var appUpdate: AppUpdateGate
    /// The company's time zone, which every visit and day is shown in.
    @StateObject private var clock: CompanyClock
    @State private var publicEstimateToken: String?
    /// Paper 05A–05C: an invitation being accepted, from a link or the login screen's paste.
    @ObservedObject private var pendingInvitation = PendingInvitation.shared
    /// Paper 01–03: the intro shows once, before the first sign-in on this phone.
    @State private var showsIntro = ThorbisApp.introOnLaunch()

    /// Screenshot and UI-test runs (`--paper-preview`) go straight to Login, as they always have.
    private static func introOnLaunch() -> Bool {
        #if DEBUG
        if PaperPreview.enabled { return false }
        #endif
        return AppIntroGate.shouldShow()
    }
    @State private var lastSavedCopyCheck = Date.distantPast
    @StateObject private var estimateHandoff: JobEstimateHandoffPresenter
    @StateObject private var legacyHandoff = LegacyCustomerPresenter()

    init() {
        _estimateHandoff = StateObject(wrappedValue: JobEstimateHandoffPresenter(
            arbiter: CustomerHandoffArbiter(), sceneWindow: CustomerProtectedSceneWindow()))
        // Popovers put the keyboard away before opening; they need to know whether it is up.
        ThorbisKeyboard.watch()
        #if DEBUG
        let api = PaperPreview.enabled ? PaperPreview.api() : APIClient()
        let session = SessionController(api: api, defaults: PaperPreview.enabled ? PaperPreview.defaults() : .standard)
        #else
        let api = APIClient()
        let session = SessionController(api: api)
        #endif
        #if DEBUG
        let clock = PaperPreview.enabled ? PaperPreview.companyClock() : CompanyClock()
        #else
        let clock = CompanyClock()
        #endif
        api.onCompanyTimeZone = { [weak clock] organizationID, name in clock?.heard(name, for: organizationID) }
        let inboxBoard = InboxLocalDrafts()
        #if DEBUG
        let outbox = PaperPreview.enabled ? PaperPreview.outbox() : FieldOutbox()
        #else
        let outbox = FieldOutbox()
        #endif
        #if DEBUG
        let pendingMedia = PaperPreview.enabled ? PaperPreview.mediaStore() : PendingMediaStore.shared
        #else
        let pendingMedia = PendingMediaStore.shared
        #endif
        let store = Store { [weak session] api in
            guard let session else { throw CancellationError() }
            return try await Store.fetchAuthorized(api: api, session: session)
        }
        store.lookUpNames = { [weak session] api, ids in
            guard let session, session.phase == .ready, session.can("customer.view", feature: "core_crm") else { return [:] }
            return await api.customerNames(ids)
        }
        session.onInvalidate = { [weak store, weak pendingMedia] in
            CommsLocalStore.invalidateCached()
            DayPrefetch.shared.cancel()
            store?.invalidate()
            pendingMedia?.bind(nil)
            JobLiveActivity.retire()
        }
        session.onJobAuthorityRevoked = { JobLiveActivity.retire(); TodaySnapshot.clear() }
        session.onSignedOut = { [weak store, weak outbox, weak pendingMedia, weak api, weak clock] in
            clock?.forgetAll()
            DayPrefetch.shared.cancel()
            api?.savedCopyScope = nil
            SavedCopyStore.shared.clearAll()
            CommsLocalStore.clearAll()
            store?.cache.clearAll()
            outbox?.clearAll()
            pendingMedia?.clearAll()
            JobDetailCache.clearAll()
            TodaySnapshot.clear()
            JobInvoiceMemory.clear()
            JobChecklistStore.clearAll()
            ChecklistDraftStore.clearAll()
            OfficeContact.clearAll()
            IssuedPapers.clearAll()
            PendingTeamGoalEdits().clearAll()
            PendingOrganizationFacts().clearAll()
            BillingMoneyIntents().clearAll()
            TeamGoalsCache.clear()
            ReviewRequestsCache.clear()
            Task { @MainActor in RecentItems.shared.clear(); SpotlightIndex.shared.clear() }
        }
        session.onLeftCompany = { [weak store, weak outbox, weak pendingMedia, weak api] actorID, organizationID in
            // Only this company's own copies and queue; another company's unsent work stays.
            DayPrefetch.shared.cancel()
            api?.savedCopyScope = nil
            SavedCopyStore.shared.clear(scope: SavedCopies.scope(actorID: actorID, organizationID: organizationID))
            CommsLocalStore.clear(actorID: actorID, organizationID: organizationID)
            store?.cache.clear(actorID: actorID, organizationID: organizationID)
            outbox?.clearWorkspace()
            pendingMedia?.clearWorkspace()
            UnsentWork.forget(actorID: actorID, organizationID: organizationID)
            // These hold server answers only, for whichever company was open last.
            JobDetailCache.clearAll()
            JobInvoiceMemory.clear()
            TeamGoalsCache.clear()
            ReviewRequestsCache.clear()
            Task { @MainActor in SpotlightIndex.shared.clear() }
        }
        session.onVerifiedIdentity = { [weak inboxBoard, weak store, weak outbox, weak pendingMedia, weak api, weak clock, weak session] actorID, organizationID in
            // First: everything below, and every screen, counts days in the company's time.
            clock?.open(actorID == nil ? nil : organizationID)
            if let actorID, let organizationID {
                inboxBoard?.bind(actorID: actorID, organizationID: organizationID)
            } else {
                inboxBoard?.clear()
            }
            outbox?.bind(actorID: actorID, organizationID: organizationID)
            store?.bindCache(actorID: actorID, organizationID: organizationID, edits: outbox)
            if let actorID, let organizationID {
                let scope = SavedCopies.scope(actorID: actorID, organizationID: organizationID)
                if api?.savedCopyScope != scope { SavedCopyStore.shared.prune(scope: scope) }
                api?.savedCopyScope = scope
            } else {
                DayPrefetch.shared.cancel()
                api?.savedCopyScope = nil
                // Expired, signed out elsewhere, no workspace: the widgets stop showing customers.
                TodaySnapshot.clear()
            }
            PushNotifications.shared.identityChanged(signedIn: actorID != nil && organizationID != nil,
                                                      startingSetup: session?.startBusinessSetup == true)
            if let actorID, let organizationID, let origin = api?.normalizedOrigin {
                pendingMedia?.bind(PendingMediaScope(actorID: actorID, organizationID: organizationID, origin: origin))
            } else { pendingMedia?.bind(nil) }
            Task { @MainActor in
                RecentItems.shared.bind(actorID: actorID, organizationID: organizationID)
                SpotlightIndex.shared.bind(actorID: actorID, organizationID: organizationID)
            }
        }
        store.onRefreshed = { [weak session, weak api] jobs, customers in
            guard let session, session.phase == .ready else { return }
            // An emptied list replaces the widgets' old rows; the writer skips an empty store so a
            // cold launch does not flash "No more jobs today".
            if jobs.isEmpty, session.can("job.view", feature: "jobs") { TodaySnapshot.save(TodaySnapshot(items: [], writtenAt: Date(), timeZone: CompanyTime.known?.identifier)) }
            if let api { DayPrefetch.shared.start(jobs: jobs, api: api, session: session) }
            SpotlightIndex.shared.replace(jobs: jobs, customers: customers,
                                          includeJobs: session.can("job.view", feature: "jobs"),
                                          includeCustomers: session.can("customer.view", feature: "core_crm"))
        }
        SpotlightIndex.shared.onOpen = { [weak store] target in
            switch target {
            case .job(let id): store?.requestedJobID = id
            case .customer(let id): store?.requestedRecord = .customer(id)
            }
        }
        // What waits on this phone shows in every list and opens like any other record.
        outbox.onWaitingRecords = { [weak api] waiting in api?.waiting = waiting }
        outbox.onRecordSent = { [weak store] id, sentAs in store?.recordSent(id, as: sentAs) }
        outbox.follow(pendingMedia) { [weak session, weak api, weak outbox, weak store] in
            guard let session, let api, let outbox, session.phase == .ready, !session.isOffline, !outbox.syncing else { return }
            await outbox.drain(api: api, useCommandEndpoint: session.isFeatureOn("offline_sync"))
            if outbox.lastSyncSent > 0 { await store?.refresh(api) }
        }
        // One line to the server tells every open screen what changed (LiveChanges.swift).
        let live = LiveChanges(connect: { [weak api] since in
            guard let api else { throw CancellationError() }
            return try await api.liveChanges(since: since)
        })
        live.onNews = { [weak api, weak session, weak store] news in
            api?.serverChanged()
            if news.concerns(.any(.customer)) { store?.customerChanges += 1 }
            if news.concerns(.any(.priceBook)) { PriceBookCatalog.shared.serverChanged() }
            // A role or a permission changed: read this person's own session and features again.
            if news.concerns(.any(.access)) { Task { await session?.revalidate() } }
        }
        // The jobs and customers every list shares are read here once, not by each screen.
        live.always([.any(.job), .any(.customer)]) { [weak store, weak api] in
            guard let store, let api else { return }
            await store.refresh(api)
        }
        // Lock Screen and Dynamic Island step buttons run here, through the same session and outbox.
        JobStepIntentRunner.configure(api: api, session: session, outbox: outbox, store: store)
        PushNotifications.shared.start(api: api, store: store, pushOn: { [weak session] in session?.isOn(.staffPush) ?? false })
        session.onWillUnbindDevice = { await PushNotifications.shared.unbind() }
        store.onUnauthorized = { [weak session] in Task { await session?.restore() } }
        PaperChrome.configureNavigationBar()
        #if DEBUG
        PerfProbe.runDateBenchmark()
        _whatsNew = StateObject(wrappedValue: PaperPreview.enabled ? WhatsNew(defaults: PaperPreview.defaults()) : WhatsNew())
        let appUpdate = PaperPreview.enabled ? PaperPreview.updateGate() : AppUpdateGate()
        #else
        _whatsNew = StateObject(wrappedValue: WhatsNew())
        let appUpdate = AppUpdateGate()
        #endif
        api.onMinimumBuild = { [weak appUpdate] in appUpdate?.heard($0) }
        _appUpdate = StateObject(wrappedValue: appUpdate)
        _clock = StateObject(wrappedValue: clock)
        _api = StateObject(wrappedValue: api)
        _store = StateObject(wrappedValue: store)
        _session = StateObject(wrappedValue: session)
        _inboxBoard = StateObject(wrappedValue: inboxBoard)
        _outbox = StateObject(wrappedValue: outbox)
        _live = StateObject(wrappedValue: live)
        _pendingMedia = StateObject(wrappedValue: pendingMedia)
        #if DEBUG
        _publicEstimateToken = State(initialValue: PaperPreview.enabled && PaperPreview.screen == "public-estimate" ? "preview-estimate" : nil)
        #else
        _publicEstimateToken = State(initialValue: nil)
        #endif
    }

    @ViewBuilder private var appContent: some View {
        if let publicEstimateToken {
            PublicEstimateActionView(token: publicEstimateToken) {
                self.publicEstimateToken = nil
            }
            .id(publicEstimateToken)
        } else if let invitationID = pendingInvitation.id {
            // Hosted above the phase switch: signing in or creating the account mid-flow must not
            // tear the invitation down.
            JoinTeamFlow(invitationID: invitationID,
                         onClose: { pendingInvitation.id = nil },
                         onFinished: { pendingInvitation.id = nil })
                .id(invitationID)
        } else {
            switch session.phase {
            case .restoring:
                SessionLoadingView(message: session.signingOut ? String(localized: "Signing out…") : String(localized: "Opening your workspace…"))
            case .signedOut where showsIntro:
                AppIntroView { _ in
                    AppIntroGate.markSeen()
                    showsIntro = false
                }
            case .signedOut, .failed:
                LoginView()
                    .onAppear { whatsNew.signedInThisLaunch = true }
            case .choosingWorkspace, .noWorkspace:
                WorkspaceSelectionView().leftCompanyNotice()
            case .ready where session.signingOut:
                // Sign-out first waits for this phone's alerts to stop. Anything saved in the app
                // during that wait would be deleted unseen, so the app is closed already.
                SessionLoadingView(message: String(localized: "Signing out…"))
            case .ready:
                // Made again when the company's zone changes its times, never while something is open.
                RootView().id("\(session.generation)|\(clock.redraws)").modifier(CompanyTimeRedraw(clock: clock))
                    .businessSetupPrompt().inboxTextPresenter().inboxEmailPresenter().leftCompanyNotice().reopenedCompanyNotice()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
            Group {
                #if DEBUG
                if PaperPreview.enabled, PaperPreview.screen.hasPrefix("present-") {
                    CustomerPresentationPreview(screen: PaperPreview.screen)
                } else if PaperPreview.enabled, PaperPreview.screen.hasPrefix("glance-") {
                    GlanceGallery(screen: PaperPreview.screen)
                } else if PaperPreview.enabled, PaperPreview.screen.hasPrefix("tool-") {
                    OnsiteToolsPreview(screen: PaperPreview.screen)
                } else if PaperPreview.enabled, let screen = PaperPreview.onboardingScreen {
                    OnboardingPreview(screen: screen)
                } else if PaperPreview.enabled, let screen = PaperPreview.statesScreen {
                    StatesPreview(screen: screen)
                } else {
                    appContent
                }
                #else
                appContent
                #endif
            }
            }
            .fullScreenCover(isPresented: Binding(get: { estimateHandoff.active != nil && !estimateHandoff.usesSceneWindow }, set: { _ in })) {
                if let model = estimateHandoff.active {
                    JobEstimateProtectedOwner(model: model, presenter: estimateHandoff)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .environmentObject(estimateHandoff)
            .environmentObject(legacyHandoff)
            .environmentObject(api)
            .environmentObject(store)
            .environmentObject(session)
            .environmentObject(inboxBoard)
            .environmentObject(connectivity)
            .environmentObject(outbox)
            .environment(\.waitingRecords, outbox.waitingRecords)
            .environment(\.noSignal, session.isOffline)
            .environmentObject(pendingMedia)
            .environmentObject(menuLayout)
            .environmentObject(whatsNew)
            .environmentObject(appUpdate)
            // Date pickers follow the company's clock too, so the time picked is the time booked.
            .environment(\.timeZone, clock.zone ?? .autoupdatingCurrent)
            .environment(\.calendar, clock.zone == nil ? .autoupdatingCurrent : .company)
            .environment(\.liveChanges, live)
            .font(Theme.font(15))
            .foregroundStyle(Theme.foreground)
            .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
            .tint(Theme.brandText)
            #if DEBUG
            .safeAreaInset(edge: .top, spacing: 0) {
                if PaperPreview.enabled && ProcessInfo.processInfo.arguments.contains("--paper-preview-review-failure") {
                    PaperPreview.reviewConnectionControl
                }
            }
            // Takes its own room at the top so it never covers a screen's back button or title.
            .safeAreaInset(edge: .top, spacing: 0) { if PaperPreview.enabled { PaperPreview.banner.allowsHitTesting(false) } }
            // `--paper-preview-scroll center|bottom`: opens scroll views part-way so lower sections can be captured.
            .modifier(PaperPreviewScrollAnchor())
            .task { if PaperPreview.enabled { await ScreenAtRest.signalPreviewSheet() } }
            #endif
            .task {
                connectivity.onReconnect = { Task { await resync() } }
                api.onSavedCopyServed = {
                    // A read fell back to the phone's copy: let the session confirm it is offline,
                    // so the banner says so. At most once a minute.
                    guard !session.isOffline, Date().timeIntervalSince(lastSavedCopyCheck) > 60 else { return }
                    lastSavedCopyCheck = Date()
                    Task { await session.revalidate() }
                }
                store.onServerReached = {
                    // Any answer from the server (including pull to refresh) ends offline mode.
                    guard session.isOffline else { return }
                    Task { await resync() }
                }
                live.onReady = {
                    // The line is up, so the server can be reached: end offline mode and send what waited.
                    guard session.isOffline else { return }
                    Task { await resync() }
                }
                await session.restore()
            }
            .onChange(of: livePlace, initial: true) { _, place in live.follow(place) }
            .task(id: session.isOffline) {
                // Kept reads answer from the phone at once while the session knows it is offline.
                api.knownOffline = session.isOffline
                // While offline, keep checking with backoff in case no network event fires
                // (captive Wi-Fi, a server outage, a cellular hand-off).
                var delay: UInt64 = 15
                while session.isOffline, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                    guard !Task.isCancelled, session.isOffline else { return }
                    await resync()
                    delay = min(delay * 2, 120)
                }
            }
            .onChange(of: session.reopenedCompany?.id) { _, reopened in
                // The company on screen was opened again: send what waited and read its lists again.
                guard reopened != nil else { return }
                Task { await resync() }
            }
            .task(id: session.verificationRevision) { await clock.refresh(api: api, session: session) }
            .task(id: outbox.nextRetry) {
                // Work the server failed on is tried again when its wait is over, while the app is
                // open. The sync runs on its own: it changes the time this waits on. A sync that
                // stops before it reaches that work leaves the time as it was, so this keeps going.
                guard let due = outbox.nextRetry else { return }
                var wait = OutboxRetry.sleep(until: due, from: .now)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    if session.phase == .ready, !session.isOffline { Task { await resync() } }
                    wait = OutboxRetry.longestWait
                }
            }
            .task(id: outbox.stoppedAt) {
                // The signal went while work was being sent. The session finds out here, and the
                // check above goes on until it is back; a passing loss is tried again in a minute.
                guard outbox.stoppedAt != nil, session.phase == .ready else { return }
                if !session.isOffline { await session.revalidate() }
                guard !Task.isCancelled, !session.isOffline else { return }
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, session.phase == .ready, !session.isOffline else { return }
                Task { await resync() }
            }
            .onChange(of: scenePhase) { _, phase in
                // Re-check without tearing down the session, the loaded work or navigation.
                guard phase == .active, session.phase == .ready else { return }
                Task { await resync() }
            }
            .onOpenURL { url in
                whatsNew.skipThisLaunch = true
                if let invitationID = InvitationLink.id(from: url) {
                    pendingInvitation.id = invitationID
                } else if let token = PublicEstimateActionLink.token(from: url) {
                    publicEstimateToken = token
                } else if let query = SearchLink.query(from: url) {
                    store.requestedSearch = query
                } else if let jobID = JobActivityLink.jobID(from: url) {
                    store.requestedJobID = jobID
                } else if let record = RecordLink(url: url) {
                    store.requestedRecord = record
                } else if url.scheme == "thorbis", url.host() == "schedule" {
                    store.requestedSchedule += 1
                }
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                whatsNew.skipThisLaunch = true
                SpotlightIndex.shared.open(identifier: identifier)
            }
        }
        // Hardware keyboard: the menu bar's commands, so no hidden buttons sit in the view tree
        // (they showed up as extra "New job" / "Search" buttons for VoiceOver and UI tests).
        .commands { KeyboardCommands() }
    }
}

extension ThorbisApp {
    /// Who the live line is open for: a person signed in to a company, with the app on screen and a
    /// connection. Nil closes it; coming back opens it at once where it left off.
    private var livePlace: LivePlace? {
        #if DEBUG
        // The samples have no server to listen to.
        if PaperPreview.enabled { return nil }
        #endif
        guard session.phase == .ready, !session.signingOut, session.activeOrganization != nil,
              scenePhase != .background, connectivity.isConnected else { return nil }
        return LivePlace(signIn: session.generation, checked: session.verificationRevision)
    }

    @MainActor private func resync() async {
        await session.revalidate()
        guard session.phase == .ready, !session.isOffline else { return }
        // Photos first: a queued Complete job may depend on them meeting the photo requirement.
        await outbox.drain(after: pendingMedia, api: api, useCommandEndpoint: session.isFeatureOn("offline_sync"),
                           canUpload: { session.can("job.edit", feature: "jobs") })
        await store.refresh(api)
        // Checklist answers kept on this phone while there was no signal.
        await ChecklistSync.flushAll(api: api, session: session)
    }
}

struct WorkspaceSelectionView: View {
    @EnvironmentObject var session: SessionController
    var body: some View {
        // A new owner names their company here; see Onboarding.swift.
        WorkspaceGateView()
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var jobs: [Job] = []
    private var editLinks = Set<AnyCancellable>()

    /// Detail applies waiting changes itself. Give it the accepted row, never the overlaid title.
    func confirmedJob(_ id: String) -> Job? {
        let current = waiting.current(id)
        return listed.jobs.first { $0.id == current } ?? justSent.jobs.first { $0.id == current }
    }

    private func acceptEdit(_ entry: OutboxEntry) {
        guard let identity = cacheIdentity, entry.actorId == identity.actorID, entry.organizationId == identity.organizationID,
              case .edit(let edit) = entry.action, let title = edit.title else { return }
        if let index = listed.jobs.firstIndex(where: { $0.id == edit.jobId }) {
            listed.jobs[index] = listed.jobs[index].withTitle(title)
        }
        if let index = justSent.jobs.firstIndex(where: { $0.id == edit.jobId }) {
            justSent.jobs[index] = justSent.jobs[index].withTitle(title)
        }
        showLists()
    }
    /// A job a Live Activity or link asked to open; RootView pushes it and clears this.
    @Published var requestedJobID: String? {
        didSet { if requestedJobID != nil { openedForRecord = true } }
    }
    /// Latched when a link, notification or Live Activity asked for a record this launch, since
    /// RootView clears the request as soon as it opens it. What's new waits for the next launch.
    /// `AppUpdatePrompt` clears it in the background, so each return to the app is judged afresh.
    var openedForRecord = false
    /// Bumped by the "Show my schedule" shortcut; RootView switches to Schedule.
    @Published var requestedSchedule = 0 {
        didSet { if requestedSchedule > 0 { openedForRecord = true } }
    }
    private var startupSelectionSession: UUID?
    private var activeRootSession: UUID?
    private var activeRoot: String?
    func rememberedRoot(session: UUID) -> String? {
        activeRootSession == session ? activeRoot : nil
    }
    func rememberRoot(_ root: String, session: UUID) {
        activeRootSession = session
        activeRoot = root
    }
    /// Both adaptive shells share a single startup decision for this session.
    func consumeStartupSelection(session: UUID) -> Bool {
        guard startupSelectionSession != session else { return false }
        startupSelectionSession = session
        return true
    }
    private var handledNavigationSession: UUID?
    func noteHandledNavigation(session: UUID, root: String? = nil) {
        handledNavigationSession = session
        if let root { rememberRoot(root, session: session) }
    }
    func hasStartupIntent(session: UUID) -> Bool {
        handledNavigationSession == session || requestedJobID != nil || requestedRecord != nil ||
            requestedSearch != nil || requestedSchedule > handledScheduleRequest
    }
    private var handledScheduleRequest = 0
    /// Roots can be recreated at a new width. A shortcut is handled once across both layouts.
    func consumeScheduleRequest(session: UUID) -> Bool {
        guard requestedSchedule > handledScheduleRequest else { return false }
        handledScheduleRequest = requestedSchedule
        noteHandledNavigation(session: session, root: "schedule")
        return true
    }
    /// A customer, estimate or invoice a link asked to open; RootView pushes it and clears this.
    @Published var requestedRecord: RecordLink? {
        didSet { if requestedRecord != nil { openedForRecord = true } }
    }
    /// Words a "Search Thorbis" shortcut asked to look for; RootView opens search and clears this.
    @Published var requestedSearch: String? {
        didSet { if requestedSearch != nil { openedForRecord = true } }
    }
    @Published var customers: [Customer] = [] {
        didSet {
            customerNames = Dictionary(customers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            customerAddresses = Dictionary(customers.compactMap { customer in customer.address.map { (customer.id, $0) } },
                                           uniquingKeysWith: { first, _ in first })
        }
    }
    /// Names by id, so each row's lookup does not walk the whole customer list.
    private var customerNames: [String: String] = [:]
    /// Each customer's own address by id, from the same list: where a job with no site of its own
    /// is shown (JobFallbackAddress), with no read of its own.
    private(set) var customerAddresses: [String: String] = [:]
    @Published var error: String?
    @Published var loading = false
    /// When the shown jobs came from the on-device copy instead of the server.
    @Published private(set) var cachedAt: Date?
    /// Called after the server answered a refresh, proof that it is reachable again.
    var onServerReached: (() -> Void)?
    /// Called with the server's lists after a refresh applied for the bound identity (Spotlight).
    var onRefreshed: (([Job], [Customer]) -> Void)?

    /// The lists as the server sent them. What is shown is these with what waits on this phone.
    private var listed: (jobs: [Job], customers: [Customer]) = ([], [])
    /// Records made here that the server has now, until a refresh brings its own row for them.
    private var justSent: (jobs: [Job], customers: [Customer]) = ([], [])
    private(set) var waiting = WaitingRecords()

    private var generation = UUID()
    private var cacheIdentity: (actorID: String, organizationID: String)?
    var cache = WorkspaceCache()
    private var refreshID = UUID()
    private let fetch: @MainActor (APIClient) async throws -> ([Job], [Customer])
    var onUnauthorized: (() -> Void)?

    init(fetch: @escaping @MainActor (APIClient) async throws -> ([Job], [Customer]) = { api in
        async let jobs = api.jobs()
        async let customers = api.customers()
        return try await (jobs, customers)
    }) {
        self.fetch = fetch
    }

    static func fetchAuthorized(api: APIClient, session: SessionController) async throws -> ([Job], [Customer]) {
        let identity = session.generation
        guard session.phase == .ready else { throw CancellationError() }
        let jobs = session.can("job.view", feature: "jobs") ? try await api.jobs() : []
        guard session.generation == identity, session.phase == .ready else { throw CancellationError() }
        var customers = session.can("customer.view", feature: "core_crm") ? try await api.customers() : []
        guard session.generation == identity, session.phase == .ready else { throw CancellationError() }
        // Technicians get an empty customer list by design and read each customer through their
        // assigned job, so read the names today's, upcoming and open jobs need, in that order. The
        // first ones come with the jobs; every other one follows once they show (`fillNames`).
        if session.can("customer.view", feature: "core_crm") {
            let known = Set(customers.map(\.id)).union(CustomerNameLookup.kept)
            let missing = Array(CustomerNameLookup.order(jobs).open.filter { !known.contains($0) }.prefix(nameBatch))
            let found = await api.customerNames(missing)
            customers += missing.compactMap { found[$0] }
            guard session.generation == identity, session.phase == .ready else { throw CancellationError() }
        }
        return (jobs, customers)
    }

    /// Reads customers by id for `fillNames`, when this person may see customers.
    var lookUpNames: (@MainActor (APIClient, [String]) async -> [String: Customer])?
    private var nameFill: Task<Void, Never>?
    /// How many names are read before the jobs show, and then between two updates of the lists.
    private static let nameBatch = 30

    /// Reads the names this refresh did not bring, soonest needed first: every open job's, so a
    /// corrected name arrives, and a finished job's while it is unknown. A newer refresh takes
    /// over; the names found so far are kept, so it carries on where this one stopped.
    private func fillNames(_ api: APIClient, fresh: Set<String>, changes: Int) {
        nameFill?.cancel()
        nameFill = nil
        let known = Set(customers.map(\.id))
        let order = CustomerNameLookup.order(listed.jobs)
        let missing = order.open.filter { !fresh.contains($0) } + order.finished.filter { !known.contains($0) }
        guard !missing.isEmpty, let lookUpNames else { customerChangesRead = changes; return }
        let currentGeneration = generation
        nameFill = Task { [weak self] in
            for start in stride(from: 0, to: missing.count, by: Self.nameBatch) {
                let ids = Array(missing[start..<min(start + Self.nameBatch, missing.count)])
                let found = await WaitingRecords.$serverOnly.withValue(true) { await lookUpNames(api, ids) }
                guard let self, !Task.isCancelled, self.generation == currentGeneration else { return }
                let updated = CustomerNameLookup.keepingRead(self.listed.customers, read: ids.compactMap { found[$0] })
                if updated != self.listed.customers {
                    self.listed.customers = updated
                    self.showLists()
                }
            }
            self?.customerChangesRead = changes
            guard let self, let identity = self.cacheIdentity, self.cachedAt == nil else { return }
            self.cache.save(.init(savedAt: Date(), jobs: self.listed.jobs, customers: self.listed.customers),
                            actorID: identity.actorID, organizationID: identity.organizationID)
        }
    }

    /// Shows what this phone has made or changed and not sent yet over the server's lists.
    func show(_ waiting: WaitingRecords) {
        guard waiting != self.waiting else { return }
        self.waiting = waiting
        showLists()
    }

    /// A record made here reached the server: its row stays, under the id the server keeps it by,
    /// until the next refresh brings the server's own.
    func recordSent(_ id: String, as sentAs: String) {
        if let job = waiting.createdJobs.first(where: { $0.id == id }) {
            let row = Job(job)
            justSent.jobs.append(Job(id: sentAs, customerId: row.customerId, title: row.title, status: row.status, createdAt: row.createdAt,
                                     updatedAt: row.updatedAt, allowedTransitions: row.allowedTransitions, scheduledFor: row.scheduledFor,
                                     assignedToUserId: row.assignedToUserId, locationId: row.locationId))
        }
        if let customer = waiting.customers.first(where: { $0.id == id }) {
            justSent.customers.append(Customer(id: sentAs, name: customer.name, archived: false, createdAt: customer.createdAt, address: customer.address,
                                               phone: customer.phone))
        }
    }

    private func showLists() {
        let sentJobs = justSent.jobs.filter { sent in !listed.jobs.contains { $0.id == sent.id } }
        let sentCustomers = justSent.customers.filter { sent in !listed.customers.contains { $0.id == sent.id } }
        let nextJobs = waiting.showing(sentJobs.reversed() + listed.jobs)
        let nextCustomers = waiting.showing(sentCustomers.reversed() + listed.customers)
        if nextJobs != jobs { jobs = nextJobs }
        if nextCustomers != customers { customers = nextCustomers }
    }

    /// Lets a test wait for the names that are read after the jobs show.
    func waitForNames() async { await nameFill?.value }

    func invalidate() {
        nameFill?.cancel()
        nameFill = nil
        generation = UUID()
        refreshID = UUID()
        listed = ([], [])
        justSent = ([], [])
        editLinks.removeAll()
        waiting = WaitingRecords()
        jobs = []
        customers = []
        error = nil
        loading = false
        cachedAt = nil
        cacheIdentity = nil
    }

    /// Binds the on-device copy to the verified actor and workspace and shows it until
    /// the server answers. A nil pair (sign-out) deletes every cached workspace.
    func bindCache(actorID: String?, organizationID: String?, edits: FieldOutbox? = nil) {
        editLinks.removeAll()
        if let previous = cacheIdentity, previous.actorID != actorID || previous.organizationID != organizationID {
            invalidate()
        }
        guard let actorID, let organizationID else {
            cacheIdentity = nil
            return
        }
        cacheIdentity = (actorID, organizationID)
        if listed.jobs.isEmpty && listed.customers.isEmpty, let cached = cache.load(actorID: actorID, organizationID: organizationID) {
            listed = (cached.jobs, cached.customers)
            cachedAt = cached.savedAt
        }
        showLists()
        if let edits {
            edits.$waitingRecords.sink { [weak self, weak edits] records in
                guard let self else { return }
                let bound = edits?.captureContext(matchingActorID: actorID, organizationID: organizationID)
                self.show(bound == nil ? WaitingRecords() : records)
            }.store(in: &editLinks)
            edits.deliveredEdits.sink { [weak self] entry in self?.acceptEdit(entry) }.store(in: &editLinks)
        }
    }

    /// Counts the customer changes heard on the live line. Names read by id are read again only
    /// when one came in since they were last read.
    var customerChanges = 0
    private var customerChangesRead = 0

    @discardableResult
    func refresh(_ api: APIClient) async -> StoreRefreshResult {
        let currentGeneration = generation
        let requestID = UUID()
        // A live refresh shows nothing but new facts. One that takes over from a refresh a person
        // is waiting for still ends that wait and still says what went wrong.
        let quiet = LiveRefresh.quiet && !loading
        let changes = customerChanges
        let keptNames = LiveRefresh.quiet && changes == customerChangesRead ? Set(listed.customers.map(\.id)) : []
        refreshID = requestID
        if !quiet { loading = true }
        defer { if refreshID == requestID, loading { loading = false } }
        do {
            let sentBefore = Set(justSent.jobs.map(\.id) + justSent.customers.map(\.id))
            // The schedule's own refresh always asks the server (never a read from moments ago).
            let (newJobs, newCustomers) = try await PerfProbe.measure("store-refresh") {
                try await SavedCopies.$liveOnly.withValue(true) {
                    try await WaitingRecords.$serverOnly.withValue(true) {
                        try await CustomerNameLookup.$kept.withValue(keptNames) { try await fetch(api) }
                    }
                }
            }
            guard generation == currentGeneration, refreshID == requestID else { return .superseded }
            let named = CustomerNameLookup.keepingKnown(newCustomers, jobs: newJobs, known: listed.customers)
            listed = (newJobs, named)
            // One sent while this was being read may not be in it yet.
            justSent.jobs.removeAll { sentBefore.contains($0.id) }
            justSent.customers.removeAll { sentBefore.contains($0.id) }
            showLists()
            if error != nil { error = nil }
            if cachedAt != nil { cachedAt = nil }
            onServerReached?()
            if let identity = cacheIdentity {
                cache.save(.init(savedAt: Date(), jobs: newJobs, customers: named),
                           actorID: identity.actorID, organizationID: identity.organizationID)
                onRefreshed?(jobs, customers)
            }
            fillNames(api, fresh: Set(newCustomers.map(\.id)).union(keptNames), changes: changes)
            return .applied
        } catch is CancellationError {
            return .superseded
        } catch {
            guard generation == currentGeneration, refreshID == requestID else { return .superseded }
            if let problem = error as? Problem, problem.status == 401 {
                invalidate()
                onUnauthorized?()
            } else if error.isConnectivityFailure, !jobs.isEmpty || !customers.isEmpty {
                // No signal: keep showing what is on the phone; the offline banner says so.
                if self.error != nil { self.error = nil }
                return .failed
            } else {
                if !quiet { self.error = error.plainMessage(subject: "your jobs") }
                return .failed
            }
            return .superseded
        }
    }

    func customerName(_ id: String?) -> String {
        id.flatMap { customerNames[$0] } ?? "Customer"
    }

    func customerAddress(_ id: String?) -> String? {
        id.flatMap { customerAddresses[$0] }
    }
}

enum StoreRefreshResult: Equatable {
    case applied
    case failed
    case superseded
}

/// iPad sidebar sections.
enum TabletSection: Hashable {
    case schedule, jobs, customers
    /// Any other place from the phone menu, so the sidebar lists the same places.
    case place(MenuItem)
    /// A record kept only on this device (Fleet, Equipment, Agreements, ...).
    case local(LocalWorkspaceSection)
}

/// The phone's three built-in place roots (Schedule reads as Today in the drawer). Every other
/// place opens from the drawer as a root of its own; search opens from the drawer's search circle.
enum PrimaryTab: String, CaseIterable, Identifiable {
    case schedule, jobs, customers

    static let initial: PrimaryTab = .schedule

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .schedule: "calendar"
        case .jobs: "briefcase"
        case .customers: "person.2"
        }
    }
}

struct PrimaryTabAccess {
    let canViewJobs: Bool
    let canViewCustomers: Bool

    func canOpen(_ tab: PrimaryTab) -> Bool {
        switch tab {
        case .schedule, .jobs: canViewJobs
        case .customers: canViewCustomers
        }
    }

    func unavailableMessage(for tab: PrimaryTab) -> String {
        switch tab {
        case .schedule, .jobs: "Your role does not allow access to jobs."
        case .customers: "Your role does not allow access to customers."
        }
    }
}
