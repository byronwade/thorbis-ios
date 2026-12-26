import XCTest
@testable import Thorbis

/// The texts a company prints on its papers, by the server's own rule (packages/validation
/// paper-text.test.ts holds the same examples), and the one-detail control that saves them.
final class PaperTextTests: XCTestCase {
    private func refusal(_ kind: PaperText, _ text: String) -> String? { kind.problem(PaperText.tidy(text)) }

    func testAStateSampleComesBackAsTyped() {
        let texas = "Dale Okonkwo, Responsible Master Plumber, License M-40122\nRegulated by the Texas State Board of Plumbing Examiners\n\n  Bonded  and insured."
        XCTAssertEqual(PaperText.tidy(texas), texas, "Blank lines and doubled spaces are the writer's")
        XCTAssertNil(refusal(.license, texas))
    }

    func testOnlyWhatNobodyCanSeeIsTidied() {
        XCTAssertEqual(PaperText.tidy("One\r\nTwo\rThree\u{2028}Four\u{0B}Five"), "One\nTwo\nThree\nFour\nFive")
        XCTAssertEqual(PaperText.tidy("Lic.\u{00A0}#\t12345 \u{00AD}\u{200B}\u{202E}\u{FEFF} \n  \nEnd  \n\n"), "Lic. # 12345\n\nEnd")
        XCTAssertEqual(PaperText.tidy("Acme\u{2122}\u{FE0F}"), "Acme\u{2122}")
        XCTAssertEqual(PaperText.tidy(" \n\t\u{200B}\u{FEFF} "), "")
        for raw in ["\n\n  a \t\n b\r\n", "\u{200B}\n x"] {
            XCTAssertEqual(PaperText.tidy(PaperText.tidy(raw)), PaperText.tidy(raw))
        }
    }

    func testTheLimitsAndTheirWords() {
        XCTAssertNil(refusal(.license, String(repeating: "\u{E9}", count: 500)))
        XCTAssertEqual(refusal(.license, String(repeating: "x", count: 512)), "Use 500 characters or fewer. This has 512.")
        XCTAssertNil(refusal(.terms, String(repeating: "x", count: 10_000)))
        XCTAssertEqual(refusal(.terms, String(repeating: "x", count: 10_001)), "Use 10,000 characters or fewer. This has 10,001.")
        let lines = { (count: Int) in Array(repeating: "x", count: count).joined(separator: "\n") }
        XCTAssertNil(refusal(.license, lines(12)))
        XCTAssertEqual(refusal(.license, lines(14)), "Use 12 lines or fewer. This has 14.")
        XCTAssertNil(refusal(.license, ""), "Empty takes the text off")
    }

    func testWhatThePapersCannotPrintIsNamed() {
        XCTAssertEqual(refusal(.terms, "Paid in full \u{2713}"), "Papers cannot print \u{2713} yet. Take it out or write it another way.")
        XCTAssertEqual(refusal(.terms, "Call us \u{1F4DE}"), "Papers cannot print \u{1F4DE} yet. Take it out or write it another way.")
        XCTAssertEqual(refusal(.terms, "a\u{0007}b"), "Papers cannot print a hidden character in this text. Type it again.")
    }

    func testAnEditSaysWhatItDoes() {
        let same = PaperText.license.edit(saved: "Lic. 1", typed: "Lic. 1  \n")
        XCTAssertFalse(same.changed, "A space nobody sees is no change")
        XCTAssertNil(same.note)
        let removed = PaperText.license.edit(saved: "Lic. 1", typed: " ")
        XCTAssertTrue(removed.removes)
        XCTAssertEqual(removed.note, "Papers you already sent keep the old text.")
        XCTAssertEqual(PaperText.license.edit(saved: "", typed: String(repeating: "x", count: 400)).note, "400 of 500 characters.")
        XCTAssertNil(PaperText.license.edit(saved: "", typed: String(repeating: "x", count: 399)).note)
        XCTAssertEqual(PaperText.terms.summary("Due on receipt.\nNo refunds."), "Due on receipt.")
    }

    /// They have controls of their own, so the plain form never offers them as one-line fields.
    func testThePlainFormLeavesThemOut() {
        for key in ["license_text", "document_terms", "visit_emails"] {
            XCTAssertEqual(CompanyFact.group(.init(factKey: key, label: "L", tier: 1, required: false, confirmed: false)), 3)
        }
    }
}

@MainActor
final class CompanyFactSettingTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"

    private func opened(_ replies: [URLProtocolFixture.Reply]) async -> (APIClient, SessionController, FieldOutbox) {
        let signedIn = #"{"user":{"id":"\#(actor)","name":"Fixture owner","email":"fixture@example.invalid"},"session":{"userId":"\#(actor)","activeOrganizationId":"\#(org)","expiresAt":"2099-10-27T12:00:00.000Z"}}"#
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, signedIn), .init(200, #"[{"id":"\#(org)","name":"Rossi Plumbing"}]"#),
            .init(200, #"{"authority":{"actorId":"\#(actor)","organizationId":"\#(org)","policyVersion":1,"generation":"g"},"capabilities":["organization.settings.edit"],"resources":[],"views":[]}"#),
            .init(200, #"{"organizationId":"\#(org)","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{}}"#),
        ] + replies), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.fact.tests.\(UUID().uuidString)")!)
        await session.restore()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-setting-\(UUID().uuidString)")
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        box.bind(actorID: actor, organizationID: org)
        return (api, session, box)
    }

    private func profile(_ key: String?, value: String? = nil) -> URLProtocolFixture.Reply {
        let entry = key.map { #"{"factKey":"\#($0)","label":"The server's name","tier":1,"required":false,"confirmed":false}"# } ?? ""
        let fact = key.flatMap { key in value.map { #"{"factKey":"\#(key)","label":"L","value":"\#($0)"}"# } } ?? ""
        return .init(200, #"{"organizationId":"\#(org)","facts":[\#(fact)],"catalog":[\#(entry)],"coreReady":true,"missingCore":[]}"#)
    }

    func testAServerThatDoesNotKnowTheDetailOffersNothing() async {
        let (api, session, box) = await opened([profile(nil)])
        let setting = CompanyFactSetting(key: "visit_emails", label: "Visit emails to customers")
        await setting.load(api: api, session: session, outbox: box)
        XCTAssertTrue(setting.loaded)
        XCTAssertFalse(setting.offered)
    }

    func testVisitEmailsAreOnUntilTurnedOffAndSaveAsAWord() async throws {
        let (api, session, box) = await opened([profile("visit_emails"), .init(201, "{}")])
        let setting = CompanyFactSetting(key: "visit_emails", label: "Visit emails to customers")
        await setting.load(api: api, session: session, outbox: box)
        XCTAssertTrue(setting.offered)
        XCTAssertTrue(VisitEmailsSection.isOn(setting.value))
        let outcome = await setting.save("off", api: api, session: session, outbox: box)
        XCTAssertEqual(outcome, .saved)
        XCTAssertFalse(VisitEmailsSection.isOn(setting.value))
        let body = String(decoding: URLProtocolFixture.recorded.last?.body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains(#""factKey":"visit_emails""#) && body.contains(#""value":"off""#), body)
    }

    func testARefusalPutsTheOldValueBackAndSaysWhy() async {
        let (api, session, box) = await opened([
            profile("license_text", value: "Lic. 1"),
            .init(400, #"{"title":"Bad Request","status":400,"detail":"validation failed: value","errors":[{"path":"value","message":"Use 12 lines or fewer. This has 14."}]}"#),
        ])
        let setting = CompanyFactSetting(key: "license_text", label: "L")
        await setting.load(api: api, session: session, outbox: box)
        XCTAssertEqual(setting.label, "The server's name")
        let outcome = await setting.save("Lic. 2", api: api, session: session, outbox: box)
        XCTAssertEqual(outcome, .refused)
        XCTAssertEqual(setting.value, "Lic. 1")
        XCTAssertEqual(setting.problem, "Use 12 lines or fewer. This has 14.")
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testWithoutSignalTheChangeWaitsOnThisPhoneAndStillShows() async {
        let (api, session, box) = await opened([profile("license_text", value: "Lic. 1"), URLProtocolFixture.offline, profile("license_text", value: "Lic. 1")])
        let setting = CompanyFactSetting(key: "license_text", label: "L")
        await setting.load(api: api, session: session, outbox: box)
        let outcome = await setting.save("", api: api, session: session, outbox: box)
        XCTAssertEqual(outcome, .waiting)
        XCTAssertEqual(box.waitingFact("license_text"), "", "Taking the text off waits like any other value")
        await setting.load(api: api, session: session, outbox: box)
        XCTAssertEqual(setting.value, "", "The waiting change is what the person chose")
    }

    /// The company's details open without signal, so its settings can be changed there.
    func testTheCompanyDetailsAreKeptForOffline() {
        XCTAssertTrue(SavedCopies.isKept("/v1/organization/profile"))
        XCTAssertFalse(SavedCopies.isKept("/v1/organization/members"))
    }
}
