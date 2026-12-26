import XCTest
@testable import Thorbis

/// The way through deleting an account, request by request, and how the sign-in ends with it.
@MainActor
final class AccountDeletionModelTests: XCTestCase {
    private typealias Reply = URLProtocolFixture.Reply

    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let company = "019f0000-0000-7000-8000-000000000001"
    private let overviewPath = "/v1/account-lifecycle/deletion"
    private let passwordPath = "/v1/account-lifecycle/reauthentications"
    private let requestPath = "/v1/account-lifecycle/deletion-requests"

    private var activeSession: Reply {
        .init(200, #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Fixture technician","email":"fixture@example.invalid","emailVerified":true},"session":{"id":"fixture-session","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":"019f0000-0000-7000-8000-000000000001","expiresAt":"2099-10-27T12:00:00.000Z"}}"#)
    }
    private var catalog: Reply {
        .init(200, #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":1,"generation":"fixture-generation"},"capabilities":["job.view"],"resources":[],"views":[]}"#)
    }
    private var features: Reply {
        .init(200, #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{}}"#)
    }
    private var signedIn: [Reply] {
        [activeSession, .init(200, #"[{"id":"019f0000-0000-7000-8000-000000000001","name":"Fixture workspace"}]"#), catalog, features]
    }
    private var proof: Reply { .init(201, #"{"reauthenticationId":"proof-1","method":"password"}"#) }
    private var gone: Reply { .init(401, #"{"title":"authentication","status":401}"#) }

    private func overview(_ available: Bool = true, status: String? = nil, blockers: String = "[]") -> Reply {
        let request = status.map { #","request":{"status":"\#($0)","requestedAt":"2026-12-26T10:00:00.000Z"}"# } ?? ""
        return .init(200, #"{"available":\#(available),"kept":[{"id":"backups","explanation":"Backups clear."}],"blockers":\#(blockers),"waitingVisits":2\#(request)}"#)
    }

    private struct Phone {
        let api: APIClient
        let session: SessionController
        let defaults: UserDefaults
        var watch: AccountDeletionWatch? { AccountDeletionWatch.load(defaults) }
    }

    /// A signed-in phone. `replies` answer what comes after the sign-in, in order.
    private func signedInPhone(_ replies: [Reply]) async -> Phone {
        let api = APIClient(session: URLProtocolFixture.session(signedIn + replies), baseURL: "https://app.thorbis.com")
        let defaults = UserDefaults(suiteName: "thorbis.account-deletion.tests.\(UUID().uuidString)")!
        let session = SessionController(api: api, defaults: defaults)
        await session.restore()
        XCTAssertEqual(session.phase, .ready)
        return Phone(api: api, session: session, defaults: defaults)
    }

    /// What the phone asked for after signing in.
    private var asked: [String] { URLProtocolFixture.recorded.dropFirst(4).map { "\($0.method ?? "") \($0.url?.path ?? "")" } }

    private func sentProofs() throws -> [String] {
        try URLProtocolFixture.recorded.filter { $0.url?.path == requestPath }.map { sent in
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent.body)) as? [String: String])
            return try XCTUnwrap(json["reauthenticationId"])
        }
    }

    // MARK: How it opens

    func testTodaysServersOfferTheSupportEmail() async {
        for (reply, name) in [(overview(false), "switched off"), (Reply(404, #"{"title":"Not Found","status":404}"#), "no route yet"),
                              (Reply(403, #"{"title":"authorization","status":403}"#), "no company open")] {
            let phone = await signedInPhone([reply])
            let model = AccountDeletionModel()
            await model.open(api: phone.api, session: phone.session)
            switch model.reading {
            case .supportOnly: break
            case .known: XCTAssertEqual(model.reading.standing, .askSupport(failedBefore: false), name)
            default: XCTFail("\(name): \(model.reading)")
            }
            XCTAssertFalse(model.asksAgain, name)
            XCTAssertEqual(asked, ["GET \(overviewPath)"], name)
        }
    }

    func testWithoutSignalItSaysSoAndTriesAgain() async {
        let phone = await signedInPhone([URLProtocolFixture.offline, overview()])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading, .didNotLoad(AccountDeletionWords.needsConnection))
        await model.tryAgain(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .offered(failedBefore: false))
        XCTAssertEqual(asked, ["GET \(overviewPath)", "GET \(overviewPath)"], "Asked again, never answered from memory")
    }

    // MARK: Asking

    func testAnAcceptedRequestIsReadUntilTheAccountIsGone() async throws {
        let phone = await signedInPhone([overview(), proof, .init(201, #"{"id":"r","status":"requested"}"#), overview(status: "processing"), gone])
        var signedOut = 0
        var deleted: [AccountDeletionWatch] = []
        phone.session.onSignedOut = { signedOut += 1 }
        phone.session.onAccountDeleted = { deleted.append($0) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let model = AccountDeletionModel(now: { clock })

        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        XCTAssertEqual(model.step, .lastQuestion)
        let done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertTrue(done)
        XCTAssertEqual(model.reading.standing, .underWay)
        XCTAssertNil(model.proof)
        XCTAssertEqual(phone.watch?.answered, true)
        XCTAssertEqual(try sentProofs(), ["proof-1"])

        // Coming back to the page a moment later asks nothing.
        let before = asked.count
        await model.open(api: phone.api, session: phone.session)
        XCTAssertEqual(asked.count, before)

        var waits: [TimeInterval] = []
        await model.keepAsking(api: phone.api, session: phone.session) { seconds in
            waits.append(seconds)
            clock += seconds
        }
        XCTAssertEqual(waits, [15, 15], "Every 15 seconds, and not once more after the account is gone")
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted)
        XCTAssertNil(phone.session.error, "Not told as a session that expired")
        XCTAssertEqual(signedOut, 1, "The stores a sign-out clears")
        XCTAssertEqual(deleted.map(\.userID), [actor])
        XCTAssertEqual(deleted.first?.companyIDs, [company])
        XCTAssertNil(phone.watch)
        await phone.session.restore()
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted, "Still said after the app checks again")
    }

    func testALostAnswerKeepsTheSameCheckAndSendsItAgain() async throws {
        let phone = await signedInPhone([overview(), proof, URLProtocolFixture.timedOut, URLProtocolFixture.offline,
                                 URLProtocolFixture.timedOut, overview(status: "requested")])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        var done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertFalse(done)
        XCTAssertEqual(model.problem, .noAnswer)
        XCTAssertEqual(model.step, .lastQuestion)
        XCTAssertEqual(phone.watch?.answered, false, "The account may be gone before the next answer")
        model.leave()
        XCTAssertEqual(model.proof, "proof-1", "Closing the sheet does not lose it")
        XCTAssertTrue(model.unanswered)

        done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertTrue(done, "The overview says it was taken")
        XCTAssertEqual(model.reading.standing, .underWay)
        XCTAssertFalse(model.unanswered)
        XCTAssertEqual(try sentProofs(), ["proof-1", "proof-1"])
        XCTAssertEqual(phone.watch?.answered, true)
    }

    func testAnAccountGoneBeforeTheNextAnswerIsToldAsDeleted() async {
        let phone = await signedInPhone([overview(), proof, URLProtocolFixture.timedOut, gone])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        _ = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted)
    }

    /// A yes in a shape this version can't read is not told as a failure.
    func testAnUnreadableYesIsStillAYes() async {
        let phone = await signedInPhone([overview(), proof, .init(201, "[]")])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        let done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertTrue(done)
        XCTAssertEqual(model.reading.standing, .underWay)
    }

    func testAWrongPasswordNeverReachesTheRequest() async {
        let phone = await signedInPhone([overview(), .init(409, #"{"title":"conflict","status":409,"detail":"x","code":"reauthentication_rejected"}"#),
                                 .init(429, #"{"title":"rate limited","status":429}"#), URLProtocolFixture.offline])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("wrong", api: phone.api)
        XCTAssertEqual(model.problem?.title, "That password isn\u{2019}t right")
        await model.checkPassword("wrong", api: phone.api)
        XCTAssertEqual(model.problem?.words, "Too many tries. Wait 15 minutes, then try again.")
        await model.checkPassword("wrong", api: phone.api)
        XCTAssertEqual(model.problem?.words, AccountDeletionWords.needsConnection)
        XCTAssertEqual(model.step, .password)
        XCTAssertNil(model.proof)
        XCTAssertFalse(asked.contains("POST \(requestPath)"))
        XCTAssertNil(phone.watch)
        let done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertFalse(done, "Without a check there is no request")
        XCTAssertFalse(asked.contains("POST \(requestPath)"))
    }

    func testASpentCheckAsksForThePasswordAgain() async {
        let phone = await signedInPhone([overview(), proof, .init(409, #"{"title":"conflict","status":409,"detail":"x","code":"reauthentication_required"}"#), overview()])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        _ = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertEqual(model.step, .password)
        XCTAssertNil(model.proof)
        XCTAssertEqual(model.problem?.words, "Too much time passed. Enter your password again.")
    }

    func testWhatCameInTheWayIsShownWordForWordAndOnThePage() async {
        let words = "You have a job under way at Wade Plumbing. Finish it or ask the office to give it to someone else, then delete your account."
        let phone = await signedInPhone([overview(), proof, .init(400, #"{"title":"validation","status":400,"category":"validation","detail":"\#(words)","errors":[{"path":"account","message":"\#(words)"}]}"#),
                                 overview(blockers: #"[{"kind":"visit_under_way","organizationId":"\#(company)","organizationName":"Wade Plumbing","message":"\#(words)"}]"#)])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        _ = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertEqual(model.problem?.words, words)
        XCTAssertEqual(model.problem?.way, .close)
        XCTAssertEqual(model.reading.standing, .blocked(failedBefore: false), "The page behind no longer offers it")
        XCTAssertNil(phone.watch)
        model.leave()
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.step, .password)
    }

    func testADeletionSwitchedOffMeanwhileOffersSupport() async {
        let phone = await signedInPhone([overview(), proof, .init(409, #"{"title":"conflict","status":409,"code":"account_lifecycle_policy_unavailable"}"#), overview(false)])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        _ = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertEqual(model.problem?.way, .support)
        XCTAssertEqual(model.reading.standing, .askSupport(failedBefore: false))
    }

    func testLeavingDropsACheckNoRequestUsed() async {
        let phone = await signedInPhone([overview(), proof])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        XCTAssertEqual(model.proof, "proof-1")
        model.leave()
        XCTAssertNil(model.proof)
        XCTAssertEqual(model.step, .password)
    }

    // MARK: How the sign-in ends

    func testASignInThatRunsOutIsNotToldAsADeletion() async {
        let phone = await signedInPhone([overview(), proof, gone])
        var cleared = 0
        phone.session.onSignedOut = { cleared += 1 }
        phone.session.onAccountDeleted = { _ in cleared += 1 }
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        _ = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertEqual(phone.session.phase, .failed)
        XCTAssertFalse(phone.session.accountWasDeleted)
        XCTAssertEqual(cleared, 0, "Unsent work stays for the next sign-in")
    }

    /// The app was closed, or on another screen, when the account went.
    func testComingBackToTheAppFindsTheAccountGone() async {
        let phone = await signedInPhone([.init(200, "null"), .init(200, "null")])
        phone.session.watchAccountDeletion(answered: true)
        var deleted = 0
        phone.session.onAccountDeleted = { _ in deleted += 1 }
        await phone.session.revalidate()
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted)
        XCTAssertEqual(deleted, 1)
    }

    func testASignInConfirmedAnHourLaterEndsTheWait() async {
        let phone = await signedInPhone([activeSession, catalog, features, activeSession, catalog, features])
        AccountDeletionWatch(userID: actor, companyIDs: [company], since: Date(timeIntervalSinceNow: -60), answered: true).save(phone.defaults)
        await phone.session.revalidate()
        XCTAssertNotNil(phone.watch, "It takes a minute or two")
        AccountDeletionWatch(userID: actor, companyIDs: [company], since: Date(timeIntervalSinceNow: -4_000), answered: true).save(phone.defaults)
        await phone.session.revalidate()
        XCTAssertNil(phone.watch)
        XCTAssertEqual(phone.session.phase, .ready)
    }

    func testSigningOutWhileItIsUnderWayClearsEverythingToo() async {
        for answered in [true, false] {
            let phone = await signedInPhone([.init(200, "{}")])
            phone.session.watchAccountDeletion(answered: answered)
            var deleted = 0
            phone.session.onAccountDeleted = { _ in deleted += 1 }
            await phone.session.signOut()
            XCTAssertEqual(deleted, answered ? 1 : 0, "A request that may never have arrived keeps the person's books")
            XCTAssertFalse(phone.session.accountWasDeleted, "Nobody has heard that yet")
            XCTAssertNil(phone.watch)
        }
    }

    func testTheNextSignInHereIsNotToldAboutIt() async {
        let phone = await signedInPhone([.init(200, "null"), .init(200, "null"), .init(401, #"{"code":"INVALID_EMAIL_OR_PASSWORD","message":"Invalid email or password"}"#)])
        phone.session.watchAccountDeletion(answered: true)
        await phone.session.revalidate()
        XCTAssertTrue(phone.session.accountWasDeleted)
        await phone.session.signIn(email: "next@example.invalid", password: "wrong")
        XCTAssertFalse(phone.session.accountWasDeleted)
    }
}
