import XCTest
@testable import Thorbis

/// Every rule in AccountDeletion.swift: what the server's answers mean, the words, and when to ask
/// again. No screen and no request.
final class AccountDeletionRulesTests: XCTestCase {
    private let company = "019f0000-0000-7000-8000-000000000001"
    private let other = "019f0000-0000-7000-8000-000000000002"

    private func overview(_ available: Bool = true, status: String? = nil, blockers: [AccountDeletionOverview.Blocker] = [],
                          requestedAt: String = "2026-12-26T10:00:00.000Z") -> AccountDeletionOverview {
        AccountDeletionOverview(available: available, kept: [], blockers: blockers, waitingVisits: 0,
                                request: status.map { .init(status: $0, requestedAt: requestedAt) })
    }

    private func blocker(_ kind: String, id: String? = nil, name: String? = nil) -> AccountDeletionOverview.Blocker {
        .init(kind: kind, message: "The server\u{2019}s own words.", organizationId: id, organizationName: name)
    }

    private func refusal(_ status: Int?, code: String? = nil, detail: String? = nil) -> AccountDeletionRefusal {
        .init(status: status, code: code, detail: detail, words: "Plain words.")
    }

    // MARK: The overview

    func testTheOverviewIsReadAsTheServerSendsIt() throws {
        let body = Data("""
        {"available":true,
         "kept":[{"id":"company_business_records","explanation":"Jobs stay."},{"id":"financial_and_tax_records","explanation":"Tax stays."},
                 {"id":"security_and_audit_logs","explanation":"Logs stay."},{"id":"backups","explanation":"Backups clear."},{"id":"new_one","explanation":"New."}],
         "blockers":[{"kind":"only_owner","organizationId":"\(company)","organizationName":"Wade Plumbing","message":"You are the only owner."},
                     {"kind":"network_data","message":"You have a profile."}],
         "waitingVisits":3,"request":{"status":"failed","requestedAt":"2026-12-26T10:00:00.000Z"},"added_later":1}
        """.utf8)
        let read = try JSONDecoder().decode(AccountDeletionOverview.self, from: body)
        XCTAssertEqual(read.kept.map(\.title), ["Company records stay", "Tax and money records stay", "Security logs stay",
                                                "Backups clear over time", "Also kept"], "In the server's order")
        XCTAssertEqual(read.kept.map(\.explanation), ["Jobs stay.", "Tax stays.", "Logs stay.", "Backups clear.", "New."])
        XCTAssertEqual(read.blockers.map(\.message), ["You are the only owner.", "You have a profile."], "Word for word")
        XCTAssertEqual(read.waitingVisits, 3)
        XCTAssertEqual(read.request?.status, "failed")
        // What a server with deletion switched off answers, today's usual state.
        let off = try JSONDecoder().decode(AccountDeletionOverview.self,
                                           from: Data(#"{"available":false,"kept":[],"blockers":[],"waitingVisits":0}"#.utf8))
        XCTAssertEqual(AccountDeletionStanding(off), .askSupport(failedBefore: false))
    }

    /// Without its blockers an answer must not read as "nothing is in the way".
    func testAnAnswerWithoutItsBlockersIsNotReadAtAll() {
        XCTAssertThrowsError(try JSONDecoder().decode(AccountDeletionOverview.self,
                                                      from: Data(#"{"available":true,"kept":[],"waitingVisits":0}"#.utf8)))
    }

    func testEveryStandingOfARequest() {
        XCTAssertEqual(AccountDeletionStanding(overview()), .offered(failedBefore: false))
        XCTAssertEqual(AccountDeletionStanding(overview(false)), .askSupport(failedBefore: false))
        for status in ["requested", "processing", "completed"] {
            XCTAssertEqual(AccountDeletionStanding(overview(status: status)), .underWay, status)
            XCTAssertEqual(AccountDeletionStanding(overview(false, status: status)), .waiting, "Switched off, \(status) only waits")
        }
        XCTAssertEqual(AccountDeletionStanding(overview(status: "on_hold")), .waiting)
        XCTAssertEqual(AccountDeletionStanding(overview(false, status: "on_hold")), .waiting)
        XCTAssertEqual(AccountDeletionStanding(overview(status: "canceled")), .canceled)
        XCTAssertEqual(AccountDeletionStanding(overview(false, status: "canceled")), .canceled)
        XCTAssertEqual(AccountDeletionStanding(overview(status: "a_status_from_later")), .waiting, "Never offers to ask twice")
    }

    func testAFailedRequestIsOfferedAgainUnlessSomethingIsInTheWay() {
        XCTAssertEqual(AccountDeletionStanding(overview(status: "failed")), .offered(failedBefore: true))
        XCTAssertEqual(AccountDeletionStanding(overview(status: "failed", blockers: [blocker("network_data")])), .blocked(failedBefore: true))
        XCTAssertEqual(AccountDeletionStanding(overview(false, status: "failed")), .askSupport(failedBefore: true))
        XCTAssertEqual(AccountDeletionStanding(overview(blockers: [blocker("only_owner")])), .blocked(failedBefore: false))
        XCTAssertEqual(AccountDeletionWords.failed, "Your account was not deleted")
        for detail in [AccountDeletionWords.failedDetail(offered: true, blocked: false), AccountDeletionWords.failedDetail(offered: false, blocked: true),
                       AccountDeletionWords.failedDetail(offered: false, blocked: false)] {
            XCTAssertTrue(detail.hasPrefix("Nothing was deleted."), detail)
        }
    }

    // MARK: After a handover

    /// The server starts a run again that stopped only for want of another owner, for a day.
    func testAHandoverStartsItAgainWithoutAsking() throws {
        let stopped = try JSONDecoder().decode(AccountDeletionStop.self, from: Data("""
        {"request":{"id":"r","status":"failed","failureCode":"sole_owner_transfer_required","updatedAt":"2026-12-26T10:01:00.000Z"},"events":[],"intents":[]}
        """.utf8))
        XCTAssertTrue(stopped.wantsAnOwner)
        for (status, code) in [("failed", "visit_under_way"), ("failed", nil), ("requested", "sole_owner_transfer_required")] as [(String, String?)] {
            XCTAssertFalse(AccountDeletionStop(request: .init(status: status, failureCode: code)).wantsAnOwner, "\(status) \(code ?? "")")
        }
        var handedOver = overview(status: "failed")
        XCTAssertNil(handedOver.watchStage)
        handedOver.goesOnAfterTransfer = true
        XCTAssertEqual(AccountDeletionStanding(handedOver), .underWay, "Never told as not deleted a minute before it is")
        XCTAssertTrue(AccountDeletionClock.asksAgain(.known(handedOver)))
        XCTAssertEqual(handedOver.watchStage, .handedOver)

        var waits = overview(status: "failed", blockers: [blocker("only_owner", id: company, name: "Wade Plumbing")])
        waits.goesOnAfterTransfer = true
        XCTAssertEqual(AccountDeletionStanding(waits), .blocked(failedBefore: true))
        XCTAssertFalse(AccountDeletionClock.asksAgain(.known(waits)))
        XCTAssertEqual(waits.watchStage, .needsOwner)

        var busy = overview(status: "failed", blockers: [blocker("visit_under_way", id: company, name: "Wade Plumbing")])
        busy.goesOnAfterTransfer = true
        XCTAssertEqual(AccountDeletionStanding(busy), .blocked(failedBefore: true), "The next run will stop at the job")
        XCTAssertEqual(busy.watchStage, .handedOver, "Unless the job ends first")
        XCTAssertFalse(handedOver.taken(status: "requested").goesOnAfterTransfer)
    }

    func testOnlyARecentRunThatStoppedIsLookedInto() throws {
        let asked = try XCTUnwrap(overview(status: "failed").request?.askedAt)
        XCTAssertEqual(asked, ISO8601DateFormatter().date(from: "2026-12-26T10:00:00Z"))
        XCTAssertNotNil(overview(status: "failed", requestedAt: "2026-12-26T10:00:00Z").request?.askedAt)
        XCTAssertTrue(overview(status: "failed").mayGoOn(at: asked.addingTimeInterval(23 * 3_600)))
        XCTAssertFalse(overview(status: "failed").mayGoOn(at: asked.addingTimeInterval(25 * 3_600)))
        XCTAssertFalse(overview(false, status: "failed").mayGoOn(at: asked), "Switched off, nothing starts it")
        XCTAssertFalse(overview(status: "requested").mayGoOn(at: asked))
        XCTAssertFalse(overview().mayGoOn(at: asked))
        XCTAssertFalse(overview(status: "failed", requestedAt: "soon").mayGoOn(at: asked))
    }

    func testWhatThePhoneRemembersOfEachStatus() {
        for status in ["requested", "processing", "completed"] {
            XCTAssertEqual(overview(status: status).watchStage, .taken, status)
            XCTAssertNil(overview(false, status: status).watchStage, "\(status), switched off")
        }
        for status in ["on_hold", "canceled", "failed"] { XCTAssertNil(overview(status: status).watchStage, status) }
        XCTAssertNil(overview().watchStage)
    }

    // MARK: Blockers

    func testAnOnlyOwnerIsSentToOwnershipOnlyInTheOpenCompany() {
        let here = blocker("only_owner", id: company, name: "Wade Plumbing")
        XCTAssertTrue(here.isAnsweredByOwnership(openCompanyID: company))
        XCTAssertNil(here.openCompanyFirst(openCompanyID: company))
        XCTAssertFalse(here.isAnsweredByOwnership(openCompanyID: other))
        XCTAssertEqual(here.openCompanyFirst(openCompanyID: other), "Open Wade Plumbing first to choose the new owner.")
        XCTAssertFalse(here.isAnsweredByOwnership(openCompanyID: nil))
        let unnamed = blocker("only_owner")
        XCTAssertFalse(unnamed.isAnsweredByOwnership(openCompanyID: nil), "No company is not the open company")
        XCTAssertEqual(unnamed.openCompanyFirst(openCompanyID: company), "Open that company first to choose the new owner.")
    }

    func testOtherBlockersOfferNoOwnershipAndNoOtherCompany() {
        for kind in ["visit_under_way", "network_data", "something_new"] {
            let one = blocker(kind, id: company, name: "Wade Plumbing")
            XCTAssertFalse(one.isAnsweredByOwnership(openCompanyID: company), kind)
            XCTAssertNil(one.openCompanyFirst(openCompanyID: other), kind)
        }
    }

    func testBlockerTitles() {
        XCTAssertEqual(blocker("only_owner", id: company, name: "Wade Plumbing").title, "Wade Plumbing needs another owner")
        XCTAssertEqual(blocker("visit_under_way", id: company, name: "Wade Plumbing").title, "A job is under way at Wade Plumbing")
        XCTAssertEqual(blocker("network_data").title, "You use Thorbis Network")
        XCTAssertEqual(blocker("something_new").title, "Something is in the way", "Never a code on screen")
    }

    // MARK: Reading

    func testAMissingRouteOrNoOpenCompanyOffersSupport() {
        XCTAssertEqual(AccountDeletionReading.loading.after(refusal(404)), .supportOnly)
        XCTAssertEqual(AccountDeletionReading.loading.after(refusal(403)), .supportOnly)
        XCTAssertEqual(AccountDeletionReading.known(overview()).after(refusal(404)), .supportOnly)
    }

    func testAReadThatFailsSaysWhyAndKeepsWhatWasKnown() {
        XCTAssertEqual(AccountDeletionReading.loading.after(refusal(nil)),
                       .didNotLoad("Deleting an account needs a connection. Check your signal, then try again."))
        XCTAssertEqual(AccountDeletionReading.loading.after(refusal(500)), .didNotLoad("Plain words."))
        XCTAssertEqual(AccountDeletionReading.loading.after(refusal(200)), .didNotLoad("Plain words."), "An answer this version can't read")
        let known = AccountDeletionReading.known(overview())
        XCTAssertEqual(known.after(refusal(nil)), known)
        XCTAssertEqual(known.after(refusal(503)), known)
    }

    func testADeletionUnderWayIsNotForgottenByAFailedRead() {
        let underWay = AccountDeletionReading.known(overview(status: "processing"))
        for status in [nil, 403, 404, 429, 500] as [Int?] { XCTAssertEqual(underWay.after(refusal(status)), underWay) }
        XCTAssertEqual(underWay.after(refusal(401)), .didNotLoad("Plain words."), "The sign-in is over, so it stops asking")
    }

    // MARK: Asking again

    func testItAsksAgainOnlyWhileTheDeletionIsBeingCarriedOut() {
        for status in ["requested", "processing", "completed"] {
            XCTAssertTrue(AccountDeletionClock.asksAgain(.known(overview(status: status))), status)
            XCTAssertFalse(AccountDeletionClock.asksAgain(.known(overview(false, status: status))), "\(status), switched off")
        }
        for status in ["on_hold", "failed", "canceled"] { XCTAssertFalse(AccountDeletionClock.asksAgain(.known(overview(status: status))), status) }
        for reading in [AccountDeletionReading.loading, .supportOnly, .didNotLoad("x"), .known(overview()), .known(overview(false))] {
            XCTAssertFalse(AccountDeletionClock.asksAgain(reading))
        }
    }

    func testItNeverAsksFasterThanEveryFifteenSeconds() {
        let last = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(AccountDeletionClock.interval, 15)
        XCTAssertEqual(AccountDeletionClock.wait(since: nil, now: last), 0, "The first read waits for nothing")
        XCTAssertEqual(AccountDeletionClock.wait(since: last, now: last), 15)
        XCTAssertEqual(AccountDeletionClock.wait(since: last, now: last.addingTimeInterval(6)), 9)
        XCTAssertEqual(AccountDeletionClock.wait(since: last, now: last.addingTimeInterval(40)), 0)
        XCTAssertEqual(AccountDeletionClock.wait(since: last, now: last.addingTimeInterval(-9_000)), 15, "A clock set back")
    }

    // MARK: The password check

    func testAWrongPasswordAsksForItAgain() {
        let problem = AccountDeletionProblem.passwordCheck(refusal(409, code: "reauthentication_rejected", detail: "x"))
        XCTAssertEqual(problem.title, "That password isn\u{2019}t right")
        XCTAssertEqual(problem.words, "Check it and try again. Nothing was deleted.")
        XCTAssertEqual(problem.way, .password)
    }

    func testTooManyTriesSaysFifteenMinutes() {
        for problem in [AccountDeletionProblem.passwordCheck(refusal(429)), .answer(refusal(429))] {
            XCTAssertEqual(problem.words, "Too many tries. Wait 15 minutes, then try again.")
            XCTAssertEqual(problem.way, .password)
        }
    }

    func testAPasswordCheckWithoutAnAnswerClaimsNothing() {
        let lost = AccountDeletionProblem.passwordCheck(refusal(nil))
        XCTAssertEqual(lost.words, AccountDeletionWords.needsConnection)
        XCTAssertEqual(lost.way, .password)
        XCTAssertEqual(AccountDeletionProblem.passwordCheck(refusal(503)).title, "Your password was not checked")
    }

    func testAnyOtherConflictMeansItIsNotAvailable() {
        for code in ["reauthentication_unavailable", "account_lifecycle_policy_unavailable", nil] as [String?] {
            let problem = AccountDeletionProblem.passwordCheck(refusal(409, code: code))
            XCTAssertEqual(problem.way, .support, code ?? "no code")
            XCTAssertTrue(problem.words.contains("isn\u{2019}t available in the app"), problem.words)
            XCTAssertEqual(AccountDeletionProblem.answer(refusal(409, code: code)), problem)
        }
        XCTAssertEqual(AccountDeletionProblem.passwordCheck(refusal(404)).way, .support, "A server without the route")
        XCTAssertEqual(AccountDeletionProblem.passwordCheck(refusal(501)).way, .support)
    }

    // MARK: The request

    func testASpentPasswordCheckAsksForThePasswordAgain() {
        let verdict = AccountDeletionVerdict.settle(refusal(409, code: "reauthentication_required", detail: "x"), before: nil,
                                                    now: overview(), askedBefore: true)
        guard case .refused(let problem) = verdict else { return XCTFail("\(verdict)") }
        XCTAssertEqual(problem.words, "Too much time passed. Enter your password again.")
        XCTAssertEqual(problem.way, .password)
    }

    func testABadRequestShowsTheServersOwnSentence() {
        let detail = "You are the only owner of Wade Plumbing. Make someone else the owner first, then delete your account."
        let verdict = AccountDeletionVerdict.settle(refusal(400, detail: detail), before: nil, now: nil, askedBefore: false)
        XCTAssertEqual(verdict, .refused(.init(title: "Your account was not deleted", words: detail, way: .close)))
        XCTAssertEqual(refusal(400, detail: "validation failed: reauthenticationId: Invalid uuid").sentence, "Plain words.",
                       "Field-by-field text is for developers")
        XCTAssertEqual(refusal(400, detail: "  ").sentence, "Plain words.")
    }

    func testALostAnswerIsTakenWhenTheServerSaysSo() {
        for status in ["requested", "processing", "completed"] {
            XCTAssertEqual(AccountDeletionVerdict.settle(refusal(nil), before: nil, now: overview(status: status), askedBefore: false), .taken, status)
        }
        // Also after a refusal: an earlier try had been taken.
        XCTAssertEqual(AccountDeletionVerdict.settle(refusal(429), before: nil, now: overview(status: "requested"), askedBefore: true), .taken)
    }

    func testNeitherAnswerSaysNoAnswerYetAndNeverNotDeleted() {
        for status in [nil, 408, 500, 502, 504] as [Int?] {
            XCTAssertEqual(AccountDeletionVerdict.settle(refusal(status), before: nil, now: nil, askedBefore: false), .noAnswer)
            XCTAssertEqual(AccountDeletionVerdict.settle(refusal(status), before: nil, now: overview(), askedBefore: false), .noAnswer,
                           "The request may still be on its way")
        }
        let words = AccountDeletionProblem.noAnswer
        XCTAssertEqual(words.title, "No answer yet")
        XCTAssertFalse("\(words.title) \(words.words)".localizedCaseInsensitiveContains("not deleted"))
        XCTAssertFalse("\(words.title) \(words.words)".localizedCaseInsensitiveContains("nothing was deleted"))
        XCTAssertEqual(words.way, .tryAgain)
    }

    /// Without signal nothing left the phone, so nothing may have arrived either.
    func testARequestThatNeverLeftThePhoneSaysItNeedsAConnection() {
        var unsent = refusal(nil)
        unsent.neverSent = true
        XCTAssertFalse(unsent.leavesItOpen)
        let verdict = AccountDeletionVerdict.settle(unsent, before: nil, now: nil, askedBefore: false)
        guard case .refused(let problem) = verdict else { return XCTFail("\(verdict)") }
        XCTAssertEqual(problem.title, "No connection")
        XCTAssertEqual(problem.words, "Deleting an account needs a connection. Check your signal, then try again.")
        XCTAssertEqual(problem.way, .tryAgain, "The same check still counts")
        XCTAssertEqual(AccountDeletionVerdict.settle(unsent, before: nil, now: nil, askedBefore: true), .noAnswer, "An earlier try may have arrived")
        XCTAssertEqual(AccountDeletionVerdict.settle(unsent, before: nil, now: overview(status: "requested"), askedBefore: true), .taken)
        XCTAssertEqual(AccountDeletionProblem.passwordCheck(unsent).way, .password)
    }

    func testARequestThePageDidNotKnowIsTheOneThatWasAskedFor() {
        let old = overview(status: "failed", requestedAt: "2026-12-26T09:00:00.000Z")
        XCTAssertFalse(AccountDeletionVerdict.arrived(before: nil, now: nil))
        XCTAssertFalse(AccountDeletionVerdict.arrived(before: nil, now: overview()))
        XCTAssertFalse(AccountDeletionVerdict.arrived(before: old.request, now: old))
        XCTAssertTrue(AccountDeletionVerdict.arrived(before: old.request, now: overview(status: "failed")))
        XCTAssertTrue(AccountDeletionVerdict.arrived(before: nil, now: overview(status: "requested")))
    }

    /// The first try may have been taken; a refusal that never looked for it proves nothing.
    func testAfterALostAnswerOnlyAnAnswerThatLookedCountsAsNo() {
        XCTAssertEqual(AccountDeletionVerdict.settle(refusal(429), before: nil, now: nil, askedBefore: true), .noAnswer)
        XCTAssertEqual(AccountDeletionVerdict.settle(refusal(403), before: nil, now: nil, askedBefore: true), .noAnswer)
        guard case .refused = AccountDeletionVerdict.settle(refusal(429), before: nil, now: overview(), askedBefore: true) else {
            return XCTFail("The overview shows no request, so there is none")
        }
        guard case .refused = AccountDeletionVerdict.settle(refusal(400, detail: "In the way."), before: nil, now: nil, askedBefore: true) else {
            return XCTFail("The server looks for an earlier request before it says what is in the way")
        }
    }

    func testANewerRequestIsShownByThePage() {
        let old = overview(status: "failed", requestedAt: "2026-12-26T09:00:00.000Z")
        let new = overview(status: "failed", requestedAt: "2026-12-26T10:00:00.000Z")
        XCTAssertEqual(AccountDeletionVerdict.settle(refusal(nil), before: old.request, now: new, askedBefore: false), .seePage)
        XCTAssertEqual(AccountDeletionVerdict.settle(refusal(nil), before: old.request, now: old, askedBefore: false), .noAnswer)
        XCTAssertEqual(AccountDeletionVerdict.settle(refusal(409), before: nil, now: overview(status: "on_hold"), askedBefore: false), .seePage)
    }

    func testATakenRequestKeepsItsOwnStatus() {
        XCTAssertEqual(AccountDeletionStanding(overview().taken(status: "requested")), .underWay)
        XCTAssertEqual(AccountDeletionStanding(overview().taken(status: nil)), .underWay)
        XCTAssertEqual(AccountDeletionStanding(overview().taken(status: "on_hold")), .waiting, "Asking twice returns the request that is there")
    }

    // MARK: Words

    func testTheLastQuestionSaysWhatIsLost() {
        let always = ["What you keep only on this phone, like receipts and your saved signature, is deleted too.",
                      "You are signed out on every device.", "This cannot be undone."]
        XCTAssertEqual(AccountDeletionWords.lastQuestion(waitingVisits: 0, unsentChanges: 0, unsentFiles: 0), always)
        XCTAssertEqual(AccountDeletionWords.lastQuestion(waitingVisits: 1, unsentChanges: 1, unsentFiles: 1),
                       ["The visit you have not started goes back to the office.", "1 change on this phone is not sent yet and will be lost.",
                        "1 photo or file on this phone is not sent yet and will be lost."] + always)
        XCTAssertEqual(AccountDeletionWords.lastQuestion(waitingVisits: 3, unsentChanges: 2, unsentFiles: 4),
                       ["The 3 visits you have not started go back to the office.", "2 changes on this phone are not sent yet and will be lost.",
                        "4 photos and files on this phone are not sent yet and will be lost."] + always)
    }

    func testTheSupportWordsNameTheAddressForAPhoneWithoutMail() {
        XCTAssertTrue(AccountDeletionWords.support(address: "hello@thorbis.com").contains("hello@thorbis.com"))
        XCTAssertEqual(AccountDeletionWords.done, "Your account is deleted. You are signed out.")
    }

    // MARK: The note this phone keeps

    private let asked = Date(timeIntervalSince1970: 10_000)
    private func watch(_ stage: AccountDeletionWatch.Stage, _ person: String = "a") -> AccountDeletionWatch {
        AccountDeletionWatch(userID: person, companyIDs: ["b"], since: asked, stage: stage)
    }

    func testASignInThatEndsSoonAfterWasTheDeletion() {
        for stage in [AccountDeletionWatch.Stage.sent, .taken, .handedOver] {
            XCTAssertTrue(watch(stage).explainsSignOut(at: asked), "\(stage)")
            XCTAssertTrue(watch(stage).explainsSignOut(at: asked.addingTimeInterval(4 * 86_400)), "\(stage)")
            XCTAssertFalse(watch(stage).explainsSignOut(at: asked.addingTimeInterval(6 * 86_400)), "\(stage): it may have run out by itself")
            XCTAssertFalse(watch(stage).explainsSignOut(at: asked.addingTimeInterval(-60)), "\(stage)")
        }
        XCTAssertFalse(watch(.needsOwner).explainsSignOut(at: asked.addingTimeInterval(60)), "Nothing deletes it until there is another owner")
    }

    func testAWaitThatNobodyAnswersEnds() {
        for stage in [AccountDeletionWatch.Stage.sent, .taken, .handedOver] {
            XCTAssertFalse(watch(stage).isOver(at: asked.addingTimeInterval(59 * 60)), "\(stage)")
            XCTAssertTrue(watch(stage).isOver(at: asked.addingTimeInterval(61 * 60)), "\(stage)")
        }
        XCTAssertFalse(watch(.needsOwner).isOver(at: asked.addingTimeInterval(23 * 3_600)), "It can be handed over for a day")
        XCTAssertTrue(watch(.needsOwner).isOver(at: asked.addingTimeInterval(26 * 3_600)))
        XCTAssertFalse(watch(.handedOver).isLate(at: asked.addingTimeInterval(59 * 60)))
        XCTAssertTrue(watch(.handedOver).isLate(at: asked.addingTimeInterval(61 * 60)))
        XCTAssertFalse(watch(.taken).isLate(at: asked.addingTimeInterval(61 * 60)))
    }

    private func emptyDefaults() throws -> UserDefaults {
        let suite = "thorbis.account-deletion.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testTheNoteSurvivesARelaunch() throws {
        let defaults = try emptyDefaults()
        XCTAssertNil(AccountDeletionWatch.load(defaults))
        watch(.sent).save(defaults)
        XCTAssertEqual(AccountDeletionWatch.load(defaults), watch(.sent))
        AccountDeletionWatch.clear(defaults)
        XCTAssertNil(AccountDeletionWatch.load(defaults))
    }

    /// Whoever signed out before anybody heard how it went has a month to come back to their own books.
    func testBooksSetAsideWaitAMonthForTheirPerson() throws {
        let defaults = try emptyDefaults()
        watch(.taken).setAside(defaults)
        watch(.taken).setAside(defaults)
        watch(.taken, "c").setAside(defaults)
        watch(.needsOwner, "d").setAside(defaults)
        XCTAssertEqual(AccountDeletionWatch.takeForgotten(defaults, at: asked.addingTimeInterval(29 * 86_400)), [])
        XCTAssertEqual(AccountDeletionWatch.takeBack("c", defaults), watch(.taken, "c"))
        XCTAssertNil(AccountDeletionWatch.takeBack("c", defaults))
        XCTAssertEqual(AccountDeletionWatch.takeForgotten(defaults, at: asked.addingTimeInterval(30 * 86_400)), [watch(.taken)],
                       "Once each, and never an account that was last heard of as not deleted")
        XCTAssertEqual(AccountDeletionWatch.takeForgotten(defaults, at: asked.addingTimeInterval(31 * 86_400)), [])
        XCTAssertNil(defaults.data(forKey: AccountDeletionWatch.setAsideKey))
    }
}
