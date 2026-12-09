import Foundation

/// One reference number per record, the same on the iPhone, the web and customer paper
/// (BYR-1801, BYR-1515): kind, a dash, then the last six hex digits of the id in capitals,
/// such as `JOB-E2A4C9`. The tail is the random part of a UUIDv7; the head is the creation
/// time and repeats for records made in the same minute. Six digits give 16.7M values per kind.
enum RecordReference {
    static func tail(_ id: some StringProtocol) -> String {
        String(id.filter { $0 != "-" }.suffix(6)).uppercased()
    }

    static func job(_ id: some StringProtocol) -> String { "JOB-\(tail(id))" }
    static func estimate(_ id: some StringProtocol) -> String { "EST-\(tail(id))" }
    static func invoice(_ id: some StringProtocol) -> String { "INV-\(tail(id))" }
}
