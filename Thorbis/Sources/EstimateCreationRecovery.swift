import Foundation

/// Controls the two-step create and attach flow once the server has returned an estimate ID.
/// This does not resolve an interrupted create whose outcome is unknown.
struct EstimateCreationRecovery {
    let isSaving: Bool
    let savedEstimateID: String?
    let createOutcomeUncertain: Bool

    init(isSaving: Bool, savedEstimateID: String?, createOutcomeUncertain: Bool = false) {
        self.isSaving = isSaving
        self.savedEstimateID = savedEstimateID
        self.createOutcomeUncertain = createOutcomeUncertain
    }

    /// These client/server input or authorization rejections are definitive; other responses
    /// can follow a commit and must not enable another creation in this editor. A request that
    /// never left the phone (`neverReachedServer`) created nothing either. A timeout or a dropped
    /// connection is not that: the server may have it.
    static func isDefinitiveRejection(_ error: Error) -> Bool {
        if error.neverReachedServer { return true }
        guard let status = (error as? Problem)?.status else { return false }
        return [400, 403, 404, 409, 413, 422].contains(status)
    }

    /// What a create that came back without an estimate means for the form that sent it.
    enum FailedCreate: Equatable {
        /// The server refused it, or this phone had no signal to send it with: nothing was saved.
        case nothingSaved
        /// It may have been saved, and the server keeps one estimate for the form's key (`NewRecordKey`), so the
        /// same form can be saved again and gets that estimate back.
        case saveAgain
        /// It may have been saved, and another try could make a second estimate.
        case held
    }

    /// - Parameter wasOffline: there was no signal when Save was pressed. Without it, "no connection" can also be
    ///   the answer to a request that went out just before the signal dropped (`neverLeavesThePhone`).
    static func failedCreate(_ error: Error, serverSavesOnce: Bool, wasOffline: Bool) -> FailedCreate {
        if error.neverReachedServer ? wasOffline : isDefinitiveRejection(error) { return .nothingSaved }
        return serverSavesOnce ? .saveAgain : .held
    }

    static func saveAgainMessage(_ error: Error) -> String { error.neverReachedServer ? needsConnection : saveAgain }

    static let needsConnection = "Saving an estimate needs a connection. Your text is still here. Save it when you have signal."
    static let saveAgain = "The save could not be confirmed. Save it again when you have signal. It won\u{2019}t make a second estimate."

    static let createRefused = "You can\u{2019}t create estimates yet. Your office needs to turn this on."

    /// What to show when saving fails for sure. A price book price typed lower counts as a discount,
    /// with or without a discount line, so a refused discount is told apart first. Any other 403 on
    /// the create itself gets plain words instead of the server's; everything else keeps its own message.
    static func refusalMessage(_ error: Error, creating: Bool) -> String {
        if let problem = error as? Problem, problem.status == 403, problem.detail?.contains("estimate.discount") == true {
            return EstimateSaveFailure.discountOverLimitMessage
        }
        if error.neverReachedServer { return needsConnection }
        if creating, let problem = error as? Problem, problem.status == 403 { return createRefused }
        return error.localizedDescription
    }

    var canEdit: Bool { !isSaving && savedEstimateID == nil }

    /// Verify the create response against the submitted scope and money, allowing the server
    /// to add line IDs, capture timestamps and original price-book snapshot metadata. The sales
    /// tax line is the server's own: it was never submitted, so it is not a difference.
    static func matchesSubmittedTerms(_ request: FieldEstimateCreate, created: EstimateRecord) -> Bool {
        let savedLines = created.lines.charges
        guard created.customerId == request.customerId, created.title == request.title,
              created.status == "draft", (created.options ?? []).isEmpty,
              savedLines.count == request.lines.count else { return false }
        return zip(request.lines, savedLines).allSatisfy { requested, saved in
            guard requested.description == saved.description, requested.quantity == saved.quantity,
                  requested.unitPrice == saved.unitPrice || isMemberPriced(requested, saved: saved) else { return false }
            if (requested.showToCustomer ?? true) != (saved.showToCustomer ?? true) { return false }
            switch requested.source ?? .manual {
            case .manual: return saved.source == nil || saved.source?.kind == "manual"
            case let .priceBookSelection(id, revision):
                return saved.source?.kind == "price_book" &&
                    saved.source?.priceBookItemId?.lowercased() == id.lowercased() &&
                    saved.source?.priceBookRevision == revision
            case .unsupported: return false
            }
        }
    }

    /// The server charges a member the member price for a price-book line sent at list price:
    /// it stores the lower price, marks `unit_price` overridden and keeps the list price as the
    /// original. That is the submitted line, not a different one.
    private static func isMemberPriced(_ requested: FieldEstimateLineInput, saved: FieldLine) -> Bool {
        guard case .priceBookSelection = requested.source ?? .manual, let source = saved.source,
              source.kind == "price_book", source.overriddenFields?.contains("unit_price") == true,
              source.originalUnitPrice == requested.unitPrice else { return false }
        return saved.unitPrice.currency == requested.unitPrice.currency &&
            saved.unitPrice.amount >= 0 && saved.unitPrice.amount < requested.unitPrice.amount
    }

    enum GroupResult { case preserved, missing, conflicting }

    static func groupResult(_ request: FieldEstimateCreate, created: EstimateRecord) -> GroupResult {
        let savedLines = created.lines.charges
        guard request.lines.count == savedLines.count else { return .conflicting }
        var missing = false
        for (requested, saved) in zip(request.lines, savedLines) {
            guard let group = requested.group else { continue }
            guard let actual = saved.group else { missing = true; continue }
            if actual != group { return .conflicting }
        }
        return missing ? .missing : .preserved
    }

    /// A fresh read must preserve the saved terms and identity. Storage can normalize record
    /// timestamps without changing what was saved, so those two metadata fields are excluded. So is
    /// the sales tax line: the server leaves it out of its answer to a create and shows it in a read.
    static func matchesSavedEstimate(_ saved: EstimateRecord, latest: EstimateRecord) -> Bool {
        saved.id == latest.id && saved.organizationId == latest.organizationId &&
        saved.customerId == latest.customerId && saved.createdByUserId == latest.createdByUserId &&
        saved.locationId == latest.locationId && saved.status == latest.status &&
        saved.currentRevisionNumber == latest.currentRevisionNumber && saved.title == latest.title &&
        saved.lines.charges == latest.lines.charges && optionsMatch(saved.options, latest.options) &&
        saved.sentAt == latest.sentAt &&
        saved.approvedAt == latest.approvedAt && saved.declinedAt == latest.declinedAt &&
        saved.approvalSignature == latest.approvalSignature
    }

    /// Each option as it was written. Its total carries the sales tax, so the lines are compared
    /// and the total only when neither side has any.
    private static func optionsMatch(_ saved: [FieldEstimateOption]?, _ latest: [FieldEstimateOption]?) -> Bool {
        guard let saved, let latest else { return saved == nil && latest == nil }
        guard saved.count == latest.count else { return false }
        return zip(saved, latest).allSatisfy { old, new in
            old.id == new.id && old.title == new.title && old.description == new.description &&
            old.currency == new.currency && old.lines.charges == new.lines.charges &&
            (old.totalAmount == new.totalAmount || !(old.lines + new.lines).salesTaxLines.isEmpty)
        }
    }

    static func isExpectedLink(_ link: JobEstimateLink, jobID: String, estimateID: String) -> Bool {
        link.jobId == jobID && link.estimateId == estimateID
    }

    func mayProceed(validDraft: Bool) -> Bool {
        !isSaving && (savedEstimateID != nil || (!createOutcomeUncertain && validDraft))
    }
}

/// Identity and transport generation at submission; a saved result belongs only to this scope.
struct EstimateCreationScope: Equatable {
    let actorID: String
    let organizationID: String
    let sessionGeneration: UUID
    let authorityRevision: UUID
    let requestGeneration: UUID
    let origin: String

    /// Ordinary authority refresh may be rechecked, but never rebind to another session or tenant.
    func sameIdentityAndTransport(as other: Self) -> Bool {
        actorID == other.actorID && organizationID == other.organizationID &&
        sessionGeneration == other.sessionGeneration && requestGeneration == other.requestGeneration && origin == other.origin
    }
}
