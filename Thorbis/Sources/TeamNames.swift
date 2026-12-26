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
        return names(people)
    }

    /// Who holds the jobs this person may see, and everyone they may give one to: the names a list
    /// of jobs needs. Seeing a job is enough to know who is on it, so a technician gets coworkers'
    /// names too. nil when neither list can be read (an older server has only the second).
    @MainActor static func onJobs(_ api: APIClient) async -> [String: String]? {
        merged(try? await api.fieldAssignees(), try? await api.peopleOnJobs())
    }

    static func merged(_ lists: [JobPerson]?...) -> [String: String]? {
        let read = lists.compactMap { $0 }
        return read.isEmpty ? nil : names(read.flatMap { $0 })
    }

    static func names(_ people: [JobPerson]) -> [String: String] {
        Dictionary(people.map { ($0.userId, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    /// "Jorge Alvarez and Dana Lee": who else worked on a job, without its holder and without the
    /// person reading it. nil when there is nobody else.
    static func others(on job: [JobPerson], holder: String?, me: String?) -> String? {
        let names = job.filter { $0.userId != holder && $0.userId != me && !$0.displayName.isEmpty }.map(\.displayName)
        return names.isEmpty ? nil : names.formatted(.list(type: .and))
    }
}

/// A person named on a job: an id and a name, nothing else about them.
typealias JobPerson = FieldAssignee

extension APIClient {
    /// `GET /v1/jobs/{id}/people`: one job's holder first, then whoever wrote a note or photo on it
    /// or owns a follow-up. Needs only the right to see the job. A server without it refuses.
    func peopleOnJob(_ jobID: String) async throws -> [JobPerson] {
        struct Page: Decodable { let items: [JobPerson] }
        let page: Page = try await send("GET", "/v1/jobs/\(try Self.pathSegment(jobID))/people")
        return page.items
    }

    /// `GET /v1/jobs/people`: who holds the jobs this person may see.
    func peopleOnJobs() async throws -> [JobPerson] {
        struct Page: Decodable { let items: [JobPerson]; let nextCursor: String? }
        var people: [JobPerson] = []
        var cursor: String?
        var seen: Set<String> = []
        repeat {
            let page: Page = try await send("GET", "/v1/jobs/people", queryItems: [URLQueryItem(name: "limit", value: "200")], cursor: cursor)
            people += page.items
            cursor = page.nextCursor.flatMap { !$0.isEmpty && seen.insert($0).inserted ? $0 : nil }
        } while cursor != nil
        return people
    }
}
