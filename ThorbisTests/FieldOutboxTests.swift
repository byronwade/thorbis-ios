import XCTest
@testable import Thorbis

@MainActor
final class FieldOutboxTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let jobA = "019f0000-0000-7000-8000-0000000000a1"
    private let jobB = "019f0000-0000-7000-8000-0000000000b1"
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func outbox() -> FieldOutbox {
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        box.bind(actorID: actor, organizationID: org)
        return box
    }

    private func api(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    func testCloseoutRequiresADurableNoteAndRetriesTheOriginalAttempt() throws {
        let box = outbox()
        let action = OutboxEntry.Action.note(.init(jobId: jobA, body: "Fan replaced"))
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        // A file where the queue directory belongs prevents the atomic write.
        let unavailable = directory.appendingPathComponent("not-a-directory")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: unavailable)
        let blocked = FieldOutbox(directory: unavailable, defaults: UserDefaults(suiteName: "outbox.failed.\(UUID())")!)
        blocked.bind(actorID: actor, organizationID: org)
        XCTAssertNil(blocked.enqueue(action, policyVersion: 1, requirePersistence: true))
        XCTAssertNil(blocked.enqueue(action, policyVersion: 1, attemptedSince: started, requirePersistence: true))
        XCTAssertTrue(blocked.entries.isEmpty)
        let receipt = try XCTUnwrap(box.enqueue(action, policyVersion: 1, attemptedSince: started, requirePersistence: true))
        XCTAssertEqual(receipt.attemptedSince, started)
        XCTAssertEqual(receipt.attempted, true)
        XCTAssertFalse(receipt.viaCommand)
        XCTAssertEqual(outbox().entries.map(\.id), [receipt.id])
    }

    func testQueuedChangesSurviveRelaunchAndStayBoundToTheirIdentity() throws {
        let first = outbox()
        first.enqueue(.progress(.init(jobId: jobA, to: "en_route", etaMinutes: 15)), policyVersion: 4)
        first.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 4)

        let relaunched = outbox()
        XCTAssertEqual(relaunched.pending.map(\.command), ["jobs.progress", "jobs.addNote"])
        XCTAssertEqual(relaunched.pendingStatus(for: jobA), "en_route")

        relaunched.bind(actorID: "019f0000-0000-7000-8000-000000000099", organizationID: org)
        XCTAssertTrue(relaunched.entries.isEmpty, "Another actor never sees these changes")
    }

    func testMatchingContextIsReadOnlyAndRedundantVerifiedBindingStaysStable() throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Retain")), policyVersion: 1))
        let before = box.entries
        let context = try XCTUnwrap(box.captureContext(matchingActorID: actor, organizationID: org))
        XCTAssertNil(box.captureContext(matchingActorID: "other", organizationID: org))
        XCTAssertNil(box.captureContext(matchingActorID: actor, organizationID: "other"))
        XCTAssertEqual(box.entries, before)
        box.bind(actorID: actor, organizationID: org)
        XCTAssertEqual(box.captureContext(matchingActorID: actor, organizationID: org), context)
        XCTAssertEqual(box.entries, before)
        box.bind(actorID: nil, organizationID: nil)
        XCTAssertNil(box.captureContext(matchingActorID: actor, organizationID: org))
        box.bind(actorID: actor, organizationID: org)
        XCTAssertNotEqual(box.captureContext(matchingActorID: actor, organizationID: org), context)
        XCTAssertEqual(box.entries.map(\.id), [note.id])
    }
    func testSignOutWarningCountsChangesQueuedInOtherWorkspaces() {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 4)
        box.bind(actorID: actor, organizationID: "019f0000-0000-7000-8000-000000000002")
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertTrue(box.signOutWarning.hasPrefix("1 change"), "Sign-out deletes every workspace's queue, so the warning counts them all")
    }

    func testCommandEnvelopesMatchTheServerContractAndAppliedOrDuplicateClearTheQueue() async throws {
        let box = outbox()
        let progress = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "arrived", arrival: .init(method: "manual"))), policyVersion: 4))
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "On site")), policyVersion: 4))
        let reply = #"{"outcomes":[{"commandId":"\#(progress.id)","status":"applied","result":{}},{"commandId":"\#(note.id)","status":"duplicate","result":{}}]}"#

        await box.drain(api: api([.init(200, reply)]), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(box.lastSyncSent, 2)
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/commands")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: Any])
        let commands = try XCTUnwrap(body["commands"] as? [[String: Any]])
        XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(commands[0]["command"] as? String, "jobs.progress")
        XCTAssertEqual(commands[0]["commandId"] as? String, progress.id)
        XCTAssertEqual(commands[0]["actorId"] as? String, actor)
        XCTAssertEqual(commands[0]["organizationId"] as? String, org)
        XCTAssertEqual(commands[0]["policyVersion"] as? Int, 4)
        XCTAssertNotNil(commands[0]["deviceId"] as? String)
        XCTAssertNotNil(commands[0]["clientCreatedAt"] as? String)
        let payload = try XCTUnwrap(commands[0]["payload"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["jobId", "to", "arrival"], "Strict server schema: no extra keys")
        XCTAssertEqual(commands[1]["payload"] as? [String: String], ["jobId": jobA, "body": "On site"])
    }

    func testARejectedChangeHoldsLaterChangesToTheSameJobOnly() async throws {
        let box = outbox()
        let refused = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "arrived", arrival: .init(method: "manual"))), policyVersion: 1))
        let later = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "in_progress")), policyVersion: 1))
        let other = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Parts ordered")), policyVersion: 1))
        let reply = #"{"outcomes":[{"commandId":"\#(refused.id)","status":"rejected","category":"conflict","detail":"Job is already completed"},{"commandId":"\#(later.id)","status":"rejected","category":"conflict","detail":"x"},{"commandId":"\#(other.id)","status":"applied","result":{}}]}"#

        await box.drain(api: api([.init(200, reply)]), useCommandEndpoint: true)

        XCTAssertEqual(box.entries.first { $0.id == refused.id }?.state, .rejected("Job is already completed"))
        XCTAssertNotNil(box.entries.first { $0.id == later.id })
        XCTAssertNil(box.entries.first { $0.id == other.id })
        XCTAssertTrue(box.pending.isEmpty)
        XCTAssertEqual(box.needsReview.count, 2)
    }

    func testNoSignalKeepsEverythingQueued() async {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "Still here")), policyVersion: 1)

        await box.drain(api: api([URLProtocolFixture.offline]), useCommandEndpoint: true)

        XCTAssertEqual(box.pending.count, 1)
    }

    func testBatchesAreCappedAtFiftyCommands() async throws {
        let box = outbox()
        for index in 0..<51 { box.enqueue(.note(.init(jobId: jobA, body: "Note \(index)")), policyVersion: 1) }
        let firstIDs = box.pending.prefix(50).map(\.id)
        let reply = #"{"outcomes":["# + firstIDs.map { #"{"commandId":"\#($0)","status":"applied","result":{}}"# }.joined(separator: ",") + "]}"

        await box.drain(api: api([.init(200, reply), URLProtocolFixture.offline]), useCommandEndpoint: true)

        let first = try XCTUnwrap(URLProtocolFixture.recorded.first?.body)
        let commands = try XCTUnwrap((JSONSerialization.jsonObject(with: first) as? [String: Any])?["commands"] as? [Any])
        XCTAssertEqual(commands.count, 50)
        XCTAssertEqual(box.pending.count, 1, "The 51st waits for the next batch")
    }

    func testRESTReplayRejectsAClientErrorAndStopsOnNoSignal() async throws {
        let box = outbox()
        let refused = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "arrived", arrival: .init(method: "manual"))), policyVersion: 1))
        box.enqueue(.note(.init(jobId: jobB, body: "Later")), policyVersion: 1)

        let canceled = #"{"id":"\#(jobA)","organizationId":"\#(org)","customerId":"\#(jobB)","title":"T","status":"canceled","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}"#
        await box.drain(api: api([.init(409, #"{"title":"Conflict","status":409,"detail":"Illegal transition"}"#), .init(200, canceled), URLProtocolFixture.offline]),
                        useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first { $0.id == refused.id }?.state, .rejected("Illegal transition"))
        XCTAssertEqual(box.pending.count, 1)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/v1/jobs/\(jobA)/progress", "/v1/jobs/\(jobA)", "/v1/jobs/\(jobB)/notes"
        ], "A 409 re-reads the job before calling the step refused")
    }

    func testOfflineStepsOnlyOfferWhatTheServerAllowedFromThatStatus() throws {
        let box = outbox()
        XCTAssertEqual(box.offlineSteps(from: "en_route"), [])
        let json = #"{"id":"\#(jobA)","organizationId":"\#(org)","customerId":"\#(jobB)","title":"T","status":"en_route","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","allowedTransitions":["arrived","canceled"]}"#
        box.learn(try JSONDecoder().decode(JobRecord.self, from: Data(json.utf8)))
        XCTAssertEqual(box.offlineSteps(from: "en_route"), ["arrived", "canceled"])
    }

    func testATimedOutStepThatAlreadyLandedIsClearedNotRefused() async throws {
        let box = outbox()
        box.enqueue(.progress(.init(jobId: jobA, to: "en_route")), policyVersion: 1)
        let arrived = #"{"id":"\#(jobA)","organizationId":"\#(org)","customerId":"\#(jobB)","title":"T","status":"arrived","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}"#

        await box.drain(api: api([.init(409, #"{"title":"Conflict","status":409,"detail":"Illegal transition"}"#), .init(200, arrived)]),
                        useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(box.lastSyncSent, 1)
    }

    func testDismissingARefusedChangeReleasesTheJobsHeldChanges() throws {
        let box = outbox()
        let refused = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "arrived", arrival: .init(method: "manual"))), policyVersion: 1))
        box.enqueue(.note(.init(jobId: jobA, body: "Held")), policyVersion: 1)
        box.markRejectedForTesting(refused.id, reason: "No")
        XCTAssertTrue(box.pending.isEmpty)

        box.dismiss(try XCTUnwrap(box.entries.first { $0.id == refused.id }))

        XCTAssertEqual(box.pending.map(\.command), ["jobs.addNote"])
    }

    func testAStalePermissionSnapshotFallsBackToTheRESTRoute() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Queued offline")), policyVersion: 1))
        let superseded = #"{"outcomes":[{"commandId":"\#(note.id)","status":"rejected","category":"policy_superseded","detail":"permission snapshot is stale; refresh permissions and retry"}]}"#
        let saved = #"{"id":"019f0000-0000-7000-8000-0000000000c1","organizationId":"\#(org)","jobId":"\#(jobA)","authorUserId":"\#(actor)","body":"Queued offline","createdAt":"2026-10-27T13:00:00Z"}"#

        await box.drain(api: api([.init(200, superseded), .init(201, saved)]), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/commands", "/v1/jobs/\(jobA)/notes"])
    }

    func testAWholeBatchRefusalFallsBackToRESTAndRejectsOnlyTheBadEntry() async throws {
        let box = outbox()
        let first = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1))
        let second = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Too long")), policyVersion: 1))

        // An earlier batch may have landed before its answer was lost, so each note is looked for first.
        await box.drain(api: api([
            .init(400, #"{"title":"Bad Request","status":400,"detail":"invalid command batch"}"#),
            .init(200, #"{"items":[]}"#), .init(201, noteJSON("Gate code 4417", at: Date())),
            .init(200, #"{"items":[]}"#), .init(400, #"{"detail":"too long"}"#),
        ]), useCommandEndpoint: true)

        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/v1/commands", "/v1/jobs/\(jobA)/notes", "/v1/jobs/\(jobA)/notes", "/v1/jobs/\(jobB)/notes", "/v1/jobs/\(jobB)/notes",
        ])
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST", "GET", "POST", "GET", "POST"])
        XCTAssertNil(box.entries.first { $0.id == first.id }, "The good note is sent")
        XCTAssertEqual(box.entries.first { $0.id == second.id }?.state, .rejected("too long"), "Only the bad note is refused")
        XCTAssertTrue(box.pending.isEmpty)
    }

    func testAWholeBatchRefusalDoesNotPostANoteTheServerAlreadyHas() async throws {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1)

        await box.drain(api: api([
            .init(400, #"{"title":"Bad Request","status":400,"detail":"invalid command batch"}"#),
            .init(200, #"{"items":[\#(noteJSON("Gate code 4417", at: Date()))]}"#),
        ]), useCommandEndpoint: true)

        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST", "GET"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testABatchRateLimitKeepsEverythingQueued() async throws {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "First")), policyVersion: 1)
        box.enqueue(.note(.init(jobId: jobB, body: "Second")), policyVersion: 1)

        await box.drain(api: api([.init(429, #"{"title":"Too Many Requests","status":429,"detail":"Slow down."}"#)]), useCommandEndpoint: true)

        XCTAssertEqual(box.pending.count, 2)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/commands"])
        XCTAssertTrue(box.entries.allSatisfy { $0.restOnly == nil }, "Too many requests is not a refusal, so the batch route stays")
    }

    func testA408OnTheRESTRouteWaitsInsteadOfRefusing() async throws {
        let box = outbox()
        let step = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobA, to: "en_route")), policyVersion: 1))
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1))

        await box.drain(api: api([
            .init(408, #"{"title":"Request Timeout","status":408,"detail":"request body was not received within 10000 ms"}"#),
        ]), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first { $0.id == step.id }?.state, .pending, "The body did not arrive in time; the step is not refused")
        XCTAssertEqual(box.entries.first { $0.id == note.id }?.state, .pending, "The note is not held behind a refusal")
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1, "Replay stops and tries again later")
    }
    private func waitForRequests(_ count: Int) async throws {
        for _ in 0..<200 {
            if URLProtocolFixture.recorded.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected intercepted request count \(count)")
    }

    func testRevocationDuringCommandBatchStopsLaterDelivery() async throws {
        let box = outbox()
        for index in 0..<51 { box.enqueue(.note(.init(jobId: jobA, body: "Note \(index)")), policyVersion: 1) }
        let original = box.entries
        let reply = #"{"outcomes":["# + original.prefix(50).map { #"{"commandId":"\#($0.id)","status":"applied"}"# }.joined(separator: ",") + "]}"
        let gate = URLProtocolFixture.Gate(); var allowed = true
        let client = api([.init(200, reply, gate: gate), URLProtocolFixture.offline])
        let task = Task { await box.drain(api: client, useCommandEndpoint: true, canSend: { allowed }) }
        try await waitForRequests(1); allowed = false; gate.release(); await task.value
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        XCTAssertEqual(box.entries, original); XCTAssertEqual(box.lastSyncSent, 0)
        XCTAssertEqual(outbox().entries, original)
    }

    func testRevocationDuringRESTStopsNextCommand() async throws {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "First")), policyVersion: 1)
        box.enqueue(.note(.init(jobId: jobB, body: "Second")), policyVersion: 1)
        let original = box.entries
        let saved = #"{"id":"019f0000-0000-7000-8000-0000000000c1","organizationId":"\#(org)","jobId":"\#(jobA)","authorUserId":"\#(actor)","body":"First","createdAt":"2026-10-27T13:00:00Z"}"#
        let gate = URLProtocolFixture.Gate(); var allowed = true
        let client = api([.init(201, saved, gate: gate), URLProtocolFixture.offline])
        let task = Task { await box.drain(api: client, useCommandEndpoint: false, canSend: { allowed }) }
        try await waitForRequests(1); allowed = false; gate.release(); await task.value
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        // The first note is marked as tried, so the next sync looks for it before sending again,
        // from the time this send started.
        let since = try XCTUnwrap(box.entries.first?.attemptedSince)
        var expected = original; expected[0].attempted = true; expected[0].attemptedSince = since
        XCTAssertEqual(box.entries, expected); XCTAssertEqual(outbox().entries, expected)
    }

    private func replayBody(_ payload: OutboxEntry.ProgressPayload, age: TimeInterval) throws -> [String: Any] {
        let now = Date()
        let request = FieldOutbox.replayRequest(for: payload, capturedAt: now.addingTimeInterval(-age), now: now)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    }

    func testAStaleArrivalEstimateIsNotReplayed() throws {
        let payload = OutboxEntry.ProgressPayload(jobId: jobA, to: "en_route", etaMinutes: 15)
        XCTAssertEqual(try replayBody(payload, age: 60)["etaMinutes"] as? Int, 15)
        // The server drops an estimate applied more than five minutes after it was captured.
        XCTAssertNil(try replayBody(payload, age: 6 * 60)["etaMinutes"])
        XCTAssertEqual(try replayBody(payload, age: 6 * 60)["to"] as? String, "en_route")
    }

    func testAGeofenceArrivalReplaysAsAGeofenceArrival() throws {
        let geofence = OutboxEntry.ProgressPayload(jobId: jobA, to: "arrived", arrival: .init(method: "geofence"))
        XCTAssertEqual((try replayBody(geofence, age: 0)["arrival"] as? [String: Any])?["method"] as? String, "geofence")
        let manual = OutboxEntry.ProgressPayload(jobId: jobA, to: "arrived", arrival: .init(method: "manual"))
        XCTAssertEqual((try replayBody(manual, age: 0)["arrival"] as? [String: Any])?["method"] as? String, "manual")
    }

    func testGuardedCommandPreservesItsIdentityAcrossDisconnectAndTransportChange() async throws {
        let box = outbox()
        let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Gate")),
            policyVersion: 1, requirePersistence: true, protectNoteRetry: true))
        await box.drain(api: api([URLProtocolFixture.offline]), useCommandEndpoint: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/commands"])
        let restored = outbox()
        XCTAssertEqual(restored.entries.first?.id, entry.id)
        XCTAssertEqual(restored.entries.first?.attempted, true)
        XCTAssertEqual(restored.entries.first?.viaCommand, true)
        await restored.drain(api: api([.init(200, #"{"items":[]}"#)]), useCommandEndpoint: false, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertNotNil(restored.entries.first?.stuckReason)
        await restored.drain(api: api([.init(200, #"{"outcomes":[{"commandId":"\#(entry.id)","status":"duplicate"}]}"#)]),
                             useCommandEndpoint: true, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/commands"])
        XCTAssertTrue(restored.entries.isEmpty)
    }

    func testGuardedCommandCanFallbackWhenRefusedButCannotRepeatALostAttempt() async throws {
        for lost in [false, true] {
            let box = outbox()
            let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Valve")),
                policyVersion: 1, requirePersistence: true, protectNoteRetry: true))
            if lost { await box.drain(api: api([URLProtocolFixture.timedOut]), useCommandEndpoint: true) }
            let reply = lost ? URLProtocolFixture.Reply(200, #"{"items":[]}"#)
                : .init(201, noteJSON("Valve", at: Date()))
            let refusal = URLProtocolFixture.Reply(400, #"{"title":"Refused","status":400}"#)
            let replies = lost ? [refusal, reply] : [refusal, reply]
            await box.drain(api: api(replies), useCommandEndpoint: true, retryNow: true)
            XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), lost ? ["POST", "GET"] : ["POST", "POST"])
            let path = "/v1/jobs/\(jobA)/notes"
            XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/commands", path])
            XCTAssertEqual(box.entries.isEmpty, !lost)
            if lost { box.dismiss(entry) }
        }
    }

    func testRESTDisconnectKeepsGuardedAttemptLookupOnly() async throws {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "Fan checked")),
                    policyVersion: 1, requirePersistence: true, protectNoteRetry: true)
        await box.drain(api: api([URLProtocolFixture.offline]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST"])
        let reopened = outbox()
        await reopened.drain(api: api([.init(200, #"{"items":[]}"#)]), useCommandEndpoint: true, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertNotNil(reopened.entries.first?.stuckReason)
    }

    func testOfflineCloseoutWithoutCommandSyncCannotAppendTwiceAcrossRelaunch() async throws {
        let box = outbox()
        let draft = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Tank fitted")),
            policyVersion: 1, requirePersistence: true, protectNoteRetry: true))
        await box.drain(api: api([.init(201, "{}")]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST"])
        let restored = outbox()
        XCTAssertEqual(restored.entries.first?.id, draft.id)
        XCTAssertEqual(restored.entries.first?.viaCommand, false)
        await restored.drain(api: api([.init(200, #"{"items":[]}"#)]), useCommandEndpoint: true, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertNotNil(restored.entries.first?.stuckReason)
        let saved = noteJSON("Tank fitted", at: Date())
        await restored.drain(api: api([.init(200, #"{"items":[\#(saved)]}"#)]), useCommandEndpoint: true, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertEqual(restored.entries.first?.id, draft.id)
        XCTAssertEqual(restored.entries.first?.matchingNoteSeen, true)
        XCTAssertEqual(restored.lastSyncSent, 0)
        // A second device can create that same row. Keep the receipt for
        // manual verification without further automatic history downloads.
        await restored.drain(api: api([]), useCommandEndpoint: false)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
        restored.dismiss(draft)
        XCTAssertTrue(restored.entries.isEmpty)
    }

    func testWrongNoteInAnAppendResponseKeepsTheReceiptForReview() async throws {
        let box = outbox()
        let receipt = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Valve")),
            policyVersion: 1, requirePersistence: true, protectNoteRetry: true))
        let wrong = noteJSON("Valve", at: Date()).replacingOccurrences(of: jobA, with: jobB)
        await box.drain(api: api([.init(201, wrong)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST"])
        XCTAssertEqual(box.entries.first?.id, receipt.id)
        XCTAssertEqual(box.entries.first?.checksNoteOnly, true)
        await box.drain(api: api([.init(403, #"{"title":"No access","status":403}"#)]),
                        useCommandEndpoint: true, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertEqual(box.entries.first?.state, .pending)
        XCTAssertNotNil(box.entries.first?.stuckReason)
    }

    func testUnconfirmedNoteLooksThroughCursorPagesWithoutPostingAcrossRelaunch() async throws {
        let first = outbox()
        let started = Date()
        let draft = try XCTUnwrap(first.enqueue(.note(.init(jobId: jobA, body: "Seal")),
            policyVersion: 1, requirePersistence: true, protectNoteRetry: true))
        await first.drain(api: api([URLProtocolFixture.timedOut]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST"])
        let saved = noteJSON("Seal", at: started)
        let wrong = saved.replacingOccurrences(of: jobA, with: jobB)
        await first.drain(api: api([.init(200, #"{"items":[\#(wrong)]}"#)]), useCommandEndpoint: false, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertNotNil(first.entries.first?.stuckReason)
        XCTAssertEqual(first.entries.first?.matchingNoteSeen, false)
        let reopened = outbox()
        XCTAssertEqual(reopened.entries.first?.id, draft.id)
        XCTAssertEqual(reopened.entries.first?.protectNoteRetry, true)
        await reopened.drain(api: api([
            .init(200, #"{"items":[],"nextCursor":"next"}"#),
            .init(200, #"{"items":[\#(saved)]}"#)
        ]), useCommandEndpoint: true, retryNow: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "GET"])
        XCTAssertTrue(URLProtocolFixture.recorded.last?.url?.query?.contains("cursor=next") == true)
        XCTAssertEqual(reopened.entries.first?.id, draft.id)
        XCTAssertEqual(reopened.entries.first?.matchingNoteSeen, true)
        XCTAssertEqual(outbox().entries.first?.matchingNoteSeen, true)
        XCTAssertEqual(reopened.lastSyncSent, 0)
    }

    func testUnconfirmedNoteDoesNotSendAgainAfterMissingOrRepeatedCursors() async throws {
        let box = outbox()
        let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Seal")),
            policyVersion: 1, attemptedSince: Date(), requirePersistence: true, protectNoteRetry: true))
        let loop = URLProtocolFixture.Reply(200, #"{"items":[],"nextCursor":"next"}"#)
        await box.drain(api: api([loop, loop]), useCommandEndpoint: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "GET"])
        XCTAssertEqual(box.entries.first?.id, entry.id)
        box.retry(entry)
        await box.drain(api: api([.init(200, #"{"items":[]}"#)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertNotNil(box.entries.first?.stuckReason)
    }

    func testANoteQueuedAfterAFailedSendIsLookedForBeforeItIsSentAgain() async throws {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "First")), policyVersion: 1, attemptedSince: Date())
        let saved = #"{"id":"019f0000-0000-7000-8000-0000000000c1","organizationId":"\#(org)","jobId":"\#(jobA)","authorUserId":"\#(actor)","body":"First","createdAt":"\#(ISO8601DateFormatter().string(from: Date()))"}"#
        // Even with the command endpoint on, the retry reads the job's notes, finds it, and sends nothing more.
        await box.drain(api: api([.init(200, #"{"items":[\#(saved)]}"#)]), useCommandEndpoint: true)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/v1/jobs/\(jobA)/notes")
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testRetriedNoteAlreadyOnServerIsNotPostedTwice() async throws {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "First")), policyVersion: 1)
        let saved = #"{"id":"019f0000-0000-7000-8000-0000000000c1","organizationId":"\#(org)","jobId":"\#(jobA)","authorUserId":"\#(actor)","body":"First","createdAt":"\#(ISO8601DateFormatter().string(from: Date()))"}"#
        // The first send reaches the server but the reply is lost.
        await box.drain(api: api([URLProtocolFixture.offline]), useCommandEndpoint: false)
        XCTAssertEqual(box.entries.first?.attempted, true)
        // The retry reads the job's notes, finds it, and sends nothing more.
        await box.drain(api: api([.init(200, #"{"items":[\#(saved)]}"#)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    private func noteJSON(_ body: String, at date: Date) -> String {
        #"{"id":"\#(UUID().uuidString.lowercased())","organizationId":"\#(org)","jobId":"\#(jobA)","authorUserId":"\#(actor)","body":"\#(body)","createdAt":"\#(ISO8601DateFormatter().string(from: date))"}"#
    }

    func testTheSameWordsSavedMinutesBeforeTheFailedSendDoNotSwallowTheQueuedNote() async throws {
        let box = outbox()
        // 10:00 "No answer at the door" saved; at 10:05 the same words time out and are queued.
        let started = Date()
        box.enqueue(.note(.init(jobId: jobA, body: "No answer at the door")), policyVersion: 1, attemptedSince: started)
        let earlier = noteJSON("No answer at the door", at: started.addingTimeInterval(-5 * 60))
        let sent = noteJSON("No answer at the door", at: Date())
        await box.drain(api: api([.init(200, #"{"items":[\#(earlier)]}"#), .init(201, sent)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST"], "The 10:00 note is not this one, so it is sent")
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testANoteFromJustBeforeTheSendStartedStillCountsForTheClock() async throws {
        let box = outbox()
        let started = Date()
        box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1, attemptedSince: started)
        // The server's clock reads a little behind the phone's.
        let landed = noteJSON("Gate code 4417", at: started.addingTimeInterval(-30))
        await box.drain(api: api([.init(200, #"{"items":[\#(landed)]}"#)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testANoteThatNeverLeftThePhoneIsQueuedWithoutALookup() async throws {
        let box = outbox()
        let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1, attemptedSince: nil))
        XCTAssertNil(entry.attempted)
        XCTAssertNil(entry.restOnly, "It goes through the command endpoint, which dedupes on its id")
        XCTAssertNil(entry.attemptedSince)
    }

    func testOnlyARequestThatNeverLeftThePhoneIsCalledUnsent() async throws {
        do {
            _ = try await api([URLProtocolFixture.offline]).addFieldNote(jobA, body: "Gate code 4417")
            XCTFail("Expected a network error")
        } catch {
            XCTAssertTrue(error.isConnectivityFailure)
            XCTAssertTrue(error.neverReachedServer, "No connection is taken to mean nothing was sent")
        }
        do {
            _ = try await api([URLProtocolFixture.timedOut]).addFieldNote(jobA, body: "Gate code 4417")
            XCTFail("Expected a network error")
        } catch {
            XCTAssertTrue(error.isConnectivityFailure)
            XCTAssertFalse(error.neverReachedServer, "A timeout may have reached the server")
        }
        XCTAssertTrue(URLError(.cannotConnectToHost).neverReachedServer)
        XCTAssertFalse(URLError(.networkConnectionLost).neverReachedServer)
        XCTAssertFalse(Problem(title: "Bad Request", status: 400, detail: nil).neverReachedServer)
    }

    func testTheLookupStartsAMinuteBeforeTheSendOrTenMinutesBeforeAnOlderEntry() {
        let queued = Date(timeIntervalSince1970: 1_800_000_000)
        var entry = OutboxEntry(id: "e", deviceId: "d", actorId: actor, organizationId: org, policyVersion: 1,
                                createdAt: queued, action: .note(.init(jobId: jobA, body: "Gate code 4417")))
        entry.attempted = true
        XCTAssertEqual(entry.lookupStart, queued.addingTimeInterval(-600), "Saved before send times were kept")
        entry.attemptedSince = queued.addingTimeInterval(-20)
        XCTAssertEqual(entry.lookupStart, queued.addingTimeInterval(-80))
    }

    func testARetriedNoteLooksFromItsFirstSendNotTheRetry() async throws {
        let box = outbox()
        let started = Date().addingTimeInterval(-120)
        box.enqueue(.note(.init(jobId: jobA, body: "First")), policyVersion: 1, attemptedSince: started)
        // The replay finds nothing, sends, and times out too.
        await box.drain(api: api([.init(200, #"{"items":[]}"#), URLProtocolFixture.timedOut]), useCommandEndpoint: false)
        XCTAssertEqual(box.entries.first?.attemptedSince, started, "The first send's start is kept")
        // The first send landed after all, 90 seconds before the retry started.
        let landed = noteJSON("First", at: started.addingTimeInterval(30))
        await box.drain(api: api([.init(200, #"{"items":[\#(landed)]}"#)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    private func followUpJSON(at date: Date) -> String {
        #"{"id":"\#(UUID().uuidString.lowercased())","organizationId":"\#(org)","jobId":"\#(jobA)","kind":"office_scheduling","reason":"Needs return visit","nextAction":"Call customer","ownerUserId":"\#(actor)","status":"open","createdByUserId":"\#(actor)","createdAt":"\#(ISO8601DateFormatter().string(from: date))"}"#
    }

    func testAFollowUpLooksOnlyFromWhenItsSendStarted() async throws {
        let payload = OutboxEntry.FollowUpPayload(jobId: jobA, kind: "office_scheduling", reason: "Needs return visit", nextAction: "Call customer")
        let box = outbox()
        let started = Date()
        box.enqueue(.followUp(payload), policyVersion: 1, attemptedSince: started)
        // The same follow-up made five minutes earlier is another one: this one is still sent.
        let earlier = followUpJSON(at: started.addingTimeInterval(-5 * 60))
        await box.drain(api: api([.init(200, #"{"items":[\#(earlier)]}"#), .init(201, followUpJSON(at: Date()))]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST"])
        XCTAssertTrue(box.entries.isEmpty)
        // One made after the send started is this one: nothing more is sent.
        box.enqueue(.followUp(payload), policyVersion: 1, attemptedSince: started)
        await box.drain(api: api([.init(200, #"{"items":[\#(followUpJSON(at: started.addingTimeInterval(5)))]}"#)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testANoteWhoseLookupIsRefusedForGoodIsRejectedAndTheNextChangeIsSent() async throws {
        let box = outbox()
        let gone = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1, attemptedSince: Date()))
        let next = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Parts ordered")), policyVersion: 1))

        // The job was deleted, so the look for an earlier send is refused for good.
        await box.drain(api: api([
            .init(404, #"{"title":"Not Found","status":404,"detail":"Job not found"}"#),
            .init(201, noteJSON("Parts ordered", at: Date())),
        ]), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first { $0.id == gone.id }?.state, .rejected("Job not found"), "The note says why it was not sent")
        XCTAssertNil(box.entries.first { $0.id == next.id }, "The change behind it is sent in the same drain")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/jobs/\(jobA)/notes", "/v1/jobs/\(jobB)/notes"])
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST"], "The refused note is never posted")
        XCTAssertTrue(box.pending.isEmpty)
    }

    func testAFollowUpWhoseLookupIsRefusedForGoodIsRejectedAndTheNextChangeIsSent() async throws {
        let payload = OutboxEntry.FollowUpPayload(jobId: jobA, kind: "office_scheduling", reason: "Needs return visit", nextAction: "Call customer")
        let box = outbox()
        let refused = try XCTUnwrap(box.enqueue(.followUp(payload), policyVersion: 1, attemptedSince: Date()))
        let next = try XCTUnwrap(box.enqueue(.followUp(.init(jobId: jobB, kind: "office_scheduling", reason: "Needs return visit",
                                                              nextAction: "Call customer")), policyVersion: 1))

        // The person's role changed, so the look for an earlier send is refused for good.
        await box.drain(api: api([
            .init(403, #"{"title":"Forbidden","status":403,"detail":"You can no longer see this job's follow-ups"}"#),
            .init(201, followUpJSON(at: Date())),
        ]), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first { $0.id == refused.id }?.state, .rejected("You can no longer see this job's follow-ups"))
        XCTAssertNil(box.entries.first { $0.id == next.id }, "The change behind it is sent in the same drain")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/jobs/\(jobA)/followups", "/v1/jobs/\(jobB)/followups"])
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST"], "The refused follow-up is never posted")
        XCTAssertTrue(box.pending.isEmpty)
    }

    func testANoteLookupThatGetsAServerErrorKeepsTheNoteWaitingAndSendsTheOtherJobsWork() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1, attemptedSince: Date()))
        let next = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Parts ordered")), policyVersion: 1))

        await box.drain(api: api([
            .init(503, #"{"title":"Service Unavailable","status":503,"detail":"Try again soon"}"#),
            .init(201, noteJSON("Parts ordered", at: Date())),
        ]), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first { $0.id == note.id }?.state, .pending, "No live answer: the note waits, it is not refused")
        XCTAssertNil(box.entries.first { $0.id == next.id }, "Another job's note does not wait for it")
        XCTAssertTrue(box.needsReview.isEmpty)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST"], "The note nobody could look for is never posted")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/jobs/\(jobA)/notes", "/v1/jobs/\(jobB)/notes"])
    }

    func testANoteLookupThatFindsNothingPostsTheNoteOnce() async throws {
        let box = outbox()
        box.enqueue(.note(.init(jobId: jobA, body: "Gate code 4417")), policyVersion: 1, attemptedSince: Date())

        await box.drain(api: api([.init(200, #"{"items":[]}"#), .init(201, noteJSON("Gate code 4417", at: Date()))]), useCommandEndpoint: false)

        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST"])
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.method == "POST" }.count, 1)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/jobs/\(jobA)/notes", "/v1/jobs/\(jobA)/notes"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testBindingFlipAndReturnCannotCommitOldResponse() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep original")), policyVersion: 1))
        let original = box.entries; let gate = URLProtocolFixture.Gate()
        let client = api([.init(200, #"{"outcomes":[{"commandId":"\#(note.id)","status":"applied"}]}"#, gate: gate)])
        let task = Task { await box.drain(api: client, useCommandEndpoint: true) }
        try await waitForRequests(1)
        box.bind(actorID: actor, organizationID: "other")
        box.bind(actorID: actor, organizationID: org)
        gate.release(); await task.value
        XCTAssertEqual(box.entries, original); XCTAssertEqual(outbox().entries, original)
        XCTAssertEqual(box.lastSyncSent, 0)
    }

    func testOldDrainCannotClearNewDrainSendingStateAfterBindingRoundTrip() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep original")), policyVersion: 1))
        let oldGate = URLProtocolFixture.Gate(), newGate = URLProtocolFixture.Gate()
        defer { oldGate.release(); newGate.release() }
        let response = #"{"outcomes":[{"commandId":"\#(note.id)","status":"applied"}]}"#
        let client = api([.init(200, response, gate: oldGate), .init(200, response, gate: newGate)])
        let old = Task { await box.drain(api: client, useCommandEndpoint: true) }
        try await waitForRequests(1)
        box.bind(actorID: actor, organizationID: "other")
        box.bind(actorID: actor, organizationID: org)
        let fresh = Task { await box.drain(api: client, useCommandEndpoint: true) }
        try await waitForRequests(2)
        oldGate.release(); await old.value
        XCTAssertTrue(box.syncing, "Old drain's defer must not retire the current sender")
        XCTAssertEqual(box.entries.map(\.id), [note.id])
        newGate.release(); await fresh.value
        XCTAssertFalse(box.syncing); XCTAssertTrue(box.entries.isEmpty)
    }
    func testRevocationBeforeRESTFallbackPreventsRequest() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Queued offline")), policyVersion: 1))
        let original = box.entries; let gate = URLProtocolFixture.Gate(); var allowed = true
        let response = #"{"outcomes":[{"commandId":"\#(note.id)","status":"rejected","category":"policy_superseded"}]}"#
        let client = api([.init(200, response, gate: gate), URLProtocolFixture.offline])
        let task = Task { await box.drain(api: client, useCommandEndpoint: true, canSend: { allowed }) }
        try await waitForRequests(1); allowed = false; gate.release(); await task.value
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        XCTAssertEqual(box.entries, original); XCTAssertEqual(outbox().entries, original)
    }

    func testRevocationDuringConflictGETPreventsReconciliation() async throws {
        let box = outbox()
        box.enqueue(.progress(.init(jobId: jobA, to: "arrived", arrival: .init(method: "manual"))), policyVersion: 1)
        let original = box.entries; let gate = URLProtocolFixture.Gate(); var allowed = true
        let arrived = #"{"id":"\#(jobA)","organizationId":"\#(org)","customerId":"\#(jobB)","title":"T","status":"arrived","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}"#
        let client = api([.init(409, #"{"title":"Conflict","status":409,"detail":"Conflict"}"#), .init(200, arrived, gate: gate)])
        let task = Task { await box.drain(api: client, useCommandEndpoint: false, canSend: { allowed }) }
        try await waitForRequests(2); allowed = false; gate.release(); await task.value
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
        XCTAssertEqual(box.entries, original); XCTAssertEqual(outbox().entries, original)
        XCTAssertEqual(box.lastSyncSent, 0)
    }

    func testCanceledReviewDoesNotRejectOrRemovePendingCommands() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep")), policyVersion: 1))
        let original = box.entries; let gate = URLProtocolFixture.Gate()
        let client = api([.init(200, #"{"outcomes":[{"commandId":"\#(note.id)","status":"applied"}]}"#, gate: gate)])
        let task = Task { await box.drain(api: client, useCommandEndpoint: true) }
        try await waitForRequests(1); task.cancel(); gate.release(); await task.value
        XCTAssertEqual(box.entries, original); XCTAssertEqual(outbox().entries, original)
    }

    // MARK: - Closeout, signatures and cash offline (design.thorbis.com/offline)

    private let invoice = "019f0000-0000-7000-8000-0000000000e1"

    private func payment(_ key: String) -> String {
        #"{"id":"019f0000-0000-7000-8000-0000000000f1","organizationId":"\#(org)","invoiceId":"\#(invoice)","amount":{"amount":48000,"currency":"USD"},"method":"cash","status":"recorded","collectionEvidence":{"purpose":"physical_service","source":{"kind":"job","id":"\#(jobA)"}},"idempotencyKey":"\#(key)","recordedAt":"2026-10-28T12:00:00Z"}"#
    }

    func testCloseoutChecksAndCompletionGoThroughTheCommandEndpointWithStrictPayloads() async throws {
        let box = outbox()
        let check = try XCTUnwrap(box.enqueue(.acknowledgeCheck(.init(jobId: jobA, checkKey: "cleanup")), policyVersion: 2, label: "Area cleaned up"))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 2))
        XCTAssertEqual(box.pendingStatus(for: jobA), "completed")
        XCTAssertEqual(box.waitingChecks(jobID: jobA), ["cleanup"])
        XCTAssertEqual(check.summary, "Confirmed: Area cleaned up")
        let reply = #"{"outcomes":[{"commandId":"\#(check.id)","status":"applied","result":{}},{"commandId":"\#(complete.id)","status":"applied","result":{}}]}"#

        await box.drain(api: api([.init(200, reply)]), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        let body = try XCTUnwrap(URLProtocolFixture.recorded.first?.body)
        let commands = try XCTUnwrap((JSONSerialization.jsonObject(with: body) as? [String: Any])?["commands"] as? [[String: Any]])
        XCTAssertEqual(commands.map { $0["command"] as? String }, ["jobs.acknowledgeCheck", "jobs.complete"])
        XCTAssertEqual(commands[0]["payload"] as? [String: String], ["jobId": jobA, "checkKey": "cleanup"])
        XCTAssertEqual(commands[1]["payload"] as? [String: String], ["jobId": jobA], "No label or empty disposition reaches the strict schema")
    }

    func testCashNeverEntersTheCommandQueueAndLandsInOrderWithItsOwnKey() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Collected cash")), policyVersion: 1))
        let cash = OutboxEntry.PaymentPayload(invoiceId: invoice, jobId: jobA, amountCents: 48000, method: "cash", idempotencyKey: "cash-1")
        let queued = try XCTUnwrap(box.enqueue(.payment(cash), policyVersion: 1))
        XCTAssertEqual(box.enqueue(.payment(cash), policyVersion: 1)?.id, queued.id, "The same collected payment is queued once")
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        XCTAssertNil(queued.command)
        XCTAssertEqual(queued.summary, "Cash $480.00")
        XCTAssertEqual(box.waitingPayments(invoiceID: invoice).map(\.amountCents), [48000])

        await box.drain(api: api([
            .init(200, #"{"outcomes":[{"commandId":"\#(note.id)","status":"applied","result":{}}]}"#),
            .init(201, payment("cash-1")),
            .init(200, #"{"outcomes":[{"commandId":"\#(complete.id)","status":"applied","result":{}}]}"#),
        ]), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(box.lastSyncSent, 3)
        XCTAssertEqual(box.syncGeneration, 1, "Open invoice screens reload after a sync")
        XCTAssertEqual(box.recordedPayments.map(\.idempotencyKey), ["cash-1"], "Held until the invoice screen sees it")
        XCTAssertEqual(outbox().recordedPayments.map(\.idempotencyKey), ["cash-1"], "Still held after the app restarts")
        box.forgetRecorded(seen: ["cash-1"])
        XCTAssertTrue(outbox().recordedPayments.isEmpty, "Released once a saved history holds it")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/v1/commands", "/v1/invoices/\(invoice)/payments", "/v1/commands",
        ], "The payment lands before the completion that may depend on it")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(URLProtocolFixture.recorded[1].body)) as? [String: Any])
        XCTAssertEqual(sent["idempotencyKey"] as? String, "cash-1")
        XCTAssertEqual(sent["method"] as? String, "cash")
    }

    func testARefusedPaymentWaitsForReviewAndHoldsTheJobsLaterChanges() async throws {
        let box = outbox()
        let cash = try XCTUnwrap(box.enqueue(.payment(.init(invoiceId: invoice, jobId: jobA, amountCents: 48000, method: "cash", idempotencyKey: "cash-2")), policyVersion: 1))
        box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1)

        await box.drain(api: api([
            .init(422, #"{"title":"Unprocessable","status":422,"detail":"The payment cannot be greater than the invoice balance."}"#),
        ]), useCommandEndpoint: true)

        XCTAssertEqual(box.entries.first { $0.id == cash.id }?.state, .rejected("The payment cannot be greater than the invoice balance."))
        XCTAssertTrue(box.pending.isEmpty, "The completion is held behind the refused payment")
        XCTAssertEqual(box.needsReview.count, 2)
    }

    func testARefusedCompanyDetailKeepsTheServersWordsForItsValue() async throws {
        let box = outbox()
        let fact = try XCTUnwrap(box.enqueue(.organizationFact(.init(factKey: "legal_name", value: "", label: "Business name")), policyVersion: 1))

        await box.drain(api: api([
            .init(400, #"{"title":"Bad Request","status":400,"detail":"validation failed: value","errors":[{"path":"value","message":"Add the business name."}]}"#),
        ]), useCommandEndpoint: true)

        XCTAssertEqual(box.entries.first { $0.id == fact.id }?.state, .rejected("Add the business name."))
    }

    func testARefusedCompanyDetailWithWordsForAnotherFieldShowsThemWithoutTheServersPrefix() async throws {
        let box = outbox()
        let fact = try XCTUnwrap(box.enqueue(.organizationFact(.init(factKey: "legal_name", value: "Wade", label: "Business name")), policyVersion: 1))

        await box.drain(api: api([
            .init(400, #"{"title":"Bad Request","status":400,"detail":"validation failed: body","errors":[{"path":"body","message":"Remove the hidden character."}]}"#),
        ]), useCommandEndpoint: true)

        XCTAssertEqual(box.entries.first { $0.id == fact.id }?.state, .rejected("Remove the hidden character."),
                       "No words for the value: the refusal's own words, without \"validation failed\"")
    }

    func testARefusedChangeOfAnotherKindShowsTheWordsWrittenForPeople() async throws {
        let box = outbox()
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Gate code")), policyVersion: 1))

        await box.drain(api: api([
            .init(400, #"{"title":"Bad Request","status":400,"detail":"validation failed: value","errors":[{"path":"value","message":"Add the business name."}]}"#),
        ]), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first { $0.id == note.id }?.state, .rejected("Add the business name."),
                       "Every refusal reads the words the server wrote for people")
    }

    func testATimedOutPaymentThatAlreadyLandedIsClearedNotRefused() async throws {
        let box = outbox()
        box.enqueue(.payment(.init(invoiceId: invoice, jobId: jobA, amountCents: 48000, method: "cash", idempotencyKey: "cash-3")), policyVersion: 1)

        await box.drain(api: api([
            .init(409, #"{"title":"Conflict","status":409,"detail":"Idempotency key reused"}"#),
            .init(200, #"{"items":[\#(payment("cash-3"))],"nextCursor":null}"#),
        ]), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(box.lastSyncSent, 1)
    }

    func testASignatureKeepsItsInkOnThePhoneUntilItIsSent() throws {
        let box = outbox()
        let asset = UUID().uuidString.lowercased()
        let payload = OutboxEntry.SignaturePayload(jobId: jobA, invoiceId: invoice, expectedLinesRevision: 3, signerName: "Danielle Marlowe",
                                                   signedAt: "2026-10-28T12:00:00Z", clientAssetId: asset)
        let entry = try XCTUnwrap(box.enqueueSignature(Data([0x89, 0x50, 0x4e, 0x47]), payload: payload, policyVersion: 1))
        XCTAssertNil(entry.command)
        XCTAssertEqual(box.signatureData(asset), Data([0x89, 0x50, 0x4e, 0x47]))
        XCTAssertEqual(box.waitingSignature(invoiceID: invoice)?.signerName, "Danielle Marlowe")

        box.dismiss(entry)

        XCTAssertNil(box.signatureData(asset), "Discarding removes the ink with the change")
        XCTAssertNil(box.waitingSignature(invoiceID: invoice))
    }

    // MARK: A completion and its job's photos

    private func mediaStore() -> PendingMediaStore {
        let media = PendingMediaStore(directory: directory.appendingPathComponent("media"))
        media.bind(.init(actorID: actor, organizationID: org, origin: "https://app.thorbis.com"))
        return media
    }
    private func file(_ kind: String = "photo", job: String? = nil, tags: [String] = ["Before"]) -> PendingMedia {
        let mime = kind == "photo" ? "image/jpeg" : kind == "video" ? "video/mp4" : "application/pdf"
        return PendingMedia(id: UUID().uuidString, jobID: job ?? jobA, filename: "work", tags: tags,
                            capturedAt: Date(timeIntervalSince1970: 1_700_000_000), kind: kind, mime: mime)
    }
    /// The server's record of a "hello" photo.
    private func stored(_ item: PendingMedia, state: String = "stored") -> String {
        #"{"id":"22222222-2222-4222-8222-222222222222","organizationId":"\#(org)","jobId":"\#(item.jobID)","uploaderUserId":"\#(actor)","kind":"\#(item.kind)","mime":"\#(item.mime)","sizeBytes":5,"originalFilename":"\#(item.filename)","contentHash":"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824","storageKey":"k","uploadState":"\#(state)","tags":[],"archived":false,"createdAt":"2026-10-26T00:00:00Z","updatedAt":"2026-10-26T00:00:00Z"}"#
    }
    private func registered(_ item: PendingMedia) -> String {
        #"{"asset":\#(stored(item, state: "pending")),"uploadTarget":{"url":"https://storage.example/upload","method":"PUT","expiresAt":"2030-12-31T00:00:00Z","headers":{}}}"#
    }
    private func applied(_ entry: OutboxEntry) -> URLProtocolFixture.Reply {
        .init(200, #"{"outcomes":[{"commandId":"\#(entry.id)","status":"applied","result":{}}]}"#)
    }
    private let refusedFile = URLProtocolFixture.Reply(422, #"{"title":"Refused","status":422,"detail":"This photo can't be kept."}"#)
    /// The order the app sends in: files, then changes.
    private func sendAll(_ box: FieldOutbox, _ media: PendingMediaStore, _ replies: [URLProtocolFixture.Reply], askNow: Set<String> = []) async {
        let network = URLProtocolFixture.session(replies)
        await box.drain(after: media, api: APIClient(session: network, baseURL: "https://app.thorbis.com"), useCommandEndpoint: true,
                        askNow: askNow, canUpload: { true }, storageSession: network)
    }
    private var sentPaths: [String?] { URLProtocolFixture.recorded.map { $0.url?.path } }

    func testAPhotoRefusedForGoodDoesNotHoldItsJobsCompletion() async throws {
        let box = outbox(), media = mediaStore(), photo = file()
        try media.save(photo, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        box.notePendingMedia(media.items, setAside: media.setAside)
        XCTAssertEqual(box.completionHold(for: jobA), "Waiting for 1 photo to send")

        await sendAll(box, media, [refusedFile, applied(complete)])

        XCTAssertEqual(sentPaths, ["/v1/jobs/\(jobA)/media", "/v1/commands"])
        XCTAssertTrue(box.entries.isEmpty, "The completion went without the refused photo")
        XCTAssertEqual(media.items, [photo], "Nothing is deleted by itself")
        XCTAssertEqual(MediaUploadState.of(photo, in: media), .failed("This photo can't be kept."))
        XCTAssertEqual(box.waitingCount, 1, "The refused photo still counts as on this phone")
    }

    func testAPhotoThatCanStillSendHoldsItsJobsCompletion() async throws {
        let box = outbox(), media = mediaStore(), photo = file()
        try media.save(photo, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        // No connection, storage that is not answering, a busy server and a signed-out session all pass.
        let interruptions: [URLProtocolFixture.Reply] = [URLProtocolFixture.offline, .init(502), .init(503), .init(429), .init(401)]
        for interruption in interruptions {
            await sendAll(box, media, [interruption])
            XCTAssertEqual(sentPaths, ["/v1/jobs/\(jobA)/media"], "\(interruption.status)")
            XCTAssertEqual(box.pending.map(\.id), [complete.id], "\(interruption.status)")
            XCTAssertEqual(box.completionHold(for: jobA), "Waiting for 1 photo to send")
        }

        await sendAll(box, media, [.init(201, registered(photo)), .init(200, "{}"), .init(200, stored(photo)), applied(complete)])

        XCTAssertTrue(media.items.isEmpty); XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(sentPaths.last, "/v1/commands", "The completion lands after its photo")
    }

    func testARetryWithANewOutcomeHoldsTheCompletionAgain() async throws {
        let box = outbox(), media = mediaStore(), photo = file()
        try media.save(photo, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        await sendAll(box, media, [refusedFile])
        XCTAssertTrue(box.photosToSend.isEmpty)
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))

        await sendAll(box, media, [.init(502)])

        XCTAssertEqual(box.photosToSend, [jobA: 1])
        XCTAssertEqual(box.pending.map(\.id), [complete.id])
    }

    func testDocumentsVideosAndSignaturesNeverHoldACompletion() async throws {
        let box = outbox()
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        box.notePendingMedia([file("document", tags: []), file("video"), file(tags: ["Signature"])])
        XCTAssertEqual(box.waitingCount, 4, "They still count as waiting")
        XCTAssertNil(box.completionHold(for: jobA))

        await box.drain(api: api([applied(complete)]), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
    }

    func testPhotosHoldOnlyTheirOwnJobsCompletion() async throws {
        let box = outbox()
        let held = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobB)), policyVersion: 1))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        box.notePendingMedia([file(job: jobB), file(job: jobB), file("document", job: jobB)])

        await box.drain(api: api([applied(complete)]), useCommandEndpoint: true)

        XCTAssertEqual(box.pending.map(\.id), [held.id])
        XCTAssertEqual(box.completionHold(for: jobB), "Waiting for 2 photos to send")
        XCTAssertNil(box.completionHold(for: jobA))
    }

    func testARestartLearnsTheRefusalBeforeTheCompletionIsJudged() async throws {
        let box = outbox(), media = mediaStore(), photo = file()
        try media.save(photo, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        await sendAll(box, media, [refusedFile, URLProtocolFixture.offline])
        XCTAssertEqual(box.pending.map(\.id), [complete.id], "The signal went before the completion was sent")

        let relaunched = outbox(), files = mediaStore()
        XCTAssertTrue(files.setAside.isEmpty, "Not kept on disk")
        relaunched.notePendingMedia(files.items, setAside: files.setAside)
        await relaunched.drain(api: api([]), useCommandEndpoint: true)
        XCTAssertEqual(relaunched.pending.map(\.id), [complete.id], "Until its photo is tried, the completion waits")
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)

        await sendAll(relaunched, files, [refusedFile, applied(complete)])

        XCTAssertTrue(relaunched.entries.isEmpty)
        XCTAssertEqual(files.items, [photo])
    }

    /// Returns once this many requests have gone out.
    private func untilSent(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 where URLProtocolFixture.recorded.count < count { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, count, file: file, line: line)
    }

    func testTheCompletionGoesWhenAnyScreensSendOfItsLastPhotoEnds() async throws {
        let box = outbox(), media = mediaStore(), photo = file()
        try media.save(photo, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        let gate = URLProtocolFixture.Gate()
        let network = URLProtocolFixture.session([.init(201, registered(photo)), .init(200, "{}"), .init(200, stored(photo), gate: gate), applied(complete)])
        let api = APIClient(session: network, baseURL: "https://app.thorbis.com")
        let sent = expectation(description: "The held completion was sent")
        box.follow(media) {
            await box.drain(api: api, useCommandEndpoint: true)
            sent.fulfill()
        }

        // The job's Photos screen sends its files by itself, while a sync finds the completion held.
        let photos = Task { await media.drain(api: api, jobID: self.jobA, canUpload: { true }, storageSession: network) }
        await untilSent(3)
        await box.drain(api: api, useCommandEndpoint: true)
        XCTAssertEqual(box.pending.map(\.id), [complete.id], "Its photo is still on the way")
        gate.release()
        await photos.value

        await fulfillment(of: [sent], timeout: 5)
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(sentPaths.last, "/v1/commands")
    }

    func testAPhotoSavedWhileAnotherJobSendsJoinsThatSendAndFreesItsCompletion() async throws {
        let box = outbox(), media = mediaStore(), first = file(job: jobA), second = file(job: jobB)
        try media.save(first, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        let gate = URLProtocolFixture.Gate()
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobB)), policyVersion: 1))
        let network = URLProtocolFixture.session([.init(201, registered(first)), .init(200, "{}"), .init(200, stored(first), gate: gate),
                                                  .init(201, registered(second)), .init(200, "{}"), .init(200, stored(second)), applied(complete)])
        let api = APIClient(session: network, baseURL: "https://app.thorbis.com")
        let sent = expectation(description: "The held completion was sent")
        box.follow(media) {
            await box.drain(api: api, useCommandEndpoint: true)
            sent.fulfill()
        }
        let photos = Task { await media.drain(api: api, jobID: self.jobA, canUpload: { true }, storageSession: network) }
        await untilSent(3)

        // The last photo of the other job is taken now, and its own sync finds the send busy.
        try media.save(second, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        await box.drain(after: media, jobID: jobB, api: api, useCommandEndpoint: true, canUpload: { true }, storageSession: network)
        XCTAssertEqual(box.pending.map(\.id), [complete.id])
        XCTAssertEqual(URLProtocolFixture.recorded.count, 3)
        gate.release()
        await photos.value

        await fulfillment(of: [sent], timeout: 5)
        XCTAssertTrue(media.items.isEmpty); XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(sentPaths.last, "/v1/commands")
    }

    func testASendThatFreesNoCompletionStartsNoSync() async throws {
        let box = outbox(), media = mediaStore()
        for job in [jobA, jobB] { try media.save(file(job: job), data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext)) }
        box.enqueue(.note(.init(jobId: jobA, body: "On site")), policyVersion: 1)
        box.enqueue(.complete(.init(jobId: jobB)), policyVersion: 1)
        let synced = expectation(description: "A sync started")
        synced.isInverted = true
        box.follow(media) { synced.fulfill() }
        let network = URLProtocolFixture.session([refusedFile])
        await media.drain(api: APIClient(session: network, baseURL: "https://app.thorbis.com"), jobID: jobA, canUpload: { true }, storageSession: network)
        await fulfillment(of: [synced], timeout: 0.1)
        XCTAssertEqual(box.photosToSend, [jobB: 1], "The other job's photo has not been sent")
    }

    func testAfterARestartACompletionIsHeldBeforeAnyScreenOpens() async throws {
        let first = outbox(), saved = mediaStore()
        try saved.save(file(), data: Data("hello".utf8), context: try XCTUnwrap(saved.captureContext))
        let complete = try XCTUnwrap(first.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))

        // A Lock Screen step wakes the app: the stores open for this person, and only changes are sent.
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        let media = PendingMediaStore(directory: directory.appendingPathComponent("media"))
        box.follow(media) {}
        box.bind(actorID: actor, organizationID: org)
        media.bind(.init(actorID: actor, organizationID: org, origin: "https://app.thorbis.com"))
        let step = try XCTUnwrap(box.enqueue(.progress(.init(jobId: jobB, to: "en_route")), policyVersion: 1))
        await box.drain(api: api([applied(step)]), useCommandEndpoint: true)

        XCTAssertEqual(box.pending.map(\.id), [complete.id])
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        XCTAssertEqual(box.completionHold(for: jobA), "Waiting for 1 photo to send")
    }

    func testAPhotoSavedDuringASyncHoldsItsJobsCompletion() async throws {
        let box = outbox(), media = mediaStore()
        box.follow(media) {}
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "On site")), policyVersion: 1))
        let gate = URLProtocolFixture.Gate()
        let client = api([.init(200, applied(note).body, gate: gate)])
        let sync = Task { await box.drain(api: client, useCommandEndpoint: true) }
        await untilSent(1)
        try media.save(file(job: jobB), data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobB)), policyVersion: 1))
        let later = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Key under the mat")), policyVersion: 1))
        gate.release()
        await sync.value

        XCTAssertEqual(box.pending.map(\.id), [complete.id, later.id])
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
    }

    func testSendNowKeepsACompletionBackUntilItsRefusedPhotoIsTriedAgain() async throws {
        let box = outbox(), media = mediaStore(), photo = file()
        try media.save(photo, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        await sendAll(box, media, [refusedFile])
        XCTAssertTrue(box.photosToSend.isEmpty)
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "On site")), policyVersion: 1))

        await box.drain(api: api([applied(note)]), useCommandEndpoint: true, holding: [jobA])
        XCTAssertEqual(box.pending.map(\.id), [complete.id], "Other jobs' changes do not wait")

        await sendAll(box, media, [.init(201, registered(photo)), .init(200, "{}"), .init(200, stored(photo)), applied(complete)])
        XCTAssertTrue(box.entries.isEmpty); XCTAssertTrue(media.items.isEmpty)
    }

    func testSendNowAlsoTriesACompletionTheServerFailedOnBefore() async throws {
        let box = outbox(), media = mediaStore()
        try media.save(file(), data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
        await sendAll(box, media, [refusedFile, .init(503)])
        XCTAssertEqual(box.entries.first?.retry?.failures, 1)

        // By itself it keeps its wait.
        await sendAll(box, media, [refusedFile])
        XCTAssertEqual(box.pending.map(\.id), [complete.id])
        XCTAssertEqual(sentPaths, ["/v1/jobs/\(jobA)/media"])

        // Send now: the first pass keeps it back for its photo, the second one sends it.
        await box.drain(api: api([]), useCommandEndpoint: true, retryNow: true, holding: [jobA])
        XCTAssertTrue(sentPaths.isEmpty)
        await sendAll(box, media, [refusedFile, applied(complete)], askNow: [jobA])
        XCTAssertEqual(sentPaths, ["/v1/jobs/\(jobA)/media", "/v1/commands"])
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testACompletionRefusedForMissingPhotosStaysForReview() async throws {
        let reason = "company policy requires 2 photo(s); the job has 0"
        for useCommands in [true, false] {
            let box = outbox()
            let complete = try XCTUnwrap(box.enqueue(.complete(.init(jobId: jobA)), policyVersion: 1))
            let refusal = useCommands
                ? URLProtocolFixture.Reply(200, #"{"outcomes":[{"commandId":"\#(complete.id)","status":"rejected","category":"conflict","detail":"\#(reason)"}]}"#)
                : URLProtocolFixture.Reply(409, #"{"title":"Conflict","status":409,"detail":"\#(reason)"}"#)
            // The second answer is the look at the job that tells a refusal from a repeat.
            await box.drain(api: api([refusal, .init(404)]), useCommandEndpoint: useCommands)
            XCTAssertEqual(box.needsReview.map(\.id), [complete.id])
            XCTAssertEqual(box.needsReview.first?.state, .rejected(reason))
            box.retry(complete)
            XCTAssertEqual(box.pending.map(\.id), [complete.id], "It can be sent again once the photos are there")
            box.clearAll()
        }
    }
}

@MainActor
final class OrganizationFactOutboxTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"

    func testAnOfflineCompanyDetailWaitsKeepsOnlyTheNewestValueAndReplaysThroughTheFactsRoute() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-facts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        box.bind(actorID: actor, organizationID: org)
        box.enqueue(.organizationFact(.init(factKey: "sales_tax_rate", value: "8", label: "Sales tax rate")), policyVersion: 3)
        box.enqueue(.organizationFact(.init(factKey: "sales_tax_rate", value: "8.25", label: "Sales tax rate")), policyVersion: 3)
        XCTAssertEqual(box.pending.count, 1)
        XCTAssertNil(box.pending.first?.command, "Company details replay through REST only")
        XCTAssertEqual(box.pending.first?.jobID, OutboxEntry.organizationRecord)

        let api = APIClient(session: URLProtocolFixture.session([.init(201, "{}")]), baseURL: "https://app.thorbis.com")
        await box.drain(api: api, useCommandEndpoint: true)
        XCTAssertTrue(box.pending.isEmpty)
        let request = try XCTUnwrap(URLProtocolFixture.recorded.last)
        XCTAssertEqual(request.url?.path, "/v1/organization/facts")
        let body = try XCTUnwrap(request.body.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["factKey"] as? String, "sales_tax_rate")
        XCTAssertEqual(body["value"] as? String, "8.25")
        XCTAssertEqual((body["expectedIdentity"] as? [String: String])?["organizationId"], org)
    }
}

@MainActor
final class OrganizationFactDiscardTests: XCTestCase {
    func testAnOnlineSaveDropsTheOlderWaitingValue() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-discard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        box.bind(actorID: "019f0000-0000-7000-8000-000000000011", organizationID: "019f0000-0000-7000-8000-000000000001")
        box.enqueue(.organizationFact(.init(factKey: "timezone", value: "America/Denver", label: "Time zone")), policyVersion: 1)
        box.enqueue(.organizationFact(.init(factKey: "sales_tax_rate", value: "7", label: "Sales tax rate")), policyVersion: 1)
        box.discardPendingFact("timezone")
        XCTAssertEqual(box.pending.count, 1)
        if case .organizationFact(let fact) = box.pending.first?.action { XCTAssertEqual(fact.factKey, "sales_tax_rate") }
        else { XCTFail("Expected the tax rate to keep waiting") }
    }
}
