import Foundation

/// Text limits counted the way the server counts them. Valibot's maxLength counts UTF-16 units (JavaScript
/// string length); the team role reason counts code points. Swift's count is whole characters, and an emoji
/// is one character but two or more units, so a form must not use count or prefix(n) against a server limit.
enum ServerTextLength {
    static func fitsUTF16(_ text: String, limit: Int) -> Bool { text.utf16.count <= limit }
    static func fitsCodePoints(_ text: String, limit: Int) -> Bool { text.unicodeScalars.count <= limit }
    /// The longest run of whole characters from the start whose UTF-16 units stay within the limit.
    static func cutUTF16(_ text: String, limit: Int) -> String { cut(text, limit: limit) { $0.utf16.count } }
    /// The longest run of whole characters from the start whose code points stay within the limit.
    static func cutCodePoints(_ text: String, limit: Int) -> String { cut(text, limit: limit) { $0.unicodeScalars.count } }

    /// Walks the text one whole character at a time and stops before the first character that would take
    /// the running total over the limit. Text that already fits comes back unchanged.
    private static func cut(_ text: String, limit: Int, size: (Character) -> Int) -> String {
        var total = 0
        var end = text.startIndex
        for index in text.indices {
            let next = total + size(text[index])
            if next > limit { break }
            total = next
            end = text.index(after: index)
        }
        return String(text[..<end])
    }
}
