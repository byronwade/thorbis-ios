import Combine
import XCTest
@testable import Thorbis

/// Edit job, taking the tech off and clearing the time (POST /v1/jobs/{id}, /assign and /schedule).
@MainActor
final class EditJobTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let jobID = "019f0000-0000-7000-8000-0000000000a1"
    private let customer = "019f0000-0000-7000-8000-0000000000c1"
    private let home = "019f0000-0000-7000-8000-0000000000d1"
    private let rental = "019f0000-0000-7000-8000-0000000000d2"
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("edit-job-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func jobJSON(title: String = "Repair", status: String = "scheduled", scheduledFor: String? = nil) -> String {
        let time = scheduledFor.map { "\"\($0)\"" } ?? "null"
        return "{\"id\":\"\(jobID)\",\"organizationId\":\"\(org)\",\"customerId\":\"\(customer)\",\"locationId\":\"\(home)\",\"title\":\"\(title)\",\"notes\":\"Gate code 4417\",\"status\":\"\(status)\",\"assignedToUserId\":\"\(actor)\",\"scheduledFor\":\(time),\"createdAt\":\"2026-12-25T12:00:00Z\",\"updatedAt\":\"2026-12-25T12:00:00Z\"}"
    }

    private func job(status: String = "scheduled", scheduledFor: String? = nil) throws -> JobRecord {
        try JSONDecoder().decode(JobRecord.self, from: Data(jobJSON(status: status, scheduledFor: scheduledFor).utf8))
    }

    private func api(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    private func outbox() -> FieldOutbox {
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "edit-job.\(UUID().uuidString)")!)
        box.bind(actorID: actor, organizationID: org)
        return box
    }

    private func sentBody(_ index: Int = 0) throws -> [String: Any] {
        let request = URLProtocolFixture.recorded[index]
        return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: Any])
    }

    func testTheDraftSendsOnlyWhatChanged() throws {
        var draft = EditJobDraft(job: try job())
        XCTAssertFalse(draft.isChanged)
        draft.title = "  Repair  "
        XCTAssertFalse(draft.isChanged, "Spaces around the same title change nothing")
        draft.title = "Replace water heater"
        XCTAssertEqual(draft.update, FieldJobUpdate(title: "Replace water heater"))
        draft.notes = ""
        draft.locationID = rental
        XCTAssertEqual(draft.update, FieldJobUpdate(title: "Replace water heater", notes: "", locationId: rental))
    }

    func testTheDraftSaysWhatIsMissing() throws {
        var draft = EditJobDraft(job: try job())
        draft.title = "   "
        XCTAssertEqual(draft.titleProblem, "Give the job a title.")
        draft.title = String(repeating: "a", count: 201)
        XCTAssertNotNil(draft.titleProblem)
        draft.title = String(repeating: "a", count: 200)
        XCTAssertNil(draft.titleProblem)
        draft.notes = String(repeating: "a", count: 10_001)
        XCTAssertNotNil(draft.notesProblem)
    }

    func testAnExistingBillingAssignmentIsLeftAloneWhenEditingTheTitle() throws {
        let existing = try job()
        let billing = ServiceLocationRecord(id: home, organizationId: org, customerId: customer, label: "Accounts",
                                            kind: "billing", address: "10 Test Street", notes: nil, coordinates: nil,
                                            gateCode: nil, alarmCode: nil, dogOnSite: nil, parking: nil, createdAt: "", updatedAt: "")
        let addresses = EditJob.Addresses(locations: [billing], lock: nil, currentID: existing.locationId)
        var draft = EditJobDraft(job: existing)
        draft.title = "Inspection"
        XCTAssertNotNil(addresses.currentBilling)
        XCTAssertFalse(addresses.canChange(to: home))
        XCTAssertNil(draft.update.locationId)
        XCTAssertEqual(existing.applying(draft.update).locationId, home)
    }

    func testUpdateSendsOnlyTheSetFieldsToTheJobsOwnRoute() async throws {
        let client = api([.init(200, jobJSON(title: "Replace water heater"))])
        let updated = try await client.updateFieldJob(jobID, request: .init(title: "Replace water heater"))
        XCTAssertEqual(updated.title, "Replace water heater")
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/v1/jobs/\(jobID)")
        XCTAssertEqual(URLProtocolFixture.recorded.first?.method, "POST")
        XCTAssertEqual(try sentBody() as? [String: String], ["title": "Replace water heater"], "Strict server schema: no extra keys")
    }

    func testTakingTheTechOffSendsNullAndWhoHadIt() async throws {
        _ = try await api([.init(200, jobJSON())]).assignFieldJob(jobID, request: .init(userId: nil, expected: .user(actor)))
        let body = try sentBody()
        XCTAssertTrue(body["userId"] is NSNull)
        XCTAssertEqual(body["expectedAssigneeId"] as? String, actor)
    }

    func testClearingTheTimeSendsNullAndTheTimeItHad() async throws {
        let booked = try job(scheduledFor: "2026-12-28T15:00:00Z")
        _ = try await api([.init(200, jobJSON())]).scheduleFieldJob(jobID, request: JobScheduleSelection.clearRequest(for: booked))
        let body = try sentBody()
        XCTAssertTrue(body["scheduledFor"] is NSNull)
        XCTAssertEqual(body["expectedPriorScheduledFor"] as? String, "2026-12-28T15:00:00Z")
        XCTAssertEqual(Set(body.keys), ["scheduledFor", "expectedPriorScheduledFor"])
    }

    func testClearTheTimeShowsOnlyBeforeATechIsSent() throws {
        let time = "2026-12-28T15:00:00Z"
        XCTAssertTrue(JobScheduleSelection.canClear(try job(scheduledFor: time)))
        XCTAssertFalse(JobScheduleSelection.canClear(try job()))
        for status in ["dispatched", "en_route", "in_progress", "completed", "canceled"] {
            XCTAssertFalse(JobScheduleSelection.canClear(try job(status: status, scheduledFor: time)), status)
        }
    }

    func testEditJobShowsUntilTheJobIsClosed() {
        for status in ["scheduled", "dispatched", "en_route", "arrived", "in_progress", "paused"] {
            XCTAssertTrue(EditJob.canOffer(status: status, canEdit: true), status)
            XCTAssertFalse(EditJob.canOffer(status: status, canEdit: false), status)
        }
        XCTAssertFalse(EditJob.canOffer(status: "completed", canEdit: true))
        XCTAssertFalse(EditJob.canOffer(status: "canceled", canEdit: true))
    }

    func testTheAddressStaysOnceItIsOnPaper() {
        XCTAssertNil(EditJob.addressLock(estimateID: nil, hasEstimates: false, hasInvoices: false, isOffline: false))
        XCTAssertEqual(EditJob.addressLock(estimateID: "e", hasEstimates: false, hasInvoices: false, isOffline: false), EditJob.onPaper)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: true, hasInvoices: false, isOffline: true), EditJob.onPaper)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: false, hasInvoices: true, isOffline: false), EditJob.onPaper)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: false, hasInvoices: false, isOffline: true), EditJob.needsSignal)
    }

    func testAnAddressWaitsForBothDocumentListsAndTheCustomerLocations() {
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: nil, hasInvoices: false, isOffline: false), EditJob.checking)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: false, hasInvoices: nil, isOffline: false), EditJob.checking)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: false, hasInvoices: false, isOffline: false,
                                          locationsReady: false), EditJob.checking)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: false, hasInvoices: false, isOffline: false,
                                          failed: true), EditJob.readFailed)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: nil, hasInvoices: false, isOffline: false,
                                          permitted: false), EditJob.cannotCheck)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: nil, hasInvoices: true, isOffline: false,
                                          locationsReady: false, failed: true), EditJob.onPaper)
        XCTAssertEqual(EditJob.addressLock(estimateID: nil, hasEstimates: nil, hasInvoices: nil, isOffline: true,
                                          locationsReady: false, failed: true), EditJob.needsSignal)
    }

    func testRefusalsUseTheOfficesWords() {
        func refused(_ code: String) -> Problem { Problem(title: "Conflict", status: 409, detail: "server words", code: code) }
        XCTAssertEqual(EditJob.refusal(refused("job_address_on_paper")), EditJob.onPaper)
        XCTAssertNotEqual(EditJob.refusal(refused("job_closed")), "server words")
        XCTAssertEqual(EditJob.refusal(refused("something_new")), "server words")
        XCTAssertEqual(JobAssignmentRefusal.message(for: refused("job_underway")), JobAssignmentRefusal.underway)
        XCTAssertNotEqual(JobScheduleSelection.clearRefusal(refused("job_underway")), "server words")
    }

    func testAnEditMadeWithoutSignalShowsAtOnceAndIsSentAsTheOfflineCommand() async throws {
        let box = outbox()
        let entry = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Replace water heater", notes: "")), policyVersion: 3))
        let shown = box.applyingEdits(to: try job())
        XCTAssertEqual(shown.title, "Replace water heater")
        XCTAssertNil(shown.notes)
        XCTAssertEqual(shown.locationId, home)
        XCTAssertTrue(box.holdsEdit(of: jobID))

        let relaunched = outbox()
        XCTAssertEqual(relaunched.pending.map(\.command), ["jobs.update"])

        let reply = "{\"outcomes\":[{\"commandId\":\"\(entry.id)\",\"status\":\"applied\",\"result\":{}}]}"
        await box.drain(api: api([.init(200, reply)]), useCommandEndpoint: true)
        let commands = try XCTUnwrap(try sentBody()["commands"] as? [[String: Any]])
        XCTAssertEqual(commands[0]["command"] as? String, "jobs.update")
        XCTAssertEqual(commands[0]["payload"] as? [String: String], ["jobId": jobID, "title": "Replace water heater", "notes": ""])
        XCTAssertFalse(box.holdsEdit(of: jobID))
    }

    func testAnEditReplaysThroughTheJobsRouteAndARefusedOneNoLongerShows() async throws {
        let box = outbox()
        box.enqueue(.edit(.init(jobId: jobID, title: "Replace water heater")), policyVersion: 3)
        let refusal = "{\"title\":\"Conflict\",\"status\":409,\"detail\":\"cannot edit job in status completed\",\"code\":\"job_closed\",\"category\":\"conflict\"}"
        await box.drain(api: api([.init(409, refusal)]), useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/v1/jobs/\(jobID)")
        XCTAssertEqual(try sentBody() as? [String: String], ["title": "Replace water heater"])
        XCTAssertEqual(box.needsReview.count, 1)
        XCTAssertEqual(box.applyingEdits(to: try job()).title, "Repair")
    }

    func testHeldJobEditsCannotOvertakeANewerSaveWhileReviewIsOpen() async throws {
        let box = outbox()
        let refusal = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "First")), policyVersion: 3))
        let earlier = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Earlier")), policyVersion: 3))
        box.markRejectedForTesting(refusal.id, reason: "Review the job")
        XCTAssertTrue(box.holdsEdit(of: jobID))
        XCTAssertFalse(box.holdsEdit(of: "another-job"))
        let latest = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Latest")), policyVersion: 3))
        XCTAssertEqual(latest.state, .held)
        XCTAssertEqual(box.applyingEdits(to: try job()).title, "Latest")
        let api = api([.init(200, jobJSON(title: "Earlier")), .init(200, jobJSON(title: "Latest"))])
        await box.drain(api: api, useCommandEndpoint: false)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty, "The earlier change is waiting for review")
        let reopened = outbox()
        XCTAssertTrue(reopened.holdsEdit(of: jobID))
        reopened.dismiss(refusal)
        XCTAssertEqual(reopened.pending.map(\.id), [earlier.id, latest.id])
        await reopened.drain(api: api, useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
        guard URLProtocolFixture.recorded.count == 2 else { return }
        XCTAssertEqual(try sentBody(0)["title"] as? String, "Earlier")
        XCTAssertEqual(try sentBody(1)["title"] as? String, "Latest")
    }

    func testANewEditWaitsEvenWhenTheOnlyOlderEditIsRefused() throws {
        let box = outbox()
        let refusal = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Earlier")), policyVersion: 3))
        box.markRejectedForTesting(refusal.id, reason: "Review the job")
        XCTAssertTrue(box.holdsEdit(of: jobID))
        XCTAssertEqual(box.applyingEdits(to: try job()).title, "Repair")
        let later = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Latest")), policyVersion: 3))
        XCTAssertEqual(later.state, .held)
        box.retry(refusal)
        XCTAssertEqual(box.pending.map(\.id), [refusal.id, later.id])
    }

    func testListsShowTheLatestWaitingTitleAcrossRefreshAndRelaunchButNeverCacheItAsConfirmed() async throws {
        let box = outbox()
        let listed = try JSONDecoder().decode(Job.self, from: Data(jobJSON().utf8))
        let store = Store { _ in ([listed], []) }
        store.cache = WorkspaceCache(directory: directory.appendingPathComponent("cache"))
        store.bindCache(actorID: actor, organizationID: org, edits: box)
        let client = api([])
        await store.refresh(client)
        let first = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Earlier")), policyVersion: 3))
        XCTAssertEqual(store.jobs.first?.title, "Earlier")
        let later = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Latest")), policyVersion: 3))
        box.enqueue(.edit(.init(jobId: jobID, notes: "A separate note")), policyVersion: 3)
        XCTAssertEqual(store.jobs.first?.title, "Latest")
        await store.refresh(client)
        XCTAssertEqual(store.jobs.first?.title, "Latest")
        XCTAssertEqual(store.cache.load(actorID: actor, organizationID: org)?.jobs.first?.title, "Repair")

        let relaunched = Store()
        relaunched.cache = store.cache
        let reopened = outbox()
        relaunched.bindCache(actorID: actor, organizationID: org, edits: reopened)
        XCTAssertEqual(relaunched.jobs.first?.title, "Latest")
        reopened.markRejectedForTesting(first.id, reason: "Check the customer")
        XCTAssertEqual(relaunched.jobs.first?.title, "Latest", "Held work is still on this phone")
        reopened.dismiss(later)
        XCTAssertEqual(relaunched.jobs.first?.title, "Repair", "A rejected title stays in Review")

        store.invalidate()
        store.bindCache(actorID: "another-person", organizationID: org, edits: box)
        await store.refresh(client)
        XCTAssertEqual(store.jobs.first?.title, "Repair")
        box.enqueue(.edit(.init(jobId: jobID, title: "Private")), policyVersion: 3)
        XCTAssertEqual(store.jobs.first?.title, "Repair")
    }

    func testDeliveredEditStaysWhenALaterTitleIsRejectedBeforeAnotherRefresh() async throws {
        for commands in [false, true] {
            let box = outbox()
            var detail = JobDetailRecord(confirmed: try job())
            let subscription = box.deliveredEdits.sink { [actor, org] entry in
                detail.accept(entry, actorID: actor, organizationID: org)
            }
            defer { subscription.cancel() }
            let listed = try JSONDecoder().decode(Job.self, from: Data(jobJSON().utf8))
            let store = Store { _ in ([listed], []) }
            store.cache = WorkspaceCache(directory: directory.appendingPathComponent("cache-\(commands)"))
            store.bindCache(actorID: actor, organizationID: org, edits: box)
            await store.refresh(api([]))
            let saved = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Saved", notes: "")), policyVersion: 3))
            let rejected = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Declined", notes: "New note")), policyVersion: 3))
            XCTAssertEqual(store.jobs.first?.title, "Declined")
            XCTAssertEqual(store.confirmedJob(jobID)?.title, "Repair")
            XCTAssertEqual(detail.shown(in: box)?.title, "Declined")
            XCTAssertEqual(detail.shown(in: box)?.notes, "New note")
            XCTAssertEqual(detail.confirmed, try job())
            let reply = #"{"outcomes":[{"commandId":"\#(saved.id)","status":"applied","result":{}},{"commandId":"\#(rejected.id)","status":"rejected","category":"conflict"}]}"#
            let replies: [URLProtocolFixture.Reply] = commands ? [.init(200, reply)] : [
                .init(200, jobJSON(title: "Saved")), .init(409, #"{"title":"Job changed","status":409}"#)
            ]
            await box.drain(api: api(replies), useCommandEndpoint: commands)
            XCTAssertEqual(box.lastSyncSent, 1)
            XCTAssertEqual(store.jobs.first?.title, "Saved")
            XCTAssertEqual(detail.shown(in: box)?.title, "Saved")
            XCTAssertNil(detail.shown(in: box)?.notes)
            box.dismiss(rejected)
            XCTAssertEqual(store.jobs.first?.title, "Saved")
            XCTAssertEqual(detail.shown(in: box)?.title, "Saved")
            XCTAssertNil(detail.shown(in: box)?.notes)
        }
    }

    func testDetailDropsUnsentChangesOnRefusalOrDismissalAndKeepsSeparateWorkspacesSeparate() throws {
        let box = outbox()
        let server = try job()
        var detail = JobDetailRecord(confirmed: server)
        let edit = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Pending", notes: "New note")), policyVersion: 3))
        XCTAssertEqual(detail.shown(in: box)?.title, "Pending")
        detail.accept(edit, actorID: "another-person", organizationID: org)
        detail.accept(edit, actorID: actor, organizationID: "another-company")
        XCTAssertEqual(detail.confirmed, server)
        box.markRejectedForTesting(edit.id, reason: "Review")
        XCTAssertEqual(detail.shown(in: box), server)
        let later = try XCTUnwrap(box.enqueue(.edit(.init(jobId: jobID, title: "Held", notes: "")), policyVersion: 3))
        XCTAssertEqual(detail.shown(in: box)?.title, "Held")
        XCTAssertNil(detail.shown(in: box)?.notes)
        box.dismiss(later)
        XCTAssertEqual(detail.shown(in: box), server)
        box.dismiss(edit)
        XCTAssertEqual(detail.shown(in: box), server)
    }

    func testEditJobSitsAfterAssignInTheJobsMenu() {
        let groups = JobMenu.groups(.init(transitions: ["dispatched"], canSchedule: true, canAssign: true, canEditDetails: true))
        XCTAssertEqual(groups.first, [.transition("dispatched"), .schedule, .assign, .editDetails])
    }
}
