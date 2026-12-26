import XCTest
@testable import Thorbis

@MainActor
final class SavedWorkReviewTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let jobA = "019f0000-0000-7000-8000-0000000000a1"
    private let jobB = "019f0000-0000-7000-8000-0000000000b1"
    private let itemID = "33333333-3333-4333-8333-333333333333"
    private var root: URL!
    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }
    private var owner: PendingMediaScope { .init(actorID: actor, organizationID: org, origin: "https://app.thorbis.com") }
    private func mediaStore() -> PendingMediaStore {
        let media = PendingMediaStore(directory: root); media.bind(owner); return media
    }
    private func scope(_ media: PendingMediaStore) throws -> SavedWorkScope {
        let box = FieldOutbox(directory: root, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        box.bind(actorID: actor, organizationID: org)
        return SavedWorkScope(id: UUID(), actorID: actor, organizationID: org, normalizedOrigin: owner.origin,
                       sessionGeneration: UUID(), requestGeneration: UUID(), mediaContext: try XCTUnwrap(media.captureContext),
                       outboxContext: try XCTUnwrap(box.captureContext(matchingActorID: actor, organizationID: org)))
    }
    private func command(_ id: String, job: String? = nil, date: Double = 10, state: OutboxEntry.State = .pending, actor: String? = nil, org: String? = nil) -> OutboxEntry {
        .init(id: id, deviceId: "device", actorId: actor ?? self.actor, organizationId: org ?? self.org, policyVersion: 1,
              createdAt: Date(timeIntervalSince1970: date), action: .note(.init(jobId: job ?? jobA, body: "Private note body")), state: state)
    }
    private func photo(_ id: String? = nil, job: String? = nil, date: Double = 10) -> PendingMedia {
        .init(id: id ?? itemID, jobID: job ?? jobA, filename: "before.jpg", tags: ["Before"], capturedAt: Date(timeIntervalSince1970: date), kind: "photo", mime: "image/jpeg")
    }
    private func snapshot(entries: [OutboxEntry] = [], media: [PendingMedia] = [], errors: [String: String] = [:], unverified: Set<String> = [], uploading: String? = nil, syncing: Bool = false, warning: String? = nil, photosToSend: [String: Int] = [:]) throws -> SavedWorkSnapshot {
        .make(scope: try scope(mediaStore()), entries: entries, media: media, mediaErrors: errors, unverifiedMediaIDs: unverified,
              uploadingMediaID: uploading, commandsSyncing: syncing, jobs: [], listingWarning: warning, photosToSend: photosToSend)
    }
    private func ready(expiry: Date? = nil) async -> (SessionController, APIClient, PendingMediaStore, FieldOutbox) {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let deadline = expiry.map(formatter.string) ?? "2099-10-27T12:00:00Z"
        let sessionJSON = #"{"user":{"id":"\#(actor)","name":"Fixture"},"session":{"userId":"\#(actor)","activeOrganizationId":"\#(org)","expiresAt":"\#(deadline)"}}"#
        let catalog = #"{"authority":{"actorId":"\#(actor)","organizationId":"\#(org)","policyVersion":1,"generation":"fixture"},"capabilities":["job.view","job.edit"],"resources":[],"views":[]}"#
        let features = #"{"organizationId":"\#(org)","evaluatedAt":"2026-10-29T00:00:00Z","features":{"jobs":{"enabled":true,"released":true,"entitled":true}}}"#
        let api = APIClient(session: URLProtocolFixture.session([.init(200, sessionJSON), .init(200, #"[{"id":"\#(org)","name":"Fixture workspace"}]"#), .init(200, catalog), .init(200, features)]), baseURL: owner.origin)
        let session = SessionController(api: api, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await session.restore()
        let media = mediaStore(); let outbox = FieldOutbox(directory: root, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        outbox.bind(actorID: actor, organizationID: org)
        return (session, api, media, outbox)
    }

    func testMixedCommandsAndMediaCountOnceAndKeepTypedIDs() throws {
        let state = try snapshot(entries: [command(itemID)], media: [photo()])
        XCTAssertEqual(state.totalCount, 2)
        XCTAssertEqual(Set(state.groups.flatMap(\.rows).map(\.id)), ["command:33333333-3333-4333-8333-333333333333", "media:33333333-3333-4333-8333-333333333333"])
    }
    func testGroupOrderUsesOldestWorkAndStableTieBreak() throws {
        let state = try snapshot(entries: [command("z", date: 10), command("a", job: jobB, date: 5)], media: [photo(date: 10)])
        XCTAssertEqual(state.groups.map(\.jobID), [jobB, jobA])
        XCTAssertEqual(state.groups.last?.rows.map(\.id), ["command:z", "media:33333333-3333-4333-8333-333333333333"])
        XCTAssertEqual(state.groups.first?.title, "Job")
    }
    func testRecordsMadeHereAreNamedInPlainWords() throws {
        let customerID = "019f0000-0000-7000-8000-0000000000c1", known = "019f0000-0000-7000-8000-0000000000c2"
        func entry(_ id: String, _ action: OutboxEntry.Action, date: Double, state: OutboxEntry.State = .pending) -> OutboxEntry {
            .init(id: id, deviceId: "device", actorId: actor, organizationId: org, policyVersion: 1, createdAt: Date(timeIntervalSince1970: date), action: action, state: state)
        }
        let entries = [
            entry(customerID, .newCustomer(NewCustomerPayload(NewCustomerRequest(name: "Daniele Marlowe"))), date: 1, state: .rejected("Enter a phone number.")),
            entry(jobB, .newJob(NewJobPayload(FieldJobCreate(customerId: customerID, title: "AC not cooling"))), date: 2, state: .held),
            entry("n", .note(.init(jobId: jobB, body: "Gate code")), date: 3, state: .held),
            entry("c", .customerNote(.init(customerId: known, body: "Pays by check")), date: 4),
        ]
        let state = SavedWorkSnapshot.make(scope: try scope(mediaStore()), entries: entries, media: [], mediaErrors: [:], unverifiedMediaIDs: [],
                                           uploadingMediaID: nil, commandsSyncing: false, jobs: [],
                                           customers: [Customer(id: known, name: "Omar Haddad", archived: false, createdAt: nil)], listingWarning: nil)
        XCTAssertEqual(state.groups.map(\.title), ["Daniele Marlowe", "AC not cooling", "Omar Haddad"])
        XCTAssertEqual(state.groups.map(\.kind), [.customer, .job, .customer])
        XCTAssertEqual(state.groups.map(\.shortReference), ["Customer", "New job", "Customer"])
        let rows = state.groups.flatMap(\.rows)
        XCTAssertEqual(rows.map(\.title), ["New customer Daniele Marlowe", "New job AC not cooling", "Note", "Customer note"])
        XCTAssertEqual(rows[1].reason, "Waiting for New customer Daniele Marlowe, which was not accepted.")
        XCTAssertEqual(rows[2].reason, "Waiting for New customer Daniele Marlowe, which was not accepted.", "The one that needs the person, not the one in between")
        XCTAssertEqual(state.line(offline: false), "Needs attention: New customer Daniele Marlowe and 2 more", "What sends by itself is not counted with it")
        let title = "Water heater leaking into the garage and the hall"
        let job = entry(jobB, .newJob(NewJobPayload(FieldJobCreate(customerId: known, title: title))), date: 1)
        XCTAssertEqual(try snapshot(entries: [job]).line(offline: true), "Offline — saved here: New job Water heater leaking into the garage an…")
        XCTAssertEqual(try snapshot(entries: [job, command("note")]).line(offline: false), "Waiting to send: New job Water heater leaking into the garage an… and 1 more")
        XCTAssertEqual(try snapshot(entries: [command("note")], syncing: true).line(offline: false), "Back online — sending Note")
        func estimate(_ id: String, job: String?) -> OutboxEntry {
            entry(id, .newEstimate(NewEstimatePayload(FieldEstimateCreate(customerId: customerID, title: "Coil replacement", lines: [], jobId: job))), date: 2)
        }
        let estimates = try snapshot(entries: [entries[0], entries[1], estimate("e1", job: jobB), estimate("e2", job: nil)])
        XCTAssertEqual(estimates.groups.map { $0.rows.map(\.title) }, [["New customer Daniele Marlowe", "New estimate Coil replacement"],
                                                                        ["New job AC not cooling", "New estimate Coil replacement"]],
                       "An estimate is listed with its job, or with its customer")
        XCTAssertEqual(try snapshot().line(offline: true), "Offline — changes save on this phone")
    }
    func testForeignActorOrWorkspaceCommandsAreAbsent() throws {
        let state = try snapshot(entries: [command("own"), command("foreign-actor", actor: "other"), command("foreign-org", org: "other")])
        XCTAssertEqual(state.groups.flatMap(\.rows).map(\.id), ["command:own"])
        XCTAssertEqual(state.totalCount, 1)
    }
    func testACompletionSaysHowManyPhotosItWaitsFor() throws {
        func completion(_ id: String, state: OutboxEntry.State = .pending) -> OutboxEntry {
            .init(id: id, deviceId: "device", actorId: actor, organizationId: org, policyVersion: 1,
                  createdAt: Date(timeIntervalSince1970: 10), action: .complete(.init(jobId: jobA)), state: state)
        }
        func row(_ entries: [OutboxEntry], _ id: String, photos: [String: Int]) throws -> SavedWorkRow {
            try XCTUnwrap(snapshot(entries: entries, photosToSend: photos).groups.flatMap(\.rows).first { $0.originalID == id })
        }
        let waiting = try row([completion("done"), command("note")], "done", photos: [jobA: 2])
        XCTAssertEqual(waiting.state, .waitingForPhotos(2))
        XCTAssertEqual(waiting.state.title, "Waiting to sync")
        XCTAssertEqual(waiting.state.reason, "Waiting for 2 photos to send")
        XCTAssertFalse(waiting.state.needsReview)
        XCTAssertEqual(try row([completion("done")], "done", photos: [jobA: 1]).state.reason, "Waiting for 1 photo to send")
        XCTAssertEqual(try row([completion("done"), command("note")], "note", photos: [jobA: 2]).state, .waitingToSync, "Only the completion waits")
        XCTAssertEqual(try row([completion("done")], "done", photos: [jobB: 2]).state, .waitingToSync)
        XCTAssertEqual(try row([completion("done", state: .rejected("No"))], "done", photos: [jobA: 2]).state, .rejected("No"))
    }
    func testMediaSendingDoesNotRelabelEveryCommand() throws {
        let state = try snapshot(entries: [command("own")], media: [photo()], errors: [itemID: "Old error"], uploading: itemID, syncing: true)
        let rows = state.groups.flatMap(\.rows)
        XCTAssertEqual(rows.first { $0.id == "command:own" }?.state, .waitingToSync)
        XCTAssertEqual(rows.first { $0.id == "media:\(itemID)" }?.state, .uploading)
        XCTAssertTrue(state.isSending); XCTAssertTrue(state.hasPendingWork)
    }
    func testEmptyRowsWhileSenderActiveNeverClaimsSynced() throws {
        let state = try snapshot(syncing: true)
        XCTAssertEqual(state.totalCount, 0); XCTAssertTrue(state.isSending); XCTAssertTrue(state.hasPendingWork)
    }
    func testRefusedHeldAndUnverifiedStayDistinct() throws {
        let state = try snapshot(entries: [command("rejected", state: .rejected("Job changed")), command("held", state: .held)], media: [photo()], unverified: [itemID])
        let rows = Dictionary(uniqueKeysWithValues: state.groups.flatMap(\.rows).map { ($0.id, $0.state) })
        XCTAssertEqual(rows["command:rejected"], .rejected("Job changed"))
        XCTAssertEqual(rows["command:held"], .held)
        XCTAssertEqual(rows["media:\(itemID)"], .needsChecking)
        XCTAssertEqual(state.attentionCount, 3)
    }
    func testAChangeTheServerKeepsFailingOnShowsItsReasonAndCanBeSentAgainOrDiscarded() async throws {
        var failing = command("failing"), retry = OutboxRetry(at: Date(timeIntervalSince1970: 0))
        retry.failedAgain(at: Date(timeIntervalSince1970: 60)); failing.retry = retry
        XCTAssertEqual(try snapshot(entries: [failing]).groups.first?.rows.first?.state, .waitingToSync, "A short outage only waits")
        retry.failedAgain(at: Date(timeIntervalSince1970: 1800)); failing.retry = retry
        let state = try XCTUnwrap(try snapshot(entries: [failing]).groups.first?.rows.first?.state)
        XCTAssertEqual(state, .stuck(retry.reason))
        XCTAssertTrue(state.needsReview); XCTAssertTrue(state.canRecover); XCTAssertFalse(state.isRefused)
        XCTAssertEqual(state.title, "Not sent yet")
        XCTAssertEqual(try snapshot(entries: [failing]).attentionCount, 1)
    }
    func testEmptyMetadataWithListingWarningNeverClaimsSyncedOrExposesFilename() throws {
        let state = try snapshot(warning: "Foreign customer private-photo.jpg")
        XCTAssertTrue(state.hasListingWarning); XCTAssertTrue(state.hasPendingWork)
        XCTAssertFalse(String(describing: state).contains("private-photo.jpg"))
    }
    func testCaptureRequiresReadyMatchingVerifiedMediaOwner() async throws {
        let (session, api, media, box) = await ready()
        XCTAssertNotNil(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        media.bind(.init(actorID: "other", organizationID: org, origin: owner.origin))
        XCTAssertNil(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
    }
    func testScopeFlipAndReturnCannotReuseActionToken() async throws {
        let (session, api, media, box) = await ready()
        let current = SavedWorkScope(id: UUID(), actorID: actor, organizationID: org, normalizedOrigin: owner.origin,
                                     sessionGeneration: session.generation, requestGeneration: api.requestGeneration, mediaContext: try XCTUnwrap(media.captureContext),
                       outboxContext: try XCTUnwrap(box.captureContext(matchingActorID: actor, organizationID: org)))
        XCTAssertTrue(current.isCurrent(session: session, api: api, media: media, outbox: box))
        media.bind(nil); media.bind(owner)
        XCTAssertFalse(current.isCurrent(session: session, api: api, media: media, outbox: box))
    }
    func testDiscardConfirmationRefetchesCurrentRejectedEntry() async throws {
        let (session, api, media, box) = await ready()
        let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep me")), policyVersion: 1))
        box.markRejectedForTesting(entry.id, reason: "Conflict")
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        box.retry(entry)
        XCTAssertFalse(current.discardCommand(entry.id, session: session, api: api, media: media, outbox: box))
        XCTAssertEqual(box.entries.map(\.id), [entry.id]); XCTAssertEqual(box.entries.first?.state, .pending)
    }
    func testCurrentRejectedDiscardPreservesOtherJobAndReleasesHeld() async throws {
        let (session, api, media, box) = await ready()
        let first = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Discard")), policyVersion: 1))
        let later = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep")), policyVersion: 1))
        let other = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobB, body: "Other")), policyVersion: 1))
        box.markRejectedForTesting(first.id, reason: "Conflict")
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        XCTAssertTrue(current.discardCommand(first.id, session: session, api: api, media: media, outbox: box))
        XCTAssertEqual(box.entries.map(\.id), [later.id, other.id]); XCTAssertTrue(box.entries.allSatisfy { $0.state == .pending })
    }
    func testCurrentRetryKeepsOriginalIDAndReleasesHeldWithoutDiscardingMedia() async throws {
        let (session, api, media, box) = await ready()
        let first = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Retry")), policyVersion: 1))
        let later = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Later")), policyVersion: 1))
        box.markRejectedForTesting(first.id, reason: "Conflict")
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        let before = media.items
        XCTAssertTrue(current.retryCommand(first.id, session: session, api: api, media: media, outbox: box))
        XCTAssertEqual(box.entries.map(\.id), [first.id, later.id])
        XCTAssertTrue(box.entries.allSatisfy { $0.state == .pending })
        XCTAssertEqual(media.items, before)
    }
    func testReadySessionAndMediaCannotCaptureForeignBoundOutboxOrSendIt() async throws {
        let (session, api, media, box) = await ready()
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        box.bind(actorID: "other", organizationID: org)
        box.enqueue(.note(.init(jobId: jobA, body: "Other owner's pending note")), policyVersion: 1)
        XCTAssertNil(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        let before = URLProtocolFixture.recorded.count
        await box.drain(api: api, useCommandEndpoint: false, canSend: { current.canEdit(session: session, api: api, media: media, outbox: box) })
        XCTAssertEqual(URLProtocolFixture.recorded.count, before, "No request may leave for the foreign queue")
    }
    func testOutboxOnlyBindingRoundTripRetiresRetryDiscardAndSyncLease() async throws {
        let (session, api, media, box) = await ready()
        let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep original")), policyVersion: 1))
        box.markRejectedForTesting(entry.id, reason: "Conflict")
        let original = box.entries
        // Persist the refused fixture before simulating a real binding/reload round trip.
        let file = root.appendingPathComponent("Outbox/\(actor)_\(org).json")
        try JSONEncoder().encode(original).write(to: file)
        let originalBytes = try Data(contentsOf: file)
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        box.bind(actorID: "other", organizationID: org)
        box.bind(actorID: actor, organizationID: org)
        XCTAssertFalse(current.isCurrent(session: session, api: api, media: media, outbox: box))
        XCTAssertFalse(current.canEdit(session: session, api: api, media: media, outbox: box))
        XCTAssertFalse(current.retryCommand(entry.id, session: session, api: api, media: media, outbox: box))
        XCTAssertFalse(current.discardCommand(entry.id, session: session, api: api, media: media, outbox: box))
        XCTAssertEqual(box.entries, original)
        XCTAssertEqual(try Data(contentsOf: file), originalBytes)
    }
    func testDirectAPIInvalidationRetiresScopeWithoutChangingSessionIdentity() async throws {
        let (session, api, media, box) = await ready()
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        let sessionGeneration = session.generation
        api.invalidateRequests()
        XCTAssertEqual(session.generation, sessionGeneration)
        XCTAssertFalse(current.isCurrent(session: session, api: api, media: media, outbox: box))
        XCTAssertNotNil(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
    }
    func testChangedOriginCannotRetryOrDiscardSavedWork() async throws {
        let (session, api, media, box) = await ready()
        let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep")), policyVersion: 1))
        box.markRejectedForTesting(entry.id, reason: "Conflict")
        let original = box.entries
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        api.baseURL = "http://localhost:9999"
        XCTAssertFalse(current.retryCommand(entry.id, session: session, api: api, media: media, outbox: box))
        XCTAssertFalse(current.discardCommand(entry.id, session: session, api: api, media: media, outbox: box))
        XCTAssertEqual(box.entries, original)
    }
    func testAuthorityDeadlineRetiresScopeAndRefusesDiscard() async throws {
        let (session, api, media, box) = await ready(expiry: Date().addingTimeInterval(2))
        let entry = try XCTUnwrap(box.enqueue(.note(.init(jobId: jobA, body: "Keep")), policyVersion: 1))
        box.markRejectedForTesting(entry.id, reason: "Conflict")
        let original = box.entries
        let current = try XCTUnwrap(SavedWorkScope.capture(session: session, api: api, media: media, outbox: box))
        try await Task.sleep(for: .milliseconds(2100))
        XCTAssertFalse(current.isCurrent(session: session, api: api, media: media, outbox: box))
        XCTAssertFalse(current.discardCommand(entry.id, session: session, api: api, media: media, outbox: box))
        XCTAssertEqual(box.entries, original)
    }
}
