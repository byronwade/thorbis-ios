import Foundation

/// The two texts a company prints on its papers word for word: its license line (`license_text`)
/// and its terms (`document_terms`). The server tidies, counts and refuses them with one rule
/// (packages/validation paper-text.ts); this is that rule, so what is typed here is counted and
/// refused in the same words before it is sent. They are the only company facts that may be saved
/// empty, which takes the text off new papers.
enum PaperText: String, CaseIterable, Identifiable {
    case license = "license_text"
    case terms = "document_terms"

    var id: String { rawValue }
    var factKey: String { rawValue }

    static func isKey(_ key: String) -> Bool { PaperText(rawValue: key) != nil }

    var maxCharacters: Int { self == .license ? 500 : 10_000 }
    var maxLines: Int { self == .license ? 12 : 400 }

    /// When the server's catalog has no name for it.
    var name: String { self == .license ? "License and legal line" : "Terms" }

    var hint: String {
        switch self {
        case .license: "Many states ask for your license number on estimates and invoices. Example: Dale Okonkwo, Master Plumber, License M-41234."
        case .terms: "Prints on estimates, invoices and receipts, after the total and before the signature."
        }
    }

    var savedWords: String { self == .license ? "License line saved. New papers print it." : "Terms saved. New papers print them." }
    var removedWords: String { self == .license ? "License line removed. New papers leave it out." : "Terms removed. New papers leave them out." }
    var saveTitle: String { self == .license ? "Save license line" : "Save terms" }
    var removeTitle: String { self == .license ? "Remove license line" : "Remove terms" }

    /// The first line of a saved text, for its row in Company profile.
    func summary(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    // MARK: The rule

    /// What the paper's typefaces draw besides ASCII and the line break.
    private static let printable: [ClosedRange<UInt32>] = [
        0x00A1...0x00AC, 0x00AE...0x02FF, 0x0370...0x0377, 0x037A...0x037F, 0x0384...0x038A,
        0x038C...0x038C, 0x038E...0x03A1, 0x03A3...0x03E1, 0x03F0...0x0482, 0x048A...0x052F,
        0x1E00...0x1EFF, 0x2010...0x2027, 0x2030...0x205E, 0x20A0...0x20BF, 0x2100...0x214F,
        0x2212...0x2212,
    ]

    /// The text as the server keeps it: the same words on the same lines. Only what nobody can see
    /// changes: one kind of line break and space, no hidden marks, no spaces at a line's end, no
    /// blank lines around the text. Applying it twice changes nothing.
    static func tidy(_ raw: String) -> String {
        var seen = String.UnicodeScalarView()
        var afterReturn = false
        for scalar in raw.unicodeScalars {
            let returned = afterReturn
            afterReturn = false
            switch scalar.value {
            case 0x000D:
                seen.append("\n"); afterReturn = true
            case 0x000A:
                if !returned { seen.append("\n") }
            case 0x000B, 0x000C, 0x0085, 0x2028, 0x2029:
                seen.append("\n")
            case 0x0009:
                seen.append(" ")
            default:
                if scalar.properties.generalCategory == .spaceSeparator { seen.append(" ") }
                else if scalar.properties.generalCategory != .format, !scalar.properties.isVariationSelector { seen.append(scalar) }
            }
        }
        let trimmed = NameRule.tidy(String(seen))
        // Spaces before a line break go, the ones that open the next line stay.
        var lines = trimmed.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
        for index in lines.indices.dropLast() {
            while lines[index].last == " " { lines[index].removeLast() }
        }
        return lines.map { String(String.UnicodeScalarView($0)) }.joined(separator: "\n")
    }

    /// Why a tidied text can't go on a paper, in the server's words; nil when it can. Empty can.
    func problem(_ text: String) -> String? {
        let count = text.unicodeScalars.count
        if count > maxCharacters {
            return "Use \(Self.number(maxCharacters)) characters or fewer. This has \(Self.number(count))."
        }
        let lines = text.unicodeScalars.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        if lines > maxLines { return "Use \(Self.number(maxLines)) lines or fewer. This has \(Self.number(lines))." }
        guard let wrong = text.unicodeScalars.first(where: { !Self.isPrintable($0.value) }) else { return nil }
        return Self.isVisible(wrong)
            ? "Papers cannot print \(String(Character(wrong))) yet. Take it out or write it another way."
            : "Papers cannot print a hidden character in this text. Type it again."
    }

    private static func isPrintable(_ point: UInt32) -> Bool {
        point == 0x0A || (0x20...0x7E).contains(point) || printable.contains { $0.contains(point) }
    }

    /// A letter, number, mark of punctuation or sign: something a person can find in what they typed.
    private static func isVisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            true
        default:
            false
        }
    }

    /// "10,000", the same in every region, as the server writes it.
    private static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    // MARK: An edit

    struct Edit: Equatable {
        /// The text as the server keeps it.
        let text: String
        let changed: Bool
        /// Saving now takes the text off papers.
        let removes: Bool
        let problem: String?
        /// How much room is left near the limit, and what a change does not touch.
        let note: String?
    }

    func edit(saved: String, typed: String) -> Edit {
        let text = Self.tidy(typed)
        let changed = text != saved
        let count = text.unicodeScalars.count
        var notes: [String] = []
        // The count shows once four fifths of the room is used.
        if count * 5 >= maxCharacters * 4 { notes.append("\(Self.number(count)) of \(Self.number(maxCharacters)) characters.") }
        if changed, !saved.isEmpty { notes.append("Papers you already sent keep the old text.") }
        return Edit(text: text, changed: changed, removes: changed && text.isEmpty,
                    problem: changed ? problem(text) : nil,
                    note: notes.isEmpty ? nil : notes.joined(separator: " "))
    }
}
