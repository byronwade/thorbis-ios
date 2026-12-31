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

    static let createRefused = "You can\u{2019}t create estimates yet. Your office needs to turn this on."

    /// Beside the buttons when the create never left the phone. They stay on.
    static let notSent = "No connection, so nothing was saved. Your estimate is still here. Try again when you\u{2019}re back online."

    /// What to show when saving fails for sure. A price book price typed lower counts as a discount,
    /// with or without a discount line, so a refused discount is told apart first. Any other 403 on
    /// the create itself gets plain words instead of the server's; everything else keeps its own message.
    static func refusalMessage(_ error: Error, creating: Bool) -> String {
        if let problem = error as? Problem, problem.status == 403, problem.detail?.contains("estimate.discount") == true {
            return EstimateSaveFailure.discountOverLimitMessage
        }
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
              created.status == "draft",
              savedLines.count == request.lines.count else { return false }
        let mainLinesMatch = zip(request.lines, savedLines).allSatisfy { requested, saved in
            submittedLineMatches(requested, saved: saved)
        }
        guard mainLinesMatch else { return false }
        guard let requestedOptions = request.options else {
            return (created.options ?? []).isEmpty
        }
        guard let createdOptions = created.options, createdOptions.count == requestedOptions.count else {
            return false
        }
        return zip(requestedOptions, createdOptions).allSatisfy { requested, saved in
            let savedCharges = saved.lines.charges
            guard requested.id.lowercased() == saved.id.lowercased(),
                  requested.title == saved.title,
                  requested.description == saved.description,
                  savedCharges.count == requested.lines.count else { return false }
            return zip(requested.lines, savedCharges).allSatisfy { submittedLineMatches($0, saved: $1) }
        }
    }

    private static func submittedLineMatches(_ requested: FieldEstimateLineInput, saved: FieldLine) -> Bool {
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
        var missing = false
        func compatible(_ inputs: [FieldEstimateLineInput], _ savedLines: [FieldLine]) -> Bool {
            let charges = savedLines.charges
            guard inputs.count == charges.count else { return false }
            for (requested, saved) in zip(inputs, charges) {
                guard let group = requested.group else { continue }
                guard let actual = saved.group else { missing = true; continue }
                if actual != group { return false }
            }
            return true
        }

        // Top-level charges mirror the first option. The remaining options can have
        // different groupings and must be checked before the customer sees them.
        let requested = request.options ?? []
        let saved = created.options ?? []
        guard compatible(request.lines, created.lines), requested.count == saved.count else { return .conflicting }
        for (input, option) in zip(requested, saved) {
            guard input.id.lowercased() == option.id.lowercased(),
                  compatible(input.lines, option.lines) else { return .conflicting }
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
