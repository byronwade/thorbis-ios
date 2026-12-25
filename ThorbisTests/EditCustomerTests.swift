import XCTest
@testable import Thorbis

final class EditCustomerTests: XCTestCase {
    private func record(name: String = "Danielle Marlowe", email: String? = "danielle@example.com",
                        phone: String? = "(916) 555-0148", address: String? = nil, referral: String? = nil,
                        preferred: String? = nil) -> CustomerRecord {
        CustomerRecord(id: "00000000-0000-4000-8000-000000000001", organizationId: "org", name: name, locationId: nil,
                       email: email, phone: phone, address: address, accountType: "residential", industry: nil,
                       referralSource: referral, website: nil, preferredContact: preferred, billingTerms: nil,
                       creditLimit: nil, taxExempt: nil, taxExemptId: nil, archived: false,
                       archiveCycleAuditId: nil, createdAt: "2022-03-01T00:00:00Z", updatedAt: "2026-10-01T00:00:00Z")
    }

    private func location(_ id: String = "l1", kind: String = "service", address: String = "412 Birchwood Ln",
                          notes: String? = "Gate code 4482#") -> ServiceLocationRecord {
        ServiceLocationRecord(id: id, organizationId: "org", customerId: "cust", label: "Home", kind: kind, address: address,
                              notes: notes, coordinates: FieldCoordinates(latitude: 38.5, longitude: -121.4),
                              gateCode: "4482", alarmCode: nil, dogOnSite: "Bella", parking: nil,
                              createdAt: "2026-10-01T00:00:00Z", updatedAt: "2026-10-01T00:00:00Z")
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
    }

    func testNoEditsSendNothing() throws {
        let draft = EditCustomerDraft(record: record(address: "412 Birchwood Ln"), locations: [location()])
        XCTAssertFalse(draft.hasChanges)
        XCTAssertTrue(draft.customerUpdate.isEmpty)
        XCTAssertTrue(try json(draft.customerUpdate).isEmpty)
        XCTAssertNil(draft.serviceLocationEdit)
        XCTAssertTrue(draft.billingSameAsService)
    }

    func testChangedAndClearedFieldsMapToTheUpdateBody() throws {
        var draft = EditCustomerDraft(record: record(referral: "Google", preferred: "phone"), locations: [])
        draft.name = "  Danielle Ruiz "
        draft.email = ""
        draft.referralSource = "Neighbor referral"
        draft.preferredContact = "sms"
        let body = try json(draft.customerUpdate)
        XCTAssertEqual(body["name"] as? String, "Danielle Ruiz")
        XCTAssertTrue(body["email"] is NSNull)
        XCTAssertEqual(body["referralSource"] as? String, "Neighbor referral")
        XCTAssertEqual(body["preferredContact"] as? String, "sms")
        XCTAssertNil(body["phone"])
        XCTAssertNil(body["address"])
    }

    private func business(limit: Int? = 500_000, exempt: Bool? = nil) -> CustomerRecord {
        CustomerRecord(id: "00000000-0000-4000-8000-000000000001", organizationId: "org", name: "Blue Ridge Diner", locationId: nil,
                       email: nil, phone: nil, address: nil, accountType: "commercial", industry: "Restaurant",
                       referralSource: nil, website: "blueridgediner.com", preferredContact: nil, billingTerms: "net_30",
                       creditLimit: limit, taxExempt: exempt, taxExemptId: nil, archived: false,
                       archiveCycleAuditId: nil, createdAt: "2022-03-01T00:00:00Z", updatedAt: "2026-10-01T00:00:00Z")
    }

    func testABusinessOpensWithNothingToSave() {
        let draft = EditCustomerDraft(record: business(), locations: [])
        XCTAssertTrue(draft.showsBusinessFields)
        XCTAssertEqual(draft.creditLimit, "5000")
        XCTAssertFalse(draft.hasChanges)
        XCTAssertTrue(draft.isValid)
        XCTAssertFalse(EditCustomerDraft(record: record(), locations: []).showsBusinessFields)
    }

    func testTheAccountsBillingAndTaxAreSavedAsTheServerKeepsThem() throws {
        var draft = EditCustomerDraft(record: business(), locations: [])
        draft.accountType = "residential"
        XCTAssertTrue(draft.showsBusinessFields, "What is already stored stays in reach")
        draft.industry = ""
        draft.website = " blueridge.example "
        draft.billingTerms = "net_60"
        draft.creditLimit = "$7,500.50"
        draft.taxExempt = true
        draft.taxExemptId = "EX-4471"
        let body = try json(draft.customerUpdate)
        XCTAssertEqual(body["accountType"] as? String, "residential")
        XCTAssertTrue(body["industry"] is NSNull)
        XCTAssertEqual(body["website"] as? String, "blueridge.example")
        XCTAssertEqual(body["billingTerms"] as? String, "net_60")
        XCTAssertEqual(body["creditLimit"] as? Int, 750_050)
        XCTAssertEqual(body["taxExempt"] as? Bool, true)
        XCTAssertEqual(body["taxExemptId"] as? String, "EX-4471")
        XCTAssertNil(body["name"])
    }

    func testTermsAndCreditLimitCanBeTakenAway() throws {
        var draft = EditCustomerDraft(record: business(exempt: true), locations: [])
        draft.billingTerms = ""
        draft.creditLimit = " "
        draft.taxExempt = false
        let body = try json(draft.customerUpdate)
        XCTAssertEqual(Set(body.keys), ["billingTerms", "creditLimit", "taxExempt"])
        XCTAssertTrue(body["billingTerms"] is NSNull)
        XCTAssertTrue(body["creditLimit"] is NSNull)
        XCTAssertEqual(body["taxExempt"] as? Bool, false)
    }

    func testACreditLimitThatIsNotAnAmountIsNotSaved() {
        var draft = EditCustomerDraft(record: business(), locations: [])
        draft.creditLimit = "lots"
        XCTAssertNotNil(draft.creditLimitError)
        XCTAssertFalse(draft.isValid)
        draft.creditLimit = "21474836.47"
        XCTAssertNil(draft.creditLimitError)
        draft.creditLimit = "21474836.48"
        XCTAssertNotNil(draft.creditLimitError, "One cent over the server's largest")
        XCTAssertEqual(CustomerCreditLimit.text(500_005), "5000.05")
        XCTAssertEqual(CustomerCreditLimit.text(nil), "")
    }

    func testTheWordsMatchTheWeb() {
        XCTAssertEqual("net_30".statusLabel, "Net 30")
        XCTAssertEqual("due_on_receipt".statusLabel, "Due on receipt")
        for option in CustomerBillingTerms.options.dropFirst() { XCTAssertEqual(option.label, option.value.statusLabel) }
        XCTAssertEqual(EditCustomerDraft.contactLabel("sms"), "Text")
        XCTAssertEqual(EditCustomerDraft.contactLabel("phone"), "Call")
    }

    func testClearingHowTheyFoundUsSendsNull() throws {
        var draft = EditCustomerDraft(record: record(referral: "Google"), locations: [])
        draft.referralSource = "   "
        XCTAssertTrue(try json(draft.customerUpdate)["referralSource"] is NSNull)
    }

    func testWithoutALocationTheServiceAddressIsTheCustomersAddress() throws {
        var draft = EditCustomerDraft(record: record(address: "412 Birchwood Ln"), locations: [])
        XCTAssertEqual(draft.serviceAddress, "412 Birchwood Ln")
        XCTAssertFalse(draft.offersBillingChoice)
        XCTAssertFalse(draft.holdsNotes)
        draft.serviceAddress = "9 Elm St"
        XCTAssertEqual(try json(draft.customerUpdate)["address"] as? String, "9 Elm St")
        XCTAssertNil(draft.serviceLocationEdit)
    }

    func testServiceLocationEditCarriesTheOtherSiteFieldsThrough() throws {
        let service = location()
        var draft = EditCustomerDraft(record: record(), locations: [service])
        draft.notes = "Prefers morning visits."
        let edit = try XCTUnwrap(draft.serviceLocationEdit)
        XCTAssertNil(edit.address)
        let body = try json(EditCustomerDraft.locationUpdate(edit, existing: service))
        XCTAssertEqual(body["notes"] as? String, "Prefers morning visits.")
        XCTAssertEqual(body["address"] as? String, "412 Birchwood Ln")
        XCTAssertEqual(body["gateCode"] as? String, "4482")
        XCTAssertEqual(body["dogOnSite"] as? String, "Bella")
        XCTAssertNotNil(body["coordinates"] as? [String: Any], "A notes-only edit keeps the map pin")
    }

    func testMovingTheServiceAddressDropsTheOldPin() throws {
        let service = location()
        var draft = EditCustomerDraft(record: record(), locations: [service])
        draft.serviceAddress = "9 Elm St"
        let edit = try XCTUnwrap(draft.serviceLocationEdit)
        let body = try json(EditCustomerDraft.locationUpdate(edit, existing: service))
        XCTAssertEqual(body["address"] as? String, "9 Elm St")
        XCTAssertTrue(body["coordinates"] is NSNull)
        XCTAssertEqual(body["notes"] as? String, "Gate code 4482#")
    }

    func testBillingFollowsTheServiceAddressWhenTheSame() throws {
        var draft = EditCustomerDraft(record: record(address: "412 Birchwood Ln"), locations: [location()])
        XCTAssertTrue(draft.billingSameAsService)
        draft.serviceAddress = "9 Elm St"
        XCTAssertEqual(try json(draft.customerUpdate)["address"] as? String, "9 Elm St")
    }

    func testEmptyBillingStaysEmptyWhenTheSame() throws {
        var draft = EditCustomerDraft(record: record(address: nil), locations: [location()])
        XCTAssertTrue(draft.billingSameAsService)
        draft.serviceAddress = "9 Elm St"
        XCTAssertNil(try json(draft.customerUpdate)["address"])
    }

    func testASeparateBillingAddressGetsItsOwnLocation() throws {
        var draft = EditCustomerDraft(record: record(address: "412 Birchwood Ln"), locations: [location()])
        draft.billingSameAsService = false
        XCTAssertNil(draft.newBillingAddress, "Nothing typed yet")
        draft.billingAddress = "PO Box 1180"
        XCTAssertEqual(draft.newBillingAddress, "PO Box 1180")
        XCTAssertNil(try json(draft.customerUpdate)["address"], "Techs are sent to the customer's own address")
        XCTAssertTrue(draft.hasChanges)
        let saved = draft.rebased(location: location("b1", kind: "billing", address: "PO Box 1180", notes: nil))
        XCTAssertNil(saved.newBillingAddress, "A retry doesn't make it twice")
        XCTAssertFalse(saved.hasChanges)
    }

    func testABillingAddressKeptOnTheCustomerMovesOffWhenItChanges() throws {
        var draft = EditCustomerDraft(record: record(address: "PO Box 1180"), locations: [location()])
        XCTAssertFalse(draft.billingSameAsService)
        XCTAssertFalse(draft.hasChanges, "An unchanged one is left alone")
        draft.billingAddress = "PO Box 2200"
        XCTAssertEqual(try json(draft.customerUpdate)["address"] as? String, "412 Birchwood Ln")
        let rebased = draft.rebased(record: record(address: "412 Birchwood Ln"))
        XCTAssertEqual(rebased.newBillingAddress, "PO Box 2200")
        XCTAssertTrue(rebased.customerUpdate.isEmpty)
    }

    func testTheCustomersAddressFollowsAMovedServiceAddress() throws {
        let billing = location("b1", kind: "billing", address: "PO Box 1180", notes: nil)
        var draft = EditCustomerDraft(record: record(address: "412 Birchwood Ln"), locations: [location(), billing])
        draft.serviceAddress = "9 Elm St"
        XCTAssertEqual(try json(draft.customerUpdate)["address"] as? String, "9 Elm St")
        XCTAssertNil(draft.billingLocationEdit)
        XCTAssertNil(draft.newBillingAddress)
    }

    func testABillingLocationTakesTheBillingAddress() throws {
        let billing = location("b1", kind: "billing", address: "PO Box 1180", notes: nil)
        var draft = EditCustomerDraft(record: record(address: "Old"), locations: [location(), billing])
        XCTAssertFalse(draft.billingSameAsService)
        draft.billingAddress = "PO Box 2200"
        XCTAssertNil(try json(draft.customerUpdate)["address"], "The customer's own address is left alone")
        let edit = try XCTUnwrap(draft.billingLocationEdit)
        XCTAssertEqual(edit.id, "b1")
        XCTAssertEqual(edit.address, "PO Box 2200")
    }

    func testValidationNamesWhatIsMissing() {
        var draft = EditCustomerDraft(record: record(), locations: [location()])
        draft.name = " "
        draft.email = "danielle@"
        draft.serviceAddress = ""
        XCTAssertFalse(draft.isValid)
        XCTAssertNotNil(draft.nameError)
        XCTAssertNotNil(draft.emailError)
        XCTAssertEqual(draft.serviceAddressError, "Enter the service address.")
    }

    func testRebasedRecordMeansNothingLeftToSend() {
        var draft = EditCustomerDraft(record: record(), locations: [])
        draft.name = "Danielle Ruiz"
        XCTAssertTrue(draft.hasChanges)
        let saved = record(name: "Danielle Ruiz")
        XCTAssertFalse(draft.rebased(record: saved).hasChanges)
    }
}
