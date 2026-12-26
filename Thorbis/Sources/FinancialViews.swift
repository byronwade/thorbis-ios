import SwiftUI

// Owner 2026-11-21: decluttered estimate and invoice pages. Both use the shared `RecordHeader`
// (number and status badge, what the work is, one muted line) and the `RelatedRow` under it
// (customer, job, estimate) in place of Paper 35C's and 40C's separate headers, where the estimate
// led with its name and the invoice with the customer. Both lists filter with one chip row
// (`RecordFilterChips`) in place of the segmented control, and draw `RecordListRow`.
import UIKit

struct EstimatesView: View {
    /// Opened from the scorecard: only the estimates behind Close rate (TG-19), until cleared.
    var filter: RecordFilter? = nil
    @EnvironmentObject var api: APIClient
    @EnvironmentObject var session: SessionController
    @EnvironmentObject var store: Store
    @State private var showAll = false
    @State private var missing = 0
    @State private var records: [EstimateRecord] = []
    @State private var loading = true
    @State private var error: String?
    @State private var search = ""
    /// Open, Approved or Declined (Paper 20E).
    @State private var tab = "Open"
    @State private var showCreate = false
    /// iPad's toolbar already carries the one create +; the list doesn't add a second.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.waitingRecords) private var waiting
    /// Title, customer or reference, so "EST-004F2A" or a customer's name finds it too.
    private var visible: [EstimateRecord] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return records }
        return records.filter { record in
            [record.title, store.customerName(record.customerId), "EST-\(RecordReference.tail(record.id))"]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    /// Which tab an estimate sits under (Paper 20E): approved and declined have their own; drafts,
    /// sent and viewed ones are all still open.
    private static func bucket(_ status: String) -> String {
        switch status {
        case "approved": "Approved"
        case "declined": "Declined"
        default: "Open"
        }
    }

    /// The tab's estimates: the ones out with customers first, then drafts, otherwise as listed.
    /// Opened from the scorecard, the filter owns the list and every status shows.
    private var shown: [EstimateRecord] {
        let rows = activeFilter == nil ? visible.filter { Self.bucket($0.status) == tab } : visible
        return rows.enumerated()
            .sorted { ($0.element.status == "draft" ? 1 : 0, $0.offset) < ($1.element.status == "draft" ? 1 : 0, $1.offset) }
            .map(\.element)
    }

    /// "Open · 4", "Approved", "Declined": only the open tab carries its count, as in Paper.
    private var tabBinding: Binding<String> {
        Binding(get: { tabLabel(tab) }, set: { label in tab = ["Open", "Approved", "Declined"].first { tabLabel($0) == label } ?? "Open" })
    }
    private func tabLabel(_ key: String) -> String {
        guard key == "Open" else { return key }
        let open = records.filter { Self.bucket($0.status) == "Open" }.count
        return open == 0 ? "Open" : "Open \u{00B7} \(open)"
    }

    /// Paper 20E: the 34 Bold title with what's open and waiting, a search field, Open / Approved /
    /// Declined, then the tab's estimates on one card. Each row: the customer and the amount, the
    /// reference and the work, then the status chip and when it last moved.
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PaperHeader(title: "Estimates", subtitle: records.isEmpty && loading ? "Loading…" : estimatesSummary(records))
                    .environment(\.paperMenuButton, false)
                if let error { ErrorBanner(message: error) { await load() } }
                if let active = activeFilter { RecordFilterBar(filter: active, missing: missing) { showAll = true } }
                DocumentSearchField(text: $search, label: "Search estimates")
                if activeFilter == nil && !records.isEmpty {
                    RecordFilterChips(chips: ["Open", "Approved", "Declined"].map { .init(id: tabLabel($0), title: tabLabel($0)) },
                                      selection: tabBinding, hint: "Filters the estimates", inset: PaperCardMetrics.margin)
                        .padding(.top, 12)
                }
                if loading && records.isEmpty { ListRoomSkeleton(count: 5, threeLines: false) }
                let rows = shown
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, record in
                    PaperSplitDestinationLink(id: record.id, value: PaperRoute.estimate(record.id)) {
                        EstimateDetailView(id: record.id).thorbisBackButton()
                    } label: {
                        // The shared list row: who, one muted line (the number, the work, where it
                        // stands), the amount. The status chip and third line were Paper 20E's.
                        RecordListRow(title: store.customerName(record.customerId),
                                      detail: estimateLine(record),
                                      trailing: paperLinesTotal(record.lines).map { .amount(money($0, currency: record.lines.first?.unitPrice.currency ?? "USD")) } ?? .none,
                                      quiet: record.status == "declined")
                            .overlay(alignment: .top) { if index > 0 { WellDivider(leading: 16) } }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel([store.customerName(record.customerId), estimateLine(record),
                                                 paperLinesTotal(record.lines).map { money($0, currency: record.lines.first?.unitPrice.currency ?? "USD") }]
                                .compactMap { $0 }.joined(separator: ", "))
                    }
                    .buttonStyle(RowPressStyle())
                    .documentCardSlot(first: index == 0, last: index == rows.count - 1)
                }
                if !records.isEmpty && visible.isEmpty {
                    ListRoomEmpty(symbol: "magnifyingglass", title: "No estimates match \u{201C}\(search.trimmingCharacters(in: .whitespaces))\u{201D}",
                                  message: "Try a customer's name, the work, or an EST number.")
                } else if !records.isEmpty && rows.isEmpty {
                    ListRoomEmpty(glyph: .document, title: tab == "Open" ? "No open estimates" : "No \(tab.lowercased()) estimates",
                                  message: tab == "Open" ? "Drafts and estimates out with customers show here." : nil)
                }
                if !loading && records.isEmpty && error == nil {
                    let canCreate = session.can("estimate.create", feature: "estimates")
                    ListRoomEmpty(glyph: .document, title: "No estimates",
                                  message: canCreate ? "Price the work before you start." : "Estimates your shop sends show up here.",
                                  actionTitle: canCreate ? "Create an estimate" : nil, action: { showCreate = true })
                }
            }
            .environment(\.paperRowInset, ListRoom.gutter)
            .padding(.bottom, 24)
        }
        .background(Theme.canvas)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: showAll) { await load() }
        .liveRefreshable(liveInterests) { await load() }
        // One made without signal shows at once, and becomes the server's own when it is sent.
        .onChange(of: waiting.estimates.map(\.id)) { _, _ in Task { await load() } }
        .toolbar {
            // The same quiet + circle as the Jobs and Customers headers, not the stock glass button.
            if session.can("estimate.create", feature: "estimates"), sizeClass != .regular {
                ThorbisToolbarItem(placement: .topBarTrailing) {
                    Button { showCreate = true } label: { CreamCircleLabel(symbol: "plus", ink: true) }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel("New estimate")
                }
            }
        }
        .sheet(isPresented: $showCreate, onDismiss: { Task { await load() } }) { SheetSurface { NewEstimateView() } }
    }
    private var activeFilter: RecordFilter? { showAll ? nil : filter }

    /// "EST-002218 · Sent last week · AC repair": the row's one muted line.
    private func estimateLine(_ record: EstimateRecord) -> String {
        // Where it stands comes before the work, so a long title is what gets cut.
        ["EST-\(RecordReference.tail(record.id))", waiting.mark(for: record.id) ?? estimateNote(record) ?? DocumentStatus(estimateStatus: record.status).word,
         record.title.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    /// When the estimate last moved: "Not sent · edited yesterday", "Sent 3 days ago".
    private func estimateNote(_ record: EstimateRecord) -> String? {
        func when(_ raw: String?) -> String? {
            JobFiltering.date(raw).map { $0.formatted(.relative(presentation: .named)) }
        }
        switch record.status {
        case "draft": return when(record.updatedAt).map { "Not sent \u{00B7} edited \($0)" } ?? "Not sent"
        case "approved": return when(record.approvedAt).map { "Approved \($0)" }
        case "declined": return when(record.declinedAt).map { "Declined \($0)" }
        default: return when(record.sentAt).map { "Sent \($0)" }
        }
    }

    private var liveInterests: [LiveInterest] {
        activeFilter?.ids.map { LiveInterest.one(.estimate, $0) } ?? [.any(.estimate)]
    }

    private func load() async {
        let quiet = LiveRefresh.quiet
        if quiet { await LiveRefresh.settled { loading } }
        guard !Task.isCancelled else { return }
        if !quiet { loading = true }
        defer { if !quiet { loading = false } }
        if let active = activeFilter {
            let result = await FilteredRecords.load(active.ids, fetch: { id in
                let estimate = try await api.fieldEstimate(id)
                JobDetailCache.save(estimate: estimate)
                return estimate
            }, cached: { JobDetailCache.estimate($0) })
            // "Show all" while this was loading: the unfiltered list owns the screen now.
            guard !Task.isCancelled, activeFilter == active, !quiet || result.missing <= missing else { return }
            records = result.records
            missing = result.missing
            error = nil
            return
        }
        do {
            let changed = await LiveRefresh.updated(records) { try await api.fieldEstimate($0) }
            let loaded: [EstimateRecord]
            if let changed { loaded = changed } else { loaded = try await api.fieldEstimates() }
            guard !Task.isCancelled, activeFilter == nil else { return }
            records = loaded
            error = nil
        } catch is CancellationError {} catch {
            // Without signal and without a saved list, the ones made on this phone still show.
            guard !Task.isCancelled, activeFilter == nil else { return }
            if records.isEmpty, error.isConnectivityFailure { records = waiting.estimates.reversed() }
            if !quiet { self.error = error.localizedDescription }
        }
    }
}

struct EstimateDetailView: View {
    let id: String
    /// The job it was opened from; in-person approval stores the signature with that job.
    var jobID: String? = nil
    /// Opened from the job's next step: hand it to the customer as soon as it loads (TF-05), and
    /// go back to the job once they approve, where the invoice is the next step (TF-06).
    var presentsOnOpen = false
    @EnvironmentObject var api: APIClient
    @EnvironmentObject var session: SessionController
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var autoPresented = false
    @State private var record: EstimateRecord?
    /// The copy this phone last read, on screen until the live one lands. Looked at, never acted on.
    @State private var savedCopy: EstimateRecord?
    /// A stale-draft refusal removes the old lines from all actions until a live read succeeds.
    @State private var staleDraft: EstimateRecord?
    @State private var error: String?
    /// The error on screen is about reading the estimate, so a read that works takes it down.
    @State private var readFailed = false
    @State private var busy = false
    /// "Show customer" in flight; leaving the estimate cancels its job lookup.
    @State private var presentTask: Task<Void, Never>?
    @State private var confirm = false
    @State private var succeeded = 0
    @State private var showRevisionEditor = false
    @State private var action = ""
    @EnvironmentObject private var customerView: JobEstimateHandoffPresenter
    @EnvironmentObject private var legacyHandoff: LegacyCustomerPresenter
    @StateObject private var customerWindowAnchor = CustomerWindowAnchor()
    @State private var memberPricing: MemberPricing?
    @State private var showPDF = false
    /// "Email to customer" result: who it went to, shown under the header.
    @State private var emailedTo: String?
    @State private var emailing = false
    @State private var emailKey = DocumentEmailKey()
    @State private var openCustomer: Customer?
    /// Whether the header has scrolled under the bar (the title joins the bar).
    @State private var headerCollapsed = false
    @State private var showRevisions = false
    /// Who approved it from the emailed link, and which option they chose.
    @State private var accepted: JobEstimateAccepted?
    /// The jobs and invoices made from this estimate, for people who may open them.
    @State private var madeJobs: [RelatedRecord] = []
    @State private var madeInvoices: [RelatedRecord] = []
    @State private var openedRoute: PaperRoute?
    @EnvironmentObject private var outbox: FieldOutbox
    @Environment(\.waitingRecords) private var waiting
    @Environment(\.noSignal) private var noSignal
    /// Made on this phone and not in Thorbis yet: it can be read and sent, and nothing else can happen to it.
    private var isWaitingHere: Bool { waiting.holds(id) }
    /// A send made now waits on this phone.
    private var sendWaits: Bool { noSignal || isWaitingHere }
    /// Paper 35C: the reference and status pill, the customer at 28 Bold, what it's for and its total;
    /// then (16 from the edges) the progress card, the lines on one card, Edit, and the activity.
    private var scrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OfflineBanner()
                if isWaitingHere {
                    VStack(alignment: .leading, spacing: 4) {
                        NotSentYetLabel(id: id)
                        Text(waiting.isGoing(id) ? "It goes to your customer once it is saved in Thorbis."
                             : "Once it is saved in Thorbis you can edit it or show it to your customer.")
                            .font(Theme.font(13)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, PaperCardMetrics.margin).padding(.vertical, 4)
                } else {
                    SavedCopyNote(savedAt: api.savedCopyDate("/v1/estimates/\(id)"))
                    if waiting.note(for: id) != nil {
                        NotSentYetLabel(id: id).padding(.horizontal, PaperCardMetrics.margin).padding(.vertical, 4)
                    }
                }
                if record == nil, savedCopy != nil, error == nil { CheckingForChangesNote() }
                if let error {
                    ErrorBanner(message: error, retry: record == nil ? { await load() } : nil)
                        .padding(.top, 8)
                }
                if let emailedTo, error == nil {
                    Label("Emailed to \(emailedTo). They can review and approve it from the link.", systemImage: "envelope")
                        .font(Theme.font(15)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 8)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if let record = record ?? savedCopy {
                    let isLive = self.record != nil
                    let currency = record.lines.first?.unitPrice.currency ?? record.options?.first?.currency ?? "USD"
                    estimateHeader(record, currency: currency)
                    VStack(alignment: .leading, spacing: 12) {
                        estimateTimeline(record)
                        if let request = record.changeRequest {
                            changeRequestCard(request, canRevise: isLive && canEdit(record) && !noSignal)
                        }
                        if let signature = record.approvalSignature {
                            SignatureBadge(label: "Approved by", signature: signature)
                        } else if let accepted, accepted.matches(record), let signer = accepted.signerName {
                            acceptedNote(accepted, signer: signer, record: record)
                        }
                        if isLive, let jobID { EstimateAddToInvoiceCard(estimate: record, jobID: jobID) }
                        // The estimate's own lines. With options they are listed apart and honestly labelled;
                        // the customer approves an option's lines, not these.
                        let options = record.options ?? []
                        if !record.lines.isEmpty || options.isEmpty {
                            LinesCard(label: options.isEmpty ? nil : "Estimate line items",
                                      lines: record.lines, totalLabel: "Total",
                                      total: paperLinesTotal(record.lines), currency: currency,
                                      memberLine: memberLine(record.lines, currency: currency))
                        }
                        ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                            LinesCard(label: optionLabel(index, option: option, record: record), note: option.description,
                                      lines: option.lines, totalLabel: "Option total",
                                      total: option.totalAmount, currency: option.currency,
                                      memberLine: memberLine(option.lines, currency: option.currency))
                        }
                        // A change request brings its own Revise, right under what the customer asked for.
                        if isLive, !isWaitingHere, canEdit(record), record.changeRequest == nil {
                            Button { showRevisionEditor = true } label: {
                                Text("Edit").paperButton(.secondary, tone: .quiet, fills: true)
                            }
                            .buttonStyle(PressStyle())
                            .disabled(noSignal)
                            .accessibilityLabel(record.status == "draft" ? "Edit lines" : "Revise estimate")
                        }
                        if isLive, !isWaitingHere, canEdit(record) { NeedsSignalNote(words: "Editing an estimate needs a connection.") }
                        if !isWaitingHere { RecordActivitySection(recordType: "estimate", recordID: record.id) }
                    }
                    .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 16)
                } else if error == nil {
                    SkeletonPanel(count: 5).paperCardMargin().padding(.top, 12)
                }
            }
            .padding(.bottom, 28)
        }
        #if DEBUG
        .modifier(PaperPreviewScrollAnchor())
        #endif
    }

    /// Edit while it's a draft, revise once it's been sent or declined.
    private func canEdit(_ record: EstimateRecord) -> Bool {
        guard session.can("estimate.create", feature: "estimates") else { return false }
        return record.status == "draft" || record.status == "sent" || record.status == "declined"
    }

    /// What the customer asked to change and when, in their own words, with Revise as the way to answer it.
    private func changeRequestCard(_ request: EstimateChangeRequest, canRevise: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Customer asked for changes")
                        .font(Theme.font(15, weight: .semibold)).foregroundStyle(Theme.foreground)
                    Text(["Revision \(request.revisionNumber)", JobFiltering.date(request.requestedAt)?.stampLabel()]
                        .compactMap { $0 }.joined(separator: " \u{00B7} "))
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    Text(request.words ?? "They didn\u{2019}t say what to change. Ask them before you revise it.")
                        .font(Theme.font(15)).foregroundStyle(request.words == nil ? Theme.muted : Theme.foreground)
                        .padding(.top, 4)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(Theme.warning)
            }
            .accessibilityElement(children: .combine)
            if canRevise {
                Button { showRevisionEditor = true } label: {
                    Text("Revise").paperButton(.secondary, tone: .quiet, fills: true)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Revise estimate")
                .accessibilityIdentifier("estimate-change-request-revise")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelBackground(cornerRadius: Theme.cardRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("estimate-change-request")
    }

    /// "Option 2 · Heat pump", and "· Approved" on the one the customer chose, so it is plain which
    /// one to install.
    private func optionLabel(_ index: Int, option: FieldEstimateOption, record: EstimateRecord) -> String {
        let name = "Option \(index + 1) · \(option.title)"
        guard let accepted, accepted.matches(record), accepted.optionId == option.id else { return name }
        return name + " · Approved"
    }

    /// Who approved it from the emailed link, when, and the option they chose.
    private func acceptedNote(_ accepted: JobEstimateAccepted, signer: String, record: EstimateRecord) -> some View {
        let when = JobFiltering.date(accepted.acceptedAt).map { " · " + $0.stampLabel() } ?? ""
        let index = (record.options ?? []).firstIndex { $0.id == accepted.optionId }
        let title = accepted.optionTitle ?? index.flatMap { record.options?[$0].title }
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Approved by \(signer)\(when)")
                if let index, let title { Text("Chose option \(index + 1) · \(title)") }
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "signature")
        }
        .font(Theme.font(13, weight: .medium))
        .foregroundStyle(Theme.success)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelBackground(cornerRadius: Theme.cardRadius)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("estimate-accepted")
    }

    /// The shared record header: "EST-004F2A  [Sent]", what the estimate is for, then its price.
    /// Who it is for and the job it belongs to are the related row's pills.
    @ViewBuilder private func estimateHeader(_ record: EstimateRecord, currency: String) -> some View {
        let status = DocumentStatus(estimateStatus: record.status)
        let name = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        RecordHeader(reference: "EST-\(RecordReference.tail(record.id))",
                     title: name.isEmpty ? "Estimate" : name, titleIdentifier: "document-title",
                     subtitle: estimateFigure(record, currency: currency)) {
            RecordStatusBadge(word: status.word, tone: status.tone)
                .accessibilityLabel("Status, \(status.word)")
                .accessibilityIdentifier("estimate-chip-status")
        }
        .reportsRecordHeaderCollapse($headerCollapsed)
        RelatedRow(links: estimateRelated(record)).padding(.top, 8)
    }

    /// Customer, then the job: the same pills, in the same order, as the job and the invoice.
    private func estimateRelated(_ record: EstimateRecord) -> [RelatedLink] {
        var links: [RelatedLink] = []
        let customerName = store.customerName(record.customerId)
        if session.can("customer.view", feature: "core_crm"), let customer = store.customers.first(where: { $0.id == record.customerId }) {
            links.append(RelatedLink(id: "estimate-customer", title: customer.name, hint: "Opens the customer") { openCustomer = customer })
        } else if customerName != "Customer" {
            links.append(RelatedLink(id: "estimate-customer-name", title: customerName, hint: "") {})
        }
        // Handed over straight from the job's next step, Back is the job: no pill for it.
        if session.can("job.view", feature: "jobs"), !presentsOnOpen,
           let jobID, let job = store.jobs.first(where: { $0.id == jobID }) {
            links.append(RelatedLink(id: "estimate-job", title: "JOB-\(RecordReference.tail(job.id))", detail: job.title, hint: "Opens the job") {
                // An estimate knows its job only when it was opened from it: the job is one step back.
                dismiss()
            })
        }
        // Opened from the list: the jobs it became, then its invoices, as on the web.
        if session.can("job.view", feature: "jobs"), !presentsOnOpen {
            for job in madeJobs where job.id != jobID {
                let title = store.jobs.first(where: { $0.id == job.id })?.title ?? job.label
                links.append(RelatedLink(id: "estimate-job-\(job.id)", title: "JOB-\(RecordReference.tail(job.id))", detail: title, hint: "Opens the job") {
                    openedRoute = .job(job.id)
                })
            }
        }
        if session.can("invoice.view", feature: "invoicing"), !presentsOnOpen {
            for invoice in madeInvoices {
                links.append(RelatedLink(id: "estimate-invoice-\(invoice.id)", title: "INV-\(RecordReference.tail(invoice.id))", hint: "Opens the invoice") {
                    openedRoute = .invoice(invoice.id)
                })
            }
        }
        return links
    }

    /// "$340.00", or with options "3 options from $1,200.00"; nil when the lines can't be totalled.
    private func estimateFigure(_ record: EstimateRecord, currency: String) -> String? {
        let options = record.options ?? []
        if options.isEmpty { return paperLinesTotal(record.lines).map { money($0, currency: currency) } }
        guard let lowest = options.map({ $0.totalAmount }).min() else { return nil }
        // One option is the price itself: "1 option · $2,250.00", never "1 options from".
        if options.count == 1 { return "1 option \u{00B7} \(money(lowest, currency: currency))" }
        return "\(options.count) options from \(money(lowest, currency: currency))"
    }

    /// One step of Paper 35C's progress card: Created, Sent, then Approved (or Declined).
    struct TimelineStep {
        let label: String
        let date: Date?
    }

    private func timelineSteps(_ record: EstimateRecord) -> [TimelineStep] {
        let declined = record.status == "declined"
        return [
            TimelineStep(label: "Created", date: JobFiltering.date(record.createdAt)),
            TimelineStep(label: "Sent", date: JobFiltering.date(record.sentAt)),
            TimelineStep(label: declined ? "Declined" : "Approved",
                         date: JobFiltering.date(declined ? record.declinedAt : record.approvedAt)),
        ]
    }

    /// Paper 35C: dots joined by a line; done steps green, the current one a larger brand dot, the
    /// rest hollow with "Not yet". Only the dates the record carries; nothing is guessed.
    @ViewBuilder private func estimateTimeline(_ record: EstimateRecord) -> some View {
        let steps = timelineSteps(record)
        let finished = record.status == "approved" || record.status == "declined"
        let current = steps.lastIndex(where: { $0.date != nil }) ?? 0
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                timelineColumn(step, index: index, count: steps.count, current: current,
                               finished: finished, declined: record.status == "declined")
            }
        }
        .padding(.vertical, 14).padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func timelineColumn(_ step: TimelineStep, index: Int, count: Int, current: Int,
                                             finished: Bool, declined: Bool) -> some View {
        let reached = index <= current
        let isCurrent = index == current && !finished
        let mark: Color = declined && index == count - 1 ? Theme.statusAttention : Theme.statusDone
        let pending = Theme.borderStrong
        let leftLine: Color = index == 0 ? .clear : (reached ? Theme.statusDone : pending)
        let rightLine: Color = index == count - 1 ? .clear : (index + 1 <= current ? Theme.statusDone : pending)
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Rectangle().fill(leftLine).frame(height: 2)
                if isCurrent {
                    Circle().fill(Theme.brand).frame(width: 18, height: 18)
                } else if reached {
                    Circle().fill(mark).frame(width: 12, height: 12)
                } else {
                    Circle().strokeBorder(pending, lineWidth: 2).frame(width: 12, height: 12)
                }
                Rectangle().fill(rightLine).frame(height: 2)
            }
            .frame(height: 18)
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                Text(step.label).font(Theme.font(13, weight: .semibold))
                    .foregroundStyle(isCurrent || reached ? Theme.foreground : Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(step.date.map { documentWeekday($0) } ?? "Not yet")
                    .font(Theme.font(12)).foregroundStyle(step.date == nil ? Theme.subtleForeground : Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Paper 35C's lines card: each line's name and amount (15), a hairline between, then the total
    /// in 16 Bold over a stronger rule. Invoices use the same card. A label above it only when there
    /// is more than one card (an estimate's options). Sales tax sits between the items and the total.
    struct LinesCard: View {
        var label: String? = nil
        var note: String = ""
        let lines: [FieldLine]
        let totalLabel: String
        let total: Int?
        let currency: String
        var extraRows: [(String, String)] = []
        var memberLine: String? = nil
        @Environment(\.dynamicTypeSize) private var typeSize

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                // Owner 2026-11-21: no line count beside the label; the lines are right there to see.
                if let label { SectionHeader(title: label) }
                VStack(alignment: .leading, spacing: 0) {
                    if !note.isEmpty {
                        Text(note).font(Theme.font(14)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                    }
                    ForEach(Array(lines.charges.enumerated()), id: \.element.id) { index, line in
                        lineRow(line)
                            .overlay(alignment: .top) { if index > 0 || !note.isEmpty { WellDivider(leading: 0) } }
                    }
                    if !lines.salesTaxLines.isEmpty, let subtotal = paperLinesTotal(lines.charges) {
                        totalRow("Subtotal", money(subtotal, currency: currency), strong: false)
                            .overlay(alignment: .top) { WellDivider(leading: 0) }
                        ForEach(lines.salesTaxLines) { line in
                            totalRow(line.description, paperLinesTotal([line]).map { money($0, currency: currency) } ?? "\u{2014}", strong: false)
                        }
                    }
                    if lines.isEmpty {
                        Text("No line items yet.").font(Theme.font(15)).foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    if let total, !lines.isEmpty {
                        totalRow(totalLabel, money(total, currency: currency), strong: extraRows.isEmpty)
                            .overlay(alignment: .top) { Rectangle().fill(Theme.borderStrong).frame(height: 1) }
                        ForEach(Array(extraRows.enumerated()), id: \.offset) { index, row in
                            totalRow(row.0, row.1, strong: index == extraRows.count - 1)
                                .overlay(alignment: .top) { WellDivider(leading: 0) }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                if let memberLine {
                    Text(memberLine).font(Theme.font(14)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func lineRow(_ line: FieldLine) -> some View {
            let text = LineText(line.description)
            let unit = money(line.unitPrice.amount, currency: line.unitPrice.currency)
            let amount = paperLinesTotal([line]).map { money($0, currency: line.unitPrice.currency) }
            // At the largest text sizes the amount drops under the name, so a name never breaks mid-word.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            return layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.name).font(Theme.font(15)).foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    if line.quantity != 1 {
                        Text("\(line.quantity) \u{00D7} \(unit)").font(Theme.font(13))
                            .foregroundStyle(Theme.muted)
                    }
                    if let detail = text.detail {
                        Text(detail).font(Theme.font(13)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let amount {
                    Text(amount).font(Theme.font(15)).foregroundStyle(Theme.foreground)
                        .lineLimit(1).fixedSize()
                }
            }
            .padding(.vertical, 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([text.name, text.detail, "quantity \(line.quantity)", "\(unit) each", amount]
                .compactMap { $0 }.joined(separator: ", "))
        }

        private func totalRow(_ label: String, _ value: String, strong: Bool) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).font(Theme.font(strong ? 16 : 15, weight: strong ? .bold : .regular))
                    .foregroundStyle(strong ? Theme.foreground : Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(value).font(Theme.font(strong ? 16 : 15, weight: strong ? .bold : .regular))
                    .foregroundStyle(strong ? Theme.foreground : Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
        }
    }

    /// MF-05: a member's price is the supporting line under a total, never a second total.
    private func memberLine(_ lines: [FieldLine], currency: String) -> String? {
        // Lines the server already saved at the member price are not discounted a second time; when
        // every line is, the total above already is the member price and no hint is shown.
        guard let memberPricing, let memberTotal = memberPricing.memberTotal(of: lines) else { return nil }
        return "Member price \(money(memberTotal, currency: currency)) · \(memberPricing.discountPercent)% off"
    }

    /// Paper 35D's sheet heading: "EST-001039 · Nikolai Petrov".
    private var menuTitle: String {
        guard let record else { return "Estimate" }
        return "EST-\(RecordReference.tail(record.id)) \u{00B7} \(store.customerName(record.customerId))"
    }

    /// Everything that isn't the next step: approve, decline, the PDF and the customer.
    private var menuItems: [ThorbisMenuItem] {
        guard let record, !isWaitingHere else { return [] }
        var items: [ThorbisMenuItem] = []
        // Paper 35C/35D: Edit is the pill under the lines, so the menu keeps the rest.
        if record.status == "draft", jobID != nil, TechJobFlow.canShow(record, can: estimateAbilities),
           session.can("estimate.send", feature: "estimates"), !noSignal, !waiting.isGoing(id) {
            // The commit shows (and so sends) it; sending without showing stays one tap away.
            // Without signal the commit is the send.
            items.append(ThorbisMenuItem("Send estimate", icon: "paperplane") { action = "Send"; confirm = true })
        }
        if record.status == "sent", session.can("estimate.approve", feature: "estimates") {
            items.append(ThorbisMenuItem(jobID != nil && (record.options ?? []).isEmpty ? "Approve without a signature" : "Approve estimate",
                                         icon: "checkmark.circle") { action = "Approve"; confirm = true }.needingSignal(noSignal))
            items.append(ThorbisMenuItem("Decline estimate", icon: "xmark.circle", role: .destructive) { action = "Decline"; confirm = true }.needingSignal(noSignal))
        }
        // An issued revision goes to the customer's inbox with a link to review, choose and sign.
        if record.status != "draft", let revision = record.currentRevisionNumber, revision > 0,
           session.can("estimate.send", feature: "estimates") {
            items.append(ThorbisMenuItem(emailing ? "Emailing…" : "Email to customer", icon: "envelope",
                                         subtitle: "With a link to review and approve", isDisabled: emailing) {
                Task { await emailToCustomer(revision: revision) }
            }.needingSignal(noSignal))
        }
        items.append(ThorbisMenuItem("View PDF", icon: "doc.text") { showPDF = true }.needingSignal(noSignal))
        // Paper 35B: every sent version, newest first. A draft that was never sent has none.
        let sentRevisions = record.currentRevisionNumber ?? 0
        if sentRevisions > 0 {
            items.append(ThorbisMenuItem("Revisions", icon: "clock.arrow.circlepath", detail: "\(sentRevisions)") { showRevisions = true })
        }
        if session.can("customer.view", feature: "core_crm"), let customer = store.customers.first(where: { $0.id == record.customerId }) {
            items.append(ThorbisMenuItem(customer.name, icon: "person", subtitle: "Customer") { openCustomer = customer })
        }
        return items
    }

    var body: some View {
        scrollContent
        .background(Theme.canvas)
        .background(CustomerWindowAnchorView(anchor: customerWindowAnchor))
        .onAppear { customerWindowAnchor.visible = true }
        .onDisappear { customerWindowAnchor.visible = false }
        .foregroundStyle(Theme.foreground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if let record = record ?? savedCopy {
                RecordBarTitle(title: record.title.isEmpty ? "EST-\(RecordReference.tail(record.id))" : record.title, shown: headerCollapsed)
            }
            if record != nil, !isWaitingHere {
                ThorbisToolbarItem(placement: .topBarTrailing) {
                    // Paper 35D: the page's own menu is a bottom sheet under "EST-001039 · Nikolai Petrov".
                    ThorbisMenu(items: menuItems, title: menuTitle, accessibilityLabel: "Edit, approve or open the PDF",
                                presentation: .sheet) {
                        PaperCircleLabel(symbol: "ellipsis", size: 44, fill: Theme.card)
                    }
                }
            }
        }
        .thorbisDestination(isPresented: $showPDF) {
            CommercialDocumentView(path: "/v1/estimates/\(id)/document").toolbar(.visible, for: .navigationBar)
        }
        .thorbisDestination(item: $openCustomer) { CustomerDetailView(customer: $0) }
        .thorbisDestination(item: $openedRoute) { PaperRouteView(route: $0).tabletReadable() }
        .thorbisDestination(isPresented: $showRevisions) {
            if let record {
                EstimateRevisionsView(estimate: record, customerName: store.customerName(record.customerId),
                                      onRevised: { revised in
                                          self.record = revised
                                          error = nil
                                      })
            }
        }
        .safeAreaInset(edge: .bottom) { estimateBar }
        .sensoryFeedback(.success, trigger: succeeded)
        .thorbisConfirm("\(action) this estimate?",
                        message: action == "Send" && sendWaits ? "It is kept on this phone and goes to your customer when you\u{2019}re back online." : nil,
                        isPresented: $confirm,
                        actions: [ThorbisConfirmAction(action, role: action == "Decline" ? .destructive : nil) { Task { await performAction() } }])
        .sheet(isPresented: $showRevisionEditor) { SheetSurface {
            if let record {
                EstimateRevisionEditorView(estimate: record) { revised in
                    self.record = revised
                    error = nil
                }
            }
        } }
        .onAppear {
            guard record == nil, savedCopy == nil else { return }
            savedCopy = SavedDocumentPreview.estimate(JobDetailCache.estimate(id), id: id, organization: session.activeOrganization?.id)
        }
        .task { await loadAndMaybePresent() }
        .onChange(of: isWaitingHere) { _, waits in if !waits { Task { await load() } } }
        .onChange(of: waiting.isGoing(id)) { _, goes in if !goes { Task { await load() } } }
        .refreshable { await SavedCopies.$liveOnly.withValue(true) { await load() } }
        .onLiveChange(liveInterests, paused: working) { await load() }
        .onDisappear { if busy { presentTask?.cancel() } }
    }

    private var liveInterests: [LiveInterest] {
        [.one(.estimate, id)] + madeInvoices.map { LiveInterest.one(.invoice, $0.id) } + madeJobs.map { LiveInterest.one(.job, $0.id) }
    }

    /// Something is being done with this estimate: it stays the one on screen until that is over.
    private var working: Bool {
        busy || confirm || showRevisionEditor || customerView.active != nil || legacyHandoff.active != nil
    }

    private func customerMode(_ record: EstimateRecord, lease: LegacyCustomerHandoffLease) -> some View {
        CustomerModeContainer(onUnlocked: { legacyHandoff.authenticatedExit(for: lease) }, authenticateOwner: customerHandoffAuthenticate) { handBack in
            CustomerEstimatePresentation(estimate: record, jobID: jobID, customerName: store.customerName(record.customerId),
                                         financing: session.can("organization.view", feature: FinancingWords.feature),
                                         currentAuthority: { legacyHandoff.active?.lease === lease && legacyHandoff.active?.isCurrent(api: api, session: session) == true },
                                         onApproved: { if legacyHandoff.active?.lease === lease,
                                                          legacyHandoff.active?.isCurrent(api: api, session: session) == true,
                                                          let updated = $0 { self.record = updated } }, onDone: handBack)
        }
        .environmentObject(api)
    }

    private func customerModeClosed(authority: CustomerHandoffExitAuthority, source: UIWindow) {
        guard let exitRevision = customerView.idleRevision else { return }
        Task {
            guard customerView.isIdleRevision(exitRevision), customerWindowAnchor.isAttached(to: source), authority.isCurrent(api: api, session: session) else { return }
            await load()
            guard customerView.isIdleRevision(exitRevision), customerWindowAnchor.isAttached(to: source), authority.isCurrent(api: api, session: session) else { return }
            // TF-06: approved from the job's next step, the job (and its invoice step) comes back.
            if presentsOnOpen, record?.status == "approved" { dismiss() }
        }
    }
    @ViewBuilder private var estimateBar: some View {
        if waiting.isGoing(id) || (isWaitingHere && waiting.refused.contains(id)) {
            EmptyView()
        } else if sendWaits, let record, record.status == "draft", session.can("estimate.send", feature: "estimates") {
            PaperActionBar(title: "Send estimate", symbol: "paperplane", busy: busy,
                           hint: "It goes to your customer when you\u{2019}re back online. Showing it on this phone needs a connection.") {
                action = "Send"; confirm = true
            }
        } else if isWaitingHere {
            EmptyView()
        } else if let record, record.status == "draft", jobID != nil, TechJobFlow.canShow(record, can: estimateAbilities) {
            // TF-05: on site, showing is sending. The draft is issued as it's handed over, no second step.
            PaperActionBar(title: "Show customer", symbol: "iphone", busy: busy,
                           needsSignal: "Your customer approves the estimate Thorbis has, so this needs a connection.") { Task { await handToCustomer() } }
        } else if let record, record.status == "draft", session.can("estimate.send", feature: "estimates") {
            PaperActionBar(title: "Send estimate", symbol: "paperplane", busy: busy) { action = "Send"; confirm = true }
        } else if let record, record.status == "sent", canShowSent(record) {
            // On site, the next step is the customer's yes: hand them the options to choose and sign.
            // Options (and estimates without a job) are signed through an issued link, which needs estimate.send.
            PaperActionBar(title: "Show customer", symbol: "iphone", busy: busy) { presentTask?.cancel(); presentTask = Task { await presentToCustomer() } }
        }
    }

    private func canShowSent(_ record: EstimateRecord) -> Bool {
        guard session.can("estimate.approve", feature: "estimates") else { return false }
        let singleScopeOnJob = jobID != nil && (record.options ?? []).isEmpty
        return singleScopeOnJob || session.can("estimate.send", feature: "estimates")
    }

    private func loadAndMaybePresent() async {
        await load()
        #if DEBUG
        if PaperPreview.enabled, PaperPreview.screen == "estimate-revisions", record != nil { showRevisions = true }
        #endif
        guard presentsOnOpen, !autoPresented, !isWaitingHere, let record, TechJobFlow.canShow(record, can: estimateAbilities),
              !noSignal || record.status != "draft" else { return }
        autoPresented = true
        await handToCustomer()
    }

    private var estimateAbilities: TechJobAbilities {
        TechJobAbilities(sendEstimate: session.can("estimate.send", feature: "estimates"),
                         approveEstimate: session.can("estimate.approve", feature: "estimates"))
    }

    /// Issues the draft on screen. If someone changed it since, the new lines are shown and nothing is sent.
    private func sendDraft(_ current: EstimateRecord) async throws -> EstimateRecord {
        do {
            return try await api.sendFieldEstimate(id, expectedRevisionNumber: current.currentRevisionNumber ?? 0,
                                                   expectedUpdatedAt: current.updatedAt)
        } catch let problem as Problem where problem.code == "stale_draft" {
            staleDraft = current
            record = nil
            savedCopy = current
            // Let a failed reload reach the banner, with Try again. The old copy is read-only.
            do { try await readEstimate() }
            catch {
                if !error.isConnectivityFailure { savedCopy = nil }
                throw error
            }
            throw Problem(title: "Estimate changed", status: problem.status,
                          detail: "Someone changed this estimate since you opened it. Check it, then send it again.")
        }
    }

    /// Issues a draft (the revision the customer signs is frozen first), then opens customer mode.
    private func handToCustomer() async {
        guard let current = record else { return }
        if current.status == "draft" {
            busy = true
            defer { busy = false }
            do { record = try await sendDraft(current) }
            catch is CancellationError { return } catch { self.error = error.localizedDescription; return }
        }
        await presentToCustomer()
    }

    /// On a job, the estimate opens in that job's Customer view, so the customer can also see the
    /// job's other estimates, invoices and their own details. Without a job it stays a single document.
    private func presentToCustomer() async {
        guard let record else { return }
        guard let fallbackAuthority = CustomerHandoffExitAuthority.capture(api: api, session: session),
              let source = customerWindowAnchor.window else { return }
        var hostJobID = jobID
        if hostJobID == nil, session.can("job.view", feature: "jobs"), session.can("estimate.view", feature: "estimates") {
            // Opened without a job (the Estimates list): ask the customer's jobs, a few at most, whether
            // one lists this estimate. The bar stays busy; nothing opens until the answer is in.
            busy = true
            let current: @MainActor () -> Bool = {
                customerWindowAnchor.isAttached(to: source) && fallbackAuthority.isCurrent(api: api, session: session)
            }
            hostJobID = await EstimateJobLookup.jobID(for: record.id, customerID: record.customerId, jobs: store.jobs, isCurrent: current) { job in
                try await api.fieldJobEstimateLinks(job, isCurrent: current).filter { $0.jobId == job }.map(\.estimateId)
            }
            busy = false
            guard current(), !Task.isCancelled else { return }
        }
        if let jobID = hostJobID {
            busy = true
            let opened = await customerView.openCustomerView(jobID: jobID, customerID: record.customerId,
                customerName: store.customerName(record.customerId), start: .estimate(record.id), api: api, session: session, sourceWindow: source,
                sourceStillAttached: { customerWindowAnchor.isAttached(to: source) }) { _ in
                guard let exitRevision = customerView.idleRevision, customerWindowAnchor.isAttached(to: source), fallbackAuthority.isCurrent(api: api, session: session) else { return }
                await load()
                guard customerView.isIdleRevision(exitRevision), customerWindowAnchor.isAttached(to: source), fallbackAuthority.isCurrent(api: api, session: session) else { return }
                if presentsOnOpen, self.record?.status == "approved" { dismiss() }
            }
            busy = false
            if opened != .unavailable { return }
        }
        guard customerWindowAnchor.isAttached(to: source), fallbackAuthority.isCurrent(api: api, session: session),
              let lease = customerView.claimLegacy() else { return }
        let content = AnyView(customerMode(record, lease: lease))
        guard let handoff = LegacyCustomerHandoff(lease: lease, content: content, api: api, session: session,
            sourceAttached: { customerWindowAnchor.isAttached(to: source) },
            onDismiss: { _ in customerModeClosed(authority: fallbackAuthority, source: source) }),
              legacyHandoff.present(handoff, sourceWindow: source, api: api, session: session) else {
            lease.release(); error = "Customer view is unavailable. Please try again."; return
        }
    }

    private func performAction() async {
        guard let current = record else { return }
        busy = true
        defer { busy = false }
        do {
            switch action {
            case "Send":
                let generation = session.generation
                // Nil when the send waits here: it stays a draft on screen, marked as on its way.
                if let sent = try await outbox.sendOrKeep(.sendEstimate(SendEstimatePayload(current, jobID: jobID, isOnlyHere: isWaitingHere)),
                                                          api: api, session: session, isCurrent: { session.generation == generation },
                                                          send: { try await sendDraft(current) }) { record = sent }
            case "Approve":
                guard let revision = current.currentRevisionNumber else { return }
                record = try await api.approveFieldEstimate(id, revisionNumber: revision)
            case "Decline":
                guard let revision = current.currentRevisionNumber else { return }
                record = try await api.declineFieldEstimate(id, revisionNumber: revision)
            default: return
            }
            error = nil
            if action != "Decline" { succeeded += 1 }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
    /// Online only: the server decides the send against current authority and email setup.
    private func emailToCustomer(revision: Int) async {
        guard !emailing else { return }
        emailing = true
        defer { emailing = false }
        do {
            let sent = try await api.emailEstimate(id, revisionNumber: revision,
                                                   idempotencyKey: emailKey.key(for: "\(id)#\(revision)"))
            emailKey.sent()
            emailedTo = sent.recipientAddress
            error = nil
            succeeded += 1
        } catch is CancellationError {} catch {
            emailKey.failed(error)
            emailedTo = nil
            self.error = error.isConnectivityFailure
                ? "Emailing needs a connection. Try again when you're back online."
                : error.localizedDescription
        }
    }
    static func reloadedDraft(_ stale: EstimateRecord, api: APIClient) async throws -> EstimateRecord {
        let latest = try await api.liveFieldEstimate(stale.id)
        guard latest.id == stale.id, latest.organizationId == stale.organizationId, latest.customerId == stale.customerId,
              latest.updatedAt != stale.updatedAt || latest.currentRevisionNumber != stale.currentRevisionNumber ||
                  latest.status != stale.status else {
            throw Problem(title: "Estimate changed", status: 409,
                          detail: "We couldn\u{2019}t check the new estimate. Try again before sending it.")
        }
        return latest
    }

    private func readEstimate(quiet: Bool = false) async throws {
        let generation = session.generation
        let authority = session.authorityRevision
        let loaded: EstimateRecord
        if let staleDraft { loaded = try await Self.reloadedDraft(staleDraft, api: api) }
        else { loaded = try await api.fieldEstimate(id) }
        guard !Task.isCancelled, !quiet || !working, session.generation == generation,
              session.authorityRevision == authority, loaded.id == id,
              loaded.organizationId == session.activeOrganization?.id else { throw CancellationError() }
        record = loaded
        staleDraft = nil
        savedCopy = nil
        if !quiet || readFailed { error = nil }
        readFailed = false
        guard !isWaitingHere else { return }
        JobDetailCache.save(estimate: loaded)
        await loadAround(loaded)
    }

    private func load() async {
        let quiet = LiveRefresh.quiet && record != nil
        do { try await readEstimate(quiet: quiet) }
        catch is CancellationError {} catch {
            if quiet { return }
            // Refused or gone: the saved copy comes down with it. No signal keeps it on screen.
            if !error.isConnectivityFailure { savedCopy = nil }
            self.error = error.localizedDescription
            readFailed = true
        }
    }

    /// What sits around the estimate: member pricing, who approved it, and the jobs and invoices it
    /// became. Each is optional; one that can't be read is simply left out.
    private func loadAround(_ estimate: EstimateRecord) async {
        let generation = session.generation
        let authority = session.authorityRevision
        async let pricingRead = try? await api.memberPricing(estimate.customerId)
        async let acceptedRead = api.jobEstimateAccepted(estimate)
        let mayViewJobs = session.can("job.view", feature: "jobs")
        let mayViewInvoices = session.can("invoice.view", feature: "invoicing")
        async let jobsRead = mayViewJobs ? (try? await api.relatedRecords("jobs", field: "jobs.estimate_id", id: estimate.id)) : nil
        async let invoicesRead = mayViewInvoices
            ? (try? await api.relatedRecords("invoices", field: "invoices.source_estimate_id", id: estimate.id)) : nil
        let (pricing, receipt, jobs, invoices) = await (pricingRead, acceptedRead, jobsRead, invoicesRead)
        guard !Task.isCancelled, record == estimate, session.generation == generation,
              session.authorityRevision == authority else { return }
        if pricing != nil || !LiveRefresh.quiet { memberPricing = pricing }
        if receipt != nil || !LiveRefresh.quiet { accepted = receipt }
        if let jobs { madeJobs = jobs }
        if let invoices { madeInvoices = invoices }
    }
}

struct InvoicesView: View {
    /// Opened from the scorecard: only the invoices behind Sold (TG-19), until cleared.
    var filter: RecordFilter? = nil
    @EnvironmentObject var api: APIClient
    @EnvironmentObject var store: Store
    @Environment(\.waitingRecords) private var waiting
    @State private var showAll = false
    @State private var missing = 0
    @State private var records: [InvoiceRecord] = []
    @State private var error: String?
    @State private var loading = true
    @State private var search = ""
    /// Unpaid, Paid or Drafts (Paper 20F); Void only while there is a void invoice to show.
    @State private var tab = "Unpaid"
    /// Customer or reference, the two things a tech has in hand when a customer calls about a bill.
    private var visible: [InvoiceRecord] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return records }
        return records.filter { record in
            InvoiceReferenceSearch.matches(query: query, invoiceID: record.id,
                                           customerName: store.customerName(record.customerId))
        }
    }

    /// Which tab an invoice sits under: anything sent and not settled is unpaid.
    private static func bucket(_ status: String) -> String {
        switch status {
        case "paid": "Paid"
        case "draft": "Drafts"
        case "void", "voided": "Void"
        default: "Unpaid"
        }
    }

    private var tabKeys: [String] {
        records.contains { Self.bucket($0.status) == "Void" } ? ["Unpaid", "Paid", "Drafts", "Void"] : ["Unpaid", "Paid", "Drafts"]
    }

    /// The chosen tab, falling back to Unpaid when Void goes away.
    private var currentTab: String { tabKeys.contains(tab) ? tab : "Unpaid" }

    /// The tab's invoices; opened from the scorecard, the filter owns the list and every status shows.
    private var shown: [InvoiceRecord] {
        activeFilter == nil ? visible.filter { Self.bucket($0.status) == currentTab } : visible
    }

    /// Paper 20F's late card: unpaid invoices past their due date sit on their own card under a red
    /// "Late", the rest under "Unpaid". Those from before due dates were kept are late 30 days after
    /// they were issued, and while they are the only late ones the card says that instead. With
    /// none late, the tab is one unlabelled card.
    private var groups: [(label: String?, late: Bool, rows: [InvoiceRecord])] {
        let rows = shown
        let late = rows.filter { $0.isLate() }
        guard activeFilter == nil, currentTab == "Unpaid", !late.isEmpty else { return rows.isEmpty ? [] : [(nil, false, rows)] }
        let rest = rows.filter { !$0.isLate() }
        let label = InvoiceAging.countsFromDueDate(late) ? "Late" : "Over 30 days"
        return [(label, true, late)] + (rest.isEmpty ? [] : [("Unpaid", false, rest)])
    }

    /// "Unpaid · 5", "Paid", "Drafts": only the unpaid tab carries its count, as in Paper.
    private var tabBinding: Binding<String> {
        Binding(get: { tabLabel(currentTab) },
                set: { label in tab = tabKeys.first { tabLabel($0) == label } ?? "Unpaid" })
    }
    private func tabLabel(_ key: String) -> String {
        guard key == "Unpaid" else { return key }
        let unpaid = records.filter { Self.bucket($0.status) == "Unpaid" }.count
        return unpaid == 0 ? "Unpaid" : "Unpaid \u{00B7} \(unpaid)"
    }

    /// Paper 20F: the 34 Bold title with what's owed, a search field, Unpaid / Paid / Drafts, then
    /// the tab's invoices on one card: the customer and what's owed now (MF-04), the reference and
    /// where it stands under them.
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PaperHeader(title: "Invoices", subtitle: records.isEmpty && loading ? "Loading…" : invoicesSummary(records))
                    .environment(\.paperMenuButton, false)
                if let error { ErrorBanner(message: error) { await load() } }
                if let active = activeFilter { RecordFilterBar(filter: active, missing: missing) { showAll = true } }
                DocumentSearchField(text: $search, label: "Search invoices")
                if activeFilter == nil && !records.isEmpty {
                    RecordFilterChips(chips: tabKeys.map { .init(id: tabLabel($0), title: tabLabel($0)) },
                                      selection: tabBinding, hint: "Filters the invoices", inset: PaperCardMetrics.margin)
                        .padding(.top, 12)
                }
                if loading && records.isEmpty { ListRoomSkeleton(count: 5, threeLines: false) }
                let rows = shown
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    if let label = group.label {
                        Text(label).font(Theme.font(13, weight: .semibold))
                            .foregroundStyle(group.late ? StatusTone.attention.text : Theme.muted)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, PaperCardMetrics.margin + 4).padding(.top, 16).padding(.bottom, 8)
                    }
                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, record in
                        PaperSplitDestinationLink(id: record.id, value: PaperRoute.invoice(record.id)) {
                            InvoiceDetailView(id: record.id).thorbisBackButton()
                        } label: {
                            // MF-04: an unpaid invoice's row shows what's owed now, and says so.
                            RecordListRow(title: store.customerName(record.customerId), detail: invoiceLine(record),
                                          trailing: invoiceAmount(record).map { .amount($0) } ?? .none,
                                          quiet: ["void", "voided"].contains(record.status), urgent: group.late)
                                .overlay(alignment: .top) { if index > 0 { WellDivider(leading: 16) } }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel([store.customerName(record.customerId), invoiceLine(record), invoiceAmount(record)]
                                    .compactMap { $0 }.joined(separator: ", "))
                        }
                        .buttonStyle(RowPressStyle())
                        .documentCardSlot(first: index == 0, last: index == group.rows.count - 1,
                                          topGap: group.label == nil ? 16 : 0)
                    }
                }
                if !records.isEmpty && visible.isEmpty {
                    ListRoomEmpty(symbol: "magnifyingglass", title: "No invoices match \u{201C}\(search.trimmingCharacters(in: .whitespaces))\u{201D}",
                                  message: "Try a customer's name or an INV number.")
                } else if !records.isEmpty && rows.isEmpty {
                    ListRoomEmpty(glyph: .receipt, title: currentTab == "Unpaid" ? "Nothing unpaid" : currentTab == "Drafts" ? "No drafts" : "No \(currentTab.lowercased()) invoices",
                                  message: currentTab == "Unpaid" ? "Every sent invoice is paid." : nil)
                }
                if !loading && records.isEmpty && error == nil {
                    ListRoomEmpty(glyph: .receipt, title: "No invoices", message: "Invoices are made from a job. Open a finished job to invoice it.")
                }
            }
            .environment(\.paperRowInset, ListRoom.gutter)
            .padding(.bottom, 24)
        }
        .background(Theme.canvas)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: showAll) { await load() }
        .liveRefreshable(liveInterests) { await load() }
    }

    private var liveInterests: [LiveInterest] {
        activeFilter?.ids.map { LiveInterest.one(.invoice, $0) } ?? [.any(.invoice), .any(.payment)]
    }

    /// What's owed now on a sent invoice; the whole total otherwise.
    private func invoiceAmount(_ record: InvoiceRecord) -> String? {
        let total = paperLinesTotal(record.lines)
        let due = total.map { max(0, $0 - record.amountPaid) }
        return (record.status == "issued" ? due : total).map { money($0, currency: record.currency) }
    }

    /// "INV-002188 · 3 days late", "INV-002191 · due Jan 24", "INV-002190 · paid Jul 3",
    /// "INV-002204 · not sent"; one with no due date reads "issued 21 days ago · balance due".
    private func invoiceLine(_ record: InvoiceRecord) -> String {
        var parts = ["INV-\(RecordReference.tail(record.id))"]
        switch record.status {
        case "draft":
            parts.append(waiting.mark(for: record.id)?.lowercased() ?? "not sent")
        case "paid":
            parts.append(JobFiltering.date(record.paidAt).map { "paid \($0.formatted(.companyTime.month(.abbreviated).day()))" } ?? "paid")
        case "void", "voided":
            parts.append("void")
        default:
            let word = DocumentStatus(invoice: record).word
            if let due = record.dueWords(inLine: true) {
                parts.append(due)
                if word != "Unpaid" { parts.append(word.lowercased()) }
                break
            }
            if let issued = JobFiltering.date(record.issuedAt) {
                parts.append(PaperAge.ago("issued", days: PaperAge.days(from: issued)))
            }
            parts.append(word == "Unpaid" ? "balance due" : word.lowercased())
        }
        return parts.joined(separator: " \u{00B7} ")
    }
    private var activeFilter: RecordFilter? { showAll ? nil : filter }

    private func load() async {
        let quiet = LiveRefresh.quiet
        if quiet { await LiveRefresh.settled { loading } }
        guard !Task.isCancelled else { return }
        if !quiet { loading = true }
        defer { if !quiet { loading = false } }
        if let active = activeFilter {
            let result = await FilteredRecords.load(active.ids, fetch: { try await api.fieldInvoice($0) },
                                                    cached: { JobDetailCache.invoice($0) })
            // "Show all" while this was loading: the unfiltered list owns the screen now.
            guard !Task.isCancelled, activeFilter == active, !quiet || result.missing <= missing else { return }
            records = result.records
            missing = result.missing
            error = nil
            return
        }
        do {
            let changed = await LiveRefresh.updated(records) { try await api.fieldInvoice($0) }
            let loaded: [InvoiceRecord]
            if let changed { loaded = changed } else { loaded = try await api.fieldInvoices() }
            guard !Task.isCancelled, activeFilter == nil else { return }
            records = loaded
            error = nil
        } catch is CancellationError {} catch { if !quiet { self.error = error.localizedDescription } }
    }
}

struct InvoiceDetailView: View {
    let id: String
    /// Opened from the job's next step: once it's paid, go back to the job for wrap up (TF-09).
    var returnsWhenPaid = false
    var expectedJobScope: JobDocumentScope? = nil
    /// The job-scoped label is display only; the full id still controls every read and payment.
    var invoiceReference: String? = nil
    @EnvironmentObject var api: APIClient
    @EnvironmentObject var session: SessionController
    @EnvironmentObject var store: Store
    @EnvironmentObject private var outbox: FieldOutbox
    @Environment(\.dismiss) private var dismiss
    @State private var record: InvoiceRecord?
    /// The copy this phone last read, on screen until the live one lands. Looked at only: payments,
    /// issue, edit, signature and the menu all wait for `record`.
    @State private var savedCopy: InvoiceRecord?
    @State private var error: String?
    @State private var busy = false
    @State private var confirmIssue = false
    @State private var issued = 0
    @State private var showEditDraft = false
    @State private var showCollectPayment = false
    @State private var paymentModel: InvoicePaymentCollectionModel?
    @State private var showSignature = false
    @EnvironmentObject private var customerView: JobEstimateHandoffPresenter
    @EnvironmentObject private var legacyHandoff: LegacyCustomerPresenter
    @StateObject private var customerWindowAnchor = CustomerWindowAnchor()
    @State private var showPDF = false
    /// "Email to customer" result: who it went to, shown under the header.
    @State private var emailedTo: String?
    @State private var emailing = false
    @State private var emailKey = DocumentEmailKey()
    @State private var showDiscount = false
    @State private var confirmVoid = false
    @State private var voiding = false
    /// Kept while a void that did not go through is tried again, so it isn't typed twice.
    @State private var voidReason = ""
    /// A discount was sent and no clear answer came back.
    @State private var discountUnsure = false
    @State private var openCustomer: Customer?
    /// The related row's job and estimate pills, and whether the header has scrolled under the bar.
    @State private var openJob: Job?
    @State private var openEstimateID: String?
    @State private var headerCollapsed = false
    @Environment(\.waitingRecords) private var waiting
    @Environment(\.noSignal) private var noSignal
    /// The invoice's versions, once its Changes section has read them (nil: unread or refused).
    @State private var revisionHistory: InvoiceRevisionHistory?

    /// An issued invoice whose latest version the customer has not signed, though they signed an
    /// earlier one. Only with invoice revisions on.
    private func showsUnsignedNote(_ record: InvoiceRecord) -> Bool {
        session.isFeatureOn(InvoiceRevisionWords.flag)
            && outbox.waitingSignature(invoiceID: record.id)?.expectedLinesRevision != record.linesRevision
            && InvoiceRevisionWords.showsUnsignedNote(status: record.status, linesRevision: record.linesRevision, history: revisionHistory)
    }

    /// "INV-002188 · Hollis Property Group" above the menu's rows (Paper 35D's heading, on invoices too).
    private var menuTitle: String {
        guard let record else { return "Invoice" }
        return "\(displayReference(record)) \u{00B7} \(store.customerName(record.customerId))"
    }

    /// The commit at the bottom is the next step (Issue or Collect); the rest lives here.
    private var menuItems: [ThorbisMenuItem] {
        guard let record else { return [] }
        var items: [ThorbisMenuItem] = []
        if record.status != "draft", record.status != "void" {
            items.append(ThorbisMenuItem("Customer view", icon: "iphone", isDisabled: busy) { Task { await presentToCustomer() } })
        }
        // Paper 40C has no signature row on the page: asking for one lives in this menu.
        let signed = record.customerAuthorization?.linesRevision == record.linesRevision
            || outbox.waitingSignature(invoiceID: record.id)?.expectedLinesRevision == record.linesRevision
        if !signed, invoiceAmounts(record) != nil, record.jobId != nil, record.status != "void",
           session.can("invoice.edit", feature: "invoicing") {
            items.append(ThorbisMenuItem("Get customer signature", icon: "signature",
                                         subtitle: showsUnsignedNote(record) ? InvoiceRevisionWords.unsignedNote : nil) {
                if canSignInvoice(record) { showSignature = true }
            })
        }
        // Paper 40C: Edit is the pill under the payments.
        if mayDiscount(record) {
            items.append(ThorbisMenuItem("Add discount or credit", icon: "tag") { if canDiscountInvoice(record) { showDiscount = true } }.needingSignal(noSignal))
        }
        // An issued invoice goes to the customer's inbox with a link to view, download and pay by card.
        if record.status != "draft", record.status != "void", session.can("invoice.issue", feature: "invoicing") {
            items.append(ThorbisMenuItem(emailing ? "Emailing…" : "Email to customer", icon: "envelope",
                                         subtitle: canBePaid(record) ? "With a link to view and pay" : "With a link to view it",
                                         isDisabled: emailing) {
                Task { await emailToCustomer() }
            }.needingSignal(noSignal))
        }
        items.append(ThorbisMenuItem("View PDF", icon: "doc.text") { showPDF = true }.needingSignal(noSignal))
        if let application = financingApplications.first, application.isOpen,
           session.can("invoice.payment.create", feature: FinancingWords.feature) {
            items.append(ThorbisMenuItem("Cancel financing application", icon: "xmark.circle", role: .destructive) { confirmCancelFinancing = true }.needingSignal(noSignal))
        }
        if session.can("customer.view", feature: "core_crm"), let customer = store.customers.first(where: { $0.id == record.customerId }) {
            items.append(ThorbisMenuItem(customer.name, icon: "person", subtitle: "Customer") { openCustomer = customer })
        }
        switch voidOffer(record) {
        case .hidden: break
        case .blocked(let why):
            items.append(ThorbisMenuItem("Void invoice", icon: "xmark.circle", subtitle: why, isDisabled: true, role: .destructive) {})
        case .ready:
            items.append(ThorbisMenuItem(voiding ? "Voiding…" : "Void invoice", icon: "xmark.circle", isDisabled: voiding || busy,
                                         role: .destructive) { confirmVoid = true })
        }
        return items
    }

    private func voidOffer(_ record: InvoiceRecord) -> InvoiceVoiding.Offer {
        InvoiceVoiding.offer(record, allowed: session.can("invoice.void", feature: "invoicing"),
                             serverCan: session.serverVoidsInvoices, offline: session.isOffline,
                             paymentWaiting: paymentModel?.holdsUnrecordedPayment ?? !outbox.waitingPayments(invoiceID: record.id).isEmpty)
    }

    @State private var financingApplications: [FinancingApplication] = []
    @State private var confirmCancelFinancing = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OfflineBanner()
                SavedCopyNote(savedAt: api.savedCopyDate("/v1/invoices/\(id)"))
                if waiting.note(for: id) != nil {
                    NotSentYetLabel(id: id).padding(.horizontal, PaperCardMetrics.margin).padding(.vertical, 4)
                }
                if record == nil, savedCopy != nil, error == nil { CheckingForChangesNote() }
                if let error {
                    ErrorBanner(message: error, retry: record == nil ? { await load() } : nil)
                        .padding(.top, 8)
                }
                if voiding {
                    Text("Voiding this invoice…").font(Theme.font(15)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 8)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if let emailedTo, error == nil {
                    let payable = (record ?? savedCopy).map(canBePaid) ?? false
                    Label("Emailed to \(emailedTo). They can \(payable ? "view and pay" : "view") it from the link.", systemImage: "envelope")
                        .font(Theme.font(15)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 8)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if let record = record ?? savedCopy {
                    let isLive = self.record != nil
                    // Paper 40C: the reference and status pill, the customer at 28 Bold and what it
                    // bills; then (16 from the edges) the balance card, payments, Edit, the lines.
                    let amounts = invoiceAmounts(record)
                    let total = amounts?.total
                    let due = amounts?.due
                    invoiceHeader(record)
                    VStack(alignment: .leading, spacing: 12) {
                    balanceCard(record, total: total, due: due)
                        .thorbisConfirm("Cancel this application?", message: "The customer's link stops working.",
                                        isPresented: $confirmCancelFinancing, cancelTitle: "Keep application",
                                        actions: [
                                            ThorbisConfirmAction("Cancel application", role: .destructive) {
                                                if let application = financingApplications.first { Task { await cancelFinancing(application) } }
                                            },
                                        ])
                    invoiceProperties(record)
                    if let signed = record.customerAuthorization, signed.linesRevision == record.linesRevision {
                        SignatureBadge(label: "Authorized by", signature: signed)
                    } else if let waiting = outbox.waitingSignature(invoiceID: record.id), waiting.expectedLinesRevision == record.linesRevision {
                        // OF-02: signed on this phone, not yet on the server.
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Signed by \(waiting.signerName)").font(Theme.font(15, weight: .medium))
                            WaitingToSyncLabel()
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    } else if isLive, showsUnsignedNote(record) {
                        // The lines changed after the customer signed: say so, quietly, beside
                        // the signature action (the menu's "Get customer signature").
                        Text(InvoiceRevisionWords.unsignedNote)
                            .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .accessibilityIdentifier("invoice-unsigned-version")
                    }
                    if isLive, let paymentModel {
                        InvoicePaymentsSection(
                            model: paymentModel,
                            invoice: record,
                            onCollectPayment: { startCollection() },
                            onInvoiceUpdated: { _ = accept($0) },
                            invoiceReference: displayReference(record)
                        )
                    }
                    if isLive, InvoiceRevisionWords.linesEditable(status: record.status, flagOn: session.isFeatureOn(InvoiceRevisionWords.flag)),
                       session.can("invoice.edit", feature: "invoicing") {
                        Button { showEditDraft = true } label: {
                            Text("Edit").paperButton(.secondary, tone: .quiet, fills: true)
                        }
                        .buttonStyle(PressStyle())
                        .disabled(noSignal)
                        .accessibilityLabel("Edit line items")
                        .accessibilityIdentifier("invoice-detail-edit-items")
                        // Thorbis works the tax and the total out again, and that is what is signed and paid.
                        NeedsSignalNote(words: "Changing the items needs a connection, so the tax and total come out right.")
                    }
                    EstimateDetailView.LinesCard(label: "Line items", lines: record.lines, totalLabel: "Total", total: total,
                                                 currency: record.currency,
                                                 extraRows: due.map { due in
                                                     record.amountPaid > 0 && record.status != "draft"
                                                        ? [("Paid", money(record.amountPaid, currency: record.currency)), ("Balance due", money(due, currency: record.currency))] : []
                                                 } ?? [])
                    if isLive {
                        InvoiceChangesSection(invoice: record, reference: displayReference(record)) { revisionHistory = $0 }
                    }
                    RecordActivitySection(recordType: "invoice", recordID: record.id)
                    }
                    .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 16)
                } else if error == nil {
                    SkeletonPanel(count: 5).paperCardMargin().padding(.top, 12)
                }
            }
            .padding(.bottom, 28)
        }
        #if DEBUG
        .modifier(PaperPreviewScrollAnchor())
        #endif
        .background(Theme.canvas)
        .background(CustomerWindowAnchorView(anchor: customerWindowAnchor))
        .onAppear { customerWindowAnchor.visible = true }
        .onDisappear { customerWindowAnchor.visible = false }
        .foregroundStyle(Theme.foreground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if let record = record ?? savedCopy {
                RecordBarTitle(title: displayReference(record), shown: headerCollapsed)
            }
            if record != nil {
                ThorbisToolbarItem(placement: .topBarTrailing) {
                    // Paper 35D ("Same menu on invoices"): a bottom sheet under "INV-002188 · Hollis Property Group".
                    ThorbisMenu(items: menuItems, title: menuTitle, accessibilityLabel: "Customer view, edit or open the PDF",
                                presentation: .sheet) {
                        PaperCircleLabel(symbol: "ellipsis", size: 44, fill: Theme.card)
                    }
                }
            }
        }
        .thorbisDestination(isPresented: $showPDF) {
            CommercialDocumentView(path: "/v1/invoices/\(id)/document").toolbar(.visible, for: .navigationBar)
        }
        .thorbisDestination(item: $openCustomer) { CustomerDetailView(customer: $0) }
        .thorbisDestination(item: $openJob) { JobDetailView(jobId: $0.id) }
        .thorbisDestination(item: $openEstimateID) { EstimateDetailView(id: $0) }
        // After a press that failed, the lines on screen may be old: the server can have saved the discount.
        .sheet(isPresented: $showDiscount, onDismiss: {
            guard discountUnsure else { return }
            discountUnsure = false
            Task { await load() }
        }) { SheetSurface {
            // The form stays when the signal goes: closing it would lose the id that keeps the discount single.
            if let record {
                InvoiceDiscountSheet(invoice: record, canApply: { canDiscountInvoice(record) },
                                     failed: { discountUnsure = true }) { updated in
                    discountUnsure = false
                    _ = accept(updated)
                }
            }
        } }
        .sheet(isPresented: $showSignature) { SheetSurface {
            if let record, let jobID = record.jobId, let amounts = invoiceAmounts(record) {
                SignatureCaptureSheet(title: "Sign for \(money(amounts.total, currency: record.currency))",
                                      summary: "By signing, \(store.customerName(record.customerId)) authorizes the work and charges on this invoice.",
                                      jobID: jobID, suggestedName: store.customerName(record.customerId),
                                      heading: "Sign invoice", summaryTitle: "Invoice summary",
                                      reference: displayReference(record),
                                      lines: signatureLines(record),
                                      totalText: money(amounts.total, currency: record.currency),
                                      paper: IssuedPaperSource(invoice: record, serverPrintsTerms: session.serverPrintsTerms),
                                      queueOffline: { png, assetID, signer, signedAt in
                                          guard canSignInvoice(record) else { return false }
                                          // OF-01: the ink stays on the phone and authorizes this exact revision once online.
                                          return outbox.enqueueSignature(png, payload: .init(jobId: jobID, invoiceId: record.id,
                                                                                      expectedLinesRevision: record.linesRevision,
                                                                                      signerName: signer, signedAt: signedAt,
                                                                                      clientAssetId: assetID),
                                                                  policyVersion: session.policyVersion ?? 0) != nil
                                      }) { signature in
                    guard canSignInvoice(record) else { return "Refresh this invoice before signing." }
                    do {
                        let updated = try await api.authorizeFieldInvoice(id, expectedLinesRevision: record.linesRevision, signature: signature)
                        return accept(updated) ? nil : paymentModel?.loadError
                    } catch {
                        return error.isConnectivityFailure ? SignatureCaptureSheet.noSignal : error.localizedDescription
                    }
                }
            }
        } }
        .safeAreaInset(edge: .bottom) {
            if let paymentModel {
                InvoiceDetailFooter(
                    model: paymentModel,
                    canCollect: record.flatMap(invoiceAmounts) != nil && session.can("invoice.payment.create", feature: "payments"),
                    canIssue: record.flatMap(invoiceAmounts) != nil && session.can("invoice.issue", feature: "invoicing") && !waiting.isGoing(id),
                    issueTitle: issueCollects ? "Issue and collect payment" : "Issue invoice",
                    busy: busy,
                    onCollect: { startCollection() },
                    onIssue: { confirmIssue = true }
                )
            } else if let record, record.status == "draft", invoiceAmounts(record) != nil, session.can("invoice.issue", feature: "invoicing") {
                PrimaryButton(title: "Issue invoice", busy: busy) { confirmIssue = true }
                    .paperActionBarGround(Theme.canvas)
            }
        }
        .sensoryFeedback(.success, trigger: issued)
        .thorbisConfirm(InvoiceRevisionWords.issueConfirm(flagOn: session.isFeatureOn(InvoiceRevisionWords.flag)),
                        message: noSignal ? "You have no signal, so it is issued when you\u{2019}re back online." : nil, isPresented: $confirmIssue,
                        actions: [ThorbisConfirmAction(issueCollects ? "Issue and collect" : "Issue invoice") { Task { await issueThenCollect() } }])
        .thorbisConfirm(InvoiceVoiding.title(record.map(displayReference) ?? "this invoice"),
                        message: record.map(InvoiceVoiding.message),
                        isPresented: $confirmVoid,
                        reason: ThorbisConfirmReason(label: "Reason", placeholder: InvoiceVoiding.reasonPlaceholder, required: true,
                                                     minimumLength: FieldRefundReason.codePoints.lowerBound,
                                                     missingMessage: InvoiceVoiding.missingReason,
                                                     identifier: "invoice-void-reason", initialText: voidReason),
                        actionTitle: "Void invoice", role: .destructive) { reason in
            Task { await voidInvoice(reason) }
        }
        .sheet(isPresented: $showEditDraft) { SheetSurface {
            if let record {
                NavigationStack {
                    InvoiceLineEditorView(invoice: record, revisable: session.isFeatureOn(InvoiceRevisionWords.flag)) { updated in
                        guard accept(updated) else { return }
                        error = nil
                        Task { await paymentModel?.load() }
                    }
                    .environmentObject(api)
                    .environmentObject(session)
                    .environmentObject(store)
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        } }
        .sheet(isPresented: $showCollectPayment, onDismiss: returnIfPaid) {
            if let paymentModel, let record, let paymentInvoice = paymentModel.invoice,
               paymentInvoice.id == record.id, invoiceAmounts(record) != nil, invoiceAmounts(paymentInvoice) != nil,
               session.can("invoice.payment.create", feature: "payments") {
                InvoicePaymentCollectionSheet(model: paymentModel, invoice: record, invoiceReference: displayReference(record))
                    .paperPageGround()
                    .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        .task(id: session.generation) {
            paymentModel = nil
            record = nil
            savedCopy = SavedDocumentPreview.invoice(JobDetailCache.invoice(id), id: id,
                                                     organization: session.activeOrganization?.id, scope: expectedJobScope)
            await load()
            #if DEBUG
            if PaperPreview.enabled, PaperPreview.screen == "invoice-payment" {
                showCollectPayment = paymentModel?.canRecordPayment == true
            }
            #endif
        }
        .onChange(of: waiting.isGoing(id)) { _, goes in if !goes { Task { await load() } } }
        .refreshable { await SavedCopies.$liveOnly.withValue(true) { await load() } }
        .onLiveChange([.one(.invoice, id)], paused: working) { await loadQuietly() }
    }

    /// Something is being done with this invoice: the money on screen stays put until that is over.
    private var working: Bool {
        busy || emailing || confirmIssue || showEditDraft || showDiscount || showSignature || showCollectPayment
            || confirmCancelFinancing || customerView.active != nil || legacyHandoff.active != nil
    }

    /// The invoice read again because it changed somewhere else.
    private func loadQuietly() async {
        await LiveRefresh.settled { paymentModel?.isLoading == true }
        guard !Task.isCancelled else { return }
        guard let paymentModel, record != nil else { await load(); return }
        let generation = session.generation
        guard await paymentModel.refreshQuietly(), !Task.isCancelled, session.generation == generation,
              self.paymentModel === paymentModel, let updated = paymentModel.invoice else { return }
        record = updated
        savedCopy = nil
    }
    /// Paper 40C: "INV-002188" with the status pill, the customer at 28 Bold (opens them), then the
    /// job it bills. When it is due sits on the balance card, beside what is owed.
    @ViewBuilder private func invoiceHeader(_ record: InvoiceRecord) -> some View {
        let status = DocumentStatus(invoice: record)
        let job = record.jobId.flatMap { id in store.jobs.first(where: { $0.id == id }) }
        // The shared record header: "INV-002209  [Unpaid]", then what it bills. Who it bills and the
        // job are the related row's pills. The reference carries the title's identifier; tests
        // read "Invoice 2209" from it.
        RecordHeader(reference: displayReference(record), referenceIdentifier: "invoice-detail-title",
                     title: job?.title ?? "Invoice", titleIdentifier: "document-title") {
            RecordStatusBadge(word: status.word, tone: status.tone)
                .accessibilityLabel("Status, \(status.word)")
                .accessibilityIdentifier("invoice-chip-status")
        }
        .reportsRecordHeaderCollapse($headerCollapsed)
        RelatedRow(links: invoiceRelated(record, job: job)).padding(.top, 8)
    }

    /// Customer, the job, then the estimate it was billed from: the same pills, in the same order,
    /// as the job and the estimate.
    private func invoiceRelated(_ record: InvoiceRecord, job: Job?) -> [RelatedLink] {
        var links: [RelatedLink] = []
        let name = store.customerName(record.customerId)
        if session.can("customer.view", feature: "core_crm"), let customer = store.customers.first(where: { $0.id == record.customerId }) {
            links.append(RelatedLink(id: "invoice-customer", title: customer.name, hint: "Opens the customer") { openCustomer = customer })
        } else if name != "Customer" {
            links.append(RelatedLink(id: "invoice-customer-name", title: name, hint: "") {})
        }
        if session.can("job.view", feature: "jobs"), let job {
            links.append(RelatedLink(id: "invoice-job", title: "JOB-\(RecordReference.tail(job.id))", hint: "Opens the job") {
                // Opened from that job, the job is one step back; anywhere else it is pushed.
                if expectedJobScope?.jobID == job.id { dismiss() } else { openJob = job }
            })
        }
        if session.can("estimate.view", feature: "estimates"), let estimateID = record.sourceEstimateId {
            links.append(RelatedLink(id: "invoice-estimate", title: "EST-\(RecordReference.tail(estimateID))", hint: "Opens the estimate") {
                openEstimateID = estimateID
            })
        }
        return links
    }

    /// Paper 40C's balance card: what's owed now (or the total, or what was paid) in the 28 Bold
    /// heading (Paper draws 30), and on the trailing side when it is due, or was issued, paid or voided.
    @ViewBuilder private func balanceCard(_ record: InvoiceRecord, total: Int?, due: Int?) -> some View {
        // A total that can't be worked out safely reads "Unavailable" instead of a wrong figure.
        let paidInFull = due == 0 && record.amountPaid > 0
        // A voided invoice owes nothing: its card says what it was for, never a balance.
        let isVoid = record.status == "void"
        let label = record.status == "draft" ? "Total" : isVoid ? "Void \u{00B7} nothing is owed" : paidInFull ? "Paid in full" : "Balance due"
        let cents: Int? = paidInFull ? record.amountPaid : record.status == "draft" || isVoid ? total : due
        let date = invoiceDate(record)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(label).font(Theme.font(13, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                Text(cents.map { money($0, currency: record.currency) } ?? "Unavailable")
                    .font(Theme.font(30, weight: .medium)).tracking(-0.6)
                    .accessibilityIdentifier(cents == nil ? "invoice-invalid-total" : "document-figure")
                    .foregroundStyle(cents == 0 || isVoid ? Theme.muted : Theme.foreground)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            if let date {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(date.0).font(Theme.font(14, weight: .medium))
                        .foregroundStyle((record.daysLate() ?? 0) > 0 ? StatusTone.attention.text : Theme.foreground)
                    Text(date.1).font(Theme.font(13)).foregroundStyle(Theme.muted)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("invoice-date")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// When it is due or how late it is, as ("Due", "Jan 24") or ("3 days late", "Due Jan 24"); else
    /// when it was paid, voided, issued or created, as ("Issued", "Jul 18").
    private func invoiceDate(_ record: InvoiceRecord) -> (String, String)? {
        if record.status == "paid" { return JobFiltering.date(record.paidAt).map { ("Paid", documentDate($0)) } }
        if record.status == "void" { return JobFiltering.date(record.voidedAt).map { ("Voided", documentDate($0)) } }
        if let days = record.daysLate(), let day = InvoiceDue.label(record.dueDate) {
            return days > 0 ? (InvoiceDue.lateWords(days), "Due \(day)") : ("Due", day)
        }
        let verb = record.issuedAt == nil ? "Created" : "Issued"
        return JobFiltering.date(record.issuedAt ?? record.createdAt).map { (verb, documentDate($0)) }
    }

    /// The terms it was issued under, once a due date takes the issue date's place on the balance
    /// card: "Issued Dec 25 · Net 30 days".
    private func termsLine(_ record: InvoiceRecord) -> String? {
        guard record.status != "void", InvoiceDue.day(record.dueDate) != nil else { return nil }
        let issued = JobFiltering.date(record.issuedAt).map { "Issued \(documentDate($0))" }
        // A paid invoice's card says when it was paid, so the day it was due is said here.
        let due = record.dueWords() == nil ? InvoiceDue.label(record.dueDate).map { "Due \($0)" } : nil
        let words = [issued, due, InvoiceDue.terms(record.paymentTerms)].compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: " \u{00B7} ")
    }

    /// The terms, then CP-17: the financing application in words (never a credit reason), as a card row.
    @ViewBuilder private func invoiceProperties(_ record: InvoiceRecord) -> some View {
        if let terms = termsLine(record) {
            Text(terms).font(Theme.font(14)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("invoice-terms")
        }
        if let application = financingApplications.first, let words = FinancingWords.status(application, forCustomer: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Financing").font(Theme.font(15)).foregroundStyle(Theme.foreground)
                Text("\(words) · \(money(application.amount.amount, currency: application.amount.currency))")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }

    private func displayReference(_ invoice: InvoiceRecord) -> String {
        invoiceReference ?? "INV-\(RecordReference.tail(invoice.id))"
    }

    /// Paper 36's summary above the signature: each line's name, "2 × $60.00" under it when there
    /// is more than one, and the line's amount as the lines card shows it.
    private func signatureLines(_ record: InvoiceRecord) -> [SignatureSummaryLine] {
        record.lines.map { line in
            let unit = money(line.unitPrice.amount, currency: line.unitPrice.currency)
            let detail: String? = line.quantity == 1 ? nil : "\(line.quantity) \u{00D7} \(unit)"
            let amount = paperLinesTotal([line]).map { money($0, currency: line.unitPrice.currency) } ?? ""
            return SignatureSummaryLine(id: line.id, title: LineText(line.description).name, detail: detail, amount: amount)
        }
    }

    private func customerInvoiceMode(_ record: InvoiceRecord, lease: LegacyCustomerHandoffLease) -> some View {
        CustomerModeContainer(onUnlocked: { legacyHandoff.authenticatedExit(for: lease) }, authenticateOwner: customerHandoffAuthenticate) { handBack in
            CustomerInvoicePresentation(
                invoice: record, customerName: store.customerName(record.customerId),
                canSign: session.can("invoice.edit", feature: "invoicing"),
                onPay: paymentModel?.canRecordPayment == true && session.can("invoice.payment.create", feature: "payments") ? {
                    Task {
                        guard await StaffUnlock.unlock(reason: "Unlock to take payment"),
                              legacyHandoff.active?.lease === lease,
                              legacyHandoff.active?.isCurrent(api: api, session: session) == true else { return }
                        legacyHandoff.authenticatedExit(for: lease, .collect)
                    }
                } : nil,
                financing: session.can("invoice.payment.create", feature: FinancingWords.feature),
                currentAuthority: { legacyHandoff.active?.lease === lease && legacyHandoff.active?.isCurrent(api: api, session: session) == true },
                onSigned: { updated in
                    guard legacyHandoff.active?.lease === lease,
                          legacyHandoff.active?.isCurrent(api: api, session: session) == true else { return }
                    let paidChanged = updated.amountPaid != self.record?.amountPaid
                    _ = accept(updated)
                    if paidChanged, let paymentModel {
                        Task {
                            await paymentModel.load()
                            guard legacyHandoff.active?.lease === lease,
                                  legacyHandoff.active?.isCurrent(api: api, session: session) == true else { return }
                            if let loaded = paymentModel.invoice { self.record = loaded }
                        }
                    }
                }, onDone: handBack)
        }.environmentObject(api)
    }

    /// Online only: the server decides the send against current authority and email setup.
    private func emailToCustomer() async {
        guard !emailing else { return }
        emailing = true
        defer { emailing = false }
        do {
            let sent = try await api.emailInvoice(id, idempotencyKey: emailKey.key(for: id))
            emailKey.sent()
            emailedTo = sent.recipientAddress
            error = nil
            issued += 1
        } catch is CancellationError {} catch {
            emailKey.failed(error)
            emailedTo = nil
            self.error = error.isConnectivityFailure
                ? "Emailing needs a connection. Try again when you're back online."
                : error.localizedDescription
        }
    }

    /// On a job, the invoice opens in that job's Customer view, with its payments and balance beside
    /// the job's other documents. Without a verified job it stays a single document.
    private func presentToCustomer() async {
        guard let record else { return }
        guard let fallbackAuthority = CustomerHandoffExitAuthority.capture(api: api, session: session),
              let source = customerWindowAnchor.window else { return }
        if let jobID = record.jobId, expectedJobScope.map({ $0.contains(record) }) != false {
            busy = true
            let handoffAuthority = CustomerHandoffExitAuthority.capture(api: api, session: session)
            let opened = await customerView.openCustomerView(jobID: jobID, customerID: record.customerId,
                customerName: store.customerName(record.customerId), start: .invoice(record.id), api: api, session: session, sourceWindow: source,
                sourceStillAttached: { customerWindowAnchor.isAttached(to: source) }) { exit in
                guard let exitRevision = customerView.idleRevision, customerWindowAnchor.isAttached(to: source), let handoffAuthority,
                      handoffAuthority.isCurrent(api: api, session: session) else { return }
                await load(currentAuthority: { customerView.isIdleRevision(exitRevision) && customerWindowAnchor.isAttached(to: source) && handoffAuthority.isCurrent(api: api, session: session) })
                guard customerView.isIdleRevision(exitRevision), customerWindowAnchor.isAttached(to: source), handoffAuthority.isCurrent(api: api, session: session) else { return }
                guard case .collect(let invoiceID) = exit, invoiceID == id, paymentModel?.canRecordPayment == true,
                      paymentModel?.invoice?.id == invoiceID,
                      paymentModel?.offlineCopy == false, paymentModel?.historyComplete == true, paymentModel?.loadError == nil,
                      session.can("invoice.payment.create", feature: "payments") else { return }
                startCollection()
            }
            busy = false
            if opened != .unavailable { return }
        }
        guard customerWindowAnchor.isAttached(to: source), fallbackAuthority.isCurrent(api: api, session: session),
              let lease = customerView.claimLegacy() else { return }
        let content = AnyView(customerInvoiceMode(record, lease: lease))
        guard let handoff = LegacyCustomerHandoff(lease: lease, content: content, api: api, session: session,
            capability: "invoice.view", feature: "invoicing",
            sourceAttached: { customerWindowAnchor.isAttached(to: source) }, onDismiss: { exit in
                guard let exitRevision = customerView.idleRevision else { return }
                Task {
                    guard customerView.isIdleRevision(exitRevision), customerWindowAnchor.isAttached(to: source), fallbackAuthority.isCurrent(api: api, session: session) else { return }
                    if case .collect = exit {
                        await load(currentAuthority: { customerView.isIdleRevision(exitRevision) && customerWindowAnchor.isAttached(to: source) && fallbackAuthority.isCurrent(api: api, session: session) })
                        guard customerView.isIdleRevision(exitRevision), customerWindowAnchor.isAttached(to: source), fallbackAuthority.isCurrent(api: api, session: session) else { return }
                        guard paymentModel?.invoice?.id == record.id, paymentModel?.canRecordPayment == true,
                              paymentModel?.offlineCopy == false, paymentModel?.historyComplete == true,
                              paymentModel?.loadError == nil, session.can("invoice.payment.create", feature: "payments") else {
                            error = "Refresh this invoice before collecting payment."
                            return
                        }
                        startCollection()
                    }
                    guard customerView.isIdleRevision(exitRevision), customerWindowAnchor.isAttached(to: source), fallbackAuthority.isCurrent(api: api, session: session) else { return }
                    await loadFinancing(currentAuthority: { customerView.isIdleRevision(exitRevision) && customerWindowAnchor.isAttached(to: source) && fallbackAuthority.isCurrent(api: api, session: session) })
                }
            }), legacyHandoff.present(handoff, sourceWindow: source, api: api, session: session) else {
            lease.release(); error = "Customer view is unavailable. Please try again."; return
        }
    }

    /// TF-08: issuing and collecting are one step for the tech; payment opens right after.
    private func invoiceAmounts(_ invoice: InvoiceRecord) -> CustomerDocumentAmounts? {
        CustomerDocumentAmounts(lines: invoice.lines, currency: invoice.currency, amountPaid: invoice.amountPaid)
    }

    /// Issued with a balance left: only then does the emailed link offer payment.
    private func canBePaid(_ invoice: InvoiceRecord) -> Bool {
        invoice.status == "issued" && invoiceAmounts(invoice).map { $0.due > 0 } ?? true
    }

    private func canSignInvoice(_ invoice: InvoiceRecord) -> Bool {
        guard let current = record, current == invoice, current.status != "void",
              current.jobId != nil, invoiceAmounts(current) != nil else { return false }
        return session.can("invoice.edit", feature: "invoicing")
    }

    private func canDiscountInvoice(_ invoice: InvoiceRecord) -> Bool { !session.isOffline && mayDiscount(invoice) }

    /// The same, with or without signal.
    private func mayDiscount(_ invoice: InvoiceRecord) -> Bool {
        guard let current = record, current == invoice, current.status == "draft", invoiceAmounts(current) != nil else { return false }
        return session.can("invoice.discount", feature: "invoicing")
    }

    private func startCollection() {
        guard let record, invoiceAmounts(record) != nil, let paymentModel,
              paymentModel.invoice == record, paymentModel.canRecordPayment,
              session.can("invoice.payment.create", feature: "payments") else { return }
        showCollectPayment = true
    }

    private func issueThenCollect() async {
        guard await issue(), issueCollects, paymentModel?.canRecordPayment == true else { return }
        startCollection()
    }

    private func returnIfPaid() {
        if returnsWhenPaid, paymentModel?.invoice?.status == "paid" { dismiss() }
    }

    private var issueCollects: Bool {
        session.can("invoice.issue", feature: "invoicing") && session.can("invoice.payment.create", feature: "payments")
    }
    @discardableResult private func issue() async -> Bool {
        guard let current = record, current.status == "draft", invoiceAmounts(current) != nil,
              session.can("invoice.issue", feature: "invoicing") else { return false }
        busy = true
        defer { busy = false }
        do {
            let generation = session.generation
            let issue = IssueInvoicePayload(invoiceId: id, jobId: current.jobId, customerId: current.customerId,
                                            expectedLinesRevision: current.linesRevision)
            let issued = try await outbox.sendOrKeep(.issueInvoice(issue), label: displayReference(current), api: api, session: session,
                                                     isCurrent: { session.generation == generation }) {
                try await api.issueFieldInvoice(id, expectedLinesRevision: current.linesRevision)
            }
            // Nil when it waits here. Cash and check can then wait right behind it.
            if let issued { guard accept(issued) else { return false } }
            error = nil
            self.issued += 1
            await paymentModel?.load()
            record = paymentModel?.invoice
            return true
        }
        catch is CancellationError { return false } catch { self.error = error.localizedDescription; return false }
    }
    /// Online only: the server ends the customer's payment link and frees the job's bill in one step.
    private func voidInvoice(_ reason: String) async {
        guard let current = record, !voiding else { return }
        voidReason = reason
        // Checked again: signal can drop, or a payment be taken, while the reason is typed.
        if case .blocked(let why) = voidOffer(current) { error = "\(why)."; return }
        guard voidOffer(current) == .ready else { return }
        voiding = true
        defer { voiding = false }
        do {
            let voided = try await api.voidFieldInvoice(id, reason: reason)
            guard accept(voided) else { return }
            voidReason = ""
            emailedTo = nil
            error = nil
            issued += 1
            await paymentModel?.load()
            if let loaded = paymentModel?.invoice { record = loaded }
        } catch is CancellationError {} catch { self.error = InvoiceVoiding.problem(error) }
    }
    @discardableResult private func accept(_ invoice: InvoiceRecord) -> Bool {
        guard let paymentModel, paymentModel.acceptInvoiceMutationResponse(invoice) else {
            record = nil
            error = paymentModel?.loadError
            return false
        }
        record = invoice
        return true
    }

    private func load(currentAuthority: @escaping @MainActor () -> Bool = { true }) async {
        guard currentAuthority() else { return }
        let generation = session.generation
        guard expectedJobScope.map({ $0.organizationID == session.activeOrganization?.id }) != false else {
            record = nil
            savedCopy = nil
            paymentModel = nil
            return
        }
        if paymentModel == nil {
            paymentModel = InvoicePaymentCollectionModel(api: api, invoiceID: id, expectedJobScope: expectedJobScope)
            paymentModel?.outbox = outbox
            paymentModel?.policyVersion = session.policyVersion ?? 0
        }
        guard let paymentModel else { return }
        await paymentModel.load()
        guard currentAuthority(), session.generation == generation else { return }
        record = paymentModel.invoice
        // The live read answered (or refused): the saved copy has done its job either way.
        savedCopy = nil
        if paymentModel.invoice != nil {
            error = nil
        } else if let loadError = paymentModel.loadError {
            error = loadError
        }
        await loadFinancing(currentAuthority: currentAuthority)
    }

    private func cancelFinancing(_ application: FinancingApplication) async {
        do {
            let canceled = try await api.cancelFinancingApplication(invoiceID: id, applicationID: application.id)
            financingApplications = financingApplications.map { $0.id == canceled.id ? canceled : $0 }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Reads applications back from the lender; a newly funded loan reloads the payments.
    private func loadFinancing(currentAuthority: @escaping @MainActor () -> Bool = { true }) async {
        guard currentAuthority(), let record, record.status != "draft", record.status != "void",
              session.can("invoice.view", feature: FinancingWords.feature),
              let latest = try? await api.refreshFinancingApplications(invoiceID: id) else { return }
        guard currentAuthority() else { return }
        let newlyFunded = latest.contains { $0.status == "funded" } && !financingApplications.contains { $0.status == "funded" }
        financingApplications = latest
        if newlyFunded, let paymentModel {
            await paymentModel.load()
            guard currentAuthority() else { return }
            if let invoice = paymentModel.invoice { self.record = invoice }
        }
    }
}

// MARK: - Document pieces (estimate and invoice detail)

/// "Jul 18", with the year only when it isn't this year.
func documentDate(_ date: Date) -> String {
    Calendar.company.isDate(date, equalTo: Date(), toGranularity: .year)
        ? date.formatted(.companyTime.month(.abbreviated).day())
        : date.formatted(.companyTime.month(.abbreviated).day().year())
}

/// Paper 35C's step date: "Fri Jul 17", no comma.
func documentWeekday(_ date: Date) -> String {
    "\(date.formatted(.companyTime.weekday(.abbreviated))) \(date.formatted(.companyTime.month(.abbreviated).day()))"
}

extension View {
    /// The panel a section's rows sit on: radius 14, tone only (v2: a 1px box around a section is a
    /// costume, so there is no rim).
    func documentPanel() -> some View {
        clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .panelBackground(cornerRadius: Theme.cardRadius)
    }
}

/// A line's one text shown as a name and its explanation (EstimateDetail.dc.html): "Coil cleaning"
/// then "Clean the outdoor and indoor coils…". Lines carry a single description, so this splits only
/// at a first sentence that reads like a name (2–8 words, at most 48 characters, not ending in an
/// abbreviation or number); anything else stays whole as the name. Nothing is dropped either way.
struct LineText: Equatable {
    let name: String
    let detail: String?

    private static let abbreviations: Set<String> = [
        "approx", "incl", "excl", "misc", "etc", "est", "qty", "ea", "no", "nos", "in", "ft", "yd", "lb", "lbs",
        "oz", "gal", "hr", "hrs", "min", "max", "std", "dia", "mr", "mrs", "ms", "dr", "st", "ave", "rd", "vs", "pt", "sq"]

    init(_ description: String) {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stop = text.range(of: ". ") else { name = text; detail = nil; return }
        let head = String(text[..<stop.lowerBound]).trimmingCharacters(in: .whitespaces)
        let rest = String(text[stop.upperBound...]).trimmingCharacters(in: .whitespaces)
        let words = head.split(whereSeparator: \.isWhitespace)
        let last = words.last.map { String($0).lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
        guard (2...8).contains(words.count), head.count <= 48, !rest.isEmpty,
              !Self.abbreviations.contains(last), last.rangeOfCharacter(from: .letters) != nil,
              last.count > 1, rest.first?.isUppercase == true || rest.first?.isNumber == true
        else { name = text; detail = nil; return }
        name = head
        detail = rest
    }
}

/// Sum of line amounts in cents, or nil on overflow or a negative line.
/// The estimate lines a customer sees (EB-13): materials marked hidden fold into one "Materials"
/// line after the others with their sum, so no price is hidden and the lines still add up to the
/// total. The server's PDF and approval link fold the same way.
func customerEstimateLines(_ lines: [FieldLine]) -> [FieldLine] {
    customerEstimateProjection(lines, currency: lines.first?.unitPrice.currency ?? "USD") ?? []
}

extension Int {
    /// `self + quantity × amount`, held at the largest or smallest Int instead of trapping when a
    /// record carries an absurd number. Sums that only decorate a list must never close the app.
    func addingClamped(_ quantity: Int, times amount: Int) -> Int {
        let (product, o1) = quantity.multipliedReportingOverflow(by: amount)
        let negative = (quantity < 0) != (amount < 0)
        let term = o1 ? (negative ? Int.min : Int.max) : product
        let (sum, o2) = addingReportingOverflow(term)
        return o2 ? (term < 0 ? Int.min : Int.max) : sum
    }
}

func paperLinesTotal(_ lines: [FieldLine]) -> Int? {
    var total = 0
    for line in lines {
        guard line.quantity >= 0 else { return nil }
        let (amount, o1) = line.quantity.multipliedReportingOverflow(by: line.unitPrice.amount)
        let (next, o2) = total.addingReportingOverflow(amount)
        guard !o1, !o2 else { return nil }
        total = next
    }
    return total
}

/// Groups documents by status in a fixed order, unknown statuses last.
func paperDocumentGroups<T>(_ records: [T], status: KeyPath<T, String>, order: [String]) -> [(String, [T])] {
    let grouped = Dictionary(grouping: records) { $0[keyPath: status] }
    let keys = grouped.keys.sorted { (order.firstIndex(of: $0) ?? order.count, $0) < (order.firstIndex(of: $1) ?? order.count, $1) }
    return keys.map { ($0, grouped[$0] ?? []) }
}

func money(_ cents: Int, currency: String) -> String {
    (Decimal(cents) / 100).formatted(.currency(code: currency))
}

/// A header's figure as Paper writes it ("$21,190", "$8,615"): whole dollars when there are no
/// cents to show, the full amount otherwise so nothing is rounded away.
func summaryMoney(_ cents: Int, currency: String) -> String {
    guard cents % 100 == 0 else { return money(cents, currency: currency) }
    return (Decimal(cents) / 100).formatted(.currency(code: currency).precision(.fractionLength(0)))
}

/// The Estimates header's subtitle: what's waiting on customers and how much.
/// Paper 20E: "4 open · $21,190 waiting on customers".
func estimatesSummary(_ estimates: [EstimateRecord]) -> String {
    let open = estimates.filter { $0.status != "approved" && $0.status != "declined" }
    let waiting = estimates.filter { $0.status == "sent" }
    if open.isEmpty { return "Nothing open" }
    let count = "\(open.count) open"
    guard !waiting.isEmpty else { return "\(count) · nothing waiting on customers" }
    var total = 0
    for estimate in waiting {
        guard let amount = CustomerDocumentAmounts(lines: estimate.lines, currency: "USD")?.total else {
            return "\(count) · total unavailable"
        }
        let (next, overflow) = total.addingReportingOverflow(amount)
        guard !overflow else { return "\(count) · total unavailable" }
        total = next
    }
    return "\(count) · \(summaryMoney(total, currency: "USD")) waiting on customers"
}

/// The Invoices header's subtitle (Paper 20F): "$8,615 unpaid · 5 invoices", and "· 2 late" while
/// any is past its due date. One with no due date is never counted late here.
func invoicesSummary(_ invoices: [InvoiceRecord], now: Date = .now) -> String {
    let unpaid = invoices.filter { $0.status == "issued" }
    guard !unpaid.isEmpty else { return "Everything is paid" }
    let late = unpaid.filter { ($0.daysLate(now: now) ?? 0) > 0 }.count
    let count = "\(unpaid.count) invoice\(unpaid.count == 1 ? "" : "s")" + (late > 0 ? " · \(late) late" : "")
    var owed = 0
    for invoice in unpaid {
        guard invoice.currency == "USD",
              let amount = CustomerDocumentAmounts(lines: invoice.lines, currency: invoice.currency, amountPaid: invoice.amountPaid) else {
            return "Balance unavailable · \(count)"
        }
        let (next, overflow) = owed.addingReportingOverflow(amount.due)
        guard !overflow else { return "Balance unavailable · \(count)" }
        owed = next
    }
    return "\(summaryMoney(owed, currency: "USD"))\u{00A0}unpaid · \(count)"
}

/// Paper 20E/20F's search field: a card well 48 tall, radius 14, the magnifier and 16pt words.
/// The shared `PaperSearchInput` draws it (one face with `PaperSearchBar`); this name stays for
/// the document lists. Pass `filter` where the list has one (Paper's 40pt circle at the right).
struct DocumentSearchField<Filter: View>: View {
    @Binding var text: String
    /// Spoken name of the field ("Search estimates").
    let label: String
    @ViewBuilder var filter: Filter

    var body: some View {
        PaperSearchInput(text: $text, label: label) { filter }
            .padding(.horizontal, PaperCardMetrics.margin).padding(.top, 2)
    }
}

extension DocumentSearchField where Filter == EmptyView {
    init(text: Binding<String>, label: String) {
        self.init(text: text, label: label) { EmptyView() }
    }
}

extension PaperGlyph {
}

/// Paper 20E/20F's document row on a card: the customer and the amount in 16 Semibold, the
/// reference and what it's for in the 15 muted line, and (estimates) the status chip with when it
/// last moved. A hairline sits between rows. One VoiceOver stop.
struct DocumentCardRow: View {
    let title: String
    let amount: String?
    let subtitle: String
    var chip: DocumentStatus? = nil
    var note: String? = nil
    var divider = false
    /// Paper 54 and 54A's money rows (Payments, Get paid): the name in 16 Medium, the line under it
    /// in 14, 11 above and below. Paper 20E/20F's document rows keep the default.
    var compact = false
    /// The amount's colour; money that went back reads muted.
    var amountTint: Color = Theme.foreground
    /// Compact rows only: a 13 Medium word under the amount ("Balance due").
    var amountNote: String? = nil
    var amountNoteTint: Color = Theme.muted
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if compact { compactRow } else { documentRow }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { if divider { WellDivider(leading: compact ? 16 : 0) } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, subtitle, chip?.word, note, amount, amountNote].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// Paper 54/54A: words on the left, the amount (and its word) on the right, centred on the row.
    private var compactRow: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                             : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Theme.font(16, weight: .medium))
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(stacked ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle).font(Theme.font(14)).foregroundStyle(Theme.muted)
                    .lineLimit(stacked ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: stacked ? .leading : .trailing, spacing: 0) {
                if let amount {
                    Text(amount).font(Theme.font(16, weight: .semibold)).foregroundStyle(amountTint)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                if let amountNote {
                    // A dot carries the hue; the word stays quiet.
                    HStack(spacing: 6) {
                        if amountNoteTint != Theme.muted {
                            Circle().fill(amountNoteTint).frame(width: 6, height: 6)
                        }
                        Text(amountNote).font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
            }
            .fixedSize(horizontal: !stacked, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .frame(minHeight: 56)
    }

    private var documentRow: some View {
        let stacked = typeSize.isAccessibilitySize
        let top = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                          : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        return VStack(alignment: .leading, spacing: 3) {
            top {
                // One line beside the amount: a long business name cuts at the end so a list of
                // hundreds stays one compact row per record.
                Text(title).font(Theme.font(16, weight: .semibold))
                    .foregroundStyle(chip?.tone == .cancelled ? Theme.muted : Theme.foreground)
                    .lineLimit(stacked ? nil : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let amount {
                    Text(amount).font(Theme.font(16, weight: .semibold)).foregroundStyle(amountTint)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .fixedSize(horizontal: !stacked, vertical: false)
                }
            }
            Text(subtitle).font(Theme.font(15)).foregroundStyle(Theme.muted)
                .lineLimit(stacked ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if chip != nil || note != nil {
                HStack(spacing: 6) {
                    if let chip {
                        StatusWord(text: chip.word, tint: chip.tone.dot)
                    }
                    if let note {
                        Text(note).font(Theme.font(13)).foregroundStyle(Theme.subtleForeground)
                            .lineLimit(stacked ? nil : 1)
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }
}

extension View {
    /// One row of a Paper 20E/20F card built row by row so long lists stay lazy: 16 from the screen
    /// edge, the first row rounds the top (`topGap` under what sits above it), the last the bottom.
    func documentCardSlot(first: Bool, last: Bool, topGap: CGFloat = 16) -> some View {
        let r = Theme.cardRadius
        let shape = UnevenRoundedRectangle(topLeadingRadius: first ? r : 0, bottomLeadingRadius: last ? r : 0,
                                           bottomTrailingRadius: last ? r : 0, topTrailingRadius: first ? r : 0,
                                           style: .continuous)
        return background(Theme.card, in: shape)
            .clipShape(shape)
            .padding(.horizontal, PaperCardMetrics.margin)
            .padding(.top, first ? topGap : 0)
    }
}

/// The discount reason's length limit. The server trims, then refuses more than 200 UTF-16 units
/// (JavaScript string length), so this counts the same way.
enum InvoiceDiscountReason {
    static let limit = 200
    static let tooLongMessage = "A reason can be up to 200 characters; some symbols count as more than one. Your text is still here; shorten it before adding."

    static func isTooLong(_ reason: String) -> Bool {
        reason.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > limit
    }
}

/// Web parity: discount a draft invoice. The amount and a reason the customer sees ("Discount —
/// Loyalty"), checked here against the total so the server's refusal is the rare case.
struct InvoiceDiscountSheet: View {
    let invoice: InvoiceRecord
    let canApply: () -> Bool
    let failed: () -> Void
    let applied: (InvoiceRecord) -> Void
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @Environment(\.dismiss) private var dismiss
    /// The new line's id for as long as this sheet is open, so pressing Add again never takes it off twice.
    @State private var lineID = UUID()
    @State private var amount = ""
    @State private var reason = ""
    @State private var amountProblem: String?
    @State private var reasonProblem: String?
    @State private var error: String?
    @State private var busy = false
    @FocusState private var amountFocused: Bool

    /// What a discount comes off: the lines before sales tax. The server works the tax out again on
    /// what is left.
    private var total: Int? { CustomerDocumentAmounts(lines: invoice.lines.charges, currency: invoice.currency)?.total }
    private var beforeTax: Bool { !invoice.lines.salesTaxLines.isEmpty }

    /// "150", "150.5", "$1,250.00" → cents; nil when it isn't a plain amount.
    private var cents: Int? {
        let cleaned = amount.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Decimal(string: cleaned), value > 0 else { return nil }
        var scaled = value * 100, rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    var body: some View {
        // Paper 40D: Cancel, "Discount or credit" and Add in the title row; Amount off and the reason
        // the customer sees on one card; then the new total. The server takes an amount off the
        // whole invoice with a reason, so Paper's Type chips and "Applies to" are not offered.
        ThorbisModalSheet(title: "Discount or credit", closeLabel: "Cancel", onClose: busy ? nil : { dismiss() },
                          commitTitle: "Add", busy: busy,
                          commitIdentifier: "invoice-discount-apply", commit: { Task { await press() } },
                          commitInHeader: true) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Amount off").font(Theme.font(13)).foregroundStyle(Theme.muted)
                            .accessibilityHidden(true)
                        TextField("", text: $amount, prompt: .placeholder("$0.00"))
                            .font(Theme.font(24, weight: .semibold))
                            .keyboardType(.decimalPad)
                            .focused($amountFocused)
                            .onChange(of: amount) { _, _ in amountProblem = nil }
                            .accessibilityLabel("Discount amount in dollars")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    WellDivider(leading: 0)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reason \u{00B7} shown to customer").font(Theme.font(13)).foregroundStyle(Theme.muted)
                            .accessibilityHidden(true)
                        TextField("", text: $reason, prompt: .placeholder("Loyalty"))
                            .font(Theme.font(17, weight: .medium))
                            .textInputAutocapitalization(.sentences)
                            .submitLabel(.done)
                            .onSubmit { Task { await press() } }
                            // A reason over the limit says so as soon as it is; anything else clears.
                            .onChange(of: reason) { _, new in
                                reasonProblem = InvoiceDiscountReason.isTooLong(new) ? InvoiceDiscountReason.tooLongMessage : nil
                            }
                            .accessibilityLabel("Reason")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                }
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                if let amountProblem { FieldProblem(message: amountProblem).padding(.horizontal, 4) }
                if let reasonProblem { FieldProblem(message: reasonProblem).padding(.horizontal, 4) }
                if amountProblem == nil, reasonProblem == nil {
                    Text("Shown on the invoice as \u{201C}Discount \u{2014} \(reason.isEmpty ? "Loyalty" : reason)\u{201D}.")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
            }
            if let off = cents, let total, off <= total {
                newTotalCard(off, total: total)
            }
            if let error { ErrorBanner(message: error).padding(.horizontal, -PaperCardMetrics.margin) }
        }
        .onAppear { amountFocused = true }
        .interactiveDismissDisabled(busy || !amount.isEmpty || !reason.isEmpty)
    }

    /// Paper 40D: what the invoice comes to with this discount, and what it was.
    private func newTotalCard(_ off: Int, total: Int) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(beforeTax ? "New total before sales tax" : "New total").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Was \(money(total, currency: invoice.currency))").font(Theme.font(14))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(money(total - off, currency: invoice.currency))
                .font(Theme.font(24, weight: .bold)).tracking(-0.2)
                .foregroundStyle(Theme.foreground)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Theme.successSurface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// The answer can be lost after the server saved the discount, so this never says it wasn't.
    private static let noSignal = "No signal. Press Add again when you\u{2019}re back online. The discount is only taken off once."

    /// Validate on commit: say what's missing under the field instead of locking the button.
    private func press() async {
        guard !busy else { return }
        guard !session.isOffline else { error = Self.noSignal; return }
        guard canApply(), let total else { error = "Invoice total unavailable. Refresh before applying a discount."; return }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cents else { amountProblem = "Enter an amount, like 50.00."; return }
        guard cents <= total else {
            amountProblem = beforeTax ? "A discount can\u{2019}t be more than \(money(total, currency: invoice.currency)), the total before sales tax."
                                      : "A discount can\u{2019}t be more than the invoice total."
            return
        }
        guard !trimmed.isEmpty else { reasonProblem = "Add a reason the customer will see, like Loyalty."; return }
        guard !InvoiceDiscountReason.isTooLong(trimmed) else { reasonProblem = InvoiceDiscountReason.tooLongMessage; return }
        busy = true
        defer { busy = false }
        do {
            let updated = try await api.discountFieldInvoice(invoice.id, lineID: lineID, expectedLinesRevision: invoice.linesRevision,
                                                             amountCents: cents, reason: trimmed)
            applied(updated)
            dismiss()
        } catch {
            failed()
            self.error = error.isConnectivityFailure ? Self.noSignal : error.localizedDescription
        }
    }
}

// MARK: - Estimate revisions (Paper 35B, 35E)

/// How one line differs between the revision being read and the one it is compared with.
struct EstimateRevisionChange: Identifiable, Equatable {
    enum Kind: Equatable { case same, repriced, removed, added }
    let id: String
    let name: String
    let kind: Kind
    /// The line's amount in the revision being read; for an added line, its amount in the other one.
    let amount: Int
    /// The line's amount in the other revision, when it is there too.
    let otherAmount: Int?

    /// `lines` against `other`: matched by line id, then by wording. A line only in `lines` is
    /// removed; lines only in `other` come last as added. Display only: amounts are the same
    /// quantity times unit price the lines card shows. Sales tax follows the lines, so it is not a
    /// change of its own.
    static func compare(_ lines: [FieldLine], with other: [FieldLine]) -> [EstimateRevisionChange] {
        var remaining = other.charges
        var changes: [EstimateRevisionChange] = []
        for line in lines.charges {
            let amount = paperLinesTotal([line]) ?? 0
            let name = LineText(line.description).name
            let byID = remaining.firstIndex(where: { $0.id == line.id })
            let match = byID ?? remaining.firstIndex(where: { wording($0) == wording(line) })
            if let match {
                let twin = remaining.remove(at: match)
                let twinAmount = paperLinesTotal([twin]) ?? 0
                changes.append(EstimateRevisionChange(id: "line-\(line.id)", name: name,
                                                      kind: twinAmount == amount ? .same : .repriced,
                                                      amount: amount, otherAmount: twinAmount))
            } else {
                changes.append(EstimateRevisionChange(id: "line-\(line.id)", name: name, kind: .removed,
                                                      amount: amount, otherAmount: nil))
            }
        }
        for line in remaining {
            let amount = paperLinesTotal([line]) ?? 0
            changes.append(EstimateRevisionChange(id: "other-\(line.id)", name: LineText(line.description).name,
                                                  kind: .added, amount: amount, otherAmount: amount))
        }
        return changes
    }

    /// "1 added, 1 removed", "2 prices changed", or "no line changes".
    static func summary(_ changes: [EstimateRevisionChange]) -> String {
        let added = changes.filter { $0.kind == .added }.count
        let removed = changes.filter { $0.kind == .removed }.count
        let repriced = changes.filter { $0.kind == .repriced }.count
        var words: [String] = []
        if added > 0 { words.append("\(added) added") }
        if removed > 0 { words.append("\(removed) removed") }
        if repriced > 0 { words.append("\(repriced) price\(repriced == 1 ? "" : "s") changed") }
        return words.isEmpty ? "no line changes" : words.joined(separator: ", ")
    }

    private static func wording(_ line: FieldLine) -> String {
        line.description.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Paper 35B: every version of an estimate that was sent, newest first, then what the newest one
/// changed. A row opens that version as it went out (Paper 35E). Read-only: these are the
/// server's frozen copies (`GET /v1/estimates/{id}/revisions/{n}`), and nothing here edits one;
/// "Restore this version" on an older one opens the estimate's own revision editor on its lines.
struct EstimateRevisionsView: View {
    let estimate: EstimateRecord
    let customerName: String
    /// A restore saved a replacement draft: the estimate as the server returned it.
    var onRevised: (EstimateRecord) -> Void = { _ in }
    /// The estimate after a restore here, so no other version offers a second one over the new draft.
    @State private var revised: EstimateRecord?
    @EnvironmentObject private var api: APIClient
    @State private var revisions: [EstimateRevisionRecord] = []
    @State private var loading = true
    @State private var error: String?
    @State private var opened: EstimateRevisionRecord?

    private var reference: String { "EST-\(RecordReference.tail(estimate.id))" }
    private var newest: EstimateRevisionRecord? { revisions.first }

    private func previous(of revision: EstimateRevisionRecord) -> EstimateRevisionRecord? {
        revisions.first(where: { $0.revisionNumber == revision.revisionNumber - 1 })
    }

    /// Option packages keep their lines inside each option, so a line-by-line compare of the
    /// estimate's own lines would say nothing changed. Those versions are read as sent instead.
    private func comparable(_ a: EstimateRevisionRecord, _ b: EstimateRevisionRecord) -> Bool {
        (a.options ?? []).isEmpty && (b.options ?? []).isEmpty
    }

    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PaperPageTitle(title: "Revisions", subtitle: "\(reference) \u{00B7} \(customerName)")
                if let error {
                    ErrorBanner(message: error, retry: { await load() })
                        .padding(.top, 12)
                }
                if !revisions.isEmpty {
                    sectionLabel("Newest first")
                    VStack(spacing: 0) {
                        ForEach(Array(revisions.enumerated()), id: \.element.id) { index, revision in
                            Button { opened = revision } label: { row(revision, divided: index > 0) }
                                .buttonStyle(RowPressStyle())
                        }
                    }
                    .background(Theme.panel, in: card)
                    .clipShape(card)
                    .padding(.horizontal, PaperCardMetrics.margin)
                } else if loading {
                    SkeletonPanel(count: 3).paperCardMargin().padding(.top, 22)
                }
                if let newest, let before = previous(of: newest), comparable(newest, before) {
                    whatChanged(newest, since: before)
                }
            }
            .padding(.bottom, 44)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .thorbisDestination(item: $opened) { revision in
            EstimateRevisionDetailView(reference: reference, customerName: customerName, revision: revision,
                                       current: revision.revisionNumber == newest?.revisionNumber ? nil : newest,
                                       estimate: revised ?? estimate,
                                       onRestored: { saved in
                                           revised = saved
                                           onRevised(saved)
                                       })
        }
        .task { await load() }
        .liveRefreshable([.one(.estimate, estimate.id)]) { await load() }
    }

    private func sectionLabel(_ title: String) -> some View {
        PaperCardLabel(title: title)
            .padding(.top, 22)
    }

    /// Paper 35B's row: "Revision 3 · $340.00" in 16 Medium, when it was sent and what it changed in
    /// 14, and where it stands at the trailing edge (the newest with its status dot, older ones
    /// "Replaced").
    private func row(_ revision: EstimateRevisionRecord, divided: Bool) -> some View {
        let isNewest = revision.revisionNumber == newest?.revisionNumber
        let state = isNewest ? Self.statusWord(revision.status) : "Replaced"
        let words = detail(revision)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Revision \(revision.revisionNumber) \u{00B7} \(money(revision.totalAmount, currency: revision.currency))")
                    .font(Theme.font(16, weight: .medium))
                    .foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                if !words.isEmpty {
                    Text(words).font(Theme.font(14)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            StatusWord(text: state, tint: isNewest ? StatusWord.documentTint(revision.status) : nil)
        }
        .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 11)
        .frame(minHeight: 64)
        .overlay(alignment: .top) { if divided { WellDivider() } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens this version as it was sent")
    }

    private static func statusWord(_ status: String) -> String {
        switch status {
        case "approved": return "Approved"
        case "declined": return "Declined"
        default: return "Sent"
        }
    }

    /// Paper 35B: the newest reads "Sent today, 9:12 AM · added contactor"; a replaced one reads the
    /// day alone, "Jul 17 · first estimate".
    private func detail(_ revision: EstimateRevisionRecord) -> String {
        var parts: [String] = []
        if let sent = JobFiltering.date(revision.issuedAt) {
            if revision.revisionNumber == newest?.revisionNumber {
                parts.append(Calendar.company.isDateInToday(sent) ? "Sent today, \(sent.tradeTime)" : "Sent \(sent.stampLabel(year: false))")
            } else {
                parts.append(sent.formatted(.companyTime.month(.abbreviated).day()))
            }
        }
        if revision.revisionNumber == 1 {
            parts.append("first estimate")
        } else if let before = previous(of: revision), comparable(revision, before) {
            let changes = EstimateRevisionChange.compare(before.lines, with: revision.lines).filter { $0.kind != .same }
            // One change is named ("added contactor"); several are counted.
            if changes.count == 1, let only = changes.first {
                let verb = only.kind == .added ? "added" : only.kind == .removed ? "removed" : "changed"
                parts.append("\(verb) \(only.name.prefix(1).lowercased() + only.name.dropFirst())")
            } else {
                parts.append(EstimateRevisionChange.summary(changes))
            }
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// Paper 35B "What changed in revision 3": 52pt rows, what was added, removed or repriced since
    /// the version before, with the difference at the trailing edge.
    private func whatChanged(_ revision: EstimateRevisionRecord, since before: EstimateRevisionRecord) -> some View {
        let changes = EstimateRevisionChange.compare(before.lines, with: revision.lines).filter { $0.kind != .same }
        return VStack(alignment: .leading, spacing: 0) {
            sectionLabel("What changed in revision \(revision.revisionNumber)")
            VStack(spacing: 0) {
                if changes.isEmpty {
                    PaperInlineEmpty("No line changes.")
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .padding(.horizontal, PaperCardMetrics.inset)
                }
                ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                    changeRow(change, currency: revision.currency, divided: index > 0)
                }
            }
            .background(Theme.panel, in: card)
            .clipShape(card)
            .padding(.horizontal, PaperCardMetrics.margin)
        }
    }

    /// Compared from the older version: "added" is new in this one, "removed" was dropped by it.
    private func changeRow(_ change: EstimateRevisionChange, currency: String, divided: Bool) -> some View {
        let delta: Int
        let verb: String
        switch change.kind {
        case .added:
            delta = change.amount
            verb = "Added"
        case .removed:
            delta = -change.amount
            verb = "Removed"
        case .repriced:
            delta = (change.otherAmount ?? change.amount) - change.amount
            verb = "Changed"
        case .same:
            delta = 0
            verb = ""
        }
        let sign: String = delta > 0 ? "+" : (delta < 0 ? "\u{2212}" : "")
        return HStack(alignment: .center, spacing: 12) {
            Text("\(verb) \(change.name)").font(Theme.font(16, weight: .medium))
                .foregroundStyle(Theme.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(sign)\(money(abs(delta), currency: currency))").font(Theme.font(16, weight: .medium))
                .foregroundStyle(Theme.foreground)
                .lineLimit(1).fixedSize()
        }
        .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 8)
        .frame(minHeight: 52)
        .overlay(alignment: .top) { if divided { WellDivider() } }
        .accessibilityElement(children: .combine)
    }

    /// Revisions are numbered 1 up to the last one sent; each is read on its own, newest first.
    private func load() async {
        if LiveRefresh.quiet, !revisions.isEmpty { await loadNewest(); return }
        let last = estimate.currentRevisionNumber ?? 0
        guard last > 0 else { loading = false; return }
        loading = true
        defer { loading = false }
        var found: [EstimateRevisionRecord] = []
        var failure: String?
        for number in stride(from: last, through: 1, by: -1) {
            if Task.isCancelled { return }
            do {
                let revision = try await api.fieldEstimateRevision(estimate.id, number: number)
                found.append(revision)
                revisions = found
            } catch is CancellationError {
                return
            } catch {
                failure = error.isConnectivityFailure ? "No signal. Revisions show once you\u{2019}re back online."
                                                      : error.localizedDescription
                break
            }
        }
        error = failure
    }

    /// The estimate changed somewhere else: any version sent since goes on top, and the newest one's
    /// status is read again. Older versions never change.
    private func loadNewest() async {
        await LiveRefresh.settled { loading }
        guard let current = try? await api.fieldEstimate(estimate.id), let last = current.currentRevisionNumber,
              let known = newest?.revisionNumber, last >= known else { return }
        var fresh: [EstimateRevisionRecord] = []
        for number in stride(from: last, through: known, by: -1) {
            guard let revision = try? await api.fieldEstimateRevision(estimate.id, number: number), !Task.isCancelled else { return }
            fresh.append(revision)
        }
        revisions = fresh + revisions.filter { $0.revisionNumber < known }
        revised = current
        onRevised(current)
    }
}

/// Paper 35E: one sent version, read-only. An older version opens on what the current one changed
/// ("Changes vs Rev 2": lines the current one repriced on a warning row, lines it dropped struck
/// through on a red row) with the version as it was sent on the second segment. "Restore this
/// version" opens the estimate's revision editor on this version's lines; saving there is the
/// ordinary revise request, which makes a replacement draft and keeps every sent version. Paper's
/// "Why it changed" note needs a note on the revision, which the server does not store, so it is
/// not drawn.
struct EstimateRevisionDetailView: View {
    let reference: String
    let customerName: String
    let revision: EstimateRevisionRecord
    /// The estimate's current version when this is an older one; nil when this is the current one.
    let current: EstimateRevisionRecord?
    /// The estimate these versions belong to. With it, an older version of a sent or declined
    /// estimate offers "Restore this version" to people who can revise estimates.
    var estimate: EstimateRecord? = nil
    /// The estimate as the server returned it after a restore was saved.
    var onRestored: (EstimateRecord) -> Void = { _ in }
    @EnvironmentObject private var session: SessionController
    @State private var tab = ""
    @State private var restoring = false
    @State private var restored = false

    /// The estimate to revise, when this older version can be restored: the estimate is sent or
    /// declined (an approved one needs a change order, a draft is already a replacement), this
    /// screen compared against its current version, and the person may revise estimates.
    private var restoreTarget: EstimateRecord? {
        guard let estimate, let current, revision.revisionNumber < current.revisionNumber,
              estimate.status == "sent" || estimate.status == "declined",
              estimate.currentRevisionNumber == current.revisionNumber,
              session.can("estimate.create", feature: "estimates") else { return nil }
        return estimate
    }

    private static let asSent = "As sent"

    /// "Changes vs Rev 2"; nil when there is nothing to compare with, or when either version uses
    /// option packages (their lines live inside each option).
    private var changesTab: String? {
        guard let current, (revision.options ?? []).isEmpty, (current.options ?? []).isEmpty else { return nil }
        return "Changes vs Rev \(current.revisionNumber)"
    }

    private var showsChanges: Bool { changesTab != nil && tab != Self.asSent }

    private var tabBinding: Binding<String> {
        Binding(get: { showsChanges ? (changesTab ?? Self.asSent) : Self.asSent }, set: { tab = $0 })
    }

    /// "Jul 17, 8:50 a.m. · read-only".
    private var subtitle: String {
        let sent: String? = JobFiltering.date(revision.issuedAt).map { $0.stampLabel(year: false) }
        let parts: [String?] = [sent, "read-only"]
        return parts.compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PaperPageTitle(eyebrow: "\(reference) \u{00B7} \(customerName)", title: "Revision \(revision.revisionNumber)", subtitle: subtitle)
                if let changesTab {
                    PaperTabs(options: [changesTab, Self.asSent], selection: tabBinding)
                        .padding(.top, 16)
                }
                VStack(alignment: .leading, spacing: 12) {
                    if showsChanges, let current {
                        changesCard(against: current)
                    } else {
                        sentCards
                    }
                }
                .padding(.horizontal, PaperCardMetrics.margin).padding(.top, changesTab == nil ? 16 : 12)
            }
            .padding(.bottom, 28)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { restoreBar }
        .sheet(isPresented: $restoring) { SheetSurface {
            if let target = restoreTarget {
                EstimateRevisionEditorView(estimate: target, restoring: revision) { saved in
                    restored = true
                    onRestored(saved)
                }
            }
        } }
    }

    /// Paper 35E's foot: what restoring does (13 muted, centred) over the brand commit. Saving in
    /// the editor makes a replacement draft, which becomes the next revision when it is sent.
    @ViewBuilder private var restoreBar: some View {
        if restored {
            Text("Restored as a new draft. Send it from the estimate.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .paperActionBarGround(Theme.canvas, top: PaperActionBarMetrics.topUnderHint)
        } else if restoreTarget != nil, let current {
            VStack(spacing: 10) {
                Text("Restoring makes this the Rev \(current.revisionNumber + 1) draft. Rev \(current.revisionNumber) stays in history.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                Button { restoring = true } label: {
                    Text("Restore this version").inkCommit()
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("estimate-revision-restore")
            }
            .paperActionBarGround(Theme.canvas, top: PaperActionBarMetrics.topUnderHint)
        }
    }

    /// The version as it went out: the estimate detail's lines card, one per option when it had
    /// options. The total is the one the server froze with the version.
    @ViewBuilder private var sentCards: some View {
        let options = revision.options ?? []
        let ownTotal: Int? = options.isEmpty ? revision.totalAmount : paperLinesTotal(revision.lines)
        if !revision.lines.isEmpty || options.isEmpty {
            EstimateDetailView.LinesCard(label: options.isEmpty ? nil : "Estimate line items",
                                         lines: revision.lines, totalLabel: "Rev \(revision.revisionNumber) total",
                                         total: ownTotal, currency: revision.currency)
        }
        ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
            EstimateDetailView.LinesCard(label: "Option \(index + 1) \u{00B7} \(option.title)", note: option.description,
                                         lines: option.lines, totalLabel: "Option total",
                                         total: option.totalAmount, currency: option.currency)
        }
    }

    /// Paper 35E's compare card: this version's lines with what the current one did to each, then
    /// this version's total over what the estimate comes to now.
    private func changesCard(against current: EstimateRevisionRecord) -> some View {
        let changes = EstimateRevisionChange.compare(revision.lines, with: current.lines)
        return VStack(spacing: 0) {
            ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                changeRow(change, in: current, divided: index > 0)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Rev \(revision.revisionNumber) total").font(Theme.font(16, weight: .bold))
                        .foregroundStyle(Theme.foreground)
                    Text("Current (Rev \(current.revisionNumber)) is \(money(current.totalAmount, currency: current.currency))")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(money(revision.totalAmount, currency: revision.currency)).font(Theme.font(16, weight: .bold))
                    .foregroundStyle(Theme.foreground)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 13)
            .overlay(alignment: .top) { Rectangle().fill(Theme.muted.opacity(0.5)).frame(height: 1) }
            .accessibilityElement(children: .combine)
        }
        .background(Theme.panel, in: card)
        .clipShape(card)
    }

    private func changeRow(_ change: EstimateRevisionChange, in current: EstimateRevisionRecord, divided: Bool) -> some View {
        let rev = "Rev \(current.revisionNumber)"
        let note: String
        let tone: Color
        let surface: Color
        let bar: Color
        switch change.kind {
        case .same:
            note = "No change"
            tone = Theme.muted
            surface = Color.clear
            bar = Color.clear
        case .repriced:
            let nowCents = change.otherAmount ?? change.amount
            let now = money(nowCents, currency: current.currency)
            note = nowCents < change.amount ? "Price lowered to \(now) in \(rev)" : "Price raised to \(now) in \(rev)"
            tone = Theme.warning
            surface = Theme.warningSurface
            bar = Theme.statusPaused
        case .removed:
            note = "Removed in \(rev)"
            tone = Theme.destructive
            surface = Theme.destructiveSurface
            bar = Theme.statusAttention
        case .added:
            note = "Added in \(rev)"
            tone = Theme.success
            surface = Theme.successSurface
            bar = Theme.statusDone
        }
        let struck = change.kind == .removed
        let quiet = struck || change.kind == .added
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(change.name).font(Theme.font(15)).strikethrough(struck)
                    .foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Text(note).font(Theme.font(13, weight: change.kind == .same ? .regular : .medium))
                    .foregroundStyle(tone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(money(change.amount, currency: revision.currency)).font(Theme.font(15)).strikethrough(struck)
                .foregroundStyle(quiet ? Theme.muted : Theme.foreground)
                .lineLimit(1).fixedSize()
        }
        .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface)
        .overlay(alignment: .leading) { Rectangle().fill(bar).frame(width: 3).accessibilityHidden(true) }
        .overlay(alignment: .top) { if divided { WellDivider(leading: 0) } }
        .accessibilityElement(children: .combine)
    }
}
