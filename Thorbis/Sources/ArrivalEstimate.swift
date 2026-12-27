import Foundation

/// What "On my way" says about when the tech gets there. The server turns the minutes into a clock
/// time and puts it in the customer's on-the-way email; with none, the email gives no time.
enum ArrivalEstimate: Hashable {
    /// The drive this phone worked out, when it has one.
    case drive
    case none
    case minutes(Int)

    /// The web's choices (My day), for a drive this phone can't work out or a tech who knows better.
    static let choices = [15, 30, 45, 60]

    /// The minutes to send. A drive is rounded up to the next five, so the time the customer reads
    /// is not one the tech is sure to miss. The server takes 1 to 240.
    func sent(drive: Int?) -> Int? {
        switch self {
        case .none: nil
        case .minutes(let value): Self.allowed(value)
        case .drive: drive.flatMap(Self.rounded)
        }
    }

    static func rounded(_ drive: Int) -> Int? {
        guard drive > 0 else { return nil }
        return allowed((drive + 4) / 5 * 5)
    }

    private static func allowed(_ minutes: Int) -> Int? { (1...240).contains(minutes) ? minutes : nil }

    /// "20 min", "None".
    func words(drive: Int?) -> String { sent(drive: drive).map { "\($0) min" } ?? "None" }
}
