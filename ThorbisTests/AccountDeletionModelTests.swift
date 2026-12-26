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
    private let stopPath = "/v1/account-lifecycle/deletion-requests/current"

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

    /// A failed request that was asked for less than a day ago is looked into: `stopped` answers that.
    private func overview(_ available: Bool = true, status: String? = nil, blockers: String = "[]", asked: Date = Date()) -> Reply {
        let at = asked.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let request = status.map { #","request":{"status":"\#($0)","requestedAt":"\#(at)"}"# } ?? ""
        return .init(200, #"{"available":\#(available),"kept":[{"id":"backups","explanation":"Backups clear."}],"blockers":\#(blockers),"waitingVisits":2\#(request)}"#)
    }

    private func stopped(_ code: String) -> Reply {
        .init(200, #"{"request":{"id":"r","status":"failed","failureCode":"\#(code)"},"events":[],"intents":[]}"#)
    }
    private var needsOwner: Reply { stopped("sole_owner_transfer_required") }
    private var onlyOwner: String {
        #"[{"kind":"only_owner","organizationId":"\#(company)","organizationName":"Wade Plumbing","message":"Make someone else the owner within 24 hours."}]"#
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

    /// Counts what is cleared when a sign-in ends.
    private final class Cleared {
        /// Saved jobs and unsent work, as at every sign-out.
        var work = 0
        /// The person's own books, which only this phone has.
        var books = 0
    }
    private func countCleared(_ session: SessionController) -> Cleared {
        let cleared = Cleared()
        session.onSignedOut = { cleared.work += 1 }
        session.onAccountDeleted = { _ in cleared.books += 1 }
        return cleared
    }

    private func save(_ stage: AccountDeletionWatch.Stage, ago: TimeInterval, on phone: Phone) {
        AccountDeletionWatch(userID: actor, companyIDs: [company], since: Date(timeIntervalSinceNow: -ago), stage: stage).save(phone.defaults)
    }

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
        XCTAssertEqual(phone.watch?.stage, .taken)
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
        XCTAssertEqual(phone.watch?.stage, .sent, "The account may be gone before the next answer")
        model.leave()
        XCTAssertEqual(model.proof, "proof-1", "Closing the sheet does not lose it")
        XCTAssertTrue(model.unanswered)

        done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertTrue(done, "The overview says it was taken")
        XCTAssertEqual(model.reading.standing, .underWay)
        XCTAssertFalse(model.unanswered)
        XCTAssertEqual(try sentProofs(), ["proof-1", "proof-1"])
        XCTAssertEqual(phone.watch?.stage, .taken)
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

    /// The page itself hears that the request arrived, then that it stopped: one story, not two.
    func testAPageThatReadsTheRequestArrivedForgetsTheLostAnswer() async {
        let phone = await signedInPhone([overview(), proof, URLProtocolFixture.timedOut, URLProtocolFixture.timedOut, overview(status: "requested"),
                                         overview(status: "failed"), stopped("visit_under_way")])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        _ = await model.deleteAccount(api: phone.api, session: phone.session)
        model.leave()
        XCTAssertTrue(model.unanswered)
        await model.read(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .underWay)
        XCTAssertFalse(model.unanswered)
        XCTAssertNil(model.proof, "Spent")
        XCTAssertNil(model.problem)
        XCTAssertEqual(phone.watch?.stage, .taken)
        await model.read(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .offered(failedBefore: true))
        XCTAssertFalse(model.unanswered, "Not also told as no answer yet")
        XCTAssertNil(phone.watch)
    }

    /// The same when it had already stopped by the first read, also after an older request that failed.
    func testALostRequestThatAlreadyStoppedIsHeardOf() async {
        let old = Date(timeIntervalSinceNow: -200_000)
        let phone = await signedInPhone([overview(status: "failed", asked: old), proof, URLProtocolFixture.timedOut, URLProtocolFixture.timedOut,
                                         overview(status: "failed", asked: old), overview(status: "failed"), stopped("visit_under_way")])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        _ = await model.deleteAccount(api: phone.api, session: phone.session)
        await model.read(api: phone.api, session: phone.session)
        XCTAssertTrue(model.unanswered, "The older request says nothing about this one")
        XCTAssertEqual(phone.watch?.stage, .sent)
        await model.read(api: phone.api, session: phone.session)
        XCTAssertFalse(model.unanswered)
        XCTAssertNil(phone.watch)
    }

    /// Without signal at the last question nothing left the phone.
    func testWithoutSignalAtTheLastQuestionItSaysItNeedsAConnection() async throws {
        let phone = await signedInPhone([overview(), proof, URLProtocolFixture.offline, URLProtocolFixture.offline, .init(201, #"{"status":"requested"}"#)])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.checkPassword("right one", api: phone.api)
        var done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertFalse(done)
        XCTAssertEqual(model.problem?.title, "No connection")
        XCTAssertEqual(model.problem?.words, AccountDeletionWords.needsConnection)
        XCTAssertFalse(model.unanswered)
        XCTAssertNil(phone.watch, "Nothing to wait for, so another sign-in that ends is not told as a deletion")
        XCTAssertEqual(model.step, .lastQuestion)
        done = await model.deleteAccount(api: phone.api, session: phone.session)
        XCTAssertTrue(done, "With signal the same check still counts")
        XCTAssertEqual(try sentProofs(), ["proof-1", "proof-1"])
    }

    /// A foreground check while the request is on its way must not undo what it finds.
    func testAReadNextToTheRequestDoesNotUndoIt() async {
        let sending = URLProtocolFixture.Gate(), late = URLProtocolFixture.Gate()
        let phone = await signedInPhone([overview(), proof, .init(201, #"{"status":"requested"}"#, gate: sending),
                                         .init(200, overview().body, gate: late)])
        let model = AccountDeletionModel(), api = phone.api, session = phone.session
        await model.open(api: api, session: session)
        await model.checkPassword("right one", api: api)
        let request = Task { await model.deleteAccount(api: api, session: session) }
        while !model.busy || asked.count < 3 { try? await Task.sleep(for: .milliseconds(5)) }
        let read = Task { await model.open(api: api, session: session) }
        try? await Task.sleep(for: .milliseconds(50))
        sending.release()
        let done = await request.value
        late.release()
        await read.value
        XCTAssertTrue(done)
        XCTAssertEqual(model.reading.standing, .underWay)
        XCTAssertTrue(model.asksAgain)
        XCTAssertEqual(phone.watch?.stage, .taken)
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
        phone.session.watchAccountDeletion(.taken)
        var deleted = 0
        phone.session.onAccountDeleted = { _ in deleted += 1 }
        await phone.session.revalidate()
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted)
        XCTAssertEqual(deleted, 1)
    }

    /// Nothing says how it went (here: a server that does not answer that), so only time tells.
    func testASignInConfirmedAnHourLaterEndsTheWait() async {
        let phone = await signedInPhone([activeSession, catalog, features, .init(500), activeSession, catalog, features, .init(500)])
        save(.taken, ago: 60, on: phone)
        await phone.session.revalidate()
        XCTAssertNotNil(phone.watch, "It takes a minute or two")
        save(.taken, ago: 4_000, on: phone)
        await phone.session.revalidate()
        XCTAssertNil(phone.watch)
        XCTAssertEqual(phone.session.phase, .ready)
    }

    /// The page may be closed, so coming back to the app asks how it went: a run that stopped at once
    /// is not a deletion, and the next sign-in that ends is an ordinary one.
    func testComingBackToTheAppHearsThatNothingWasDeleted() async {
        let phone = await signedInPhone([activeSession, catalog, features, overview(status: "failed"), stopped("visit_under_way"), .init(200, "null"), .init(200, "null")])
        let cleared = countCleared(phone.session)
        save(.taken, ago: 600, on: phone)
        await phone.session.revalidate()
        XCTAssertEqual(asked.suffix(2), ["GET \(overviewPath)", "GET \(stopPath)"])
        XCTAssertNil(phone.watch)
        await phone.session.revalidate()
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertFalse(phone.session.accountWasDeleted)
        XCTAssertEqual(cleared.work + cleared.books, 0)
    }

    /// Never faster than the page does.
    func testComingBackAMomentLaterAsksNothing() async {
        let phone = await signedInPhone([activeSession, catalog, features])
        phone.session.watchAccountDeletion(.taken)
        await phone.session.revalidate()
        XCTAssertFalse(asked.contains("GET \(overviewPath)"))
        XCTAssertEqual(phone.watch?.stage, .taken)
    }

    // MARK: Signing out before it is done

    /// The run stopped, so the person's receipts, hours and signature are still the only copy.
    func testSigningOutAfterARunThatStoppedKeepsTheirBooks() async {
        let phone = await signedInPhone([overview(status: "failed"), stopped("visit_under_way"), .init(200, "{}")])
        let cleared = countCleared(phone.session)
        phone.session.watchAccountDeletion(.taken)
        await phone.session.signOut()
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertEqual(cleared.work, 1, "What every sign-out clears")
        XCTAssertEqual(cleared.books, 0)
        XCTAssertNil(phone.watch)
        XCTAssertNil(phone.defaults.data(forKey: AccountDeletionWatch.setAsideKey), "Nothing to erase later")
        XCTAssertFalse(phone.session.accountWasDeleted)
    }

    func testSigningOutOfAnAccountThatIsGoneSaysSo() async {
        let phone = await signedInPhone([gone, .init(200, "{}")])
        let cleared = countCleared(phone.session)
        phone.session.watchAccountDeletion(.taken)
        await phone.session.signOut()
        XCTAssertEqual(cleared.work, 1)
        XCTAssertEqual(cleared.books, 1)
        XCTAssertTrue(phone.session.accountWasDeleted)
        XCTAssertNil(phone.watch)
    }

    /// Nobody can hear how it goes after the sign-out, so their books wait for them, but not for good.
    func testSigningOutWhileItIsUnderWayKeepsTheirBooksForAMonth() async throws {
        for (answer, name) in [(overview(status: "processing"), "under way"), (URLProtocolFixture.offline, "no signal")] {
            let phone = await signedInPhone([answer, .init(200, "{}")])
            let cleared = countCleared(phone.session)
            phone.session.watchAccountDeletion(.taken)
            await phone.session.signOut()
            XCTAssertEqual(cleared.books, 0, name)
            XCTAssertFalse(phone.session.accountWasDeleted, "\(name): nobody has heard that yet")
            XCTAssertNil(phone.watch, name)
            await phone.session.restore()
            XCTAssertEqual(cleared.books, 0, name)

            let left = try XCTUnwrap(AccountDeletionWatch.takeBack(actor, phone.defaults), name)
            AccountDeletionWatch(userID: actor, companyIDs: left.companyIDs, since: left.since.addingTimeInterval(-31 * 86_400), stage: left.stage)
                .setAside(phone.defaults)
            await phone.session.restore()
            await phone.session.restore()
            XCTAssertEqual(cleared.books, 1, "\(name): once")
        }
    }

    func testARequestThatMayNeverHaveArrivedErasesNothingLater() async {
        let phone = await signedInPhone([URLProtocolFixture.offline, .init(200, "{}")])
        phone.session.watchAccountDeletion(.sent)
        await phone.session.signOut()
        XCTAssertNil(phone.watch)
        XCTAssertNil(phone.defaults.data(forKey: AccountDeletionWatch.setAsideKey))
    }

    /// The account is still there, so nothing of theirs is erased a month later.
    func testSigningInAgainTakesTheirBooksBack() async {
        let phone = await signedInPhone([overview(status: "processing"), .init(200, "{}"), .init(200, "{}")] + signedIn
                                        + [overview(status: "failed"), stopped("visit_under_way")])
        phone.session.watchAccountDeletion(.taken)
        await phone.session.signOut()
        XCTAssertNotNil(phone.defaults.data(forKey: AccountDeletionWatch.setAsideKey))
        // Ten minutes later.
        AccountDeletionWatch(userID: actor, companyIDs: [company], since: Date(timeIntervalSinceNow: -600), stage: .taken).setAside(phone.defaults)
        await phone.session.signIn(email: "fixture@example.invalid", password: "right one")
        XCTAssertEqual(phone.session.phase, .ready)
        XCTAssertNil(phone.watch, "The server says that it stopped")
        XCTAssertNil(phone.defaults.data(forKey: AccountDeletionWatch.setAsideKey))
    }

    /// Opened again after the sign-in ran out by itself: it may be deleted, and it may not.
    func testASignInThatEndsMuchLaterErasesNothingAndSaysWhatItMayBe() async {
        let phone = await signedInPhone([.init(200, "null"), .init(200, "null")])
        let cleared = countCleared(phone.session)
        save(.taken, ago: 8 * 86_400, on: phone)
        await phone.session.revalidate()
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertFalse(phone.session.accountWasDeleted)
        XCTAssertEqual(phone.session.error, AccountDeletionWords.maybeDone)
        XCTAssertEqual(cleared.work + cleared.books, 0, "Unsent work and receipts are still there")
        XCTAssertNotNil(AccountDeletionWatch.takeBack(actor, phone.defaults))
    }

    // MARK: Changing company after it is done

    func testChoosingACompanyAfterItIsDoneIsToldAsDeleted() async {
        let phone = await signedInPhone([gone])
        let cleared = countCleared(phone.session)
        phone.session.watchAccountDeletion(.taken)
        await phone.session.selectOrganization(id: company)
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted)
        XCTAssertNil(phone.session.error)
        XCTAssertEqual(cleared.work, 1)
        XCTAssertEqual(cleared.books, 1)
    }

    /// Turning off this phone's alerts for the old company comes first, and may already be refused.
    func testChoosingACompanyStopsWhenTheAlertsHearItFirst() async {
        let phone = await signedInPhone([gone, gone])
        let cleared = countCleared(phone.session)
        phone.session.watchAccountDeletion(.taken)
        phone.session.onWillUnbindDevice = { [api = phone.api] in
            _ = try? await api.send("POST", "/v1/devices/unregister", body: ["installationId": "x"]) as APIClient.EmptyResponse
        }
        await phone.session.selectOrganization(id: company)
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted)
        XCTAssertNil(phone.session.error, "Not also told as a session that expired")
        XCTAssertEqual(asked, ["POST /v1/devices/unregister"])
        XCTAssertEqual(cleared.books, 1)
    }

    /// A person with one company and none open: opening it for them is refused.
    func testOpeningTheOnlyCompanyAfterItIsDoneIsToldAsDeleted() async {
        let noneOpen = Reply(200, activeSession.body.replacingOccurrences(of: #""activeOrganizationId":"019f0000-0000-7000-8000-000000000001","#, with: ""))
        let phone = await signedInPhone([noneOpen, noneOpen, signedIn[1], gone])
        phone.session.watchAccountDeletion(.taken)
        await phone.session.revalidate()
        XCTAssertEqual(asked.last, "POST /api/auth/organization/set-active")
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertTrue(phone.session.accountWasDeleted)
    }

    // MARK: Handing a company over

    /// The server starts a request again by itself once the company has another owner, a moment after
    /// the page has read that nothing is in the way any more.
    func testAHandoverIsFollowedUntilTheAccountIsGone() async {
        let phone = await signedInPhone([overview(status: "requested"), overview(status: "failed", blockers: onlyOwner), needsOwner,
                                         overview(status: "failed"), needsOwner, overview(status: "requested"), gone])
        let cleared = countCleared(phone.session)
        var clock = Date()
        let model = AccountDeletionModel(now: { clock })
        await model.open(api: phone.api, session: phone.session)
        var reads = 0
        await model.keepAsking(api: phone.api, session: phone.session) { clock += $0; reads += 1 }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.reading.standing, .blocked(failedBefore: true))
        XCTAssertEqual(phone.watch?.stage, .needsOwner)

        phone.session.ownershipHandedOver()
        XCTAssertEqual(phone.watch?.stage, .handedOver)
        await model.read(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .underWay, "Not told as not deleted")
        XCTAssertTrue(model.asksAgain)
        XCTAssertEqual(phone.watch?.stage, .handedOver)
        await model.keepAsking(api: phone.api, session: phone.session) { clock += $0 }
        XCTAssertTrue(phone.session.accountWasDeleted)
        XCTAssertEqual(cleared.work, 1)
        XCTAssertEqual(cleared.books, 1)
    }

    /// Done before the page could read again.
    func testAHandoverThatDeletesAtOnceIsToldAsDeleted() async {
        let phone = await signedInPhone([overview(status: "failed", blockers: onlyOwner), needsOwner, gone])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        phone.session.ownershipHandedOver()
        await model.read(api: phone.api, session: phone.session)
        XCTAssertTrue(phone.session.accountWasDeleted)
    }

    /// The sign-in ended while it still waited for another owner. Only a handover somewhere else
    /// deletes it then, and this phone can't know.
    func testASignInThatEndsBeforeAHandoverClaimsNothing() async {
        let phone = await signedInPhone([overview(status: "failed", blockers: onlyOwner), needsOwner, gone])
        let cleared = countCleared(phone.session)
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        await model.read(api: phone.api, session: phone.session)
        XCTAssertEqual(phone.session.phase, .signedOut)
        XCTAssertFalse(phone.session.accountWasDeleted)
        XCTAssertEqual(phone.session.error, AccountDeletionWords.maybeDone)
        XCTAssertEqual(cleared.work + cleared.books, 0)
    }

    func testAnOwnerWhoAskedForNothingCanHandOver() async {
        let phone = await signedInPhone([])
        phone.session.ownershipHandedOver()
        XCTAssertNil(phone.watch)
    }

    /// A company can also get another owner without a handover, and then nothing starts by itself.
    func testAHandoverThatStartsNothingIsOfferedAgainAfterAnHour() async {
        let phone = await signedInPhone([overview(status: "failed"), needsOwner, overview(status: "failed"), needsOwner])
        let model = AccountDeletionModel()
        await model.read(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .underWay)
        save(.handedOver, ago: 3_700, on: phone)
        await model.read(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .offered(failedBefore: true))
        XCTAssertFalse(model.asksAgain)
        XCTAssertGreaterThan(Date().timeIntervalSince(phone.watch?.since ?? Date()), 3_600, "Opening the page again doesn't start the hour over")
    }

    func testAnyOtherStopIsNotToldAsGoingOn() async {
        for (why, name) in [(stopped("visit_under_way"), "a job"), (Reply(404, #"{"title":"Not Found","status":404}"#), "no request")] {
            let phone = await signedInPhone([overview(status: "failed"), why])
            let model = AccountDeletionModel()
            await model.open(api: phone.api, session: phone.session)
            XCTAssertEqual(model.reading.standing, .offered(failedBefore: true), name)
            XCTAssertNil(phone.watch, name)
        }
        let phone = await signedInPhone([overview(status: "failed", asked: Date(timeIntervalSinceNow: -90_000))])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .offered(failedBefore: true))
        XCTAssertEqual(asked, ["GET \(overviewPath)"], "A day later nothing starts it again, so nothing is looked into")
    }

    /// "Not deleted" could be wrong a minute later, so without the reason nothing is claimed.
    func testWithoutTheReasonNothingIsClaimed() async {
        let phone = await signedInPhone([overview(status: "failed"), URLProtocolFixture.offline])
        phone.session.watchAccountDeletion(.handedOver)
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading, .didNotLoad(AccountDeletionWords.needsConnection))
        XCTAssertEqual(phone.watch?.stage, .handedOver)
    }

    /// The server started it again between the two reads.
    func testARequestStartedAgainBetweenTheReadsIsUnderWay() async {
        let phone = await signedInPhone([overview(status: "failed"), .init(200, #"{"request":{"status":"requested"}}"#), overview(status: "requested")])
        let model = AccountDeletionModel()
        await model.open(api: phone.api, session: phone.session)
        XCTAssertEqual(model.reading.standing, .underWay)
        XCTAssertEqual(phone.watch?.stage, .taken)
    }

    func testTheNextSignInHereIsNotToldAboutIt() async {
        let phone = await signedInPhone([.init(200, "null"), .init(200, "null"), .init(401, #"{"code":"INVALID_EMAIL_OR_PASSWORD","message":"Invalid email or password"}"#)])
        phone.session.watchAccountDeletion(.taken)
        await phone.session.revalidate()
        XCTAssertTrue(phone.session.accountWasDeleted)
        await phone.session.signIn(email: "next@example.invalid", password: "wrong")
        XCTAssertFalse(phone.session.accountWasDeleted)
    }
}
