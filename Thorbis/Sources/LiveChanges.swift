import SwiftUI

// Live changes: one open line to the server for the whole app (`GET /v1/live/changes`). A change
// made anywhere shows on every open screen in about a second, with no pull to refresh.
//
// The line says WHAT changed, never the new facts: each screen reads its own records again, through
// the same routes and the same permissions as before. A screen joins in with `.liveRefreshable`.

// MARK: - What the line says

/// The kinds of record the server names. A kind this version does not know is ignored.
enum LiveChangeType: String, CaseIterable, Sendable {
    case job, customer, estimate, invoice, payment, team, company, access
    case priceBook = "price_book"
}

/// One entry of a "changes" line.
struct LiveChange: Equatable, Sendable {
    let key: String
    let type: LiveChangeType
    /// Left out for people who may only see their own work, and for kinds that are not one record.
    var id: String? = nil
}

/// One line from the server (one JSON object).
struct LiveEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case ready, beat, refresh, end
        case changes([LiveChange])
        /// A kind of line this version does not know. It still proves the line is alive.
        case other
    }

    let kind: Kind
    /// The server's own time, sent back as `since` on the next connection.
    let at: String?

    private struct Wire: Decodable {
        struct Change: Decodable {
            let key: String
            let type: String
            let id: String?
        }
        let kind: String
        let at: String?
        let changes: [ReadableElement<Change>]?
    }

    /// Nil when the text is not one of the server's lines.
    static func parse(_ line: String) -> LiveEvent? {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)) else { return nil }
        switch wire.kind {
        case "ready": return LiveEvent(kind: .ready, at: wire.at)
        case "beat": return LiveEvent(kind: .beat, at: wire.at)
        case "refresh": return LiveEvent(kind: .refresh, at: wire.at)
        case "end": return LiveEvent(kind: .end, at: wire.at)
        case "changes":
            let known = (wire.changes ?? []).compactMap { element -> LiveChange? in
                guard let change = element.value, let type = LiveChangeType(rawValue: change.type) else { return nil }
                return LiveChange(key: change.key, type: type, id: change.id)
            }
            return LiveEvent(kind: .changes(known), at: wire.at)
        default: return LiveEvent(kind: .other, at: wire.at)
        }
    }
}

/// What a screen shows, and so which changes it wants to hear about.
enum LiveInterest: Equatable, Sendable {
    /// Any record of this kind: a list, a total, a badge.
    case any(LiveChangeType)
    /// One record. With no id yet, any of its kind.
    case one(LiveChangeType, String?)

    /// Everything a notice, a total or an activity list may be about.
    static let records: [LiveInterest] = [.any(.job), .any(.customer), .any(.estimate), .any(.invoice), .any(.payment)]
}

/// What the app hands to its screens.
enum LiveNews: Equatable, Sendable {
    case changes([LiveChange])
    /// Too much happened, or the app was away too long: everything open is read once.
    case everything

    func concerns(_ interest: LiveInterest) -> Bool {
        guard case .changes(let changes) = self else { return true }
        switch interest {
        case .any(let type):
            return changes.contains { $0.type == type }
        case .one(let type, let id):
            return changes.contains { change in
                guard change.type == type else { return false }
                // No id on either side means "one of these changed".
                guard let id, let changed = change.id else { return true }
                return changed.caseInsensitiveCompare(id) == .orderedSame
            }
        }
    }

    /// The records it names among those a screen cares about, in lowercase. Nil when any of it is
    /// not named, so anything may have changed.
    func named(_ interests: [LiveInterest]) -> Set<String>? {
        guard case .changes(let changes) = self else { return nil }
        var ids = Set<String>()
        for change in changes where interests.contains(where: { LiveNews.changes([change]).concerns($0) }) {
            guard let id = change.id else { return nil }
            ids.insert(id.lowercased())
        }
        return ids
    }
}

// MARK: - The line's rules

/// The entries already heard. The server repeats the last half minute after a reconnect.
struct LiveSeenKeys {
    static let limit = 500
    private var order: [String] = []
    private var known = Set<String>()

    /// True the first time this entry is heard.
    mutating func isNew(_ change: LiveChange) -> Bool {
        let name = "\(change.key)|\(change.type.rawValue)"
        guard known.insert(name).inserted else { return false }
        order.append(name)
        if order.count > Self.limit { known.remove(order.removeFirst()) }
        return true
    }
}

/// How long to wait before the next try after the line was lost: 1, 2, 4 seconds and so on, at
/// most 30, plus up to a fifth so a whole company's phones do not come back at the same moment.
struct LiveBackoff {
    static let longest: TimeInterval = 30
    private var step: TimeInterval = 1

    /// `random` is between 0 and 1. The server's own Retry-After wins when it asks for longer.
    mutating func next(retryAfter: TimeInterval? = nil, random: Double) -> TimeInterval {
        let wait = step
        step = min(step * 2, Self.longest)
        return max(wait, retryAfter ?? 0) * (1 + 0.2 * min(max(random, 0), 1))
    }

    mutating func reset() { step = 1 }
}

/// Joins a burst of changes: the first one starts a short wait, the rest join it, and what arrives
/// while the screen is being read asks for one more read after it.
struct LiveBurst: Equatable {
    static let wait: Duration = .milliseconds(150)
    enum Phase: Equatable { case resting, waiting, reading }
    private(set) var phase = Phase.resting
    private var again = false

    /// True when this change starts the wait.
    mutating func arrived() -> Bool {
        switch phase {
        case .resting: phase = .waiting; return true
        case .waiting: return false
        case .reading: again = true; return false
        }
    }

    /// The wait is over.
    mutating func waited() { phase = .reading }

    /// The read is over. True when it has to wait and run once more.
    mutating func finished() -> Bool {
        phase = again ? .waiting : .resting
        again = false
        return phase == .waiting
    }
}

/// The server's answer when it does not open the line.
struct LiveRefusal: Error, Equatable {
    let status: Int
    var retryAfter: TimeInterval? = nil
}

/// Who the line is open for. Nil closes it.
struct LivePlace: Equatable, Sendable {
    /// Changes with every sign-in and every change of company.
    let signIn: UUID
    /// Changes each time the session was checked with the server and still holds.
    let checked: UUID
}

// MARK: - The line

/// The one line of the app. App.swift owns it and says when it may be open.
@MainActor
final class LiveChanges: ObservableObject {
    /// Opens the line and gives its text, line by line. Letting go of the lines closes it.
    typealias Connect = @MainActor (_ since: String?) async throws -> AsyncThrowingStream<String, Error>

    /// The server says something every 10 seconds, so after this much silence the line is dead.
    nonisolated static let longestSilence: TimeInterval = 25

    /// The line is up.
    var onReady: (() -> Void)?
    /// Called before the screens hear the news.
    var onNews: ((LiveNews) -> Void)?

    /// Why the line stays closed although it may be open.
    private enum Stop: Equatable {
        /// 401: until the session was checked again and still holds.
        case untilChecked(UUID?)
        /// 403, or a server without this route: until the next sign-in or app start.
        case untilSignIn
    }

    private enum Ending {
        /// The server closed on purpose. `busy` is false when it said nothing after "ready".
        case ended(busy: Bool)
        case lost(wasUp: Bool, retryAfter: TimeInterval?)
        case stopped(Stop)
    }

    private struct Listener { weak var refresher: LiveRefresher? }

    private let connect: Connect
    private let pause: @Sendable (TimeInterval) async throws -> Void
    private var place: LivePlace?
    private var signIn: UUID?
    /// The `at` of the last line heard in this sign-in, from any connection. Never this phone's clock.
    private var since: String?
    private var seen = LiveSeenKeys()
    private var stop: Stop?
    private var keeper: Task<Void, Never>?
    private var connection: Task<Ending, Never>?
    private var silence: Task<Void, Never>?
    private var listeners: [Listener] = []
    private var kept: [LiveRefresher] = []

    init(pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         connect: @escaping Connect) {
        self.pause = pause
        self.connect = connect
    }

    /// Opens, keeps or closes the line. Safe to call as often as anything changes. A line that was
    /// closed opens at once with the old `since`, so nothing that happened meanwhile is missed.
    func follow(_ next: LivePlace?) {
        place = next
        guard let next else { close(); return }
        if next.signIn != signIn {
            // Another person or company: nothing heard before counts.
            close()
            signIn = next.signIn
            since = nil
            seen = LiveSeenKeys()
            stop = nil
        }
        if case .untilChecked(let checked) = stop, checked != next.checked { stop = nil }
        guard stop == nil, keeper == nil else { return }
        keeper = Task { [weak self] in await self?.keepOpen() }
    }

    /// A screen that wants to hear. It is held weakly, so a closed screen drops out by itself.
    func add(_ refresher: LiveRefresher) {
        listeners.removeAll { $0.refresher == nil || $0.refresher === refresher }
        listeners.append(Listener(refresher: refresher))
    }

    /// Something that listens for as long as the app runs, whatever is on screen.
    func always(_ interests: [LiveInterest], action: @escaping @MainActor () async -> Void) {
        let refresher = LiveRefresher()
        refresher.follow(interests, action: action)
        refresher.visible = true
        kept.append(refresher)
        add(refresher)
    }

    private func close() {
        keeper?.cancel()
        connection?.cancel()
        silence?.cancel()
        keeper = nil
        connection = nil
        silence = nil
    }

    private func keepOpen() async {
        var backoff = LiveBackoff()
        while !Task.isCancelled {
            let current = Task { await listen() }
            connection = current
            heardSomething()
            let ending = await current.value
            // Closed from outside: a newer line may already be open, so touch nothing.
            guard !Task.isCancelled else { return }
            silence?.cancel()
            var retryAfter: TimeInterval?
            switch ending {
            case .ended(let busy):
                backoff.reset()
                // The normal case, about every 25 seconds: open again at once.
                if busy { continue }
            case .lost(let wasUp, let asked):
                if wasUp { backoff.reset() }
                retryAfter = asked
            case .stopped(let reason):
                stop = reason
                keeper = nil
                return
            }
            try? await pause(backoff.next(retryAfter: retryAfter, random: .random(in: 0...1)))
        }
    }

    private func listen() async -> Ending {
        var isUp = false
        var busy = false
        do {
            let lines = try await connect(since)
            for try await line in lines {
                guard !Task.isCancelled else { break }
                heardSomething()
                guard let event = LiveEvent.parse(line) else { continue }
                if let at = event.at { since = at }
                switch event.kind {
                case .ready:
                    isUp = true
                    onReady?()
                case .changes(let changes):
                    busy = true
                    let fresh = changes.filter { seen.isNew($0) }
                    if !fresh.isEmpty { tell(.changes(fresh)) }
                case .refresh:
                    busy = true
                    tell(.everything)
                case .beat:
                    busy = true
                case .end:
                    return .ended(busy: busy)
                case .other:
                    break
                }
            }
        } catch let refusal as LiveRefusal {
            switch refusal.status {
            case 401: return .stopped(.untilChecked(place?.checked))
            case 403, 404: return .stopped(.untilSignIn)
            default: return .lost(wasUp: isUp, retryAfter: refusal.retryAfter)
            }
        } catch {
            // No signal, a dropped connection, or this app closing the line.
        }
        return .lost(wasUp: isUp, retryAfter: nil)
    }

    /// Starts the count to `longestSilence` again.
    private func heardSomething() {
        silence?.cancel()
        silence = Task { [weak self, pause] in
            try? await pause(Self.longestSilence)
            guard !Task.isCancelled else { return }
            self?.connection?.cancel()
        }
    }

    private func tell(_ news: LiveNews) {
        onNews?(news)
        for listener in listeners { listener.refresher?.hear(news) }
    }
}

// MARK: - Screens

enum LiveRefresh {
    /// True while a screen is read again because something changed somewhere else, not because a
    /// person asked. Such a read shows nothing but new facts: no spinner, no placeholder rows, and a
    /// read that failed leaves what is on screen as it is, with no error.
    @TaskLocal static var quiet = false
    /// The records the changes named, in lowercase, for a long list that can read those alone. Nil
    /// when it is not known, so all of it has to be read.
    @TaskLocal static var changed: Set<String>?

    @MainActor static func quietly(_ read: @MainActor () async -> Void) async {
        await SavedCopies.$liveOnly.withValue(true) {
            await LiveRefresh.$quiet.withValue(true) { await read() }
        }
    }

    /// Waits for a read the screen already has running. It may have started before the change, so the
    /// quiet read goes after it, never instead of it.
    @MainActor static func settled(while busy: @MainActor () -> Bool) async {
        while busy(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// A list that holds every row reads only the ones the change named, each in its place. Nil when the
    /// whole list has to be read: something new, something gone, or many at once.
    @MainActor static func updated<Row: Identifiable>(
        _ rows: [Row], read: @MainActor (_ id: String) async throws -> Row
    ) async -> [Row]? where Row.ID == String {
        guard quiet, let changed, !changed.isEmpty, changed.count <= 5 else { return nil }
        var fresh = rows
        for id in changed {
            guard let index = fresh.firstIndex(where: { $0.id.lowercased() == id }),
                  let row = try? await read(fresh[index].id), !Task.isCancelled else { return nil }
            fresh[index] = row
        }
        return fresh
    }

    /// Reads a paged list again as far as it is shown, so a list someone scrolled does not shrink.
    /// The caller puts the rows in at once.
    @MainActor static func pages<Row: Identifiable>(
        covering count: Int, read: @MainActor (_ cursor: String?) async throws -> (items: [Row], next: String?)
    ) async throws -> (items: [Row], next: String?) {
        var rows: [Row] = []
        var known = Set<Row.ID>()
        var cursors = Set<String>()
        var cursor: String?
        repeat {
            let page = try await read(cursor)
            try Task.checkCancellation()
            for row in page.items where known.insert(row.id).inserted { rows.append(row) }
            if let next = page.next, next.isEmpty || !cursors.insert(next).inserted {
                throw Problem(title: "Paging stopped", status: nil, detail: "The server returned an empty or repeated cursor.")
            }
            cursor = page.next
        } while cursor != nil && rows.count < count
        return (rows, cursor)
    }
}

/// Runs one screen's read when something it shows changed: a burst makes one read, a hidden or held
/// screen makes none and catches up with one read when it is back.
@MainActor
final class LiveRefresher: ObservableObject {
    private var interests: [LiveInterest] = []
    private var action: (@MainActor () async -> Void)?
    private var burst = LiveBurst()
    private var reading: Task<Void, Never>?
    /// Something it shows changed while it could not be read.
    private var missed = false
    /// What changed since the last read started. Nil when part of it came without a name.
    private var named: Set<String>? = []

    /// On screen: not covered by a page pushed over it.
    var visible = false { didSet { if visible != oldValue { openOrHold() } } }
    /// The app is in the background, or the person is in the middle of something here.
    var held = false { didSet { if held != oldValue { openOrHold() } } }

    /// The latest interests and read of the screen, which hold its current values.
    func follow(_ interests: [LiveInterest], action: @escaping @MainActor () async -> Void) {
        self.interests = interests
        self.action = action
    }

    func hear(_ news: LiveNews) {
        guard interests.contains(where: { news.concerns($0) }) else { return }
        if let known = named, let more = news.named(interests) { named = known.union(more) } else { named = nil }
        arrived()
    }

    private func arrived() {
        guard visible, !held else { missed = true; return }
        if burst.arrived() { read() }
    }

    private func openOrHold() {
        if visible, !held {
            guard missed else { return }
            missed = false
            arrived()
        } else if burst.phase != .resting {
            // Half a read must not land under a sheet that just opened: stop it and read again later.
            reading?.cancel()
            reading = nil
            burst = LiveBurst()
            missed = true
            named = nil
        }
    }

    private func read() {
        reading = Task { [weak self] in
            while true {
                try? await Task.sleep(for: LiveBurst.wait)
                guard !Task.isCancelled, let self, let action = self.action else { return }
                self.burst.waited()
                let named = self.named
                self.named = []
                await LiveRefresh.$changed.withValue(named) { await LiveRefresh.quietly(action) }
                guard !Task.isCancelled, self.burst.finished() else { return }
            }
        }
    }
}

private struct LiveChangesKey: EnvironmentKey {
    static let defaultValue: LiveChanges? = nil
}

extension EnvironmentValues {
    /// The app's line. Nil in previews and in windows of their own (a customer's view), which then
    /// refresh only when asked.
    var liveChanges: LiveChanges? {
        get { self[LiveChangesKey.self] }
        set { self[LiveChangesKey.self] = newValue }
    }
}

private struct LiveListening: ViewModifier {
    let interests: [LiveInterest]
    let paused: Bool
    let action: @MainActor () async -> Void
    @Environment(\.liveChanges) private var live
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var refresher = LiveRefresher()

    func body(content: Content) -> some View {
        let _ = refresher.follow(interests, action: action)
        content
            .onAppear {
                live?.add(refresher)
                refresher.visible = true
            }
            .onDisappear { refresher.visible = false }
            .onChange(of: paused || scenePhase == .background, initial: true) { _, held in refresher.held = held }
    }
}

extension View {
    /// Pull to refresh, and the same read by itself when something this screen shows changed anywhere.
    /// The read has to respect `LiveRefresh.quiet`. While `paused` (a sheet, a confirm or a save that
    /// works on the record this screen holds) the screen is left alone and catches up afterwards.
    func liveRefreshable(_ interests: [LiveInterest], paused: Bool = false,
                         action: @escaping @MainActor () async -> Void) -> some View {
        refreshable { await action() }
            .onLiveChange(interests, paused: paused, action: action)
    }

    /// The live half alone, for a part of a page that reads its own records.
    func onLiveChange(_ interests: [LiveInterest], paused: Bool = false,
                      action: @escaping @MainActor () async -> Void) -> some View {
        modifier(LiveListening(interests: interests, paused: paused, action: action))
    }
}
