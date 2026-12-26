import Foundation

/// Whether the company can take cards at all. The server refuses every way to charge one, a pay
/// link and Tap to Pay alike, until the company's Stripe setup is finished, and says why in a
/// sentence meant to be read. One refusal is enough: until it changes, the app shows that sentence
/// and offers cash, check and money already received instead of a button that can't work.
enum CardPayments {
    /// domains/payments/src/processor.ts, `CARD_PAYMENTS_NOT_READY_CODE`. A server from before it
    /// sends no code, and its refusals keep reading as they did.
    static let notReadyCode = "card_payments_not_ready"
    static let notReadyWords = "Card payments are not ready for this company yet. An owner can finish the setup in Settings."

    /// Under the commit while a card way is still the chosen one.
    static let pickAnotherWay = "Pick cash, check or another way above."
    static let setUpTitle = "Set up card payments"
    static let tryAgainTitle = "Try cards again"

    /// The server's sentence when this failure means the company can't take cards; nil for any other.
    static func refusal(_ error: Error) -> String? {
        guard let problem = error as? Problem, problem.code == notReadyCode else { return nil }
        return problem.detail == nil ? notReadyWords : problem.localizedDescription
    }
}

extension SessionController {
    /// Why this company can't take cards, in the server's words; nil while nothing has said so.
    var cardPaymentsRefusal: String? { activeOrganization.flatMap { cardPaymentsOff[$0.id] } }

    /// Whether this person may open the company's payment setup and read where it stands.
    var canSetUpCardPayments: Bool { can("organization.settings.edit") }

    /// Keeps a refusal for the whole company. False when the failure is about something else.
    @discardableResult
    func noteCardPayments(_ error: Error) -> Bool {
        guard let sentence = CardPayments.refusal(error), let organization = activeOrganization?.id else { return false }
        cardPaymentsOff[organization] = sentence
        return true
    }

    /// A card way worked, or the payment setup says cards are on.
    func cardPaymentsWork() {
        guard let organization = activeOrganization?.id, cardPaymentsOff[organization] != nil else { return }
        cardPaymentsOff[organization] = nil
    }

    /// Reads the payment setup again after a refusal. Only someone who may see the setup can.
    func refreshCardPayments(api: APIClient) async {
        guard canSetUpCardPayments, let organization = activeOrganization?.id, cardPaymentsOff[organization] != nil,
              let readiness = try? await api.merchantReadiness(requireFresh: true), readiness.chargesReady,
              activeOrganization?.id == organization else { return }
        cardPaymentsOff[organization] = nil
    }

    /// "Try cards again": the setup answers for someone who may read it. For anyone else the card
    /// ways come back, and the next charge asks the server.
    func tryCardsAgain(api: APIClient) async {
        if canSetUpCardPayments { await refreshCardPayments(api: api) } else { cardPaymentsWork() }
    }
}
