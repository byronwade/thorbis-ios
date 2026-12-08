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

    // MARK: Every screen that shows localizedDescription (BYR-1943, at the source)

    private struct NeedsAnID: Decodable { let id: String }

    func testTheSharedWordsAreThePlainMessageWords() {
        XCTAssertEqual(Problem.unreadableAnswerWords, unreadable)
        XCTAssertEqual(Problem.noServerWords, noServer)
    }

    func testBothTitlesDescribeThemselvesInPlainWordsWithOrWithoutADetail() {
        let details: [String?] = [nil, "", "The data couldn’t be read because it isn’t in the correct format.",
                                  "https://app.thorbis.com", "Bad API URL 🙂"]
        for detail in details {
            for status in [nil, 200, 201] as [Int?] {
                let unreadableProblem = Problem(title: "Invalid API response", status: status, detail: detail)
                XCTAssertEqual(unreadableProblem.localizedDescription, unreadable, "detail \(detail ?? "nil")")
                XCTAssertEqual(unreadableProblem.errorDescription, unreadable)
                XCTAssertEqual(unreadableProblem.localizedDescription, unreadableProblem.plainMessage())
                let addressProblem = Problem(title: "Bad API URL", status: status, detail: detail)
                XCTAssertEqual(addressProblem.localizedDescription, noServer, "detail \(detail ?? "nil")")
                XCTAssertEqual(addressProblem.errorDescription, noServer)
                XCTAssertEqual(addressProblem.localizedDescription, addressProblem.plainMessage())
                for words in [unreadableProblem.localizedDescription, addressProblem.localizedDescription] {
                    XCTAssertFalse(words.contains("http"))
                    XCTAssertFalse(words.contains("API"))
                    XCTAssertFalse(words.contains("URL"))
                    XCTAssertFalse(words.contains("correct format"))
                    XCTAssertFalse(words.contains("couldn’t be read"))
                }
            }
        }
    }

    func testOtherTitlesKeepTheirOwnDescription() {
        XCTAssertEqual(Problem(title: "Conflict", status: 409, detail: "Already a member").localizedDescription, "Already a member")
        XCTAssertEqual(Problem(title: "Invalid photo", status: nil, detail: "The photo metadata is not supported.").localizedDescription,
                       "The photo metadata is not supported.")
        XCTAssertEqual(Problem(title: "Old API version", status: 400, detail: nil).localizedDescription, "Old API version")
        XCTAssertEqual(Problem(title: "invalid api response", status: 200, detail: "d").localizedDescription, "d")
        XCTAssertEqual(Problem(title: nil, status: 418, detail: nil).localizedDescription, "Request failed (418)")
    }

    func testAnUnreadableAnswerSignedOutOrOfflineShowsNoDecoderText() {
        XCTAssertEqual(Problem(title: "Invalid API response", status: 401, detail: nil).plainMessage(),
                       "Your session expired. Sign in again.")
        XCTAssertEqual(Problem(title: "Invalid API response", status: nil, detail: nil, transportFailure: true).plainMessage(),
                       "No connection. Check your signal and try again.")
    }

    @MainActor
    func testTheClientThrowsAnUnreadableAnswerWithNoDecoderSentence() async {
        let client = APIClient(session: URLProtocolFixture.session([.init(200, #"{"other":1}"#), .init(200, #"{"other":1}"#),
                                                                    .init(200, #"{"other":1}"#)]),
                               baseURL: "https://app.thorbis.com")
        do {
            let _: NeedsAnID = try await client.send("GET", "/v1/jobs", authed: false)
            XCTFail("The answer has no id")
        } catch {
            let problem = error as? Problem
            XCTAssertEqual(problem?.title, "Invalid API response")
            XCTAssertEqual(problem?.status, 200)
            XCTAssertNil(problem?.detail)
            XCTAssertEqual(error.localizedDescription, unreadable)
        }
        do {
            let _: NeedsAnID = try await client.sendPublic("GET", "/v1/jobs")
            XCTFail("The answer has no id")
        } catch {
            XCTAssertEqual((error as? Problem)?.title, "Invalid API response")
            XCTAssertEqual((error as? Problem)?.status, 200)
            XCTAssertNil((error as? Problem)?.detail)
            XCTAssertEqual(error.localizedDescription, unreadable)
        }
        do {
            let _: NeedsAnID = try await client.sendPublic("POST", "/v1/jobs", body: ["decision": "approve"])
            XCTFail("The answer has no id")
        } catch {
            let problem = error as? Problem
            XCTAssertEqual(problem?.title, "Invalid API response")
            XCTAssertEqual(problem?.status, 200)
            XCTAssertNil(problem?.detail)
            XCTAssertEqual(error.localizedDescription, unreadable)
        }
        XCTAssertEqual(URLProtocolFixture.recorded.last?.method, "POST", "The third call was the POST")
        let sent = URLProtocolFixture.recorded.last?.body.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        XCTAssertEqual(sent, ["decision": "approve"], "The third call went out with its body")
    }

    @MainActor
    func testTheClientThrowsABadAddressWithoutTheAddress() async {
        let client = APIClient(session: URLProtocolFixture.session([]), baseURL: "https://example.com")
        do {
            let _: NeedsAnID = try await client.send("GET", "/v1/jobs", authed: false)
            XCTFail("The address is not Thorbis")
        } catch {
            XCTAssertEqual((error as? Problem)?.title, "Bad API URL")
            XCTAssertNil((error as? Problem)?.detail)
            XCTAssertEqual(error.localizedDescription, noServer)
            XCTAssertFalse(error.localizedDescription.contains("example.com"))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 0, "Nothing is sent to a wrong address")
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
