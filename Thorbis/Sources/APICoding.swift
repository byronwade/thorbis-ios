import Foundation

/// Shared JSON and ISO-8601 coding factories for the Thorbis iOS client.
/// Each call returns a fresh instance so callers never share mutable
/// formatter or decoder state under Swift 6 strict concurrency.
enum ThorbisAPICoding {
    static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    static func makeEncoder() -> JSONEncoder {
        JSONEncoder()
    }

    static func makeISO8601Formatter(fractionalSeconds: Bool = false) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        if fractionalSeconds {
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        }
        return formatter
    }

    static func formatISO8601(_ date: Date, fractionalSeconds: Bool = false) -> String {
        makeISO8601Formatter(fractionalSeconds: fractionalSeconds).string(from: date)
    }

    static func parseISO8601(_ string: String) -> Date? {
        makeISO8601Formatter(fractionalSeconds: true).date(from: string)
            ?? makeISO8601Formatter(fractionalSeconds: false).date(from: string)
    }
}
