import SwiftUI
import UIKit

struct InvoicePaymentLinkView: View {
    @ObservedObject var model: InvoicePaymentCollectionModel
    let payLink: FieldInvoicePayLink?
    let requestedBalanceCents: Int?
    /// The invoice's number as the sheet that opened this shows it ("INV-002209").
    let invoiceReference: String
    let customerName: String
    let isCreating: Bool
    let canCreate: Bool
    let error: String?
    var linkByText = false
    let onCreate: () -> Void
    let onDone: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Nil while the code is being drawn. `image` is nil when the link is too long to draw as a code.
    @State private var renderedCode: (url: URL, image: CGImage?)?
    @State private var copiedURL: URL?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                // Paper 39C Scan to pay: the balance centred in the largest Bold over the invoice and the
                // customer in 15 muted, the code on a white card, the scan caption and the waiting line,
                // then the link.
                VStack(alignment: .center, spacing: 20) {
                    PaperPageTitle(title: linkByText ? "Send pay link" : "Scan to pay", columnInset: Theme.gutter)
                    VStack(spacing: 0) {
                        let balanceLabel = (model.historyComplete && model.loadError == nil)
                            ? model.outstandingCents.map { money($0, currency: model.invoice?.currency ?? "USD") }
                            : nil
                        Text(balanceLabel ?? "—")
                            .font(Theme.paymentAmountFont()).tracking(Theme.paymentAmountTracking)
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .accessibilityLabel(balanceLabel.map { "Balance due \($0)" } ?? "Checking balance due")
                        Text("\(invoiceReference) \u{00B7} \(customerName)")
                            .font(Theme.font(15)).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    if let error { ErrorBanner(message: error) }
                    if let loadError = model.loadError {
                        ErrorBanner(message: loadError) { await model.load() }
                    } else if model.isLoading || !model.historyComplete {
                        SkeletonRows(count: 2, leading: false, inset: 0).accessibilityLabel("Checking invoice")
                    } else if model.paymentTotalCents != model.invoice?.amountPaid {
                        Text("The invoice is updating. Check payment status before sharing a link.")
                            .font(Theme.font(15)).foregroundStyle(Theme.muted)
                    } else {
                        handoff(at: context.date)
                    }
                    if invoiceState != .paid || model.loadError != nil || !model.historyComplete ||
                        model.paymentTotalCents != model.invoice?.amountPaid {
                        Button { Task { await model.load() } } label: {
                            Label("Check payment status", systemImage: "arrow.clockwise")
                                .paperButton(.secondary, tone: .quiet, fills: true)
                        }
                        .buttonStyle(PressStyle())
                        .disabled(model.isLoading || isCreating)
                        .accessibilityIdentifier("check-invoice-payment-status")
                    }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, Theme.gutter)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await model.load() }
            // Paper 39C: the link pill sits over the bottom edge, 16 from the sides.
            .safeAreaInset(edge: .bottom, spacing: 0) { shareBar(at: context.date) }
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.foreground)
        // Paper 39C: "Scan to pay" as the large title, drawn in the content like every other page.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ThorbisToolbarItem(placement: .topBarTrailing) {
                Button("Done", action: onDone).frame(minWidth: 44, minHeight: 44)
            }
        }
        // The invoice is re-checked as soon as the page opens; the code is drawn beside it.
        .task(id: payLink?.url) { await model.load() }
        .task(id: payLink?.url) {
            renderedCode = nil
            guard let url = payLink?.shareURL else { return }
            let image = await PaymentLinkQRCode.image(for: url)
            // A task for a newer link clears the code first, so a finished drawing for an older
            // link, or for a page that has closed, must not put its code back.
            guard !Task.isCancelled else { return }
            renderedCode = (url, image)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.load() } }
        }
    }

    /// Paper 39C: the code's card is the light ink tone on the dark page; plain white on the light one.
    private static let codeCard = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.929, alpha: 1) : .white
    })

    private var invoiceState: PaymentLinkInvoiceState {
        .init(status: model.invoice?.status, currency: model.invoice?.currency,
              balanceCents: model.outstandingCents, requestedBalanceCents: requestedBalanceCents)
    }

    @ViewBuilder
    private func handoff(at date: Date) -> some View {
        switch invoiceState {
        case .paid:
            Label {
                Text("Invoice paid").foregroundStyle(Theme.foreground)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            }
            .font(Theme.font(22, weight: .bold))
            .accessibilityIdentifier("invoice-payment-confirmed")
        case .changed:
            recovery("Invoice changed", message: "The balance or invoice status has changed. Use a new link for the current balance.")
        case .ready:
            switch PaymentLinkPresentation(link: payLink, at: date) {
            case .ready(let url, let expiration):
                if let image = PaymentLinkPresentation.ready(url, expiresAt: expiration).code(from: renderedCode) {
                    // Paper 39C: the code on a 240 card in the light tone, 24 radius, 4 clear of the title block.
                    Image(uiImage: UIImage(cgImage: image))
                        .interpolation(.none).resizable().scaledToFit()
                        // The code's own white ground takes the card's tone.
                        .blendMode(.multiply)
                        .frame(width: 192, height: 192)
                        .frame(width: 240, height: 240)
                        .background(Self.codeCard, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Payment QR code")
                        .accessibilityHint("The customer scans this with their phone camera")
                        .accessibilityIdentifier("invoice-payment-qr")
                } else if renderedCode?.url == url {
                    // Drawn, and the link is too long to be a code.
                    Text("Share the secure link to open checkout on the customer’s phone.")
                        .font(Theme.font(15)).foregroundStyle(Theme.muted)
                } else {
                    // Still drawing: the card holds the code's place, so nothing below it moves.
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Self.codeCard)
                        .frame(width: 240, height: 240)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
                // Paper 39C: the caption as wide as the code, then the waiting line with its spinner.
                Text(linkByText
                     ? "Tap below to text or share this checkout link. The code also works in person."
                     : "Ask the customer to scan with their phone camera")
                    .font(Theme.font(15)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 240)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                        .accessibilityHidden(true)
                    Text("Waiting for payment")
                        .font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copiedURL = url
                } label: {
                    Text(copiedURL == url ? "Link copied" : "Copy link")
                        .paperButton(.secondary, tone: .quiet, fills: true)
                }
                .buttonStyle(PressStyle())
                Text("Expires \(expiration.stampLabel())")
                    .font(Theme.font(12)).foregroundStyle(Theme.subtle)
            case .expired:
                recovery("Payment link expired", message: "Create a new secure link before asking the customer to pay.")
            case .unavailable:
                recovery("Payment link unavailable", message: "Create a new secure link to continue.")
            }
        }
    }

    /// Paper 39C: "Text the link instead" on the quiet fill, the words alone in 16 Semibold, 50 tall.
    /// Only while the link can still be paid.
    @ViewBuilder
    private func shareBar(at date: Date) -> some View {
        if model.loadError == nil, !model.isLoading, model.historyComplete,
           model.paymentTotalCents == model.invoice?.amountPaid, invoiceState == .ready,
           case .ready(let url, _) = PaymentLinkPresentation(link: payLink, at: date) {
            ShareLink(item: url) {
                Text(linkByText ? "Text payment link" : "Share payment link")
                    .paperButton(.commit, tone: linkByText ? .ink : .quiet, fills: true)
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("share-invoice-payment-link")
            .paperActionBarGround(maxWidth: 520)
        }
    }

    private func recovery(_ title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(Theme.font(22, weight: .bold))
            Text(message).font(Theme.font(15)).foregroundStyle(Theme.muted)
            PrimaryButton(title: "Create new payment link", busy: isCreating, action: onCreate)
                .disabled(!canCreate)
            // A disabled commit says why (design.thorbis.com "Disabled needs a reason").
            if !canCreate && !isCreating {
                Text(model.collectBlockedReason ?? "Your role can't create payment links. Ask your office to send one.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
