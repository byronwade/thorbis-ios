import Foundation

/// A version 7 UUID (RFC 9562): 48 bits of the time in milliseconds, then random bits. Written in
/// lowercase, the way the server writes its own ids, so it can be the id of the record it makes.
enum TimeOrderedUUID {
    static func string(at date: Date = .now) -> String {
        var generator = SystemRandomNumberGenerator()
        return string(at: date, using: &generator)
    }

    static func string(at date: Date, using generator: inout some RandomNumberGenerator) -> String {
        // A clock before 1970 or past the 48 bits still makes a well-formed id.
        let milliseconds = UInt64(min(max(0, date.timeIntervalSince1970 * 1000), Double(UInt64(1) << 48 - 1)))
        let random = (generator.next() as UInt64, generator.next() as UInt64)
        let high = milliseconds << 16 | 0x7000 | random.0 & 0x0FFF
        let low = 0x8000_0000_0000_0000 | random.1 & 0x3FFF_FFFF_FFFF_FFFF
        let digits = [high, low].map { word -> String in
            let hex = String(word, radix: 16)
            return String(repeating: "0", count: 16 - hex.count) + hex
        }.joined()
        let groups = [(0, 8), (8, 4), (12, 4), (16, 4), (20, 12)]
        return groups.map { String(digits.dropFirst($0.0).prefix($0.1)) }.joined(separator: "-")
    }
}

/// The key an open form sends with the one record it makes (`Idempotency-Key` on POST /v1/jobs,
/// /v1/customers and /v1/estimates), so pressing Save again on a weak signal never makes a second.
///
/// The rule:
/// - The key is made when the form opens and stays the same for every try, also when the person
///   changed the form between two tries. The server makes the record with the key as its id, so
///   whichever try got through first is the record, and every later try gets that record back.
/// - So after a try with no answer, the record that comes back can carry what the form said then,
///   not what it says now. That is not an error and nothing is sent again: the form compares the
///   record with what it holds, and when they differ the person is told the first try was saved
///   and is shown that record, where they can change it. A new key there would make a second one.
/// - A try the server refused, or one that never left the phone, made nothing, so it can't be the
///   record that comes back.
/// - A server may instead refuse a try that says something else than the one it saved (409, "This was
///   already saved with other details. Find it in the list before you create it again."). It makes
///   nothing, and that sentence is shown as it is.
/// - A server that doesn't know the header ignores it and makes a record for each try, as before.
/// - Without signal the form hands the record to the queue under the same key, with when the first
///   try that may have been saved started, so the queue looks for that one before it sends its own
///   (`FieldOutbox.keepCustomer`, `keepJob`).
struct NewRecordKey<Facts: Equatable> {
    let value: String
    /// What each try said that may have been saved without this phone hearing so.
    private var unheard: [Facts] = []
    /// When the first of those tries started.
    private(set) var mayBeSavedSince: Date?

    init(now: Date = .now) { value = TimeOrderedUUID.string(at: now) }

    /// Notes what this try says, before it is sent, and gives the key to send with it.
    @discardableResult
    mutating func sending(_ facts: Facts, now: Date = .now) -> String {
        if unheard.isEmpty { mayBeSavedSince = now }
        unheard.append(facts)
        return value
    }

    /// The try just sent didn't come back with a record.
    mutating func failed(with error: Error) {
        let madeNothing = RetryKey<String>.isDefinite(error) || (error as? Problem)?.neverSent == true
        if madeNothing, !unheard.isEmpty { unheard.removeLast() }
        if unheard.isEmpty { mayBeSavedSince = nil }
    }

    /// Whether the record that came back can be from a try that said something else.
    func mayHoldEarlierFacts(than facts: Facts) -> Bool { unheard.contains { $0 != facts } }
}

extension FieldJobCreate {
    /// The saved job says what this form says: who it's for, what, where and the notes.
    func matches(_ saved: JobRecord) -> Bool {
        func text(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        return isFor(saved.customerId) && text(saved.title) == text(title)
            && saved.locationId?.lowercased() == locationId?.lowercased() && text(saved.notes) == text(notes)
    }

    func isFor(_ customerID: String) -> Bool { customerId.lowercased() == customerID.lowercased() }
}
