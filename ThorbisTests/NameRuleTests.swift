import CryptoKit
import XCTest
@testable import Thorbis

/// The Swift copy of the server's name rule (NameRule.swift) gives the server's verdict and the
/// web's words. The vector file is the web's own, copied byte for byte (NameRuleVectors.swift).
final class NameRuleTests: XCTestCase {
    private var vectorURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("person-name-vectors.json")
    }

    func testVectorCopyIsTheReviewedOne() throws {
        let data = try Data(contentsOf: vectorURL)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hash, NameRuleVectors.reviewedSHA256,
                       "person-name-vectors.json is not the reviewed copy of the web file. Copy it again from Thorbis-TanStack; never edit it by hand.")
    }

    func testEveryVectorGivesTheServersVerdict() throws {
        let failures = try NameRuleVectors.failures(in: Data(contentsOf: vectorURL))
        XCTAssertEqual(failures, [], failures.joined(separator: "\n"))
    }

    func testWordsAreTheWebRulesWords() {
        XCTAssertEqual(NameRule.message(.notText, kind: .person), "Add your name.")
        XCTAssertEqual(NameRule.message(.empty, kind: .person), "Add your name.")
        XCTAssertEqual(NameRule.message(.noVisibleCharacter, kind: .person), "Add your name.")
        XCTAssertEqual(NameRule.message(.surroundingSpace, kind: .person), "Remove the spaces at the start and end of your name.")
        XCTAssertEqual(NameRule.message(.refusedCharacter, kind: .person), "Type your name again on one line. Some characters in it cannot be used.")
        XCTAssertEqual(NameRule.message(.tooLong, kind: .person), "Use 100 characters or fewer for your name.")
        XCTAssertEqual(NameRule.message(.notText, kind: .company), "Add the company name.")
        XCTAssertEqual(NameRule.message(.empty, kind: .company), "Add the company name.")
        XCTAssertEqual(NameRule.message(.noVisibleCharacter, kind: .company), "Add the company name.")
        XCTAssertEqual(NameRule.message(.surroundingSpace, kind: .company), "Remove the spaces at the start and end of the company name.")
        XCTAssertEqual(NameRule.message(.refusedCharacter, kind: .company), "Type the company name again on one line. Some characters in it cannot be used.")
        XCTAssertEqual(NameRule.message(.tooLong, kind: .company), "Use 120 characters or fewer for the company name.")
        for problem in NameProblem.allCases {
            for kind in [NameKind.person, .company] {
                let words = NameRule.message(problem, kind: kind)
                XCTAssertTrue(words.unicodeScalars.first.map { (0x41...0x5A).contains($0.value) } == true, words)
                XCTAssertTrue(words.hasSuffix("."), words)
                XCTAssertFalse(words.contains("\n"), words)
            }
        }
    }

    func testRefusalCodesAreTheServers() {
        XCTAssertEqual(NameRule.personRefusedCode, "INVALID_PERSON_NAME")
        XCTAssertEqual(NameRule.companyRefusedCode, "INVALID_COMPANY_NAME")
        XCTAssertTrue(NameKind.isRefusalCode("INVALID_PERSON_NAME"))
        XCTAssertTrue(NameKind.isRefusalCode("INVALID_COMPANY_NAME"))
        XCTAssertFalse(NameKind.isRefusalCode("USER_ALREADY_EXISTS"))
    }

    func testEveryFormatOrIgnorableScalarIsRefusedUnlessKept() {
        let failures = NameRuleVectors.formatSweepFailures()
        XCTAssertEqual(failures, [], NameRuleVectors.formatSweepNote + "\n" + failures.joined(separator: "\n"))
    }

    func testFlagsAndEdgesTheVectorsDoNotHold() {
        let failures = NameRuleVectors.edgeFailures()
        XCTAssertEqual(failures, [], failures.joined(separator: "\n"))
    }
}
