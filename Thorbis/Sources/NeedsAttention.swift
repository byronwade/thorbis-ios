import SwiftUI

/// What the office would otherwise go hunting for: invoices still owed, estimates the customer
/// hasn't answered, and jobs with no time yet. Read-only; each row opens the record.
enum NeedsAttention {
    static let staleEstimateDays = 7

    static func unpaid(_ invoices: [InvoiceRecord]) -> [(InvoiceRecord, Int)] {
        invoices.compactMap { invoice in
            guard invoice.status == "issued" else { return nil }
            let total = invoice.lines.reduce(0) { $0.addingClamped($1.quantity, times: $1.unitPrice.amount) }
            let balance = total - invoice.amountPaid
            return balance > 0 ? (invoice, balance) : nil
        }
        .sorted { (JobFiltering.date($0.0.issuedAt) ?? .distantFuture) < (JobFiltering.date($1.0.issuedAt) ?? .distantFuture) }
    }

    static func waiting(_ estimates: [EstimateRecord], now: Date = Date()) -> [EstimateRecord] {
        estimates.filter { estimate in
            guard estimate.status == "sent", let sent = JobFiltering.date(estimate.sentAt) else { return false }
            return now.timeIntervalSince(sent) >= Double(staleEstimateDays) * 86_400
        }
        .sorted { (JobFiltering.date($0.sentAt) ?? .now) < (JobFiltering.date($1.sentAt) ?? .now) }
    }

    static func unscheduled(_ jobs: [Job]) -> [Job] {
        jobs.filter { $0.scheduledFor == nil && !["completed", "canceled"].contains($0.status) }
    }
}

struct NeedsAttentionView: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @State private var invoices: [InvoiceRecord] = []
    @State private var estimates: [EstimateRecord] = []
    @State private var loaded = false
    @State private var error: String?
    /// A real book can owe hundreds of invoices and hold hundreds of jobs with no time: each group
    /// shows its oldest few, and "See all" opens the rest (the jobs on the searchable waiting page).
    @State private var expanded: Set<String> = []
    @State private var showsAllWaiting = false
    private static let preview = 5
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let unpaid = NeedsAttention.unpaid(invoices)
        let waiting = NeedsAttention.waiting(estimates)
        let unscheduled = NeedsAttention.unscheduled(store.jobs)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Pushed screen: system Back only, so no second menu button under it (MA-05).
                // Redesign phase 3: the 30pt semibold title, then one grouped well per kind with its
                // count; rows lead with their status glyph and amounts are semibold tabular.
                // v2: the detail title on the ramp (24), one quiet line, then a group per kind.
                PaperPageTitle(title: "Needs attention", subtitle: loaded ? summary(unpaid.count + waiting.count + unscheduled.count) : "Checking\u{2026}")
                    .padding(.bottom, 14)
                if let error { ErrorBanner(message: error) }
                // Like Jobs and Customers: one panel of rows per kind under its label and count. Each row
                // names its state as a word ("Unpaid", "Waiting", "No time").
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !loaded { ListRoomSkeleton(count: 5, threeLines: false) }
                    let rows = unpaid.map { AttentionInvoice(invoice: $0.0, balance: $0.1) }
                    if !rows.isEmpty {
                        PaperCardLabel(title: "Unpaid invoices", count: rows.count)
                        PaperRowsCard {
                            ForEach(capped(rows, "invoices")) { item in
                                NavigationLink(value: PaperRoute.invoice(item.invoice.id)) {
                                    MoneyListRow(title: store.customerName(item.invoice.customerId),
                                                 subtitle: "INV-\(RecordReference.tail(item.invoice.id)) · \(item.invoice.dueWords() ?? since("Issued", item.invoice.issuedAt))",
                                                 status: DocumentStatus(invoice: item.invoice),
                                                 amount: money(item.balance, currency: item.invoice.currency))
                                }.buttonStyle(RowPressStyle())
                            }
                            seeAll(rows.count, "invoices", label: "unpaid invoices") { expanded.insert("invoices") }
                        }
                    }
                    if !waiting.isEmpty {
                        PaperCardLabel(title: "Estimates waiting on the customer", count: waiting.count)
                            .padding(.top, rows.isEmpty ? 0 : ListRoom.groupGap)
                        PaperRowsCard {
                            ForEach(capped(waiting, "estimates")) { estimate in
                                NavigationLink(value: PaperRoute.estimate(estimate.id)) {
                                    MoneyListRow(title: store.customerName(estimate.customerId),
                                                 subtitle: "\(estimate.title) · \(since("Sent", estimate.sentAt))",
                                                 status: DocumentStatus(estimateStatus: estimate.status),
                                                 statusWord: "Waiting",
                                                 amount: paperLinesTotal(estimate.lines).map { money($0, currency: estimate.lines.first?.unitPrice.currency ?? "USD") })
                                }.buttonStyle(RowPressStyle())
                            }
                            seeAll(waiting.count, "estimates", label: "waiting estimates") { expanded.insert("estimates") }
                        }
                    }
                    if !unscheduled.isEmpty {
                        PaperCardLabel(title: "Jobs without a time", count: unscheduled.count)
                            .padding(.top, rows.isEmpty && waiting.isEmpty ? 0 : ListRoom.groupGap)
                        PaperRowsCard {
                            ForEach(Array(unscheduled.prefix(Self.preview))) { job in
                                NavigationLink(value: job) {
                                    JobRoomRow(job: job, customer: store.customerName(job.customerId), when: "No time yet", inset: PaperCardMetrics.inset)
                                }.buttonStyle(RowPressStyle())
                            }
                            seeAll(unscheduled.count, "jobs", label: "jobs without a time") { showsAllWaiting = true }
                        }
                    }
                    if loaded && unpaid.isEmpty && waiting.isEmpty && unscheduled.isEmpty {
                        ListRoomEmpty(glyph: .bell, title: "Nothing needs attention",
                                      message: "Unpaid invoices, estimates waiting over a week and jobs with no time land here. Pull down to check again.")
                    }
                }
                .environment(\.paperRowInset, PaperCardMetrics.inset)
            }
            .padding(.bottom, 24)
        }
        #if DEBUG
        .modifier(PaperPreviewScrollAnchor())
        #endif
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        .task { await load() }
        // Jobs without a time come from the shared list.
        .liveRefreshable([.any(.invoice), .any(.payment), .any(.estimate)]) { await load() }
        .thorbisDestination(isPresented: $showsAllWaiting) { DispatchBoardView(waitingOnly: true) }
    }

    private func capped<Item>(_ items: [Item], _ group: String) -> [Item] {
        expanded.contains(group) ? items : Array(items.prefix(Self.preview))
    }

    @ViewBuilder private func seeAll(_ count: Int, _ group: String, label: String, action: @escaping () -> Void) -> some View {
        if count > Self.preview && !expanded.contains(group) {
            PaperSeeAllRow(count: count, label: "See all \(count) \(label)",
                           identifier: "attention-all-\(group)", action: action)
        }
    }

    private func summary(_ count: Int) -> String { count == 0 ? "All caught up" : "\(PaperCount.text(count)) item\(count == 1 ? "" : "s")" }

    private func since(_ verb: String, _ raw: String?) -> String {
        guard let date = JobFiltering.date(raw) else { return verb }
        // "121 days ago" makes you count: past two weeks it speaks in weeks, then months.
        return PaperAge.ago(verb, days: PaperAge.days(from: date))
    }

    private func load() async {
        async let invoiceList: [InvoiceRecord] = session.can("invoice.view", feature: "invoicing") ? api.fieldInvoices() : []
        async let estimateList: [EstimateRecord] = session.can("estimate.view", feature: "estimates") ? api.fieldEstimates() : []
        do {
            invoices = try await invoiceList
            estimates = try await estimateList
            error = nil
        } catch is CancellationError {
        } catch {
            if LiveRefresh.quiet { return }
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

/// An unpaid invoice and what is still owed, keyed for a card list.
private struct AttentionInvoice: Identifiable {
    let invoice: InvoiceRecord
    let balance: Int
    var id: String { invoice.id }
}
