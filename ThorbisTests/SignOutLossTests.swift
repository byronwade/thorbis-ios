import XCTest
@testable import Thorbis

/// The words every way out shows when signing out would delete work this phone hasn't sent, and nil
/// when there is nothing to lose (the invitation screen then signs out without asking).
@MainActor
final class SignOutLossTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let job = "11111111-1111-4111-8111-111111111111"
    private var root: URL!
    /// Checklists and settings changes wait here, so another test's leftovers are never counted.
    private var saved: UserDefaults!

    override func setUp() async throws {
        saved = UserDefaults(suiteName: "sign-out-loss-saved.\(UUID().uuidString)")!
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sign-out-loss-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    private func stores() -> (media: PendingMediaStore, outbox: FieldOutbox) {
        let media = PendingMediaStore(directory: root)
        media.bind(PendingMediaScope(actorID: actor, organizationID: org, origin: "https://app.thorbis.com"))
        let outbox = FieldOutbox(directory: root, defaults: UserDefaults(suiteName: "sign-out-loss.\(UUID().uuidString)")!)
        outbox.bind(actorID: actor, organizationID: org)
        return (media, outbox)
    }

    private func savePhoto(in media: PendingMediaStore) throws {
        let photo = PendingMedia(id: UUID().uuidString, jobID: job, filename: "before.jpg", tags: [],
                                 capturedAt: Date(timeIntervalSince1970: 1_700_000_000), kind: "photo", mime: "image/jpeg")
        try media.save(photo, data: Data("jpeg".utf8), context: try XCTUnwrap(media.captureContext))
    }

    func testNothingUnsentHasNothingToWarnAbout() {
        let (media, outbox) = stores()
        XCTAssertNil(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
        XCTAssertFalse(SignOutLoss.isNamed(in: outbox.signOutWarning), "Saved copies come back; they are not lost work")
    }

    func testAnUnsentChangeIsCounted() throws {
        let (media, outbox) = stores()
        outbox.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 4)
        let warning = try XCTUnwrap(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
        XCTAssertTrue(warning.hasPrefix("1 change"), warning)
        XCTAssertEqual(warning, media.signOutWarning(outboxWarning: outbox.signOutWarning), "The same words Settings shows")
    }

    func testAnUnsentPhotoAloneIsEnough() throws {
        let (media, outbox) = stores()
        try savePhoto(in: media)
        let warning = try XCTUnwrap(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
        XCTAssertTrue(warning.contains("1 saved photo"), warning)
    }

    private func saveDraft(jobID: String, answers: [String: ChecklistDraftAnswer] = ["filter": ChecklistDraftAnswer(done: true)]) {
        let template = ChecklistTemplateCopy(title: "HVAC service", items: [ServerChecklistItem(id: "filter", label: "Change the filter")])
        ChecklistDraftStore.save([ChecklistDraft(runID: UUID().uuidString, templateID: "t", templateRevision: 1,
                                                 template: template, started: false, unsent: answers)],
                                 owner: "\(org)|\(actor)", jobID: jobID, defaults: saved)
    }

    /// A checklist says "Saved on this phone. It will send when you're back online."
    func testAnUnsentChecklistAloneIsEnough() throws {
        let (media, outbox) = stores()
        saveDraft(jobID: job)
        XCTAssertEqual(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved),
                       "The checklist on 1 job hasn't been sent. Signing out deletes it.")
        ChecklistDraftStore.clearAll(defaults: saved)
        XCTAssertNil(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
    }

    /// The checklists kept only on this phone until they are posted as a note. One with nothing
    /// filled in is no loss, and a job counts once however its checklist is kept.
    func testAChecklistKeptOnThisPhoneIsCountedOncePerJob() throws {
        let (media, outbox) = stores()
        func slot(_ jobID: String) -> String { "\(org)|\(actor)|\(jobID)" }
        let filled = try JSONEncoder().encode(ChecklistRun(templateID: "hvac", done: ["filter"]))
        let empty = try JSONEncoder().encode(ChecklistRun(templateID: "hvac", readings: ["pressure": " "]))
        saved.set([slot(job): filled, slot("second"): filled, slot("third"): empty], forKey: "thorbis.jobChecklists.v1")
        saveDraft(jobID: job)
        outbox.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 4)
        let warning = try XCTUnwrap(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
        XCTAssertTrue(warning.hasPrefix("1 change"), warning)
        XCTAssertTrue(warning.hasSuffix("The checklists on 2 jobs haven't been sent. Signing out deletes them."), warning)
    }

    func testAnUnsentSettingsChangeAloneIsEnough() throws {
        let (media, outbox) = stores()
        let facts = PendingOrganizationFacts(defaults: saved)
        facts.put(.init(key: "review_requests", value: "off"), actorID: actor, organizationID: org)
        XCTAssertEqual(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved),
                       "1 change to your company settings hasn't been sent. Signing out deletes it.")
        facts.clearAll()
        XCTAssertNil(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
    }

    /// The company list with no company open, and an invitation for another address.
    func testUnsentWorkIsStillCountedWithNoCompanyOpen() throws {
        let (media, outbox) = stores()
        outbox.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 4)
        try savePhoto(in: media)
        media.bind(nil)
        outbox.bind(actorID: nil, organizationID: nil)
        let warning = try XCTUnwrap(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
        XCTAssertTrue(warning.hasPrefix("1 change"), warning)
        XCTAssertTrue(warning.contains("1 saved photo"), warning)
    }

    func testAfterSigningOutNothingIsLeftToWarnAbout() throws {
        let (media, outbox) = stores()
        outbox.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 4)
        try savePhoto(in: media)
        outbox.clearAll()
        media.clearAll()
        XCTAssertNil(SignOutLoss.warning(media: media, outbox: outbox, defaults: saved))
    }
}
