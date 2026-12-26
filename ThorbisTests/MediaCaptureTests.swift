import XCTest
import UIKit
@testable import Thorbis

final class MediaCaptureTests: XCTestCase {
    func testCapturedPhotosAreDownscaledJPEGUnderTheSinglePutLimit() throws {
        let size = CGSize(width: 6000, height: 4000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for x in stride(from: 0, to: 6000, by: 40) {
                UIColor(hue: CGFloat(x) / 6000, saturation: 0.8, brightness: 0.9, alpha: 1).setFill()
                context.fill(CGRect(x: x, y: 0, width: 40, height: 4000))
            }
        }
        let data = try XCTUnwrap(JobMediaView.jpeg(image))
        XCTAssertLessThanOrEqual(data.count, 8 * 1024 * 1024)
        let decoded = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(max(decoded.size.width, decoded.size.height), 2560, accuracy: 1)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG start-of-image marker")
    }

    func testRegistrationCarriesStageTagsAndOmitsEmptyTags() throws {
        let tagged = FieldMediaRegistrationRequest(clientAssetId: UUID().uuidString, kind: "photo", mime: "image/jpeg",
                                                   sizeBytes: 10, originalFilename: "before.jpg", contentHash: "abc", tags: ["Before"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(tagged)) as? [String: Any])
        XCTAssertEqual(json["tags"] as? [String], ["Before"])

        let untagged = FieldMediaRegistrationRequest(clientAssetId: UUID().uuidString, kind: "photo", mime: "image/jpeg",
                                                     sizeBytes: 10, originalFilename: "photo.jpg", contentHash: "abc")
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(untagged)) as? [String: Any])
        XCTAssertNil(plain["tags"])
    }

    func testStageChangeKeepsOtherTagsAndReplacesBeforeOrAfter() {
        XCTAssertEqual(MediaStageTags.applying(.after, to: ["Warranty", "Before", " Before "]), ["Warranty", "After"])
        XCTAssertEqual(MediaStageTags.applying(.before, to: ["After", "Warranty"]), ["Warranty", "Before"])
        XCTAssertEqual(MediaStageTags.applying(.other, to: ["Before", "Serial", "After", ""]), ["Serial"])
        XCTAssertEqual(MediaStageTags.applying(.before, to: ["Before", "Before"]), ["Before"])
    }

    func testCaptionRefusalIsNotBlamedOnTheConnection() {
        let connectionWords = "The caption wasn’t saved. Check your connection and try again."
        let refused = MediaCaptionWords.notSaved(Problem(title: "Forbidden", status: 403, detail: nil))
        XCTAssertNotEqual(refused, connectionWords)
        XCTAssertFalse(refused.contains("connection"), refused)
        XCTAssertTrue(refused.hasPrefix("The caption wasn’t saved. "), refused)
        XCTAssertEqual(refused, "The caption wasn’t saved. Your role can’t change this photo’s caption. Ask your office for access.")
        XCTAssertFalse(refused.contains("open this"), refused)
        XCTAssertEqual(MediaCaptionWords.notSaved(Problem(title: nil, status: 403, detail: nil)), refused)
        let conflict = MediaCaptionWords.notSaved(Problem(title: "Conflict", status: 409, detail: "This photo was archived."))
        XCTAssertEqual(conflict, "The caption wasn’t saved. This photo was archived.", "The server's reason is kept")
        let lost = Problem(title: "Network error", status: nil, detail: "This needs a connection. Try again when you have signal.",
                           transportFailure: true)
        XCTAssertEqual(MediaCaptionWords.notSaved(lost), connectionWords)
        XCTAssertEqual(MediaCaptionWords.notSaved(nil), "The caption wasn’t saved. Try again.")
    }
}
