import XCTest
@testable import Thorbis

@MainActor
final class OnboardingTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let company = "019f0000-0000-7000-8000-000000000001"

    private var newAccountSession: String {
        #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana Owner","email":"dana@example.invalid","emailVerified":false},"session":{"id":"fixture-session","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":null,"expiresAt":"2099-10-27T12:00:00.000Z"}}"#
    }

    private var activeSession: String {
        newAccountSession.replacingOccurrences(of: #""activeOrganizationId":null"#,
                                               with: #""activeOrganizationId":"019f0000-0000-7000-8000-000000000001""#)
    }

    private var catalog: String {
        #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":1,"generation":"fixture-generation"},"capabilities":["organization.settings.edit","organization.members.manage"],"resources":[],"views":[]}"#
    }

    private var features: String {
        #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-28T12:00:00.000Z","features":{"jobs":{"enabled":true,"released":true,"entitled":true}}}"#
    }

    private func controller(_ replies: [URLProtocolFixture.Reply]) -> SessionController {
        let api = APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
        return SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.onboarding.tests.\(UUID().uuidString)")!)
    }

    private func json(_ index: Int) -> [String: Any]? {
        guard let body = URLProtocolFixture.recorded[index].body else { return nil }
        return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }

    func testRegistrationWaitsForConfirmationWithoutRequestingASession() async {
        let session = controller([
            .init(200, #"{"token":null,"user":{"id":"pending","emailVerified":false}}"#),
        ])

        let problem = await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")

        XCTAssertNil(problem)
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.user)
        XCTAssertNil(session.error)
        XCTAssertEqual(session.confirmationEmail, "dana@example.invalid")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/api/auth/sign-up/email"])
        XCTAssertEqual(json(0)?["callbackURL"] as? String, "/app/")
    }

    func testInvitedRegistrationKeepsTheInvitationInTheConfirmationLink() async {
        let session = controller([
            .init(200, #"{"token":null,"user":{"id":"pending"}}"#),
        ])

        await session.signUp(name: "Dana Owner", email: "dana@example.invalid",
                             password: "correct-horse", invitationID: "inv_1234")

        XCTAssertEqual(session.confirmationEmail, "dana@example.invalid")
        XCTAssertEqual(json(0)?["callbackURL"] as? String, "/app/accept-invitation?id=inv_1234")
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
    }

    func testMalformedRegistrationCannotClaimAnEmailWasSent() async {
        for response in ["{}", #"{"user":{"id":"pending"}}"#, #"{"token":"","user":{"id":"pending"}}"#,
                         #"{"token":null,"user":{"id":""}}"#, "<html>Login</html>"] {
            let session = controller([.init(200, response)])
            await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")
            XCTAssertEqual(session.phase, .failed)
            XCTAssertNil(session.confirmationEmail)
            XCTAssertNil(session.user)
        }
    }

    func testUnverifiedLoginCanRecoverWithoutCarryingTheAddressIntoAnotherLogin() async {
        let session = controller([
            .init(403, #"{"code":"EMAIL_NOT_VERIFIED","message":"Email not verified"}"#),
            .init(401, #"{"code":"INVALID_EMAIL_OR_PASSWORD","message":"Invalid email or password"}"#),
        ])
        await session.signIn(email: "dana@example.invalid", password: "correct-horse")
        XCTAssertEqual(session.confirmationEmail, "dana@example.invalid")
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.user)

        await session.signIn(email: "different@example.invalid", password: "other-password")
        XCTAssertNil(session.confirmationEmail)
        XCTAssertEqual(session.phase, .failed)
    }

    func testLoginWithoutASessionRaisesAnActionableError() async {
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"fixture"}}"#),
            .init(200, "null"),
        ])
        await session.signIn(email: "dana@example.invalid", password: "correct-horse")
        XCTAssertEqual(session.phase, .failed)
        XCTAssertNil(session.user)
        XCTAssertNotNil(session.error)
    }

    func testSignUpLandsOnCreateCompany() async {
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana Owner","email":"dana@example.invalid"}}"#),
            .init(200, newAccountSession),
            .init(200, "[]"),
        ])

        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")

        XCTAssertEqual(session.phase, .noWorkspace)
        XCTAssertEqual(session.user?.name, "Dana Owner")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/api/auth/sign-up/email", "/api/auth/get-session", "/api/auth/organization/list",
        ])
        XCTAssertEqual(json(0)?["email"] as? String, "dana@example.invalid")
        XCTAssertEqual(json(0)?["name"] as? String, "Dana Owner")
    }

    func testOlderHostDuplicateLooksLikeAPendingRegistration() async {
        let session = controller([
            .init(422, #"{"code":"USER_ALREADY_EXISTS","message":"User already exists. Use another email."}"#),
        ])

        await session.signUp(name: "Dana", email: "dana@example.invalid", password: "correct-horse")

        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertEqual(session.confirmationEmail, "dana@example.invalid")
        XCTAssertNil(session.error)
    }

    func testRefusedSignUpNameComesBackWithItsProblem() async {
        let session = controller([
            .init(400, #"{"code":"INVALID_PERSON_NAME","message":"Remove the spaces at the start and end of your name.","problem":"surrounding_space"}"#),
        ])

        let problem = await session.signUp(name: "Dana ", email: "dana@example.invalid", password: "correct-horse")

        XCTAssertEqual(problem, .surroundingSpace)
        XCTAssertEqual(session.phase, .failed)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/api/auth/sign-up/email"])
    }

    func testOtherSignUpRefusalsReturnNoNameProblem() async {
        let session = controller([
            .init(429, #"{"code":"TOO_MANY_REQUESTS","message":"Please try again later."}"#),
        ])

        let problem = await session.signUp(name: "Dana", email: "dana@example.invalid", password: "correct-horse")

        XCTAssertNil(problem)
        XCTAssertEqual(session.phase, .failed)
    }

    func testRefusedCompanyNameKeepsItsProblem() async {
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana Owner","email":"dana@example.invalid"}}"#),
            .init(200, newAccountSession),
            .init(200, "[]"), .init(200, "[]"),
            .init(400, #"{"code":"INVALID_COMPANY_NAME","message":"Use 120 characters or fewer for the company name.","problem":"too_long"}"#),
        ])
        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")
        XCTAssertEqual(session.phase, .noWorkspace)

        do {
            try await session.createCompany(name: String(repeating: "a", count: 121))
            XCTFail("Expected the company name refusal")
        } catch let problem as Problem {
            XCTAssertEqual(problem.nameRefusal(.company), .tooLong)
            XCTAssertNil(problem.nameRefusal(.person))
            XCTAssertEqual(problem.detail, "Use 120 characters or fewer for the company name.")
            XCTAssertEqual(problem.status, 400)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCreateCompanyOpensItAndAsksForSetup() async throws {
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana Owner","email":"dana@example.invalid"}}"#),
            .init(200, newAccountSession),
            .init(200, "[]"), .init(200, "[]"),
            .init(200, #"{"id":"019f0000-0000-7000-8000-000000000001","name":"Wade Plumbing","slug":"wade-plumbing-abc123","members":[]}"#),
            .init(200, "{}"),
            .init(200, activeSession),
            .init(200, catalog),
            .init(200, features),
        ])
        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")
        XCTAssertEqual(session.phase, .noWorkspace)

        try await session.createCompany(name: "Wade Plumbing")

        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.activeOrganization?.id, company)
        XCTAssertTrue(session.startBusinessSetup)
        XCTAssertTrue(session.consumeBusinessSetup())
        XCTAssertFalse(session.consumeBusinessSetup())
        XCTAssertTrue(session.can("organization.settings.edit"))
        let paths = URLProtocolFixture.recorded.map { $0.url?.path ?? "" }
        XCTAssertEqual(Array(paths.suffix(5)), [
            "/api/auth/organization/create", "/api/auth/organization/set-active",
            "/api/auth/get-session", "/v1/query/catalog", "/v1/features",
        ])
        let create = try XCTUnwrap(json(paths.count - 5))
        XCTAssertEqual(create["name"] as? String, "Wade Plumbing")
        XCTAssertTrue((create["slug"] as? String)?.hasPrefix("wade-plumbing-") == true)
    }

    func testCompanyRetryChecksMembershipBeforeReusingTheSameSlug() async throws {
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011"}}"#),
            .init(200, newAccountSession), .init(200, "[]"), .init(200, "[]"),
            URLProtocolFixture.timedOut,
            .init(200, "[]"),
            .init(200, #"{"id":"019f0000-0000-7000-8000-000000000001","name":"Wade Plumbing"}"#),
            .init(200, "{}"), .init(200, activeSession), .init(200, catalog), .init(200, features),
        ])
        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")

        do {
            try await session.createCompany(name: "Wade Plumbing")
            XCTFail("A timeout cannot confirm a company")
        } catch {
            XCTAssertFalse(session.startBusinessSetup)
        }
        try await session.createCompany(name: "Wade Plumbing")
        let requests = URLProtocolFixture.recorded
        XCTAssertEqual(Array(requests.dropFirst(4).prefix(3)).map { $0.url?.path }, [
            "/api/auth/organization/create", "/api/auth/organization/list", "/api/auth/organization/create",
        ])
        guard requests.count > 6 else { return XCTFail("Missing retry") }
        let original = try XCTUnwrap(json(4)?["slug"] as? String)
        XCTAssertEqual(json(6)?["slug"] as? String, original)
        XCTAssertTrue(session.startBusinessSetup)
        XCTAssertEqual(session.phase, .ready)
    }

    func testCommittedCompanyWithLostResponseIsOpenedWithoutAnotherWrite() async throws {
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011"}}"#),
            .init(200, newAccountSession), .init(200, "[]"), .init(200, "[]"), URLProtocolFixture.timedOut,
        ])
        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")
        do {
            try await session.createCompany(name: "Wade Plumbing")
            XCTFail("A lost response cannot confirm a company")
        } catch {
            XCTAssertEqual(session.phase, .noWorkspace)
        }
        guard URLProtocolFixture.recorded.count > 4 else { return XCTFail("Missing create request") }
        let slug = try XCTUnwrap(json(4)?["slug"] as? String)
        URLProtocolFixture.setRoutes([
            "/api/auth/organization/list": .init(200, #"[{"id":"\#(company)","name":"Wade Plumbing","slug":"\#(slug)"}]"#),
            "/api/auth/organization/set-active": .init(200, "{}"),
            "/api/auth/get-session": .init(200, activeSession),
            "/v1/query/catalog": .init(200, catalog),
            "/v1/features": .init(200, features),
        ])
        try await session.createCompany(name: "Wade Plumbing")
        XCTAssertEqual(session.activeOrganization?.id, company)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.startBusinessSetup)
        XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path == "/api/auth/organization/create" })
    }

    func testLateCompanyCannotOpenAfterSigningOut() async throws {
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011"}}"#),
            .init(200, newAccountSession), .init(200, "[]"), .init(200, "[]"),
            .init(200, #"{"id":"019f0000-0000-7000-8000-000000000001","name":"Wade Plumbing"}"#, gate: gate),
            .init(200, "{}"),
        ])
        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")
        let request = Task { try await session.createCompany(name: "Wade Plumbing") }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 5 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.last?.url?.path, "/api/auth/organization/create")
        await session.signOut()
        gate.release()
        _ = await request.result
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertFalse(session.startBusinessSetup)
        XCTAssertTrue(session.organizations.isEmpty)
        XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path == "/api/auth/organization/set-active" })
    }

    func testImmediateSignupMayNeverAdoptADifferentAccount() async {
        let session = controller([
            .init(200, #"{"token":"t","user":{"id":"another-person"}}"#),
            .init(200, newAccountSession), .init(200, "[]"),
        ])
        await session.signUp(name: "Dana Owner", email: "dana@example.invalid", password: "correct-horse")
        XCTAssertEqual(session.phase, .failed)
        XCTAssertNil(session.user)
        XCTAssertNil(session.confirmationEmail)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }

    func testCompanyCreatedInSafariIsOpenedWithoutWritingAnother() async throws {
        let session = controller([
            .init(200, #"{"token":"t"}"#), .init(200, newAccountSession), .init(200, "[]"),
            .init(200, #"[{"id":"\#(company)","name":"Wade Plumbing","slug":"created-in-safari"}]"#),
            .init(200, "{}"), .init(200, activeSession), .init(200, catalog), .init(200, features),
        ])
        await session.signIn(email: "dana@example.invalid", password: "correct-horse")
        try await session.createCompany(name: "Wade Plumbing")
        XCTAssertEqual(session.activeOrganization?.id, company)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path == "/api/auth/organization/create" })
    }

    func testSetupSurvivesAFailedActivationForTheSameAccountAndCompany() async throws {
        let session = controller([
            .init(200, #"{"token":"t"}"#), .init(200, newAccountSession), .init(200, "[]"),
            .init(200, "[]"),
            .init(200, #"{"id":"\#(company)","name":"Wade Plumbing"}"#), URLProtocolFixture.timedOut,
            .init(200, #"{"token":"t"}"#), .init(200, activeSession),
            .init(200, #"[{"id":"\#(company)","name":"Wade Plumbing"}]"#), .init(200, catalog), .init(200, features),
        ])
        await session.signIn(email: "dana@example.invalid", password: "correct-horse")
        try await session.createCompany(name: "Wade Plumbing")
        XCTAssertEqual(session.phase, .failed)
        XCTAssertFalse(session.startBusinessSetup)
        await session.signIn(email: "dana@example.invalid", password: "correct-horse")
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.startBusinessSetup)
    }

    func testConfirmationRefusalKeepsTheSignedInOwnerAndCompanyForm() async throws {
        let session = controller([
            .init(200, #"{"token":"t"}"#), .init(200, newAccountSession), .init(200, "[]"),
            .init(200, "[]"),
            .init(403, #"{"code":"YOU_ARE_NOT_ALLOWED_TO_CREATE_A_NEW_ORGANIZATION","message":"Not allowed"}"#),
        ])
        await session.signIn(email: "dana@example.invalid", password: "correct-horse")
        do {
            try await session.createCompany(name: "Wade Plumbing")
            XCTFail("Expected a confirmation refusal")
        } catch {
            XCTAssertEqual(session.phase, .noWorkspace)
            XCTAssertEqual(session.user?.email, "dana@example.invalid")
            XCTAssertEqual(session.confirmationEmail, "dana@example.invalid")
            XCTAssertFalse(session.startBusinessSetup)
        }
    }

    func testOpeningAnAcceptedInvitationRetriesWithoutAcceptingTwice() async throws {
        let transport = URLProtocolFixture.session([
            .init(200, #"{"token":"t"}"#), .init(200, newAccountSession), .init(200, "[]"),
            .init(200, #"{"invitation":{"id":"inv_1234","status":"accepted"}}"#),
            URLProtocolFixture.timedOut,
            .init(200, activeSession), .init(200, #"[{"id":"\#(company)","name":"Wade Plumbing"}]"#),
            .init(200, catalog), .init(200, features),
        ])
        let api = APIClient(session: transport, baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.join.\(UUID().uuidString)")!)
        await session.signIn(email: "dana@example.invalid", password: "correct-horse")
        do {
            try await InvitationJoin.join(invitationID: "inv_1234", organizationID: company, api: api, session: session)
            XCTFail("A failed restore cannot report a successful join")
        } catch let receipt as InvitationJoin.Accepted {
            XCTAssertEqual(receipt.userID, actor)
            try await InvitationJoin.join(invitationID: "inv_1234", organizationID: company,
                                          api: api, session: session, retry: receipt)
        }
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.activeOrganization?.id, company)
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.url?.path == "/api/auth/organization/accept-invitation" }.count, 1)
    }

    func testPasswordResetAndConfirmationRequireTheSamePositiveReceipt() throws {
        for value in ["{}", "null", #"{"status":"true"}"#, #"{"status":false}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(IdentityEmailReceipt.self, from: Data(value.utf8)))
        }
        XCTAssertNoThrow(try JSONDecoder().decode(IdentityEmailReceipt.self, from: Data(#"{"status":true}"#.utf8)))
    }

    func testSlugIsURLSafeAndNeverEmpty() {
        XCTAssertEqual(CompanySlug.make(from: "Wade’s Plumbing & Heating", suffix: "x1"), "wade-s-plumbing-heating-x1")
        XCTAssertEqual(CompanySlug.make(from: "Café Électrique", suffix: "x1"), "cafe-electrique-x1")
        XCTAssertEqual(CompanySlug.make(from: "!!!", suffix: "x1"), "company-x1")
        XCTAssertLessThanOrEqual(CompanySlug.make(from: String(repeating: "a", count: 90), suffix: "x1").count, 43)
        XCTAssertEqual(CompanySlug.randomSuffix().count, 6)
    }

    func testProfileDecodesTheServerShape() throws {
        let body = #"{"organizationId":"019f0000-0000-7000-8000-000000000001","facts":[{"factKey":"legal_name","label":"Legal business name","tier":1,"value":"Wade Plumbing LLC","source":"user_confirmed","confirmedAt":"2026-10-28T12:00:00.000Z","version":1}],"catalog":[{"factKey":"legal_name","label":"Legal business name","tier":1,"required":true,"confirmed":true},{"factKey":"primary_phone","label":"Primary phone","tier":1,"required":true,"confirmed":false},{"factKey":"entity_type","label":"Entity type","tier":2,"required":false,"confirmed":false}],"coreReady":false,"missingCore":["primary_phone"]}"#
        let profile = try JSONDecoder().decode(OrganizationProfile.self, from: Data(body.utf8))
        XCTAssertEqual(profile.value("legal_name"), "Wade Plumbing LLC")
        XCTAssertNil(profile.value("primary_phone"))
        XCTAssertEqual(profile.catalog.map(CompanyFact.group), [0, 0, 2])
        XCTAssertEqual(CompanyFact.label("primary_phone", fallback: "Primary phone"), "Business phone")
        XCTAssertEqual(CompanyFeaturesView.label("job_sms_notices"), "Job SMS notices")
    }
}

@MainActor
final class BusinessSetupRecoveryTests: XCTestCase {
    func testOfflineChecksAreUnknownAndOnlyPermittedChecksRun() async throws {
        let gate = URLProtocolFixture.Gate()
        let authorityGate = URLProtocolFixture.Gate()
        let authSessionBody = #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana","email":"dana@example.invalid","emailVerified":false},"session":{"id":"s","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":"019f0000-0000-7000-8000-000000000001","expiresAt":"2099-10-27T12:00:00.000Z"}}"#
        let profileReady = #"{"organizationId":"019f0000-0000-7000-8000-000000000001","facts":[],"catalog":[],"coreReady":true,"missingCore":[]}"#
        let profileWrongOrg = #"{"organizationId":"019f0000-0000-7000-8000-000000000099","facts":[],"catalog":[],"coreReady":true,"missingCore":[]}"#
        let paymentsActionRequired = #"{"state":"action_required","chargesReady":false,"payoutsReady":false,"actionRequired":true,"requirements":{"eventuallyDueCount":1,"currentlyDueCount":2,"pastDueCount":0}}"#
        let emptyPage = #"{"items":[],"nextCursor":null}"#
        let paginatedPage = #"{"items":[],"nextCursor":"page-2"}"#
        let setupPaths = Set(["/v1/organization/profile", "/v1/organization/merchant-readiness", "/v1/organization/invitations", "/v1/organization/role-members"])

        let bootstrapReplies: [URLProtocolFixture.Reply] = [
            .init(200, #"{"token":"t","user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana","email":"dana@example.invalid"}}"#),
            .init(200, #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Dana","email":"dana@example.invalid","emailVerified":false},"session":{"id":"s","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":null,"expiresAt":"2099-10-27T12:00:00.000Z"}}"#),
            .init(200, "[]"), .init(200, "[]"),
            .init(200, #"{"id":"019f0000-0000-7000-8000-000000000001","name":"Wade Plumbing","slug":"wade","members":[]}"#),
            .init(200, "{}"),
            .init(200, authSessionBody),
            .init(200, #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":1,"generation":"fixture"},"capabilities":["organization.settings.edit","organization.members.manage"],"resources":[],"views":[]}"#),
            .init(200, #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-28T12:00:00.000Z","features":{"jobs":{"enabled":true,"released":true,"entitled":true}}}"#),
        ]
        let api = APIClient(session: URLProtocolFixture.session(bootstrapReplies), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.setup.\(UUID().uuidString)")!)
        await session.signUp(name: "Dana", email: "dana@example.invalid", password: "correct-horse")
        try await session.createCompany(name: "Wade Plumbing")
        let model = BusinessSetupModel()

        URLProtocolFixture.setRoutes([
            "/v1/organization/profile": URLProtocolFixture.offline,
            "/v1/organization/merchant-readiness": URLProtocolFixture.offline,
            "/v1/organization/invitations": URLProtocolFixture.offline,
            "/v1/organization/role-members": URLProtocolFixture.offline,
        ])
        await model.refresh(api: api, session: session)
        XCTAssertEqual(Set(model.steps(session)), Set([.details, .payments, .team]))
        XCTAssertEqual(model.done, [])
        XCTAssertEqual(model.unavailable, Set([.details, .payments, .team]), "Offline status checks must remain unknown")
        XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path == "/v1/query" })

        URLProtocolFixture.setRoutes([
            "/v1/organization/profile": .init(200, profileReady),
            "/v1/organization/merchant-readiness": URLProtocolFixture.offline,
            "/v1/organization/invitations": .init(200, emptyPage),
            "/v1/organization/role-members": URLProtocolFixture.offline,
        ])
        await model.refresh(api: api, session: session)
        XCTAssertEqual(model.done, [.details])
        XCTAssertEqual(model.unavailable, [.payments, .team], "A single failed team source cannot prove incomplete")

        URLProtocolFixture.setRoutes([
            "/v1/organization/profile": .init(200, profileReady),
            "/v1/organization/merchant-readiness": .init(200, paymentsActionRequired),
            "/v1/organization/invitations": .init(200, emptyPage),
            "/v1/organization/role-members": .init(200, emptyPage),
        ])
        await model.refresh(api: api, session: session)
        XCTAssertEqual(model.done, [.details])
        XCTAssertEqual(model.unavailable, [], "A successful retry resolves unknown statuses")
        XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path == "/v1/query" })
        XCTAssertEqual(Set(URLProtocolFixture.recorded.compactMap { $0.url?.path }), setupPaths)
        XCTAssertTrue(URLProtocolFixture.recorded.filter { setupPaths.contains($0.url?.path ?? "") }.allSatisfy { $0.header("Cache-Control") == "no-cache" })

        URLProtocolFixture.setRoutes([
            "/v1/organization/profile": .init(200, profileWrongOrg),
            "/v1/organization/merchant-readiness": .init(200, paymentsActionRequired),
            "/v1/organization/invitations": .init(200, emptyPage),
            "/v1/organization/role-members": .init(200, emptyPage),
        ])
        await model.refresh(api: api, session: session)
        XCTAssertFalse(model.done.contains(.details), "A different organization's profile cannot complete this setup")
        XCTAssertEqual(model.unavailable, [.details])

        URLProtocolFixture.setRoutes([
            "/v1/organization/profile": .init(200, profileReady, gate: authorityGate),
            "/v1/organization/merchant-readiness": .init(200, paymentsActionRequired, gate: authorityGate),
            "/v1/organization/invitations": .init(200, paginatedPage, gate: authorityGate),
            "/v1/organization/role-members": .init(200, paginatedPage, gate: authorityGate),
        ])
        let stale = Task { await model.refresh(api: api, session: session) }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 4 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 4)
        let revision = session.authorityRevision

        URLProtocolFixture.setRoutes([
            "/api/auth/get-session": .init(200, authSessionBody),
            "/v1/query/catalog": .init(200, #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":2,"generation":"revoked"},"capabilities":[],"resources":[],"views":[]}"#),
            "/v1/features": .init(200, #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-28T12:00:00.000Z","features":{}}"#),
        ])
        await session.revalidate()
        XCTAssertFalse(session.can("organization.settings.edit"))

        URLProtocolFixture.setRoutes([
            "/api/auth/get-session": .init(200, authSessionBody),
            "/v1/query/catalog": .init(200, #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":3,"generation":"restored"},"capabilities":["organization.settings.edit","organization.members.manage"],"resources":[],"views":[]}"#),
            "/v1/features": .init(200, #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-28T12:00:00.000Z","features":{}}"#),
        ])
        await session.revalidate()
        XCTAssertTrue(session.can("organization.settings.edit"))
        XCTAssertNotEqual(session.authorityRevision, revision)

        let beforeRelease = URLProtocolFixture.recorded.count
        authorityGate.release()
        await stale.value
        XCTAssertFalse(model.isCurrent(api: api, session: session))
        XCTAssertEqual(URLProtocolFixture.recorded.count, beforeRelease, "Old authority must not continue the refresh")

        URLProtocolFixture.setRoutes([
            "/v1/organization/profile": .init(200, profileReady, gate: gate),
            "/v1/organization/merchant-readiness": .init(200, paymentsActionRequired, gate: gate),
            "/v1/organization/invitations": .init(200, paginatedPage, gate: gate),
            "/v1/organization/role-members": .init(200, paginatedPage, gate: gate),
        ])
        let refresh = Task { await model.refresh(api: api, session: session) }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 4 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 4)
        api.baseURL = "https://other.example.invalid"
        gate.release()
        await refresh.value
        XCTAssertFalse(model.isCurrent(api: api, session: session))
        XCTAssertFalse(model.loaded)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 4, "A stale refresh must not start later checks")
    }
}

@MainActor
final class SetupPaginationTests: XCTestCase {
    func testIncompletePaginationCannotProveTeamAbsent() async {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"items":[],"nextCursor":"repeat"}"#),
            .init(200, #"{"items":[],"nextCursor":"repeat"}"#),
            .init(200, #"{"items":[],"nextCursor":"repeat"}"#),
            .init(200, #"{"items":[],"nextCursor":"repeat"}"#),
        ]), baseURL: "https://app.thorbis.com")
        do { _ = try await api.pendingInvitations(requireComplete: true); XCTFail("A repeated cursor is incomplete") } catch { }
        do { _ = try await api.roleMembers(requireComplete: true); XCTFail("A repeated cursor is incomplete") } catch { }
    }

    func testExpiredInvitationsAndDuplicateMembersDoNotProveCompletion() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"i1","email":"a@example.invalid","role":"technician","status":"expired","createdAt":"2026-10-30","expiresAt":"2026-10-30"},{"id":"i2","email":"b@example.invalid","role":"technician","status":"canceled","createdAt":"2026-10-30","expiresAt":"2026-10-30"}],"nextCursor":"more"}"#),
            .init(200, #"{"items":[],"nextCursor":null}"#),
            .init(200, #"{"items":[{"member":{"memberId":"m1","userId":"u1","displayName":"Dana","email":"d@example.invalid","isLegalOwner":true,"legalMembershipRoles":[]},"authority":{"kind":"legacy_fallback","currentAssignmentVersion":0,"reason":"never_assigned","roles":[]}}],"nextCursor":"more"}"#),
            .init(200, #"{"items":[{"member":{"memberId":"m1","userId":"u1","displayName":"Dana","email":"d@example.invalid","isLegalOwner":true,"legalMembershipRoles":[]},"authority":{"kind":"legacy_fallback","currentAssignmentVersion":0,"reason":"never_assigned","roles":[]}}],"nextCursor":null}"#),
        ]), baseURL: "https://app.thorbis.com")
        let invitations = try await api.pendingInvitations(requireComplete: true)
        let members = try await api.roleMembers(requireComplete: true)
        XCTAssertTrue(invitations.isEmpty)
        XCTAssertEqual(members.count, 1)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 4)
    }

    func testPositiveEvidenceDoesNotNeedRemainingPages() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"i1","email":"tech@example.invalid","role":"technician","status":"pending","createdAt":"2026-10-30","expiresAt":"2026-11-30"}],"nextCursor":"more"}"#),
            .init(200, #"{"items":[{"member":{"memberId":"m1","userId":"u1","displayName":"Dana","email":"d@example.invalid","isLegalOwner":true,"legalMembershipRoles":[]},"authority":{"kind":"legacy_fallback","currentAssignmentVersion":0,"reason":"never_assigned","roles":[]}},{"member":{"memberId":"m2","userId":"u2","displayName":"Alex","email":"a@example.invalid","isLegalOwner":false,"legalMembershipRoles":[]},"authority":{"kind":"legacy_fallback","currentAssignmentVersion":0,"reason":"never_assigned","roles":[]}}],"nextCursor":"more"}"#),
        ]), baseURL: "https://app.thorbis.com")
        let invitations = try await api.pendingInvitations(requireComplete: true)
        let members = try await api.roleMembers(requireComplete: true)
        XCTAssertEqual(invitations.count, 1)
        XCTAssertEqual(members.count, 2)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }
}
