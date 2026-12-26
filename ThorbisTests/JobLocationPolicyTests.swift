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

    func testBillingIsStillOnTheAccountButIsNeverAnEditChoice() {
        let site = location("home")
        let bill = location("office", kind: "billing")
        let account = JobLocationPolicy.accountLocations([site, bill, location("other", customer: "another")],
                                                         customerID: "customer", organizationID: "org")
        XCTAssertEqual(account, [site, bill])
        XCTAssertEqual(EditJob.Addresses(locations: account, lock: nil).locations, [site])
        XCTAssertTrue(EditJob.Addresses(locations: [bill], lock: nil).locations.isEmpty)
        let edit = EditJob.Addresses(locations: account, lock: nil, currentID: bill.id)
        XCTAssertEqual(edit.currentBilling, bill)
        XCTAssertEqual(edit.locations, [site])
        XCTAssertFalse(edit.canChange(to: bill.id))
        XCTAssertTrue(edit.canChange(to: site.id))
        XCTAssertFalse(EditJob.Addresses(locations: account, lock: EditJob.onPaper).canChange(to: site.id))
        XCTAssertFalse(EditJob.Addresses(locations: [location(site.id, kind: "billing")], lock: nil).canChange(to: site.id))
    }

    @MainActor
    func testNewJobNeverBooksBillingOrSubstitutesAnotherSiteForAnInvalidSelection() {
        let site = location("home")
        let bill = location("office", kind: "billing")
        XCTAssertNil(NewJobSheet.chosenLocation(nil, among: [bill], justCreated: false))
        XCTAssertNil(NewJobSheet.chosenLocation(bill.id, among: [site, bill], justCreated: false))
        XCTAssertNil(NewJobSheet.chosenLocation(bill.id, among: [site], justCreated: false))
        XCTAssertEqual(NewJobSheet.chosenLocation(site.id, among: [site, bill], justCreated: false), site.id)
        XCTAssertEqual(NewJobSheet.chosenLocation(nil, among: [site, bill], justCreated: false), site.id)
        XCTAssertNil(NewJobSheet.chosenLocation(nil, among: [site, bill], justCreated: true))
    }

    @MainActor
    func testNewJobChecksTheActualRequestAgainstCurrentServiceAddresses() {
        let request = FieldJobCreate(customerId: "customer", title: "Repair", locationId: "home")
        XCTAssertFalse(NewJobSheet.canBook(request, among: [], organizationID: "org"))
        XCTAssertFalse(NewJobSheet.canBook(request, among: [location("home", kind: "billing")], organizationID: "org"))
        XCTAssertFalse(NewJobSheet.canBook(request, among: [location("home", customer: "other")], organizationID: "org"))
        XCTAssertFalse(NewJobSheet.canBook(request, among: [location("home")], organizationID: "other"))
        XCTAssertTrue(NewJobSheet.canBook(request, among: [location("home")], organizationID: "org"))
        XCTAssertTrue(NewJobSheet.canBook(.init(customerId: "customer", title: "Repair"), among: [], organizationID: "org"))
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
