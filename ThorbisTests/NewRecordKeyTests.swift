import XCTest
@testable import Thorbis

/// Saving a new job, customer or estimate twice on a weak signal: one key for the open form, and
/// the record an earlier try made is recognized when it comes back.
final class NewRecordKeyTests: XCTestCase {
    private struct Fixed: RandomNumberGenerator {
        var words: [UInt64]
        mutating func next() -> UInt64 { words.removeFirst() }
    }

    func testTheKeyIsAVersionSevenUUIDInLowercase() {
        // The example in RFC 9562, appendix A.6.
        var generator = Fixed(words: [0x0CC3, 0x18C4_DC0C_0C07_398F])
        let date = Date(timeIntervalSince1970: 1_645_557_742)
        XCTAssertEqual(TimeOrderedUUID.string(at: date, using: &generator), "017f22e2-79b0-7cc3-98c4-dc0c0c07398f")
    }

    func testEveryKeyIsWellFormedAndDifferent() throws {
        let keys = (0..<500).map { _ in TimeOrderedUUID.string() }
        XCTAssertEqual(Set(keys).count, 500)
        for key in keys {
            XCTAssertNotNil(key.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression), key)
        }
    }

    func testLaterKeysSortAfterEarlierOnesAndAWrongClockStillMakesOne() {
        let first = TimeOrderedUUID.string(at: Date(timeIntervalSince1970: 1_798_000_000))
        let later = TimeOrderedUUID.string(at: Date(timeIntervalSince1970: 1_798_000_000.002))
        XCTAssertLessThan(first, later)
        XCTAssertTrue(TimeOrderedUUID.string(at: Date(timeIntervalSince1970: -5)).hasPrefix("00000000-0000-7"))
        XCTAssertTrue(TimeOrderedUUID.string(at: .distantFuture.addingTimeInterval(1e12)).hasPrefix("ffffffff-ffff-7"))
    }

    func testTheKeyStaysWhenTheFormChanges() {
        var key = NewRecordKey<String>()
        let first = key.sending("AC not coolng")
        key.failed(with: Problem(title: "Network error", status: nil, detail: nil))
        XCTAssertEqual(key.sending("AC not cooling"), first)
        XCTAssertTrue(key.mayHoldEarlierFacts(than: "AC not cooling"), "The first try may be the one that was saved")
    }

    func testTheSameWordsTwiceNeedNoComparing() {
        var key = NewRecordKey<String>()
        key.sending("AC not cooling")
        key.failed(with: Problem(title: "Timeout", status: 504, detail: nil))
        key.sending("AC not cooling")
        XCTAssertFalse(key.mayHoldEarlierFacts(than: "AC not cooling"))
    }

    func testATryThatWasRefusedOrNeverLeftMadeNothing() {
        var key = NewRecordKey<String>()
        key.sending("a"); key.failed(with: Problem(title: "Validation", status: 400, detail: nil))
        key.sending("b"); key.failed(with: Problem(title: "Network error", status: nil, detail: nil, neverSent: true, transportFailure: true))
        key.sending("c")
        XCTAssertFalse(key.mayHoldEarlierFacts(than: "c"))
        // Too many requests, a late body, a server failure and a cancelled wait don't say either way.
        for error in [Problem(title: nil, status: 429, detail: nil), Problem(title: nil, status: 408, detail: nil),
                      Problem(title: nil, status: 500, detail: nil), CancellationError()] as [Error] {
            var other = NewRecordKey<String>()
            other.sending("a"); other.failed(with: error); other.sending("b")
            XCTAssertTrue(other.mayHoldEarlierFacts(than: "b"))
        }
    }
}

/// The key on the wire, and what comes back when the form changed after a lost answer.
@MainActor
final class NewRecordKeyRequestTests: XCTestCase {
    private let organization = "00000000-0000-4000-8000-000000000002"
    private let rivera = "00000000-0000-4000-8000-000000000003"
    private let allowed = NewCustomerSave.Access(canAdd: true, canCheck: true)

    private func client(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }
    private func keys() -> [String?] { URLProtocolFixture.recorded.map { $0.header("Idempotency-Key") } }

    private func job(_ id: String, title: String, notes: String? = nil) -> String {
        let notes = notes.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(id)","organizationId":"\#(organization)","customerId":"\#(rivera)","title":"\#(title)","notes":\#(notes),"status":"created","createdAt":"2026-12-25T12:00:00Z","updatedAt":"2026-12-25T12:00:00Z"}"#
    }
    private func customer(_ id: String, name: String, phone: String, address: String? = nil) -> String {
        let address = address.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(id)","organizationId":"\#(organization)","name":"\#(name)","phone":"\#(phone)","address":\#(address),"archived":false,"createdAt":"2026-12-25T12:00:00Z","updatedAt":"2026-12-25T12:00:00Z"}"#
    }

    func testBookingAgainAfterALostAnswerSendsTheSameKeyAndGetsTheFirstJob() async throws {
        var key = NewRecordKey<FieldJobCreate>()
        let first = FieldJobCreate(customerId: rivera, title: "AC not coolng"), second = FieldJobCreate(customerId: rivera, title: "AC not cooling")
        let api = client([.init(502, #"{"title":"dependency","status":502}"#), .init(200, job(key.value, title: "AC not coolng"))])
        do {
            _ = try await api.createFieldJob(first, key: key.sending(first))
            XCTFail("The first answer is lost")
        } catch { key.failed(with: error) }

        let saved = try await api.createFieldJob(second, key: key.sending(second))

        XCTAssertEqual(keys(), [key.value, key.value])
        XCTAssertEqual(saved.id, key.value)
        XCTAssertTrue(key.mayHoldEarlierFacts(than: second))
        XCTAssertFalse(second.matches(saved), "The person is shown the job as it was saved")
        XCTAssertTrue(first.matches(saved))
        XCTAssertTrue(second.isFor(saved.customerId))
    }

    func testAJobMatchesWhateverSpacesAndEmptyNotesDo() throws {
        let saved = try JSONDecoder().decode(JobRecord.self, from: Data(job("019f0000-0000-7000-8000-000000000001", title: "Leak", notes: "").utf8))
        XCTAssertTrue(FieldJobCreate(customerId: rivera.uppercased(), title: "Leak ").matches(saved))
        XCTAssertFalse(FieldJobCreate(customerId: rivera, title: "Leak", notes: "Back gate").matches(saved))
        XCTAssertFalse(FieldJobCreate(customerId: rivera, title: "Leak", locationId: rivera).matches(saved))
        XCTAssertFalse(FieldJobCreate(customerId: organization, title: "Leak").matches(saved))
    }

    func testACreateWithoutAFormSendsNoKey() async throws {
        let api = client([.init(201, job("019f0000-0000-7000-8000-000000000001", title: "Leak"))])
        _ = try await api.createFieldJob(.init(customerId: rivera, title: "Leak"))
        XCTAssertEqual(keys(), [nil])
    }

    func testTheEstimateCarriesItsFormsKey() async throws {
        let reply = #"{"id":"00000000-0000-4000-8000-000000000008","organizationId":"00000000-0000-4000-8000-000000000002","customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004","status":"draft","title":"Quote","lines":[],"createdAt":"2026-10-26T12:00:00Z","updatedAt":"2026-10-26T12:00:00Z"}"#
        let api = client([.init(201, reply)]), key = TimeOrderedUUID.string()
        _ = try await api.createFieldEstimate(.init(customerId: rivera, title: "Quote", lines: []), key: key)
        XCTAssertEqual(keys(), [key])
    }

    func testTheCustomerAnEarlierTrySavedComesBackWithNothingAddedToThem() async throws {
        var key = NewRecordKey<NewCustomerRequest>()
        let first = NewCustomerRequest(name: "Daniele Marlowe", phone: "(916) 555-0142", accountType: "residential")
        let second = NewCustomerRequest(name: "Danielle Marlowe", phone: "(916) 555-0142", address: "412 Birchwood Ln", accountType: "residential")
        let api = client([.init(504, #"{"title":"timeout","status":504}"#), .init(200, customer(key.value, name: "Daniele Marlowe", phone: "+19165550142"))])
        key.sending(first)
        do {
            _ = try await NewCustomerSave.run(first, key: key, api: api, access: allowed, currentAuthority: { true })
            XCTFail("The first answer is lost")
        } catch { key.failed(with: error) }

        key.sending(second)
        let outcome = try await NewCustomerSave.run(second, referralSource: "Yard sign", key: key, api: api, access: allowed, currentAuthority: { true })

        XCTAssertTrue(outcome.savedEarlier)
        XCTAssertEqual(outcome.customer.id, key.value)
        XCTAssertNil(outcome.owed)
        XCTAssertEqual(keys(), [key.value, key.value], "Nothing else is sent: the address may not be theirs")
        XCTAssertEqual(NewCustomerSave.savedEarlierNotice(outcome.customer),
                       "Daniele Marlowe was already saved from your first try. Their record doesn\u{2019}t have what you changed after that, or any property or contact you typed here.")
    }

    func testABusinessSavedBeforeItsTermsWereTypedIsShownAsItWasSaved() async throws {
        var key = NewRecordKey<NewCustomerRequest>()
        key.sending(.init(name: "Marlowe Dental", accountType: "commercial"))
        key.failed(with: Problem(title: "Network error", status: nil, detail: nil, transportFailure: true))
        let request = NewCustomerRequest(name: "Marlowe Dental", accountType: "commercial", billingTerms: "net_30")
        key.sending(request)
        let api = client([.init(200, customer(key.value, name: "Marlowe Dental", phone: ""))])

        let outcome = try await NewCustomerSave.run(request, key: key, api: api, access: allowed, currentAuthority: { true })

        XCTAssertTrue(outcome.savedEarlier, "The record has no terms, so the person is told")
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
    }

    func testAChangedFormThatIsTheOneSavedGoesOnAsUsual() async throws {
        var key = NewRecordKey<NewCustomerRequest>()
        key.sending(.init(name: "Daniele Marlowe"))
        key.failed(with: Problem(title: "Network error", status: nil, detail: nil, transportFailure: true))
        let request = NewCustomerRequest(name: "Danielle Marlowe", phone: "(916) 555-0142", address: "412 Birchwood Ln", accountType: "residential")
        key.sending(request)
        let property = #"{"id":"00000000-0000-4000-8000-000000007001","organizationId":"\#(organization)","customerId":"\#(key.value)","label":"Home","kind":"service","address":"412 Birchwood Ln","createdAt":"2026-12-25T12:00:00Z","updatedAt":"2026-12-25T12:00:00Z"}"#
        let api = client([.init(201, customer(key.value, name: "Danielle Marlowe", phone: "+19165550142", address: "412 Birchwood Ln")), .init(201, property)])

        let outcome = try await NewCustomerSave.run(request, key: key, api: api, access: allowed, currentAuthority: { true })

        XCTAssertFalse(outcome.savedEarlier)
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/customers", "/v1/customers/\(key.value)/locations"])
        XCTAssertEqual(keys(), [key.value, nil], "The key is the customer's id, never the property's")
    }
}
