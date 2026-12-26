import XCTest
@testable import Thorbis

/// A new estimate without signal: it waits on this phone, opens like any other draft, goes after the
/// job and the customer it is for, and an earlier try is found instead of made again.
@MainActor
final class NewEstimateWithoutSignalTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let customer = "019f0000-0000-7000-8000-0000000000c1"
    private let jobID = "019f0000-0000-7000-8000-0000000000d1"
    private let item = "019f0000-0000-7000-8000-0000000000e1"
    /// The ids the server gives by itself.
    private let serverJob = "019f0000-0000-7000-8000-00000000d001"
    private let serverEstimate = "019f0000-0000-7000-8000-00000000e001"
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("estimate-without-signal-\(UUID().uuidString)")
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

    private func api(_ replies: [URLProtocolFixture.Reply], for box: FieldOutbox) -> APIClient {
        let api = APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
        api.waiting = box.waitingRecords
        box.onWaitingRecords = { [weak api] in api?.waiting = $0 }
        return api
    }

    private func request(job: String? = nil, title: String = "Compressor replacement") -> FieldEstimateCreate {
        FieldEstimateCreate(customerId: customer, title: title, lines: [
            FieldEstimateLineInput(description: "Compressor", quantity: 1, unitPrice: .init(amount: 97_000, currency: "USD"),
                                   source: .priceBookSelection(itemID: item, revision: 3), group: "material", showToCustomer: false),
            FieldEstimateLineInput(description: "Labor", quantity: 2, unitPrice: .init(amount: 14_500, currency: "USD"), source: .manual, group: "work"),
        ], jobId: job)
    }

    private func estimate(_ id: String, title: String = "Compressor replacement", by person: String? = nil, changedAfter: TimeInterval = 0) -> String {
        let now = Date()
        return #"""
        {"id":"\#(id)","organizationId":"\#(org)","customerId":"\#(customer)","createdByUserId":"\#(person ?? actor)","status":"draft","title":"\#(title)",
        "lines":[{"id":"l1","description":"Compressor","quantity":1,"unitPrice":{"amount":97000,"currency":"USD"},"group":"material","showToCustomer":false,
        "source":{"kind":"price_book","priceBookItemId":"\#(item)","priceBookRevision":3}},
        {"id":"l2","description":"Labor","quantity":2,"unitPrice":{"amount":14500,"currency":"USD"},"group":"work","source":{"kind":"manual"}}],
        "createdAt":"\#(WaitingRecords.stamp(now))","updatedAt":"\#(WaitingRecords.stamp(now.addingTimeInterval(changedAfter)))"}
        """#
    }
    private func link(_ estimate: String) -> String {
        #"{"id":"019f0000-0000-7000-8000-00000000f001","jobId":"\#(jobID)","estimateId":"\#(estimate)","linkedAt":"\#(WaitingRecords.stamp(Date()))"}"#
    }
    private func answer(_ entry: OutboxEntry, _ result: String) -> URLProtocolFixture.Reply {
        .init(200, #"{"outcomes":[{"commandId":"\#(entry.id)","status":"applied","result":\#(result)}]}"#)
    }
    private var calls: [String] { URLProtocolFixture.recorded.map { "\($0.method ?? "") \($0.url?.path ?? "")" } }
    private func body(_ index: Int) throws -> [String: Any] {
        let data = try XCTUnwrap(URLProtocolFixture.recorded[index].body)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func command(_ index: Int) throws -> [String: Any] { try XCTUnwrap((body(index)["commands"] as? [[String: Any]])?.first) }

    // MARK: While it waits

    func testItOpensAsADraftInItsListsAndOnItsJob() async throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        let kept = try XCTUnwrap(box.keepEstimate(request(job: jobID), key: key, policyVersion: 3, since: nil))
        XCTAssertEqual(kept.id, key)
        XCTAssertEqual(kept.status, "draft")
        XCTAssertEqual(paperLinesTotal(kept.lines), 126_000)
        XCTAssertEqual(box.entries.first?.summary, "New estimate Compressor replacement")
        XCTAssertEqual(box.waitingRecords.estimates(forJob: jobID).map(\.id), [key])
        XCTAssertTrue(box.waitingRecords.estimates(forJob: serverJob).isEmpty)
        XCTAssertEqual(box.waitingRecords.mark(for: key), "Waiting to send")

        let api = api([.init(200, #"{"items":[\#(estimate(serverEstimate))]}"#), .init(200, #"{"items":[]}"#)], for: box)
        let opened = try await api.fieldEstimate(key)
        XCTAssertEqual(opened.lines.map(\.description), ["Compressor", "Labor"])
        XCTAssertEqual(opened.createdByUserId, actor)
        XCTAssertTrue(calls.isEmpty, "The server is never asked about it")
        let listed = try await api.fieldEstimates()
        XCTAssertEqual(listed.map(\.id), [key, serverEstimate])
        let theirs = try await api.fieldEstimates(customerID: customer)
        XCTAssertEqual(theirs.map(\.id), [key])
    }

    func testTheJobsOwnListStaysTheServers() async throws {
        let box = outbox()
        _ = box.keepEstimate(request(job: jobID), key: TimeOrderedUUID.string(), policyVersion: 3, since: nil)
        let links = try await api([.init(200, #"{"items":[]}"#)], for: box).fieldJobEstimateLinks(jobID)
        XCTAssertTrue(links.isEmpty, "The customer signs what is read out of this list")
    }

    func testItCantBeSentToTheCustomerBeforeThorbisHasIt() async throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        _ = box.keepEstimate(request(), key: key, policyVersion: 3, since: nil)
        let api = api([], for: box)
        do {
            _ = try await api.sendFieldEstimate(key, expectedRevisionNumber: 0)
            XCTFail("The server doesn't have it")
        } catch { XCTAssertTrue(error.isConnectivityFailure) }
        XCTAssertTrue(calls.isEmpty)
    }

    func testAQueueWithAnEstimateIsReadBackAfterARestart() throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        _ = box.keepEstimate(request(job: jobID), key: key, policyVersion: 3, since: nil)
        let again = outbox()
        XCTAssertEqual(again.entries, box.entries)
        guard case .newEstimate(let payload)? = again.entries.first?.action else { return XCTFail("Not kept") }
        XCTAssertEqual(payload.request, request(job: jobID))
    }

    // MARK: Sending

    func testOneWithoutAJobIsMadeUnderItsOwnId() async throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        _ = box.keepEstimate(request(), key: key, policyVersion: 3, since: nil)
        let entry = try XCTUnwrap(box.entries.first)

        await box.drain(api: api([answer(entry, estimate(key))], for: box), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(try command(0)["command"] as? String, "estimates.create")
        XCTAssertEqual(try command(0)["commandId"] as? String, key)
        let payload = try XCTUnwrap(try command(0)["payload"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["customerId", "title", "lines", "automaticTaxLines"])
        XCTAssertEqual(payload["automaticTaxLines"] as? String, "excluded")
        XCTAssertNil(URLProtocolFixture.recorded[0].header("X-Thorbis-Automatic-Tax-Lines"))
        let lines = try XCTUnwrap(payload["lines"] as? [[String: Any]])
        XCTAssertEqual((lines.first?["source"] as? [String: Any])?["priceBookRevision"] as? Int, 3)
        XCTAssertEqual(lines.last?["group"] as? String, "work")
    }

    func testOneForAJobGoesOnThatJobAndIsFollowedToItsOwnId() async throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        _ = box.keepEstimate(request(job: jobID), key: key, policyVersion: 3, since: nil)
        let entry = try XCTUnwrap(box.entries.first)

        let api = api([answer(entry, link(serverEstimate)), .init(200, estimate(serverEstimate))], for: box)
        await box.drain(api: api, useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(try command(0)["command"] as? String, "jobs.createRelatedEstimate")
        let payload = try XCTUnwrap(try command(0)["payload"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["jobId", "title", "lines", "automaticTaxLines"], "The job says whose it is")
        XCTAssertEqual(payload["automaticTaxLines"] as? String, "excluded")
        XCTAssertNil(URLProtocolFixture.recorded[0].header("X-Thorbis-Automatic-Tax-Lines"))
        XCTAssertEqual(box.waitingRecords.current(key), serverEstimate, "The answer is the estimate's place on the job, not the estimate")
        let opened = try await api.fieldEstimate(key)
        XCTAssertEqual(calls.last, "GET /v1/estimates/\(serverEstimate)")
        XCTAssertEqual(opened.id, key, "The screen that opened it here keeps the id it knows")
    }

    func testItGoesAfterTheJobItIsForAndNamesItRightly() async throws {
        let box = outbox()
        let job = try XCTUnwrap(box.keepJob(FieldJobCreate(customerId: customer, title: "AC not cooling"), key: TimeOrderedUUID.string(), policyVersion: 3, since: nil))
        _ = box.keepEstimate(request(job: job.id), key: TimeOrderedUUID.string(), policyVersion: 3, since: nil)
        let now = WaitingRecords.stamp(Date())
        let made = #"{"id":"\#(serverJob)","organizationId":"\#(org)","customerId":"\#(customer)","title":"AC not cooling","status":"scheduled","createdAt":"\#(now)","updatedAt":"\#(now)"}"#

        await box.drain(api: api([.init(201, made), .init(201, estimate(serverEstimate))], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["POST /v1/jobs", "POST /v1/estimates"])
        XCTAssertEqual(try body(1)["jobId"] as? String, serverJob)
        XCTAssertEqual(try body(1)["customerId"] as? String, customer)
    }

    func testARefusedJobKeepsItsEstimateAndTakesItAlongWhenDiscarded() async throws {
        let box = outbox()
        let job = try XCTUnwrap(box.keepJob(FieldJobCreate(customerId: customer, title: "AC not cooling"), key: TimeOrderedUUID.string(), policyVersion: 3, since: nil))
        _ = box.keepEstimate(request(job: job.id), key: TimeOrderedUUID.string(), policyVersion: 3, since: nil)

        await box.drain(api: api([.init(403, #"{"title":"Forbidden","detail":"no"}"#)], for: box), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.map(\.isRefused), [true, false])
        XCTAssertEqual(box.entries.last?.state, .held)
        XCTAssertEqual(box.entries.inFront(of: box.entries[1])?.id, job.id)
        box.dismiss(box.entries[0])
        XCTAssertTrue(box.entries.isEmpty)
    }

    // MARK: What an earlier try had saved

    func testATryThatWasSavedOnTheJobIsFoundThere() async throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        _ = box.keepEstimate(request(job: jobID), key: key, policyVersion: 3, since: Date())
        let other = "019f0000-0000-7000-8000-00000000e002"

        await box.drain(api: api([
            .init(200, #"{"items":[\#(link(other)),\#(link(serverEstimate))]}"#),
            .init(200, estimate(other, title: "Duct cleaning")), .init(200, estimate(serverEstimate)),
        ], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["GET /v1/jobs/\(jobID)/estimates", "GET /v1/estimates/\(other)", "GET /v1/estimates/\(serverEstimate)"], "Nothing was made again")
        XCTAssertEqual(box.waitingRecords.current(key), serverEstimate)
    }

    func testSomeoneElsesEstimateIsNotTakenForThisOne() async throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        _ = box.keepEstimate(request(), key: key, policyVersion: 3, since: Date())

        await box.drain(api: api([
            .init(404), .init(200, #"{"items":[\#(estimate(serverEstimate, by: "019f0000-0000-7000-8000-000000000012"))]}"#), .init(201, estimate(key)),
        ], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["GET /v1/estimates/\(key)", "GET /v1/estimates", "POST /v1/estimates"])
        XCTAssertEqual(URLProtocolFixture.recorded[2].header("Idempotency-Key"), key)
        XCTAssertEqual(URLProtocolFixture.recorded[2].header("X-Thorbis-Automatic-Tax-Lines"), "excluded")
        XCTAssertNil(try body(2)["automaticTaxLines"], "The REST fallback keeps its original JSON shape")
    }

    func testAQueuedManualTaxFilingFeeStaysExemptInBothCommandPayloadsAfterRestart() throws {
        struct Submitted: Encodable {
            let saved: NewEstimatePayload
            func encode(to encoder: Encoder) throws { try saved.encodeCommand(to: encoder) }
        }
        let lines = [
            FieldEstimateLineInput(description: "Repair", quantity: 1, unitPrice: .init(amount: 10_000, currency: "USD"), source: .manual),
            FieldEstimateLineInput(description: "County tax filing fee", quantity: 1, unitPrice: .init(amount: 1_000, currency: "USD"),
                                   source: .manual, taxable: false),
        ]
        let site = "019f0000-0000-7000-8000-000000000088"
        for job in [nil, jobID] {
            let original = FieldEstimateCreate(customerId: customer, title: "Inspection", lines: lines,
                                               locationId: site, jobId: job)
            let stored = try JSONEncoder().encode(NewEstimatePayload(original))
            let restored = try JSONDecoder().decode(NewEstimatePayload.self, from: stored)
            XCTAssertEqual(restored.request, original)
            let data = try JSONEncoder().encode(Submitted(saved: restored))
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(payload["automaticTaxLines"] as? String, "excluded")
            XCTAssertEqual(payload["jobId"] as? String, job)
            XCTAssertEqual(payload["locationId"] as? String, job == nil ? site : nil)
            XCTAssertEqual(payload["customerId"] as? String, job == nil ? customer : nil)
            let submitted = try XCTUnwrap(payload["lines"] as? [[String: Any]])
            XCTAssertEqual(submitted.map { $0["description"] as? String }, ["Repair", "County tax filing fee"])
            XCTAssertEqual(submitted.map { ($0["unitPrice"] as? [String: Any])?["amount"] as? Int }, [10_000, 1_000])
            XCTAssertEqual(submitted.map { $0["taxable"] as? Bool }, [nil, false])
        }
    }

    func testAnEarlierTryWithOtherLinesIsLeftToThePerson() async throws {
        let box = outbox(), key = TimeOrderedUUID.string()
        _ = box.keepEstimate(request(title: "Compressor and coil"), key: key, policyVersion: 3, since: Date())
        await box.drain(api: api([.init(200, estimate(key))], for: box), useCommandEndpoint: false)
        XCTAssertEqual(box.entries.first?.state, .rejected(FieldOutbox.earlierEstimateWords))

        let changedSince = outbox()
        changedSince.retry(try XCTUnwrap(changedSince.entries.first))
        await changedSince.drain(api: api([.init(200, estimate(key, changedAfter: 600))], for: changedSince), useCommandEndpoint: false)
        XCTAssertTrue(changedSince.entries.isEmpty, "The office has worked on it since: it is there, and theirs to keep")
    }

    /// A line of a kind this app can't send is never kept, so the queue on disk can always be read.
    func testALineOfAnUnknownKindIsNotKept() {
        let line = FieldEstimateLineInput(description: "Compressor", quantity: 1, unitPrice: .init(amount: 97_000, currency: "USD"), source: .unsupported("bundle"))
        let box = outbox()
        XCTAssertNil(box.keepEstimate(FieldEstimateCreate(customerId: customer, title: "Compressor", lines: [line]), key: TimeOrderedUUID.string(), policyVersion: 3, since: nil))
        XCTAssertTrue(box.entries.isEmpty)
    }
}
