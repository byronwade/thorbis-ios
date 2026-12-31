import SwiftUI
import ImageIO
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import VisionKit
import AVFoundation

private struct JobMediaReadScope: Hashable {
    let actor: String
    let organization: String
    let job: String
    let sessionGeneration: UUID
    let authorityRevision: UUID
    let policy: Int
    let requestGeneration: UUID
    let origin: String
}

private struct JobMediaPageValidationError: LocalizedError {
    var errorDescription: String? { "Media could not be verified. Refresh this job and try again." }
}

enum JobMediaPageIntegrity {
    static func validate(_ page: JobMediaPage, jobID: String, organizationID: String, seen: Set<String>, existing: [MediaAssetRecord] = []) throws {
        let prior = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard Set(page.items.map(\.id)).count == page.items.count,
              page.items.allSatisfy({ $0.jobId == jobID && $0.organizationId == organizationID && !$0.archived && (prior[$0.id] == nil || prior[$0.id] == $0) }),
              page.nextCursor.map({ !$0.isEmpty && !seen.contains($0) }) ?? true else {
            throw JobMediaPageValidationError()
        }
    }
}

/// A capture the job screen's toolkit asked for (Photo, Scan, Measure). The media screen opens it
/// once, as soon as its capture context is ready, then clears the request.
enum JobMediaLaunch: Equatable {
    /// The camera, filing the photo under this stage ("Before", "After") when given.
    case camera(stage: String?)
    case scan
    case measure
}

struct JobMediaView: View {
    let jobID: String
    /// One-shot capture request from the job screen; nil leaves the screen as it opens today.
    var launch: Binding<JobMediaLaunch?> = .constant(nil)
    /// Opens a photo the office added on the web; the job screen owns that page.
    var openWebPhoto: (LegacyCustomerPhoto) -> Void = { _ in }
    @EnvironmentObject var api: APIClient
    @EnvironmentObject var session: SessionController
    @EnvironmentObject var pendingMedia: PendingMediaStore
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var records: [MediaAssetRecord] = []
    @State private var sourceScope: JobMediaReadScope?
    @State private var nextCursor: String?
    @State private var seenCursors = Set<String>()
    @State private var pageRequest = UUID()
    @State private var loadingMore = false
    @State private var pageError: String?
    @State private var pageErrorScope: JobMediaReadScope?
    @State private var retryPage = false
    /// Photos the office added on the web, and the scope they were read in.
    @State private var webPhotos: [JobPhotoRecord] = []
    @State private var webPhotosScope: JobMediaReadScope?
    @State private var webPhotosFailed = false
    @State private var previewScope: JobMediaReadScope?
    @State private var previewRecord: MediaAssetRecord?
    @State private var selection: PhotosPickerItem?
    /// What the library picker returned: as many photos and videos as were chosen, in order.
    @State private var librarySelection: [PhotosPickerItem] = []
    /// "Adding 3 of 12…" while a pick is being read and saved to the phone.
    @State private var importLine: String?
    /// What happened to the last pick, when something was left out or cut short.
    @State private var importNotice: String?
    @State private var selectedData: Data?
    @State private var selectedMime = "image/jpeg"
    @State private var selectedFilename = "photo.jpg"
    @State private var clientAssetID = UUID().uuidString
    @State private var selectedCapturedAt = Date()
    @State private var captureContext: PendingMediaStore.CaptureContext?
    @State private var captureGeneration: UUID?
    @State private var captureOrigin: String?
    @State private var loading = true
    /// Bumped by pull-to-refresh so thumbnails that failed to download try again.
    @State private var thumbnailAttempt = 0
    /// Presentation-scoped epoch shared across grid tiles so scroll recycling hits `MediaThumbnailCache`.
    @State private var thumbnailEpoch = UUID()
    /// A server change in flight (tag, archive, a file being prepared). Never blocks the camera.
    @State private var busy = false
    /// Uploads running in the background. Capture, tagging and launch never wait on this.
    @State private var sends = MediaSendTurn()
    @State private var error: String?
    @StateObject private var preview = DocumentPreviewController()
    @State private var importDocument = false
    @State private var showLibrary = false
    /// Camera access is off in Settings; the notice above the capture buttons says so.
    @State private var cameraDenied = false
    @State private var showScanner = false
    @State private var showLegacyRecovery = false
    /// Markup opened from the "just taken" suggestion.
    @State private var captureMarkup: PhotoMarkupTarget?
    /// The bounded JPEG last saved from the camera or library, offered for markup.
    @State private var justCaptured: PhotoMarkupTarget?
    @State private var showMeasure = false
    /// A short clip (60 s at most) recorded with the system camera, filed under Documents.
    @State private var showVideo = false
    @State private var videoNotice: String?
    /// Paper 21W "Add document": the sheet, and the source picked in it (opened once the sheet has gone).
    @State private var showAddDocument = false
    @State private var pendingDocumentSource: (() -> Void)?
    /// The stage the quick tag step preselects ("Before", "After", "Other"). Paper 21C.
    @State private var stage = "Before"
    @State private var filter: MediaFilter = .all
    @State private var capture: MediaCaptureRequest?
    @State private var viewer: MediaViewerStart?
    @State private var showCompare = false
    @State private var selecting = false
    @State private var picked = Set<String>()
    @State private var confirmBulkArchive = false
    @State private var shareFiles: MediaShareFiles?
    @State private var contentWidth: CGFloat = 353
    #if DEBUG
    @State private var previewStateApplied = false
    #endif

    /// Photos taken but not yet confirmed by the server; kept on disk until they are.
    private var currentPendingContext: PendingMediaStore.CaptureContext? {
        guard let scope = readScope else { return nil }
        return pendingMedia.captureContext(matching: PendingMediaScope(actorID: scope.actor, organizationID: scope.organization, origin: scope.origin))
    }
    private var waiting: [PendingMedia] {
        guard currentPendingContext != nil else { return [] }
        return pendingMedia.items.filter { $0.jobID == jobID && !$0.isSignature }
    }
    private var canShowSelection: Bool {
        guard let captureContext, let currentPendingContext else { return false }
        return captureContext == currentPendingContext && captureGeneration == api.requestGeneration && captureOrigin == api.normalizedOrigin
    }
    private var readScope: JobMediaReadScope? {
        guard session.can("job.view", feature: "jobs"), let actor = session.user?.id,
              let organization = session.activeOrganization?.id, let policy = session.policyVersion,
              let origin = api.normalizedOrigin else { return nil }
        return JobMediaReadScope(actor: actor, organization: organization, job: jobID,
                                 sessionGeneration: session.generation, authorityRevision: session.recheckRevision,
                                 policy: policy, requestGeneration: api.requestGeneration, origin: origin)
    }
    private var visible: [MediaAssetRecord] {
        guard let scope = readScope, scope == sourceScope else { return [] }
        return JobWebPhotos.withoutCopies(records.filter { !$0.archived && !$0.isSignature }, web: shownWebPhotos)
    }
    private var shownWebPhotos: [JobPhotoRecord] {
        guard let scope = readScope, scope == webPhotosScope else { return [] }
        return webPhotos
    }
    private var hasMore: Bool { readScope != nil && readScope == sourceScope && nextCursor != nil }
    private var previewIsCurrent: Bool {
        guard let scope = readScope, previewScope == scope, sourceScope == scope, let record = previewRecord else { return false }
        return records.contains(record)
    }
    private var allPhotos: [MediaAssetRecord] { visible.filter { $0.kind == "photo" } }
    private var photos: [MediaAssetRecord] { allPhotos.filter { matches($0.tags) } }
    private var documents: [MediaAssetRecord] { visible.filter { $0.kind != "photo" } }
    private var waitingPhotos: [PendingMedia] { waiting.filter { $0.kind == "photo" && matches($0.tags) } }
    private var waitingDocuments: [PendingMedia] { waiting.filter { $0.kind != "photo" } }
    private var storedPhotos: [MediaAssetRecord] { photos.filter { $0.uploadState == "stored" } }
    private var befores: [MediaAssetRecord] { allPhotos.filter { $0.uploadState == "stored" && $0.tags.contains("Before") } }
    private var afters: [MediaAssetRecord] { allPhotos.filter { $0.uploadState == "stored" && $0.tags.contains("After") } }
    private var showsPhotos: Bool { filter != .documents }
    private var showsDocuments: Bool { filter == .all || filter == .documents }
    private var canAdd: Bool { session.can("job.edit", feature: "jobs") }
    private var pickedRecords: [MediaAssetRecord] { storedPhotos.filter { picked.contains($0.id) } }

    private func matches(_ tags: [String]) -> Bool {
        switch filter {
        case .before: tags.contains("Before")
        case .after: tags.contains("After")
        case .untagged: !tags.contains("Before") && !tags.contains("After")
        case .all, .documents: true
        }
    }

    /// Camera, scanner, measure and video availability. The simulator has none; a DEBUG screenshot
    /// flag shows the full bar so it can be reviewed.
    private var tools: (camera: Bool, scan: Bool, measure: Bool, video: Bool) {
        #if DEBUG
        if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-media-all-tools") { return (true, true, true, true) }
        #endif
        return (UIImagePickerController.isSourceTypeAvailable(.camera), VNDocumentCameraViewController.isSupported,
                SiteMeasure.isSupported, VideoCapture.isAvailable)
    }

    /// Photos screen (Paper 21A): "Add photo or video" and the scan circle, the count chips, a
    /// two-across grid with each photo's stage and upload state, then documents as rows.
    var body: some View {
        ScrollView {
            // Paper 21A: 16 between the add row, each day's grid and Documents; 12 above the chips.
            VStack(alignment: .leading, spacing: 16) {
                notices
                VStack(alignment: .leading, spacing: 12) {
                    addRow
                    selectorRow
                }
                if loading || (previewIsCurrent && preview.loading) { SkeletonRows(count: 2, inset: 0) }
                selectedFileRow
                importRow
                waitingSummary
                justCapturedRow
                emptyStates
                if showsPhotos { photoSections }
                if filter == .all && !selecting { webPhotoSection }
                if showsDocuments { documentSection }
                loadMoreRow
                // Paper 21A has no caption under the grid; only what happened to a clip is said.
                if canAdd, let videoNotice = videoNotice ?? pendingMedia.fallbackNotice {
                    Text(videoNotice).font(Theme.font(12)).foregroundStyle(Theme.muted).padding(.top, 4)
                        .accessibilityIdentifier("job-media-video-notice")
                }
            }
            // Paper v2: cards and tiles sit 16 in from the screen's edges.
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - 16 * 2 } action: { contentWidth = $0 }
        }
        .foregroundStyle(Theme.foreground)
        .background(Theme.canvas)
        .safeAreaInset(edge: .bottom) {
            if selecting { selectionBar }
        }
        .sheet(isPresented: $showLegacyRecovery) { SheetSurface {
            LegacyMediaRecoveryView(jobID: jobID, workspaceName: session.activeOrganization?.name ?? "Current workspace")
        } }
        .sheet(isPresented: $showAddDocument, onDismiss: { pendingDocumentSource?(); pendingDocumentSource = nil }) { SheetSurface {
            MediaAddDocumentSheet(jobNumber: "JOB-\(RecordReference.tail(jobID))", canScan: tools.scan,
                                  limitNote: MediaUploadWords.documentLimitNote(MediaLargeUploads.answer(origin: api.normalizedOrigin))) { source in
                switch source {
                case .scan: pendingDocumentSource = { showScanner = true }
                case .photos: pendingDocumentSource = { showLibrary = true }
                case .files: pendingDocumentSource = { importDocument = true }
                }
                showAddDocument = false
            }
        } }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScanner(byteLimit: MediaLimits.uploadLimit(kind: "document", large: largeAllowed)) { pdf in
                showScanner = false
                guard let pdf else { return }
                do {
                    let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
                    if pdf.count > MediaLimits.singleUploadBytes {
                        // A long scan: over the quick-add step's 8 MB, so it goes straight to the queue.
                        try queueFile(pdf, mime: "application/pdf", filename: "scan-\(stamp).pdf")
                        error = nil
                        Task { await retryWaiting() }
                    } else {
                        try select(pdf, mime: "application/pdf", filename: "scan-\(stamp).pdf")
                        enqueueSelection()
                    }
                } catch { self.error = error.localizedDescription }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showVideo) {
            VideoCapture { url in
                showVideo = false
                guard let url else { return }
                Task { await addVideo(url) }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $capture) { request in
            MediaCaptureFlow(request: request, file: { data, tags, caption in
                try filePhoto(data, tags: tags, caption: caption)
            }, fileMarkup: { image, tags in
                try enqueueDerived(image, tags: tags, caption: "Marked up", prefix: "markup")
            }, onStage: { stage = $0 }, onClose: { capture = nil })
        }
        .fullScreenCover(item: $viewer) { start in
            MediaPhotoViewer(records: storedPhotos, start: start.id, canEdit: canAdd, currentUserID: session.user?.id,
                             load: { try await download($0) },
                             retag: { await retag($0, $1) },
                             archive: { await archive([$0]) },
                             recaption: { await recaption($0, $1) },
                             fileMarkup: { image, tags in try enqueueDerived(image, tags: tags, caption: "Marked up", prefix: "markup") },
                             onClose: { viewer = nil })
        }
        .fullScreenCover(isPresented: $showCompare) {
            MediaCompareView(befores: befores, afters: afters, load: { try await download($0) }) { showCompare = false }
        }
        .task(id: readScope) {
            if captureContext == nil {
                captureContext = pendingMedia.captureContext
                captureGeneration = api.requestGeneration
                captureOrigin = api.normalizedOrigin
            }
            pendingMedia.reload()
            consumeLaunch()
            await load()
            if readScope != nil && !waiting.isEmpty { await retryWaiting() }
            #if DEBUG
            applyPreviewState()
            #endif
        }
        .onChange(of: launch.wrappedValue) { _, _ in consumeLaunch() }
        .refreshable { thumbnailAttempt += 1; await load() }
        .task(id: selection) {
            guard !Task.isCancelled, let item = selection, let scope = readScope, canAdd else { return }
            busy = true
            defer {
                if selection == item, scope == readScope, !Task.isCancelled {
                    busy = false
                    selection = nil
                }
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
                guard !Task.isCancelled, selection == item, scope == readScope, canAdd else { return }
                let prepared = await Task.detached(priority: .userInitiated) {
                    Self.jpeg(from: data)
                }.value
                guard !Task.isCancelled, selection == item, scope == readScope, canAdd else { return }
                if prepared.isImage {
                    // A library photo goes through the same quick tag step as a new one.
                    guard let jpeg = prepared.data else { throw MediaSelectionError.tooLarge }
                    capture = MediaCaptureRequest(mode: .library, stage: stage, held: jpeg)
                } else {
                    let type = item.supportedContentTypes.first ?? .jpeg
                    try select(data, mime: type.preferredMIMEType ?? "image/jpeg", filename: "photo." + (type.preferredFilenameExtension ?? "jpg"))
                    enqueueSelection()
                }
            } catch {
                guard !Task.isCancelled, selection == item, scope == readScope else { return }
                self.error = error.localizedDescription
            }
        }
        .onChange(of: librarySelection) { _, items in
            guard !items.isEmpty else { return }
            librarySelection = []
            Task { await importLibrary(items) }
        }
        // As many photos and videos as the tech wants, kept in the order they tapped them.
        .photosPicker(isPresented: $showLibrary, selection: $librarySelection, selectionBehavior: .ordered,
                      matching: .any(of: [.images, .videos]))
        .fileImporter(isPresented: $importDocument, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            do { let urls = try result.get(); Task { await importDocuments(urls) } } catch { self.error = error.localizedDescription }
        }
        // Documents and clips keep the system preview.
        .sheet(isPresented: Binding(get: { previewIsCurrent && preview.url != nil }, set: { if !$0 { preview.clear(); previewScope = nil; previewRecord = nil } })) {
            if previewIsCurrent, let file = preview.url {
                NativeDocumentPreview(url: file).accessibilityIdentifier("job-media-preview")
            }
        }
        .fullScreenCover(item: $captureMarkup) { target in
            markupCover(target, cancel: { captureMarkup = nil }) { captureMarkup = nil; justCaptured = nil }
        }
        .fullScreenCover(isPresented: $showMeasure) {
            SiteMeasureView(onSave: { image, caption in
                // A measurement is filed with no stage; tag it from the grid if it belongs to one.
                try enqueueDerived(image, tags: [], caption: caption, prefix: "measure")
                showMeasure = false
            }, onClose: { showMeasure = false })
        }
        .thorbisConfirm(pickedRecords.count == 1 ? "Remove this photo from the job?" : "Remove \(pickedRecords.count) photos from the job?",
                        message: "They’re archived, not erased: the office can still restore them.",
                        isPresented: $confirmBulkArchive,
                        actions: [ThorbisConfirmAction("Remove", role: .destructive) {
                            let chosen = pickedRecords
                            Task { if await archive(chosen) { endSelecting() } }
                        }])
        .sheet(item: $shareFiles) { files in
            MediaShareSheet(urls: files.urls) {
                for url in files.urls { try? FileManager.default.removeItem(at: url) }
                shareFiles = nil
            }
        }
        .onChange(of: readScope) { _, nextScope in
            selection = nil
            if nextScope == nil {
                thumbnailEpoch = UUID()
                capture = nil
            }
            preview.clear(); previewScope = nil; previewRecord = nil; busy = false; justCaptured = nil; captureMarkup = nil
            viewer = nil; showCompare = false; endSelecting()
        }
        .onChange(of: records) { _, _ in if !previewIsCurrent { preview.clear(); previewScope = nil; previewRecord = nil } }
        .onDisappear { selectedData = nil; justCaptured = nil; importNotice = nil; preview.clear() }
    }

    // MARK: Sections

    @ViewBuilder private var notices: some View {
        if let error = error ?? (previewIsCurrent ? preview.error : nil) {
            ErrorBanner(message: error, retry: selectedData == nil ? nil : { enqueueSelection() })
                .padding(.horizontal, -16)
        }
        if let pageError, let scope = readScope, pageErrorScope == scope {
            ErrorBanner(message: pageError) {
                if retryPage && hasMore { await loadMore() } else { await load() }
            }
        }
        if readScope == nil {
            Label("Photos and documents are unavailable with your current access.", systemImage: "lock")
                .font(Theme.font(14)).foregroundStyle(Theme.muted)
        }
        if currentPendingContext != nil, let warning = pendingMedia.storageWarning { ErrorBanner(message: warning) }
        if currentPendingContext != nil && pendingMedia.legacyCount > 0 {
            ErrorBanner(message: "Older photos remain on this phone. Check this job before choosing which photos to recover.")
            Button("Recover older photos") { showLegacyRecovery = true }
                .font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.brandText)
                .frame(minHeight: 44).disabled(!canAdd || busy)
        }
    }

    /// Owner 2026-11-21: decluttered. Paper 21A drew a second chip row here (All, Before, After,
    /// Documents) under Activity's own chips. A page keeps one chip row, so the stage is one
    /// "Show" control over the grid at every text size; the untagged warning stays beside it.
    @ViewBuilder private var selectorRow: some View {
        if readScope != nil && !(allPhotos.isEmpty && documents.isEmpty && waiting.isEmpty && shownWebPhotos.isEmpty && !hasMore) {
            let counts = photoCounts
            let documentCount = documents.count + waitingDocuments.count
            let large = dynamicTypeSize.isAccessibilitySize
            let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                ThorbisMenu(items: stageOptions(documentCount: documentCount).map { option in
                    ThorbisMenuItem(option.rawValue, isSelected: filter == option) {
                        filter = option
                        endSelecting()
                    }
                }, title: "Show", accessibilityLabel: "Show, \(filter.rawValue)") {
                    HStack(spacing: 6) {
                        Text("\(filter.rawValue) \u{00B7} \(stageCount(filter, counts: counts, documents: documentCount))")
                            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                        PaperIcon(.chevronDown, size: 12, color: Theme.muted).accessibilityHidden(true)
                    }
                    .choiceChip(isOn: true)
                }
                .accessibilityIdentifier("photo-filter-menu")
                if counts.untagged > 0 || filter == .untagged { untaggedChip(counts.untagged) }
                if !selecting && !befores.isEmpty && !afters.isEmpty {
                    Button { showCompare = true } label: {
                        Label("Compare", systemImage: "rectangle.split.2x1")
                            .choiceChip(isOn: false)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("job-media-compare-chip")
                }
                if !large { Spacer(minLength: 0) }
            }
        }
    }

    private func stageOptions(documentCount: Int) -> [MediaFilter] {
        var options: [MediaFilter] = [.all, .before, .after]
        if documentCount > 0 || filter == .documents { options.append(.documents) }
        if filter == .untagged { options.append(.untagged) }
        return options
    }

    private func stageCount(_ option: MediaFilter, counts: (all: Int, before: Int, after: Int, untagged: Int), documents: Int) -> Int {
        switch option {
        case .before: counts.before
        case .after: counts.after
        case .documents: documents
        case .untagged: counts.untagged
        default: counts.all
        }
    }

    /// Loaded photos by stage, the ones still on this phone included. Photos from the web have no
    /// stage and can't be given one here, so they count only toward all of them.
    private var photoCounts: (all: Int, before: Int, after: Int, untagged: Int) {
        let tags = allPhotos.map(\.tags) + waiting.filter { $0.kind == "photo" }.map(\.tags)
        let before = tags.filter { $0.contains("Before") }.count
        let after = tags.filter { $0.contains("After") }.count
        let untagged = tags.filter { !$0.contains("Before") && !$0.contains("After") }.count
        return (tags.count + shownWebPhotos.count, before, after, untagged)
    }

    /// "1 untagged": the warning chip; tapping it shows only the photos with no stage.
    private func untaggedChip(_ count: Int) -> some View {
        let chosen = filter == .untagged
        return Button {
            filter = chosen ? .all : .untagged
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Theme.warning).frame(width: 6, height: 6).accessibilityHidden(true)
                Text("\(count) untagged")
                    .monospacedDigit().lineLimit(1)
            }
            .choiceChip(isOn: chosen)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Untagged")
        .accessibilityValue("\(count)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("job-media-selector")
    }

    // MARK: Add

    /// Paper 21A: "Add photo or video" on a card pill with the scan circle beside it. The pill
    /// opens the ways to add (camera, several shots, video, a photo or PDF from this phone, measure).
    @ViewBuilder private var addRow: some View {
        if canAdd && !selecting {
            let available = tools
            VStack(alignment: .leading, spacing: 8) {
                if cameraDenied {
                    PermissionNotice(permission: .camera, purpose: "add photos to jobs", outer: 0)
                }
                HStack(spacing: 8) {
                    ThorbisMenu(items: addMenuItems(camera: available.camera, video: available.video, measure: available.measure),
                                title: "Add photo or video", accessibilityLabel: "Add photo or video", presentation: .sheet) {
                        HStack(spacing: 8) {
                            Image(systemName: "camera").font(.system(size: 17, weight: .medium)).accessibilityHidden(true)
                            Text("Add photo or video")
                                .multilineTextAlignment(.center)
                        }
                        .paperButton(.card, tone: .quiet, fills: true)
                    }
                    .accessibilityIdentifier("job-media-take-photo")
                    Button {
                        if available.scan { showScanner = true } else { importDocument = true }
                    } label: {
                        Image(systemName: "doc.viewfinder").font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Theme.foreground)
                            .frame(width: 48, height: 48)
                            .background(Theme.panel, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(available.scan ? "Scan or add document" : "Add document")
                    .accessibilityHint(available.scan ? "Scan a paper document into a PDF." : "Choose a PDF to add.")
                    .accessibilityIdentifier("job-media-scan")
                }
            }
        }
    }

    private func addMenuItems(camera: Bool, video: Bool, measure: Bool) -> [ThorbisMenuItem] {
        var items: [ThorbisMenuItem] = []
        if camera {
            items.append(ThorbisMenuItem("Take photo", icon: "camera") { openCamera(.single) })
            items.append(ThorbisMenuItem("Take several photos", icon: "square.stack.3d.down.right",
                                         subtitle: "The camera stays open. Tag them later.") { openCamera(.burst) })
        }
        if video {
            items.append(ThorbisMenuItem("Record video", icon: "video", subtitle: "Up to 60 seconds") { showVideo = true })
        }
        items.append(ThorbisMenuItem("Choose from library", icon: "photo.on.rectangle",
                                     subtitle: "As many photos and videos as you like", startsGroup: !items.isEmpty) { showLibrary = true })
        items.append(ThorbisMenuItem("Choose a PDF", icon: "doc") { importDocument = true })
        if measure {
            items.append(ThorbisMenuItem("Measure", icon: "ruler",
                                         subtitle: "Measure with the camera and add it as a photo") { showMeasure = true })
        }
        return items
    }

    @ViewBuilder private var selectedFileRow: some View {
        if let selectedData, canShowSelection {
            JobPanel {
                MediaDocumentRow(title: selectedFilename,
                                 detail: ByteCountFormatter.string(fromByteCount: Int64(selectedData.count), countStyle: .file) + " · not saved yet",
                                 state: .stored)
                    .overlay(alignment: .trailing) {
                        Button("Discard", role: .destructive) { self.selectedData = nil; selection = nil }
                            .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.destructive)
                            .frame(minWidth: 44, minHeight: 44).padding(.trailing, 12).disabled(busy)
                    }
            }
        }
    }

    /// One calm line for everything saved on this phone and not on the server yet.
    @ViewBuilder private var waitingSummary: some View {
        if !waiting.isEmpty {
            let failed = waiting.filter { if case .failed = MediaUploadState.of($0, in: pendingMedia) { true } else { false } }.count
            let offline = session.isOffline || waiting.contains { pendingMedia.waitingForConnection.contains($0.id) }
            JobPanel {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(waiting.count) saved on this phone").font(Theme.font(16, weight: .medium)).monospacedDigit()
                        Text(MediaQueue.line(waiting: waiting.map(\.id), sendingID: pendingMedia.uploadingID, failed: failed, offline: offline,
                                             percent: pendingMedia.uploadingID.flatMap { pendingMedia.progress[$0]?.percent },
                                             storageDown: waiting.contains { pendingMedia.waitingForStorage.contains($0.id) }))
                            .fixedSize(horizontal: false, vertical: true)
                            .font(Theme.font(14)).foregroundStyle(Theme.muted).monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    if pendingMedia.uploadingID == nil && !session.isOffline {
                        Button("Send now") { Task { await retryWaiting() } }
                            .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.foreground)
                            .padding(.horizontal, 16).frame(minHeight: 44)
                            .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                            .buttonStyle(PressStyle())
                            .disabled(sends.isSending || !canAdd)
                            .accessibilityIdentifier("job-media-send-now")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// A library pick being saved ("Adding 3 of 12…"), then what was left out or cut short.
    @ViewBuilder private var importRow: some View {
        if let importLine {
            JobPanel {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(importLine).font(Theme.font(16, weight: .medium)).monospacedDigit()
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 44)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("job-media-importing")
        } else if let importNotice {
            JobPanel {
                HStack(alignment: .center, spacing: 12) {
                    Text(importNotice).font(Theme.font(15)).foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("OK") { self.importNotice = nil }
                        .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.foreground)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                        .buttonStyle(PressStyle())
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .accessibilityIdentifier("job-media-import-notice")
        }
    }

    @ViewBuilder private var justCapturedRow: some View {
        if let justCaptured, canAdd, !selecting {
            JobPanel {
                HStack(spacing: 8) {
                    Button { captureMarkup = justCaptured } label: {
                        Label("Mark up the photo you just took", systemImage: "pencil.tip.crop.circle")
                            .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.foreground)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("markup-just-captured")
                    Button { self.justCaptured = nil } label: {
                        Image(systemName: "xmark").foregroundStyle(Theme.muted).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss markup suggestion")
                }
                .padding(.leading, 16).padding(.trailing, 6)
            }
        }
    }

    @ViewBuilder private var emptyStates: some View {
        // One empty state for the whole tab instead of two empty sections.
        if allPhotos.isEmpty && documents.isEmpty && waiting.isEmpty && shownWebPhotos.isEmpty && (currentPendingContext == nil || (pendingMedia.legacyCount == 0 && pendingMedia.storageWarning == nil)) && !loading && !hasMore && pageError == nil && readScope == sourceScope && readScope != nil {
            PaperEmptyState(symbol: "camera", title: "No photos yet",
                            message: canAdd ? "Take a before photo when you arrive. \(limitNote)" : nil)
        } else if !loading && showsPhotos && (!allPhotos.isEmpty || hasMore || !waiting.isEmpty) && photos.isEmpty && waitingPhotos.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(hasMore ? "No matches in loaded photos. More may be available." : "No matching photos").foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    Button("Show all photos") { filter = .all }.frame(minHeight: 44)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(hasMore ? "No matches in loaded photos. More may be available." : "No matching photos").foregroundStyle(Theme.muted)
                    Button("Show all photos") { filter = .all }.frame(minHeight: 44)
                }
            }
            .font(Theme.font(14))
            .tint(Theme.brandText)
            .frame(minHeight: 44)
            if hasMore {
                Button(loadingMore ? "Loading…" : "Load more") { Task { await loadMore() } }
                    .font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.brandText)
                    .frame(minHeight: 44).disabled(loadingMore || loading)
                    .accessibilityIdentifier("job-media-load-more-matches")
            }
        }
    }

    private var gridColumns: [GridItem] {
        let count = MediaGridMetrics.columns(width: contentWidth, accessibility: dynamicTypeSize.isAccessibilitySize)
        return Array(repeating: GridItem(.flexible(), spacing: MediaGridMetrics.spacing), count: count)
    }

    @ViewBuilder private var photoSections: some View {
        if !waitingPhotos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                JobPanelLabel(title: "On this phone", count: "\(waitingPhotos.count)")
                LazyVGrid(columns: gridColumns, spacing: MediaGridMetrics.spacing) {
                    ForEach(waitingPhotos) { media in pendingTile(media) }
                }
            }
        }
        if !photos.isEmpty {
            let groups = JobPhotoDateGroups.group(photos, calendar: calendar)
            ForEach(Array(groups.enumerated()), id: \.element.day) { index, group in
                VStack(alignment: .leading, spacing: 8) {
                    photoGroupLabel(group, first: index == 0)
                    LazyVGrid(columns: gridColumns, spacing: MediaGridMetrics.spacing) {
                        ForEach(group.photos) { record in recordTile(record) }
                    }
                }
            }
        }
    }

    /// What the office added on the web, on its own under the phone's photos: they can be opened,
    /// not tagged or archived.
    @ViewBuilder private var webPhotoSection: some View {
        let shown = shownWebPhotos
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                JobPanelLabel(title: "Added on the web", count: "\(shown.count)")
                LazyVGrid(columns: gridColumns, spacing: MediaGridMetrics.spacing) {
                    ForEach(shown) { photo in webPhotoTile(photo) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("job-media-web-photos")
        }
        if webPhotosFailed {
            ErrorBanner(message: "Photos added on the web couldn\u{2019}t be loaded.") {
                if let scope = readScope { await loadWebPhotos(scope) }
            }
            .padding(.horizontal, -16)
        }
    }

    private func webPhotoTile(_ photo: JobPhotoRecord) -> some View {
        Button { openWebPhoto(LegacyCustomerPhoto(record: photo, jobID: jobID)) } label: {
            MediaTile(stage: nil, state: .stored) { LegacyCustomerThumbnail(record: photo, jobID: jobID) }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Photo added on the web")
        .accessibilityValue(JobFiltering.date(photo.createdAt).map { photoDayLabel($0) } ?? "")
        .accessibilityIdentifier("job-media-web-photo-\(photo.id)")
    }

    private func photoGroupLabel(_ group: JobPhotoDateGroups.Group, first: Bool) -> some View {
        let day = group.day.map { calendar.isDateInToday($0) ? "Today" : photoDayLabel($0) } ?? "Date unavailable"
        return HStack(spacing: 8) {
            // Paper 21A: "Today  4", the day in the section label's 13 Semibold and its count in
            // 13 Regular; Select and Done are brand words.
            (Text(day).font(Theme.font(13, weight: .semibold))
                + Text("  \(group.photos.count)").font(Theme.font(13)).monospacedDigit())
                .foregroundStyle(Theme.muted)
                .accessibilityLabel("\(day) · \(group.photos.count)")
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if first && selecting && !storedPhotos.isEmpty {
                let everything = pickedRecords.count == storedPhotos.count
                Button(everything ? "Clear" : "Choose all") {
                    picked = everything ? [] : Set(storedPhotos.map(\.id))
                }
                .font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.brandText)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("job-media-choose-all")
            }
            if first && canAdd && !storedPhotos.isEmpty {
                Button(selecting ? "Done" : "Select") { if selecting { endSelecting() } else { startSelecting() } }
                    .font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.brandText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("job-media-select")
            }
            if first && !selecting && !befores.isEmpty && !afters.isEmpty {
                Button { showCompare = true } label: {
                    Label("Compare", systemImage: "rectangle.split.2x1")
                        .font(Theme.font(13, weight: .semibold)).foregroundStyle(Theme.brandText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("job-media-compare")
            }
        }
        .frame(minHeight: 44)
    }

    private func recordTile(_ record: MediaAssetRecord) -> some View {
        let stored = record.uploadState == "stored"
        let isPicked = picked.contains(record.id)
        return Button {
            if selecting {
                guard stored else { return }
                if isPicked { picked.remove(record.id) } else { picked.insert(record.id) }
            } else {
                open(record)
            }
        } label: {
            MediaTile(stage: mediaStageWord(record.tags), state: .of(record), selecting: selecting && stored, selected: isPicked) {
                MediaThumbnail(record: record, attempt: thumbnailAttempt, authorizationEpoch: thumbnailEpoch)
            }
        }
        .buttonStyle(PressStyle())
        .disabled(!stored || (!selecting && preview.loading))
        .accessibilityLabel("Photo, \(record.caption ?? record.originalFilename)")
        .accessibilityValue([mediaStageWord(record.tags), MediaUploadState.of(record).word, selecting ? (isPicked ? "Selected" : "Not selected") : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("job-media-photo-\(record.id)")
        .overlay(alignment: .bottom) {
            // Paper 21A: a photo with no stage offers Before and After right on the tile.
            if canAdd && stored && !selecting && mediaStageWord(record.tags) == nil && !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 6) {
                    quickTag("Before", .before, record)
                    quickTag("After", .after, record)
                }
                .padding(.horizontal, 8).padding(.bottom, 6)
                .disabled(busy)
            }
        }
    }

    private func quickTag(_ title: String, _ stage: MediaStage, _ record: MediaAssetRecord) -> some View {
        Button {
            Task { await retag(record, stage) }
        } label: {
            Text(title).font(Theme.font(13, weight: .semibold)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(MediaGridMetrics.scrim, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Tag \(title)")
        .accessibilityHint("Files \(record.caption ?? record.originalFilename) under \(title)")
    }

    @ViewBuilder private func pendingTile(_ media: PendingMedia) -> some View {
        let state = MediaUploadState.of(media, in: pendingMedia)
        let tile = MediaTile(stage: mediaStageWord(media.tags), state: state) { PendingMediaThumbnail(media: media) }
        Group {
            if case .failed(let reason) = state {
                ThorbisMenu(items: [
                    ThorbisMenuItem("Try sending again", icon: "arrow.clockwise", subtitle: reason) { Task { await retryWaiting() } },
                ], title: "Couldn’t send this photo", accessibilityLabel: "\(media.title), failed to send") { tile }
                    .disabled(sends.isSending || !canAdd)
            } else {
                tile
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pending-media-\(media.id)")
        .accessibilityValue(Text("\(state.word ?? "") · captured \(media.capturedAt.stampLabel())"))
    }

    @ViewBuilder private var documentSection: some View {
        if !documents.isEmpty || !waitingDocuments.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                // Paper 21A: "Documents · 2" with a brand plus that adds a PDF.
                JobPanelLabel(title: hasMore ? "Documents loaded" : "Documents", count: "\(documents.count + waitingDocuments.count)",
                              actionTitle: canAdd ? "Add a PDF" : nil, actionSymbol: "plus",
                              actionIdentifier: "job-media-add-document", action: { showAddDocument = true })
                JobPanel {
                    ForEach(waitingDocuments) { media in
                        let state = MediaUploadState.of(media, in: pendingMedia)
                        Group {
                            if case .failed(let reason) = state {
                                ThorbisMenu(items: [ThorbisMenuItem("Try sending again", icon: "arrow.clockwise", subtitle: reason) { Task { await retryWaiting() } }],
                                            title: "Couldn’t send this file") {
                                    MediaDocumentRow(title: media.title, detail: pendingDetail(media), state: state)
                                }
                            } else {
                                MediaDocumentRow(title: media.title, detail: pendingDetail(media), state: state)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("pending-media-\(media.id)")
                        .accessibilityValue(Text("Captured \(media.capturedAt.stampLabel())"))
                    }
                    ForEach(documents) { record in
                        Button { open(record) } label: {
                            MediaDocumentRow(title: record.originalFilename, detail: documentDetail(record), state: .of(record),
                                             symbol: record.kind == "video" ? "video" : "doc", showsDownload: true)
                        }
                        .buttonStyle(RowPressStyle())
                        .disabled(busy || preview.loading || record.uploadState != "stored")
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder private var loadMoreRow: some View {
        if hasMore {
            VStack(alignment: .leading, spacing: 4) {
                Text("More photos and documents may be available. Counts and filters apply to loaded items.")
                    .font(Theme.font(12)).foregroundStyle(Theme.muted)
                Button(loadingMore ? "Loading…" : "Load more") { Task { await loadMore() } }
                    .font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.brandText)
                    .frame(minHeight: 44).disabled(loadingMore || loading)
                    .accessibilityIdentifier("job-media-load-more")
            }
        }
    }

    private func documentDetail(_ record: MediaAssetRecord) -> String {
        let kind = record.kind == "video" ? "Video clip" : "PDF"
        let size = ByteCountFormatter.string(fromByteCount: Int64(record.sizeBytes), countStyle: .file)
        let day = record.capturedAt.flatMap { JobFiltering.isoFractional.date(from: $0) ?? JobFiltering.isoPlain.date(from: $0) }
        return [kind, size, day.map(photoDayLabel)].compactMap { $0 }.joined(separator: " · ")
    }

    private func pendingDetail(_ media: PendingMedia) -> String {
        let kind = media.kind == "video" ? "Video clip" : "PDF"
        if pendingMedia.unverifiedIDs.contains(media.id), pendingMedia.errors[media.id] == nil { return "\(kind) · saved copy not yet verified" }
        // A big file part-way sent says how far it has got, also after the app was closed.
        if let far = pendingMedia.progress[media.id], far.sentParts > 0 {
            return "\(kind) · \(pendingMedia.uploadingID == media.id ? "sending" : "sent") \(far.percent)%"
        }
        return "\(kind) · saved on this phone \(media.capturedAt.tradeTime)"
    }

    // MARK: Bars

    /// Paper 21A's selection bar: a floating card pill, "3 selected", Tag on the fill and Delete
    /// in the danger tone. Tag opens the stages; the share glyph sends the picked photos.
    private var selectionBar: some View {
        let count = pickedRecords.count
        let compact = dynamicTypeSize.isAccessibilitySize
        return HStack(spacing: 4) {
            Text(count == 0 ? "Tap photos" : "\(count) selected")
                .font(Theme.font(15, weight: .semibold)).monospacedDigit()
                .foregroundStyle(Theme.foreground)
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 8)
            if busy { ProgressView().padding(.trailing, 4) }
            HStack(spacing: 4) {
                ThorbisMenu(items: [
                    ThorbisMenuItem("Before", icon: "tag") { Task { await retagPicked(.before) } },
                    ThorbisMenuItem("After", icon: "tag") { Task { await retagPicked(.after) } },
                    ThorbisMenuItem("No stage", icon: "tag.slash") { Task { await retagPicked(.other) } },
                ], title: "Tag", accessibilityLabel: "Tag") {
                    HStack(spacing: 6) {
                        Image(systemName: "tag").font(.system(size: 14, weight: .medium)).accessibilityHidden(true)
                        if !compact { Text("Tag").lineLimit(1) }
                    }
                    .paperButton(.secondary, tone: .quiet)
                }
                .accessibilityIdentifier("job-media-tag-picked")
                Button { Task { await sharePicked() } } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.foreground)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Share")
                Button { confirmBulkArchive = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash").font(.system(size: 14, weight: .medium)).accessibilityHidden(true)
                        if !compact { Text("Delete").font(Theme.font(15, weight: .semibold)).lineLimit(1) }
                    }
                    .foregroundStyle(Theme.destructive)
                    .padding(.horizontal, 14).frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("job-media-remove-picked")
            }
            .disabled(count == 0 || busy)
            .opacity(count == 0 ? 0.45 : 1)
        }
        .padding(.leading, 20).padding(.trailing, 8)
        .frame(minHeight: 52)
        .background(Theme.panel, in: Capsule())
        .shadow(color: .black.opacity(0.35), radius: 14, y: 10)
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    // MARK: Actions

    /// The camera, or, when it is turned off for Thorbis, the notice that says so with Open Settings.
    private func openCamera(_ mode: MediaCaptureMode) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
        cameraDenied = [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video))
        if !cameraDenied { capture = MediaCaptureRequest(mode: mode, stage: stage) }
    }

    /// Opens what the job screen's toolkit asked for, with the same checks as the buttons below.
    private func consumeLaunch() {
        guard let request = launch.wrappedValue, captureContext != nil else { return }
        launch.wrappedValue = nil
        guard canAdd, readScope != nil else { return }
        switch request {
        case .camera(let requested):
            if let requested, ["Before", "After", "Other"].contains(requested) { stage = requested }
            openCamera(.single)
        case .scan:
            if VNDocumentCameraViewController.isSupported { showScanner = true } else { importDocument = true }
        case .measure:
            if SiteMeasure.isSupported { showMeasure = true }
        }
    }

    private func startSelecting() {
        filter = filter == .documents ? .all : filter
        picked = []
        justCaptured = nil
        withMotion(.easeOut(duration: 0.2)) { selecting = true }
    }

    private func endSelecting() {
        picked = []
        withMotion(.easeOut(duration: 0.2)) { selecting = false }
    }

    private func select(_ data: Data, mime: String, filename: String) throws {
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024 else { throw MediaSelectionError.tooLarge }
        guard ["image/jpeg", "image/png", "image/heic", "image/webp", "application/pdf", "video/mp4"].contains(mime) else { throw MediaSelectionError.unsupported }
        selectedData = data
        selectedMime = mime
        selectedFilename = filename
        clientAssetID = UUID().uuidString
        selectedCapturedAt = Date()
        error = nil
    }

    private func photoDayLabel(_ day: Date) -> String {
        day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    private func retag(_ record: MediaAssetRecord, _ stage: MediaStage) async {
        guard let scope = readScope, sourceScope == scope else { return }
        do {
            let updated = try await api.tagFieldMedia(record.id, tags: MediaStageTags.applying(stage, to: record.tags), caption: record.caption)
            guard readScope == scope, sourceScope == scope, updated.id == record.id, records.contains(where: { $0.id == record.id }),
                  updated.jobId == jobID, updated.organizationId == scope.organization else { return }
            if let index = records.firstIndex(where: { $0.id == updated.id }) { records[index] = updated }
            error = nil
        } catch is CancellationError {
        } catch {
            guard readScope == scope, sourceScope == scope else { return }
            self.error = error.localizedDescription
        }
    }

    /// Saves a photo's caption (the viewer's "Add caption"): nil when the server kept it,
    /// otherwise the words the sheet shows.
    private func recaption(_ record: MediaAssetRecord, _ caption: String) async -> String? {
        guard canAdd, let scope = readScope, sourceScope == scope else { return MediaCaptionWords.notSaved(nil) }
        do {
            let updated = try await api.tagFieldMedia(record.id, tags: record.tags, caption: caption)
            guard readScope == scope, sourceScope == scope, updated.id == record.id, records.contains(where: { $0.id == record.id }),
                  updated.jobId == jobID, updated.organizationId == scope.organization else { return MediaCaptionWords.notSaved(nil) }
            if let index = records.firstIndex(where: { $0.id == updated.id }) { records[index] = updated }
            error = nil
            return nil
        } catch {
            return MediaCaptionWords.notSaved(error)
        }
    }

    private func retagPicked(_ stage: MediaStage) async {
        let chosen = pickedRecords
        guard !chosen.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        for record in chosen {
            guard readScope != nil else { return }
            await retag(record, stage)
            if error != nil { return }
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        endSelecting()
    }

    /// Archives each record on the server, removing it from the grid once the server confirms.
    /// Returns true when every one was archived.
    private func archive(_ chosen: [MediaAssetRecord]) async -> Bool {
        guard let scope = readScope, sourceScope == scope, canAdd else { return false }
        busy = true
        defer { if readScope == scope { busy = false } }
        for record in chosen {
            do {
                let updated = try await api.archiveFieldMedia(record.id)
                guard readScope == scope, sourceScope == scope, updated.id == record.id, updated.archived,
                      updated.jobId == jobID, updated.organizationId == scope.organization else {
                    if readScope == scope { error = "The server didn’t confirm that this photo was removed. Refresh and check." }
                    return false
                }
                records.removeAll { $0.id == record.id }
                picked.remove(record.id)
            } catch is CancellationError {
                return false
            } catch {
                if readScope == scope { self.error = error.localizedDescription }
                return false
            }
        }
        error = nil
        return true
    }

    /// Downloads the picked photos and opens the share sheet; the copies are deleted afterwards.
    private func sharePicked() async {
        let chosen = pickedRecords
        guard !chosen.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        var urls: [URL] = []
        do {
            for record in chosen { urls.append(try await download(record)) }
            shareFiles = MediaShareFiles(urls: urls)
        } catch {
            for url in urls { try? FileManager.default.removeItem(at: url) }
            if !(error is CancellationError) { self.error = error.localizedDescription }
        }
    }

    /// The full file for a stored record, bound to the scope the screen is showing.
    private func download(_ record: MediaAssetRecord) async throws -> URL {
        guard let scope = readScope, sourceScope == scope, records.contains(where: { $0.id == record.id }), record.uploadState == "stored" else {
            throw CancellationError()
        }
        #if DEBUG
        if PaperPreview.enabled, let sample = MediaSample.file(caption: record.caption ?? record.originalFilename, tags: record.tags) { return sample }
        #endif
        let file = try await MediaTransfer(api: api).download(mediaID: record.id, filename: record.originalFilename)
        guard !Task.isCancelled, readScope == scope, sourceScope == scope else {
            try? FileManager.default.removeItem(at: file)
            throw CancellationError()
        }
        return file
    }

    private func load() async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        pageRequest = request
        guard let scope = readScope else {
            records = []; sourceScope = nil; nextCursor = nil; seenCursors = []; pageError = nil; pageErrorScope = nil; loading = false; loadingMore = false
            return
        }
        if sourceScope != scope { records = []; sourceScope = nil; nextCursor = nil; seenCursors = [] }
        loading = true
        loadingMore = false
        defer { if pageRequest == request { loading = false } }
        async let web: Void = loadWebPhotos(scope)
        do {
            let page = try await api.fieldMediaPage(jobID)
            guard !Task.isCancelled, pageRequest == request, readScope == scope else { return }
            try JobMediaPageIntegrity.validate(page, jobID: scope.job, organizationID: scope.organization, seen: [])
            records = page.items; sourceScope = scope; nextCursor = page.nextCursor
            seenCursors = Set(page.nextCursor.map { [$0] } ?? [])
            pageError = nil; pageErrorScope = nil
        } catch is CancellationError {
        } catch {
            guard pageRequest == request, readScope == scope else { return }
            pageError = error.localizedDescription; pageErrorScope = scope; retryPage = false
        }
        await web
    }

    private func loadWebPhotos(_ scope: JobMediaReadScope) async {
        do {
            let loaded = try await JobWebPhotos.load(scope.job, organizationID: scope.organization, api: api)
            guard readScope == scope else { return }
            webPhotos = loaded
            webPhotosScope = scope
            webPhotosFailed = false
        } catch is CancellationError {
        } catch {
            guard readScope == scope else { return }
            webPhotosFailed = !JobWebPhotos.isQuiet(error)
        }
    }

    private func loadMore() async {
        guard !loading, !loadingMore, let scope = readScope, sourceScope == scope, let cursor = nextCursor else { return }
        let request = UUID(); pageRequest = request; loadingMore = true
        defer { if pageRequest == request { loadingMore = false } }
        do {
            let page = try await api.fieldMediaPage(jobID, cursor: cursor)
            #if DEBUG
            if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-media-revoke-late-page") {
                PaperPreviewProtocol.revokeJobMediaView()
                await session.revalidate()
            }
            #endif
            guard !Task.isCancelled, pageRequest == request, readScope == scope, sourceScope == scope, nextCursor == cursor else { return }
            try JobMediaPageIntegrity.validate(page, jobID: scope.job, organizationID: scope.organization, seen: seenCursors, existing: records)
            var ids = Set(records.map(\.id))
            records.append(contentsOf: page.items.filter { ids.insert($0.id).inserted })
            nextCursor = page.nextCursor
            if let cursor = page.nextCursor { seenCursors.insert(cursor) }
            pageError = nil; pageErrorScope = nil
        } catch is CancellationError {
        } catch {
            guard pageRequest == request, readScope == scope else { return }
            pageError = error.localizedDescription; pageErrorScope = scope; retryPage = !(error is JobMediaPageValidationError)
        }
    }

    private func enqueueSelection() {
        guard let selectedData else { return }
        guard canAdd, captureGeneration == api.requestGeneration, captureOrigin == api.normalizedOrigin,
              let captureContext else {
            error = "Your workspace changed. Return to the original job before adding media."
            return
        }
        let kind = selectedMime == "application/pdf" ? "document" : selectedMime.hasPrefix("video/") ? "video" : "photo"
        let media = PendingMedia(id: clientAssetID, jobID: jobID, filename: selectedFilename,
            tags: kind == "photo" ? MediaStageChoice.tags(stage) : [], capturedAt: selectedCapturedAt,
            kind: kind, mime: selectedMime, caption: kind == "video" ? "Video clip" : nil)
        do {
            try pendingMedia.save(media, data: selectedData, context: captureContext)
            self.selectedData = nil
            selection = nil
            error = nil
            // The callback releases original camera/library images before awaiting networking.
            Task { await retryWaiting() }
        } catch { self.error = error.localizedDescription }
    }

    /// Saves one picked or imported file to the on-phone queue. The bytes are on disk before
    /// anything is sent; the caller starts the send.
    private func queueFile(_ data: Data, mime: String, filename: String, tags: [String] = [], caption: String? = nil,
                           capturedAt: Date = Date()) throws {
        guard canAdd, captureGeneration == api.requestGeneration, captureOrigin == api.normalizedOrigin,
              let captureContext else { throw MediaSelectionError.workspaceChanged }
        if let refusal = MediaLimits.check(mime: mime, bytes: data.count, large: largeAllowed) {
            throw MediaImportError(message: MediaLimits.message(refusal, name: filename))
        }
        let kind = MediaLimits.kind(mime: mime) ?? "photo"
        let media = PendingMedia(id: UUID().uuidString, jobID: jobID, filename: filename, tags: kind == "photo" ? tags : [],
                                 capturedAt: capturedAt, kind: kind, mime: mime, caption: caption)
        try pendingMedia.save(media, data: data, context: captureContext)
    }

    /// The same for a file that is already on disk (a big PDF, an exported video): it is copied
    /// into the queue without being read into memory. `fallback` is the 8 MB copy of a big clip.
    private func queueFile(at file: URL, bytes: Int, mime: String, filename: String, caption: String? = nil,
                           capturedAt: Date = Date(), fallback: PendingMediaStore.Fallback? = nil) async throws {
        guard canAdd, captureGeneration == api.requestGeneration, captureOrigin == api.normalizedOrigin,
              let captureContext else { throw MediaSelectionError.workspaceChanged }
        if let refusal = MediaLimits.check(mime: mime, bytes: bytes, large: largeAllowed) {
            throw MediaImportError(message: MediaLimits.message(refusal, name: filename))
        }
        let media = PendingMedia(id: UUID().uuidString, jobID: jobID, filename: filename, tags: [],
                                 capturedAt: capturedAt, kind: MediaLimits.kind(mime: mime) ?? "document", mime: mime, caption: caption)
        try await pendingMedia.save(media, file: file, fallback: fallback, context: captureContext)
    }

    /// Queues an exported clip. One that fits 8 MB is saved as before; a bigger one is copied
    /// from its file with its 8 MB copy beside it.
    private func queueClip(_ clip: VideoCapture.Clip, filename: String, capturedAt: Date = Date()) async throws {
        guard let small = clip.small else {
            try queueFile(Data(contentsOf: clip.url), mime: "video/mp4", filename: filename, caption: "Video clip", capturedAt: capturedAt)
            return
        }
        let bytes = (try? clip.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        try await queueFile(at: clip.url, bytes: bytes, mime: "video/mp4", filename: filename, caption: "Video clip", capturedAt: capturedAt,
                            fallback: .init(file: small.url, trimmedSeconds: small.trimmedTo))
    }

    /// Whether big files are prepared for this server (`MediaLargeUploads`): yes unless it said
    /// within the last day that it can only take 8 MB.
    private var largeAllowed: Bool { MediaLargeUploads.allowed(origin: api.normalizedOrigin) }

    /// The size line under the add buttons. The big limits are promised only once this server
    /// has taken a big file.
    private var limitNote: String {
        MediaUploadWords.limitNote(MediaLargeUploads.answer(origin: api.normalizedOrigin))
    }

    /// The library pick. One photo keeps the quick tag step; several photos and any videos are
    /// saved one by one in the order picked (untagged, to tag from the grid) and sent as they land.
    private func importLibrary(_ items: [PhotosPickerItem]) async {
        guard canAdd, let scope = readScope, !items.isEmpty else { return }
        let kinds = items.map { MediaImportPlan.picked($0.supportedContentTypes) }
        if MediaImportPlan.route(kinds) == .tagOne, let item = items.first {
            selection = item
            return
        }
        busy = true
        importNotice = nil
        defer { busy = false; importLine = nil }
        let base = Date()
        let stamp = base.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        var added = 0, failed = 0, trimmed = 0
        var firstProblem: String?
        for (position, item) in items.enumerated() {
            guard !Task.isCancelled, readScope == scope, canAdd else { return }
            importLine = MediaImportPlan.progress(done: position, total: items.count)
            let when = MediaImportPlan.capturedAt(base: base, position: position)
            do {
                switch kinds[position] {
                case .video:
                    guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { throw CocoaError(.fileReadCorruptFile) }
                    defer { try? FileManager.default.removeItem(at: movie.url) }
                    let clip = try await VideoCapture.exportMP4(movie.url, allowLarge: largeAllowed)
                    defer { clip.removeFiles() }
                    guard !Task.isCancelled, readScope == scope, canAdd else { return }
                    try await queueClip(clip, filename: MediaImportPlan.filename(.video, stamp: stamp, position: position), capturedAt: when)
                    if clip.trimmedTo != nil { trimmed += 1 }
                case .photo:
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
                    let prepared = await Task.detached(priority: .userInitiated) {
                        Self.jpeg(from: data)
                    }.value
                    guard !Task.isCancelled, readScope == scope, canAdd else { return }
                    guard prepared.isImage, let jpeg = prepared.data else { throw CocoaError(.fileReadCorruptFile) }
                    try queueFile(jpeg, mime: "image/jpeg", filename: MediaImportPlan.filename(.photo, stamp: stamp, position: position),
                                  capturedAt: when)
                case .other:
                    throw MediaSelectionError.unsupported
                }
                added += 1
                // Sending starts with the first one saved; the rest join the same queue.
                Task { await retryWaiting() }
            } catch {
                failed += 1
                if firstProblem == nil { firstProblem = error.localizedDescription }
            }
        }
        error = nil
        if failed == 1, items.count == 1, let firstProblem { importNotice = firstProblem }
        else { importNotice = MediaImportPlan.summary(added: added, failed: failed, trimmed: trimmed) }
        if added > 0 { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    /// PDFs chosen in Files: each is read and queued; one that can't be added is named.
    private func importDocuments(_ urls: [URL]) async {
        var added = 0
        var problems: [String] = []
        let base = Date()
        for (position, url) in urls.enumerated() {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                if let refusal = MediaLimits.check(mime: "application/pdf", bytes: size, large: largeAllowed) {
                    throw MediaImportError(message: MediaLimits.message(refusal, name: url.lastPathComponent))
                }
                let when = MediaImportPlan.capturedAt(base: base, position: position)
                if size > MediaLimits.singleUploadBytes {
                    try await queueFile(at: url, bytes: size, mime: "application/pdf", filename: url.lastPathComponent, capturedAt: when)
                } else {
                    try queueFile(Data(contentsOf: url), mime: "application/pdf", filename: url.lastPathComponent, capturedAt: when)
                }
                added += 1
            } catch { problems.append(error.localizedDescription) }
        }
        error = nil
        importNotice = problems.count == 1 ? problems[0] : MediaImportPlan.summary(added: added, failed: problems.count, trimmed: 0)
        if added > 0 { Task { await retryWaiting() } }
    }

    /// Saves one photo from the capture flow to the on-phone queue under its chosen stage and
    /// caption, then starts sending in the background. Original bytes are on disk first.
    private func filePhoto(_ data: Data, tags: [String], caption: String?) throws {
        guard canAdd, captureGeneration == api.requestGeneration, captureOrigin == api.normalizedOrigin,
              let captureContext else { throw MediaSelectionError.workspaceChanged }
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024 else { throw MediaSelectionError.tooLarge }
        let capturedAt = Date()
        let stamp = capturedAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        let name = (mediaStageWord(tags) ?? "photo").lowercased()
        let media = PendingMedia(id: UUID().uuidString, jobID: jobID, filename: "\(name)-\(stamp).jpg", tags: tags,
                                 capturedAt: capturedAt, kind: "photo", mime: "image/jpeg", caption: caption)
        try pendingMedia.save(media, data: data, context: captureContext)
        error = nil
        justCaptured = PhotoMarkupTarget(data: data, tags: tags)
        Task { await retryWaiting() }
    }

    /// Re-encodes a recorded clip to MP4 and queues it like a photo. A clip that fits 8 MB goes as
    /// before. A longer one is exported whole (up to 200 MB) with its 8 MB copy beside it, unless
    /// this server said it can only take 8 MB: then the first part is kept, and the screen says so.
    private func addVideo(_ source: URL) async {
        guard canAdd else { return }
        busy = true
        defer { busy = false; try? FileManager.default.removeItem(at: source) }
        do {
            let clip = try await VideoCapture.exportMP4(source, allowLarge: largeAllowed)
            defer { clip.removeFiles() }
            let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
            pendingMedia.fallbackNotice = nil
            if clip.small != nil {
                try await queueClip(clip, filename: "clip-\(stamp).mp4")
                error = nil
                Task { await retryWaiting() }
                videoNotice = clip.trimmedTo.map { "Videos can be up to 200 MB, so the first \(Int($0)) seconds were kept." }
            } else {
                let data = try Data(contentsOf: clip.url)
                try select(data, mime: "video/mp4", filename: "clip-\(stamp).mp4")
                enqueueSelection()
                videoNotice = clip.trimmedTo.map { "Video clips are limited to 8 MB, so the first \(Int($0)) seconds were kept." }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func markupCover(_ target: PhotoMarkupTarget, cancel: @escaping () -> Void, saved close: @escaping () -> Void) -> some View {
        Group {
            if let image = UIImage(data: target.data) {
                PhotoMarkupView(image: image, stage: mediaStageWord(target.tags), onSave: { flattened in
                    try enqueueDerived(flattened, tags: target.tags, caption: "Marked up", prefix: "markup")
                    close()
                }, onCancel: cancel)
            } else {
                PaperEmptyState(symbol: "photo", title: "Photo unavailable", message: "This photo could not be opened for markup.")
                    .onTapGesture(perform: cancel)
            }
        }
    }

    /// Files a new image (markup or measurement) through the same on-phone queue as a captured
    /// photo, with a fresh ID. The source photo is never changed.
    private func enqueueDerived(_ image: UIImage, tags: [String], caption: String, prefix: String) throws {
        guard canAdd, captureGeneration == api.requestGeneration, captureOrigin == api.normalizedOrigin,
              let captureContext else { throw MediaSelectionError.workspaceChanged }
        guard let data = Self.jpeg(image) else { throw MediaSelectionError.tooLarge }
        let capturedAt = Date()
        let stamp = capturedAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        let media = PendingMedia(id: UUID().uuidString, jobID: jobID, filename: "\(prefix)-\(stamp).jpg", tags: tags,
                                 capturedAt: capturedAt, kind: "photo", mime: "image/jpeg", caption: caption)
        try pendingMedia.save(media, data: data, context: captureContext)
        error = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Task { await retryWaiting() }
    }

    /// Sends everything saved for this job, in the background. Runs again while new photos arrive
    /// mid-send, stops at a failure or lost connection, and reloads the grid once at the end.
    /// Send now stays off until this loop has returned, even when a session check changes the
    /// scope mid-send, so a new loop never starts beside an upload still in flight.
    private func retryWaiting() async {
        guard !Task.isCancelled, let scope = readScope, currentPendingContext != nil, let run = sends.begin() else { return }
        defer { sends.end(run) }
        var sent = false
        var attempted = Set<String>()
        while !Task.isCancelled, readScope == scope, currentPendingContext != nil {
            let batch = waiting.filter { !attempted.contains($0.id) }
            guard !batch.isEmpty else { break }
            attempted.formUnion(batch.map(\.id))
            let before = Set(waiting.map(\.id))
            await pendingMedia.drain(api: api, jobID: jobID, canUpload: { session.can("job.edit", feature: "jobs") })
            // Another screen's send may have taken these in: wait for it, so the grid shows them.
            await pendingMedia.sendEnded()
            let after = Set(waiting.map(\.id))
            if !before.subtracting(after).isEmpty { sent = true }
            // A failure or lost connection leaves items behind; try again on the next save or reconnect.
            if batch.contains(where: { after.contains($0.id) }) { break }
        }
        guard sent, !Task.isCancelled, readScope == scope, currentPendingContext != nil else { return }
        await load()
    }

    nonisolated static func jpeg(_ image: UIImage) -> Data? {
        let longEdge = max(image.size.width, image.size.height)
        let scale = min(1, 2560 / max(longEdge, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        for quality in [0.82, 0.7, 0.55] {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= 8 * 1024 * 1024 { return data }
        }
        return nil
    }

    nonisolated static func jpeg(from data: Data) -> (isImage: Bool, data: Data?) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let rawType = CGImageSourceGetType(source) as String?,
              UTType(rawType)?.conforms(to: .image) == true else {
            return (false, nil)
        }
        var maxPixelSize = 2560
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let longest = max(width, height)
            if longest > 0 { maxPixelSize = min(2560, longest) }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return (false, nil)
        }
        let image = UIImage(cgImage: cgImage)
        for quality in [0.82, 0.7, 0.55] {
            if let encoded = image.jpegData(compressionQuality: quality), encoded.count <= 8 * 1024 * 1024 {
                return (true, encoded)
            }
        }
        return (true, nil)
    }

    /// Photos open in the viewer; documents and clips open in the system preview.
    private func open(_ record: MediaAssetRecord) {
        guard let scope = readScope, sourceScope == scope, records.contains(record), record.uploadState == "stored" else { return }
        if record.kind == "photo" {
            viewer = MediaViewerStart(id: record.id)
            #if DEBUG
            if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-media-revoke-preview") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(7))
                    PaperPreviewProtocol.revokeJobMediaView()
                    await session.revalidate()
                }
            }
            #endif
            return
        }
        previewScope = scope
        previewRecord = record
        preview.open {
            guard readScope == scope, sourceScope == scope, records.contains(record) else { throw CancellationError() }
            let file: URL
            #if DEBUG
            if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-media-revoke-preview") {
                file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
                let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 100, height: 100)).pdfData { $0.beginPage() }
                try data.write(to: file)
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(7))
                    PaperPreviewProtocol.revokeJobMediaView()
                    await session.revalidate()
                }
            } else {
                file = try await MediaTransfer(api: api).download(mediaID: record.id, filename: record.originalFilename)
            }
            #else
            file = try await MediaTransfer(api: api).download(mediaID: record.id, filename: record.originalFilename)
            #endif
            guard !Task.isCancelled, readScope == scope, sourceScope == scope, records.contains(record) else {
                try? FileManager.default.removeItem(at: file)
                throw CancellationError()
            }
            return file
        }
    }

    #if DEBUG
    /// Screenshot fixtures: `--paper-preview-media-state viewer|compare|tag|select|markup|measure|burst`
    /// opens that part of the flow once the sample grid has loaded.
    private func applyPreviewState() {
        let args = ProcessInfo.processInfo.arguments
        guard PaperPreview.enabled, !previewStateApplied, let index = args.firstIndex(of: "--paper-preview-media-state"),
              args.indices.contains(index + 1) else { return }
        previewStateApplied = true
        let sample = MediaSample.image(caption: "Water heater, as found", tags: ["Before"], size: CGSize(width: 1200, height: 1600))
        switch args[index + 1] {
        case "viewer": if let first = storedPhotos.first { viewer = MediaViewerStart(id: first.id) }
        case "compare": showCompare = true
        case "tag": capture = MediaCaptureRequest(mode: .single, stage: "Before", held: sample.jpegData(compressionQuality: 0.8))
        case "select":
            startSelecting()
            picked = Set(storedPhotos.prefix(3).map(\.id))
        case "markup": captureMarkup = sample.jpegData(compressionQuality: 0.8).map { PhotoMarkupTarget(data: $0, tags: ["Before"]) }
        case "measure": showMeasure = true
        case "untagged": filter = .untagged
        case "documents": filter = .documents
        case "add-document": showAddDocument = true
        default: break
        }
    }
    #endif
}

struct PhotoMarkupTarget: Identifiable {
    let id = UUID()
    let data: Data
    let tags: [String]
}

private struct MediaImportError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum MediaSelectionError: LocalizedError {
    case tooLarge, unsupported, workspaceChanged
    var errorDescription: String? {
        switch self {
        case .workspaceChanged: return "Your workspace changed. Return to the original job before adding media."
        case .tooLarge: return "That file is too big. Files can be up to 8 MB."
        case .unsupported: return "That isn\u{2019}t a photo, a video or a PDF."
        }
    }
}

struct NativeDocumentPreview: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}

/// System camera in video mode: up to 60 seconds, returns the recorded file or nil when cancelled.
/// The file is the camera's temporary copy; the caller deletes it once it has been re-encoded.
struct VideoCapture: UIViewControllerRepresentable {
    let onFinish: (URL?) -> Void

    /// Media uploads are a single PUT of at most 8 MB until multipart confirmation is wired.
    static let byteLimit: Int64 = 8 * 1024 * 1024 - 64 * 1024
    static var isAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
            && (UIImagePickerController.availableMediaTypes(for: .camera) ?? []).contains(UTType.movie.identifier)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.movie.identifier]
        picker.cameraCaptureMode = .video
        picker.videoMaximumDuration = 60
        picker.videoQuality = .typeMedium
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (URL?) -> Void
        init(onFinish: @escaping (URL?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.mediaURL] as? URL)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }

    /// The most a video may be on the server (200 MiB), with room for the file's own framing.
    static let largeByteLimit: Int64 = 200 * 1024 * 1024 - 1024 * 1024

    struct Clip {
        let url: URL
        /// Seconds kept when the size limit cut the end off; nil when the whole clip fit.
        let trimmedTo: Double?
        /// Set on a clip over 8 MB: the copy that fits 8 MB, sent instead if the server can't
        /// take big files yet.
        var small: SmallCopy? = nil

        func removeFiles() {
            try? FileManager.default.removeItem(at: url)
            if let small { try? FileManager.default.removeItem(at: small.url) }
        }
    }

    struct SmallCopy {
        let url: URL
        let trimmedTo: Double?
    }

    enum ExportError: LocalizedError {
        case failed
        var errorDescription: String? { "This video couldn’t be prepared for upload. Try a shorter clip." }
    }

    /// The clip as an MP4 that fits 8 MB, exactly as before. With `allowLarge`, a clip whose end
    /// that would cut off is also exported whole, straight to a file, and comes back as the big
    /// clip with the 8 MB copy beside it.
    static func exportMP4(_ source: URL, allowLarge: Bool = false) async throws -> Clip {
        let small = try await export(source, limit: byteLimit, ceiling: 8 * 1024 * 1024)
        guard allowLarge, small.trimmedTo != nil else { return small }
        guard let whole = try? await export(source, limit: largeByteLimit, ceiling: 200 * 1024 * 1024) else { return small }
        let size = (try? whole.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 8 * 1024 * 1024 else {
            try? FileManager.default.removeItem(at: whole.url)
            return small
        }
        return Clip(url: whole.url, trimmedTo: whole.trimmedTo, small: SmallCopy(url: small.url, trimmedTo: small.trimmedTo))
    }

    private static func export(_ source: URL, limit: Int64, ceiling: Int) async throws -> Clip {
        let asset = AVURLAsset(url: source)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) else { throw ExportError.failed }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4")
        export.fileLengthLimit = limit
        export.shouldOptimizeForNetworkUse = true
        try await export.export(to: output, as: .mp4)
        let original = try await asset.load(.duration).seconds
        let kept = try await AVURLAsset(url: output).load(.duration).seconds
        let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= ceiling else {
            try? FileManager.default.removeItem(at: output)
            throw ExportError.failed
        }
        return Clip(url: output, trimmedTo: kept + 0.5 < original ? kept : nil)
    }
}

/// File decoding can outlive a selection. Removing a photo or taking another one
/// retires any older picker result, even when the same file is selected twice.
struct EditablePhotoSelection {
    private(set) var picked: UIImage?
    var jpeg: Data?
    private(set) var removed = false
    private(set) var pending: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        pending = id
        return id
    }

    mutating func replace(_ image: UIImage?, jpeg: Data? = nil) {
        pending = nil
        picked = image
        self.jpeg = jpeg
        removed = image == nil
    }

    mutating func finish(_ id: UUID, with result: (image: UIImage, jpeg: Data?)?) -> Bool {
        guard pending == id else { return false }
        pending = nil
        if let result { replace(result.image, jpeg: result.jpeg) }
        return true
    }
}

/// System camera (HIG-019): returns the captured photo or nil when cancelled.
struct CameraCapture: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void
        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}

/// VisionKit's document camera: edge detection, perspective correction, multi-page.
/// Pages come back as one PDF so they file under the job's Documents.
struct DocumentScanner: UIViewControllerRepresentable {
    /// The most the scanned PDF may be; a scan over it comes back as nil.
    var byteLimit = MediaLimits.singleUploadBytes
    let onFinish: (Data?) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(byteLimit: byteLimit, onFinish: onFinish) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let byteLimit: Int
        let onFinish: (Data?) -> Void
        init(byteLimit: Int, onFinish: @escaping (Data?) -> Void) { self.byteLimit = byteLimit; self.onFinish = onFinish }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
            let data = UIGraphicsPDFRenderer(bounds: pageRect).pdfData { context in
                for index in 0..<scan.pageCount {
                    context.beginPage()
                    let image = scan.imageOfPage(at: index)
                    let scale = min(pageRect.width / image.size.width, pageRect.height / image.size.height)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    image.draw(in: CGRect(x: (pageRect.width - size.width) / 2, y: (pageRect.height - size.height) / 2,
                                          width: size.width, height: size.height))
                }
            }
            onFinish(data.count <= byteLimit ? data : nil)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onFinish(nil) }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { onFinish(nil) }
    }
}

/// Presentation-only grouping; unavailable capture dates never fall back to upload time.
enum JobPhotoDateGroups {
    struct Group {
        let day: Date?
        let photos: [MediaAssetRecord]
    }

    static func group(_ photos: [MediaAssetRecord], calendar: Calendar) -> [Group] {
        let fractional = JobFiltering.isoFractional
        let standard = JobFiltering.isoPlain
        var byDay: [Date: [MediaAssetRecord]] = [:]
        var unavailable: [MediaAssetRecord] = []
        for photo in photos {
            guard let raw = photo.capturedAt,
                  let date = fractional.date(from: raw) ?? standard.date(from: raw) else {
                unavailable.append(photo)
                continue
            }
            byDay[calendar.startOfDay(for: date), default: []].append(photo)
        }
        var groups = byDay.keys.sorted(by: >).map { Group(day: $0, photos: byDay[$0]!) }
        if !unavailable.isEmpty { groups.append(Group(day: nil, photos: unavailable)) }
        return groups
    }
}

/// Paper 21W "Add document": a bottom sheet with Cancel and the title on one line, "Goes in
/// Documents on JOB-002214" under them, then each way to add as its own radius-18 card: a 44pt tile
/// (the scan's in brand), the name at 16 Semibold over what it does at 13 muted. Paper's "Type" and
/// "Danielle can see it" are left out: a job file has no type or customer visibility on the server.
struct MediaAddDocumentSheet: View {
    enum Source { case scan, photos, files }
    let jobNumber: String
    let canScan: Bool
    /// The size line: 8 MB, or the big limits once this server has taken a big file.
    var limitNote = "Up to 8 MB."
    let choose: (Source) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var height: CGFloat = 380

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                PaperTaskBar(title: "Add document", cancelIdentifier: "media-add-document-cancel") { dismiss() }
                VStack(spacing: 0) {
                Text("Goes in Documents on \(jobNumber)").font(Theme.font(14)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2).padding(.bottom, 14)
                VStack(spacing: 8) {
                    if canScan {
                        row("Camera scan", detail: "Turns paper into a clean PDF", brand: true, source: .scan) {
                            PaperIcon(.documentScan, size: 22)
                        }
                    }
                    row("Photos", detail: "Pick from your photo library", brand: false, source: .photos) {
                        PaperIcon(.jobPhoto, size: 22)
                    }
                    row("Files", detail: "A PDF from Files", brand: false, source: .files) {
                        Image(systemName: "folder").font(.system(size: 18, weight: .regular))
                    }
                }
                Text("\(limitNote) Scans are saved as PDF.").font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4).padding(.top, 12)
                }
                .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 12)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Theme.foreground)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(height)])
        .presentationDragIndicator(.visible)
        .thorbisSheetSurface()
        .presentationCornerRadius(Theme.cardRadius)
        .accessibilityIdentifier("media-add-document")
    }

    private func row<Mark: View>(_ title: String, detail: String, brand: Bool, source: Source, @ViewBuilder mark: () -> Mark) -> some View {
        Button { choose(source) } label: {
            HStack(spacing: 14) {
                mark()
                    .frame(width: 44, height: 44)
                    .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Theme.font(16, weight: .semibold))
                    Text(detail).font(Theme.font(13)).foregroundStyle(Theme.muted)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
        .buttonStyle(PressStyle())
    }
}

extension PaperGlyph {
    /// Paper 21W: the camera scan tile's frame-and-line mark.
    static let documentScan = PaperGlyph(box: 22, [.stroke("M3 7V5a2 2 0 0 1 2-2h2M15 3h2a2 2 0 0 1 2 2v2M19 15v2a2 2 0 0 1-2 2h-2M7 19H5a2 2 0 0 1-2-2v-2M6 11h10", 1.7)])
}
