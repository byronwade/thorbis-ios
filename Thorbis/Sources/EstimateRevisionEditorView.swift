import SwiftUI

struct EstimateRevisionEditorView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let estimate: EstimateRecord
    let onSaved: (EstimateRecord) -> Void

    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var editor: EstimateRevisionEditorState
    @State private var busy = false
    @State private var error: String?
    @State private var descriptionProblem: String?
    @State private var staleRevision = false
    @State private var confirmReload = false
    @State private var confirmDiscard = false
    @State private var picker: EstimateBuilderTarget?
    @State private var discountTarget: EstimateBuilderTarget?
    @State private var expandedLine: UUID?
    @State private var revealProblem = 0
    @State private var keyboardUp = false
    @State private var scrollTarget: String?
    @State private var removed: RemovedLine?
    @State private var memberPricing: MemberPricing?
    @ObservedObject private var catalog = PriceBookCatalog.shared
    @FocusState private var focus: EstimateBuilderFocus?

    /// Paper 35E "Restore this version": an older sent version whose lines fill the form in place of
    /// the estimate's current ones. Saving is the same revise request.
    let restoring: EstimateRevisionRecord?

    init(estimate: EstimateRecord, restoring: EstimateRevisionRecord? = nil, onSaved: @escaping (EstimateRecord) -> Void) {
        self.estimate = estimate
        self.restoring = restoring
        self.onSaved = onSaved
        if let restoring {
            _editor = State(initialValue: EstimateRevisionEditorState(estimate: estimate, restoring: restoring))
        } else {
            _editor = State(initialValue: EstimateRevisionEditorState(estimate: estimate))
        }
    }

    private var canRevise: Bool {
        editor.canRevise && session.can("estimate.create", feature: "estimates")
    }

    /// Good / better / best stays behind its flag (`estimate_option_signing`).
    private var optionsFeatureEnabled: Bool {
        session.can("estimate.create", feature: "estimate_option_signing")
    }

    private var canEdit: Bool {
        canRevise && (optionsFeatureEnabled || editor.options.isEmpty)
    }

    private var canDiscount: Bool {
        session.can("estimate.discount", feature: "estimates")
    }

    private var canUsePriceBook: Bool {
        session.can("pricebook.view", feature: "price_book")
    }

    private var sectionsDisabled: Bool { busy || !canEdit || editor.hasUnsupportedLineSources }
    /// EB-13: the workspace stores line groups and the materials switch.
    private var storesLineGroups: Bool { session.isFeatureOn("estimate_line_groups") }

    private func optionName(_ id: String?) -> String {
        guard let id, let index = editor.options.firstIndex(where: { $0.id == id }) else {
            return editor.options.isEmpty ? "this estimate" : "the main estimate"
        }
        let title = editor.options[index].title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Option \(index + 1)" : "Option \(index + 1) · \(title)"
    }

    private var editingDraft: Bool { editor.estimate.status == "draft" }

    /// A draft saves against its own `updatedAt`; anything else needs a sent revision to replace.
    private var revisionReady: Bool {
        editingDraft || (editor.estimate.currentRevisionNumber ?? 0) > 0
    }

    private var canSave: Bool {
        !busy && canEdit && revisionReady &&
        editor.hasChanges && !editor.hasUnsupportedLineSources && !editor.needsDiscountCorrection && (!editor.hasCreditLines || canDiscount)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView { content }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: focus) { _, value in
                        guard let id = value?.lineID else { return }
                        expandedLine = id
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: expandedLine) { _, id in
                        guard let id else { return }
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: revealProblem) { _, _ in
                        guard let id = expandedLine else { return }
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: scrollTarget) { _, target in
                        guard let target else { return }
                        withAnimation { proxy.scrollTo(target, anchor: .top) }
                        scrollTarget = nil
                    }
                }
                revisionFooter
            }
            .environment(\.builderDocumentLabel, "EST-\(RecordReference.tail(estimate.id))")
            .background(Theme.canvas)
            .paperPageGround()
            .foregroundStyle(Theme.foreground)
            // Paper 35: the screen's title is the 34 Bold heading in the content.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ThorbisToolbarItem(placement: .cancellationAction) {
                    // The same way out as New estimate and Edit invoice.
                    PaperCircleButton(symbol: "xmark", label: "Cancel", size: 44, fill: Theme.card) {
                        if editor.hasChanges { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(busy)
                }
            }
            .keyboardDoneButton()
            .trackKeyboard($keyboardUp)
            .discardChangesGuard(hasChanges: editor.hasChanges, busy: busy, isPresented: $confirmDiscard) { dismiss() }
            .sheet(item: $picker) { target in SheetSurface {
                PriceBookCartPicker(
                    destination: optionName(target.optionID),
                    canUsePriceBook: canUsePriceBook,
                    quantityInDraft: { id in lines(for: target.optionID).quantity(ofPriceBookItem: id) },
                    secondaryPriceText: { memberPricing?.secondaryPriceText($0) },
                    addItem: { add($0, to: target) },
                    addCustomLine: { addCustom($0, to: target) },
                    refresh: { await refreshCatalog(force: $0) }
                )
                .environmentObject(session).environmentObject(api)
            } }
            .sheet(item: $discountTarget) { target in SheetSurface {
                EstimateDiscountSheet(target: optionName(target.optionID), lines: lines(for: target.optionID),
                                      storesGroups: storesLineGroups, memberPricing: memberPricing,
                                      beforeTax: !editor.salesTax(optionID: target.optionID).isEmpty) { label, cents in
                    mutateLines(target.optionID) { _ = $0.addCreditLine(label, cents: cents, storesGroups: storesLineGroups) }
                }
            } }
            .animation(EstimateLineGroupsEditor.spring, value: keyboardUp)
            .task(id: PriceBookCatalogLoad(context: PriceBookCatalogContext(organizationID: session.activeOrganization?.id, sessionGeneration: session.generation, authority: session.priceBookAuthority),
                                           verification: session.verificationRevision)) { await refreshCatalog() }
            .task(id: estimate.customerId) { memberPricing = try? await api.memberPricing(estimate.customerId) }
            .task(id: storesLineGroups) { editor.storesLineGroups = storesLineGroups }
            .onChange(of: catalog.items.map(\.id)) { classifyLines() }
            // A saved credit follows changes to its own subtotal. Other edits keep its saved amount.
            .onChange(of: editor) { old, _ in
                if editor.hasChanges { editor.settlePercentDiscounts(after: old, memberPricing: memberPricing) }
            }
            .onChange(of: (editor.lines + editor.options.flatMap(\.lines)).map(\.description)) { _, _ in
                if descriptionProblem != nil { refreshDescriptionProblem() }
            }
            .thorbisConfirm("Reload the latest estimate?",
                            message: "The estimate changed on the server. Reloading replaces this form with its latest saved lines and options and discards your edits.",
                            isPresented: $confirmReload,
                            actions: [ThorbisConfirmAction("Reload", role: .destructive) { Task { await reloadLatest() } }])
            #if DEBUG
            .task {
                guard PaperPreview.enabled else { return }
                if PaperPreview.screen == "builder-line" || PaperPreview.screen == "builder-text" { expandedLine = editor.lines.first?.id ?? editor.options.first?.lines.first?.id }
                if PaperPreview.screen == "builder-picker" {
                    try? await Task.sleep(for: .milliseconds(400))
                    picker = EstimateBuilderTarget(optionID: editor.options.first?.id)
                }
            }
            #endif
        }
    }

    private var revisionFooter: some View {
        VStack(spacing: 0) {
            if let removed {
                LineRemovedToast(removed: removed, undo: undoRemove, expire: { withAnimation { self.removed = nil } })
            }
            if !keyboardUp && !typeSize.isAccessibilitySize { footerTotal }
            if editor.needsDiscountCorrection {
                FieldProblem(message: EstimateDiscount.correction)
                    .padding(.horizontal, Theme.gutter)
            } else if let descriptionProblem {
                FieldProblem(message: descriptionProblem)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.gutter)
            }
            PaperActionBar(title: saveTitle, symbol: "doc.badge.plus", busy: busy, disabled: !canSave,
                           needsSignal: "Saving changes to an estimate needs a connection. Keep this page open until you have signal.") {
                Task { await save() }
            }
        }
        .padding(.bottom, keyboardUp ? 48 : 0)
        .background(Theme.canvas)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let error { ErrorBanner(message: error).padding(.horizontal, -PaperCardMetrics.margin) }
            if staleRevision {
                Button { confirmReload = true } label: {
                    Label("Review latest estimate", systemImage: "arrow.clockwise")
                        .font(Theme.font(14, weight: .medium))
                        .foregroundStyle(Theme.brandText)
                        .frame(minHeight: 44)
                }
                .accessibilityHint("Loads the current server version and replaces these edits")
            }
            if !editor.canRevise {
                ErrorBanner(message: "This estimate cannot be revised from its current status.")
            } else if !session.can("estimate.create", feature: "estimates") {
                ErrorBanner(message: "Your account cannot create estimate revisions.")
            } else if !editingDraft && (editor.estimate.currentRevisionNumber ?? 0) <= 0 {
                ErrorBanner(message: EstimateRevisionEditorError.missingRevision.localizedDescription)
            }
            if editor.hasUnsupportedLineSources {
                ErrorBanner(message: EstimateRevisionEditorError.unsupportedLineSource.localizedDescription)
            }
            if !optionsFeatureEnabled && !editor.options.isEmpty {
                ErrorBanner(message: EstimateRevisionEditorError.optionFeatureRequired.localizedDescription)
            }
            if editor.hasCreditLines && !canDiscount {
                ErrorBanner(message: EstimateRevisionEditorError.discountCapabilityRequired.localizedDescription)
            }
            if let restoring, editor.estimate.id == restoring.estimateId, !staleRevision {
                Text("These are Revision \(restoring.revisionNumber)\u{2019}s lines. Check them, then save to restore this version.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            estimateHeading
            if typeSize.isAccessibilitySize {
                footerTotal
                    .fixedSize(horizontal: false, vertical: true)
            }
            mainSection
            optionSections
            Text(editingDraft
                 ? "Saving changes this draft. It is not sent to the customer until you send it."
                 : "Saving creates a replacement draft for the current estimate revision. It will not be sent automatically.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .padding(.horizontal, PaperCardMetrics.margin)
        .padding(.top, 0)
        .padding(.bottom, 24)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    /// The pinned total: the estimate's total, or each option's range once there are options.
    @ViewBuilder private var footerTotal: some View {
        if editor.options.isEmpty {
            let member = editor.lines.memberTotal(memberPricing, salesTax: editor.salesTax()).map { sum in
                "Member price \(money(sum, currency: "USD")) · \(memberPricing?.discountPercent ?? 0)% off"
            }
            EstimateBuilderTotal(total: editor.total(), detail: member)
        } else {
            let totals = editor.options.map { editor.total(optionID: $0.id) }
            let known = totals.compactMap { $0 }
            let value = known.count == totals.count && !known.isEmpty
                ? (known.min() == known.max() ? money(known[0], currency: "USD")
                   : "\(money(known.min()!, currency: "USD"))–\(money(known.max()!, currency: "USD"))")
                : "—"
            EstimateBuilderTotal(label: "\(editor.options.count) \(editor.options.count == 1 ? "option" : "options")", value: value,
                                 detail: "The customer chooses one")
        }
    }

    /// Paper 35: "Revise estimate" at 34 Bold, "EST-001042 · Danielle Marlowe · Revision 2" under it,
    /// the title field, then the status and customer pills.
    private var estimateHeading: some View {
        let customer = store.customerName(estimate.customerId)
        let status = DocumentStatus(estimateStatus: editor.estimate.status)
        return VStack(alignment: .leading, spacing: 0) {
            PaperPageTitle(title: editingDraft ? "Edit estimate" : "Revise estimate",
                           subtitle: "EST-\(RecordReference.tail(editor.estimate.id)) \u{00B7} \(customer) \u{00B7} Revision \(editor.estimate.currentRevisionNumber ?? 0) \u{00B7} \(editingDraft ? "Edit draft" : "New replacement draft")",
                           columnInset: PaperCardMetrics.margin)
            VStack(alignment: .leading, spacing: 6) {
                // "Name", not "Title": it is what the customer reads beside the price.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Name").font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.muted)
                    Text("Your customer sees this").font(Theme.font(13)).foregroundStyle(Theme.subtleForeground)
                }
                .padding(.horizontal, 4).accessibilityHidden(true)
                TextField("Estimate title", text: $editor.title, prompt: .placeholder("Estimate name, like Furnace replacement"), axis: .vertical)
                    .font(Theme.font(17, weight: .medium))
                    .accessibilityLabel("Estimate title")
                    .disabled(busy || !canEdit)
                    .fieldWell()
            }
            .padding(.top, 16)
            // At accessibility sizes the customer drops under the status instead of wrapping beside it.
            let statusLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            statusLayout {
                HStack(spacing: 6) {
                    Circle().fill(status.tone.hue).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(status.word).font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.subtle)
                }
                .factChip()
                .accessibilityElement(children: .combine)
                Text(customer)
                    .font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.subtle).lineLimit(1)
                    .factChip()
                    .accessibilityLabel("Customer \(customer)")
            }
            .padding(.top, 12)
        }
    }

    private var mainSection: some View {
        let hasOptions = !editor.options.isEmpty
        let salesTax = editor.salesTax()
        var menu: [ThorbisMenuItem] = []
        if optionsFeatureEnabled, editor.options.count < 8, !editor.lines.isEmpty {
            menu.append(ThorbisMenuItem("Copy to a new option", icon: "plus.square.on.square",
                                        subtitle: "Start an option from these items") {
                if let id = editor.addOption(title: "", lines: editor.lines) { scrollToOption(id) }
            })
        }
        return EstimateBuilderSection(
            label: hasOptions ? "Main estimate" : "Line items",
            caption: hasOptions ? "Saved with every revision. With options, the customer chooses one option." : nil,
            lines: editableLines, disabled: sectionsDisabled, focus: $focus, expandedLine: $expandedLine,
            totalLabel: salesTax.isEmpty ? "Subtotal" : "Total", showTotal: hasOptions, memberPricing: memberPricing, materialsSwitch: storesLineGroups,
            lineActionsLeading: keyboardUp, menuItems: menu,
            addItem: { picker = EstimateBuilderTarget() },
            addDiscount: canDiscount && !hasOptions ? { discountTarget = EstimateBuilderTarget() } : nil,
            removed: { line, index in withAnimation { removed = RemovedLine(line: line, index: index, optionID: nil) } },
            addItemAbove: !hasOptions, addItemNote: canUsePriceBook ? "Price book or custom" : "Custom item",
            salesTax: salesTax
        )
    }

    @ViewBuilder private var optionSections: some View {
        ForEach(Array(editor.options.enumerated()), id: \.element.id) { index, option in
            optionSection(index: index, option: option)
        }
        if optionsFeatureEnabled {
            Button(action: addOption) {
                HStack(spacing: 12) {
                    PaperCircleLabel(symbol: "plus", size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add option").font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                        Text(editor.options.isEmpty ? "Offer good, better and best" : "Up to 8 options")
                            .font(Theme.font(14)).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 52).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(sectionsDisabled || editor.options.count >= 8)
        } else {
            Text("Option packages require estimate option signing access.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 4)
        }
    }

    private func optionSection(index: Int, option: EstimateRevisionOptionDraft) -> some View {
        let binding = optionBinding(option.id)
        let title = option.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = title.isEmpty ? "Option \(index + 1)" : "Option \(index + 1) · \(title)"
        var menu: [ThorbisMenuItem] = []
        if editor.options.count < 8 {
            menu.append(ThorbisMenuItem("Copy option", icon: "plus.square.on.square", subtitle: "Start the next option from this one") {
                if let id = editor.copyOption(id: option.id) { scrollToOption(id) }
            })
        }
        if index > 0 { menu.append(ThorbisMenuItem("Move up", icon: "arrow.up") { withAnimation { editor.moveOption(id: option.id, by: -1) } }) }
        if index < editor.options.count - 1 {
            menu.append(ThorbisMenuItem("Move down", icon: "arrow.down") { withAnimation { editor.moveOption(id: option.id, by: 1) } })
        }
        menu.append(ThorbisMenuItem("Remove option", icon: "trash", role: .destructive) { withAnimation { editor.removeOption(id: option.id) } })
        let disabled = sectionsDisabled || !optionsFeatureEnabled
        return EstimateBuilderSection(
            label: label, lines: binding.lines, disabled: disabled, focus: $focus, expandedLine: $expandedLine,
            totalLabel: "Option total", memberPricing: memberPricing, materialsSwitch: storesLineGroups,
            lineActionsLeading: keyboardUp, menuItems: menu,
            addItem: { picker = EstimateBuilderTarget(optionID: option.id) },
            addDiscount: canDiscount ? { discountTarget = EstimateBuilderTarget(optionID: option.id) } : nil,
            removed: { line, lineIndex in withAnimation { removed = RemovedLine(line: line, index: lineIndex, optionID: option.id) } },
            salesTax: editor.salesTax(optionID: option.id)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                TextField("Option name, like Repair", text: binding.title, prompt: .placeholder("Option name, like Repair"))
                    .font(Theme.font(17, weight: .medium))
                    .accessibilityLabel("Option package title")
                    .frame(minHeight: 40)
                TextField("What this option includes", text: binding.description, prompt: .placeholder("What this option includes"), axis: .vertical)
                    .font(Theme.font(15)).lineLimit(1...)
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel("Option package description")
            }
            .disabled(disabled)
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
        }
        .id("option-\(option.id)")
    }

    private func optionBinding(_ id: String) -> Binding<EstimateRevisionOptionDraft> {
        Binding(
            get: { editor.options.first { $0.id == id } ?? EstimateRevisionOptionDraft(id: id, title: "", description: "", lines: []) },
            set: { value in if let index = editor.options.firstIndex(where: { $0.id == id }) { editor.options[index] = value } }
        )
    }

    private func addOption() {
        guard let id = editor.addOption(title: "", lines: []) else { return }
        scrollToOption(id)
        picker = EstimateBuilderTarget(optionID: id)
    }

    private func scrollToOption(_ id: String) {
        expandedLine = nil
        Task { @MainActor in scrollTarget = "option-\(id)" }
    }

    private var editableLines: Binding<[EstimateRevisionLineDraft]> {
        Binding(
            get: { editor.lines },
            set: { proposed in
                guard editor.canRevise else { return }
                editor.lines = proposed
                for line in proposed {
                    let quantityText = line.quantity.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let quantity = Int(quantityText), (1...100_000).contains(quantity), String(quantity) == quantityText {
                        try? editor.setQuantity(line.id, quantity)
                    }
                }
            }
        )
    }

    private var saveTitle: String {
        let verb = editingDraft ? "Save draft" : "Save revised draft"
        guard editor.options.isEmpty, let total = editor.total() else { return verb }
        return "\(verb) · \(money(total, currency: "USD"))"
    }

    private func refreshCatalog(force: Bool = false) async {
        guard canUsePriceBook else { return }
        let org = session.activeOrganization?.id
        let generation = session.generation
        await catalog.refresh(api: api, organizationID: org, sessionGeneration: generation, authority: session.priceBookAuthority, force: force)
        guard !Task.isCancelled, session.generation == generation, session.activeOrganization?.id == org else { return }
        classifyLines()
    }

    private func classifyLines() {
        editor.classify(kinds: Dictionary(catalog.items.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first }))
    }

    private func lines(for optionID: String?) -> [EstimateRevisionLineDraft] {
        guard let optionID else { return editor.lines }
        return editor.options.first { $0.id == optionID }?.lines ?? []
    }

    private func mutateLines(_ optionID: String?, _ change: (inout [EstimateRevisionLineDraft]) -> Void) {
        if let optionID {
            guard let index = editor.options.firstIndex(where: { $0.id == optionID }) else { return }
            change(&editor.options[index].lines)
        } else {
            change(&editor.lines)
        }
    }

    /// One more of a price book item; returns why it couldn't be added, or nil.
    private func add(_ item: PriceBookListItem, to target: EstimateBuilderTarget) -> String? {
        guard !busy else { return "Saving. Try again in a moment." }
        var addedLine = false
        withAnimation(EstimateLineGroupsEditor.spring) {
            mutateLines(target.optionID) { addedLine = $0.addPriceBookItem(item, to: target.group) != nil }
        }
        guard addedLine else { return EstimateRevisionEditorError.tooManyLines.localizedDescription }
        error = nil
        return nil
    }

    private func addCustom(_ text: String, to target: EstimateBuilderTarget) {
        guard !busy else { return }
        var lineID: UUID?
        mutateLines(target.optionID) { lineID = $0.addCustomLine(text, to: target.group ?? .work) }
        guard let lineID else {
            error = EstimateRevisionEditorError.tooManyLines.localizedDescription
            return
        }
        expandedLine = lineID
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            focus = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .description(lineID) : .price(lineID)
        }
    }

    private func undoRemove() {
        guard let removed else { return }
        withAnimation(EstimateLineGroupsEditor.spring) {
            if let optionID = removed.optionID {
                if let index = editor.options.firstIndex(where: { $0.id == optionID }) {
                    editor.options[index].lines.restoreLine(removed.line, at: removed.index)
                }
            } else {
                editor.lines.restoreLine(removed.line, at: removed.index)
            }
            self.removed = nil
        }
    }

    /// Canonicalize a finished price at save time. Live keystrokes keep the raw text.
    private func commitPrices() {
        for line in editor.lines {
            guard let cents = EstimateRevisionEditorState.parsePrice(line.unitPrice) else { continue }
            try? editor.setUnitPrice(line.id, cents: cents)
        }
    }

    private func refreshDescriptionProblem() {
        let lines = editor.lines + editor.options.flatMap(\.lines)
        if lines.contains(where: { $0.estimateDescriptionProblem == .priceBookOriginalTooLong }) {
            descriptionProblem = EstimateRevisionEditorError.priceBookOriginalTooLong.localizedDescription
        } else if lines.contains(where: { $0.estimateDescriptionProblem == .tooLong }) {
            descriptionProblem = "Item descriptions can be up to 200 characters; some symbols count as more than one. Your text is still here; shorten it before saving."
        } else {
            descriptionProblem = nil
        }
    }

    private func save() async {
        guard canRevise else {
            error = "You no longer have permission to revise this estimate."
            return
        }
        let allLines = editor.lines + editor.options.flatMap(\.lines)
        if let line = allLines.first(where: { $0.estimateDescriptionProblem == .priceBookOriginalTooLong })
            ?? allLines.first(where: { $0.estimateDescriptionProblem == .tooLong }) {
            refreshDescriptionProblem()
            expandedLine = line.id
            revealProblem += 1
            return
        }
        descriptionProblem = nil
        busy = true
        defer { busy = false }
        commitPrices()
        var retried = false
        while true {
            let wasDraft = editingDraft
            var sentRevision = editor.estimate.currentRevisionNumber ?? 0
            do {
                let request = try editor.makeRequest(optionsFeatureEnabled: optionsFeatureEnabled, canDiscount: canDiscount)
                sentRevision = request.expectedRevisionNumber
                let revised = try await api.reviseFieldEstimate(editor.estimate.id, request: request)
                onSaved(revised)
                dismiss()
                return
            } catch is CancellationError {
                return
            } catch {
                // Whatever the answer, the person's edits stay on screen.
                let failure = EstimateSaveFailure.of(error, wasDraft: wasDraft, sentRevision: sentRevision)
                if failure == .reloadAndRetry, !retried {
                    retried = true
                    // The server wants the draft's token: read the estimate again, keep the edits, try once.
                    if let latest = try? await api.liveFieldEstimate(estimate.id), editor.rebase(onto: latest) { continue }
                }
                self.error = failure.message
                staleRevision = failure.offersLatest
                return
            }
        }
    }

    private func reloadLatest() async {
        busy = true
        defer { busy = false }
        do {
            let latest = try await api.liveFieldEstimate(estimate.id)
            editor = EstimateRevisionEditorState(estimate: latest)
            editor.storesLineGroups = storesLineGroups
            classifyLines()
            staleRevision = false
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
