import Foundation

enum EstimateRevisionEditorError: Error, LocalizedError, Equatable {
    case unsupportedStatus
    case missingRevision
    case titleRequired
    case titleTooLong
    case noLines
    case tooManyLines
    case descriptionRequired
    case descriptionTooLong
    case priceBookOriginalTooLong
    case invalidQuantity
    case invalidPrice
    case archivedPriceBookItem
    case invalidPriceBookSelection
    case tooManyOptions
    case invalidOptionID
    case duplicateOptionID
    case optionTitleRequired
    case optionTitleTooLong
    case optionDescriptionTooLong
    case missingLine
    case unsupportedLineSource
    case optionFeatureRequired
    case discountCapabilityRequired

    var errorDescription: String? {
        switch self {
        case .unsupportedStatus: "Only a draft, sent, or declined estimate can be edited here."
        case .missingRevision: "This estimate has no current revision to revise. Refresh it and try again."
        case .missingLine: "That line is no longer on this estimate."
        case .titleRequired: "Enter a title for the estimate."
        case .titleTooLong: "Estimate titles can contain up to 200 characters."
        case .noLines: "An estimate needs at least one line item."
        case .tooManyLines: "An estimate can contain up to 500 line items."
        case .descriptionRequired: "Enter a description for each line item."
        case .descriptionTooLong: "Line item descriptions can contain up to 200 characters."
        case .priceBookOriginalTooLong: "A price book item's original description is too long for an estimate. Ask your office to update it, then add it again."
        case .invalidQuantity: "Quantity must be a whole number from 1 to 100,000."
        case .invalidPrice: "Enter a USD price with no more than two decimal places and no more than $1,000,000 per unit."
        case .archivedPriceBookItem: "Archived Price Book items cannot be added to an estimate."
        case .invalidPriceBookSelection: "The Price Book item has no valid current revision or USD price."
        case .tooManyOptions: "An estimate can contain up to eight option packages."
        case .invalidOptionID: "An option package has an invalid identity. Remove it and add it again."
        case .duplicateOptionID: "Option package identities must be unique."
        case .optionTitleRequired: "Enter a title for each option package."
        case .optionTitleTooLong: "Option package titles can contain up to 200 characters."
        case .optionDescriptionTooLong: "Option descriptions can contain up to 500 characters."
        case .unsupportedLineSource: "This version of Thorbis can't change some of these lines. Update the app to revise this estimate."
        case .optionFeatureRequired: "This estimate includes option packages. Your account needs estimate option signing access to create a replacement draft without dropping them."
        case .discountCapabilityRequired: "Your account cannot add credit lines to estimate revisions."
        }
    }
}

struct EstimateRevisionLineDraft: Identifiable, Equatable {
    let id: UUID
    let originalLineID: String?
    var description: String
    var quantity: String
    var unitPrice: String
    var source: FieldEstimateLineSourceInput?
    /// Work or Materials in the builder (EB-09). Display only until the server stores it.
    var group: EstimateLineGroup
    /// The price book wording and price this line started from, for "Edited" and Reset (EB-10).
    var priceBookOriginal: PriceBookLineOriginal?
    /// False only for a line loaded from the server until the catalog sorts it once; a group the
    /// person picks is never overwritten by a later catalog refresh.
    var groupSettled: Bool
    /// EB-13: false when this material is folded into one "Materials" line for the customer.
    var showToCustomer: Bool
    /// True once the person drags or moves this line to a group, so a move on a line saved
    /// before groups were stored still counts as a change to save.
    var movedByPerson = false
    /// What the saved line said about sales tax, sent back as it was. Nil when it said nothing.
    var taxable: Bool?
    /// The price book sells this item without sales tax. The server applies that itself; here it only
    /// keeps the expected tax right.
    var untaxedInPriceBook = false
    /// These belong to the open editor only. Requests still carry just the agreed dollar amount.
    var savedCredit: EstimateDiscount.SavedCredit?
    var automaticCreditPrice: String?

    /// Counts toward the sales tax shown while editing.
    var countsForSalesTax: Bool { taxable ?? !untaxedInPriceBook }

    init(id: UUID = UUID(), originalLineID: String? = nil, description: String,
         quantity: String, unitPrice: String, source: FieldEstimateLineSourceInput? = nil,
         group: EstimateLineGroup = .work, priceBookOriginal: PriceBookLineOriginal? = nil,
         groupSettled: Bool = true, showToCustomer: Bool = true,
         taxable: Bool? = nil, untaxedInPriceBook: Bool = false) {
        self.id = id
        self.originalLineID = originalLineID
        self.description = description
        self.quantity = quantity
        self.unitPrice = unitPrice
        self.source = source
        self.group = group
        self.priceBookOriginal = priceBookOriginal
        self.groupSettled = groupSettled
        self.showToCustomer = showToCustomer
        self.taxable = taxable
        self.untaxedInPriceBook = untaxedInPriceBook
    }
}

struct EstimateRevisionOptionDraft: Identifiable, Equatable {
    var id: String
    var title: String
    var description: String
    var lines: [EstimateRevisionLineDraft]
}

extension Array where Element == EstimateRevisionOptionDraft {
    /// Number the whole set on a collision. Numbering just the duplicates could
    /// generate a destination that matches a different, user-entered title.
    var itemDestinations: [(title: String, subtitle: String?)] {
        let names = enumerated().map { index, option in
            let title = option.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? "Option \(index + 1)" : title
        }
        let keys = names.map { $0.folding(options: .caseInsensitive, locale: .current) }
        let numberAll = Set(keys).count != count
        return names.enumerated().map { index, name in
            let number = "Option \(index + 1)"
            if name == number { return (number, nil) }
            return numberAll ? ("\(number) · \(name)", nil) : (name, number)
        }
    }

    /// A copied option keeps the amounts it was given. Match existing packages by identity,
    /// since removing a package or moving one must never change a neighbor's discount.
    mutating func settlePercentDiscounts(after old: Self, storesGroups: Bool, memberPricing: MemberPricing?) {
        for index in indices {
            let id = self[index].id
            guard let before = old.first(where: { $0.id == id }), before.lines != self[index].lines else { continue }
            self[index].lines.settlePercentDiscounts(after: before.lines, storesGroups: storesGroups, memberPricing: memberPricing)
        }
    }

    func awaitingMemberPrice(for customerID: String, pricedCustomerID: String?) -> Bool {
        contains { $0.lines.awaitingMemberPrice(for: customerID, pricedCustomerID: pricedCustomerID) }
    }

    mutating func repricePercentDiscounts(from previous: MemberPricing?, to current: MemberPricing?, storesGroups: Bool) {
        for index in indices {
            self[index].lines.repricePercentDiscounts(from: previous, to: current, storesGroups: storesGroups)
        }
    }
}

struct EstimateRevisionEditorState: Equatable {
    private(set) var estimate: EstimateRecord
    var title: String
    var lines: [EstimateRevisionLineDraft]
    var options: [EstimateRevisionOptionDraft]
    /// The workspace stores each line's group and the materials switch (`estimate_line_groups`).
    var storesLineGroups = false
    /// The rate on an older version being restored, when the estimate itself has no tax to go by.
    private var restoredTaxRate: Double?

    /// The sales tax lines are never drafts: they are the server's, shown by `salesTax(optionID:)`.
    init(estimate: EstimateRecord) {
        self.estimate = estimate
        title = estimate.title
        lines = estimate.lines.charges.map(Self.draftLine)
        options = (estimate.options ?? []).map { option in
            EstimateRevisionOptionDraft(
                id: option.id,
                title: option.title,
                description: option.description,
                lines: option.lines.charges.map(Self.draftLine)
            )
        }
    }

    /// Paper 35E "Restore this version": the form opens on an older sent version's title, lines and
    /// options (line sources, groups and the materials switch included) over the current estimate.
    /// Nothing else changes: saving sends them through the same revise request, against the
    /// estimate's current revision number, so the server makes a new version and keeps the old ones.
    init(estimate: EstimateRecord, restoring revision: EstimateRevisionRecord) {
        self.estimate = estimate
        title = revision.title
        lines = revision.lines.charges.map(Self.draftLine)
        options = (revision.options ?? []).map { option in
            EstimateRevisionOptionDraft(
                id: option.id,
                title: option.title,
                description: option.description,
                lines: option.lines.charges.map(Self.draftLine)
            )
        }
        restoredTaxRate = SalesTax.ratePercent(revision.lines + (revision.options ?? []).flatMap(\.lines))
    }

    /// The locked sales tax under the estimate's own lines, or under one option's. Empty when the
    /// saved estimate has no sales tax.
    func salesTax(optionID: String? = nil) -> [SalesTaxRow] {
        let drafts = optionID.map { id in options.first { $0.id == id }?.lines ?? [] } ?? lines
        guard !drafts.isEmpty else { return [] }
        let saved = optionID.map { id in estimate.options?.first { $0.id == id }?.lines ?? [] } ?? estimate.lines
        return SalesTax.rows(
            saved: saved, taxable: drafts.taxableAmount(),
            fallbackRate: SalesTax.ratePercent(estimate.lines + (estimate.options ?? []).flatMap(\.lines)) ?? restoredTaxRate
        )
    }

    /// What the customer would pay: the lines and their sales tax. Nil while a line is unfinished.
    func total(optionID: String? = nil) -> Int? {
        let drafts = optionID.map { id in options.first { $0.id == id }?.lines ?? [] } ?? lines
        return SalesTax.total(drafts.subtotal(), salesTax(optionID: optionID))
    }

    var canRevise: Bool {
        estimate.status == "draft" || estimate.status == "sent" || estimate.status == "declined"
    }

    var hasUnsupportedLineSources: Bool {
        (lines + options.flatMap(\.lines)).contains { draft in
            if case .some(.unsupported) = draft.source { return true }
            return false
        }
    }

    /// Percent discounts follow the work, in the shared lines and in each option on its own.
    mutating func settlePercentDiscounts(after old: EstimateRevisionEditorState, memberPricing: MemberPricing? = nil) {
        lines.settlePercentDiscounts(after: old.lines, storesGroups: storesLineGroups, memberPricing: memberPricing)
        options.settlePercentDiscounts(after: old.options, storesGroups: storesLineGroups, memberPricing: memberPricing)
    }

    var hasCreditLines: Bool {
        (lines + options.flatMap(\.lines)).contains { (Self.parsePrice($0.unitPrice) ?? 0) < 0 }
    }

    var needsDiscountCorrection: Bool {
        lines.contains(where: \.needsDiscountCorrection) || options.contains { $0.lines.contains(where: \.needsDiscountCorrection) }
    }

    var hasChanges: Bool {
        guard Self.cleaned(title) == estimate.title,
              Self.linesMatch(lines, originals: estimate.lines, storesGroups: storesLineGroups),
              options.count == (estimate.options?.count ?? 0) else { return true }
        for (draft, original) in zip(options, estimate.options ?? []) {
            guard draft.id == original.id, Self.cleaned(draft.title) == Self.cleaned(original.title),
                  Self.cleaned(draft.description) == Self.cleaned(original.description),
                  Self.linesMatch(draft.lines, originals: original.lines, storesGroups: storesLineGroups)
            else { return true }
        }
        return false
    }

    mutating func addManualLine() {
        guard lines.count < 500 else { return }
        lines.append(Self.blankLine())
    }

    mutating func removeLine(id: UUID) throws {
        guard canRevise else { throw EstimateRevisionEditorError.unsupportedStatus }
        guard let index = lines.firstIndex(where: { $0.id == id }) else {
            throw EstimateRevisionEditorError.missingLine
        }
        lines.remove(at: index)
    }

    mutating func setQuantity(_ id: UUID, _ quantity: Int) throws {
        guard canRevise else { throw EstimateRevisionEditorError.unsupportedStatus }
        guard (1...100_000).contains(quantity) else { throw EstimateRevisionEditorError.invalidQuantity }
        guard let index = lines.firstIndex(where: { $0.id == id }) else {
            throw EstimateRevisionEditorError.missingLine
        }
        lines[index].quantity = String(quantity)
    }

    mutating func setUnitPrice(_ id: UUID, cents: Int) throws {
        guard canRevise else { throw EstimateRevisionEditorError.unsupportedStatus }
        guard cents.magnitude <= 100_000_000 else { throw EstimateRevisionEditorError.invalidPrice }
        guard let index = lines.firstIndex(where: { $0.id == id }) else {
            throw EstimateRevisionEditorError.missingLine
        }
        lines[index].unitPrice = Self.priceText(cents)
    }

    mutating func moveLine(id: UUID, to destinationIndex: Int) {
        guard let sourceIndex = lines.firstIndex(where: { $0.id == id }),
              lines.indices.contains(destinationIndex), sourceIndex != destinationIndex else { return }
        let line = lines.remove(at: sourceIndex)
        lines.insert(line, at: destinationIndex)
    }

    mutating func addManualLine(optionID: String) {
        guard let index = options.firstIndex(where: { $0.id == optionID }),
              options[index].lines.count < 500 else { return }
        options[index].lines.append(Self.blankLine())
    }

    mutating func addOption() {
        guard options.count < 8 else { return }
        options.append(EstimateRevisionOptionDraft(
            id: UUID().uuidString.lowercased(), title: "", description: "", lines: [Self.blankLine()]
        ))
    }

    /// A new option with these lines (none: filled from the price book next). Returns its id,
    /// or nil at eight options.
    @discardableResult
    mutating func addOption(title: String, description: String = "", lines: [EstimateRevisionLineDraft]) -> String? {
        guard options.count < 8 else { return nil }
        let id = UUID().uuidString.lowercased()
        options.append(EstimateRevisionOptionDraft(id: id, title: String(title.prefix(200)),
                                                   description: String(description.prefix(500)),
                                                   lines: Array(lines.copiedForNewOption().prefix(500))))
        return id
    }

    /// "Copy option": a new option right after the original, with fresh line identities so it
    /// can become Better from Good. Returns its id, or nil at eight options.
    @discardableResult
    mutating func copyOption(id: String) -> String? {
        guard options.count < 8, let index = options.firstIndex(where: { $0.id == id }) else { return nil }
        let original = options[index]
        let base = Self.cleaned(original.title)
        let copy = EstimateRevisionOptionDraft(id: UUID().uuidString.lowercased(),
                                               title: base.isEmpty ? "" : String("\(base) copy".prefix(200)),
                                               description: original.description,
                                               lines: original.lines.copiedForNewOption())
        options.insert(copy, at: index + 1)
        return copy.id
    }

    mutating func moveOption(id: String, by offset: Int) {
        guard let index = options.firstIndex(where: { $0.id == id }), options.indices.contains(index + offset) else { return }
        options.swapAt(index, index + offset)
    }

    mutating func removeOption(id: String) {
        options.removeAll { $0.id == id }
    }

    mutating func addPriceBookItem(_ item: PriceBookListItem, optionID: String? = nil) throws {
        guard canRevise else { throw EstimateRevisionEditorError.unsupportedStatus }
        guard item.archivedAt == nil else { throw EstimateRevisionEditorError.archivedPriceBookItem }
        guard UUID(uuidString: item.id) != nil, (1...Int(Int32.max)).contains(item.revision),
              item.sellPrice.currency == "USD", item.sellPrice.amount.magnitude <= 100_000_000 else {
            throw EstimateRevisionEditorError.invalidPriceBookSelection
        }
        if let optionID {
            guard let index = options.firstIndex(where: { $0.id == optionID }),
                  options[index].lines.addPriceBookItem(item) != nil else {
                throw EstimateRevisionEditorError.tooManyLines
            }
        } else {
            guard lines.addPriceBookItem(item) != nil else { throw EstimateRevisionEditorError.tooManyLines }
        }
    }

    /// Price book materials move to Materials once the catalog says which items they are (EB-09).
    mutating func classify(kinds: [String: String]) {
        lines.classifyGroups(kinds: kinds)
        for index in options.indices { options[index].lines.classifyGroups(kinds: kinds) }
    }

    /// Keeps the person's edits and takes the server's latest read of the same estimate as what
    /// they are saved against (its revision number and `updatedAt`). False when it isn't the same
    /// estimate, or it is no longer one that can be edited.
    mutating func rebase(onto latest: EstimateRecord) -> Bool {
        guard latest.id == estimate.id, latest.organizationId == estimate.organizationId else { return false }
        let before = estimate
        estimate = latest
        guard canRevise else { estimate = before; return false }
        return true
    }

    func makeRequest(optionsFeatureEnabled: Bool, canDiscount: Bool) throws -> FieldEstimateReviseRequest {
        guard canRevise else { throw EstimateRevisionEditorError.unsupportedStatus }
        let revision: Int
        if estimate.status == "draft" {
            revision = estimate.currentRevisionNumber ?? 0
        } else if let current = estimate.currentRevisionNumber, current > 0 {
            revision = current
        } else {
            throw EstimateRevisionEditorError.missingRevision
        }
        guard !hasUnsupportedLineSources else { throw EstimateRevisionEditorError.unsupportedLineSource }
        guard optionsFeatureEnabled || options.isEmpty else {
            throw EstimateRevisionEditorError.optionFeatureRequired
        }
        let cleanedTitle = Self.cleaned(title)
        guard !cleanedTitle.isEmpty else { throw EstimateRevisionEditorError.titleRequired }
        guard cleanedTitle.utf16.count <= 200 else { throw EstimateRevisionEditorError.titleTooLong }
        let requestLines = try Self.makeLines(lines, storesGroups: storesLineGroups)
        guard options.count <= 8 else { throw EstimateRevisionEditorError.tooManyOptions }
        var identities = Set<String>()
        let requestOptions = try options.map { option -> FieldEstimateOptionRequest in
            guard UUID(uuidString: option.id) != nil else { throw EstimateRevisionEditorError.invalidOptionID }
            let identity = option.id.lowercased()
            guard identities.insert(identity).inserted else { throw EstimateRevisionEditorError.duplicateOptionID }
            let optionTitle = Self.cleaned(option.title)
            guard !optionTitle.isEmpty else { throw EstimateRevisionEditorError.optionTitleRequired }
            guard optionTitle.utf16.count <= 200 else { throw EstimateRevisionEditorError.optionTitleTooLong }
            guard option.description.utf16.count <= 500 else { throw EstimateRevisionEditorError.optionDescriptionTooLong }
            return FieldEstimateOptionRequest(
                id: identity,
                title: optionTitle,
                description: Self.cleaned(option.description),
                lines: try Self.makeLines(option.lines, storesGroups: storesLineGroups)
            )
        }
        if !canDiscount,
           (requestLines + requestOptions.flatMap(\.lines)).contains(where: { $0.unitPrice.amount < 0 }) {
            throw EstimateRevisionEditorError.discountCapabilityRequired
        }
        return FieldEstimateReviseRequest(
            expectedRevisionNumber: revision,
            expectedUpdatedAt: estimate.updatedAt,
            title: cleanedTitle,
            lines: requestLines,
            options: requestOptions.isEmpty ? nil : requestOptions
        )
    }

    private static func draftLine(_ line: FieldLine) -> EstimateRevisionLineDraft {
        let source: FieldEstimateLineSourceInput?
        switch line.source?.kind {
        case nil, "manual":
            source = .manual
        case "price_book":
            if let itemID = line.source?.priceBookItemId,
               UUID(uuidString: itemID) != nil,
               let revision = line.source?.priceBookRevision, revision > 0, revision <= Int(Int32.max) {
                source = .priceBookSelection(itemID: itemID, revision: revision)
            } else {
                source = .unsupported("price_book")
            }
        case let kind?:
            source = .unsupported(kind)
        }
        var original: PriceBookLineOriginal?
        if case .priceBookSelection = source, let description = line.source?.originalDescription,
           let price = line.source?.originalUnitPrice, price.currency == "USD" {
            original = PriceBookLineOriginal(description: description, unitPrice: priceText(price.amount))
        }
        let storedGroup = line.group.flatMap(EstimateLineGroup.init(rawValue:))
        return EstimateRevisionLineDraft(
            originalLineID: line.id,
            description: line.description,
            quantity: String(line.quantity),
            unitPrice: priceText(line.unitPrice.amount),
            source: source,
            group: storedGroup ?? .work,
            priceBookOriginal: original,
            // A stored group is the person's choice; only lines saved before groups get sorted.
            groupSettled: storedGroup != nil,
            showToCustomer: line.showToCustomer ?? true,
            taxable: line.taxable
        )
    }

    private static func blankLine() -> EstimateRevisionLineDraft {
        EstimateRevisionLineDraft(description: "", quantity: "1", unitPrice: "", source: .manual)
    }

    private static func makeLines(_ drafts: [EstimateRevisionLineDraft], storesGroups: Bool) throws -> [FieldEstimateLineInput] {
        guard !drafts.isEmpty else { throw EstimateRevisionEditorError.noLines }
        guard drafts.count <= 500 else { throw EstimateRevisionEditorError.tooManyLines }
        return try drafts.map { draft in
            guard draft.estimateDescriptionProblem != .priceBookOriginalTooLong else {
                throw EstimateRevisionEditorError.priceBookOriginalTooLong
            }
            let description = cleaned(draft.description)
            guard !description.isEmpty else { throw EstimateRevisionEditorError.descriptionRequired }
            guard description.utf16.count <= 200,
                  !description.unicodeScalars.contains(where: { $0.value == 0 }) else {
                throw EstimateRevisionEditorError.descriptionTooLong
            }
            guard let quantity = Int(draft.quantity.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1...100_000).contains(quantity) else { throw EstimateRevisionEditorError.invalidQuantity }
            guard let amount = parsePrice(draft.unitPrice) else { throw EstimateRevisionEditorError.invalidPrice }
            if let source = draft.source, case .unsupported = source {
                throw EstimateRevisionEditorError.unsupportedLineSource
            }
            let presentation = drafts.storedPresentation(of: draft, storesGroups: storesGroups)
            return FieldEstimateLineInput(
                description: description,
                quantity: quantity,
                unitPrice: FieldMoney(amount: amount, currency: "USD"),
                source: draft.source ?? .manual,
                group: presentation.group,
                showToCustomer: presentation.showToCustomer,
                taxable: draft.taxable
            )
        }
    }

    private static func linesMatch(_ drafts: [EstimateRevisionLineDraft], originals saved: [FieldLine],
                                   storesGroups: Bool) -> Bool {
        let originals = saved.charges
        guard drafts.count == originals.count else { return false }
        for (draft, original) in zip(drafts, originals) {
            let presentation = drafts.storedPresentation(of: draft, storesGroups: storesGroups)
            guard draft.originalLineID == original.id,
                  cleaned(draft.description) == original.description,
                  Int(draft.quantity) == original.quantity,
                  parsePrice(draft.unitPrice) == original.unitPrice.amount,
                  sourceMatches(draft.source, original: original),
                  // A line saved before groups were stored has no group to compare, only a move.
                  !storesGroups || ((original.group == nil ? !draft.movedByPerson : presentation.group == original.group)
                      && (presentation.showToCustomer ?? true) == (original.showToCustomer ?? true))
            else { return false }
        }
        return true
    }

    private static func sourceMatches(_ source: FieldEstimateLineSourceInput?, original: FieldLine) -> Bool {
        switch source {
        case .some(.manual), nil:
            return original.source == nil || original.source?.kind == "manual"
        case .some(.priceBookSelection(let itemID, let revision)):
            return original.source?.kind == "price_book" &&
                original.source?.priceBookItemId == itemID && original.source?.priceBookRevision == revision
        case .some(.unsupported):
            return false
        }
    }

    static func parsePrice(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^-?\d+(?:\.\d{1,2})?$"#, options: .regularExpression) != nil,
              let decimal = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let minor = decimal * 100
        guard minor >= Decimal(-100_000_000), minor <= Decimal(100_000_000) else { return nil }
        let number = NSDecimalNumber(decimal: minor)
        guard number != .notANumber, number.compare(NSDecimalNumber(value: number.intValue)) == .orderedSame else { return nil }
        return number.intValue
    }

    static func priceText(_ amount: Int) -> String {
        let magnitude = amount.magnitude
        let cents = magnitude % 100
        return "\(amount < 0 ? "-" : "")\(magnitude / 100).\(cents < 10 ? "0" : "")\(cents)"
    }

    private static func cleaned(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
