import SwiftUI

private struct SavedWorkReviewReturnKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}
extension EnvironmentValues {
    var savedWorkReviewReturnToRoot: (@MainActor () -> Void)? {
        get { self[SavedWorkReviewReturnKey.self] }
        set { self[SavedWorkReviewReturnKey.self] = newValue }
    }
}

/// One staff review of the existing command and media queues, grouped by job.
struct SavedWorkReviewView: View {
    let scope: SavedWorkScope
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var outbox: FieldOutbox
    @EnvironmentObject private var media: PendingMediaStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var path = NavigationPath()
    @State private var discardID: DiscardRequest?
    @State private var work: Task<Void, Never>?
    @State private var workID: UUID?
    @State private var detent: PresentationDetent = .large

    /// The refused or stuck change a discard confirmation is about. Only its id is kept.
    private struct DiscardRequest: Identifiable {
        let id: String
        /// False for a change the server never answered for: it may have it already.
        var refused = true
    }

    /// Paper 73B pins the two answers under the list. Large type and landscape keep them in the
    /// scrolling content so the list stays in reach.
    private var pinsActions: Bool { !typeSize.isAccessibilitySize && verticalSizeClass != .compact }
    /// A payment recorded on this phone and still waiting to reach the server.
    private var hasQueuedPayment: Bool {
        outbox.entries.contains { entry in
            guard entry.actorId == scope.actorID, entry.organizationId == scope.organizationID else { return false }
            if case .payment = entry.action { return true }
            return false
        }
    }

    private var current: Bool { scope.isCurrent(session: session, api: api, media: media, outbox: outbox) }
    private var editable: Bool { scope.canEdit(session: session, api: api, media: media, outbox: outbox) }
    private var busy: Bool { work != nil || outbox.syncing || media.uploadingID != nil }
    private var snapshot: SavedWorkSnapshot {
        .make(scope: scope, entries: outbox.entries, media: media.items, mediaErrors: media.errors,
              unverifiedMediaIDs: media.unverifiedIDs, uploadingMediaID: media.uploadingID,
              commandsSyncing: outbox.syncing, jobs: store.jobs, listingWarning: media.storageWarning ?? outbox.storageWarning,
              photosToSend: outbox.photosToSend)
    }

    var body: some View {
        Group {
            if current {
                NavigationStack(path: $path) {
                    review
                        .navigationTitle("Saved on this phone")
                        .navigationBarTitleDisplayMode(.inline)
                        .paperDestinations()
                        .toolbar {
                            // Paper 73A/73B: the 34 Bold heading sits in the content, so the bar
                            // shows no words. The title stays set for VoiceOver and the tests.
                            ThorbisToolbarItem(placement: .principal) {
                                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                            }
                            // Paper 73A/73B: the back circle alone at the leading edge; "Keep working"
                            // under the list is the other way out.
                            ThorbisToolbarItem(placement: .topBarLeading) {
                                PaperCircleButton(symbol: "xmark", label: "Close", size: 44, fill: Theme.card) { close() }
                                    .accessibilityIdentifier("saved-work-done")
                            }
                        }
                }
                .environment(\.savedWorkReviewReturnToRoot, {
                    guard current else { close(); return }
                    path = NavigationPath()
                })
            } else {
                Color.clear.task { close() }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .paperPageGround()
        .presentationDragIndicator(.visible)
        .onChange(of: current) { _, valid in if !valid { discardID = nil; close() } }
        .onChange(of: editable) { _, allowed in
            if !allowed { discardID = nil; cancelWork() }
        }
        .onDisappear { cancelWork() }
        #if DEBUG
        // `--paper-preview-saved-work-from-question` counts the sample access change from here. The
        // confirm below watches the same id and presents its cover when it is set.
        .onChange(of: discardID?.id) { _, id in if id != nil { PaperPreview.savedWorkDiscardQuestionOpened = true } }
        #endif
        // Paper P4 Confirm: the question, what happens, then Cancel beside the red "Discard".
        .thorbisConfirm(item: $discardID,
                        title: { _ in "Discard saved change?" },
                        message: { request in
                            request.refused
                                ? "Only this phone's refused change is removed. The server stays unchanged; later eligible changes can retry."
                                : OutboxRetry.discardWarning
                        },
                        actions: { request in
                            [ThorbisConfirmAction("Discard", role: .destructive) {
                                _ = scope.discardCommand(request.id, session: session, api: api, media: media, outbox: outbox)
                            }]
                        })
    }

    private var review: some View {
        let state = snapshot
        let attention = state.attentionCount
        let total = state.totalCount
        // An empty list can also mean a sync is finishing or storage could not be read.
        let empty = !state.hasPendingWork && !busy
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Paper 73A / 73B: a 34 Bold heading and one 15 muted line that counts. Items
                // needing attention (refused, stuck, or failed media) lead.
                PaperPageTitle(title: attention > 0 ? "Needs your attention" : "Saved on this phone",
                               subtitle: attention > 0 ? "\(attention) \(attention == 1 ? "item needs" : "items need") attention"
                                   : (total > 0 ? "\(total) \(total == 1 ? "thing" : "things") waiting to send"
                                                : (empty ? nil : "Review saved changes, photos and scans by job.")),
                               columnInset: PaperCardMetrics.margin)
                    .padding(.bottom, 4)
                if !pinsActions && !empty {
                    actionButtons(showSync: true).padding(.top, 12)
                }
                Group {
                    if session.isOffline {
                        Label("Offline · work stays saved on this phone", systemImage: "wifi.slash")
                            .font(Theme.font(14)).foregroundStyle(Theme.muted)
                            .padding(.top, 12)
                    } else if busy {
                        Label("Syncing saved work", systemImage: "arrow.triangle.2.circlepath")
                            .font(Theme.font(14)).foregroundStyle(Theme.muted)
                            .padding(.top, 12)
                    } else if !editable {
                        Group {
                            if state.groups.contains(where: { group in
                                group.rows.contains { $0.state.checksNoteOnly && canRecover($0) }
                            }) {
                                Text("You can check or discard your own unconfirmed notes. Other changes are read-only.")
                            } else {
                                Text("You can review saved work. Your current access doesn't allow retrying or discarding changes.")
                            }
                        }
                        .font(Theme.font(14)).foregroundStyle(Theme.muted)
                        .padding(.top, 12)
                    }
                    if let warning = outbox.storageWarning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(Theme.font(14)).foregroundStyle(Theme.foreground)
                            .padding(.top, 12)
                    } else if state.hasListingWarning {
                        Label("The list may be incomplete. Saved work has not been cleared.", systemImage: "exclamationmark.triangle")
                            .font(Theme.font(14)).foregroundStyle(Theme.foreground)
                            .padding(.top, 12)
                    }
                    #if DEBUG
                    if PaperPreview.showSavedWorkControls { SavedWorkPreviewControls().padding(.top, 12) }
                    #endif
                }
                .padding(.horizontal, 4)
                if empty {
                    PaperEmptyState(symbol: "tray", title: "Nothing waiting to send",
                                    message: "Changes, photos and scans saved for this workspace will appear here.",
                                    prominent: true)
                        .accessibilityIdentifier("saved-work-empty")
                    if !pinsActions { actionButtons(showSync: false) }
                } else if state.groups.isEmpty && busy {
                    Text("Waiting for the current sync to finish.")
                        .font(Theme.font(15)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 4).padding(.top, 12)
                        .accessibilityIdentifier("saved-work-empty")
                }
                // One card per job (radius 20, 12 apart), its name on top, the saved items under it.
                ForEach(state.groups) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        groupHeader(group)
                            .padding(.horizontal, PaperCardMetrics.inset).padding(.top, 14).padding(.bottom, 4)
                        ForEach(group.rows) { row in
                            WellDivider()
                            workRow(row)
                                .padding(.horizontal, PaperCardMetrics.inset)
                        }
                        if group.rows.contains(where: \.isMedia) {
                            Text("For previews, tags and file retries, open this job's Photos tab.")
                                .font(Theme.font(13)).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, PaperCardMetrics.inset).padding(.bottom, 12)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panelBackground()
                    .padding(.top, 12)
                }
                // Paper's footnote under the list. Left out while a payment recorded on this phone
                // is still waiting here, so the line never contradicts the list above it.
                if total > 0 && !hasQueuedPayment {
                    Text(attention > 0 ? "Money never moves while you are offline." : "Payments are never taken while you are offline.")
                        .font(Theme.font(14)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4).padding(.top, 12)
                }
            }
            .padding(.horizontal, PaperCardMetrics.margin).padding(.bottom, 24)
            .frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("saved-work-review")
        .accessibilityValue("\(total) items listed")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinsActions {
                actionButtons(showSync: !empty)
                    .paperActionBarGround(Theme.canvas, maxWidth: 720)
            }
        }
        .background(Theme.canvas).foregroundStyle(Theme.foreground)
    }

    /// Paper 73B's two answers: "Send now" on the ink commit (when items exist), "Keep working" on the quiet pill under it.
    private func actionButtons(showSync: Bool) -> some View {
        let sendReason: String? = !editable ? "Your role can\u{2019}t retry saved changes."
            : (session.isOffline ? "Sending needs signal." : nil)
        return VStack(spacing: 8) {
            if showSync {
                Button { startSync() } label: {
                    ZStack {
                        Text("Send now")
                        if busy { HStack { ProgressView(); Spacer() } }
                    }
                    .inkCommit()
                }
                .buttonStyle(PressStyle())
                .disabled(!editable || session.isOffline || busy)
                .accessibilityHint(sendReason ?? "")
                .accessibilityIdentifier("saved-work-sync")
                if let sendReason, !busy {
                    Text(sendReason).font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            Button { close() } label: {
                Text("Keep working").paperButton(.commit, tone: showSync ? .quiet : .ink, fills: true)
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("saved-work-keep-working")
        }
    }

    /// Changes the server refused: what "could not be saved" counts.
    private func rejectedCount(_ state: SavedWorkSnapshot) -> Int {
        var count = 0
        for group in state.groups {
            for row in group.rows {
                if case .rejected = row.state { count += 1 }
            }
        }
        return count
    }

    @ViewBuilder private func groupHeader(_ group: SavedWorkGroup) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) { jobTitle(group); openJob(group) }
        } else {
            HStack(alignment: .top, spacing: 12) { jobTitle(group); Spacer(minLength: 8); openJob(group) }
        }
    }
    private func jobTitle(_ group: SavedWorkGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(group.title).font(Theme.font(16, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(group.shortReference).font(Theme.monoFont(13)).foregroundStyle(Theme.muted)
        }
    }
    @ViewBuilder
    private func openJob(_ group: SavedWorkGroup) -> some View {
        if group.jobID != OutboxEntry.organizationRecord { openJobLink(group) }
    }
    private func openJobLink(_ group: SavedWorkGroup) -> some View {
        NavigationLink(value: PaperRoute.job(group.jobID)) {
            HStack(spacing: 6) {
                Text("Open job")
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium))
            }
            .font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.brandText)
            .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .accessibilityLabel("Open job, \(group.title), \(group.shortReference)")
        .accessibilityIdentifier("saved-work-open-\(group.jobID)")
    }
    private func workRow(_ row: SavedWorkRow) -> some View {
        let refused = row.state.isRefused
        // Paper 73B: the words lead (no mark) and a waiting item's state trails as one 14 Medium
        // word. An item that needs review keeps its state and reason under the title (Paper 73A).
        let trailing = !row.state.needsReview && !typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(Theme.font(16, weight: .medium))
                    if row.state.needsReview {
                        Text(row.state.title).font(Theme.font(14)).foregroundStyle(Theme.muted)
                    } else if !trailing {
                        statusWord(row)
                    }
                    if let reason = row.state.reason {
                        Text(reason).font(Theme.font(14)).foregroundStyle(refused ? Theme.foreground : Theme.muted)
                    }
                    Text(row.date.stampLabel()).font(Theme.monoFont(13)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if trailing { statusWord(row) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityValue((row.isMedia ? "Captured " : "Saved ") + row.date.stampLabel())
            if row.state.canRecover {
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) { recoveryButtons(row) }
                    } else {
                        HStack(spacing: 8) { recoveryButtons(row) }
                    }
                }
                .disabled(!canRecover(row) || busy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("saved-work-\(row.id)")
    }

    /// A waiting item's state in Paper 73B's words: "Sending" in the brand's text colour while it
    /// goes, "Waiting for signal" in the warning tone with no connection, otherwise its own state.
    private func statusWord(_ row: SavedWorkRow) -> some View {
        let sending = row.state == .uploading
        let waits: Bool = switch row.state {
        case .waitingToSync, .waitingForPhotos, .waitingToUpload: true
        default: false
        }
        let noSignal = session.isOffline && waits
        let word = sending ? "Sending" : (noSignal ? "Waiting for signal" : row.state.title)
        return Text(word).font(Theme.font(14, weight: .medium))
            .foregroundStyle(sending || noSignal ? Theme.foreground : Theme.muted)
    }

    private func canRecover(_ row: SavedWorkRow) -> Bool {
        if row.state.checksNoteOnly {
            return scope.canCheckNote(row.originalID, session: session, api: api, media: media, outbox: outbox)
        }
        return editable
    }

    private func checkNote(_ id: String) {
        guard !busy, !session.isOffline,
              scope.canCheckNote(id, session: session, api: api, media: media, outbox: outbox) else { return }
        let operation = UUID(); workID = operation
        work = Task { @MainActor in
            defer { finishWork(operation) }
            await session.revalidate()
            guard !Task.isCancelled else { return }
            await scope.checkNote(id, session: session, api: api, media: media, outbox: outbox)
        }
    }

    /// Paper 73A: the two answers as pills, the quieter one on the field fill.
    @ViewBuilder private func recoveryButtons(_ row: SavedWorkRow) -> some View {
        Button {
            if row.state.checksNoteOnly { checkNote(row.originalID) }
            else { retryCommand(row.originalID) }
        } label: {
            Text(row.state.checksNoteOnly ? "Check again" : "Retry").paperButton(.secondary, tone: .quiet)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(row.state.checksNoteOnly ? "Check delivery of \(row.title) again" : "Retry \(row.title)")
        .accessibilityIdentifier("saved-work-retry-\(row.originalID)")
        .disabled(row.state.checksNoteOnly && session.isOffline)
        Button(role: .destructive) { if canRecover(row) { discardID = DiscardRequest(id: row.originalID, refused: row.state.isRefused) } } label: {
            Text("Discard").paperButton(.secondary, tone: .dangerQuiet)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Discard \(row.title)")
        .accessibilityIdentifier("saved-work-dismiss-\(row.originalID)")
    }

    private func retryCommand(_ id: String) {
        guard scope.retryCommand(id, session: session, api: api, media: media, outbox: outbox) else { return }
        if !session.isOffline { startSync() }
    }
    private func startSync() {
        guard current, editable, !session.isOffline, !busy else { return }
        let id = UUID(); workID = id
        work = Task { @MainActor in
            await session.revalidate()
            guard current, editable, !session.isOffline, !Task.isCancelled else { finishWork(id); return }
            // The person asked, so work held back after a server failure is tried without its wait.
            // Every photo here is about to be tried again, a refused one too, so its job's completion
            // waits for the second pass.
            let held = Set(media.items.filter(\.isJobPhoto).map(\.jobID))
            await outbox.drain(api: api, useCommandEndpoint: session.isFeatureOn("offline_sync"), retryNow: true,
                               holding: held, canSend: {
                scope.canEdit(session: session, api: api, media: media, outbox: outbox) && !session.isOffline
            })
            guard current, editable, !session.isOffline, !Task.isCancelled else { finishWork(id); return }
            // The files, then a completion that waited for them. What failed just now keeps its wait.
            let allowed: @MainActor () -> Bool = { scope.canEdit(session: session, api: api, media: media, outbox: outbox) && !session.isOffline }
            await outbox.drain(after: media, api: api, useCommandEndpoint: session.isFeatureOn("offline_sync"), askNow: held,
                               canUpload: allowed, canSend: allowed)
            finishWork(id)
        }
    }
    private func finishWork(_ id: UUID) { if workID == id { workID = nil; work = nil } }
    private func cancelWork() { work?.cancel(); work = nil; workID = nil }
    private func close() { cancelWork(); discardID = nil; dismiss() }
}
