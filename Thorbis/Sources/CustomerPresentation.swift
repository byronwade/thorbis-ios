import SwiftUI

// Customer presentation (design.thorbis.com/customer-presentation, CP-01..CP-18): the estimate
// options, the review, the signature and the invoice, shown to the customer holding the
// technician's phone or iPad inside CustomerModeContainer. One question per screen, the price
// always in view, totals in ink, every number labelled, one commit that names the action and
// the amount, and a full-screen confirmation before the device goes back.

// MARK: - Sizes

/// The customer screens' sizes (CP-05: 17/20/24/34/56 floor on phone; stepped up on iPad).
/// Dynamic Type scales from these.
struct CustomerType {
    let regular: Bool
    init(_ sizeClass: UserInterfaceSizeClass?) { regular = sizeClass == .regular }

    var small: CGFloat { 17 }
    var body: CGFloat { regular ? 22 : 20 }
    var heading: CGFloat { regular ? 28 : 24 }
    var total: CGFloat { regular ? 40 : 34 }
    var target: CGFloat { 56 }
}

/// Filters authenticated job media down to customer-safe stored photos for this exact job & tenant.
enum CustomerSafeJobPhotos {
    static func filter(_ assets: [MediaAssetRecord], jobID: String, organizationID: String) -> [MediaAssetRecord] {
        assets.filter {
            $0.jobId == jobID &&
            $0.organizationId == organizationID &&
            $0.kind == "photo" &&
            !$0.archived &&
            !$0.isSignature &&
            $0.uploadState == "stored"
        }
    }
}

/// Customer-safe full-screen photo gallery: shows photos and optional captions only —
/// no filenames, internal IDs, tags, delete, or markup controls.
struct CustomerJobPhotoGallerySheet: View {
    let photos: [MediaAssetRecord]
    var initialIndex: Int = 0
    @EnvironmentObject private var api: APIClient
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int

    init(photos: [MediaAssetRecord], initialIndex: Int = 0) {
        self.photos = photos
        self.initialIndex = initialIndex
        _index = State(initialValue: min(max(initialIndex, 0), max(photos.count - 1, 0)))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if photos.isEmpty {
                    CustomerStateMessage(symbol: "photo", title: "No photos yet", message: "Photos from today's visit will appear here.")
                } else {
                    TabView(selection: $index) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { offset, photo in
                            VStack(spacing: 12) {
                                CustomerGalleryPhotoImage(record: photo)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                                    .padding(.horizontal, PaperCardMetrics.margin)
                                if let caption = photo.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
                                    Text(caption)
                                        .font(Theme.customerFont(17))
                                        .foregroundStyle(Theme.foreground)
                                        .multilineTextAlignment(.center)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.horizontal, PaperCardMetrics.margin)
                                }
                            }
                            .padding(.vertical, 12)
                            .tag(offset)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
                }
            }
            .background(Theme.canvas)
            .navigationTitle(photos.count > 1 ? "Photo \(index + 1) of \(photos.count)" : "Visit photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ThorbisToolbarItem(placement: .confirmationAction, customerFacing: true) {
                    Button("Done") { dismiss() }
                        .font(Theme.customerFont(17, weight: .medium))
                }
            }
        }
        .accessibilityIdentifier("customer-photo-gallery")
    }
}

private struct CustomerGalleryPhotoImage: View {
    let record: MediaAssetRecord
    @EnvironmentObject private var api: APIClient
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.panel)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                Image(systemName: "photo")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(Theme.muted)
            } else {
                ProgressView()
            }
        }
        .task(id: record.id) {
            image = nil
            failed = false
            do {
                #if DEBUG
                if PaperPreview.enabled, let sample = MediaSample.file(caption: record.caption ?? record.originalFilename, tags: record.tags) {
                    image = UIImage(contentsOfFile: sample.path)
                    failed = (image == nil)
                    return
                }
                #endif
                let file = try await MediaTransfer(api: api).download(mediaID: record.id, filename: record.originalFilename)
                defer { try? FileManager.default.removeItem(at: file) }
                let loaded = UIImage(contentsOfFile: file.path)
                if !Task.isCancelled {
                    image = loaded
                    failed = (loaded == nil)
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

// MARK: - Flow

/// What the customer sees, in order. Pure so the steps and amounts can be tested.
struct CustomerEstimateFlow: Equatable {
    enum Step: Equatable { case choose, review, sign, done }

    let estimate: EstimateRecord
    var step: Step
    var selectedOptionID: String?
    private(set) var issuedRevision: CustomerIssuedEstimateRevision?

    init(estimate: EstimateRecord) {
        self.estimate = estimate
        // CP-08: a single scope has nothing to choose, so it opens on the review.
        step = estimate.status == "approved" ? .done : (Self.options(estimate).isEmpty ? .review : .choose)
    }

    static func options(_ estimate: EstimateRecord) -> [FieldEstimateOption] { estimate.options ?? [] }

    var options: [FieldEstimateOption] { issuedRevision.map { $0.options ?? [] } ?? Self.options(estimate) }
    var hasOptions: Bool { !options.isEmpty }
    var selectedOption: FieldEstimateOption? { options.first { $0.id == selectedOptionID } }

    /// The lines and total being approved: the chosen option's, or the estimate's own.
    var lines: [FieldLine] { hasOptions ? selectedOption?.lines ?? [] : issuedRevision?.lines ?? estimate.lines }
    var currency: String { selectedOption?.currency ?? issuedRevision?.currency ?? estimate.lines.first?.unitPrice.currency ?? "USD" }
    var total: Int? {
        if hasOptions { return selectedOption?.totalAmount }
        return issuedRevision?.totalAmount ?? paperLinesTotal(estimate.lines)
    }
    var totalText: String { total.map { money($0, currency: currency) } ?? "" }

    /// The name of what is being approved, said the way the tech says it.
    var choiceName: String { selectedOption?.title ?? issuedRevision?.title ?? estimate.title }

    var canReview: Bool { !hasOptions || selectedOption != nil }

    /// CP-07: the commit names the action and the amount.
    var reviewTitle: String {
        guard let option = selectedOption else { return "Choose an option" }
        return "Review \(option.title) · \(money(option.totalAmount, currency: option.currency))"
    }
    var approveTitle: String {
        let what = selectedOption.map { "Approve \($0.title)" } ?? "Approve and sign"
        return total == nil ? what : "\(what) · \(totalText)"
    }
    var signTitle: String { total == nil ? "Approve" : "Approve \(totalText)" }

    mutating func choose(_ optionID: String) { selectedOptionID = optionID }
    @discardableResult
    mutating func review() -> Bool {
        guard canReview else { return false }
        step = .review
        return true
    }
    mutating func useIssuedRevision(_ revision: CustomerIssuedEstimateRevision) throws {
        try revision.validate(for: estimate)
        issuedRevision = revision
        if !options.contains(where: { $0.id == selectedOptionID }) { selectedOptionID = nil }
        step = canReview ? (hasOptions && step == .choose ? .choose : .review) : .choose
    }
    mutating func back() {
        switch step {
        case .review: if hasOptions { step = .choose }
        case .sign: step = .review
        case .choose, .done: break
        }
    }
}

/// The reason the commit is still waiting, in words (CP-07, never a silent disabled button).
func customerSignatureHint(name: String, hasInk: Bool) -> String? {
    let missingName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    switch (missingName, hasInk) {
    case (true, false): return "Type your name and sign to finish."
    case (true, true): return "Type your name to finish."
    case (false, false): return "Sign in the box to finish."
    case (false, true): return nil
    }
}

// MARK: - Estimate

/// "Show to customer" for an estimate: choose an option, review it, sign, done.
struct CustomerEstimatePresentation: View {
    let jobID: String?
    let customerName: String
    let onApproved: (EstimateRecord?) -> Void
    let onDone: () -> Void
    let currentAuthority: () -> Bool
    let returnToDocuments: (() -> Void)?
    /// True when the company offers financing; the lender decides per amount (CP-13, CP-14).
    let financing: Bool

    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var flow: CustomerEstimateFlow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choiceRequests = 0
    @State private var pricesFitAcross = false
    @AccessibilityFocusState private var focusedOptionID: String?
    @State private var confirmNotToday = false
    @State private var name: String
    @State private var strokes: [[CGPoint]] = []
    @State private var signingTouchActive = false
    @State private var consentText: String?
    @State private var busy = false
    @State private var error: String?
    @State private var signedAt: Date?
    @State private var signedName = ""
    @State private var offer = FinancingOffer.off
    @State private var showTerms = false
    @State private var inspectedOption: FieldEstimateOption?
    @State private var visitPhotos: [MediaAssetRecord] = []
    @State private var showVisitPhotos = false
    @State private var openingReview = false
    @State private var openingError: String?
    @State private var reviewGeneration: UUID?
    @State private var reviewSessionGeneration: UUID?
    @State private var reviewRequestID = UUID()
    @StateObject private var handoffObservation: CustomerEstimateHandoffObservation
    private var handoff: CustomerEstimateHandoffContext? { handoffObservation.context }
    private var actionBusy: Bool { busy || handoff?.running == true }

    init(estimate: EstimateRecord, jobID: String?, customerName: String, preselectedOptionID: String? = nil,
         financing: Bool = false,
         handoff: CustomerEstimateHandoffContext? = nil, returnToDocuments: (() -> Void)? = nil,
         currentAuthority: @escaping () -> Bool = { true },
         onApproved: @escaping (EstimateRecord?) -> Void, onDone: @escaping () -> Void) {
        self.jobID = jobID
        self.financing = financing
        self.customerName = customerName
        self.onApproved = onApproved
        self.onDone = onDone
        self.currentAuthority = currentAuthority
        self.returnToDocuments = returnToDocuments
        _handoffObservation = StateObject(wrappedValue: CustomerEstimateHandoffObservation(handoff))
        var flow = CustomerEstimateFlow(estimate: estimate)
        if let preselectedOptionID {
            flow.choose(preselectedOptionID)
            flow.review()
        }
        _flow = State(initialValue: flow)
        _name = State(initialValue: handoff?.signature?.signerName ?? handoff?.initialSignerName ?? customerName)
    }

    private var type: CustomerType { CustomerType(sizeClass) }
    /// The proven drawn-signature approval needs a job and a single scope; options go through
    /// the customer action, which records the chosen option with the typed name.
    private var drawnApproval: Bool { jobID != nil && !flow.hasOptions }
    private var showsBackCircle: Bool {
        handoff == nil && returnToDocuments == nil && flow.hasOptions && flow.step == .review && reviewReady && !actionBusy
    }
    private var reviewReady: Bool {
        !openingReview && flow.issuedRevision != nil && reviewGeneration == api.requestGeneration
    }
    /// The total that will be signed, with the sales tax in it shown above it when there is any.
    private var reviewAmountRows: [CustomerAmountRow] {
        if let amounts = CustomerDocumentAmounts(lines: flow.lines, currency: flow.currency), !amounts.taxes.isEmpty {
            return customerAmountRows(amounts, currency: flow.currency, invoice: false)
        }
        return flow.total.map { [CustomerAmountRow(label: "Total", amount: money($0, currency: flow.currency), emphasis: true)] } ?? []
    }
    private var verifiedCustomerLines: [FieldLine]? {
        guard let amounts = CustomerDocumentAmounts(lines: flow.lines, currency: flow.currency),
              amounts.total == flow.total else { return nil }
        return customerEstimateProjection(flow.lines, currency: flow.currency)
    }

    var body: some View {
        ScrollViewReader { proxy in
            presentation
                .onChange(of: choiceRequests) { _, _ in
                    guard let first = flow.options.first, !flow.canReview else { return }
                    proxy.scrollTo(first.id, anchor: .center)
                    focusedOptionID = first.id
                }
                .onChange(of: flow.step) { _, step in
                    if step == .choose, let selected = flow.selectedOptionID {
                        proxy.scrollTo(selected, anchor: .center)
                        focusedOptionID = selected
                    } else {
                        proxy.scrollTo("estimate-page-top", anchor: .top)
                    }
                }
        }
    }

    private var presentation: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let handoff, !handoff.current() {
                        CustomerStateMessage(symbol: "hand.raised", title: "Please hand the device back",
                                             message: "Return the device to your technician to reopen this job.")
                    } else if handoff?.outcome == .unknown {
                        unknownScreen
                    } else if case .retryable(let reason)? = handoff?.outcome {
                        header(eyebrow: "Connection interrupted", title: flow.choiceName)
                        Text(reason).font(Theme.customerFont(type.body)).fixedSize(horizontal: false, vertical: true)
                    } else if case .needsReview(let reason)? = handoff?.outcome {
                        header(eyebrow: "This estimate needs review", title: flow.choiceName)
                        Text(reason).font(Theme.customerFont(type.body)).fixedSize(horizontal: false, vertical: true)
                    } else if handoff?.outcome?.isApproved == true {
                        doneScreen
                    } else if flow.step == .done || reviewReady {
                        switch flow.step {
                        case .choose: chooseScreen
                        case .review: reviewScreen
                        case .sign: signScreen
                        case .done: doneScreen
                        }
                    } else if let openingError {
                        // The bottom bar carries the one action (Try again), so the state is words only.
                        CustomerStateMessage(symbol: "doc.text.magnifyingglass", title: "We couldn’t open your estimate",
                                             message: openingError)
                    } else {
                        CustomerSkeleton(caption: "Opening your estimate…")
                            .accessibilityIdentifier("customer-estimate-opening")
                    }
                }
                // Paper: cards sit 16 from the screen edge; titles add 4 to line up at 20.
                .padding(.horizontal, PaperCardMetrics.margin)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: type.regular ? 1000 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
                .id("estimate-page-top")
                // At accessibility sizes a pinned bar would fill half the screen and hide the options,
                // so the actions follow the content instead (as on the job screen).
                if typeSize.isAccessibilitySize { bottomBar }
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("customer-estimate-presentation-\(flow.estimate.id)")
            if !typeSize.isAccessibilitySize { bottomBar }
        }
        .foregroundStyle(Theme.foreground)
        .task(id: api.requestGeneration) {
            await openReview()
            if handoff != nil, handoff?.signature == nil, handoff?.outcome == nil, reviewReady { await startSigning() }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: flow.step)
        .scrollDisabled(signingTouchActive)
        .onChange(of: flow.selectedOptionID) { _, _ in strokes = [] }
        .sheet(isPresented: $showTerms) { SheetSurface { FinancingTermsSheet(offer: offer, type: type) } }
        .sheet(item: $inspectedOption) { option in
            SheetSurface {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            Text(option.title)
                                .font(Theme.customerFont(type.heading, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)
                            if !option.description.isEmpty {
                                Text(option.description)
                                    .font(Theme.customerFont(type.body))
                                    .foregroundStyle(Theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let projected = customerEstimateProjection(option.lines, currency: option.currency) {
                                let rows = customerSavingsRows(option.lines, currency: option.currency)
                                    + [CustomerAmountRow(label: "Total", amount: money(option.totalAmount, currency: option.currency), emphasis: true)]
                                CustomerIncludedLines(lines: projected, type: type, rows: rows)
                            }
                        }
                        .padding(.horizontal, PaperCardMetrics.margin)
                        .padding(.vertical, 20)
                    }
                    .background(Theme.canvas)
                    .navigationTitle("What's included")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ThorbisToolbarItem(placement: .confirmationAction, customerFacing: true) {
                            Button("Done") { inspectedOption = nil }
                                .font(Theme.customerFont(17, weight: .medium))
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showVisitPhotos) {
            SheetSurface { CustomerJobPhotoGallerySheet(photos: visitPhotos) }
        }
        .task(id: jobID) { await loadVisitPhotos() }
        .task { await loadOffer() }
        .toolbar {
            // PresentDetail.dc.html: a round back circle opposite the lock. Only where this screen is
            // the customer-mode root; pushed hosts (handoff, job documents) already show their back.
            // Paper 37: "Presenting to customer" in the bar (14 Medium, muted) over a single estimate.
            if handoff == nil && returnToDocuments == nil && !flow.hasOptions && flow.step == .review && reviewReady {
                ThorbisToolbarItem(placement: .principal, customerFacing: true) {
                    Text("Presenting to customer").font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            if showsBackCircle {
                ThorbisToolbarItem(placement: .topBarLeading, customerFacing: true) {
                    PaperCircleButton(symbol: "chevron.left", label: "Back to options", size: 44, fill: Theme.fill) { flow.back() }
                        .accessibilityIdentifier("customer-estimate-back-to-options")
                }
            }
        }
        .thorbisConfirm("Not ready to decide?",
                        message: "You can think about it and decide later, or decline this estimate now.",
                        isPresented: $confirmNotToday,
                        actions: [
                            ThorbisConfirmAction("I'll think about it") { onDone() },
                            ThorbisConfirmAction("No thanks, decline", role: .destructive) { Task { await decline() } },
                        ])
    }

    // MARK: Screens

    private var chooseScreen: some View {
        VStack(alignment: .leading, spacing: 18) {
            header(eyebrow: flow.issuedRevision?.title ?? flow.estimate.title, title: "Choose your fix")
            if choiceRequests > 0 && !flow.canReview {
                Text("Choose one option to review its details.")
                    .font(Theme.customerFont(type.small)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            let options = flow.options
            let canCompareAcross = type.regular && !typeSize.isAccessibilitySize && (2...3).contains(options.count)
            let layout = canCompareAcross && pricesFitAcross
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                : AnyLayout(VStackLayout(spacing: 16))
            layout {
                ForEach(options) { optionCard($0) }
            }
            .frame(maxWidth: .infinity)
            .background {
                if canCompareAcross { measureOptionPrices(options) }
            }
            if options.contains(where: { offer.example(for: $0.totalAmount) != nil }) { seeTerms }
            if !visitPhotos.isEmpty {
                Button { showVisitPhotos = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle").accessibilityHidden(true)
                        Text("See job photos (\(visitPhotos.count))")
                            .font(Theme.customerFont(type.small, weight: .medium))
                    }
                    .foregroundStyle(Theme.foreground)
                    .frame(maxWidth: .infinity, minHeight: type.target)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("customer-see-job-photos")
            }
        }
    }

    private func loadVisitPhotos() async {
        guard let jobID, let orgID = session.activeOrganization?.id,
              session.can("job.view", feature: "jobs"),
              flow.estimate.organizationId == orgID else {
            visitPhotos = []
            return
        }
        guard let page = try? await api.fieldMediaPage(jobID), !Task.isCancelled else { return }
        visitPhotos = CustomerSafeJobPhotos.filter(page.items, jobID: jobID, organizationID: orgID)
    }

    /// The lender's disclosure is one tap from any monthly number (CP-14).
    @ViewBuilder private var seeTerms: some View {
        if offer.disclosure != nil {
            Button { showTerms = true } label: {
                Text("See \(offer.lenderName) terms").font(Theme.customerFont(type.body)).underline()
                    .foregroundStyle(Theme.brandText)
                    .frame(minHeight: type.target, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
    }

    /// Measure only the text at its natural size. A single set of buttons keeps selection
    /// and VoiceOver focus intact as an iPad window or the customer's text size changes.
    private func measureOptionPrices(_ options: [FieldEstimateOption]) -> some View {
        GeometryReader { available in
            let width = available.size.width
            let count = CGFloat(options.count)
            ZStack {
                ForEach(options) { option in
                    Text(money(option.totalAmount, currency: option.currency))
                }
            }
            .font(Theme.customerMonoFont(type.total, weight: .medium))
            .tracking(-0.6)
            .fixedSize()
            .onGeometryChange(for: Bool.self) { text in
                // Two 16pt card insets and a 16pt gutter between cards.
                return (text.size.width.rounded(.up) + 32) * count + 16 * (count - 1) <= width
            } action: { pricesFitAcross = $0 }
            .hidden().accessibilityHidden(true)
        }
        .allowsHitTesting(false)
    }

    /// One selection button owns the name, price and check. Reading the scope or inspecting
    /// the line items never changes the customer's choice.
    private func optionCard(_ option: FieldEstimateOption) -> some View {
        let selected = flow.selectedOptionID == option.id
        let total = money(option.totalAmount, currency: option.currency)
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            Button { flow.choose(option.id) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(option.title)
                            .font(Theme.customerFont(type.heading, weight: .medium))
                            .tracking(-0.2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 24, weight: .regular))
                            .foregroundStyle(selected ? Theme.ink : Theme.muted)
                            .accessibilityHidden(true)
                    }
                    CustomerOptionPrice(total: total, selected: selected, type: type)
                }
                .foregroundStyle(Theme.foreground)
                .frame(maxWidth: .infinity, minHeight: type.target, alignment: .topLeading)
                .padding(.horizontal, 16).padding(.top, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(selected ? "\(option.title), selected" : "Choose \(option.title)")
            .accessibilityValue("Total \(total)")
            .accessibilityHint("Selects this option for review without approving it")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityFocused($focusedOptionID, equals: option.id)
            .id(option.id)
            if let saved = customerSavingsText(option.lines, currency: option.currency) {
                Text("Includes savings of \(saved)")
                    .font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.top, 6)
            }
            if let example = offer.example(for: option.totalAmount) {
                CustomerFinancingLine(example: example, type: type)
                    .padding(.horizontal, 16).padding(.top, 6)
            }
            if !option.description.isEmpty {
                optionDescription(option)
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
            }
            if !option.lines.isEmpty {
                Button { inspectedOption = option } label: {
                    HStack(spacing: 6) {
                        Text("See what's included")
                            .font(Theme.customerFont(type.small, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        PaperChevron()
                    }
                    .foregroundStyle(Theme.foreground)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: type.target, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("See what's included in \(option.title)")
                .accessibilityIdentifier("customer-option-included-\(option.id)")
            }
        }
        .padding(.bottom, option.lines.isEmpty ? 16 : 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(selected ? Theme.chosen : Color.clear, in: shape)
        .panelBackground(cornerRadius: Theme.cardRadius)
        .overlay(shape.strokeBorder(Theme.ink, lineWidth: selected ? 2 : 0).allowsHitTesting(false))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
    }

    @ViewBuilder private func optionDescription(_ option: FieldEstimateOption) -> some View {
        if let jobID, let revision = flow.issuedRevision {
            let record = flow.estimate
            let scope = JobDocumentScope(jobID: jobID, organizationID: record.organizationId, customerID: record.customerId)
            let access = DocumentDescriptionAccess(
                identity: .estimate(scope: scope, record: record, issued: revision),
                organizationID: record.organizationId, capability: "estimate.view", feature: "estimates",
                sourceGeneration: reviewSessionGeneration, fresh: reviewReady,
                active: flow.step == .choose && currentAuthority() && handoff?.current() != false,
                scopeValid: scope.contains(record, requestedID: record.id) && revision.estimateId == record.id &&
                    revision.revisionNumber == record.currentRevisionNumber &&
                    (revision.options?.contains(where: { $0.id == option.id }) == true))
            ReadOnlyDocumentDescription(text: option.description, fontSize: type.small, access: access,
                                        customerFacing: true, accessibilityContext: "\(option.title) option")
        } else {
            // Standalone presentations without a job retain their complete original description.
            Text(option.description).font(Theme.customerFont(type.small)).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "What's included": the chosen option (or the single scope) with every line in full,
    /// its quantity and amount, and the total that will be signed.
    private var reviewScreen: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let option = flow.selectedOption {
                let index = flow.options.firstIndex { $0.id == option.id }
                header(eyebrow: "Option \((index ?? 0) + 1) of \(flow.options.count)", title: "Review your choice")
                choiceSummary(option)
            } else {
                // Paper 37: the business, who the estimate is for, its total as the hero, its number.
                presentHero
            }
            if !visitPhotos.isEmpty {
                Button { showVisitPhotos = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle").accessibilityHidden(true)
                        Text("See job photos (\(visitPhotos.count))")
                            .font(Theme.customerFont(type.small, weight: .medium))
                    }
                    .foregroundStyle(Theme.foreground)
                    .frame(maxWidth: .infinity, minHeight: type.target)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("customer-see-job-photos")
            }
            if let projected = verifiedCustomerLines {
                CustomerSummaryLabel(count: projected.charges.count, type: type)
                CustomerIncludedLines(lines: projected, type: type,
                                      rows: customerSavingsRows(flow.lines, currency: flow.currency) + reviewAmountRows)
            } else {
                Text("These amounts couldn't be verified. Hand the device back to your technician.")
                    .font(Theme.customerFont(type.body))
            }
            if let total = flow.total, let example = offer.example(for: total) {
                CustomerFinancingLine(example: example, type: type)
                seeTerms
            }
        }
    }

    /// Paper 37 "Present to customer": the business mark and name, "Estimate for Danielle" (22 Bold),
    /// the total (52 Bold) and the estimate's number, all centred. The title stays the page's header.
    private var presentHero: some View {
        VStack(alignment: .center, spacing: 0) {
            PaperIcon(.customerHome, size: 24, color: Theme.foreground)
            .frame(width: 56, height: 56)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                .accessibilityHidden(true)
                .padding(.top, 20)
            if let business = session.activeOrganization?.name, !business.isEmpty {
                Text(business).font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.subtle)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
            Text(presentTitle).font(Theme.customerFont(type.regular ? type.heading : 22, weight: .bold)).tracking(-0.2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 24)
            if flow.total != nil {
                Text(flow.totalText).font(Theme.paymentAmountFont()).tracking(-1.56)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .padding(.top, 6)
            }
            Text("EST-\(RecordReference.tail(flow.estimate.id))").font(Theme.font(15)).foregroundStyle(Theme.muted)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
    }

    /// "Estimate for Danielle": the customer's first name, as Paper 37 says it.
    private var presentTitle: String {
        guard let first = customerName.split(separator: " ").first else { return "Your estimate" }
        return "Estimate for \(first)"
    }

    /// Keep the chosen scope readable at large sizes. The amount and Change action may wrap
    /// onto a separate row, leaving the full card width for the description.
    private func choiceSummary(_ option: FieldEstimateOption) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let title = Text(option.title).font(Theme.customerFont(type.heading, weight: .medium))
            let amount = CustomerEstimateAmount(text: flow.totalText, size: type.body)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        title.fixedSize()
                        Spacer(minLength: 0)
                        amount.fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    title.fixedSize(horizontal: false, vertical: true)
                    amount
                }
            }
            if !option.description.isEmpty {
                Text(option.description).font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { flow.back() } label: {
                Text("Change option").font(Theme.customerFont(type.small, weight: .medium))
                    .foregroundStyle(Theme.brandText)
                    .frame(maxWidth: .infinity, minHeight: type.target, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .disabled(actionBusy)
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelBackground(cornerRadius: Theme.cardRadius)
    }

    private var signScreen: some View {
        VStack(alignment: .leading, spacing: 18) {
            header(eyebrow: "\(flow.choiceName) · \(flow.totalText)", title: "Sign to approve")
            Text(consentText ?? "By signing, I approve \"\(flow.choiceName)\" for \(flow.totalText) as shown.")
                .font(Theme.customerFont(type.body))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Your full name").font(Theme.customerFont(type.small, weight: .medium)).foregroundStyle(Theme.muted)
                TextField("Your full name", text: $name, prompt: .placeholder("Your full name"))
                    .textContentType(.name)
                    .font(Theme.customerFont(type.body))
                    .padding(.horizontal, 16)
                    .frame(minHeight: type.target)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Your signature").font(Theme.customerFont(type.small, weight: .medium)).foregroundStyle(Theme.muted)
                    Spacer()
                    if SignatureInk.hasInk(strokes) {
                        Button("Clear") { strokes = [] }
                            .font(Theme.customerFont(type.small, weight: .semibold))
                            .foregroundStyle(Theme.brandText)
                            .frame(minWidth: type.target, minHeight: type.target)
                    }
                }
                // Paper 38A: brand ink on the card, a hairline to sign on and the signer under it.
                ZStack(alignment: .bottom) {
                    SignaturePad(strokes: $strokes, ink: Theme.brand, surface: Theme.card, onDrawing: { signingTouchActive = $0 })
                    CustomerSignatureGuide(name: name, showsHint: !SignatureInk.hasInk(strokes), type: type)
                }
                .frame(height: type.regular ? 260 : 220)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                // One element for the pad: the guide inside is hidden, which would hide these too.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Signature box. Sign with your finger.")
                .accessibilityIdentifier("customer-estimate-signature-pad")
                .accessibilityValue(handoff?.signature != nil ? "Signature saved for this estimate" : SignatureInk.hasInk(strokes) ? "Signature entered" : "Signature required")
                .allowsHitTesting(handoff?.submissionStarted != true)
            }
            if let error {
                ProblemLine(message: error, font: Theme.customerFont(type.body))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var doneScreen: some View {
        VStack(alignment: .center, spacing: 18) {
            CustomerSuccessMark().padding(.top, 40)
            if flow.total != nil {
                CustomerEstimateAmount(text: flow.totalText, size: type.total, tracking: -1)
            }
            Text("Approved").font(Theme.customerFont(type.heading, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text(doneSentence).font(Theme.customerFont(type.body)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(handoff == nil && returnToDocuments == nil ? "Thank you. Please hand the device back to your technician." : "This estimate is approved. Continue when you're ready.")
                .font(Theme.customerFont(type.body)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var doneSentence: String {
        let what = flow.choiceName
        if let handoff {
            if let signer = handoff.approvedSignerName { return "\(what), signed by \(signer)." }
            return "\(what) is approved."
        }
        if let signedAt {
            return "\(what), signed by \(signedName) at \(signedAt.tradeTime)."
        }
        if let signature = flow.estimate.approvalSignature {
            return "\(what), signed by \(signature.signerName)."
        }
        return "\(what) is approved."
    }

    // MARK: Bottom bar (one ink commit, CP-07)

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 10) {
            if let handoff, handoff.outcome != nil {
                if handoff.outcome?.isApproved == true {
                    CustomerPresentationCommit(title: handoff.continueTitle, enabled: true, busy: false, type: type, action: onDone)
                } else if case .retryable? = handoff.outcome {
                    CustomerPresentationCommit(title: "Try again", enabled: handoff.canApprove(), busy: actionBusy, type: type) {
                        handoff.run {
                            await handoff.recoverPreparation()
                            guard handoff.outcome == nil else { return }
                            await approve()
                        }
                    }
                } else if handoff.outcome == .unknown, handoff.retryVerified {
                    CustomerPresentationCommit(title: "Retry exact approval", enabled: handoff.canApprove(), busy: actionBusy, type: type) {
                        handoff.run { await approve() }
                    }
                }
                CustomerSecondaryButton(title: "Back to selected work", type: type, action: handoff.backToReview)
            } else if flow.step == .done || reviewReady {
            switch flow.step {
            case .choose:
                CustomerPresentationCommit(title: flow.reviewTitle, pricedAction: flow.canReview ? ("Review", flow.totalText) : nil,
                                           enabled: true, busy: false, type: type) {
                    if !flow.review() { choiceRequests += 1 }
                }
                .accessibilityIdentifier("customer-review-choice")
                if let error { hint(error, danger: true) }
                CustomerQuietActions {
                    CustomerTextButton(title: "Not today", type: type) { confirmNotToday = true }
                    if let returnToDocuments {
                        CustomerTextButton(title: "Job documents", type: type, action: returnToDocuments)
                            .disabled(actionBusy || openingReview)
                            .accessibilityLabel("Back to job documents")
                    }
                }
            case .review:
                if !flow.hasOptions {
                    Text("Have a question? Ask your technician").font(Theme.font(14)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 2)
                }
                CustomerPresentationCommit(title: flow.approveTitle, pricedAction: flow.total == nil ? nil : ("Approve", flow.totalText),
                                           enabled: verifiedCustomerLines != nil, busy: actionBusy, type: type) { Task { await startSigning() } }
                    .accessibilityIdentifier("customer-estimate-approve")
                if let error { hint(error, danger: true) }
                CustomerQuietActions {
                    if flow.hasOptions && !showsBackCircle {
                        CustomerTextButton(title: "Back to options", type: type) { flow.back() }
                    }
                    CustomerTextButton(title: "Not today", type: type) { confirmNotToday = true }
                }
                if let returnToDocuments {
                    CustomerTextButton(title: "Back to job documents", type: type, action: returnToDocuments)
                        .disabled(actionBusy || openingReview)
                }
            case .sign:
                let reason = customerSignatureHint(name: name, hasInk: SignatureInk.hasInk(strokes))
                CustomerPresentationCommit(title: flow.signTitle, pricedAction: flow.total == nil ? nil : ("Approve", flow.totalText),
                                           enabled: reason == nil || handoff?.signature != nil, busy: actionBusy, type: type) {
                    if let handoff { handoff.run { await approve() } } else { Task { await approve() } }
                }
                .accessibilityIdentifier(handoff == nil ? "customer-estimate-submit-approval" : "handoff-submit-approval")
                if let reason { hint(reason) }
                CustomerTextButton(title: "Back", type: type) {
                    if let handoff { handoff.backToReview() } else { flow.back(); error = nil }
                }
            case .done:
                if let returnToDocuments {
                    CustomerPresentationCommit(title: "Back to job documents", enabled: true, busy: false, type: type, action: returnToDocuments)
                        .disabled(actionBusy)
                    CustomerSecondaryButton(title: "Hand back to technician", type: type, action: onDone)
                        .disabled(actionBusy)
                } else {
                    CustomerPresentationCommit(title: "Hand back to technician", enabled: true, busy: false, type: type, action: onDone)
                }
            }
            } else {
                if openingError != nil {
                    CustomerPresentationCommit(title: "Try again", enabled: true, busy: openingReview, type: type) { Task { await openReview() } }
                }
                CustomerSecondaryButton(title: "Not today", type: type) { onDone() }
                if let returnToDocuments {
                    CustomerSecondaryButton(title: "Back to job documents", type: type, action: returnToDocuments)
                        .disabled(actionBusy || openingReview)
                }
            }
        }
        .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: type.regular ? 640 : .infinity)
        .frame(maxWidth: .infinity)
        .background(Theme.canvas)
        .disabled(actionBusy && handoff == nil)
    }

    private var unknownScreen: some View {
        VStack(alignment: .leading, spacing: 18) {
            header(eyebrow: "Approval needs confirmation", title: flow.choiceName)
            Text("Your approval may have been received. Check its current state before trying again.")
                .font(Theme.customerFont(type.body)).fixedSize(horizontal: false, vertical: true)
            CustomerSecondaryButton(title: "Check approval", type: type) {
                if let handoff { Task { await handoff.checkOutcome() } }
            }
        }
    }

    private func hint(_ text: String, danger: Bool = false) -> some View {
        Text(text).font(Theme.customerFont(type.small)).foregroundStyle(danger ? Theme.destructive : Theme.muted)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    /// Paper 37 / 38: the title in the largest Bold, the quiet line (who, which option) under it in
    /// muted at the customer floor, then one plain-language sentence.
    private func header(eyebrow: String, title: String, summary: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Theme.customerFont(type.total, weight: .bold)).tracking(-0.6)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            Text(eyebrow).font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if let summary, !summary.isEmpty {
                Text(summary).font(Theme.customerFont(type.small)).foregroundStyle(Theme.subtle)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: Actions

    @State private var standaloneLink: (token: String, action: PublicEstimateAction)?
    private var link: (token: String, action: PublicEstimateAction)? {
        get { handoff?.link ?? standaloneLink }
        nonmutating set { if let handoff { handoff.link = newValue } else { standaloneLink = newValue } }
    }

    /// One request for every total on screen; any failure simply shows no financing.
    private func loadOffer() async {
        guard financing, currentAuthority() else { return }
        let amounts = flow.hasOptions ? flow.options.map(\.totalAmount) : (flow.total.map { [$0] } ?? [])
        offer = await api.financingOffer(amounts: amounts)
    }

    private func openReview() async {
        guard currentAuthority(), flow.estimate.status != "approved" else { return }
        if let handoff {
            guard handoff.current() else { return }
            if handoff.signature != nil || handoff.outcome != nil || handoff.running {
                try? flow.useIssuedRevision(handoff.reviewed.revision)
                flow.selectedOptionID = handoff.reviewed.optionID
                flow.step = handoff.outcome?.isApproved == true ? .done : .sign
                reviewGeneration = api.requestGeneration
                reviewSessionGeneration = session.generation
                return
            }
        }
        let requestID = UUID(), generation = api.requestGeneration, sessionGeneration = session.generation
        reviewRequestID = requestID
        reviewGeneration = nil
        reviewSessionGeneration = nil
        openingReview = true
        openingError = nil
        error = nil
        if handoff == nil { link = nil; uploadedSignature = nil }
        consentText = handoff?.link?.action.consentText
        strokes = []
        defer { if reviewRequestID == requestID { openingReview = false } }
        do {
            if let handoff { try await handoff.validate() }
            let revision = try await api.customerIssuedEstimateRevision(for: flow.estimate, currentAuthority: { currentAuthority() && handoff?.current() != false })
            try Task.checkCancellation()
            if let handoff {
                guard handoff.current(), handoff.canApprove(), revision == handoff.reviewed.revision else {
                    throw Problem(title: "This estimate changed. Review its current terms again.", status: 409, detail: nil)
                }
            }
            guard currentAuthority(), reviewRequestID == requestID, generation == api.requestGeneration else { return }
            try flow.useIssuedRevision(revision)
            reviewGeneration = generation
            reviewSessionGeneration = sessionGeneration
        } catch is CancellationError {
        } catch {
            guard reviewRequestID == requestID, generation == api.requestGeneration else { return }
            openingError = error.customerSentence(.openEstimate)
        }
    }

    private func startSigning() async {
        error = nil
        guard currentAuthority(), handoff?.current() != false, handoff?.canApprove() != false, reviewReady,
              verifiedCustomerLines != nil, let revision = flow.issuedRevision else {
            openingError = "Ask your technician to reopen the current estimate."
            reviewGeneration = nil
            return
        }
        guard !drawnApproval else { flow.step = .sign; return }
        let generation = api.requestGeneration
        busy = true
        defer { busy = false }
        do {
            let opened: (token: String, action: PublicEstimateAction)
            if let retained = handoff?.link { opened = retained }
            else { opened = try await api.openInPersonEstimateApproval(revision, currentAuthority: { currentAuthority() && handoff?.current() != false && handoff?.canApprove() != false }) }
            try Task.checkCancellation()
            guard currentAuthority(), generation == api.requestGeneration else { return }
            guard handoff?.current() != false, handoff?.canApprove() != false else { return }
            link = opened
            consentText = opened.action.consentText
            flow.step = .sign
        } catch is CancellationError {
        } catch {
            self.error = error.customerSentence(.approve)
        }
    }

    private func approve() async {
        guard currentAuthority(), reviewReady, let revision = flow.issuedRevision, let generation = reviewGeneration else { return }
        let signer = handoff?.signature?.signerName ?? name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !signer.isEmpty, signer.count <= 120, SignatureInk.hasInk(strokes) || handoff?.signature != nil else { return }
        guard handoff?.current() != false, handoff?.canApprove() != false else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            if let handoff, let jobID {
                // Only the package the customer reviewed may be sent: if the screen now shows another one, refuse.
                guard flow.selectedOptionID == handoff.reviewed.optionID else {
                    // Nothing is recorded on the estimate: the reviewed package is put back on screen to approve.
                    if let reviewedOption = handoff.reviewed.optionID { flow.choose(reviewedOption) }
                    flow.step = .review; strokes = []
                    error = "That package isn't the one you reviewed. Your reviewed package is shown again."
                    return
                }
                // The handoff's one per-estimate approval, shared with approving several at once.
                let sent = try await handoff.submitApproval(api: api, jobID: jobID, signer: signer, png: { SignatureInk.png(strokes) },
                                                            drawn: drawnApproval, stillCurrent: { currentAuthority() && generation == api.requestGeneration })
                if sent == .cannotSign { error = "This estimate can't be signed here. Ask your technician."; return }
                guard sent == .submitted else { return }
            } else if handoff != nil {
                return
            } else if drawnApproval, let jobID {
                let mediaID = try await uploadSignature(jobID: jobID)
                try Task.checkCancellation()
                guard currentAuthority(), generation == api.requestGeneration else { return }
                let input = FieldSignatureInput(signerName: signer, signedAt: ThorbisAPICoding.makeISO8601Formatter().string(from: Date()), imageMediaId: mediaID)
                let approved = try await api.approveFieldEstimate(flow.estimate.id, revisionNumber: revision.revisionNumber, signature: input)
                guard currentAuthority(), generation == api.requestGeneration else { return }
                onApproved(approved)
            } else if let link {
                let action = link.action
                guard let nonce = action.nonce, let consentVersion = action.consentVersion,
                      action.canApprove(signerName: signer, consent: true, selectedOptionID: flow.selectedOptionID) else {
                    error = "This estimate can't be signed here. Ask your technician."
                    return
                }
                // The drawing is kept with the job; the server records the typed name and option.
                if let jobID { _ = try? await uploadSignature(jobID: jobID) }
                try Task.checkCancellation()
                guard currentAuthority(), generation == api.requestGeneration else { return }
                guard handoff?.current() != false, handoff?.canApprove() != false else { return }
                let decision = handoff?.publicDecision ?? PublicEstimateActionDecision.approve(
                    revisionNumber: action.revisionNumber, nonce: nonce, contentHash: action.contentHash,
                    signerName: signer, consentVersion: consentVersion, consent: true, optionID: flow.selectedOptionID)
                handoff?.publicDecision = decision
                handoff?.submissionStarted = true; handoff?.retryVerified = false
                let patch = try await api.decidePublicDocumentAction(token: link.token, decision: decision)
                guard currentAuthority(), generation == api.requestGeneration else { return }
                if let handoff {
                    guard handoff.current() else { return }
                    guard handoff.canApprove() else { handoff.report(.unknown); return }
                    handoff.report(await handoff.publicConfirmed(patch))
                } else { onApproved(nil) }
            } else {
                return
            }
            signedName = signer
            signedAt = Date()
            if handoff == nil || handoff?.outcome?.isApproved == true { flow.step = .done }
        } catch is CancellationError {
            handoff?.reportCancelledSend()
        } catch {
            handoff?.reportApprovalFailure(error)
            self.error = error.customerSentence(.approve)
        }
    }

    @State private var uploadedSignature: (strokes: [[CGPoint]], mediaID: String)?

    private func uploadSignature(jobID: String) async throws -> String {
        guard currentAuthority() else { throw CancellationError() }
        if let handoff {
            guard handoff.current(), handoff.canApprove(), let intent = handoff.signature else { throw CancellationError() }
            if let id = handoff.uploadedMediaID { return id }
            let asset = try await handoff.transfer.upload(jobID: jobID, clientAssetID: intent.clientAssetID, kind: "photo", mime: "image/png",
                originalFilename: "signature.png", data: intent.png, tags: ["signature"],
                expectedOrganizationID: handoff.reviewed.estimate.organizationId,
                currentAuthority: { handoff.current() && handoff.canApprove() })
            guard handoff.current(), handoff.canApprove() else { throw CancellationError() }
            handoff.uploadedMediaID = asset.id
            return asset.id
        }
        if let uploadedSignature, uploadedSignature.strokes == strokes { return uploadedSignature.mediaID }
        guard let data = SignatureInk.png(strokes) else {
            throw Problem(title: "The signature could not be saved. Try again.", status: nil, detail: nil)
        }
        let transfer: MediaTransfer
        #if DEBUG
        if PaperPreview.isJobEstimateHandoff {
            transfer = MediaTransfer(api: api, storageSession: PaperPreview.handoffStorageTransport())
        } else { transfer = MediaTransfer(api: api) }
        #else
        transfer = MediaTransfer(api: api)
        #endif
        let asset = try await transfer.upload(jobID: jobID, clientAssetID: UUID().uuidString, kind: "photo", mime: "image/png",
            originalFilename: "signature.png", data: data, tags: ["signature"],
            expectedOrganizationID: flow.estimate.organizationId, currentAuthority: { currentAuthority() })
        guard currentAuthority() else { throw CancellationError() }
        uploadedSignature = (strokes, asset.id)
        return asset.id
    }

    private func decline() async {
        guard currentAuthority(), reviewReady, let revision = flow.issuedRevision, let generation = reviewGeneration else { return }
        busy = true
        defer { busy = false }
        do {
            let declined = try await api.declineFieldEstimate(flow.estimate.id, revisionNumber: revision.revisionNumber)
            guard currentAuthority(), generation == api.requestGeneration else { return }
            onApproved(declined)
            onDone()
        } catch is CancellationError {
        } catch {
            self.error = error.customerSentence(.decline)
        }
    }
}

// MARK: - Invoice

/// The line under "Pay in full" on the customer's pay screen. Paying in full hands back to the
/// technician's collect screen, so it names only what that screen offers in this build: with
/// Tap to Pay off (TapToPayReadiness.buildEnabled), a card is paid through the code to scan.
enum CustomerPayWords {
    static func payInFullDetail(tapToPayEnabled: Bool) -> String {
        tapToPayEnabled
            ? "Card or Tap to Pay with your technician"
            : "Your technician shows a code to pay by card, or takes cash or check"
    }
}

/// "Show to customer" for an invoice: what was done, what it cost, what is due, then sign or
/// hand back to pay. Payment itself stays with the technician's collect screen.
struct CustomerInvoicePresentation: View {
    private let openedInvoice: InvoiceRecord
    let customerName: String
    /// True when the customer should sign for the work on this device.
    let canSign: Bool
    /// The technician takes payment next on the collect screen; nil when they can't.
    let onPay: (() -> Void)?
    /// True when the company offers financing and this person may send an application.
    let financing: Bool
    let onSigned: (InvoiceRecord) -> Void
    let onDone: () -> Void
    let currentAuthority: () -> Bool

    @EnvironmentObject private var api: APIClient
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var offer = FinancingOffer.off
    @State private var applications: [FinancingApplication] = []
    @State private var payChoice: CustomerPayChoice?
    @State private var otherPhone: String?
    @State private var applicationKey = UUID().uuidString
    @State private var sent: FinancingApplication?
    @State private var showTerms = false
    /// The invoice as re-read after the lender funded it while this screen was open.
    @State private var reloadedInvoice: InvoiceRecord?
    private var invoice: InvoiceRecord { reloadedInvoice ?? openedInvoice }
    @State private var signing = false
    @State private var name: String
    @State private var strokes: [[CGPoint]] = []
    @State private var signingTouchActive = false
    @State private var busy = false
    @State private var error: String?
    @State private var signedBy: String?

    /// Opens on "Choose how to pay" once the offer loads (the pay-screen preview).
    private let opensPayChoice: Bool

    init(invoice: InvoiceRecord, customerName: String, canSign: Bool, onPay: (() -> Void)?, financing: Bool = false,
         initiallySigning: Bool = false, opensPayChoice: Bool = false, currentAuthority: @escaping () -> Bool = { true },
         onSigned: @escaping (InvoiceRecord) -> Void, onDone: @escaping () -> Void) {
        openedInvoice = invoice
        self.opensPayChoice = opensPayChoice
        self.customerName = customerName
        self.canSign = canSign
        self.onPay = onPay
        self.financing = financing
        self.onSigned = onSigned
        self.onDone = onDone
        self.currentAuthority = currentAuthority
        _name = State(initialValue: customerName)
        _signing = State(initialValue: initiallySigning)
    }

    private var type: CustomerType { CustomerType(sizeClass) }
    private var verifiedAmounts: CustomerDocumentAmounts? {
        CustomerDocumentAmounts(lines: invoice.lines, currency: invoice.currency, amountPaid: invoice.amountPaid)
    }
    private var total: Int? { verifiedAmounts?.total }
    private var due: Int? {
        guard let amounts = verifiedAmounts, invoice.status != "draft", invoice.status != "void" else { return nil }
        return max(amounts.due, 0)
    }
    private var dueText: String { due.map { money($0, currency: invoice.currency) } ?? "Unavailable" }
    private var amountsVerified: Bool { due != nil }
    private var authorized: Bool {
        signedBy != nil || (invoice.customerAuthorization.map { $0.linesRevision == invoice.linesRevision } ?? false)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let sent { sentScreen(sent) } else if signing { signScreen } else if payChoice != nil { payScreen } else { invoiceScreen }
                }
                .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 8).padding(.bottom, 24)
                .frame(maxWidth: type.regular ? 760 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
                if typeSize.isAccessibilitySize { bottomBar }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollDisabled(signingTouchActive)
            if !typeSize.isAccessibilitySize { bottomBar }
        }
        .foregroundStyle(Theme.foreground)
        .animation(.easeOut(duration: 0.2), value: payChoice)
        .sheet(isPresented: $showTerms) { SheetSurface { FinancingTermsSheet(offer: offer, type: type) } }
        .task { await loadFinancing() }
    }

    /// The lender's example for the amount due, when the company finances it (CP-13, range rule).
    /// Nothing new to apply for while an application is still out with the lender.
    private var dueExample: FinancingExample? {
        guard let due, due > 0, !applications.contains(where: \.isOpen) else { return nil }
        return offer.example(for: due)
    }

    /// The customer signs for the work before paying (the bottom bar's order).
    private var needsSignature: Bool { canSign && amountsVerified && !authorized && invoice.jobId != nil }
    private var latestApplication: FinancingApplication? { applications.first }
    private var financingStatus: String? { latestApplication.flatMap { FinancingWords.status($0, forCustomer: true) } }

    private var invoiceScreen: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Paper 38D: a centred hero. The quiet label, the amount in the largest Bold, who it's for.
            VStack(alignment: .center, spacing: 2) {
                if let due {
                    if due > 0 {
                        Text("Amount due").font(Theme.customerFont(type.small, weight: .semibold)).foregroundStyle(Theme.muted)
                            .accessibilityAddTraits(.isHeader)
                        Text(dueText).font(Theme.customerMonoFont(type.total + 8, weight: .bold)).tracking(-1)
                            .minimumScaleFactor(0.6).lineLimit(1)
                            .padding(.top, 6)
                    } else if invoice.status == "paid", (verifiedAmounts?.paid ?? 0) > 0 {
                        Text("Paid in full").font(Theme.customerFont(type.total, weight: .bold)).tracking(-0.6)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text("No balance due").font(Theme.customerFont(type.total, weight: .bold)).tracking(-0.6)
                            .accessibilityAddTraits(.isHeader)
                    }
                } else {
                    Text(invoice.status == "void" ? "Voided invoice" : invoice.status == "draft" ? "Draft invoice" : "Amount unavailable")
                        .font(Theme.customerFont(type.total, weight: .bold)).tracking(-0.6)
                        .accessibilityAddTraits(.isHeader)
                    Text("Ask the technician for an updated invoice before signing or paying.")
                        .font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
                Text("Invoice for \(customerName)").font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                // CP-17: where the application stands, in words. Paper 38G: an approval is a success pill.
                if let financingStatus {
                    if latestApplication?.status == "approved" {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.success).accessibilityHidden(true)
                            Text(financingStatus).font(Theme.customerFont(type.small, weight: .medium))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(Theme.foreground)
                        .padding(.top, 10)
                    } else {
                        Text(financingStatus).font(Theme.customerFont(type.body)).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 6)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            CustomerLinesCard(lines: invoice.lines, currency: invoice.currency, type: type, rows: amountRows)
            // Paper 38D: "Pay over time" is its own row under the invoice, once paying is the next step.
            if !needsSignature, let example = dueExample {
                Button { pay() } label: {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Pay over time").font(Theme.customerFont(type.small, weight: .medium))
                            CustomerFinancingLine(example: example, type: type)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        PaperChevron()
                            .foregroundStyle(Theme.muted).accessibilityHidden(true)
                    }
                    .foregroundStyle(Theme.foreground)
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: type.target, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .panelBackground(cornerRadius: Theme.cardRadius)
                .accessibilityHint("Shows how to pay over time")
            }
            if let signedBy {
                Label("Signed by \(signedBy)", systemImage: "signature")
                    .font(Theme.customerFont(type.body)).foregroundStyle(Theme.foreground)
            } else if let signature = invoice.customerAuthorization, signature.linesRevision == invoice.linesRevision {
                Label("Signed by \(signature.signerName)", systemImage: "signature")
                    .font(Theme.customerFont(type.body)).foregroundStyle(Theme.foreground)
            }
        }
    }

    /// CP: Total, Paid, Amount due as labelled rows, amount due last and largest; savings sit
    /// above them as their own labelled row (CP-06).
    private var amountRows: [CustomerAmountRow] {
        customerSavingsRows(invoice.lines, currency: invoice.currency)
            + (CustomerDocumentAmounts(lines: invoice.lines, currency: invoice.currency, amountPaid: invoice.amountPaid)
                .map { customerAmountRows($0, currency: invoice.currency) } ?? [])
    }

    // MARK: Choose how to pay (CP-15, CP-16)

    private var payScreen: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text(payChoice?.title ?? "").font(Theme.customerFont(type.total, weight: .bold)).tracking(-0.6)
                    .accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
                Text("Invoice for \(customerName)").font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 4)
            if payChoice?.canPayInFull == true {
                payCard(.inFull, title: "Pay in full") {
                    Text(dueText).font(Theme.customerMonoFont(type.total, weight: .bold)).minimumScaleFactor(0.6).lineLimit(1)
                    Text(CustomerPayWords.payInFullDetail(tapToPayEnabled: TapToPayReadiness.buildEnabled))
                        .font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                }
            }
            if payChoice?.canFinance == true, let example = dueExample {
                payCard(.overTime, title: "Pay over time") {
                    CustomerFinancingLine(example: example, type: type)
                    Text("With \(offer.lenderName)").font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                }
                if payChoice?.selected == .overTime { applyReview }
            }
            if let error {
                ProblemLine(message: error, font: Theme.customerFont(type.body))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The whole card is the choice: blue ring and radio when chosen, like the estimate options (CP-07).
    private func payCard(_ method: CustomerPayChoice.Method, title: String, @ViewBuilder content: () -> some View) -> some View {
        let selected = payChoice?.selected == method
        return Button { payChoice?.selected = method; error = nil } label: {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(Theme.customerFont(type.body, weight: .semibold))
                    content()
                }
                Spacer(minLength: 8)
                CustomerRadio(selected: selected)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: type.target, alignment: .leading)
            .foregroundStyle(Theme.foreground)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        // Paper v2: a card (radius 20) with the brand ring only when chosen.
        .panelBackground(cornerRadius: Theme.cardRadius)
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
            .strokeBorder(Theme.brand, lineWidth: selected ? 1.5 : 0))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// CP-16: the customer applies on their own phone; Thorbis never sees credit details.
    private var applyReview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(applySentence).font(Theme.customerFont(type.body)).fixedSize(horizontal: false, vertical: true)
            if let note = offer.creditCheckNote {
                Text(note).font(Theme.customerFont(type.body)).fixedSize(horizontal: false, vertical: true)
            }
            if otherPhone != nil {
                TextField("Mobile number", text: Binding(get: { otherPhone ?? "" }, set: { otherPhone = $0 }),
                          prompt: .placeholder("Mobile number"))
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    .font(Theme.customerFont(type.body))
                    .padding(.horizontal, 16)
                    .frame(minHeight: type.target)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    .accessibilityLabel("Mobile number for the application")
            } else {
                CustomerSecondaryButton(title: "Use a different number", type: type) { otherPhone = "" }
            }
            if offer.disclosure != nil {
                Button { showTerms = true } label: {
                    Text("See \(offer.lenderName) terms").font(Theme.customerFont(type.body)).underline()
                        .foregroundStyle(Theme.brandText)
                        .frame(minHeight: type.target, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            // Paper 38F: who the lender is, under the form.
            Text("Financing is offered by \(offer.lenderName), a lending partner. Your details go straight to them.")
                .font(Theme.customerFont(type.small)).foregroundStyle(Theme.subtle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    private var applySentence: String {
        let to = otherPhone == nil ? "your mobile number on file" : "the number below"
        return "\(offer.lenderName) will text a secure application for \(dueText) to \(to). It takes about 2 minutes on your phone."
    }

    /// The typed number, or nil to use the one on file. Invalid text blocks the commit.
    private var typedPhone: (valid: Bool, value: String?) {
        guard let otherPhone else { return (true, nil) }
        guard let mobile = FinancingWords.usMobile(otherPhone) else { return (false, nil) }
        return (true, mobile)
    }

    private func sentScreen(_ application: FinancingApplication) -> some View {
        VStack(alignment: .center, spacing: 18) {
            CustomerSuccessMark().padding(.top, 40)
            Text("Application sent").font(Theme.customerFont(type.heading, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("Sent to •••• \(application.sentToLast4)").font(Theme.customerFont(type.body))
            Text(money(application.amount.amount, currency: application.amount.currency))
                .font(Theme.customerMonoFont(type.total, weight: .medium))
            Text("Open the text from \(application.providerName) to apply. The answer shows on this invoice.")
                .font(Theme.customerFont(type.body)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var signScreen: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(total.map { "Invoice · \(money($0, currency: invoice.currency))" } ?? "Invoice")
                    .font(Theme.customerFont(type.body)).foregroundStyle(Theme.muted)
                Text("Sign for the work").font(Theme.customerFont(type.total, weight: .bold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 4)
            Text("By signing, I confirm the work and charges on this invoice.")
                .font(Theme.customerFont(type.body)).fixedSize(horizontal: false, vertical: true)
            TextField("Your full name", text: $name, prompt: .placeholder("Your full name"))
                .textContentType(.name)
                .font(Theme.customerFont(type.body))
                .padding(.horizontal, 16)
                .frame(minHeight: type.target)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                .accessibilityLabel("Your full name")
            // Paper 38A: brand ink on the card, a hairline to sign on and the signer under it.
            ZStack(alignment: .bottom) {
                SignaturePad(strokes: $strokes, ink: Theme.brand, surface: Theme.card, onDrawing: { signingTouchActive = $0 })
                CustomerSignatureGuide(name: name, showsHint: !SignatureInk.hasInk(strokes), type: type)
            }
            .frame(height: type.regular ? 260 : 220)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            // One element for the pad (the guide inside is hidden); Clear stays its own button above it.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Signature box. Sign with your finger.")
            .overlay(alignment: .topTrailing) {
                if SignatureInk.hasInk(strokes) {
                    Button("Clear") { strokes = [] }
                        .font(Theme.customerFont(type.small, weight: .semibold)).foregroundStyle(Theme.brandText)
                        .frame(minWidth: type.target, minHeight: 44)
                }
            }
            if let error {
                ProblemLine(message: error, font: Theme.customerFont(type.body))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 10) {
            if sent != nil {
                CustomerPresentationCommit(title: "Hand back to technician", enabled: true, busy: false, type: type) { onDone() }
            } else if let choice = payChoice {
                let phone = typedPhone
                let enabled = choice.selected != nil && (choice.selected != .overTime || phone.valid)
                CustomerPresentationCommit(title: choice.commitTitle, enabled: enabled, busy: busy, type: type) {
                    switch choice.selected {
                    case .inFull: onPay?()
                    case .overTime: Task { await apply(phone: phone.value) }
                    case nil: break
                    }
                }
                if let hint = choice.hint {
                    Text(hint).font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                } else if choice.selected == .overTime && !phone.valid {
                    Text("Enter a US mobile number to continue.").font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                }
                CustomerSecondaryButton(title: "Back", type: type) { payChoice = nil; otherPhone = nil; error = nil }
            } else if signing {
                let reason = customerSignatureHint(name: name, hasInk: SignatureInk.hasInk(strokes))
                CustomerPresentationCommit(title: total.map { "Sign for \(money($0, currency: invoice.currency))" } ?? "Amount unavailable", enabled: total != nil && amountsVerified && reason == nil, busy: busy, type: type) {
                    Task { await sign() }
                }
                if let reason { Text(reason).font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted) }
                CustomerSecondaryButton(title: "Back", type: type) { signing = false; error = nil }
            } else if canSign && amountsVerified && !authorized && invoice.jobId != nil {
                CustomerPresentationCommit(title: "Sign for the work", enabled: true, busy: false, type: type) { signing = true }
                CustomerSecondaryButton(title: "Done", type: type) { onDone() }
            } else if let due, due > 0, dueExample != nil || onPay != nil {
                CustomerPresentationCommit(title: "Pay \(dueText)", enabled: true, busy: false, type: type) { pay() }
                CustomerSecondaryButton(title: "Done", type: type) { onDone() }
            } else {
                CustomerPresentationCommit(title: "Hand back to technician", enabled: true, busy: false, type: type) { onDone() }
            }
        }
        .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: type.regular ? 640 : .infinity)
        .frame(maxWidth: .infinity)
        .background(Theme.canvas)
        .disabled(busy)
    }

    /// With financing on the table the customer chooses first; otherwise straight to payment.
    private func pay() {
        guard currentAuthority() else { return }
        guard dueExample != nil else { onPay?(); return }
        payChoice = CustomerPayChoice(dueText: dueText, canPayInFull: onPay != nil, canFinance: true,
                                      selected: onPay == nil ? .overTime : nil)
    }

    private func loadFinancing() async {
        guard financing, currentAuthority() else { return }
        if let due, due > 0 {
            offer = await api.financingOffer(amounts: [due])
            guard currentAuthority() else { return }
            if offer.available, opensPayChoice { pay() }
        }
        // A paid invoice still says "Paid by Wisetack", so the history loads whatever is due.
        let latest = (try? await api.refreshFinancingApplications(invoiceID: invoice.id)) ?? []
        guard currentAuthority() else { return }
        applications = latest
        // A loan funded since the invoice was opened is a payment: show the balance it leaves.
        if latest.contains(where: { $0.status == "funded" }), invoice.amountPaid < (paperLinesTotal(invoice.lines) ?? 0),
           let updated = try? await api.fieldInvoice(invoice.id) {
            guard currentAuthority() else { return }
            reloadedInvoice = updated
            onSigned(updated)
            // The offer answered for the old balance; ask again for what the loan left.
            offer = (due ?? 0) > 0 ? await api.financingOffer(amounts: [due ?? 0]) : .off
        }
    }

    private func apply(phone: String?) async {
        guard currentAuthority() else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let application = try await api.sendFinancingApplication(invoiceID: invoice.id, idempotencyKey: applicationKey, phone: phone)
            guard currentAuthority() else { return }
            applications.insert(application, at: 0)
            sent = application
        } catch is CancellationError {
        } catch {
            // Only a definite refusal starts a new request. After a lost answer or an outage the
            // same key comes back, so the server returns the application it may already have sent.
            if let problem = error as? Problem, let status = problem.status, (400..<500).contains(status) {
                applicationKey = UUID().uuidString
            }
            self.error = error.isConnectivityFailure ? "Sending the application needs a connection. Try again when you have signal." : error.localizedDescription
        }
    }

    private func sign() async {
        let signer = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentAuthority(), amountsVerified, let jobID = invoice.jobId, !signer.isEmpty, signer.count <= 120, SignatureInk.hasInk(strokes) else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            guard let data = SignatureInk.png(strokes) else {
                error = "The signature could not be saved. Try again."
                return
            }
            let asset = try await MediaTransfer(api: api).upload(jobID: jobID, clientAssetID: UUID().uuidString, kind: "photo", mime: "image/png",
                originalFilename: "signature.png", data: data, tags: ["signature"],
                expectedOrganizationID: invoice.organizationId, currentAuthority: { currentAuthority() })
            guard currentAuthority() else { return }
            let input = FieldSignatureInput(signerName: signer, signedAt: ThorbisAPICoding.makeISO8601Formatter().string(from: Date()), imageMediaId: asset.id)
            let updated = try await api.authorizeFieldInvoice(invoice.id, expectedLinesRevision: invoice.linesRevision, signature: input)
            guard currentAuthority() else { return }
            onSigned(updated)
            signedBy = signer
            signing = false
        } catch is CancellationError {
        } catch {
            self.error = error.customerSentence(.sign)
        }
    }
}

/// The difference between captured price-book amounts and charged amounts. This comparison does
/// not establish why a price changed. Invoice lines may carry estimate-line provenance.
func customerSavings(_ lines: [FieldLine]) -> Int {
    lines.reduce(0) { sum, line in
        let source = line.source?.kind == "price_book" ? line.source?.originalUnitPrice
            : line.source?.estimateLineSource?.kind == "price_book" ? line.source?.estimateLineSource?.originalUnitPrice : nil
        guard let list = source, list.currency == line.unitPrice.currency, list.amount > line.unitPrice.amount,
              line.unitPrice.amount >= 0 else { return sum }
        return sum + line.quantity * (list.amount - line.unitPrice.amount)
    }
}

func customerSavingsText(_ lines: [FieldLine], currency: String) -> String? {
    let saved = customerSavings(lines)
    return saved > 0 ? money(saved, currency: currency) : nil
}

/// A labelled savings row (CP-06), shown above the total and never as a strike-through alone.
func customerSavingsRows(_ lines: [FieldLine], currency: String) -> [CustomerAmountRow] {
    guard let saved = customerSavingsText(lines, currency: currency) else { return [] }
    return [CustomerAmountRow(label: "Savings", amount: "−\(saved)", emphasis: false)]
}

// MARK: - Shared pieces

/// Preserve the full price when a comparison column is too narrow for the selection status.
struct CustomerOptionPrice: View {
    let total: String
    let selected: Bool
    let type: CustomerType

    var body: some View {
        let price = CustomerEstimateAmount(text: total, size: type.total, tracking: -0.6)
        if selected {
            let status = Text("Selected").font(Theme.customerFont(type.small, weight: .medium))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    price.fixedSize()
                    Spacer(minLength: 0)
                    status.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    price
                    status.fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            price
        }
    }
}

/// Let the full amount scale with the customer's text setting. If even a full row is too
/// narrow, try the standard amount size, then allow a smaller, wrapping total. No ellipsis.
private struct CustomerEstimateAmount: View {
    let text: String
    let size: CGFloat
    var tracking: CGFloat = 0

    var body: some View {
        let full = Text(text).font(Theme.customerMonoFont(size, weight: .medium))
        ViewThatFits(in: .horizontal) {
            full.fixedSize()
            full.dynamicTypeSize(...DynamicTypeSize.accessibility1).fixedSize()
            full.dynamicTypeSize(...DynamicTypeSize.large).fixedSize()
            Text(text).font(Theme.customerMonoFont(min(size, 24), weight: .medium))
                .dynamicTypeSize(...DynamicTypeSize.large)
                .fixedSize(horizontal: false, vertical: true)
        }
        .tracking(tracking)
    }
}

struct CustomerAmountRow: Hashable {
    let label: String
    let amount: String
    let emphasis: Bool
}

/// Lines, quantity and amount; consent screens keep the full description inline. Sales tax is one
/// of `rows` (`customerAmountRows`), never an item.
struct CustomerLinesCard: View {
    let lines: [FieldLine]
    let currency: String
    let type: CustomerType
    let rows: [CustomerAmountRow]
    var readingAccess: DocumentDescriptionAccess? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var items: [FieldLine] { lines.charges }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { line in
                // Paper 38D / 39E: a hairline between lines.
                if line.id != items.first?.id { WellDivider(leading: 0) }
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            lineDetails(line).frame(maxWidth: .infinity, alignment: .leading)
                            lineValue(line).minimumScaleFactor(0.6).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            lineDetails(line)
                            Spacer(minLength: 8)
                            lineValue(line).fixedSize()
                        }
                    }
                }
                .padding(.vertical, 14)
                .accessibilityElement(children: readingAccess == nil ? .combine : .contain)
            }
            if items.isEmpty {
                Text("Nothing listed yet.").font(Theme.customerFont(type.body)).foregroundStyle(Theme.muted).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !rows.isEmpty { WellDivider(leading: 0) }
            ForEach(rows, id: \.self) { row in
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            amountLabel(row)
                            amountValue(row).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            amountLabel(row)
                            Spacer(minLength: 8)
                            amountValue(row)
                        }
                    }
                }
                .padding(.vertical, row.emphasis ? 16 : 10)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .panelBackground(cornerRadius: Theme.cardRadius)
    }

    private func lineDetails(_ line: FieldLine) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let readingAccess {
                ReadOnlyDocumentDescription(text: line.description, fontSize: type.body, access: readingAccess, customerFacing: true)
            } else {
                Text(line.description).font(Theme.customerFont(type.small, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The line's amount already says it for one.
            if line.quantity != 1 {
                Text("\(line.quantity) × \(money(line.unitPrice.amount, currency: line.unitPrice.currency))")
                    .font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func lineValue(_ line: FieldLine) -> some View {
        Text(paperLinesTotal([line]).map { money($0, currency: line.unitPrice.currency) } ?? "Amount unavailable")
            .font(Theme.customerMonoFont(type.small, weight: .bold))
    }

    private func amountLabel(_ row: CustomerAmountRow) -> some View {
        Text(row.label).font(Theme.customerFont(row.emphasis ? type.body : type.small, weight: row.emphasis ? .semibold : .regular))
            .foregroundStyle(row.emphasis ? Theme.foreground : Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func amountValue(_ row: CustomerAmountRow) -> some View {
        Text(row.amount)
            .font(Theme.customerMonoFont(row.emphasis ? type.heading : type.small, weight: row.emphasis ? .bold : .medium))
            .minimumScaleFactor(0.6).lineLimit(1)
    }
}

func customerAmountRows(_ amounts: CustomerDocumentAmounts, currency: String, invoice: Bool = true, totalLabel: String = "Total") -> [CustomerAmountRow] {
    var rows: [CustomerAmountRow] = []
    if amounts.credits < 0 || !amounts.taxes.isEmpty {
        rows.append(.init(label: "Subtotal", amount: money(amounts.subtotal, currency: currency), emphasis: false))
    }
    if amounts.credits < 0 {
        rows.append(.init(label: "Discounts and credits", amount: money(amounts.credits, currency: currency), emphasis: false))
    }
    // The sales tax line is here, above the total it is part of, and not among the items.
    rows += amounts.taxes.map { CustomerAmountRow(label: $0.label, amount: money($0.amount, currency: currency), emphasis: false) }
    rows.append(.init(label: totalLabel, amount: money(amounts.total, currency: currency), emphasis: !invoice))
    if invoice {
        if amounts.paid > 0 { rows.append(.init(label: "Paid", amount: money(amounts.paid, currency: currency), emphasis: false)) }
        rows.append(.init(label: "Amount due", amount: money(amounts.due, currency: currency), emphasis: true))
    }
    return rows
}

/// The one commit on a customer screen. Same ink, radius and heights as CustomerCommitButton,
/// plus a visibly off state (a well, not dimmed ink) and room for a two-line title at large
/// Dynamic Type sizes.
struct CustomerPresentationCommit: View {
    let title: String
    /// A shorter label used only when `title` would not fit on one line.
    var compactTitle: String? = nil
    /// Give the total its own row before the cents would wrap away from the dollar amount.
    var pricedAction: (verb: String, amount: String)? = nil
    let enabled: Bool
    let busy: Bool
    let type: CustomerType
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView() }
                if let pricedAction {
                    ViewThatFits(in: .horizontal) {
                        Text(title).fixedSize()
                        Text("\(pricedAction.verb) · \(pricedAction.amount)").fixedSize()
                        VStack(spacing: 4) {
                            Text(pricedAction.verb).fixedSize(horizontal: false, vertical: true)
                            CustomerEstimateAmount(text: pricedAction.amount, size: type.total)
                        }
                        .padding(.vertical, 8)
                    }
                    .font(Theme.customerFont(20, weight: .medium)).multilineTextAlignment(.center)
                } else if let compactTitle {
                    ViewThatFits(in: .horizontal) {
                        Text(title).fixedSize(horizontal: true, vertical: true)
                        Text(compactTitle).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Theme.customerFont(20, weight: .medium)).multilineTextAlignment(.center)
                } else {
                    Text(title).font(Theme.customerFont(20, weight: .medium)).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: type.regular ? CustomerModeStyle.regularCommitHeight : 56)
            .padding(.horizontal, 16)
            .commitGround(enabled: enabled)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
        .disabled(!enabled || busy)
    }
}

/// Paper 38's cart bar under the options: a cart with the count on it, the price of what is chosen
/// over its name, and the "Review cart" pill. One rounded bar on the card colour with a hairline rim.
struct CustomerCartBar: View {
    let count: Int
    /// The chosen option's total; nil until something is chosen.
    let totalText: String?
    let detail: String
    /// What VoiceOver hears for the pill: the action with the option and amount ("Review Repair · $340.00").
    let reviewLabel: String
    let enabled: Bool
    let type: CustomerType
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PaperIcon(.cart, size: 24, color: Theme.foreground)
                .frame(width: 36, height: 36)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text("\(count)").font(Theme.monoFont(12, weight: .medium)).foregroundStyle(Color.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Theme.brandFill, in: Capsule())
                            .offset(x: 4, y: -2)
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                if let totalText {
                    Text(totalText).font(Theme.customerMonoFont(type.regular ? type.small : 17, weight: .bold))
                        .foregroundStyle(Theme.foreground)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Text(detail).font(Theme.customerFont(type.regular ? type.small : 13)).foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(action: action) {
                Text("Review cart").font(Theme.customerFont(type.regular ? type.small : 16, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 48)
                    .commitGround(enabled: enabled)
            }
            .buttonStyle(PressStyle())
            .disabled(!enabled)
            .accessibilityLabel(reviewLabel)
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Paper 38A / 38C: inside the signature box, the hairline to sign on with the signer's name under
/// it; "Sign here with your finger" sits above the line until there is ink. Never takes a touch.
struct CustomerSignatureGuide: View {
    let name: String
    let showsHint: Bool
    let type: CustomerType

    var body: some View {
        let signer = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(spacing: 6) {
            if showsHint {
                Text("Sign here with your finger").font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if !signer.isEmpty {
                Text(signer).font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.bottom, 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The choice mark on an option card: an empty ring, or the accent disc with a check.
struct CustomerRadio: View {
    let selected: Bool
    var body: some View {
        ZStack {
            if selected {
                Circle().fill(Theme.brand)
                PaperIcon(.check, size: 14, color: .white)
            } else {
                Circle().strokeBorder(Theme.foreground.opacity(0.3), lineWidth: 1.5)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}

/// The quiet actions under the commit: side by side while they fit, stacked at large text so a
/// word never breaks across lines.
struct CustomerQuietActions<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 28) { content().fixedSize(horizontal: true, vertical: false).padding(.horizontal, 8) }
                .frame(maxWidth: .infinity)
            VStack(spacing: 0) { content() }
        }
    }
}

/// A quiet action under the commit: words only, still a 56pt target.
struct CustomerTextButton: View {
    let title: String
    let type: CustomerType
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.customerFont(type.small + 1, weight: .medium))
                .foregroundStyle(Theme.subtle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: type.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Every line of what the customer is approving on one sheet: the line's whole description,
/// its amount, "2 × $120.00" when there's more than one, then the total. Paper 37: a hairline
/// between lines and above the totals. Sales tax is one of `rows` (`customerAmountRows`), never an item.
struct CustomerIncludedLines: View {
    let lines: [FieldLine]
    let type: CustomerType
    let rows: [CustomerAmountRow]
    /// Consent screens read each description through the protected reader.
    var readingAccess: DocumentDescriptionAccess? = nil
    var descriptionContext: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.charges.enumerated()), id: \.element.id) { index, line in
                if index > 0 { WellDivider() }
                VStack(alignment: .leading, spacing: 6) {
                    if dynamicTypeSize.isAccessibilitySize {
                        description(line, index: index)
                        amount(line).frame(maxWidth: .infinity, alignment: .trailing)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            description(line, index: index)
                            amount(line).fixedSize()
                        }
                    }
                    if let detail = readingAccess == nil ? LineText(line.description).detail : nil {
                        Text(detail).font(Theme.customerFont(type.small)).foregroundStyle(Theme.subtle)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // The line amount already says it for one; "2 × $120.00" shows how a bigger amount adds up.
                    // Consent screens keep the explicit quantity on every line.
                    if line.quantity != 1 || readingAccess != nil {
                        Text("\(line.quantity) × \(money(line.unitPrice.amount, currency: line.unitPrice.currency))")
                            .font(Theme.customerFont(type.small)).monospacedDigit().foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .accessibilityElement(children: readingAccess == nil ? .combine : .contain)
            }
            if lines.charges.isEmpty {
                Text("Nothing listed yet.").font(Theme.customerFont(type.body)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }
            if !rows.isEmpty { WellDivider() }
            ForEach(rows, id: \.self) { row in
                let label = Text(row.label).font(Theme.customerFont(row.emphasis ? type.body : type.small, weight: row.emphasis ? .semibold : .regular))
                    .foregroundStyle(row.emphasis ? Theme.foreground : Theme.muted)
                let amount = CustomerEstimateAmount(text: row.amount, size: row.emphasis ? type.heading : type.small)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        label.fixedSize()
                        Spacer(minLength: 8)
                        amount.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        label.fixedSize(horizontal: false, vertical: true)
                        amount.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                // On the same card as the lines, under one hairline: the total reads by size.
                .padding(.horizontal, 16).padding(.top, row.emphasis ? 10 : 8).padding(.bottom, row.emphasis ? 16 : 8)
                .accessibilityElement(children: .combine)
            }
        }
        .documentPanel()
    }

    @ViewBuilder private func description(_ line: FieldLine, index: Int) -> some View {
        if let readingAccess {
            ReadOnlyDocumentDescription(text: line.description, fontSize: type.body, access: readingAccess,
                                        customerFacing: true,
                                        accessibilityContext: descriptionContext.map { "\($0), item \(index + 1)" })
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Paper 37: a line's name and its amount are 16 Medium.
            Text(LineText(line.description).name).font(Theme.customerFont(type.regular ? type.small : 16, weight: .medium))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func amount(_ line: FieldLine) -> some View {
        CustomerEstimateAmount(text: paperLinesTotal([line]).map { money($0, currency: line.unitPrice.currency) } ?? "Amount unavailable",
                               size: type.small)
    }
}

extension PaperGlyph {
    /// Paper 37's business mark: a house, 24 box, 1.8 stroke.
    static let customerHome = PaperGlyph(box: 24, [.stroke("M5 20V8.5L12 4l7 4.5V20", 1.8), .stroke("M9.5 20v-5h5v5", 1.8)])
}

/// A document's status as a word at customer size: a small dot carries the hue, the word stays ink.
struct CustomerStatusWord: View {
    let status: String
    let type: CustomerType

    var body: some View {
        let tint = StatusWord.documentTint(status)
        HStack(spacing: 8) {
            if let tint { Circle().fill(tint).frame(width: 9, height: 9).accessibilityHidden(true) }
            Text(status.statusLabel).font(Theme.customerFont(type.small, weight: .medium))
                .foregroundStyle(tint == nil ? Theme.muted : Theme.foreground)
        }
        .fixedSize()
    }
}

/// "What's included" above a customer document's lines.
struct CustomerIncludedLabel: View {
    let type: CustomerType
    var title = "What’s included"
    var body: some View {
        Text(title).font(Theme.customerFont(type.regular ? type.small : 13, weight: .semibold)).foregroundStyle(Theme.muted)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 4)
            .padding(.bottom, -12)
    }
}

/// Paper 37 "Summary  3 items": the section label over the lines, the count at the trailing edge.
struct CustomerSummaryLabel: View {
    let count: Int
    let type: CustomerType
    var title = "Summary"
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(Theme.customerFont(type.regular ? type.small : 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Text("\(count) \(count == 1 ? "item" : "items")").font(Theme.customerFont(type.regular ? type.small : 13))
        }
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 4)
        .padding(.bottom, -12)
        .accessibilityElement(children: .combine)
    }
}

/// Paper 39A / 38G: the success mark, a 64pt circle on the success surface with a check.
struct CustomerSuccessMark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 26, weight: .medium))
            .foregroundStyle(Theme.statusDone)
            .frame(width: 72, height: 72)
            .background(Theme.successSurface, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A plain secondary action: 56pt, filled well, never ink.
struct CustomerSecondaryButton: View {
    let title: String
    let type: CustomerType
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.customerFont(type.small, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: type.target)
                .foregroundStyle(Theme.foreground)
                .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: - Customer states

/// What the customer was doing when something failed, so the sentence can name it.
enum CustomerTask {
    case openEstimate, openDocument, openInvoice, openDetails, openPayments, approve, decline, sign

    /// "Opening your estimate", the start of a sentence a homeowner reads.
    var doing: String {
        switch self {
        case .openEstimate: "Opening your estimate"
        case .openDocument: "Opening this document"
        case .openInvoice: "Opening your invoice"
        case .openDetails: "Opening your details"
        case .openPayments: "Loading your payments"
        case .approve: "Approving"
        case .decline: "Declining"
        case .sign: "Signing"
        }
    }
}

extension Error {
    /// One sentence for the person holding the device who is not staff: what happened and the way
    /// out. Never the server's or the system's own words (those are written for staff and
    /// support), so a homeowner never reads "HTTP 409" or a decoding failure.
    /// `handBack` is true inside customer mode (a technician is beside them); false on a public
    /// link, where the way out is the company that sent it.
    func customerSentence(_ task: CustomerTask, handBack: Bool = true) -> String {
        let status = (self as? Problem)?.status
        switch ProblemKind(self) {
        case .offline:
            return "\(task.doing) needs an internet connection. Try again when you have signal."
        case .server:
            return "We couldn’t reach the office just now. Try again in a minute."
        case .expired, .forbidden:
            return handBack ? "Please hand the device back to your technician so they can reopen this."
                            : "This link can’t be used any more. Ask the company for a new one."
        case .other:
            if status == 409 {
                return handBack ? "This was just updated. Hand the device back to your technician to reopen it."
                                : "This estimate was just updated. Try again to see the latest version."
            }
            if status == 404 {
                return handBack ? "This isn’t available any more. Hand the device back to your technician."
                                : "This estimate isn’t available any more. Ask the company for a new link."
            }
            return handBack ? "\(task.doing) didn’t work. Try again, or hand the device back to your technician."
                            : "\(task.doing) didn’t work. Try again in a moment."
        }
    }
}

/// A whole-screen state at customer size: a neutral glyph, what happened in 24pt, one sentence
/// in 20pt, and at most one action. Used instead of the system's "unavailable" view, whose small
/// grey type is written for staff.
struct CustomerStateMessage: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let type = CustomerType(sizeClass)
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .regular)).foregroundStyle(Theme.muted)
                .frame(width: 56, height: 56)
                .background(Theme.fill, in: Circle())
                .accessibilityHidden(true)
            Text(title).font(Theme.customerFont(type.heading, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let message, !message.isEmpty {
                Text(message).font(Theme.customerFont(type.body)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                CustomerSecondaryButton(title: actionTitle, type: type, action: action).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 24)
        .accessibilityElement(children: .contain)
    }
}

/// A problem inside a customer screen that still shows its document: 17pt words on the field
/// well, the glyph tinted, and one action. ErrorBanner's 15pt is staff size.
struct CustomerProblemBanner: View {
    let message: String
    var symbol = "exclamationmark.triangle"
    var actionTitle: String? = nil
    var action: (() async -> Void)? = nil
    @State private var running = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let type = CustomerType(sizeClass)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.warning)
                    .accessibilityHidden(true)
                Text(message).font(Theme.customerFont(type.small)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let actionTitle, let action {
                Button {
                    Task { running = true; await action(); running = false }
                } label: {
                    Text(actionTitle).font(Theme.customerFont(type.small, weight: .medium)).foregroundStyle(Theme.foreground)
                        .padding(.horizontal, 20).frame(minHeight: 48)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .disabled(running)
                .padding(.leading, 29)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// Loading at customer size: what is opening, in words, over the shape of the document that is
/// coming (a title, lines with their amounts, the total). Static; VoiceOver hears the words.
struct CustomerSkeleton: View {
    let caption: String
    var lines = 3
    /// The document's title and status bars above the lines.
    var heading = true
    /// An amount beside each line and a total row; off for forms such as the customer's details.
    var amounts = true
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let type = CustomerType(sizeClass)
        VStack(alignment: .leading, spacing: 18) {
            Text(caption).font(Theme.customerFont(type.body)).foregroundStyle(Theme.muted)
            VStack(alignment: .leading, spacing: 18) {
                if heading {
                    VStack(alignment: .leading, spacing: 12) {
                        Capsule().fill(Theme.fill).frame(width: 230, height: 24)
                        Capsule().fill(Theme.fill.opacity(0.7)).frame(width: 110, height: 16)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(0..<lines, id: \.self) { index in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 10) {
                                Capsule().fill(Theme.fill).frame(width: [190, 150, 170][index % 3], height: 17)
                                Capsule().fill(Theme.fill.opacity(0.7)).frame(width: [90, 120, 100][index % 3], height: 13)
                            }
                            Spacer(minLength: 12)
                            if amounts { Capsule().fill(Theme.fill).frame(width: 74, height: 17) }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 18)
                    }
                    if amounts {
                    HStack {
                        Capsule().fill(Theme.fill).frame(width: 80, height: 20)
                        Spacer(minLength: 12)
                        Capsule().fill(Theme.fill).frame(width: 120, height: 28)
                    }
                    .padding(18)
                    .background(Theme.background.opacity(0.6))
                    }
                }
                .documentPanel()
            }
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
    }
}

#if DEBUG
/// `--paper-preview-screen present-estimate | present-estimate-review | present-estimate-detail | present-invoice |
/// present-estimate-financing | present-invoice-pay`.
struct CustomerPresentationPreview: View {
    let screen: String
    var body: some View {
        CustomerModeContainer(onUnlocked: {}) { handBack in
            switch screen {
            case "present-invoice":
                CustomerInvoicePresentation(invoice: PaperPreview.issuedInvoice, customerName: "Danielle Marlowe", canSign: true,
                                            onPay: {}, onSigned: { _ in }, onDone: handBack)
            case "present-invoice-pay":
                CustomerInvoicePresentation(invoice: PaperPreview.financingInvoice, customerName: "Danielle Marlowe", canSign: false,
                                            onPay: {}, financing: true, opensPayChoice: true, onSigned: { _ in }, onDone: handBack)
            default:
                CustomerEstimatePresentation(estimate: PaperPreview.presentEstimate, jobID: PaperPreview.jobID, customerName: "Danielle Marlowe",
                                             preselectedOptionID: screen == "present-estimate-review" ? PaperPreview.optionsEstimate.options?[1].id
                                                : screen == "present-estimate-detail" ? PaperPreview.optionsEstimate.options?[0].id : nil,
                                             financing: screen == "present-estimate-financing",
                                             onApproved: { _ in }, onDone: handBack)
            }
        }
    }
}
#endif
