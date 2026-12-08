import Foundation
#if canImport(Thorbis)
@testable import Thorbis
#endif

/// Runs the web's name vector file (Thorbis-TanStack `packages/validation/test/person-name-vectors.json`,
/// copied here as `person-name-vectors.json`) through the Swift copy of the server's name rule.
///
/// Shared by `NameRuleTests` (the unit tests) and `scripts/tests/name_rule_host.swift` (the same
/// checks on Linux), so both run the same test. It reads the file with its own small JSON reader
/// instead of `JSONDecoder`: that reader keeps U+0000, keeps a `\ud800` escape as one raw UTF-16
/// unit (as JavaScript's `JSON.parse` does) and keeps the JSON type of every input.
enum NameRuleVectors {
    /// SHA-256 of the reviewed vector file. Change it only together with a new copy of the web file.
    static let reviewedSHA256 = "35df341c8d131861320091c5ede199531d1c5c30209a92a9521b4892f4e05c48"

    /// Said once when the format sweep finds anything (lead decision 6).
    static let formatSweepNote = "A format sweep failure means this runtime knows a format or ignorable code point that the server's fixed ranges do not hold; the Swift port is not at fault (follow-up F3)."

    // MARK: JSON reader

    indirect enum JSON: Equatable, Sendable {
        case object([String: JSON])
        case array([JSON])
        /// A JSON string as UTF-16 units, lone surrogates kept.
        case string([UInt16])
        case number(Double)
        case bool(Bool)
        case null

        subscript(key: String) -> JSON? {
            if case .object(let members) = self { return members[key] }
            return nil
        }

        var array: [JSON]? {
            if case .array(let items) = self { return items }
            return nil
        }

        var units: [UInt16]? {
            if case .string(let units) = self { return units }
            return nil
        }

        var number: Double? {
            if case .number(let value) = self { return value }
            return nil
        }

        /// The value as text, for failure lines.
        var text: String {
            if case .string(let units) = self { return String(decoding: units, as: UTF16.self) }
            return "\(self)"
        }
    }

    struct ParseError: Error, CustomStringConvertible {
        let description: String
    }

    static func parse(_ data: Data) throws -> JSON {
        var reader = Reader(bytes: Array(data))
        reader.skipSpace()
        let value = try reader.value()
        reader.skipSpace()
        guard reader.index == reader.bytes.count else { throw ParseError(description: "extra bytes at \(reader.index)") }
        return value
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func value() throws -> JSON {
            guard index < bytes.count else { throw ParseError(description: "a value is missing at the end") }
            switch bytes[index] {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): return try literal("true", .bool(true))
            case UInt8(ascii: "f"): return try literal("false", .bool(false))
            case UInt8(ascii: "n"): return try literal("null", .null)
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return try number()
            default: throw ParseError(description: "unexpected byte \(bytes[index]) at \(index)")
            }
        }

        private mutating func expect(_ byte: UInt8) throws {
            guard index < bytes.count, bytes[index] == byte else {
                throw ParseError(description: "expected \(Character(Unicode.Scalar(byte))) at \(index)")
            }
            index += 1
        }

        private mutating func object() throws -> JSON {
            try expect(UInt8(ascii: "{"))
            var members: [String: JSON] = [:]
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(members) }
            while true {
                skipSpace()
                let key = String(decoding: try string(), as: UTF16.self)
                skipSpace()
                try expect(UInt8(ascii: ":"))
                skipSpace()
                members[key] = try value()
                skipSpace()
                guard index < bytes.count else { throw ParseError(description: "an object is not closed") }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                try expect(UInt8(ascii: "}"))
                return .object(members)
            }
        }

        private mutating func array() throws -> JSON {
            try expect(UInt8(ascii: "["))
            var items: [JSON] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
            while true {
                skipSpace()
                items.append(try value())
                skipSpace()
                guard index < bytes.count else { throw ParseError(description: "an array is not closed") }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                try expect(UInt8(ascii: "]"))
                return .array(items)
            }
        }

        private mutating func literal(_ word: String, _ result: JSON) throws -> JSON {
            for byte in word.utf8 { try expect(byte) }
            return result
        }

        private mutating func number() throws -> JSON {
            let start = index
            while index < bytes.count, "+-0123456789.eE".utf8.contains(bytes[index]) { index += 1 }
            let text = String(decoding: bytes[start..<index], as: UTF8.self)
            guard let value = Double(text) else { throw ParseError(description: "bad number \(text) at \(start)") }
            return .number(value)
        }

        /// A JSON string as UTF-16 units. A `\u` escape appends its one unit as it is, with no
        /// pairing, so a lone surrogate stays a lone surrogate.
        private mutating func string() throws -> [UInt16] {
            try expect(UInt8(ascii: "\""))
            var units: [UInt16] = []
            while true {
                guard index < bytes.count else { throw ParseError(description: "a string is not closed") }
                let byte = bytes[index]
                if byte == UInt8(ascii: "\"") { index += 1; return units }
                if byte == UInt8(ascii: "\\") {
                    index += 1
                    guard index < bytes.count else { throw ParseError(description: "an escape is cut off") }
                    let escape = bytes[index]
                    index += 1
                    switch escape {
                    case UInt8(ascii: "\""): units.append(0x22)
                    case UInt8(ascii: "\\"): units.append(0x5C)
                    case UInt8(ascii: "/"): units.append(0x2F)
                    case UInt8(ascii: "b"): units.append(0x08)
                    case UInt8(ascii: "f"): units.append(0x0C)
                    case UInt8(ascii: "n"): units.append(0x0A)
                    case UInt8(ascii: "r"): units.append(0x0D)
                    case UInt8(ascii: "t"): units.append(0x09)
                    case UInt8(ascii: "u"):
                        guard index + 4 <= bytes.count else { throw ParseError(description: "a \\u escape is cut off") }
                        var unit: UInt16 = 0
                        for digit in bytes[index..<index + 4] {
                            let value = try Self.hex(digit)
                            unit = unit &* 16 &+ value
                        }
                        index += 4
                        units.append(unit)
                    default:
                        throw ParseError(description: "unknown escape at \(index - 1)")
                    }
                    continue
                }
                guard byte >= 0x20 else { throw ParseError(description: "a control byte inside a string at \(index)") }
                if byte < 0x80 {
                    units.append(UInt16(byte))
                    index += 1
                    continue
                }
                // One UTF-8 sequence: its scalar goes in as one or two UTF-16 units.
                let (length, lead, smallest): (Int, UInt32, UInt32) =
                    byte >= 0xF8 ? (0, 0, 0)
                    : byte >= 0xF0 ? (4, UInt32(byte & 0x07), 0x10000)
                    : byte >= 0xE0 ? (3, UInt32(byte & 0x0F), 0x800)
                    : byte >= 0xC0 ? (2, UInt32(byte & 0x1F), 0x80) : (0, 0, 0)
                guard length > 0, index + length <= bytes.count else { throw ParseError(description: "bad UTF-8 at \(index)") }
                var value = lead
                for next in bytes[(index + 1)..<(index + length)] {
                    guard next & 0xC0 == 0x80 else { throw ParseError(description: "bad UTF-8 at \(index)") }
                    value = value << 6 | UInt32(next & 0x3F)
                }
                guard value >= smallest, let scalar = Unicode.Scalar(value) else { throw ParseError(description: "bad UTF-8 at \(index)") }
                units.append(contentsOf: scalar.utf16)
                index += length
            }
        }

        private static func hex(_ digit: UInt8) throws -> UInt16 {
            switch digit {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): return UInt16(digit - UInt8(ascii: "0"))
            case UInt8(ascii: "a")...UInt8(ascii: "f"): return UInt16(digit - UInt8(ascii: "a") + 10)
            case UInt8(ascii: "A")...UInt8(ascii: "F"): return UInt16(digit - UInt8(ascii: "A") + 10)
            default: throw ParseError(description: "not a hex digit: \(digit)")
            }
        }
    }

    // MARK: The checks (the web test's, in Swift)

    /// "ok" for an accepted name, else the problem's raw value, as the vector file writes it.
    static func verdict(_ problem: NameProblem?) -> String { problem?.rawValue ?? "ok" }

    /// The verdict of one vector input: a JSON string is checked as its raw units; any other JSON
    /// value is "not text".
    static func verdict(of input: JSON, kind: NameKind) -> String {
        verdict(NameRule.check(utf16: input.units, kind: kind))
    }

    /// Runs every check of the vector file and returns one line per failure (empty when all pass).
    static func failures(in data: Data) throws -> [String] {
        let vectors = try parse(data)
        var failures: [String] = []
        func fail(_ line: String) { failures.append(line) }

        // Limits.
        if vectors["personNameMaxCodePoints"]?.number != 100 || NameRule.personMaxCodePoints != 100 {
            fail("limits: person limit is not 100 in the file and in the rule")
        }
        if vectors["companyNameMaxCodePoints"]?.number != 120 || NameRule.companyMaxCodePoints != 120 {
            fail("limits: company limit is not 120 in the file and in the rule")
        }

        // The trim set.
        let listed = (vectors["trimSet"]?["codePoints"]?.array ?? []).map { entry -> UInt16? in
            let text = entry.text
            guard text.hasPrefix("U+") else { return nil }
            return UInt16(text.dropFirst(2), radix: 16)
        }
        if listed.isEmpty || listed.contains(where: { $0 == nil }) {
            fail("trimSet: the file's list at trimSet.codePoints is missing or not U+XXXX")
        } else if listed.compactMap({ $0 }).sorted() != NameRule.trimSet.sorted() {
            fail("trimSet: NameRule.trimSet differs from the file's \(listed.count) code points")
        }
        if NameRule.check("Ana\u{FEFF}", kind: .person) != .surroundingSpace {
            fail("trimSet: Ana + U+FEFF: expected surrounding_space, got \(verdict(NameRule.check("Ana\u{FEFF}", kind: .person)))")
        }
        if NameRule.check("Ana\u{0085}", kind: .person) != .refusedCharacter {
            fail("trimSet: Ana + U+0085: expected refused_character, got \(verdict(NameRule.check("Ana\u{0085}", kind: .person)))")
        }

        // Rows: counts, verdicts as a person and as a company, and clean ok names.
        let rows = vectors["rows"]?.array ?? []
        let inputCount = rows.reduce(0) { $0 + ($1["inputs"]?.array?.count ?? 0) }
        if rows.count != 44 { fail("rows: expected 44 rows, found \(rows.count)") }
        if inputCount != 121 { fail("rows: expected 121 inputs, found \(inputCount)") }
        for (position, row) in rows.enumerated() {
            let number = row["row"]?.number.map { String(Int($0)) } ?? "#\(position)"
            guard let inputs = row["inputs"]?.array, let expected = row["problem"]?.units.map({ String(decoding: $0, as: UTF16.self) }) else {
                fail("row \(number): no inputs or no problem")
                continue
            }
            for (index, input) in inputs.enumerated() {
                let got = verdict(of: input, kind: .person)
                if got != expected { fail("row \(number) input \(index + 1): expected \(expected), got \(got)") }
                if expected != NameProblem.tooLong.rawValue {
                    let company = verdict(of: input, kind: .company)
                    if company != expected { fail("row \(number) input \(index + 1) as a company: expected \(expected), got \(company)") }
                }
                if got == "ok" {
                    guard let units = input.units else { fail("row \(number) input \(index + 1): ok but not text"); continue }
                    if units.contains(0x0000) { fail("row \(number) input \(index + 1): ok but holds U+0000") }
                    if NameRule.codePoints(units) == nil { fail("row \(number) input \(index + 1): ok but holds a lone surrogate") }
                }
            }
        }
        if NameRule.check(String(repeating: "a", count: 101), kind: .company) != nil {
            fail("company: 101 letters: expected ok, got \(verdict(NameRule.check(String(repeating: "a", count: 101), kind: .company)))")
        }

        // NUL and lone surrogates are never accepted.
        let samples: [[UInt16]] = [
            Array("Ana".utf16) + [0x0000],
            [0x0000],
            Array("Ana".utf16) + [0xD800],
            [0xDC00] + Array("Ana".utf16),
            [0x0041, 0xD800, 0xD800, 0x006E, 0x0061],
        ]
        for (index, sample) in samples.enumerated() where NameRule.check(utf16: sample, kind: .person) == nil {
            fail("NUL and lone surrogate sample \(index + 1): expected a problem, got ok")
        }

        // Characters are checked before length.
        let longLine = "Ana\n" + String(repeating: "a", count: 200)
        if NameRule.check(longLine, kind: .person) != .refusedCharacter {
            fail("characters before length: expected refused_character, got \(verdict(NameRule.check(longLine, kind: .person)))")
        }

        // Company entries: one input each.
        let companies = vectors["company"]?.array ?? []
        if companies.count != 9 { fail("company: expected 9 entries, found \(companies.count)") }
        for (index, entry) in companies.enumerated() {
            guard let input = entry["input"], let expected = entry["problem"]?.units.map({ String(decoding: $0, as: UTF16.self) }) else {
                fail("company \(index + 1): no input or no problem")
                continue
            }
            let got = verdict(of: input, kind: .company)
            if got != expected { fail("company \(index + 1): expected \(expected), got \(got)") }
        }

        // Tidy entries, compared scalar by scalar (String == would hide a missing NFC).
        let tidies = vectors["tidy"]?.array ?? []
        if tidies.count != 11 { fail("tidy: expected 11 entries, found \(tidies.count)") }
        for (index, entry) in tidies.enumerated() {
            guard let input = entry["input"]?.units, let output = entry["output"]?.units else {
                fail("tidy \(index + 1): no input or no output")
                continue
            }
            guard NameRule.codePoints(input) != nil else { fail("tidy \(index + 1): tidy input holds a lone surrogate"); continue }
            let got = Array(NameRule.tidy(String(decoding: input, as: UTF16.self)).unicodeScalars).map(\.value)
            let want = Array(String(decoding: output, as: UTF16.self).unicodeScalars).map(\.value)
            if got != want { fail("tidy \(index + 1): expected \(hex(want)), got \(hex(got))") }
        }

        // A pasted name with hidden marks passes once tidied.
        for raw in ["\u{202B}Ana\u{202C}", "Hoff\u{00AD}mann\u{FEFF}"] where NameRule.check(NameRule.tidy(raw), kind: .person) != nil {
            fail("tidy then check \(hex(raw.unicodeScalars.map(\.value))): expected ok, got \(verdict(NameRule.check(NameRule.tidy(raw), kind: .person)))")
        }

        // plainTextLine is not ported (nothing on the iPhone prints a stored name as a plain line);
        // its count is checked so an added entry is noticed.
        let plain = vectors["plainTextLine"]?.array ?? []
        if plain.count != 11 { fail("plainTextLine: expected 11 entries (not ported), found \(plain.count)") }

        return failures
    }

    /// The web test's sweep: every format or default-ignorable scalar this runtime knows, except
    /// the kept ones, is refused inside a name.
    static func formatSweepFailures() -> [String] {
        func kept(_ c: UInt32) -> Bool {
            c == 0x034F || c == 0x061C || (0x180B...0x180F).contains(c) || (0x200B...0x200F).contains(c)
                || (0xFE00...0xFE0F).contains(c) || (0xE0100...0xE01EF).contains(c)
        }
        var failures: [String] = []
        for c in UInt32(0)...0x10FFFF where !(0xD800...0xDFFF).contains(c) {
            guard let scalar = Unicode.Scalar(c), !kept(c) else { continue }
            let properties = scalar.properties
            guard properties.generalCategory == .format || properties.isDefaultIgnorableCodePoint else { continue }
            var name = "An"
            name.unicodeScalars.append(scalar)
            name += "a"
            let got = NameRule.check(name, kind: .person)
            if got != .refusedCharacter {
                failures.append("format sweep \(hex([c])): expected refused_character, got \(verdict(got))")
            }
        }
        return failures
    }

    /// Cases the vector file does not hold, with values read off the server's rule.
    static func edgeFailures() -> [String] {
        let cases: [(String, String, NameProblem?)] = [
            ("England flag", "Ann \u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}", nil),
            ("Wales flag", "Ann \u{1F3F4}\u{E0067}\u{E0062}\u{E0077}\u{E006C}\u{E0073}\u{E007F}", nil),
            ("Ana + line feed", "Ana\n", .surroundingSpace),
            ("space + Hangul filler", " \u{3164}", .noVisibleCharacter),
            ("black flag alone", "Ann \u{1F3F4}", nil),
            ("England flag then a mark", "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}\u{0301}", nil),
            ("halfwidth Hangul filler", "\u{FFA0}", .noVisibleCharacter),
            ("U+180E before a mark", "\u{180E}\u{0301}a", .refusedCharacter),
            ("U+200F before a mark", "\u{200F}\u{0301}a", .refusedCharacter),
            ("modifier letter alone", "\u{02B0}", nil),
            ("enclosing mark first", "\u{20DD}Ann", .refusedCharacter),
        ]
        var failures: [String] = cases.compactMap { label, value, expected in
            let got = NameRule.check(value, kind: .person)
            return got == expected ? nil : "edge \(label): expected \(verdict(expected)), got \(verdict(got))"
        }
        // Cases a Swift string literal cannot hold (a lone surrogate, a noncharacter), as UTF-16 units.
        let unitCases: [(String, [UInt16], NameProblem?)] = [
            ("space + lone surrogate", [0x0020, 0xD800, 0x0041, 0x006E, 0x0061], .surroundingSpace),
            ("U+FDEF", [0x0041, 0x006E, 0xFDEF, 0x0061], .refusedCharacter),
        ]
        for (label, units, expected) in unitCases {
            let got = NameRule.check(utf16: units, kind: .person)
            if got != expected { failures.append("edge \(label): expected \(verdict(expected)), got \(verdict(got))") }
        }
        // Hidden marks inside a name are removed by the tidy.
        let tidyCases: [(String, String)] = [("U+FEFF", "An\u{FEFF}a"), ("U+E0FFF", "An\u{E0FFF}a"), ("U+1D173", "An\u{1D173}a")]
        for (label, raw) in tidyCases {
            let got = NameRule.tidy(raw).unicodeScalars.map(\.value)
            if got != [0x41, 0x6E, 0x61] { failures.append("edge tidy \(label): expected U+0041 U+006E U+0061, got \(hex(got))") }
        }
        return failures
    }

    private static func hex(_ points: [UInt32]) -> String {
        points.map { "U+" + String($0, radix: 16, uppercase: true).leftPadded(to: 4) }.joined(separator: " ")
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}
