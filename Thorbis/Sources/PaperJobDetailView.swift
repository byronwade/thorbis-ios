import SwiftUI
import CoreLocation
import UIKit

// Owner 2026-11-21: decluttered job page. Departs from Paper 21/21K/23/21A on purpose:
// - The bar keeps two circles (+ and •••); Share's rows moved into •••.
// - The header is the shared `RecordHeader` (number, ONE status badge, title, when and where) with
//   the `RelatedRow` under it; the chip row (status, time, assignee, estimate) is gone. Time moves
//   are in •••, the technician is a Details row.
// - Status is said in two places only: the badge and the bottom bar's step. Job details no longer
//   draws the "Step N of 5" card (field mode keeps its strip); ••• › Back to the visit resumes it.
// - Details no longer repeats the customer and address; Contacts leave Call/Text for the primary
//   person to the bottom bar.
// - Money has one inline add (the section's +) and one customer row, "Show to customer".
// - Activity has one chip row; Photos' Before/After/Documents is one control over the grid.

struct JobDetailView: View {
    let jobId: String
    let showsBack: Bool
    /// Today's stop card's Customer view circle: open the job, then its Customer view once loaded.
    let opensCustomerView: Bool

    init(jobId: String, showsBack: Bool = true, opensCustomerView: Bool = false) {
        self.jobId = jobId
        self.showsBack = showsBack
        self.opensCustomerView = opensCustomerView
        #if DEBUG
        // The old five sections' links land on the three that hold them now: estimates and
        // invoices on Money, photos as Activity's Photos filter.
        let previewTabs = ["offline-job-money": "Money", "job-invoice": "Money", "job-estimates": "Money", "job-activity": "Activity", "job-notes": "Activity", "job-media": "Activity", "job-invoice-empty": "Money"]
        _selectedTab = State(initialValue: PaperPreview.enabled ? previewTabs[PaperPreview.screen] ?? "Overview" : "Overview")
        if PaperPreview.enabled, PaperPreview.screen == "job-media" { _activityFilter = State(initialValue: "Photos") }
        // The composer with a quick note already tapped in, ready to edit before saving.
        if PaperPreview.enabled, PaperPreview.screen == "job-notes" { _note = State(initialValue: NoteDraftText.joined("", QuickNotes.phrases[2])) }
        #endif
    }
    @EnvironmentObject var api: APIClient
    @EnvironmentObject var store: Store
    @EnvironmentObject var session: SessionController
    @EnvironmentObject var outbox: FieldOutbox
    /// The favorite row's words follow what is saved. RootView binds the store to the signed-in
    /// scope, so this screen knows the saved state with the iPad sidebar or phone drawer closed.
    @ObservedObject private var favorites = ScopedRecordFavorites.shared
    @EnvironmentObject private var pendingMedia: PendingMediaStore
    @Environment(\.dismiss) private var dismiss
    @State private var detailRecord = JobDetailRecord()
    private var job: JobRecord? { detailRecord.shown(in: outbox) }
    /// False while `job` is only the phone's own copy, shown at once before the server answers.
    @State private var jobConfirmed = false
    @EnvironmentObject private var estimateHandoffPresenter: JobEstimateHandoffPresenter
    @StateObject private var customerWindowAnchor = CustomerWindowAnchor()
    @State private var customerPaymentInvoiceID: String?
    @State private var documentInvoiceID: String?
    @State private var overviewDocument: OverviewJobDocumentRoute?
    @State private var notes: [JobNoteRecord] = []
    @State private var note = ""
    /// Speech-to-text into `note`; it only fills the draft, saving still goes through `saveNote`.
    @StateObject private var dictation = NoteDictation()
    /// The drive to this job's place while it is still ahead (the map strip's pill).
    @StateObject private var eta = NextStopETA()
    @Environment(\.scenePhase) private var scenePhase
    @State private var reason = ""
    @State private var nextAction = ""
    @State private var showPause = false
    @State private var busy = false
    @State private var error: String?
    @State private var selectedTab = "Overview"
    /// True while the job is scrolled past the top of its sections (the tabs are pinned).
    @State private var tabsPinned = false
    @StateObject private var documents = JobDocumentCollections()
    @State private var documentGeneration: UUID?
    @State private var overviewEstimatesAuthority: CustomerHandoffExitAuthority?
    @State private var preparingEstimate = false
    @State private var overviewInvoicesAuthority: CustomerHandoffExitAuthority?
    private var invoiceRead: JobDocumentRead<InvoiceRecord>? { documents.invoices }
    private var invoices: [InvoiceRecord] { invoiceRead?.records ?? [] }
    private var invoicesLoaded: Bool { invoiceRead != nil }
    private var invoicesFailed: Bool { invoiceRead?.isComplete == false }
    @State private var selectedInvoiceID: String?
    @State private var overviewPaymentRefreshing = false
    @State private var overviewNavigationRevision = UUID()
    @State private var invoicePaymentModel: InvoicePaymentCollectionModel?
    @State private var loadedInvoiceModelID: String?
    @State private var invoicePaymentLoads = JobInvoicePaymentLoads()
    @State private var paymentRoute: JobInvoicePaymentRoute?
    @State private var activityFilter = "All"
    @State private var activityFilterBeforePhotos = "All"
    #if DEBUG
    @State private var previewPaymentRevalidated = false
    @State private var previewOverviewRechecked = false
    @State private var previewOverviewPaymentHold = false
    @State private var previewOverviewReload: AsyncStream<Void>.Continuation?
    #endif
    @State private var showSchedule = false
    private var estimateRead: JobDocumentRead<EstimateRecord>? {
        guard let job, let read = documents.estimates, read.scope == scope(for: job),
              documentGeneration == session.generation,
              overviewEstimatesAuthority?.isCurrent(api: api, session: session) == true else { return nil }
        return read
    }
    private var jobEstimates: [EstimateRecord] { estimateRead?.records ?? [] }
    private var estimatesLoaded: Bool { estimateRead != nil }
    private var estimatesFailed: Bool { estimateRead?.isComplete == false }
    /// The job's estimates are still being read: Money draws their placeholder rows.
    private var estimatesPending: Bool {
        session.can("estimate.view", feature: "estimates") && !estimatesLoaded && documents.estimatePageError == nil
    }
    private var customerDoor: JobMoneyCustomerDoor {
        JobMoneyCustomerDoor(estimateCount: jobEstimates.count, estimatesPending: estimatesPending)
    }
    @State private var showNewEstimate = false
    @State private var committed = 0
    /// Set when the person opens a wrap-up row; the next drop in rows left plays a light tap.
    @State private var wrapUpTapArmed = false
    @State private var wrapUpTaps = 0
    @State private var creatingInvoice = false
    @State private var reviewInvoiceID: String?
    @State private var showDeposit = false
    /// TF-01: the estimate opened from the next step; it goes straight to the customer when asked.
    @State private var openEstimate: OpenedEstimate?
    /// Acceptance receipts for approved estimates, by estimate: what Money's "Approved" total adds up.
    @State private var acceptedEstimates: [String: JobEstimateAccepted] = [:]
    /// The related row's customer pill.
    @State private var openedCustomer: Customer?
    /// Set by a new estimate's save, opened once its sheet has closed (TF-06).
    @State private var createdEstimateID: String?
    @State private var showWrapUp = false
    /// The on-site commit at "0 left": one confirm, then the job completes in place.
    @State private var confirmComplete = false
    /// "You're here. Mark arrived?": the phone's place against the job's while on the way.
    @StateObject private var arrivalWatcher = ArrivalWatcher()
    @State private var arrivalNudgeDismissed = false
    /// "Reopen job" on a completed job (flag `job_reopen`): one confirm with an optional reason.
    @State private var confirmReopen = false
    /// The server answered that reopening is off, so the row hides until the screen is opened again.
    @State private var reopenServerOff = false
    /// Adding an approved estimate to the job's invoice (flag `invoice_revisions`).
    @StateObject private var estimateAdder = EstimateInvoiceAdder()
    @State private var invoiceOffer: EstimateInvoiceOffer?
    @State private var approvalWatcher = EstimateApprovalWatcher()
    /// The customer’s locations are account records, not verified job-site associations.
    @State private var locations: [ServiceLocationRecord] = []
    @State private var locationsContext: String?
    @State private var locationsFailed = false
    /// The primary contact's phone (else the customer's), for one-tap Call and Text.
    @State private var customerPhone: String?
    /// JS-06: every contact on the account, and the account for its preferred channel.
    @State private var contacts: [CustomerContactRecord] = []
    @State private var customerRecord: CustomerRecord?
    @State private var contactsLoaded = false
    @State private var contactsFailed = false
    @State private var contactsContext: String?
    @State private var customerAuthorityID: String?
    /// JS-09/JS-10: this visit in counts, and the customer's other visits. Nil until read.
    @State private var followUps: [FieldFollowUpRecord]?
    @State private var mediaCount: String?
    @State private var mediaCountContext: String?
    @State private var mediaCountRequest = UUID()
    @State private var visits: [JobVisitRecord] = []
    /// True once visit history answered for this job, so an unread history is never shown as none.
    @State private var visitsLoaded = false
    @State private var bookingCall: BookingCallRecord?
    /// The company's people by user id, for whoever may assign the job.
    @State private var teamNames: [String: String] = [:]
    /// Who did what on the job, newest first, from the server's audit trail; empty when it can't be read.
    @State private var trail: [RecordActivityItem] = []
    @State private var trailCursor: String?
    @State private var trailLoadingMore = false
    /// What happened to the job's invoices, by invoice, for people who may read their activity.
    @State private var invoiceTrails: [String: [RecordActivityItem]] = [:]
    @State private var showAssign = false
    @State private var showEditJob = false
    @State private var pauseReasonProblem: String?
    @State private var pauseNextProblem: String?
    /// Paper 21E: the reason chip picked in the pause sheet; the note under it adds to it.
    @State private var pauseChoice: String?
    /// Paper F2: when the drive should end, pinned when the drive time arrives so it never drifts.
    @State private var driveArrival: Date?
    /// What "On my way" tells the customer, from the row over the drive's cards.
    @State private var arrivalEstimate = ArrivalEstimate.drive
    @State private var showFollowUps = false
    @State private var showRunningLate = false
    @State private var showCantStart = false
    /// Paper 21K / 21T "Cancel job": Wrap up opens straight on its cancel confirm.
    @State private var wrapUpCancels = false
    @State private var cantStartNote: String?
    @State private var handoff: DeviceHandoff?
    /// The first page of the visit's photos (the strip on Overview, thumbnails in Activity).
    @State private var mediaPhotosRead: [MediaAssetRecord] = []
    /// A web photo the media list holds a copy of shows once, as the web photo.
    private var mediaPhotos: [MediaAssetRecord] { JobWebPhotos.withoutCopies(mediaPhotosRead, web: webPhotos) }
    @State private var mediaHasMore = false
    @State private var thumbnailEpoch = UUID()
    /// Photos the office added on the web, newest first (`JobWebPhotos`).
    @State private var webPhotos: [JobPhotoRecord] = []
    @State private var openedWebPhoto: LegacyCustomerPhoto?
    /// The server's closeout checklist, read while on site for "Before you wrap up". Nil hides it.
    @State private var closeout: FieldCloseout?
    /// The workspace's business phone, when this role can read it, for the on-site call circle.
    @State private var officeContact: OfficeContact?
    /// The customer's equipment on file (Paper 21 "Equipment", F3 "Know before you knock"). Empty
    /// when the read is refused or an older server has no such route.
    @State private var equipment: [EquipmentRecord] = []
    /// Paper 26A: the quick-add contact sheet, from the Contacts label's plus.
    @State private var showAddContact = false
    /// "Add to job › Maintenance plan": the plans the workspace sells (empty until read, or when
    /// this person can't change the customer), and a bump that makes the plan card read again.
    @State private var sellablePlans: [MembershipPlan] = []
    @State private var showAddPlan = false
    @State private var planRevision = 0
    @State private var showScan = false
    @State private var showChecklist = false
    /// Checklists kept on the server (feature `job_checklists`); unused with the feature off.
    @StateObject private var checklists = JobChecklistModel()
    @State private var checklistOpening: String?
    @State private var memberPricing: MemberPricing?
    /// A capture the toolkit asked the media screen to open (camera, scan, measure).
    @State private var mediaLaunch: JobMediaLaunch?
    @State private var followUpKind: FieldFollowUpRequest.Kind = .notifyOffice
    /// The draft invoice opened in the line editor by Add part.
    @State private var partsInvoice: InvoiceRecord?
    @State private var shareJob: SharedText?
    @FocusState private var noteFocused: Bool
    #if DEBUG
    @State private var previewOpenedCustomerView = false
    #endif
    /// Set once the stop card's Customer view has opened, so coming back never opens it again.
    @State private var openedCustomerViewOnArrival = false
    @Environment(\.openURL) private var openURL
    @Environment(\.inboxText) private var inboxText
    @Environment(\.inboxEmail) private var inboxEmail
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Paper 21: three sections. Photos are Activity's Photos filter (Paper 21A), one chip away.
    private let tabs = ["Overview", "Money", "Activity"]
    /// Paper 21B's filter chips, in its order.
    private let activityFilters = ["All", "Notes", "Photos", "Status", "Money"]
    private var showsPhotos: Bool { selectedTab == "Activity" && activityFilter == "Photos" }
    /// Paper's map: a job out on its visit opens in Field mode (F2 to F8), a screen of its own with
    /// no sections. "More › Full job details" closes it onto Job details (Paper 21), whose
    /// "Field mode" card opens it again.
    @State private var fieldModeOpen = JobDetailView.opensInFieldMode
    /// The design preview opens Job details (Paper 21) for every job screen name, as it did before
    /// field mode was a screen of its own; `job-onsite`, `--paper-preview-field-mode` and
    /// `--paper-preview-field-step` open field mode. The app itself always starts in field mode.
    private static var opensInFieldMode: Bool {
        #if DEBUG
        guard PaperPreview.enabled else { return true }
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--paper-preview-full-details") { return false }
        return PaperPreview.screen == "job-onsite" || arguments.contains("--paper-preview-field-mode")
            || arguments.contains("--paper-preview-field-step")
        #else
        return true
        #endif
    }
    /// Paper 21O "At this address", pushed from More.
    @State private var showAtAddress = false
    /// Paper F4A "Recording voice note": the sheet, when it began and the draft as it was before.
    @State private var showVoiceNote = false
    @State private var voiceNoteStarted = Date()
    @State private var voiceNoteBefore = ""
    @State private var voiceNoteDiscarded = false
    /// Paper 22 "Add to job": the sheet, and the row picked in it (run once the sheet has gone).
    @State private var showAdd = false
    /// The visit's description card, unfolded.
    @State private var descriptionOpen = false
    @State private var pendingAdd: (() -> Void)?
    /// Paper 21J "Time and profit", from the job's More menu.
    @State private var showTime = false
    /// Paper F5: the tech moved on from Working to Wrap up without an estimate to approve first.
    @State private var wrapUpStageOpen = false
    @State private var fieldPhotoCapture: MediaCaptureRequest?
    @State private var showFieldNoteSheet = false
    @State private var fieldSignatureInvoice: InvoiceRecord?
    @State private var fieldEditEstimate: EstimateRecord?
    /// The visit was under way on this screen, so a job paid and completed here stays on Paper F6
    /// "Paid" instead of dropping back to Job details.
    @State private var visitSeen = false

    /// Retire a mounted sheet on material authority or job changes. A routine
    /// authority revision alone does not discard a technician's entered amount.
    /// This token does not establish fresh per-invoice authorization.
    private var paymentAuthorityToken: [String] {
        [session.generation.uuidString,
         session.user?.id ?? "", session.activeOrganization?.id ?? "", String(session.policyVersion ?? 0),
         session.authorityGeneration ?? "",
         api.requestGeneration.uuidString, api.savedCopyScopeRevision.uuidString,
         api.savedCopyScope ?? "", api.normalizedOrigin ?? "", job?.id ?? "",
         job?.organizationId ?? "", job?.customerId ?? "",
         String(session.can("job.view", feature: "jobs")),
         String(session.can("invoice.view", feature: "invoicing")),
         String(session.can("invoice.payment.create", feature: "payments"))]
    }

    private var liveActivityKey: String {
        guard let job else { return "" }
        // The answered-check tick keeps today's re-sync on foreground (the 16-hour end, a card iOS ended).
        return [job.id, job.status, outbox.pendingStatus(for: job.id) ?? "",
                session.generation.uuidString, session.authorityRevision.uuidString, session.verificationRevision.uuidString,
                String(session.can("job.view", feature: "jobs")),
                // The card's street and access labels arrive with the job's locations.
                street(job) ?? "", liveActivityAccess(job) ?? ""].joined(separator: "|")
    }

    private var liveMediaCountContext: String? {
        guard session.can("job.view", feature: "jobs"), let actor = session.user?.id,
              let organization = session.activeOrganization?.id, let job, job.organizationId == organization,
              let policy = session.policyVersion, let origin = api.normalizedOrigin else { return nil }
        return [actor, organization, job.id, session.generation.uuidString, session.authorityRevision.uuidString,
                String(policy), api.requestGeneration.uuidString, origin].map { "\($0.utf8.count):\($0)" }.joined()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OfflineBanner().padding(.top, 4)
            SavedCopyNote(savedAt: api.savedCopyDate("/v1/jobs/\(jobId)"))
            // Offline, a load with no saved copy clears `error` (the banner above says so); what is
            // left is an action that needs a connection, which must say so rather than fail silently.
            if let error { ErrorBanner(message: error) { await retry() }.padding(.top, 4) }
            if let issue = documentReadIssue {
                ErrorBanner(message: issue) { await retry() }.padding(.top, 4)
            }
            if let job {
                if showsPhotos {
                    // Photos keep their own scrolling grid and capture bar (camera, scan, measure),
                    // so the one-line header, sections and filters stay fixed above them.
                    if !typeSize.isAccessibilitySize { header(job, compact: true) }
                    tabBar(job)
                    // Paper 21A: Activity's filter chips stay over the photos, Photos chosen.
                    activityFilterChips.padding(.horizontal, 16).padding(.bottom, 8)
                    JobMediaView(jobID: jobId, launch: $mediaLaunch) { openedWebPhoto = $0 }
                } else {
                    // At accessibility sizes, the full job header can be taller than the
                    // screen. Keep the section chooser reachable above the scrolling content.
                    if typeSize.isAccessibilitySize, !inField(job) { tabBar(job) }
                    ScrollViewReader { proxy in
                    ScrollView {
                    // The tabs pin under the nav bar, so switching Overview, Invoice or Activity
                    // never means scrolling back to the top first.
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    // Paper 23, 24 and 21B: Money and Activity keep the job's whole header (number,
                    // title, who and where, the chips); only the visit's steps stay on Overview.
                    fullHeader(job, showsSteps: inField(job))
                    // At accessibility sizes a fixed action can cover most of a small screen.
                    // Keep the same action early in the scrollable content instead.
                    if typeSize.isAccessibilitySize { primaryAction }
                    // Where the sections start; it reports when the tabs are pinned (scrolled past).
                    Color.clear.frame(height: 0).id("job-sections")
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < -1 } action: { tabsPinned = $0 }
                    Section {
                        VStack(alignment: .leading, spacing: 20) {
                            switch selectedTab {
                            case "Money": moneyContent(job)
                            case "Activity": activityContent(job)
                            default: overviewContent(job)
                            }
                        }
                        // Paper 21: cards sit 16 in from the screen's edges, 14 under the sections on
                        // Overview and 16 on Money and Activity (the tab bar keeps 6 of it).
                        .padding(.horizontal, 16)
                        .padding(.top, inField(job) ? 0 : selectedTab == "Overview" ? 8 : 10)
                        .padding(.bottom, 40)
                    } header: {
                        // Pinned, the tabs keep the canvas behind them so rows never show through.
                        // Paper 23: Money is one page with no jump chips, so the header is the tabs alone.
                        if !typeSize.isAccessibilitySize, !inField(job) { tabBar(job).background(Theme.canvas) }
                    }
                    }
                    }
                    // Each section gets a scroll view of its own, starting at the top. Kept at the old
                    // offset, a section shorter than where the page was scrolled to (Money opened from
                    // Due on site far down Overview) had the lazy stack measure its content short, then
                    // long, then short again every frame, never settling (the app hung). A scrollTo
                    // from there did not help: the offset never moved.
                    // The field steps coming or going changes the height the same way, so that resets it too.
                    // A crossfade keeps the old scroll view alive. Tapping back before it finishes
                    // can reuse that view at the bottom of Overview instead of opening at the tabs.
                    .transition(.identity)
                    .id("\(selectedTab)-\(inField(job))")
                    .scrollDismissesKeyboard(.interactively)
                    // A section opened while the tabs are pinned (the pinned tabs, or Open and See all
                    // far down the page) starts at its top, with the tabs still pinned.
                    .onChange(of: selectedTab) {
                        guard tabsPinned else { return }
                        proxy.scrollTo("job-sections", anchor: .top)
                    }
                    #if DEBUG
                    // `--paper-preview-scroll-wrapup`: screenshots start at "Before you wrap up" and what's on the invoice.
                    .task {
                        guard PaperPreview.enabled else { return }
                        let args = ProcessInfo.processInfo.arguments
                        let target = args.contains("--paper-preview-scroll-wrapup") ? "job-wrap-up" : nil
                        // `--paper-preview-scroll center|bottom`: the job loads after the scroll view
                        // appears, so the app-wide default anchor never moves it; scroll once it has.
                        if target == nil, let anchor = PaperPreview.scrollAnchor {
                            try? await Task.sleep(for: .seconds(3))
                            proxy.scrollTo(anchor == .bottom ? "job-details" : "job-latest-activity", anchor: anchor == .bottom ? .bottom : .center)
                            return
                        }
                        guard let target else { return }
                        try? await Task.sleep(for: .seconds(3))
                        proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.22))
                    }
                    #endif
                    }
                    // Paper v2: the job is drawn straight on the canvas; its sections are the cards.
                }
            } else if error == nil {
                // MA-13: the record's shape while it loads, not a lone spinner.
                VStack(alignment: .leading, spacing: 10) {
                    Capsule().fill(Theme.fill).frame(width: 140, height: 12)
                    Capsule().fill(Theme.fill).frame(width: 240, height: 24)
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { _ in Capsule().fill(Theme.fill).frame(width: 80, height: Theme.chipHeight) }
                    }
                    SkeletonPanel(count: 4).padding(.horizontal, PaperCardMetrics.margin - Theme.gutter).padding(.top, 12)
                }
                .padding(.horizontal, Theme.gutter).padding(.top, 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading job")
                Spacer(minLength: 0)
            }
            // The Money action is a sibling of the scroll view, so document
            // controls cannot draw or receive taps underneath the payment bar.
        }
        .background(Theme.canvas)
        .background(CustomerWindowAnchorView(anchor: customerWindowAnchor))
        .foregroundStyle(Theme.foreground)
        // Paper v2 (21 Job details): each section is a 13 Semibold label over its own card (radius 20)
        // on the canvas, so the job is no longer a Record room.
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar { toolbarActions }
        .toolbar(.hidden, for: .tabBar)
        .deviceHandoffs($handoff)
        .sheet(item: $shareJob) { TextShareSheet(text: $0.text).presentationDetents([.medium, .large]) }
        .sensoryFeedback(.success, trigger: committed)
        // A light tap as a wrap-up row the person opened turns done (phase 4). Armed by opening a
        // row, so rows that arrive done with loaded data never tap.
        .onChange(of: WrapUpList.left(wrapUpRows)) { old, new in
            guard new < old else { return }
            if wrapUpTapArmed { wrapUpTaps += 1 }
            wrapUpTapArmed = false
        }
        .sensoryFeedback(.impact(weight: .light), trigger: wrapUpTaps)
        .thorbisConfirm("Complete this job?", message: "Everything before wrap up is done.", isPresented: $confirmComplete,
                        actions: [ThorbisConfirmAction("Complete job") { Task { await completeHere() } }])
        .background { revisionFlowHosts }
        // Closing the sheet reloads the invoices however it closed, so a deposit whose answer was
        // lost shows on the job and the deposit entry hides.
        .sheet(isPresented: $showDeposit, onDismiss: { Task { await loadInvoices() } }) { SheetSurface {
            // Paper 89: the approved estimate's total feeds the 25% and 50% chips, when it is loaded.
            JobDepositSheet(jobID: jobId, estimateTotalCents: depositEstimateTotal, subtitle: depositSubtitle) { invoice in
                selectedInvoiceID = invoice.id
            }
        } }
        .thorbisDestination(item: $documentInvoiceID) { id in
            InvoiceDetailView(id: id, expectedJobScope: job.flatMap { scope(for: $0) }, invoiceReference: jobInvoiceReference(id))
                .onDisappear { Task { await loadInvoices(); await loadCloseout() } }
        }
        .thorbisDestination(item: $overviewDocument) { route in
            if overviewDocumentIsCurrent(route) {
                switch route.kind {
                case .estimate:
                    EstimateDetailView(id: route.documentID, jobID: route.scope.jobID)
                        .onDisappear { if let job { Task { await loadJobEstimates(job); await loadInvoices(); await loadCloseout() } } }
                case .invoice:
                    InvoiceDetailView(id: route.documentID, expectedJobScope: route.scope,
                                      invoiceReference: jobInvoiceReference(route.documentID))
                        .onDisappear { Task { await loadInvoices(); await loadCloseout() } }
                        .task {
                            #if DEBUG
                            if ProcessInfo.processInfo.arguments.contains("--paper-preview-overview-retire") {
                                await PaperPreview.expireDocumentSessionForTesting(session)
                            } else if PaperPreview.isJobDocumentsPreview,
                                      ProcessInfo.processInfo.arguments.contains("--paper-preview-overview-revalidate") {
                                try? await Task.sleep(for: .seconds(5))
                                guard !Task.isCancelled else { return }
                                // A revised authority (a real change, same access) retires the opened
                                // document; an identical answer would keep it open.
                                PaperPreviewProtocol.reviseSampleAuthority()
                                await session.revalidate()
                            } else if PaperPreview.isJobDocumentsPreview,
                                      ProcessInfo.processInfo.arguments.contains("--paper-preview-overview-recheck") {
                                try? await Task.sleep(for: .seconds(5))
                                guard !Task.isCancelled else { return }
                                // An identical answer, as a foreground or reconnect check finds: the
                                // opened document stays open.
                                let before = session.verificationRevision
                                await session.revalidate()
                                previewOverviewRechecked = session.verificationRevision != before
                            }
                            #endif
                        }
                        #if DEBUG
                        .overlay(alignment: .topLeading) {
                            if previewOverviewRechecked {
                                Text("Sample check answered").font(Theme.font(11))
                                    .accessibilityIdentifier("preview-overview-rechecked")
                            }
                        }
                        #endif
                }
            } else {
                PaperEmptyState(symbol: "lock", title: "Document unavailable", message: "Return to the job and refresh to open this document.", problem: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
            }
        }
        .thorbisDestination(item: $reviewInvoiceID) { id in
            InvoiceDetailView(id: id, returnsWhenPaid: true, expectedJobScope: job.flatMap { scope(for: $0) }, invoiceReference: jobInvoiceReference(id))
                .onDisappear { Task { await loadInvoices(); await loadCloseout() } }
        }
        .thorbisDestination(item: $openedCustomer) { CustomerDetailView(customer: $0) }
        .thorbisDestination(item: $openEstimate) { opened in
            EstimateDetailView(id: opened.id, jobID: jobId, presentsOnOpen: opened.present)
                .onDisappear { if let job { Task { await loadJobEstimates(job); await loadInvoices(); await loadCloseout() } } }
        }
        .sheet(isPresented: $showScan) { SheetSurface {
            if let job { DataPlateScannerSheet(job: job) { showScan = false; Task { await load() } } }
        } }
        .sheet(isPresented: $showChecklist) { SheetSurface {
            if let job {
                if ChecklistFeature.isOn(session) {
                    // Kept on the server: nothing is posted to the notes, so nothing to reload there.
                    JobServerChecklistSheet(jobID: job.id, model: checklists, opening: checklistOpening) {
                        showChecklist = false; checklistOpening = nil
                    }
                } else {
                    JobChecklistSheet(job: job) { showChecklist = false; Task { await load() } }
                }
            }
        } }
        .thorbisDestination(isPresented: $showWrapUp) {
            JobCloseoutView(jobID: jobId, place: job.flatMap { street($0) }, startsCancel: wrapUpCancels)
                .onDisappear { wrapUpCancels = false; Task { await loadCloseout() } }
        }
        // Add part: the price book on the job's draft invoice, as the invoice screen edits it.
        .sheet(item: $partsInvoice, onDismiss: { Task { await loadInvoices(); await loadCloseout() } }) { invoice in SheetSurface {
            NavigationStack {
                InvoiceLineEditorView(invoice: invoice, revisable: session.isFeatureOn(InvoiceRevisionWords.flag)) { updated in
                    updateInvoice(updated)
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        } }
        // v2: assigning a tech is a modal (one task), not a pushed page.
        .sheet(isPresented: $showAssign, onDismiss: { Task { await load() } }) { SheetSurface { JobAssignmentView(jobID: jobId) } }
        .task {
            #if DEBUG
            // Screenshot-only: the job's modals open over the job (job-assign, --paper-preview-pause).
            guard PaperPreview.enabled else { return }
            let opensAssign = PaperPreview.screen == "job-assign"
            let opensPause = ProcessInfo.processInfo.arguments.contains("--paper-preview-pause")
            // `--paper-preview-reopen-confirm`: the "Reopen this job?" confirm opens over a completed job.
            if ProcessInfo.processInfo.arguments.contains("--paper-preview-reopen-confirm") {
                try? await Task.sleep(for: .seconds(3))
                confirmReopen = job.map(canReopen) == true
                return
            }
            // `--paper-preview-edit-job`: Edit job opens over the job.
            if ProcessInfo.processInfo.arguments.contains("--paper-preview-edit-job") {
                try? await Task.sleep(for: .seconds(2))
                showEditJob = true
                return
            }
            // `--paper-preview-at-address`: Paper 21O opens over the job.
            if ProcessInfo.processInfo.arguments.contains("--paper-preview-at-address") {
                try? await Task.sleep(for: .seconds(2))
                showAtAddress = true
                return
            }
            if PaperPreview.screen == "job-voice-note" {
                try? await Task.sleep(for: .seconds(2))
                voiceNoteStarted = Date()
                showVoiceNote = true
                return
            }
            if PaperPreview.screen == "job-cancel" {
                try? await Task.sleep(for: .seconds(2))
                wrapUpCancels = true
                showWrapUp = true
                return
            }
            if PaperPreview.screen == "job-add" {
                try? await Task.sleep(for: .seconds(2))
                showAdd = true
                return
            }
            if PaperPreview.screen == "job-time" {
                try? await Task.sleep(for: .seconds(2))
                showTime = true
                return
            }
            // The job's other sheets, each by its own preview name.
            let sheetNames = ["job-add-contact", "job-running-late", "job-cant-start", "job-checklist", "job-scan", "job-reschedule"]
            guard opensAssign || opensPause || sheetNames.contains(PaperPreview.screen) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            switch PaperPreview.screen {
            case "job-add-contact": showAddContact = true
            case "job-running-late": showRunningLate = true
            case "job-cant-start": showCantStart = true
            case "job-checklist": showChecklist = true
            case "job-scan": showScan = true
            case "job-reschedule": showSchedule = true
            default: if opensAssign { showAssign = true } else { showPause = true }
            }
            #endif
        }
        .task(id: job?.status) {
            if let job, JobFieldSteps.step(for: job.status) != nil { visitSeen = true }
        }
        .onChange(of: liveMediaCountContext) { _, nextContext in
            if nextContext == nil { thumbnailEpoch = UUID() }
        }
        .thorbisDestination(isPresented: $showAtAddress) {
            if let job { atAddressScreen(job) }
        }
        .sheet(isPresented: $showAdd, onDismiss: { pendingAdd?(); pendingAdd = nil }) { SheetSurface {
            if let job {
                let rows = addRows(job)
                JobAddSheet(billing: rows.billing, onTheJob: rows.onTheJob) { row in
                    pendingAdd = row.action
                    showAdd = false
                }
            }
        } }
        // Swiping the sheet away is Stop: the words stay in the draft, and the note field opens.
        .sheet(isPresented: $showVoiceNote, onDismiss: {
            dictation.stop()
            if voiceNoteDiscarded { note = voiceNoteBefore; return }
            guard dictation.problem != .denied else { return }
            if inFieldNow {
                if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { showFieldNoteSheet = true }
                return
            }
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                if selectedTab == "Activity" { noteFocused = true }
            }
        }) { SheetSurface {
            JobVoiceNoteSheet(dictation: dictation, text: note, before: voiceNoteBefore, started: voiceNoteStarted,
                              onDiscard: { voiceNoteDiscarded = true; showVoiceNote = false },
                              onStop: { showVoiceNote = false })
        } }
        .thorbisDestination(isPresented: $showTime) {
            if let job {
                JobTimeView(job: job, title: menuTitle(job),
                            technician: people.name(job.assignedToUserId))
            }
        }
        .thorbisDestination(isPresented: $showFollowUps) {
            JobFollowUpsView(jobID: jobId, initialKind: followUpKind).onDisappear { Task { await loadFollowUps() } }
        }
        // Paper 26A: add a contact to the account from the job, then read the contacts again.
        .sheet(isPresented: $showAddPlan) { SheetSurface {
            if let job {
                // The same picker and enroll request as the customer page; then the job's member
                // pricing and plan card read again.
                JobAddPlanSheet(customerID: job.customerId, plans: sellablePlans) {
                    planRevision += 1
                    await loadPricingAndEquipment(generation: session.generation)
                }
            }
        } }
        .sheet(isPresented: $showAddContact) { SheetSurface {
            if let job {
                CustomerContactSheet(customerID: job.customerId) { _ in
                    Task { await loadContacts(job) }
                }
            }
        } }
        // Paper 21R and F3A, from the job's ••• menu.
        .sheet(isPresented: $showRunningLate) {
            if let job { RunningLateSheet(job: job, customer: customerRecord) }
        }
        .sheet(isPresented: $showCantStart) {
            SheetSurface {
                CantStartSheet(jobID: jobId) { outcome in
                    showCantStart = false
                    guard let outcome else { return }
                    // Truthful pending state: sent, or saved on this phone until it can send.
                    cantStartNote = outcome.message
                    Task {
                        await loadFollowUps()
                        try? await Task.sleep(for: .seconds(4))
                        cantStartNote = nil
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let cantStartNote {
                ThorbisToast(symbol: "hand.raised", message: cantStartNote)
                    .padding(.horizontal, Theme.gutter).padding(.bottom, 96)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $showNewEstimate, onDismiss: {
            // A saved estimate opens next, so the tech reviews it and hands it over (TF-06).
            if let id = createdEstimateID { createdEstimateID = nil; openEstimate = OpenedEstimate(id: id, present: false) }
        }) { SheetSurface {
            if let job {
                NewEstimateView(customerID: job.customerId, jobID: job.id, locationID: job.locationId, title: job.title) { estimate in
                    createdEstimateID = estimate.id
                    Task { await loadJobEstimates(job) }
                }
            }
        } }
        // Re-reads after a changed authority and after every answered session check (foreground,
        // reconnect), so a job paid or updated elsewhere shows it; only a changed authority clears.
        .task(id: "\(customerAuthorityToken)|\(session.verificationRevision.uuidString)") {
            #if DEBUG
            if PaperPreview.isJobDocumentsPreview,
               ProcessInfo.processInfo.arguments.contains("--paper-preview-overview-hold-reload"),
               let authority = overviewInvoicesAuthority, !authority.isCurrent(api: api, session: session) {
                // Hold only this preview's reload until the test has tried the stale row.
                // A fixed delay can end while the simulator is still delivering the tap.
                let gate = AsyncStream<Void>.makeStream()
                previewOverviewReload = gate.continuation
                var release = gate.stream.makeAsyncIterator()
                _ = await release.next()
                guard !Task.isCancelled else { return }
                previewOverviewReload = nil
            }
            #endif
            let authorityChanged = customerAuthorityID != customerAuthorityToken
            // Customer view reads this screen's estimates and invoices. A check that changed nothing
            // must not re-read them under the customer (that would take away Review and sign);
            // handing back re-reads both.
            let customerHoldsDocuments = !authorityChanged && (estimateHandoffPresenter.active.map {
                $0.documents === documents && $0.isCurrentJob
            } ?? false)
            if authorityChanged {
                customerAuthorityID = customerAuthorityToken
                locations = []
                locationsContext = nil
                locationsFailed = false
                contacts = []
                contactsContext = nil
                customerRecord = nil
                customerPhone = nil
                contactsLoaded = false
                contactsFailed = false
            }
            if documentGeneration != session.generation {
                #if DEBUG
                if PaperPreview.isJobDocumentsPreview, documentGeneration != nil,
                   ProcessInfo.processInfo.arguments.contains("--paper-preview-description-replace-session") {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                }
                #endif
                documentGeneration = session.generation
                documents.reset()
                selectedInvoiceID = nil
                invoicePaymentModel = nil
                loadedInvoiceModelID = nil
                paymentRoute = nil
            }
            if customerHoldsDocuments {
                await load()
            } else if let known = job {
                // The job is already on screen from what the phone knows, so its live copy and its
                // paper (the next step needs it) are asked for together, not one after another.
                async let live: Void = load()
                async let bills: Void = loadInvoices()
                async let offers: Void = loadJobEstimates(known)
                _ = await (live, bills, offers)
            } else {
                await load()
                await loadInvoices()
                if let job { await loadJobEstimates(job) }
            }
            if opensCustomerView, !openedCustomerViewOnArrival, job != nil {
                openedCustomerViewOnArrival = true
                openCustomerView(.home)
            }
            #if DEBUG
            // `--paper-preview-screen customer-view[-estimates|-invoice|-details]`: Customer view, opened as a tech would.
            if PaperPreview.enabled, PaperPreview.screen.hasPrefix("customer-view"), !previewOpenedCustomerView {
                previewOpenedCustomerView = true
                switch PaperPreview.screen {
                case "customer-view-estimates": openCustomerView(.estimates)
                case "customer-view-invoice": if let invoice = invoices.first { openCustomerView(.invoice(invoice.id)) }
                case "customer-view-details": openCustomerView(.details)
                default: openCustomerView(.home)
                }
            }
            #endif
        }
        .refreshable {
            await SavedCopies.$liveOnly.withValue(true) {
                await load()
                if let job { await loadContacts(job) }
                await loadInvoices()
                if let job { await loadJobEstimates(job) }
            }
        }
        // The Lock Screen card follows the status shown here, queued steps included.
        .task(id: liveActivityKey) {
            guard let job else { return }
            let pending = outbox.pendingStatus(for: job.id)
            let generation = session.generation
            let authority = session.authorityRevision
            await JobLiveActivity.sync(job: job, status: pending ?? job.status, waitingToSync: pending != nil,
                                       customer: store.customerName(job.customerId), address: street(job),
                                       access: liveActivityAccess(job)) {
                session.generation == generation && session.authorityRevision == authority &&
                session.activeOrganization?.id == job.organizationId &&
                session.can("job.view", feature: "jobs")
            }
        }
        .onReceive(outbox.deliveredEdits) { entry in
            detailRecord.accept(entry, actorID: session.user?.id, organizationID: session.activeOrganization?.id)
        }
        // Coming back from Assign, Wrap up or Follow-ups: the job may have moved on.
        .onAppear {
            customerWindowAnchor.visible = true
            if job != nil { Task { await load() } } else { showWhatThePhoneKnows() }
        }
        .onChange(of: session.can("customer.view", feature: "core_crm")) { _, _ in
            locations = []
            locationsContext = nil
            locationsFailed = false
            contacts = []
            contactsContext = nil
            customerRecord = nil
            customerPhone = nil
            contactsLoaded = false
            contactsFailed = false
        }
        .onChange(of: paymentAuthorityToken) { _, _ in paymentRoute = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { dictation.stop() }
        }
        .onDisappear { customerWindowAnchor.visible = false; overviewNavigationRevision = UUID(); dictation.stop() }
        .onChange(of: selectedTab) { previous, tab in
            overviewNavigationRevision = UUID()
            if tab != "Activity" { dictation.stop(); noteFocused = false }
            if tab == "Money" { Task { await loadInvoices() } }
            // Photos added under Activity show in the Overview count straight away (JS-09).
            // Back on site from a note or the camera, the wrap-up rows read the job again.
            if previous == "Activity", activityFilter == "Photos" || (tab == "Overview" && isOnSite) {
                Task { await loadMediaCount(); await loadCloseout() }
            }
        }
        .onChange(of: activityFilter) { previous, current in
            if current == "Photos", previous != "Photos" { activityFilterBeforePhotos = previous }
            if previous == "Photos" { Task { await loadMediaCount() } }
        }
        .onChange(of: selectedInvoiceID) { _, selectedID in
            guard let selectedID, let invoice = invoices.first(where: { $0.id == selectedID }) else { return }
            Task { await loadInvoicePayments(for: invoice) }
        }
        // The note row scrolls with Activity. Keep Done at the foot of the job while editing.
        .keyboardDoneButton(enabled: noteFocused && selectedTab == "Activity" && !showsPhotos)
        .safeAreaInset(edge: .bottom) {
            Group {
            // Paper 21B: the composer leads Activity's page, so Activity keeps the job's bar like
            // Overview. Photos have their own capture bar, and the bar steps aside for the keyboard.
            if !typeSize.isAccessibilitySize, !showsPhotos, !noteFocused { primaryAction }
            }
        }
        .sheet(isPresented: $showPause) { SheetSurface {
            // v2 modal: two sunk fields, one ink commit in the sheet's pad. The commit is never
            // pre-disabled: pressing it says what is missing under the field. The form keeps what was typed.
            // Paper 21E "Pause this job": reason chips, a note for the office, when to come back.
            ThorbisModalSheet(title: "Pause this job", subtitle: job.map { "\(menuTitle($0)) \u{00B7} \(jobNumber($0))" },
                              closeLabel: "Cancel", onClose: { showPause = false },
                              detents: [.height(500), .large], commitTitle: "Pause job", busy: busy,
                              commitIdentifier: "pause-commit", commit: { attemptPause() }) {
                pauseForm
            }
            .interactiveDismissDisabled(busy || !reason.isEmpty || !nextAction.isEmpty || pauseChoice != nil)
        } }
        .sheet(isPresented: $showSchedule, onDismiss: { Task { await load() } }) { SheetSurface {
            if let job {
                JobScheduleView(job: job, compact: true) { updatedJob in
                    detailRecord.confirmed = updatedJob
                }
            }
        } }
        // A payment changes the balance the next step reads, wherever it was collected from.
        .sheet(item: $paymentRoute, onDismiss: { Task { await loadInvoices(); await loadCloseout() } }) { route in
            paymentSheet(route)
        }
    }

    /// The estimate this job was booked from, once the job's estimates are read in full.
    private var depositEstimate: EstimateRecord? {
        guard let estimateID = job?.estimateId, estimatesLoaded, !estimatesFailed,
              session.can("estimate.view", feature: "estimates") else { return nil }
        return jobEstimates.first { $0.id == estimateID }
    }

    /// Paper 89 "Estimate total": the approved estimate's one set of lines, in US dollars. Nil when
    /// it has pricing options or another currency, so a share is never taken of a guessed total.
    private var depositEstimateTotal: Int? {
        guard let estimate = depositEstimate, (estimate.options ?? []).isEmpty, !estimate.lines.isEmpty,
              estimate.lines.allSatisfy({ $0.unitPrice.currency == "USD" }) else { return nil }
        return paperLinesTotal(estimate.lines)
    }

    /// Paper 89's second line: "EST-001042 · Danielle Marlowe".
    private var depositSubtitle: String? {
        guard let job, let estimateID = job.estimateId else { return nil }
        let customer = store.customerName(job.customerId)
        let reference = "EST-\(RecordReference.tail(estimateID))"
        return customer == "Customer" ? reference : "\(reference) \u{00B7} \(customer)"
    }

    /// Paper 21E's reasons, in its order. "Other" needs the note to say why.
    private static let pauseReasons = ["Waiting on parts", "Customer not home", "Need a second tech", "Weather", "Other"]

    /// The reason the office reads: the chip, then the note ("Waiting on parts. 40/5 capacitor on
    /// order"); the note alone for Other or when no chip is picked.
    private var pauseReasonText: String {
        let noteText = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let choice = pauseChoice, choice != "Other" else { return noteText }
        return noteText.isEmpty ? choice : "\(choice). \(noteText)"
    }

    /// Paper 21E: which job, "Reason" over its chips, the note, then "Come back". The server takes
    /// the reason and the next step as words, so "Come back" stays a field rather than a picker.
    private var pauseForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                PaperSectionLabel(title: "Reason", inset: 0, gap: 0)
                FlowRow(spacing: 8, lineSpacing: 4) {
                    ForEach(Self.pauseReasons, id: \.self) { option in
                        pauseReasonChip(option)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Add a note for the office", text: $reason, prompt: .placeholder("Add a note for the office"), axis: .vertical)
                    .font(Theme.font(16)).lineLimit(1...5).fieldWell()
                    .accessibilityIdentifier("pause-note")
                if let pauseReasonProblem { FieldProblem(message: pauseReasonProblem) }
            }
            // Paper 21E: "Come back" is one row, its answer on the right ("Tomorrow morning").
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Come back").font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                        .fixedSize()
                    TextField("Tomorrow morning", text: $nextAction, prompt: .placeholder("Tomorrow morning"))
                        .font(Theme.font(16))
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Come back")
                        .accessibilityHint("The office sees this on the job")
                        .accessibilityIdentifier("pause-come-back")
                }
                .fieldWell()
                if let problem = pauseNextProblem ?? error { FieldProblem(message: problem) }
            }
        }
    }

    /// One reason chip: 40 tall in a 44pt target, brand-tinted when picked (tap again to clear).
    private func pauseReasonChip(_ option: String) -> some View {
        let selected = pauseChoice == option
        return Button {
            pauseChoice = selected ? nil : option
            pauseReasonProblem = nil
        } label: {
            PaperChoiceChipLabel(title: option, isOn: selected)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("pause-reason-\(option.lowercased().replacingOccurrences(of: " ", with: "-"))")
    }

    @ViewBuilder private func paymentSheet(_ route: JobInvoicePaymentRoute) -> some View {
        if route.authorityToken == paymentAuthorityToken,
           let job, let scope = scope(for: job), route.belongs(to: scope),
           session.can("job.view", feature: "jobs"), session.can("invoice.view", feature: "invoicing"),
           session.can("invoice.payment.create", feature: "payments") {
            // Paper 39A: once paid, "Finish job" opens the wrap-up and "Book the next visit" the
            // return-visit form; each only when this person can do it on this job.
            InvoicePaymentCollectionSheet(model: route.model, invoice: route.invoice, invoiceReference: route.reference,
                                          onFinishJob: paidFinishJob(job), onBookNextVisit: paidBookNextVisit)
                .paperPageGround().presentationDetents([.large]).presentationDragIndicator(.visible)
                #if DEBUG
                .overlay(alignment: .topLeading) {
                    if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-payment-revalidate") {
                        Button(previewPaymentRevalidated ? "Preview revalidated" : "Preview revalidate") {
                            Task {
                                // Marks a check the server answered, whether or not the authority changed.
                                let previous = session.verificationRevision
                                if ProcessInfo.processInfo.arguments.contains("--paper-preview-payment-revoke") {
                                    PaperPreviewProtocol.revokePaymentPermission()
                                }
                                await session.revalidate()
                                previewPaymentRevalidated = session.verificationRevision != previous
                            }
                        }
                        .accessibilityIdentifier(previewPaymentRevalidated ? "preview-payment-revalidated" : "preview-payment-revalidate")
                    }
                }
                #endif
                #if DEBUG
                .task {
                    guard PaperPreview.enabled,
                          ProcessInfo.processInfo.arguments.contains("--paper-preview-payment-scope-aba") else { return }
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    let original = api.savedCopyScope
                    api.savedCopyScope = (original ?? "preview") + "-other"
                    api.savedCopyScope = original
                }
                #endif
        }
    }

    /// Paper 39A "Finish job": on site, for someone who may complete jobs, the paid screen's commit
    /// opens the job's wrap-up (its checks, then Complete). Nil leaves the commit as "Done".
    private func paidFinishJob(_ job: JobRecord) -> (() -> Void)? {
        guard ["arrived", "in_progress"].contains(shownStatus(job)),
              session.can("job.complete", feature: "jobs") else { return nil }
        return { showWrapUp = true }
    }

    /// Paper 39A "Book the next visit": the job's return-visit request, for someone who may edit it.
    private var paidBookNextVisit: (() -> Void)? {
        guard session.can("job.edit", feature: "jobs") else { return nil }
        return {
            followUpKind = .officeScheduling
            showFollowUps = true
        }
    }

    /// Native bar with Thorbis circles: our back on the left (`thorbisDestination`), share and
    /// the job's one menu on the right (HIG-005, JS-02).
    @ToolbarContentBuilder private var toolbarActions: some ToolbarContent {
        if let job, !showsBarTitle(job), !showsPhotos {
            // The job's name joins the bar once its header has scrolled under it.
            RecordBarTitle(title: menuTitle(job), shown: tabsPinned)
        }
        if let job, showsBarTitle(job) {
            // Paper F2 to F4: out on the visit the bar carries the job, centred: its title at
            // 17 Semibold over "Danielle Marlowe · JOB-002214" at 13 muted. The 34 Bold header is
            // left out there (`fullHeader`), so the steps lead the screen.
            ThorbisToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(menuTitle(job))
                        .font(Theme.font(17, weight: .semibold))
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("job-title")
                    Text(barSubtitle(job))
                        .font(Theme.font(13)).monospacedDigit()
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityIdentifier("job-number")
                }
                // The bar does not bound a custom title: a long job name ran under the back and
                // More circles and off both edges. Keep it between them and let it truncate.
                .frame(maxWidth: max(120, UIScreen.main.bounds.width - 236))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        if let job {
            // Add to job stays in reach at every stage: a note, a photo, an estimate, the invoice,
            // a payment or a contact are two taps from the job, driving or done.
            if hasAddRows(job) {
                ThorbisToolbarItem(placement: .topBarTrailing) {
                    Button { showAdd = true } label: {
                        Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.foreground)
                            .frame(width: 44, height: 44).background(Theme.panel, in: Circle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Add to job")
                    .accessibilityHint("Add a note, photo, estimate, invoice, payment or contact")
                    .accessibilityIdentifier("job-add")
                }
            }
            ThorbisToolbarItem(placement: .topBarTrailing) {
                // One quiet circle (Job.dc.html): Share job sits in the menu with the rest, so it is always there.
                // Paper 21K: a bottom sheet titled "More" over "AC not cooling · JOB-002214". Out on the
                // visit it is Paper F8: the job as the title, "JOB-002214 · customer" under it, the
                // "Full job details" card, a close circle and field mode's larger rows.
                ThorbisMenu(items: moreMenuItems(job),
                            title: inField(job) ? menuTitle(job) : "More", accessibilityLabel: "Job actions",
                            opensOnAppear: Self.previewOpensMoreMenu,
                            presentation: .sheet,
                            subtitle: menuSubtitle(job),
                            lead: fullDetailsLead(job),
                            closeCircle: inField(job), fieldMode: inField(job)) {
                    // Paper: a 44pt card circle, no rim.
                    PaperCircleLabel(symbol: "ellipsis", size: 44, fill: Theme.card)
                }
            }
        }
    }

    /// JS-03: only what this person can do now, without the step the bar is carrying.
    private func menuGroups(_ job: JobRecord) -> [[JobMenuAction]] {
        JobMenu.groups(JobMenu.Inputs(
            transitions: availableTransitions(job).filter { nextStep != .transition($0) },
            canSchedule: session.can("job.assign", feature: "jobs"),
            canAssign: session.can("job.assign", feature: "jobs"),
            canEditDetails: EditJob.canOffer(status: shownStatus(job), canEdit: session.can("job.edit", feature: "jobs")),
            canBillWithoutEstimate: invoicesLoaded && !invoicesFailed && invoices.isEmpty && (onSiteWrapsUp || nextStep != .createInvoice)
                // The server makes the job's invoice at any stage (only a canceled job is refused).
                && shownStatus(job) != "canceled" && session.can("invoice.create", feature: "invoicing"),
            canRequestDeposit: invoicesLoaded && !invoicesFailed && invoices.isEmpty && job.estimateId != nil
                && session.can("invoice.create", feature: "progress_billing"),
            // The job's bar shows on Overview and Activity; on Money (and over the photos) Wrap up
            // stays in the menu. On site the bar walks the wrap-up rows, so the closeout screen
            // (checks, unpaid follow-up, cancel) stays in the menu.
            barIsWrapUp: !showsPhotos && nextStep == .wrapUp && !onSiteWrapsUp,
            canShowToCustomer: session.can("estimate.view", feature: "estimates") || session.can("invoice.view", feature: "invoicing"),
            canEditCustomer: session.can("customer.edit", feature: "core_crm"),
            canAddToCalendar: JobFiltering.date(job.scheduledFor) != nil,
            canEmail: customerEmail(job) != nil,
            canSendRunningLate: JobVisitGates.canSendRunningLate(status: shownStatus(job),
                                                                 hasSchedule: JobFiltering.date(job.scheduledFor) != nil),
            canReportCantStart: JobVisitGates.canReportCantStart(status: shownStatus(job),
                                                                 canEditJob: session.can("job.edit", feature: "jobs"))))
    }

    /// The primary contact's email, else the account's, only while this customer's contacts are current.
    private func customerEmail(_ job: JobRecord) -> MailDraft? {
        guard customerContext(job) == contactsContext, contactsContext != nil else { return nil }
        let email = contacts.first(where: \.primary)?.email ?? contacts.first(where: { $0.email != nil })?.email ?? customerRecord?.email
        return MailDraft(recipient: email, subject: job.title)
    }

    /// Out on the visit (driving, arrived, working), the job follows Paper's field mode (F2 to F8).
    private func inField(_ job: JobRecord) -> Bool {
        fieldModeOpen && onVisit(job) && selectedTab == "Overview"
    }

    /// The visit is under way (driving, arrived or working): the statuses field mode has a step for.
    private func onVisit(_ job: JobRecord) -> Bool { fieldStep(job) != nil }

    /// Where the job is on field mode's five steps: Driving (also a dispatched job of this
    /// person's, today, before the drive starts), Arrived, Working, Wrap up, Paid. Nil when the
    /// job isn't this person's visit to run.
    private func fieldStep(_ job: JobRecord) -> Int? {
        let status = shownStatus(job)
        if let step = JobFieldSteps.step(for: status) {
            guard step == 2 else { return step }
            return FieldVisitStage.resolve(paid: fieldPaid, wrapUpOpen: fieldWrapsUp).rawValue
        }
        if status == "completed", visitSeen, fieldPaid { return 4 }
        return startsVisit(job) ? 0 : nil
    }

    /// A dispatched job assigned to this person for today, with the drive as its next move: field
    /// mode opens on its first step, the commit reading "On my way".
    private func startsVisit(_ job: JobRecord) -> Bool {
        guard shownStatus(job) == "dispatched", let me = session.user?.id, job.assignedToUserId == me,
              let scheduled = JobFiltering.date(job.scheduledFor), Calendar.current.isDateInToday(scheduled) else { return false }
        return nextStep == .transition("en_route")
    }

    /// Paper F6 "Paid": the job's invoice has been issued and nothing is left owing on it.
    private var fieldPaid: Bool {
        guard session.can("invoice.view", feature: "invoicing"), invoicesLoaded, !invoicesFailed, let job else { return false }
        return TechJobFlow.paidStage(status: shownStatus(job), completedAt: job.completedAt, invoices: invoices)
    }

    /// The job's next stop for this person today: the earliest booked job that isn't this one.
    private var nextStopJob: Job? {
        guard let me = session.user?.id else { return nil }
        return PaperWorkGroups.scheduled(store.jobs)
            .filter { $0.id != jobId && $0.assignedToUserId == me }
            .filter { JobFiltering.date($0.scheduledFor).map(Calendar.current.isDateInToday) == true }
            .min { (JobFiltering.date($0.scheduledFor) ?? .distantFuture) < (JobFiltering.date($1.scheduledFor) ?? .distantFuture) }
    }

    /// Paper F2 to F4: on the visit the job's title lives in the bar. At accessibility sizes a bar
    /// can't hold it whole, so the page keeps its own header there.
    private func showsBarTitle(_ job: JobRecord) -> Bool {
        inField(job) && !typeSize.isAccessibilitySize
    }

    /// Paper F2's second bar line: "Danielle Marlowe · JOB-002214".
    private func barSubtitle(_ job: JobRecord) -> String {
        let customer = store.customerName(job.customerId)
        return customer == "Customer" ? jobNumber(job) : "\(customer) \u{00B7} \(jobNumber(job))"
    }

    /// "Danielle" for a person, the whole name for a business, "customer" when the name isn't loaded.
    private func customerCallName(_ job: JobRecord) -> String {
        let name = store.customerName(job.customerId)
        if name == "Customer" { return "customer" }
        if customerRecord?.accountType == "commercial" { return name }
        guard let first = name.split(whereSeparator: \.isWhitespace).first else { return name }
        return String(first)
    }

    /// The customer's number, only while this customer's contacts are the ones loaded.
    private func customerReach(_ job: JobRecord) -> JobReach {
        JobReach(phone: customerContext(job) == contactsContext ? customerPhone : nil, email: nil)
    }

    /// Paper F8 "Job menu": on the visit the menu leads with Call and Text for the customer, then
    /// the office (Paper 21K's "Call the office" and "Text the office") when its phone is on file.
    private func reachMenuItems(_ job: JobRecord) -> [ThorbisMenuItem] {
        var items: [ThorbisMenuItem] = []
        if inField(job) {
            let reach = customerReach(job)
            let name = customerCallName(job)
            if let call = reach.call {
                items.append(ThorbisMenuItem("Call \(name)", icon: "phone") { openURL(call) })
            }
            if let text = reach.text {
                items.append(ThorbisMenuItem("Text \(name)", icon: "message") {
                    inboxText(text, name: store.customerName(job.customerId), openURL: openURL)
                })
            }
        }
        if let call = officeContact?.callURL {
            items.append(ThorbisMenuItem("Call the office", icon: "phone") { openURL(call) })
        }
        if let text = officeContact?.textURL {
            // Paper F8 words the office's text "Message dispatch"; Paper 21K, "Text the office".
            if inField(job) {
                items.append(ThorbisMenuItem("Message dispatch", icon: "arrow.left.arrow.right") { openURL(text) })
            } else {
                items.append(ThorbisMenuItem("Text the office", icon: "bubble.left") { openURL(text) })
            }
        }
        return items
    }

    /// "JOB-002214": the job's short number, as the header writes it.
    private func jobNumber(_ job: JobRecord) -> String { "JOB-\(RecordReference.tail(job.id))" }

    /// The job's name in a sheet's title or second line: its problem, else its street.
    private func menuTitle(_ job: JobRecord) -> String { job.title.isEmpty ? displayTitle(job) : job.title }

    /// Paper 21K: "AC not cooling · JOB-002214". Paper F8 (on the visit): "JOB-002214 · Danielle Marlowe".
    private func menuSubtitle(_ job: JobRecord) -> String {
        guard inField(job) else { return "\(menuTitle(job)) \u{00B7} \(jobNumber(job))" }
        let customer = store.customerName(job.customerId)
        return customer == "Customer" ? jobNumber(job) : "\(jobNumber(job)) \u{00B7} \(customer)"
    }

    /// Paper F8's brand card. The app has one job screen, so it opens Overview at the job's own
    /// details (the address, customer, money and activity under the field cards).
    private func fullDetailsLead(_ job: JobRecord) -> ThorbisMenuItem? {
        // On Job details during a visit, the same card goes back to the visit's own screen (it was
        // the "Step N of 5" card on Overview, which repeated the status).
        if onVisit(job), !fieldModeOpen {
            return ThorbisMenuItem("Back to the visit", icon: "figure.walk", subtitle: "The step you are on, and what it needs") {
                withMotion(.snappy) { fieldModeOpen = true; selectedTab = "Overview" }
            }
        }
        guard inField(job) else { return nil }
        return ThorbisMenuItem("Full job details", icon: "doc.text", subtitle: "Overview, money and activity") {
            withMotion(.snappy) { fieldModeOpen = false; selectedTab = "Overview" }
        }
    }

    /// The server allows cancelling and this person may: the same test Wrap up's Cancel job uses.
    private func canCancel(_ job: JobRecord) -> Bool {
        !session.isOffline && job.status != "completed" && outbox.pendingStatus(for: job.id) == nil
            && session.can("job.cancel", feature: "jobs") && job.allowedTransitions?.contains("canceled") == true
    }

    /// Paper 21K / 21T "Cancel job": Wrap up owns the guarded cancel, so the row opens it on its confirm.
    private func cancelMenuItem(_ job: JobRecord, icon: String) -> ThorbisMenuItem? {
        guard canCancel(job) else { return nil }
        return ThorbisMenuItem("Cancel job", icon: icon, isDisabled: busy, role: .destructive) {
            wrapUpCancels = true
            showWrapUp = true
        }
    }

    /// Everything in •••. Paper 21K draws eight rows: Time and profit, Save customer to contacts,
    /// At this address, Measure with camera, Call the office and Text the office in one card, then
    /// Pause job and Cancel job in a second, each with Paper's own glyph. Every other action lives
    /// at its door on the page (`jobDoors` below lists them). Paper F8 (on the visit) keeps its own
    /// menu: who to reach and "Can't finish — pause this job" first, everything else under it.
    private func moreMenuItems(_ job: JobRecord) -> [ThorbisMenuItem] {
        if inField(job) { return fieldMenuItems(job) }
        // Owner 2026-11-21: what goes out leads (it was the Share circle's sheet): Share job,
        // Customer view, Email customer, Add to Calendar, Copy job ID and the favorite star.
        var items: [ThorbisMenuItem] = shareMenuItems(job)
        var firstOfPaper = true
        var pause: ThorbisMenuItem?
        var wrapUp: ThorbisMenuItem?
        var deposit: ThorbisMenuItem?
        for action in menuGroups(job).flatMap({ $0 }) {
            if action == .transition("paused") {
                pause = menuActionItem(action, job: job)
            } else if action == .wrapUp {
                wrapUp = menuActionItem(action, job: job)
            } else if action == .deposit, !session.can("invoice.view", feature: "invoicing") {
                // Money's invoices card (the deposit's door) is locked without invoice.view.
                deposit = menuActionItem(action, job: job)
            }
        }
        // Paper 21K's first card, in its order, wearing its glyphs.
        let glyphs: [String: PaperGlyph] = [
            "Job time": .moreTime, "Save customer to contacts": .morePerson, "At this address": .moreEnvelope,
            "Measure with camera": .moreCamera, "Call the office": .morePhone, "Text the office": .moreBubble,
        ]
        for var item in deviceMenuItems(job) + reachMenuItems(job) {
            item.glyph = glyphs[item.title]
            if firstOfPaper { item.startsGroup = true; firstOfPaper = false }
            items.append(item)
        }
        // Beyond Paper 21K, kept because Paper gives them no other door on Job details:
        // "Add to job" opens Paper 22 (its sheet has no drawn entry), and Wrap up's closeout
        // checklist when the bar at the bottom is not carrying it (Paper's home for it).
        let adds = addRows(job)
        if !(adds.billing.isEmpty && adds.onTheJob.isEmpty) {
            items.append(ThorbisMenuItem("Add to job", icon: "plus") { showAdd = true })
        }
        if let wrapUp { items.append(wrapUp) }
        if let deposit { items.append(deposit) }
        // The visit's time moves and Assign (they were the header's clock and person chips).
        var moves = whenMenuItems(job)
        if canAssignHere(job) { moves.append(menuActionItem(.assign, job: job)) }
        if menuGroups(job).contains(where: { $0.contains(.editDetails) }) { moves.append(menuActionItem(.editDetails, job: job)) }
        if !moves.isEmpty {
            moves[0].startsGroup = true
            items.append(contentsOf: moves)
        }
        var stops: [ThorbisMenuItem] = []
        if var pause {
            pause.glyph = .morePause
            stops.append(pause)
        }
        if var cancel = cancelMenuItem(job, icon: "xmark.circle") {
            cancel.glyph = .moreCancel
            stops.append(cancel)
        }
        if let reopen = reopenMenuItem(job) { stops.append(reopen) }
        if !stops.isEmpty {
            stops[0].startsGroup = true
            items.append(contentsOf: stops)
        }
        return items
    }

    /// Paper F8, the field job menu: unchanged by the 21K trim (its own artboard). Who to reach
    /// and the pause first, everything else under it, Cancel job last.
    private func fieldMenuItems(_ job: JobRecord) -> [ThorbisMenuItem] {
        var actions: [ThorbisMenuItem] = []
        var pause: ThorbisMenuItem?
        for action in menuGroups(job).flatMap({ $0 }) {
            if action == .transition("paused") {
                pause = menuActionItem(action, job: job)
            } else {
                actions.append(menuActionItem(action, job: job))
            }
        }
        actions.append(contentsOf: deviceMenuItems(job))
        let share = ThorbisMenuItem("Share job", icon: "square.and.arrow.up") { shareJob = sharedJobText(job) }
        if let favorite = favoriteMenuItem(job) { actions.append(favorite) }
        if let show = showEstimatesItem(job) { actions.append(show) }
        var items = reachMenuItems(job)
        if let pause { items.append(pause) }
        var rest = actions + [share]
        rest[0].startsGroup = true
        items.append(contentsOf: rest)
        if var last = cancelMenuItem(job, icon: "xmark.circle") {
            last.startsGroup = true
            items.append(last)
        }
        if var reopen = reopenMenuItem(job) {
            reopen.startsGroup = true
            items.append(reopen)
        }
        return items
    }

    /// The job's estimates, handed to the customer to choose from (the locked Customer view on its
    /// estimates). Its door is the Money tab's "Show to customer" row; field mode's menu.
    private func showEstimatesItem(_ job: JobRecord) -> ThorbisMenuItem? {
        guard !jobEstimates.isEmpty, session.can("estimate.view", feature: "estimates") else { return nil }
        return ThorbisMenuItem("Show to customer", icon: "iphone", subtitle: "Hand the estimates to the customer",
                               isDisabled: !canOpenCustomerView) { openCustomerView(.estimates) }
    }

    /// The header's Share circle (Paper 21): Share job, then what goes out to the customer or off
    /// the job (Customer view, Email customer, Add to Calendar, Copy job ID) and the favorite star.
    /// Each row is the action More carried, with the same permission and state gates.
    private func shareMenuItems(_ job: JobRecord) -> [ThorbisMenuItem] {
        var items = [ThorbisMenuItem("Share job", icon: "square.and.arrow.up") { shareJob = sharedJobText(job) }]
        let actions = menuGroups(job).flatMap { $0 }
        for action in [JobMenuAction.customerView, .email, .addToCalendar, .copyID] where actions.contains(action) {
            items.append(menuActionItem(action, job: job))
        }
        if let favorite = favoriteMenuItem(job) { items.append(favorite) }
        return items
    }

    /// The header's clock chip: when the visit is (Paper 21), and the moves that change or explain
    /// it: Schedule or Reschedule, Running late, Can't start, each with More's old gates.
    private func whenMenuItems(_ job: JobRecord) -> [ThorbisMenuItem] {
        let actions = menuGroups(job).flatMap { $0 }
        return [JobMenuAction.schedule, .runningLate, .cantStart].filter(actions.contains).map { menuActionItem($0, job: job) }
    }

    /// The header's person chip opens Assign (Paper 21's assignee chip), for whoever may assign.
    private func canAssignHere(_ job: JobRecord) -> Bool {
        menuGroups(job).contains { $0.contains(.assign) }
    }

    /// Paper 22's rows, each one only when this person can do it here. "Purchase order" is left
    /// out: an order isn't tied to a job in the app yet.
    private func addRows(_ job: JobRecord) -> (billing: [JobAddRow], onTheJob: [JobAddRow]) {
        let collect = sideSteps.first { if case .collect = $0 { true } else { false } }
        let offer = JobAddOffer.rows(JobAddOffer.Inputs(
            status: shownStatus(job),
            canCreateEstimate: session.can("estimate.create", feature: "estimates") && scope(for: job) != nil,
            canShowEstimates: showEstimatesItem(job) != nil && canOpenCustomerView,
            canCreateInvoice: menuGroups(job).contains(where: { $0.contains(.billWithoutEstimate) }),
            canOpenInvoice: session.can("invoice.view", feature: "invoicing") && invoices.contains { $0.status != "void" },
            canAddMaterial: canAddPart,
            canCollect: collect != nil || nextStepCollects,
            canAddMedia: session.can("job.edit", feature: "jobs"),
            canAddNote: session.can("job.note", feature: "jobs"),
            canAddContact: session.can("customer.view", feature: "core_crm") && session.can("customer.edit", feature: "core_crm")
                && customerContext(job) != nil && customerContext(job) == contactsContext,
            canAddPlan: JobAddPlan.canOffer(canEditCustomer: MembershipAccess.canEditMemberships(session), plans: sellablePlans.count,
                                            isMember: memberPricing?.isMember, offline: session.isOffline)))
        func row(_ kind: JobAddKind) -> JobAddRow {
            switch kind {
            case .estimate:
                return JobAddRow(id: "estimate", glyph: .addEstimate, title: "Estimate",
                                 subtitle: "Propose new work for approval") { buildEstimate() }
            case .showEstimate:
                return JobAddRow(id: "show-estimate", glyph: .addEstimate, title: "Show estimate to customer",
                                 subtitle: "Hand over the phone to approve and sign") { openCustomerView(.estimates) }
            case .invoice:
                return JobAddRow(id: "invoice", glyph: .addInvoice, title: "Invoice",
                                 subtitle: "Bill for completed work") { run(.createInvoice) }
            case .openInvoice:
                return JobAddRow(id: "open-invoice", glyph: .addInvoice, title: "Invoice",
                                 subtitle: "Open this job\u{2019}s invoice") { withMotion(.snappy) { selectedTab = "Money" } }
            case .material:
                return JobAddRow(id: "material", glyph: .addInvoice, title: "Part or material",
                                 subtitle: "Add from the price book or custom") { Task { await addPart() } }
            case .payment:
                let step = collect ?? (nextStepCollects ? nextStep : nil)
                let amount: String? = if case .collect(_, let due, let currency)? = step { money(due, currency: currency) } else { nil }
                return JobAddRow(id: "payment", glyph: .addInvoice, title: "Payment",
                                 subtitle: amount.map { "Collect \($0) now" } ?? "Collect what is owed") {
                    if let step { run(step) }
                }
            case .plan:
                return JobAddRow(id: "plan", glyph: .shieldCheck, title: "Maintenance plan",
                                 subtitle: "Member pricing and tune-up visits") { showAddPlan = true }
            case .photo:
                return JobAddRow(id: "photo", glyph: .jobCamera, title: "Photo or video",
                                 subtitle: "Capture job-site media") {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) { openCapture(.camera(stage: nil)) } else { openPhotos() }
                }
            case .checklist:
                return JobAddRow(id: "checklist", glyph: .addChecklist, title: "Checklist",
                                 subtitle: "Start or finish this visit's checklist") { showChecklist = true }
            case .note:
                return JobAddRow(id: "note", glyph: .addNote, title: "Note",
                                 subtitle: "Log an update for the office") { openNoteTool() }
            case .contact:
                return JobAddRow(id: "contact", glyph: .addContact, title: "Contact",
                                 subtitle: "Add another person on this job") { showAddContact = true }
            }
        }
        return (offer.billing.map(row), offer.onTheJob.map(row))
    }

    private var nextStepCollects: Bool {
        if case .collect? = nextStep { return true }
        return false
    }

    private func hasAddRows(_ job: JobRecord) -> Bool {
        let rows = addRows(job)
        return !(rows.billing.isEmpty && rows.onTheJob.isEmpty)
    }

    private func sharedJobText(_ job: JobRecord) -> SharedText {
        SharedText(JobShareText.text(title: job.title, customer: store.customerName(job.customerId), scheduledFor: job.scheduledFor))
    }

    /// "Add to favorites" / "Remove from favorites", for whoever may keep this job as a favorite.
    private func favoriteMenuItem(_ job: JobRecord) -> ThorbisMenuItem? {
        guard session.can("job.view", feature: "jobs"),
              let context = ScopedRecordFavorites.currentScope(session: session, api: api),
              context.organizationID.caseInsensitiveCompare(job.organizationId) == .orderedSame else { return nil }
        let selected = favorites.isBound(to: context) && favorites.entries.contains { $0.kind == .job && $0.id == job.id.lowercased() }
        // The row does what its words say: "Add" only adds and "Remove" only removes.
        return ThorbisMenuItem(selected ? "Remove from favorites" : "Add to favorites", icon: selected ? "star.fill" : "star") {
            favorites.bind(context)
            favorites.set(.job, id: job.id, favorite: !selected)
        }
    }

    /// Paper 21K, in its order: "Save customer to contacts", "At this address" and "Measure with
    /// camera", when the loaded customer and the device allow them.
    private func deviceMenuItems(_ job: JobRecord) -> [ThorbisMenuItem] {
        var items: [ThorbisMenuItem] = []
        // Paper 21K leads with "Time and profit" (21J): the visit's drive and on-site time.
        if !inField(job) {
            items.append(ThorbisMenuItem("Job time", icon: "calendar") { showTime = true })
        }
        if customerContext(job) == contactsContext, contactsContext != nil,
           let record = customerRecord, record.id == job.customerId {
            items.append(ThorbisMenuItem("Save customer to contacts", icon: "person") {
                handoff = .contact(ContactCardDraft.make(customer: record))
            })
        }
        // On the visit, "Full job details" already opens there.
        if !inField(job) {
            // Paper 21K draws an envelope beside "At this address".
            items.append(ThorbisMenuItem("At this address", icon: "envelope") { showAtAddress = true })
        }
        if session.can("job.edit", feature: "jobs"), SiteMeasure.isSupported {
            items.append(ThorbisMenuItem("Measure with camera", icon: "camera") { openCapture(.measure) })
        }
        return items
    }

    private func menuActionItem(_ action: JobMenuAction, job: JobRecord) -> ThorbisMenuItem {
        switch action {
        case .transition(let target):
            if target == "paused", isOnSite {
                // Paper F8: on site the stop says what it is, its mark in the warning tone.
                // Paper F8: the row is amber, mark and words.
                return ThorbisMenuItem("Can't finish? Pause this job", icon: "pause.circle", tint: Theme.warning,
                                       isDisabled: busy, tintsTitle: true) { runTransition(target) }
            }
            // Paper 21K: Pause job shares the second card with Cancel job (`moreMenuItems`).
            return ThorbisMenuItem(transitionTitle(target), icon: transitionSymbol(target), isDisabled: busy,
                                   role: ["canceled", "cancelled"].contains(target) ? .destructive : nil) { runTransition(target) }
        case .schedule:
            return ThorbisMenuItem(job.scheduledFor == nil ? "Schedule" : "Reschedule", icon: "calendar") { showSchedule = true }
        case .addToCalendar:
            return ThorbisMenuItem("Add to Calendar", icon: "calendar.badge.plus") {
                handoff = JobCalendarDraft.make(job: job, customerName: store.customers.first { $0.id == job.customerId }?.name, locations: customerLocations).map(DeviceHandoff.calendar)
            }
        case .email:
            return ThorbisMenuItem("Email customer", icon: "envelope") { if let mail = customerEmail(job) { inboxEmail(mail, context: "job:\(job.id)") } }
        case .assign:
            return ThorbisMenuItem(job.assignedToUserId == nil ? "Assign technician" : "Reassign technician", icon: "person.crop.circle.badge.plus") { showAssign = true }
        case .editDetails:
            return ThorbisMenuItem("Edit job", icon: "pencil", subtitle: "Title, description and address") { showEditJob = true }
        case .billWithoutEstimate:
            return ThorbisMenuItem("Create invoice", icon: "doc.plaintext", subtitle: "Bill without an estimate", isDisabled: creatingInvoice) { run(.createInvoice) }
        case .deposit:
            return ThorbisMenuItem("Request a deposit", icon: "banknote", subtitle: "Bill part up front") { showDeposit = true }
        case .wrapUp:
            return ThorbisMenuItem("Wrap up", icon: "checkmark.seal", subtitle: "Closeout checklist") { showWrapUp = true }
        case .followUps:
            return ThorbisMenuItem("Follow-ups", icon: "list.bullet") { showFollowUps = true }
        case .customerView:
            return ThorbisMenuItem("Customer view", icon: "person.crop.rectangle", isDisabled: !canOpenCustomerView) { openCustomerView(.home) }
        case .copyID:
            return ThorbisMenuItem("Copy job ID", icon: "doc.on.doc") { UIPasteboard.general.string = job.id }
        case .runningLate:
            return ThorbisMenuItem("Running late", icon: "clock.badge.exclamationmark", subtitle: "Text the customer a new time") { showRunningLate = true }
        case .cantStart:
            return ThorbisMenuItem("Can't start", icon: "hand.raised", subtitle: "Tell the office why") { showCantStart = true }
        }
    }

    /// The job's name: its street when the job records a site, else its title (BYR-1593). Never the
    /// customer's address: the Lock Screen card, Wrap up, "You're here" and the short header have
    /// no line for its caveat.
    private func street(_ job: JobRecord) -> String? {
        JobPropertyHistory.street(job: job, locations: customerLocations)
    }

    /// The street on the header's second line: the job's own site; without one (BYR-1593), the
    /// customer's only address on file, said with its caveat (`streetCaveat`) on the line under it.
    private func headerStreet(_ job: JobRecord) -> String? {
        street(job) ?? fallbackAddress(job)?.street
    }

    /// For a job with no site of its own: the customer's only address on file, from the locations
    /// and the account this screen already read for this customer (nothing while either is unread).
    private func fallbackAddress(_ job: JobRecord) -> JobFallbackAddress? {
        guard job.locationId == nil, let context = customerContext(job), locationsContext == context else { return nil }
        let account = contactsContext == context ? customerRecord : nil
        let address = account.flatMap { $0.id == job.customerId && $0.organizationId == job.organizationId ? $0.address : nil }
        return JobFallbackAddress.make(locationID: job.locationId, customerID: job.customerId, organizationID: job.organizationId,
                                       locations: customerLocations, customerAddress: address)
    }

    /// Said under the header's street when it is the customer's address, not the job's own site.
    private func streetCaveat(_ job: JobRecord) -> String? {
        fallbackAddress(job)?.street == nil ? nil : JobFallbackAddress.caveat
    }

    private func displayTitle(_ job: JobRecord) -> String { street(job) ?? job.title }

    /// Which access facts the job's own site has on record, for the Lock Screen card. Labels
    /// only ("Gate code · Dog on site"); the codes stay in the app.
    private func liveActivityAccess(_ job: JobRecord) -> String? {
        guard job.locationId != nil else { return nil }
        return JobPropertyHistory.accessPlace(job: job, locations: customerLocations).flatMap(JobServiceAddressesSection.accessSummary)
    }

    /// The status the screen shows: a queued offline step counts.
    private func shownStatus(_ job: JobRecord) -> String { outbox.pendingStatus(for: job.id) ?? job.status }

    /// OnSite.dc.html: once arrived (or working), the job screen is the technician's toolkit.
    private var isOnSite: Bool {
        guard let job else { return false }
        return ["arrived", "in_progress"].contains(shownStatus(job))
    }

    @ViewBuilder
    private func header(_ job: JobRecord, compact: Bool = false) -> some View {
        if compact { compactHeader(job) } else { fullHeader(job) }
    }

    /// Money and Activity only need to say which job this is: the street (or title) and its status.
    private func compactHeader(_ job: JobRecord) -> some View {
        // At accessibility sizes the status goes under the street so the street never breaks mid-word.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                  : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            Text(displayTitle(job))
                .font(Theme.font(20, weight: .medium))
                .tracking(-0.3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            statusWord(job)
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
    }

    /// Status as its glyph and word on a tinted chip; changing it lives on Overview and in •••.
    private func statusWord(_ job: JobRecord) -> some View {
        let queued = outbox.pendingStatus(for: job.id)
        return TimelineView(.everyMinute) { context in
            statusChipLabel(job, queued: queued, now: context.date, showsMenu: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Job status, \((queued ?? job.status).statusLabel)")
    }

    /// Paper 21L Job details: the problem as the 34 Bold title, "JOB-002214 · customer · street" under
    /// it in 15 muted, then the property chips (status, which opens the status popover; when; who;
    /// the estimate). The map strip moved onto Overview and Call, Text and Directions into the bar.
    /// Rescheduling and assigning live in the ••• menu.
    private func fullHeader(_ job: JobRecord, showsSteps: Bool = true) -> some View {
        // Paper F2 to F4: on the visit the bar carries the title (`toolbarActions`), so the page
        // starts at the steps.
        let barTitle = showsBarTitle(job)
        let subtitle = subtitleParts(job)
        // The customer's only address on file stands in for a job with no site; its own line says so.
        let caveat = subtitle.isEmpty ? nil : streetCaveat(job)
        return VStack(alignment: .leading, spacing: 0) {
            // Paper F2 to F4: out on the visit, the five steps lead the screen (Overview only;
            // Paper 23, 24 and 21B draw Money and Activity without them).
            if showsSteps, let step = fieldStep(job) {
                let canToggleStage = onSiteWrapsUp && !fieldPaid
                JobFieldSteps(current: step, allDone: step == 4,
                              selectableSteps: canToggleStage ? [2, 3] : [],
                              onSelectStep: canToggleStage ? { target in
                                  withMotion(.snappy) { wrapUpStageOpen = (target == 3) }
                              } : nil)
                    .padding(.horizontal, 16 - Theme.gutter)
                    .padding(.bottom, barTitle ? 0 : 16)
            }
            if !barTitle {
                // The shared record header: "JOB-002214 · Home  [Dispatched]", the problem, then when
                // and where on one line. The badge opens the status sheet; a long press on the
                // number copies the full ID (also in •••).
                RecordHeader(reference: headerLines(eyebrowParts(job).joined(separator: " \u{00B7} ")),
                             referenceSpoken: eyebrowParts(job).joined(separator: ", "),
                             referenceIdentifier: "job-number",
                             title: job.title.isEmpty ? displayTitle(job) : job.title,
                             titleIdentifier: "job-title",
                             subtitle: subtitle.isEmpty ? nil : headerLines(subtitle.joined(separator: " \u{00B7} ")) + (caveat.map { "\n\($0)" } ?? ""),
                             subtitleSpoken: (subtitle + (caveat.map { [$0] } ?? [])).joined(separator: ", "),
                             subtitleIdentifier: "job-subtitle") {
                    statusControl(job)
                }
                .padding(.horizontal, -Theme.gutter).padding(.top, -14)
                .contextMenu { Button("Copy job ID", systemImage: "doc.on.doc") { UIPasteboard.general.string = job.id } }
                // The customer, the estimates and the invoice: one tap away, always here.
                RelatedRow(links: relatedLinks(job))
                    .padding(.horizontal, -Theme.gutter).padding(.top, 8)
            }
            // What to know before touching anything leads Overview's cards (`fieldLead`).
        }
        .padding(.horizontal, Theme.gutter)
        // Paper F2: the steps sit 16 under the bar's title; Paper 21: the eyebrow 14 under the bar.
        .padding(.top, barTitle ? 8 : 14)
        // Paper 21: the sections sit 16 under the chips. Field mode: the cards 14 under the steps.
        .padding(.bottom, 14)
    }

    /// Paper 21's eyebrow: "JOB-002214 · Marlowe residence" (the job's number, then its place's name
    /// when the place on file has one of its own).
    private func eyebrowParts(_ job: JobRecord) -> [String] {
        var parts = [jobNumber(job)]
        if let locationID = job.locationId, let place = customerLocations.first(where: { $0.id == locationID && $0.kind != "billing" }) {
            let label = place.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty, label != street(job), label != place.address { parts.append(label) }
        }
        return parts
    }

    /// "Today · 10:30 AM · 4127 Birchwood Lane": when and where. Who it is for is the first
    /// pill of the related row under the header, which opens them.
    private func subtitleParts(_ job: JobRecord) -> [String] {
        var parts: [String] = []
        if let when = whenText(job) { parts.append(when.replacingOccurrences(of: " \u{00B7} ", with: ", ")) }
        if let street = headerStreet(job), street != job.title { parts.append(street) }
        return parts
    }

    /// The records this job belongs with, in the order every record page uses: the customer, then
    /// the estimates, then the invoice. One estimate or invoice opens itself; several open Money.
    private func relatedLinks(_ job: JobRecord) -> [RelatedLink] {
        var links: [RelatedLink] = []
        let name = store.customerName(job.customerId)
        if let customer = linkedCustomer(job) {
            links.append(RelatedLink(id: "job-customer-link", title: customer.name, hint: "Opens the customer's profile") { openedCustomer = customer })
        } else if name != "Customer" {
            // No door without customer access; the name still says who the job is for.
            links.append(RelatedLink(id: "job-customer-name", title: name, hint: "", action: nil))
        }
        if session.can("estimate.view", feature: "estimates"), estimatesLoaded, !jobEstimates.isEmpty {
            if jobEstimates.count == 1, let estimate = jobEstimates.first, estimateRead?.freshIDs.contains(estimate.id) == true {
                links.append(RelatedLink(id: "job-related-estimates", title: "Estimate",
                                         detail: DocumentStatus(estimateStatus: estimate.status).word, hint: "Opens the estimate") {
                    openEstimate = OpenedEstimate(id: estimate.id, present: false)
                })
            } else {
                links.append(RelatedLink(id: "job-related-estimates", title: "Estimates", detail: "\(jobEstimates.count)",
                                         hint: "Opens this job's estimates") { selectJobSection("Money") })
            }
        }
        let bills = invoices.filter { $0.status != "void" }
        if session.can("invoice.view", feature: "invoicing"), invoicesLoaded, !invoicesFailed, !bills.isEmpty {
            let current = overviewInvoicesAuthority?.isCurrent(api: api, session: session) == true
            if bills.count == 1, let invoice = bills.first, current, invoiceRead?.freshIDs.contains(invoice.id) == true {
                let due = TechJobFlow.due(invoice)
                let detail = invoice.status == "draft" ? "Draft"
                    : due.map { $0 > 0 ? "\(money($0, currency: invoice.currency)) due" : "Paid" } ?? DocumentStatus(invoice: invoice).word
                links.append(RelatedLink(id: "job-related-invoice", title: "Invoice", detail: detail, hint: "Opens the invoice") {
                    openOverviewInvoice(invoice, job: job)
                })
            } else {
                links.append(RelatedLink(id: "job-related-invoice", title: "Invoices", detail: "\(bills.count)",
                                         hint: "Opens this job's invoices") { selectJobSection("Money") })
            }
        }
        return links
    }

    private func whenText(_ job: JobRecord) -> String? {
        if let scheduled = JobFiltering.date(job.scheduledFor) {
            return Calendar.current.isDateInToday(scheduled) ? "Today \u{00B7} \(scheduled.tradeTime)" : scheduled.visitLabel()
        }
        return job.status != "completed" && job.status != "canceled" ? "Not scheduled" : nil
    }

    /// The job's own place, when its service location is on file with a position.
    private func jobCoordinates(_ job: JobRecord) -> FieldCoordinates? {
        guard let locationID = job.locationId else { return nil }
        return customerLocations.first { $0.id == locationID && $0.kind != "billing" }?.coordinates
    }

    /// At accessibility sizes each " · " part gets its own line, so a "·" never ends a wrapped line.
    private func headerLines(_ text: String) -> String {
        typeSize.isAccessibilitySize ? text.replacingOccurrences(of: " \u{00B7} ", with: "\n") : text
    }

    /// The access facts for the job's place, from the loaded locations or, offline, the copy saved on this phone.
    private func accessBanner(_ job: JobRecord) -> JobAccessBanner? {
        if let place = JobPropertyHistory.accessPlace(job: job, locations: customerLocations) {
            let facts = JobPropertyHistory.facts(place)
            guard !facts.isEmpty else { return nil }
            return JobAccessBanner(facts: facts, caveat: job.locationId == nil ? "From the customer's only address on file, \(place.label.isEmpty ? place.address : place.label)." : nil)
        }
        guard customerLocations.isEmpty, let saved = JobDetailCache.history(job.id)?.history,
              saved.jobId == job.id, saved.organizationId == job.organizationId, !saved.facts.isEmpty else { return nil }
        return JobAccessBanner(facts: saved.facts, caveat: saved.scope == .customer ? "From the customer's only address on file." : nil)
    }

    private var customerAuthorityToken: String {
        let allowed = session.can("customer.view", feature: "core_crm")
        return "\(session.generation.uuidString)|\(session.authorityRevision.uuidString)|\(session.policyVersion.map(String.init) ?? "unavailable")|\(allowed)"
    }

    /// The job's customer as a navigable record: from the list when it's there, else from the
    /// account this screen read for the job, so a job opened from a link still reaches its customer.
    private func linkedCustomer(_ job: JobRecord) -> Customer? {
        guard session.can("customer.view", feature: "core_crm") else { return nil }
        if let listed = store.customers.first(where: { $0.id == job.customerId }) { return listed }
        guard customerContext(job) == contactsContext, let record = customerRecord,
              record.id == job.customerId, record.organizationId == job.organizationId else { return nil }
        return Customer(id: record.id, name: record.name, archived: record.archived, createdAt: record.createdAt)
    }

    private func customerContext(_ job: JobRecord) -> String? {
        guard let organizationID = session.activeOrganization?.id, let policyVersion = session.policyVersion,
              organizationID == job.organizationId,
              session.can("customer.view", feature: "core_crm") else { return nil }
        return JobLocationPolicy.context(generation: session.generation, authorityRevision: session.authorityRevision, policyVersion: policyVersion, canView: true,
                                         organizationID: organizationID, customerID: job.customerId)
    }

    private var customerLocations: [ServiceLocationRecord] {
        guard let job, let context = customerContext(job), locationsContext == context else { return [] }
        return JobLocationPolicy.accountLocations(locations, customerID: job.customerId, organizationID: job.organizationId)
    }

    /// A missing or partial read cannot prove that the job has no paperwork. Keep the sheet
    /// connected to the same authorized reads as the job, even if it opened before they finished.
    private func editAddresses(for editing: JobRecord) -> EditJob.Addresses {
        guard let job, job.id == editing.id, job.customerId == editing.customerId,
              job.organizationId == editing.organizationId, let context = customerContext(job) else {
            return .init(locations: [], lock: EditJob.cannotCheck)
        }
        let canRead = session.can("estimate.view", feature: "estimates") && session.can("invoice.view", feature: "invoicing")
        let offers = estimateRead
        let bills = invoiceRead.flatMap { read in
            read.scope == scope(for: job) && documentGeneration == session.generation &&
                overviewInvoicesAuthority?.isCurrent(api: api, session: session) == true ? read : nil
        }
        func hasPaper<T>(_ read: JobDocumentRead<T>?) -> Bool? {
            guard let read else { return nil }
            if !read.records.isEmpty || !read.unavailableIDs.isEmpty { return true }
            return read.isComplete ? false : nil
        }
        let failed = locationsFailed || documents.estimatePageError != nil ||
            offers?.issue != nil || bills?.issue != nil || (offers?.isComplete == false && !documents.loadingEstimatePage)
        let lock = EditJob.addressLock(estimateID: job.estimateId, hasEstimates: hasPaper(offers),
                                       hasInvoices: hasPaper(bills), isOffline: session.isOffline,
                                       locationsReady: locationsContext == context, permitted: canRead, failed: failed)
        return .init(locations: customerLocations, lock: lock, currentID: job.locationId)
    }

    private func retryEditAddresses(for editing: JobRecord) async {
        guard let job, job.id == editing.id, job.customerId == editing.customerId,
              job.organizationId == editing.organizationId, customerContext(job) != nil else { return }
        async let places: Void = loadLocations(job)
        async let offers: Void = loadJobEstimates(job)
        async let bills: Void = loadInvoices()
        _ = await (places, offers, bills)
    }

    /// Paper 21's bar: Call, Text and Directions as card circles, 8 apart, after the commit.
    /// An assigned site must match. If it is missing, ask before opening another address.
    private func reachCircles(_ job: JobRecord) -> some View {
        let phone = customerContext(job) == contactsContext ? customerPhone : nil
        let reach = JobReach(phone: phone, email: nil)
        return HStack(spacing: 8) {
            Button { if let call = reach.call { openURL(call) } } label: {
                barCircle("phone", enabled: reach.call != nil)
            }
            .buttonStyle(PressStyle())
            .disabled(reach.call == nil)
            .accessibilityLabel("Call \(store.customerName(job.customerId))")
            .accessibilityIdentifier("job-call")
            Button { if let text = reach.text { inboxText(text, name: store.customerName(job.customerId), openURL: openURL) } } label: {
                barCircle("message", enabled: reach.text != nil)
            }
            .buttonStyle(PressStyle())
            .disabled(reach.text == nil)
            .accessibilityLabel("Text \(store.customerName(job.customerId))")
            .accessibilityIdentifier("job-text")
            directionsCircle
        }
    }

    @ViewBuilder
    private var directionsCircle: some View {
        if directionsDestination == .unavailable {
            barCircle("location", enabled: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Directions, no service address available")
                .accessibilityIdentifier("job-directions")
        } else {
            jobDirections("Directions", id: "job-directions") { barCircle("location") }
        }
    }

    private var directionsDestination: JobLocationPolicy.Destination {
        guard let job else { return .unavailable }
        return JobLocationPolicy.destination(for: job.locationId, in: customerLocations, fallback: fallbackAddress(job))
    }

    /// Both the bottom circle and field mode use the job's site. Recheck a menu choice
    /// against the current list in case the address or the open job changed while it was up.
    @ViewBuilder
    private func jobDirections<Label: View>(_ title: String, id: String, @ViewBuilder label: @escaping () -> Label) -> some View {
        switch directionsDestination {
        case .direct(let url, let fromAccount):
            Button {
                guard directionsDestination == .direct(url, fromAccount: fromAccount) else { return }
                openURL(url)
            } label: { label() }
            .buttonStyle(PressStyle())
            .accessibilityLabel(title)
            .accessibilityValue(fromAccount ? JobFallbackAddress.caveat : "")
            .accessibilityHint("Opens driving directions in Maps")
            .accessibilityIdentifier(id)
        case .choose(let places, let missingSite):
            ThorbisMenu(items: places.map { place in
                ThorbisMenuItem(place.label, icon: "mappin.and.ellipse", subtitle: "Service · \(place.address)") {
                    if let url = directionsDestination.chosen(place) { openURL(url) }
                }
            }, title: missingSite ? "Job site unavailable. Choose an address." : "Directions to",
                         accessibilityLabel: title, label: label)
            .accessibilityHint(missingSite ? "Job site unavailable. Choose an address." : "Choose a customer location")
            .accessibilityIdentifier(id)
        case .unavailable:
            EmptyView()
        }
    }

    /// Screenshot-only (`--paper-preview-screen job-more`): Paper 21K opens over the job.
    private static var previewOpensMoreMenu: Bool {
        #if DEBUG
        PaperPreview.enabled && PaperPreview.screen == "job-more"
        #else
        false
        #endif
    }

    /// Screenshot-only (`--paper-preview-status-menu`): the status popover opens on its chip.
    private static var previewOpensStatusMenu: Bool {
        #if DEBUG
        PaperPreview.enabled && ProcessInfo.processInfo.arguments.contains("--paper-preview-status-menu")
        #else
        false
        #endif
    }

    /// The status chip (glyph and word) opens the status menu when there is a move to make.
    @ViewBuilder
    private func statusControl(_ job: JobRecord) -> some View {
        let transitions = availableTransitions(job)
        if transitions.isEmpty {
            statusChip(job, showsMenu: false)
        } else {
            // Glyph-led (phase 4): each move shows the status it leads to; the title says where the
            // job is now. Only the server's allowed moves are listed.
            // v2: a popover from the chip. The current status leads, checked; then the server's
            // allowed moves, each led by the mark of where it takes the job.
            // v2: every move the server allows, grouped by space: forward moves under the current
            // status, then the moves that stop or step back (Pause job, Move back to scheduled).
            // Paper 21T: the first card is the job's steps by name ("Driving", "Arrived", "Working"),
            // the current one with what is known about it and when it began, the next one marked
            // "Next". The second card holds Pause job, the step back and Cancel job.
            JobStatusMenu(groups: statusMenuGroups(job, transitions: transitions),
                          title: "Job status", accessibilityLabel: "Job status, \(shownStatus(job).statusLabel). Change status",
                          opensOnAppear: Self.previewOpensStatusMenu,
                          subtitle: "\(jobNumber(job)) \u{00B7} \(menuTitle(job))",
                          doneSteps: statusDoneSteps(job)) {
                statusChip(job, showsMenu: true)
            }
        }
    }

    /// Paper 21T's finished steps: each visit step before the current one, with the time the job's
    /// own record holds for it. A step with no time on record is left out, never guessed; a step
    /// still waiting to sync has no finished steps to show yet.
    private func statusDoneSteps(_ job: JobRecord) -> [JobStatusDoneStep] {
        guard outbox.pendingStatus(for: job.id) == nil else { return [] }
        let order = ["dispatched", "en_route", "arrived", "in_progress"]
        guard let at = order.firstIndex(of: job.status) else { return [] }
        var done: [JobStatusDoneStep] = []
        for status in order.prefix(at) {
            let stamp: String?
            switch status {
            case "dispatched": stamp = job.dispatchedAt
            case "en_route": stamp = job.enRouteAt
            case "arrived": stamp = job.arrivedAt
            default: stamp = nil
            }
            guard let date = JobFiltering.date(stamp) else { continue }
            done.append(JobStatusDoneStep(id: status, title: statusStepTitle(status),
                                          time: date.formatted(date: .omitted, time: .shortened)))
        }
        return done
    }

    /// Paper 21T's two cards: the steps (where the job is, then each move forward), and the moves
    /// that stop or step back (Pause job, Move back to scheduled, Cancel job).
    private func statusMenuGroups(_ job: JobRecord, transitions: [String]) -> [[ThorbisMenuItem]] {
        let current = shownStatus(job)
        let backward: Set<String> = ["paused", "scheduled"]
        let forward = transitions.filter { !backward.contains($0) }
        var steps: [ThorbisMenuItem] = [
            ThorbisMenuItem(statusStepTitle(current), subtitle: statusStepNote(job, status: current),
                            status: StatusTone(jobStatus: current, hasTime: job.scheduledFor != nil),
                            isSelected: true, detail: statusStepTime(job, status: current), action: {})
        ]
        for target in forward {
            let detail: String? = target == forward.first ? "Next" : nil
            steps.append(ThorbisMenuItem(statusStepTitle(target), status: StatusTone(jobStatus: target), detail: detail,
                                         action: { runTransition(target) }))
        }
        var stops: [ThorbisMenuItem] = []
        for target in transitions where backward.contains(target) {
            if target == "paused" {
                stops.append(ThorbisMenuItem("Pause job", icon: "pause", subtitle: "Waiting on a part or the customer",
                                             action: { runTransition(target) }))
            } else {
                stops.append(ThorbisMenuItem(transitionTitle(target), status: StatusTone(jobStatus: target),
                                             action: { runTransition(target) }))
            }
        }
        if let cancel = cancelMenuItem(job, icon: "nosign") { stops.append(cancel) }
        return [steps, stops]
    }

    /// Paper 21T names a step by where the job is, not by the tap that gets it there.
    private func statusStepTitle(_ status: String) -> String {
        switch status {
        case "en_route": return "Driving"
        case "arrived": return "Arrived"
        case "in_progress": return "Working"
        default: return status.statusLabel
        }
    }

    /// Paper 21T "Current · 0:42 on site": how long on site, once the arrival is on the server.
    private func statusStepNote(_ job: JobRecord, status: String) -> String? {
        guard outbox.pendingStatus(for: job.id) == nil, ["arrived", "in_progress"].contains(status),
              let arrived = JobFiltering.date(job.arrivedAt) else { return nil }
        return JobOnSiteClock.line(arrived: arrived, now: Date())
    }

    /// Paper 21T's trailing time: when the current step began, from the job's own record.
    private func statusStepTime(_ job: JobRecord, status: String) -> String? {
        guard outbox.pendingStatus(for: job.id) == nil else { return nil }
        let stamp: String?
        switch status {
        case "dispatched": stamp = job.dispatchedAt
        case "en_route": stamp = job.enRouteAt
        case "arrived": stamp = job.arrivedAt
        case "in_progress": stamp = job.startedAt
        case "paused": stamp = job.pausedAt
        default: stamp = nil
        }
        guard let date = JobFiltering.date(stamp) else { return nil }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// "On site 42 min" while there, live each minute from the arrival tap; otherwise the status word.
    private func statusChip(_ job: JobRecord, showsMenu: Bool) -> some View {
        let queued = outbox.pendingStatus(for: job.id)
        return TimelineView(.everyMinute) { context in
            statusChipLabel(job, queued: queued, now: context.date, showsMenu: showsMenu)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Job status, \(statusWordText(job, queued: queued, now: .now))")
        .accessibilityIdentifier("job-status")
    }

    /// The chip itself, never a button: inside the status menu the menu is the button.
    private func statusChipLabel(_ job: JobRecord, queued: String?, now: Date, showsMenu: Bool) -> some View {
        let tone = StatusTone(jobStatus: queued ?? job.status, hasTime: JobFiltering.date(job.scheduledFor) != nil || job.status != "scheduled")
        // Paper 21: the status chip is tinted with its status (the word in the status's text colour)
        // and leads with the status mark; a chevron when it opens the status popover.
        // The one status badge every record header carries; a chevron when it opens the status sheet.
        // Its tap target reaches 44 without making the number's line taller.
        return RecordStatusBadge(word: statusWordText(job, queued: queued, now: now), tone: tone, opensMenu: showsMenu)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
    }

    private func statusWordText(_ job: JobRecord, queued: String?, now: Date) -> String {
        if let queued {
            return ["arrived", "in_progress"].contains(queued) ? "On site · waiting to sync" : "\(queued.statusLabel) · waiting to sync"
        }
        if let step = JobFieldSteps.step(for: job.status) { return JobFieldSteps.titles[step] }
        return job.status.statusLabel
    }

    /// The names this phone knows: the signed-in person's, the roster's (for someone who may
    /// assign) and those the job's notes carry.
    private var people: TeamNames {
        var known = teamNames
        for note in notes {
            if known[note.authorUserId] == nil, let name = note.authorName { known[note.authorUserId] = name }
        }
        return TeamNames(me: session.user?.id, myName: session.user?.name, known: known)
    }

    /// Who has the job, "Assigned" when someone has it but this phone was not told their name, and
    /// "Unassigned" only when nobody does.
    private func assigneeWords(for job: JobRecord) -> String {
        guard let assignedID = job.assignedToUserId else { return "Unassigned" }
        return people.name(assignedID) ?? "Assigned"
    }

    private var invoiceBalanceCents: Int? {
        guard let job, let expectedScope = scope(for: job), let read = invoiceRead,
              read.scope == expectedScope, read.isComplete, read.unavailableIDs.isEmpty,
              documentGeneration == session.generation,
              overviewInvoicesAuthority?.isCurrent(api: api, session: session) == true,
              read.records.allSatisfy({ expectedScope.contains($0) && read.freshIDs.contains($0.id) }) else { return nil }
        let issued = read.records.filter { $0.status == "issued" }
        guard !issued.isEmpty, issued.allSatisfy({ $0.currency == "USD" && $0.amountPaid >= 0 }) else { return nil }
        var balanceTotal = 0
        for invoice in issued {
            var invoiceTotal = 0
            for line in invoice.lines {
                guard line.quantity >= 0, line.unitPrice.amount >= 0,
                      line.unitPrice.currency == invoice.currency else { return nil }
                let (lineTotal, lineOverflow) = line.quantity.multipliedReportingOverflow(by: line.unitPrice.amount)
                let (nextTotal, sumOverflow) = invoiceTotal.addingReportingOverflow(lineTotal)
                guard !lineOverflow, !sumOverflow else { return nil }
                invoiceTotal = nextTotal
            }
            let (due, dueOverflow) = invoiceTotal.subtractingReportingOverflow(invoice.amountPaid)
            guard !dueOverflow, due >= 0 else { return nil }
            let (nextBalance, balanceOverflow) = balanceTotal.addingReportingOverflow(due)
            guard !balanceOverflow else { return nil }
            balanceTotal = nextBalance
        }
        return balanceTotal
    }

    /// The words on each section: "On site" once arrived, what's owed on Money, how much on Activity.
    private func sectionLabel(_ tab: String, job: JobRecord) -> String {
        switch tab {
        // Paper 21, 23, 21B: the sections are their words alone (amounts and counts are spoken).
        case "Overview": return "Overview"
        case "Money": return "Money"
        case "Photos": return "Photos"
        default: return "Activity"
        }
    }

    private func spokenSectionLabel(_ tab: String, job: JobRecord) -> String {
        switch tab {
        case "Money":
            guard let balance = invoiceBalanceCents, balance > 0 else { return "Money" }
            return "Money, \(money(balance, currency: "USD"))\u{00A0}due"
        case "Activity":
            let count = activityCount(job)
            return count > 0 ? "Activity, \(count) \(count == 1 ? "entry" : "entries")" : "Activity"
        default: return sectionLabel(tab, job: job)
        }
    }

    /// Photos are Activity's own filter (Paper 21A), so the section shown is always the one chosen.
    private var shownJobSection: String { selectedTab }

    private func selectJobSection(_ section: String) {
        // Coming back to Activity from another section opens its timeline, not the photo grid the
        // camera left behind; the Photos chip is one tap away.
        if section == "Activity", selectedTab != "Activity", activityFilter == "Photos" {
            activityFilter = activityFilterBeforePhotos
        }
        withMotion(.snappy) { selectedTab = section }
    }

    /// Job sections as Linear text tabs; a menu at accessibility sizes.
    private func tabBar(_ job: JobRecord) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                ThorbisMenu(items: tabs.map { tab in
                    ThorbisMenuItem(sectionLabel(tab, job: job), isSelected: tab == shownJobSection) { selectJobSection(tab) }
                }, title: "Job sections", accessibilityLabel: "Job sections, \(spokenSectionLabel(shownJobSection, job: job))") {
                    HStack(spacing: 12) {
                        Text(sectionLabel(shownJobSection, job: job)).font(Theme.font(15, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Theme.foreground)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                }
                .padding(.horizontal, Theme.gutter)
                .accessibilityHint("Choose a job section")
                .accessibilityIdentifier("job-section-chooser")
            } else {
                JobSectionControl(options: tabs.map { ($0, sectionLabel($0, job: job), spokenSectionLabel($0, job: job)) },
                                  selection: Binding(get: { shownJobSection }, set: { selectJobSection($0) }))
                    // Paper: the segmented track runs 16 in from the screen's edges.
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    /// Paper 21, 21B: Overview and Activity share the job's bar (the next step, then the circles);
    /// Money's bar is the money's own next step.
    @ViewBuilder private var primaryAction: some View {
        VStack(spacing: 8) {
            if let job, arrivalWatcher.isNear, watchesArrival(job) {
                ArrivalNudgeBanner(busy: busy, arrive: { Task { await arriveFromNudge() } }, dismiss: { dismissArrivalNudge(job) })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            overviewBar
        }
        .background { arrivalWatchHost }
    }

    /// On the way, in the foreground, with a place to measure to and Location already allowed.
    private func watchesArrival(_ job: JobRecord) -> Bool {
        ArrivalNudge.watches(status: shownStatus(job), appActive: scenePhase == .active,
                             canArrive: availableTransitions(job).contains("arrived"),
                             hasPendingStatus: outbox.pendingStatus(for: job.id) != nil,
                             place: jobCoordinates(job), locationAllowed: arrivalLocationAllowed,
                             dismissed: arrivalNudgeDismissed || arrivalDismissedBefore(job))
    }

    private func arrivalDismissedBefore(_ job: JobRecord) -> Bool {
        #if DEBUG
        if PaperPreview.enabled { return false }
        #endif
        return ArrivalNudgeDismissals().contains(job.id)
    }

    private var arrivalLocationAllowed: Bool {
        #if DEBUG
        if PaperPreview.enabled { return true }
        #endif
        return ArrivalNudge.locationAllowed(CLLocationManager().authorizationStatus)
    }

    /// The phone's place is read only while `watchesArrival` holds; leaving it cancels the read.
    @ViewBuilder private var arrivalWatchHost: some View {
        let place = job.flatMap { watchesArrival($0) ? ArrivalNudge.validCoordinates(jobCoordinates($0)) : nil }
        Color.clear
            .task(id: place.map { "\(jobId)|\($0.latitude)|\($0.longitude)" } ?? "") {
                guard let place else { arrivalWatcher.reset(); return }
                await arrivalWatcher.watch(place: place)
            }
    }

    /// The nudge's one tap: the same arrived step the bar commits, marked as found by location.
    private func arriveFromNudge() async {
        guard let job, watchesArrival(job), !busy else { return }
        await progress(.arrived(method: .geofence))
    }

    private func dismissArrivalNudge(_ job: JobRecord) {
        var keeps = true
        #if DEBUG
        // The design preview never writes to the phone's settings.
        if PaperPreview.enabled { keeps = false }
        #endif
        if keeps { ArrivalNudgeDismissals().dismiss(job.id) }
        withMotion(.snappy) { arrivalNudgeDismissed = true }
    }

    /// On site with the work started, the bar is the wrap-up: a status step (Start work, Resume)
    /// still leads while there is one.
    private var onSiteWrapsUp: Bool {
        guard isOnSite, let step = nextStep else { return false }
        if case .transition = step { return false }
        return true
    }

    /// Paper 21's bar, floating on the canvas: the one brand commit for the next step, then the camera,
    /// Call, Text and Directions as card circles. At accessibility sizes the circles sit on their own
    /// row above the commit. The note circle sits with the header's chips.
    @ViewBuilder private var overviewBar: some View {
        if let job {
            let step = nextStep
            // Paper 21: the commit, then Call, Text and Directions. The camera is Activity's.
            let circles = reachCircles(job)
            // Paper F2 and F3 (driving, arrived): the bar is the moment's second action over one
            // full-width 60pt commit. Call, Text and Directions are the screen's own rows there
            // ("Call Danielle", "Open in Maps", the job menu), so the circles are left out.
            let fieldBar = inField(job) && ["dispatched", "en_route", "arrived"].contains(shownStatus(job)) && !typeSize.isAccessibilitySize
            // Paper F4 (working): the same bar, no circles. The camera is the Photo tile; Call and
            // Text are in the job menu, Directions on the Address row.
            let workingBar = inField(job) && shownStatus(job) == "in_progress" && !typeSize.isAccessibilitySize
            let paidBar = inField(job) && fieldStep(job) == 4
            VStack(spacing: 10) {
                // Collect and the estimate ride over the bar's step at every stage.
                // Overview only: Money and Activity have these on the page itself.
                if !paidBar, selectedTab == "Overview" { sideStepRow }
                // Paper F2 to F4: the moment's second action sits over the commit.
                if inField(job), !paidBar { fieldSecondary(job) }
                if paidBar {
                    fieldPaidCommit
                } else if workingBar {
                    if let step {
                        if fieldWrapsUp { workingCommitButton } else { fieldCommitButton(step) }
                    }
                } else if fieldBar {
                    if let step { fieldCommitButton(step) }
                } else if typeSize.isAccessibilitySize {
                    circles.frame(maxWidth: .infinity, alignment: .leading)
                    if let step { commitButton(step) }
                } else {
                    // When the commit's words can't fit beside the circles, the circles take their own
                    // row above it rather than the pill breaking onto two lines.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            if let step { commitButton(step) } else { Spacer(minLength: 0) }
                            circles
                        }
                        VStack(spacing: 10) {
                            circles.frame(maxWidth: .infinity, alignment: .trailing)
                            if let step { commitButton(step) }
                        }
                    }
                }
            }
            // Full width even with nothing in it, so the fade never shows as a narrow strip.
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
            // Paper: the bar floats on the canvas, which fades in behind it.
            .background(LinearGradient(stops: [.init(color: Theme.background.opacity(0), location: 0), .init(color: Theme.background, location: 0.34)],
                                       startPoint: .top, endPoint: .bottom).padding(.top, -18).ignoresSafeArea(edges: .bottom).allowsHitTesting(false))
        }
    }

    /// The money moves beside the bar's step: quiet pills, side by side (stacked at accessibility
    /// sizes). Nothing shows when there is nothing to collect, show or build.
    @ViewBuilder private var sideStepRow: some View {
        // Owner 2026-11-21: one way to add. A new estimate starts from the bar's + (and Money's +),
        // so the bar no longer floats a "New estimate" pill; Collect and Show estimate still ride here.
        let steps = sideSteps.filter { $0 != .buildEstimate }
        if !steps.isEmpty {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    Button { run(step) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: step.symbol).font(.system(size: 14, weight: .medium)).accessibilityHidden(true)
                            Text(step.sideTitle).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .paperButton(.secondary, tone: .quiet, fills: true)
                        // The bar fades in over the page; the pill keeps a solid back so rows never show through.
                        .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    }
                    .buttonStyle(PressStyle())
                    .disabled(busy || creatingInvoice || preparingEstimate)
                    .accessibilityLabel(sideStepLabel(step))
                    .accessibilityIdentifier(sideStepIdentifier(step))
                }
            }
        }
    }

    private func sideStepLabel(_ step: TechJobStep) -> String {
        switch step {
        case .buildEstimate: "New estimate"
        case .showEstimate, .presentEstimates: "Show estimate to customer"
        default: step.title()
        }
    }

    private func sideStepIdentifier(_ step: TechJobStep) -> String {
        switch step {
        case .collect: "job-side-collect"
        case .buildEstimate: "job-side-estimate"
        default: "job-side-show-estimate"
        }
    }

    /// Paper F2 "Open in Maps" while driving and F3 "Can't start — tell dispatch" once arrived: a
    /// quiet pill over the commit. Each only where the app can do it (an address on file; a role
    /// that may edit the job).
    @ViewBuilder private func fieldSecondary(_ job: JobRecord) -> some View {
        let status = shownStatus(job)
        if status == "en_route" || status == "dispatched" {
            openInMaps
        } else if status == "arrived", session.can("job.edit", feature: "jobs") {
            Button { showCantStart = true } label: { secondaryPill("Can't start? Tell dispatch") }
                .buttonStyle(PressStyle())
                .accessibilityHint("Tells the office why the work can't start")
                .accessibilityIdentifier("job-cant-start")
        } else if status == "in_progress", fieldWrapsUp, session.can("invoice.view", feature: "invoicing") {
            // Paper F5 "Send invoice instead": the invoice itself, to review and send.
            Button {
                if let bill = WrapUpList.billingInvoice(invoices) { reviewInvoiceID = bill.id } else { run(.createInvoice) }
            } label: { secondaryPill("Send invoice instead") }
                .buttonStyle(PressStyle())
                .disabled(busy || creatingInvoice)
                .accessibilityHint("Opens the invoice to send instead of collecting now")
                .accessibilityIdentifier("job-send-invoice")
        } else if status == "in_progress", !fieldWrapsUp, session.can("job.complete", feature: "jobs"), nextStep != .wrapUp {
            // Moves explicitly to Wrap up when the tech is ready to finish (hidden when the primary commit already says Wrap up job).
            Button { withMotion(.snappy) { wrapUpStageOpen = true } } label: { secondaryPill("Wrap up job") }
                .buttonStyle(PressStyle())
                .accessibilityHint("Moves on to Wrap up")
                .accessibilityIdentifier("job-mark-done")
        }
    }

    /// Paper F5 "Wrap up": opens only when the tech explicitly enters Wrap up (never auto-flipped
    /// away from Working just because an estimate was approved).
    private var fieldWrapsUp: Bool {
        onSiteWrapsUp && wrapUpStageOpen
    }

    /// Paper F4 "Show estimate to Danielle · $340.00": the words for a next step that hands the
    /// customer the job's estimate. The amount shows for one estimate with one set of lines, never
    /// a sum of papers the customer chooses between. Nil when the next step is something else.
    private var estimateCommitTitle: String? {
        guard let job, let step = nextStep else { return nil }
        let name = customerCallName(job)
        switch step {
        case .showEstimate(let id):
            let amount = jobEstimates.first(where: { $0.id == id }).flatMap { estimateCommitAmount($0) }
            return amount.map { "Show estimate to \(name) \u{00B7} \($0)" } ?? "Show estimate to \(name)"
        case .presentEstimates:
            let sent = jobEstimates.filter { $0.status == "sent" }
            guard sent.count == 1, let only = sent.first else { return "Show estimates to \(name)" }
            return estimateCommitAmount(only).map { "Show estimate to \(name) \u{00B7} \($0)" } ?? "Show estimate to \(name)"
        default:
            return nil
        }
    }

    private func estimateCommitAmount(_ estimate: EstimateRecord) -> String? {
        guard (estimate.options ?? []).isEmpty, let total = paperLinesTotal(estimate.lines) else { return nil }
        return money(total, currency: estimate.lines.first?.unitPrice.currency ?? "USD")
    }

    /// The working commit's words. Names the exact single step when on Wrap up or when a clear
    /// commercial action is next.
    private func workingCommitTitle(_ rows: [WrapUpRow]) -> String {
        guard let next = WrapUpList.next(rows) else { return canCompleteHere ? "Complete job" : "Wrap up job" }
        switch next.step {
        case .approval:
            return estimateCommitTitle ?? next.title
        case .payment:
            let bill = WrapUpList.billingInvoice(invoices)
            if let bill, bill.status == "issued",
               let due = TechJobFlow.due(bill), due > 0, session.can("invoice.payment.create", feature: "payments") {
                return "Collect \(money(due, currency: bill.currency))"
            }
            return bill?.status == "draft" ? "Review invoice" : "Collect payment"
        case .signature:
            return "Sign invoice"
        case .beforePhotos, .afterPhotos:
            return "Add photo"
        case .diagnosisNote:
            return "Add note"
        case .server:
            return fieldWrapsUp ? next.title : commitTitle(rows)
        }
    }

    /// Paper F4's commit: full width, 60 tall, its words at 17 Semibold with no glyph. It walks the
    /// wrap-up rows exactly as the bar's commit does (`commitButton`): the first open row, then
    /// Complete job, or the closeout screen when the server or this role can't complete yet.
    private var workingCommitButton: some View {
        let rows = wrapUpRows
        let next = WrapUpList.next(rows)
        let title = workingCommitTitle(rows)
        return Button {
            if let next { openWrapUpRow(next) } else if canCompleteHere { confirmComplete = true } else { showWrapUp = true }
        } label: {
            HStack(spacing: 10) {
                if busy || creatingInvoice { ProgressView() }
                Text(title)
                    .font(Theme.font(17, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .inkCommit(height: PaperControl.Size.field.height)
        }
        .buttonStyle(PressStyle())
        .disabled(busy || creatingInvoice)
        .accessibilityLabel(title)
        .accessibilityHint(next.map { "Opens \($0.title.lowercased())" } ?? (canCompleteHere ? "Completes the job" : "Opens the closeout checklist"))
        .accessibilityIdentifier("job-commit")
    }

    @ViewBuilder private var openInMaps: some View {
        jobDirections("Open in Maps", id: "job-open-in-maps") { secondaryPill("Open in Maps") }
    }

    /// Paper's field-mode second action: a 52pt pill on the field fill, 17 Semibold.
    /// Solid canvas backing keeps scrolling content from bleeding behind floating pills.
    private func secondaryPill(_ title: String) -> some View {
        Text(title)
            .paperButton(.commit, tone: .quiet, fills: true)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
    }

    /// One of the bar's card circles (camera, Call, Text, Directions). Paper draws three at 50pt;
    /// with the camera kept in the bar they are 44 so the commit keeps its words.
    private func barCircle(_ symbol: String, enabled: Bool = true) -> some View {
        let glyph: PaperGlyph = symbol == "phone" ? .phone : symbol == "message" ? .message : .navigate
        return PaperIcon(glyph, size: symbol == "location" ? 18 : 20, color: Theme.foreground.opacity(enabled ? 1 : 0.4))
            .frame(width: 48, height: 48)
            .background(Theme.panel, in: Circle())
            .contentShape(Circle())
    }

    /// The ink commit. On site it walks the wrap-up rows: with rows left it goes to the first one;
    /// at 0 it completes the job (one confirm), or opens the closeout screen when the server or this
    /// role can't complete yet. Otherwise it runs the next step.
    @ViewBuilder private func commitButton(_ step: TechJobStep) -> some View {
        if onSiteWrapsUp {
            let rows = wrapUpRows
            let next = WrapUpList.next(rows)
            Button {
                if let next { openWrapUpRow(next) } else if canCompleteHere { confirmComplete = true } else { showWrapUp = true }
            } label: {
                HStack(spacing: 7) {
                    if busy || creatingInvoice { ProgressView() }
                    else { PaperIcon(.jobShieldCheck, size: 18, color: Theme.onInk) }
                    commitLabel(rows).font(Theme.font(16, weight: .semibold))
                }
                .inkCommit(height: PaperControl.Size.card.height)
            }
            .buttonStyle(PressStyle())
            .disabled(busy || creatingInvoice)
            .accessibilityLabel(commitTitle(rows))
            .accessibilityHint(next.map { "Opens \($0.title.lowercased())" } ?? (canCompleteHere ? "Completes the job" : "Opens the closeout checklist"))
            .accessibilityIdentifier("job-commit")
        } else {
            Button { run(step) } label: {
                HStack(spacing: 7) {
                    if busy || creatingInvoice { ProgressView() }
                    else if step == .wrapUp { PaperIcon(.jobShieldCheck, size: 18, color: Theme.onInk) }
                    else { Image(systemName: step.symbol).font(.system(size: 15, weight: .medium)).accessibilityHidden(true) }
                    Text(step.title(resuming: job?.status == "paused")).font(Theme.font(16, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .inkCommit(height: PaperControl.Size.card.height)
            }
            .buttonStyle(PressStyle())
            .disabled(busy || creatingInvoice)
            .accessibilityIdentifier("job-next-step")
        }
    }

    /// Paper F2 "I've arrived" and F3 "Start work": the field commit, full width, 60 tall, its words
    /// at 18 Semibold with no glyph. It runs the same next step as the bar's commit.
    private func fieldCommitButton(_ step: TechJobStep) -> some View {
        let title: String = switch step {
        case .showEstimate, .presentEstimates:
            estimateCommitTitle ?? step.title(resuming: job?.status == "paused")
        default:
            step.title(resuming: job?.status == "paused")
        }
        return Button { run(step) } label: {
            HStack(spacing: 10) {
                if busy || creatingInvoice { ProgressView() }
                Text(title)
                    .font(Theme.font(17, weight: .medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .inkCommit(height: PaperControl.Size.field.height)
        }
        .buttonStyle(PressStyle())
        .disabled(busy || creatingInvoice)
        .accessibilityLabel(title)
        .accessibilityIdentifier("job-next-step")
    }

    /// "Wrap up · 3 left" on one line; when large text can't fit it, "Wrap up" over "3 left" so the
    /// second line never starts with a dot.
    @ViewBuilder private func commitLabel(_ rows: [WrapUpRow]) -> some View {
        let left = WrapUpList.left(rows)
        if left > 0 {
            ViewThatFits(in: .horizontal) {
                Text(commitTitle(rows)).lineLimit(1)
                VStack(spacing: 0) {
                    Text("Wrap up")
                    Text("\(left) left")
                }
                .multilineTextAlignment(.center)
            }
        } else {
            Text(commitTitle(rows))
        }
    }

    /// "Wrap up · 3 left" while rows are open; "Complete job" once the server will take it.
    private func commitTitle(_ rows: [WrapUpRow]) -> String {
        let left = WrapUpList.left(rows)
        // Paper 21: the bar's commit is "Wrap up job"; what is left shows in field mode's Wrap up.
        if left > 0 { return inFieldNow ? "Wrap up · \(left) left" : "Wrap up job" }
        return canCompleteHere ? "Complete job" : "Wrap up job"
    }

    private var inFieldNow: Bool { job.map { inField($0) } ?? false }

    /// Completing straight from the bar: the server says it's completable, allows the move and
    /// this role may make it. Otherwise the closeout screen explains what's holding it.
    private var canCompleteHere: Bool {
        guard let job, let closeout, closeout.completable, session.can("job.complete", feature: "jobs"),
              outbox.pendingStatus(for: job.id) == nil else { return false }
        return job.allowedTransitions?.contains("completed") == true
    }

    private func completeHere() async {
        busy = true
        defer { busy = false }
        do {
            let updated = try await api.completeFieldJob(jobId, request: .init())
            detailRecord.confirmed = updated
            committed += 1
            closeout = nil
            await store.refresh(api)
            await load()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    /// The reopen confirm, the "add to invoice" confirm and the watchers behind them, each on its
    /// own clear host: kept off the body's modifier chain, which is at the type checker's limit.
    @ViewBuilder private var revisionFlowHosts: some View {
        Color.clear
            .sheet(isPresented: $showEditJob, onDismiss: { Task { await load() } }) { SheetSurface {
                if let job {
                    EditJobSheet(job: job, addresses: Binding(get: { editAddresses(for: job) }, set: { _ in }),
                                 retryReads: { await retryEditAddresses(for: job) }) { updated in detailRecord.confirmed = updated }
                }
            } }
        Color.clear
            .thorbisDestination(item: $openedWebPhoto) { LegacyCustomerPhotoDetail(photo: $0) }
        Color.clear
            .thorbisConfirm("Reopen this job?", message: "It goes back to working, so you can add to it and finish it again.",
                            isPresented: $confirmReopen,
                            reason: ThorbisConfirmReason(label: "Why (optional)", placeholder: "Customer called back",
                                                         identifier: "job-reopen-reason"),
                            actionTitle: "Reopen job") { typed in Task { await reopenHere(reason: typed) } }
        Color.clear
            .modifier(EstimateInvoiceOfferConfirm(offer: $invoiceOffer, adder: estimateAdder) { updated in
                updateInvoice(updated)
                Task { await loadInvoices(); await loadCloseout() }
            })
            .onChange(of: jobEstimates.map { "\($0.id)|\($0.status)" }) { _, _ in offerNewlyApprovedEstimate() }
            .task(id: "\(jobInvoiceForEstimates?.id ?? "")|\(jobInvoiceForEstimates?.linesRevision ?? -1)|\(canAddEstimatesToInvoice)") {
                guard canAddEstimatesToInvoice, let invoice = jobInvoiceForEstimates else { return }
                await estimateAdder.loadBilled(invoiceID: invoice.id, api: api)
            }
        Color.clear
            .fullScreenCover(item: $fieldPhotoCapture) { request in
                MediaCaptureFlow(request: request, file: { data, tags, caption in
                    try saveFieldPhoto(data, tags: tags, caption: caption)
                }, fileMarkup: { image, tags in
                    guard let data = JobMediaView.jpeg(image) else { throw MediaSelectionError.tooLarge }
                    try saveFieldPhoto(data, tags: tags, caption: "Marked up")
                }, onStage: { _ in }, onClose: {
                    fieldPhotoCapture = nil
                    Task { await loadMediaCount(); await loadCloseout() }
                })
            }
        Color.clear
            .sheet(isPresented: $showFieldNoteSheet) { SheetSurface { fieldNoteEditorSheet } }
        Color.clear
            .sheet(item: $fieldSignatureInvoice) { invoice in SheetSurface { fieldSignatureSheet(invoice) } }
        Color.clear
            .sheet(item: $fieldEditEstimate, onDismiss: {
                if let job { Task { await loadJobEstimates(job); await loadCloseout() } }
            }) { estimate in SheetSurface {
                EstimateRevisionEditorView(estimate: estimate) { _ in }
            } }
    }

    private var defaultFieldPhotoStage: String {
        if wrapUpStageOpen || jobEstimates.contains(where: { $0.status == "approved" }) { return "After" }
        if (stagedPhotoCount("Before") ?? 0) == 0 || job.map(shownStatus) == "arrived" { return "Before" }
        return "Other"
    }

    private func openFieldCamera(stage: String?) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            openPhotos()
            return
        }
        fieldPhotoCapture = MediaCaptureRequest(mode: .single, stage: stage ?? defaultFieldPhotoStage)
    }

    private func saveFieldPhoto(_ data: Data, tags: [String], caption: String?) throws {
        guard let context = pendingMedia.captureContext else { throw MediaSelectionError.workspaceChanged }
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024 else { throw MediaSelectionError.tooLarge }
        let capturedAt = Date()
        let stamp = capturedAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        let name = (mediaStageWord(tags) ?? "photo").lowercased()
        let media = PendingMedia(id: UUID().uuidString, jobID: jobId, filename: "\(name)-\(stamp).jpg", tags: tags,
                                 capturedAt: capturedAt, kind: "photo", mime: "image/jpeg", caption: caption)
        try pendingMedia.save(media, data: data, context: context)
        Task { await pendingMedia.drain(api: api, jobID: jobId, canUpload: { session.can("job.edit", feature: "jobs") }) }
    }

    private var fieldNoteEditorSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                PaperSheetTitle(title: "What you found")
                TextField("Add a note or update…", text: $note, prompt: .placeholder("Add a note or update…"), axis: .vertical)
                    .font(Theme.font(16))
                    .lineLimit(3...8)
                    .fieldWell()
                QuickNotesRow { phrase in note = NoteDraftText.joined(note, phrase) }
                Spacer(minLength: 0)
                PaperActionBar(title: "Save note", symbol: "checkmark", busy: busy, disabled: !canSaveNote || busy) {
                    Task {
                        await saveNote()
                        if error == nil { showFieldNoteSheet = false }
                    }
                }
            }
            .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 20).padding(.bottom, 12)
            .background(Theme.canvas)
            .toolbar {
                ThorbisToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showFieldNoteSheet = false }.disabled(busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .thorbisSheetSurface()
    }

    private func fieldSignatureSheet(_ bill: InvoiceRecord) -> some View {
        let signer = job.map { store.customerName($0.customerId) } ?? "Customer"
        let total = paperLinesTotal(bill.lines)
        let summaryLines = bill.lines.charges.map { line in
            SignatureSummaryLine(id: line.id, title: line.description,
                                 detail: line.quantity > 1 ? "\(line.quantity) × \(money(line.unitPrice.amount, currency: line.unitPrice.currency))" : nil,
                                 amount: JobInvoiceLineRows.amount(line).map { money($0, currency: line.unitPrice.currency) } ?? "—")
        }
        return SignatureCaptureSheet(
            title: total.map { "Sign for \(money($0, currency: bill.currency))" } ?? "Sign invoice",
            summary: "By signing, \(signer) authorizes the work and charges on this invoice.",
            jobID: jobId, suggestedName: signer == "Customer" ? "" : signer,
            heading: "Sign invoice", summaryTitle: "Invoice summary",
            reference: jobInvoiceReference(bill.id),
            lines: summaryLines,
            totalText: total.map { money($0, currency: bill.currency) },
            queueOffline: { png, assetID, signerName, signedAt in
                outbox.enqueueSignature(png, payload: .init(jobId: jobId, invoiceId: bill.id,
                                                            expectedLinesRevision: bill.linesRevision,
                                                            signerName: signerName, signedAt: signedAt,
                                                            clientAssetId: assetID),
                                        policyVersion: session.policyVersion ?? 0) != nil
            }) { signature in
            do {
                let updated = try await api.authorizeFieldInvoice(bill.id, expectedLinesRevision: bill.linesRevision, signature: signature)
                updateInvoice(updated)
                await loadCloseout()
                return nil
            } catch {
                return error.isConnectivityFailure ? SignatureCaptureSheet.noSignal : error.localizedDescription
            }
        }
    }

    private func acknowledgeFieldCheck(_ key: String) async {
        let label = closeout?.policy.requiredChecks.first { $0.key == key }?.label
        if session.isOffline || !outbox.pending.filter({ $0.jobID == jobId }).isEmpty {
            outbox.enqueue(.acknowledgeCheck(.init(jobId: jobId, checkKey: key)),
                           policyVersion: session.policyVersion ?? 0, label: label)
            await loadCloseout()
            return
        }
        busy = true
        defer { busy = false }
        do {
            _ = try await api.acknowledgeFieldCheck(jobId, checkKey: key)
            await loadCloseout()
        } catch is CancellationError {} catch {
            if error.isConnectivityFailure {
                outbox.enqueue(.acknowledgeCheck(.init(jobId: jobId, checkKey: key)),
                               policyVersion: session.policyVersion ?? 0, label: label)
                await loadCloseout()
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    /// Whether "Reopen job" shows: a completed job, the flag on, and someone who may complete jobs.
    private func canReopen(_ job: JobRecord) -> Bool {
        JobReopen.canOffer(status: job.status, completedAt: job.completedAt, flagOn: session.isFeatureOn(JobReopen.flag),
                           canComplete: session.can("job.complete", feature: "jobs"),
                           hasPendingChange: outbox.pendingStatus(for: job.id) != nil, serverSaysOff: reopenServerOff)
    }

    private func reopenMenuItem(_ job: JobRecord) -> ThorbisMenuItem? {
        guard canReopen(job) else { return nil }
        return ThorbisMenuItem("Reopen job", icon: "arrow.uturn.backward.circle", subtitle: "Back to working, to add or fix something",
                               isDisabled: busy) { confirmReopen = true }
    }

    /// Online only, never queued: the server puts the job back to working and answers it.
    private func reopenHere(reason: String) async {
        guard let current = job, canReopen(current) else { return }
        guard let request = JobReopen.request(completedAt: current.completedAt, reason: reason) else {
            error = JobReopen.reasonTooLong
            return
        }
        busy = true
        defer { busy = false }
        do {
            let updated = try await api.reopenFieldJob(jobId, request: request)
            guard updated.id == jobId else { await load(); return }
            detailRecord.confirmed = updated
            error = nil
            committed += 1
            closeout = nil
            await store.refresh(api)
            await load()
        } catch is CancellationError {
        } catch {
            let failure = JobReopenFailure.of(error)
            if failure == .unavailable { reopenServerOff = true }
            self.error = failure.message
            if failure.reloadsJob { await load() }
        }
    }

    /// The flag is on and this person may change invoices: the gate for every "Add to invoice".
    private var canAddEstimatesToInvoice: Bool {
        session.isFeatureOn(InvoiceRevisionWords.flag) && session.can("invoice.view", feature: "invoicing")
            && session.can("invoice.edit", feature: "invoicing") && session.can("estimate.view", feature: "estimates")
    }

    /// The job's one invoice, once its invoices are read in full.
    private var jobInvoiceForEstimates: InvoiceRecord? {
        guard invoicesLoaded, !invoicesFailed else { return nil }
        return InvoiceEstimateBilling.jobInvoice(invoices, jobID: jobId)
    }

    private func canAddToInvoice(_ estimate: EstimateRecord) -> Bool {
        let invoice = jobInvoiceForEstimates
        return InvoiceEstimateBilling.canOffer(estimate: estimate, invoice: invoice, billed: estimateAdder.billed(on: invoice),
                                               flagOn: canAddEstimatesToInvoice, canEditInvoice: true,
                                               serverSaysOff: estimateAdder.serverSaysOff)
            && estimateRead?.freshIDs.contains(estimate.id) == true
    }

    /// An estimate approved while this job is open is offered to the invoice once; never added silently.
    private func offerNewlyApprovedEstimate() {
        let fresh = approvalWatcher.observe(jobEstimates.map { (id: $0.id, status: $0.status) })
        guard invoiceOffer == nil, let invoice = jobInvoiceForEstimates,
              let estimate = jobEstimates.first(where: { fresh.contains($0.id) && canAddToInvoice($0) }) else { return }
        invoiceOffer = EstimateInvoiceOffer(estimate: estimate, invoice: invoice, afterApproval: true)
    }

    /// Paper 21 Job details: one card per section, 20 apart, in the order a tech needs them at the
    /// door. On site the toolkit and what's left before wrapping up lead (Paper's field-mode card);
    /// then what to know at this address, the job's description and customer, the people on the
    /// account, the line items, the money and the latest activity. Every other section stays below,
    /// so nothing the Overview had is out of reach. Actions that aren't the bar's next step are in •••.
    @ViewBuilder private func overviewContent(_ job: JobRecord) -> some View {
        if inField(job) { fieldModeContent(job) } else { detailsOverview(job) }
    }

    /// Paper F2 to F5: field mode is the step's own cards and nothing else. Everything on Job
    /// details is one tap away in More › Full job details.
    private func fieldModeContent(_ job: JobRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if fieldStep(job) == 4 {
                fieldPaidContent(job)
            } else if shownStatus(job) == "in_progress" {
                if fieldWrapsUp { fieldWrapUp(job) } else { workingLead(job) }
            } else {
                fieldLead(job)
            }
            // Why the office sent the visit, the call that booked it and who to reach stay on the
            // visit's own screen at every step, under what the step needs first.
            if fieldStep(job) != 4 { fieldReference(job) }
        }
    }

    /// The description (folded when long), the booking call and each contact with Call and Text.
    @ViewBuilder private func fieldReference(_ job: JobRecord) -> some View {
        // Arrived, "Know before you knock" already carries the description.
        fieldDescriptionCard(job)
        webPhotosPanel(job)
        if let bookingCall { JobBookingCallSection(call: bookingCall).id("job-booking-call") }
        if session.can("customer.view", feature: "core_crm") {
            let current = customerContext(job) != nil && customerContext(job) == contactsContext
            let people = JobContacts.people(contacts: current ? contacts : [], customer: current ? customerRecord : nil)
            // On the visit the list is here to reach people; an empty or failed read stays on Job details.
            if !people.isEmpty {
                JobContactsSection(people: people, preference: JobContacts.preference(current ? customerRecord : nil),
                                   loaded: true, failed: false, customerID: job.customerId, jobID: job.id,
                                   customerName: linkedCustomer(job)?.name) { await loadContacts(job) }
            }
        }
    }

    /// The pictures the office added on the web, beside why it sent the visit. Tap one to open it.
    @ViewBuilder private func webPhotosPanel(_ job: JobRecord) -> some View {
        if !webPhotos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                JobPanelLabel(title: "Photos from the office", count: "\(webPhotos.count)")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(webPhotos) { photo in
                            Button { openedWebPhoto = LegacyCustomerPhoto(record: photo, jobID: job.id) } label: {
                                Color.clear
                                    .frame(width: 96, height: 96)
                                    .overlay(LegacyCustomerThumbnail(record: photo, jobID: job.id))
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Photo from the office")
                            .accessibilityHint("Opens the photo")
                            .accessibilityIdentifier("job-web-photo-\(photo.id)")
                        }
                    }
                    .padding(16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelBackground(cornerRadius: Theme.cardRadius)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("job-web-photos")
        }
    }

    @ViewBuilder private func fieldDescriptionCard(_ job: JobRecord) -> some View {
        let officeNote = job.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !officeNote.isEmpty, shownStatus(job) != "arrived" {
            let long = JobDescriptionFold.isLong(officeNote)
            VStack(alignment: .leading, spacing: 8) {
                JobPanelLabel(title: "Description")
                VStack(alignment: .leading, spacing: 6) {
                    Text(officeNote)
                        .font(Theme.font(15)).foregroundStyle(Theme.foreground).lineSpacing(2)
                        .lineLimit(long && !descriptionOpen ? JobDescriptionFold.foldedLines : nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if long {
                        Button { withMotion(.snappy) { descriptionOpen.toggle() } } label: {
                            Text(descriptionOpen ? "Show less" : "Show more")
                                .font(Theme.font(15, weight: .semibold)).foregroundStyle(Theme.brandText)
                                .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityIdentifier("job-description-more")
                    }
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, long ? 2 : 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelBackground(cornerRadius: Theme.cardRadius)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("job-field-description")
        }
    }

    /// Paper 21 Job details, Overview: the field-mode card while the visit is under way, how to get
    /// in and what to watch for, why the office sent the visit, the checklist, then Details,
    /// Contacts, Line items and Activity. Past visits, equipment and who was notified are "At this
    /// address" (Paper 21O, in More); follow-ups, the customer view and photos are in More and
    /// Activity.
    private func detailsOverview(_ job: JobRecord) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 12) {
                accessCard(job)
                descriptionCard(job)
                webPhotosPanel(job)
                // The call that booked the visit (who called, the recording, what was said) sits
                // with why the office sent it. The server only returns it with call recording on.
                if let bookingCall { JobBookingCallSection(call: bookingCall).id("job-booking-call") }
                checklistCard(job)
            }
            customerPanel(job).id("job-details")
            if session.can("customer.view", feature: "core_crm") {
                let current = customerContext(job) != nil && customerContext(job) == contactsContext
                let canAddContact = current && session.can("customer.edit", feature: "core_crm")
                let addContact: (() -> Void)? = canAddContact ? { showAddContact = true } : nil
                JobContactsSection(people: JobContacts.people(contacts: current ? contacts : [], customer: current ? customerRecord : nil),
                                   preference: JobContacts.preference(current ? customerRecord : nil),
                                   loaded: current && contactsLoaded, failed: current && contactsFailed,
                                   customerID: job.customerId, jobID: job.id,
                                   customerName: linkedCustomer(job)?.name,
                                   barPhone: current ? customerPhone : nil,
                                   onAdd: addContact) { await loadContacts(job) }
            }
            partsPanel
            latestActivity(job).id("job-latest-activity")
        }
    }

    /// Paper F5 "Wrap up": what is still open before the job can close ("Finish checklist · 3
    /// left"), the visit in three numbers, and where the customer signs. Each open row goes to
    /// what completes it; the bar collects.
    @ViewBuilder private func fieldWrapUp(_ job: JobRecord) -> some View {
        let rows = wrapUpRows
        let open = rows.filter { !$0.done && $0.required && $0.step != .signature && $0.step != .payment }
        let bill = invoices.first(where: { $0.status == "draft" }) ?? WrapUpList.billingInvoice(invoices)
        let since = JobFiltering.date(job.arrivedAt) ?? JobFiltering.date(job.startedAt)
        VStack(alignment: .leading, spacing: 16) {
            Button { withMotion(.snappy) { wrapUpStageOpen = false } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .medium))
                    Text("Back to working").font(Theme.font(14, weight: .medium))
                }
                .foregroundStyle(Theme.muted)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .padding(.horizontal, 4)
            .accessibilityIdentifier("job-back-to-working")
            if !open.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Finish checklist").accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Text("\(open.count) left")
                    }
                    .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 4)
                    VStack(spacing: 0) {
                        ForEach(open, id: \.id) { row in
                            Button { handleWrapUpAction(row) } label: {
                                HStack(spacing: 12) {
                                    Circle().strokeBorder(Theme.borderStrong, lineWidth: 1.6).frame(width: 32, height: 32)
                                    HStack(spacing: 8) {
                                        Text(row.title).font(Theme.font(17, weight: .medium)).foregroundStyle(Theme.foreground)
                                            .multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(wrapUpButtonLabel(row)).paperButton(.card, tone: .quiet)
                                    }
                                    .padding(.trailing, 12).padding(.vertical, 8)
                                    .frame(minHeight: 64)
                                }
                                .padding(.leading, 16)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.title)
                            .accessibilityValue("To do")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("job-wrap-up-\(row.id)")
                        }
                    }
                    .panelBackground(cornerRadius: Theme.cardRadius)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                PaperSectionLabel(title: "Summary", gap: 0)
                VStack(spacing: 0) {
                    if session.can("invoice.view", feature: "invoicing"), let bill, let total = paperLinesTotal(bill.lines) {
                        Button {
                            if bill.status == "draft", session.can("invoice.edit", feature: "invoicing") {
                                partsInvoice = bill
                            } else {
                                reviewInvoiceID = bill.id
                            }
                        } label: {
                            fieldSummaryRow("Parts and labor", value: money(total, currency: bill.currency), interactive: true)
                        }
                        .buttonStyle(RowPressStyle())
                    }
                    if let since {
                        TimelineView(.everyMinute) { context in
                            fieldSummaryRow("Time on site", value: JobOnSiteClock.short(arrived: since, now: context.date))
                        }
                    }
                    if liveMediaCountContext != nil, liveMediaCountContext == mediaCountContext, mediaCount != nil {
                        let waiting = pendingMedia.items.filter { $0.jobID == jobId && $0.kind == "photo" && !$0.isSignature }.count
                        Button { openPhotos() } label: {
                            fieldSummaryRow("Photos", value: "\(mediaPhotos.count + webPhotos.count + waiting)\(mediaHasMore ? "+" : "")", interactive: true)
                        }
                        .buttonStyle(RowPressStyle())
                    }
                }
                .panelBackground(cornerRadius: Theme.cardRadius)
            }
            if let signature = rows.first(where: { $0.step == .signature }) {
                VStack(alignment: .leading, spacing: 8) {
                    PaperSectionLabel(title: "Customer sign-off", gap: 0)
                    Button { handleWrapUpAction(signature) } label: {
                        VStack(spacing: 6) {
                            PaperIcon(.jobSignature, size: 28, color: signature.done ? Theme.statusDone : Theme.muted)
                            Text(signature.done ? "Signed" : "\(customerCallName(job)) signs here")
                                .font(Theme.font(17, weight: .medium)).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.borderStrong, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                        .padding(12)
                        .panelBackground(cornerRadius: Theme.cardRadius)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(signature.done ? "Customer signed" : "\(customerCallName(job)) signs here")
                    .accessibilityHint("Opens signature capture for this invoice")
                    .accessibilityIdentifier("job-wrap-up-signature")
                }
            }
            Button { showWrapUp = true } label: {
                HStack(spacing: 12) {
                    Text("Send invoice or leave unpaid")
                        .font(Theme.font(15, weight: .medium))
                        .foregroundStyle(Theme.foreground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PaperChevron()
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                .panelBackground(cornerRadius: Theme.cardRadius)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .accessibilityIdentifier("job-wrap-up-unpaid")
        }
        // Paper F5: the first label sits 22 under the steps (the header leaves 14).
        .padding(.top, 4)
        .id("job-wrap-up")
    }

    private func wrapUpButtonLabel(_ row: WrapUpRow) -> String {
        switch row.step {
        case .beforePhotos, .afterPhotos: return "Add photo"
        case .diagnosisNote: return "Add note"
        case .server(let item):
            if item.kind == "acknowledgement" { return "Confirm" }
            if item.nextAction == "add_job_note" { return "Add note" }
            if item.nextAction == "add_job_photo" { return "Add photo" }
            return "Open"
        default: return "Open"
        }
    }

    private func handleWrapUpAction(_ row: WrapUpRow) {
        switch row.step {
        case .beforePhotos: openFieldCamera(stage: "Before")
        case .afterPhotos: openFieldCamera(stage: "After")
        case .diagnosisNote: showFieldNoteSheet = true
        case .signature:
            let bill = invoices.first(where: { $0.status == "draft" }) ?? WrapUpList.billingInvoice(invoices)
            if let bill {
                if bill.status != "void", session.can("invoice.edit", feature: "invoicing") {
                    fieldSignatureInvoice = bill
                } else {
                    documentInvoiceID = bill.id
                }
            } else {
                Task {
                    if let created = await createInvoice() {
                        if created.status != "void", session.can("invoice.edit", feature: "invoicing") {
                            fieldSignatureInvoice = created
                        } else {
                            documentInvoiceID = created.id
                        }
                    }
                }
            }
        case .server(let item) where item.kind == "acknowledgement" && !item.done:
            if let key = item.checkKey { Task { await acknowledgeFieldCheck(key) } } else { showWrapUp = true }
        case .server(let item) where item.nextAction == "add_job_note":
            showFieldNoteSheet = true
        case .server(let item) where item.nextAction == "add_job_photo":
            openFieldCamera(stage: "After")
        default:
            openWrapUpRow(row)
        }
    }

    private func fieldSummaryRow(_ label: String, value: String, interactive: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(label).font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(Theme.font(17, weight: .medium)).monospacedDigit().foregroundStyle(Theme.foreground)
            if interactive { PaperChevron() }
        }
        .padding(.trailing, 16).padding(.vertical, 8)
        .frame(minHeight: 56)
        .padding(.leading, 16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Paper F6 "Paid": the amount on a green check, what closing the job left to do (the invoice,
    /// a follow-up to book), then this person's next stop today. Paper's card line and "Review
    /// request" row are left out: the job doesn't hold how it was paid or when a review is asked for.
    @ViewBuilder private func fieldPaidContent(_ job: JobRecord) -> some View {
        if let bill = WrapUpList.billingInvoice(invoices) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 4) {
                    PaperIcon(.jobPaidCheck, size: 34, color: Theme.success)
                        .frame(width: 72, height: 72)
                        .background(Theme.statusDone.opacity(0.22), in: Circle())
                    Text("Paid \(money(bill.amountPaid, currency: bill.currency))")
                        .font(Theme.font(28, weight: .bold)).tracking(-0.36)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                VStack(alignment: .leading, spacing: 8) {
                    Text(shownStatus(job) == "completed" ? "Job closed" : "Paid in full")
                        .font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        Button { reviewInvoiceID = bill.id } label: {
                            HStack(spacing: 12) {
                                Text("Invoice \(jobInvoiceReference(bill.id))").font(Theme.font(16, weight: .medium))
                                    .foregroundStyle(Theme.foreground)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                StatusWord(text: "Paid", tint: Theme.success)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .frame(minHeight: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityHint("Opens the invoice")
                        .accessibilityIdentifier("job-paid-invoice")
                        if let book = paidBookNextVisit {
                            Button(action: book) {
                                HStack(spacing: 12) {
                                    Text("Follow-up").font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text("Book").paperButton(.card, tone: .quiet)
                                }
                                .padding(.trailing, 12).padding(.vertical, 8)
                                .frame(minHeight: 64)
                                .padding(.leading, 16)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowPressStyle())
                            .accessibilityLabel("Book a follow-up")
                            .accessibilityIdentifier("job-paid-follow-up")
                        }
                    }
                    .panelBackground(cornerRadius: Theme.cardRadius)
                }
                if let next = nextStopJob {
                    NavigationLink(value: next) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(["Next stop", JobFiltering.date(next.scheduledFor)?.tradeTime].compactMap { $0 }.joined(separator: " \u{00B7} "))
                                .font(Theme.font(14, weight: .semibold)).foregroundStyle(Theme.brandText)
                            Text(next.title).font(Theme.font(22, weight: .bold)).tracking(-0.2).foregroundStyle(Theme.foreground)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            if let customerID = next.customerId, store.customerName(customerID) != "Customer" {
                                Text(store.customerName(customerID)).font(Theme.font(15)).foregroundStyle(Theme.muted)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .panelBackground(cornerRadius: Theme.cardRadius)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityHint("Opens your next stop")
                    .accessibilityIdentifier("job-paid-next-stop")
                }
            }
            .padding(.top, 2)
        }
    }

    /// Paper F6's commit. It opens the next stop, where "On my way" starts the drive (Paper's "On
    /// my way to Larch Ave" would start it from here, and the job list has no street to name).
    /// With no stop left today it closes field mode onto Job details.
    @ViewBuilder private var fieldPaidCommit: some View {
        if let job, shownStatus(job) != "completed" {
            // Paid is not closed: while the job is still in progress the commit is the wrap-up
            // itself ("Wrap up · 2 left", then "Complete job"), never a "Done" that only left this
            // screen with the job open.
            workingCommitButton
        } else if let next = nextStopJob {
            NavigationLink(value: next) {
                HStack(spacing: 10) {
                    PaperIcon(.navigate, size: 18, color: Theme.onInk)
                    Text("Go to next stop").font(Theme.font(18, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .inkCommit(height: PaperControl.Size.field.height)
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("job-paid-next")
        } else {
            Button { withMotion(.snappy) { fieldModeOpen = false } } label: {
                Text("Done").font(Theme.font(18, weight: .semibold)).inkCommit(height: PaperControl.Size.field.height)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Closes field mode and shows the job's details")
            .accessibilityIdentifier("job-paid-done")
        }
    }

    /// JS-07: one fact per row — gate and alarm codes monospaced with copy, dog, parking, and
    /// site notes as a warning row.
    @ViewBuilder private func accessCard(_ job: JobRecord) -> some View {
        if let banner = accessBanner(job) {
            let facts = banner.facts.filter { $0.label != "Site notes" }
            let notes = banner.facts.filter { $0.label == "Site notes" }.map(\.value)
            if !facts.isEmpty || !notes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(facts) { fact in
                        accessFactRow(fact)
                    }
                    ForEach(notes, id: \.self) { note in
                        accessRow(.jobWarning, text: note, mark: Theme.warning)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelBackground(cornerRadius: Theme.cardRadius)
                .accessibilityIdentifier("job-access-card")
            }
        }
    }

    private func accessFactRow(_ fact: JobPropertyHistory.Fact) -> some View {
        let symbol: String = switch fact.label {
        case "Gate code": "key"
        case "Alarm code": "lock.shield"
        case "Dog": "pawprint"
        case "Parking": "car"
        default: "info.circle"
        }
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Theme.muted)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(fact.label).font(Theme.font(12, weight: .medium)).foregroundStyle(Theme.muted)
                Text(fact.value)
                    .font(fact.isCode ? Theme.monoFont(16, weight: .medium) : Theme.font(15, weight: .medium))
                    .foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if fact.isCode {
                Button { AccessCodeCopy.copy(fact.value) } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.foreground)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Copy \(fact.label.lowercased())")
            }
        }
    }

    /// The mark carries the hue; the words stay ink.
    private func accessRow(_ glyph: PaperGlyph, text: String, mark: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            PaperIcon(glyph, size: 20, color: mark).frame(width: 24, height: 24)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
            Text(text).font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Paper 21O "At this address": past visits, the equipment on file and who was notified, on a
    /// screen of their own (More › At this address). The job's other records with no place on
    /// Paper's Overview (service addresses, membership, the booking call, follow-ups and the
    /// record's own dates) follow them here.
    private func atAddressScreen(_ job: JobRecord) -> some View {
        // The job's own site only: the visits here are the customer's, not visits at their address.
        let placesCurrent = customerContext(job) != nil && customerContext(job) == locationsContext
        return JobAtAddressView(job: job, street: street(job), visits: visits, visitsLoaded: visitsLoaded,
                                locations: customerLocations, locationsLoaded: placesCurrent) {
            if session.can("customer.view", feature: "core_crm") {
                JobServiceAddressesSection(customerID: job.customerId, places: customerLocations,
                                           loaded: placesCurrent, failed: locationsFailed,
                                           headerStreet: headerStreet(job) ?? job.title, accountAddress: fallbackAddress(job)?.address,
                                           factsShownFor: JobPropertyHistory.accessPlace(job: job, locations: customerLocations)?.id) { await loadLocations(job) }
            }
            if session.isFeatureOn(AlphaFeature.equipmentMemberships) {
                CustomerMembershipSection(customerID: job.customerId, editable: false, jobID: job.id)
                    .id("plan-\(planRevision)")
            }
            followUpsPanel
            detailsGroup(job)
        }
    }

    /// The drive to the job's place while it is still ahead, on a card (it was under the header).
    /// Paper F2: driving, it is the tall card that leads the screen, the drive ("18 min · 6.2 mi") on
    /// its own pill.
    private func mapStrip(_ job: JobRecord, driving: Bool = false) -> some View {
        let drive = MapStrip.drive(minutes: eta.minutes, miles: driving ? eta.miles : nil)
        return MapStrip(pill: driving ? nil : drive, aspect: driving ? 358 / 250 : 358 / 96, pillAtBottom: true,
                        hasPlace: jobCoordinates(job) != nil || !customerLocations.isEmpty)
            .overlay(alignment: .bottomLeading) {
                if driving, let drive { drivePill(drive) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .task(id: "eta|\(job.id)|\(shownStatus(job))|\(jobCoordinates(job).map { "\($0.latitude),\($0.longitude)" } ?? "")|\(session.isOffline)") {
                let ahead = ["scheduled", "dispatched", "en_route"].contains(shownStatus(job))
                await eta.update(to: jobCoordinates(job), key: "\(job.id)|\(job.locationId ?? "")", enabled: ahead && !session.isOffline)
            }
    }

    /// Paper F2's drive pill: a clock in the brand tone and the drive at 17 Semibold, on the canvas tone.
    private func drivePill(_ line: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
            Text(line).font(Theme.font(13, weight: .medium)).monospacedDigit().foregroundStyle(Theme.foreground)
                .lineLimit(1)
        }
        .factChip()
        .padding(12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("job-drive-pill")
    }

    /// Paper's field mode leads Overview with what the moment needs. Driving (F2): the map with the
    /// drive, when the visit is booked for with "Update time", and one tap to call. Arrived (F3):
    /// "You're here" and the before photos. Through the whole visit: what to know before going in.
    @ViewBuilder private func fieldLead(_ job: JobRecord) -> some View {
        let status = shownStatus(job)
        // A dispatched job about to be driven to shows the same cards as the drive (Paper F2).
        if status == "en_route" || status == "dispatched" {
            mapStrip(job, driving: true)
            arrivalCard(job)
            if startsVisit(job) { arrivalEstimateRow }
            drivingCallCard(job)
        }
        if status == "arrived" {
            youAreHere(job)
        }
        // Paper F2 draws no banner while driving (the codes ride in the call card); F3 leads with it.
        if status == "arrived", let banner = fieldBanner(job, status: status) {
            banner
        }
        if status == "arrived" {
            beforePhotosPanel(job)
        }
    }

    /// What to know before going in, shaped for the moment. Driving (Paper F2) the codes ride in the
    /// call card, so only the site's warning shows here. Arrived (Paper F3) "Know before you knock"
    /// also says why the office sent the visit. Nil when there is nothing to say.
    private func fieldBanner(_ job: JobRecord, status: String) -> JobAccessBanner? {
        let note = job.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var banner = accessBanner(job) ?? JobAccessBanner(facts: [])
        banner.description = status == "arrived" && !note.isEmpty ? note : nil
        banner.equipment = status == "arrived" ? equipmentLine(job) : nil
        banner.showsCodes = status != "en_route"
        if !banner.showsCodes { return banner.notes == nil ? nil : banner }
        if banner.facts.isEmpty && banner.description == nil && banner.equipment == nil { return nil }
        return banner
    }

    /// Paper F2's arrival card. The app doesn't know whether the customer was texted, so it never
    /// says so: it shows the booked time, the arrival the drive works out to, and "Update time",
    /// which opens Running late (the text with a new time goes from the tech's own phone).
    @ViewBuilder private func arrivalCard(_ job: JobRecord) -> some View {
        if let scheduled = JobFiltering.date(job.scheduledFor) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(driveArrival == nil ? "Arrival" : "Booked for \(scheduled.tradeTime)")
                        .font(Theme.font(14)).monospacedDigit().foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(driveArrival.map { "Arriving about \($0.tradeTime)" } ?? "Booked for \(scheduled.tradeTime)")
                        .font(Theme.font(17, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Button { showRunningLate = true } label: {
                    Text("Update time").paperButton(.card, tone: .quiet)
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Text the customer a new arrival time")
                .accessibilityIdentifier("job-update-time")
            }
            .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panelBackground(cornerRadius: Theme.cardRadius)
            // The drive time is worked out once; the arrival is pinned then, not at every redraw.
            .onChange(of: eta.minutes, initial: true) { old, minutes in
                // Coming back to this tab re-runs the initial call with the same drive time:
                // keep the first estimate, or "arriving about" would creep later.
                guard old != minutes || driveArrival == nil else { return }
                driveArrival = minutes.map { Date.now.addingTimeInterval(Double($0) * 60) }
            }
        }
    }

    /// Before "On my way": the time the customer's on-the-way email gives. It starts from the drive
    /// on the card above, and the tech can pick another or give none.
    private var arrivalEstimateRow: some View {
        ThorbisMenu(items: arrivalEstimateItems, title: "Tell the customer you\u{2019}ll arrive in",
                    accessibilityLabel: "Arrival estimate") {
            detailValueRow("Arrival estimate", value: arrivalEstimate.words(drive: eta.minutes), glyph: .jobUpDown)
                .panelBackground(cornerRadius: Theme.cardRadius)
        }
        .accessibilityValue(arrivalEstimate.words(drive: eta.minutes))
        .accessibilityHint("Goes in the customer\u{2019}s on-the-way email")
        .accessibilityIdentifier("job-arrival-estimate")
    }

    private var arrivalEstimateItems: [ThorbisMenuItem] {
        let drive = eta.minutes.flatMap(ArrivalEstimate.rounded)
        var items: [ThorbisMenuItem] = []
        if let drive {
            items.append(ThorbisMenuItem("\(drive) min", subtitle: "From the drive", isSelected: arrivalEstimate == .drive) { arrivalEstimate = .drive })
        }
        for minutes in ArrivalEstimate.choices where minutes != drive {
            items.append(ThorbisMenuItem("\(minutes) min", isSelected: arrivalEstimate == .minutes(minutes)) { arrivalEstimate = .minutes(minutes) })
        }
        let givesNone = arrivalEstimate.sent(drive: eta.minutes) == nil
        items.append(ThorbisMenuItem("No estimate", isSelected: givesNone) { arrivalEstimate = .none })
        return items
    }

    /// While driving: 1-tap Call and Text for the customer, plus each access fact on its own row
    /// with mono values and a copy button for codes (JS-07).
    @ViewBuilder private func drivingCallCard(_ job: JobRecord) -> some View {
        let reach = customerReach(job)
        let access = accessBanner(job)
        let facts = (access?.facts ?? []).filter { $0.label != "Site notes" }
        if reach.call != nil || reach.text != nil || !facts.isEmpty {
            VStack(spacing: 0) {
                if reach.call != nil || reach.text != nil {
                    HStack(spacing: 8) {
                        if let call = reach.call {
                            Button { openURL(call) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "phone").font(.system(size: 16, weight: .regular))
                                        .accessibilityHidden(true)
                                    Text("Call \(customerCallName(job))").font(Theme.font(15, weight: .medium))
                                        .lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .foregroundStyle(Theme.foreground)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Call \(store.customerName(job.customerId))")
                            .accessibilityIdentifier("job-driving-call")
                        }
                        if let text = reach.text {
                            Button { inboxText(text, name: store.customerName(job.customerId), openURL: openURL) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "message").font(.system(size: 16, weight: .regular))
                                        .accessibilityHidden(true)
                                    Text("Text \(customerCallName(job))").font(Theme.font(15, weight: .medium))
                                        .lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .foregroundStyle(Theme.foreground)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Text \(store.customerName(job.customerId))")
                            .accessibilityIdentifier("job-driving-text")
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 12)
                }
                ForEach(facts) { fact in
                    accessFactRow(fact)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                }
            }
            .panelBackground(cornerRadius: Theme.cardRadius)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .accessibilityIdentifier("job-driving-access")
        }
    }

    /// Paper F3 "Arrived": "You're here" over the street.
    private func youAreHere(_ job: JobRecord) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Paper F3: 28 Bold, tracked -2%.
            Text("You're here").font(Theme.heading()).tracking(-0.36).foregroundStyle(Theme.foreground)
                .fixedSize(horizontal: false, vertical: true)
            if let street = street(job) {
                Text(street).font(Theme.font(17)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4).padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("job-you-are-here")
    }

    /// Paper F3 "Before photos": the visit's before photos as 96pt tiles and a dashed Add tile that
    /// opens the camera filing under Before. The count is what's added; how many a workspace
    /// requires isn't something this screen knows, so it isn't claimed.
    @ViewBuilder private func beforePhotosPanel(_ job: JobRecord) -> some View {
        let canAdd = session.can("job.edit", feature: "jobs")
        let current = liveMediaCountContext != nil && liveMediaCountContext == mediaCountContext
        let count = current ? stagedPhotoCount("Before") : nil
        let photos = current ? Array(mediaPhotos.filter { $0.tags.contains("Before") }.prefix(6)) : []
        if canAdd || !photos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                JobPanelLabel(title: "Before photos", count: count.map { "\($0) added" })
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(photos) { photo in
                            Button { openPhotos() } label: {
                                Color.clear
                                    .frame(width: 96, height: 96)
                                    .overlay(MediaThumbnail(record: photo, authorizationEpoch: thumbnailEpoch))
                                    // Paper F3: the photo's own caption sits on its tile ("Condenser").
                                    .overlay(alignment: .bottomLeading) {
                                        if let caption = photo.caption, !caption.isEmpty {
                                            Text(caption).font(Theme.font(12, weight: .semibold))
                                                .foregroundStyle(Theme.foreground)
                                                .lineLimit(1)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Theme.card.opacity(0.9), in: Capsule())
                                                .padding(6)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel(photo.caption ?? "Before photo")
                        }
                        if canAdd {
                            Button { openFieldCamera(stage: "Before") } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "plus").font(.system(size: 20, weight: .regular))
                                        .accessibilityHidden(true)
                                    Text("Add").font(Theme.font(14, weight: .semibold))
                                }
                                .foregroundStyle(Theme.foreground)
                                .frame(width: 96, height: 96)
                                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                                    .strokeBorder(Theme.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Add a before photo")
                            .accessibilityHint("Opens the camera and files the photo under Before")
                            .accessibilityIdentifier("job-before-photo-add")
                        }
                    }
                    .padding(16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelBackground(cornerRadius: Theme.cardRadius)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            }
            .accessibilityIdentifier("job-before-photos")
        }
    }

    /// Who the job is for (with membership and the account at a glance, opening their profile),
    /// then why the office sent the visit, and the pause reason when it's paused.
    private func customerPanel(_ job: JobRecord) -> some View {
        // Paper 21 "Details": one card of label-and-value rows (Customer, Address, Equipment),
        // 56 tall, the label in the marker grey and the value at 15 Medium on the right.
        let hasRows = showsTechnicianRow(job) || equipmentLine(job) != nil || job.pauseReason != nil || job.pauseNextAction != nil
        return VStack(alignment: .leading, spacing: 8) {
        if hasRows {
        JobPanelLabel(title: "Details")
        JobPanel {
            // The customer and the address are the header's (the related pill and the line under
            // the title); Details keeps what the header does not say.
            if showsTechnicianRow(job) {
                let assignee = assigneeWords(for: job)
                if canAssignHere(job) {
                    Button { showAssign = true } label: { detailValueRow("Technician", value: assignee, glyph: .jobUpDown) }
                        .buttonStyle(RowPressStyle())
                        .accessibilityLabel(job.assignedToUserId == nil ? "Assign technician" : "Reassign technician")
                        .accessibilityValue(assignee)
                        .accessibilityIdentifier("job-assignee")
                } else {
                    detailValueRow("Technician", value: assignee)
                        .accessibilityElement(children: .combine)
                }
            }
            if let equipmentLine = equipmentLine(job) {
                Button { showAtAddress = true } label: { detailValueRow("Equipment", value: equipmentLine, glyph: .jobUpDown) }
                    .buttonStyle(RowPressStyle())
                    .accessibilityLabel("Equipment, \(equipmentLine)")
                    .accessibilityHint("Opens the equipment at this address")
                    .accessibilityIdentifier("job-details-equipment")
            }
            if job.pauseReason != nil || job.pauseNextAction != nil {
                VStack(alignment: .leading, spacing: 3) {
                    JobStatusWord(word: "Paused", color: Theme.warning)
                    if let reason = job.pauseReason { Text(reason).font(Theme.font(15)).foregroundStyle(Theme.foreground) }
                    if let next = job.pauseNextAction { Text("Next: \(next)").font(Theme.font(15)).foregroundStyle(Theme.subtle) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("job-customer-panel")
        }
        }
    }

    /// Your own job never tells you your own name: the row earns its place when the job is someone
    /// else's or nobody's, or when this person can reassign it.
    private func showsTechnicianRow(_ job: JobRecord) -> Bool {
        canAssignHere(job) || job.assignedToUserId == nil || job.assignedToUserId != session.user?.id
    }

    /// Paper 21: why the office sent the visit, as its own card of 15pt words (22 leading) with no
    /// heading. Arrived, the same words are the last row of "Know before you knock" instead.
    @ViewBuilder private func descriptionCard(_ job: JobRecord) -> some View {
        let officeNote = job.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !officeNote.isEmpty, shownStatus(job) != "arrived" {
            Text(officeNote)
                .font(Theme.font(15)).foregroundStyle(Theme.foreground).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .panelBackground(cornerRadius: Theme.cardRadius)
                .accessibilityLabel("From the office: \(officeNote)")
                .accessibilityIdentifier("job-description")
        }
    }

    /// Paper 21 "Checklist · 5 of 8": the checklist this person has under way on this phone, as one
    /// card with its progress ring and the next item to do. It opens the checklist. Left out when
    /// no checklist has been started here (the Tools grid starts one).
    @ViewBuilder private func checklistCard(_ job: JobRecord) -> some View {
        if ChecklistFeature.isOn(session) {
            // Every run on the job, finished ones too, with who and when.
            JobChecklistRunsCard(model: checklists) { reference in
                checklistOpening = reference
                showChecklist = true
            }
        } else if let run = JobChecklistStore.run(jobID: job.id, session: session),
           let template = ChecklistTemplates.template(run.templateID), !template.items.isEmpty {
            let done = run.doneCount(template)
            let total = template.items.count
            let next = template.items.first(where: { !run.done.contains($0.id) })
            Button { showChecklist = true } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(Theme.foreground.opacity(0.12), lineWidth: 3)
                        Circle().trim(from: 0, to: CGFloat(done) / CGFloat(total))
                            .stroke(Theme.brandText, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 22, height: 22)
                    .padding(3)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Checklist \u{00B7} \(done) of \(total)")
                            .font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(next.map { "Next: \($0.label)" } ?? "All done")
                            .font(Theme.font(14)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    PaperIcon(.jobChevronRight, size: 16, color: Theme.muted).frame(width: 24, height: 24)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .panelBackground(cornerRadius: Theme.cardRadius)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens this visit's checklist")
            .accessibilityIdentifier("job-checklist-card")
        }
    }

    /// Paper 21's Details rows: the label on the left in the marker grey, the value right-aligned
    /// at 15 Medium, an optional mark after it. At accessibility sizes the value reads under its label.
    private func detailValueRow(_ label: String, value: String, valueColor: Color = Theme.foreground,
                                glyph: PaperGlyph? = nil, symbolColor: Color = Theme.borderStrong) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                             : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return HStack(spacing: 12) {
            layout {
                Text(label).font(Theme.font(15)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: !stacked, vertical: true)
                Text(value).font(Theme.font(15, weight: .medium)).foregroundStyle(valueColor)
                    .multilineTextAlignment(stacked ? .leading : .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: stacked ? .leading : .trailing)
            }
            if let glyph { PaperIcon(glyph, size: 16, color: symbolColor) }
        }
        .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Paper 21 "Trane XR14 · 2019": the equipment on file at the job's place (the customer's, when
    /// the job records no place), with how many more there are.
    private func equipmentLine(_ job: JobRecord) -> String? {
        let owned = equipment.filter { $0.customerId == job.customerId }
        let here = job.locationId == nil ? owned : owned.filter { $0.locationId == job.locationId }
        guard let first = here.first else { return nil }
        let model = [first.brand, first.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        var parts = [model.isEmpty ? first.name : model]
        if let installed = first.installedOn, installed.count >= 4 { parts.append(String(installed.prefix(4))) }
        let line = parts.joined(separator: " \u{00B7} ")
        return here.count > 1 ? "\(line) + \(here.count - 1) more" : line
    }

    /// The two newest things on the visit; "See all" opens Activity.
    private func latestActivity(_ job: JobRecord) -> some View {
        // Paper 21 "Activity": the newest entry, "Show 9 activity items" in the brand tone, then
        // the oldest, in one card with hairlines between. Two entries or fewer are all shown.
        let entries = timeline(job, filter: "All")
        let hidden = max(0, entries.count - 2)
        let shown: [TimelineEntry] = entries.count > 2 ? [entries[0], entries[entries.count - 1]] : entries
        return JobPanelSection(title: "Activity") {
            if entries.isEmpty {
                JobPanelRow(title: "Nothing yet", subtitle: "Notes, status changes and photos show up here.", titleSize: 15)
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                latestActivityRow(entry)
                if index == 0, hidden > 0 { showAllActivityRow(hidden) }
            }
        }
    }

    /// Paper 21's Activity rows: an 8pt dot, then what happened and when on one 15pt line
    /// ("Ramon marked Driving · 24 min ago"), 56 tall. The row opens Activity.
    private func latestActivityRow(_ entry: TimelineEntry) -> some View {
        let when = Calendar.current.isDateInToday(entry.date) && Date().timeIntervalSince(entry.date) < 3600 && Date() >= entry.date
            ? "\(max(1, Int(Date().timeIntervalSince(entry.date) / 60))) min ago" : timeLabel(entry.date, showsDay: true)
        return Button { activityFilter = "All"; withMotion(.snappy) { selectedTab = "Activity" } } label: {
            HStack(spacing: 12) {
                Circle().fill(Theme.borderStrong).frame(width: 8, height: 8).frame(width: 20)
                Text("\(entry.title) \u{00B7} \(when)")
                    .font(Theme.font(15)).foregroundStyle(Theme.subtle)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("\(entry.title), \(when)")
        .accessibilityHint("Opens Activity")
    }

    /// Paper 21 "Show 9 activity items": opens Activity with everything showing.
    private func showAllActivityRow(_ hidden: Int) -> some View {
        Button { activityFilter = "All"; withMotion(.snappy) { selectedTab = "Activity" } } label: {
            HStack(spacing: 12) {
                PaperIcon(.jobDotsVertical, size: 16, color: Theme.muted).frame(width: 20)
                Text("Show \(hidden) activity \(hidden == 1 ? "item" : "items")")
                    .font(Theme.font(15, weight: .medium))
                    .foregroundStyle(Theme.brandText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityHint("Opens Activity")
        .accessibilityIdentifier("job-latest-activity-all")
    }

    /// Open follow-ups, waiting on the office; Open goes to the follow-ups screen.
    private var followUpsPanel: some View {
        let open = (followUps ?? []).filter { $0.status == "open" }
        return JobPanelSection(title: "Follow-ups", count: open.isEmpty ? nil : "\(open.count)", actionTitle: "Open",
                               actionIdentifier: "job-follow-ups-open",
                               action: { followUpKind = .notifyOffice; showFollowUps = true }) {
            if open.isEmpty {
                JobPanelRow(title: followUps == nil ? "Follow-ups" : "None open",
                            subtitle: "Ask the office for a callback or a return visit.", titleSize: 15)
            }
            ForEach(open) { record in
                Button { followUpKind = .notifyOffice; showFollowUps = true } label: {
                    JobPanelRow(title: record.reason, subtitle: "Next: \(record.nextAction)", titleSize: 15) {
                        Text("Office").font(Theme.font(13)).foregroundStyle(Theme.muted)
                    }
                }
                .buttonStyle(RowPressStyle())
            }
        }
    }

    // MARK: Working (Paper F4)

    /// Paper F4 "Working (capture)": the on-site timer with Pause, the four capture tiles, then
    /// what the tech wrote down last. 16 apart, as Paper spaces them.
    private func workingLead(_ job: JobRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            onSiteTimerCard(job)
            captureTiles(job)
            fieldDocumentsPanel(job)
            whatYouFound(job)
        }
    }

    /// Live estimates & invoice summary right inside Field Mode Working so the tech sees status,
    /// totals, and one-tap Show without leaving the visit flow.
    @ViewBuilder private func fieldDocumentsPanel(_ job: JobRecord) -> some View {
        let showEstimates = session.can("estimate.view", feature: "estimates") && !jobEstimates.isEmpty
        let liveInvoices = session.can("invoice.view", feature: "invoicing") ? invoices.filter { $0.status != "void" } : []
        if showEstimates || !liveInvoices.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                JobPanelLabel(title: "Estimates & invoice")
                VStack(spacing: 0) {
                    if showEstimates {
                        ForEach(jobEstimates) { estimate in
                            let tone = StatusWord.documentTone(estimate.status) ?? .unscheduled
                            let hasOptions = !(estimate.options ?? []).isEmpty
                            let amount: String = hasOptions ? "Options" : (paperLinesTotal(estimate.lines).map { money($0, currency: estimate.lines.first?.unitPrice.currency ?? "USD") } ?? "—")
                            let canShow = TechJobFlow.canShow(estimate, can: techAbilities) && canOpenCustomerView
                            HStack(spacing: 10) {
                                Button { openEstimate = OpenedEstimate(id: estimate.id, present: false) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(estimate.title)
                                            .font(Theme.font(15, weight: .medium))
                                            .foregroundStyle(Theme.foreground)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            StatusGlyph(tone: tone, label: "", size: 10).accessibilityHidden(true)
                                            Text("\(estimate.status.statusLabel) \u{00B7} \(amount)")
                                                .font(Theme.font(13)).monospacedDigit()
                                                .foregroundStyle(Theme.muted)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PressStyle())
                                if canShow {
                                    Button { openEstimate = OpenedEstimate(id: estimate.id, present: true) } label: {
                                        Text("Show").paperButton(.compact, tone: .quiet)
                                    }
                                    .buttonStyle(PressStyle())
                                    .accessibilityLabel("Show \(estimate.title) to customer")
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .frame(minHeight: 54)
                        }
                    }
                    ForEach(liveInvoices) { inv in
                        let due = TechJobFlow.due(inv)
                        let amount = inv.status == "draft" ? paperLinesTotal(inv.lines) : due
                        let label = inv.status == "paid" || (inv.status == "issued" && due == 0)
                            ? "Paid"
                            : amount.map { money($0, currency: inv.currency) } ?? "—"
                        let tone = StatusWord.documentTone(inv.status) ?? .unscheduled
                        Button { reviewInvoiceID = inv.id } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(jobInvoiceReference(inv.id))
                                        .font(Theme.font(15, weight: .medium)).monospacedDigit()
                                        .foregroundStyle(Theme.foreground)
                                    HStack(spacing: 6) {
                                        StatusGlyph(tone: tone, label: "", size: 10).accessibilityHidden(true)
                                        Text(inv.status.statusLabel)
                                            .font(Theme.font(13)).foregroundStyle(Theme.muted)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(label)
                                    .font(Theme.moneyFont(.line))
                                    .foregroundStyle(Theme.foreground)
                                PaperChevron()
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .frame(minHeight: 54)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowPressStyle())
                    }
                }
                .panelBackground(cornerRadius: Theme.cardRadius)
            }
            .accessibilityIdentifier("job-field-documents")
        }
    }

    /// Paper F4's timer card: "On site" over the time since the arrival tap at 34 Bold, counting
    /// by the second, and Pause as a brand-surface pill. Pause opens the same pause sheet as the
    /// menu, and shows only when the server allows the move. The count runs from the arrival tap,
    /// never from the schedule; a missing tap is named.
    private func onSiteTimerCard(_ job: JobRecord) -> some View {
        let since = JobFiltering.date(job.arrivedAt) ?? JobFiltering.date(job.startedAt)
        let queued = outbox.pendingStatus(for: job.id) != nil
        let canPause = availableTransitions(job).contains("paused")
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                                  : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text("On site").font(Theme.font(14)).foregroundStyle(Theme.muted)
                if let since {
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        Text(JobOnSiteClock.timer(arrived: since, now: context.date))
                            .font(Theme.font(34, weight: .bold)).tracking(-0.36).monospacedDigit()
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .accessibilityLabel(JobHours.duration(context.date.timeIntervalSince(since)))
                    }
                } else {
                    Text(queued ? "Waiting to sync" : "Arrival not recorded")
                        .font(Theme.font(17, weight: .semibold)).foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("job-on-site-timer")
            if canPause {
                Button { runTransition("paused") } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "pause").font(.system(size: 15, weight: .medium))
                            .accessibilityHidden(true)
                        Text("Pause").lineLimit(1)
                    }
                    .paperButton(.card, tone: .quiet)
                }
                .buttonStyle(PressStyle())
                .disabled(busy)
                .accessibilityLabel("Pause job")
                .accessibilityHint("Asks why, and when to come back")
                .accessibilityIdentifier("job-pause")
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelBackground(cornerRadius: Theme.cardRadius)
    }

    /// Paper F4's capture tiles, two by two: Photo, Voice note, Part or labor, Checklist. Each
    /// opens what the Tools grid opened for it; the line under the word is what the job already
    /// has. At accessibility sizes they stack so every word stays whole.
    private func captureTiles(_ job: JobRecord) -> some View {
        let canCapture = session.can("job.edit", feature: "jobs")
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                               : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return VStack(alignment: .leading, spacing: 12) {
            row {
                JobCaptureTile(title: "Photo", symbol: "camera", detail: photoTileDetail,
                               enabled: canCapture && UIImagePickerController.isSourceTypeAvailable(.camera),
                               hint: "Opens the camera and adds the photo to this job",
                               identifier: "job-tool-photo") { openFieldCamera(stage: defaultFieldPhotoStage) }
                JobCaptureTile(title: "Voice note", symbol: "mic", detail: "Say what you found",
                               enabled: session.can("job.note", feature: "jobs"),
                               hint: "Opens the note and starts listening",
                               identifier: "job-tool-note") { openVoiceNote() }
            }
            .fixedSize(horizontal: false, vertical: true)
            row {
                JobCaptureTile(title: "Part or labor", symbol: "plus.square", detail: partsTileDetail,
                               enabled: canAddPart,
                               hint: "Adds price book items to the job's draft invoice",
                               identifier: "job-tool-add-part") { Task { await addPart() } }
                JobCaptureTile(title: "Checklist", symbol: "checkmark.circle", detail: checklistTileDetail(job),
                               hint: "Opens this visit's checklist",
                               identifier: "job-tool-checklist") { showChecklist = true }
            }
            .fixedSize(horizontal: false, vertical: true)
            // Beyond Paper F4's four: another estimate and the job's files are one tap while working.
            row {
                JobCaptureTile(title: "Estimate", symbol: "doc.badge.plus", detail: estimateTileDetail,
                               enabled: session.can("estimate.create", feature: "estimates") || session.can("estimate.view", feature: "estimates"),
                               hint: session.can("estimate.create", feature: "estimates") ? "Starts a new estimate for this job" : "Opens the job's estimates",
                               identifier: "job-tool-estimate") {
                    if session.can("estimate.create", feature: "estimates") { buildEstimate() } else { withMotion(.snappy) { selectedTab = "Money" } }
                }
                JobCaptureTile(title: "Photos and files", symbol: "photo.on.rectangle", detail: "Videos, library, PDFs",
                               enabled: canCapture,
                               hint: "Opens the job's photos, videos and documents",
                               identifier: "job-tool-files") { openPhotos() }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Add another" once the job has one; how many it has is on Money.
    private var estimateTileDetail: String {
        guard estimatesLoaded, !estimatesFailed, !jobEstimates.isEmpty else { return "Build one for this job" }
        return "\(jobEstimates.count) on this job \u{00B7} add another"
    }

    /// "4 added": the visit's photos on the first page read, plus any still on this phone.
    private var photoTileDetail: String {
        guard liveMediaCountContext != nil, liveMediaCountContext == mediaCountContext, mediaCount != nil else {
            return "Add to this job"
        }
        let waiting = pendingMedia.items.filter { $0.jobID == jobId && $0.kind == "photo" && !$0.isSignature }.count
        let total = mediaPhotos.count + webPhotos.count + waiting
        if total == 0 { return "None yet" }
        return "\(total)\(mediaHasMore ? "+" : "") added"
    }

    /// "2 items · $340.00": what is on the job's bill so far (the draft, else the completion invoice).
    private var partsTileDetail: String {
        guard session.can("invoice.view", feature: "invoicing"),
              let bill = invoices.first(where: { $0.status == "draft" }) ?? WrapUpList.billingInvoice(invoices),
              !bill.lines.isEmpty else { return "From the price book" }
        let items = bill.lines.itemCountText
        guard let total = paperLinesTotal(bill.lines) else { return items }
        return "\(items) \u{00B7} \(money(total, currency: bill.currency))"
    }

    /// "5 of 8 done" for the checklist under way on this phone.
    private func checklistTileDetail(_ job: JobRecord) -> String {
        if ChecklistFeature.isOn(session) { return checklists.tileDetail }
        guard let run = JobChecklistStore.run(jobID: job.id, session: session),
              let template = ChecklistTemplates.template(run.templateID), !template.items.isEmpty else {
            return "Start one for this visit"
        }
        return "\(run.doneCount(template)) of \(template.items.count) done"
    }

    /// Paper F4 "What you found": this person's latest note on the job at 17 Medium. It opens the
    /// notes. Paper's "Drafted from your voice note" line is left out: a note doesn't record how
    /// it was written. Nothing shows until there is a note.
    @ViewBuilder private func whatYouFound(_ job: JobRecord) -> some View {
        let mine = notes.filter { $0.jobId == job.id && $0.authorUserId == session.user?.id }
        if let latest = mine.max(by: { $0.createdAt < $1.createdAt }) {
            VStack(alignment: .leading, spacing: 8) {
                JobPanelLabel(title: "What you found")
                Button { openNoteTool() } label: {
                    Text(latest.body)
                        .font(Theme.font(17, weight: .medium)).lineSpacing(2)
                        .foregroundStyle(Theme.foreground)
                        .multilineTextAlignment(.leading)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 6)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 16)
                        .panelBackground(cornerRadius: Theme.cardRadius)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Opens the job's notes")
                .accessibilityIdentifier("job-what-you-found")
            }
        }
    }

    /// The Voice note tile: keeps Field Mode open when listening on site, otherwise opens Activity's field.
    private func openVoiceNote() {
        if !inFieldNow {
            activityFilter = "All"
            withMotion(.snappy) { selectedTab = "Activity" }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(inFieldNow ? 50 : 350))
            guard !dictation.isListening, (inFieldNow || selectedTab == "Activity") else { return }
            // Paper F4A: the recording shows on its own sheet; the words still fill the note draft.
            voiceNoteBefore = note
            voiceNoteDiscarded = false
            voiceNoteStarted = Date()
            await dictation.start(draft: note, isOffline: session.isOffline) { note = $0 }
            // No microphone or speech access: open the note sheet / Activity so the user sees Settings.
            if dictation.isListening { showVoiceNote = true }
            else if inFieldNow { showFieldNoteSheet = true }
        }
    }

    /// Photos filed under a stage: the visit's first page from the server plus any still on this
    /// phone. Nil while unknown (not read yet, or none on the first page of a longer list).
    private func stagedPhotoCount(_ tag: String) -> Int? {
        guard mediaCount != nil else { return nil }
        let stored = mediaPhotos.filter { $0.tags.contains(tag) }.count
        let waiting = pendingMedia.items.filter { $0.jobID == jobId && $0.kind == "photo" && !$0.isSignature && $0.tags.contains(tag) }.count
        if stored + waiting == 0, mediaHasMore { return nil }
        return stored + waiting
    }

    /// OnSite.dc.html "Before you wrap up": one list for the panel and the bar's count.
    private var wrapUpRows: [WrapUpRow] {
        let canViewInvoices = session.can("invoice.view", feature: "invoicing")
        return WrapUpList.rows(.init(
            beforePhotos: stagedPhotoCount("Before"),
            afterPhotos: stagedPhotoCount("After"),
            estimates: estimatesLoaded && !estimatesFailed ? jobEstimates : nil,
            invoices: canViewInvoices && invoicesLoaded && !invoicesFailed ? invoices : nil,
            closeout: closeout))
    }

    /// What's on the job's bill so far (the draft, else the completion invoice); Add opens the
    /// price book on a draft. Lines don't say which are parts or where they came from (BYR-1599).
    @ViewBuilder private var partsPanel: some View {
        if session.can("invoice.view", feature: "invoicing"),
           let bill = invoices.first(where: { $0.status == "draft" }) ?? WrapUpList.billingInvoice(invoices), !bill.lines.isEmpty {
            let editable = InvoiceRevisionWords.linesEditable(status: bill.status, flagOn: session.isFeatureOn(InvoiceRevisionWords.flag))
                && session.can("invoice.edit", feature: "invoicing")
            // Paper 21 "Line items": the count at the label's trailing edge, "Add from price book or
            // custom" as its own 48pt row, the lines in one card (the line at 16 Medium over its
            // quantity and price), then the total in a card of its own at 22 Bold. Quantities are
            // changed in the invoice's editor, which the add row opens.
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Line items")
                        .font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.muted)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text(bill.lines.itemCountText)
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 4)
                if editable {
                    Button { partsInvoice = bill } label: {
                        HStack(spacing: 8) {
                            PaperIcon(.plusLight, size: 18, color: Theme.muted)
                            Text(bill.status == "draft" ? "Add from price book or custom" : "Add or change a line")
                                .font(Theme.font(16)).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("job-parts-add")
                }
                JobPanel {
                    ForEach(bill.lines.charges) { line in
                        lineItemRow(line, edit: editable ? { partsInvoice = bill } : nil)
                    }
                }
                if let total = paperLinesTotal(bill.lines) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(bill.lines.salesTaxLines) { line in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(line.description)
                                Spacer(minLength: 8)
                                Text(money(paperLinesTotal([line]) ?? 0, currency: bill.currency)).monospacedDigit()
                            }
                            .font(Theme.font(15)).foregroundStyle(Theme.muted)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("Total").font(Theme.font(16, weight: .semibold)).foregroundStyle(Theme.foreground)
                            Spacer(minLength: 8)
                            Text(money(total, currency: bill.currency))
                                .font(Theme.font(22, weight: .bold)).monospacedDigit().tracking(-0.2)
                                .foregroundStyle(Theme.foreground)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panelBackground(cornerRadius: Theme.cardRadius)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("job-parts-total")
                }
            }
        }
    }

    /// One line of the job's bill: clean tappable row with source, quantity × unit (or "each" at 1),
    /// right-aligned tabular line total, and a subtle chevron when editable.
    private func lineItemRow(_ line: FieldLine, edit: (() -> Void)? = nil) -> some View {
        let each = money(line.unitPrice.amount, currency: line.unitPrice.currency)
        let amount = JobInvoiceLineRows.amount(line).map { money($0, currency: line.unitPrice.currency) }
        let source = line.source?.priceBookItemId != nil ? "Price book" : "Custom"
        let detail = line.quantity == 1 ? "\(source) \u{00B7} \(each) each" : "\(source) \u{00B7} \(line.quantity) \u{00D7} \(each)"
        let row = HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.description).font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(Theme.font(13)).monospacedDigit().foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(amount ?? "—")
                .font(Theme.moneyFont(.line))
                .foregroundStyle(Theme.foreground)
            if edit != nil { PaperChevron() }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.description), quantity \(line.quantity)\(amount.map { ", \($0)" } ?? "")")

        return Group {
            if let edit {
                Button(action: edit) { row }
                    .buttonStyle(RowPressStyle())
                    .accessibilityHint("Opens the line editor to change or remove this line")
            } else {
                row
            }
        }
    }

    /// Each wrap-up row goes where its fact is made; a done row opens it to look again.
    private func openWrapUpRow(_ row: WrapUpRow) {
        if !row.done { wrapUpTapArmed = true }
        let bill = WrapUpList.billingInvoice(invoices)
        switch row.step {
        case .beforePhotos: row.done ? openPhotos() : openCapture(.camera(stage: "Before"))
        case .afterPhotos: row.done ? openPhotos() : openCapture(.camera(stage: "After"))
        case .diagnosisNote: openNoteTool()
        case .approval:
            if !row.done, let step = nextStep {
                switch step {
                case .showEstimate, .presentEstimates: run(step); return
                default: break
                }
            }
            withMotion(.snappy) { selectedTab = "Money" }
        case .signature:
            // The signature is taken on the invoice, which holds its lines revision.
            if let bill { documentInvoiceID = bill.id } else { Task { if let created = await createInvoice() { documentInvoiceID = created.id } } }
        case .payment:
            guard let bill else { run(.createInvoice); return }
            if bill.status == "draft" { reviewInvoiceID = bill.id; return }
            if !row.done, let due = TechJobFlow.due(bill), due > 0, session.can("invoice.payment.create", feature: "payments") {
                run(.collect(invoiceID: bill.id, due: due, currency: bill.currency))
            } else {
                reviewInvoiceID = bill.id
            }
        case .server(let item):
            if item.done || item.kind == "acknowledgement" { showWrapUp = true } else { openCloseoutItem(item) }
        }
    }

    /// Routes a server closeout rule to what satisfies it, by its next action, then its kind.
    private func openCloseoutItem(_ item: CloseoutChecklistItem) {
        switch item.nextAction {
        case "add_job_note": openNoteTool()
        case "add_job_photo": openCapture(.camera(stage: nil))
        default:
            switch item.kind {
            case "notes": openNoteTool()
            case "photos": openCapture(.camera(stage: nil))
            default: showWrapUp = true
            }
        }
    }

    /// Add part works on the job's draft invoice; an issued one can't change, so it opens instead.
    private var canAddPart: Bool {
        guard invoicesLoaded, !invoicesFailed, session.can("invoice.view", feature: "invoicing") else { return false }
        let live = invoices.filter { $0.status != "void" }
        if live.contains(where: { $0.status == "draft" }) { return session.can("invoice.edit", feature: "invoicing") }
        if !live.isEmpty { return true }
        return session.can("invoice.create", feature: "invoicing") && session.can("invoice.edit", feature: "invoicing")
    }

    private func addPart() async {
        let live = invoices.filter { $0.status != "void" }
        if let draft = live.first(where: { $0.status == "draft" }) { partsInvoice = draft; return }
        if let existing = live.first(where: { $0.origin == "job_completion" }) ?? live.first {
            if InvoiceRevisionWords.linesEditable(status: existing.status, flagOn: session.isFeatureOn(InvoiceRevisionWords.flag)),
               session.can("invoice.edit", feature: "invoicing") {
                partsInvoice = existing
            } else {
                documentInvoiceID = existing.id
            }
            return
        }
        if session.can("estimate.create", feature: "estimates"),
           session.can("estimate.view", feature: "estimates"),
           let draftEstimate = jobEstimates.first(where: { $0.status == "draft" }) {
            fieldEditEstimate = draftEstimate
            return
        }
        // No invoice or draft estimate yet: the job's completion draft, through the same idempotent command as Create invoice.
        guard let created = await createInvoice() else { return }
        if created.status == "draft" { partsInvoice = created } else { documentInvoiceID = created.id }
    }

    private func detailsGroup(_ job: JobRecord) -> some View {
        JobPanel(dividers: false) {
        VStack(alignment: .leading, spacing: 0) {
            // The visit's time and the job number are said once, in the header (chip and eyebrow).
            DisclosureGroup {
                if let created = JobFiltering.date(job.createdAt) {
                    PaperDetailRow("Booked", value: created.formatted(.dateTime.month(.abbreviated).day().year()))
                }
                // JH-02: drive and on-site time from the visit steps, live each minute while open (JH-04).
                TimelineView(.everyMinute) { context in
                    if let hours = JobHours.make(job, now: context.date) {
                        PaperDetailRow(label: "Time") {
                            Text(hours.line).font(hours.hasDuration ? Theme.monoFont(15, weight: .medium) : Theme.font(15, weight: .medium))
                        }
                    }
                }
            } label: {
                // The whole row toggles, 44pt tall; the bare title was a 25pt target.
                Text("More job details")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .font(Theme.font(15, weight: .medium))
            .tint(Theme.foreground)
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        }
    }

    /// Money: the job's estimates, then its invoices. Each paper shows its own amount once; what's
    /// owed across them is on Overview and in the bar, never repeated in a header.
    private func moneyContent(_ job: JobRecord) -> some View {
        // Paper 23 and 24: what the estimates add up to, the estimates in one card, then the
        // invoices; 22 between the sections.
        VStack(alignment: .leading, spacing: 22) {
            estimatesContent(job)
            invoiceContent(job)
            // With no estimate to sit beside, Customer view keeps its own one-row card so the door
            // is on Money whatever the job holds (the Share circle opens the same view).
            if customerDoor == .ownCard { JobPanel { showToCustomerRow } }
        }
    }

    /// Paper 23 "Estimates": the totals card (waiting on the customer, approved, "Build an
    /// estimate"), then every estimate as a row of one card, "Add an estimate" as its last row.
    private func estimatesContent(_ job: JobRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !session.can("estimate.view", feature: "estimates") {
                PaperEmptyState(symbol: "lock", title: "Estimates are off for your role", message: "Ask your office for access to estimates.")
            } else {
                let unavailable = estimateRead?.unavailableIDs ?? []
                let count = jobEstimates.count + unavailable.count
                // Paper: the totals card sits 22 over the "Estimates" label.
                estimateSummaryCard.padding(.bottom, 14)
                // Paper 23: "Estimates · 3" with a brand plus at its trailing edge (said "Add estimate").
                JobPanelLabel(title: "Estimates", count: count > 1 ? "\(count)\(documents.canLoadMoreEstimates ? " loaded" : "")" : nil,
                              actionTitle: session.can("estimate.create", feature: "estimates") ? (preparingEstimate ? "Preparing…" : "Add estimate") : nil,
                              actionSymbol: "plus", actionTint: Theme.foreground,
                              actionIdentifier: "job-add-estimate", action: buildEstimate)
                if estimatesPending {
                    SkeletonRows(count: 2, leading: false, inset: 0)
                } else if estimateRead?.isComplete == true && count == 0 {
                    PaperEmptyState(symbol: "doc.text", title: "No estimates on this job",
                                    message: "Build one from the price book.")
                }
                if count > 0 { estimateRowsCard(unavailable) }
                if let failure = estimateAdder.failure {
                    ErrorBanner(message: failure, outer: 0).accessibilityIdentifier("job-estimate-add-to-invoice-error")
                }
                if let error = documents.estimatePageError, error != documentReadIssue {
                    // The shared banner, in place of a loose line and a bare text button.
                    ErrorBanner(message: error,
                                action: !documents.canLoadMoreEstimates || documents.estimatePageNeedsRefresh
                                    ? ErrorBanner.Action(title: String(localized: "Try again")) { await loadJobEstimates(job) } : nil,
                                actionIdentifier: "job-retry-estimates", outer: 0)
                }
                if documents.canLoadMoreEstimates && !documents.estimatePageNeedsRefresh {
                    Button(documents.estimatePageError == nil ? "Load more estimates" : "Try loading estimates again") {
                        Task { await loadNextJobEstimates(job) }
                    }
                    .disabled(documents.loadingEstimatePage)
                    .accessibilityIdentifier("job-load-more-estimates")
                }
            }
        }
        .task(id: "\(job.id)|\(job.organizationId)|\(job.customerId)|\(job.estimateId ?? "")") {
            let target = scope(for: job)
            if !documents.isLoadingEstimates(for: target) &&
                (estimateRead?.scope != target || (!estimatesLoaded && documents.estimatePageError == nil)) {
                await loadJobEstimates(job)
            }
        }
    }

    /// Paper 23's totals card; nothing when no estimate has an amount to add up yet.
    @ViewBuilder private var estimateSummaryCard: some View {
        // Totals only. Adding is the section's + (and the bar's +); a card that held nothing but
        // "N estimates have pricing options" is left out, since each row already says its options.
        Group {
            if let summary = JobEstimateSummary(records: jobEstimates, complete: estimateRead?.isComplete == true, accepted: acceptedEstimates),
               !summary.amounts.isEmpty || summary.approvedUnavailable {
                JobEstimateSummaryCard(summary: summary)
            }
        }
        // An approved estimate with options (or one that does not say) proves its amount only by
        // the customer's acceptance receipt: read it so "Approved" shows the real total.
        .task(id: jobEstimates.filter(JobEstimateSummary.needsReceipt).map { "\($0.id):\($0.currentRevisionNumber ?? 0)" }.joined(separator: ",")) {
            for record in jobEstimates where JobEstimateSummary.needsReceipt(record) && acceptedEstimates[record.id]?.matches(record) != true {
                guard let receipt = await api.jobEstimateAccepted(record), !Task.isCancelled else { continue }
                acceptedEstimates[record.id] = receipt
            }
        }
    }

    /// Paper 23: the job's estimates as rows of one card (status mark, title, "Sent · Waiting on
    /// customer", amount), then "Add an estimate" in brand text as the card's last row.
    private func estimateRowsCard(_ unavailable: [String]) -> some View {
        JobPanel {
            ForEach(jobEstimates) { estimate in
                NavigationLink { EstimateDetailView(id: estimate.id, jobID: jobId).thorbisBackButton() } label: {
                    JobDocumentRow(estimate: estimate, fresh: estimateRead?.freshIDs.contains(estimate.id) == true)
                        .asJobEstimateCard().onWell()
                }
                .buttonStyle(RowPressStyle())
                .accessibilityIdentifier("job-estimate-\(estimate.id)")
                .disabled(estimateRead?.freshIDs.contains(estimate.id) != true)
                if canAddToInvoice(estimate), let invoice = jobInvoiceForEstimates {
                    EstimateAddToInvoiceRow(estimate: estimate, adder: estimateAdder) {
                        invoiceOffer = EstimateInvoiceOffer(estimate: estimate, invoice: invoice)
                    }
                }
            }
            ForEach(unavailable, id: \.self) { id in
                JobDocumentRow(reference: "EST-\(RecordReference.tail(id))", title: "Estimate unavailable",
                               status: "unavailable", amount: nil, fresh: false).asJobEstimateCard().onWell()
                    // A container keeps the id on the row itself; without one it lands on each text.
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("job-estimate-unavailable-\(id)")
            }
            // The estimates' customer door (it was More › Show estimates): after the estimates it
            // hands over, before "Add an estimate".
            if customerDoor == .inEstimatesCard { showToCustomerRow }
        }
    }

    /// "Show to customer": the one customer row on Money. With estimates it hands them over in the
    /// locked Customer view (it was "Show estimates"); with none it opens that view's home (it was
    /// "Customer view", which stays in •••).
    private var showToCustomerRow: some View {
        let start = customerDoor.start
        return customerDoorRow(title: "Show to customer", symbol: "iphone",
                               spokenHint: "Hands the phone to the customer",
                               identifier: "job-money-customer-view") { openCustomerView(start) }
    }

    /// One customer door on the Money section: 56 tall, its mark in the status column, the hint
    /// under the words, behind the same Customer view gate as every other door.
    private func customerDoorRow(title: String, symbol: String, spokenHint: String,
                                 identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Theme.foreground).frame(width: 20)
                    .accessibilityHidden(true)
                Text(title).font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(!canOpenCustomerView)
        .opacity(canOpenCustomerView ? 1 : 0.4)
        .accessibilityElement(children: .combine)
        .accessibilityHint(spokenHint)
        .accessibilityIdentifier(identifier)
    }

    private func scope(for job: JobRecord) -> JobDocumentScope? {
        guard job.id == jobId, job.organizationId == session.activeOrganization?.id else { return nil }
        return JobDocumentScope(jobID: job.id, organizationID: job.organizationId,
                                customerID: job.customerId, originEstimateID: job.estimateId)
    }

    private func overviewDocumentIsCurrent(_ route: OverviewJobDocumentRoute) -> Bool {
        guard route.authority.isCurrent(api: api, session: session),
              documentGeneration == session.generation,
              session.can("job.view", feature: "jobs"), let job,
              scope(for: job) == route.scope else { return false }
        switch route.kind {
        case .estimate: return session.can("estimate.view", feature: "estimates")
        case .invoice: return session.can("invoice.view", feature: "invoicing")
        }
    }

    private func openOverviewInvoice(_ invoice: InvoiceRecord, job: JobRecord) {
        guard session.can("job.view", feature: "jobs"), session.can("invoice.view", feature: "invoicing"),
              overviewInvoicesAuthority?.isCurrent(api: api, session: session) == true,
              documentGeneration == session.generation, let scope = scope(for: job),
              let read = invoiceRead, read.scope == scope, read.freshIDs.contains(invoice.id),
              scope.contains(invoice),
              let authority = CustomerHandoffExitAuthority.capture(api: api, session: session) else { return }
        selectedInvoiceID = invoice.id
        overviewDocument = OverviewJobDocumentRoute(documentID: invoice.id, kind: .invoice, scope: scope, authority: authority)
    }

    private var documentReadIssue: String? {
        if estimateRead?.issue != nil && invoicesFailed { return "Couldn't load all estimates and invoices for this job." }
        return estimateRead?.issue ?? invoiceRead?.issue
    }

    private func loadJobEstimates(_ job: JobRecord) async {
        guard session.can("estimate.view", feature: "estimates"), let scope = scope(for: job),
              let authority = CustomerHandoffExitAuthority.capture(api: api, session: session) else {
            overviewEstimatesAuthority = nil
            documents.clearEstimates()
            return
        }
        let generation = session.generation
        let retain = overviewEstimatesAuthority?.isCurrent(api: api, session: session) == true && documentGeneration == session.generation
        let published = await documents.loadFirstEstimatePage(scope: scope, api: api, retainExisting: retain) {
            authority.isCurrent(api: api, session: session) && session.generation == generation && session.activeOrganization?.id == scope.organizationID &&
                self.job.flatMap { self.scope(for: $0) } == scope
        }
        guard session.generation == generation, authority.isCurrent(api: api, session: session), published else { return }
        overviewEstimatesAuthority = authority
    }

    private func loadNextJobEstimates(_ job: JobRecord) async {
        guard session.can("estimate.view", feature: "estimates"), let scope = scope(for: job),
              let authority = CustomerHandoffExitAuthority.capture(api: api, session: session) else { return }
        let generation = session.generation
        let published = await documents.loadNextEstimatePage(scope: scope, api: api) {
            authority.isCurrent(api: api, session: session) && session.generation == generation && session.activeOrganization?.id == scope.organizationID &&
                self.job.flatMap { self.scope(for: $0) } == scope
        }
        guard session.generation == generation, authority.isCurrent(api: api, session: session), published else { return }
        overviewEstimatesAuthority = authority
    }

    private func invoiceContent(_ job: JobRecord) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            #if DEBUG
            if PaperPreview.isJobDocumentsPreview, ProcessInfo.processInfo.arguments.contains("--paper-preview-create-invoice") {
                Text("Create requests: \(PaperPreviewProtocol.sampleCompletionCreates)")
                    .accessibilityIdentifier("preview-create-invoice-count")
                Text(creatingInvoice ? "Pending" : "Finished")
                    .accessibilityIdentifier("preview-create-invoice-state")
            }
            if previewOverviewPaymentHold {
                Text("Preview payment loading").accessibilityIdentifier("job-overview-payment-hold")
            }
            if PaperPreview.isJobDocumentsPreview,
               ProcessInfo.processInfo.arguments.contains("--paper-preview-overview-hold-reload") {
                // A revised authority: the cards go stale until the reload re-reads them.
                if let gate = previewOverviewReload {
                    Button("Finish preview reload") { gate.finish() }
                        .accessibilityIdentifier("job-overview-resume")
                } else {
                    Button("Preview revalidate") { Task { PaperPreviewProtocol.reviseSampleAuthority(); await session.revalidate() } }
                        .accessibilityIdentifier("job-overview-revalidate")
                }
            }
            #endif
            if !session.can("invoice.view", feature: "invoicing") {
                emptyCard("Invoice access is unavailable.")
            } else if !invoicesLoaded {
                SkeletonRows(count: 3, leading: false, inset: 0)
            } else if invoices.isEmpty && !invoicesFailed {
                VStack(alignment: .leading, spacing: 8) {
                    JobPanelLabel(title: "Invoices")
                    if session.can("invoice.create", feature: "invoicing") || (job.estimateId != nil && session.can("invoice.create", feature: "progress_billing")) {
                        JobPanel {
                            if session.can("invoice.create", feature: "invoicing") {
                                Button { run(.createInvoice) } label: {
                                    PaperMenuRow(creatingInvoice ? "Creating…" : "Create invoice", symbol: "doc.plaintext",
                                                 subtitle: "Review the invoice lines before sending", filled: true)
                                }
                                .buttonStyle(RowPressStyle())
                                .accessibilityIdentifier("job-create-invoice")
                                .disabled(creatingInvoice)
                            }
                            if job.estimateId != nil, session.can("invoice.create", feature: "progress_billing") {
                                Button { showDeposit = true } label: {
                                    PaperMenuRow("Request a deposit", symbol: "banknote", subtitle: "Bill part up front from the approved estimate", filled: true)
                                }
                                .buttonStyle(RowPressStyle())
                            }
                        }
                    }
                    if !session.can("invoice.create", feature: "invoicing") {
                        Text("No invoice yet").font(Theme.font(15)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    JobPanelLabel(title: "Invoices", count: invoices.count > 1 ? "\(invoices.count)" : nil)
                    // Paper 23 and 24: each invoice is a card of its own.
                    ForEach(invoices) { invoice in
                        invoiceCard(invoice, job: job)
                    }
                }
                // Paper 24 "Line items": the one invoice's lines, 22 under its card.
                if invoices.count == 1 { partsPanel.padding(.top, 7) }
                // Paper 24 "Payments": what has been paid on the invoice.
                invoicePaymentsSection.padding(.top, 7)
                // Paper 24 "Activity": the invoice's own trail (created, sent), when the job has one
                // invoice and this person may read it. The section stays out when the read is refused.
                if invoices.count == 1, let invoice = invoices.first, invoiceRead?.freshIDs.contains(invoice.id) == true {
                    RecordActivitySection(recordType: "invoice", recordID: invoice.id)
                }
            }
        }
    }

    /// The step that collects this invoice here, when it has a balance this person may take.
    private func directPaymentStep(_ invoice: InvoiceRecord, job: JobRecord) -> TechJobStep? {
        guard let scope = scope(for: job) else { return nil }
        return JobInvoiceDirectPayment.step(invoice: invoice, scope: scope, freshIDs: invoiceRead?.freshIDs ?? [],
                                            canCollect: session.can("invoice.payment.create", feature: "payments"))
    }

    /// Money's Collect payment pill. The payment details load first; the sheet opens only if the
    /// person is still on Money on this screen when they arrive, and the pills stay busy until then.
    private func collectFromMoney(_ step: TechJobStep) {
        guard case .collect = step else { run(step); return }
        guard !overviewPaymentRefreshing else { return }
        overviewPaymentRefreshing = true
        let navigationRevision = overviewNavigationRevision
        run(step, current: { selectedTab == "Money" && overviewNavigationRevision == navigationRevision }) {
            overviewPaymentRefreshing = false
        }
    }

    /// Paper 24: an invoice with a balance to collect is the balance card ("INV-002209 · Balance due",
    /// its status pill, the balance at 34 Bold, then Collect payment). Any other invoice is Paper
    /// 23's row (the reference over "Paid · $524.88", a chevron). Either opens the invoice; its
    /// lines and totals fold out under it.
    private func invoiceCard(_ invoice: InvoiceRecord, job: JobRecord) -> some View {
        let fresh = invoiceRead?.freshIDs.contains(invoice.id) == true
        let reference = jobInvoiceReference(invoice.id)
        let step = directPaymentStep(invoice, job: job)
        let due = step == nil ? nil : TechJobFlow.due(invoice)
        // The card opens the invoice only from a read made under the authority still in force, and
        // the opened invoice retires when the session or authority changes (as Overview's money rows did).
        let current = overviewInvoicesAuthority?.isCurrent(api: api, session: session) == true
        return JobPanel {
            Button {
                openOverviewInvoice(invoice, job: job)
            } label: {
                if let due {
                    JobInvoiceBalanceHeader(reference: reference,
                                            kind: invoice.isDeposit ? "Deposit" : nil,
                                            status: invoice.status, amount: money(due, currency: invoice.currency),
                                            amountPaid: invoice.amountPaid)
                        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 16)
                } else {
                    JobDocumentRow(invoice: invoice, fresh: fresh, invoiceReference: reference).onWell()
                }
            }
            .buttonStyle(RowPressStyle())
            .accessibilityIdentifier("job-invoice-\(invoice.id)")
            .disabled(!fresh || !current)
            .jobPanelJoinsNext(step != nil)
            if let step {
                // Paper 24: Collect payment is a quiet button in the invoice's card.
                Button { collectFromMoney(step) } label: {
                    HStack(spacing: 8) {
                        PaperIcon(.jobCard, size: 18, color: Theme.foreground)
                        Text("Collect payment")
                    }
                    .paperButton(.card, tone: .quiet, fills: true)
                        .padding(.horizontal, 18).padding(.bottom, 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
                // One invoice: "Collect payment", as Money's bar named it (which invoice is the hint).
                // Several: each pill names its invoice.
                .accessibilityLabel(invoices.count == 1 ? "Collect payment" : "Collect payment for invoice \(reference)")
                .accessibilityHint(invoices.count == 1 ? "For invoice \(reference)" : "")
                .accessibilityIdentifier("job-invoice-collect-\(invoice.id)")
                .disabled(overviewPaymentRefreshing)
            }
            if !invoice.lines.isEmpty, fresh, invoices.count > 1 {
                JobInvoiceItemsDisclosure(invoice: invoice, reference: reference, startsExpanded: false)
            }
        }
    }

    /// Paper 24 "Payments · 0" with its brand plus: the payments on the job's invoice, once its
    /// history is loaded. The plus collects, like the bar. A job with several invoices keeps each
    /// one's payments on its own screen, where the section can say which invoice it is about.
    @ViewBuilder private var invoicePaymentsSection: some View {
        if invoices.count == 1, let invoice = selectedInvoice, invoice.status != "draft",
           loadedInvoiceModelID == invoice.id, let model = invoicePaymentModel,
           invoiceRead?.freshIDs.contains(invoice.id) == true {
            InvoicePaymentsSection(model: model, invoice: invoice,
                                   onCollectPayment: { _ = presentPayment(for: invoice.id) },
                                   onInvoiceUpdated: { updateInvoice($0) },
                                   invoiceReference: jobInvoiceReference(invoice.id))
        }
    }

    private func jobInvoiceReference(_ id: String) -> String {
        JobInvoiceReferences.reference(for: id, among: invoices.map(\.id))
    }

    private var selectedInvoice: InvoiceRecord? {
        invoiceRead?.preferredInvoice(id: selectedInvoiceID)
    }

    private func updateInvoice(_ updated: InvoiceRecord) {
        documents.replaceInvoice(updated)
    }

    /// Activity filters using the canonical RecordFilterChips control.
    private var activityFilterChips: some View {
        let selection = Binding<String>(
            get: { activityFilter },
            set: { next in withMotion(.snappy) { activityFilter = next } }
        )
        return RecordFilterChips(
            chips: activityFilters.map { .init(id: $0, title: $0, identifier: "activity-filter-\($0.lowercased())") },
            selection: selection,
            hint: "Filters this job's activity",
            inset: 0
        )
    }

    /// Paper 21B Activity: the composer leads, the filter chips under it, then each day as a 13
    /// Semibold label over one card of its entries (photos inline as thumbnails).
    private func activityContent(_ job: JobRecord) -> some View {
        let days = activityDays(job)
        return LazyVStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                if session.can("job.note", feature: "jobs") { composer }
                activityFilterChips
            }
            if days.isEmpty {
                if activityFilter != "All" {
                    PaperEmptyState(symbol: "line.3.horizontal.decrease.circle",
                                    title: "No \(activityFilter.lowercased()) yet",
                                    message: "Nothing in \(activityFilter.lowercased()) has been added to this job.",
                                    actionTitle: "Show all") {
                        withMotion(.snappy) { activityFilter = "All" }
                    }
                } else {
                    PaperEmptyState(symbol: "clock", title: "No activity yet",
                                    message: "Status changes, notes and photos on this job show up here.")
                }
            }
            ForEach(Array(days.enumerated()), id: \.element.day) { _, group in
                VStack(alignment: .leading, spacing: 8) {
                    JobPanelLabel(title: dayTitle(group.day))
                    JobPanel {
                        ForEach(Array(group.entries.enumerated()), id: \.element.id) { position, entry in
                            VStack(alignment: .leading, spacing: 0) {
                                timelineRow(entry, showsDay: false, isFirst: position == 0, isLast: position == group.entries.count - 1)
                                if let offer = entry.offer { offerButton(offer) }
                            }
                        }
                    }
                }
            }
            if trailCursor != nil, activityFilter == "All" || activityFilter == "Status" { earlierActivityButton }
        }
        .task(id: "\(session.generation)|" + invoices.map(\.id).joined(separator: ",")) { await loadInvoiceTrails() }
    }

    /// What can be done about the entry above it, lined up with the entry's words.
    private func offerButton(_ offer: TimelineOffer) -> some View {
        Button { Task { await take(offer) } } label: { Text(offer.label).paperButton(.secondary, tone: .quiet) }
            .buttonStyle(PressStyle())
            .disabled(busy)
            .padding(.leading, 60).padding(.trailing, 16).padding(.bottom, 14)
            .accessibilityIdentifier("activity-offer-\(offer.id)")
    }

    /// Does what the server offered, once, then reads the job and its trail again so the entry and
    /// the button both show what is true now.
    private func take(_ offer: TimelineOffer) async {
        guard !busy else { return }
        if offer.requiresOnline, session.isOffline {
            error = "\(offer.label) needs a signal. Try again when you\u{2019}re back online."
            return
        }
        switch offer.step {
        case .resumeJob(_, let pauseAuditID):
            await progress(.resume(expectedPauseAuditId: pauseAuditID))
        case .undoReschedule(let jobID, let sourceAuditID):
            busy = true
            defer { busy = false }
            do {
                detailRecord.confirmed = try await api.undoFieldReschedule(jobID, sourceAuditId: sourceAuditID)
                committed += 1
                await load()
                await store.refresh(api)
                error = nil
            } catch is CancellationError {} catch {
                // Someone may have moved it since: show what the job says now beside the reason.
                let reason = error.isConnectivityFailure ? "\(offer.label) needs a signal. Try again when you\u{2019}re back online."
                                                         : error.localizedDescription
                await loadTrail(generation: session.generation)
                self.error = reason
            }
        }
    }

    /// The earlier part of a long job's trail.
    private var earlierActivityButton: some View {
        Button { Task { await loadEarlierTrail() } } label: {
            Text("Load earlier activity").paperButton(.card, tone: .quiet, fills: true)
        }
        .buttonStyle(PressStyle())
        .disabled(trailLoadingMore)
        .accessibilityIdentifier("activity-load-earlier")
    }

    private func activityDays(_ job: JobRecord) -> [(day: Date, entries: [TimelineEntry])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: timeline(job, filter: activityFilter)) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { day in (day, grouped[day] ?? []) }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    private func timeLabel(_ date: Date, showsDay: Bool) -> String {
        let calendar = Calendar.current
        guard showsDay, !calendar.isDateInToday(date) else { return date.tradeTime }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// A note, a status change or the day's photos; notes and status open what they're about,
    /// photos open the visit's photos.
    @ViewBuilder
    private func timelineRow(_ entry: TimelineEntry, showsDay: Bool, isFirst: Bool = true, isLast: Bool = true,
                             inset: CGFloat = 16) -> some View {
        let content = timelineRowContent(entry, showsDay: showsDay, isFirst: isFirst, isLast: isLast, inset: inset)
        if !entry.photos.isEmpty || !entry.webPhotos.isEmpty {
            Button { openPhotos() } label: { content }
                .buttonStyle(RowPressStyle())
                .accessibilityHint("Opens the job's photos")
        } else if entry.opensOverview {
            Button { withMotion(.snappy) { selectedTab = "Overview" } } label: { content }
                .buttonStyle(RowPressStyle())
                .accessibilityHint("Opens the recording and transcript on Overview")
        } else {
            // Opens what the entry is about; the row style rule leaves out a chevron on every row.
            if let destination = ActivityDestinationMapping.destination(for: entry.subject) {
                NavigationLink(value: destination.route) { content }
                    .buttonStyle(RowPressStyle())
            } else {
                content
            }
        }
    }

    private func timelineRowContent(_ entry: TimelineEntry, showsDay: Bool, isFirst: Bool, isLast: Bool, inset: CGFloat) -> some View {
        // At accessibility sizes the time goes under the entry; beside it, it ran off the screen.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                  : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        // Paper 21B: the mark in a 32pt disc, what happened at 15 with its time at 13 on the same
        // line, then a note's words in a quiet bubble (radius 14) or the photos as 60pt tiles.
        let isNote = entry.subject.kind == "note"
        let hasNavigableRow = !entry.photos.isEmpty || !entry.webPhotos.isEmpty || entry.opensOverview || ActivityDestinationMapping.destination(for: entry.subject) != nil
        return JobTimelineItem(kind: entry.subject.kind, title: entry.step ?? entry.title, pending: entry.id.hasPrefix("queued-"),
                               isFirst: isFirst, isLast: isLast, verticalPadding: 12, disc: true) {
            VStack(alignment: .leading, spacing: 8) {
                layout {
                    Text(entry.title).font(Theme.font(15)).foregroundStyle(Theme.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(-1)
                    Text(timeLabel(entry.date, showsDay: showsDay))
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize()
                }
                .frame(minHeight: 32)
                if let body = entry.body, !body.isEmpty {
                    // Suppress nested "More" inside navigable rows to avoid competing button controls.
                    if isNote {
                        ExpandableNoteText(text: body, lines: 4, allowsExpand: !hasNavigableRow)
                            .padding(.horizontal, 14).padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    } else {
                        ExpandableNoteText(text: body, lines: 4, allowsExpand: !hasNavigableRow)
                    }
                }
                if !entry.photos.isEmpty {
                    let overflow = max(0, entry.photos.count - 3)
                    HStack(spacing: 8) {
                        ForEach(Array(entry.photos.prefix(3).enumerated()), id: \.element.id) { index, photo in
                            Color.clear.frame(width: 60, height: 60)
                                .overlay(MediaThumbnail(record: photo, authorizationEpoch: thumbnailEpoch))
                                .overlay {
                                    if index == 2 && overflow > 0 { ActivityPhotoOverflowBadge(extra: overflow) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !entry.webPhotos.isEmpty {
                    let overflow = max(0, entry.webPhotos.count - 3)
                    HStack(spacing: 8) {
                        ForEach(Array(entry.webPhotos.prefix(3).enumerated()), id: \.element.id) { index, photo in
                            Color.clear.frame(width: 60, height: 60)
                                .overlay(LegacyCustomerThumbnail(record: photo, jobID: jobId))
                                .overlay {
                                    if index == 2 && overflow > 0 { ActivityPhotoOverflowBadge(extra: overflow) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, inset)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        // One spoken item: when, what happened (and who), then the whole note, never the folded part.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([timeLabel(entry.date, showsDay: showsDay), entry.title, entry.body]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// Paper 21B's composer, at the top of Activity: the note field in one card with the mic, the
    /// camera and the send circle. The camera steps aside once there is something to save.
    private var composer: some View {
        // At accessibility sizes the field stops growing at the second accessibility size, starting
        // at one line and growing to three, with less air; the quick phrases stop at the first.
        let roomy = !typeSize.isAccessibilitySize
        let placeholder = dictation.isListening ? "Listening…" : "Add a note or update…"
        // Paper 21B: one card (radius 14, 50 tall): who is writing as initials on the brand
        // surface, the field, a camera glyph, then the brand send circle. The mic keeps dictation
        // one tap away; the one-tap phrases show once the field is in use.
        return VStack(alignment: .leading, spacing: roomy ? 8 : 4) {
            HStack(alignment: .bottom, spacing: 8) {
                Text(initials(session.user?.name ?? session.user?.email ?? "You"))
                    .font(Theme.font(12, weight: .medium))
                    .foregroundStyle(Theme.subtle)
                    .frame(width: 30, height: 30)
                    .background(Theme.fill, in: Circle())
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .padding(.bottom, 7).padding(.trailing, 6)
                    .accessibilityHidden(true)
                TextField(placeholder, text: $note, prompt: .placeholder(placeholder), axis: .vertical)
                    .font(Theme.font(16))
                    .lineLimit(roomy ? 1...6 : 1...3)
                    .focused($noteFocused)
                    .padding(.vertical, roomy ? 11 : 6)
                    .frame(minHeight: 44)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .accessibilityIdentifier("job-note-field")
                if noteFocused || dictation.isListening || !note.isEmpty { composerDictateButton }
                if !canSaveNote, !busy, session.can("job.edit", feature: "jobs") {
                    Button { openCapture(.camera(stage: nil)) } label: {
                        PaperIcon(.jobCamera, size: 22, color: Theme.subtle)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Add photo")
                    .accessibilityIdentifier("job-composer-camera")
                }
                Button { dictation.stop(); Task { await saveNote() } } label: {
                    Group {
                        if busy { ProgressView() }
                        else { PaperIcon(.jobSend, size: 16, color: canSaveNote ? Theme.onInk : Theme.muted) }
                    }
                    .tint(Theme.onInk)
                    .frame(width: 36, height: 36)
                    .background(canSaveNote || busy ? Theme.ink : Theme.fill, in: Circle())
                    // Paper's circle is 40; the tap target stays 44.
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .disabled(!canSaveNote || busy)
                .accessibilityLabel("Save note")
                .accessibilityIdentifier("job-note-save")
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 3)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            if note.utf16.count > 10_000 {
                FieldProblem(message: "Keep notes under 10,000 characters.")
                    .padding(.horizontal, 4)
            }
            if noteFocused || dictation.isListening || !note.isEmpty {
                QuickNotesRow { phrase in note = NoteDraftText.joined(note, phrase) }
                    .disabled(dictation.isListening)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            if let problem = dictation.problem, problem == .denied {
                PermissionNotice(permission: .microphone, purpose: "dictate notes", message: problem.message)
            } else if let problem = dictation.problem {
                VStack(alignment: .leading, spacing: 4) {
                    Text(problem.message).font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if problem == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Settings") { openURL(url) }
                            .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.foreground)
                            .buttonStyle(PressStyle()).frame(minHeight: 44)
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.horizontal, 4)
            }
        }
    }

    /// The composer's mic: a bare glyph in a 44pt target (brand while listening), so the card stays
    /// Paper's one row.
    private var composerDictateButton: some View {
        Button {
            if dictation.isListening { dictation.stop(); return }
            Task { await dictation.start(draft: note, isOffline: session.isOffline) { note = $0 } }
        } label: {
            Image(systemName: dictation.isListening ? "stop.fill" : "mic")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(dictation.isListening ? Theme.brandText : Theme.subtle)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .symbolEffect(.pulse, isActive: dictation.isListening)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(dictation.isListening ? "Stop dictation" : "Dictate note")
        .accessibilityIdentifier("dictate-note")
    }

    private var canSaveNote: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && note.utf16.count <= 10_000
    }

    private struct ActivityPhotoOverflowBadge: View {
        let extra: Int
        var body: some View {
            ZStack {
                Color.black.opacity(0.55)
                Text("+\(extra)")
                    .font(Theme.font(15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .monospacedDigit()
            }
            .accessibilityLabel("\(extra) more photos")
        }
    }

    private struct TimelineEntry: Identifiable {
        let id: String
        let title: String
        let body: String?
        let date: Date
        let subject: ActivityFeedSubject
        /// The day's photos, shown inline as thumbnails.
        var photos: [MediaAssetRecord] = []
        /// The day's photos from the web, shown the same way.
        var webPhotos: [JobPhotoRecord] = []
        /// The booking call: its recording and transcript live on Overview.
        var opensOverview = false
        /// The bare status word its mark follows, when the title says more ("Arrived · Jorge Alvarez").
        var step: String? = nil
        /// What the server says can be done about this entry now ("Undo reschedule").
        var offer: TimelineOffer? = nil
    }

    private struct TimelineOffer: Hashable {
        let id: String
        let label: String
        let step: RecordActivityAction.Step
        let requiresOnline: Bool
    }

    /// Everything that happened on the visit, newest first. `filter` is one of `activityFilters`;
    /// counts always use "All" so the section's number doesn't move with the filter.
    private func timeline(_ job: JobRecord, filter: String) -> [TimelineEntry] {
        var entries: [TimelineEntry] = []
        if filter == "All" || filter == "Notes" {
            entries += outbox.pendingNotes(for: job.id).compactMap { entry in
                guard case .note(let payload) = entry.action else { return nil }
                let waiting = entry.state == .pending ? "Note · waiting to sync" : "Note · couldn't sync"
                return TimelineEntry(id: "queued-\(entry.id)", title: waiting, body: payload.body, date: entry.createdAt, subject: ActivityFeedSubject(kind: "note", jobID: job.id))
            }
            let names = people
            entries += notes.compactMap { record -> TimelineEntry? in
                let title = JobTrail.title("Note", who: names.who(record.authorUserId))
                return JobFiltering.date(record.createdAt).map { TimelineEntry(id: "note-\(record.id)", title: title, body: record.body, date: $0, subject: ActivityFeedSubject(kind: "note", subjectID: record.id, jobID: job.id)) }
            }
        }
        if filter == "All" || filter == "Status" {
            entries += trailEvents(job)
        }
        // Paper 21B's "Money" chip: what happened to the job's estimates.
        if filter == "All" || filter == "Money", session.can("estimate.view", feature: "estimates") {
            entries += jobEstimates.flatMap { estimateEvents($0, job: job) }
        }
        if filter == "All" || filter == "Money", session.can("invoice.view", feature: "invoicing") {
            entries += invoices.flatMap { invoiceEvents($0, job: job) }
        }
        if filter == "All", let call = bookingCall, let started = JobFiltering.date(call.startedAt) {
            let minutes = call.durationSeconds.map { max(1, Int((Double($0) / 60).rounded())) }
            entries.append(TimelineEntry(id: "call-\(call.id)", title: "Booking call" + (minutes.map { " · \($0) min" } ?? ""),
                                         body: call.summary?.text ?? call.callerName, date: started,
                                         subject: ActivityFeedSubject(kind: "call", jobID: job.id), opensOverview: true))
        }
        if filter == "All", liveMediaCountContext != nil, liveMediaCountContext == mediaCountContext {
            let calendar = Calendar.current
            let byDay = Dictionary(grouping: mediaPhotos) { photo in
                calendar.startOfDay(for: JobFiltering.date(photo.capturedAt) ?? JobFiltering.date(photo.createdAt) ?? .distantPast)
            }
            for (day, photos) in byDay where day != calendar.startOfDay(for: .distantPast) {
                let newest = photos.compactMap { JobFiltering.date($0.capturedAt) ?? JobFiltering.date($0.createdAt) }.max() ?? day
                let stages = Set(photos.map { $0.tags.contains("Before") ? "Before" : ($0.tags.contains("After") ? "After" : "") })
                let stage = stages.count == 1 ? stages.first.flatMap { $0.isEmpty ? nil : $0 } : nil
                let title = "\(photos.count) \(photos.count == 1 ? "photo" : "photos")" + (stage.map { " · \($0)" } ?? "")
                entries.append(TimelineEntry(id: "photos-\(day.timeIntervalSince1970)", title: title, body: nil, date: newest,
                                             subject: ActivityFeedSubject(kind: "media", jobID: job.id), photos: photos))
            }
        }
        if filter == "All" { entries += webPhotoEvents(job) }
        return entries.sorted { $0.date > $1.date }
    }

    /// One entry for each day the office added photos on the web, with who added them.
    private func webPhotoEvents(_ job: JobRecord) -> [TimelineEntry] {
        guard !webPhotos.isEmpty else { return [] }
        let calendar = Calendar.current
        let names = people
        let byDay = Dictionary(grouping: webPhotos) { photo in
            calendar.startOfDay(for: JobFiltering.date(photo.createdAt) ?? .distantPast)
        }
        return byDay.compactMap { day, photos -> TimelineEntry? in
            guard let newest = photos.compactMap({ JobFiltering.date($0.createdAt) }).max() else { return nil }
            let authors = Set(photos.map(\.authorUserId))
            let words = "\(photos.count) \(photos.count == 1 ? "photo" : "photos") added on the web"
            return TimelineEntry(id: "web-photos-\(day.timeIntervalSince1970)",
                                 title: JobTrail.title(words, who: authors.count == 1 ? names.who(authors.first) : nil),
                                 body: nil, date: newest, subject: ActivityFeedSubject(kind: "media", jobID: job.id), webPhotos: photos)
        }
    }

    /// Each step of the visit with who did it, moves on the calendar, who it was given to and
    /// follow-ups, from the server's trail. Steps the trail does not tell come from the job itself.
    private func trailEvents(_ job: JobRecord) -> [TimelineEntry] {
        let names = people
        var lines: [JobTrailLine] = []
        var entries: [TimelineEntry] = []
        for item in trail {
            guard let line = JobTrail.line(item, people: names), let date = JobTrail.date(item) else { continue }
            lines.append(line)
            let title = JobTrail.title(line.title, who: JobTrail.who(item, people: names))
            entries.append(TimelineEntry(id: "trail-\(item.id)", title: title, body: line.detail, date: date,
                                         subject: ActivityFeedSubject(kind: line.kind, jobID: job.id),
                                         step: line.step, offer: offer(item, job: job)))
        }
        for (word, date) in JobTrail.stampsLeft(statusEvents(job), lines: lines) {
            entries.append(TimelineEntry(id: "status-\(word)", title: word, body: nil, date: date,
                                         subject: ActivityFeedSubject(kind: "status", jobID: job.id)))
        }
        return entries
    }

    /// The first thing the server offers about an entry that this app knows how to do.
    private func offer(_ item: RecordActivityItem, job: JobRecord) -> TimelineOffer? {
        for action in item.actions {
            if let step = action.step(jobID: job.id) {
                return TimelineOffer(id: action.id, label: action.label, step: step, requiresOnline: action.requiresOnline)
            }
        }
        return nil
    }

    /// An invoice's own steps, and its payments where this person may read them.
    private func invoiceEvents(_ invoice: InvoiceRecord, job: JobRecord) -> [TimelineEntry] {
        let names = people
        let told = invoiceTrails[invoice.id] ?? []
        var entries: [TimelineEntry] = told.compactMap { item -> TimelineEntry? in
            guard let line = JobTrail.moneyLine(item), let date = JobTrail.date(item) else { return nil }
            let subject = ActivityFeedSubject(kind: line.kind, subjectID: item.related["payment"], jobID: job.id, invoiceID: invoice.id)
            return TimelineEntry(id: "money-\(item.id)", title: JobTrail.title(line.title, who: JobTrail.who(item, people: names)),
                                 body: line.detail, date: date, subject: subject)
        }
        let stamps: [(String, String?, Bool)] = [
            ("Invoice created", invoice.createdAt, true),
            ("Invoice issued", invoice.issuedAt, told.isEmpty),
            ("Invoice paid", invoice.paidAt, told.isEmpty),
            ("Invoice voided", invoice.voidedAt, told.isEmpty)
        ]
        for (title, raw, shown) in stamps where shown {
            guard let date = JobFiltering.date(raw) else { continue }
            entries.append(TimelineEntry(id: "invoice-\(invoice.id)-\(title)", title: title, body: nil, date: date,
                                         subject: ActivityFeedSubject(kind: "invoice", jobID: job.id, invoiceID: invoice.id)))
        }
        return entries
    }

    private func activityCount(_ job: JobRecord) -> Int { timeline(job, filter: "All").count }

    /// One row for each step the estimate took: created, sent (with its amount), approved, declined.
    private func estimateEvents(_ estimate: EstimateRecord, job: JobRecord) -> [TimelineEntry] {
        let options = estimate.options ?? []
        let amount = options.isEmpty
            ? paperLinesTotal(estimate.lines).map { " · " + jobShortMoney($0, currency: estimate.lines.first?.unitPrice.currency ?? "USD") } ?? ""
            : ""
        let body = estimate.title + (options.isEmpty ? "" : ", \(options.count) \(options.count == 1 ? "option" : "options")")
        let steps: [(String, String, String?)] = [
            ("created", "Estimate created", estimate.createdAt),
            ("sent", "Estimate sent" + amount, estimate.sentAt),
            ("approved", "Estimate approved", estimate.approvedAt),
            ("declined", "Estimate declined", estimate.declinedAt)
        ]
        return steps.compactMap { key, title, raw in
            raw.flatMap(JobFiltering.date).map {
                TimelineEntry(id: "estimate-\(estimate.id)-\(key)", title: title, body: body, date: $0,
                              subject: ActivityFeedSubject(kind: "estimate", subjectID: estimate.id, jobID: job.id))
            }
        }
    }

    private func statusEvents(_ job: JobRecord) -> [(String, Date)] {
        let raw: [(String, String?)] = [
            ("Job created", job.createdAt),
            ("Dispatched", job.dispatchedAt),
            ("En route", job.enRouteAt),
            ("Arrived", job.arrivedAt),
            ("Work started", job.startedAt),
            ("Paused", job.pausedAt),
            ("Completed", job.completedAt),
            ("Canceled", job.canceledAt)
        ]
        return raw.compactMap { label, value in
            value.flatMap(JobFiltering.date).map { (label, $0) }
        }
        .sorted { $0.1 > $1.1 }
    }

    /// Photos, with their capture tools, in Activity.
    private func openPhotos() {
        dictation.stop()
        activityFilter = "Photos"
        withMotion(.snappy) { selectedTab = "Activity" }
    }

    /// The toolkit's Photo, Measure and Scan: the media screen opens the capture itself.
    private func openCapture(_ launch: JobMediaLaunch) {
        openPhotos()
        mediaLaunch = launch
    }

    /// The toolkit's Note: stays in Field Mode when working the visit, otherwise focuses Activity's field.
    private func openNoteTool() {
        if inFieldNow {
            showFieldNoteSheet = true
            return
        }
        activityFilter = "All"
        withMotion(.snappy) { selectedTab = "Activity" }
        // From "Add to job" the sheet is still leaving and Activity's field is not on screen yet, so
        // one early try was lost (and the first typing with it): ask until the field takes focus.
        Task {
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, selectedTab == "Activity", !showsPhotos else { return }
                if noteFocused { return }
                noteFocused = true
            }
        }
    }

    private func emptyCard(_ message: String) -> some View {
        PaperInlineEmpty(message)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PaperCardMetrics.inset)
            .panelBackground(cornerRadius: Theme.cardRadius)
    }

    /// TF-01: the one next step for this job, from its status, its estimates and its invoices.
    private var nextStep: TechJobStep? {
        guard let job else { return nil }
        return TechJobFlow.nextStep(status: outbox.pendingStatus(for: job.id) ?? job.status, transitions: availableTransitions(job),
                                    estimates: stepEstimates, invoices: invoicesLoaded && !invoicesFailed ? invoices : nil, can: techAbilities)
    }

    private var techAbilities: TechJobAbilities {
        TechJobAbilities(
            createEstimate: session.can("estimate.create", feature: "estimates"),
            sendEstimate: session.can("estimate.send", feature: "estimates"),
            approveEstimate: session.can("estimate.approve", feature: "estimates"),
            createInvoice: session.can("invoice.create", feature: "invoicing"),
            viewInvoice: session.can("invoice.view", feature: "invoicing"),
            collectPayment: session.can("invoice.payment.create", feature: "payments"),
            completeJob: session.can("job.complete", feature: "jobs"))
    }

    /// The job's estimates once read (or none, for a role that can't read them); nil while loading.
    private var stepEstimates: [EstimateRecord]? {
        (estimatesLoaded && !estimatesFailed) || !session.can("estimate.view", feature: "estimates") ? jobEstimates : nil
    }

    /// The money moves kept one tap away beside the bar's step, whatever the stage (collect what
    /// is owed, show the estimate, start a new one). Each runs exactly as the bar's own step does.
    private var sideSteps: [TechJobStep] {
        guard let job, scope(for: job) != nil else { return [] }
        return TechJobFlow.sideSteps(status: shownStatus(job), primary: nextStep, estimates: stepEstimates,
                                     invoices: invoicesLoaded && !invoicesFailed ? invoices : nil, can: techAbilities)
            .filter { step in
                // The same doors the bar's commit has: an estimate needs the customer view or the builder.
                switch step {
                case .presentEstimates: canOpenCustomerView
                default: true
                }
            }
    }

    private var canBuildEstimate: Bool {
        let current = JobEstimateCreation.currentComplete(scope: job.flatMap { scope(for: $0) }, readScope: estimateRead?.scope,
            complete: estimateRead?.isComplete == true,
            authorityCurrent: documentGeneration == session.generation && overviewEstimatesAuthority?.isCurrent(api: api, session: session) == true)
        return JobEstimateCreation.canOpen(canCreate: session.can("estimate.create", feature: "estimates"),
                                    canView: session.can("estimate.view", feature: "estimates"),
                                    estimatesComplete: current)
    }

    private var canOpenCustomerView: Bool {
        session.can("estimate.view", feature: "estimates") || session.can("invoice.view", feature: "invoicing")
            || session.can("customer.edit", feature: "core_crm")
    }

    /// Customer view: the job's one protected customer handoff (estimates, invoices, the customer's
    /// own details) with one staff hand-back. Every customer-facing door on the job opens it.
    private func openCustomerView(_ start: CustomerViewStart) {
        guard let job, scope(for: job) != nil, canOpenCustomerView,
              let source = customerWindowAnchor.window, customerWindowAnchor.isAttached(to: source),
              let authority = CustomerHandoffExitAuthority.capture(api: api, session: session) else {
            error = "Customer view isn't ready. Refresh this job and try again."
            return
        }
        let model = JobEstimateHandoffModel(job: job, customerName: store.customerName(job.customerId), documents: documents, api: api, session: session)
        let details = session.can("customer.edit", feature: "core_crm") ? CustomerSelfEditModel(customerID: job.customerId) : nil
        let opened = estimateHandoffPresenter.present(model, start: start, details: details, sourceGeneration: documentGeneration,
                                         invoiceUpdated: updateInvoice, sourceWindow: source) { exit in
            guard let exitRevision = estimateHandoffPresenter.idleRevision else { return }
            let current: @MainActor () -> Bool = {
                estimateHandoffPresenter.isIdleRevision(exitRevision) && customerWindowAnchor.isAttached(to: source) &&
                authority.isCurrent(api: api, session: session) && session.can("job.view", feature: "jobs") && self.job?.id == job.id
            }
            guard current() else { return }
            // The customer may have changed a phone, an email or a contact in their own hands.
            await loadContacts(job, currentAuthority: current)
            guard current() else { return }
            if case .collect(let invoiceID) = exit { customerPaymentInvoiceID = invoiceID }
            await finishCustomerDocuments(currentAuthority: current)
        }
        if !opened { error = "Customer view couldn't open. Try again." }
    }

    private func buildEstimate() {
        guard !preparingEstimate, session.can("estimate.create", feature: "estimates"),
              let job, let scope = scope(for: job) else { return }
        if canBuildEstimate { showNewEstimate = true; return }
        guard session.can("estimate.view", feature: "estimates"),
              let authority = CustomerHandoffExitAuthority.capture(api: api, session: session) else { return }
        preparingEstimate = true
        let generation = session.generation
        Task {
            defer { preparingEstimate = false }
            let current: @MainActor () -> Bool = {
                authority.isCurrent(api: api, session: session) && session.generation == generation &&
                    self.job.flatMap { self.scope(for: $0) } == scope &&
                    session.can("estimate.view", feature: "estimates") && session.can("estimate.create", feature: "estimates")
            }
            let read = await JobDocumentsLoader.estimates(scope: scope, api: api, retaining: nil, isCurrent: current)
            guard current(), JobEstimateCreation.canOpen(canCreate: true, canView: true, estimatesComplete: read?.isComplete == true) else {
                error = "Couldn't prepare this estimate. Check your connection and try again."
                return
            }
            showNewEstimate = true
        }
    }

    private func run(_ step: TechJobStep, current: @escaping @MainActor () -> Bool = { true },
                     onCompletion: (@MainActor () -> Void)? = nil) {
        switch step {
        case .transition(let target): runTransition(target)
        case .buildEstimate: buildEstimate()
        case .presentEstimates: openCustomerView(.estimates)
        case .showEstimate(let id): openEstimate = OpenedEstimate(id: id, present: true)
        case .createInvoice:
            Task {
                // TF-08: one tap makes the invoice from the approved work and opens it for review.
                if let invoice = await createInvoice(), session.can("invoice.view", feature: "invoicing"),
                   let job, let scope = scope(for: job), scope.contains(invoice) {
                    reviewInvoiceID = invoice.id
                }
            }
        case .reviewInvoice(let id): reviewInvoiceID = id
        case .collect(let invoiceID, _, _):
            Task {
                defer { onCompletion?() }
                let generation = session.generation
                let authority = session.authorityRevision
                let apiGeneration = api.requestGeneration
                let copyRevision = api.savedCopyScopeRevision
                let origin = api.normalizedOrigin
                guard let job, let expectedScope = scope(for: job) else { return }
                selectedInvoiceID = invoiceID
                if let invoice = invoices.first(where: { $0.id == invoiceID && expectedScope.contains($0) }) {
                    await loadInvoicePayments(for: invoice)
                }
                #if DEBUG
                if PaperPreview.isJobDocumentsPreview && ProcessInfo.processInfo.arguments.contains("--paper-preview-overview-payment-hold") {
                    previewOverviewPaymentHold = true
                    try? await Task.sleep(for: .seconds(6))
                    previewOverviewPaymentHold = false
                }
                #endif
                guard !Task.isCancelled, current(), session.generation == generation, session.authorityRevision == authority,
                      api.requestGeneration == apiGeneration, api.normalizedOrigin == origin,
                      api.savedCopyScopeRevision == copyRevision,
                      let currentJob = self.job, scope(for: currentJob) == expectedScope else { return }
                if !presentPayment(for: invoiceID) { withMotion(.snappy) { selectedTab = "Money" } }
            }
        case .wrapUp: showWrapUp = true
        }
    }

    /// The status popover's moves; the same source as Today's Now panel and the rows' swipe.
    private func availableTransitions(_ job: JobRecord) -> [String] {
        JobMoves.available(served: job.allowedTransitions, queued: outbox.pendingStatus(for: job.id),
                           learned: outbox.offlineSteps(from:), canEdit: session.can("job.edit", feature: "jobs"),
                           canAssign: session.can("job.assign", feature: "jobs"))
    }

    private func transitionTitle(_ target: String) -> String {
        switch target {
        // The More menu's moves (Paper 21K: "Pause job", "Cancel job"); a forward move reads as the
        // main button does (Paper F2 "I've arrived"). The status sheet names steps instead
        // (`statusStepTitle`, Paper 21T).
        case "paused": "Pause job"
        case "canceled", "cancelled": "Cancel job"
        case "en_route": "On my way"
        case "arrived": "I've arrived"
        case "in_progress": job?.status == "paused" ? "Resume work" : "Start work"
        case "dispatched": "Dispatch"
        case "scheduled": "Move back to scheduled"
        default: "Mark \(target.statusLabel.lowercased())"
        }
    }

    private func transitionSymbol(_ target: String) -> String {
        switch target {
        case "paused": "pause.circle"
        case "en_route": "location.fill"
        case "arrived": "mappin.and.ellipse"
        case "in_progress": "wrench.and.screwdriver"
        case "dispatched": "paperplane"
        case "canceled", "cancelled": "xmark.circle"
        default: "arrow.uturn.backward"
        }
    }

    private func runTransition(_ target: String) {
        if target == "paused" { showPause = true }
        else { Task { await advance(target) } }
    }

    /// Try again re-runs every load this page has attempted, so a failed invoice or estimate
    /// fetch is retried too, not just the job.
    private func retry() async {
        await load()
        if invoicesLoaded { await loadInvoices() }
        if estimatesLoaded, let job { await loadJobEstimates(job) }
    }

    private func loadInvoices() async {
        guard session.can("invoice.view", feature: "invoicing"), let job, let scope = scope(for: job),
              let authority = CustomerHandoffExitAuthority.capture(api: api, session: session) else {
            overviewInvoicesAuthority = nil
            documents.clearInvoices()
            return
        }
        let generation = session.generation
        let published = await documents.loadInvoices(scope: scope, api: api) {
            authority.isCurrent(api: api, session: session) && session.generation == generation && session.activeOrganization?.id == scope.organizationID &&
                self.job?.id == scope.jobID && self.job?.customerId == scope.customerID
        }
        guard session.generation == generation, authority.isCurrent(api: api, session: session), published else { return }
        overviewInvoicesAuthority = authority
        if let selectedInvoice {
            selectedInvoiceID = selectedInvoice.id
            await loadInvoicePayments(for: selectedInvoice)
        } else {
            selectedInvoiceID = nil
            invoicePaymentModel = nil
            loadedInvoiceModelID = nil
        }
    }

    /// The job's canonical completion draft (POST /v1/jobs/{id}/completion-invoice); idempotent per job.
    @discardableResult private func createInvoice() async -> InvoiceRecord? {
        guard !creatingInvoice,
              !session.can("invoice.view", feature: "invoicing") || (invoicesLoaded && !invoicesFailed),
              let job, let scope = scope(for: job),
              session.can("invoice.create", feature: "invoicing") else { return nil }
        creatingInvoice = true
        defer { creatingInvoice = false }
        let generation = session.generation
        let authority = session.authorityRevision
        let actorID = session.user?.id
        let apiGeneration = api.requestGeneration
        let copyRevision = api.savedCopyScopeRevision
        let origin = api.normalizedOrigin
        let current: @MainActor () -> Bool = {
            !Task.isCancelled && session.user?.id == actorID && session.generation == generation &&
                session.authorityRevision == authority && api.requestGeneration == apiGeneration &&
                api.savedCopyScopeRevision == copyRevision && api.normalizedOrigin == origin &&
                session.activeOrganization?.id == scope.organizationID &&
                session.can("job.view", feature: "jobs") && session.can("invoice.create", feature: "invoicing") &&
                self.job.map { self.scope(for: $0) == scope } == true
        }
        let reportUncertain: @MainActor () -> Void = {
            guard !Task.isCancelled, let actorID, session.user?.id == actorID,
                  session.activeOrganization?.id == scope.organizationID,
                  JobInvoiceRecoveryContext.matches(origin: origin, savedCopyRevision: copyRevision,
                      currentOrigin: api.normalizedOrigin, currentSavedCopyRevision: api.savedCopyScopeRevision),
                  session.can("job.view", feature: "jobs"),
                  self.job.map({ self.scope(for: $0) == scope }) == true else { return }
            self.error = "Invoice may have been created. Refresh this job to check."
        }
        do {
            #if DEBUG
            if PaperPreview.isJobDocumentsPreview, ProcessInfo.processInfo.arguments.contains("--paper-preview-create-invalidate-post") {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    api.invalidateRequests()
                }
            }
            #endif
            let invoice = try await api.ensureFieldCompletionInvoice(jobId)
            guard current() else { reportUncertain(); return nil }
            guard scope.contains(invoice) else {
                throw Problem(title: "Invoice could not be verified for this job", status: nil, detail: nil)
            }
            JobInvoiceMemory.remember(invoice.id, jobID: jobId)
            selectedInvoiceID = invoice.id
            #if DEBUG
            if PaperPreview.isJobDocumentsPreview, ProcessInfo.processInfo.arguments.contains("--paper-preview-create-invalidate-refresh") {
                api.invalidateRequests()
            }
            if PaperPreview.isJobDocumentsPreview, ProcessInfo.processInfo.arguments.contains("--paper-preview-create-revoke-view") {
                PaperPreviewProtocol.revokeInvoiceViewForCreate()
                await session.revalidate()
            }
            #endif
            await loadInvoices()
            guard current() else { reportUncertain(); return nil }
            committed += 1
            return invoice
        } catch is CancellationError { reportUncertain(); return nil } catch {
            if current() { self.error = error.localizedDescription } else { reportUncertain() }
            return nil
        }
    }

    private func finishCustomerDocuments(currentAuthority: @escaping @MainActor () -> Bool = { true }) async {
        guard currentAuthority() else { return }
        let requestedID = customerPaymentInvoiceID
        customerPaymentInvoiceID = nil
        let generation = session.generation
        let authority = session.authorityRevision
        let apiGeneration = api.requestGeneration
        let copyRevision = api.savedCopyScopeRevision
        let origin = api.normalizedOrigin
        if let job { await loadJobEstimates(job) }
        guard currentAuthority() else { return }
        await loadInvoices()
        guard currentAuthority(), session.generation == generation, let requestedID,
              session.can("invoice.payment.create", feature: "payments"),
              invoiceRead?.freshIDs.contains(requestedID) == true,
              let invoice = invoices.first(where: { $0.id == requestedID }) else { return }
        selectedInvoiceID = requestedID
        await loadInvoicePayments(for: invoice)
        guard currentAuthority(), !Task.isCancelled, session.generation == generation, session.authorityRevision == authority,
              api.requestGeneration == apiGeneration, api.savedCopyScopeRevision == copyRevision,
              api.normalizedOrigin == origin else { return }
        presentPayment(for: requestedID)
    }

    /// Revalidates the current selection at the transition, then fixes the
    /// invoice and model together for the lifetime of the payment sheet.
    @discardableResult private func presentPayment(for requestedID: String) -> Bool {
        guard session.can("job.view", feature: "jobs"),
              session.can("invoice.view", feature: "invoicing"),
              session.can("invoice.payment.create", feature: "payments"),
              let job, let scope = scope(for: job), invoiceRead?.scope == scope,
              invoiceRead?.freshIDs.contains(requestedID) == true,
              let route = JobInvoicePaymentRoute.make(requestedID: requestedID, selectedID: selectedInvoiceID,
                                                       selected: selectedInvoice, loadedID: loadedInvoiceModelID,
                                                       model: invoicePaymentModel, scope: scope,
                                                       authorityToken: paymentAuthorityToken,
                                                       reference: jobInvoiceReference(requestedID)) else { return false }
        paymentRoute = route
        return true
    }

    private func loadInvoicePayments(for invoice: InvoiceRecord) async {
        guard session.can("invoice.view", feature: "invoicing"), let job,
              let scope = scope(for: job), scope.contains(invoice) else { return }
        if loadedInvoiceModelID != invoice.id {
            loadedInvoiceModelID = invoice.id
            invoicePaymentModel = InvoicePaymentCollectionModel(api: api, invoiceID: invoice.id, expectedJobScope: scope)
            invoicePaymentModel?.outbox = outbox
            invoicePaymentModel?.policyVersion = session.policyVersion ?? 0
        }
        if let model = invoicePaymentModel { await invoicePaymentLoads.load(model) }
    }
    private func load() async {
        let generation = session.generation
        let authorityRevision = session.authorityRevision
        let policyVersion = session.policyVersion
        do {
            let loadedJob = try await api.fieldJob(jobId)
            guard session.generation == generation, session.authorityRevision == authorityRevision,
                  session.policyVersion == policyVersion else { return }
            guard loadedJob.id == jobId, loadedJob.organizationId == session.activeOrganization?.id else {
                throw Problem(title: "Job could not be verified", status: nil, detail: nil)
            }
            detailRecord.confirmed = loadedJob
            jobConfirmed = true
            // Record before the follow-up requests below, while the identity is known to match.
            RecentItems.shared.record(.job, id: loadedJob.id, title: loadedJob.title,
                                      subtitle: "JOB-\(RecordReference.tail(loadedJob.id)) · \(store.customerName(loadedJob.customerId))")
            let locationContext = customerContext(loadedJob)
            if locationContext == nil || locationsContext != locationContext {
                locations = []
                locationsContext = nil
                locationsFailed = false
            }
            outbox.learn(loadedJob)
            JobDetailCache.save(loadedJob)
            if ChecklistFeature.isOn(session), let owner = ChecklistDraftStore.owner(session) {
                var sample = false
                #if DEBUG
                if PaperPreview.enabled {
                    sample = true
                    if !checklists.isPreview {
                        checklists.preview(runs: ChecklistPreviewData.runs, templates: [ChecklistPreviewData.hvac, ChecklistPreviewData.visit],
                                           names: ChecklistPreviewData.names, me: session.user?.id)
                    }
                }
                #endif
                if !sample {
                    checklists.configure(jobID: loadedJob.id, owner: owner, me: session.user?.id)
                    Task { await checklists.load(api: api) }
                }
            }
            // Everything under the header is asked for at once; each part fills in as it answers.
            let wantsLocations = locationContext != nil
            let wantsContacts = locationContext != nil && (contactsContext != locationContext || !contactsLoaded)
            async let places: Void = wantsLocations ? loadLocations(loadedJob) : ()
            async let people: Void = wantsContacts ? loadContacts(loadedJob) : ()
            async let brief: Void = loadBrief()
            do {
                let loadedNotes = try await api.fieldNotes(jobId)
                if session.generation == generation, session.authorityRevision == authorityRevision {
                    notes = loadedNotes
                    JobDetailCache.save(notes: loadedNotes, jobID: jobId)
                    error = nil
                }
            } catch {
                _ = await (places, people, brief)
                throw error
            }
            _ = await (places, people, brief)
        } catch is CancellationError {} catch {
            guard session.generation == generation, session.authorityRevision == authorityRevision else { return }
            if error.isConnectivityFailure {
                // No signal: the last copy of this job, or what the schedule already knows.
                if job == nil { showWhatThePhoneKnows() }
                if notes.isEmpty { notes = JobDetailCache.notes(jobId) }
                if job != nil { self.error = nil; return }
            } else if !jobConfirmed {
                // The server refused or no longer has it: the phone's own copy must not stay up.
                detailRecord.confirmed = nil
            }
            self.error = error.localizedDescription
        }
    }

    /// The customer's addresses. A failed read is said beside the section with Try again,
    /// never shown as "no addresses".
    private func loadLocations(_ job: JobRecord) async {
        guard let context = customerContext(job) else { return }
        let generation = session.generation
        let authorityRevision = session.authorityRevision
        let policyVersion = session.policyVersion
        func stillCurrent() -> Bool {
            session.generation == generation && session.authorityRevision == authorityRevision &&
                session.policyVersion == policyVersion && self.job?.id == job.id &&
                self.job?.customerId == job.customerId && customerContext(job) == context
        }
        if locationsContext != context {
            locations = []
            locationsContext = nil
        }
        do {
            let places = try await api.fieldLocations(job.customerId)
            guard stillCurrent() else { return }
            locations = places
            locationsContext = context
            locationsFailed = false
        } catch is CancellationError {} catch {
            guard stillCurrent() else { return }
            locationsFailed = true
        }
    }

    /// JS-06: every contact and the account; the header's Call and Text reach the primary one.
    private func loadContacts(_ job: JobRecord, currentAuthority: @escaping @MainActor () -> Bool = { true }) async {
        guard currentAuthority(), let context = customerContext(job) else { return }
        let generation = session.generation
        if contactsContext != context {
            contacts = []
            customerRecord = nil
            customerPhone = nil
            contactsLoaded = false
            contactsFailed = false
            contactsContext = nil
        }
        func stillCurrent() -> Bool {
            session.generation == generation && self.job?.id == job.id &&
                self.job?.customerId == job.customerId && customerContext(job) == context
        }
        do {
            let people = try await api.fieldContacts(job.customerId)
            guard currentAuthority() else { return }
            let account = try? await api.fieldCustomer(job.customerId)
            guard currentAuthority(), stillCurrent() else { return }
            let verified = people.filter { $0.organizationId == job.organizationId && $0.customerId == job.customerId }
            let verifiedAccount = account.flatMap { $0.organizationId == job.organizationId && $0.id == job.customerId ? $0 : nil }
            contacts = verified
            customerRecord = verifiedAccount
            contactsFailed = false
            customerPhone = verified.first(where: \.primary)?.phone ?? verified.first(where: { $0.phone != nil })?.phone ?? verifiedAccount?.phone
        } catch is CancellationError { return } catch {
            guard stillCurrent() else { return }
            contactsFailed = true
            if customerPhone == nil {
                let fallback = try? await api.fieldCustomer(job.customerId)
                guard stillCurrent() else { return }
                if let fallback, fallback.organizationId == job.organizationId, fallback.id == job.customerId {
                    customerPhone = fallback.phone
                }
            }
        }
        guard stillCurrent() else { return }
        contactsContext = context
        contactsLoaded = true
    }

    /// JS-09/JS-10: follow-ups, photo count and past visits. Each is optional: a section whose
    /// read fails or that an older server doesn't offer simply stays out.
    private func loadBrief() async {
        let generation = session.generation
        // Independent reads, asked for together so the slowest one sets the wait, not their sum.
        async let followUpsRead: Void = loadFollowUps()
        async let mediaRead: Void = loadMediaCount()
        async let webPhotosRead: Void = loadWebPhotos(generation: generation)
        async let closeoutRead: Void = loadCloseout()
        async let historyRead: Void = loadVisitsAndCall(generation: generation)
        async let customerRead: Void = loadPricingAndEquipment(generation: generation)
        async let officeRead: Void = loadOfficeContact(generation: generation)
        async let trailRead: Void = loadTrail(generation: generation)
        async let namesRead: Void = loadTeamNames(generation: generation)
        _ = await (followUpsRead, mediaRead, closeoutRead, historyRead, customerRead, officeRead)
        _ = await (trailRead, namesRead, webPhotosRead)
    }

    /// Quiet, like the photo count: a failed read leaves what was there; the Photos screen says so.
    private func loadWebPhotos(generation: UUID) async {
        guard session.can("job.view", feature: "jobs"), let organization = session.activeOrganization?.id,
              let loaded = try? await JobWebPhotos.load(jobId, organizationID: organization, api: api),
              session.generation == generation else { return }
        webPhotos = loaded
    }

    private func loadTeamNames(generation: UUID) async {
        guard let names = await TeamNames.roster(api, session: session), session.generation == generation else { return }
        teamNames = names
    }

    /// Who did what. Quiet: when it can't be read, Activity keeps the job's own time stamps.
    private func loadTrail(generation: UUID) async {
        guard let page = try? await api.recordActivity("job", id: jobId), session.generation == generation else { return }
        trail = page.items
        trailCursor = page.nextCursor
    }

    private func loadEarlierTrail() async {
        guard let cursor = trailCursor, !trailLoadingMore else { return }
        let generation = session.generation
        trailLoadingMore = true
        defer { trailLoadingMore = false }
        do {
            let page = try await api.recordActivity("job", id: jobId, cursor: cursor)
            guard session.generation == generation, trailCursor == cursor else { return }
            let seen = Set(trail.map(\.id))
            trail += page.items.filter { !seen.contains($0.id) }
            trailCursor = page.nextCursor == cursor ? nil : page.nextCursor
        } catch is CancellationError {} catch {
            guard session.generation == generation else { return }
            self.error = error.localizedDescription
        }
    }

    /// Payments and emails live on each invoice's own trail. Technicians are refused it, and then
    /// the invoice's dates stand in.
    private func loadInvoiceTrails() async {
        guard session.can("invoice.view", feature: "invoicing") else { return }
        let generation = session.generation
        for invoice in invoices.prefix(8) {
            guard let page = try? await api.recordActivity("invoice", id: invoice.id) else { continue }
            guard session.generation == generation, !Task.isCancelled else { return }
            invoiceTrails[invoice.id] = page.items
        }
    }

    private func loadVisitsAndCall(generation: UUID) async {
        async let visitsRead = try? await api.fieldVisitHistory(jobId)
        async let callRead = try? await api.fieldBookingCall(jobId)
        let (loadedVisits, loadedCall) = await (visitsRead, callRead)
        guard session.generation == generation else { return }
        if let loadedVisits { visits = loadedVisits; visitsLoaded = true }
        if let loadedCall { bookingCall = loadedCall }
    }

    private func loadPricingAndEquipment(generation: UUID) async {
        guard let job else { return }
        // Equipment, plans and member pricing are out of the alpha (BYR-2004) until the company has them.
        guard session.isFeatureOn(AlphaFeature.equipmentMemberships) else { return }
        // The plans on sale, only for someone who may add one to the customer.
        async let plansRead = MembershipAccess.canEditMemberships(session) ? (try? await api.membershipPlans()) : nil
        // The job's own service context first: a technician without customer.view may read it,
        // where the customer's equipment and member pricing are refused.
        var pricing: MemberPricing?
        var loaded: [EquipmentRecord]?
        var fallsBack = false
        do {
            let context = try await JobServiceContextLoader.load(job.id, api: api)
            if context.customerId == job.customerId {
                pricing = context.memberPricing
                loaded = context.equipmentRecords
            }
        } catch {
            fallsBack = JobServiceContextLoader.fallsBackToCustomerReads(after: error)
        }
        if fallsBack {
            async let pricingRead = try? await api.memberPricing(job.customerId)
            // Quiet: a refused read (technicians on some servers) or an older server leaves the rows out.
            let wantsEquipment = session.can("customer.view", feature: AlphaFeature.equipmentMemberships)
            async let equipmentRead = wantsEquipment ? (try? await api.customerEquipment(job.customerId)) : nil
            (pricing, loaded) = await (pricingRead, equipmentRead)
        }
        let plans = await plansRead
        guard session.generation == generation, self.job?.customerId == job.customerId else { return }
        if let plans { sellablePlans = plans }
        if let pricing { memberPricing = pricing }
        if let loaded { equipment = loaded.filter { $0.customerId == job.customerId } }
    }

    /// The office's phone feeds the on-site circle and, through the whole visit, the menu's rows.
    private func loadOfficeContact(generation: UUID) async {
        guard let job, inField(job), officeContact == nil else { return }
        let contact = await OfficeContact.load(api: api, session: session)
        if session.generation == generation { officeContact = contact }
    }

    /// Opening a job shows it at once from what this phone already holds (its last full copy, or
    /// the row just tapped), for this business only; the live copy then replaces it. Money, the
    /// wrap-up checklist and anything that can be acted on wrongly still come only from the server.
    private func showWhatThePhoneKnows() {
        guard job == nil, let organization = session.activeOrganization?.id else { return }
        let saved = JobDetailCache.job(jobId).flatMap { $0.id == jobId && $0.organizationId == organization ? $0 : nil }
        let row = listRecord()
        let known: JobRecord?
        if let saved, let row { known = row.updatedAt > saved.updatedAt ? row : saved } else { known = saved ?? row }
        guard let known else { return }
        detailRecord.confirmed = known
        if notes.isEmpty { notes = JobDetailCache.notes(jobId) }
    }

    /// "Before you wrap up" reads the server's closeout while on site. Quiet: a failed read hides
    /// the panel (the bar then says plain "Wrap up job"); it never shows as a job error.
    private func loadCloseout() async {
        guard isOnSite, let job else { closeout = nil; return }
        let generation = session.generation
        let loaded = try? await api.fieldCloseout(job.id)
        guard session.generation == generation, self.job?.id == job.id else { return }
        closeout = loaded
    }

    private func loadMediaCount() async {
        let request = UUID(); mediaCountRequest = request
        mediaCount = nil; mediaCountContext = nil
        guard let context = liveMediaCountContext, let organization = session.activeOrganization?.id else { return }
        do {
            let loaded = try await api.fieldMediaPage(jobId, kind: "photo")
            guard !Task.isCancelled, mediaCountRequest == request, liveMediaCountContext == context,
                  loaded.items.allSatisfy({ $0.kind == "photo" }) else { return }
            try JobMediaPageIntegrity.validate(loaded, jobID: jobId, organizationID: organization, seen: [])
            // A signature image is paperwork, not a job photo: it neither shows nor counts.
            let photos = loaded.items.filter { !$0.isSignature }
            mediaCount = loaded.nextCursor == nil ? "\(photos.count)" : "\(photos.count) loaded"
            mediaPhotosRead = photos.filter { !$0.archived }
            mediaHasMore = loaded.nextCursor != nil
            mediaCountContext = context
        } catch { }
    }

    private func loadFollowUps() async {
        if let loaded = try? await api.fieldFollowUps(jobId) { followUps = loaded }
    }

    /// A minimal record from the cached job list, so an unopened job still shows offline.
    private func listRecord() -> JobRecord? {
        guard let item = store.confirmedJob(jobId), let customerID = item.customerId,
              let organizationID = session.activeOrganization?.id else { return nil }
        return JobRecord(id: item.id, organizationId: organizationID, customerId: customerID, estimateId: nil, estimateRevisionNumber: nil,
                         locationId: item.locationId, teamId: nil, title: item.title, notes: nil, status: item.status,
                         assignedToUserId: item.assignedToUserId, scheduledFor: item.scheduledFor,
                         createdAt: item.createdAt ?? "", updatedAt: item.updatedAt ?? "", dispatchedAt: nil, enRouteAt: nil,
                         arrivedAt: nil, arrivalMethod: nil, startedAt: nil, pausedAt: nil, pauseReason: nil, pauseNextAction: nil,
                         pauseOwnerUserId: nil, pauseCycleAuditId: nil, lastResumeAuditId: nil, scheduleCycleAuditId: nil,
                         completedAt: nil, canceledAt: nil, allowedTransitions: nil)
    }
    private func advance(_ target: String) async {
        let request: FieldProgressRequest
        switch target {
        case "scheduled": request = .scheduled
        case "dispatched": request = .dispatched
        case "en_route":
            // Only a time the tech could see: the row is there when the visit's next step is the drive.
            let showsRow = job.map { startsVisit($0) } ?? false
            let minutes = showsRow ? arrivalEstimate.sent(drive: eta.minutes) : nil
            request = .enRoute(etaMinutes: minutes)
        case "arrived": request = .arrived()
        case "in_progress":
            if job?.status == "paused", let auditID = job?.pauseCycleAuditId, session.can("job.edit", feature: "job_pause_cycle_resume") {
                request = .resume(expectedPauseAuditId: auditID)
            } else { request = .start }
        default: return
        }
        await progress(request)
    }
    /// Press first, then show what is missing under each field (design.thorbis.com Forms).
    private func attemptPause() {
        let why = pauseReasonText
        let next = nextAction.trimmingCharacters(in: .whitespacesAndNewlines)
        if why.isEmpty {
            // Nothing picked and nothing typed, or Other with no note to say why.
            pauseReasonProblem = pauseChoice == nil ? "Choose a reason." : "Say why the job is paused."
        } else {
            pauseReasonProblem = why.utf16.count > 2000 ? "Keep it under 2,000 characters." : nil
        }
        pauseNextProblem = next.isEmpty ? "Say what needs to happen next." : (nextAction.utf16.count > 2000 ? "Keep it under 2,000 characters." : nil)
        guard pauseReasonProblem == nil, pauseNextProblem == nil, !busy else { return }
        Task { await pause() }
    }

    private func pause() async {
        if await progress(.pause(reason: pauseReasonText, nextAction: nextAction.trimmingCharacters(in: .whitespacesAndNewlines))) {
            showPause = false
            pauseChoice = nil
            reason = ""
            nextAction = ""
        }
    }
    @discardableResult private func progress(_ request: FieldProgressRequest) async -> Bool {
        if session.isOffline || outbox.pendingStatus(for: jobId) != nil {
            return queue(request)
        }
        busy = true
        defer { busy = false }
        do {
            detailRecord.confirmed = try await api.progressFieldJob(jobId, request: request)
            committed += 1
            // The progress response carries no allowedTransitions; re-read the job so the
            // next step (Mark arrived, Start work, ...) appears without a manual refresh.
            await load()
            await store.refresh(api)
            error = nil
            return true
        } catch is CancellationError { return false } catch {
            if error.isConnectivityFailure { return queue(request) }
            self.error = error.localizedDescription
            return false
        }
    }

    /// No signal: the step is saved on the phone and sent in order later; the header says so.
    private func queue(_ request: FieldProgressRequest) -> Bool {
        guard let payload = OutboxEntry.ProgressPayload(jobID: jobId, request: request) else {
            error = "Pausing a job needs a connection."
            return false
        }
        outbox.enqueue(.progress(payload), policyVersion: session.policyVersion ?? 0)
        committed += 1
        error = nil
        if !session.isOffline { Task { await syncQueued() } }
        return true
    }

    private func syncQueued() async {
        await outbox.drain(api: api, useCommandEndpoint: session.isFeatureOn("offline_sync"))
        await load()
        await store.refresh(api)
    }
    private func saveNote() async {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if session.isOffline {
            outbox.enqueue(.note(.init(jobId: jobId, body: trimmed)), policyVersion: session.policyVersion ?? 0)
            note = ""
            return
        }
        busy = true
        defer { busy = false }
        let started = Date()
        do {
            let saved = try await api.addFieldNote(jobId, body: note.trimmingCharacters(in: .whitespacesAndNewlines))
            notes.append(saved)
            note = ""
            error = nil
            await loadCloseout()
        } catch is CancellationError {} catch {
            if error.isConnectivityFailure {
                // A timeout or a dropped connection may have reached the server, so the replay looks
                // for the note from `started` on first. A send that never left the phone is just resent.
                outbox.enqueue(.note(.init(jobId: jobId, body: trimmed)), policyVersion: session.policyVersion ?? 0,
                               attemptedSince: error.neverReachedServer ? nil : started)
                note = ""
            } else {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Where Money puts its one "Show to customer" row: in the estimates card once the job has
/// estimates, in a card of its own when it has none, and nowhere while they are still being read.
/// Drawn during the read, the own card opened Customer view at home and then gave way to the
/// estimates card's row as they arrived.
enum JobMoneyCustomerDoor: Equatable {
    case hidden
    case inEstimatesCard
    case ownCard

    init(estimateCount: Int, estimatesPending: Bool) {
        if estimateCount > 0 { self = .inEstimatesCard } else { self = estimatesPending ? .hidden : .ownCard }
    }

    /// Where Customer view opens from the row: the estimates to hand over, or its home.
    var start: CustomerViewStart { self == .inEstimatesCard ? .estimates : .home }
}

/// Keep each invoice scannable while leaving its line quantities and amounts a tap away.
private struct JobInvoiceItemsDisclosure: View {
    let invoice: InvoiceRecord
    let reference: String
    @State private var expanded: Bool

    /// Paper 24 draws the job's one invoice with its lines open; with several invoices each starts
    /// folded so the list stays scannable.
    init(invoice: InvoiceRecord, reference: String, startsExpanded: Bool = false) {
        self.invoice = invoice
        self.reference = reference
        _expanded = State(initialValue: startsExpanded)
    }

    private var itemCount: String { invoice.lines.itemCountText }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                // Paper 24: "Line items" as a 13 Semibold label, its count at the trailing edge.
                HStack(spacing: 8) {
                    Text("Line items").font(Theme.font(13, weight: .semibold))
                    Spacer(minLength: 8)
                    Text(itemCount).font(Theme.font(13)).monospacedDigit()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())
            .accessibilityLabel("\(expanded ? "Hide" : "Show") \(itemCount) for invoice \(reference)")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("job-invoice-items-\(invoice.id)")
            if expanded {
                JobInvoiceLineRows(lines: invoice.lines, currency: invoice.currency, invoiceID: invoice.id)
                JobInvoiceTotals(invoice: invoice)
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
            }
        }
    }
}

/// Where the visit is, in five steps: booked, on the way, on site, working, done.
/// An estimate opened from the job; `present` hands it to the customer as soon as it loads.
struct OpenedEstimate: Identifiable, Hashable {
    let id: String
    let present: Bool
}

private struct OverviewJobDocumentRoute: Identifiable, Hashable {
    enum Kind { case estimate, invoice }
    let id = UUID()
    let documentID: String
    let kind: Kind
    let scope: JobDocumentScope
    let authority: CustomerHandoffExitAuthority
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Invoice ids this phone has seen per job, so a technician (whose invoice list is empty by
/// design) can reopen a job's invoice by id. Ids only; cleared on sign-out with the defaults.
enum JobInvoiceMemory {
    private static let key = "thorbis.jobInvoiceIDs.v1"

    static func ids(_ jobID: String) -> [String] {
        (UserDefaults.standard.dictionary(forKey: key)?[jobID] as? [String]) ?? []
    }

    static func remember(_ invoiceID: String, jobID: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        var list = (all[jobID] as? [String]) ?? []
        guard !list.contains(invoiceID) else { return }
        list.append(invoiceID)
        all[jobID] = list
        UserDefaults.standard.set(all, forKey: key)
    }

    static func replace(_ ids: [String], jobID: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[jobID] = Array(Set(ids)).sorted()
        UserDefaults.standard.set(all, forKey: key)
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// Customer account locations do not establish a job site. A destination is chosen explicitly.
enum JobLocationPolicy {
    static func context(generation: UUID, authorityRevision: UUID, policyVersion: Int, canView: Bool, organizationID: String, customerID: String) -> String {
        [generation.uuidString, authorityRevision.uuidString, String(policyVersion), String(canView), organizationID, customerID].map { "\($0.utf8.count):\($0)" }.joined()
    }

    static func accountLocations(_ locations: [ServiceLocationRecord], customerID: String, organizationID: String) -> [ServiceLocationRecord] {
        locations.filter { $0.customerId == customerID && $0.organizationId == organizationID }
    }

    /// Map pins and address labels have no place for a chooser. A named site must match
    /// exactly. With no site assigned, only one service address can be shown unambiguously.
    static func serviceSite(for locationID: String?, in locations: [ServiceLocationRecord]) -> ServiceLocationRecord? {
        let service = locations.filter { $0.kind != "billing" }
        if let locationID { return service.first { $0.id == locationID } }
        return service.count == 1 ? service.first : nil
    }

    enum Destination: Equatable {
        case direct(URL, fromAccount: Bool)
        case choose([ServiceLocationRecord], missingSite: Bool)
        case unavailable

        func chosen(_ place: ServiceLocationRecord) -> URL? {
            guard case .choose(let places, _) = self, places.contains(place) else { return nil }
            return JobLocationPolicy.directions(for: place.id, in: places)
        }
    }

    /// The caller supplies this customer and workspace's locations, whether live or saved.
    /// A missing assigned site is different from a job with no site. Never replace it silently.
    static func destination(for locationID: String?, in locations: [ServiceLocationRecord],
                            fallback: JobFallbackAddress? = nil) -> Destination {
        let service = locations.filter { $0.kind != "billing" && !$0.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let locationID {
            if let url = directions(for: locationID, in: service) { return .direct(url, fromAccount: false) }
            return service.isEmpty ? .unavailable : .choose(service, missingSite: true)
        }
        if let url = fallback?.directions { return .direct(url, fromAccount: true) }
        if service.count == 1, let only = service.first, let url = directions(for: only.id, in: service) {
            return .direct(url, fromAccount: false)
        }
        return service.isEmpty ? .unavailable : .choose(service, missingSite: false)
    }

    static func directions(for locationID: String?, in locations: [ServiceLocationRecord]) -> URL? {
        guard let locationID, let place = locations.first(where: { $0.id == locationID && $0.kind != "billing" }),
              !place.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Directions.url(address: place.address, coordinates: place.coordinates)
    }
}
