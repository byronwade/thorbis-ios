import Foundation
import Combine

struct PublicEstimateAction: Decodable, Equatable {
    let kind: String
    let title: String
    let status: Status
    /// Both a request from the customer and an office edit use changes_requested. Only the
    /// office edit carries this flag. Older servers omit it.
    let companyUpdating: Bool?
    var isBeingUpdated: Bool { status == .changesRequested && companyUpdating == true }
    let revisionNumber: Int
    let contentHash: String
    let allowedActions: [String]
    let nonce: String?
    @PublicEstimateAmount var totalAmount: Double
    let currency: String
    let html: String?
    let approvalWithoutSignatureAllowed: Bool?
    let scopeLines: [ScopeLine]?
    let options: [Option]?
    let consentVersion: String?
    let consentText: String?
    let acceptance: Acceptance?
    /// Who the estimate is from and for, its dates, and the company's license line and terms. Nil from a server
    /// that only sends the issued paper as a page.
    let paper: CustomerPaper?

    enum Status: String, Decodable, Equatable {
        case sent
        case approved
        case declined
        case changesRequested = "changes_requested"
    }

    struct ScopeLine: Decodable, Equatable, Identifiable {
        let id: String
        let description: String
        @PublicEstimateQuantity var quantity: Double
        @PublicEstimateSignedAmount var unitPrice: Double
    }

    struct Option: Decodable, Equatable, Identifiable {
        let id: String
        let title: String
        let description: String
        @PublicEstimateAmount var totalAmount: Double
        let currency: String
        /// The work in this option. Nil from a server that only sends its total.
        let lines: [ScopeLine]?

        var isListed: Bool { lines?.isEmpty == false }
    }

    struct Acceptance: Decodable, Equatable {
        let id: String
        let optionId: String?
        let signerName: String
        let acceptedAt: String
        @PublicEstimateAmount var totalAmount: Double
    }

    /// Validate customer-facing amounts before approving this issued action.
    var amountsAvailableForApproval: Bool {
        guard currency == "USD", totalAmount >= 0, PublicEstimateMoney.format(totalAmount, currency: currency) != nil else { return false }
        guard (options ?? []).allSatisfy({ $0.currency == "USD" && $0.totalAmount >= 0 && PublicEstimateMoney.format($0.totalAmount, currency: $0.currency) != nil }) else { return false }
        let lines = (scopeLines ?? []) + (options ?? []).flatMap { $0.lines ?? [] }
        return lines.allSatisfy { PublicEstimateMoney.lineTotal(quantity: $0.quantity, unitPrice: $0.unitPrice) != nil }
    }

    /// Every option says what is in it.
    var optionsListed: Bool {
        guard let options, !options.isEmpty else { return false }
        return options.allSatisfy(\.isListed)
    }

    /// The app can draw the whole paper itself: the company, the work, and the terms. Without all of it the
    /// issued page the server sends stands in, so nobody is asked to approve work they can't read.
    var isDrawn: Bool {
        guard paper != nil else { return false }
        return options?.isEmpty == false ? optionsListed : scopeLines?.isEmpty == false
    }

    /// The option the customer signed for, when this estimate has options.
    var approvedOption: Option? { acceptance?.optionId.flatMap { id in options?.first { $0.id == id } } }

    /// The estimate waits for an answer, but this link can't take an approval right now (the company's signing
    /// is off, or the issued paper is missing). The customer is told, instead of finding no button.
    var approvalIsHeld: Bool {
        status == .sent && nonce != nil && allowedActions.contains("approve") && !signingOffered && !plainApprovalOffered
    }

    var plainApprovalOffered: Bool {
        status == .sent
            && nonce != nil
            && allowedActions.contains("approve")
            && approvalWithoutSignatureAllowed == true
            && options?.isEmpty != false
            && scopeLines?.isEmpty == false
    }

    var canApprovePlainly: Bool { plainApprovalOffered && amountsAvailableForApproval }

    var signingOffered: Bool {
        status == .sent
            && nonce != nil
            && allowedActions.contains("approve")
            && html != nil
            && consentText != nil
            && consentVersion != nil
    }

    func canApprove(signerName: String, consent: Bool, selectedOptionID: String?) -> Bool {
        let normalizedName = signerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard amountsAvailableForApproval, signingOffered, contentHash.count >= 15,
              consent, !normalizedName.isEmpty, normalizedName.count <= 120 else { return false }
        if let options, !options.isEmpty {
            return options.contains { $0.id == selectedOptionID }
        }
        return selectedOptionID == nil
    }

    func applying(_ patch: PublicEstimateActionPatch, after decision: PublicEstimateActionDecision) -> Self {
        let nextStatus = patch.status ?? decision.resultingStatus
        return Self(
            kind: patch.kind ?? kind,
            title: patch.title ?? title,
            status: nextStatus,
            companyUpdating: patch.companyUpdating,
            revisionNumber: patch.revisionNumber ?? revisionNumber,
            contentHash: patch.contentHash ?? contentHash,
            allowedActions: patch.allowedActions ?? (nextStatus == .sent ? allowedActions : []),
            nonce: nextStatus == .sent ? patch.nonce ?? nonce : nil,
            totalAmount: patch.totalAmount ?? totalAmount,
            currency: patch.currency ?? currency,
            html: patch.html ?? html,
            approvalWithoutSignatureAllowed: patch.approvalWithoutSignatureAllowed ?? approvalWithoutSignatureAllowed,
            scopeLines: patch.scopeLines ?? scopeLines,
            options: patch.options ?? options,
            consentVersion: patch.consentVersion ?? consentVersion,
            consentText: patch.consentText ?? consentText,
            acceptance: patch.acceptance ?? acceptance,
            paper: patch.paper ?? paper
        )
    }

    var canDecline: Bool { status == .sent && nonce != nil && allowedActions.contains("decline") }
    var canRequestChanges: Bool { status == .sent && nonce != nil && allowedActions.contains("request_changes") }

    func isSamePaper(as other: Self) -> Bool {
        kind == other.kind && revisionNumber == other.revisionNumber && contentHash == other.contentHash
    }
}

struct PublicEstimateActionPatch: Decodable {
    let kind: String?
    let title: String?
    let status: PublicEstimateAction.Status?
    let companyUpdating: Bool?
    let revisionNumber: Int?
    let contentHash: String?
    let allowedActions: [String]?
    let nonce: String?
    @OptionalPublicEstimateAmount var totalAmount: Double?
    let currency: String?
    let html: String?
    let approvalWithoutSignatureAllowed: Bool?
    let scopeLines: [PublicEstimateAction.ScopeLine]?
    let options: [PublicEstimateAction.Option]?
    let consentVersion: String?
    let consentText: String?
    let acceptance: PublicEstimateAction.Acceptance?
    let paper: CustomerPaper?

    /// Older servers return only the status. If a receipt does name a paper it must be
    /// the one the customer just read. An office withdrawal isn't a customer's request.
    func confirms(_ decision: PublicEstimateActionDecision, on current: PublicEstimateAction) -> Bool {
        status == decision.resultingStatus && companyUpdating != true &&
        (kind == nil || kind == current.kind) &&
        (revisionNumber == nil || revisionNumber == current.revisionNumber) &&
        (contentHash == nil || contentHash == current.contentHash)
    }
}

extension Error {
    /// The server's own sentence for a customer who answers an estimate that already has its answer, from another
    /// phone, another link, or the office: "This estimate was already approved by Dana Reyes." Nil for any other
    /// failure.
    var alreadyDecidedSentence: String? {
        guard let problem = self as? Problem, problem.code == "already_decided" else { return nil }
        return CustomerPaper.typed(problem.detail) ?? "This estimate already has an answer."
    }
}

@MainActor
final class PublicEstimateActionModel: ObservableObject {
    @Published private(set) var action: PublicEstimateAction?
    @Published private(set) var isLoading = false
    @Published private(set) var isSubmitting = false
    @Published private(set) var loadError: String?
    @Published private(set) var actionError: String?
    @Published private(set) var unavailableMessage: String?
    /// What the server said when somebody else had already answered. While it is set the estimate takes no
    /// decision here: the customer reads the sentence and the answer that was given.
    @Published private(set) var alreadyDecided: String?
    /// A stale nonce or uncertain answer cannot be used again. Keep the issued paper visible
    /// while a new read is unavailable, but no choice can be submitted against it.
    @Published private(set) var needsRefresh = false
    var canAnswer: Bool { action?.status == .sent && !needsRefresh && alreadyDecided == nil }
    /// The failure behind `loadError` / `actionError` when it came from the server or the network,
    /// so the screen can say it in the customer's words instead of the raw text.
    private(set) var loadFailure: Error?
    private(set) var actionFailure: Error?
    @Published var selectedOptionID: String?
    @Published var signerName = ""
    @Published var consent = false
    @Published var changeMessage = ""
    private var currentToken: String?
    private var loadGeneration = 0
    private var flowGeneration = 0

    func load(api: APIClient, token: String) async {
        guard !((isLoading || isSubmitting) && currentToken == token) else { return }
        if currentToken != token {
            currentToken = token
            flowGeneration += 1
            action = nil
            clearDraft()
            actionError = nil
            loadError = nil
            unavailableMessage = nil
            alreadyDecided = nil
            needsRefresh = false
            isSubmitting = false
        }
        loadGeneration += 1
        let requestGeneration = loadGeneration
        isLoading = true
        loadError = nil
        loadFailure = nil
        if !needsRefresh { actionError = nil }
        actionFailure = nil
        unavailableMessage = nil
        defer {
            if requestGeneration == loadGeneration {
                isLoading = false
            }
        }
        do {
            let loaded = try await api.publicDocumentAction(token: token)
            guard requestGeneration == loadGeneration, currentToken == token else { return }
            if let prior = action {
                if !prior.isSamePaper(as: loaded) {
                    clearDraft()
                    alreadyDecided = nil
                } else if prior.nonce != loaded.nonce {
                    consent = false
                }
            }
            action = loaded
            actionError = nil
            needsRefresh = false
            // The sentence stays above the answer it speaks of. An estimate that is open again has none.
            if loaded.status == .sent { alreadyDecided = nil }
        } catch is CancellationError {
            return
        } catch {
            guard requestGeneration == loadGeneration, currentToken == token else { return }
            if Self.isUnavailable(error) {
                clearDraft()
                alreadyDecided = nil
                needsRefresh = false
                actionError = nil
                action = nil
                unavailableMessage = "This estimate link is expired, replaced, or no longer current. Ask the company for a new link."
            } else if action != nil {
                // Keep the issued copy for reading and for identifying its draft on the next
                // retry. A second failed read must not bring the old approval controls back.
                consent = false
                if alreadyDecided == nil {
                    needsRefresh = true
                    actionError = actionError ?? "Check this estimate again when you have signal."
                }
            } else {
                loadFailure = error
                loadError = error.localizedDescription
            }
        }
    }

    func submit(_ decision: PublicEstimateActionDecision, api: APIClient, token: String) async {
        guard !isSubmitting, !isLoading, currentToken == token, canAnswer, let current = action else { return }
        switch decision {
        case .approve, .approvePlainly:
            guard current.amountsAvailableForApproval else {
                actionFailure = nil
                actionError = "We can’t verify the estimate amount. Ask the company for an updated estimate."
                return
            }
        case .decline, .requestChanges:
            break
        }
        guard Self.matchesCurrentRevision(decision, action: current), Self.isAllowed(decision, by: current) else {
            actionFailure = nil
            actionError = "This estimate no longer allows that action. Reload the link and review the current estimate."
            return
        }
        let requestGeneration = flowGeneration
        isSubmitting = true
        actionError = nil
        actionFailure = nil
        defer {
            if requestGeneration == flowGeneration {
                isSubmitting = false
            }
        }
        do {
            let patch = try await api.decidePublicDocumentAction(token: token, decision: decision)
            guard requestGeneration == flowGeneration, currentToken == token else { return }
            guard patch.confirms(decision, on: current) else { throw Problem(title: "Invalid API response", status: 200, detail: nil) }
            action = current.applying(patch, after: decision)
            clearDraft()
        } catch is CancellationError {
            guard requestGeneration == flowGeneration, currentToken == token else { return }
            consent = false
            needsRefresh = true
            actionError = "We couldn\u{2019}t confirm your answer. Check this estimate again when you have signal."
        } catch {
            guard requestGeneration == flowGeneration, currentToken == token else { return }
            if let sentence = error.alreadyDecidedSentence {
                clearDraft()
                alreadyDecided = sentence
                // Without signal the sentence stands alone, with its own way to see the answer.
                guard let answered = try? await api.publicDocumentAction(token: token),
                      requestGeneration == flowGeneration, currentToken == token else { return }
                action = answered
            } else if let problem = error as? Problem, Self.shouldReadAgain(problem) {
                await readAfterDecision(decision, current: current, api: api, token: token,
                                        generation: requestGeneration, uncertain: problem.status != 409)
            } else if Self.isUnavailable(error) {
                action = nil
                clearDraft()
                unavailableMessage = "This estimate changed or this link can no longer be used. Ask the company for a current estimate link."
            } else {
                actionFailure = error
                actionError = error.localizedDescription
            }
        }
    }

    private func clearDraft() {
        selectedOptionID = nil
        signerName = ""
        consent = false
        changeMessage = ""
    }

    private static func shouldReadAgain(_ problem: Problem) -> Bool {
        if problem.status == 409 {
            return ["nonce", "withdrawn", "decision_conflict", "signing_required"].contains(problem.code ?? "")
        }
        return (problem.transportFailure && !problem.neverSent) || (problem.status ?? 0) >= 500 ||
            problem.title == "Invalid API response"
    }

    /// A second phone can spend the nonce, the office can withdraw the paper, or the response can
    /// be lost. Only read this same public link. An unanswered estimate requires a fresh press.
    private func readAfterDecision(_ decision: PublicEstimateActionDecision, current: PublicEstimateAction,
                                   api: APIClient, token: String, generation: Int, uncertain: Bool) async {
        consent = false
        needsRefresh = true
        do {
            let fresh = try await api.publicDocumentAction(token: token)
            guard flowGeneration == generation, currentToken == token else { return }
            guard current.isSamePaper(as: fresh) else {
                clearDraft()
                action = nil
                unavailableMessage = "This estimate changed. Ask the company for the latest link."
                return
            }
            action = fresh
            needsRefresh = false
            if fresh.status != .sent { selectedOptionID = nil }
            // A confirmed approval or decline settles the same choice on either phone.
            // A request from another phone may contain different words.
            if fresh.status == decision.resultingStatus, !fresh.isBeingUpdated,
               uncertain || fresh.status != .changesRequested {
                clearDraft()
            } else {
                actionError = fresh.status == .sent
                    ? "Your answer was not saved. Check the estimate, then choose again."
                    : "Your answer was not saved."
            }
        } catch {
            guard flowGeneration == generation, currentToken == token else { return }
            if Self.isUnavailable(error) {
                clearDraft()
                action = nil
                unavailableMessage = "This estimate link is no longer current. Ask the company for a new link."
            } else {
                actionError = uncertain
                    ? "We couldn\u{2019}t confirm your answer. Check this estimate again when you have signal."
                    : "Your answer was not saved. Check this estimate again when you have signal."
            }
        }
    }

    private static func isAllowed(_ decision: PublicEstimateActionDecision, by action: PublicEstimateAction) -> Bool {
        switch decision {
        case let .approve(_, _, contentHash, signerName, consentVersion, consent, optionID):
            return contentHash == action.contentHash
                && consentVersion == action.consentVersion
                && action.canApprove(signerName: signerName, consent: consent, selectedOptionID: optionID)
        case .approvePlainly:
            return action.canApprovePlainly
        case .decline:
            return action.canDecline
        case let .requestChanges(_, _, message):
            return action.canRequestChanges && (message?.count ?? 0) <= 500
        }
    }

    private static func matchesCurrentRevision(_ decision: PublicEstimateActionDecision, action: PublicEstimateAction) -> Bool {
        switch decision {
        case let .approve(revision, nonce, _, _, _, _, _),
             let .approvePlainly(revision, nonce),
             let .decline(revision, nonce),
             let .requestChanges(revision, nonce, _):
            return revision == action.revisionNumber && nonce == action.nonce
        }
    }

    private static func isUnavailable(_ error: Error) -> Bool {
        guard let problem = error as? Problem else { return false }
        return [401, 403, 404, 409, 410].contains(problem.status ?? 0)
    }
}

enum PublicEstimateActionDecision: Equatable {
    case approve(
        revisionNumber: Int,
        nonce: String,
        contentHash: String,
        signerName: String,
        consentVersion: String,
        consent: Bool,
        optionID: String?
    )
    case approvePlainly(revisionNumber: Int, nonce: String)
    case decline(revisionNumber: Int, nonce: String)
    case requestChanges(revisionNumber: Int, nonce: String, message: String?)

    var endpoint: String {
        switch self {
        case .approve, .approvePlainly: "approve"
        case .decline: "decline"
        case .requestChanges: "request-changes"
        }
    }

    var resultingStatus: PublicEstimateAction.Status {
        switch self {
        case .approve, .approvePlainly: .approved
        case .decline: .declined
        case .requestChanges: .changesRequested
        }
    }

    var body: PublicEstimateDecisionBody {
        switch self {
        case let .approve(revisionNumber, nonce, contentHash, signerName, consentVersion, consent, optionID):
            return PublicEstimateDecisionBody(
                revisionNumber: revisionNumber,
                nonce: nonce,
                contentHash: contentHash,
                optionId: optionID,
                signerName: signerName.trimmingCharacters(in: .whitespacesAndNewlines),
                consentVersion: consentVersion,
                consent: consent
            )
        case let .approvePlainly(revisionNumber, nonce), let .decline(revisionNumber, nonce):
            return PublicEstimateDecisionBody(revisionNumber: revisionNumber, nonce: nonce)
        case let .requestChanges(revisionNumber, nonce, message):
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
            return PublicEstimateDecisionBody(revisionNumber: revisionNumber, nonce: nonce, message: trimmed?.isEmpty == false ? trimmed : nil)
        }
    }
}

struct PublicEstimateDecisionBody: Encodable {
    let revisionNumber: Int
    let nonce: String
    var message: String? = nil
    var contentHash: String? = nil
    var optionId: String? = nil
    var signerName: String? = nil
    var consentVersion: String? = nil
    var consent: Bool? = nil
}

enum PublicEstimateActionLink {
    static func token(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil
        else { return nil }

        let parts = components.path.split(separator: "/").map(String.init)
        let candidate: String?
        if components.scheme?.lowercased() == "https",
           components.host?.lowercased() == "app.thorbis.com",
           parts.count == 3,
           parts[0] == "app",
           parts[1] == "d" {
            candidate = parts[2]
        } else if components.scheme?.lowercased() == "https",
                  components.host?.lowercased() == "app.thorbis.com",
                  parts.count == 2,
                  parts[0] == "d" {
            candidate = parts[1]
        } else if components.scheme?.lowercased() == "thorbis",
                  components.host?.lowercased() == "document",
                  parts.count == 1 {
            candidate = parts[0]
        } else {
            candidate = nil
        }
        guard let candidate, isSafeToken(candidate), candidate != "return" else { return nil }
        return candidate
    }

    static func apiPath(token: String, action: String? = nil) throws -> String {
        guard isSafeToken(token), token != "return" else {
            throw Problem(title: "Invalid estimate link", status: nil, detail: "This Thorbis link is not valid.")
        }
        let suffix = action.map { "/\($0)" } ?? ""
        return "/v1/public/document-actions/\(token)\(suffix)"
    }

    private static func isSafeToken(_ token: String) -> Bool {
        !token.isEmpty
            && token.count <= 256
            && token != "."
            && token != ".."
            && token.unicodeScalars.allSatisfy { scalar in
                (48...57).contains(scalar.value)
                    || (65...90).contains(scalar.value)
                    || (97...122).contains(scalar.value)
                    || scalar == "-"
                    || scalar == "_"
                    || scalar == "."
            }
    }
}

extension APIClient {
    func publicDocumentAction(token: String) async throws -> PublicEstimateAction {
        let path = try PublicEstimateActionLink.apiPath(token: token)
        return try await sendPublic("GET", path)
    }

    func decidePublicDocumentAction(
        token: String,
        decision: PublicEstimateActionDecision
    ) async throws -> PublicEstimateActionPatch {
        let path = try PublicEstimateActionLink.apiPath(token: token, action: decision.endpoint)
        return try await sendPublic("POST", path, body: decision.body)
    }
}
