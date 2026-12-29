import XCTest
@testable import Thorbis

/// One saved change the server keeps failing on must never stop the rest of the work on the phone.
final class OutboxRetryRuleTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testWhatEachFailureMeansForTheRestOfTheQueue() {
        for status in [500, 502, 503, 504, 599] {
            XCTAssertEqual(OutboxSendFailure.of(status: status, lostConnection: false), .holdsTheJob, "\(status)")
        }
        for status in [400, 403, 404, 409, 413, 422] {
            XCTAssertEqual(OutboxSendFailure.of(status: status, lostConnection: false), .refused, "\(status)")
        }
        for status in [401, 408, 429] {
            XCTAssertEqual(OutboxSendFailure.of(status: status, lostConnection: false), .stopsEverything, "\(status)")
        }
        XCTAssertEqual(OutboxSendFailure.of(status: nil, lostConnection: true), .stopsEverything, "No signal: nothing else would go either")
        XCTAssertEqual(OutboxSendFailure.of(status: 200, lostConnection: false), .holdsTheJob, "An answer this app can't read is about that change")
        XCTAssertEqual(OutboxSendFailure.of(status: nil, lostConnection: true, pictureStorage: true), .holdsTheJob,
                       "Picture storage is another server; ours had just answered")
        XCTAssertEqual(OutboxSendFailure.of(status: 403, lostConnection: false, pictureStorage: true), .holdsTheJob,
                       "Storage turning down an upload address is not our server refusing the signature")
        for category in ["internal", "dependency", "capacity", "rate_limited", "timeout", "unauthenticated"] {
            XCTAssertFalse(OutboxSendFailure.isRefusal(category: category), category)
        }
        for category in ["conflict", "authorization", "validation", "not_found", "feature_unavailable", "something_new", nil] {
            XCTAssertTrue(OutboxSendFailure.isRefusal(category: category), category ?? "none")
        }
    }

    func testTheWaitDoublesFromAMinuteToFifteen() {
        XCTAssertEqual((1...7).map(OutboxRetry.wait(afterFailures:)), [60, 120, 240, 480, 900, 900, 900])
        XCTAssertEqual(OutboxRetry.wait(afterFailures: 10_000), 900, "A long outage never overflows the wait")
        var retry = OutboxRetry(at: start)
        XCTAssertFalse(retry.isDue(at: start.addingTimeInterval(59)))
        XCTAssertTrue(retry.isDue(at: start.addingTimeInterval(60)))
        XCTAssertTrue(retry.isDue(at: start.addingTimeInterval(-3600)), "A clock set back never strands the change")
        retry.failedAgain(at: start.addingTimeInterval(60))
        XCTAssertFalse(retry.isDue(at: start.addingTimeInterval(179)))
        XCTAssertTrue(retry.isDue(at: start.addingTimeInterval(180)))
    }

    func testThePersonIsToldAfterThreeTriesOverHalfAnHour() {
        var retry = OutboxRetry(at: start)
        XCTAssertFalse(retry.isLong)
        retry.failedAgain(at: start.addingTimeInterval(40 * 60))
        XCTAssertFalse(retry.isLong, "Two tries are not enough, however far apart")
        var quick = OutboxRetry(at: start)
        for minute in 1...5 { quick.failedAgain(at: start.addingTimeInterval(Double(minute) * 60)) }
        XCTAssertFalse(quick.isLong, "Many tries within minutes are one short outage")
        retry.failedAgain(at: start.addingTimeInterval(50 * 60))
        XCTAssertTrue(retry.isLong)
        XCTAssertTrue(retry.reason.contains("tried 3 times"))
    }

    func testAClockSetBackStillTellsThePersonHalfAnHourLater() {
        var retry = OutboxRetry(at: start.addingTimeInterval(86_400))
        for minute in [0.0, 1, 3, 7, 15, 30] { retry.failedAgain(at: start.addingTimeInterval(minute * 60)) }
        XCTAssertTrue(retry.isLong, "The first failure was stamped a day ahead; the wait counts from the clock as it is now")
    }

    func testTheOpenAppSleepsUntilTheNextTryAndNeverForADay() {
        XCTAssertEqual(OutboxRetry.sleep(until: start.addingTimeInterval(240), from: start), 241)
        XCTAssertEqual(OutboxRetry.sleep(until: start.addingTimeInterval(-60), from: start), 5, "Overdue goes almost at once, never in a tight loop")
        XCTAssertEqual(OutboxRetry.sleep(until: start.addingTimeInterval(OutboxPhotoHold.askAfter), from: start), OutboxPhotoHold.askAfter + 1)
        XCTAssertEqual(OutboxRetry.sleep(until: start.addingTimeInterval(86_400), from: start), 30 * 60 + 1, "The clock was set back a day")
    }

    func testDiscardingWorkTheServerMayHaveSaysSo() {
        XCTAssertTrue(OutboxRetry.discardWarning.contains("Thorbis may already have it"))
    }

    func testAFinishedJobAsksAboutItsPhotosAfterHalfAnHourThenEveryFifteenMinutes() {
        var hold = OutboxPhotoHold(at: start)
        XCTAssertFalse(hold.shouldAsk(at: start.addingTimeInterval(29 * 60), personAsked: false))
        XCTAssertFalse(hold.shouldAsk(at: start.addingTimeInterval(29 * 60), personAsked: true), "The photos may simply be next in line")
        XCTAssertTrue(hold.shouldAsk(at: start.addingTimeInterval(30 * 60), personAsked: false))
        hold.noteAnswer(needsPhotos: true, at: start.addingTimeInterval(30 * 60))
        XCTAssertFalse(hold.shouldAsk(at: start.addingTimeInterval(44 * 60), personAsked: false))
        XCTAssertTrue(hold.shouldAsk(at: start.addingTimeInterval(44 * 60), personAsked: true), "Send now asks again at once")
        XCTAssertTrue(hold.shouldAsk(at: start.addingTimeInterval(45 * 60), personAsked: false))
        hold.noteNoAnswer(at: start.addingTimeInterval(45 * 60))
        XCTAssertTrue(hold.needsPhotos, "No answer keeps the last one")
    }
}

@MainActor
final class OutboxRetryTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let jobA = "019f0000-0000-7000-8000-0000000000a1"
    private let jobB = "019f0000-0000-7000-8000-0000000000b1"
    private let jobC = "019f0000-0000-7000-8000-0000000000c1"
    private let invoice = "019f0000-0000-7000-8000-0000000000e1"
    private let down = URLProtocolFixture.Reply(502, #"{"title":"dependency","status":502,"detail":"durable media storage is not configured"}"#)
    private var directory: URL!
    private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private let clock = Clock()

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-retry-\(UUID().uuidString)")
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func outbox() -> FieldOutbox {
        let clock = clock
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!, clock: { clock.now })
        box.bind(actorID: actor, organizationID: org)
        return box
    }
    private func api(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }
    private var paths: [String?] { URLProtocolFixture.recorded.map { $0.url?.path } }
    private func pass(minutes: Double) { clock.now += minutes * 60 }

    private func job(_ id: String, status: String) -> String {
        #"{"id":"\#(id)","organizationId":"\#(org)","customerId":"\#(jobB)","title":"T","status":"\#(status)","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}"#
    }
    private func note(_ jobID: String, _ body: String) -> String {
        #"{"id":"\#(UUID().uuidString.lowercased())","organizationId":"\#(org)","jobId":"\#(jobID)","authorUserId":"\#(actor)","body":"\#(body)","createdAt":"\#(ISO8601DateFormatter().string(from: Date()))"}"#
    }
    private func cash(_ jobID: String, key: String) -> OutboxEntry.PaymentPayload {
        .init(invoiceId: invoice, jobId: jobID, amountCents: 48000, method: "cash", idempotencyKey: key)
    }
    private func payment(_ key: String) -> String {
        #"{"id":"019f0000-0000-7000-8000-0000000000f1","organizationId":"\#(org)","invoiceId":"\#(invoice)","amount":{"amount":48000,"currency":"USD"},"method":"cash","status":"recorded","collectionEvidence":{"purpose":"physical_service","source":{"kind":"job","id":"\#(jobB)"}},"idempotencyKey":"\#(key)","recordedAt":"2026-10-28T12:00:00Z","createdAt":"2026-10-28T12:00:00Z","updatedAt":"2026-10-28T12:00:00Z"}"#
    }
    private func closeout(photos: Int, required: Int) -> String {
        let outcome = required == 0 ? "not_required" : (photos >= required ? "satisfied" : "blocked")
        let row = #"{"requirement":"photos","kind":"photos","outcome":"\#(outcome)","detail":"company policy requires \#(required) photo(s); the job has \#(photos)"}"#
        return #"{"policy":{"organizationId":"\#(org)","requireNotes":false,"requiredPhotoCount":\#(required),"requiredChecks":[],"updatedAt":"2026-01-01T00:00:00Z"},"facts":{"noteCount":0,"photoCount":\#(photos),"acknowledgedCheckKeys":[],"authorizationTarget":{"id":"\#(jobA)","organizationId":"\#(org)","customerId":"c1"}},"acknowledged":[],"requirements":[\#(row)],"unmet":[\#(outcome == "blocked" ? row : "")],"completable":\#(outcome != "blocked")}"#
    }
    private func photo(_ jobID: String) -> PendingMedia {
        .init(id: UUID().uuidString.lowercased(), jobID: jobID, filename: "after.jpg", tags: ["After"], capturedAt: Date(), kind: "photo", mime: "image/jpeg")
    }

    /// The reported case: picture storage is down, so a signature on one job can't be sent.
    func testASignatureThatCannotUploadLeavesOtherJobsAndCashToSend() async throws {
        let box = outbox()
        let signature = try XCTUnwrap(box.enqueueSignature(Data([0x89, 0x50, 0x4e, 0x47]), payload: .init(
            jobId: jobA, invoiceId: invoice, expectedLinesRevision: 3, signerName: "Danielle Marlowe",
            signedAt: "2026-10-28T12:00:00Z", clientAssetId: UUID().uuidString.lowercased()), policyVersion: 1))
        let laterA = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Signed at the door")), policyVersion: 1))
        box.enqueue(.progress(.init(jobId: jobC, to: "en_route")), policyVersion: 1)
        box.enqueue(.payment(cash(jobB, key: "cash-1")), policyVersion: 1)

        await box.drain(api: api([down, .init(200, job(jobC, status: "en_route")), .init(201, payment("cash-1"))]), useCommandEndpoint: false)

        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/media", "/v1/jobs/\(jobC)/progress", "/v1/invoices/\(invoice)/payments"])
        XCTAssertEqual(box.entries.map(\.id), [signature.id, laterA.id], "The job's own later note waits behind the signature, in order")
        XCTAssertTrue(box.entries.allSatisfy { $0.state == .pending }, "Nothing is refused")
        XCTAssertEqual(box.lastSyncSent, 2)
        XCTAssertNotNil(box.signatureData(try XCTUnwrap(box.waitingSignature(invoiceID: invoice)).clientAssetId), "The ink stays on the phone")
    }

    func testALostConnectionStillStopsEverything() async throws {
        let box = outbox()
        box.enqueue(.progress(.init(jobId: jobA, to: "en_route")), policyVersion: 1)
        box.enqueue(.payment(cash(jobB, key: "cash-1")), policyVersion: 1)

        await box.drain(api: api([URLProtocolFixture.offline, .init(201, payment("cash-1"))]), useCommandEndpoint: false)

        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        XCTAssertEqual(box.pending.count, 2)
        XCTAssertNil(box.entries.first?.retry, "No signal is not a failure of the change")
        XCTAssertNil(box.nextRetry)
    }

    func testAHeldChangeIsTriedAgainAfterItsWaitWithTheSameKeyThenTheJobsLaterWork() async throws {
        let box = outbox()
        box.enqueue(.payment(cash(jobA, key: "cash-1")), policyVersion: 1)
        box.enqueue(.progress(.init(jobId: jobA, to: "in_progress")), policyVersion: 1)
        await box.drain(api: api([.init(500, #"{"title":"internal","status":500}"#)]), useCommandEndpoint: false)
        let first = try XCTUnwrap(URLProtocolFixture.recorded.first?.body)
        XCTAssertEqual(box.nextRetry, clock.now + 60)

        pass(minutes: 0.5)
        await box.drain(api: api([]), useCommandEndpoint: false)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty, "Not asked again before its wait is over, and the later step does not jump ahead")

        pass(minutes: 0.5)
        await box.drain(api: api([.init(201, payment("cash-1")), .init(200, job(jobA, status: "in_progress"))]), useCommandEndpoint: false)
        XCTAssertEqual(paths, ["/v1/invoices/\(invoice)/payments", "/v1/jobs/\(jobA)/progress"])
        let bodies = try [first, XCTUnwrap(URLProtocolFixture.recorded.first?.body)].map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])["idempotencyKey"] as? String }
        XCTAssertEqual(bodies, ["cash-1", "cash-1"], "The same key, so the money is recorded once")
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testSendNowSkipsTheWaitAndTheHoldSurvivesARelaunch() async throws {
        let box = outbox()
        box.enqueue(.payment(cash(jobA, key: "cash-1")), policyVersion: 1)
        await box.drain(api: api([down]), useCommandEndpoint: false)

        let relaunched = outbox()
        XCTAssertEqual(relaunched.entries.first?.retry?.failures, 1)
        await relaunched.drain(api: api([]), useCommandEndpoint: false)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
        await relaunched.drain(api: api([.init(201, payment("cash-1"))]), useCommandEndpoint: false, retryNow: true)
        XCTAssertTrue(relaunched.entries.isEmpty)
    }

    func testAChangeThatKeepsFailingIsShownWithAReasonAndKeepsTrying() async throws {
        let box = outbox()
        let step = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "en_route")), policyVersion: 1))
        for wait in [0.0, 1, 2, 4, 8] {
            pass(minutes: wait)
            await box.drain(api: api([down]), useCommandEndpoint: false)
            XCTAssertNil(box.entries.first?.stuckReason, "Fifteen minutes is still a short outage")
        }
        pass(minutes: 15)
        await box.drain(api: api([down]), useCommandEndpoint: false)
        let stuck = try XCTUnwrap(box.entries.first)
        XCTAssertEqual(stuck.id, step.id)
        XCTAssertEqual(stuck.state, .pending, "It is still waiting to send, not refused")
        XCTAssertTrue(try XCTUnwrap(stuck.stuckReason).contains("tried 6 times"))

        // The person may ask again; it goes at the next sync without its wait.
        box.retry(stuck)
        XCTAssertNil(box.entries.first?.stuckReason)
        await box.drain(api: api([.init(200, job(jobA, status: "en_route"))]), useCommandEndpoint: false)
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testDiscardingAStuckPaymentNeverCountsItAsRecorded() async throws {
        let box = outbox()
        let entry = try XCTUnwrap(box.enqueue(.payment(cash(jobA, key: "cash-1")), policyVersion: 1))
        box.enqueue(.progress(.init(jobId: jobA, to: "en_route")), policyVersion: 1)
        await box.drain(api: api([down]), useCommandEndpoint: false)
        box.dismiss(entry)
        XCTAssertTrue(box.recordedPayments.isEmpty, "The money was never recorded")
        XCTAssertEqual(box.pending.map(\.expectedStatus), ["en_route"], "The job's later work can go")
    }

    // MARK: - The command endpoint

    private func outcomes(_ ids: [String]) -> String {
        #"{"outcomes":["# + ids.map { #"{"commandId":"\#($0)","status":"applied","result":{}}"# }.joined(separator: ",") + "]}"
    }
    private func sentCommandIDs() throws -> [[String]] {
        try URLProtocolFixture.recorded.filter { $0.url?.path == "/v1/commands" }.map { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: Any])
            return try XCTUnwrap(body["commands"] as? [[String: Any]]).compactMap { $0["commandId"] as? String }
        }
    }

    func testAFailedBatchIsSentOneAtATimeSoOnlyTheBadJobWaits() async throws {
        let box = outbox()
        let good = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "First")), policyVersion: 1)).id
        let bad = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Second")), policyVersion: 1)).id
        let behind = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Third")), policyVersion: 1)).id
        let other = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobC, body: "Fourth")), policyVersion: 1)).id
        let failed = URLProtocolFixture.Reply(500, #"{"title":"internal","status":500}"#)

        await box.drain(api: api([failed, .init(200, outcomes([good])), failed, .init(200, outcomes([other]))]), useCommandEndpoint: true)

        XCTAssertEqual(try sentCommandIDs(), [[good, bad, behind, other], [good], [bad], [other]], "The same ids, so nothing the server applied is applied twice")
        XCTAssertEqual(box.entries.map(\.id), [bad, behind])
        XCTAssertEqual(box.entries.map { $0.retry?.failures }, [1, nil])

        // Next time the one that failed goes alone, so it can't take the others' batch down again.
        pass(minutes: 1)
        await box.drain(api: api([.init(200, outcomes([bad])), .init(200, outcomes([behind]))]), useCommandEndpoint: true)
        XCTAssertEqual(try sentCommandIDs(), [[bad], [behind]])
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testAChangeTheServerDidNotAnswerForHoldsOnlyItsJob() async throws {
        let box = outbox()
        let silent = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "First")), policyVersion: 1)).id
        let answered = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Second")), policyVersion: 1)).id
        box.enqueue(.payment(cash(jobC, key: "cash-1")), policyVersion: 1)

        await box.drain(api: api([.init(200, outcomes([answered])), .init(201, payment("cash-1"))]), useCommandEndpoint: true)

        XCTAssertEqual(box.entries.map(\.id), [silent])
        XCTAssertEqual(box.lastSyncSent, 2)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2, "It is not asked again in the same sync")
    }

    private func refusal(_ id: String, _ category: String, _ detail: String) -> String {
        #"{"commandId":"\#(id)","status":"rejected","category":"\#(category)","detail":"\#(detail)"}"#
    }

    /// `/v1/commands` answers 200 also when it failed on one change ("internal"): nothing was applied
    /// and the same id may be sent again. What the server then refused of that job was refused for
    /// want of the first change.
    func testAChangeTheServerFailedOnInsideABatchWaitsInsteadOfBeingRefused() async throws {
        let box = outbox()
        let failed = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "en_route")), policyVersion: 1)).id
        let arrived = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "arrived")), policyVersion: 1)).id
        let other = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Second")), policyVersion: 1)).id
        let answer = #"{"outcomes":[\#(refusal(failed, "internal", "the command could not be applied")),\#(refusal(arrived, "conflict", "cannot move job from scheduled to arrived")),{"commandId":"\#(other)","status":"applied","result":{}}]}"#

        await box.drain(api: api([.init(200, answer)]), useCommandEndpoint: true)

        XCTAssertEqual(box.entries.map(\.id), [failed, arrived])
        XCTAssertTrue(box.entries.allSatisfy { $0.state == .pending }, "Neither is refused")
        XCTAssertEqual(box.entries.map { $0.retry?.failures }, [1, nil])
        XCTAssertEqual(box.lastSyncSent, 1)
        XCTAssertEqual(paths, ["/v1/commands"], "The job's later step is not looked up or sent on its own")

        pass(minutes: 1)
        await box.drain(api: api([.init(200, outcomes([failed])), .init(200, outcomes([arrived]))]), useCommandEndpoint: true)
        XCTAssertEqual(try sentCommandIDs(), [[failed], [arrived]], "The same ids, in order")
        XCTAssertTrue(box.entries.isEmpty)
    }

    // MARK: - Killed, signed out or switched while a change is on its way

    func testWorkTheServerHasButTheAppNeverHeardAboutIsSentAgainUnderTheSameIDs() async throws {
        let box = outbox()
        let step = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "en_route")), policyVersion: 1)).id
        box.enqueue(.payment(cash(jobB, key: "cash-1")), policyVersion: 1)
        await box.drain(api: api([URLProtocolFixture.timedOut]), useCommandEndpoint: true)
        // The app is killed here, before anything is removed from the queue.
        let relaunched = outbox()
        let duplicate = #"{"outcomes":[{"commandId":"\#(step)","status":"duplicate","result":{}}]}"#
        await relaunched.drain(api: api([.init(200, duplicate), .init(201, payment("cash-1"))]), useCommandEndpoint: true)
        XCTAssertEqual(try sentCommandIDs(), [[step]])
        XCTAssertTrue(relaunched.entries.isEmpty)
        XCTAssertTrue(outbox().entries.isEmpty, "Nothing is left on disk to send a third time")
    }

    func testSigningOutWhileAChangeIsOnItsWayLeavesNothingBehind() async throws {
        let box = outbox()
        box.enqueue(.payment(cash(jobA, key: "cash-1")), policyVersion: 1)
        let gate = URLProtocolFixture.Gate()
        let client = api([.init(500, #"{"title":"internal","status":500}"#, gate: gate)])
        let sync = Task { await box.drain(api: client, useCommandEndpoint: false) }
        while URLProtocolFixture.recorded.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        box.clearAll()
        gate.release()
        await sync.value
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertFalse(box.syncing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Outbox").path), "The late answer writes nothing")
    }

    func testAnAnswerForAnotherWorkspaceNeverTouchesTheOneShowing() async throws {
        let box = outbox()
        box.enqueue(.payment(cash(jobA, key: "cash-1")), policyVersion: 1)
        let gate = URLProtocolFixture.Gate()
        let client = api([.init(500, #"{"title":"internal","status":500}"#, gate: gate)])
        let sync = Task { await box.drain(api: client, useCommandEndpoint: false) }
        while URLProtocolFixture.recorded.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        box.bind(actorID: actor, organizationID: jobC)
        let here = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Other company")), policyVersion: 1))
        gate.release()
        await sync.value
        XCTAssertEqual(box.entries, [here])
        box.bind(actorID: actor, organizationID: org)
        XCTAssertEqual(box.entries.count, 1, "The payment is still saved in its own workspace")
        XCTAssertEqual(box.entries.first?.state, .pending)
    }

    func testCashDiscardedWhileItWasBeingRecordedStillCountsOnItsInvoice() async throws {
        let box = outbox()
        let entry = try XCTUnwrap(box.enqueue(.payment(cash(jobA, key: "cash-1")), policyVersion: 1))
        let gate = URLProtocolFixture.Gate()
        let client = api([.init(201, payment("cash-1"), gate: gate)])
        let sync = Task { await box.drain(api: client, useCommandEndpoint: false) }
        while URLProtocolFixture.recorded.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        box.dismiss(entry)
        gate.release()
        await sync.value
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(box.recordedPayments.map(\.idempotencyKey), ["cash-1"], "The office has this money, so it can't look collectable again")
    }

    // MARK: - A finished job whose photos can't upload

    func testAFinishedJobWaitsForItsPhotosAndSendsAsSoonAsTheyAreGone() async throws {
        let box = outbox()
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)
        box.enqueue(.payment(cash(jobB, key: "cash-1")), policyVersion: 1)
        box.notePendingMedia([photo(jobA)])
        await box.drain(api: api([.init(201, payment("cash-1"))]), useCommandEndpoint: false)
        XCTAssertEqual(paths, ["/v1/invoices/\(invoice)/payments"], "Other work goes on; the closeout is not asked yet")

        pass(minutes: 1)
        box.notePendingMedia([])
        await box.drain(api: api([.init(200, job(jobA, status: "completed"))]), useCommandEndpoint: false)
        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/complete"], "No wait once the photos are up")
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testAFinishedJobThatNeedsNoMorePhotosClosesAndKeepsThemOnThePhone() async throws {
        let box = outbox()
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)
        box.notePendingMedia([photo(jobA)])
        await box.drain(api: api([]), useCommandEndpoint: false)
        XCTAssertEqual(box.nextRetry, clock.now + 30 * 60)

        pass(minutes: 30)
        await box.drain(api: api([.init(200, closeout(photos: 2, required: 2)), .init(200, job(jobA, status: "completed"))]), useCommandEndpoint: false)

        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/closeout", "/v1/jobs/\(jobA)/complete"])
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(box.waitingPhotos, 1, "The photo keeps waiting to upload")
    }

    func testAFinishedJobThatNeedsAPhotoStaysOpenAndSaysWhy() async throws {
        let box = outbox()
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)
        box.notePendingMedia([photo(jobA)])
        await box.drain(api: api([]), useCommandEndpoint: false)
        pass(minutes: 30)
        await box.drain(api: api([.init(200, closeout(photos: 0, required: 1))]), useCommandEndpoint: false)

        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/closeout"], "The completion is never sent")
        XCTAssertEqual(box.entries.first?.state, .pending)
        XCTAssertEqual(box.entries.first?.stuckReason, OutboxPhotoHold.reason)
        XCTAssertEqual(box.nextRetry, clock.now + 15 * 60)
    }

    func testNoLiveCloseoutAnswerKeepsTheFinishedJobWaiting() async throws {
        let box = outbox()
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)
        box.notePendingMedia([photo(jobA)])
        await box.drain(api: api([]), useCommandEndpoint: false)
        pass(minutes: 30)
        await box.drain(api: api([down]), useCommandEndpoint: false)
        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/closeout"])
        XCTAssertEqual(box.pending.count, 1)
        XCTAssertNil(box.entries.first?.stuckReason, "Nobody said the photos are needed")
    }

    func testAFinishedJobTheServerFailsOnAfterItsPhotosAreUpSaysThatAndNotThePhotos() async throws {
        let box = outbox()
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)
        box.notePendingMedia([photo(jobA)])
        await box.drain(api: api([]), useCommandEndpoint: false)
        pass(minutes: 30)
        await box.drain(api: api([.init(200, closeout(photos: 0, required: 1))]), useCommandEndpoint: false)
        XCTAssertEqual(box.entries.first?.stuckReason, OutboxPhotoHold.reason)

        box.notePendingMedia([])
        await box.drain(api: api([down]), useCommandEndpoint: false)
        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/complete"])
        XCTAssertNil(box.entries.first?.stuckReason, "The photos are up; the server failed once")
        XCTAssertEqual(box.nextRetry, clock.now + 60)
    }

    func testAFinishedJobThatMayGoWithoutItsPhotosIsTriedAgainAfterItsOwnShortWait() async throws {
        let box = outbox()
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)
        box.notePendingMedia([photo(jobA)])
        await box.drain(api: api([]), useCommandEndpoint: false)
        pass(minutes: 30)
        await box.drain(api: api([.init(200, closeout(photos: 2, required: 2)), down]), useCommandEndpoint: false)
        XCTAssertEqual(box.nextRetry, clock.now + 60)

        pass(minutes: 1)
        await box.drain(api: api([.init(200, closeout(photos: 2, required: 2)), .init(200, job(jobA, status: "completed"))]), useCommandEndpoint: false)
        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/closeout", "/v1/jobs/\(jobA)/complete"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testAFinishedJobThatIsGoneIsRefusedInsteadOfWaitingForeverForItsPhotos() async throws {
        let box = outbox()
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)
        box.notePendingMedia([photo(jobA)])
        await box.drain(api: api([]), useCommandEndpoint: false)
        pass(minutes: 30)
        let gone = URLProtocolFixture.Reply(404, #"{"title":"not found","status":404,"detail":"job not found: \#(jobA)","category":"not_found"}"#)
        await box.drain(api: api([gone, gone]), useCommandEndpoint: false)
        XCTAssertEqual(paths, ["/v1/jobs/\(jobA)/closeout", "/v1/jobs/\(jobA)/complete"])
        XCTAssertEqual(box.entries.first?.state, .rejected(ServerWords.missing))
    }

    func testWorkSavedByAnOlderVersionStillOpens() throws {
        let entry = OutboxEntry(id: "e", deviceId: "d", actorId: actor, organizationId: org, policyVersion: 1,
                                createdAt: clock.now, action: .note(.init(jobId: jobA, body: "Gate code 4417")))
        let data = try JSONEncoder().encode([entry])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("retry"), "Nothing new is written until a change fails")
        XCTAssertEqual(try JSONDecoder().decode([OutboxEntry].self, from: data), [entry])
    }
}
