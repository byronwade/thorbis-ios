import Foundation
import Security

/// What this phone still holds for a person after `SessionController.onSignedOut` has run, removed
/// when their account is deleted.
///
/// Signing out keeps these on purpose: they are the person's own books and choices for the next time
/// they sign in here, and the server has no copy. After a deletion there is no next time. A person
/// who signed out before anybody heard how it went has a month to come back to them.
///
/// Left alone: what everybody who signs in to a company on this phone shares and only this phone
/// holds (vendors and purchase orders, the pipeline, campaigns, notes about customers). Those are
/// company records, which stay; erasing them would take a coworker's only copy.
@MainActor
enum DeletedAccountCleanup {
    static func run(_ watch: AccountDeletionWatch, directory: URL? = nil, defaults: UserDefaults = .standard,
                    favorites: ScopedRecordFavorites? = nil, temporary: URL? = FileManager.default.temporaryDirectory) {
        eraseBooks(of: watch.userID, companyIDs: watch.companyIDs, directory: directory)
        (favorites ?? ScopedRecordFavorites.shared).forget(actorID: watch.userID)
        eraseChoices(of: watch.userID, defaults: defaults)
        // Erased a month later, somebody else may be signed in here. What can't be traced to a person
        // could be theirs.
        let nobodyElse = !watch.isForgotten(at: Date())
        if nobodyElse, let temporary { empty(temporary) }
        // Tests bring their own folder and defaults; the Keychain and the shared cache are the app's.
        guard defaults == .standard else { return }
        eraseKeychain(of: watch.userID, nobodyElse: nobodyElse)
        if nobodyElse { URLCache.shared.removeAllCachedResponses() }
    }

    /// Hours, receipts, truck stock, licenses, equipment and agreements kept per company, and the
    /// saved signature. The file names are hashes, so only the companies the phone knew can be found.
    /// Each goes on its own: one file that can't be removed must not keep the others.
    static func eraseBooks(of userID: String, companyIDs: [String], directory: URL?) {
        try? SavedSignatureStore.erase(actorID: userID, directory: directory)
        for company in companyIDs {
            try? LocalWorkspaceRecords.erasePartition(actorID: userID, organizationID: company, directory: directory)
            try? TimeClockStore.erasePartition(userID: userID, organizationID: company, directory: directory)
            try? ReceiptsStore.erasePartition(organizationID: company, userID: userID, directory: directory)
            try? TruckStockStore.erasePartition(organizationID: company, userID: userID, directory: directory)
            try? TrainingRecords.erasePartition(actorID: userID, organizationID: company, directory: directory)
        }
    }

    /// The first screen, calls already heard, the last scorecard: every setting named after the person.
    static func eraseChoices(of userID: String, defaults: UserDefaults) {
        let startup = StartupDestinationScope.prefix(actor: userID)
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(startup) || key.localizedCaseInsensitiveContains(userID) {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: ArrivalNudgeDismissals.key)
    }

    /// Unfinished refunds, customer edits and emails, which are kept in the Keychain to survive a crash.
    private static func eraseKeychain(of userID: String, nobodyElse: Bool) {
        let actor = userID.lowercased()
        erase("com.thorbis.field.payment-refund-intent") { $0.lowercased().hasPrefix("\(actor):") }
        erase("com.thorbis.field.customer-self-edit-recovery") { account in
            Data(base64Encoded: account)
                .flatMap { try? JSONDecoder().decode(CustomerSelfEditRecoveryScope.self, from: $0) }?
                .actorID.lowercased() == actor
        }
        // These are named by a hash that can't be traced to a person, so every unfinished email goes.
        if nobodyElse { erase("com.thorbis.field.inbox-email-recovery") { _ in true } }
    }

    private static func erase(_ service: String, where belongs: (String) -> Bool) {
        let search: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                     kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var found: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess,
              let items = found as? [[String: Any]] else { return }
        for account in items.compactMap({ $0[kSecAttrAccount as String] as? String }) where belongs(account) {
            let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                       kSecAttrAccount as String: account]
            SecItemDelete(item as CFDictionary)
        }
    }

    /// Papers and photos opened or shared from the app.
    private static func empty(_ folder: URL) {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? FileManager.default.removeItem(at: item) }
    }
}
