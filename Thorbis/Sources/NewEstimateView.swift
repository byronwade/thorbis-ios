import SwiftUI

/// The estimate builder for a new estimate (EB-01..EB-14): one search field over the whole
/// price book at the top, tap to add, lines in Work and Materials edited where they sit,
/// optionally for a job, which the estimate is linked to after creation.
struct NewEstimateView: View {
    @EnvironmentObject var api: APIClient
    @EnvironmentObject var store: Store
    @EnvironmentObject var session: SessionController
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var catalog = PriceBookCatalog.shared
    @State private var title: String
    @State private var customerID: String
    @State private var openingTitle: String
    @State private var openingCustomerID: String
    @State private var lines: [EstimateRevisionLineDraft] = []
    @State private var options: [EstimateRevisionOptionDraft] = []
    @State private var searchQuery = ""
    @State private var searchKind = PriceBookKindFilter.all
    @State private var selectedOptionID: String?
    @State private var optionToRemove: EstimateRevisionOptionDraft?
    @State private var busy = false
    /// The last Save never left the phone: nothing was created, so it can be pressed again.
    @State private var notSent = false
    @State private var error: String?
    @State private var picker: EstimateBuilderTarget?
    @State private var discountTarget: EstimateBuilderTarget?
    /// Paper 30/32/33: Add materials (Scan, Paste) and the price book are one set of segments. Two
    /// sheets can't overlap, so the one being left names the next and it opens after the close.
    @State private var showMaterials = false
    @State private var materialsMode = AddMaterialsMode.scan
    @State private var reopenMaterials = false
    @State private var reopenPicker = false
    @State private var expandedLine: UUID?
    @State private var revealProblem = 0
    private enum Problem: Hashable { case title, customer, items }
    @AccessibilityFocusState private var focusedProblem: Problem?
    @State private var keyboardUp = false
    @State private var removed: RemovedLine?
    @State private var confirmDiscard = false
    @FocusState private var focus: EstimateBuilderFocus?
    /// Set once the server created the estimate, so a retry only links it and never creates a duplicate.
    @State private var created: EstimateRecord?
    @State private var createdScope: EstimateCreationScope?
    @State private var requiresLocationVerification = false
    @State private var requiresManualReview = false
    @State private var requiresGroupDisclosure = false
    @State private var acceptedGroupLoss = false
    @State private var confirmGroupLoss = false
    @State private var createOutcomeUncertain = false
    /// This form's one key (`NewRecordKey`): a create that reaches the server twice makes one
    /// estimate. An older server ignores it, so an answer that never came still holds the form.
    @State private var createKey = TimeOrderedUUID.string()
    @State private var memberPrice: EstimateMemberPrice?
    @State private var pricingRequest = UUID()
    /// Shown after Save is pressed (validate on commit): what is missing, under its place.
    @State private var titleProblem: String?
    @State private var customerProblem: String?
    @State private var linesProblem: String?
    @State private var descriptionProblem: String?
    /// Paper 35: "Present to customer" saves, then opens the saved estimate handing it to the customer.
    @State private var presentAfterSave = false
    @State private var presenting: PresentedEstimate?
    /// "Offer options" saves the draft, then opens it in the estimate editor, where options are written.
    @State private var optionsAfterSave = false
    @State private var offering: EstimateRecord?
    @State private var opened = Date.now
    /// "Copy a past estimate": the picker, and the one-line note shown once something was copied.
    @State private var showCopy = false
    @State private var copiedNote: String?
    private let jobID: String?
    private let jobLocationID: String?
    /// The job's customer when the estimate is being made from a job; the create only names the
    /// job while the estimate is still for that customer.
    private let jobCustomerID: String?
    private let onCreated: (EstimateRecord) -> Void

    init(customerID: String = "", jobID: String? = nil, locationID: String? = nil, title: String = "", onCreated: @escaping (EstimateRecord) -> Void = { _ in }) {
        _customerID = State(initialValue: customerID)
        _title = State(initialValue: title)
        _openingTitle = State(initialValue: title)
        _openingCustomerID = State(initialValue: customerID)
        self.jobID = jobID
        self.jobLocationID = jobID == nil ? nil : locationID
        self.jobCustomerID = jobID == nil || customerID.isEmpty ? nil : customerID
        self.onCreated = onCreated
    }

    private var canUsePriceBook: Bool { session.can("pricebook.view", feature: "price_book") }
    /// EB-13: the workspace stores line groups and the materials switch.
    private var storesLineGroups: Bool { session.isFeatureOn("estimate_line_groups") }
    private var hasAnyLines: Bool { !lines.isEmpty || options.contains { !$0.lines.isEmpty } }
    private var hasDraftChanges: Bool {
        !lines.isEmpty || !options.isEmpty || title != openingTitle || customerID != openingCustomerID
    }
    /// Shared entry points (search, copy, scan and paste) must all write to a visible package.
    private var itemTargetID: String? { selectedOptionID ?? options.first?.id }
    private var total: Int? {
        guard options.isEmpty else { return nil }
        return lines.isEmpty ? nil : lines.subtotal()
    }
    private var optionsPriceRange: String? {
        guard !options.isEmpty else { return nil }
        let totals = options.compactMap { $0.lines.isEmpty ? nil : $0.lines.subtotal() }
        guard totals.count == options.count, let low = totals.min(), let high = totals.max() else { return nil }
        return low == high ? money(low, currency: "USD") : "\(money(low, currency: "USD"))–\(money(high, currency: "USD"))"
    }
    private var canDiscount: Bool { session.can("estimate.discount", feature: "estimates") }
    private var canPresentAfterSave: Bool {
        options.isEmpty && session.can("estimate.send", feature: "estimates") && session.can("estimate.approve", feature: "estimates")
    }
    /// What the discounts take off, below zero; 0 without one.
    private var credits: Int { lines.filter { Self.isCredit($0) }.subtotal() ?? 0 }
    private static func isCredit(_ line: EstimateRevisionLineDraft) -> Bool {
        (EstimateRevisionEditorState.parsePrice(line.unitPrice) ?? 0) < 0
    }
    /// Good, better and best, for a workspace that has them.
    private var optionsFeatureEnabled: Bool {
        session.can("estimate.create", feature: "estimate_option_signing")
    }
    private var canOfferOptions: Bool {
        created == nil && recovery.canEdit && optionsFeatureEnabled && options.count < 8
    }
    private var editableLines: Binding<[EstimateRevisionLineDraft]> {
        Binding(get: { lines }, set: { proposed in
            guard recovery.canEdit else { return }
            lines = proposed
        })
    }
    private var creationScope: EstimateCreationScope? {
        guard session.phase == .ready, let actor = session.user?.id,
              let organization = session.activeOrganization?.id, let origin = api.normalizedOrigin else { return nil }
        return .init(actorID: actor, organizationID: organization, sessionGeneration: session.generation, authorityRevision: session.authorityRevision,
                     requestGeneration: api.requestGeneration, origin: origin)
    }
    private var memberPricing: MemberPricing? { memberPrice?.pricing }

    private var checkingCreditPrice: Bool {
        guard created == nil else { return false }
        let verifiedID = memberPrice?.verifiedCustomerID
        return lines.awaitingMemberPrice(for: customerID, pricedCustomerID: verifiedID)
            || options.awaitingMemberPrice(for: customerID, pricedCustomerID: verifiedID)
    }

    private var canRetryMemberPrice: Bool {
        checkingCreditPrice && memberPrice?.needsRetry(for: customerID) == true
    }

    private func setMemberPrice(_ next: EstimateMemberPrice?) {
        if recovery.canEdit && !createOutcomeUncertain && memberPricing != next?.pricing {
            lines.repricePercentDiscounts(from: memberPricing, to: next?.pricing, storesGroups: storesLineGroups)
            options.repricePercentDiscounts(from: memberPricing, to: next?.pricing, storesGroups: storesLineGroups)
        }
        memberPrice = next
    }

    private func loadMemberPrice(retry: Bool = false) async {
        let expected = customerID
        let request = UUID()
        pricingRequest = request
        setMemberPrice(nil)
        guard !expected.isEmpty else { return }
        let result = await EstimateMemberPrice.load(expected, api: api, retry: retry)
        guard !Task.isCancelled, customerID == expected, pricingRequest == request else { return }
        setMemberPrice(result)
    }

    private var canCommit: Bool {
        if createOutcomeUncertain || requiresManualReview || checkingCreditPrice { return false }
        if created != nil {
            let canView = session.can("estimate.view", feature: "estimates")
            return jobID == nil ? canView : canView && session.can("job.edit", feature: "jobs")
        }
        let allLines = lines + options.flatMap(\.lines)
        return session.can("estimate.create", feature: "estimates") && !allLines.contains(where: \.needsDiscountCorrection)
    }
    private var recovery: EstimateCreationRecovery {
        .init(isSaving: busy, savedEstimateID: created?.id, createOutcomeUncertain: createOutcomeUncertain)
    }

    private func linesAreValid(_ draftLines: [EstimateRevisionLineDraft]) -> Bool {
        guard !draftLines.isEmpty else { return false }
        let mayCredit = canDiscount
        let ok = draftLines.allSatisfy { line in
            guard line.estimateDescriptionProblem == nil,
                  let quantity = Int(line.quantity.trimmingCharacters(in: .whitespacesAndNewlines)), (1...100_000).contains(quantity),
                  let price = EstimateRevisionEditorState.parsePrice(line.unitPrice) else { return false }
            return price >= 0 || mayCredit
        }
        return ok && (draftLines.subtotal() ?? -1) >= 0
    }

    var valid: Bool {
        guard !checkingCreditPrice, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !customerID.isEmpty else { return false }
        if !options.isEmpty {
            return options.allSatisfy {
                !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && linesAreValid($0.lines)
            } && (lines.isEmpty || linesAreValid(lines))
        }
        return linesAreValid(lines)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // The shared sheet header (Add equipment, New customer): the title and its close, with
                // the same discard check the toolbar Cancel had.
                // Paper 35: the screen's title is the 34 Bold heading in the builder; the header keeps Cancel.
                HStack {
                    PaperCircleButton(symbol: "xmark", label: created == nil ? "Cancel" : "Close", size: 44, fill: Theme.card) {
                        if hasDraftChanges && created == nil { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(busy)
                    Spacer(minLength: 0)
                    // Paper 35's "…" circle: the ways to add that Paper keeps off the page, and discard.
                    if !moreItems.isEmpty {
                        ThorbisMenu(items: moreItems, title: "New estimate", accessibilityLabel: "More") {
                            PaperCircleLabel(symbol: "ellipsis", size: 44, fill: Theme.card)
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("estimate-more")
                    }
                }
                .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 14)
                scrollingBuilder
                builderFooter
            }
            // Search has its own Done beside the field. Keep the accessory for the number pads.
            .keyboardDoneButton(enabled: focus != .search)
            .trackKeyboard($keyboardUp)
            .environment(\.builderDocumentLabel, created.map { "EST-\(RecordReference.tail($0.id))" } ?? "New estimate")
            .background(Theme.canvas)
            .paperPageGround()
            .foregroundStyle(Theme.foreground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if DEBUG
                if EstimateRecoveryPreview.enabled {
                    ThorbisToolbarItem(placement: .principal) {
                        HStack {
                            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                                Text("Sample requests")
                                    .accessibilityIdentifier("estimate-recovery-request-counts")
                                    .accessibilityValue(EstimateRecoveryPreview.shared.counts)
                            }
                            if ProcessInfo.processInfo.arguments.contains("--paper-preview-estimate-create-hold") {
                                Button("Revalidate sample") {
                                    Task {
                                        // The server revises authority while the create is held: a real change.
                                        PaperPreviewProtocol.reviseSampleAuthority()
                                        await session.revalidate()
                                        EstimateRecoveryPreview.shared.release()
                                    }
                                }
                            }
                        }
                    }
                }
                #endif
            }
            // The header above closes the sheet; the bar stays only for the debug recovery sample.
            .toolbar(Self.showsPreviewBar ? .visible : .hidden, for: .navigationBar)
            .discardChangesGuard(hasChanges: hasDraftChanges && created == nil, busy: busy, isPresented: $confirmDiscard) { dismiss() }
            // The saved estimate, handed to the customer the way the job's next step does it; closing it
            // closes the builder, since the estimate now lives on its own page.
            .thorbisDestination(item: $presenting) { saved in
                EstimateDetailView(id: saved.id, jobID: jobID, presentsOnOpen: true)
                    .onDisappear { dismiss() }
            }
            .sheet(item: $picker, onDismiss: {
                if reopenMaterials { reopenMaterials = false; showMaterials = true }
            }) { target in SheetSurface {
                PriceBookCartPicker(
                    destination: optionDestination(target.optionID),
                    canUsePriceBook: canUsePriceBook,
                    quantityInDraft: { linesFor(optionID: target.optionID).quantity(ofPriceBookItem: $0) },
                    secondaryPriceText: { memberPricing?.secondaryPriceText($0) },
                    addItem: { add($0, group: target.group, optionID: target.optionID) },
                    addCustomLine: { addCustom($0, group: target.group, optionID: target.optionID) },
                    refresh: { await refreshCatalog(force: $0) },
                    materialModes: canUsePriceBook && target.optionID == nil ? AddMaterialsMode.allCases.map { $0.title } : [],
                    switchMode: { name in
                        materialsMode = AddMaterialsMode.allCases.first(where: { $0.title == name }) ?? .scan
                        reopenMaterials = true
                    }
                )
                .environmentObject(session).environmentObject(api)
            } }
            .sheet(isPresented: $showMaterials) { SheetSurface {
                let target = itemTargetID
                AddMaterialsSheet(initialMode: materialsMode, canUsePriceBook: canUsePriceBook,
                                  destination: target.map { optionDestination($0) },
                                  addItem: { add($0, group: nil, optionID: target) },
                                  refresh: { await refreshCatalog(force: $0) },
                                  quantityInDraft: { linesFor(optionID: target).quantity(ofPriceBookItem: $0) },
                                  secondaryPriceText: { memberPricing?.secondaryPriceText($0) },
                                  addCustomLine: { addCustom($0, group: nil, optionID: target) })
                .environmentObject(session).environmentObject(api)
            } }
            .sheet(isPresented: $showCopy) { SheetSurface {
                EstimateCopySheet(customerID: customerID) { copyPast($0) }
                    .environmentObject(session).environmentObject(api).environmentObject(store)
            } }
            .thorbisConfirm("Continue without item groups?",
                            message: "The saved estimate did not keep the Work and Materials groups. Item descriptions, prices and visibility are unchanged. Continue without those groups, or ask your office for help.",
                            isPresented: $confirmGroupLoss,
                            actions: [ThorbisConfirmAction("Continue without groups") {
                                acceptedGroupLoss = true
                                Task { await save() }
                            }])
            .animation(reduceMotion ? nil : EstimateLineGroupsEditor.spring, value: keyboardUp)
            .task(id: PriceBookCatalogLoad(context: PriceBookCatalogContext(organizationID: session.activeOrganization?.id, sessionGeneration: session.generation, authority: session.priceBookAuthority),
                                           verification: session.verificationRevision)) { await refreshCatalog() }
            .onChange(of: customerID) { _, _ in customerProblem = nil }
            // Never on a save still waiting for its answer: that is sent again word for word.
            .onChange(of: lines) { old, _ in
                if recovery.canEdit {
                    lines.settlePercentDiscounts(after: old, storesGroups: storesLineGroups, memberPricing: memberPricing)
                }
            }
            .onChange(of: lines.count) { _, _ in
                linesProblem = nil
                if descriptionProblem != nil { refreshDescriptionProblem() }
            }
            .task(id: customerID) { await loadMemberPrice() }
        }
    }

    private var scrollingBuilder: some View {
        ScrollViewReader { proxy in
            ScrollView { builder }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focus) { _, value in
                    guard let id = value?.lineID else { return }
                    expandedLine = id
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: typingSearch) { _, searching in
                    if searching { proxy.scrollTo(EstimateBuilderFocus.search, anchor: .top) }
                }
                .onChange(of: expandedLine) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: revealProblem) { _, _ in
                    if let problem = firstProblem {
                        proxy.scrollTo(problem, anchor: .center)
                        focusedProblem = problem
                    } else if let id = expandedLine {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                .onChange(of: lines.map(\.description)) { _, _ in
                    if descriptionProblem != nil { refreshDescriptionProblem() }
                }
                .onChange(of: options) { old, _ in
                    if recovery.canEdit {
                        options.settlePercentDiscounts(after: old, storesGroups: storesLineGroups, memberPricing: memberPricing)
                    }
                    if linesProblem != nil { linesProblem = Self.itemRequirement(lines: lines, options: options) }
                    if descriptionProblem != nil { refreshDescriptionProblem() }
                }
        }
    }

    private static var showsPreviewBar: Bool {
        #if DEBUG
        return EstimateRecoveryPreview.enabled
        #else
        return false
        #endif
    }

    private var typingSearch: Bool { keyboardUp && focus == .search }

    private var builderFooter: some View {
        VStack(spacing: 0) {
            if let removed {
                LineRemovedToast(removed: removed, undo: undoRemove, expire: { withAnimation { self.removed = nil } })
            }
            if let descriptionProblem {
                FieldProblem(message: descriptionProblem)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.gutter)
            }
            // Beside the buttons, not under the items: a long estimate hides what is under them.
            if notSent {
                FieldProblem(message: EstimateCreationRecovery.notSent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.gutter)
            }
            // While typing, make room for the matches. Done returns to the same draft.
            if !typingSearch { commitBar }
        }
        .background(Theme.canvas)
    }

    private var commitDisabledReason: String? {
        if canRetryMemberPrice { return "Member price unavailable. Try again or enter a fixed discount amount." }
        if checkingCreditPrice { return "Checking the customer's member price before applying the discount." }
        if created == nil && (lines + options.flatMap(\.lines)).contains(where: \.needsDiscountCorrection) { return EstimateDiscount.correction }
        return canCommit ? nil : (requiresManualReview ? "Ask your office to review the saved estimate." : createOutcomeUncertain ? "Check Estimates or ask your office before starting another." : created == nil ? "Your role can't create estimates. Ask your office." : jobID == nil ? "Your role can't view this estimate. Ask your office." : "Your role can't add this estimate to the job. Ask your office.")
    }

    private func commit(present: Bool, options: Bool = false) {
        presentAfterSave = present
        optionsAfterSave = options
        if requiresGroupDisclosure && !acceptedGroupLoss { confirmGroupLoss = true }
        else if showProblems() { Task { await save() } }
    }

    /// Empty drafts use the same validation and recovery path. Keep the amount beside the
    /// decision, with room for it to move to its own line before the words get clipped.
    private var commitBar: some View {
        let recovering = created != nil
        let present = !recovering && hasAnyLines && canPresentAfterSave
        let action = recovering ? commitTitle : (present ? "Save & present" : "Save estimate")
        let price = recovering ? nil : total.map { money($0, currency: "USD") } ?? optionsPriceRange
        let label = price.map { "\(action) · \($0)" } ?? action
        return VStack(alignment: .leading, spacing: 8) {
            if !recovering && price != nil && (!options.isEmpty || chargesSalesTax) {
                let count = options.count == 1 ? "1 option" : "\(options.count) options"
                Text(options.isEmpty ? "Total before tax" : count)
                    .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 4)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                if present {
                    Button { commit(present: false) } label: {
                        Text("Save draft").paperButton(.commit, tone: .quiet)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(busy || !canCommit)
                    .accessibilityIdentifier("estimate-save")
                }
                Button { commit(present: present) } label: {
                    HStack(spacing: 7) {
                        if busy { ProgressView() }
                        ViewThatFits(in: .horizontal) {
                            Text(label).fixedSize(horizontal: true, vertical: true)
                            VStack(spacing: 2) {
                                Text(action)
                                if let price {
                                    Text(price).font(Theme.moneyFont(.line))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .monospacedDigit()
                    }
                    .inkCommit(enabled: canCommit && !busy)
                }
                .buttonStyle(PressStyle())
                .disabled(busy || !canCommit)
                .accessibilityLabel(label)
                .accessibilityHint(commitDisabledReason ?? (present ? "Saves the estimate, then hands it to the customer" : ""))
                .accessibilityIdentifier(present || recovering ? "estimate-present" : "estimate-save")
            }
            if let commitDisabledReason, canRetryMemberPrice {
                ErrorBanner(message: commitDisabledReason, action: .init(title: "Try again") {
                    await loadMemberPrice(retry: true)
                }, actionIdentifier: "estimate-retry-member-price", outer: 0)
            } else if let commitDisabledReason {
                Text(commitDisabledReason).font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 10).padding(.bottom, 8)
        .background(Theme.canvas)
    }

    /// What Paper keeps behind "…": scanning or pasting a parts list, and leaving without saving.
    private var moreItems: [ThorbisMenuItem] {
        var items: [ThorbisMenuItem] = []
        guard created == nil else { return items }
        if canUsePriceBook, recovery.canEdit {
            items.append(ThorbisMenuItem("Scan materials", icon: "barcode.viewfinder") { materialsMode = .scan; showMaterials = true })
            items.append(ThorbisMenuItem("Paste a parts list", icon: "doc.on.clipboard") { materialsMode = .paste; showMaterials = true })
        }
        if hasDraftChanges {
            items.append(ThorbisMenuItem("Discard estimate", icon: "trash", role: .destructive) { confirmDiscard = true })
        }
        return items
    }

    /// Starting from a past estimate is offered only while the new one has no items yet.
    private var canCopyPast: Bool {
        created == nil && recovery.canEdit && !hasAnyLines && session.can("estimate.view", feature: "estimates")
            && session.can("estimate.create", feature: "estimates")
    }

    /// Keep the shortcut available even after validation, alongside the other ways to start.
    private var copyPastRow: some View {
        Button { showCopy = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.doc").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.muted)
                    .frame(width: 18).accessibilityHidden(true)
                Text("Copy a past estimate").font(Theme.font(16)).foregroundStyle(Theme.foreground)
                Spacer(minLength: 8)
                PaperRowChevron()
            }
            .padding(.horizontal, 4).frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("Starts this estimate from one already written")
        .accessibilityIdentifier("estimate-copy-past")
    }

    /// The name (when none is typed yet) and the lines come across as plain typed lines; the
    /// customer, approval, signature and discounts do not.
    private func copyPast(_ estimate: EstimateRecord) {
        guard canCopyPast else { return }
        let copied = EstimateCopy.lines(from: estimate)
        guard !copied.isEmpty else {
            error = "That estimate has nothing that can be copied."
            return
        }
        title = EstimateCopy.title(current: title, copied: estimate.title)
        mutateLines(optionID: itemTargetID) { $0 = copied }
        copiedNote = EstimateCopy.note(leftOut: EstimateCopy.leftOut(estimate))
        titleProblem = nil
        linesProblem = nil
        error = nil
    }

    /// The line under the heading: job, customer, and draft start time as quiet text (no decorative pills).
    static func subtitle(jobID: String?, customer: String?, draftTime: String?) -> String? {
        let identity = [jobID.map { RecordReference.job($0) }, customer].compactMap { $0 }.joined(separator: " · ")
        let parts = [identity.isEmpty ? nil : identity, draftTime.map { "Draft · Today, \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// MF-05: what a member would pay, under the total. The saved prices stay the price book's.
    private var memberLine: String? {
        guard let memberPricing, let sum = lines.memberTotal(memberPricing) else { return nil }
        return "Member price \(money(sum, currency: "USD")) · \(memberPricing.discountPercent)% off"
    }

    private var commitTitle: String {
        if created != nil {
            if requiresGroupDisclosure && !acceptedGroupLoss { return "Continue without groups" }
            return jobID == nil ? "Open saved estimate" : "Retry adding to job"
        }
        guard let total else { return "Save estimate" }
        return "Save estimate · \(money(total, currency: "USD"))"
    }

    /// Estimate builder (EB-01..EB-14): inline offline Price Book search + kind filter chips at the
    /// top, optional customer picker only when detached from a job, direct Good/Better/Best option cards,
    /// and a clean totals summary.
    private var builder: some View {
        let showCustomerPicker = jobID == nil || customerID.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            PaperPageTitle(title: created == nil ? "New estimate" : "Estimate saved",
                           subtitle: Self.subtitle(jobID: jobID, customer: customerID.isEmpty ? nil : store.customerName(customerID),
                                                   draftTime: created == nil ? opened.tradeTime : nil))
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Name").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                    Text("Your customer sees this").font(Theme.font(13)).foregroundStyle(Theme.subtleForeground)
                }
                .padding(.horizontal, 4).accessibilityHidden(true)
                TextField("", text: $title, prompt: .placeholder("Furnace replacement"), axis: .vertical)
                    .font(Theme.font(17, weight: .medium))
                    .accessibilityLabel("Estimate title")
                    .accessibilityHint("Your customer sees this")
                    .disabled(!recovery.canEdit)
                    .onChange(of: title) { _, _ in titleProblem = nil }
                    .fieldWell()
                if let titleProblem { problemLine(titleProblem, at: .title) }
            }
            .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 16)

            if showCustomerPicker {
                VStack(alignment: .leading, spacing: 6) {
                    ThorbisMenu(items: store.customers.filter { $0.archived != true }.map { customer in
                        ThorbisMenuItem(customer.name, isSelected: customer.id == customerID) { customerID = customer.id }
                    }, title: "Customer") {
                        customerPill
                    }
                    .accessibilityIdentifier("estimate-customer")
                    .disabled(!recovery.canEdit)
                    if let customerProblem { problemLine(customerProblem, at: .customer) }
                }
                .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 12)
            }

            VStack(alignment: .leading, spacing: 10) {
                if options.isEmpty {
                    EstimateBuilderSection(
                        label: "Line items",
                        lines: editableLines, disabled: !recovery.canEdit, focus: $focus, expandedLine: $expandedLine,
                        showTotal: false, materialsSwitch: storesLineGroups, lineActionsLeading: keyboardUp,
                        addItem: { picker = EstimateBuilderTarget() },
                        addDiscount: canDiscount ? { discountTarget = EstimateBuilderTarget() } : nil,
                        removed: { line, index in withAnimation { removed = RemovedLine(line: line, index: index, optionID: nil) } },
                        addItemAbove: true, addItemNote: canUsePriceBook ? "Price book or custom" : "Custom item"
                    ) {
                        if recovery.canEdit && created == nil { inlineSearchSection }
                    }
                } else {
                    if recovery.canEdit && created == nil { inlineSearchSection }
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        newOptionSection(index: index, option: option)
                    }
                }
                if let linesProblem {
                    problemLine(linesProblem, at: .items)
                } else if !hasAnyLines && (!canUsePriceBook || typeSize.isAccessibilitySize) {
                    Text(canUsePriceBook ? "Choose a price book item or enter your own."
                                         : "Add a custom item. Your role can’t use the price book.")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                if canCopyPast { copyPastRow }
                if hasAnyLines {
                    if let copiedNote {
                        Label(copiedNote, systemImage: "doc.on.doc")
                            .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.subtle)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4).padding(.top, 4)
                            .accessibilityIdentifier("estimate-copied-note")
                    }
                }
                if !lines.isEmpty && options.isEmpty && (credits < 0 || memberLine != nil || chargesSalesTax) { totalsCard }
                if canOfferOptions { offerOptionsRow }
                if let error { ErrorBanner(message: error).padding(.horizontal, -PaperCardMetrics.margin) }
            }
            .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 20)
        }
        .padding(.bottom, 28)
        .thorbisConfirm(item: $optionToRemove, title: { "Remove \(optionDestination($0.id))?" },
                        message: { _ in "This removes the option and its items from this estimate." },
                        cancelTitle: "Keep option", actions: { option in
            [ThorbisConfirmAction("Remove option", role: .destructive) { removeOption(option.id) }]
        })
        .sheet(item: $discountTarget) { target in SheetSurface {
            EstimateDiscountSheet(target: optionDestination(target.optionID),
                                  lines: linesFor(optionID: target.optionID),
                                  storesGroups: storesLineGroups,
                                  memberPricing: memberPricing, beforeTax: chargesSalesTax) { label, cents in
                guard recovery.canEdit else { return }
                withAnimation(EstimateLineGroupsEditor.spring) {
                    mutateLines(optionID: target.optionID) {
                        _ = $0.addCreditLine(label, cents: cents, storesGroups: storesLineGroups)
                    }
                }
            }
        } }
        .sheet(item: $offering, onDismiss: { dismiss() }) { saved in SheetSurface {
            EstimateRevisionEditorView(estimate: saved) { onCreated($0) }
        } }
    }

    /// EB-01..EB-05: inline offline Price Book search field + 5 capsule kind chips + ranked results.
    private var inlineSearchSection: some View {
        let showResults = focus == .search || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            if options.count > 1, let target = itemTargetID {
                optionPicker(target)
            }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                    TextField(canUsePriceBook ? "Search price book or type a line" : "Type a custom line item",
                              text: $searchQuery,
                              prompt: .placeholder(canUsePriceBook ? "Search price book" : "Custom item"))
                        .font(Theme.font(16))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($focus, equals: .search)
                        .accessibilityIdentifier("estimate-inline-search")
                    if !searchQuery.isEmpty {
                        Button { searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Theme.muted)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.leading, 12).padding(.trailing, searchQuery.isEmpty ? 12 : 2)
                .fieldWell()
                if focus == .search {
                    Button("Done") {
                        focus = nil
                        searchQuery = ""
                    }
                    .font(Theme.font(15, weight: .medium))
                    .foregroundStyle(Theme.foreground)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("estimate-inline-search-done")
                }
            }
            if canUsePriceBook {
                FlowRow(spacing: 4, lineSpacing: 2) {
                    ForEach(PriceBookKindFilter.allCases) { filter in
                        Button { searchKind = filter } label: {
                            Text(filter.title).choiceChip(isOn: searchKind == filter, compact: true)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityAddTraits(searchKind == filter ? .isSelected : [])
                        .accessibilityIdentifier("estimate-kind-\(filter.rawValue)")
                    }
                }
            }
            if showResults {
                let targetID = itemTargetID
                PriceBookResultsList(
                    catalog: catalog,
                    context: PriceBookCatalogContext(organizationID: session.activeOrganization?.id,
                                                     sessionGeneration: session.generation,
                                                     authority: session.priceBookAuthority),
                    query: searchQuery,
                    kind: searchKind,
                    canUsePriceBook: canUsePriceBook,
                    quantityInCurrentDraft: { linesFor(optionID: targetID).quantity(ofPriceBookItem: $0) },
                    secondaryPriceText: { memberPricing?.secondaryPriceText($0) },
                    addItem: { item in
                        if let problem = add(item, group: nil, optionID: targetID) {
                            error = problem
                        } else {
                            catalog.recordUse(item.id)
                            error = nil
                        }
                    },
                    addCustomLine: { text in
                        addCustom(text, group: nil, optionID: targetID)
                        searchQuery = ""
                        focus = nil
                    },
                    retry: { Task { await refreshCatalog(force: true) } },
                    inlineSearch: true
                )
            }
        }
        .id(EstimateBuilderFocus.search)
    }

    private func optionPicker(_ target: String) -> some View {
        let label = "Add to \(optionDestination(target))"
        let items = zip(options, options.itemDestinations).map { option, destination in
            ThorbisMenuItem(destination.title, subtitle: destination.subtitle,
                            isSelected: option.id == target) { selectedOptionID = option.id }
        }
        return ThorbisMenu(items: items, title: "Add items to", accessibilityLabel: label) {
            HStack(spacing: 6) {
                Text(label).font(Theme.font(15, weight: .medium))
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Theme.foreground)
            .padding(.horizontal, 4).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("estimate-option-target")
    }

    private func optionDestination(_ optionID: String?) -> String {
        guard let optionID, let index = options.firstIndex(where: { $0.id == optionID }) else {
            return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "this estimate" : title
        }
        return options.itemDestinations[index].title
    }

    private func linesFor(optionID: String?) -> [EstimateRevisionLineDraft] {
        guard let optionID else { return lines }
        return options.first { $0.id == optionID }?.lines ?? []
    }

    private func mutateLines(optionID: String?, _ change: (inout [EstimateRevisionLineDraft]) -> Void) {
        if let optionID {
            guard let index = options.firstIndex(where: { $0.id == optionID }) else { return }
            change(&options[index].lines)
        } else if options.isEmpty {
            change(&lines)
        }
    }

    private func removeOption(_ id: String) {
        guard recovery.canEdit, !busy else { return }
        withAnimation(reduceMotion ? nil : EstimateLineGroupsEditor.spring) {
            options.removeAll { $0.id == id }
            if selectedOptionID == id { selectedOptionID = options.first?.id }
            if removed?.optionID == id { removed = nil }
        }
    }

    private func newOptionSection(index: Int, option: EstimateRevisionOptionDraft) -> some View {
        let binding = Binding<EstimateRevisionOptionDraft>(
            get: { options.first { $0.id == option.id } ?? option },
            set: { updated in
                if let idx = options.firstIndex(where: { $0.id == option.id }) { options[idx] = updated }
            }
        )
        let label = option.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Option \(index + 1)"
            : "Option \(index + 1) \u{00B7} \(option.title)"
        let menu = [
            ThorbisMenuItem("Remove option", icon: "trash", role: .destructive) {
                optionToRemove = option
            }
        ]
        return EstimateBuilderSection(
            label: label, heading: "Option \(index + 1)", lines: binding.lines,
            disabled: !recovery.canEdit, focus: $focus, expandedLine: $expandedLine,
            totalLabel: "Option total", memberPricing: memberPricing, materialsSwitch: storesLineGroups,
            lineActionsLeading: keyboardUp, menuItems: menu,
            addItem: { picker = EstimateBuilderTarget(optionID: option.id) },
            addDiscount: canDiscount ? { discountTarget = EstimateBuilderTarget(optionID: option.id) } : nil,
            removed: { line, lineIndex in
                withAnimation { removed = RemovedLine(line: line, index: lineIndex, optionID: option.id) }
            }
        ) {
            EstimateOptionFields(option: binding, namePrompt: "Option name, like Good")
                .disabled(!recovery.canEdit)
        }
    }

    /// Adds a Good / Better / Best option directly inside New Estimate.
    private var offerOptionsRow: some View {
        Button { addNewOption() } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.stack").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.muted)
                    .frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(options.isEmpty ? "Add option" : "Add another option")
                        .font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                    Text("Compare Good, Better and Best")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                PaperRowChevron()
            }
            .padding(.horizontal, 4).padding(.vertical, 8).frame(minHeight: 56)
            .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(busy || !canCommit)
        .accessibilityIdentifier("estimate-offer-options")
    }

    private func addNewOption() {
        let presets = ["Good", "Better", "Best"]
        let defaultName = options.count < presets.count ? presets[options.count] : "Option \(options.count + 1)"
        let seedLines: [EstimateRevisionLineDraft] = options.isEmpty ? lines : []
        if options.isEmpty { lines = [] }
        let option = EstimateRevisionOptionDraft(id: TimeOrderedUUID.string(), title: defaultName, description: "", lines: seedLines)
        withAnimation(reduceMotion ? nil : EstimateLineGroupsEditor.spring) {
            if options.isEmpty, let removed {
                self.removed = RemovedLine(line: removed.line, index: removed.index, optionID: option.id)
            }
            options.append(option)
            selectedOptionID = option.id
        }
        linesProblem = nil
    }

    /// The customer as Paper 35's pill: their initials on the brand surface and the name; before
    /// one is chosen, "Choose customer" in the brand's words.
    private var customerPill: some View {
        HStack(spacing: 6) {
            if customerID.isEmpty {
                Image(systemName: "person").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.brandText).accessibilityHidden(true)
                    .padding(.leading, 4)
                Text("Choose customer").font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.brandText)
            } else {
                Text(String(initials(store.customerName(customerID)).prefix(1))).font(Theme.font(12, weight: .medium))
                .foregroundStyle(Theme.subtle)
                .frame(width: 20, height: 20)
                .background(Theme.fill, in: Circle())
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .accessibilityHidden(true)
                Text(shortCustomer(store.customerName(customerID))).font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.subtle)
                    .lineLimit(1)
            }
        }
        .factChip(leading: 4)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// Paper 35's pill names the customer "Danielle M.": the first name and the last initial.
    private func shortCustomer(_ name: String) -> String {
        let words = name.split(separator: " ")
        guard words.count > 1, let last = words.last?.first else { return name }
        return "\(words[0]) \(last)."
    }

    /// The company's papers carry sales tax. The server adds this one's when it is saved, so the
    /// total here is named for what it is.
    private var chargesSalesTax: Bool { SalesTaxSeen.charged(by: session.activeOrganization?.id) }

    /// Paper 35's totals card: the subtotal, then the total at 34 Bold, and a member's price under it.
    private var totalsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if credits < 0 {
                HStack(alignment: .firstTextBaseline) {
                    Text("Subtotal").font(Theme.font(15)).foregroundStyle(Theme.subtle)
                    Spacer(minLength: 8)
                    Text(total.map { money($0 - credits, currency: "USD") } ?? "\u{2014}").font(Theme.monoFont(15)).foregroundStyle(Theme.subtle)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("Discount").font(Theme.font(15)).foregroundStyle(Theme.subtle)
                    Spacer(minLength: 8)
                    Text("\u{2212}\(money(-credits, currency: "USD"))").font(Theme.monoFont(15)).foregroundStyle(Theme.subtle)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(chargesSalesTax ? "Total before sales tax" : "Total").font(Theme.font(16, weight: .semibold)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(total.map { money($0, currency: "USD") } ?? "\u{2014}")
                    .font(Theme.font(28, weight: .bold)).monospacedDigit().tracking(-0.36)
                    .foregroundStyle(Theme.foreground)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.top, 4)
            if let memberLine {
                Text(memberLine).font(Theme.font(14)).monospacedDigit().foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if chargesSalesTax {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "lock").font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
                    Text(SalesTaxSeen.newDocumentNote).fixedSize(horizontal: false, vertical: true)
                }
                .font(Theme.font(13)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Actions

    private func refreshCatalog(force: Bool = false) async {
        guard canUsePriceBook else { return }
        let org = session.activeOrganization?.id
        let generation = session.generation
        await catalog.refresh(api: api, organizationID: org, sessionGeneration: generation, authority: session.priceBookAuthority, force: force)
        guard !Task.isCancelled, session.generation == generation, session.activeOrganization?.id == org else { return }
    }

    /// One more of a price book item; returns why it couldn't be added, or nil.
    private func add(_ item: PriceBookListItem, group: EstimateLineGroup?, optionID: String? = nil) -> String? {
        guard recovery.canEdit else { return "This estimate is being saved or has already been saved." }
        var addedLine = false
        withAnimation(EstimateLineGroupsEditor.spring) {
            mutateLines(optionID: optionID) { addedLine = $0.addPriceBookItem(item, to: group) != nil }
        }
        guard addedLine else { return "An estimate can contain up to 500 line items." }
        return nil
    }

    private func addCustom(_ text: String, group: EstimateLineGroup?, optionID: String? = nil) {
        guard recovery.canEdit else { return }
        var newID: UUID?
        mutateLines(optionID: optionID) { newID = $0.addCustomLine(text, to: group ?? .work) }
        guard let id = newID else {
            error = "An estimate can contain up to 500 line items."
            return
        }
        expandedLine = id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            focus = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .description(id) : .price(id)
        }
    }

    private func undoRemove() {
        guard recovery.canEdit, let removed else { return }
        withAnimation(EstimateLineGroupsEditor.spring) {
            mutateLines(optionID: removed.optionID) { $0.restoreLine(removed.line, at: removed.index) }
            self.removed = nil
        }
    }

    /// Keep the first invalid field in reach even when the keyboard or large text moves it offscreen.
    private var firstProblem: Problem? {
        if titleProblem != nil { return .title }
        if customerProblem != nil { return .customer }
        return linesProblem == nil ? nil : .items
    }

    private func problemLine(_ message: String, at problem: Problem) -> some View {
        FieldProblem(message: message)
            .accessibilityFocused($focusedProblem, equals: problem)
            .id(problem)
    }

    static func itemRequirement(lines: [EstimateRevisionLineDraft], options: [EstimateRevisionOptionDraft]) -> String? {
        if lines.isEmpty && options.allSatisfy({ $0.lines.isEmpty }) { return "Add at least one item." }
        if options.contains(where: { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return "Give every option a name."
        }
        if options.contains(where: { $0.lines.isEmpty }) { return "Add at least one item to every option." }
        return nil
    }

    @discardableResult
    private func refreshDescriptionProblem() -> UUID? {
        let allLines = lines + options.flatMap(\.lines)
        if let line = allLines.first(where: { $0.estimateDescriptionProblem == .priceBookOriginalTooLong }) {
            descriptionProblem = "A price book item's original description is too long for an estimate. Ask your office to update it, then add it again."
            return line.id
        }
        if let line = allLines.first(where: { $0.estimateDescriptionProblem == .tooLong }) {
            descriptionProblem = "Item descriptions can be up to 200 characters. Some symbols count as more than one. Your text is still here. Shorten it before saving."
            return line.id
        }
        descriptionProblem = nil
        return nil
    }

    private func showProblems() -> Bool {
        guard created == nil else { return true }
        titleProblem = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Name the work, like “Furnace replacement.”" : nil
        customerProblem = customerID.isEmpty ? "Choose the customer this estimate is for." : nil
        descriptionProblem = nil
        linesProblem = Self.itemRequirement(lines: lines, options: options)
        let draftValid = valid
        if linesProblem == nil, let longLine = refreshDescriptionProblem() {
            expandedLine = longLine
        } else if !draftValid && firstProblem == nil {
            linesProblem = (total ?? 0) < 0 ? "The discount is more than the items. Make it smaller to save."
                : "Each item needs a description, a quantity from 1 to 100,000 and a price like 145.00."
        }
        guard draftValid else {
            focus = nil
            revealProblem += 1
            return false
        }
        return true
    }

    /// Carry the job location into the estimate so the server can link matching records.
    /// When options are present, jobId stays nil (backend rejects options + jobId together) and the
    /// follow-up linkFieldEstimate attaches the created estimate to the job.
    func creationRequest(storesGroups: Bool) -> FieldEstimateCreate {
        let builtOptions: [FieldEstimateOptionRequest]? = options.isEmpty ? nil : options.map { option in
            FieldEstimateOptionRequest(
                id: option.id,
                title: option.title.trimmingCharacters(in: .whitespacesAndNewlines),
                description: option.description.trimmingCharacters(in: .whitespacesAndNewlines),
                lines: option.lines.creationLines(storesGroups: storesGroups)
            )
        }
        let mainLines: [FieldEstimateLineInput] = (!lines.isEmpty || options.isEmpty)
            ? lines.creationLines(storesGroups: storesGroups)
            : options[0].lines.creationLines(storesGroups: storesGroups)
        return FieldEstimateCreate(
            customerId: customerID,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            lines: mainLines,
            locationId: jobLocationID,
            jobId: FieldEstimateCreate.linkedJobID(jobID: jobID, customerID: customerID, jobCustomerID: jobCustomerID, hasOptions: builtOptions != nil),
            options: builtOptions)
    }

    private func save() async {
        guard !requiresManualReview, (!requiresGroupDisclosure || acceptedGroupLoss),
              recovery.mayProceed(validDraft: valid) else { return }
        guard let scope = creationScope else {
            error = "Your session changed. Check your workspace before continuing."
            return
        }
        if let savedScope = createdScope, !savedScope.sameIdentityAndTransport(as: scope) {
            error = "Your session or workspace changed. Check the saved estimate in its original workspace before continuing."
            return
        }
        focus = nil
        removed = nil
        notSent = false
        busy = true
        defer { busy = false }
        var createStarted = false
        do {
            let estimate: EstimateRecord
            if let created {
                do {
                    // A retry or consent may follow another actor changing this saved estimate.
                    // Recheck the authorized record and job before every link attempt.
                    guard session.can("estimate.view", feature: "estimates"),
                          jobID == nil || (session.can("job.view", feature: "jobs") && session.can("job.edit", feature: "jobs")) else {
                        error = "Your access changed. Ask your office to check the saved estimate."
                        return
                    }
                    let latest = try await api.fieldEstimate(created.id, requireFresh: true)
                    guard creationScope == scope else { return }
                    guard EstimateCreationRecovery.matchesSavedEstimate(created, latest: latest),
                          latest.organizationId == scope.organizationID else {
                        error = "The saved estimate or your access changed. Check it before continuing."
                        return
                    }
                    if let jobID {
                        let job = try await api.fieldJob(jobID, requireFresh: true)
                        guard creationScope == scope else { return }
                        guard job.id == jobID, job.organizationId == scope.organizationID,
                              job.customerId == latest.customerId, job.locationId == latest.locationId,
                              session.can("job.view", feature: "jobs"), session.can("job.edit", feature: "jobs"),
                              session.can("estimate.view", feature: "estimates") else {
                            error = "The job or your access changed. Check the saved estimate before continuing."
                            return
                        }
                    }
                    guard creationScope == scope, session.can("estimate.view", feature: "estimates") else { return }
                    createdScope = scope
                    requiresLocationVerification = false
                }
                estimate = created
            } else {
                guard session.can("estimate.create", feature: "estimates") else {
                    error = "Your role can't create estimates. Ask your office."
                    return
                }
                let submitted = creationRequest(storesGroups: storesLineGroups)
                createStarted = true
                estimate = try await api.createFieldEstimate(submitted, key: createKey)
                createStarted = false
                guard UUID(uuidString: estimate.id) != nil, estimate.organizationId == scope.organizationID,
                      estimate.customerId == customerID,
                      estimate.createdByUserId.lowercased() == scope.actorID.lowercased() else {
                    // The response cannot safely identify the submitted work; do not create again.
                    createOutcomeUncertain = true
                    if creationScope == scope {
                        error = "The saved estimate could not be verified. Ask your office to check before starting another."
                    }
                    return
                }
                // Retain the server identity and its original scope even if the session changes
                // while the response is in flight; never attach it under another identity.
                created = estimate
                createdScope = scope
                requiresLocationVerification = estimate.locationId != jobLocationID
                let groupResult = EstimateCreationRecovery.groupResult(submitted, created: estimate)
                requiresManualReview = !EstimateCreationRecovery.matchesSubmittedTerms(submitted, created: estimate) ||
                    groupResult == .conflicting || (jobID == nil && requiresLocationVerification)
                // Missing groups are irrelevant for an all-Work estimate unless a person moved
                // a line or a price-book material may be reclassified after reopening.
                let groupsMatter = (lines + options.flatMap(\.lines)).contains { line in
                    if line.group == .material { return true }
                    if case let .priceBookSelection(id, _) = line.source {
                        guard let kind = catalog.items.first(where: { $0.id == id })?.kind else { return true }
                        return kind == "material"
                    }
                    return false
                }
                requiresGroupDisclosure = groupResult == .missing && groupsMatter
                guard creationScope == scope else { return }
                if requiresManualReview {
                    error = "Estimate EST-\(RecordReference.tail(estimate.id)) was saved, but its details differ from your submission. Ask your office to review it."
                    return
                }
                if requiresGroupDisclosure {
                    error = "Estimate EST-\(RecordReference.tail(estimate.id)) was saved without its item groups. Review this before continuing."
                    return
                }
                if requiresLocationVerification {
                    error = "Estimate EST-\(RecordReference.tail(estimate.id)) was saved with a different location. Retry to verify the job, or ask your office for help."
                    return
                }
            }
            if let jobID {
                guard creationScope == scope else { return }
                guard session.can("job.edit", feature: "jobs"),
                      session.can("estimate.view", feature: "estimates") else {
                    error = "Your session or access changed. Ask your office to check the saved estimate in its original workspace."
                    return
                }
                do {
                    let link = try await api.linkFieldEstimate(jobID: jobID, estimateID: estimate.id)
                    guard creationScope == scope else { return }
                    guard EstimateCreationRecovery.isExpectedLink(link, jobID: jobID, estimateID: estimate.id) else {
                        self.error = "The job link could not be confirmed. Ask your office to check the saved estimate."
                        return
                    }
                } catch {
                    guard creationScope == scope else { return }
                    self.error = "Estimate EST-\(RecordReference.tail(estimate.id)) was saved, but adding it to this job could not be confirmed. Retry or ask your office for help. Edit it after it is linked."
                    return
                }
                guard creationScope == scope else { return }
                guard session.can("job.edit", feature: "jobs"),
                      session.can("estimate.view", feature: "estimates") else {
                    error = "Your session or access changed. Ask your office to check the saved estimate in its original workspace."
                    return
                }
                onCreated(estimate)
            } else {
                guard creationScope == scope else { return }
                guard session.can("estimate.view", feature: "estimates") else {
                    error = "Your session or access changed. Ask your office to check the saved estimate in its original workspace."
                    return
                }
                onCreated(estimate)
            }
            guard creationScope == scope else { return }
            // Present to customer: the saved estimate opens and hands itself over; closing it closes this.
            if presentAfterSave {
                presentAfterSave = false
                presenting = PresentedEstimate(id: estimate.id)
                return
            }
            if optionsAfterSave {
                optionsAfterSave = false
                // Adding it to a job can touch the estimate; the editor starts from the latest one.
                let latest = try? await api.fieldEstimate(estimate.id, requireFresh: true)
                guard creationScope == scope else { return }
                offering = latest ?? estimate
                return
            }
            dismiss()
        } catch {
            // A timeout, cancellation or malformed success may follow a committed create.
            // Hold this editor from submitting another create; its draft remains in memory.
            let uncertain = createStarted && !EstimateCreationRecovery.isDefinitiveRejection(error)
            if uncertain { createOutcomeUncertain = true }
            guard creationScope == scope else { return }
            if createStarted, error.neverReachedServer {
                notSent = true
                self.error = nil
                return
            }
            if uncertain {
                self.error = "The save could not be confirmed. Check Estimates or ask your office before starting another. Your text is still here."
            } else if !(error is CancellationError) {
                // A refused discount has its own reason (past what this person may take off).
                self.error = EstimateCreationRecovery.refusalMessage(error, creating: createStarted && credits == 0)
            }
        }
    }
}

/// The saved estimate "Present to customer" opens next.
private struct PresentedEstimate: Identifiable, Hashable {
    let id: String
}
