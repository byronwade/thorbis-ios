import SwiftUI

struct InvoiceLineEditorView: View {
    let invoice: InvoiceRecord
    let onSaved: (InvoiceRecord) -> Void

    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var editor: InvoiceLineEditorState
    @State private var showPriceBook = false
    @State private var showMaterials = false
    @State private var reopenPriceBook = false
    /// Paper 33: the price book is Add materials' third segment; leaving it for Scan or Paste
    /// reopens Add materials in that mode once the picker has closed.
    @State private var materialsMode = AddMaterialsMode.scan
    @State private var reopenMaterials = false
    @State private var confirmReload = false
    @State private var confirmIssue = false
    @State private var totalReview: InvoiceTotalReview?
    @State private var confirmDiscard = false
    @State private var busy = false
    @State private var error: String?
    @State private var staleRevision = false
    @ObservedObject private var catalog = PriceBookCatalog.shared
    @State private var addedLineSelection: InvoiceCatalogLineSelection?
    @State private var expandedLine: UUID?
    @State private var keyboardUp = false
    @FocusState private var focus: EstimateBuilderFocus?

    private var catalogContext: PriceBookCatalogContext {
        .init(organizationID: session.activeOrganization?.id, sessionGeneration: session.generation, authority: session.priceBookAuthority)
    }

    /// `revisable`: the workspace has `invoice_revisions` on, so an issued or paid invoice opens
    /// for editing too. Off (the default) keeps the editor draft-only.
    init(invoice: InvoiceRecord, revisable: Bool = false, onSaved: @escaping (InvoiceRecord) -> Void) {
        self.invoice = invoice
        self.onSaved = onSaved
        _editor = State(initialValue: InvoiceLineEditorState(invoice: invoice, revisable: revisable))
    }

    private var canEdit: Bool {
        editor.isEditable && session.can("invoice.edit", feature: "invoicing")
    }

    /// Editing an invoice the customer already has: saving makes a new version of it.
    private var revising: Bool { editor.isEditable && editor.invoice.status != "draft" }
    private var saveTitle: String { revising ? "Save changes" : "Save draft" }

    /// Price Book catalog can be browsed on USD invoices; issued revisions copy picked items as custom lines.
    private var canBrowsePriceBook: Bool {
        session.can("pricebook.view", feature: "price_book") && invoice.currency == "USD"
    }

    /// An issued invoice takes typed lines only (the server refuses a new price book attachment on it).
    private var canUsePriceBook: Bool {
        canBrowsePriceBook && !revising
    }

    private var canIssue: Bool {
        editor.invoice.status == "draft" && session.can("invoice.issue", feature: "invoicing")
    }

    private var linesDisabled: Bool { busy || !canEdit || editor.hasUnsupportedLineSources }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView { content }
                // The keyboard's floating Done control sits above the keyboard safe area.
                // Reserve room inside the scroll view so line actions can move above it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if keyboardUp { Color.clear.frame(height: 72).allowsHitTesting(false) }
                }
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
                // Focus centres the line before the keyboard has taken its room. Centre it again
                // in what is left, or the line's Done and Remove can end level with the keyboard's
                // Done bar, which takes every tap across its width.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    guard let id = focus?.lineID else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
        }
        .environment(\.builderDocumentLabel, "INV-\(RecordReference.tail(invoice.id))")
        .background(Theme.canvas)
        .paperPageGround()
        .foregroundStyle(Theme.foreground)
        // Paper 40: the page draws its own circle row and 34 Bold title; no bar.
        .navigationTitle("Edit invoice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) { editorTopBar }
        .keyboardDoneButton()
        .trackKeyboard($keyboardUp)
        .task(id: PriceBookCatalogLoad(context: catalogContext, verification: session.verificationRevision)) { await refreshCatalog() }
        .onChange(of: catalogContext) { previous, current in
            if !previous.preservesInvoicePickerState(comparedTo: current) {
                addedLineSelection = nil
                showPriceBook = false
            }
        }
        .discardChangesGuard(hasChanges: editor.hasChanges, busy: busy, isPresented: $confirmDiscard) { dismiss() }
        .safeAreaInset(edge: .bottom) { if !keyboardUp { invoiceCommitActions } }
        .thorbisConfirm("Issue invoice?",
                        message: issueMessage,
                        isPresented: $confirmIssue,
                        actions: [ThorbisConfirmAction("Issue invoice") { Task { await submit(issuing: true) } }])
        .thorbisConfirm(item: $totalReview, title: { _ in "Invoice total changed" },
                        message: { $0.message }, cancelTitle: "Review invoice") { review in
            guard review.needsConfirmation else { return [] }
            return [ThorbisConfirmAction(review.actionTitle) {
                Task { await submit(issuing: review.issuing, accepting: review) }
            }]
        }
        // The price book opens only once this sheet has finished closing (two sheets can't overlap).
        .sheet(isPresented: $showMaterials, onDismiss: {
            openAddedLine()
            if reopenPriceBook { reopenPriceBook = false; showPriceBook = true }
        }) { SheetSurface {
            AddMaterialsSheet(initialMode: materialsMode, canUsePriceBook: canBrowsePriceBook,
                              unavailableReason: invoice.currency == "USD" ? nil : "Catalog selection requires a USD invoice.",
                              notice: revising ? "Price book items are copied as custom lines on an issued invoice." : nil,
                              addItem: revising ? copyCatalogItemAsManual : addCatalogItem,
                              refresh: { await refreshCatalog(force: $0) },
                              quantityInDraft: { editor.quantity(ofPriceBookItem: $0) },
                              secondaryPriceText: { _ in nil },
                              addCustomLine: addCustomLine)
            .environmentObject(session).environmentObject(api)
        } }
        .sheet(isPresented: $showPriceBook, onDismiss: {
            openAddedLine()
            if reopenMaterials { reopenMaterials = false; showMaterials = true }
        }) { SheetSurface {
            PriceBookCartPicker(
                destination: "INV-\(RecordReference.tail(invoice.id))",
                canUsePriceBook: canBrowsePriceBook,
                unavailableReason: invoice.currency == "USD" ? nil : "Catalog selection requires a USD invoice.",
                searchIdentifier: "invoice-catalog-search",
                notice: revising ? "Price book items are copied as custom lines on an issued invoice." : nil,
                quantityInDraft: { editor.quantity(ofPriceBookItem: $0) },
                // The server never member prices an invoice line, so no member price is shown here.
                secondaryPriceText: { _ in nil },
                addItem: revising ? copyCatalogItemAsManual : addCatalogItem,
                addCustomLine: addCustomLine,
                refresh: { await refreshCatalog(force: $0) },
                materialModes: canUsePriceBook ? AddMaterialsMode.allCases.map { $0.title } : [],
                switchMode: { name in
                    materialsMode = AddMaterialsMode.allCases.first(where: { $0.title == name }) ?? .scan
                    reopenMaterials = true
                }
            )
            .environmentObject(session).environmentObject(api)
        } }
        .thorbisConfirm("Reload the latest invoice?",
                        message: "The invoice changed on the server. Reloading replaces this form with the latest saved lines and discards your edits.",
                        isPresented: $confirmReload,
                        actions: [ThorbisConfirmAction("Reload", role: .destructive) { Task { await reloadLatest() } }])
        #if DEBUG
        .task {
            if PaperPreview.enabled, PaperPreview.screen == "invoice-editor-line" { expandedLine = editor.lines.first?.id }
        }
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let error { ErrorBanner(message: error).padding(.horizontal, -PaperCardMetrics.margin) }
            if staleRevision {
                Button { confirmReload = true } label: {
                    Label("Review latest invoice", systemImage: "arrow.clockwise")
                        .font(Theme.font(14, weight: .medium))
                        .foregroundStyle(Theme.brandText)
                        .frame(minHeight: 44)
                }
                .accessibilityHint("Reloads the current server version and discards these unsaved edits")
            }
            if !revising, editor.invoice.status != "draft" {
                ErrorBanner(message: "This invoice is now \(editor.invoice.status.statusLabel.lowercased()); its line items are final.")
            }
            if editor.hasUnsupportedLineSources {
                ErrorBanner(message: "This version of Thorbis can't change some of these lines. Update the app to edit this invoice.")
            }

            invoiceEditorHeading
                .padding(.bottom, 4)

            if revising {
                Text("The customer already has this invoice. Saving makes a new version.")
                    .font(Theme.font(14)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("invoice-editor-revising-note")
            }

            // Paper 40: Add item as its own field, then "Line items" and the lines on one card.
            VStack(alignment: .leading, spacing: 10) {
                Button { showPriceBook = true } label: {
                    HStack(spacing: 8) {
                        PaperIcon(.plusLight, size: 18, color: Theme.muted)
                        Text(revising && canBrowsePriceBook ? "Copy from price book" : "Add item")
                            .font(Theme.font(16)).foregroundStyle(Theme.muted)
                        Spacer(minLength: 8)
                        Text(canBrowsePriceBook ? (revising ? "Custom copy" : "Price book or custom") : "Custom item")
                            .font(Theme.font(13))
                            .foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 48)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .disabled(linesDisabled || editor.lines.count >= 500)
                .accessibilityLabel(revising && canBrowsePriceBook ? "Copy from price book" : "Add item")
                .accessibilityHint(canBrowsePriceBook ? "Opens the price book" : "Adds a custom line item")
                .accessibilityIdentifier("invoice-add-item")
                if revising && canBrowsePriceBook {
                    Text("Price book items are copied as custom lines on an issued invoice.")
                        .font(Theme.font(13))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 4)
                }
                // Tests read the count after the "·", so the label keeps "Line items · N".
                // Paper 40: "Line items" with the count on the trailing side; spoken (and read by tests) as one.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Line items").font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    if !editor.lines.isEmpty {
                        Text("\(editor.lines.count) item\(editor.lines.count == 1 ? "" : "s")").font(Theme.font(13))
                            .foregroundStyle(Theme.muted)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(editor.lines.isEmpty ? "Line items" : "Line items · \(editor.lines.count)")
                .accessibilityAddTraits([.isHeader, .isStaticText])
                .accessibilityIdentifier("invoice-line-count")
                .padding(.horizontal, 4)
                if !editor.lines.isEmpty {
                    PaperCard {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(editor.lines) { line in
                                lineRow(line)
                                    .overlay(alignment: .top) {
                                        if line.id != editor.lines.first?.id { WellDivider(leading: 16) }
                                    }
                            }
                        }
                    }
                    Text("Tap an item to edit its name or price. At quantity 1, minus becomes remove.")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4).padding(.top, 8)
                    totalsCard
                }
            }

            if editor.needsPriceBookOverrideReason {
                priceBookOverrideReasonField
            }
        }
        .padding(.horizontal, PaperCardMetrics.margin)
        .padding(.top, 0)
        .padding(.bottom, 24)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    /// The shared builder line, over an invoice draft line. Quantities still go through
    /// `committedLine` so the editor's own validation runs.
    private func lineRow(_ line: InvoiceLineDraft) -> some View {
        let binding = committedLine(lineBinding(line.id))
        let canMoveUp = editor.lines.first?.id != line.id
        let canMoveDown = editor.lines.last?.id != line.id
        var items: [ThorbisMenuItem] = []
        if canMoveUp { items.append(ThorbisMenuItem("Move up", icon: "arrow.up") { moveLine(line.id, offset: -1) }) }
        if canMoveDown { items.append(ThorbisMenuItem("Move down", icon: "arrow.down") { moveLine(line.id, offset: 1) }) }
        items.append(ThorbisMenuItem("Remove line", icon: "trash", role: .destructive) { removeLine(line.id) })
        let total: Int? = {
            guard let cents = InvoiceLineEditorState.priceCents(line.unitPrice),
                  let quantity = Int(line.quantity.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            let (amount, overflow) = cents.multipliedReportingOverflow(by: quantity)
            return overflow ? nil : amount
        }()
        return BuilderLineRow(
            description: binding.description, quantity: binding.quantity, unitPrice: binding.unitPrice,
            lineID: line.id, currency: invoice.currency, lineTotal: total, unitLabel: line.unitLabel,
            note: nil, menuItems: items, expanded: expandedLine == line.id,
            toggle: {
                if expandedLine == line.id {
                    // The row disappears when closed, so finish its focused price before
                    // removing the field that normally formats it on focus loss.
                    if focus == .price(line.id), let cents = InvoiceLineEditorState.priceCents(line.unitPrice) {
                        try? editor.setUnitPrice(line.id, cents: cents)
                    }
                    focus = nil
                }
                withAnimation(EstimateLineGroupsEditor.spring) { expandedLine = expandedLine == line.id ? nil : line.id }
            },
            remove: { removeLine(line.id) }, focus: $focus,
            descriptionIdentifier: "invoice-line-description-\(line.id)",
            quantityIdentifier: "invoice-line-quantity-\(line.id)",
            priceIdentifier: "invoice-line-price-\(line.id)",
            lineActionsLeading: keyboardUp,
            sourceLabel: sourceLabel(line)
        )
        .disabled(linesDisabled)
        .accessibilityAction(named: "Move up") { if canMoveUp { moveLine(line.id, offset: -1) } }
        .accessibilityAction(named: "Move down") { if canMoveDown { moveLine(line.id, offset: 1) } }
    }

    /// Paper 40: where the line came from, before its price ("Price book · $120.00").
    private func sourceLabel(_ line: InvoiceLineDraft) -> String {
        switch line.source {
        case .priceBookSelection, .retainedPriceBook: return "Price book"
        case .estimate: return "Estimate"
        default: return "Custom"
        }
    }

    /// Paper 40's totals card: the subtotal, the sales tax the server adds, then the total at 34 Bold.
    private var totalsCard: some View {
        let subtotal = editor.subtotal.map { money($0, currency: invoice.currency) } ?? "\u{2014}"
        let value = editor.total.map { money($0, currency: invoice.currency) } ?? "\u{2014}"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Subtotal").font(Theme.font(15)).foregroundStyle(Theme.subtle)
                Spacer(minLength: 8)
                Text(subtotal).font(Theme.monoFont(15)).foregroundStyle(Theme.subtle)
            }
            ForEach(editor.salesTax) { SalesTaxLockedRow(row: $0, currency: invoice.currency) }
            HStack(alignment: .firstTextBaseline) {
                Text(editor.hasChanges ? "Estimated total" : "Total")
                    .font(Theme.font(16, weight: .semibold)).foregroundStyle(Theme.foreground)
                Spacer(minLength: 8)
                Text(value).font(Theme.font(28, weight: .bold)).monospacedDigit().tracking(-0.36)
                    .foregroundStyle(Theme.foreground)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.top, 4)
            if editor.hasChanges {
                Text("Sales tax is checked when you save.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Paper 40's Details card: who it bills and the job, read only (the server owns both).
    @ViewBuilder private var detailsCard: some View {
        let job = editor.invoice.jobId.flatMap { id in store.jobs.first(where: { $0.id == id }) }
        VStack(alignment: .leading, spacing: 8) {
            PaperSectionLabel(title: "Details", gap: 0)
            VStack(alignment: .leading, spacing: 0) {
                detailRow("Customer", store.customerName(invoice.customerId))
                if let job {
                    detailRow("Job", "\(job.title) \u{00B7} JOB-\(RecordReference.tail(job.id))")
                        .overlay(alignment: .top) { WellDivider(leading: 0) }
                }
            }
            .padding(.horizontal, 16)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(Theme.font(15)).foregroundStyle(Theme.subtle)
            Spacer(minLength: 12)
            Text(value).font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.foreground)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 16)
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
    }

    private func lineBinding(_ id: UUID) -> Binding<InvoiceLineDraft> {
        Binding(
            get: { editor.lines.first { $0.id == id } ?? InvoiceLineDraft(id: id, description: "", quantity: "1", unitPrice: "") },
            set: { value in if let index = editor.lines.firstIndex(where: { $0.id == id }) { editor.lines[index] = value } }
        )
    }

    private func removeLine(_ id: UUID) {
        do {
            try editor.removeLine(id: id)
            if expandedLine == id { expandedLine = nil }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// After the picker closes, the last catalog line it added opens for a price or wording check.
    private func openAddedLine() {
        guard canEdit, canUsePriceBook, !editor.hasUnsupportedLineSources,
              invoice.organizationId == catalogContext.organizationID,
              let id = addedLineSelection?.resolvedLineID(in: editor.lines, context: catalogContext) else { return }
        addedLineSelection = nil
        withAnimation(EstimateLineGroupsEditor.spring) { expandedLine = id }
    }

    /// Why the commits are off, in words under them (design.thorbis.com "Disabled needs a reason").
    private var commitBlockedReason: String? {
        guard !busy else { return nil }
        if !canEdit { return "Your role can't change this invoice." }
        if editor.hasUnsupportedLineSources { return "Update the app to change this invoice." }
        if !canIssue && !editor.hasChanges { return "No changes to save yet." }
        return nil
    }

    private var invoiceCommitActions: some View {
        VStack(alignment: .leading, spacing: 6) {
            invoiceCommitButtons
            if let reason = commitBlockedReason {
                Text(reason).font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .paperActionBarGround(top: commitBlockedReason == nil ? PaperActionBarMetrics.top : PaperActionBarMetrics.topUnderHint)
    }

    private var invoiceCommitButtons: some View {
        let accessible = dynamicTypeSize.isAccessibilitySize
        let layout = accessible ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 8))
        let issueTitle: String = {
            if let total = editor.total { return "Save & issue · \(money(total, currency: invoice.currency))" }
            return "Issue invoice"
        }()
        return layout {
            if canIssue {
                Button { Task { await submit(issuing: false) } } label: {
                    // Paper 40: Save draft is the quiet pill beside the commit.
                    Text(saveTitle)
                    .paperButton(.commit, tone: .quiet, fills: accessible)
                }
                    .buttonStyle(PressStyle())
                    .disabled(busy || !canEdit || !editor.hasChanges || editor.hasUnsupportedLineSources)
                PrimaryButton(title: editor.hasChanges ? issueTitle : "Issue invoice", busy: busy) { confirmIssue = true }
                    .disabled(busy || !canEdit || editor.hasUnsupportedLineSources)
            } else {
                PrimaryButton(title: saveTitle, busy: busy) { Task { await submit(issuing: false) } }
                    .disabled(busy || !canEdit || !editor.hasChanges || editor.hasUnsupportedLineSources)
            }
        }
    }

    private var priceBookOverrideReasonField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Reason for Price Book change")
                .font(Theme.font(12, weight: .medium)).foregroundStyle(Theme.muted)
            TextField("Describe the approved change", text: $editor.priceBookOverrideReason, prompt: .placeholder("Describe the approved change"), axis: .vertical)
                .lineLimit(2...4)
                .font(Theme.font(14))
                .padding(12)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).stroke(Theme.border, lineWidth: 1))
                .disabled(busy || !canEdit || editor.hasUnsupportedLineSources)
                .accessibilityLabel("Reason for Price Book change")
        }
    }

    private func committedLine(_ line: Binding<InvoiceLineDraft>) -> Binding<InvoiceLineDraft> {
        Binding(
            get: { line.wrappedValue },
            set: { proposed in
                guard editor.isEditable else { return }
                var next = proposed
                let quantityText = proposed.quantity.trimmingCharacters(in: .whitespacesAndNewlines)
                if let quantity = Int(quantityText), (1...100_000).contains(quantity), String(quantity) == quantityText {
                    try? editor.setQuantity(proposed.id, quantity)
                    if let stored = editor.lines.first(where: { $0.id == proposed.id })?.quantity {
                        next.quantity = stored
                    }
                }
                line.wrappedValue = next
            }
        )
    }

    /// One more of a price book item; returns why it couldn't be added, or nil.
    private func addCatalogItem(_ item: PriceBookListItem) -> String? {
        guard !busy, canEdit, !editor.hasUnsupportedLineSources, canUsePriceBook,
              invoice.organizationId == catalogContext.organizationID,
              catalog.context == catalogContext else { return "This invoice can't take price book items right now." }
        do {
            let before = editor.lines.map(\.id)
            try editor.addPriceBookItem(item)
            if let added = editor.lines.first(where: { !before.contains($0.id) }) ?? editor.lines.last {
                addedLineSelection = InvoiceCatalogLineSelection(lineID: added.id, context: catalogContext)
            }
            error = nil
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func addCustomLine(_ text: String) {
        guard !busy, canEdit, !editor.hasUnsupportedLineSources else { return }
        let before = editor.lines.count
        editor.addManualLine()
        guard editor.lines.count > before, let index = editor.lines.indices.last else {
            error = InvoiceLineEditorError.tooManyLines.localizedDescription
            return
        }
        editor.lines[index].description = text
        let id = editor.lines[index].id
        addedLineSelection = nil
        expandedLine = id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            focus = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .description(id) : .price(id)
        }
    }

    /// Copies a price book item as a `.manual` custom line on an issued invoice revision so the
    /// server never returns 409 invoice_revision_price_book_attachment_unsupported.
    private func copyCatalogItemAsManual(_ item: PriceBookListItem) -> String? {
        guard !busy, canEdit, !editor.hasUnsupportedLineSources, canBrowsePriceBook,
              invoice.organizationId == catalogContext.organizationID,
              catalog.context == catalogContext else { return "This invoice can't add items right now." }
        guard editor.lines.count < 500 else { return InvoiceLineEditorError.tooManyLines.localizedDescription }
        editor.lines.append(InvoiceLineDraft(
            description: item.description,
            quantity: "1",
            unitPrice: InvoiceLineEditorState.priceText(item.sellPrice.amount),
            unitLabel: item.unit,
            source: .manual
        ))
        error = nil
        return nil
    }

    private func refreshCatalog(force: Bool = false) async {
        guard canBrowsePriceBook else { return }
        let expected = catalogContext
        await catalog.refresh(api: api, organizationID: expected.organizationID,
                              sessionGeneration: expected.sessionGeneration, authority: expected.authority, force: force)
    }

    /// Concise heading with invoice ref, customer, and job in the subtitle (no decorative pills or redundant Details card).
    private var invoiceEditorHeading: some View {
        let customer = store.customerName(invoice.customerId)
        let job = editor.invoice.jobId.flatMap { id in store.jobs.first(where: { $0.id == id }) }
        let source: String? = invoice.sourceEstimateId.map { "From EST-\(RecordReference.tail($0))" }
        let pieces: [String?] = [
            "INV-\(RecordReference.tail(invoice.id))",
            source,
            customer,
            job.map { "JOB-\(RecordReference.tail($0.id))" }
        ]
        return PaperPageTitle(title: "Edit invoice",
                              subtitle: pieces.compactMap { $0 }.joined(separator: " \u{00B7} "),
                              columnInset: PaperCardMetrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Paper 40's pill names the customer "Danielle M.": the first name and the last initial.
    private func shortCustomer(_ name: String) -> String {
        let words = name.split(separator: " ")
        guard words.count > 1, let last = words.last?.first else { return name }
        return "\(words[0]) \(last)."
    }

    /// Paper 40's top row: the 44 back circle on the card tone, and "…" for what Paper keeps off the
    /// page (scan or paste a parts list, discard). Back asks before dropping edits, as Cancel did.
    private var editorTopBar: some View {
        PaperPageSheetBar {
            PaperCircleButton(symbol: "xmark", label: "Cancel", size: 44, fill: Theme.card) {
                if editor.hasChanges { confirmDiscard = true } else { dismiss() }
            }
            .disabled(busy)
        } trailing: {
            if !moreItems.isEmpty {
                ThorbisMenu(items: moreItems, title: "Edit invoice", accessibilityLabel: "More") {
                    PaperCircleLabel(symbol: "ellipsis", size: 44, fill: Theme.card)
                }
                .disabled(busy)
                .accessibilityIdentifier("invoice-more")
            }
        }
        .background(Theme.canvas)
    }

    private var moreItems: [ThorbisMenuItem] {
        var items: [ThorbisMenuItem] = []
        if canUsePriceBook, !linesDisabled, editor.lines.count < 500 {
            items.append(ThorbisMenuItem("Scan materials", icon: "barcode.viewfinder") { materialsMode = .scan; showMaterials = true })
            items.append(ThorbisMenuItem("Paste a parts list", icon: "doc.on.clipboard") { materialsMode = .paste; showMaterials = true })
        }
        if editor.hasChanges {
            items.append(ThorbisMenuItem("Discard changes", icon: "trash", role: .destructive) { confirmDiscard = true })
        }
        return items
    }

    private func headingPill(symbol: String?, text: String) -> some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
            Text(text).font(Theme.font(14, weight: .medium)).monospacedDigit().foregroundStyle(Theme.subtle)
        }
        .factChip()
        .accessibilityElement(children: .combine)
    }

    private var issueMessage: String {
        guard let total = editor.total else { return "Check each line before issuing this invoice." }
        let amount = money(total, currency: invoice.currency)
        return editor.hasChanges
            ? "The estimated total is \(amount). If the saved total changes, you’ll review it before issuing."
            : "Issue this invoice for \(amount)?"
    }

    private func submit(issuing: Bool, accepting review: InvoiceTotalReview? = nil) async {
        guard !busy, totalReview == nil else { return }
        guard canEdit, !issuing || canIssue else {
            error = issuing ? "You no longer have permission to issue this invoice."
                            : "You no longer have permission to edit this invoice."
            return
        }
        guard issuing || editor.hasChanges else { return }
        let generation = session.generation
        let authority = session.authorityRevision
        busy = true
        error = nil
        staleRevision = false
        defer { busy = false }
        do {
            if review == nil { commitPrices() }
            let decision = try await editor.submit(issuing: issuing, api: api, accepting: review, mayIssue: {
                canEdit && canIssue && session.generation == generation && session.authorityRevision == authority
            }) { saved in
                addedLineSelection = nil
                expandedLine = nil
                editor = saved
                onSaved(saved.invoice)
            }
            if let decision { totalReview = decision } else { dismiss() }
        } catch is CancellationError {
        } catch {
            // A named refusal reads in plain words; one the latest invoice would not fix keeps
            // the edits without offering a reload. Every other conflict is handled as before.
            self.error = InvoiceRevisionWords.lineEditMessage(error)
            staleRevision = (error as? Problem)?.status == 409 && !InvoiceRevisionWords.lineEditKeepsEdits(error)
        }
    }

    /// Canonicalize a finished price at save time. Live keystrokes keep the raw text.
    private func commitPrices() {
        for line in editor.lines {
            guard let cents = InvoiceLineEditorState.priceCents(line.unitPrice) else { continue }
            try? editor.setUnitPrice(line.id, cents: cents)
        }
    }

    private func moveLine(_ id: UUID, offset: Int) {
        guard let index = editor.lines.firstIndex(where: { $0.id == id }) else { return }
        editor.moveLine(id: id, to: index + offset)
    }

    private func reloadLatest() async {
        busy = true
        defer { busy = false }
        do {
            let current = try await api.liveFieldInvoice(invoice.id)
            addedLineSelection = nil
            editor = InvoiceLineEditorState(invoice: current, revisable: editor.revisable)
            staleRevision = false
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

}

/// A catalogue quick editor never resolves by description, source item, or array position.
struct InvoiceCatalogLineSelection: Equatable {
    let lineID: UUID
    let context: PriceBookCatalogContext

    func resolvedLineID(in lines: [InvoiceLineDraft], context current: PriceBookCatalogContext) -> UUID? {
        guard context.preservesInvoicePickerState(comparedTo: current), current.organizationID?.isEmpty == false,
              lines.filter({ $0.id == lineID }).count == 1 else { return nil }
        return lineID
    }
}

private extension PriceBookCatalogContext {
    /// Local revalidation revisions retire requests but do not change a verified invoice draft's identity.
    func preservesInvoicePickerState(comparedTo other: PriceBookCatalogContext) -> Bool {
        guard organizationID == other.organizationID, sessionGeneration == other.sessionGeneration else { return false }
        switch (authority, other.authority) {
        case (nil, nil): return true
        case let (old?, new?):
            return old.actorID == new.actorID && old.policyVersion == new.policyVersion && old.generation == new.generation
        default: return false
        }
    }
}
