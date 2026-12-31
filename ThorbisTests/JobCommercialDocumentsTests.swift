import XCTest
@testable import Thorbis

@MainActor
final class JobCommercialDocumentsTests: XCTestCase {
    private func id(_ value: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", value) }
    private func scope(job: Int = 100, origin: Int? = nil) -> JobDocumentScope {
        .init(jobID: id(job), organizationID: id(1), customerID: id(2), originEstimateID: origin.map(id))
    }
    func testJobEstimatePagesLoadOnlyOnDemandAndRemainIncompleteUntilLastPage() async throws {
        let client = api([.init(200, page([link(11)], cursor: id(1011))), .init(200, estimate(11)),
                          .init(200, page([link(12)])), .init(200, estimate(12))])
        let documents = JobDocumentCollections()
        let first = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(first)
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)])
        XCTAssertFalse(documents.estimates?.isComplete ?? true)
        XCTAssertNil(documents.estimates?.issue)
        XCTAssertTrue(documents.canLoadMoreEstimates)
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.url?.path == "/v1/jobs/\(id(100))/estimates" }.count, 1)
        let next = await documents.loadNextEstimatePage(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(next)
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11), id(12)])
        XCTAssertTrue(documents.estimates?.isComplete ?? false)
        XCTAssertFalse(documents.canLoadMoreEstimates)
    }
    func testJobEstimatePageInterruptionRetriesSameCursorWithoutLosingFirstPage() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let client = api([.init(200, page([link(11)], cursor: id(1011))), .init(200, estimate(11)),
                          .init(200, page([link(12)])), .init(200, estimate(12), gate: gate),
                          .init(200, page([link(12)])), .init(200, estimate(12))])
        let documents = JobDocumentCollections()
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        let task = Task { @MainActor in await documents.loadNextEstimatePage(scope: scope(), api: client, isCurrent: { true }) }
        for _ in 0..<300 where !URLProtocolFixture.recorded.contains(where: { $0.url?.path == "/v1/estimates/\(id(12))" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(URLProtocolFixture.recorded.contains { $0.url?.path == "/v1/estimates/\(id(12))" })
        task.cancel(); gate.release(); _ = await task.value
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)])
        XCTAssertTrue(documents.canLoadMoreEstimates); XCTAssertNotNil(documents.estimatePageError)
        _ = await documents.loadNextEstimatePage(scope: scope(), api: client, isCurrent: { true })
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11), id(12)])
        let cursors = URLProtocolFixture.recorded.compactMap(\.url).filter { $0.path == "/v1/jobs/\(id(100))/estimates" }.compactMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "cursor" })?.value }
        XCTAssertEqual(cursors, [id(1011), id(1011)])
        XCTAssertTrue(documents.estimates?.isComplete ?? false)
    }
    func testJobEstimatePageDeniedAccessClearsPriorRows() async throws {
        let client = api([.init(200, page([link(11)], cursor: id(1011))), .init(200, estimate(11)),
                          .init(403, problem(403))])
        let documents = JobDocumentCollections()
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        _ = await documents.loadNextEstimatePage(scope: scope(), api: client, isCurrent: { true })
        XCTAssertNil(documents.estimates); XCTAssertFalse(documents.canLoadMoreEstimates)
        XCTAssertNotNil(documents.estimatePageError)
    }
    func testJobEstimatePageRetiredAuthorityClearsPriorRows() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let client = api([.init(200, page([link(11)], cursor: id(1011))), .init(200, estimate(11)),
                          .init(200, page([link(12)]), gate: gate)])
        let documents = JobDocumentCollections()
        var current = true
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { current })
        let task = Task { @MainActor in await documents.loadNextEstimatePage(scope: scope(), api: client, isCurrent: { current }) }
        for _ in 0..<300 where URLProtocolFixture.recorded.filter({ $0.url?.path == "/v1/jobs/\(id(100))/estimates" }).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        current = false; gate.release(); _ = await task.value
        XCTAssertNil(documents.estimates); XCTAssertFalse(documents.canLoadMoreEstimates)
    }
    func testJobEstimatePageDiscardsFormerOriginWhenJobScopeChanges() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let oldScope = scope(origin: 11)
        var currentScope = oldScope
        let client = api([.init(200, page([link(11)]), gate: gate)])
        let documents = JobDocumentCollections()
        let task = Task { @MainActor in await documents.loadFirstEstimatePage(scope: oldScope, api: client, isCurrent: { currentScope == oldScope }) }
        for _ in 0..<300 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        currentScope = scope(origin: 12); gate.release(); _ = await task.value
        XCTAssertNil(documents.estimates); XCTAssertFalse(documents.canLoadMoreEstimates)
    }
    func testJobEstimateDetailFailureOffersRefreshAndCreationRemainsGated() async throws {
        let client = api([.init(200, page([link(11)])), .init(503, problem(503)),
                          .init(200, page([link(11)])), .init(200, estimate(11))])
        let documents = JobDocumentCollections()
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(documents.estimatePageNeedsRefresh); XCTAssertNotNil(documents.estimatePageError)
        XCTAssertFalse(JobEstimateCreation.canOpen(canCreate: true, canView: true, estimatesComplete: documents.estimates?.isComplete == true))
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)])
        XCTAssertTrue(JobEstimateCreation.canOpen(canCreate: true, canView: true, estimatesComplete: documents.estimates?.isComplete == true))
        XCTAssertNil(documents.estimatePageError)
    }
    func testJobEstimateRefreshRetainsSameScopeRecordAsStaleOnTransientFailure() async throws {
        let client = api([.init(200, page([link(11)])), .init(200, estimate(11)),
                          .init(200, page([link(11)])), .init(503, problem(503))])
        let documents = JobDocumentCollections()
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, retainExisting: true, isCurrent: { true })
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)])
        XCTAssertTrue(documents.estimates?.freshIDs.isEmpty == true)
        XCTAssertFalse(documents.estimates?.isComplete ?? true)
        XCTAssertTrue(documents.estimatePageNeedsRefresh)
    }
    func testJobEstimateOfflineRefreshRetainsLinkedMemoryWhenDetailCopyIsMissing() async throws {
        let client = api([.init(200, page([link(11)])), .init(200, estimate(11))])
        let savedScope = "paged-offline-" + UUID().uuidString
        client.savedCopyScope = savedScope
        let documents = JobDocumentCollections()
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        let membershipPath = "/v1/jobs/\(id(100))/estimates"
        SavedCopyStore.shared.waitForQueuedWrites()
        let membershipKey = SavedCopies.key(origin: "https://app.thorbis.com", path: membershipPath, query: [])
        XCTAssertTrue(SavedCopyStore.shared.exists(scope: savedScope, key: membershipKey), "Online page must actually be saved for offline use")
        let detailKey = SavedCopies.key(origin: "https://app.thorbis.com", path: "/v1/estimates/\(id(11))", query: [])
        let detailFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SavedCopies").appendingPathComponent(savedScope).appendingPathComponent("\(detailKey).json")
        try? FileManager.default.removeItem(at: detailFile)
        XCTAssertFalse(SavedCopyStore.shared.exists(scope: savedScope, key: detailKey), "Exercise missing detail copy")
        client.knownOffline = true
        URLProtocolFixture.setRoutes([membershipPath: URLProtocolFixture.offline,
                                      "/v1/estimates/\(id(11))": URLProtocolFixture.offline])
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, retainExisting: true, isCurrent: { true })
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)])
        XCTAssertTrue(documents.estimates?.freshIDs.isEmpty == true)
        XCTAssertFalse(documents.estimates?.isComplete ?? true)
        XCTAssertTrue(documents.estimatePageNeedsRefresh)
    }
    func testPreparingEstimateExplicitlyCompletesFreshMembershipBeforeCreation() async throws {
        let client = api([.init(200, page([link(11)], cursor: id(1011))), .init(200, estimate(11))])
        let documents = JobDocumentCollections()
        _ = await documents.loadFirstEstimatePage(scope: scope(), api: client, isCurrent: { true })
        XCTAssertFalse(JobEstimateCreation.canOpen(canCreate: true, canView: true, estimatesComplete: documents.estimates?.isComplete == true))
        URLProtocolFixture.setRoutes(["/v1/jobs/\(id(100))/estimates": .init(200, page([link(11), link(12)])),
                                      "/v1/estimates/\(id(11))": .init(200, estimate(11)),
                                      "/v1/estimates/\(id(12))": .init(200, estimate(12))])
        let verified = await JobDocumentsLoader.estimates(scope: scope(), api: client, retaining: nil, isCurrent: { true })
        XCTAssertTrue(JobEstimateCreation.canOpen(canCreate: true, canView: true, estimatesComplete: verified?.isComplete == true))
        XCTAssertEqual(Set(verified?.records.map(\.id) ?? []), [id(11), id(12)])
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)], "Explicit preparation does not replace the paged list")
    }
    func testEstimateCreationRejectsCompleteReadForFormerOriginOrAuthority() {
        let old = scope(origin: 11), changed = scope(origin: 12)
        XCTAssertTrue(JobEstimateCreation.currentComplete(scope: old, readScope: old, complete: true, authorityCurrent: true))
        XCTAssertFalse(JobEstimateCreation.currentComplete(scope: changed, readScope: old, complete: true, authorityCurrent: true))
        XCTAssertFalse(JobEstimateCreation.currentComplete(scope: old, readScope: old, complete: true, authorityCurrent: false))
    }

    func testJobInvoiceReferencesExtendOnlyWhenSuffixesCollide() {
        let first = "00000000-0000-4000-8000-000000001234"
        let second = "00000000-0000-4000-8000-000000011234"
        let third = "00000000-0000-4000-8000-000000005678"
        let ids = [first, second, third]
        XCTAssertEqual(JobInvoiceReferences.reference(for: first, among: ids), "INV-001234")
        XCTAssertEqual(JobInvoiceReferences.reference(for: second, among: ids), "INV-011234")
        XCTAssertEqual(JobInvoiceReferences.reference(for: third, among: ids), "INV-005678")
    }

    func testInvoiceRecoveryNoticeStaysInOriginalAPIAndSavedCopyScope() {
        let revision = UUID()
        XCTAssertTrue(JobInvoiceRecoveryContext.matches(origin: "https://one.example", savedCopyRevision: revision,
            currentOrigin: "https://one.example", currentSavedCopyRevision: revision))
        XCTAssertFalse(JobInvoiceRecoveryContext.matches(origin: "https://one.example", savedCopyRevision: revision,
            currentOrigin: "https://two.example", currentSavedCopyRevision: revision))
        XCTAssertFalse(JobInvoiceRecoveryContext.matches(origin: "https://one.example", savedCopyRevision: revision,
            currentOrigin: "https://one.example", currentSavedCopyRevision: UUID()))
    }

    func testDirectPaymentActionOnlyOffersFreshPayableInvoiceForThisJob() throws {
        let decoder = JSONDecoder()
        let first = try decoder.decode(InvoiceRecord.self, from: Data(invoice(50).utf8))
        let second = try decoder.decode(InvoiceRecord.self, from: Data(invoice(51).utf8))
        let draft = try decoder.decode(InvoiceRecord.self, from: Data(invoice(52, status: "draft").utf8))
        let paid = try decoder.decode(InvoiceRecord.self, from: Data(invoice(53, paid: 10000).utf8))
        let foreign = try decoder.decode(InvoiceRecord.self, from: Data(invoice(54, job: 101).utf8))
        let eligible = JobInvoiceDirectPayment.step(invoice: first, scope: scope(), freshIDs: [first.id, second.id], canCollect: true)
        XCTAssertEqual(eligible, .collect(invoiceID: first.id, due: 10000, currency: "USD"))
        XCTAssertEqual(JobInvoiceDirectPayment.step(invoice: second, scope: scope(), freshIDs: [first.id, second.id], canCollect: true), .collect(invoiceID: second.id, due: 10000, currency: "USD"))
        XCTAssertNil(JobInvoiceDirectPayment.step(invoice: first, scope: scope(), freshIDs: [], canCollect: true))
        XCTAssertNil(JobInvoiceDirectPayment.step(invoice: first, scope: scope(), freshIDs: [first.id], canCollect: false))
        XCTAssertNil(JobInvoiceDirectPayment.step(invoice: draft, scope: scope(), freshIDs: [draft.id], canCollect: true))
        XCTAssertNil(JobInvoiceDirectPayment.step(invoice: paid, scope: scope(), freshIDs: [paid.id], canCollect: true))
        XCTAssertNil(JobInvoiceDirectPayment.step(invoice: foreign, scope: scope(), freshIDs: [foreign.id], canCollect: true))
    }

    func testOverviewPaymentShortcutRequiresOneUnambiguousFreshInvoice() throws {
        let decoder = JSONDecoder()
        let first = try decoder.decode(InvoiceRecord.self, from: Data(invoice(50).utf8))
        let second = try decoder.decode(InvoiceRecord.self, from: Data(invoice(51).utf8))
        let paid = try decoder.decode(InvoiceRecord.self, from: Data(invoice(53, paid: 10000).utf8))
        let foreign = try decoder.decode(InvoiceRecord.self, from: Data(invoice(54, job: 101).utf8))
        func choose(_ records: [InvoiceRecord], _ fresh: Set<String>, _ complete: Bool = true, _ canCollect: Bool = true) -> TechJobStep? {
            JobInvoiceDirectPayment.singleStep(invoices: records, scope: scope(), freshIDs: fresh, isComplete: complete, canCollect: canCollect)
        }
        XCTAssertEqual(choose([first, paid], [first.id, paid.id]), .collect(invoiceID: first.id, due: 10000, currency: "USD"))
        XCTAssertNil(choose([first, second], [first.id, second.id]))
        XCTAssertNil(choose([first, paid], [first.id]))
        XCTAssertNil(choose([first], [first.id], false))
        XCTAssertNil(choose([first], [first.id], true, false))
        XCTAssertNil(choose([first, foreign], [first.id, foreign.id]))
    }

    func testPaymentRouteNeverUsesAFormerOrMissingInvoice() async throws {
        let client = api([.init(200, invoice(50)), .init(200, #"{"items":[]}"#)])
        let model = InvoicePaymentCollectionModel(api: client, invoiceID: id(50), expectedJobScope: scope())
        await model.load()
        XCTAssertTrue(model.canRecordPayment)
        let current = try XCTUnwrap(model.invoice)
        XCTAssertNotNil(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(50),
                                                     selected: current, loadedID: id(50), model: model, scope: scope()))
        XCTAssertNil(JobInvoicePaymentRoute.make(requestedID: id(51), selectedID: id(51),
                                                  selected: nil, loadedID: id(50), model: model, scope: scope()))
        XCTAssertNil(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(51),
                                                  selected: current, loadedID: id(50), model: model, scope: scope()))
        XCTAssertNil(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(50),
                                                  selected: current, loadedID: id(51), model: model, scope: scope()))
        XCTAssertNil(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(50),
                                                  selected: current, loadedID: id(50), model: model, scope: scope(job: 101)))
    }

    func testPaymentRouteKeepsItsModelWhenAnotherInvoiceBecomesSelected() async throws {
        let client = api([.init(200, invoice(50)), .init(200, #"{"items":[]}"#),
                          .init(200, invoice(51)), .init(200, #"{"items":[]}"#)])
        let first = InvoicePaymentCollectionModel(api: client, invoiceID: id(50), expectedJobScope: scope())
        await first.load()
        let route = try XCTUnwrap(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(50),
                                                              selected: first.invoice, loadedID: id(50), model: first, scope: scope(), authorityToken: ["session-A"]))
        let second = InvoicePaymentCollectionModel(api: client, invoiceID: id(51), expectedJobScope: scope())
        await second.load()
        XCTAssertTrue(second.canRecordPayment)
        XCTAssertEqual(route.invoice.id, id(50))
        XCTAssertEqual(route.authorityToken, ["session-A"])
        XCTAssertTrue(route.model === first, "The presented sheet must not switch to a newly selected model")
        XCTAssertTrue(route.belongs(to: scope()))
        XCTAssertTrue(route.belongs(to: scope(origin: 55)), "A changed estimate does not change the invoice's job or customer")
        XCTAssertFalse(route.belongs(to: scope(job: 101)), "A changed job must retire the payment sheet")
        XCTAssertFalse(route.belongs(to: .init(jobID: id(100), organizationID: id(1), customerID: id(4))),
                       "A changed customer must retire the payment sheet")
        XCTAssertNil(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(51),
                                                  selected: second.invoice, loadedID: id(51), model: second, scope: scope()))
        XCTAssertNil(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(50),
                                                  selected: first.invoice, loadedID: id(50), model: second, scope: scope()),
                     "A stale ID marker cannot disguise a model for another invoice")
    }

    func testOverlappingLoadsForSameInvoiceWaitForTheExistingRead() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let client = api([.init(200, invoice(50), gate: gate), .init(200, #"{"items":[]}"#)])
        let model = InvoicePaymentCollectionModel(api: client, invoiceID: id(50), expectedJobScope: scope())
        let loads = JobInvoicePaymentLoads()
        let first = Task { await loads.load(model) }
        for _ in 0..<100 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        var secondFinished = false
        let second = Task { await loads.load(model); secondFinished = true }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(secondFinished, "The collect action must await the existing load")
        gate.release(); await first.value; await second.value
        XCTAssertTrue(secondFinished)
        XCTAssertTrue(model.canRecordPayment)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2, "Coalesced loads request one invoice and its history")
    }

    func testInvoiceLoadCoordinatorWaitsForFirstModelAfterAnotherModelStarts() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let client = api([.init(200, invoice(50), gate: gate), .init(200, invoice(51)),
                          .init(200, #"{"items":[]}"#), .init(200, #"{"items":[]}"#)])
        let firstModel = InvoicePaymentCollectionModel(api: client, invoiceID: id(50), expectedJobScope: scope())
        let secondModel = InvoicePaymentCollectionModel(api: client, invoiceID: id(51), expectedJobScope: scope())
        let loads = JobInvoicePaymentLoads()
        let first = Task { await loads.load(firstModel) }
        for _ in 0..<100 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await loads.load(secondModel)
        XCTAssertTrue(secondModel.canRecordPayment)
        var repeatedFinished = false
        let repeated = Task { await loads.load(firstModel); repeatedFinished = true }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(repeatedFinished, "Returning to an in-flight model must await that model's original read")
        gate.release(); await first.value; await repeated.value
        XCTAssertTrue(firstModel.canRecordPayment)
        XCTAssertTrue(repeatedFinished)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 4)
    }

    func testJobLoadWaitsForSheetOwnedReadOfTheSameModel() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let client = api([.init(200, invoice(50), gate: gate), .init(200, #"{"items":[]}"#)])
        let model = InvoicePaymentCollectionModel(api: client, invoiceID: id(50), expectedJobScope: scope())
        let sheetRead = Task { await model.load() }
        for _ in 0..<100 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        let loads = JobInvoicePaymentLoads()
        var jobReadFinished = false
        let jobRead = Task { await loads.load(model); jobReadFinished = true }
        var cancelledWouldOpen = false
        let cancelled = Task { await loads.load(model); if !Task.isCancelled { cancelledWouldOpen = true } }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(jobReadFinished, "A job refresh must wait for the sheet's in-flight read")
        cancelled.cancel()
        gate.release(); await sheetRead.value; await jobRead.value; await cancelled.value
        XCTAssertTrue(model.canRecordPayment)
        XCTAssertFalse(cancelledWouldOpen, "A cancelled route must not present after the shared read completes")
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }

    func testSavedInvoiceDoesNotCrossReadScopesBeforeLiveResponse() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            JobDetailCache.bind(readCacheID: nil)
            try? FileManager.default.removeItem(at: directory)
        }
        let previous = UUID()
        let record = try JSONDecoder().decode(InvoiceRecord.self, from: Data(invoice(50).utf8))
        func preview() -> InvoiceRecord? {
            SavedDocumentPreview.invoice(JobDetailCache.invoice(record.id), id: record.id, organization: record.organizationId)
        }
        let legacy = directory.appendingPathComponent("JobDetailCache", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: legacy.appendingPathComponent("\(record.id).invoice.json"))
        JobDetailCache.bind(readCacheID: previous, baseDirectory: directory)
        XCTAssertNil(preview(), "Legacy files have no verified authority")
        JobDetailCache.save(invoice: record)
        JobDetailCache.save(invoices: [record], jobID: id(100))
        JobDetailCache.bind(readCacheID: nil)
        XCTAssertNil(preview())
        JobDetailCache.bind(readCacheID: previous, baseDirectory: directory)
        XCTAssertEqual(preview()?.id, record.id, "A verified offline reopen keeps the same invoice")
        XCTAssertEqual(JobDetailCache.invoices(id(100))?.map(\.id), [record.id])
        JobDetailCache.bind(readCacheID: UUID(), baseDirectory: directory)
        XCTAssertNil(preview(), "The same organization and invoice id cannot restore a prior grant")
        XCTAssertNil(JobDetailCache.invoices(id(100)))
        JobDetailCache.bind(readCacheID: previous, baseDirectory: directory)
        XCTAssertNil(preview(), "Superseded files are removed")
    }

    func testPreviouslyLoadedInvoiceCannotBecomeOfflineFallbackForAnotherScope() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            JobDetailCache.bind(readCacheID: nil)
            try? FileManager.default.removeItem(at: directory)
        }
        let suite = "scoped-invoice-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let outbox = FieldOutbox(directory: directory, defaults: defaults)
        outbox.bind(actorID: id(3), organizationID: id(1))
        let client = api([.init(200, invoice(50)), .init(200, #"{"items":[]}"#), URLProtocolFixture.offline])
        let model = InvoicePaymentCollectionModel(api: client, invoiceID: id(50),
            intentStore: InvoicePaymentIntentStore(defaults: defaults), expectedJobScope: scope())
        model.outbox = outbox
        JobDetailCache.bind(readCacheID: UUID(), baseDirectory: directory)
        await model.load()
        XCTAssertTrue(model.canRecordPayment)
        client.retireAuthorityReads()
        JobDetailCache.bind(readCacheID: UUID(), baseDirectory: directory)
        XCTAssertFalse(model.canRecordPayment)
        await model.load()
        XCTAssertNil(model.invoice)
        XCTAssertFalse(model.offlineCopy)
        XCTAssertFalse(model.canRecordPayment)
    }

    func testOfflineCashAndCheckRemainAvailableThroughTheScopedPaymentRoute() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "job-payment-route-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        JobDetailCache.bind(readCacheID: UUID(), baseDirectory: directory)
        defer { JobDetailCache.bind(readCacheID: nil) }
        let outbox = FieldOutbox(directory: directory, defaults: defaults)
        outbox.bind(actorID: id(3), organizationID: id(1))
        for method in [FieldPaymentMethod.cash, .check] {
            let value = Int.random(in: 100_000_000...999_999_999)
            let record = try JSONDecoder().decode(InvoiceRecord.self, from: Data(invoice(value).utf8))
            JobDetailCache.save(invoice: record)
            let model = InvoicePaymentCollectionModel(api: api([URLProtocolFixture.offline]), invoiceID: record.id,
                intentStore: InvoicePaymentIntentStore(defaults: defaults), makeIdempotencyKey: { "offline-\(UUID().uuidString)" },
                expectedJobScope: scope())
            model.outbox = outbox
            model.policyVersion = 1
            await model.load()
            XCTAssertTrue(model.offlineCopy)
            let route = try XCTUnwrap(JobInvoicePaymentRoute.make(requestedID: record.id, selectedID: record.id,
                selected: record, loadedID: record.id, model: model, scope: scope()))
            let queued = await route.model.record(amountCents: 1000, method: method)
            XCTAssertTrue(queued)
            XCTAssertEqual(outbox.waitingPayments(invoiceID: record.id).first?.method, method.rawValue)
        }
    }

    func testDelayedInvoiceReadCannotOpenTheNewSelectionForTheOldRequest() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let client = api([.init(200, invoice(50), gate: gate), .init(200, invoice(51)),
                          .init(200, #"{"items":[]}"#), .init(200, #"{"items":[]}"#)])
        let first = InvoicePaymentCollectionModel(api: client, invoiceID: id(50), expectedJobScope: scope())
        let second = InvoicePaymentCollectionModel(api: client, invoiceID: id(51), expectedJobScope: scope())
        let delayed = Task { await first.load() }
        for _ in 0..<100 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        await second.load()
        XCTAssertTrue(second.canRecordPayment)
        gate.release(); await delayed.value
        XCTAssertTrue(first.canRecordPayment)
        XCTAssertNil(JobInvoicePaymentRoute.make(requestedID: id(50), selectedID: id(51),
                                                  selected: second.invoice, loadedID: id(51), model: second, scope: scope()))
    }

    func testCustomerInvoiceRowDoesNotAssertUnverifiableAmounts() throws {
        let cases: [[String: Any]] = [
            ["quantity": 1, "unitPrice": ["amount": 1000, "currency": "EUR"]],
            ["quantity": 1, "unitPrice": ["amount": -20000, "currency": "USD"]],
            ["quantity": 0, "unitPrice": ["amount": 1000, "currency": "USD"]]
        ]
        for (index, values) in cases.enumerated() {
            var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(invoice(50).utf8)) as? [String: Any])
            let extra = values.merging(["id": id(901 + index), "description": "Adjustment"]) { current, _ in current }
            let first = try XCTUnwrap((payload["lines"] as? [[String: Any]])?.first)
            payload["lines"] = [first, extra]
            let record = try JSONDecoder().decode(InvoiceRecord.self, from: JSONSerialization.data(withJSONObject: payload))
            XCTAssertNil(CustomerDocumentAmounts(lines: record.lines, currency: record.currency, amountPaid: record.amountPaid))
            let row = JobDocumentRow(invoice: record, fresh: true, customerFacing: true)
            XCTAssertNil(row.amount, "Unverifiable invoice amount must not appear on the customer overview")
            XCTAssertEqual(row.detail, "Amount needs verification", "The customer should know why the amount is hidden")
        }
    }

    func testCustomerEstimateRowDoesNotAssertMixedCurrencyAmount() throws {
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(estimate(10).utf8)) as? [String: Any])
        payload["lines"] = [
            ["id": id(901), "description": "Work", "quantity": 1, "unitPrice": ["amount": 10000, "currency": "USD"]],
            ["id": id(902), "description": "Material", "quantity": 1, "unitPrice": ["amount": 1000, "currency": "EUR"]]
        ]
        let record = try JSONDecoder().decode(EstimateRecord.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertNil(customerEstimateDisplay(record.lines, currency: "USD"))
        let row = JobDocumentRow(estimate: record, fresh: true, customerFacing: true)
        XCTAssertNil(row.amount, "Unverifiable estimate amount must not appear on the customer overview")
        XCTAssertEqual(row.detail, "Amount needs verification")
    }

    func testCustomerInvoiceRowKeepsVerifiedAmountAndBalance() throws {
        let record = try JSONDecoder().decode(InvoiceRecord.self, from: Data(invoice(50, paid: 2500).utf8))
        let row = JobDocumentRow(invoice: record, fresh: true, customerFacing: true)
        XCTAssertEqual(row.amount, "$100.00")
        XCTAssertEqual(row.detail, "$75.00\u{00A0}due")
    }

    func testEmptyEstimateOverviewDoesNotInventCurrency() throws {
        let record = try JSONDecoder().decode(EstimateRecord.self, from: Data(estimate(10).utf8))
        let row = JobDocumentRow(estimate: record, fresh: true, customerFacing: true)
        XCTAssertNil(row.amount)
        XCTAssertEqual(row.detail, "Amount needs verification")
    }

    func testEmptyInvoiceUsesItsExplicitCurrencyForZero() throws {
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(invoice(50).utf8)) as? [String: Any])
        payload["lines"] = []
        let record = try JSONDecoder().decode(InvoiceRecord.self, from: JSONSerialization.data(withJSONObject: payload))
        let row = JobDocumentRow(invoice: record, fresh: true, customerFacing: true)
        XCTAssertEqual(row.amount, "$0.00")
        XCTAssertEqual(row.detail, "$0.00\u{00A0}due")
    }

    func testApprovedEstimateWithUnknownOptionsDoesNotAssertBaseAmount() throws {
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(estimate(10).utf8)) as? [String: Any])
        payload["status"] = "approved"
        payload["lines"] = [["id": id(901), "description": "Base work", "quantity": 1,
                             "unitPrice": ["amount": 10000, "currency": "USD"]]]
        payload.removeValue(forKey: "options")
        let record = try JSONDecoder().decode(EstimateRecord.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertNil(record.options)
        let row = JobDocumentRow(estimate: record, fresh: true)
        XCTAssertNil(row.amount, "Absent options do not prove the base amount was accepted")
        XCTAssertEqual(row.detail, "View estimate details")
        let summary = try XCTUnwrap(JobEstimateSummary(records: [record], complete: true))
        XCTAssertTrue(summary.approvedUnavailable)
        XCTAssertTrue(summary.amounts.isEmpty, "The approved total cannot be inferred")
    }

    func testUnknownApprovedAmountPreservesSentTotalsWithoutPartialApprovedSum() throws {
        var unknown = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(estimate(10).utf8)) as? [String: Any])
        unknown["status"] = "approved"
        unknown.removeValue(forKey: "options")
        let uncertain = try JSONDecoder().decode(EstimateRecord.self, from: JSONSerialization.data(withJSONObject: unknown))
        let knownApproved = try pricedEstimate(status: "approved", cents: 1000)
        let sent = try pricedEstimate(status: "sent", cents: 2500)
        let summary = try XCTUnwrap(JobEstimateSummary(records: [uncertain, knownApproved, sent], complete: true))
        XCTAssertTrue(summary.approvedUnavailable)
        XCTAssertEqual(summary.amounts, [.init(status: "sent", currency: "USD", cents: 2500)])
    }

    func testAcceptanceReceiptsGiveTheRealApprovedTotal() throws {
        func approvedWithoutOptionsKey(_ n: Int) throws -> EstimateRecord {
            var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(estimate(n).utf8)) as? [String: Any])
            payload["status"] = "approved"
            payload["currentRevisionNumber"] = 2
            payload.removeValue(forKey: "options")
            return try JSONDecoder().decode(EstimateRecord.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let first = try approvedWithoutOptionsKey(10), second = try approvedWithoutOptionsKey(11)
        XCTAssertTrue(JobEstimateSummary.needsReceipt(first))
        let receipts = [first.id: JobEstimateAccepted(estimateId: first.id, revisionNumber: 2, totalAmount: 17_739, currency: "USD"),
                        second.id: JobEstimateAccepted(estimateId: second.id, revisionNumber: 2, totalAmount: 30_000, currency: "USD")]
        let summary = try XCTUnwrap(JobEstimateSummary(records: [first, second], complete: true, accepted: receipts))
        XCTAssertFalse(summary.approvedUnavailable)
        XCTAssertEqual(summary.amounts, [.init(status: "approved", currency: "USD", cents: 47_739)])
        // One receipt missing, or for an older revision: nothing is guessed.
        let partial = try XCTUnwrap(JobEstimateSummary(records: [first, second], complete: true, accepted: [first.id: receipts[first.id]!]))
        XCTAssertTrue(partial.approvedUnavailable)
        XCTAssertTrue(partial.amounts.isEmpty)
        let stale = [first.id: JobEstimateAccepted(estimateId: first.id, revisionNumber: 1, totalAmount: 17_739, currency: "USD")]
        XCTAssertTrue(try XCTUnwrap(JobEstimateSummary(records: [first], complete: true, accepted: stale)).approvedUnavailable)
    }

    func testApprovedOptionEstimateDoesNotShowBaseLinesAsAcceptedAmount() throws {
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(estimate(10).utf8)) as? [String: Any])
        payload["status"] = "approved"
        payload["lines"] = [["id": id(901), "description": "Base work", "quantity": 1,
                             "unitPrice": ["amount": 10000, "currency": "USD"]]]
        payload["options"] = [["id": id(902), "title": "Complete replacement", "description": "",
                               "lines": [], "totalAmount": 25000, "currency": "USD"]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let record = try JSONDecoder().decode(EstimateRecord.self, from: data)
        let row = JobDocumentRow(estimate: record, fresh: true)
        XCTAssertNil(row.amount, "The aggregate base lines do not identify which option was accepted")
        XCTAssertNotNil(row.detail)
        let customerRow = JobDocumentRow(estimate: record, fresh: true, customerFacing: true)
        XCTAssertNil(customerRow.amount)
        XCTAssertEqual(customerRow.detail, "View estimate details")
    }

    func testEstimateMembershipDeduplicatesAndRejectsAnotherJobForSameCustomer() async throws {
        let client = APIClient(session: URLProtocolFixture.session(routes: [
            "/v1/jobs/\(id(100))/estimates": .init(200, page([link(11), link(11), link(12, job: 101)])),
            "/v1/estimates/\(id(10))": .init(200, estimate(10)),
            "/v1/estimates/\(id(11))": .init(200, estimate(11))
        ]), baseURL: "https://app.thorbis.com")
        let result = await JobDocumentsLoader.estimates(scope: scope(origin: 10), api: client, retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(read.records.map(\.id), [id(10), id(11)])
        XCTAssertEqual(read.freshIDs, Set([id(10), id(11)]))
        XCTAssertFalse(read.isComplete)
        XCTAssertNotNil(read.issue)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 3)
        XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path.hasSuffix(self.id(12)) == true })
    }

    func testEstimatePageShowsSavedCopyWithoutEnablingCustomerDecision() async throws {
        let estimateID = id(11), path = "/v1/estimates/\(id(11))"
        let client = api([.init(200, estimate(11))])
        client.savedCopyScope = "estimate-page-" + UUID().uuidString
        _ = try await client.fieldEstimate(estimateID)
        SavedCopyStore.shared.waitForQueuedWrites()
        client.knownOffline = true
        let cached = try await client.fieldEstimateWithProvenance(estimateID)
        if case .savedCopy = cached.provenance.source {} else { XCTFail("Precondition: saved estimate must be readable") }
        URLProtocolFixture.setRoutes([path: URLProtocolFixture.offline])
        let result = await JobDocumentsLoader.estimatesForPage(scope: scope(), api: client, ids: [estimateID],
            previous: nil, membershipFresh: true, membershipComplete: true, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(read.records.map(\.id), [estimateID], "Offline data stays visible")
        XCTAssertTrue(read.freshIDs.isEmpty)
        XCTAssertFalse(read.isComplete, "A saved estimate must not authorize a decision")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, [path])
        XCTAssertEqual(URLProtocolFixture.recorded.first?.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testSharedJobEstimatesShowOfflineCopiesWithoutMarkingCollectionComplete() async throws {
        let linksPath = "/v1/jobs/\(id(100))/estimates", estimatePath = "/v1/estimates/\(id(11))"
        let client = api([.init(200, page([link(11)])), .init(200, estimate(11))])
        client.savedCopyScope = "shared-estimate-offline-" + UUID().uuidString
        _ = try await client.fieldJobEstimateLinks(id(100))
        _ = try await client.fieldEstimate(id(11))
        SavedCopyStore.shared.waitForQueuedWrites()
        client.knownOffline = true
        let cachedLinks = try await client.fieldJobEstimateLinkPage(id(100), isCurrent: { true })
        if case .savedCopy = cachedLinks.provenance.source {} else { XCTFail("Precondition: membership copy must be readable") }
        let cachedEstimate = try await client.fieldEstimateWithProvenance(id(11))
        if case .savedCopy = cachedEstimate.provenance.source {} else { XCTFail("Precondition: estimate copy must be readable") }
        URLProtocolFixture.setRoutes([linksPath: URLProtocolFixture.offline, estimatePath: URLProtocolFixture.offline])
        let result = await JobDocumentsLoader.estimates(scope: scope(), api: client, retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(read.records.map(\.id), [id(11)], "Saved estimates stay visible")
        XCTAssertTrue(read.freshIDs.isEmpty)
        XCTAssertFalse(read.isComplete, "Saved membership or detail cannot prove the current job collection")
        XCTAssertEqual(Set(URLProtocolFixture.recorded.compactMap { $0.url?.path }), Set([linksPath, estimatePath]))
        XCTAssertTrue(URLProtocolFixture.recorded.allSatisfy { $0.cachePolicy == .reloadIgnoringLocalCacheData })
    }

    func testPartialEstimateReadStaysLocalWhileSharedSnapshotWaitsForCompletion() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let numbers = Array(11...16)
        var routes = ["/v1/jobs/\(id(100))/estimates": URLProtocolFixture.Reply(200, page(numbers.map { link($0) }))]
        for number in numbers {
            routes["/v1/estimates/\(id(number))"] = .init(200, estimate(number), gate: number == 16 ? gate : nil)
        }
        let client = APIClient(session: URLProtocolFixture.session(routes: routes), baseURL: "https://app.thorbis.com")
        let documents = JobDocumentCollections()
        var partials: [JobDocumentRead<EstimateRecord>] = []
        let pending = Task { @MainActor in
            await documents.loadEstimates(scope: scope(), api: client, onPartial: { partials.append($0) }, isCurrent: { true })
        }
        for _ in 0..<300 where partials.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let partial = try XCTUnwrap(partials.first)
        XCTAssertFalse(partial.isComplete)
        XCTAssertTrue(partial.isLoadingMore)
        XCTAssertNil(partial.issue)
        XCTAssertLessThan(partial.records.count, numbers.count)
        XCTAssertNil(documents.estimates, "Other job screens must not mistake a healthy partial for a failed collection")
        gate.release()
        let published = await pending.value
        XCTAssertTrue(published)
        XCTAssertEqual(documents.estimates?.records.map(\.id), numbers.map(id))
        XCTAssertTrue(documents.estimates?.isComplete == true)
    }

    func testCancelledPartialEstimateReadCannotPublishSharedCollection() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let numbers = Array(11...16)
        var routes = ["/v1/jobs/\(id(100))/estimates": URLProtocolFixture.Reply(200, page(numbers.map { link($0) }))]
        for number in numbers {
            routes["/v1/estimates/\(id(number))"] = .init(200, estimate(number), gate: number == 16 ? gate : nil)
        }
        let client = APIClient(session: URLProtocolFixture.session(routes: routes), baseURL: "https://app.thorbis.com")
        let documents = JobDocumentCollections()
        var partialCount = 0
        let pending = Task { @MainActor in
            await documents.loadEstimates(scope: scope(), api: client, onPartial: { _ in partialCount += 1 }, isCurrent: { true })
        }
        for _ in 0..<300 where partialCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThan(partialCount, 0)
        pending.cancel(); gate.release()
        let published = await pending.value
        XCTAssertFalse(published)
        XCTAssertNil(documents.estimates)
    }

    func testSupersededPartialCannotReplaceNewerCompleteEstimateList() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let numbers = Array(11...16)
        var routes = ["/v1/jobs/\(id(100))/estimates": URLProtocolFixture.Reply(200, page(numbers.map { link($0) }))]
        for number in numbers {
            routes["/v1/estimates/\(id(number))"] = .init(200, estimate(number), gate: number == 16 ? gate : nil)
        }
        let client = APIClient(session: URLProtocolFixture.session(routes: routes), baseURL: "https://app.thorbis.com")
        let documents = JobDocumentCollections()
        var partialCount = 0
        let older = Task { @MainActor in
            await documents.loadEstimates(scope: scope(), api: client, onPartial: { _ in partialCount += 1 }, isCurrent: { true })
        }
        for _ in 0..<300 where partialCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThan(partialCount, 0)
        URLProtocolFixture.setRoutes(["/v1/jobs/\(id(100))/estimates": .init(200, page([]))])
        let newer = await documents.loadEstimates(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(newer)
        gate.release()
        let obsolete = await older.value
        XCTAssertFalse(obsolete)
        XCTAssertTrue(documents.estimates?.isComplete == true)
        XCTAssertEqual(documents.estimates?.records.count, 0)
    }

    func testOneFailedEstimateKeepsOtherSuccessesAndSameJobPreviousRow() async throws {
        let membership = "/v1/jobs/\(id(100))/estimates"
        let path10 = "/v1/estimates/\(id(10))", path11 = "/v1/estimates/\(id(11))", path12 = "/v1/estimates/\(id(12))"
        let first = APIClient(session: URLProtocolFixture.session(routes: [membership: .init(200, page([link(11), link(12)])),
            path10: .init(200, estimate(10)), path11: .init(200, estimate(11)), path12: .init(200, estimate(12))]), baseURL: "https://app.thorbis.com")
        let previous = await JobDocumentsLoader.estimates(scope: scope(origin: 10), api: first, retaining: nil, isCurrent: { true })
        URLProtocolFixture.setRoutes([membership: .init(200, page([link(11), link(12)])),
                                      path10: .init(200, estimate(10)), path11: .init(503, problem(503)), path12: .init(200, estimate(12))])
        let result = await JobDocumentsLoader.estimates(scope: scope(origin: 10), api: first, retaining: previous, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(Set(read.records.map(\.id)), Set([id(10), id(11), id(12)]))
        XCTAssertEqual(read.freshIDs, Set([id(10), id(12)]))
        XCTAssertFalse(read.isComplete)
    }

    func testInitiallyUnavailableLinkedEstimateKeepsItsOwnVisibleReference() async throws {
        let client = APIClient(session: URLProtocolFixture.session(routes: [
            "/v1/jobs/\(id(100))/estimates": .init(200, page([link(11), link(12, job: 101)])),
            "/v1/estimates/\(id(10))": .init(200, estimate(10)),
            "/v1/estimates/\(id(11))": .init(503, problem(503))
        ]), baseURL: "https://app.thorbis.com")
        let result = await JobDocumentsLoader.estimates(scope: scope(origin: 10), api: client, retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(read.records.map(\.id), [id(10)])
        XCTAssertEqual(read.unavailableIDs, [id(11)])
        XCTAssertFalse(read.isComplete)
    }

    func testEstimateDetailMustMatchTheRequestedIdentityAndCustomer() async throws {
        for body in [estimate(99), estimate(10, customer: 3), estimate(10, organization: 4)] {
            let client = api([.init(200, page([])), .init(200, body)])
            let result = await JobDocumentsLoader.estimates(scope: scope(origin: 10), api: client, retaining: nil, isCurrent: { true })
            let read = try XCTUnwrap(result)
            XCTAssertTrue(read.records.isEmpty)
            XCTAssertTrue(read.freshIDs.isEmpty)
            XCTAssertFalse(read.isComplete)
        }
    }

    func testAnotherJobsRetainedEstimatesCannotBecomeFallbackForSameCustomer() async throws {
        let first = api([.init(200, page([link(11, job: 101)])), .init(200, estimate(11))])
        let previous = await JobDocumentsLoader.estimates(scope: scope(job: 101), api: first, retaining: nil, isCurrent: { true })
        let second = api([.init(503, problem(503))])
        let result = await JobDocumentsLoader.estimates(scope: scope(), api: second, retaining: previous, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertTrue(read.records.isEmpty)
        XCTAssertFalse(read.isComplete)
    }

    func testInvoiceEndpointRejectsForeignJobTenantCustomerAndMissingJob() async throws {
        let client = api([.init(200, page([invoice(50), invoice(51, job: 101), invoice(52, job: nil),
                                         invoice(53, organization: 9), invoice(54, customer: 9)]))])
        let result = await JobDocumentsLoader.invoices(scope: scope(), api: client, knownIDs: [], retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(read.records.map(\.id), [id(50)])
        XCTAssertEqual(read.freshIDs, Set([id(50)]))
        XCTAssertFalse(read.isComplete)
    }

    func testAuthoritativeEmptyInvoiceReadNeverResurrectsCachedIDs() async throws {
        let client = api([.init(200, page([]))])
        let result = await JobDocumentsLoader.invoices(scope: scope(), api: client, knownIDs: [id(50)], retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertTrue(read.records.isEmpty)
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
    }

    func testLegacyCompatibilityUnionsOnlyVerifiedKnownJobInvoicesAndReportsIncomplete() async throws {
        let client = api([.init(404, problem(404)), .init(200, page([invoice(50), invoice(51, job: 101)])),
                          .init(200, invoice(52))])
        let result = await JobDocumentsLoader.invoices(scope: scope(), api: client, knownIDs: [id(52), id(51)], retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(Set(read.records.map(\.id)), Set([id(50), id(52)]))
        XCTAssertFalse(read.isComplete)
        XCTAssertNotNil(read.issue)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 3)
    }

    func testLegacyFailureRetainsPreviouslyVerifiedInvoiceAsStale() async throws {
        let first = api([.init(200, page([invoice(50), invoice(52)]))])
        let previous = await JobDocumentsLoader.invoices(scope: scope(), api: first, knownIDs: [], retaining: nil, isCurrent: { true })
        let second = api([.init(404, problem(404)), .init(200, page([invoice(50)])), .init(503, problem(503))])
        let result = await JobDocumentsLoader.invoices(scope: scope(), api: second, knownIDs: [id(52)], retaining: previous, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(Set(read.records.map(\.id)), Set([id(50), id(52)]))
        XCTAssertEqual(read.freshIDs, [id(50)])
        XCTAssertFalse(read.isComplete)
        XCTAssertNil(read.preferredInvoice(id: id(52)).flatMap { $0.id == id(52) ? $0 : nil })
    }

    func testLegacyDeniedOrContradictoryDetailsNeverRetainOldContents() async throws {
        let deniedOrForeign: [URLProtocolFixture.Reply] = [.init(403, problem(403)), .init(404, problem(404)),
            .init(200, invoice(52, job: 101)), .init(200, invoice(99)), .init(200, invoice(52, customer: 9))]
        for last in deniedOrForeign {
            let first = api([.init(200, page([invoice(50), invoice(52)]))])
            let previous = await JobDocumentsLoader.invoices(scope: scope(), api: first, knownIDs: [], retaining: nil, isCurrent: { true })
            let second = api([.init(405, problem(405)), .init(200, page([invoice(50)])), last])
            let result = await JobDocumentsLoader.invoices(scope: scope(), api: second, knownIDs: [id(52)], retaining: previous, isCurrent: { true })
            XCTAssertEqual(result?.records.map(\.id), [id(50)])
        }
    }

    func testFailedLinksCannotResurrectDeniedOrInvalidOriginEstimate() async throws {
        let rejected: [URLProtocolFixture.Reply] = [.init(401, problem(401)), .init(403, problem(403)),
            .init(404, problem(404)), .init(410, problem(410)), .init(200, estimate(10, customer: 9)), .init(200, estimate(99))]
        for last in rejected {
            let first = api([.init(200, page([])), .init(200, estimate(10))])
            let previous = await JobDocumentsLoader.estimates(scope: scope(origin: 10), api: first, retaining: nil, isCurrent: { true })
            let second = api([.init(503, problem(503)), last])
            let result = await JobDocumentsLoader.estimates(scope: scope(origin: 10), api: second, retaining: previous, isCurrent: { true })
            XCTAssertTrue(try XCTUnwrap(result).records.isEmpty)
            XCTAssertTrue(result?.freshIDs.isEmpty == true)
            XCTAssertFalse(result?.isComplete == true)
        }
    }

    func testAllInvoicePagesAreIncludedAndPaidDepositDoesNotHideUnpaidInvoice() async throws {
        let client = api([.init(200, page([invoice(52, status: "paid", paid: 10000)], cursor: "page-two")),
                          .init(200, page([invoice(50), invoice(53, status: "draft")]))])
        let result = await JobDocumentsLoader.invoices(scope: scope(), api: client, knownIDs: [], retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertEqual(read.records.count, 3)
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(read.preferredInvoice(id: nil)?.id, id(50))
        XCTAssertEqual(read.preferredInvoice(id: id(52))?.id, id(50))
        XCTAssertEqual(read.preferredInvoice(id: id(53))?.id, id(53))
    }

    func testDiscountedOwedInvoiceRemainsPreferredOverNewerPaidDeposit() async throws {
        var discounted = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(invoice(50).utf8)) as? [String: Any])
        var lines = try XCTUnwrap(discounted["lines"] as? [[String: Any]])
        lines.append(["id": id(901), "description": "Customer discount", "quantity": 1,
                      "unitPrice": ["amount": -1500, "currency": "USD"]])
        discounted["lines"] = lines
        let discountedBody = try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: discounted), encoding: .utf8))
        let deposit = invoice(52, status: "paid", paid: 10000)
            .replacingOccurrences(of: "2026-10-01", with: "2026-10-02")
        let client = api([.init(200, page([deposit, discountedBody]))])
        let result = await JobDocumentsLoader.invoices(scope: scope(), api: client, knownIDs: [], retaining: nil, isCurrent: { true })
        let read = try XCTUnwrap(result)
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(read.preferredInvoice(id: nil)?.id, id(50))
        XCTAssertEqual(read.preferredInvoice(id: id(52))?.id, id(50))
    }

    func testWorkspaceChangeDuringCachedFallbackCannotPublish() async throws {
        let gate = URLProtocolFixture.Gate()
        let client = api([.init(405, problem(405)), .init(200, page([])), .init(200, invoice(50), gate: gate)])
        var current = true
        let load = Task {
            let result = await JobDocumentsLoader.invoices(scope: scope(), api: client, knownIDs: [id(50)], retaining: nil, isCurrent: { current })
            return result != nil
        }
        let deadline = Date().addingTimeInterval(3)
        while URLProtocolFixture.recorded.count < 3 && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 3)
        current = false
        gate.release()
        let published = await load.value
        XCTAssertFalse(published)
        XCTAssertTrue(URLProtocolFixture.recorded.allSatisfy { $0.method == "GET" })
    }

    func testPreviewExercisesTheCanonicalJobInvoiceEndpoint() async throws {
        let client = APIClient(session: PaperPreview.transport(), baseURL: "https://app.thorbis.com")
        let invoices = try await client.fieldJobInvoices(PaperPreview.jobID)
        XCTAssertEqual(invoices.count, 1)
        XCTAssertTrue(invoices.allSatisfy { $0.jobId == PaperPreview.jobID })
    }

    func testOlderInvoiceReadCannotReplaceNewerEmptySnapshotOrMemory() async throws {
        let scope = scope()
        let oldMemory = JobInvoiceMemory.ids(scope.jobID)
        defer { JobInvoiceMemory.replace(oldMemory, jobID: scope.jobID) }
        JobInvoiceMemory.replace([], jobID: scope.jobID)
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let client = api([.init(200, page([invoice(50)]), gate: gate), .init(200, page([]))])
        let documents = JobDocumentCollections()
        let older = Task { await documents.loadInvoices(scope: scope, api: client, isCurrent: { true }) }
        for _ in 0..<300 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        let newer = await documents.loadInvoices(scope: scope, api: client, isCurrent: { true })
        XCTAssertTrue(newer)
        gate.release()
        let obsolete = await older.value
        XCTAssertFalse(obsolete)
        XCTAssertEqual(documents.invoices?.records.map(\.id), [])
        XCTAssertEqual(JobInvoiceMemory.ids(scope.jobID), [])
    }

    func testInvoiceReadCannotPublishAfterItsAuthorityRetires() async throws {
        let scope = scope()
        let oldMemory = JobInvoiceMemory.ids(scope.jobID)
        defer { JobInvoiceMemory.replace(oldMemory, jobID: scope.jobID) }
        JobInvoiceMemory.replace([], jobID: scope.jobID)
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let client = api([.init(200, page([invoice(50)]), gate: gate)])
        let documents = JobDocumentCollections()
        var current = true
        let load = Task { await documents.loadInvoices(scope: scope, api: client, isCurrent: { current }) }
        for _ in 0..<300 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        current = false
        gate.release()
        let published = await load.value
        XCTAssertFalse(published)
        XCTAssertNil(documents.invoices)
        XCTAssertEqual(JobInvoiceMemory.ids(scope.jobID), [])
    }

    func testOlderInvoiceReadCannotReplaceANewerRead() async throws {
        let scope = scope()
        let oldMemory = JobInvoiceMemory.ids(scope.jobID)
        defer { JobInvoiceMemory.replace(oldMemory, jobID: scope.jobID) }
        JobInvoiceMemory.replace([], jobID: scope.jobID)
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let client = api([.init(200, page([invoice(50)]), gate: gate), .init(200, page([invoice(51)]))])
        let documents = JobDocumentCollections()
        let older = Task { await documents.loadInvoices(scope: scope, api: client, isCurrent: { true }) }
        for _ in 0..<300 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        let newer = await documents.loadInvoices(scope: scope, api: client, isCurrent: { true })
        XCTAssertTrue(newer)
        XCTAssertEqual(documents.invoices?.records.map(\.id), [id(51)])
        gate.release()
        let obsolete = await older.value
        XCTAssertFalse(obsolete)
        XCTAssertEqual(documents.invoices?.records.map(\.id), [id(51)])
        XCTAssertEqual(JobInvoiceMemory.ids(scope.jobID), [id(51)])
    }

    func testLaterCompleteInvoiceReadReplacesTheEarlierListAndMemory() async throws {
        let scope = scope()
        let oldMemory = JobInvoiceMemory.ids(scope.jobID)
        defer { JobInvoiceMemory.replace(oldMemory, jobID: scope.jobID) }
        JobInvoiceMemory.replace([], jobID: scope.jobID)
        let client = api([.init(200, page([invoice(50), invoice(52)])), .init(200, page([invoice(50)])),
                          .init(200, page([invoice(53), invoice(54)]))])
        let documents = JobDocumentCollections()
        await documents.loadInvoices(scope: scope, api: client, isCurrent: { true })
        await documents.loadInvoices(scope: scope, api: client, isCurrent: { true })
        XCTAssertEqual(documents.invoices?.records.map(\.id), [id(50)])
        XCTAssertEqual(documents.invoices?.isComplete, true)
        XCTAssertEqual(documents.invoices?.freshIDs, [id(50)])
        XCTAssertEqual(JobInvoiceMemory.ids(scope.jobID), [id(50)])
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
        await documents.loadInvoices(scope: scope, api: client, isCurrent: { true })
        XCTAssertEqual(documents.invoices?.records.map(\.id), [id(54), id(53)])
        XCTAssertEqual(JobInvoiceMemory.ids(scope.jobID), [id(53), id(54)])
        XCTAssertEqual(URLProtocolFixture.recorded.count, 3)
    }

    func testMarkingEstimateReadStaleKeepsKnownRowsAndUnavailableReferences() async throws {
        let client = APIClient(session: URLProtocolFixture.session(routes: [
            "/v1/jobs/\(id(100))/estimates": .init(200, page([link(11), link(12)])),
            "/v1/estimates/\(id(11))": .init(200, estimate(11)),
            "/v1/estimates/\(id(12))": .init(503, problem(503))
        ]), baseURL: "https://app.thorbis.com")
        let documents = JobDocumentCollections()
        let loaded = await documents.loadEstimates(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(loaded)
        documents.markEstimatesStale(scope: scope(job: 101))
        XCTAssertEqual(documents.estimates?.freshIDs, [id(11)], "A different job cannot invalidate this collection")
        documents.markEstimatesStale(scope: scope())
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)])
        XCTAssertEqual(documents.estimates?.unavailableIDs, [id(12)])
        XCTAssertEqual(documents.estimates?.freshIDs, [])
        XCTAssertEqual(documents.estimates?.isComplete, false)
    }

    func testApprovalResultOnlyReplacesTheMatchingLinkedEstimateAndIsNotFresh() async throws {
        let client = APIClient(session: URLProtocolFixture.session(routes: [
            "/v1/jobs/\(id(100))/estimates": .init(200, page([link(11), link(12)])),
            "/v1/estimates/\(id(11))": .init(200, estimate(11)),
            "/v1/estimates/\(id(12))": .init(200, estimate(12))
        ]), baseURL: "https://app.thorbis.com")
        let documents = JobDocumentCollections()
        let loaded = await documents.loadEstimates(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(loaded)
        let updatedText = estimate(11).replacingOccurrences(of: "\"status\":\"sent\"", with: "\"status\":\"approved\"")
        let updated = try JSONDecoder().decode(EstimateRecord.self, from: Data(updatedText.utf8))
        documents.markEstimatesStale(scope: scope(), updated: updated, requestedID: id(12))
        XCTAssertEqual(documents.estimates?.records.first?.status, "sent", "An unrelated result must not replace either linked estimate")
        documents.markEstimatesStale(scope: scope(), updated: updated, requestedID: id(11))
        XCTAssertEqual(documents.estimates?.records.first?.status, "approved")
        XCTAssertEqual(documents.estimates?.freshIDs, [])
        documents.markEstimatesStale(scope: scope(), updated: nil, requestedID: id(11))
        XCTAssertEqual(documents.estimates?.freshIDs, [], "A nil public approval result cannot make old Sent status current")
    }

    func testMarkingStaleInvalidatesAnEarlierInFlightEstimateRead() async throws {
        let gate = URLProtocolFixture.Gate(); defer { gate.release() }
        let client = api([.init(200, page([link(11)])), .init(200, estimate(11)),
                          .init(200, page([link(11)]), gate: gate)])
        let documents = JobDocumentCollections()
        let loaded = await documents.loadEstimates(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(loaded)
        let older = Task { await documents.loadEstimates(scope: scope(), api: client, isCurrent: { true }) }
        for _ in 0..<300 where URLProtocolFixture.recorded.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 3)
        documents.markEstimatesStale(scope: scope())
        gate.release()
        let published = await older.value
        XCTAssertFalse(published)
        XCTAssertEqual(documents.estimates?.records.map(\.id), [id(11)])
        XCTAssertEqual(documents.estimates?.freshIDs, [])
        XCTAssertFalse(documents.estimates?.isComplete ?? true)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 3)
    }

    func testOlderEstimateReadCannotReplaceNewerEmptySnapshot() async throws {
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let client = api([.init(200, page([link(11)]), gate: gate), .init(200, page([]))])
        let documents = JobDocumentCollections()
        let older = Task { await documents.loadEstimates(scope: scope(), api: client, isCurrent: { true }) }
        for _ in 0..<300 where URLProtocolFixture.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        let newer = await documents.loadEstimates(scope: scope(), api: client, isCurrent: { true })
        XCTAssertTrue(newer)
        gate.release()
        let obsolete = await older.value
        XCTAssertFalse(obsolete)
        XCTAssertEqual(documents.estimates?.records.map(\.id), [])
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2, "An obsolete link read must not request old details")
    }

    func testSharedCollectionsRecoverKnownInvoicesOnLegacyRefresh() async throws {
        let scope = scope()
        let oldMemory = JobInvoiceMemory.ids(scope.jobID)
        defer { JobInvoiceMemory.replace(oldMemory, jobID: scope.jobID) }
        JobInvoiceMemory.replace([id(50)], jobID: scope.jobID)
        let client = api([.init(404, problem(404)), .init(200, page([])), .init(200, invoice(50))])
        let documents = JobDocumentCollections()
        let published = await documents.loadInvoices(scope: scope, api: client, isCurrent: { true })
        XCTAssertTrue(published)
        XCTAssertEqual(documents.invoices?.records.map(\.id), [id(50)])
        XCTAssertEqual(documents.invoices?.freshIDs, [id(50)])
        XCTAssertEqual(documents.invoices?.isComplete, false)
    }

    private func api(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    func testEstimateCreationWaitsForReadableDocumentsButKeepsCreateOnlyRoles() {
        XCTAssertFalse(JobEstimateCreation.canOpen(canCreate: true, canView: true, estimatesComplete: false))
        XCTAssertTrue(JobEstimateCreation.canOpen(canCreate: true, canView: true, estimatesComplete: true))
        XCTAssertTrue(JobEstimateCreation.canOpen(canCreate: true, canView: false, estimatesComplete: false))
        XCTAssertFalse(JobEstimateCreation.canOpen(canCreate: false, canView: true, estimatesComplete: true))
    }

    func testFixedEstimateSummarySeparatesStatusAndCurrencyAndExcludesOptions() throws {
        let records = try [pricedEstimate(status: "approved", cents: 1000),
                           pricedEstimate(status: "approved", cents: 2000),
                           pricedEstimate(status: "sent", cents: 4000),
                           pricedEstimate(status: "sent", currency: "EUR", cents: 5000),
                           pricedEstimate(status: "draft", cents: 90000),
                           pricedEstimate(status: "sent", cents: 80000, options: true)]
        let summary = try XCTUnwrap(JobEstimateSummary(records: records, complete: true))
        XCTAssertEqual(summary.amounts, [.init(status: "approved", currency: "USD", cents: 3000),
                                         .init(status: "sent", currency: "EUR", cents: 5000),
                                         .init(status: "sent", currency: "USD", cents: 4000)])
        XCTAssertEqual(summary.optionCount, 1)
    }

    func testFixedEstimateSummaryIncludesDiscountInItsStatusCurrencyTotal() throws {
        let original = try pricedEstimate(status: "sent", cents: 10000)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        var lines = try XCTUnwrap(object["lines"] as? [[String: Any]])
        lines.append(["id": id(901), "description": "Customer discount", "quantity": 1,
                      "unitPrice": ["amount": -1500, "currency": "USD"]])
        object["lines"] = lines
        let discounted = try JSONDecoder().decode(EstimateRecord.self, from: JSONSerialization.data(withJSONObject: object))
        let other = try pricedEstimate(status: "sent", cents: 1000)
        let summary = try XCTUnwrap(JobEstimateSummary(records: [discounted, other], complete: true))
        XCTAssertEqual(summary.amounts, [.init(status: "sent", currency: "USD", cents: 9500)])
        XCTAssertEqual(summary.optionCount, 0)
    }

    func testEstimateSummaryNeverPublishesIncompleteInvalidOrOverflowTotals() throws {
        let good = try pricedEstimate(status: "sent", cents: 1000)
        XCTAssertNil(JobEstimateSummary(records: [good], complete: false))
        for bad in try [pricedEstimate(status: "sent", cents: -1),
                        pricedEstimate(status: "approved", cents: Int.max, quantity: 2),
                        pricedEstimate(status: "sent", cents: 1, quantity: -1)] {
            XCTAssertNil(JobEstimateSummary(records: [good, bad], complete: true))
        }
        let maximum = try pricedEstimate(status: "sent", cents: Int.max)
        XCTAssertNil(JobEstimateSummary(records: [maximum, good], complete: true))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [String: Any])
        var lines = try XCTUnwrap(object["lines"] as? [[String: Any]])
        lines.append(["id": id(999), "description": "Other currency", "quantity": 1,
                      "unitPrice": ["amount": 20, "currency": "EUR"]])
        object["lines"] = lines
        let mixed = try JSONDecoder().decode(EstimateRecord.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(JobEstimateSummary(records: [mixed], complete: true))
    }

    private func pricedEstimate(status: String, currency: String = "USD", cents: Int,
                                quantity: Int = 1, options: Bool = false) throws -> EstimateRecord {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(PaperPreview.estimate)) as? [String: Any])
        object["status"] = status
        if !options { object["options"] = [] }
        object["lines"] = [["id": id(900), "description": "Fixture service", "quantity": quantity,
                            "unitPrice": ["amount": cents, "currency": currency]]]
        return try JSONDecoder().decode(EstimateRecord.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func page(_ rows: [String], cursor: String? = nil) -> String {
        "{\"items\":[\(rows.joined(separator: ","))],\"nextCursor\":\(cursor.map { "\"\($0)\"" } ?? "null")}"
    }
    private func link(_ estimate: Int, job: Int = 100) -> String {
        "{\"id\":\"\(id(1000+estimate))\",\"jobId\":\"\(id(job))\",\"estimateId\":\"\(id(estimate))\"}"
    }
    private func estimate(_ value: Int, organization: Int = 1, customer: Int = 2) -> String {
        "{\"id\":\"\(id(value))\",\"organizationId\":\"\(id(organization))\",\"customerId\":\"\(id(customer))\",\"createdByUserId\":\"\(id(3))\",\"status\":\"sent\",\"currentRevisionNumber\":1,\"title\":\"Estimate \(value)\",\"lines\":[],\"createdAt\":\"2026-10-01T12:00:00Z\",\"updatedAt\":\"2026-10-01T12:00:00Z\"}"
    }
    private func invoice(_ value: Int, job: Int? = 100, organization: Int = 1, customer: Int = 2,
                         status: String = "issued", paid: Int = 0) -> String {
        "{\"id\":\"\(id(value))\",\"organizationId\":\"\(id(organization))\",\"customerId\":\"\(id(customer))\",\"jobId\":\(job.map { "\"\(id($0))\"" } ?? "null"),\"createdByUserId\":\"\(id(3))\",\"origin\":\"job_completion\",\"sourceOperationKey\":\"test:\(value)\",\"status\":\"\(status)\",\"lines\":[{\"id\":\"\(id(900))\",\"description\":\"Plumbing service\",\"quantity\":1,\"unitPrice\":{\"amount\":10000,\"currency\":\"USD\"}}],\"linesRevision\":1,\"amountPaid\":\(paid),\"currency\":\"USD\",\"createdAt\":\"2026-10-01T12:00:00Z\",\"updatedAt\":\"2026-10-01T12:00:00Z\"}"
    }
    private func problem(_ status: Int) -> String { "{\"title\":\"Read unavailable\",\"status\":\(status)}" }
}
