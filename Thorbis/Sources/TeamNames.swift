import Foundation

/// Whose name to print for a user id on a record: "You" for the person signed in, a coworker's
/// name when this phone has been told it, and nothing when it has not. A bare id is never shown.
struct TeamNames: Equatable {
    /// The person signed in.
    var me: String? = nil
    var myName: String? = nil
    /// Names by user id, from the company's roster and from notes that carry their writer's name.
    var known: [String: String] = [:]

    /// "Jorge Alvarez", the signed-in person's own name included.
    func name(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        if id == me, let myName, !myName.isEmpty { return myName }
        return known[id].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "You" for the signed-in person, else the coworker's name.
    func who(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return id == me ? "You" : name(id)
    }

    /// The names of everyone this person may give a job to. nil when the roster can't be read
    /// (technicians may not), so what was known before stays.
    @MainActor static func roster(_ api: APIClient, session: SessionController) async -> [String: String]? {
        guard session.can("job.assign", feature: "jobs"), let people = try? await api.fieldAssignees() else { return nil }
        return Dictionary(people.map { ($0.userId, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }
}
