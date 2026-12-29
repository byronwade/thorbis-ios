import XCTest
@testable import Thorbis

/// The server's words for one field of a validation refusal (`errors[].message`), read the way
/// the web reads them, with each screen's old text kept when there are none.
final class ProblemFieldMessageTests: XCTestCase {
    private func refusal(_ errors: [ProblemIssue]?) -> Problem {
        Problem(title: "Bad Request", status: 400, detail: "validation failed: see errors", errors: errors)
    }

    func testTheCompanyFactShowsTheServersWordsForItsValue() throws {
        let body = #"{"title":"Bad Request","status":400,"detail":"validation failed: value","errors":[{"path":"value","message":"Add the business name."}]}"#
        let problem = try JSONDecoder().decode(Problem.self, from: Data(body.utf8))
        XCTAssertEqual(problem.message(for: "value"), "Add the business name.")
    }

    func testTheNewCustomerShowsTheServersWordsForTheName() {
        let problem = refusal([ProblemIssue(path: "name", message: "Use letters for the name.")])
        XCTAssertEqual(problem.message(for: "name"), "Use letters for the name.")
    }

    func testNoWordsForTheFieldGiveNilSoTheFallbackExpressionGivesTheDescription() {
        let problem = refusal([ProblemIssue(path: "body", message: "Remove the hidden character.")])
        XCTAssertNil(problem.message(for: "value"))
        XCTAssertEqual(problem.message(for: "value") ?? problem.localizedDescription, "Remove the hidden character.")
        XCTAssertNil(refusal(nil).message(for: "value"), "No errors list is no entry")
    }

    func testAPathUnderTheFieldCountsButALongerNameDoesNot() {
        let longer = refusal([ProblemIssue(path: "nameSuffix", message: "Too long.")])
        XCTAssertNil(longer.message(for: "name"), "A raw prefix is not a field boundary")
        let under = refusal([ProblemIssue(path: "nameSuffix", message: "Too long."),
                             ProblemIssue(path: "name.first", message: "Add a first name."),
                             ProblemIssue(path: "name[1]", message: "Second part.")])
        XCTAssertEqual(under.message(for: "name"), "Add a first name.")
        XCTAssertEqual(refusal([ProblemIssue(path: "title[0]", message: "Add a title.")]).message(for: "title"), "Add a title.")
    }

    func testTheExactPathWinsOverOneUnderIt() {
        let problem = refusal([ProblemIssue(path: "value.text", message: "Under."),
                               ProblemIssue(path: "value", message: "Exact.")])
        XCTAssertEqual(problem.message(for: "value"), "Exact.")
    }

    func testAnEntryWithNoWordsCountsAsNone() {
        XCTAssertNil(refusal([ProblemIssue(path: "value", message: "")]).message(for: "value"))
        XCTAssertNil(refusal([ProblemIssue(path: "value", message: "  \n")]).message(for: "value"))
        XCTAssertNil(refusal([ProblemIssue(path: "value", message: nil)]).message(for: "value"))
        let later = refusal([ProblemIssue(path: "value", message: " "), ProblemIssue(path: "value.text", message: "Add the business name.")])
        XCTAssertEqual(later.message(for: "value"), "Add the business name.", "A blank exact entry does not hide the words under it")
    }
}

/// The company details screen shows the server's words for a refused value under its field,
/// and today's words when the refusal names another field.
@MainActor
final class CompanyDetailsFieldWordsTests: XCTestCase {
    private let company = "019f0000-0000-7000-8000-000000000001"
    private let profileBody = #"{"organizationId":"019f0000-0000-7000-8000-000000000001","facts":[],"catalog":[{"factKey":"legal_name","label":"Legal business name","tier":1,"required":true,"confirmed":false}],"coreReady":false,"missingCore":["legal_name"]}"#

    /// Signs up and opens a company (the replies of OnboardingTests.testCreateCompanyOpensItAndAsksForSetup),
    /// then saves the business name against the given refusal. `status` is the HTTP status of the
    /// refusal; the app keeps that, not the body's "status" (APIClient rebuilds the Problem with it).
    private func saveRefused(_ refusal: String, status: Int = 400) async throws -> CompanyDetailsModel {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana Owner","email":"dana@example.invalid"}}"#),
            .init(200, #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana Owner","email":"dana@example.invalid","emailVerified":false},"session":{"id":"fixture-session","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":null,"expiresAt":"2099-10-27T12:00:00.000Z"}}"#),
            .init(200, "[]"), // Initial workspace list.
            .init(200, "[]"), // Recheck membership before creating a company.
            .init(200, #"{"id":"019f0000-0000-7000-8000-000000000001","name":"Wade Plumbing","slug":"wade-plumbing-abc123","members":[]}"#),
            .init(200, "{}"),
            .init(200, #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana Owner","email":"dana@example.invalid","emailVerified":false},"session":{"id":"fixture-session","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":"019f0000-0000-7000-8000-000000000001","expiresAt":"2099-10-27T12:00:00.000Z"}}"#),
            .init(200, #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":1,"generation":"fixture-generation"},"capabilities":["organization.settings.edit","organization.members.manage"],"resources":[],"views":[]}"#),
            .init(200, #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-28T12:00:00.000Z","features":{"jobs":{"enabled":true,"released":true,"entitled":true}}}"#),
            .init(status, refusal),
            .init(200, profileBody),
        ]), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.company.words.\(UUID().uuidString)")!)
        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")
        try await session.createCompany(name: "Wade Plumbing")
        XCTAssertEqual(session.activeOrganization?.id, company)
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.url?.path == "/api/auth/organization/list" }.count, 2)

        let model = CompanyDetailsModel()
        model.profile = try JSONDecoder().decode(OrganizationProfile.self, from: Data(profileBody.utf8))
        model.drafts["legal_name"] = "Wade Plumbing LLC"
        let saved = await model.save(api: api, session: session)

        XCTAssertFalse(saved)
        XCTAssertTrue(URLProtocolFixture.recorded.contains { $0.url?.path == "/v1/organization/facts" && $0.method == "POST" })
        return model
    }

    func testARefusedValueShowsTheServersWordsUnderItsField() async throws {
        let model = try await saveRefused(#"{"title":"Bad Request","status":400,"detail":"validation failed: value","errors":[{"path":"value","message":"Use 120 characters or fewer for the business name."}]}"#)
        XCTAssertEqual(model.fieldErrors["legal_name"], "Use 120 characters or fewer for the business name.")
        XCTAssertEqual(model.drafts["legal_name"], "Wade Plumbing LLC", "The typed value stays on screen")
    }

    func testARefusalForAnotherFieldShowsItsWordsWithoutTheServersPrefix() async throws {
        let model = try await saveRefused(#"{"title":"Bad Request","status":400,"detail":"validation failed: body","errors":[{"path":"body","message":"Remove the hidden character."}]}"#)
        XCTAssertEqual(model.fieldErrors["legal_name"], "Remove the hidden character.")
    }

    /// With no words for the value the field shows the plain words for the refusal (an HTTP 403
    /// asks for access), not the problem's detail.
    func testARefusalWithNoWordsForTheValueShowsThePlainWordsNotTheDetail() async throws {
        let model = try await saveRefused(#"{"title":"Forbidden","status":403,"detail":"organization.settings.edit is required","errors":[{"path":"body","message":"Remove the hidden character."}]}"#, status: 403)
        XCTAssertEqual(model.fieldErrors["legal_name"], "Ask your office for access to company details.")
    }
}
