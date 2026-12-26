import Foundation

/// What one failed send means for the rest of the saved work on this phone.
enum OutboxSendFailure: Equatable {
    /// The server refused the change itself. It waits for the person, with the server's reason.
    case refused
    /// Nothing else would get through either: no signal, the sign-in ended, or too many requests.
    /// The whole queue waits for the next sync.
    case stopsEverything
    /// The server answered, and failed on this one change (any 5xx, picture storage not answering,
    /// or an answer this app can't read). Only later work on the same job waits behind it.
    case holdsTheJob

    /// - Parameters:
    ///   - status: the HTTP status of the answer, or nil when there was none.
    ///   - lostConnection: the request found no signal or got no answer in time.
    ///   - pictureStorage: the failure came from picture storage, a different server. Our own server
    ///     had just answered, so the other jobs' work is still tried. If the signal really went, the
    ///     next request finds that out and stops everything. Whatever its status, it never refuses
    ///     the change itself: a 403 there is an upload address that ran out, and the next try gets a
    ///     new one.
    static func of(status: Int?, lostConnection: Bool, pictureStorage: Bool = false) -> OutboxSendFailure {
        if pictureStorage { return .holdsTheJob }
        if lostConnection { return .stopsEverything }
        guard let status else { return .holdsTheJob }
        switch status {
        case 401, 408, 429: return .stopsEverything
        case 400..<500: return .refused
        default: return .holdsTheJob
        }
    }

    /// Whether `/v1/commands` turned this one change down for good. It answers 200 for the batch and
    /// names the kind of failure for each change. In these kinds the server failed, or was too busy,
    /// and applied nothing, so the change waits like any other the server failed on.
    static func isRefusal(category: String?) -> Bool {
        switch category {
        case "internal", "dependency", "capacity", "rate_limited", "timeout", "unauthenticated": false
        default: true
        }
    }
}

/// A saved change the server keeps failing on: how often, since when, and when to try again.
struct OutboxRetry: Codable, Equatable {
    private(set) var failures: Int
    /// The first failure in a row.
    private(set) var since: Date
    private(set) var last: Date

    init(at date: Date) {
        failures = 1
        since = date
        last = date
    }

    mutating func failedAgain(at date: Date) {
        failures += 1
        last = date
        // The clock was set back since: count from the time it shows now, or the person is not told
        // until it has caught up.
        if date < since { since = date }
    }

    /// Waits 1, 2, 4 and 8 minutes, then 15 minutes between every try. Short enough that a brief
    /// outage clears while the person is still on the job, long enough not to load a server that is
    /// already struggling.
    static let longestWait: TimeInterval = 15 * 60
    static func wait(afterFailures count: Int) -> TimeInterval {
        min(60 * pow(2, Double(max(0, min(count, 10) - 1))), longestWait)
    }

    var nextTry: Date { last.addingTimeInterval(Self.wait(afterFailures: failures)) }

    /// A phone whose clock was set back since the last try sends at once instead of waiting on a
    /// time that may be days away.
    func isDue(at now: Date) -> Bool { now >= nextTry || now < last }

    /// The rule for telling the person: at least three failed tries spread over half an hour. One or
    /// two failures, or a few within minutes, are an outage that clears by itself. After half an
    /// hour it may not, and the person is often still close enough to the job to do something.
    static let longAfter: TimeInterval = 30 * 60
    var isLong: Bool { failures >= 3 && last.timeIntervalSince(since) >= Self.longAfter }

    /// How long the open app sleeps before it tries held work again: a second past the time, so it
    /// never wakes just before it. Never longer than the longest wait there is, so a clock set back
    /// a day doesn't keep it asleep for a day.
    static func sleep(until due: Date, from now: Date) -> TimeInterval {
        min(max(5, due.timeIntervalSince(now) + 1), max(longestWait, OutboxPhotoHold.askAfter) + 1)
    }

    /// The question before the person discards work the server never answered for: it can already
    /// be there, so adding it a second time is the risk.
    static let discardWarning = "This phone stops trying to send this change. Thorbis may already have it, so check before you add it again. Later changes to this job can then go."

    var reason: String {
        "Thorbis tried \(failures) times and couldn\u{2019}t save this. It\u{2019}s safe on this phone, and we keep trying. Later changes to this job wait for it."
    }
}

/// A finished job that waits because its photos are still on this phone.
///
/// The rule: it waits up to half an hour while the photos send. After that the server's live
/// closeout answers for that job. When the job needs no more photos than the server already has, the
/// completion is sent and the photos stay on the phone and keep sending (the server takes photos for
/// a completed job). When the job needs one of them, or the server gives no live answer, the job
/// stays open, both stay on the phone, and the review says why. The server checks its own rules
/// again when the completion arrives, so a rule changed in between can refuse it but never lets a
/// job close without the photo it needs. When the server refuses that look for good (the job is gone
/// or no longer this person's), the completion is sent too: its refusal is what tells the person.
/// No photo is ever removed before the server has stored it.
struct OutboxPhotoHold: Codable, Equatable {
    /// When this phone first reached the server and still had the job's photos.
    let since: Date
    /// When the closeout was last asked.
    private(set) var asked: Date?
    /// The server's last live answer: this job can't be completed without photos still on the phone.
    private(set) var needsPhotos = false

    init(at date: Date) { since = date }

    static let askAfter: TimeInterval = 30 * 60
    static let askAgainAfter: TimeInterval = 15 * 60
    var nextAsk: Date { asked?.addingTimeInterval(Self.askAgainAfter) ?? since.addingTimeInterval(Self.askAfter) }

    /// - Parameter now: the time on this phone.
    /// - Parameter personAsked: the person tapped Send now (or the completion was already let go once
    ///   and the server failed on it), so the wait between two looks is skipped. The first half hour
    ///   is not: the photos may simply be next in line.
    func shouldAsk(at now: Date, personAsked: Bool) -> Bool {
        if now < since { return true }
        return personAsked ? now >= since.addingTimeInterval(Self.askAfter) : now >= nextAsk
    }

    mutating func noteAnswer(needsPhotos: Bool, at date: Date) {
        asked = date
        self.needsPhotos = needsPhotos
    }

    /// The server gave no live answer: keep what it said last and ask again later.
    mutating func noteNoAnswer(at date: Date) { asked = date }

    static let reason = "This job needs its photos before it can be completed, and they haven\u{2019}t uploaded yet. Both are safe on this phone, and we keep trying."
}
