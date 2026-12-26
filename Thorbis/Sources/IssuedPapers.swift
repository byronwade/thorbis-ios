import Combine
import Foundation

/// One estimate or invoice a customer reads or signs on a technician's phone, and which version of it. The
/// company's name, license line and terms on it are the ones it was issued with (CP-21).
struct IssuedPaperSource: Hashable, Sendable {
    enum Kind: String, Sendable { case estimate, invoice }

    let kind: Kind
    let id: String
    let revision: Int
    let status: String
    /// The invoice's own due day, which its screen already shows.
    let saysWhenDue: Bool

    /// Nil on a server that prints no terms (`SessionController.serverPrintsTerms`): there is nothing to read, so
    /// nothing is asked and nobody waits. Nil too for a draft, which the customer doesn't have yet.
    init?(estimate: EstimateRecord, serverPrintsTerms: Bool) {
        guard serverPrintsTerms, ["sent", "approved", "declined"].contains(estimate.status),
              let revision = estimate.currentRevisionNumber, revision > 0 else { return nil }
        kind = .estimate
        id = estimate.id
        self.revision = revision
        status = estimate.status
        saysWhenDue = false
    }

    /// Nil on a server that prints no terms, as above.
    init?(invoice: InvoiceRecord, serverPrintsTerms: Bool) {
        guard serverPrintsTerms else { return nil }
        kind = .invoice
        id = invoice.id
        revision = invoice.linesRevision
        status = invoice.status
        saysWhenDue = invoice.paymentTerms != nil && invoice.dueDate != nil
    }
}

/// The company's words on issued papers, read from the paper itself. A technician can't read the company's
/// settings, and the settings may have changed since this paper went out.
@MainActor
enum IssuedPapers {
    /// The papers read since the app started, so going back and forth doesn't ask again. They don't change:
    /// another version or status of the same record is another paper.
    private static var memory: [String: CustomerPaper] = [:]
    static func clearAll() { memory = [:] }

    private static func key(_ source: IssuedPaperSource, _ organizationID: String) -> String {
        [organizationID, source.kind.rawValue, source.id, String(source.revision), source.status].joined(separator: "|")
    }

    static func known(_ source: IssuedPaperSource?, organizationID: String?) -> CustomerPaper? {
        guard let source, let organizationID else { return nil }
        return memory[key(source, organizationID)]
    }

    /// The paper's words, or nil when there are none to show: a draft, a server that doesn't print them, or a role
    /// that may not read them.
    /// - Parameter required: a customer is about to sign, so they must be able to read the terms first. A dropped
    ///   connection is then thrown for the screen to offer another try. A screen that is only read leaves them out.
    static func paper(_ source: IssuedPaperSource?, api: APIClient, organizationID: String?, required: Bool) async throws -> CustomerPaper? {
        guard let source, let organizationID else { return nil }
        let key = key(source, organizationID)
        if let known = memory[key] { return known }
        let generation = api.requestGeneration
        do {
            let paper = try await api.issuedPaper(source)
            guard generation == api.requestGeneration else { throw CancellationError() }
            // A draft invoice carries what the company has saved now, so it is asked for each time.
            if source.status != "draft" { memory[key] = paper }
            return paper
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if required, error.isTransientServerFailure { throw error }
            return nil
        }
    }
}

/// Reads one paper for a screen that shows it.
@MainActor
final class IssuedPaperReader: ObservableObject {
    @Published private(set) var paper: CustomerPaper?
    /// The words are on the screen, or there are none: the customer may sign.
    @Published private(set) var settled = false
    @Published private(set) var failed = false

    func load(_ source: IssuedPaperSource?, api: APIClient, organizationID: String?, required: Bool) async {
        paper = IssuedPapers.known(source, organizationID: organizationID)
        settled = paper != nil || source == nil || !required
        failed = false
        guard paper == nil, source != nil else { return }
        do {
            let read = try await IssuedPapers.paper(source, api: api, organizationID: organizationID, required: required)
            guard !Task.isCancelled else { return }
            paper = read
            settled = true
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}

@MainActor
extension APIClient {
    /// The words a paper was issued with. The server describes the paper as of the day it went out and issues
    /// nothing, so reading one needs only the permission to see the record and leaves no "Final copy saved" in its
    /// activity. The paper itself is issued when the customer signs (`openInPersonEstimateApproval`).
    func issuedPaper(_ source: IssuedPaperSource) async throws -> CustomerPaper {
        struct Empty: Encodable {}
        let answer: IssuedPaperAnswer
        switch source.kind {
        case .estimate:
            answer = try await send("POST", financialPath("/v1/estimates", id: source.id, suffix: "/commercial-documents/preview"), body: Empty())
        case .invoice:
            answer = try await send("POST", financialPath("/v1/invoices", id: source.id, suffix: "/commercial-documents/preview"), body: Empty())
        }
        guard answer.source.type == source.kind.rawValue, answer.source.id.lowercased() == source.id.lowercased(),
              answer.snapshot.content.revision.number == source.revision else {
            throw Problem(title: "This paper changed.", status: 409, detail: nil)
        }
        return answer.paper(saysWhenDue: source.saysWhenDue)
    }
}

extension SessionController {
    /// The connected server prints the company's license line and terms on its papers. They arrived after voiding
    /// and due dates, so a server that has neither has no terms a customer could miss.
    var serverPrintsTerms: Bool { serverVoidsInvoices }
}

/// The part of the server's commercial document this app shows. An older server sends neither text.
struct IssuedPaperAnswer: Decodable {
    struct Source: Decodable { let type: String; let id: String }
    struct Snapshot: Decodable {
        struct Content: Decodable {
            struct Revision: Decodable { let number: Int }
            let revision: Revision
            let organization: CustomerPaper.Party?
            let terms: String?
        }
        let content: Content
    }
    let source: Source
    let snapshot: Snapshot

    /// An invoice's paper opens its terms with one sentence of the server's own, "Payment is due by January 25,
    /// 2027 (Net 30).", then the company's words after an empty line. The screen says when it is due next to the
    /// amount, so only the company's words are its terms here, and none leaves no heading.
    func paper(saysWhenDue: Bool) -> CustomerPaper {
        var terms = snapshot.content.terms
        if saysWhenDue, let text = terms, text.hasPrefix("Payment is due ") {
            terms = text.range(of: "\n\n").map { String(text[$0.upperBound...]) }
        }
        return CustomerPaper(business: snapshot.content.organization, terms: CustomerPaper.typed(terms))
    }
}
