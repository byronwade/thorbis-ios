import SwiftUI

/// What signing out would take with it. It deletes every change, photo, document, checklist and
/// settings change on this phone that hasn't been sent, for every company, so each way out says so
/// first (design.thorbis.com MA-17): Settings, the company list, Create company and an invitation.
/// A new kind of work that `onSignedOut` deletes before it was sent is counted here too.
enum SignOutLoss {
    /// The words for what would be deleted, or nil when everything has been sent.
    @MainActor
    static func warning(media: PendingMediaStore, outbox: FieldOutbox, defaults: UserDefaults = .standard) -> String? {
        let text = Self.words(media: media, outbox: outbox, defaults: defaults)
        return isNamed(in: text) ? text : nil
    }

    /// What Settings shows: the same words, or that only saved copies go.
    @MainActor
    static func words(media: PendingMediaStore, outbox: FieldOutbox, defaults: UserDefaults = .standard) -> String {
        let saved = media.signOutWarning(outboxWarning: outbox.signOutWarning)
        var lost: [String] = []
        let checklists = ChecklistDraftStore.unsentSlots(defaults: defaults)
            .union(JobChecklistStore.unsentSlots(defaults: defaults)).count
        if checklists > 0 {
            lost.append(checklists == 1
                ? "The checklist on 1 job hasn't been sent. Signing out deletes it."
                : "The checklists on \(checklists) jobs haven't been sent. Signing out deletes them.")
        }
        let settings = PendingOrganizationFacts(defaults: defaults).count + PendingTeamGoalEdits(defaults: defaults).count
        if settings > 0 {
            lost.append(settings == 1
                ? "1 change to your company settings hasn't been sent. Signing out deletes it."
                : "\(settings) changes to your company settings haven't been sent. Signing out deletes them.")
        }
        guard !lost.isEmpty else { return saved }
        return ((isNamed(in: saved) ? [saved] : []) + lost).joined(separator: " ")
    }

    /// Whether the stores' sign-out words speak of unsent work, or only of the saved copies.
    static func isNamed(in words: String) -> Bool { words.contains("Signing out deletes") }
}

/// "Sign out of Thorbis?", with what would be deleted when something on this phone is unsent.
private struct SignOutConfirm: ViewModifier {
    @Binding var isPresented: Bool
    let signOut: () -> Void
    @EnvironmentObject private var outbox: FieldOutbox
    @EnvironmentObject private var pendingMedia: PendingMediaStore

    func body(content: Content) -> some View {
        content.thorbisConfirm(
            "Sign out of Thorbis?",
            // Counting reads the saved queues from the disk, so it is done only while the question is up.
            message: isPresented ? SignOutLoss.warning(media: pendingMedia, outbox: outbox) : nil,
            isPresented: $isPresented,
            actions: [ThorbisConfirmAction("Sign out", role: .destructive, action: signOut)]
        )
    }
}

extension View {
    /// The sign-out question for every place but Settings, which has its own sheet (`SignOutSheet`).
    func signOutConfirm(isPresented: Binding<Bool>, signOut: @escaping () -> Void) -> some View {
        modifier(SignOutConfirm(isPresented: isPresented, signOut: signOut))
    }
}
