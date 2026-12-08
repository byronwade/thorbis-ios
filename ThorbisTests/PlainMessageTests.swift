import XCTest
@testable import Thorbis

/// The shared words for a failure (`plainMessage`) never show a decoder sentence, an address or "Bad API URL" (BYR-1943).
final class PlainMessageTests: XCTestCase {
    private struct NoWords: Error {}
    private struct EmptyWords: LocalizedError {
        var errorDescription: String? { "" }
    }

    private let unreadable = "Thorbis sent something this version can’t read. Update the app, or try again in a minute."
    private let noServer = "This version of Thorbis can’t find its server. Update the app, then try again."
    private let generic = "That didn’t go through. Try again."

    // MARK: An answer the phone cannot read

    func testAnUnreadableAnswerShowsPlainWordsNotTheDecoderSentence() {
        let problem = Problem(title: "Invalid API response", status: 200,
                              detail: "The data couldn’t be read because it isn’t in the correct format.")
        XCTAssertEqual(problem.plainMessage(), unreadable)
        XCTAssertEqual(Problem(title: "Invalid API response", status: 200, detail: nil).plainMessage(), unreadable)
    }

    // MARK: A wrong server address

    func testAWrongServerAddressNamesNoAddressAndNoURL() {
        let words = Problem(title: "Bad API URL", status: nil, detail: "https://app.thorbis.com").plainMessage()
        XCTAssertEqual(words, noServer)
        XCTAssertFalse(words.contains("http"))
        XCTAssertFalse(words.contains("API"))
        XCTAssertFalse(words.contains("URL"))
    }

    func testAWrongServerAddressWithNoDetailDoesNotShowTheTitle() {
        let words = Problem(title: "Bad API URL", status: nil, detail: nil).plainMessage()
        XCTAssertEqual(words, noServer)
        XCTAssertFalse(words.contains("API"))
        XCTAssertFalse(words.contains("URL"))
    }

    // MARK: The join flow

    func testTheJoinFlowShowsTheSamePlainWords() {
        let unreadableProblem = Problem(title: "Invalid API response", status: 200,
                                        detail: "The data couldn’t be read because it isn’t in the correct format.")
        XCTAssertEqual(InvitationRefusal.from(unreadableProblem), .other(unreadable))
        let addressProblem = Problem(title: "Bad API URL", status: nil, detail: "https://app.thorbis.com")
        XCTAssertEqual(InvitationRefusal.from(addressProblem), .other(noServer))
        XCTAssertEqual(InvitationRefusal.from(Problem(title: "Invalid API response", status: 200, detail: nil)),
                       .other(unreadable))
        XCTAssertEqual(InvitationRefusal.from(Problem(title: "Bad API URL", status: nil, detail: nil)), .other(noServer))
    }

    // MARK: Errors that are not a Problem

    func testADecoderErrorShowsTheGenericSentence() {
        let decoderError: Error
        do {
            _ = try JSONDecoder().decode([String: Int].self, from: Data("{".utf8))
            XCTFail("The decoder read a broken body.")
            return
        } catch {
            decoderError = error
        }
        XCTAssertTrue(decoderError is DecodingError)
        XCTAssertEqual(decoderError.plainMessage(), generic)
        XCTAssertEqual(InvitationRefusal.from(decoderError), .other(generic))
    }

    func testAnAppErrorKeepsItsOwnWords() {
        XCTAssertEqual(ServiceLocationDraftError.missingLabel.plainMessage(), "Enter a location label.")
    }

    func testAnErrorWithNoWordsOfItsOwnShowsTheGenericSentence() {
        XCTAssertEqual(NoWords().plainMessage(), generic)
    }

    func testAnErrorWithEmptyWordsShowsTheGenericSentence() {
        XCTAssertEqual(EmptyWords().plainMessage(), generic)
    }

    // MARK: Unchanged

    func testAServersOwnDetailStillPassesThrough() {
        XCTAssertEqual(Problem(title: "Conflict", status: 409, detail: "Already a member").plainMessage(), "Already a member")
    }

    func testAnotherTitleOfTheSameShapeKeepsItsOwnDetail() {
        // Real titles the app throws: only the two exact titles get the new words.
        XCTAssertEqual(Problem(title: "Invalid photo", status: nil, detail: "The photo metadata is not supported.").plainMessage(),
                       "The photo metadata is not supported.")
        XCTAssertEqual(Problem(title: "Invalid document", status: 200, detail: "The server did not return a supported PDF.").plainMessage(),
                       "The server did not return a supported PDF.")
        XCTAssertEqual(Problem(title: "Unsafe storage URL", status: nil, detail: "Expected an HTTPS URL without user info.").plainMessage(),
                       "Expected an HTTPS URL without user info.")
        XCTAssertEqual(Problem(title: "Invalid refund response", status: nil, detail: "The server returned a different payment.").plainMessage(),
                       "The server returned a different payment.")
        // A made-up title: it stands for any other title that contains "API".
        XCTAssertEqual(Problem(title: "Old API version", status: 400, detail: "Update the app to keep going.").plainMessage(),
                       "Update the app to keep going.")
    }
}
