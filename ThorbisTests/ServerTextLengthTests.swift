import XCTest
@testable import Thorbis

final class ServerTextLengthTests: XCTestCase {
    func testUTF16LimitCountsAnEmojiAsTwoUnits() {
        let grin = "\u{1F600}"
        XCTAssertTrue(ServerTextLength.fitsUTF16(String(repeating: grin, count: 100), limit: 200))
        XCTAssertFalse(ServerTextLength.fitsUTF16(String(repeating: grin, count: 101), limit: 200))
    }

    func testUTF16CutLeavesOutACharacterThatWouldSplit() {
        let grin = "\u{1F600}"
        let cut = ServerTextLength.cutUTF16("a" + String(repeating: grin, count: 150), limit: 200)
        XCTAssertEqual(cut, "a" + String(repeating: grin, count: 99))
        XCTAssertEqual(cut.utf16.count, 199)
    }

    func testUTF16CutKeepsAJoinedEmojiWhole() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        XCTAssertEqual(ServerTextLength.cutUTF16(String(repeating: family, count: 30), limit: 20), String(repeating: family, count: 2))
    }

    func testUTF16CutKeepsAnAccentWithItsLetter() {
        let accent = "e\u{0301}"
        let cut = ServerTextLength.cutUTF16(String(repeating: accent, count: 3), limit: 5)
        XCTAssertEqual(cut.utf16.count, 4)
        XCTAssertEqual(cut.unicodeScalars.count, 4)
    }

    func testShortTextIsUnchangedAndAZeroLimitKeepsNothing() {
        XCTAssertEqual(ServerTextLength.cutUTF16("Ann", limit: 200), "Ann")
        XCTAssertEqual(ServerTextLength.cutUTF16("Ann", limit: 0), "")
    }

    func testCodePointLimitAndCut() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        XCTAssertTrue(ServerTextLength.fitsCodePoints(String(repeating: family, count: 100), limit: 500))
        XCTAssertFalse(ServerTextLength.fitsCodePoints(String(repeating: family, count: 101), limit: 500))
        XCTAssertEqual(ServerTextLength.cutCodePoints(String(repeating: family, count: 2), limit: 7), family)
    }
}
