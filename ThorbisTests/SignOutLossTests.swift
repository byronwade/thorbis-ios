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

    override func setUp() async throws {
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
        XCTAssertNil(SignOutLoss.warning(media: media, outbox: outbox))
        XCTAssertFalse(SignOutLoss.isNamed(in: outbox.signOutWarning), "Saved copies come back; they are not lost work")
    }

    func testAnUnsentChangeIsCounted() throws {
        let (media, outbox) = stores()
        outbox.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 4)
        let warning = try XCTUnwrap(SignOutLoss.warning(media: media, outbox: outbox))
        XCTAssertTrue(warning.hasPrefix("1 change"), warning)
        XCTAssertEqual(warning, media.signOutWarning(outboxWarning: outbox.signOutWarning), "The same words Settings shows")
    }

    func testAnUnsentPhotoAloneIsEnough() throws {
        let (media, outbox) = stores()
        try savePhoto(in: media)
        let warning = try XCTUnwrap(SignOutLoss.warning(media: media, outbox: outbox))
        XCTAssertTrue(warning.contains("1 saved photo"), warning)
    }

    /// The company list with no company open, and an invitation for another address.
    func testUnsentWorkIsStillCountedWithNoCompanyOpen() throws {
        let (media, outbox) = stores()
        outbox.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 4)
        try savePhoto(in: media)
        media.bind(nil)
        outbox.bind(actorID: nil, organizationID: nil)
        let warning = try XCTUnwrap(SignOutLoss.warning(media: media, outbox: outbox))
        XCTAssertTrue(warning.hasPrefix("1 change"), warning)
        XCTAssertTrue(warning.contains("1 saved photo"), warning)
    }

    func testAfterSigningOutNothingIsLeftToWarnAbout() throws {
        let (media, outbox) = stores()
        outbox.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 4)
        try savePhoto(in: media)
        outbox.clearAll()
        media.clearAll()
        XCTAssertNil(SignOutLoss.warning(media: media, outbox: outbox))
    }
}
