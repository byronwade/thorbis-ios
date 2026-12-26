import CryptoKit
import Foundation
import Combine

struct PendingMediaScope: Codable, Equatable, Sendable {
    let actorID: String
    let organizationID: String
    let origin: String
}

/// A customer's signature is stored as a job image tagged "signature" (the hand-off and invoice
/// sign-off upload it). It is paperwork, not a job photo: it never shows in Photos, counts in
/// "Photos 3", or reads as an untagged photo to sort, even while its upload is still pending.
enum JobPhotoRules {
    static func isSignature(tags: [String]) -> Bool {
        tags.contains { $0.caseInsensitiveCompare("signature") == .orderedSame }
    }
}

extension MediaAssetRecord {
    var isSignature: Bool { JobPhotoRules.isSignature(tags: tags) }
}

struct PendingMedia: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let jobID: String
    let filename: String
    let tags: [String]
    let capturedAt: Date
    let kind: String
    let mime: String
    /// Sent with registration, e.g. "Marked up" or a site measurement. Absent on older saves.
    var caption: String? = nil

    var isSignature: Bool { JobPhotoRules.isSignature(tags: tags) }
    /// A photo the job's closeout counts. Documents, videos and signatures are not.
    var isJobPhoto: Bool { kind == "photo" && !isSignature }
    /// What a waiting completion waits for: a photo the closeout counts that can still be sent.
    func holdsCompletion(setAside: Set<String>) -> Bool { isJobPhoto && !setAside.contains(id) }

    /// The same file on the job's id at the server.
    fileprivate func on(job id: String) -> PendingMedia {
        PendingMedia(id: self.id, jobID: id, filename: filename, tags: tags, capturedAt: capturedAt, kind: kind, mime: mime, caption: caption)
    }

    var title: String { kind == "document" ? filename : caption ?? (kind == "video" ? "Video clip" : tags.first.map { "\($0) photo" } ?? "Photo") }
}

/// Metadata is observable; original bytes stay on disk until matching server confirmation.
@MainActor
final class PendingMediaStore: ObservableObject {
    static let shared = PendingMediaStore()
    @Published private(set) var unverifiedIDs: Set<String> = []
    @Published private(set) var cleanupWarning: String?
    @Published private(set) var items: [PendingMedia] = []
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var storageWarning: String?
    @Published private(set) var uploadingID: String?
    /// Items whose last attempt stopped for want of a connection. They are waiting, not failed;
    /// `errors` still carries the message so saved-work review reads exactly as before.
    @Published private(set) var waitingForConnection: Set<String> = []
    /// Items whose last attempt met storage that was not answering (502 or 504). Waiting, not failed.
    @Published private(set) var waitingForStorage: Set<String> = []
    /// Items that cannot be sent as they are: refused for good, or unreadable on this phone. They
    /// stay here, failed with their reason, and every later try judges them again: while one is
    /// under way the file is not set aside. Kept in memory like `errors`, so after a restart a
    /// refused photo holds its job's completion until it has been tried once more.
    @Published private(set) var setAside: Set<String> = []
    /// How far each big file has got, by item. Kept beside the file, so it is here after a restart.
    @Published private(set) var progress: [String: MediaUploadProgress] = [:]
    /// Jobs made on this phone that the server doesn't have yet (`FieldOutbox`): their files wait for
    /// the job, because the server would say there is no such job.
    var jobsNotSent: Set<String> = []
    /// Called when a drain ends, whichever screen started it (`FieldOutbox.follow`).
    var onDrainEnded: (@MainActor () -> Void)?
    /// Said once when a big clip had to be swapped for its 8 MB copy on a server that can't take
    /// big files yet. The screen showing the queue reads it and clears it.
    @Published var fallbackNotice: String?
    @Published private(set) var legacyCount = 0
    @Published private(set) var totalPendingCount = 0

    struct CaptureContext: Equatable {
        fileprivate let scope: PendingMediaScope
        fileprivate let binding: UUID
    }
    var captureContext: CaptureContext? { scope.map { CaptureContext(scope: $0, binding: binding) } }

    /// Read-only proof that this opaque binding belongs to the requested verified owner.
    func captureContext(matching requested: PendingMediaScope) -> CaptureContext? {
        guard let origin = APIClient.normalizedOrigin(requested.origin),
              scope == PendingMediaScope(actorID: requested.actorID, organizationID: requested.organizationID, origin: origin) else { return nil }
        return captureContext
    }

    /// Photos of this job that can still reach the server and count in its closeout.
    func photosToSend(for jobID: String) -> Int {
        items.filter { $0.jobID == jobID && $0.holdsCompletion(setAside: setAside) }.count
    }

    private struct Envelope: Codable {
        let scope: PendingMediaScope
        let media: PendingMedia
        let size: Int
        let hash: String
    }
    private enum StorageError: LocalizedError {
        case unbound, invalid, unreadable, existing, recoveryUnavailable, recoveryConflict
        var errorDescription: String? {
            switch self {
            case .unbound: "Open the original workspace before saving or retrying this media."
            case .invalid: "This media could not be saved. Choose a photo, a video or a PDF that isn\u{2019}t empty or too big."
            case .unreadable: "This phone cannot read the saved media. Keep it here and retry after unlocking the phone."
            case .existing: "This media is already saved. Retry its existing upload."
            case .recoveryUnavailable: "This destination is no longer verified. Reopen recovery from the current job and try again."
            case .recoveryConflict: "A different saved item uses this photo ID. Both copies remain on this phone and need review."
            }
        }
    }
    private let directory: URL
    private let legacyDirectory: URL
    private var scope: PendingMediaScope?
    private var binding = UUID()
    private var draining = false
    /// The jobs the running send was asked for, nil for every job. A send asked for while one runs
    /// joins it, so a photo never waits for the next sync while the phone is online.
    private var asked: [String?] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []
    private var validated: Set<PendingMedia> = []

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = base.appendingPathComponent("PendingMedia", isDirectory: true)
        legacyDirectory = base.appendingPathComponent("PendingPhotos", isDirectory: true)
    }

    func bind(_ candidate: PendingMediaScope?) {
        let normalized = candidate.flatMap { value -> PendingMediaScope? in
            guard !value.actorID.isEmpty, !value.organizationID.isEmpty,
                  let origin = APIClient.normalizedOrigin(value.origin) else { return nil }
            return PendingMediaScope(actorID: value.actorID, organizationID: value.organizationID, origin: origin)
        }
        if scope != normalized { binding = UUID(); errors = [:]; validated = []; waitingForConnection = []; waitingForStorage = []; setAside = []; fallbackNotice = nil }
        scope = normalized
        reload()
    }

    private func scopeDirectory(_ scope: PendingMediaScope) throws -> URL {
        // Structured encoding prevents separator collisions and raw identities in filenames.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return directory.appendingPathComponent(Self.hash(try encoder.encode(scope)), isDirectory: true)
    }
    private func unit(_ media: PendingMedia, scope: PendingMediaScope) throws -> URL {
        guard UUID(uuidString: media.id) != nil else { throw StorageError.invalid }
        return try scopeDirectory(scope).appendingPathComponent(media.id, isDirectory: true)
    }
    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private func protect(_ url: URL) throws {
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        var file = url
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }
    private func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        try protect(url)
    }

    func save(_ media: PendingMedia, data: Data, context: CaptureContext) throws {
        guard let scope else { throw StorageError.unbound }
        guard context.scope == scope, context.binding == binding else { throw StorageError.unbound }
        guard Self.accepts(media, size: data.count) else { throw StorageError.invalid }
        try commit(media, scope: scope, size: data.count, hash: Self.hash(data)) { staging in
            let payload = staging.appendingPathComponent("payload")
            try data.write(to: payload, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// The server's types and its size ceiling for the kind (50 MB photos and PDFs, 200 MB videos).
    private static func accepts(_ media: PendingMedia, size: Int) -> Bool {
        UUID(uuidString: media.jobID) != nil && size > 0 && MediaLimits.kind(mime: media.mime) == media.kind
            && size <= MediaLimits.uploadLimit(kind: media.kind)
    }

    /// One save, all or nothing: the unit is built in a staging folder and moved into place.
    private func commit(_ media: PendingMedia, scope: PendingMediaScope, size: Int, hash: String,
                        write: (URL) throws -> Void) throws {
        let destination = try unit(media, scope: scope)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw StorageError.existing }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        do {
            try createDirectory(directory)
            try createDirectory(destination.deletingLastPathComponent())
            try createDirectory(staging)
            try write(staging)
            try protect(staging.appendingPathComponent("payload"))
            let metadata = staging.appendingPathComponent("metadata.json")
            let envelope = Envelope(scope: scope, media: media, size: size, hash: hash)
            try JSONEncoder().encode(envelope).write(to: metadata, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); try protect(metadata)
            try FileManager.default.moveItem(at: staging, to: destination)
            validated.insert(media)
            reload()
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// A smaller copy kept beside a big clip: what is sent instead if the server can only take 8 MB.
    struct Fallback {
        let file: URL
        /// Seconds of the clip the smaller copy holds, when its end was cut off.
        let trimmedSeconds: Double?
    }
    private struct FallbackEnvelope: Codable {
        let media: PendingMedia
        let size: Int
        let hash: String
        let trimmedSeconds: Double?
    }

    /// Saves a file that is already on disk (a big PDF, an exported video) without reading it into
    /// memory: it is hashed a megabyte at a time and copied into the queue.
    func save(_ media: PendingMedia, file: URL, fallback: Fallback? = nil, context: CaptureContext) async throws {
        guard context.scope == scope, context.binding == binding else { throw StorageError.unbound }
        let digest: MediaFileDigest, small: MediaFileDigest?
        do {
            (digest, small) = try await Task.detached(priority: .userInitiated) {
                (try MediaParts.digest(of: file), try fallback.map { try MediaParts.digest(of: $0.file) })
            }.value
        } catch { throw StorageError.invalid }
        // The workspace may have changed while the file was being read.
        guard let scope, context.scope == scope, context.binding == binding else { throw StorageError.unbound }
        guard Self.accepts(media, size: digest.sizeBytes) else { throw StorageError.invalid }
        try commit(media, scope: scope, size: digest.sizeBytes, hash: digest.contentHash) { staging in
            try FileManager.default.copyItem(at: file, to: staging.appendingPathComponent("payload"))
            guard let fallback, let small, small.sizeBytes > 0, small.sizeBytes <= MediaLimits.singleUploadBytes else { return }
            let copy = staging.appendingPathComponent("fallback-payload")
            try FileManager.default.copyItem(at: fallback.file, to: copy); try protect(copy)
            let smaller = PendingMedia(id: UUID().uuidString, jobID: media.jobID, filename: media.filename, tags: media.tags,
                                       capturedAt: media.capturedAt, kind: media.kind, mime: media.mime, caption: media.caption)
            let note = staging.appendingPathComponent("fallback.json")
            try JSONEncoder().encode(FallbackEnvelope(media: smaller, size: small.sizeBytes, hash: small.contentHash, trimmedSeconds: fallback.trimmedSeconds))
                .write(to: note, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); try protect(note)
        }
    }

    /// The server can only take 8 MB: put the smaller copy in the queue in place of the big file.
    /// False when there is no smaller copy (the big file then stays, failed).
    private func useFallback(_ item: PendingMedia, owner: PendingMediaScope) -> Bool {
        guard let path = try? unit(item, scope: owner),
              let data = try? Data(contentsOf: path.appendingPathComponent("fallback.json")),
              let kept = try? JSONDecoder().decode(FallbackEnvelope.self, from: data) else { return false }
        let copy = path.appendingPathComponent("fallback-payload")
        do {
            try commit(kept.media, scope: owner, size: kept.size, hash: kept.hash) { staging in
                try FileManager.default.copyItem(at: copy, to: staging.appendingPathComponent("payload"))
            }
            try FileManager.default.removeItem(at: path)
        } catch { return false }
        errors[item.id] = nil; progress[item.id] = nil; setAside.remove(item.id)
        fallbackNotice = MediaUploadWords.keptFirstPart(seconds: kept.trimmedSeconds)
        reload()
        return true
    }

    /// A big file's saved size and hash checked against the bytes on disk, without loading them.
    private func verifiedFile(_ media: PendingMedia, owner: PendingMediaScope) async throws -> (URL, MediaFileDigest) {
        guard scope == owner, items.contains(media) else { throw StorageError.unbound }
        let path = try unit(media, scope: owner), payload = path.appendingPathComponent("payload")
        do {
            let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: path.appendingPathComponent("metadata.json")))
            guard envelope.scope == owner, envelope.media == media, Self.accepts(media, size: envelope.size) else { throw StorageError.unreadable }
            let digest = try await Task.detached(priority: .utility) { try MediaParts.digest(of: payload) }.value
            guard digest.sizeBytes == envelope.size, digest.contentHash == envelope.hash else { throw StorageError.unreadable }
            validated.insert(media); unverifiedIDs.remove(media.id)
            if errors[media.id] == StorageError.unreadable.localizedDescription { errors[media.id] = nil }
            return (payload, digest)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            validated.remove(media); unverifiedIDs.insert(media.id)
            errors[media.id] = StorageError.unreadable.localizedDescription
            throw StorageError.unreadable
        }
    }

    /// The size written down when the item was saved; decides one upload or parts.
    private func savedSize(_ media: PendingMedia, owner: PendingMediaScope) -> Int? {
        guard let path = try? unit(media, scope: owner),
              let data = try? Data(contentsOf: path.appendingPathComponent("metadata.json")) else { return nil }
        return (try? JSONDecoder().decode(Envelope.self, from: data))?.size
    }

    private func keep(_ next: MediaUploadProgress, for item: PendingMedia, owner: PendingMediaScope) {
        progress[item.id] = next
        guard let file = try? unit(item, scope: owner).appendingPathComponent("upload.json"),
              let data = try? JSONEncoder().encode(next) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? protect(file)
    }

    /// Where a saved item's bytes sit, for a downsampled thumbnail only. Read-only: no hash check,
    /// no change to `validated`, `errors` or `unverifiedIDs`; uploads still go through `read`.
    func payloadURL(_ media: PendingMedia) -> URL? {
        guard let scope, items.contains(media), let path = try? unit(media, scope: scope) else { return nil }
        return path.appendingPathComponent("payload")
    }

    func read(_ media: PendingMedia) throws -> Data {
        guard let scope, items.contains(media) else { throw StorageError.unbound }
        do {
            let path = try unit(media, scope: scope)
            let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: path.appendingPathComponent("metadata.json")))
            guard envelope.scope == scope, envelope.media == media, (1...8 * 1024 * 1024).contains(envelope.size) else { throw StorageError.unreadable }
            let payload = path.appendingPathComponent("payload")
            let size = try payload.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard size == envelope.size else { throw StorageError.unreadable }
            let data = try Data(contentsOf: payload)
            guard Self.hash(data) == envelope.hash else { throw StorageError.unreadable }
            validated.insert(media); unverifiedIDs.remove(media.id)
            try? FileManager.default.removeItem(at: path.appendingPathComponent("integrity-failed"))
            if errors[media.id] == StorageError.unreadable.localizedDescription { errors[media.id] = nil }
            return data
        } catch {
            validated.remove(media); unverifiedIDs.insert(media.id)
            errors[media.id] = StorageError.unreadable.localizedDescription
            if let failure = try? unit(media, scope: scope).appendingPathComponent("integrity-failed") {
                try? Data([1]).write(to: failure, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                try? protect(failure)
            }
            throw StorageError.unreadable
        }
    }

    func reload() {
        storageWarning = nil
        // Listed first and published once: a photo must not look gone while the folder is read.
        var found: [PendingMedia] = []
        unverifiedIDs = []
        var kept: [String: MediaUploadProgress] = [:]
        if let scope {
            do {
                let folder = try scopeDirectory(scope)
                if FileManager.default.fileExists(atPath: folder.path) {
                    for path in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                        if path.lastPathComponent.hasPrefix(".staging-") {
                            storageWarning = "An interrupted media save remains on this phone and needs recovery."
                            continue
                        }
                        do {
                            let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: path.appendingPathComponent("metadata.json")))
                            guard envelope.scope == scope, envelope.media.id == path.lastPathComponent,
                                  UUID(uuidString: envelope.media.id) != nil else { throw StorageError.unreadable }
                            found.append(envelope.media)
                            if let saved = try? Data(contentsOf: path.appendingPathComponent("upload.json")),
                               let far = try? JSONDecoder().decode(MediaUploadProgress.self, from: saved) { kept[envelope.media.id] = far }
                            if !validated.contains(envelope.media) { unverifiedIDs.insert(envelope.media.id) }
                            if FileManager.default.fileExists(atPath: path.appendingPathComponent("integrity-failed").path) {
                                errors[envelope.media.id] = StorageError.unreadable.localizedDescription
                                validated.remove(envelope.media); unverifiedIDs.insert(envelope.media.id)
                            }
                            // A metadata-only listing never loads every photograph to render rows.
                            let payload = path.appendingPathComponent("payload")
                            if !FileManager.default.fileExists(atPath: payload.path) { errors[envelope.media.id] = StorageError.unreadable.localizedDescription }
                        } catch { storageWarning = "Some saved media cannot be read. It remains on this phone and needs recovery." }
                    }
                }
                found.sort(by: MediaQueue.sendsBefore)
            } catch { storageWarning = "Saved media could not be opened. Unlock the phone and retry." }
        }
        #if DEBUG
        if previewFrozen { kept = previewProgress; errors = previewErrors; waitingForStorage = previewStorageDown }
        #endif
        items = found
        progress = kept
        recount()
    }

    /// The server keeps a job made here under another id: its files go to that one from now on.
    func move(jobID old: String, to new: String) {
        guard let scope else { return }
        for item in items where item.jobID == old {
            guard let path = try? unit(item, scope: scope) else { continue }
            if validated.remove(item) != nil { validated.insert(item.on(job: new)) }
            rename(path.appendingPathComponent("metadata.json"), Envelope.self) {
                Envelope(scope: $0.scope, media: $0.media.on(job: new), size: $0.size, hash: $0.hash)
            }
            rename(path.appendingPathComponent("fallback.json"), FallbackEnvelope.self) {
                FallbackEnvelope(media: $0.media.on(job: new), size: $0.size, hash: $0.hash, trimmedSeconds: $0.trimmedSeconds)
            }
        }
        reload()
    }

    private func rename<Note: Codable>(_ file: URL, _ type: Note.Type, _ change: (Note) -> Note) {
        guard let data = try? Data(contentsOf: file), let note = try? JSONDecoder().decode(type, from: data),
              let next = try? JSONEncoder().encode(change(note)) else { return }
        try? next.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? protect(file)
    }

    /// Files of jobs the person discarded before they were ever sent. Only the saved-work review calls
    /// this, after it said how many files go.
    func discard(jobs: Set<String>) {
        guard let scope, !jobs.isEmpty else { return }
        for item in items where jobs.contains(item.jobID) {
            guard let path = try? unit(item, scope: scope) else { continue }
            try? FileManager.default.removeItem(at: path)
            errors[item.id] = nil
            waitingForConnection.remove(item.id)
            setAside.remove(item.id)
        }
        reload()
    }

    private func recount() {
        do {
            legacyCount = 0
            if FileManager.default.fileExists(atPath: legacyDirectory.path) {
                try protect(legacyDirectory)
                let legacy = try FileManager.default.contentsOfDirectory(at: legacyDirectory, includingPropertiesForKeys: nil)
                for file in legacy { try protect(file) }
                legacyCount = Set(legacy.map { $0.deletingPathExtension().lastPathComponent }).count
            }
            var count = legacyCount
            if FileManager.default.fileExists(atPath: directory.path) {
                for folder in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    count += try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).count
                }
            }
            totalPendingCount = count
        } catch { storageWarning = "Saved media could not be counted. Signing out deletes all saved media on this phone." }
    }

    func signOutWarning(outboxWarning: String) -> String {
        guard totalPendingCount > 0 || storageWarning != nil else { return outboxWarning }
        let media = storageWarning != nil ? "Saved photos and documents may also remain on this phone." : "\(totalPendingCount) saved photo\(totalPendingCount == 1 ? " or document has" : "s or documents have") not uploaded yet."
        return outboxWarning + " " + media + " Signing out deletes all of them, including media in other workspaces and older saved photos."
    }

    /// Photos and documents one person has waiting for one company, whether it is open or not.
    func unsentCount(_ requested: PendingMediaScope) -> Int {
        if requested == scope { return items.count }
        guard let folder = try? scopeDirectory(requested),
              let saved = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return 0 }
        return saved.filter { UUID(uuidString: $0.lastPathComponent) != nil }.count
    }

    /// The person left the open company: its photos and documents can never be sent, so they go.
    /// Media waiting for another company stays.
    func clearWorkspace() {
        guard let scope, let folder = try? scopeDirectory(scope) else { return }
        bind(nil)
        try? FileManager.default.removeItem(at: folder)
        recount()
    }

    func clearAll() {
        binding = UUID(); scope = nil; items = []; errors = [:]; validated = []; unverifiedIDs = []; waitingForConnection = []
        waitingForStorage = []; setAside = []; progress = [:]; fallbackNotice = nil
        var failed = false
        for folder in [directory, legacyDirectory] where FileManager.default.fileExists(atPath: folder.path) {
            do { try FileManager.default.removeItem(at: folder) }
            catch { failed = true }
        }
        cleanupWarning = failed ? "Some saved media could not be removed from this phone. Sign in and try signing out again to retry cleanup." : nil
        storageWarning = nil
        recount()
    }

    /// Another try would end the same way: the server refused the file, this phone cannot read it,
    /// or two different saved photos share its ID.
    private static func isSetAside(_ error: Error) -> Bool {
        switch error as? StorageError {
        case .unreadable, .recoveryConflict: true
        case nil: MediaTransfer.isRefusedForGood(error)
        default: false
        }
    }

    /// Returns once no send is running, at once when none is: a screen whose files joined another
    /// screen's send waits here to see how it went.
    func sendEnded() async {
        guard draining else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    /// One foreground drain for both manual retry and reconnect. Every item keeps its
    /// original client asset ID, bytes and capture date, including an uncertain retry.
    func drain(api: APIClient, jobID: String? = nil, canUpload: @MainActor () -> Bool, storageSession: URLSession? = nil) async {
        #if DEBUG
        if previewFrozen { return }
        #endif
        guard let owner = scope, owner.origin == api.normalizedOrigin, canUpload() else { return }
        guard !draining else { asked.append(jobID); return }
        asked = [jobID]
        let token = binding, generation = api.requestGeneration
        func current() -> Bool { binding == token && scope == owner && api.requestGeneration == generation && api.normalizedOrigin == owner.origin && canUpload() && !Task.isCancelled }
        draining = true
        defer {
            draining = false; uploadingID = nil; onDrainEnded?()
            let ended = watchers
            watchers = []
            ended.forEach { $0.resume() }
        }
        reload()
        var tried = Set<String>()
        while let item = items.first(where: { !tried.contains($0.id) && !jobsNotSent.contains($0.jobID)
                                              && (asked.contains(nil) || asked.contains($0.jobID)) }) {
            tried.insert(item.id)
            guard current() else { return }
            uploadingID = item.id
            let wasSetAside = setAside.remove(item.id) != nil
            do {
                if let size = savedSize(item, owner: owner), MediaParts.isLarge(size) {
                    // A big file: checked and sent from disk in parts, never loaded whole.
                    let (file, digest) = try await verifiedFile(item, owner: owner)
                    guard current() else { return }
                    _ = try await MediaTransfer(api: api, storageSession: storageSession).uploadLarge(jobID: item.jobID, clientAssetID: item.id,
                        kind: item.kind, mime: item.mime, originalFilename: item.filename, file: file, digest: digest, tags: item.tags,
                        caption: item.caption, capturedAt: item.capturedAt, expectedOrganizationID: owner.organizationID,
                        onProgress: { [weak self] far in if self?.binding == token { self?.keep(far, for: item, owner: owner) } },
                        currentAuthority: current)
                    guard current() else { return }
                } else {
                    let data = try read(item)
                    _ = try await MediaTransfer(api: api, storageSession: storageSession).upload(jobID: item.jobID, clientAssetID: item.id,
                        kind: item.kind, mime: item.mime, originalFilename: item.filename, data: data, tags: item.tags,
                        caption: item.caption, capturedAt: item.capturedAt, expectedOrganizationID: owner.organizationID, currentAuthority: current)
                    guard current() else { return }
                    try finishRecoveredSources(item, data: data, owner: owner, current: current)
                    guard current() else { return }
                }
                try FileManager.default.removeItem(at: unit(item, scope: owner))
                errors[item.id] = nil
                waitingForConnection.remove(item.id); waitingForStorage.remove(item.id)
                reload()
            } catch {
                // Stopped before an answer: a file refused earlier is still refused.
                if wasSetAside, binding == token, error is CancellationError || !current() { setAside.insert(item.id) }
                guard current() else { return }
                // A server that can only take 8 MB: the smaller copy kept beside a big clip takes its
                // place in this same send. A file with no smaller copy stays, failed, with the
                // reason; it is never retried by itself.
                if MediaTransfer.isTooBigForNow(error), useFallback(item, owner: owner) { continue }
                if !(error is CancellationError) {
                    errors[item.id] = error.localizedDescription
                    if Self.isSetAside(error) { setAside.insert(item.id) }
                }
                if error.isConnectivityFailure { waitingForConnection.insert(item.id) } else { waitingForConnection.remove(item.id) }
                let storageDown = MediaTransfer.isStorageUnavailable(error)
                if storageDown { waitingForStorage.insert(item.id) } else { waitingForStorage.remove(item.id) }
                if MediaQueue.afterFailure(cancelled: error is CancellationError, connectivity: error.isConnectivityFailure,
                                           storageDown: storageDown) == .stop { return }
            }
        }
    }
    #if DEBUG
    /// Design preview only: the queue holds still in the state a screenshot needs.
    private var previewFrozen = false
    private var previewProgress: [String: MediaUploadProgress] = [:]
    private var previewErrors: [String: String] = [:]
    private var previewStorageDown: Set<String> = []
    func previewFreeze(sending: String? = nil, progress far: [String: MediaUploadProgress] = [:],
                       failed: [String: String] = [:], storageDown: Set<String> = []) {
        previewFrozen = true
        previewProgress = far
        uploadingID = sending
        progress = far
        errors = failed.merging(Dictionary(uniqueKeysWithValues: storageDown.map { ($0, MediaUploadWords.storageDown) })) { first, _ in first }
        waitingForStorage = storageDown
        previewErrors = errors; previewStorageDown = storageDown
    }
    #endif

    struct LegacyCandidate: Identifiable, Equatable {
        let media: PendingMedia
        var id: String { media.id }
    }
    struct LegacyDestination {
        let job: JobRecord
        let candidates: [LegacyCandidate]
        fileprivate let context: CaptureContext
        fileprivate let generation: UUID
    }
    private struct LegacyRecord: Codable {
        let id: String
        let jobID: String
        let filename: String
        let tags: [String]
        let takenAt: Date
        var media: PendingMedia { PendingMedia(id: id, jobID: jobID, filename: filename, tags: tags, capturedAt: takenAt, kind: "photo", mime: "image/jpeg") }
    }
    private struct RecoveryReceipt: Codable {
        let media: PendingMedia
        let hash: String
    }
    /// Keep adoption proof until every matching older source has been reconciled.
    /// A changed or inaccessible source retains the scoped copy and its receipt.
    private func finishRecoveredSources(_ item: PendingMedia, data: Data, owner: PendingMediaScope, current: () -> Bool) throws {
        let receiptURL = try unit(item, scope: owner).appendingPathComponent("recovery.json")
        guard try recoveryFileExists(receiptURL) else { return }
        let receipt = try JSONDecoder().decode(RecoveryReceipt.self, from: Data(contentsOf: receiptURL))
        guard receipt.media == item, receipt.hash == Self.hash(data) else { throw StorageError.recoveryConflict }
        let metadata = try legacyURL(item.id, extension: "json")
        let payload = try legacyURL(item.id, extension: "jpg")
        let sources = try [payload, metadata].filter { try recoveryFileExists($0) }
        if sources.contains(metadata) {
            guard try legacyRecord(item.id).media == item else { throw StorageError.recoveryConflict }
        }
        if sources.contains(payload) {
            let size = try payload.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard (1...8 * 1024 * 1024).contains(size), try Data(contentsOf: payload) == data else { throw StorageError.recoveryConflict }
        }
        for file in sources {
            guard current() else { throw CancellationError() }
            try FileManager.default.removeItem(at: file)
        }
    }
    private func recoveryFileExists(_ url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch {
            let failure = error as NSError
            let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError
            let cause = underlying ?? failure
            if cause.domain == NSPOSIXErrorDomain {
                if cause.code == Int(POSIXErrorCode.ENOENT.rawValue) { return false }
                throw error
            }
            if underlying == nil, failure.domain == NSCocoaErrorDomain,
               [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(failure.code) { return false }
            throw error
        }
    }
    private func legacyURL(_ id: String, extension ext: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw StorageError.invalid }
        return legacyDirectory.appendingPathComponent(id).appendingPathExtension(ext)
    }
    private func legacyRecord(_ id: String) throws -> LegacyRecord {
        let url = try legacyURL(id, extension: "json")
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...64 * 1024).contains(size) else { throw StorageError.unreadable }
        let record = try JSONDecoder().decode(LegacyRecord.self, from: Data(contentsOf: url))
        guard record.id == id, UUID(uuidString: record.jobID) != nil, record.takenAt.timeIntervalSince1970.isFinite else { throw StorageError.unreadable }
        return record
    }
    private func checkRecovery(_ context: CaptureContext, generation: UUID, api: APIClient, canUpload: @MainActor () -> Bool) throws {
        try Task.checkCancellation()
        guard captureContext == context, api.requestGeneration == generation,
              api.normalizedOrigin == context.scope.origin, canUpload() else { throw StorageError.recoveryUnavailable }
    }
    private func verifyRecoveryJob(_ job: JobRecord, id: String, context: CaptureContext) throws {
        guard job.id == id, job.organizationId == context.scope.organizationID else { throw StorageError.recoveryUnavailable }
    }

    /// Discover metadata only after online proof of the current destination. The
    /// original account/origin remains unknown and is never reconstructed here.
    func prepareLegacyRecovery(api: APIClient, jobID: String, canUpload: @MainActor () -> Bool) async throws -> LegacyDestination {
        guard let context = captureContext else { throw StorageError.recoveryUnavailable }
        let generation = api.requestGeneration
        try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
        let job = try await api.fieldJob(jobID, requireFresh: true)
        try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
        try verifyRecoveryJob(job, id: jobID, context: context)
        var candidates: [String: LegacyCandidate] = [:]
        if FileManager.default.fileExists(atPath: legacyDirectory.path) {
            for file in try FileManager.default.contentsOfDirectory(at: legacyDirectory, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                guard let record = try? legacyRecord(file.deletingPathExtension().lastPathComponent), record.jobID == job.id else { continue }
                candidates[record.id] = LegacyCandidate(media: record.media)
            }
            // An interrupted cleanup may leave only JPEG bytes. A scoped receipt
            // can identify that already adopted copy without guessing an owner.
            for item in items where item.jobID == job.id {
                let receiptURL = try unit(item, scope: context.scope).appendingPathComponent("recovery.json")
                guard let receiptData = try? Data(contentsOf: receiptURL),
                      let receipt = try? JSONDecoder().decode(RecoveryReceipt.self, from: receiptData), receipt.media == item,
                      FileManager.default.fileExists(atPath: try legacyURL(item.id, extension: "jpg").path) else { continue }
                candidates[item.id] = LegacyCandidate(media: item)
            }
        }
        try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
        return LegacyDestination(job: job, candidates: candidates.values.sorted { $0.id < $1.id }, context: context, generation: generation)
    }

    /// The caller confirms one named destination and one item. First commit and
    /// verify its scoped bytes, then write a durable recovery receipt, then remove
    /// legacy sources. Every interruption retains a complete verified copy.
    func recoverLegacy(_ candidate: LegacyCandidate, destination: LegacyDestination, api: APIClient, canUpload: @MainActor () -> Bool) async throws {
        let context = destination.context, generation = destination.generation
        try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
        guard destination.candidates.contains(candidate), candidate.media.jobID == destination.job.id else { throw StorageError.invalid }
        let currentJob = try await api.fieldJob(destination.job.id, requireFresh: true)
        try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
        try verifyRecoveryJob(currentJob, id: destination.job.id, context: context)
        let metadata = try legacyURL(candidate.id, extension: "json")
        let payload = try legacyURL(candidate.id, extension: "jpg")
        let path = try unit(candidate.media, scope: context.scope)
        let receiptURL = path.appendingPathComponent("recovery.json")
        let receipt = (try? Data(contentsOf: receiptURL)).flatMap { try? JSONDecoder().decode(RecoveryReceipt.self, from: $0) }
        let hasMetadata = FileManager.default.fileExists(atPath: metadata.path)
        let hasPayload = FileManager.default.fileExists(atPath: payload.path)
        if hasMetadata { guard try legacyRecord(candidate.id).media == candidate.media else { throw StorageError.unreadable } }
        let legacyBytes: Data?
        if hasPayload {
            let size = try payload.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard (1...8 * 1024 * 1024).contains(size) else { throw StorageError.unreadable }
            legacyBytes = try Data(contentsOf: payload)
        } else { legacyBytes = nil }
        if !hasMetadata || !hasPayload {
            guard let receipt, receipt.media == candidate.media else { throw StorageError.unreadable }
        }
        try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
        if !FileManager.default.fileExists(atPath: path.path) {
            guard let legacyBytes, hasMetadata else { throw StorageError.unreadable }
            try save(candidate.media, data: legacyBytes, context: context)
        }
        reload()
        let committed = try read(candidate.media)
        if let legacyBytes { guard committed == legacyBytes else { throw StorageError.recoveryConflict } }
        if let receipt { guard receipt.media == candidate.media, receipt.hash == Self.hash(committed) else { throw StorageError.recoveryConflict } }
        try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
        let proof = RecoveryReceipt(media: candidate.media, hash: Self.hash(committed))
        try JSONEncoder().encode(proof).write(to: receiptURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try protect(receiptURL)
        // Verify durable intent and bytes before touching either older source.
        let storedProof = try JSONDecoder().decode(RecoveryReceipt.self, from: Data(contentsOf: receiptURL))
        guard storedProof.media == candidate.media, storedProof.hash == Self.hash(try read(candidate.media)) else { throw StorageError.unreadable }
        for file in [payload, metadata] where FileManager.default.fileExists(atPath: file.path) {
            try checkRecovery(context, generation: generation, api: api, canUpload: canUpload)
            try FileManager.default.removeItem(at: file)
        }
        reload()
    }
}
