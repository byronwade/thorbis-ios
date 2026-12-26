import Foundation

// What may be changed about one person, by the server's own rules
// (GET /v1/organization/role-members/{memberId}/access, its `administration`), and the move to a
// built-in role (POST .../built-in-role). A server without them sends no `administration`; then
// the app offers what it offered before: the company's own roles and the ready-made ones.

/// Whether one change is allowed, and the server's reason when it is not.
struct MemberChangeAnswer: Decodable, Equatable {
    let allowed: Bool
    let reason: String?
}

struct MemberAdministration: Decodable, Equatable {
    let roleChange: MemberChangeAnswer
    /// Left out unless the person looking owns the company: nobody else can hand it over.
    let ownershipTransfer: MemberChangeAnswer?
}

/// The part of the access answer the app uses: who they are now, the role they hold now, and what
/// may be changed.
struct MemberAccessReading: Decodable {
    let member: RoleMember.Identity
    let authority: RoleMember.Authority
    let administration: MemberAdministration?

    var current: RoleMember { RoleMember(member: member, authority: authority) }
}

/// What moving somebody to a built-in role answers.
struct ChangedBuiltInRole: Decodable, Equatable {
    let memberId: String
    let role: String
    let changed: Bool
}

extension APIClient {
    func memberAccess(_ memberID: String) async throws -> MemberAccessReading {
        let encodedID = try Self.pathSegment(memberID)
        return try await send("GET", "/v1/organization/role-members/\(encodedID)/access", requireFresh: true)
    }

    /// Gives a person one of the built-in roles. It names the roles and the version that were on
    /// screen, so a change made elsewhere in the meantime is refused instead of overwritten. A
    /// role the company made ends with the same change.
    func changeBuiltInRole(_ member: RoleMember, to role: String) async throws -> ChangedBuiltInRole {
        struct Body: Encodable {
            let role: String
            let expectedRoles: [String]
            let expectedVersion: Int
            let reason: String
        }
        let encodedID = try Self.pathSegment(member.member.memberId)
        return try await send("POST", "/v1/organization/role-members/\(encodedID)/built-in-role",
                              body: Body(role: role, expectedRoles: member.member.legalMembershipRoles.map(\.id),
                                         expectedVersion: member.authority.currentAssignmentVersion ?? 0,
                                         reason: "Changed in the Thorbis iPhone app"))
    }
}

/// Which changes a member's page offers. The server decides; these only read its answer.
enum MemberAdministrationRules {
    /// A built-in role somebody can be given, in the words the invite uses. Owner is not one of
    /// them: it moves only with ownership.
    struct BuiltInRole: Identifiable, Equatable {
        let id: String
        let name: String
        let detail: String
    }

    static let builtInRoles: [BuiltInRole] = RolePickerSheet.roles.compactMap { role in
        role.serverID.map { BuiltInRole(id: $0, name: role.name, detail: role.detail) }
    }

    /// Nil when the role can be changed, or when the server does not say. Somebody who owns the
    /// company but still works under a role it made keeps the one change that helps.
    static func roleLockedReason(_ administration: MemberAdministration?, member: RoleMember, isSelf: Bool) -> String? {
        guard let answer = administration?.roleChange, !answer.allowed else { return nil }
        if !isSelf, member.authority.kind == "tenant_role" { return nil }
        return answer.reason ?? "Their role can\u{2019}t be changed here."
    }

    /// The built-in roles to offer: none from a server that does not say what may change, and none
    /// for an owner.
    static func builtInRoles(for administration: MemberAdministration?, member: RoleMember) -> [BuiltInRole] {
        guard administration?.roleChange.allowed == true, !member.member.isLegalOwner else { return [] }
        return builtInRoles
    }

    /// The built-in role they hold now; nil under a role the company made, or with more than one.
    static func currentBuiltInRole(_ member: RoleMember) -> String? {
        guard member.authority.kind != "tenant_role", member.member.legalMembershipRoles.count == 1 else { return nil }
        return member.member.legalMembershipRoles.first?.id
    }

    /// Whether to offer the hand-over. Without the server's answer the app's own check stands.
    static func offersOwnership(_ administration: MemberAdministration?, otherwise: Bool) -> Bool {
        guard let administration else { return otherwise }
        return administration.ownershipTransfer?.allowed == true
    }

    /// Why an owner can't hand the company to this person; nil when they can, or when the person
    /// looking is not the owner.
    static func ownershipReason(_ administration: MemberAdministration?) -> String? {
        guard let answer = administration?.ownershipTransfer, !answer.allowed else { return nil }
        return answer.reason
    }

    /// What a refused role change says. The app reads the role again after a refusal, so it never
    /// asks the person to reload.
    static func message(for error: Error) -> String {
        if error.isConnectivityFailure { return "Changing a role needs a connection." }
        if let problem = error as? Problem, problem.status == 409, problem.detail?.contains("role changed since") == true {
            return "Someone else changed their role. This is the role they have now."
        }
        return error.localizedDescription
    }
}
