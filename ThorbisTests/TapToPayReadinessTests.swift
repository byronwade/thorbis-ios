import XCTest
@testable import Thorbis

@MainActor
final class TapToPayReadinessTests: XCTestCase {
    func testTechnicianConnectionDoesNotPresentMerchantTerms() throws {
        let config = try TerminalSetup.shared.connectionConfiguration(locationID: "tml_test_location")
        XCTAssertFalse(config.isTOSAcceptancePermitted)
    }

    func testUnqualifiedBuildOverridesAnOtherwiseEligibleWorkspaceAndPhone() {
        XCTAssertFalse(TapToPayReadiness.allows(
            buildEnabled: false, deviceSupported: true, featureEnabled: true, canCollect: true
        ))
    }

    func testQualifiedBuildStillNeedsTheDeviceFeatureAndPermission() {
        XCTAssertTrue(TapToPayReadiness.allows(
            buildEnabled: true, deviceSupported: true, featureEnabled: true, canCollect: true
        ))
        XCTAssertFalse(TapToPayReadiness.allows(
            buildEnabled: true, deviceSupported: false, featureEnabled: true, canCollect: true
        ))
        XCTAssertFalse(TapToPayReadiness.allows(
            buildEnabled: true, deviceSupported: true, featureEnabled: false, canCollect: true
        ))
        XCTAssertFalse(TapToPayReadiness.allows(
            buildEnabled: true, deviceSupported: true, featureEnabled: true, canCollect: false
        ))
    }

    func testUnqualifiedBuildDoesNotInitializeAReaderProbe() {
        var probed = false
        func probe() -> Bool { probed = true; return true }
        XCTAssertFalse(TapToPayReadiness.allows(
            buildEnabled: false, deviceSupported: probe(), featureEnabled: true, canCollect: true
        ))
        XCTAssertFalse(probed)
    }

    func testUnansweredConfirmationKeepsAStatusOnlyReceiptAcrossRelaunch() async throws {
        let key = "tap-interrupt.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let receipt = CardPresentIntent(attemptId: UUID().uuidString, clientSecret: "fixture",
                                        paymentIntentId: "payment", locationId: "store",
                                        amount: .init(amount: 34_000, currency: "USD"), expiresAt: "expiry")
        for error in [CancellationError() as Error, URLError(.timedOut)] {
            let bill = UUID().uuidString
            let terminal = TapToPayController(invoiceID: bill, organizationID: "company", defaults: defaults)
            await terminal.confirmAndRecord(receipt, confirm: {
                XCTAssertTrue(TapToPayController(invoiceID: bill, organizationID: "company", defaults: defaults).blocksOtherMethods)
                throw error
            }) { _ in XCTFail("Ambiguous confirmation is not settlement"); return true }
            XCTAssertTrue(terminal.blocksOtherMethods)
            XCTAssertNil(terminal.verifiedAmount)
            let restored = TapToPayController(invoiceID: bill, organizationID: "company", defaults: defaults)
            XCTAssertTrue(restored.isRecordingPending)
            await restored.checkStatus { candidate in
                XCTAssertTrue(candidate.clientSecret.isEmpty)
                return candidate.attemptId == receipt.attemptId
            }
            XCTAssertEqual(restored.verifiedAmount, receipt.amount)
        }
    }

    func testConfirmedCardStaysExclusiveOnCancellationAndRestoresOnlyItsReceipt() async throws {
        let key = "tap-test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let receipt = CardPresentIntent(attemptId: UUID().uuidString, clientSecret: "fixture",
                                        paymentIntentId: "payment", locationId: "store",
                                        amount: .init(amount: 34_000, currency: "USD"), expiresAt: "expiry")
        let terminal = TapToPayController(invoiceID: "bill", organizationID: "company", defaults: defaults)
        let settle = Task { @MainActor in
            await terminal.confirmAndRecord(receipt, confirm: {}) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return false
            }
        }
        await settle.value
        terminal.reset()
        XCTAssertTrue(terminal.blocksOtherMethods)
        XCTAssertTrue(terminal.isRecordingPending)
        XCTAssertNil(terminal.verifiedAmount)
        let foreign = TapToPayController(invoiceID: "bill", organizationID: "other", defaults: defaults)
        XCTAssertFalse(foreign.blocksOtherMethods)
        let reopened = TapToPayController(invoiceID: "bill", organizationID: "company", defaults: defaults)
        XCTAssertTrue(reopened.blocksOtherMethods)
        let api = APIClient(session: URLProtocolFixture.session([]), baseURL: "https://app.thorbis.com")
        await reopened.charge(api: api) { prior in
            XCTAssertTrue(prior.clientSecret.isEmpty)
            XCTAssertEqual(prior.attemptId, receipt.attemptId)
            return false
        }
        XCTAssertTrue(reopened.isRecordingPending)
        await reopened.checkStatus { $0.attemptId == receipt.attemptId }
        XCTAssertEqual(reopened.verifiedAmount, receipt.amount)
        XCTAssertTrue(reopened.blocksOtherMethods)
        await reopened.charge(api: api) { _ in XCTFail("A paid intent must not run again"); return false }
        XCTAssertEqual(reopened.phase, .paid)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
        XCTAssertFalse(TapToPayController(invoiceID: "bill", organizationID: "company", defaults: defaults).isRecordingPending)
    }

    func testUnavailableBuildNeverCreatesACardPresentIntent() async {
        let api = APIClient(session: URLProtocolFixture.session([]), baseURL: "https://app.thorbis.com")
        let controller = TapToPayController(invoiceID: "00000000-0000-4000-8000-00000000000a")
        var refreshed = false

        await controller.charge(api: api) { _ in
            refreshed = true
            return false
        }

        XCTAssertEqual(controller.phase, .unavailable)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
        XCTAssertFalse(refreshed)
    }
}
