import XCTest
@testable import Thorbis

/// Built-in roles for a member, what the server says may change, and which scopes are offered.
@MainActor
final class MemberAdministrationTests: XCTestCase {
    private func member(roles: [String] = ["technician"], owner: Bool = false, custom: String? = nil, version: Int? = 0) throws -> RoleMember {
        let legal = roles.map { #"{"id":"\#($0)","label":"\#($0)"}"# }.joined(separator: ",")
        let authority = custom.map { #"{"kind":"tenant_role","currentAssignmentVersion":3,"role":{"name":"\#($0)","roleId":"r1","currentRevision":2}}"# }
            ?? #"{"kind":"legacy_fallback","roles":[\#(legal)]\#(version.map { ",\"currentAssignmentVersion\":\($0)" } ?? "")}"#
        let body = #"{"member":{"memberId":"m-1","userId":"u-1","displayName":"Ana Diaz","email":"ana@example.com","isLegalOwner":\#(owner),"legalMembershipRoles":[\#(legal)]},"authority":\#(authority)}"#
        return try JSONDecoder().decode(RoleMember.self, from: Data(body.utf8))
    }

    private let allowed = MemberAdministration(roleChange: MemberChangeAnswer(allowed: true, reason: nil), ownershipTransfer: nil)

    func testTheChangeNamesTheRolesAndVersionThatWereOnScreen() async throws {
        let session = URLProtocolFixture.session([.init(200, #"{"memberId":"m-1","role":"dispatcher","assignmentVersion":4,"changed":true}"#)])
        let api = APIClient(session: session, baseURL: "https://app.thorbis.com")
        let answer = try await api.changeBuiltInRole(try member(roles: ["technician"], custom: "Lead tech"), to: "dispatcher")
        XCTAssertEqual(answer, ChangedBuiltInRole(memberId: "m-1", role: "dispatcher", changed: true))
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/organization/role-members/m-1/built-in-role")
        XCTAssertEqual(request.method, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: Any])
        XCTAssertEqual(body["role"] as? String, "dispatcher")
        XCTAssertEqual(body["expectedRoles"] as? [String], ["technician"])
        XCTAssertEqual(body["expectedVersion"] as? Int, 3)
        XCTAssertFalse((body["reason"] as? String ?? "").isEmpty)
    }

    func testTodaysServerSaysNothingSoNothingNewIsOffered() async throws {
        let body = #"{"member":{"memberId":"m-1","userId":"u-1","displayName":"Ana","email":"a@example.com","isLegalOwner":false,"legalMembershipRoles":[{"id":"technician","label":"Technician"}]},"authority":{"kind":"legacy_fallback","currentAssignmentVersion":0,"roles":[{"id":"technician","label":"Technician"}]},"decisions":[]}"#
        let reading = try JSONDecoder().decode(MemberAccessReading.self, from: Data(body.utf8))
        XCTAssertNil(reading.administration)
        XCTAssertTrue(MemberAdministrationRules.builtInRoles(for: nil, member: reading.current).isEmpty)
        XCTAssertNil(MemberAdministrationRules.roleLockedReason(nil, member: reading.current, isSelf: true))
        XCTAssertTrue(MemberAdministrationRules.offersOwnership(nil, otherwise: true))
        XCTAssertFalse(MemberAdministrationRules.offersOwnership(nil, otherwise: false))
    }

    func testEveryInvitableRoleIsOfferedAndOwnerIsNot() throws {
        let offered = MemberAdministrationRules.builtInRoles(for: allowed, member: try member())
        XCTAssertEqual(Set(offered.map(\.id)), Set(TeamInvitation.roles.map(\.id)))
        XCTAssertFalse(offered.contains { $0.id == "owner" })
        XCTAssertTrue(MemberAdministrationRules.builtInRoles(for: allowed, member: try member(roles: ["owner"], owner: true)).isEmpty)
    }

    func testARefusedRoleChangeShowsTheServersReason() throws {
        let own = "You can't change your own role. Ask another owner or administrator."
        let refused = MemberAdministration(roleChange: MemberChangeAnswer(allowed: false, reason: own), ownershipTransfer: nil)
        XCTAssertEqual(MemberAdministrationRules.roleLockedReason(refused, member: try member(), isSelf: true), own)
        // An owner still under a role the company made keeps the one change that helps.
        XCTAssertNil(MemberAdministrationRules.roleLockedReason(refused, member: try member(owner: true, custom: "Lead"), isSelf: false))
        XCTAssertNil(MemberAdministrationRules.roleLockedReason(allowed, member: try member(), isSelf: false))
    }

    func testOwnershipFollowsTheServersAnswer() {
        let why = "This person's custom role can't run a company. Give them a built-in role first, then transfer ownership."
        let refused = MemberAdministration(roleChange: MemberChangeAnswer(allowed: true, reason: nil),
                                           ownershipTransfer: MemberChangeAnswer(allowed: false, reason: why))
        XCTAssertFalse(MemberAdministrationRules.offersOwnership(refused, otherwise: true))
        XCTAssertEqual(MemberAdministrationRules.ownershipReason(refused), why)
        // Left out for everyone who does not own the company.
        XCTAssertFalse(MemberAdministrationRules.offersOwnership(allowed, otherwise: true))
        XCTAssertNil(MemberAdministrationRules.ownershipReason(allowed))
        XCTAssertEqual(OwnershipTransferRules.message(for: Problem(title: "conflict", status: 409, detail: why), name: "Ana"), why)
        XCTAssertEqual(OwnershipTransferRules.message(for: Problem(title: "conflict", status: 409, detail: "member already owns it"), name: "Ana"),
                       "Ana already owns this company.")
    }

    func testTheRoleTheyHoldIsMarkedOnlyWhenItIsBuiltIn() throws {
        XCTAssertEqual(MemberAdministrationRules.currentBuiltInRole(try member(roles: ["csr"])), "csr")
        XCTAssertNil(MemberAdministrationRules.currentBuiltInRole(try member(roles: ["csr"], custom: "Desk")))
        XCTAssertNil(MemberAdministrationRules.currentBuiltInRole(try member(roles: ["csr", "dispatcher"])))
    }

    func testARoleChangedElsewhereNeverAsksForAReload() {
        let stale = Problem(title: "conflict", status: 409, detail: "This person's role changed since you opened the page. Reload to see their current role.")
        XCTAssertEqual(MemberAdministrationRules.message(for: stale), "Someone else changed their role. This is the role they have now.")
        XCTAssertEqual(MemberAdministrationRules.message(for: Problem(title: "Network error", status: nil, detail: nil, transportFailure: true)),
                       "Changing a role needs a connection.")
    }

    func testLocationAndTeamAreOfferedOnlyWhereTheCompanyHasThem() throws {
        func catalog(_ relationships: String) throws -> RoleBuilderCatalog {
            let body = #"{"capabilities":[{"id":"job.view","label":"See jobs","description":"","resource":"job","allowedScopes":[{"id":"assigned","label":"Only work assigned to them"},{"id":"team","label":"Their team"},{"id":"location","label":"Their location"},{"id":"organization","label":"The whole company"}],"supportedConditions":[]},{"id":"route.view","label":"See routes","description":"","resource":"route","allowedScopes":[{"id":"team","label":"Their team"},{"id":"organization","label":"The whole company"}],"supportedConditions":[]}]\#(relationships)}"#
            return try JSONDecoder().decode(RoleBuilderCatalog.self, from: Data(body.utf8))
        }
        let today = try catalog("")
        XCTAssertEqual(today.scopes(for: today.capabilities[0]).map(\.id), ["assigned", "team", "location", "organization"])
        let small = try catalog(#","relationships":{"locations":false,"teams":false}"#)
        XCTAssertEqual(small.scopes(for: small.capabilities[0]).map(\.id), ["assigned", "organization"])
        XCTAssertEqual(small.firstScope(for: small.capabilities[1]), "organization")
        // What is saved stays in the list, so opening it never changes somebody's access.
        XCTAssertEqual(small.scopes(for: small.capabilities[0], keeping: ["team", nil]).map(\.id), ["assigned", "team", "organization"])
        let teams = try catalog(#","relationships":{"locations":false,"teams":true}"#)
        XCTAssertEqual(teams.scopes(for: teams.capabilities[0]).map(\.id), ["assigned", "team", "organization"])
        XCTAssertEqual(teams.firstScope(for: teams.capabilities[1]), "team")
    }
}
