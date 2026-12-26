import XCTest
@testable import Thorbis

final class JobLocationPolicyTests: XCTestCase {
    private func location(_ id: String, customer: String = "customer", org: String = "org", kind: String = "service") -> ServiceLocationRecord {
        ServiceLocationRecord(id: id, organizationId: org, customerId: customer, label: id, kind: kind,
                              address: "\(id) Main Street", notes: nil, coordinates: nil, gateCode: nil,
                              alarmCode: nil, dogOnSite: nil, parking: nil, createdAt: "", updatedAt: "")
    }

    func testOnlyCurrentCustomerLocationsAreChoicesAndNoneIsImplicitlySelected() {
        let places = [location("one"), location("two"), location("other", customer: "another"), location("foreign", org: "foreign")]
        let choices = JobLocationPolicy.accountLocations(places, customerID: "customer", organizationID: "org")
        XCTAssertEqual(choices.map(\.id), ["one", "two"])
        XCTAssertNil(JobLocationPolicy.directions(for: nil, in: choices))
        XCTAssertNotNil(JobLocationPolicy.directions(for: "two", in: choices))
        XCTAssertNil(JobLocationPolicy.directions(for: "foreign", in: choices))
    }

    func testAMissingJobSiteCannotSilentlySendSomeoneToAnotherAddress() {
        let other = location("A")
        let billing = location("Billing", kind: "billing")
        let oldAccount = JobFallbackAddress(address: "An old address", coordinates: nil)
        XCTAssertEqual(JobLocationPolicy.destination(for: "B", in: [other]), .choose([other], missingSite: true))
        XCTAssertEqual(JobLocationPolicy.destination(for: "B", in: [other, billing], fallback: oldAccount),
                       .choose([other], missingSite: true))
        XCTAssertEqual(JobLocationPolicy.destination(for: "B", in: [billing]), .unavailable)
        XCTAssertEqual(JobLocationPolicy.destination(for: "B", in: [], fallback: oldAccount), .unavailable)
        let chooser = JobLocationPolicy.destination(for: "B", in: [other])
        XCTAssertNotNil(chooser.chosen(other))
        XCTAssertNil(chooser.chosen(billing))
        XCTAssertNil(chooser.chosen(location("A", customer: "someone-else")))
        XCTAssertNil(JobLocationPolicy.destination(for: "B", in: [location("B")]).chosen(other))
    }

    func testTheNamedServiceSiteWinsEvenIfAnotherAddressWasCachedFirst() throws {
        let site = location("B")
        let url = try XCTUnwrap(JobLocationPolicy.directions(for: site.id, in: [site]))
        XCTAssertEqual(JobLocationPolicy.destination(for: site.id, in: [site]), .direct(url, fromAccount: false))
        XCTAssertEqual(JobLocationPolicy.destination(for: site.id, in: [location("A"), site]), .direct(url, fromAccount: false))
        XCTAssertEqual(JobLocationPolicy.destination(for: site.id, in: [location("B", kind: "billing")]), .unavailable)
    }

    func testAnUnsitedJobRetainsTheAccountCaveatOrAChoiceOfServiceAddresses() throws {
        let first = location("A"), second = location("B"), billing = location("C", kind: "billing")
        let account = JobFallbackAddress(address: "A Main Street", coordinates: nil)
        let url = try XCTUnwrap(account.directions)
        XCTAssertEqual(JobLocationPolicy.destination(for: nil, in: [first], fallback: account), .direct(url, fromAccount: true))
        XCTAssertEqual(JobLocationPolicy.destination(for: nil, in: [first]), .direct(url, fromAccount: false))
        XCTAssertEqual(JobLocationPolicy.destination(for: nil, in: [first, second, billing]), .choose([first, second], missingSite: false))
        XCTAssertEqual(JobLocationPolicy.destination(for: nil, in: [billing]), .unavailable)
        XCTAssertEqual(JobLocationPolicy.destination(for: nil, in: []), .unavailable)
    }

    func testMapAndAssignmentNeverGuessAnotherSite() {
        let a = location("A"), b = location("B"), billing = location("C", kind: "billing")
        XCTAssertNil(JobLocationPolicy.serviceSite(for: "B", in: [a]))
        XCTAssertEqual(JobLocationPolicy.serviceSite(for: "B", in: [a, b]), b)
        XCTAssertNil(JobLocationPolicy.serviceSite(for: "C", in: [billing]))
        XCTAssertNil(JobLocationPolicy.serviceSite(for: nil, in: [billing]))
        XCTAssertNil(JobLocationPolicy.serviceSite(for: nil, in: [a, b]))
        XCTAssertEqual(JobLocationPolicy.serviceSite(for: nil, in: [billing, a]), a)
    }

    func testAccountDataExpiresWhenGenerationOrIdentityChanges() {
        let generation = UUID()
        let authority = UUID()
        let original = JobLocationPolicy.context(generation: generation, authorityRevision: authority, policyVersion: 4, canView: true, organizationID: "org", customerID: "customer")
        XCTAssertEqual(original, JobLocationPolicy.context(generation: generation, authorityRevision: authority, policyVersion: 4, canView: true, organizationID: "org", customerID: "customer"))
        XCTAssertNotEqual(original, JobLocationPolicy.context(generation: UUID(), authorityRevision: authority, policyVersion: 4, canView: true, organizationID: "org", customerID: "customer"))
        XCTAssertNotEqual(original, JobLocationPolicy.context(generation: generation, authorityRevision: authority, policyVersion: 5, canView: true, organizationID: "org", customerID: "customer"))
        // A pre-revocation request remains stale even if the policy/version is later re-granted.
        XCTAssertNotEqual(original, JobLocationPolicy.context(generation: generation, authorityRevision: UUID(), policyVersion: 4, canView: true, organizationID: "org", customerID: "customer"))
        XCTAssertNotEqual(original, JobLocationPolicy.context(generation: generation, authorityRevision: authority, policyVersion: 4, canView: false, organizationID: "org", customerID: "customer"))
        XCTAssertNotEqual(original, JobLocationPolicy.context(generation: generation, authorityRevision: authority, policyVersion: 4, canView: true, organizationID: "other", customerID: "customer"))
        XCTAssertNotEqual(original, JobLocationPolicy.context(generation: generation, authorityRevision: authority, policyVersion: 4, canView: true, organizationID: "org", customerID: "other"))
    }

    func testLiveActivityReplacesGuessedAddressButKeepsMatchingAttributes() {
        XCTAssertTrue(JobLiveActivity.addressNeedsReplacement(existing: "1 Main Street", desired: nil))
        XCTAssertFalse(JobLiveActivity.addressNeedsReplacement(existing: nil, desired: nil))
        XCTAssertFalse(JobLiveActivity.addressNeedsReplacement(existing: "1 Main Street", desired: "1 Main Street"))
        XCTAssertTrue(JobLiveActivity.addressNeedsReplacement(existing: "1 Main Street", desired: "2 Main Street"))
    }
}
