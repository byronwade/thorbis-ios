import Foundation

// MARK: - The server's name rule, copied (BYR-1901)
//
// This file is a copy of the server's name rule in Thorbis-TanStack
// `packages/validation/src/person-name.ts` (BYR-1899). It is not an iPhone rule: the server decides,
// and this copy only lets a form say the server's words before it sends. Change it only together
// with that file and its vector file (`ThorbisTests/person-name-vectors.json`, whose SHA-256 the unit
// tests pin). Lengths count Unicode code points, as the server does, never characters as a person
// sees them. The refused code points are fixed ranges, as on the server, so the rule does not move
// when the OS updates its Unicode tables; only the mark and visible tests read those tables.

/// The six reasons the server gives for a refused name. Raw values are the server's own strings.
enum NameProblem: String, CaseIterable, Sendable {
    case notText = "not_text"
    case empty = "empty"
    case noVisibleCharacter = "no_visible_character"
    case surroundingSpace = "surrounding_space"
    case refusedCharacter = "refused_character"
    case tooLong = "too_long"
}

/// Whose name: a person's (100 code points) or a company's (120 code points).
enum NameKind: Sendable {
    case person
    case company

    var maxCodePoints: Int {
        switch self {
        case .person: return NameRule.personMaxCodePoints
        case .company: return NameRule.companyMaxCodePoints
        }
    }

    var refusedCode: String {
        switch self {
        case .person: return NameRule.personRefusedCode
        case .company: return NameRule.companyRefusedCode
        }
    }

    var whose: String {
        switch self {
        case .person: return "your name"
        case .company: return "the company name"
        }
    }

    /// True for "INVALID_PERSON_NAME" and "INVALID_COMPANY_NAME", false for anything else.
    static func isRefusalCode(_ code: String) -> Bool {
        code == NameRule.personRefusedCode || code == NameRule.companyRefusedCode
    }
}

enum NameRule {
    static let personMaxCodePoints = 100
    static let companyMaxCodePoints = 120
    static let personRefusedCode = "INVALID_PERSON_NAME"
    static let companyRefusedCode = "INVALID_COMPANY_NAME"
    /// At most this many combining marks in a row.
    static let maxMarkRun = 8
    static let blackFlag: UInt32 = 0x1F3F4

    /// JavaScript's `trim()` set (WhiteSpace and LineTerminator): U+FEFF is in, U+0085 is out.
    static let trimSet: Set<UInt16> = [
        0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x00A0, 0x1680, 0x2000, 0x2001, 0x2002,
        0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F,
        0x205F, 0x3000, 0xFEFF,
    ]

    /// Refused ranges R1-R8, R11 (U+FDD0-FDEF) and R12, inclusive, in the server's order.
    static let refusedRanges: [ClosedRange<UInt32>] = [
        0x0000...0x001F, // R1 C0 controls
        0x007F...0x007F, // R2 DEL
        0x0080...0x009F, // R3 C1 controls, U+0085 included
        0x2028...0x2029, // R4 line and paragraph separators
        0x202A...0x202E, // R5 bidi embeddings and overrides
        0x2066...0x2069, // R6 bidi isolates
        0x00AD...0x00AD, // R7 soft hyphen
        0x2060...0x2065, // R7
        0x206A...0x206F, // R7
        0xFEFF...0xFEFF, // R7
        0xFFF0...0xFFFB, // R7
        0x115F...0x1160, // R8 Hangul fillers
        0x3164...0x3164, // R8
        0xFFA0...0xFFA0, // R8
        0x2800...0x2800, // R8 braille blank
        0xFDD0...0xFDEF, // R11 noncharacters
        0x0600...0x0605, // R12 other format controls and reserved default-ignorables
        0x06DD...0x06DD,
        0x070F...0x070F,
        0x0890...0x0891,
        0x08E2...0x08E2,
        0x17B4...0x17B5,
        0x110BD...0x110BD,
        0x110CD...0x110CD,
        0x13430...0x1343F,
        0x1BCA0...0x1BCA3,
        0x1D173...0x1D17A,
        0xE0080...0xE00FF,
        0xE01F0...0xE0FFF,
    ]

    /// Code points that draw nothing although they are letters or symbols (R8).
    static let fillers: Set<UInt32> = [0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800]

    /// The three RGI tag sequences (England, Scotland, Wales). Other tags are R9.
    static let flagTags: [[UInt32]] = [
        [0xE0067, 0xE0062, 0xE0065, 0xE006E, 0xE0067, 0xE007F],
        [0xE0067, 0xE0062, 0xE0073, 0xE0063, 0xE0074, 0xE007F],
        [0xE0067, 0xE0062, 0xE0077, 0xE006C, 0xE0073, 0xE007F],
    ]

    /// The rule on a typed or tidied name. nil means the server would accept it.
    static func check(_ value: String, kind: NameKind) -> NameProblem? {
        check(utf16: Array(value.utf16), kind: kind)
    }

    /// The rule on raw UTF-16 units, which may hold lone surrogates. nil `units` means
    /// "the value is not text" (a JSON null, number, array, object or boolean).
    static func check(utf16 units: [UInt16]?, kind: NameKind) -> NameProblem? {
        guard let units else { return .notText }
        if units.allSatisfy({ trimSet.contains($0) }) { return .empty }
        let points = codePoints(units)
        if let points, !points.contains(where: { !fillers.contains($0) && isVisible($0) }) {
            return .noVisibleCharacter
        }
        if trimSet.contains(units[0]) || trimSet.contains(units[units.count - 1]) { return .surroundingSpace }
        guard let points else { return .refusedCharacter }
        // A mark needs a base before it. A kept invisible code point (ZWJ, ZWSP, LRM ...) is not a
        // base and does not end a run of marks.
        var markRun = 0
        var hasBase = false
        var i = 0
        while i < points.count {
            let c = points[i]
            if c == blackFlag && i + 1 < points.count && isTag(points[i + 1]) {
                let n = flagLength(points, at: i)
                if n == 0 { return .refusedCharacter }
                i += n
                markRun = 0
                hasBase = true
                continue
            }
            if isTag(c) || isRefused(c) { return .refusedCharacter }
            if isMark(c) {
                markRun += 1
                if !hasBase || markRun > maxMarkRun { return .refusedCharacter }
            } else if !isKeptInvisible(c) {
                markRun = 0
                hasBase = true
            }
            i += 1
        }
        if points.count > kind.maxCodePoints { return .tooLong }
        return nil
    }

    /// The web's words for a problem, character for character.
    static func message(_ problem: NameProblem, kind: NameKind) -> String {
        let w = kind.whose
        let m = kind.maxCodePoints
        switch problem {
        case .notText, .empty, .noVisibleCharacter:
            return "Add \(w)."
        case .surroundingSpace:
            return "Remove the spaces at the start and end of \(w)."
        case .refusedCharacter:
            return "Type \(w) again on one line. Some characters in it cannot be used."
        case .tooLong:
            return "Use \(m) characters or fewer for \(w)."
        }
    }

    /// The client tidy: hidden marks out (tags outside the three flags too), trimmed with
    /// `trimSet`, then composed to NFC. Line breaks and tabs inside the name stay, so the check
    /// still names them.
    static func tidy(_ raw: String) -> String {
        let scalars = Array(raw.unicodeScalars)
        let points = scalars.map(\.value)
        var kept = String.UnicodeScalarView()
        var i = 0
        while i < points.count {
            let n = flagLength(points, at: i)
            if n > 0 {
                kept.append(contentsOf: scalars[i..<(i + n)])
                i += n
                continue
            }
            if isTag(points[i]) || isHiddenMark(points[i]) {
                i += 1
                continue
            }
            kept.append(scalars[i])
            i += 1
        }
        var units = Array(String(kept).utf16)
        while let first = units.first, trimSet.contains(first) { units.removeFirst() }
        while let last = units.last, trimSet.contains(last) { units.removeLast() }
        let trimmed = String(decoding: units, as: UTF16.self)
        return trimmed.precomposedStringWithCanonicalMapping
    }

    // Internal (not private) so the tests can reach them; no view calls them.

    /// Code points of UTF-16 units, or nil when they hold a lone surrogate (R10).
    static func codePoints(_ units: [UInt16]) -> [UInt32]? {
        var points: [UInt32] = []
        points.reserveCapacity(units.count)
        var j = 0
        while j < units.count {
            let unit = units[j]
            if (0xD800...0xDBFF).contains(unit) {
                if j + 1 < units.count, (0xDC00...0xDFFF).contains(units[j + 1]) {
                    points.append((UInt32(unit) - 0xD800) * 0x400 + (UInt32(units[j + 1]) - 0xDC00) + 0x10000)
                    j += 2
                    continue
                }
                return nil
            }
            if (0xDC00...0xDFFF).contains(unit) { return nil }
            points.append(UInt32(unit))
            j += 1
        }
        return points
    }

    /// R1-R8, R11 and R12 for one code point. R9 (tags) and R10 (lone surrogates) need context.
    static func isRefused(_ c: UInt32) -> Bool {
        if (c & 0xFFFE) == 0xFFFE { return true } // R11: U+xFFFE and U+xFFFF on every plane
        return refusedRanges.contains { $0.contains(c) }
    }

    static func isTag(_ c: UInt32) -> Bool {
        c >= 0xE0000 && c <= 0xE007F
    }

    /// Kept code points that draw nothing and are not marks: ALM, U+180E, U+200B-U+200F.
    static func isKeptInvisible(_ c: UInt32) -> Bool {
        c == 0x061C || c == 0x180E || (0x200B...0x200F).contains(c)
    }

    /// R5, R6, R7, R12: invisible marks a person cannot see in a pasted name. Its own list, as on
    /// the server, not derived from `refusedRanges`.
    static func isHiddenMark(_ c: UInt32) -> Bool {
        (0x202A...0x202E).contains(c)
            || (0x2066...0x2069).contains(c)
            || c == 0x00AD
            || (0x2060...0x2065).contains(c)
            || (0x206A...0x206F).contains(c)
            || c == 0xFEFF
            || (0xFFF0...0xFFFB).contains(c)
            || (0x0600...0x0605).contains(c)
            || c == 0x06DD
            || c == 0x070F
            || (0x0890...0x0891).contains(c)
            || c == 0x08E2
            || (0x17B4...0x17B5).contains(c)
            || c == 0x110BD
            || c == 0x110CD
            || (0x13430...0x1343F).contains(c)
            || (0x1BCA0...0x1BCA3).contains(c)
            || (0x1D173...0x1D17A).contains(c)
            || (0xE0080...0xE00FF).contains(c)
            || (0xE01F0...0xE0FFF).contains(c)
    }

    /// `\p{M}`: Mn, Mc or Me.
    static func isMark(_ c: UInt32) -> Bool {
        guard let s = Unicode.Scalar(c) else { return false }
        switch s.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// `[\p{L}\p{N}\p{P}\p{S}]`.
    static func isVisible(_ c: UInt32) -> Bool {
        guard let s = Unicode.Scalar(c) else { return false }
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    /// Length of the kept flag sequence that starts at `index`, or 0.
    static func flagLength(_ points: [UInt32], at index: Int) -> Int {
        guard index < points.count, points[index] == blackFlag else { return 0 }
        for tags in flagTags {
            var matches = true
            for k in 0..<6 {
                let at = index + 1 + k
                if at >= points.count || points[at] != tags[k] {
                    matches = false
                    break
                }
            }
            if matches { return 7 }
        }
        return 0
    }
}
