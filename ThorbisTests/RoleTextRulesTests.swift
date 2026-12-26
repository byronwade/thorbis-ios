import XCTest
@testable import Thorbis

/// The server trims a role's name and description, then allows 80 and 400 code points
/// (domains/access-control/src/schemas.ts, `hasAtMostUnicodeCodePoints`).
final class RoleTextRulesTests: XCTestCase {
    private let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
    private let grin = "\u{1F600}"

    func testNameOf80LettersIsFineAnd81IsRefused() {
        XCTAssertNil(RoleTextRules.nameProblem(String(repeating: "a", count: 80)))
        XCTAssertEqual(RoleTextRules.nameProblem(String(repeating: "a", count: 81)), "Keep the role name to 80 characters.")
    }

    func testNameCountsCodePointsNotCharacters() {
        // Each family emoji is one character but five code points.
        XCTAssertNil(RoleTextRules.nameProblem(String(repeating: family, count: 16)))
        XCTAssertEqual(RoleTextRules.nameProblem(String(repeating: family, count: 17)), "Keep the role name to 80 characters.")
        XCTAssertEqual(RoleTextRules.nameProblem(String(repeating: family, count: 80)), "Keep the role name to 80 characters.")
    }

    func testNameCountsCodePointsNotUTF16Units() {
        // One code point, two UTF-16 units each.
        XCTAssertNil(RoleTextRules.nameProblem(String(repeating: grin, count: 80)))
        XCTAssertEqual(RoleTextRules.nameProblem(String(repeating: grin, count: 81)), "Keep the role name to 80 characters.")
    }

    func testNameIsCountedAfterTrimmingAndAnEmptyNameIsLeftToTheCaller() {
        XCTAssertNil(RoleTextRules.nameProblem("  \n" + String(repeating: "a", count: 80) + " \t"))
        XCTAssertNil(RoleTextRules.nameProblem(""))
        XCTAssertNil(RoleTextRules.nameProblem("   "))
    }

    func testDescriptionOf400LettersIsFineAnd401IsRefused() {
        XCTAssertNil(RoleTextRules.descriptionProblem(String(repeating: "a", count: 400)))
        XCTAssertEqual(RoleTextRules.descriptionProblem(String(repeating: "a", count: 401)), "Keep the description to 400 characters.")
        XCTAssertNil(RoleTextRules.descriptionProblem(""))
    }

    func testDescriptionCountsCodePointsAfterTrimming() {
        XCTAssertNil(RoleTextRules.descriptionProblem(String(repeating: family, count: 80)))
        XCTAssertEqual(RoleTextRules.descriptionProblem(String(repeating: family, count: 81)), "Keep the description to 400 characters.")
        XCTAssertNil(RoleTextRules.descriptionProblem(String(repeating: grin, count: 400)))
        XCTAssertEqual(RoleTextRules.descriptionProblem(String(repeating: grin, count: 401)), "Keep the description to 400 characters.")
        XCTAssertNil(RoleTextRules.descriptionProblem("\n " + String(repeating: "a", count: 400) + "  "))
    }

    func testConfirmingRenameClearsTheDescriptionWordsOnceItFits() {
        let words = "Keep the description to 400 characters."
        XCTAssertNil(RoleTextRules.errorAfterRename(words, description: String(repeating: "a", count: 400)))
        XCTAssertNil(RoleTextRules.errorAfterRename(words, description: ""))
        XCTAssertEqual(RoleTextRules.errorAfterRename(words, description: String(repeating: "a", count: 401)), words)
    }

    func testConfirmingRenameLeavesOtherWordsOnTheErrorLine() {
        XCTAssertEqual(RoleTextRules.errorAfterRename("Couldn't save the role.", description: ""), "Couldn't save the role.")
        XCTAssertNil(RoleTextRules.errorAfterRename(nil, description: String(repeating: "a", count: 401)))
    }
}
