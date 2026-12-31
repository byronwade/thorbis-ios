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
    @StateObject private var menuLayout = MenuLayout()
    @StateObject private var whatsNew: WhatsNew
    @StateObject private var appUpdate: AppUpdateGate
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
        let sessionDefaults = PaperPreview.enabled ? PaperPreview.defaults() : .standard
        if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-first-visit"),
           let origin = api.normalizedOrigin {
            sessionDefaults.set([origin, PaperPreview.actorID, PaperPreview.organizationID],
                                forKey: "thorbis.onboarding.pendingSetup")
        }
        let session = SessionController(api: api, defaults: sessionDefaults)
        #else
        let api = APIClient()
        let session = SessionController(api: api)
        #endif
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
        let store = Store(session: session) { [weak session] api in
            guard let session else { throw CancellationError() }
            return try await Store.fetchAuthorized(api: api, session: session)
        }
        store.lookUpNames = { [weak session] api, ids in
            guard let session, session.phase == .ready, session.can("customer.view", feature: "core_crm") else { return [:] }
            return await api.customerNames(ids)
        }
        let bindReadCaches: @MainActor (String?, String?) -> Void = { [weak session] actorID, organizationID in
            let scope = actorID != nil && organizationID != nil ? session?.readCacheID : nil
            JobDetailCache.bind(readCacheID: scope)
            RecentItems.shared.bind(actorID: actorID, organizationID: organizationID, readCacheID: scope)
            SpotlightIndex.shared.bind(actorID: actorID, organizationID: organizationID, readCacheID: scope)
        }
        session.onInvalidate = { [weak store, weak pendingMedia] in
            CommsLocalStore.invalidateCached()
            DayPrefetch.shared.cancel()
            DayMoney.shared.reset()
            store?.invalidate()
            pendingMedia?.bind(nil)
            JobLiveActivity.retire()
        }
        session.onJobAuthorityRevoked = { JobLiveActivity.retire(); TodaySnapshot.clear() }
        session.onRevalidatedScopeChange = { [weak session, weak store] in
            store?.retireWorkspaceReads()
            bindReadCaches(session?.user?.id, session?.activeOrganization?.id)
        }
        session.onReadAuthorityChanged = {
            DayPrefetch.shared.cancel()
            DayMoney.shared.reset()
            JobDetailCache.bind(readCacheID: nil)
            RecentItems.shared.bind(actorID: nil, organizationID: nil)
            TodaySnapshot.clear()
            // A cold launch may not have bound an index yet. Retire the persisted
            // domain and pending tap even if the new workspace cannot finish loading.
            SpotlightIndex.shared.clear()
        }
        session.onSignedOut = { [weak store, weak outbox, weak pendingMedia, weak api] in
            DayPrefetch.shared.cancel()
            DayMoney.shared.reset()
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
            PendingTeamGoalEdits().clearAll()
            PendingOrganizationFacts().clearAll()
            BillingMoneyIntents().clearAll()
            TeamGoalsCache.clear()
            ScorecardCache.clearAll()
            TapToPayController.clearAllPending()
            ReviewRequestsCache.clear()
            RecentItems.shared.clear()
            SpotlightIndex.shared.clear()
        }
        session.onVerifiedIdentity = { [weak inboxBoard, weak store, weak outbox, weak pendingMedia, weak api, weak session] actorID, organizationID in
            DayMoney.shared.reset()
            if let actorID, let organizationID {
                inboxBoard?.bind(actorID: actorID, organizationID: organizationID)
            } else {
                inboxBoard?.clear()
            }
            outbox?.bind(actorID: actorID, organizationID: organizationID)
            store?.bindCache(actorID: actorID, organizationID: organizationID, edits: outbox)
            if actorID != nil, organizationID != nil, let scope = session?.savedCopyScope {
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
            bindReadCaches(actorID, organizationID)
        }
        store.onRefreshed = { [weak session, weak api, weak store] jobs, customers in
            guard let session, session.phase == .ready, store?.workspaceRevision == session.authorityRevision else { return }
            // An emptied list replaces the widgets' old rows; the writer skips an empty store so a
            // cold launch does not flash "No more jobs today".
            if jobs.isEmpty, session.can("job.view", feature: "jobs") { TodaySnapshot.saveAsync(TodaySnapshot(items: [], writtenAt: Date())) }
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
        outbox.follow(pendingMedia) { [weak session, weak api, weak outbox, weak store] in
            guard let session, let api, let outbox, session.phase == .ready, !session.isOffline, !outbox.syncing else { return }
            await outbox.drain(api: api, useCommandEndpoint: session.isFeatureOn("offline_sync"))
            if outbox.lastSyncSent > 0 { await store?.refresh(api) }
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
        _api = StateObject(wrappedValue: api)
        _store = StateObject(wrappedValue: store)
        _session = StateObject(wrappedValue: session)
        _inboxBoard = StateObject(wrappedValue: inboxBoard)
        _outbox = StateObject(wrappedValue: outbox)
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
                WorkspaceSelectionView()
            case .ready where session.signingOut:
                // Sign-out first waits for this phone's alerts to stop. Anything saved in the app
                // during that wait would be deleted unseen, so the app is closed already.
                SessionLoadingView(message: String(localized: "Signing out…"))
            case .ready:
                RootView().id(session.generation).inboxTextPresenter().inboxEmailPresenter()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                #if DEBUG
                if PaperPreview.enabled && ProcessInfo.processInfo.arguments.contains("--paper-preview-review-failure") {
                    PaperPreview.reviewConnectionControl
                }
                if PaperPreview.enabled {
                    PaperPreview.banner.allowsHitTesting(false)
                }
                #endif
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
            }
            .background(Theme.canvas)
            .environmentObject(estimateHandoff)
            .environmentObject(legacyHandoff)
            .environmentObject(api)
            .environmentObject(store)
            .environmentObject(session)
            .environmentObject(inboxBoard)
            .environmentObject(connectivity)
            .environmentObject(outbox)
            .environmentObject(pendingMedia)
            .environmentObject(menuLayout)
            .environmentObject(whatsNew)
            .environmentObject(appUpdate)
            .font(Theme.font(15))
            .foregroundStyle(Theme.foreground)
            .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
            .tint(Theme.brandText)
            #if DEBUG
            // `--paper-preview-scroll center|bottom`: opens scroll views part-way so lower sections can be captured.
            .modifier(PaperPreviewScrollAnchor())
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
                await session.restore()
            }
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
    /// Keep the server's list separate. Review can remove a waiting title, and the cache must
    /// never turn it into something the server confirmed.
    private var listedJobs: [Job] = []
    private var waitingTitles: [String: String] = [:]
    private var editLinks = Set<AnyCancellable>()

    /// The detail screen overlays waiting edits itself, including notes that aren't in the list.
    func confirmedJob(_ id: String) -> Job? { listedJobs.first { $0.id == id } }

    private func acceptEdit(_ entry: OutboxEntry) {
        guard let identity = cacheIdentity, entry.actorId == identity.actorID, entry.organizationId == identity.organizationID,
              case .edit(let edit) = entry.action, let title = edit.title,
              let index = listedJobs.firstIndex(where: { $0.id == edit.jobId }) else { return }
        listedJobs[index] = listedJobs[index].withTitle(title)
        showJobs()
    }

    private func showJobs() {
        guard !waitingTitles.isEmpty else { jobs = listedJobs; return }
        jobs = listedJobs.map { row in
            guard let title = waitingTitles[row.id] else { return row }
            return row.withTitle(title)
        }
    }

    private func followEdits(_ entries: [OutboxEntry]) {
        var titles = [String: String]()
        if let identity = cacheIdentity {
            for entry in entries where entry.actorId == identity.actorID && entry.organizationId == identity.organizationID {
                if case .rejected = entry.state { continue }
                if case .edit(let payload) = entry.action, let title = payload.title { titles[payload.jobId] = title }
            }
        }
        guard titles != waitingTitles else { return }
        waitingTitles = titles
        showJobs()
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

    private var generation = UUID()
    private var cacheIdentity: (actorID: String, organizationID: String)?
    var cache = WorkspaceCache()
    private var refreshID = UUID()
    private weak var session: SessionController?
    @Published private(set) var workspaceRevision: UUID?
    private let fetch: @MainActor (APIClient) async throws -> ([Job], [Customer])
    var onUnauthorized: (() -> Void)?

    init(session: SessionController? = nil, fetch: @escaping @MainActor (APIClient) async throws -> ([Job], [Customer]) = { api in
        async let jobs = api.jobs()
        async let customers = api.customers()
        return try await (jobs, customers)
    }) {
        self.session = session
        self.fetch = fetch
    }

    static func fetchAuthorized(api: APIClient, session: SessionController) async throws -> ([Job], [Customer]) {
        let identity = session.generation
        let revision = session.authorityRevision
        guard session.phase == .ready else { throw CancellationError() }
        let canViewJobs = session.can("job.view", feature: "jobs")
        let canViewCustomers = session.can("customer.view", feature: "core_crm")
        async let jobsTask: [Job] = canViewJobs ? api.jobs() : []
        async let customersTask: [Customer] = canViewCustomers ? api.customers() : []
        let (jobs, initialCustomers) = try await (jobsTask, customersTask)
        var customers = initialCustomers
        guard !Task.isCancelled, session.generation == identity, session.authorityRevision == revision, session.phase == .ready else { throw CancellationError() }
        // Technicians get an empty customer list by design and read each customer through their
        // assigned job, so read the names today's, upcoming and open jobs need, in that order. The
        // first ones come with the jobs; every other one follows once they show (`fillNames`).
        if session.can("customer.view", feature: "core_crm") {
            let known = Set(customers.map(\.id))
            let missing = Array(CustomerNameLookup.order(jobs).open.filter { !known.contains($0) }.prefix(nameBatch))
            if !missing.isEmpty {
                let found = await api.customerNames(missing)
                customers += missing.compactMap { found[$0] }
                guard !Task.isCancelled, session.generation == identity, session.authorityRevision == revision, session.phase == .ready else { throw CancellationError() }
            }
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
    private func fillNames(_ api: APIClient, fresh: Set<String>) {
        nameFill?.cancel()
        nameFill = nil
        let known = Set(customers.map(\.id))
        let order = CustomerNameLookup.order(jobs)
        let missing = order.open.filter { !fresh.contains($0) } + order.finished.filter { !known.contains($0) }
        guard !missing.isEmpty, let lookUpNames else { return }
        let currentGeneration = generation
        let revision = session?.authorityRevision
        nameFill = Task { [weak self] in
            for start in stride(from: 0, to: missing.count, by: Self.nameBatch) {
                guard !Task.isCancelled, self?.session?.authorityRevision == revision else { return }
                let ids = Array(missing[start..<min(start + Self.nameBatch, missing.count)])
                let found = await lookUpNames(api, ids)
                guard let self, !Task.isCancelled, self.generation == currentGeneration,
                      self.session?.authorityRevision == revision,
                      self.session?.can("customer.view", feature: "core_crm") != false else { return }
                let updated = CustomerNameLookup.keepingRead(self.customers, read: ids.compactMap { found[$0] })
                if updated != self.customers { self.customers = updated }
            }
            guard let self, let identity = self.cacheIdentity, self.cachedAt == nil else { return }
            self.cache.save(.init(savedAt: Date(), jobs: self.listedJobs, customers: self.customers, readCacheID: self.session?.readCacheID),
                            actorID: identity.actorID, organizationID: identity.organizationID)
        }
    }

    /// Lets a test wait for the names that are read after the jobs show.
    func waitForNames() async { await nameFill?.value }

    /// A narrower scope can leave both list permissions enabled. Retire the old
    /// rows and their name/address indexes before a replacement read can fail.
    /// Keep the bound identity, edit subscriptions and pending title overlays.
    func retireWorkspaceReads() {
        nameFill?.cancel()
        nameFill = nil
        refreshID = UUID()
        loading = false
        listedJobs = []
        jobs = []
        customers = []
        cachedAt = nil
        if let identity = cacheIdentity {
            cache.remove(actorID: identity.actorID, organizationID: identity.organizationID)
        }
        // Keep the old workspaceRevision until the new authorized lists arrive.
        // GlanceSync uses the mismatch to refresh and suppress stale writes.
    }

    func invalidate() {
        nameFill?.cancel()
        nameFill = nil
        generation = UUID()
        refreshID = UUID()
        editLinks.removeAll()
        waitingTitles = [:]
        listedJobs = []
        jobs = []
        customers = []
        error = nil
        loading = false
        cachedAt = nil
        workspaceRevision = nil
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
        if listedJobs.isEmpty && customers.isEmpty, let cached = cache.load(actorID: actorID, organizationID: organizationID) {
            // A role can keep both list capabilities while losing access to individual rows.
            // Never stamp a previous scope's lists with this session's revision.
            if cached.readCacheID == session?.readCacheID {
                listedJobs = session?.can("job.view", feature: "jobs") == false ? [] : cached.jobs
                showJobs()
                workspaceRevision = session?.authorityRevision
                customers = session?.can("customer.view", feature: "core_crm") == false ? [] : cached.customers
                cachedAt = cached.savedAt
            } else {
                cache.remove(actorID: actorID, organizationID: organizationID)
            }
        }
        if let edits {
            edits.$entries.sink { [weak self] entries in self?.followEdits(entries) }.store(in: &editLinks)
            edits.deliveredEdits.sink { [weak self] entry in self?.acceptEdit(entry) }.store(in: &editLinks)
        } else {
            followEdits([])
        }
    }

    @discardableResult
    func refresh(_ api: APIClient) async -> StoreRefreshResult {
        let currentGeneration = generation
        let revision = session?.authorityRevision
        let requestID = UUID()
        refreshID = requestID
        loading = true
        defer { if refreshID == requestID { loading = false } }
        do {
            // The schedule's own refresh always asks the server (never a read from moments ago).
            let (newJobs, newCustomers) = try await PerfProbe.measure("store-refresh") {
                try await SavedCopies.$liveOnly.withValue(true) { try await fetch(api) }
            }
            guard !Task.isCancelled, generation == currentGeneration, refreshID == requestID,
                  session?.authorityRevision == revision else { return .superseded }
            // A same-session role or scope change also retires names retained for assigned jobs.
            let known = workspaceRevision == revision ? customers : []
            let named = session?.can("customer.view", feature: "core_crm") == false ? [] :
                CustomerNameLookup.keepingKnown(newCustomers, jobs: newJobs, known: known)
            listedJobs = newJobs
            showJobs()
            customers = named
            workspaceRevision = revision
            error = nil
            cachedAt = nil
            onServerReached?()
            if let identity = cacheIdentity {
                cache.save(.init(savedAt: Date(), jobs: newJobs, customers: named, readCacheID: session?.readCacheID),
                           actorID: identity.actorID, organizationID: identity.organizationID)
                onRefreshed?(newJobs, named)
            }
            fillNames(api, fresh: Set(newCustomers.map(\.id)))
            return .applied
        } catch is CancellationError {
            return .superseded
        } catch {
            guard !Task.isCancelled, generation == currentGeneration, refreshID == requestID,
                  session?.authorityRevision == revision else { return .superseded }
            if let problem = error as? Problem, problem.status == 401 {
                invalidate()
                onUnauthorized?()
            } else if error.isConnectivityFailure, !jobs.isEmpty || !customers.isEmpty {
                // No signal: keep showing what is on the phone; the offline banner says so.
                self.error = nil
                return .failed
            } else {
                self.error = error.plainMessage(subject: "your jobs")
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
