import XCTest
@testable import Thorbis

/// The API refuses route identifiers in a body ("identifier must come from the route").
@MainActor
final class RouteBodyTests: XCTestCase {
    private let customerID = "00000000-0000-4000-8000-000000000412"
    private let itemID = "00000000-0000-4000-8000-000000009201"

    private func json(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }

    func testSmsConsentSendsOnlyTheDecision() async throws {
        let reply = #"{"version":"v2","customerId":"c","purpose":"transactional_job_notice","decision":"grant","recordedAt":"2026-10-27T15:00:00Z","isCurrent":true,"replayed":false}"#
        let client = APIClient(session: URLProtocolFixture.session([.init(200, reply)]), baseURL: "https://app.thorbis.com")
        let state = try await client.recordCustomerSmsConsent(customerID, grant: true, expectedVersion: nil, idempotencyKey: "k1")
        XCTAssertEqual(state.version, "v2")
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/customers/\(customerID)/sms-consent")
        let body = try json(request.body)
        XCTAssertEqual(Set(body.keys), ["decision", "expectedVersion", "evidenceRef", "idempotencyKey"])
        XCTAssertTrue(body["expectedVersion"] is NSNull)
    }

    func testPriceBookReviseKeepsTheItemIdInTheRoute() async throws {
        let reply = #"{"id":"\#(itemID)","organizationId":"00000000-0000-4000-8000-000000000002","status":"active","currentRevision":5,"createdAt":"2026-07-18T12:00:00Z","updatedAt":"2026-10-27T12:00:00Z"}"#
        let client = APIClient(session: URLProtocolFixture.session([.init(200, reply)]), baseURL: "https://app.thorbis.com")
        let content = PriceBookContent(description: "Replace compressor", unit: "each",
                                       sellPrice: FieldMoney(amount: 85_000, currency: "USD"), taxClassification: "taxable", kind: "service")
        let item = try await client.revisePriceBookItem(itemID, expectedRevision: 4, content: content)
        XCTAssertEqual(item.currentRevision, 5)
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/price-book/items/\(itemID)/revise")
        let body = try json(request.body)
        XCTAssertNil(body["itemId"])
        XCTAssertEqual(body["expectedRevision"] as? Int, 4)
        XCTAssertEqual(body["description"] as? String, "Replace compressor")
        XCTAssertEqual((body["sellPrice"] as? [String: Any])?["amount"] as? Int, 85_000)
    }

    func testRoleChangeNamesTheVersionsAndKeepsTheMemberInTheRoute() async throws {
        let memberJSON = #"{"member":{"memberId":"mem_42","userId":"u","displayName":"Alex","email":"a@example.invalid","isLegalOwner":false,"legalMembershipRoles":[]},"authority":{"kind":"tenant_role","assignmentId":"as1","currentAssignmentVersion":3,"assignedRoleRevision":1,"role":{"roleId":"r1","currentRevision":2,"name":"Tech","description":""}}}"#
        let member = try JSONDecoder().decode(RoleMember.self, from: Data(memberJSON.utf8))
        XCTAssertEqual(member.authority.currentAssignmentVersion, 3)
        let roleJSON = #"{"role":{"id":"00000000-0000-4000-8000-000000000777","currentRevision":5},"revision":{"name":"Dispatcher","description":"Books and assigns"}}"#
        let role = try JSONDecoder().decode(OrganizationRole.self, from: Data(roleJSON.utf8))
        let client = APIClient(session: URLProtocolFixture.session([.init(200, "{}")]), baseURL: "https://app.thorbis.com")
        try await client.changeMemberRole(member, to: role, idempotencyKey: "k")
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/organization/role-members/mem_42/role")
        let body = try json(request.body)
        XCTAssertNil(body["memberId"])
        XCTAssertEqual(body["expectedVersion"] as? Int, 3)
        XCTAssertEqual(body["expectedRoleRevision"] as? Int, 5)
        XCTAssertEqual(body["desiredRoleId"] as? String, "00000000-0000-4000-8000-000000000777")
    }

    func testRoleReviseSendsGrantsWithoutTheRoleId() async throws {
        let roleID = "00000000-0000-4000-8000-000000000777"
        // The server answers the role's identity at its new version, not the role with its grants.
        let reply = #"{"id":"\#(roleID)","organizationId":"00000000-0000-4000-8000-000000000001","currentRevision":6,"createdAt":"2026-11-01T10:00:00.000Z","updatedAt":"2026-11-21T10:00:00.000Z"}"#
        let client = APIClient(session: URLProtocolFixture.session([.init(200, reply)]), baseURL: "https://app.thorbis.com")
        let grants = [RoleGrant(capability: "estimate.discount", scope: "assigned", conditions: ["maxDiscountPercent": 10]),
                      RoleGrant(capability: "invoice.refund", scope: "organization", effect: "deny")]
        let saved = try await client.reviseOrganizationRole(roleID, expectedRevision: 5, name: "Tech", description: "", grants: grants)
        XCTAssertEqual(saved.id, roleID)
        XCTAssertEqual(saved.currentRevision, 6)
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/organization/roles/\(roleID)/revise")
        let body = try json(request.body)
        XCTAssertNil(body["roleId"])
        XCTAssertEqual(body["expectedRevision"] as? Int, 5)
        let sent = try XCTUnwrap(body["grants"] as? [[String: Any]])
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual((sent[0]["conditions"] as? [String: Int])?["maxDiscountPercent"], 10)
        XCTAssertEqual(sent[1]["effect"] as? String, "deny")
    }

    func testRoleCreateReadsTheNewRoleFromTheFlatReply() async throws {
        let roleID = "00000000-0000-4000-8000-000000000778"
        let reply = #"{"id":"\#(roleID)","organizationId":"00000000-0000-4000-8000-000000000001","currentRevision":1,"createdAt":"2026-11-21T10:00:00.000Z","updatedAt":"2026-11-21T10:00:00.000Z"}"#
        let client = APIClient(session: URLProtocolFixture.session([.init(201, reply)]), baseURL: "https://app.thorbis.com")
        let created = try await client.createOrganizationRole(name: "Estimator", description: "", idempotencyKey: "k-role")
        XCTAssertEqual(created.id, roleID)
        XCTAssertEqual(created.currentRevision, 1)
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/organization/roles")
        let body = try json(request.body)
        XCTAssertEqual(body["name"] as? String, "Estimator")
        XCTAssertEqual(body["idempotencyKey"] as? String, "k-role")
        XCTAssertEqual((body["grants"] as? [Any])?.count, 0)
    }

    func testReadyMadeRoleNamesItsPresetAndSendsNoGrantsOfItsOwn() async throws {
        let roleID = "00000000-0000-4000-8000-000000000779"
        let catalog = #"{"capabilities":[],"presets":[{"id":"owner","version":3,"label":"Owner","description":"Everything","grants":[]},{"id":"manager","version":3,"label":"Manager","description":"Runs the day","grants":[{"capability":"invoice.refund","scope":"organization","conditions":{"maxRefundAmount":50000}}]},{"id":"csr","version":1,"label":"CSR","description":"Books jobs","grants":[]}]}"#
        let client = APIClient(session: URLProtocolFixture.session([.init(200, catalog), .init(201, #"{"id":"\#(roleID)","currentRevision":1}"#)]),
                               baseURL: "https://app.thorbis.com")
        let presets = try await client.roleBuilderCatalog().presets
        // Owner has its own page, and a role the company already has is not offered twice.
        XCTAssertEqual(RoleBuilderCatalog.offered(presets, besides: ["csr"]).map(\.id), ["manager"])
        let manager = try XCTUnwrap(RoleBuilderCatalog.offered(presets, besides: []).first)
        XCTAssertEqual(manager.grants.first?.conditions?["maxRefundAmount"], 50_000)
        let created = try await client.createOrganizationRole(from: manager, idempotencyKey: "k-preset")
        XCTAssertEqual(created.id, roleID)
        let request = try XCTUnwrap(URLProtocolFixture.recorded.last)
        XCTAssertEqual(request.url?.path, "/v1/organization/roles")
        let body = try json(request.body)
        XCTAssertEqual(body["name"] as? String, "Manager")
        XCTAssertEqual((body["sourcePreset"] as? [String: Any])?["id"] as? String, "manager")
        XCTAssertEqual((body["sourcePreset"] as? [String: Any])?["version"] as? Int, 3)
        XCTAssertNil(body["grants"])
    }

    func testAnOlderCatalogWithoutPresetsStillReads() async throws {
        let client = APIClient(session: URLProtocolFixture.session([.init(200, #"{"capabilities":[]}"#)]), baseURL: "https://app.thorbis.com")
        let presets = try await client.roleBuilderCatalog().presets
        XCTAssertNil(presets)
        XCTAssertTrue(RoleBuilderCatalog.offered(presets, besides: []).isEmpty)
    }

    func testPersonOverrideRevokesWithNullPolicyAndTargetsTheMember() async throws {
        let client = APIClient(session: URLProtocolFixture.session([.init(200, "{}"), .init(200, "{}")]), baseURL: "https://app.thorbis.com")
        try await client.saveMemberOverride("mem_42", grants: [RoleGrant(capability: "job.assign", scope: "team")], denies: ["invoice.refund"],
                                            expectedVersion: 2, idempotencyKey: "a")
        try await client.saveMemberOverride("mem_42", grants: [], denies: [], expectedVersion: 3, idempotencyKey: "b")
        let first = try json(URLProtocolFixture.recorded[0].body)
        XCTAssertEqual((first["target"] as? [String: String])?["memberId"], "mem_42")
        XCTAssertEqual(((first["policy"] as? [String: Any])?["userDenies"] as? [String]), ["invoice.refund"])
        let second = try json(URLProtocolFixture.recorded[1].body)
        XCTAssertTrue(second["policy"] is NSNull)
        XCTAssertEqual(second["expectedVersion"] as? Int, 3)
    }

    func testInviteSendsEmailAndRoleAndReadsDelivery() async throws {
        let reply = #"{"id":"inv_1","organizationId":"o","email":"hayley@example.invalid","role":"technician","status":"pending","inviterUserId":"u","createdAt":"2026-10-28T01:00:00Z","expiresAt":"2026-11-04T01:00:00Z","delivery":"sent"}"#
        let client = APIClient(session: URLProtocolFixture.session([.init(201, reply)]), baseURL: "https://app.thorbis.com")
        let invitation = try await client.invite(email: "hayley@example.invalid", role: "technician")
        XCTAssertEqual(invitation.delivery, "sent")
        XCTAssertEqual(invitation.roleLabel, "Technician")
        let body = try json(URLProtocolFixture.recorded.first?.body)
        XCTAssertEqual(body as? [String: String], ["email": "hayley@example.invalid", "role": "technician"])
    }

    func testARetryOfTheSameChangeKeepsItsKeyUntilTheServerAnswers() {
        var key = RetryKey<String>()
        let first = key.key(for: "role-a")
        key.settle(after: URLError(.timedOut))
        XCTAssertEqual(key.key(for: "role-a"), first, "A lost answer is retried as the same request")
        key.settle(after: Problem(title: "Unavailable", status: 503, detail: nil))
        XCTAssertEqual(key.key(for: "role-a"), first)
        key.settle(after: Problem(title: "Too many", status: 429, detail: nil))
        XCTAssertEqual(key.key(for: "role-a"), first)
        let other = key.key(for: "role-b")
        XCTAssertNotEqual(other, first, "A different change is a different request")
        key.settle(after: Problem(title: "Conflict", status: 409, detail: nil))
        XCTAssertNotEqual(key.key(for: "role-b"), other, "A definite refusal retires the key")
        let sent = key.key(for: "role-b")
        key.settle(after: nil)
        XCTAssertNotEqual(key.key(for: "role-b"), sent, "After a success the same change is a new request")
    }
}
