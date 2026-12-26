import Foundation

/// Describes how this particular response was obtained; it is not an authorization proof.
struct APIReadProvenance: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case urlSession(cacheBypassed: Bool)
        case recentResponse
        case savedCopy(Date)
    }
    let origin: String
    /// Existing saved-copy namespace, not a collision-free identity or resource grant.
    let savedCopyScope: String?
    let savedCopyScopeRevision: UUID
    let generation: UUID
    let path: String
    let cursor: String?
    let source: Source
}

struct APIRead<Value> {
    let value: Value
    let provenance: APIReadProvenance
}
struct CustomerConditionalRead {
    let value: CustomerRecord
    let provenance: APIReadProvenance
    let supportsConditionalWrites: Bool
}
extension APIRead: Sendable where Value: Sendable {}

struct Customer: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let archived: Bool?
    let createdAt: String?
    /// The customer record's own address (`customers.address`), as the list already sends it: where
    /// a job with no site of its own is shown (JobFallbackAddress).
    var address: String? = nil
    /// Their number, from the same list, so a caller is found by it without signal too.
    var phone: String? = nil
}

/// `customers.create` input (createCustomerInputSchema); nil fields are omitted.
struct NewCustomerRequest: Encodable, Equatable {
    var name: String
    var phone: String? = nil
    var email: String? = nil
    var address: String? = nil
    var accountType: String? = nil
    var preferredContact: String? = nil
    /// What the office agrees with a business as it is added, as on the web intake.
    var industry: String? = nil
    var billingTerms: String? = nil
    var taxExempt: Bool? = nil
    var taxExemptId: String? = nil
}

struct Job: Codable, Identifiable, Hashable {
    let id: String
    let customerId: String?
    let title: String
    let status: String
    let createdAt: String?
    let updatedAt: String?
    let allowedTransitions: [String]?
    var scheduledFor: String? = nil
    var assignedToUserId: String? = nil
    var locationId: String? = nil

    var shortRef: String { "JOB-" + RecordReference.tail(id) }
}

struct Items<T: Codable>: Codable {
    let items: [T]
    let nextCursor: String?
}

/// A list the app stopped reading while the server still had another page. Screens show `note`
/// under such a list so it never looks complete when it is not.
enum PartialList {
    static func note(shown count: Int, of noun: String) -> String {
        "Showing the first \(count.formatted()) \(noun). There are more."
    }
}

/// The handful of optional reads a job screen makes that a role may not be allowed (403) or a
/// server may not have (404). Once one is refused it is remembered for the sign-in (`scope` is
/// the client's request generation, which changes with the session and workspace), so the screen
/// stops asking on every open. Only these routes: anything else is always asked.
struct RefusedReads {
    private var scope: UUID?
    private var keys = Set<String>()

    /// The route family a path belongs to, ids replaced; nil for every route that is not remembered.
    static func key(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        func isID(_ part: String) -> Bool { UUID(uuidString: part) != nil }
        switch parts.count {
        case 3 where parts[0] == "v1" && parts[1] == "organization" && ["profile", "assignees", "mobile-layout"].contains(parts[2]):
            return path
        case 4 where parts[0] == "v1" && parts[1] == "jobs" && isID(parts[2]) && parts[3] == "booking-call":
            return "/v1/jobs/{id}/booking-call"
        case 4 where parts[0] == "v1" && parts[1] == "customers" && isID(parts[2]) && parts[3] == "history":
            return "/v1/customers/{id}/history"
        case 4 where parts[0] == "v1" && parts[1] == "activity":
            return "/v1/activity/\(parts[2])/{id}"
        default:
            return nil
        }
    }

    /// A 403 says the role may not read the family. A 404 is remembered only where it means the
    /// route itself is missing (no id in it); for a record it only means that record has none.
    static func remembers(_ path: String, status: Int?) -> Bool {
        guard let key = key(path) else { return false }
        if status == 403 { return true }
        return status == 404 && !key.contains("{id}")
    }

    func isRefused(_ path: String, scope: UUID) -> Bool {
        guard self.scope == scope, let key = Self.key(path) else { return false }
        return keys.contains(key)
    }

    mutating func note(_ path: String, status: Int?, scope: UUID) {
        guard Self.remembers(path, status: status), let key = Self.key(path) else { return }
        if self.scope != scope { self.scope = scope; keys = [] }
        keys.insert(key)
    }

    /// The server's answer may have changed (a new grant, a feature switched on), so every
    /// remembered refusal is asked again.
    mutating func forgetAll() { keys = [] }
}

/// One idempotency key per change. Asking again for the same change after a lost answer, a
/// timeout or a server failure sends the same key, so the server replays its first answer
/// instead of applying the change twice. A different change, or any definite answer (a success
/// or a refusal that is not a timeout or rate limit), starts a new key.
struct RetryKey<Content: Hashable> {
    private var content: Content?
    private var value = UUID().uuidString

    /// The key to send for this change.
    mutating func key(for content: Content) -> String {
        if self.content != content {
            self.content = content
            value = UUID().uuidString
        }
        return value
    }

    /// After the server answered: a success or a definite refusal retires the key.
    mutating func settle(after error: Error?) {
        if let error, !Self.isDefinite(error) { return }
        content = nil
        value = UUID().uuidString
    }

    static func isDefinite(_ error: Error) -> Bool {
        guard !(error is CancellationError), let status = (error as? Problem)?.status else { return false }
        return (400..<500).contains(status) && status != 408 && status != 429
    }
}

struct Problem: Codable, Error, LocalizedError {
    let title: String?
    let status: Int?
    let detail: String?
    /// The server's machine-readable reason, when it sends one (RFC 9457 extension member).
    var code: String? = nil
    /// The server's stable kind of refusal ("authorization", "feature_unavailable", "validation").
    var category: String? = nil
    /// The fields a validation refusal names (`errors[].path`), when the server sends them.
    var errors: [ProblemIssue]? = nil
    /// A "Network error" taken to mean the request never left the phone (no network, or the host
    /// could not be found or connected to; `URLError.Code.neverLeavesThePhone` says where that is
    /// not certain). Never read from a response.
    var neverSent = false
    /// The body's `problem` of a name refusal (INVALID_PERSON_NAME / INVALID_COMPANY_NAME). Never set
    /// for any other answer.
    var refusedNameProblem: String? = nil
    /// True only where this app got no HTTP answer at all: the API client's send and the storage
    /// upload. Never read from a response, so a server reply can never pass for no signal.
    var transportFailure = false
    /// Set where this app wrote `detail` itself for an answer that has a status, so it is shown as
    /// it is. Never read from a response.
    var wordsAreOurs = false

    /// Plain words for an answer this version cannot read (title "Invalid API response") and for a
    /// bad server address (title "Bad API URL"), so no screen shows a decoder sentence or the
    /// address (BYR-1943). `ServerWords` uses them.
    static let unreadableAnswerWords = "Thorbis sent something this version can’t read. Update the app, or try again in a minute."
    static let noServerWords = "This version of Thorbis can’t find its server. Update the app, then try again."

    /// Plain words for a person (`ServerWords`). Code that reads the server's own text uses `detail`.
    var errorDescription: String? { ServerWords.plain(self) }

    /// True when this server does not have the route at all: the answer has no words, or says the
    /// route is not there. A missing record always says which record. Screens use it to leave out
    /// what a server can't do yet.
    var isMissingRoute: Bool { status == 404 && (detail ?? "route not found").hasPrefix("route not found") }

    /// True when a validation refusal names this field, or one under it ("multipart.parts.3").
    func names(_ path: String) -> Bool {
        errors?.contains { $0.path == path || $0.path?.hasPrefix(path + ".") == true } ?? false
    }

    /// The server's words for one field of a validation refusal, as the web shows them under the
    /// field: the entry for this path, else the first one under it ("value.text", "lines[0]").
    /// An entry with no words counts as none. Nil when no entry has words for the field.
    func message(for path: String) -> String? {
        let said = (errors ?? []).filter { $0.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
        if let exact = said.first(where: { $0.path == path }) { return exact.message }
        return said.first { $0.path?.hasPrefix(path + ".") == true || $0.path?.hasPrefix(path + "[") == true }?.message
    }
}

extension Problem {
    /// The name problem of a name refusal for `kind`, or nil. An unknown or missing `problem`
    /// counts as refused_character, as the web does (person-name-field.ts serverNameRefusal).
    func nameRefusal(_ kind: NameKind) -> NameProblem? {
        guard code == kind.refusedCode else { return nil }
        return refusedNameProblem.flatMap(NameProblem.init(rawValue:)) ?? .refusedCharacter
    }
}

/// One entry of a validation refusal: the field and what was wrong with it.
struct ProblemIssue: Codable, Equatable {
    let path: String?
    let message: String?
}

extension Problem {
    private enum Keys: String, CodingKey { case title, status, detail, code, category, errors }

    /// Reads the answer leniently: an `errors` list in a shape this app doesn't know is dropped,
    /// never a reason to lose the title and detail.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(title: try c.decodeIfPresent(String.self, forKey: .title),
                  status: try c.decodeIfPresent(Int.self, forKey: .status),
                  detail: try c.decodeIfPresent(String.self, forKey: .detail),
                  code: try c.decodeIfPresent(String.self, forKey: .code),
                  category: try c.decodeIfPresent(String.self, forKey: .category),
                  errors: try? c.decodeIfPresent([ProblemIssue].self, forKey: .errors))
    }
}


/// Thin client over the canonical Thorbis API (services/api, OpenAPI 3.1, RFC 9457 errors).
@MainActor
final class APIClient: ObservableObject {
    private static let productionOrigin = "https://app.thorbis.com"

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    enum Auth: Equatable {
        case none
        /// Better Auth session cookie held by URLSession's shared cookie storage.
        case session
        /// Loopback-only dev headers accepted by createDevHeaderIdentityResolver.
        case devHeaders(user: String, org: String, roles: String)
    }

    @Published var baseURL: String {
        didSet {
            if baseURL != oldValue {
                ScopedRecordFavorites.shared.retireAPI(origin: Self.normalizedOrigin(oldValue), generation: requestGeneration, savedCopyRevision: savedCopyScopeRevision)
                invalidateRequests()
            }
            #if DEBUG
            if Self.validatedOrigin(baseURL) != nil {
                UserDefaults.standard.set(baseURL, forKey: "thorbis.apiBaseURL")
            }
            #endif
        }
    }
    @Published var auth: Auth = .none
    @Published var displayName = ""

    private let session: URLSession
    @Published private(set) var requestGeneration = UUID()
    /// Reads this sign-in was refused, so a job screen does not ask again on every open.
    private var refusedReads = RefusedReads()
    var onUnauthorized: (() -> Void)?
    /// The company on screen, named on every change (`CompanyMismatch`). Nil while none is open.
    var openOrganization: (id: String, name: String)?
    /// Opens the company on screen again after the server said this sign-in has another one open.
    var onOrganizationChanged: (() async -> CompanyReopening)?
    /// The time zone a company's settings name, or nil when it has none, on every read and save of
    /// them (`CompanyClock`).
    var onCompanyTimeZone: ((_ organizationID: String, _ name: String?) -> Void)?
    /// The oldest app build the server works with, each time an answer names one (`AppUpdateGate`).
    var onMinimumBuild: ((String) -> Void)?

    /// Called when the session's authority changes within one sign-in, so a read refused under
    /// the old capabilities or features is asked again.
    func forgetRefusedReads() { refusedReads.forgetAll() }

    func invalidateRequests() {
        ScopedRecordFavorites.shared.retireAPI(origin: normalizedOrigin, generation: requestGeneration, savedCopyRevision: savedCopyScopeRevision)
        requestGeneration = UUID()
        recentReads = [:]
        if !savedCopyPaths.isEmpty { savedCopyPaths = [:] }
    }

    // MARK: Saved copies and repeat reads (offline + performance pass)

    /// The verified actor and workspace whose saved copies this client reads and writes; nil
    /// while signed out, which turns saved copies off entirely.
    @Published private(set) var savedCopyScopeRevision = UUID()
    var savedCopyScope: String? {
        didSet {
            if savedCopyScope != oldValue {
                ScopedRecordFavorites.shared.retireAPI(origin: normalizedOrigin, generation: requestGeneration, savedCopyRevision: savedCopyScopeRevision)
                savedCopyScopeRevision = UUID()
                recentFailures = []
            }
        }
    }
    /// Set while the session knows there is no signal: kept reads answer from the phone at once
    /// instead of waiting on a request that cannot finish.
    var knownOffline = false
    /// Reads whose answer on screen came from this phone, keyed by path, with when it was saved.
    /// Published only when it changes, so live reads never re-render the app.
    @Published private(set) var savedCopyPaths: [String: Date] = [:]
    /// Called when a saved copy answered for lack of signal, so the session can re-check.
    var onSavedCopyServed: (() -> Void)?
    func savedCopyDate(_ path: String) -> Date? { savedCopyPaths[waiting.asSent(path)] }
    /// Records made on this phone that are still on their way (`FieldOutbox.waitingRecords`): reads
    /// answer with them, and nothing about them is asked of a server that has never seen them.
    var waiting = WaitingRecords()

    /// How many company details this phone has saved. A read of the profile that began before the
    /// last one may still hold the old value, so it is not kept, nor told to the company's clock.
    private(set) var organizationFactSaves = 0
    private var profileRenewal: Task<Void, Never>?

    /// A company detail reached the server, so the profile kept on this phone is out of date. It goes
    /// at once, and is read again for the next time there is no signal. Without an answer there is
    /// no copy, and those screens say they need a connection.
    func organizationFactSaved() {
        organizationFactSaves += 1
        mutationEpoch += 1
        recentReads = [:]
        guard let scope = savedCopyScope, let origin = normalizedOrigin else { return }
        SavedCopyStore.shared.remove(scope: scope, key: SavedCopies.key(origin: origin, path: SavedCopies.organizationProfile, query: []))
        profileRenewal?.cancel()
        profileRenewal = Task { _ = try? await organizationProfile() }
    }

    /// Lets a test wait for that read.
    func waitForProfileRenewal() async { await profileRenewal?.value }

    /// The last few requests that failed for the person signed in, newest first: what a support
    /// report carries. Kept in memory only, and dropped when the person or the company changes.
    private(set) var recentFailures: [RequestFailure] = []

    private func noteFailure(_ method: String, _ path: String, status: Int?, title: String?) {
        let failure = RequestFailure(at: .now, status: status, method: method.uppercased(), path: path, title: title)
        recentFailures = Array(([failure] + recentFailures).prefix(5))
    }

    /// The same GET answered moments ago is reused instead of sent again (switching tabs or
    /// returning to a screen re-runs its loads). Any change sent to the server clears it.
    private struct RecentRead { let response: DataResponse; let at: Date; let epoch: Int; let generation: UUID }
    private var recentReads: [String: RecentRead] = [:]
    private var mutationEpoch = 0
    private static let recentReadWindow: TimeInterval = 10
    /// Reads that decide money, a signature, a permission or a price are never answered from the
    /// recent-read reuse: a re-read there must see the server (a payment taken on the reader or a pay
    /// link, a customer's approval, a stale document being re-checked, an edited price book item).
    private static let freshOnlyReadMarkers = ["/invoices", "/estimates", "/payments", "/pay-link", "/refund",
                                               "/public/", "/billing-schedules", "/closeout", "/price-book",
                                               "/merchant", "/money-availability", "/permission", "/roles",
                                               "/role-members", "/features", "/document"]
    static func reusesRecentRead(_ path: String, query: [URLQueryItem] = []) -> Bool {
        if path == "/v1/query", query.contains(where: { $0.name == "resourceId" && $0.value == "price_book_items" }) { return false }
        return !freshOnlyReadMarkers.contains { path.contains($0) }
    }

    func clearSessionCookies() {
        guard let origin = Self.validatedOrigin(baseURL)?.url,
              let storage = session.configuration.httpCookieStorage else { return }
        storage.cookies(for: origin)?.forEach { storage.deleteCookie($0) }
    }

    init(session: URLSession? = nil, baseURL: String? = nil) {
        let env = ProcessInfo.processInfo.environment
        self.session = session ?? URLSession(configuration: .default, delegate: NoRedirects(), delegateQueue: nil)
        if let baseURL {
            self.baseURL = baseURL
        } else {
            #if DEBUG
            let candidate = env["THORBIS_API_URL"] ?? UserDefaults.standard.string(forKey: "thorbis.apiBaseURL")
            self.baseURL = candidate.flatMap { Self.validatedOrigin($0) == nil ? nil : $0 } ?? Self.productionOrigin
            #else
            self.baseURL = Self.productionOrigin
            #endif
        }
        #if DEBUG
        if env["THORBIS_DEV_LOGIN"] == "1" { useDevIdentity() }
        #endif
    }

    private static func validatedOrigin(_ raw: String) -> URLComponents? {
        guard let components = URLComponents(string: raw),
              let host = components.host?.lowercased(),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }
        if components.scheme == "https", host == "app.thorbis.com", components.port == nil {
            return components
        }
        #if DEBUG
        if components.scheme == "http", ["127.0.0.1", "localhost", "[::1]"].contains(host) {
            return components
        }
        #endif
        return nil
    }

    /// Canonical origin identity, using the same trust rules as every API request.
    static func normalizedOrigin(_ raw: String) -> String? {
        guard var origin = validatedOrigin(raw) else { return nil }
        origin.host = origin.host?.lowercased()
        origin.path = ""
        return origin.string
    }

    var normalizedOrigin: String? { Self.normalizedOrigin(baseURL) }

    var isLoopback: Bool {
        #if DEBUG
        guard let origin = Self.validatedOrigin(baseURL), let host = origin.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "[::1]"].contains(host)
        #else
        return false
        #endif
    }

    func useDevIdentity() {
        #if DEBUG
        guard isLoopback else { auth = .none; return }
        auth = .devHeaders(user: "018f0000-0000-7000-8000-000000000203",
                           org: "018f0000-0000-7000-8000-000000000201",
                           roles: "owner")
        displayName = "Local dev"
        #endif
    }

    func jobs() async throws -> [Job] { try await allPages("/v1/jobs") }
    func job(_ id: String) async throws -> Job {
        guard UUID(uuidString: id) != nil else { throw Problem(title: "Invalid record ID", status: nil, detail: id) }
        return try await send("GET", "/v1/jobs/\(id)")
    }

    /// One path segment taken from a record id, cursor or type. It is refused unless every
    /// character is unreserved (letters, digits, `-._~`) and it is not `.` or `..`, so it can
    /// never add a segment or climb one. It is returned unchanged: URLComponents encodes the
    /// path, and encoding here as well would send `%25` for every `%`.
    nonisolated static func pathSegment(_ raw: String, invalid title: String = "Invalid record ID") throws -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !raw.isEmpty, raw != ".", raw != "..",
              raw.unicodeScalars.allSatisfy({ unreserved.contains($0) })
        else { throw Problem(title: title, status: nil, detail: raw) }
        return raw
    }
    func customers() async throws -> [Customer] { try await allPages("/v1/customers") }
    func createCustomer(name: String) async throws -> Customer {
        try await createCustomer(NewCustomerRequest(name: name))
    }
    func createCustomer(_ request: NewCustomerRequest) async throws -> Customer {
        try await send("POST", "/v1/customers", body: request)
    }
    /// A customer that waited on this phone, with the id it has here as the key.
    func createCustomer(_ customer: NewCustomerPayload, key: String) async throws -> Customer {
        try await send("POST", "/v1/customers", body: customer, idempotencyKey: key)
    }

    struct EmptyResponse: Decodable { init(from decoder: Decoder) throws {} }
    /// Better Auth's error body. `code` and `message` are read strictly, as before; `problem` (the
    /// name rule's reason on a name refusal) leniently, so an odd `problem` never loses the other two.
    private struct AuthError: Decodable {
        let code: String?
        let message: String?
        let problem: String?

        private enum Keys: String, CodingKey { case code, message, problem }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            code = try c.decodeIfPresent(String.self, forKey: .code)
            message = try c.decodeIfPresent(String.self, forKey: .message)
            problem = try? c.decodeIfPresent(String.self, forKey: .problem)
        }
    }

    private static func pageKey<R: Identifiable>(_ record: R) -> AnyHashable { AnyHashable(record.id) }

    func allPages<T: Codable>(_ path: String) async throws -> [T] {
        let generation = requestGeneration
        var all: [T] = []
        var cursor: String?
        var seen: Set<String> = []
        var ids: Set<AnyHashable> = []
        repeat {
            try Task.checkCancellation()
            guard generation == requestGeneration else { throw CancellationError() }
            let page: Items<T> = try await send("GET", path, cursor: cursor)
            // Pages can overlap when a record moves while the list is being read. Keep the first
            // copy of each record so no list ever carries the same id twice.
            for item in page.items {
                if let record = item as? any Identifiable, !ids.insert(Self.pageKey(record)).inserted { continue }
                all.append(item)
            }
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted || cursor.isEmpty {
                throw Problem(title: "Pagination cursor loop", status: nil, detail: "Repeated or empty cursor")
            }
        } while cursor != nil
        return all
    }

    func send<T: Decodable>(_ method: String, _ path: String, queryItems: [URLQueryItem] = [], cursor: String? = nil, authed: Bool = true, requireFresh: Bool = false) async throws -> T {
        // A read this sign-in was already refused (a technician's 403 on the company profile, the
        // roster, a booking call, a customer's history, an invoice's activity) or that this
        // server does not have (the company layout's 404) is not asked for again this session.
        let scope = requestGeneration
        if method == "GET", refusedReads.isRefused(path, scope: scope) {
            throw Problem(title: "Not available", status: 403, detail: "This sign-in can\u{2019}t read that.")
        }
        do {
            let response = try await sendData(method, path, body: Optional<String>.none, queryItems: queryItems,
                                              cursor: cursor, authed: authed, requireFresh: requireFresh)
            return try decodeResponse(response)
        } catch let problem as Problem {
            if method == "GET" { refusedReads.note(path, status: problem.status, scope: scope) }
            throw problem
        }
    }

    func sendWithProvenance<T: Decodable>(_ path: String, cursor: String? = nil, requireFresh: Bool = false,
                                           saveIfCurrent: @MainActor () -> Bool = { true }) async throws -> APIRead<T> {
        let response = try await sendData("GET", path, body: Optional<String>.none, cursor: cursor, requireFresh: requireFresh, saveIfCurrent: saveIfCurrent)
        return APIRead(value: try decodeResponse(response), provenance: response.provenance)
    }

    /// Capability is valid only for this fresh, authorized response and its authority scope.
    func customerConditionalRead(_ id: String) async throws -> CustomerConditionalRead {
        guard UUID(uuidString: id) != nil else { throw Problem(title: "Invalid record ID", status: nil, detail: id) }
        let response = try await sendData("GET", "/v1/customers/\(id)", body: Optional<String>.none, requireFresh: true)
        guard response.provenance.generation == requestGeneration,
              response.provenance.savedCopyScopeRevision == savedCopyScopeRevision,
              response.provenance.savedCopyScope == savedCopyScope else { throw CancellationError() }
        return CustomerConditionalRead(value: try decodeResponse(response), provenance: response.provenance,
            supportsConditionalWrites: response.provenance.source == .urlSession(cacheBypassed: true) && response.conditionalWritesHeader == "1")
    }

    /// - Parameter idempotencyKey: sent as `Idempotency-Key`, so a repeat of this try gets the first
    ///   answer (`NewRecordKey`). A server that doesn't know the header ignores it.
    func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?, queryItems: [URLQueryItem] = [], cursor: String? = nil, authed: Bool = true, idempotencyKey: String? = nil, excludesAutomaticTaxLines: Bool = false) async throws -> T {
        let response = try await sendData(method, path, body: body, queryItems: queryItems, cursor: cursor, authed: authed,
                                          idempotencyKey: idempotencyKey, excludesAutomaticTaxLines: excludesAutomaticTaxLines)
        return try decodeResponse(response)
    }

    func sendWithStatus<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?) async throws -> (value: T, status: Int) {
        let response = try await sendData(method, path, body: body)
        return (try decodeResponse(response), response.status)
    }

    private func decodeResponse<T: Decodable>(_ response: DataResponse) throws -> T {
        if response.data.isEmpty, let empty = try? JSONDecoder().decode(T.self, from: Data("{}".utf8)) { return empty }
        do { return try JSONDecoder().decode(T.self, from: response.data) }
        catch { throw Problem(title: "Invalid API response", status: response.status, detail: nil) }
    }

    func sendPublic<T: Decodable>(_ method: String, _ path: String) async throws -> T {
        let response = try await sendData(method, path, body: Optional<String>.none, authed: false, handleCookies: false)
        do { return try JSONDecoder().decode(T.self, from: response.data) }
        catch { throw Problem(title: "Invalid API response", status: response.status, detail: nil) }
    }

    func sendPublic<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B) async throws -> T {
        let response = try await sendData(method, path, body: body, authed: false, handleCookies: false)
        do { return try JSONDecoder().decode(T.self, from: response.data) }
        catch { throw Problem(title: "Invalid API response", status: response.status, detail: nil) }
    }

    /// The live line (`LiveChanges`): opens it and gives the server's lines as they come. The server
    /// keeps it open, so it has a long time limit of its own and nothing is kept or reused.
    func liveChanges(since: String?) async throws -> AsyncThrowingStream<String, Error> {
        guard var origin = Self.validatedOrigin(baseURL) else { throw Problem(title: "Bad API URL", status: nil, detail: nil) }
        origin.path = "/v1/live/changes"
        origin.queryItems = since.map { [URLQueryItem(name: "since", value: $0)] }
        // As in `sendData`: the API reads a bare "+" as a space.
        origin.percentEncodedQuery = origin.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = origin.url else { throw Problem(title: "Bad API URL", status: nil, detail: nil) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "GET"
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        // A compressed answer could be held back until there is enough of it to unpack.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        #if DEBUG
        if isLoopback, case let .devHeaders(user, org, roles) = auth {
            request.setValue(user, forHTTPHeaderField: "x-thorbis-user")
            request.setValue(org, forHTTPHeaderField: "x-thorbis-org")
            request.setValue(roles, forHTTPHeaderField: "x-thorbis-roles")
        }
        #endif
        let generation = requestGeneration
        let (bytes, response) = try await session.bytes(for: request)
        guard generation == requestGeneration, let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw CancellationError()
        }
        // A 401 only stops the line: the next ordinary request handles the sign-in.
        guard http.statusCode == 200 else {
            bytes.task.cancel()
            throw LiveRefusal(status: http.statusCode,
                              retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) })
        }
        return AsyncThrowingStream<String, Error> { continuation in
            // Off the main actor: the bytes come one by one.
            let reader = Task.detached {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                bytes.task.cancel()
            }
        }
    }

    /// Something changed on the server without a request from this phone, so a read from moments ago
    /// is not reused.
    func serverChanged() {
        mutationEpoch += 1
        recentReads = [:]
    }

    /// Read a single authorized historical photo without materializing an unbounded response.
    func legacyJobPhotoData(_ photo: JobPhotoRecord, organizationID: String, jobID: String) async throws -> Data {
        let maxBytes = 15 * 1024 * 1024
        let allowed = Set(["image/jpeg", "image/png", "image/webp", "image/heic"])
        guard photo.organizationId == organizationID, photo.jobId == jobID,
              UUID(uuidString: organizationID) != nil, UUID(uuidString: jobID) != nil,
              UUID(uuidString: photo.id) != nil, allowed.contains(photo.contentType),
              (1...maxBytes).contains(photo.byteSize),
              var origin = Self.validatedOrigin(baseURL) else {
            throw Problem(title: "Invalid photo", status: nil, detail: "The photo metadata is not supported.")
        }
        origin.path = "/v1/jobs/\(jobID)/photos/\(photo.id)"
        guard let url = origin.url else { throw Problem(title: "Bad API URL", status: nil, detail: nil) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue(photo.contentType, forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        #if DEBUG
        if isLoopback, case let .devHeaders(user, org, roles) = auth {
            request.setValue(user, forHTTPHeaderField: "x-thorbis-user")
            request.setValue(org, forHTTPHeaderField: "x-thorbis-org")
            request.setValue(roles, forHTTPHeaderField: "x-thorbis-roles")
        }
        #endif
        let generation = requestGeneration
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard generation == requestGeneration else { throw CancellationError() }
            guard let http = response as? HTTPURLResponse else {
                throw Problem(title: "Invalid photo", status: nil, detail: "The server response was invalid.")
            }
            if http.statusCode == 401 { onUnauthorized?() }
            guard (200..<300).contains(http.statusCode) else {
                throw Problem(title: "Photo unavailable", status: http.statusCode, detail: "Try again when the photo is available.")
            }
            let actualType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased().split(separator: ";").first.map(String.init)
            guard actualType == photo.contentType,
                  response.expectedContentLength < 0 || response.expectedContentLength == Int64(photo.byteSize) else {
                throw Problem(title: "Invalid photo", status: http.statusCode, detail: "The photo response did not match its metadata.")
            }
            let data = try await Self.readLegacyPhotoBytes(bytes, expectedSize: photo.byteSize, status: http.statusCode) { [weak self] in
                await self?.requestGeneration == generation
            }
            try Task.checkCancellation()
            guard generation == requestGeneration else { throw CancellationError() }
            guard data.count == photo.byteSize else {
                throw Problem(title: "Invalid photo", status: http.statusCode, detail: "The photo response was incomplete.")
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem(title: "Photo unavailable", status: nil, detail: error.localizedDescription)
        }
    }

    // AsyncBytes yields individual bytes. Buffer them on the generic executor so a
    // large photo does not monopolize the main actor; check the actor-owned session
    // generation periodically and again before returning the result to the caller.
    nonisolated private static func readLegacyPhotoBytes(
        _ bytes: URLSession.AsyncBytes, expectedSize: Int, status: Int,
        isCurrent: @Sendable () async -> Bool
    ) async throws -> Data {
        var data = Data()
        data.reserveCapacity(expectedSize)
        for try await byte in bytes {
            guard data.count < expectedSize else {
                throw Problem(title: "Invalid photo", status: status, detail: "The photo response exceeded its declared size.")
            }
            data.append(byte)
            if data.count.isMultiple(of: 8192) {
                try Task.checkCancellation()
                guard await isCurrent() else { throw CancellationError() }
            }
        }
        return data
    }

    func documentData(_ path: String) async throws -> Data {
        let response = try await sendData("GET", path, body: Optional<String>.none, accept: "application/pdf")
        guard response.contentType?.lowercased().split(separator: ";").first == "application/pdf",
              response.data.starts(with: Data("%PDF-".utf8)), response.data.count <= 50 * 1024 * 1024 else {
            throw Problem(title: "Invalid document", status: response.status, detail: "The server did not return a supported PDF.")
        }
        return response.data
    }

    /// A server-rendered Excel workbook (`/v1/reports/*.xlsx`), checked to be a zip before it is saved.
    func spreadsheetData(_ path: String) async throws -> Data {
        let mime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        let response = try await sendData("GET", path, body: Optional<String>.none, accept: mime)
        guard response.contentType?.lowercased().split(separator: ";").first.map(String.init) == mime,
              response.data.starts(with: Data("PK".utf8)), response.data.count <= 50 * 1024 * 1024 else {
            throw Problem(title: "Invalid spreadsheet", status: response.status, detail: "The server did not return an Excel file.")
        }
        return response.data
    }

    /// A call recording (JS-05): only the server's own calls route, only audio, at most 50 MB.
    func audioData(_ path: String) async throws -> Data {
        guard path.range(of: #"^/v1/calls/[0-9A-Fa-f-]{36}/recording$"#, options: .regularExpression) != nil else {
            throw Problem(title: "Invalid recording", status: nil, detail: path)
        }
        let response = try await sendData("GET", path, body: Optional<String>.none, accept: "audio/mpeg")
        guard response.contentType?.lowercased().hasPrefix("audio/") == true, !response.data.isEmpty,
              response.data.count <= 50 * 1024 * 1024 else {
            throw Problem(title: "Invalid recording", status: response.status, detail: "The server did not return audio.")
        }
        return response.data
    }

    /// Uploads the company logo as the raw image body (`POST /v1/organization/logo`).
    func uploadLogo(_ image: Data, contentType: String) async throws {
        _ = try await sendData("POST", "/v1/organization/logo", body: Optional<String>.none, raw: (image, contentType))
    }

    /// The company logo's bytes: only an image, at most 1 MB. nil when none was uploaded.
    func logoData() async throws -> Data? {
        do {
            let response = try await sendData("GET", "/v1/organization/logo", body: Optional<String>.none, accept: "image/*")
            guard response.contentType?.lowercased().hasPrefix("image/") == true, !response.data.isEmpty,
                  response.data.count <= 1024 * 1024 else {
                throw Problem(title: "Invalid logo", status: response.status, detail: "The server did not return an image.")
            }
            return response.data
        } catch let problem as Problem where problem.status == 404 {
            return nil
        }
    }

    private struct DataResponse {
        var data: Data
        let status: Int
        let contentType: String?
        let provenance: APIReadProvenance
        var conditionalWritesHeader: String? = nil
    }

    private func sendData<B: Encodable>(_ method: String, _ path: String, body: B?, queryItems: [URLQueryItem] = [], cursor: String? = nil, authed: Bool = true, accept: String = "application/json", handleCookies: Bool = true, requireFresh: Bool = false, raw: (data: Data, contentType: String)? = nil, idempotencyKey: String? = nil, excludesAutomaticTaxLines: Bool = false, saveIfCurrent: @MainActor () -> Bool = { true }) async throws -> DataResponse {
        let generation = requestGeneration
        guard var origin = Self.validatedOrigin(baseURL), path.hasPrefix("/"), !path.hasPrefix("//") else {
            throw Problem(title: "Bad API URL", status: nil, detail: nil)
        }
        // Records this phone still has to send, and those the server keeps under another id
        // (`WaitingRecords`). Both are empty nearly always, and then nothing here changes a thing.
        let waiting = waiting
        var sentBody = raw == nil ? try body.map { try JSONEncoder().encode($0) } : nil
        let askedPath = path
        let askedText = waiting.sentAs.isEmpty ? "" : ([path] + queryItems.compactMap(\.value) + [sentBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""]).joined(separator: "\n")
        let path = waiting.asSent(path)
        let queryItems = waiting.sentAs.isEmpty ? queryItems : queryItems.map { URLQueryItem(name: $0.name, value: $0.value.map(waiting.asSent)) }
        if !waiting.sentAs.isEmpty, let text = sentBody.flatMap({ String(data: $0, encoding: .utf8) }) { sentBody = Data(waiting.asSent(text).utf8) }
        /// The answer as the screen that asked gets it.
        func shown(_ response: DataResponse) -> DataResponse {
            guard !waiting.isEmpty, authed, accept == "application/json", !requireFresh || !waiting.sentAs.isEmpty else { return response }
            var response = response
            if method.uppercased() == "GET", !requireFresh { response.data = waiting.adding(to: response.data, path, query: queryItems, cursor: cursor) }
            response.data = waiting.asAsked(response.data, asked: askedText)
            return response
        }
        origin.path = ""
        guard let requestOrigin = origin.url?.absoluteString else {
            throw Problem(title: "Bad API URL", status: nil, detail: nil)
        }
        origin.path = path
        let requestQueryItems = queryItems + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
        origin.queryItems = requestQueryItems.isEmpty ? nil : requestQueryItems
        // URLComponents leaves "+" as it is in a query value, and the API reads a bare "+" as a
        // space. Send it encoded, the way the web app does.
        origin.percentEncodedQuery = origin.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = origin.url else { throw Problem(title: "Bad API URL", status: nil, detail: nil) }
        let freshRead = requireFresh || (SavedCopies.liveOnly && method.uppercased() == "GET")
        var req = URLRequest(url: url, cachePolicy: freshRead ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)
        if freshRead { req.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
        req.httpMethod = method
        let isGET = method.uppercased() == "GET"
        if !isGET, !["HEAD", "OPTIONS"].contains(method.uppercased()) {
            // Anything sent to the server may change what a read returns.
            mutationEpoch += 1
            recentReads = [:]
        }
        let pageQuery = requestQueryItems.filter { $0.name != "cursor" }
        let isJSONRead = isGET && authed && body == nil && accept == "application/json" && !requireFresh
        let readKey = isJSONRead ? SavedCopies.key(origin: requestOrigin, path: path, query: requestQueryItems) : nil
        let epoch = mutationEpoch
        let factSaves = organizationFactSaves
        let copyScope = savedCopyScope
        let copyScopeRevision = savedCopyScopeRevision
        func provenance(_ source: APIReadProvenance.Source) -> APIReadProvenance {
            APIReadProvenance(origin: requestOrigin, savedCopyScope: copyScope, savedCopyScopeRevision: copyScopeRevision, generation: generation,
                              path: askedPath, cursor: cursor, source: source)
        }
        // A record that is only on this phone never reaches the server.
        if authed, let answer = waiting.answer(method.uppercased(), path, query: queryItems, fresh: requireFresh, body: sentBody) {
            switch answer {
            case .refused(let problem):
                throw problem
            case .saved(let data, let made):
                guard accept == "application/json" else { throw WaitingRecords.notSent }
                if savedCopyPaths[path] != made { savedCopyPaths[path] = made }
                PerfProbe.request(method, path, note: "waiting here")
                return shown(DataResponse(data: data, status: 200, contentType: "application/json", provenance: provenance(.savedCopy(made))))
            }
        }
        let reuseKey = readKey.flatMap { Self.reusesRecentRead(path, query: requestQueryItems) ? $0 : nil }
        if let reuseKey, !SavedCopies.liveOnly, let recent = recentReads[reuseKey], recent.epoch == epoch,
           recent.generation == generation, Date().timeIntervalSince(recent.at) < Self.recentReadWindow {
            PerfProbe.request(method, path, note: "reused")
            let original = recent.response.provenance
            let reused = APIReadProvenance(origin: original.origin, savedCopyScope: original.savedCopyScope, savedCopyScopeRevision: original.savedCopyScopeRevision,
                                           generation: original.generation, path: original.path,
                                           cursor: original.cursor, source: .recentResponse)
            return shown(DataResponse(data: recent.response.data, status: recent.response.status,
                                      contentType: recent.response.contentType, provenance: reused))
        }
        let keptKey = isJSONRead && copyScope != nil && SavedCopies.isKept(path, query: pageQuery) ? readKey : nil
        func savedCopy() -> DataResponse? {
            guard !SavedCopies.liveOnly, let copyScope, let keptKey, generation == requestGeneration, savedCopyScope == copyScope,
                  let copy = SavedCopyStore.shared.read(scope: copyScope, key: keptKey) else { return nil }
            if savedCopyPaths[path] != copy.savedAt { savedCopyPaths[path] = copy.savedAt }
            PerfProbe.request(method, path, note: "saved copy")
            return DataResponse(data: copy.data, status: 200, contentType: "application/json",
                                provenance: provenance(.savedCopy(copy.savedAt)))
        }
        if keptKey != nil, knownOffline, !SavedCopies.liveOnly, let copy = savedCopy() { return shown(copy) }
        if let copyScope, let keptKey, SavedCopyStore.shared.exists(scope: copyScope, key: keptKey) {
            // A weak signal should not hold the screen for a minute when a copy is on the phone.
            req.timeoutInterval = 15
        }
        req.httpShouldHandleCookies = handleCookies
        req.setValue(accept, forHTTPHeaderField: "accept")
        // URLSession does not supply the browser Origin required for cookie-backed mutations.
        if !["GET", "HEAD", "OPTIONS"].contains(method.uppercased()) {
            req.setValue(requestOrigin, forHTTPHeaderField: "Origin")
            // Queued work names its company in each command, and public pages belong to no company.
            if authed, path.hasPrefix("/v1/"), path != "/v1/commands", !path.hasPrefix("/v1/public/"), let openOrganization {
                req.setValue(openOrganization.id, forHTTPHeaderField: CompanyMismatch.header)
            }
        }
        if let idempotencyKey { req.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        if let raw {
            req.setValue(raw.contentType, forHTTPHeaderField: "content-type")
            req.httpBody = raw.data
        } else if let sentBody {
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            // Older phones can send the server's tax back as a charge. A real filing fee
            // can have the same name and amount, so say when we've already left tax out.
            if authed, method == "POST", excludesAutomaticTaxLines {
                req.setValue("excluded", forHTTPHeaderField: "X-Thorbis-Automatic-Tax-Lines")
            }
            req.httpBody = sentBody
        }
        #if DEBUG
        if authed, isLoopback, case let .devHeaders(user, org, roles) = auth {
            req.setValue(user, forHTTPHeaderField: "x-thorbis-user")
            req.setValue(org, forHTTPHeaderField: "x-thorbis-org")
            req.setValue(roles, forHTTPHeaderField: "x-thorbis-roles")
        }
        #endif
        PerfProbe.request(method, path)
        var (data, resp): (Data, URLResponse)
        do { (data, resp) = try await session.data(for: req) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch {
            let offline: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                                               .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff]
            if let urlError = error as? URLError, offline.contains(urlError.code), keptKey != nil, let copy = savedCopy() {
                onSavedCopyServed?()
                return shown(copy)
            }
            // A change says plainly that it needs signal; changes that can wait are kept by their
            // screens (FieldOutbox, PendingMediaStore) before this message is ever shown.
            let detail = (error as? URLError).map { offline.contains($0.code) } == true
                ? (isGET ? "No connection. Check your signal and try again." : "This needs a connection. Try again when you have signal.")
                : error.localizedDescription
            noteFailure(method, path, status: nil, title: nil)
            throw Problem(title: "Network error", status: nil, detail: detail,
                          neverSent: (error as? URLError)?.code.neverLeavesThePhone == true, transportFailure: true)
        }
        try Task.checkCancellation()
        guard generation == requestGeneration else { throw CancellationError() }
        if req.value(forHTTPHeaderField: CompanyMismatch.header) != nil,
           CompanyMismatch.isRefusal(data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0) {
            // The server looks at that before it reads or writes anything, so once the company on
            // screen is open again the very same change is sent once more.
            try await openCompanyAgain(generation: generation)
            do { (data, resp) = try await session.data(for: req) }
            catch let error as URLError where error.code != .cancelled {
                throw Problem(title: "Network error", status: nil, detail: "This needs a connection. Try again when you have signal.",
                              neverSent: error.code.neverLeavesThePhone, transportFailure: true)
            } catch { throw CancellationError() }
            guard generation == requestGeneration else { throw CancellationError() }
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if path.hasPrefix("/v1/"), let minimum = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: AppUpdateGate.header) {
            onMinimumBuild?(minimum)
        }
        if code == 401, authed { onUnauthorized?() }
        guard (200..<300).contains(code) else {
            noteFailure(method, path, status: code, title: (try? JSONDecoder().decode(Problem.self, from: data))?.title)
            if let decoded = try? JSONDecoder().decode(Problem.self, from: data),
               decoded.title != nil || decoded.detail != nil {
                if decoded.code == CompanyMismatch.code { throw CompanyMismatch.problem(company: openOrganization?.name) }
                throw Problem(title: decoded.title, status: code, detail: decoded.detail, code: decoded.code, category: decoded.category, errors: decoded.errors)
            }
            if let decoded = try? JSONDecoder().decode(AuthError.self, from: data),
               decoded.code != nil || decoded.message != nil {
                // A name refusal keeps its code and the name rule's problem, so the form can show
                // the problem under the name field. Every other answer is thrown as before.
                let nameRefusal = decoded.code.map(NameKind.isRefusalCode) ?? false
                throw Problem(title: decoded.code, status: code, detail: decoded.message,
                              code: nameRefusal ? decoded.code : nil,
                              refusedNameProblem: nameRefusal ? decoded.problem : nil)
            }
            throw Problem(title: "HTTP \(code)", status: code, detail: nil)
        }
        let response = DataResponse(data: data, status: code, contentType: (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
                                    provenance: provenance(.urlSession(cacheBypassed: freshRead)),
                                    conditionalWritesHeader: (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Thorbis-Customer-Conditional-Writes"))
        if let reuseKey, mutationEpoch == epoch, savedCopyScopeRevision == copyScopeRevision, saveIfCurrent() {
            recentReads[reuseKey] = RecentRead(response: response, at: Date(), epoch: epoch, generation: generation)
            if recentReads.count > 200 { recentReads = recentReads.filter { Date().timeIntervalSince($0.value.at) < Self.recentReadWindow } }
        }
        if savedCopyScopeRevision == copyScopeRevision, saveIfCurrent(), savedCopyPaths[path] != nil { savedCopyPaths[path] = nil }
        if let copyScope, let keptKey, savedCopyScope == copyScope, savedCopyScopeRevision == copyScopeRevision, saveIfCurrent(), code == 200,
           path != SavedCopies.organizationProfile || factSaves == organizationFactSaves,
           response.contentType?.lowercased().hasPrefix("application/json") != false {
            SavedCopyStore.shared.write(data, scope: copyScope, key: keptKey)
        }
        return shown(response)
    }

    /// The server refused a change because this sign-in has another company open. Returns once the
    /// company on screen is open again, and throws what to say when it could not be.
    private func openCompanyAgain(generation: UUID) async throws {
        let outcome = await reopenOrganization()
        guard generation == requestGeneration else { throw CancellationError() }
        switch outcome {
        case .opened: return
        case .moved: throw CancellationError()
        case .unanswered(let company): throw CompanyMismatch.problem(company: company)
        case .noSignal:
            throw Problem(title: "Network error", status: nil, detail: "This needs a connection. Try again when you have signal.",
                          neverSent: true, transportFailure: true)
        }
    }

    /// Queued work asks for this too: the command route answers a wrong company one command at a time.
    func reopenOrganization() async -> CompanyReopening {
        await onOrganizationChanged?() ?? .unanswered(company: openOrganization?.name ?? "your company")
    }
}

extension String {
    /// Sentence case, like every other label: "In progress", not "In Progress".
    var statusLabel: String {
        let words = replacingOccurrences(of: "_", with: " ").lowercased()
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

func relativeDay(_ iso: String?) -> String {
    guard let iso, let d = JobFiltering.isoFractional.date(from: iso) else { return "" }
    let r = RelativeDateTimeFormatter(); r.unitsStyle = .short
    return r.localizedString(for: d, relativeTo: Date())
}
