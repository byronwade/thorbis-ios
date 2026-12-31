import SwiftUI
import UIKit

// Shared plumbing for the on-site tools (data-plate scan, checklists, call the office).
// Each tool is a self-contained sheet; the job screen presents it. Nothing here invents a
// server field: notes go through the same path as the job's note composer, photos through
// the same on-phone queue as the Photos tab.

/// What happened to a note a tool tried to add. The UI words follow it exactly, so a queued
/// note never reads as "Saved" (golden rule 17).
enum JobNotePostResult: Equatable {
    /// The server stored it.
    case saved
    /// No signal: kept in the outbox on this phone and sent in order later.
    case queued
    /// An append may already be committed. Only a read can resolve it automatically.
    case checking
    case failed(String)

    var message: String {
        switch self {
        case .saved: "Added to the job’s notes."
        case .queued: "Saved on this phone · sends when you’re back online."
        case .checking: "Saved on this phone. Checking whether the office received it."
        case .failed(let reason): reason
        }
    }

    var succeeded: Bool { self == .saved || self == .queued || self == .checking }
}

/// The job screen, Field Mode, closeout, equipment scanner and checklist all
/// prepare a durable note before the first request can leave this phone.
@MainActor
enum JobNotePoster {
    /// `POST /v1/jobs/{id}/notes` accepts 1–10000 UTF-16 units (docs/audits/field-contracts.md).
    static let maxLength = 10_000

    static func canPost(_ session: SessionController) -> Bool { session.can("job.note", feature: "jobs") }

    static func post(_ body: String, jobID: String, api: APIClient, session: SessionController, outbox: FieldOutbox,
                     onSaved: (JobNoteRecord) -> Void = { _ in }) async -> JobNotePostResult {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failed("There’s nothing to add yet.") }
        guard trimmed.utf16.count <= maxLength else { return .failed("This note is too long for one job note.") }
        guard canPost(session) else { return .failed("Your role can’t add notes to this job.") }
        guard !Task.isCancelled else { return .failed("The note wasn’t sent. Try again.") }
        let read = SessionRead(session)
        let changed = JobNotePostResult.failed("The workspace changed. Check the job before saving this note.")
        guard read.isCurrent(session), let actor = session.user?.id, let organization = session.activeOrganization?.id,
              let context = outbox.captureContext(matchingActorID: actor, organizationID: organization) else { return changed }
        func current() -> Bool {
            read.isCurrent(session) && canPost(session) &&
                outbox.captureContext(matchingActorID: actor, organizationID: organization) == context
        }
        // A repeated tap or a restored draft can arrive before reconciliation.
        // Reuse the pending receipt only within this job and verified binding.
        let payload = OutboxEntry.NotePayload(jobId: jobID, body: trimmed)
        if let prior = outbox.pendingNotes(for: jobID).first(where: {
            $0.actorId == actor && $0.organizationId == organization && $0.action == .note(payload)
        }) {
            guard prior.state == .pending else { return .failed("Review this note in Saved Work before trying again.") }
            return prior.attempted == true ? .checking : .queued
        }
        let offline = session.isOffline || api.knownOffline
        // Save an unsent copy first. If the phone stops during the initial
        // read, the same receipt can resume safely on the next launch.
        guard let receipt = outbox.enqueue(.note(payload), policyVersion: session.policyVersion ?? 0,
                                           requirePersistence: true, protectNoteRetry: true) else {
            return .failed("This phone couldn’t keep the note. Free up space and try again.")
        }
        if offline { return .queued }
        return await outbox.whileComposingNote(receipt) {
            guard await outbox.prepareNoteAppend(receipt, api: api, current: current) else {
                return current() ? .queued : changed
            }
            do {
                let saved = try await api.addFieldNote(jobID, body: trimmed)
                guard current() else { return changed }
                guard saved.jobId == jobID, saved.organizationId == organization,
                      saved.authorUserId == actor, saved.body == trimmed else { return .checking }
                outbox.dismiss(receipt)
                onSaved(saved)
                return .saved
            } catch {
                guard current() else { return changed }
                if RetryKey<String>.isDefinite(error) || (error as? Problem)?.status == 429 {
                    outbox.dismiss(receipt)
                    return .failed(error.localizedDescription)
                }
                // iOS can even report a disconnected network after the server
                // accepted the note. Only reconciliation may retire this attempt.
                return .checking
            }
        }
    }
}

/// Files a photo through the Photos tab's on-phone queue (`JobMediaView.enqueueDerived`): saved to
/// disk first with a fresh client asset ID, then uploaded when the connection allows.
@MainActor
enum JobPhotoAttach {
    enum Failure: LocalizedError {
        case notAllowed, workspaceChanged, tooLarge
        var errorDescription: String? {
            switch self {
            case .notAllowed: "Your role can’t add photos to this job."
            case .workspaceChanged: "Your workspace changed. Return to the original job before adding photos."
            case .tooLarge: "This photo is too large to save."
            }
        }
    }

    static func canAttach(_ session: SessionController) -> Bool { session.can("job.edit", feature: "jobs") }

    static func save(_ image: UIImage, jobID: String, caption: String, prefix: String,
                     api: APIClient, session: SessionController, pendingMedia: PendingMediaStore) throws {
        guard canAttach(session) else { throw Failure.notAllowed }
        guard let actor = session.user?.id, let organization = session.activeOrganization?.id, let origin = api.normalizedOrigin,
              let context = pendingMedia.captureContext(matching: PendingMediaScope(actorID: actor, organizationID: organization, origin: origin))
        else { throw Failure.workspaceChanged }
        guard let data = JobMediaView.jpeg(image) else { throw Failure.tooLarge }
        let capturedAt = Date()
        let stamp = capturedAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        let media = PendingMedia(id: UUID().uuidString, jobID: jobID, filename: "\(prefix)-\(stamp).jpg", tags: [],
                                 capturedAt: capturedAt, kind: "photo", mime: "image/jpeg", caption: caption)
        try pendingMedia.save(media, data: data, context: context)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Task { await pendingMedia.drain(api: api, jobID: jobID, canUpload: { session.can("job.edit", feature: "jobs") }) }
    }
}

// MARK: - Call the office

/// The workspace's business phone: the `primary_phone` organization fact that web Settings ›
/// Organization and Company details edit (`GET /v1/organization/profile`). Nil when the fact is
/// empty or this role can't read the profile; nothing is ever hard-coded.
struct OfficeContact: Equatable {
    let name: String
    let phone: String

    /// Digits and a leading + only, for `tel:` and `sms:`.
    var dialable: String {
        let trimmed = phone.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.filter(\.isNumber)
        return trimmed.hasPrefix("+") ? "+" + digits : digits
    }
    var callURL: URL? { dialable.count >= 3 ? URL(string: "tel:\(dialable)") : nil }
    var textURL: URL? { dialable.count >= 3 ? URL(string: "sms:\(dialable)") : nil }

    /// The last answer per workspace for this launch, so the buttons don't flicker per screen.
    @MainActor private static var memory: [String: OfficeContact?] = [:]

    @MainActor
    static func load(api: APIClient, session: SessionController) async -> OfficeContact? {
        guard let organization = session.activeOrganization else { return nil }
        if let known = memory[organization.id] { return known }
        do {
            let profile = try await api.organizationProfile()
            guard profile.organizationId == organization.id else { return nil }
            let contact = profile.value("primary_phone").flatMap { raw -> OfficeContact? in
                let phone = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return phone.isEmpty ? nil : OfficeContact(name: organization.name, phone: phone)
            }
            memory[organization.id] = contact
            return contact
        } catch {
            // 403 (role can't read the profile) or no signal: show nothing rather than guess.
            return nil
        }
    }

    @MainActor static func clearAll() { memory = [:] }
}

#if DEBUG
/// `--paper-preview-screen tool-scan | tool-checklist | tool-checklist-pick`: the on-site tools on
/// fixed data. The scan shows the photo fallback (as in the simulator) with canned OCR lines.
struct OnsiteToolsPreview: View {
    let screen: String
    @EnvironmentObject private var session: SessionController

    static let plateLines = [
        "CARRIER CORPORATION  INDIANAPOLIS, IN",
        "MODEL NO. 24ACC636A003",
        "SERIAL NO. 1219E56789",
        "MFG DATE 03/2019",
        "VOLTS 208/230  PH 1  HZ 60",
        "COMPRESSOR RLA 14.1  LRA 77",
    ]

    var body: some View {
        Group {
            switch screen {
            case "tool-scan":
                DataPlateScannerSheet(jobID: PaperPreview.jobID, customerID: PaperPreview.customerID, previewLines: Self.plateLines) {}
            case "tool-checklist":
                JobChecklistSheet(jobID: PaperPreview.jobID,
                                  previewRun: ChecklistRun(templateID: "hvac-service", done: ["thermostat", "filter", "pressure-suction", "amps"],
                                                           readings: ["pressure-suction": "118", "amps": "14.6"], photos: ["filter": 1])) {}
            case "tool-checklist-server":
                ServerChecklistPreviewHost()
            default:
                JobChecklistSheet(jobID: PaperPreview.jobID) {}
            }
        }
        .task { if session.phase != .ready { await session.restore() } }
    }
}

/// The server-kept checklist sheet on sample data (`--paper-preview-screen tool-checklist-server`).
private struct ServerChecklistPreviewHost: View {
    @State private var sample = ChecklistPreviewData.model()

    var body: some View {
        JobServerChecklistSheet(jobID: PaperPreview.jobID, model: sample.0, opening: sample.1, startsOnList: sample.1 == nil) {}
    }
}
#endif
