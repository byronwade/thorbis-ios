import XCTest
@testable import Thorbis

/// What a sign-out leaves on the phone for the person's next sign-in goes with a deleted account,
/// and nobody else's does.
@MainActor
final class DeletedAccountCleanupTests: XCTestCase {
    private let gone = "00000000-0000-4000-8000-000000000001"
    private let coworker = "00000000-0000-4000-8000-000000000002"
    private let companies = ["00000000-0000-4000-8000-000000000003", "00000000-0000-4000-8000-000000000004"]

    private var watch: AccountDeletionWatch { .init(userID: gone, companyIDs: companies, since: Date(), stage: .taken) }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func defaults() -> UserDefaults {
        let name = "thorbis.deleted-account.tests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    private func files(in folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// One of everything a person keeps only on this phone, in one company.
    private func fill(_ person: String, _ company: String, in folder: URL) throws {
        let ink = [[CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)]]
        try SavedSignatureStore(actorID: person, directory: folder)
            .save(strokes: ink, padSize: CGSize(width: 100, height: 50), signerName: "Ramon")
        try LocalWorkspaceRecords(actorID: person, organizationID: company, directory: folder)
            .save(LocalAgreementRecord(kind: .maintenance, name: "Yearly", customer: "Hall", cadence: "Yearly"))
        _ = try TimeClockStore(userID: person, organizationID: company, directory: folder).clockIn()
        _ = try ReceiptsStore(organizationID: company, userID: person, directory: folder)
            .save(ReceiptRecord(merchant: "Ferguson Supply", date: Date(), totalCents: 4_680), image: .replace(Data([1, 2, 3])))
        try TruckStockStore(organizationID: company, userID: person, directory: folder).save(TruckStockItem(name: "Capacitor", quantity: 1))
        try TrainingRecords(actorID: person, organizationID: company, directory: folder).save(TrainingCourse(title: "Backflow"))
    }

    func testThePersonsOwnBooksGoInEveryCompanyAndACoworkersStay() throws {
        let kept = folder()
        try fill(coworker, companies[0], in: kept)
        let coworkers = try files(in: kept)
        XCTAssertGreaterThanOrEqual(coworkers.count, 7, "A signature, five books and the receipt photos")
        for company in companies { try fill(gone, company, in: kept) }
        XCTAssertGreaterThan(try files(in: kept).count, coworkers.count)

        DeletedAccountCleanup.run(watch, directory: kept, defaults: defaults(),
                                  favorites: ScopedRecordFavorites(defaults: defaults()), temporary: nil)
        XCTAssertEqual(try files(in: kept), coworkers)
        XCTAssertFalse(SavedSignatureStore.isOnFile(actorID: gone, directory: kept))
        XCTAssertTrue(SavedSignatureStore.isOnFile(actorID: coworker, directory: kept))
    }

    func testABookThatCannotBeReadGoesToo() throws {
        let kept = folder()
        try fill(gone, companies[0], in: kept)
        let book = try TimeClockStore(userID: gone, organizationID: companies[0], directory: kept).fileURL
        try Data("not json".utf8).write(to: book)
        XCTAssertThrowsError(try TimeClockStore(userID: gone, organizationID: companies[0], directory: kept))
        DeletedAccountCleanup.eraseBooks(of: gone, companyIDs: companies, directory: kept)
        XCTAssertEqual(try files(in: kept), [])
    }

    func testSettingsNamedAfterThePersonGo() {
        let saved = defaults()
        let mine = StartupDestinationScope(actor: gone, workspace: companies[0], origin: "https://app.thorbis.com")
        let theirs = StartupDestinationScope(actor: coworker, workspace: companies[0], origin: "https://app.thorbis.com")
        saved.set("schedule", forKey: mine.key)
        saved.set("schedule", forKey: theirs.key)
        saved.set(["call"], forKey: "thorbis.inbox.seenCalls.\(companies[0]).\(gone)")
        saved.set(["call"], forKey: "thorbis.inbox.seenCalls.\(companies[0]).\(coworker)")
        saved.set(["job"], forKey: ArrivalNudgeDismissals.key)
        saved.set("dark", forKey: "thorbis.appearance")
        DeletedAccountCleanup.eraseChoices(of: gone, defaults: saved)
        XCTAssertNil(saved.object(forKey: mine.key))
        XCTAssertNotNil(saved.object(forKey: theirs.key))
        XCTAssertNil(saved.object(forKey: "thorbis.inbox.seenCalls.\(companies[0]).\(gone)"))
        XCTAssertNotNil(saved.object(forKey: "thorbis.inbox.seenCalls.\(companies[0]).\(coworker)"))
        XCTAssertNil(saved.object(forKey: ArrivalNudgeDismissals.key))
        XCTAssertEqual(saved.string(forKey: "thorbis.appearance"), "dark", "How the phone looks is not the person's data")
    }

    /// The key is stored under this exact name in builds people already have.
    func testTheFirstScreenKeepsItsStoredName() {
        let scope = StartupDestinationScope(actor: "a", workspace: "b", origin: "c")
        XCTAssertEqual(scope.key, "thorbis.startupDestination.v1.YQ==.Yg==.Yw==")
        XCTAssertTrue(scope.key.hasPrefix(StartupDestinationScope.prefix(actor: "a")))
        XCTAssertFalse(scope.key.hasPrefix(StartupDestinationScope.prefix(actor: "")))
    }

    func testFavoritesGoAndACoworkersStay() {
        let saved = defaults()
        let jobID = "00000000-0000-4000-8000-000000000101"
        func scope(_ person: String) -> ScopedRecordFavorites.Scope {
            .init(actorID: person, organizationID: companies[0], origin: "https://app.thorbis.com", sessionGeneration: UUID(),
                  authorityRevision: UUID(), apiGeneration: UUID(), savedCopyRevision: UUID())
        }
        let favorites = ScopedRecordFavorites(defaults: saved)
        for person in [coworker, gone] {
            favorites.bind(scope(person))
            XCTAssertTrue(favorites.set(.job, id: jobID, favorite: true))
        }
        favorites.forget(actorID: gone)
        XCTAssertTrue(favorites.entries.isEmpty, "Not on screen a moment longer")
        for store in [favorites, ScopedRecordFavorites(defaults: saved)] {
            store.bind(scope(gone))
            XCTAssertTrue(store.entries.isEmpty)
            store.bind(scope(coworker))
            XCTAssertEqual(store.entries.map(\.id), [jobID])
        }
        favorites.forget(actorID: coworker)
        XCTAssertNil(saved.data(forKey: ScopedRecordFavorites.storageKey))
    }

    func testOpenedPapersGo() throws {
        let papers = folder()
        try FileManager.default.createDirectory(at: papers.appendingPathComponent("report-exports"), withIntermediateDirectories: true)
        try Data([1]).write(to: papers.appendingPathComponent("invoice.pdf"))
        DeletedAccountCleanup.run(watch, directory: folder(), defaults: defaults(),
                                  favorites: ScopedRecordFavorites(defaults: defaults()), temporary: papers)
        XCTAssertEqual(try files(in: papers), [])
    }

    /// Erased a month after a sign-out, the phone may be in somebody else's hands.
    func testAMonthLaterOnlyThePersonsOwnThingsGo() throws {
        let kept = folder(), papers = folder()
        try fill(gone, companies[0], in: kept)
        try FileManager.default.createDirectory(at: papers, withIntermediateDirectories: true)
        try Data([1]).write(to: papers.appendingPathComponent("invoice.pdf"))
        let long = AccountDeletionWatch(userID: gone, companyIDs: companies, since: Date(timeIntervalSinceNow: -31 * 86_400), stage: .taken)
        DeletedAccountCleanup.run(long, directory: kept, defaults: defaults(),
                                  favorites: ScopedRecordFavorites(defaults: defaults()), temporary: papers)
        XCTAssertEqual(try files(in: kept), [])
        XCTAssertEqual(try files(in: papers), ["invoice.pdf"])
    }
}
