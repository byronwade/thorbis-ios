import Foundation
import SwiftUI

/// `GET /v1/reports/scorecard` (Thorbis-TanStack composition/scorecard.ts, BYR-1565).
/// Money is integer minor units. A number the caller can't see is null, never zero (TG-13).
struct Scorecard: Codable, Equatable {
    struct Person: Codable, Equatable, Identifiable {
        let userId: String
        let sold: Int?
        let collected: Int?
        let invoices: Int?
        let averageTicket: Int?
        let jobsDone: Int
        let estimatesPresented: Int?
        let estimatesApproved: Int?
        let closeRateBps: Int?
        /// The period's Sold goal (TG-03, TG-07); nil with no goal or when not asked for.
        var goal: Int? = nil
        var id: String { userId }
    }
    /// What makes up this person's own numbers, so each opens exactly its list (TG-19).
    struct Sources: Codable, Equatable {
        let invoiceIds: [String]
        let jobIds: [String]
        let estimateIds: [String]
        let truncated: Bool
    }
    /// Rank and percent of goal only; never anyone's dollars (TG-09, TG-10).
    struct LeaderboardRow: Codable, Equatable, Identifiable {
        let rank: Int
        let userId: String
        let displayName: String
        let percentOfGoalBps: Int
        let me: Bool
        var id: String { userId }
    }
    let generatedAt: String
    let reportVersion: Int
    let from: String
    let to: String
    let currency: String
    let me: Person
    let people: [Person]
    let truncated: Bool
    var sources: Sources? = nil
    /// Nil while the owner has the leaderboard off (TG-09).
    var leaderboard: [LeaderboardRow]? = nil
}

/// The goal line under the hero: "of $10,000 · 82%" (TG-03). Nil with no goal.
enum ScorecardGoal {
    static func percent(_ bps: Int) -> String { "\(bps / 100)%" }

    static func line(sold: Int?, goal: Int?, currency: String) -> String? {
        guard let sold, let goal, goal > 0 else { return nil }
        return "of \(money(goal, currency: currency)) · \(percent(sold * 10_000 / goal))"
    }

    /// Today's summary row (TG-19): "This week · $8,240 of $10,000", or "… sold" with no goal.
    static func todayRow(sold: Int, goal: Int?, currency: String) -> String {
        if let goal, goal > 0 {
            return "This week · \(money(sold, currency: currency)) of \(money(goal, currency: currency))"
        }
        return "This week · \(money(sold, currency: currency)) sold"
    }
}

/// design.thorbis.com/team-goals TG-04: Today / Week / Month, weeks start Monday in local time.
enum ScorecardPeriod: String, CaseIterable, Codable {
    case today = "Today", week = "Week", month = "Month"

    /// [start, now) for the period, in the given calendar's time zone.
    func range(now: Date, calendar base: Calendar = .current) -> (from: Date, to: Date) {
        var calendar = base
        calendar.firstWeekday = 2
        let start: Date
        switch self {
        case .today: start = calendar.startOfDay(for: now)
        case .week: start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        case .month: start = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
        }
        return (start, now)
    }

    /// Days the period's goal covers (TG-07): a week is 7, a month its own days. Today has no goal.
    func goalDays(now: Date, calendar base: Calendar = .current) -> Int? {
        switch self {
        case .today: return nil
        case .week: return 7
        case .month: return base.range(of: .day, in: .month, for: now)?.count
        }
    }

    /// The period in words under the hero: "Mon Oct 26 – today".
    func label(now: Date, calendar: Calendar = .current) -> String {
        let (from, _) = range(now: now, calendar: calendar)
        switch self {
        case .today: return "Today"
        case .week: return "\(from.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) – today"
        case .month: return now.formatted(.dateTime.month(.wide).year())
        }
    }
}

extension APIClient {
    func scorecard(_ period: ScorecardPeriod, now: Date = Date()) async throws -> Scorecard {
        let (from, to) = period.range(now: now)
        let iso = ThorbisAPICoding.makeISO8601Formatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var items = [
            URLQueryItem(name: "from", value: iso.string(from: from)),
            URLQueryItem(name: "to", value: iso.string(from: to)),
        ]
        if let days = period.goalDays(now: now) { items.append(URLQueryItem(name: "goalDays", value: String(days))) }
        return try await send("GET", "/v1/reports/scorecard", queryItems: items)
    }
}

/// TG-14: the last scorecard this phone loaded, per person, company and period, shown "As of"
/// when offline. Never derived from queued changes. Production stores entries in protected
/// Application Support files instead of UserDefaults; `init(defaults:)` remains for unit tests.
struct ScorecardCache {
    private let defaults: UserDefaults?
    private let directory: URL

    init(directory: URL? = nil) {
        self.defaults = nil
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = base.appendingPathComponent("ScorecardCache", isDirectory: true)
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = base.appendingPathComponent("ScorecardCache", isDirectory: true)
    }

    private struct Entry: Codable { let card: Scorecard; let savedAt: Date }

    private static let keyPrefix = "thorbis.scorecard.v1."

    private func key(_ user: String, _ org: String, _ period: ScorecardPeriod) -> String {
        "\(Self.keyPrefix)\(org).\(user).\(period.rawValue)"
    }

    private func fileURL(_ user: String, _ org: String, _ period: ScorecardPeriod) -> URL {
        let raw = "\(org)_\(user)_\(period.rawValue)"
        let safe = raw.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directory.appendingPathComponent("\(safe).json")
    }

    func save(_ card: Scorecard, user: String, org: String, period: ScorecardPeriod, at date: Date = Date()) {
        guard let data = try? JSONEncoder().encode(Entry(card: card, savedAt: date)) else { return }
        if let defaults {
            defaults.set(data, forKey: key(user, org, period))
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(user, org, period),
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(user: String, org: String, period: ScorecardPeriod) {
        if let defaults {
            defaults.removeObject(forKey: key(user, org, period))
            return
        }
        try? FileManager.default.removeItem(at: fileURL(user, org, period))
    }

    func load(user: String, org: String, period: ScorecardPeriod) -> (card: Scorecard, savedAt: Date)? {
        let data: Data?
        if let defaults {
            data = defaults.data(forKey: key(user, org, period))
        } else {
            data = try? Data(contentsOf: fileURL(user, org, period))
        }
        guard let data, let entry = try? ThorbisAPICoding.makeDecoder().decode(Entry.self, from: data) else { return nil }
        return (entry.card, entry.savedAt)
    }

    /// Removes all cached scorecards from protected disk storage and any legacy UserDefaults keys.
    static func clearAll(directory: URL? = nil, defaults: UserDefaults = .standard) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ScorecardCache", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

/// A list opened from the scorecard, filtered to exactly the records behind one number (TG-19).
/// The title names the filter at the top: "Your invoices · This week".
struct RecordFilter: Hashable {
    let ids: [String]
    let title: String
}

extension ScorecardPeriod {
    /// "This week", "This month", "Today": the period as the filtered list's title names it.
    var filterLabel: String {
        switch self {
        case .today: "Today"
        case .week: "This week"
        case .month: "This month"
        }
    }
}

/// A scorecard filter can stay on screen when a user's access changes in place.
struct RecordListKey: Equatable {
    let filter: RecordFilter?
    let revision: UUID
}

/// Loads records one by one for a filtered list. A technician's invoice list is scoped to their
/// jobs, so reading each id is the one read that always answers; offline it uses what this phone
/// saved. Ids that can't be read are skipped and counted. Once the connection drops it stops
/// asking and uses the saved copies for the rest.
@MainActor
enum FilteredRecords {
    static func load<T>(_ ids: [String], isCurrent: () -> Bool,
                        fetch: (String) async throws -> T, cached: (String) -> T? = { _ in nil },
                        save: ((T) -> Void)? = nil) async -> (records: [T], missing: Int)? {
        var records: [T] = []
        var missing = 0
        var offline = false
        var liveCount = 0
        // Cancellation retires the whole batch. It is not a reason to open a saved copy.
        for id in ids {
            guard !Task.isCancelled, isCurrent() else { return nil }
            if !offline {
                do {
                    let row = try await fetch(id)
                    guard !Task.isCancelled, isCurrent() else { return nil }
                    records.append(row)
                    liveCount += 1
                    continue
                } catch is CancellationError { return nil }
                catch { offline = error.isConnectivityFailure }
            }
            guard !Task.isCancelled, isCurrent() else { return nil }
            if offline, let row = cached(id) { records.append(row) } else { missing += 1 }
        }
        guard !Task.isCancelled, isCurrent() else { return nil }
        // Once offline we never resume fetching, so only the prefix came from a successful read.
        if let save { for row in records.prefix(liveCount) { save(row) } }
        return (records, missing)
    }
}

/// The filter's name and one tap to clear it, at the top of a filtered list (TG-19). Paper P2
/// draws a chosen filter as a brand-surface chip with a brand rim and 15 Semibold brand text;
/// the way back out is 16 Medium brand text.
struct RecordFilterBar: View {
    let filter: RecordFilter
    let missing: Int
    let clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(filter.title).paperButton(.compact, tone: .quiet)
                    .overlay(Capsule().strokeBorder(Theme.brand, lineWidth: 1.5))
                Spacer(minLength: 8)
                Button(action: clear) {
                    Text("Show all").font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.brandText)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
            if missing > 0 {
                Text(missing == 1 ? "1 record isn't on this phone yet." : "\(missing) records aren't on this phone yet.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 4)
            }
        }
        .frame(minHeight: 44)
        // 16 from the screen edges, like the search field and the cards under it.
        .padding(.horizontal, PaperCardMetrics.margin).padding(.vertical, 6)
    }
}

/// Jobs done, opened from the scorecard: the jobs counted, as the schedule draws them.
struct FilteredJobsView: View {
    let filter: RecordFilter
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @State private var activeLoad: SessionRead?
    /// Jobs read by id because they aren't in the schedule this phone holds (older weeks).
    @State private var fetched: [String: Job] = [:]

    private var jobs: [Job] {
        guard session.can("job.view", feature: "jobs") else { return [] }
        let held = store.workspaceRevision == session.authorityRevision ? store.jobs : []
        let byID = Dictionary(held.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = activeLoad?.isCurrent(session) == true
        return filter.ids.compactMap { byID[$0] ?? (current ? fetched[$0] : nil) }
    }

    /// The schedule answers most ids; the rest are read one by one, and offline they stay counted
    /// as not on this phone.
    private func load() async {
        guard !Task.isCancelled else { return }
        if activeLoad?.isCurrent(session) != true { fetched = [:] }
        let request = SessionRead(session)
        activeLoad = request
        guard session.can("job.view", feature: "jobs") else { return }
        let held = Set(store.workspaceRevision == request.revision ? store.jobs.map(\.id) : [])
        let needed = filter.ids.filter { !held.contains($0) && fetched[$0] == nil }
        guard !needed.isEmpty else { return }
        let result = await FilteredRecords.load(needed, isCurrent: { request.mayPublish(session, latest: activeLoad) },
                                                fetch: { try await api.job($0) })
        guard let result, request.mayPublish(session, latest: activeLoad) else { return }
        for job in result.records { fetched[job.id] = job }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // The one pushed-page header: the title on the page, not in the bar.
                PaperPageTitle(title: "Jobs done", subtitle: filter.title)
                VStack(alignment: .leading, spacing: 4) {
                    let missing = filter.ids.count - jobs.count
                    if missing > 0 {
                        Text(missing == 1 ? "1 job isn't on this phone yet." : "\(missing) jobs aren't on this phone yet.")
                            .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, Theme.gutter).padding(.vertical, 6)
                ForEach(jobs) { job in
                    ScheduleCompactRow(job: job, customer: store.customerName(job.customerId), timeStyle: .time)
                }
                if filter.ids.isEmpty {
                    PaperEmptyState(symbol: "checkmark.circle", title: "No jobs done yet", message: "Jobs you complete in this period appear here.")
                        .padding(.horizontal, Theme.gutter)
                }
            }
            .padding(.bottom, 24)
        }
        .background(Theme.canvas)
        .task(id: RecordListKey(filter: filter, revision: session.authorityRevision)) { await load() }
        .refreshable { await load() }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}
