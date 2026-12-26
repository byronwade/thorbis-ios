import SwiftUI

/// What signing out would take with it. It deletes every change, photo and document on this phone
/// that hasn't been sent, for every company, so each way out says so first (design.thorbis.com
/// MA-17): Settings, the company list, Create company and an invitation.
enum SignOutLoss {
    /// The words for what would be deleted, or nil when everything has been sent.
    @MainActor
    static func warning(media: PendingMediaStore, outbox: FieldOutbox) -> String? {
        let words = media.signOutWarning(outboxWarning: outbox.signOutWarning)
        return isNamed(in: words) ? words : nil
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
