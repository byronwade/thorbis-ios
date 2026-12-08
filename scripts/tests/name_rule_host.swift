import Foundation

// Runs the same checks as NameRuleTests on any machine with a Swift toolchain (Linux included).
// Built by test_name_rule_host.py from Thorbis/Sources/NameRule.swift,
// ThorbisTests/NameRuleVectors.swift and this file, as one module.

@main
struct NameRuleCheck {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count > 1 else {
            print("usage: name-rule-host <person-name-vectors.json>")
            exit(2)
        }
        var failures: [String] = []
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
            let vectors = try NameRuleVectors.parse(data)
            let rows = vectors["rows"]?.array ?? []
            let inputs = rows.reduce(0) { $0 + ($1["inputs"]?.array?.count ?? 0) }
            print("vectors: \(rows.count) rows, \(inputs) row inputs, \(vectors["company"]?.array?.count ?? 0) company, \(vectors["tidy"]?.array?.count ?? 0) tidy")
            failures += try NameRuleVectors.failures(in: data)
        } catch {
            failures.append("could not read the vector file: \(error)")
        }
        let edges = NameRuleVectors.edgeFailures()
        print("edge cases: \(edges.count) failures")
        failures += edges
        let sweep = NameRuleVectors.formatSweepFailures()
        print("format sweep: \(sweep.count) failures")
        failures += sweep
        for line in failures { print(line) }
        if !sweep.isEmpty { print(NameRuleVectors.formatSweepNote) }
        // Follow-up F3: which Unicode tables this runtime uses.
        for value: UInt32 in [0x10D50, 0x0041] {
            let category = Unicode.Scalar(value).map { "\($0.properties.generalCategory)" } ?? "none"
            let digits = String(value, radix: 16, uppercase: true)
            print("general category of U+\(String(repeating: "0", count: max(0, 4 - digits.count)) + digits): \(category)")
        }
        print("name rule: \(failures.count) failures")
        exit(failures.isEmpty ? 0 : 1)
    }
}
