import XCTest
@testable import Thorbis

/// The job's Activity from the server's audit trail: the words, who did it, and what can be undone.
@MainActor
final class JobTrailTests: XCTestCase {
    private let jobID = "00000000-0000-4000-8000-000000000001"
    private let auditID = "00000000-0000-4000-8000-000000000009"
    private let me = "00000000-0000-4000-8000-00000000000a"
    private let jorge = "00000000-0000-4000-8000-00000000000b"

    private var people: TeamNames { TeamNames(me: me, myName: "Ramon Marlowe", known: [jorge: "Jorge Alvarez"]) }

    private func item(_ action: String, _ description: String = "", actor: String? = nil, actorType: String = "user",
                      changes: [RecordActivityChange] = [], compensates: String? = nil) -> RecordActivityItem {
        RecordActivityItem(id: "e1", action: action, description: description, actorType: actorType,
                           occurredAt: "2026-12-20T15:00:00.000Z", actorUserId: actor, changes: changes,
                           compensatesActivityId: compensates)
    }

    // MARK: Names

    func testANameIsPrintedOnlyWhenThisPhoneKnowsIt() {
        XCTAssertEqual(people.who(me), "You")
        XCTAssertEqual(people.name(me), "Ramon Marlowe")
        XCTAssertEqual(people.who(jorge), "Jorge Alvarez")
        XCTAssertNil(people.who("00000000-0000-4000-8000-00000000000c"))
        XCTAssertNil(people.name(nil))
        XCTAssertNil(people.name(""))
    }

    func testANoteCarriesItsWritersNameWhenTheServerSendsIt() throws {
        let named = #"{"id":"n1","organizationId":"o1","jobId":"j1","authorUserId":"u1","body":"Gate is open","createdAt":"2026-12-20T15:00:00Z","authorName":"Jorge Alvarez"}"#
        let older = #"{"id":"n1","organizationId":"o1","jobId":"j1","authorUserId":"u1","body":"Gate is open","createdAt":"2026-12-20T15:00:00Z"}"#
        XCTAssertEqual(try JSONDecoder().decode(JobNoteRecord.self, from: Data(named.utf8)).authorName, "Jorge Alvarez")
        XCTAssertNil(try JSONDecoder().decode(JobNoteRecord.self, from: Data(older.utf8)).authorName)
    }

    // MARK: Words

    func testStepsUseTheAppsOwnWords() {
        func title(_ description: String) -> String? { JobTrail.line(item("job.progressed", description), people: people)?.title }
        XCTAssertEqual(title("Job moved from scheduled to dispatched"), "Dispatched")
        XCTAssertEqual(title("Job moved from dispatched to en_route"), "En route")
        XCTAssertEqual(title("Job moved from en_route to arrived (arrival: gps)"), "Arrived")
        XCTAssertEqual(title("Job moved from arrived to in_progress"), "Work started")
        XCTAssertEqual(title("Job moved from paused to in_progress"), "Work resumed")
        XCTAssertEqual(title("Job moved from in_progress to paused"), "Paused")
        XCTAssertEqual(JobTrail.line(item("job.completed", "Job marked complete"), people: people)?.title, "Completed")
        XCTAssertEqual(JobTrail.line(item("job.canceled", "job canceled"), people: people)?.step, "Canceled")
        // A sentence this app has never seen is shown as the server wrote it.
        XCTAssertEqual(title("Job was moved"), "Job was moved")
    }

    func testAMoveSaysWhereItWentAndWhereItWas() throws {
        let from = "2026-12-20T15:00:00.000Z", to = "2026-12-22T18:30:00.000Z"
        let was = try XCTUnwrap(JobFiltering.date(from)).weekdayStampLabel
        let now = try XCTUnwrap(JobFiltering.date(to)).weekdayStampLabel
        let first = JobTrail.line(item("job.scheduled", changes: [.init(field: "scheduledFor", from: "", to: to)]), people: people)
        XCTAssertEqual(first, JobTrailLine(title: "Scheduled for \(now)", kind: "schedule"))
        let moved = JobTrail.line(item("job.scheduled", changes: [.init(field: "scheduledFor", from: from, to: to)]), people: people)
        XCTAssertEqual(moved, JobTrailLine(title: "Moved to \(now)", kind: "schedule", detail: "Was \(was)"))
        let undone = JobTrail.line(item("job.scheduled", changes: [.init(field: "scheduledFor", from: to, to: from)], compensates: "e0"), people: people)
        XCTAssertEqual(undone, JobTrailLine(title: "Put back to \(was)", kind: "schedule", detail: "Was \(now)"))
        let cleared = JobTrail.line(item("job.unscheduled", changes: [.init(field: "scheduledFor", from: from, to: "")]), people: people)
        XCTAssertEqual(cleared, JobTrailLine(title: "Visit time cleared", kind: "schedule", detail: "Was \(was)"))
    }

    func testAnAssignmentNamesThePerson() {
        func title(_ action: String, from: String = "", to: String) -> String? {
            JobTrail.line(item(action, changes: [.init(field: "assignedToUserId", from: from, to: to)]), people: people)?.title
        }
        XCTAssertEqual(title("job.assigned", to: jorge), "Assigned to Jorge Alvarez")
        XCTAssertEqual(title("job.assigned", to: me), "Assigned to you")
        XCTAssertEqual(title("job.assigned", to: "someone"), "Technician assigned")
        XCTAssertEqual(title("job.unassigned", from: jorge, to: ""), "Jorge Alvarez taken off the job")
        XCTAssertEqual(title("job.unassigned", from: "someone", to: ""), "Technician taken off the job")
    }

    func testEntriesShownAnotherWayAreLeftOut() {
        for action in ["job.note_added", "job.photo_added", "media.registered", "estimate.approved", "payment.recorded", "invoice.issued"] {
            XCTAssertNil(JobTrail.line(item(action, "x"), people: people), action)
        }
        XCTAssertEqual(JobTrail.moneyLine(item("payment.recorded", "Payment of $120.00 recorded"))?.title, "Payment of $120.00 recorded")
        XCTAssertEqual(JobTrail.moneyLine(item("invoice.issued", "Invoice issued"))?.title, "Invoice issued")
        XCTAssertNil(JobTrail.moneyLine(item("invoice.lines_updated", "Invoice lines updated")))
    }

    func testRefundsAndDisputesAreToldWithTheirOwnMark() {
        for action in ["payment.refunded", "payment.partially_refunded", "payment.refund_requested", "payment.refund_refused", "payment.refund_failed"] {
            XCTAssertEqual(JobTrail.moneyLine(item(action, "Refund of $25.00 sent to Stripe"))?.kind, "refund", action)
        }
        for action in ["payment.disputed", "payment.dispute_closed"] {
            XCTAssertEqual(JobTrail.moneyLine(item(action, "Dispute of $25.00 won. The money stays with you"))?.kind, "dispute", action)
        }
        // Both still open the payment they are about.
        for kind in ["payment", "refund", "dispute"] {
            XCTAssertEqual(ActivityDestinationMapping.destination(for: ActivityFeedSubject(kind: kind, subjectID: "p1", jobID: "j1", invoiceID: "i1")),
                           .payment(invoiceID: "i1", paymentID: "p1"), kind)
        }
    }

    func testWhoDidItIsSaidOnlyForPeople() {
        XCTAssertEqual(JobTrail.who(item("job.progressed", actor: jorge), people: people), "Jorge Alvarez")
        XCTAssertEqual(JobTrail.who(item("job.progressed", actor: me), people: people), "You")
        XCTAssertNil(JobTrail.who(item("job.progressed", actor: jorge, actorType: "automation"), people: people))
        XCTAssertEqual(JobTrail.title("Arrived", who: "You"), "Arrived \u{00B7} You")
        XCTAssertEqual(JobTrail.title("Arrived", who: nil), "Arrived")
    }

    func testStampsFillInOnlyTheStepsTheTrailDoesNotTell() {
        let now = Date()
        let lines = [JobTrailLine(title: "Work resumed", kind: "status", step: "Work started"), JobTrailLine(title: "Assigned to you", kind: "assign")]
        let left = JobTrail.stampsLeft([("Arrived", now), ("Work started", now), ("Job created", now)], lines: lines)
        XCTAssertEqual(left.map { $0.0 }, ["Arrived", "Job created"])
        XCTAssertEqual(JobTrail.stampsLeft([("Arrived", now)], lines: []).count, 1)
    }

    // MARK: Actions

    private func activityJSON(actions: String) -> String {
        #"{"items":[{"id":"\#(auditID)","action":"job.scheduled","description":"Appointment scheduled","actorUserId":"\#(me)","actorType":"user","occurredAt":"2026-12-20T15:00:00.000Z","related":{"job":"\#(jobID)"},"changes":[{"field":"scheduledFor","from":"2026-12-20T15:00:00.000Z","to":"2026-12-22T18:30:00.000Z"},{"field":"position","from":1,"to":2}],"actions":[\#(actions)]}]}"#
    }

    private func undo(command: String = "jobs.undoReschedule", path: String? = nil, body: String? = nil) -> String {
        let path = path ?? "/v1/jobs/\(jobID)/reschedule/undo"
        let body = body ?? #"{"sourceAuditId":"\#(auditID)"}"#
        return #"{"id":"job.undoReschedule","label":"Undo reschedule","actionClass":"undo","command":"\#(command)","input":{"jobId":"\#(jobID)"},"request":{"method":"POST","path":"\#(path)","body":\#(body)},"confirmation":"none","requiresReason":false,"requiresOnline":true}"#
    }

    func testReadsTheActionAndSendsTheUndoItDescribes() async throws {
        let job = #"{"id":"\#(jobID)","organizationId":"00000000-0000-4000-8000-000000000005","customerId":"00000000-0000-4000-8000-000000000006","title":"Repair","status":"scheduled","createdAt":"2026-10-26T12:00:00Z","updatedAt":"2026-10-26T12:00:00Z"}"#
        let api = APIClient(session: URLProtocolFixture.session([.init(200, activityJSON(actions: undo())), .init(200, job)]), baseURL: "https://app.thorbis.com")

        let read = try await api.recordActivity("job", id: jobID)
        let entry = try XCTUnwrap(read.items.first)
        XCTAssertEqual(entry.actorUserId, me)
        XCTAssertEqual(entry.changes.count, 2)
        XCTAssertEqual(entry.changes.first?.to, "2026-12-22T18:30:00.000Z")
        let action = try XCTUnwrap(entry.actions.first)
        XCTAssertEqual(action.label, "Undo reschedule")
        XCTAssertTrue(action.requiresOnline)
        guard case .undoReschedule(let target, let source)? = action.step(jobID: jobID) else { return XCTFail("The undo was not understood") }

        _ = try await api.undoFieldReschedule(target, sourceAuditId: source)

        let calls = URLProtocolFixture.recorded
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].url?.path, "/v1/activity/job/\(jobID)")
        XCTAssertEqual(calls[1].method, "POST")
        XCTAssertEqual(calls[1].url?.path, action.request.path)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(calls[1].body)) as? [String: String])
        XCTAssertEqual(body, action.request.body)
    }

    func testAnActionThisAppDoesNotKnowIsNotOffered() throws {
        func step(_ json: String) throws -> RecordActivityAction.Step? {
            try JSONDecoder().decode(RecordActivityAction.self, from: Data(json.utf8)).step(jobID: jobID)
        }
        XCTAssertNotNil(try step(undo()))
        XCTAssertNil(try step(undo(command: "jobs.somethingNew")))
        // The command it knows, on another job or another route, is not sent either.
        XCTAssertNil(try step(undo(path: "/v1/jobs/00000000-0000-4000-8000-0000000000ff/reschedule/undo")))
        XCTAssertNil(try step(undo(path: "/v1/jobs/\(jobID)/cancel")))
        XCTAssertNil(try step(undo(body: "{}")))
    }

    func testAnActionInAnUnreadableShapeNeverLosesTheEntry() async throws {
        let odd = #"{"id":"payment.refund","label":"Refund","request":{"method":"POST","path":"/x","body":{"amount":12}}}"#
        let api = APIClient(session: URLProtocolFixture.session([.init(200, activityJSON(actions: odd + "," + undo()))]), baseURL: "https://app.thorbis.com")
        let read = try await api.recordActivity("job", id: jobID)
        XCTAssertEqual(read.items.count, 1)
        XCTAssertEqual(read.items.first?.actions.map(\.id), ["job.undoReschedule"])
    }
}
