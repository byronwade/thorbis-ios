import Foundation

/// Work on this phone that the server doesn't have, wherever it waits: the outbox, photos and
/// documents, checklists, team goals, and company details changed without signal. Each has a store
/// of its own; here they are counted and cleared together, so the question asked before somebody
/// leaves a company names everything that goes with it.
struct UnsentWork: Equatable {
    var changes = 0
    /// Photos and documents.
    var files = 0
    /// Checklists started or filled in here, however many answers they hold.
    var checklists = 0

    var total: Int { changes + files + checklists }

    /// What one person has waiting for these companies, whichever of them is open.
    @MainActor
    static func waiting(actorID: String, organizationIDs: [String], origin: String?, outbox: FieldOutbox, media: PendingMediaStore,
                        defaults: UserDefaults = .standard) -> UnsentWork {
        organizationIDs.reduce(into: UnsentWork()) { work, organizationID in
            work.changes += outbox.unsentCount(actorID: actorID, organizationID: organizationID)
                + PendingTeamGoalEdits(defaults: defaults).edits(actorID: actorID, organizationID: organizationID).count
                + PendingOrganizationFacts(defaults: defaults).changes(actorID: actorID, organizationID: organizationID).count
            if let origin {
                work.files += media.unsentCount(PendingMediaScope(actorID: actorID, organizationID: organizationID, origin: origin))
            }
            let owner = ChecklistDraftStore.owner(actorID: actorID, organizationID: organizationID)
            work.checklists += ChecklistDraftStore.unsentCount(owner: owner, defaults: defaults)
                + JobChecklistStore.unsentCount(owner: owner, defaults: defaults)
        }
    }

    /// This person left that company, so none of it can ever be sent. The outbox and the photos
    /// clear their own (`clearWorkspace`).
    @MainActor
    static func forget(actorID: String, organizationID: String, defaults: UserDefaults = .standard) {
        PendingTeamGoalEdits(defaults: defaults).clear(actorID: actorID, organizationID: organizationID)
        PendingOrganizationFacts(defaults: defaults).clear(actorID: actorID, organizationID: organizationID)
        let owner = ChecklistDraftStore.owner(actorID: actorID, organizationID: organizationID)
        ChecklistDraftStore.clear(owner: owner, defaults: defaults)
        JobChecklistStore.clear(owner: owner, defaults: defaults)
    }
}
