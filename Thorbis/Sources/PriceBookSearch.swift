import Foundation
import CryptoKit
import Security

/// EB-01..EB-05: the estimate builder's price book search. It runs on the device over the whole
/// cached catalog on every keystroke, so it never waits on the network and works offline.
enum PriceBookKindFilter: String, CaseIterable, Identifiable {
    case all, service, material, labor, assembly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .service: "Services"
        case .material: "Materials"
        case .labor: "Labor"
        case .assembly: "Assemblies"
        }
    }

    func includes(_ item: PriceBookListItem) -> Bool {
        self == .all || item.kind == rawValue
    }
}

struct PriceBookSearchResult: Identifiable, Equatable {
    let item: PriceBookListItem
    /// Ranges of `item.description` that matched a typed word, for weight-500 emphasis (EB-03).
    let highlights: [Range<String.Index>]
    var id: String { item.id }

    static func == (lhs: PriceBookSearchResult, rhs: PriceBookSearchResult) -> Bool {
        lhs.item.id == rhs.item.id && lhs.highlights == rhs.highlights
    }
}

struct PriceBookSearchPage {
    let results: [PriceBookSearchResult]
    let total: Int
    let offset: Int
}

struct PriceBookSearchIndex {
    private struct Entry {
        let item: PriceBookListItem
        let normalizedDescription: String
        /// Searchable words: description, unit and kind (with its plural), normalized.
        let words: [String]
    }

    // Each immutable index owns a single bounded result cache. Catalog refreshes build a
    // new index, so cached prices and revisions cannot outlive the snapshot they came from.
    private struct CacheKey: Equatable {
        let query: String
        let kind: PriceBookKindFilter
        let usage: [String: PriceBookUsage]
        let now: Date
        let excluded: Set<String>
    }

    private final class Cache {
        private let lock = NSLock()
        private var value: (CacheKey, [Entry])?

        func get(_ key: CacheKey) -> [Entry]? {
            lock.withLock { value?.0 == key ? value?.1 : nil }
        }

        func put(_ key: CacheKey, entries: [Entry]) {
            lock.withLock { value = (key, entries) }
        }
    }

    /// Quality of one typed word against one item word. Higher is better.
    private enum WordMatch: Int, Comparable {
        case typo = 1, contains = 2, prefix = 3, exact = 4
        static func < (lhs: WordMatch, rhs: WordMatch) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    static let resultLimit = 50
    static let recentLimit = 12

    private let entries: [Entry]
    private let cache = Cache()

    /// Archived items and other currencies never appear (EB-08).
    init(items: [PriceBookListItem], currency: String = "USD") {
        entries = items.compactMap { item in
            guard item.archivedAt == nil, item.sellPrice.currency == currency else { return nil }
            let kindWords = item.kind.isEmpty ? [] : [item.kind, item.kind + "s"]
            let nameWords = Self.words(item.description)
            // A letter word joined to its neighbouring number, so "R410A" finds "R-410A" exactly
            // instead of by a typo. Two numbers never join: "45/5" is not "455".
            let joined = zip(nameWords, nameWords.dropFirst())
                .filter { $0.contains(where: \.isNumber) != $1.contains(where: \.isNumber) }
                .map { $0 + $1 }
            let words = nameWords + joined + Self.words(item.unit) + kindWords.map(Self.normalize)
            return Entry(item: item, normalizedDescription: Self.normalize(item.description), words: words)
        }
    }

    var count: Int { entries.count }

    /// Ranked results for `query` (EB-02, EB-03). An empty query lists the filter's items A to Z.
    func search(_ query: String, kind: PriceBookKindFilter = .all,
                usage: [String: PriceBookUsage] = [:], now: Date = Date()) -> [PriceBookSearchResult] {
        page(query, kind: kind, usage: usage, now: now).results
    }

    /// Counts all locally loaded matches while only formatting the requested visible prefix.
    func page(_ query: String, kind: PriceBookKindFilter = .all,
              usage: [String: PriceBookUsage] = [:], now: Date = Date(),
              excludingIDs: Set<String> = [], limit: Int? = nil, offset: Int = 0) -> PriceBookSearchPage {
        let queryWords = Self.words(query)
        let ordered = rankedEntries(query, kind: kind, usage: usage, now: now, excludingIDs: excludingIDs)
        let pageSize = max(1, limit ?? max(1, ordered.count))
        let start = min(max(0, offset), ordered.isEmpty ? 0 : ((ordered.count - 1) / pageSize) * pageSize)
        let results = ordered.dropFirst(start).prefix(pageSize).map {
            PriceBookSearchResult(item: $0.item, highlights: Self.highlights(in: $0.item.description, words: queryWords))
        }
        return PriceBookSearchPage(results: results, total: ordered.count, offset: start)
    }

    /// Finds the page containing an existing item without formatting the entire catalog.
    func pageOffset(containing id: String, query: String, kind: PriceBookKindFilter,
                    usage: [String: PriceBookUsage], now: Date, excludingIDs: Set<String>,
                    limit: Int = resultLimit) -> Int? {
        let ordered = rankedEntries(query, kind: kind, usage: usage, now: now, excludingIDs: excludingIDs)
        guard let position = ordered.firstIndex(where: { $0.item.id == id }) else { return nil }
        let pageSize = max(1, limit)
        return (position / pageSize) * pageSize
    }

    private func rankedEntries(_ query: String, kind: PriceBookKindFilter,
                               usage: [String: PriceBookUsage], now: Date,
                               excludingIDs: Set<String>) -> [Entry] {
        let key = CacheKey(query: query, kind: kind, usage: usage, now: now, excluded: excludingIDs)
        if let cached = cache.get(key) { return cached }
        let ordered = orderedEntries(queryWords: Self.words(query), kind: kind, usage: usage,
                                     now: now, excludingIDs: excludingIDs)
        cache.put(key, entries: ordered)
        return ordered
    }

    private func orderedEntries(queryWords: [String], kind: PriceBookKindFilter,
                                usage: [String: PriceBookUsage], now: Date,
                                excludingIDs: Set<String>) -> [Entry] {
        let candidates = entries.filter { kind.includes($0.item) && !excludingIDs.contains($0.item.id) }
        guard !queryWords.isEmpty else {
            return candidates.sorted { $0.item.description.localizedStandardCompare($1.item.description) == .orderedAscending }
        }
        // "R-410A" against "R410A", or "pipe 10 mm" against "Pipe 10mm": also try each typed number
        // joined to the word before it and to the word after it.
        let spellings = Set([
            queryWords, Self.joinedModelWords(queryWords, after: false), Self.joinedModelWords(queryWords, after: true),
        ]).map { (words: $0.map(QueryWord.init), text: $0.joined(separator: " ")) }
        var scored: [(entry: Entry, tier: Int, frecency: Double)] = []
        for entry in candidates {
            var best: Int?
            for spelling in spellings {
                guard let tier = Self.tier(of: entry, queryWords: spelling.words, normalizedQuery: spelling.text) else { continue }
                best = min(best ?? tier, tier)
                if tier == 0 { break }
            }
            guard let tier = best else { continue }
            scored.append((entry, tier, usage[entry.item.id]?.frecency(now: now) ?? 0))
        }
        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.frecency != rhs.frecency { return lhs.frecency > rhs.frecency }
            let lhsLength = lhs.entry.item.description.count, rhsLength = rhs.entry.item.description.count
            if lhsLength != rhsLength { return lhsLength < rhsLength }
            return lhs.entry.item.description.localizedStandardCompare(rhs.entry.item.description) == .orderedAscending
        }
        return scored.map(\.entry)
    }

    /// EB-04: the items this device adds most often and most recently.
    func recent(kind: PriceBookKindFilter = .all, usage: [String: PriceBookUsage], now: Date = Date()) -> [PriceBookListItem] {
        entries
            .filter { kind.includes($0.item) && usage[$0.item.id] != nil }
            .map { ($0.item, usage[$0.item.id]!) }
            .sorted { lhs, rhs in
                let left = lhs.1.frecency(now: now), right = rhs.1.frecency(now: now)
                if left != right { return left > right }
                return lhs.1.lastUsed > rhs.1.lastUsed
            }
            .prefix(Self.recentLimit)
            .map(\.0)
    }

    /// Items this person starred on this device, A to Z. Local only: there are no server favourites.
    func favorites(kind: PriceBookKindFilter = .all, ids: Set<String>) -> [PriceBookListItem] {
        guard !ids.isEmpty else { return [] }
        return entries
            .filter { kind.includes($0.item) && ids.contains($0.item.id) }
            .map(\.item)
            .sorted { $0.description.localizedStandardCompare($1.description) == .orderedAscending }
    }

    // MARK: Matching

    /// Each number joined to a letter word beside it ("r", "410a" → "r410a"; "10", "mm" → "10mm").
    /// `after` tries the word after the number first, otherwise the word before; without `after` a
    /// number only joins the word before it ("5 R-410A" → "5", "r410a"). Two numbers never join. The index adds the same joins for descriptions.
    static func joinedModelWords(_ words: [String], after: Bool) -> [String] {
        var joined: [String] = []
        var previousFree = false
        var index = 0
        while index < words.count {
            let word = words[index]
            let nextFree = index + 1 < words.count && !words[index + 1].contains(where: \.isNumber)
            if !word.contains(where: \.isNumber) {
                joined.append(word)
                previousFree = true
            } else if nextFree && after {
                joined.append(word + words[index + 1])
                index += 1
                previousFree = false
            } else if previousFree, let previous = joined.popLast() {
                joined.append(previous + word)
                previousFree = false
            } else {
                joined.append(word)
            }
            index += 1
        }
        return joined
    }

    /// Properties of the typed word are identical across the whole catalog.
    private struct QueryWord {
        let text: String
        let count: Int
        let hasNumber: Bool

        init(_ text: String) {
            self.text = text
            count = text.count
            hasNumber = text.contains(where: \.isNumber)
        }
    }

    /// 0 whole description, 1 description starts with the query, 2 every word a word start,
    /// 3 some word only contained, 4 some word only within one typo. Nil when any word misses.
    private static func tier(of entry: Entry, queryWords: [QueryWord], normalizedQuery: String) -> Int? {
        // The description is built from the same space-separated words. A
        // prefix can only shorten the last word, which is still being typed.
        if entry.normalizedDescription == normalizedQuery { return 0 }
        if entry.normalizedDescription.hasPrefix(normalizedQuery) { return 1 }
        var worst = WordMatch.exact
        for (index, word) in queryWords.enumerated() {
            let typing = index == queryWords.count - 1
            var best: WordMatch?
            for candidate in entry.words {
                guard let quality = match(word, against: candidate, typing: typing) else { continue }
                best = max(best ?? quality, quality)
                // Prefix and exact have the same tier after the checks above.
                if quality >= .prefix { break }
            }
            guard let best else { return nil }
            worst = min(worst, best)
        }
        switch worst {
        case .exact, .prefix: return 2
        case .contains: return 3
        case .typo: return 4
        }
    }

    /// A word with any digit in it is a number, model or size ("12", "R410A", "10mm"): it never
    /// takes a typo or a contains match, and only the word still being typed may match a longer
    /// one as a prefix. So "R420A" never finds "R410A", "10mm" never finds "110mm", and "12"
    /// stops finding "120" once the next word is typed.
    private static func match(_ term: QueryWord, against word: String, typing: Bool) -> WordMatch? {
        let query = term.text
        if word == query { return .exact }
        if term.hasNumber { return typing && word.hasPrefix(query) ? .prefix : nil }
        if word.hasPrefix(query) { return .prefix }
        if term.count >= 3, word.contains(query) { return .contains }
        guard term.count >= 4 else { return nil }
        let length = word.count
        if abs(length - term.count) <= 1, editDistanceAtMostOne(query, word) { return .typo }
        // While typing, a typo inside the part typed so far still counts ("capicit" → "capacitor").
        if typing, length > term.count, editDistanceAtMostOne(query, word.prefix(term.count)) { return .typo }
        return nil
    }

    /// Damerau-Levenshtein distance ≤ 1: one insertion, deletion, substitution or swap of neighbours.
    static func editDistanceAtMostOne(_ a: some StringProtocol, _ b: some StringProtocol) -> Bool {
        let au = a.utf8, bu = b.utf8
        if isSimpleASCII(au), isSimpleASCII(bu) {
            return editDistanceAtMostOneUTF8(au, bu)
        }
        return editDistanceAtMostOneCharacters(a, b)
    }

    private static func isSimpleASCII(_ utf8: some Collection<UInt8>) -> Bool {
        utf8.allSatisfy { $0 < 0x80 && $0 != 0x0D }
    }

    private static func editDistanceAtMostOneUTF8<A: Collection, B: Collection>(
        _ x: A,
        _ y: B
    ) -> Bool where A.Element == UInt8, B.Element == UInt8 {
        let xCount = x.count, yCount = y.count
        if abs(xCount - yCount) > 1 { return false }
        var xi = x.startIndex, yi = y.startIndex
        while xi < x.endIndex, yi < y.endIndex, x[xi] == y[yi] {
            x.formIndex(after: &xi)
            y.formIndex(after: &yi)
        }
        if xi == x.endIndex, yi == y.endIndex { return true }
        if xCount == yCount {
            let xMismatch = x[xi], yMismatch = y[yi]
            let xNext = x.index(after: xi), yNext = y.index(after: yi)
            if x[xNext...].elementsEqual(y[yNext...]) { return true }
            guard xNext < x.endIndex, xMismatch == y[yNext], x[xNext] == yMismatch else { return false }
            return x[x.index(after: xNext)...].elementsEqual(y[y.index(after: yNext)...])
        }
        if xCount < yCount {
            return x[xi...].elementsEqual(y[y.index(after: yi)...])
        }
        return y[yi...].elementsEqual(x[x.index(after: xi)...])
    }

    private static func editDistanceAtMostOneCharacters(_ x: some StringProtocol, _ y: some StringProtocol) -> Bool {
        var xi = x.startIndex, yi = y.startIndex
        while xi < x.endIndex, yi < y.endIndex, x[xi] == y[yi] {
            x.formIndex(after: &xi)
            y.formIndex(after: &yi)
        }
        if xi == x.endIndex, yi == y.endIndex { return true }
        if xi == x.endIndex { return y.index(after: yi) == y.endIndex }
        if yi == y.endIndex { return x.index(after: xi) == x.endIndex }
        let xNext = x.index(after: xi), yNext = y.index(after: yi)
        if x[xNext...].elementsEqual(y[yNext...]) { return true }
        if x[xi...].elementsEqual(y[yNext...]) { return true }
        if x[xNext...].elementsEqual(y[yi...]) { return true }
        if xNext < x.endIndex, yNext < y.endIndex, x[xi] == y[yNext], x[xNext] == y[yi] {
            return x[x.index(after: xNext)...].elementsEqual(y[y.index(after: yNext)...])
        }
        return false
    }

    // MARK: Text

    static func normalize(_ text: String) -> String {
        words(text).joined(separator: " ")
    }

    /// Lowercased, accent-folded runs of letters and digits ("45/5 MFD" → ["45", "5", "mfd"]).
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// Word-start matches of typed words in the original description, for emphasis only.
    private static func highlights(in description: String, words queryWords: [String]) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        for word in queryWords {
            var searchStart = description.startIndex
            while let range = description.range(of: word, options: options, range: searchStart..<description.endIndex) {
                let atWordStart = range.lowerBound == description.startIndex ||
                    !(description[description.index(before: range.lowerBound)].isLetter || description[description.index(before: range.lowerBound)].isNumber)
                if atWordStart { ranges.append(range); break }
                searchStart = range.upperBound
            }
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }
}

/// How often and how lately this device added one price book item. Never leaves the device (EB-04).
struct PriceBookUsage: Codable, Equatable {
    var count: Int
    var lastUsed: Date

    /// Uses fade by half every 30 days so last month's habit outranks last year's.
    func frecency(now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(lastUsed)) / 86_400
        return Double(count) * pow(0.5, days / 30)
    }
}

/// Per-organization usage counts in UserDefaults, capped so the record stays small.
struct PriceBookUsageStore {
    static let maximumEntries = 400
    private let defaults: UserDefaults
    private let key: String

    init(organizationID: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "priceBookUsage.\(organizationID)"
    }

    func load() -> [String: PriceBookUsage] {
        guard let data = defaults.data(forKey: key),
              let usage = try? ThorbisAPICoding.makeDecoder().decode([String: PriceBookUsage].self, from: data) else { return [:] }
        return usage
    }

    @discardableResult
    func record(_ itemID: String, now: Date = Date()) -> [String: PriceBookUsage] {
        var usage = load()
        usage[itemID] = PriceBookUsage(count: (usage[itemID]?.count ?? 0) + 1, lastUsed: now)
        if usage.count > Self.maximumEntries {
            let keep = usage.sorted { $0.value.frecency(now: now) > $1.value.frecency(now: now) }.prefix(Self.maximumEntries)
            usage = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(usage) { defaults.set(data, forKey: key) }
        return usage
    }
}

/// Price book items a person starred on this device, per organization. Never leaves the device
/// and never stands in for server data.
struct PriceBookFavoritesStore {
    static let maximumEntries = 200
    private let defaults: UserDefaults
    private let key: String

    init(organizationID: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "priceBookFavorites.\(organizationID)"
    }

    func load() -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    @discardableResult
    func toggle(_ itemID: String) -> Set<String> {
        var ids = load()
        if ids.contains(itemID) { ids.remove(itemID) } else if ids.count < Self.maximumEntries { ids.insert(itemID) }
        defaults.set(ids.sorted(), forKey: key)
        return ids
    }
}

/// The whole active price book for the signed-in organization, kept on the device so search is
/// instant and works offline (EB-01). Opening a builder shows the cached copy at once and
/// refreshes it in the background.
struct PriceBookAuthority: Hashable {
    let actorID: String
    let policyVersion: Int
    let generation: String
    let revision: UUID
}

/// What re-runs a screen's price book refresh: its catalog context changing, or any session check
/// the server answered (foreground, reconnect). The check never joins the context, so the catalog,
/// its adoption rules and every add guard see only the authority.
struct PriceBookCatalogLoad: Equatable {
    let context: PriceBookCatalogContext
    let verification: UUID
}

struct PriceBookCatalogContext: Hashable {
    let organizationID: String?
    let sessionGeneration: UUID
    let authority: PriceBookAuthority?

    init(organizationID: String?, sessionGeneration: UUID, authority: PriceBookAuthority? = nil) {
        self.organizationID = organizationID
        self.sessionGeneration = sessionGeneration
        self.authority = authority
    }

    func hasSameVerifiedScope(as other: PriceBookCatalogContext) -> Bool {
        guard organizationID == other.organizationID, sessionGeneration == other.sessionGeneration,
              let old = authority, let new = other.authority else { return false }
        return old.actorID == new.actorID && old.policyVersion == new.policyVersion && old.generation == new.generation
    }
}

private struct PriceBookDenialScope: Hashable {
    let organizationID: String
    let origin: String
    let actorID: String
    let policyVersion: Int
    let generation: String

    init(organizationID: String, origin: String, authority: PriceBookAuthority) {
        self.organizationID = organizationID.lowercased()
        self.origin = origin
        self.actorID = authority.actorID
        self.policyVersion = authority.policyVersion
        self.generation = authority.generation
    }
}

/// A denial must outlive an undeletable cache file. Keychain read errors fail closed.
private enum PriceBookDenialMarker {
    private static let service = "com.thorbis.field.price-book-denials.v1"

    private static func query(organizationID: String, origin: String, authority: PriceBookAuthority) -> [String: Any] {
        let parts = [organizationID.lowercased(), origin, authority.actorID, String(authority.policyVersion), authority.generation]
        let canonical = parts.map { "\($0.utf8.count):\($0)" }.joined()
        let account = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: account]
    }

    static func isDenied(organizationID: String, origin: String, authority: PriceBookAuthority) -> Bool {
        var lookup = query(organizationID: organizationID, origin: origin, authority: authority)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        return SecItemCopyMatching(lookup as CFDictionary, &value) != errSecItemNotFound
    }

    @discardableResult
    static func mark(organizationID: String, origin: String, authority: PriceBookAuthority) -> Bool {
        var attributes = query(organizationID: organizationID, origin: origin, authority: authority)
        attributes[kSecValueData as String] = Data([1])
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        return status == errSecSuccess || status == errSecDuplicateItem
    }

    static func clear(organizationID: String, origin: String, authority: PriceBookAuthority) {
        SecItemDelete(query(organizationID: organizationID, origin: origin, authority: authority) as CFDictionary)
    }
}

@MainActor
final class PriceBookCatalog: ObservableObject {
    static let shared = PriceBookCatalog()
    /// 50 pages of 200 is far beyond any real price book; the cap only bounds a runaway cursor.
    static let maximumPages = 50
    /// How long a complete load is reused before the next refresh reloads it.
    private static var freshnessWindow: TimeInterval {
        #if DEBUG
        // `--paper-preview-picker-stale-window`: every refresh finds the window already passed.
        if PaperPreview.enabled, ProcessInfo.processInfo.arguments.contains("--paper-preview-picker-stale-window") { return 0 }
        #endif
        return 60
    }

    @Published private(set) var items: [PriceBookListItem] = []
    @Published private(set) var index = PriceBookSearchIndex(items: [])
    @Published private(set) var loading = false
    /// True when the current context was adopted over the same verified scope and the complete
    /// snapshot was kept. Its reload (when the 60 s window has passed) replaces no visible item
    /// until it finishes, so a list keeps its page while that reload runs.
    @Published private(set) var keptSnapshot = false
    /// True when the visible snapshot has more server pages that have not loaded.
    @Published private(set) var isPartial = false
    @Published private(set) var origin: String?
    @Published private(set) var needsScopedRefresh = false
    @Published private(set) var accessDenied = false
    @Published private(set) var denialPersistenceFailure = false
    @Published private(set) var error: String?
    @Published private(set) var usage: [String: PriceBookUsage] = [:]
    /// Local stars (this device only).
    @Published private(set) var favorites: Set<String> = []
    private(set) var organizationID: String?
    private var lastRefresh: Date?
    private var hasCompleteSnapshot = false
    /// A view may observe the new revision before the catalog has adopted it. In either order
    /// only a complete, still authorized snapshot can carry the current page across the change.
    var canKeepSnapshot: Bool {
        hasCompleteSnapshot && !isPartial && !accessDenied && !denialPersistenceFailure
    }
    private var lastAPIGeneration: UUID?
    private var partialAPIGeneration: UUID?
    private var nonDurableDenials: Set<PriceBookDenialScope> = []
    @Published private(set) var context: PriceBookCatalogContext?
    private var loadingRequest: (context: PriceBookCatalogContext, apiGeneration: UUID, id: UUID, task: Task<Void, Never>)?
    private let removeCacheFile: (URL) -> Bool
    private let markDenialOverride: ((String, String, PriceBookAuthority) -> Bool)?

    init(removeCacheFile: @escaping (URL) -> Bool = { url in
        do { try FileManager.default.removeItem(at: url); return true }
        catch { return false }
    }, markDenialOverride: ((String, String, PriceBookAuthority) -> Bool)? = nil) {
        self.removeCacheFile = removeCacheFile
        self.markDenialOverride = markDenialOverride
    }

    /// Shows the cached catalog for `organizationID` right away, then reloads every page.
    func refresh(api: APIClient, organizationID: String?, sessionGeneration: UUID,
                 authority: PriceBookAuthority? = nil, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        let apiGeneration = api.requestGeneration
        let requestedOrigin = api.normalizedOrigin
        let requested = PriceBookCatalogContext(organizationID: organizationID, sessionGeneration: sessionGeneration, authority: authority)
        if let previous = context, previous != requested, origin == requestedOrigin,
           previous.hasSameVerifiedScope(as: requested), canKeepSnapshot, lastAPIGeneration == apiGeneration {
            // Retire an older revision's request below and restart it, even if a forced reload
            // began within the freshness window. Its complete, verified rows can stay in place.
            if loadingRequest != nil { lastRefresh = nil }
            keptSnapshot = true
            context = requested
        } else if context != requested || origin != requestedOrigin {
            keptSnapshot = false
            context = requested
            origin = requestedOrigin
            self.organizationID = organizationID
            let denialScope = organizationID.flatMap { org in requestedOrigin.flatMap { origin in
                authority.map { PriceBookDenialScope(organizationID: org, origin: origin, authority: $0) }
            } }
            let nonDurableDenial = denialScope.map { nonDurableDenials.contains($0) } ?? false
            let denied = nonDurableDenial || (organizationID.flatMap { org in requestedOrigin.flatMap { origin in
                authority.map { PriceBookDenialMarker.isDenied(organizationID: org, origin: origin, authority: $0) }
            } } ?? false)
            let cached = denied ? nil : organizationID.flatMap { org in requestedOrigin.flatMap { origin in
                authority.flatMap { Self.readCache(org, origin: origin, authority: $0) }
            } }
            needsScopedRefresh = cached == nil && (organizationID.map(Self.hasLegacyCache) ?? false)
            hasCompleteSnapshot = cached != nil
            isPartial = false
            partialAPIGeneration = nil
            apply(cached ?? [])
            usage = organizationID.map { PriceBookUsageStore(organizationID: $0).load() } ?? [:]
            favorites = organizationID.map { PriceBookFavoritesStore(organizationID: $0).load() } ?? []
            lastRefresh = nil
            error = nil
            lastAPIGeneration = nil
            accessDenied = denied
            denialPersistenceFailure = nonDurableDenial
        } else if lastAPIGeneration != nil, lastAPIGeneration != apiGeneration {
            // The generation may reflect changed credentials or revoked authority.
            // Hide even a complete snapshot until a fresh request succeeds.
            lastRefresh = nil
            keptSnapshot = false
            hasCompleteSnapshot = false
            isPartial = false
            partialAPIGeneration = nil
            apply([])
        }
        guard let organizationID, let requestedOrigin, authority != nil else {
            loadingRequest?.task.cancel()
            loadingRequest = nil
            loading = false
            return
        }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.freshnessWindow { return }
        if let pending = loadingRequest, pending.context == requested, pending.apiGeneration == apiGeneration {
            await pending.task.value
            return
        }
        loadingRequest?.task.cancel()
        let request = UUID()
        lastAPIGeneration = apiGeneration
        loading = true
        // The catalog owns this work so closing its initiating view cannot strand other callers.
        let task = Task {
            await self.load(api: api, organizationID: organizationID, origin: requestedOrigin, context: requested,
                            apiGeneration: apiGeneration, request: request)
        }
        loadingRequest = (requested, apiGeneration, request, task)
        await task.value
    }

    private func load(api: APIClient, organizationID: String, origin requestedOrigin: String, context requested: PriceBookCatalogContext,
                      apiGeneration: UUID, request: UUID) async {
        let current: @MainActor () -> Bool = {
            self.context == requested && self.origin == requestedOrigin && self.loadingRequest?.id == request &&
                api.requestGeneration == apiGeneration && !Task.isCancelled
        }
        defer {
            if loadingRequest?.id == request {
                loadingRequest = nil
                loading = false
            }
        }
        do {
            var all: [PriceBookListItem] = []
            var seen = Set<String>()
            var cursor: String?
            var pages = 0
            // Never replace a useful complete offline snapshot with a partial refresh.
            let exposePages = !hasCompleteSnapshot || items.isEmpty
            repeat {
                guard current() else { return }
                let page = try await api.priceBookItems(limit: 200, cursor: cursor)
                guard current() else { return }
                accessDenied = false
                for item in page.items where seen.insert(item.id).inserted { all.append(item) }
                cursor = page.nextCursor
                pages += 1
                // Build the index once for the first page and once for the final
                // snapshot, rather than reindexing an ever-growing catalog per page.
                if exposePages, pages == 1, cursor != nil {
                    partialAPIGeneration = apiGeneration
                    apply(all)
                    isPartial = true
                }
            } while cursor != nil && pages < Self.maximumPages
            guard current() else { return }
            guard cursor == nil else {
                throw Problem(title: "Couldn't load the whole price book", status: nil,
                              detail: "Refresh the catalog before using items that are missing.")
            }
            apply(all)
            isPartial = false
            partialAPIGeneration = nil
            hasCompleteSnapshot = true
            lastRefresh = Date()
            error = nil
            if let authority = requested.authority,
               Self.writeCache(all, organizationID: organizationID, origin: requestedOrigin, authority: authority) {
                PriceBookDenialMarker.clear(organizationID: organizationID, origin: requestedOrigin, authority: authority)
                nonDurableDenials.remove(PriceBookDenialScope(organizationID: organizationID, origin: requestedOrigin, authority: authority))
                denialPersistenceFailure = false
            }
            needsScopedRefresh = false
        } catch is CancellationError {
        } catch {
            guard current() else { return }
            if let status = (error as? Problem)?.status, (400...499).contains(status), status != 408, status != 429 {
                // A definitive server rejection cannot fall back to previously authorized data.
                accessDenied = true
                hasCompleteSnapshot = false
                isPartial = false
                partialAPIGeneration = nil
                apply([])
                if let authority = requested.authority {
                    let marked = markDenialOverride?(organizationID, requestedOrigin, authority) ??
                        PriceBookDenialMarker.mark(organizationID: organizationID, origin: requestedOrigin, authority: authority)
                    let removed = removeCache(organizationID, origin: requestedOrigin, authority: authority)
                    denialPersistenceFailure = !marked && !removed
                    if denialPersistenceFailure {
                        nonDurableDenials.insert(PriceBookDenialScope(organizationID: organizationID, origin: requestedOrigin, authority: authority))
                    }
                }
            }
            self.error = PriceBookLoadError.message(for: error)
        }
    }

    func recordUse(_ itemID: String) {
        guard let organizationID else { return }
        usage = PriceBookUsageStore(organizationID: organizationID).record(itemID)
    }

    func toggleFavorite(_ itemID: String) {
        guard let organizationID else { return }
        favorites = PriceBookFavoritesStore(organizationID: organizationID).toggle(itemID)
    }

    func item(id: String) -> PriceBookListItem? {
        items.first { $0.id == id }
    }

    /// A partial page belongs to the precise API generation that returned it.
    func isCurrent(_ requested: PriceBookCatalogContext, api: APIClient) -> Bool {
        context == requested && requested.authority != nil && !accessDenied && origin != nil && origin == api.normalizedOrigin &&
        lastAPIGeneration == api.requestGeneration &&
        (!isPartial || partialAPIGeneration == api.requestGeneration)
    }

    private func apply(_ items: [PriceBookListItem]) {
        self.items = items
        index = PriceBookSearchIndex(items: items)
    }

    // MARK: Disk cache

    private struct CachedItem: Codable {
        let id, description, unit, kind, taxClassification: String
        let sellPrice: FieldMoney
        let revision: Int
    }

    private struct CachedCatalog: Codable {
        let version: Int
        let origin: String
        let actorID: String
        let policyVersion: Int
        let generation: String
        let items: [CachedItem]
    }

    private static var directory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PriceBook", isDirectory: true)
    }

    private static func cacheURL(_ organizationID: String) -> URL? {
        guard UUID(uuidString: organizationID) != nil else { return nil }
        return directory?.appendingPathComponent("\(organizationID.lowercased()).json")
    }

    private static func readCache(_ organizationID: String, origin: String, authority: PriceBookAuthority) -> [PriceBookListItem]? {
        guard let url = cacheURL(organizationID), let data = try? Data(contentsOf: url),
              let cached = try? ThorbisAPICoding.makeDecoder().decode(CachedCatalog.self, from: data),
              cached.version == 2, cached.origin == origin, cached.actorID == authority.actorID,
              cached.policyVersion == authority.policyVersion, cached.generation == authority.generation else { return nil }
        return cached.items.map {
            PriceBookListItem(id: $0.id, description: $0.description, unit: $0.unit, kind: $0.kind,
                              taxClassification: $0.taxClassification, sellPrice: $0.sellPrice,
                              revision: $0.revision, archivedAt: nil)
        }
    }

    private static func hasLegacyCache(_ organizationID: String) -> Bool {
        guard let url = cacheURL(organizationID), let data = try? Data(contentsOf: url) else { return false }
        return (try? ThorbisAPICoding.makeDecoder().decode([CachedItem].self, from: data)) != nil ||
            (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? Int == 1
    }

    private func removeCache(_ organizationID: String, origin: String, authority: PriceBookAuthority) -> Bool {
        guard let url = Self.cacheURL(organizationID) else { return false }
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        // If the file cannot be verified, do not assume the denial persisted.
        guard Self.readCache(organizationID, origin: origin, authority: authority) != nil else { return false }
        return removeCacheFile(url)
    }

    private static func writeCache(_ items: [PriceBookListItem], organizationID: String, origin: String, authority: PriceBookAuthority) -> Bool {
        guard let url = cacheURL(organizationID), let directory else { return false }
        let active = items.filter { $0.archivedAt == nil }.map {
            CachedItem(id: $0.id, description: $0.description, unit: $0.unit, kind: $0.kind,
                       taxClassification: $0.taxClassification, sellPrice: $0.sellPrice, revision: $0.revision)
        }
        guard let data = try? JSONEncoder().encode(CachedCatalog(version: 2, origin: origin, actorID: authority.actorID,
                                                                     policyVersion: authority.policyVersion, generation: authority.generation, items: active)) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return true
        } catch {
            return false
        }
    }

    /// Sign-out forgets every organization's cached price book and this session's copy.
    func clear() {
        organizationID = nil
        lastRefresh = nil
        keptSnapshot = false
        context = nil
        origin = nil
        needsScopedRefresh = false
        accessDenied = false
        denialPersistenceFailure = false
        lastAPIGeneration = nil
        partialAPIGeneration = nil
        loadingRequest?.task.cancel()
        loadingRequest = nil
        error = nil
        loading = false
        isPartial = false
        hasCompleteSnapshot = false
        usage = [:]
        favorites = []
        apply([])
        if let directory = Self.directory { try? FileManager.default.removeItem(at: directory) }
    }
}
