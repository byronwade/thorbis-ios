import XCTest
import Combine
@testable import Thorbis

@MainActor
final class SessionControllerTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let first = "019f0000-0000-7000-8000-000000000001"
    private let second = "019f0000-0000-7000-8000-000000000002"

    private var activeSession: String {
        #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Fixture technician","email":"fixture@example.invalid","emailVerified":true},"session":{"id":"fixture-session","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":"019f0000-0000-7000-8000-000000000001","expiresAt":"2099-10-27T12:00:00.000Z"}}"#
    }

    private var inactiveSession: String {
        activeSession.replacingOccurrences(of: #""activeOrganizationId":"019f0000-0000-7000-8000-000000000001""#, with: #""activeOrganizationId":null"#)
    }

    private var oneOrganization: String {
        #"[{"id":"019f0000-0000-7000-8000-000000000001","name":"Fixture workspace"}]"#
    }

    private var catalog: String {
        #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":1,"generation":"fixture-generation"},"capabilities":["job.view","customer.view"],"resources":[],"views":[]}"#
    }

    private var features: String {
        #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{"jobs":{"enabled":true,"released":true,"entitled":true,"stage":"general"},"price_book":{"enabled":false,"released":false,"entitled":true,"stage":"internal","reason":"not_released"}}}"#
    }

    private func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "thorbis.session.tests.\(UUID().uuidString)")!
    }

    private func controller(_ replies: [URLProtocolFixture.Reply]) -> (SessionController, APIClient) {
        let api = APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
        return (SessionController(api: api, defaults: isolatedDefaults()), api)
    }

    private var readingFeatures: String {
        let enabled = #"{"enabled":true,"released":true,"entitled":true,"stage":"general"}"#
        return """
        {"organizationId":"\(first)","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{"jobs":\(enabled),"core_crm":\(enabled),"invoicing":\(enabled),"estimates":\(enabled)}}
        """
    }

    private func recheck(_ session: SessionController, catalog: String) async {
        URLProtocolFixture.setRoutes([
            "/api/auth/get-session": .init(200, activeSession),
            "/v1/query/catalog": .init(200, catalog),
            "/v1/features": .init(200, readingFeatures)
        ])
        await session.revalidate()
        XCTAssertEqual(session.phase, .ready)
    }

    private func waitForRequests(_ paths: Set<String>) async throws {
        for _ in 0..<200 {
            if paths.isSubset(of: Set(URLProtocolFixture.recorded.compactMap { $0.url?.path })) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected simultaneous requests for \(paths)")
    }

    func testCloseoutKeepsAnAmbiguousAttemptWhenAnotherDeviceSavesTheSameText() async throws {
        let writer = catalog.replacingOccurrences(of: "customer.view", with: "job.note")
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, writer), .init(200, readingFeatures)
        ])
        await session.restore()
        let job = "019f0000-0000-7000-8000-0000000000a1"
        let path = "/v1/jobs/\(job)/notes"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = FieldOutbox(directory: dir, defaults: isolatedDefaults())
        box.bind(actorID: actor, organizationID: first)
        for cancel in [false, true] {
            let body = cancel ? "Valve installed" : "Valve ordered"
            let gate = cancel ? URLProtocolFixture.Gate() : nil
            let oldID = UUID().uuidString.lowercased()
            let recent = ISO8601DateFormatter().string(from: Date())
            let earlier = #"{"id":"\#(oldID)","organizationId":"\#(first)","jobId":"\#(job)","authorUserId":"\#(actor)","body":"\#(body)","createdAt":"\#(recent)"}"#
            let previousPage = URLProtocolFixture.Reply(200, #"{"items":[\#(earlier)]}"#)
            URLProtocolFixture.setRoutes(["GET \(path)": previousPage, "POST \(path)": .init(201, "{}", gate: gate)])
            let send = Task { @MainActor in
                await JobNotePoster.post(body, jobID: job, api: api, session: session, outbox: box)
            }
            if let gate {
                defer { gate.release() }
                for _ in 0..<200 {
                    if URLProtocolFixture.recorded.last?.method == "POST" { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                // A resync cannot retire the active append against the first
                // identical text saved a moment ago, or race its POST.
                await box.drain(api: api, useCommandEndpoint: true)
                XCTAssertNil(box.entries.first?.matchingNoteSeen)
                let reopened = FieldOutbox(directory: dir, defaults: isolatedDefaults())
                reopened.bind(actorID: actor, organizationID: first)
                XCTAssertEqual(reopened.entries.first?.protectNoteRetry, true)
                XCTAssertEqual(reopened.entries.first?.attempted, true)
                XCTAssertTrue(reopened.entries.first?.checksNoteOnly == true)
                let retry = await JobNotePoster.post(body, jobID: job, api: api, session: session, outbox: reopened)
                XCTAssertEqual(retry, .checking)
                XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST"])
                send.cancel()
            }
            let result = await send.value
            XCTAssertEqual(result, .checking)
            XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST"])
            let receipt = try XCTUnwrap(box.entries.first)
            XCTAssertNotNil(receipt.attemptedSince)
            XCTAssertEqual(receipt.protectNoteRetry, true)
            XCTAssertFalse(receipt.viaCommand)
            URLProtocolFixture.setRoutes([path: previousPage])
            await box.drain(api: api, useCommandEndpoint: true)
            XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
            XCTAssertNotNil(box.entries.first?.stuckReason)
            box.retry(receipt)
            let now = ISO8601DateFormatter().string(from: Date())
            let saved = #"{"id":"\#(UUID().uuidString.lowercased())","organizationId":"\#(first)","jobId":"\#(job)","authorUserId":"\#(actor)","body":"\#(body)","createdAt":"\#(now)"}"#
            URLProtocolFixture.setRoutes([path: .init(200, #"{"items":[\#(saved)]}"#)])
            await box.drain(api: api, useCommandEndpoint: true)
            XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
            XCTAssertEqual(box.entries.first?.id, receipt.id)
            XCTAssertEqual(box.entries.first?.matchingNoteSeen, true)
            XCTAssertEqual(box.lastSyncSent, 0)
            let repeated = await JobNotePoster.post(body, jobID: job, api: api, session: session, outbox: box)
            XCTAssertEqual(repeated, .checking)
            XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
            box.dismiss(receipt)
            XCTAssertTrue(box.entries.isEmpty)
        }
        URLProtocolFixture.setRoutes(["GET \(path)": .init(200, #"{"items":[]}"#),
                                      "POST \(path)": .init(403, #"{"title":"Not permitted","status":403}"#)])
        let refusal = await JobNotePoster.post("New note", jobID: job, api: api, session: session, outbox: box)
        XCTAssertFalse(refusal.succeeded)
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testNoteComposerRequiresStorageBeforeSendingAndRetainsAnAmbiguousDisconnect() async throws {
        let writer = catalog.replacingOccurrences(of: "customer.view", with: "job.note")
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, writer), .init(200, readingFeatures)
        ])
        await session.restore()
        let job = "019f0000-0000-7000-8000-0000000000a1"
        let path = "/v1/jobs/\(job)/notes"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let blocked = dir.appendingPathComponent("storage-full")
        try Data().write(to: blocked)
        let full = FieldOutbox(directory: blocked, defaults: isolatedDefaults())
        full.bind(actorID: actor, organizationID: first)
        URLProtocolFixture.setRoutes([path: .init(201, "{}")])
        let failed = await JobNotePoster.post("Read meter", jobID: job, api: api, session: session, outbox: full)
        XCTAssertFalse(failed.succeeded)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
        XCTAssertTrue(full.entries.isEmpty)

        let box = FieldOutbox(directory: dir, defaults: isolatedDefaults())
        box.bind(actorID: actor, organizationID: first)
        let saved = #"{"id":"\#(UUID().uuidString.lowercased())","organizationId":"\#(first)","jobId":"\#(job)","authorUserId":"\#(actor)","body":"Read meter","createdAt":"2026-12-28T12:00:00Z"}"#
        URLProtocolFixture.setRoutes(["GET \(path)": .init(200, #"{"items":[]}"#), "POST \(path)": .init(201, saved)])
        var appended: [String] = []
        let result = await JobNotePoster.post(" Read meter ", jobID: job, api: api, session: session, outbox: box) {
            appended.append($0.body)
        }
        XCTAssertEqual(result, .saved)
        XCTAssertEqual(appended, ["Read meter"])
        XCTAssertTrue(box.entries.isEmpty)
        URLProtocolFixture.setRoutes(["GET \(path)": .init(200, #"{"items":[]}"#), "POST \(path)": URLProtocolFixture.offline])
        let lost = await JobNotePoster.post("Replaced valve", jobID: job, api: api, session: session, outbox: box)
        XCTAssertEqual(lost, .checking)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["POST"])
        URLProtocolFixture.setRoutes([path: .init(200, #"{"items":[]}"#)])
        await box.drain(api: api, useCommandEndpoint: false)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
        XCTAssertNotNil(box.entries.first?.stuckReason)
    }

    func testReducedScopeInvalidatesMoneyEvenWhenTheInvoiceCapabilityRemains() async {
        let original = catalog.replacingOccurrences(of: "customer.view", with: "invoice.view")
        let both = readingFeatures.replacingOccurrences(of: "estimates", with: "payments")
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, original), .init(200, both)
        ])
        await session.restore()
        let money = DayMoney()
        let generation = session.generation
        let revision = session.authorityRevision
        URLProtocolFixture.setRoutes(["/v1/invoices": .init(200, #"{"items":[],"nextCursor":null}"#)])
        await money.loadIfNeeded(api: api, session: session)
        XCTAssertEqual(money.visibleTotal(in: session), FieldMoney(amount: 0, currency: "USD"))
        URLProtocolFixture.setRoutes([
            "/api/auth/get-session": .init(200, activeSession),
            "/v1/query/catalog": .init(200, original.replacingOccurrences(of: "fixture-generation", with: "narrower")),
            "/v1/features": .init(200, both)
        ])
        await session.revalidate()
        XCTAssertEqual(session.generation, generation)
        XCTAssertNotEqual(session.authorityRevision, revision)
        XCTAssertTrue(MenuItem.money.permitted(session))
        // Even before the reset callback, the previous amount cannot be read.
        XCTAssertNil(money.visibleTotal(in: session))
        URLProtocolFixture.setRoutes(["/v1/invoices": .init(200, #"{"items":[],"nextCursor":null}"#)])
        await money.loadIfNeeded(api: api, session: session)
        XCTAssertEqual(money.visibleTotal(in: session), FieldMoney(amount: 0, currency: "USD"))
    }

    func testLatestReadWinsAndARegrantCannotReviveAQueuedWrite() async {
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        await session.restore()
        let firstRead = SessionRead(session)
        let refresh = SessionRead(session)
        XCTAssertFalse(firstRead.mayPublish(session, latest: refresh))
        XCTAssertTrue(refresh.mayPublish(session, latest: refresh))
        XCTAssertTrue(SessionRead.financialListLoading(nil, in: session, fetching: false))
        XCTAssertTrue(SessionRead.financialListLoading(refresh, in: session, fetching: true))
        XCTAssertFalse(SessionRead.financialListLoading(refresh, in: session, fetching: false))
        var retirements = 0
        session.onReadAuthorityChanged = { retirements += 1 }
        await recheck(session, catalog: catalog)
        XCTAssertTrue(refresh.isCurrent(session))
        XCTAssertEqual(retirements, 0)
        await recheck(session, catalog: catalog.replacingOccurrences(of: #""job.view","#, with: ""))
        XCTAssertFalse(session.can("job.view", feature: "jobs"))
        await recheck(session, catalog: catalog)
        XCTAssertTrue(session.can("job.view", feature: "jobs"))
        XCTAssertGreaterThan(retirements, 0)
        XCTAssertFalse(refresh.isCurrent(session))
        XCTAssertFalse(refresh.mayPublish(session, latest: refresh))
        XCTAssertTrue(SessionRead.financialListLoading(refresh, in: session, fetching: false))
        XCTAssertFalse(SessionRead.financialListLoading(SessionRead(session), in: session, fetching: false))
    }

    func testAddressBatchCannotSurviveNarrowedCustomerAccess() async throws {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        await session.restore()
        let site = "019f0000-0000-7000-8000-000000000077"
        let other = "019f0000-0000-7000-8000-000000000088"
        let job = Job(id: "019f0000-0000-7000-8000-000000000101", customerId: first, title: "Repair",
                      status: "in_progress", createdAt: nil, updatedAt: nil, allowedTransitions: nil, locationId: site)
        let held = Job(id: "019f0000-0000-7000-8000-000000000102", customerId: other, title: "Install",
                       status: "scheduled", createdAt: nil, updatedAt: nil, allowedTransitions: nil, locationId: site)
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let path = "/v1/customers/\(first)/locations"
        let heldPath = "/v1/customers/\(other)/locations"
        let location = #"{"items":[{"id":"\#(site)","organizationId":"\#(first)","customerId":"\#(first)","label":"Home","kind":"service","address":"412 Birchwood Ln, Springfield","createdAt":"2026-10-26T12:00:00Z","updatedAt":"2026-10-26T12:00:00Z"}]}"#
        URLProtocolFixture.setRoutes([path: .init(200, location), heldPath: .init(200, #"{"items":[]}"#, gate: gate)])
        let shown = JobAddressBook()
        await shown.load([job], api: api, session: session)
        XCTAssertEqual(shown.street(job), "412 Birchwood Ln")
        let delayed = JobAddressBook()
        URLProtocolFixture.setRoutes([path: .init(200, location), heldPath: .init(200, #"{"items":[]}"#, gate: gate)])
        let read = Task {
            await SavedCopies.$liveOnly.withValue(true) {
                await delayed.load([held, job], api: api, session: session)
            }
        }
        try await waitForRequests([heldPath, path])
        await recheck(session, catalog: catalog.replacingOccurrences(of: #","customer.view""#, with: ""))
        XCTAssertNil(shown.street(job))
        XCTAssertNil(shown.directions(job))
        await recheck(session, catalog: catalog)
        gate.release()
        await read.value
        XCTAssertNil(delayed.street(job))
        XCTAssertNil(delayed.directions(job))
    }

    func testRevokedCustomerCannotReturnThroughDispatchFallbackWhenRefreshFails() async throws {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        await session.restore()
        let job = Job(id: "019f0000-0000-7000-8000-000000000101", customerId: first, title: "Repair",
                      status: "in_progress", createdAt: nil, updatedAt: nil, allowedTransitions: nil)
        let customer = Customer(id: first, name: "Prior customer", archived: false, createdAt: nil, address: "412 Birchwood Ln")
        let cache = WorkspaceCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { cache.clearAll() }
        let rows = WorkspaceCache.Contents(savedAt: Date(), jobs: [job], customers: [customer], readCacheID: session.readCacheID)
        cache.save(rows, actorID: actor, organizationID: first)
        cache.save(rows, actorID: actor, organizationID: second)
        let store = Store(session: session) { try await Store.fetchAuthorized(api: $0, session: session) }
        store.cache = cache
        store.bindCache(actorID: actor, organizationID: first)
        session.onRevalidatedScopeChange = { [weak store] in store?.retireWorkspaceReads() }
        let addresses = JobAddressBook()
        let search = SearchModel()
        let response = #"{"items":[{"sourceId":"customers","resultType":"customer","entityId":"\#(first)","title":"Prior customer"}],"nextCursor":null}"#
        URLProtocolFixture.setRoutes([
            "/v1/customers/\(first)/locations": .init(200, #"{"items":[]}"#),
            "/v1/search": .init(200, response)
        ])
        await search.runServer("Prior", api: api, session: session)
        XCTAssertEqual(search.server.first?.title, customer.name)
        await addresses.load([job], api: api, session: session, customerAddresses: store.customerAddresses)
        XCTAssertEqual(addresses.street(job), "412 Birchwood Ln")
        XCTAssertEqual(store.customerName(first), customer.name)
        await recheck(session, catalog: catalog)
        XCTAssertEqual(store.customerName(first), customer.name)

        func verifyHidden() {
            // Dispatch title, VoiceOver, waiting rows and search all use these lookups.
            XCTAssertEqual(addresses.street(job) ?? store.customerName(job.customerId), "Customer")
            XCTAssertNil(store.customerAddress(first))
            XCTAssertTrue(search.server.isEmpty)
            XCTAssertTrue(search.serverQuery.isEmpty)
            XCTAssertTrue(store.customers.isEmpty)
            XCTAssertTrue(store.jobs.isEmpty)
            XCTAssertNil(cache.load(actorID: actor, organizationID: first))
            XCTAssertNotNil(cache.load(actorID: actor, organizationID: second))
        }
        await recheck(session, catalog: catalog.replacingOccurrences(of: #","customer.view""#, with: ""))
        XCTAssertTrue(session.can("job.view", feature: "jobs"))
        XCTAssertFalse(session.can("customer.view", feature: "core_crm"))
        verifyHidden()
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        URLProtocolFixture.setRoutes(["/v1/jobs": .init(503, #"{"status":503,"title":"Unavailable"}"#, gate: gate)])
        let pending = Task { await store.refresh(api) }
        try await waitForRequests(["/v1/jobs"])
        verifyHidden()
        gate.release()
        let result = await pending.value
        XCTAssertEqual(result, .failed)
        verifyHidden()
        await recheck(session, catalog: catalog)
        store.bindCache(actorID: actor, organizationID: first)
        verifyHidden()
        URLProtocolFixture.setRoutes([
            "/v1/jobs": .init(200, #"{"items":[],"nextCursor":null}"#),
            "/v1/customers": .init(200, #"{"items":[{"id":"\#(first)","name":"Fresh customer","archived":false}],"nextCursor":null}"#)
        ])
        let success = await store.refresh(api)
        XCTAssertEqual(success, .applied)
        XCTAssertEqual(store.customerName(first), "Fresh customer")
    }

    func testChangedCatalogRetiresSearchEvenIfFeaturesCannotLoad() async {
        for change in ["generation", "policy"] {
            let snapshots = MemorySessionSnapshotStore()
            let api = APIClient(session: URLProtocolFixture.session([
                .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
            ]), baseURL: "https://app.thorbis.com")
            let session = SessionController(api: api, defaults: isolatedDefaults(), snapshots: snapshots)
            await session.restore()
            let old = SessionRead(session)
            let search = SearchModel()
            let response = #"{"items":[{"sourceId":"customers","resultType":"customer","entityId":"\#(first)","title":"Prior customer"}],"nextCursor":null}"#
            URLProtocolFixture.setRoutes(["/v1/search": .init(200, response)])
            await search.runServer("Prior", api: api, session: session)
            XCTAssertEqual(search.server.first?.title, "Prior customer")
            let changed = change == "generation"
                ? catalog.replacingOccurrences(of: "fixture-generation", with: "narrower")
                : catalog.replacingOccurrences(of: #""policyVersion":1"#, with: #""policyVersion":2"#)
            URLProtocolFixture.setRoutes([
                "/api/auth/get-session": .init(200, activeSession),
                "/v1/query/catalog": .init(200, changed),
                "/v1/features": .init(503, #"{"status":503}"#)
            ])
            await session.revalidate()
            XCTAssertTrue(session.isOffline)
            XCTAssertFalse(old.isCurrent(session))
            XCTAssertTrue(search.server.isEmpty)
            XCTAssertTrue(search.serverQuery.isEmpty)
            XCTAssertNil(snapshots.snapshot)
            await recheck(session, catalog: changed)
            XCTAssertFalse(session.isOffline)
            XCTAssertTrue(session.can("customer.view", feature: "core_crm"))
            XCTAssertFalse(old.isCurrent(session))
            XCTAssertTrue(search.server.isEmpty)
        }
    }

    func testColdLaunchCannotFallBackAfterCatalogChangedAndFeaturesFailed() async throws {
        let snapshots = MemorySessionSnapshotStore()
        func restore(_ replies: [URLProtocolFixture.Reply]) async -> SessionController {
            let api = APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
            let session = SessionController(api: api, defaults: isolatedDefaults(), snapshots: snapshots)
            await session.restore()
            return session
        }
        let previous = await restore([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        let oldScope = try XCTUnwrap(previous.savedCopyScope)
        defer { SavedCopyStore.shared.clear(scope: oldScope) }
        SavedCopyStore.shared.write(Data("{}".utf8), scope: oldScope, key: "detail")
        SavedCopyStore.shared.waitForQueuedWrites()
        let offline = await restore([URLProtocolFixture.offline])
        XCTAssertEqual(offline.savedCopyScope, oldScope)
        XCTAssertTrue(offline.isOffline)
        let narrowed = catalog.replacingOccurrences(of: "fixture-generation", with: "narrower-generation")
        let partial = await restore([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, narrowed), URLProtocolFixture.offline
        ])
        XCTAssertFalse(partial.can("customer.view", feature: "core_crm"))
        XCTAssertNil(snapshots.snapshot)
        XCTAssertFalse(SavedCopyStore.shared.exists(scope: oldScope, key: "detail"))
        let reopened = await restore([URLProtocolFixture.offline])
        XCTAssertNotEqual(reopened.phase, .ready)
    }

    func testRetainedCustomerRouteCannotWriteTheOldNameAfterAccessNarrows() async throws {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        await session.restore()
        let defaults = isolatedDefaults()
        let recents = RecentItems(defaults: defaults)
        let store = Store(session: session) { _ in ([], []) }
        let cache = WorkspaceCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { cache.clearAll() }
        let route = Customer(id: second, name: "Prior customer", archived: false, createdAt: nil, address: "Prior street")
        cache.save(.init(savedAt: Date(), jobs: [], customers: [route], readCacheID: session.readCacheID),
                   actorID: actor, organizationID: first)
        store.cache = cache
        store.bindCache(actorID: actor, organizationID: first)
        recents.bind(actorID: actor, organizationID: first, readCacheID: session.readCacheID)
        let read = SessionRead(session)
        let json = """
        {"id":"\(second)","organizationId":"\(first)","name":"Prior customer","address":"Prior street","archived":false,
        "createdAt":"2026-10-01T12:00:00Z","updatedAt":"2026-10-01T12:00:00Z"}
        """
        let old = try JSONDecoder().decode(CustomerRecord.self, from: Data(json.utf8))
        XCTAssertEqual(CustomerBook.listed(route.id, store: store, session: session), route)
        _ = try CustomerBook.verified(old, for: route.id, read: read, session: session, recents: recents)
        XCTAssertEqual(recents.items.first?.title, "Prior customer")
        let book = CustomerBook()
        URLProtocolFixture.setRoutes(["/v1/customers": .init(200, "{\"items\":[\(json)],\"nextCursor\":null}")])
        await book.load(api: api, session: session)
        XCTAssertEqual(book.records(in: session)?.first?.address, "Prior street")
        URLProtocolFixture.setRoutes(["/v1/customers": URLProtocolFixture.offline])
        await SavedCopies.$liveOnly.withValue(true) { await book.load(api: api, session: session) }
        XCTAssertEqual(book.records(in: session)?.first?.address, "Prior street", "Unchanged access keeps its offline list")

        await recheck(session, catalog: catalog.replacingOccurrences(of: "fixture-generation", with: "narrower"))
        XCTAssertTrue(session.can("customer.view", feature: "core_crm"))
        recents.bind(actorID: actor, organizationID: first, readCacheID: session.readCacheID)
        // Deliberately keep the stale navigation value and store to exercise both guards.
        XCTAssertNil(CustomerBook.listed(route.id, store: store, session: session))
        XCTAssertNil(book.records(in: session))
        URLProtocolFixture.setRoutes(["/v1/customers": .init(403, #"{"status":403,"title":"Unavailable"}"#)])
        await book.load(api: api, session: session)
        XCTAssertNil(book.records(in: session))
        XCTAssertNotNil(book.error)
        XCTAssertThrowsError(try CustomerBook.verified(old, for: route.id, read: read, session: session, recents: recents))
        XCTAssertTrue(recents.items.isEmpty)
        let reopened = RecentItems(defaults: defaults)
        reopened.bind(actorID: actor, organizationID: first, readCacheID: session.readCacheID)
        XCTAssertTrue(reopened.items.isEmpty)

        let current = SessionRead(session)
        let fresh = try JSONDecoder().decode(CustomerRecord.self, from: Data(json.replacingOccurrences(of: "Prior customer", with: "Current name").utf8))
        XCTAssertThrowsError(try CustomerBook.verified(fresh, for: first, read: current, session: session, recents: reopened))
        let foreign = try JSONDecoder().decode(CustomerRecord.self, from: Data(json.replacingOccurrences(of: first, with: actor).utf8))
        XCTAssertThrowsError(try CustomerBook.verified(foreign, for: route.id, read: current, session: session, recents: reopened))
        XCTAssertTrue(reopened.items.isEmpty)
        _ = try CustomerBook.verified(fresh, for: route.id, read: current, session: session, recents: reopened)
        XCTAssertEqual(reopened.items.map(\.title), ["Current name"])
    }

    func testCustomerBookDropsLateRowsAfterRevalidationAndFailedReload() async throws {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        await session.restore()
        let book = CustomerBook()
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let page = """
        {"items":[{"id":"\(second)","organizationId":"\(first)","name":"Prior customer","archived":false,
        "createdAt":"2026-10-01T12:00:00Z","updatedAt":"2026-10-01T12:00:00Z"}],"nextCursor":null}
        """
        URLProtocolFixture.setRoutes(["/v1/customers": .init(200, page, gate: gate)])
        let prior = Task { await book.load(api: api, session: session) }
        try await waitForRequests(["/v1/customers"])
        await recheck(session, catalog: catalog.replacingOccurrences(of: "fixture-generation", with: "narrower"))
        URLProtocolFixture.setRoutes(["/v1/customers": URLProtocolFixture.offline])
        await book.load(api: api, session: session)
        gate.release()
        await prior.value
        XCTAssertNil(book.records(in: session))
        XCTAssertNotNil(book.error)
        XCTAssertFalse(book.loading)
    }

    func testFilteredInvoicesDropTheWholeBatchAfterAuthorityChanges() async throws {
        try await assertFilteredBatchRetired(invoices: true)
    }

    func testFilteredEstimatesDropTheWholeBatchAfterAuthorityChanges() async throws {
        try await assertFilteredBatchRetired(invoices: false)
    }

    private func assertFilteredBatchRetired(invoices: Bool) async throws {
        let capability = invoices ? "invoice.view" : "estimate.view"
        let documents = catalog.replacingOccurrences(of: "customer.view", with: capability)
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, documents), .init(200, readingFeatures)
        ])
        await session.restore()
        let read = SessionRead(session)
        let a = "019f0000-0000-7000-8000-000000000091"
        let b = "019f0000-0000-7000-8000-000000000092"
        let path = invoices ? "/v1/invoices/" : "/v1/estimates/"
        func body(_ id: String) -> String {
            let fields = invoices
                ? #""jobId":null,"origin":"job_completion","sourceOperationKey":"test","status":"issued","linesRevision":1,"amountPaid":0,"currency":"USD""#
                : #""status":"sent","currentRevisionNumber":1,"title":"Repair""#
            return """
            {"id":"\(id)","organizationId":"\(first)","customerId":"\(second)","createdByUserId":"\(actor)",
            \(fields),"lines":[],"createdAt":"2026-10-01T12:00:00Z","updatedAt":"2026-10-01T12:00:00Z"}
            """
        }
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        URLProtocolFixture.setRoutes([path + a: .init(200, body(a)), path + b: .init(200, body(b), gate: gate)])
        var readIDs: [String] = []
        var saved: [String] = []
        var fallback: [String] = []
        let pending = Task {
            await FilteredRecords.load([a, b], isCurrent: { read.isCurrent(session) }, fetch: { id -> String in
                let loaded: String
                if invoices { loaded = try await api.fieldInvoice(id).id }
                else { loaded = try await api.fieldEstimate(id).id }
                readIDs.append(loaded)
                return loaded
            }, cached: { id in fallback.append(id); return id }, save: { saved.append($0) })
        }
        try await waitForRequests([path + b])
        XCTAssertEqual(readIDs, [a])
        let mounted = EstimateDetailView.Scope(id: second, revision: session.authorityRevision)
        await recheck(session, catalog: documents.replacingOccurrences(of: "fixture-generation", with: "narrower"))
        XCTAssertNotEqual(mounted, EstimateDetailView.Scope(id: second, revision: session.authorityRevision),
                          "A retained estimate must remount before a denied or offline reload")
        XCTAssertTrue(session.can(capability, feature: invoices ? "invoicing" : "estimates"))
        gate.release()
        let result = await pending.value
        XCTAssertNil(result)
        XCTAssertTrue(fallback.isEmpty)
        XCTAssertTrue(saved.isEmpty)
    }

    func testFilteredRecordsUseOfflineCopiesButNeverReplaceARefusal() async throws {
        var requests: [String] = []
        var saved: [String] = []
        let result = await FilteredRecords.load(["a", "b", "c", "d"], isCurrent: { true }, fetch: { id in
            requests.append(id)
            if id == "b" { throw Problem(title: "Forbidden", status: 403, detail: nil) }
            if id == "c" { throw URLError(.notConnectedToInternet) }
            return id
        }, cached: { "cached-\($0)" }, save: { saved.append($0) })
        let rows = try XCTUnwrap(result)
        XCTAssertEqual(requests, ["a", "b", "c"])
        XCTAssertEqual(rows.records, ["a", "cached-c", "cached-d"])
        XCTAssertEqual(rows.missing, 1)
        XCTAssertEqual(saved, ["a"])
    }

    func testColdMembershipChangeClearsTheWidgetEvenWhenNewJobsFail() async throws {
        let snapshots = MemorySessionSnapshotStore()
        let oldAPI = APIClient(session: URLProtocolFixture.session([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ]), baseURL: "https://app.thorbis.com")
        let old = SessionController(api: oldAPI, defaults: isolatedDefaults(), snapshots: snapshots)
        await old.restore()
        XCTAssertEqual(snapshots.snapshot?.organization.id, first)
        let previous = try XCTUnwrap(old.savedCopyScope)
        defer { SavedCopyStore.shared.clear(scope: previous) }
        SavedCopyStore.shared.write(Data("{}".utf8), scope: previous, key: "old")
        SavedCopyStore.shared.waitForQueuedWrites()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let state = TodaySnapshot.WriteState()
        let item = TodaySnapshot.Item(id: "job", at: .now, title: "Repair", customer: "Prior customer", status: "scheduled")
        let prior = TodaySnapshot(items: [item], writtenAt: .now)
        TodaySnapshot.saveAsync(prior, to: file, using: state, onWrite: {})
        state.queue.sync {}
        XCTAssertEqual(TodaySnapshot.load(from: file), prior)
        let responses = [activeSession, oneOrganization, catalog, readingFeatures].map {
            URLProtocolFixture.Reply(200, $0.replacingOccurrences(of: first, with: second))
        }
        let api = APIClient(session: URLProtocolFixture.session(responses), baseURL: "https://app.thorbis.com")
        let fresh = SessionController(api: api, defaults: isolatedDefaults(), snapshots: snapshots)
        let store = Store(session: fresh) { try await Store.fetchAuthorized(api: $0, session: fresh) }
        var clearedBeforeBinding = false
        fresh.onReadAuthorityChanged = { TodaySnapshot.clear(at: file, using: state) }
        fresh.onVerifiedIdentity = { _, org in
            if org != nil { clearedBeforeBinding = !FileManager.default.fileExists(atPath: file.path) }
        }
        await fresh.restore()
        XCTAssertEqual(fresh.activeOrganization?.id, second)
        XCTAssertTrue(fresh.can("job.view", feature: "jobs"))
        XCTAssertTrue(clearedBeforeBinding)
        XCTAssertFalse(SavedCopyStore.shared.exists(scope: previous, key: "old"))
        URLProtocolFixture.setRoutes(["/v1/jobs": .init(503, #"{"status":503}"#),
                                      "/v1/customers": .init(503, #"{"status":503}"#)])
        let result = await store.refresh(api)
        XCTAssertEqual(result, .failed)
        XCTAssertTrue(store.jobs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testColdLaunchRespectsPriorAuthorityAndKeepsPendingEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WorkspaceCache(directory: directory)
        let snapshots = MemorySessionSnapshotStore()
        let job = Job(id: "019f0000-0000-7000-8000-000000000101", customerId: first, title: "Repair",
                      status: "in_progress", createdAt: nil, updatedAt: nil, allowedTransitions: nil)
        let customer = Customer(id: first, name: "Prior customer", archived: false, createdAt: nil)
        let box = FieldOutbox(directory: directory, defaults: isolatedDefaults())
        box.bind(actorID: actor, organizationID: first)
        let edit = try XCTUnwrap(box.enqueue(.edit(.init(jobId: job.id, title: "Pending repair")), policyVersion: 1))
        func launch(_ responses: [URLProtocolFixture.Reply]) async -> (SessionController, APIClient, Store) {
            let api = APIClient(session: URLProtocolFixture.session(responses), baseURL: "https://app.thorbis.com")
            let session = SessionController(api: api, defaults: isolatedDefaults(), snapshots: snapshots)
            let store = Store(session: session) { _ in ([job], [customer]) }
            store.cache = cache
            session.onVerifiedIdentity = { [weak store, weak session, weak api] actor, org in
                store?.bindCache(actorID: actor, organizationID: org, edits: box)
                api?.savedCopyScope = session?.savedCopyScope
            }
            await session.restore()
            return (session, api, store)
        }
        let initial: [URLProtocolFixture.Reply] = [
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ]
        let (session, api, store) = await launch(initial)
        XCTAssertEqual(session.phase, .ready)
        _ = await store.refresh(api)
        XCTAssertEqual(store.jobs.first?.title, "Pending repair")
        let originalScope = try XCTUnwrap(api.savedCopyScope)
        defer { SavedCopyStore.shared.clear(scope: originalScope) }
        SavedCopyStore.shared.write(Data("{}".utf8), scope: originalScope, key: "detail")
        SavedCopyStore.shared.waitForQueuedWrites()
        let (same, sameAPI, restored) = await launch(initial)
        XCTAssertEqual(sameAPI.savedCopyScope, originalScope)
        XCTAssertTrue(SavedCopyStore.shared.exists(scope: originalScope, key: "detail"))
        XCTAssertEqual(same.phase, .ready)
        XCTAssertEqual(restored.customers.first?.name, "Prior customer")
        XCTAssertEqual(restored.jobs.first?.title, "Pending repair")
        let narrower = catalog.replacingOccurrences(of: "fixture-generation", with: "narrower-generation")
        let (changed, changedAPI, hidden) = await launch([initial[0], initial[1], .init(200, narrower), initial[3]])
        XCTAssertNotEqual(changedAPI.savedCopyScope, originalScope)
        XCTAssertFalse(SavedCopyStore.shared.exists(scope: originalScope, key: "detail"))
        XCTAssertTrue(changed.can("customer.view", feature: "core_crm"))
        XCTAssertTrue(changed.can("job.view", feature: "jobs"))
        XCTAssertTrue(hidden.jobs.isEmpty)
        XCTAssertTrue(hidden.customers.isEmpty)
        let (offline, offlineAPI, reopened) = await launch([URLProtocolFixture.offline])
        XCTAssertTrue(offline.isOffline)
        XCTAssertEqual(offlineAPI.savedCopyScope, changedAPI.savedCopyScope)
        XCTAssertTrue(reopened.jobs.isEmpty)
        XCTAssertTrue(reopened.customers.isEmpty)
        XCTAssertEqual(box.entries.map(\.id), [edit.id])
    }

    func testRepeatedSearchCannotReuseDataAfterAccessChanges() async {
        for narrowScope in [false, true] {
            let (session, api) = controller([
                .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
            ])
            await session.restore()
            let search = SearchModel()
            search.applyInitialQuery("Prior")
            let response = #"{"items":[{"sourceId":"customers","resultType":"customer","entityId":"\#(first)","title":"Previous hit"}],"nextCursor":null}"#
            URLProtocolFixture.setRoutes(["/v1/search": .init(200, response)])
            await search.runServer("Prior", api: api, session: session)
            XCTAssertEqual(search.server.first?.title, "Previous hit")
            XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.url?.path == "/v1/search" }.count, 1)
            let prior = session.authorityRevision
            await recheck(session, catalog: catalog)
            XCTAssertEqual(session.authorityRevision, prior)
            XCTAssertEqual(search.query, "Prior")
            URLProtocolFixture.setRoutes(["/v1/search": .init(200, #"{"items":[],"nextCursor":null}"#)])
            await search.runServer("Prior", api: api, session: session)
            XCTAssertEqual(search.server.first?.title, "Previous hit")
            XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path == "/v1/search" })
            let changed = narrowScope
                ? catalog.replacingOccurrences(of: "fixture-generation", with: "narrower-generation")
                : catalog.replacingOccurrences(of: #","customer.view""#, with: "")
            await recheck(session, catalog: changed)
            XCTAssertNotEqual(session.authorityRevision, prior)
            XCTAssertEqual(session.can("customer.view", feature: "core_crm"), narrowScope)
            XCTAssertTrue(search.server.isEmpty)
            XCTAssertTrue(search.query.isEmpty)
            search.applyInitialQuery("Prior")
            XCTAssertTrue(search.query.isEmpty, "A retained shortcut must not restore an earlier query")
            // The fixture clears its request history when replacing the response.
            URLProtocolFixture.setRoutes(["/v1/search": .init(200, #"{"items":[],"nextCursor":null}"#)])
            await search.runServer("Prior", api: api, session: session)
            XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.url?.path == "/v1/search" }.count, 1)
            XCTAssertEqual(search.serverQuery, "Prior")
            XCTAssertFalse(search.serverFailed)
            XCTAssertTrue(search.server.isEmpty)
        }
    }

    func testLateSearchCannotRestoreResultsAfterRegrant() async throws {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        await session.restore()
        let search = SearchModel()
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let response = #"{"items":[{"sourceId":"customers","resultType":"customer","entityId":"\#(first)","title":"Prior customer"}],"nextCursor":null}"#
        URLProtocolFixture.setRoutes(["/v1/search": .init(200, response, gate: gate)])
        let delayed = Task { await search.runServer("Prior", api: api, session: session) }
        try await waitForRequests(["/v1/search"])
        await recheck(session, catalog: catalog.replacingOccurrences(of: #","customer.view""#, with: ""))
        await recheck(session, catalog: catalog)
        gate.release()
        await delayed.value
        XCTAssertTrue(search.server.isEmpty)
        XCTAssertTrue(search.serverQuery.isEmpty)
        XCTAssertFalse(search.searching)
        URLProtocolFixture.setRoutes(["/v1/search": .init(200, #"{"items":[],"nextCursor":null}"#)])
        await search.runServer("Prior", api: api, session: session)
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.url?.path == "/v1/search" }.count, 1)
        XCTAssertEqual(search.serverQuery, "Prior")
        XCTAssertTrue(search.server.isEmpty)
    }

    func testHeldJobsCannotPublishCustomersAfterSameSessionRevokeAndRegrant() async throws {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, readingFeatures)
        ])
        await session.restore()
        XCTAssertTrue(session.can("customer.view", feature: "core_crm"))
        let generation = session.generation
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        URLProtocolFixture.setRoutes([
            "/v1/jobs": .init(200, #"{"items":[],"nextCursor":null}"#, gate: gate),
            "/v1/customers": .init(200, #"{"items":[{"id":"019f0000-0000-7000-8000-000000000099","name":"Prior access","archived":false}],"nextCursor":null}"#)
        ])
        let store = Store(session: session) { try await Store.fetchAuthorized(api: $0, session: session) }
        let cache = WorkspaceCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { cache.clearAll() }
        store.cache = cache
        store.bindCache(actorID: actor, organizationID: first)
        let read = Task { await store.refresh(api) }
        try await waitForRequests(["/v1/jobs", "/v1/customers"])
        await recheck(session, catalog: catalog.replacingOccurrences(of: #","customer.view""#, with: ""))
        XCTAssertFalse(session.can("customer.view", feature: "core_crm"))
        await recheck(session, catalog: catalog)
        XCTAssertTrue(session.can("customer.view", feature: "core_crm"))
        XCTAssertEqual(session.generation, generation)
        gate.release()
        let result = await read.value
        XCTAssertEqual(result, .superseded)
        XCTAssertTrue(store.customers.isEmpty)
        XCTAssertNil(cache.load(actorID: actor, organizationID: first))
    }

    func testRevenueHiddenAndDelayedReportRetiredWhenInvoiceAccessChanges() async throws {
        let full = catalog.replacingOccurrences(of: #"["job.view","customer.view"]"#, with: #"["estimate.view","invoice.view"]"#)
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, full), .init(200, readingFeatures)
        ])
        await session.restore()
        let generation = session.generation
        let operations = #"{"generatedAt":"2026-10-26T00:00:00Z","reportVersion":1,"estimates":{"drafts":0,"presented":0,"approved":0,"declined":0,"conversionBps":0},"jobs":{"booked":0,"completed":0,"canceled":0,"open":0},"months":[],"truncated":false}"#
        let activity = #"{"generatedAt":"2026-10-26T00:00:00Z","customers":[{"customerId":"private","estimates":1,"jobs":1,"invoices":1,"revenue":12500}],"truncated":false}"#
        func routes(_ gate: URLProtocolFixture.Gate?) {
            URLProtocolFixture.setRoutes([
                "/v1/reports/operations": .init(200, operations, gate: gate),
                "/v1/reports/activity": .init(200, activity),
                "/v1/reports/payment-activity": .init(403, #"{"status":403,"title":"Unavailable"}"#)
            ])
        }
        let shown = ReportReads()
        routes(nil)
        await shown.load(api: api, session: session)
        XCTAssertEqual(shown.visibleActivity(session)?.topCustomers.first?.revenue, 12500)

        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        routes(gate)
        let delayed = ReportReads()
        let read = Task {
            await SavedCopies.$liveOnly.withValue(true) { await delayed.load(api: api, session: session) }
        }
        try await waitForRequests(["/v1/reports/operations", "/v1/reports/activity"])
        await recheck(session, catalog: full.replacingOccurrences(of: #","invoice.view""#, with: ""))
        XCTAssertEqual(session.generation, generation)
        XCTAssertTrue(session.can("estimate.view", feature: "estimates"))
        XCTAssertFalse(session.can("invoice.view", feature: "invoicing"))
        XCTAssertNil(shown.visibleActivity(session))
        gate.release()
        await read.value
        XCTAssertNil(delayed.operations)
        XCTAssertNil(delayed.visibleActivity(session))
        await recheck(session, catalog: full)
        XCTAssertNil(shown.visibleActivity(session))
        XCTAssertNil(delayed.visibleActivity(session))
    }

    func testActivityRetirementNotifiedOnRevalidationRevocation() async {
        let revoked = catalog.replacingOccurrences(of: #"["job.view","customer.view"]"#, with: #"["customer.view"]"#)
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, activeSession), .init(200, revoked), .init(200, features),
            .init(200, activeSession), .init(200, catalog), .init(200, features)
        ])
        await session.restore()
        var retirementCount = 0
        session.onJobAuthorityRevoked = { retirementCount += 1 }
        await session.revalidate()
        XCTAssertEqual(retirementCount, 1)
        await session.revalidate()
        XCTAssertEqual(retirementCount, 1, "Regrant must not retire newly authorized activity")
    }

    func testMediaAuthorityRevisionChangesBeforeSameVersionRevokeAndRegrant() async {
        let revoked = catalog.replacingOccurrences(of: #"["job.view","customer.view"]"#, with: #"["customer.view"]"#)
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, activeSession), .init(200, revoked), .init(200, features),
            .init(200, activeSession), .init(200, catalog), .init(200, features)
        ])
        await session.restore()
        let generation = session.generation
        let initialRevision = session.authorityRevision
        var revokeRevision: UUID?
        var grantRevision: UUID?
        let subscription = session.$capabilities.dropFirst().sink { capabilities in
            if capabilities.contains("job.view") { grantRevision = session.authorityRevision }
            else { revokeRevision = session.authorityRevision }
        }
        await session.revalidate()
        XCTAssertFalse(session.can("job.view", feature: "jobs"))
        XCTAssertNotNil(revokeRevision)
        XCTAssertNotEqual(revokeRevision, initialRevision, "The media revision must change before revocation is published")
        let afterRevoke = session.authorityRevision
        await session.revalidate()
        XCTAssertTrue(session.can("job.view", feature: "jobs"))
        XCTAssertEqual(session.generation, generation)
        XCTAssertNotNil(grantRevision)
        XCTAssertNotEqual(grantRevision, afterRevoke, "Regrant must force a fresh media authorization")
        withExtendedLifetime(subscription) {}
    }

    /// A foreground or reconnect check that finds the same authority keeps open work (a customer's
    /// approval, an open document); a renewed authority generation still retires it.
    func testIdenticalRevalidationKeepsAuthorityRevisionAndTicksTheCheckRevisions() async {
        let renewed = catalog.replacingOccurrences(of: #""generation":"fixture-generation""#, with: #""generation":"fixture-generation-2""#)
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, activeSession), .init(200, catalog), .init(200, features),
            .init(200, activeSession), .init(200, renewed), .init(200, features)
        ])
        await session.restore()
        let authority = session.authorityRevision
        let verification = session.verificationRevision
        let recheck = session.recheckRevision
        await session.revalidate()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.can("job.view", feature: "jobs"))
        XCTAssertEqual(session.authorityRevision, authority, "An identical answer must not retire open work")
        XCTAssertNotEqual(session.verificationRevision, verification, "Every answered check ticks the reload signal")
        XCTAssertNotEqual(session.recheckRevision, recheck, "Per-job records re-check access on every answered check")
        let verifiedAgain = session.verificationRevision
        let recheckedAgain = session.recheckRevision
        await session.revalidate()
        XCTAssertNotEqual(session.authorityRevision, authority, "A renewed authority generation retires work captured under the old one")
        XCTAssertNotEqual(session.verificationRevision, verifiedAgain)
        XCTAssertNotEqual(session.recheckRevision, recheckedAgain)
    }

    /// A feature decision that changes at the same policy version and generation is still a change.
    func testSameVersionFeatureChangeStillChangesAuthorityRevision() async {
        let released = features.replacingOccurrences(of: #""price_book":{"enabled":false"#, with: #""price_book":{"enabled":true"#)
        XCTAssertNotEqual(released, features)
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, activeSession), .init(200, catalog), .init(200, released)
        ])
        await session.restore()
        let authority = session.authorityRevision
        await session.revalidate()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNotEqual(session.authorityRevision, authority, "A changed feature decision retires work captured under the old one")
    }

    func testCustomerRecordsScopeRejectsStaleCompletionAfterSameVersionRevokeAndRegrant() async {
        let enabledFeatures = features.replacingOccurrences(of: "\"jobs\":", with: "\"core_crm\":{\"enabled\":true,\"released\":true,\"entitled\":true,\"stage\":\"general\"},\"jobs\":")
        let revoked = catalog.replacingOccurrences(of: #"["job.view","customer.view"]"#, with: #"["job.view"]"#)
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, enabledFeatures),
            .init(200, activeSession), .init(200, revoked), .init(200, enabledFeatures),
            .init(200, activeSession), .init(200, catalog), .init(200, enabledFeatures)
        ])
        await session.restore()
        let oldScope = CustomerRecordsScope.capture(session: session, customerID: first)
        XCTAssertNotNil(oldScope)
        let (completion, continuation) = AsyncStream<Void>.makeStream()
        var stalePublished = false
        let oldRequest = Task { @MainActor in
            for await _ in completion {
                if oldScope!.isCurrent(session: session) { stalePublished = true }
                break
            }
        }
        await session.revalidate()
        XCTAssertNil(CustomerRecordsScope.capture(session: session, customerID: first))
        await session.revalidate()
        let newScope = CustomerRecordsScope.capture(session: session, customerID: first)
        XCTAssertNotNil(newScope)
        XCTAssertNotEqual(oldScope, newScope, "A completion captured before revocation cannot publish after regrant")
        XCTAssertFalse(oldScope!.isCurrent(session: session), "An old in-flight request must fail the same guard used by the view")
        XCTAssertTrue(newScope!.isCurrent(session: session))
        XCTAssertEqual(oldScope?.generation, newScope?.generation)
        XCTAssertEqual(oldScope?.policyVersion, newScope?.policyVersion)
        continuation.yield(())
        continuation.finish()
        await oldRequest.value
        XCTAssertFalse(stalePublished, "A request that completes after regrant must not publish its old data")
    }

    func testInFlightMoneyLoadCannotPublishAfterRealRevokeAndRegrant() async throws {
        let enabledFeatures = features.replacingOccurrences(of: "\"jobs\":", with: "\"core_crm\":{\"enabled\":true,\"released\":true,\"entitled\":true,\"stage\":\"general\"},\"jobs\":")
        let revoked = catalog.replacingOccurrences(of: #"["job.view","customer.view"]"#, with: #"["job.view"]"#)
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, enabledFeatures)
        ])
        await session.restore()
        let oldScope = try XCTUnwrap(CustomerRecordsScope.capture(session: session, customerID: first))
        let gate = URLProtocolFixture.Gate()
        URLProtocolFixture.setRoutes(["/v1/jobs": .init(200, #"{ "items": [] }"#, gate: gate)])
        let pending = Task { @MainActor in
            _ = try await CustomerJobCompilationLoader.load(
                customerID: oldScope.customerID, organizationID: oldScope.organizationID, api: api,
                access: oldScope.access, moneyOnly: true, isCurrent: { oldScope.isCurrent(session: session) }
            )
        }
        defer { gate.release(); pending.cancel() }
        for _ in 0..<250 where !URLProtocolFixture.recorded.contains(where: { $0.url?.path == "/v1/jobs" }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(URLProtocolFixture.recorded.contains { $0.url?.path == "/v1/jobs" }, "The old Money request must actually be in flight")
        URLProtocolFixture.setRoutes([
            "/api/auth/get-session": .init(200, activeSession),
            "/v1/query/catalog": .init(200, revoked),
            "/v1/features": .init(200, enabledFeatures)
        ])
        await session.revalidate()
        XCTAssertNil(CustomerRecordsScope.capture(session: session, customerID: first))
        URLProtocolFixture.setRoutes([
            "/api/auth/get-session": .init(200, activeSession),
            "/v1/query/catalog": .init(200, catalog),
            "/v1/features": .init(200, enabledFeatures)
        ])
        await session.revalidate()
        XCTAssertNotNil(CustomerRecordsScope.capture(session: session, customerID: first))
        XCTAssertFalse(oldScope.isCurrent(session: session))
        gate.release()
        do {
            _ = try await pending.value
            XCTFail("The in-flight Money request must not return under restored authority")
        } catch is CancellationError {
            // The loader rejected the stale scope.
        }
    }

    func testRestoreNullSessionLeavesNoAuthority() async {
        let (session, api) = controller([.init(200, "null")])

        await session.restore()

        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.user)
        XCTAssertFalse(session.can("job.view"))
        XCTAssertEqual(api.auth, .none)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/api/auth/get-session"])
    }

    func testRestoreExpiredSessionDoesNotListMemberships() async {
        let expired = activeSession.replacingOccurrences(of: "2099-10-27", with: "2000-10-27")
        let (session, _) = controller([.init(200, expired)])

        await session.restore()

        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertFalse(session.can("job.view"))
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
    }

    func testRestoreActiveMembershipPublishesBoundAuthorityAndFeatures() async {
        let (session, api) = controller([.init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features)])

        await session.restore()

        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.user?.id, actor)
        XCTAssertEqual(session.activeOrganization?.id, first)
        XCTAssertTrue(session.can("job.view"))
        XCTAssertTrue(session.can("job.view", feature: "jobs"))
        XCTAssertFalse(session.can("job.view", feature: "price_book"))
        XCTAssertFalse(session.can("unknown.action"))
        XCTAssertFalse(session.can("job.view", feature: "missing"))
        XCTAssertEqual(api.auth, .session)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/api/auth/get-session", "/api/auth/organization/list", "/v1/query/catalog", "/v1/features"
        ])
    }

    func testSameIdentityForegroundRestorePreservesSessionDraftButSignOutClearsIt() async throws {
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, "{}")
        ])
        let inbox = InboxLocalDrafts()
        session.onVerifiedIdentity = { actorID, organizationID in
            if let actorID, let organizationID { inbox.bind(actorID: actorID, organizationID: organizationID) }
            else { inbox.clear() }
        }

        await session.restore()
        try inbox.save(channel: .email, recipient: "person@example.com", subject: "Visit", body: "Hello", mode: .draft)
        await session.restore()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(inbox.messages.count, 1)

        await session.signOut()
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertTrue(inbox.messages.isEmpty)
    }

    func testInboxStoreIsInvalidatedBeforeSignOutNetworkCompletes() async throws {
        let gate = URLProtocolFixture.Gate()
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, "{}", gate: gate)
        ])
        session.onInvalidate = { CommsLocalStore.invalidateCached() }
        session.onSignedOut = { CommsLocalStore.clearAll() }
        await session.restore()
        let old = CommsLocalStore.shared(actorID: actor, organizationID: first)
        let mail = CommsLocalStore.Mail(to: ["person@example.invalid"], subject: "Private", body: "Old workspace")
        XCTAssertNotNil(old.commitMail(mail, send: false))
        let textID = try XCTUnwrap(old.threadForPhone("5550101000"))
        old.setComposing(textID, "Last edit", debounced: true)
        let task = Task { await session.signOut() }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 5 { try await Task.sleep(for: .milliseconds(10)) }
        defer { gate.release() }
        XCTAssertEqual(URLProtocolFixture.recorded.last?.url?.path, "/api/auth/sign-out")
        XCTAssertFalse(old.isActive)
        XCTAssertTrue(old.threads.isEmpty)
        XCTAssertNil(old.commitMail(mail, send: false))
        gate.release()
        await task.value
        XCTAssertEqual(session.phase, .signedOut)
        let fresh = CommsLocalStore.shared(actorID: actor, organizationID: first)
        XCTAssertTrue(fresh.threads.isEmpty, "Sign-out removes the prior saved local copy")
        CommsLocalStore.clearAll()
    }

    func testInboxStoreIsInvalidatedBeforeWorkspaceSwitchCompletes() async throws {
        let gate = URLProtocolFixture.Gate()
        let memberships = #"[{"id":"019f0000-0000-7000-8000-000000000001","name":"First"},{"id":"019f0000-0000-7000-8000-000000000002","name":"Second"}]"#
        let selectedSession = activeSession.replacingOccurrences(of: first, with: second)
        let selectedCatalog = catalog.replacingOccurrences(of: first, with: second)
        let selectedFeatures = features.replacingOccurrences(of: first, with: second)
        let (session, _) = controller([
            .init(200, activeSession), .init(200, memberships), .init(200, catalog), .init(200, features),
            .init(200, "{}", gate: gate), .init(200, selectedSession), .init(200, selectedCatalog), .init(200, selectedFeatures)
        ])
        session.onInvalidate = { CommsLocalStore.invalidateCached() }
        session.onSignedOut = { CommsLocalStore.clearAll() }
        await session.restore()
        let old = CommsLocalStore.shared(actorID: actor, organizationID: first)
        let mail = CommsLocalStore.Mail(to: ["person@example.invalid"], subject: "Private", body: "Old workspace")
        XCTAssertNotNil(old.commitMail(mail, send: false))
        let textID = try XCTUnwrap(old.threadForPhone("5550101000"))
        old.setComposing(textID, "Last edit", debounced: true)
        let task = Task { await session.selectOrganization(id: second) }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 5 { try await Task.sleep(for: .milliseconds(10)) }
        defer { gate.release() }
        XCTAssertEqual(URLProtocolFixture.recorded.last?.url?.path, "/api/auth/organization/set-active")
        XCTAssertFalse(old.isActive)
        XCTAssertTrue(old.threads.isEmpty)
        XCTAssertNil(old.commitMail(mail, send: false))
        gate.release()
        await task.value
        XCTAssertEqual(session.activeOrganization?.id, second)
        let other = CommsLocalStore.shared(actorID: actor, organizationID: second)
        XCTAssertTrue(other.threads.isEmpty, "The next workspace cannot see the old workspace's draft")
        let reopened = CommsLocalStore.shared(actorID: actor, organizationID: first)
        XCTAssertEqual(reopened.thread(textID)?.composing, "Last edit")
        CommsLocalStore.clearAll()
    }

    func testMultipleMembershipsRequireExplicitSelection() async {
        let organizations = #"[{"id":"019f0000-0000-7000-8000-000000000001","name":"First"},{"id":"019f0000-0000-7000-8000-000000000002","name":"Second"}]"#
        let (session, _) = controller([.init(200, inactiveSession), .init(200, organizations)])

        await session.restore()

        XCTAssertEqual(session.phase, .choosingWorkspace)
        XCTAssertEqual(session.organizations.map(\.id), [first, second])
        XCTAssertFalse(session.can("job.view"))
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }

    func testNoMembershipsLeavesNeutralWorkspaceState() async {
        let (session, api) = controller([.init(200, inactiveSession), .init(200, "[]")])

        await session.restore()

        XCTAssertEqual(session.phase, .noWorkspace)
        XCTAssertEqual(session.user?.id, actor)
        XCTAssertNil(session.activeOrganization)
        XCTAssertFalse(session.can("job.view"))
        XCTAssertEqual(api.auth, .none)
    }

    func testSignInHydratesBeforePublishingWorkspace() async {
        let (session, _) = controller([
            .init(200, #"{"token":"fixture-ignored"}"#), .init(200, activeSession),
            .init(200, oneOrganization), .init(200, catalog), .init(200, features)
        ])

        await session.signIn(email: "fixture@example.invalid", password: "test-password")

        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/api/auth/sign-in/email", "/api/auth/get-session", "/api/auth/organization/list",
            "/v1/query/catalog", "/v1/features"
        ])
        let body = try? XCTUnwrap(URLProtocolFixture.recorded[0].body)
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
        XCTAssertEqual(json?["email"], "fixture@example.invalid")
        XCTAssertEqual(json?["password"], "test-password")
    }

    func testSignInFailureNeverPublishesIdentity() async {
        let (session, api) = controller([.init(401, #"{"code":"INVALID_EMAIL_OR_PASSWORD","message":"Invalid credentials"}"#)])

        await session.signIn(email: "fixture@example.invalid", password: "bad-password")

        XCTAssertEqual(session.phase, .failed)
        XCTAssertNil(session.user)
        XCTAssertFalse(session.can("job.view"))
        XCTAssertEqual(api.auth, .none)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
    }

    func testSignInKeepsLoginPhaseWhileRequestIsPending() async throws {
        let gate = URLProtocolFixture.Gate()
        let (session, _) = controller([.init(401, "{}", gate: gate)])
        let signIn = Task { await session.signIn(email: "fixture@example.invalid", password: "test-password") }
        for _ in 0..<100 where URLProtocolFixture.recorded.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(session.phase, .signedOut)
        gate.release()
        await signIn.value
    }

    func testNewSignInDoesNotReusePreviousOriginCookie() async throws {
        let gate = URLProtocolFixture.Gate()
        let transport = URLProtocolFixture.session([.init(401, "{}", gate: gate)])
        let storage = try XCTUnwrap(transport.configuration.httpCookieStorage)
        let previous = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "app.thorbis.com", .path: "/", .name: "thorbis.session", .value: "previous-account"
        ]))
        storage.setCookie(previous)
        defer { storage.deleteCookie(previous) }
        let api = APIClient(session: transport, baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: isolatedDefaults())

        let signIn = Task { await session.signIn(email: "new@example.invalid", password: "invalid") }
        for _ in 0..<100 where URLProtocolFixture.recorded.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/api/auth/sign-in/email")
        XCTAssertNil(URLProtocolFixture.recorded.first?.header("cookie"))
        XCTAssertFalse(storage.cookies?.contains(where: { $0.name == "thorbis.session" }) ?? false)
        gate.release()
        await signIn.value
    }

    func testOneMembershipIsActivatedBeforeAuthorityLoads() async {
        let (session, _) = controller([
            .init(200, inactiveSession), .init(200, oneOrganization), .init(200, "{}"),
            .init(200, activeSession), .init(200, catalog), .init(200, features)
        ])

        await session.restore()

        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/api/auth/get-session", "/api/auth/organization/list", "/api/auth/organization/set-active",
            "/api/auth/get-session", "/v1/query/catalog", "/v1/features"
        ])
        let body = try? XCTUnwrap(URLProtocolFixture.recorded[2].body)
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
        XCTAssertEqual(json?["organizationId"], first)
    }

    func testWorkspaceSelectionRevalidatesSessionAndPublishesOnlySelectedAuthority() async {
        let memberships = #"[{"id":"019f0000-0000-7000-8000-000000000001","name":"First"},{"id":"019f0000-0000-7000-8000-000000000002","name":"Second"}]"#
        let selectedSession = activeSession.replacingOccurrences(of: first, with: second)
        let selectedCatalog = catalog.replacingOccurrences(of: first, with: second)
        let selectedFeatures = features.replacingOccurrences(of: first, with: second)
        let (session, _) = controller([
            .init(200, inactiveSession), .init(200, memberships), .init(200, "{}"),
            .init(200, selectedSession), .init(200, selectedCatalog), .init(200, selectedFeatures)
        ])
        await session.restore()

        await session.selectOrganization(id: second)

        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.activeOrganization?.id, second)
        XCTAssertTrue(session.can("job.view", feature: "jobs"))
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/api/auth/get-session", "/api/auth/organization/list", "/api/auth/organization/set-active",
            "/api/auth/get-session", "/v1/query/catalog", "/v1/features"
        ])
    }

    func testInvalidCatalogFailsClosed() async {
        let wrongActor = catalog.replacingOccurrences(of: actor, with: "other-actor")
        let (session, api) = controller([.init(200, activeSession), .init(200, oneOrganization), .init(200, wrongActor)])

        await session.restore()

        XCTAssertEqual(session.phase, .failed)
        XCTAssertFalse(session.can("job.view"))
        XCTAssertTrue(session.capabilities.isEmpty)
        XCTAssertEqual(api.auth, .none)
    }

    func testFailedFeatureLookupDoesNotGrantCapabilities() async {
        let (session, _) = controller([.init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(503, "{}")])

        await session.restore()

        XCTAssertEqual(session.phase, .failed)
        XCTAssertFalse(session.can("job.view"))
    }

    func testSignOutRevokesServerSessionAndClearsLocalAuthorityEvenOnFailure() async {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(503, "{}")
        ])
        var invalidations = 0
        session.onInvalidate = { invalidations += 1 }
        await session.restore()
        let before = invalidations

        await session.signOut()

        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.user)
        XCTAssertTrue(session.capabilities.isEmpty)
        XCTAssertFalse(session.can("job.view"))
        XCTAssertEqual(api.auth, .none)
        XCTAssertEqual(invalidations, before + 1)
        XCTAssertEqual(URLProtocolFixture.recorded.last?.url?.path, "/api/auth/sign-out")
        XCTAssertEqual(URLProtocolFixture.recorded.last?.method, "POST")
    }

    /// The order the "Signing out…" screen relies on, not the screen itself: the session stays open
    /// until this phone's alerts are stopped, which can take as long as a request. The app shows "Signing out…" for all of it, because work saved then would be deleted.
    func testSigningOutIsKnownWhileThisPhonesAlertsAreStillBeingStopped() async throws {
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, "{}")
        ])
        await session.restore()
        let (resume, continuation) = AsyncStream<Void>.makeStream()
        var unbinding = false, cleared = false
        session.onWillUnbindDevice = {
            unbinding = true
            for await _ in resume { break }
        }
        session.onSignedOut = { cleared = true }
        XCTAssertFalse(session.signingOut)

        let signOut = Task { await session.signOut() }
        for _ in 0..<100 where !unbinding {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(unbinding)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.signingOut)
        XCTAssertFalse(cleared, "Nothing on the phone is deleted while the app could still be in use")

        continuation.finish()
        await signOut.value
        XCTAssertTrue(cleared)
        XCTAssertFalse(session.signingOut)
        XCTAssertEqual(session.phase, .signedOut)
    }

    /// The job step button on the Lock Screen works without the app on screen, so it checks for itself.
    func testAJobStepIsRefusedWhileSigningOut() async throws {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog), .init(200, features),
            .init(200, "{}")
        ])
        await session.restore()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("job-step-sign-out-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let outbox = FieldOutbox(directory: folder, defaults: isolatedDefaults())
        let store = Store { _ in ([], []) }
        JobStepIntentRunner.configure(api: api, session: session, outbox: outbox, store: store)
        let (resume, continuation) = AsyncStream<Void>.makeStream()
        var unbinding = false
        session.onWillUnbindDevice = {
            unbinding = true
            for await _ in resume { break }
        }
        let signOut = Task { await session.signOut() }
        for _ in 0..<100 where !unbinding {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.phase, .ready, "The session is still open, so only signingOut can tell")

        do {
            try await JobStepIntentRunner.run(jobID: "11111111-1111-4111-8111-111111111111", target: "en_route")
            XCTFail("A step saved now would be deleted by the sign-out")
        } catch {
            XCTAssertEqual((error as? JobStepIntentRunner.Failure)?.message, "Open Thorbis to sign in.")
        }
        XCTAssertTrue(outbox.entries.isEmpty)

        continuation.finish()
        await signOut.value
    }

    func testLateRestoreResponseCannotRepublishAfterSignOut() async throws {
        let gate = URLProtocolFixture.Gate()
        let (session, api) = controller([.init(200, activeSession, gate: gate), .init(200, "{}")])
        let restore = Task { await session.restore() }
        for _ in 0..<100 where URLProtocolFixture.recorded.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/api/auth/get-session")

        await session.signOut()
        gate.release()
        await restore.value

        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.user)
        XCTAssertTrue(session.capabilities.isEmpty)
        XCTAssertEqual(api.auth, .none)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [
            "/api/auth/get-session", "/api/auth/sign-out"
        ])
    }

    func testFailedRemoteSignOutRemovesOnlySessionOriginCookie() async throws {
        let transport = URLProtocolFixture.session([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog),
            .init(200, features), .init(503, "{}")
        ])
        let storage = try XCTUnwrap(transport.configuration.httpCookieStorage)
        let current = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "app.thorbis.com", .path: "/", .name: "thorbis.session", .value: "old"
        ]))
        let unrelated = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "other.example", .path: "/", .name: "other.session", .value: "keep"
        ]))
        storage.setCookie(current)
        storage.setCookie(unrelated)
        defer { storage.deleteCookie(current); storage.deleteCookie(unrelated) }
        let api = APIClient(session: transport, baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: isolatedDefaults())
        await session.restore()

        await session.signOut()

        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertFalse(storage.cookies?.contains(where: { $0.name == "thorbis.session" }) ?? false)
        XCTAssertTrue(storage.cookies?.contains(where: { $0.name == "other.session" }) ?? false)
    }

    func testExplicitSignOutPreventsLaterRestoreOfLateCookie() async {
        let defaults = isolatedDefaults()
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog),
            .init(200, features), .init(200, "{}")
        ]), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: defaults)
        await session.restore()
        await session.signOut()

        let laterAPI = APIClient(session: URLProtocolFixture.session([.init(200, activeSession)]),
                                 baseURL: "https://app.thorbis.com")
        let laterSession = SessionController(api: laterAPI, defaults: defaults)
        await laterSession.restore()

        XCTAssertEqual(laterSession.phase, .signedOut)
        XCTAssertNil(laterSession.user)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
    }

    func testSuccessfulFreshSignInUnlocksFutureRestore() async {
        let defaults = isolatedDefaults()
        let prior = SessionController(api: APIClient(session: URLProtocolFixture.session([.init(200, "{}")]),
                                                     baseURL: "https://app.thorbis.com"), defaults: defaults)
        await prior.signOut()
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, "{}"), .init(200, activeSession), .init(200, oneOrganization),
            .init(200, catalog), .init(200, features)
        ]), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: defaults)

        await session.signIn(email: "fixture@example.invalid", password: "new-password")

        XCTAssertEqual(session.phase, .ready)
        let future = SessionController(api: APIClient(session: URLProtocolFixture.session([.init(200, "null")]),
                                                     baseURL: "https://app.thorbis.com"), defaults: defaults)
        await future.restore()
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/api/auth/get-session")
    }

    func testSignOutBlocksFreshSignInUntilServerReplyThenAllowsIt() async throws {
        let gate = URLProtocolFixture.Gate()
        let (session, _) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog),
            .init(200, features), .init(200, "{}", gate: gate),
            .init(200, "{}"), .init(200, activeSession), .init(200, oneOrganization),
            .init(200, catalog), .init(200, features)
        ])
        await session.restore()
        let signOut = Task { await session.signOut() }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 5 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.phase, .restoring)
        XCTAssertFalse(session.can("job.view"))

        await session.signIn(email: "fixture@example.invalid", password: "new-password")
        await session.restore()
        await session.selectOrganization(id: first)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 5)
        XCTAssertNil(session.error)
        gate.release()
        await signOut.value
        XCTAssertEqual(session.phase, .signedOut)

        await session.signIn(email: "fixture@example.invalid", password: "new-password")
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(URLProtocolFixture.recorded[5].url?.path, "/api/auth/sign-in/email")
    }

    func testAuthenticatedDetail401InvalidatesSessionAndStoreBeforeThrowing() async {
        let (session, api) = controller([
            .init(200, activeSession), .init(200, oneOrganization), .init(200, catalog),
            .init(200, features), .init(401, #"{"title":"Unauthorized","status":401}"#)
        ])
        var invalidations = 0
        session.onInvalidate = { invalidations += 1 }
        await session.restore()
        let before = invalidations

        do {
            _ = try await api.job("00000000-0000-4000-8000-000000000001")
            XCTFail("Expected unauthorized detail")
        } catch let problem as Problem {
            XCTAssertEqual(problem.status, 401)
            XCTAssertEqual(session.phase, .failed)
            XCTAssertEqual(api.auth, .none)
            XCTAssertTrue(session.capabilities.isEmpty)
            XCTAssertEqual(invalidations, before + 1)
        } catch { XCTFail("Unexpected error: \(error)") }
    }
}
