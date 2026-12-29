import AVFoundation
import CoreLocation
import EventKit
import Speech
import UserNotifications
import XCTest
@testable import Thorbis

@MainActor
final class AccountScreensTests: XCTestCase {
    // MARK: Edit profile

    func testProfileNameIsTrimmedAndRequired() {
        XCTAssertEqual(ProfileEdit.clean("  Ramon Mendez \n"), "Ramon Mendez")
        XCTAssertEqual(ProfileEdit.nameProblem("   "), "Add your name.")
        XCTAssertNil(ProfileEdit.nameProblem("Ramon"))
    }

    func testProfileNameFollowsTheServersRule() {
        XCTAssertEqual(ProfileEdit.nameProblem("Ana\nSilva"), "Type your name again on one line. Some characters in it cannot be used.")
        XCTAssertEqual(ProfileEdit.nameProblem(String(repeating: "a", count: 101)), "Use 100 characters or fewer for your name.")
        XCTAssertNil(ProfileEdit.nameProblem(String(repeating: "\u{1F642}", count: 100)))
        XCTAssertEqual(Array(ProfileEdit.clean("\u{202B}Ana\u{202C}").unicodeScalars), Array("Ana".unicodeScalars))
    }

    func testProfileShowsTheServersNameRefusal() {
        func refusal(_ problem: String?) -> Problem {
            Problem(title: "INVALID_PERSON_NAME", status: 400, detail: "x", code: "INVALID_PERSON_NAME", refusedNameProblem: problem)
        }
        let refusedWords = "Type your name again on one line. Some characters in it cannot be used."
        XCTAssertEqual(ProfileEdit.serverNameMessage(refusal("too_long")), "Use 100 characters or fewer for your name.")
        XCTAssertEqual(ProfileEdit.serverNameMessage(refusal("something_new")), refusedWords)
        XCTAssertEqual(ProfileEdit.serverNameMessage(refusal(nil)), refusedWords)
        XCTAssertNil(ProfileEdit.serverNameMessage(Problem(title: "USER_ALREADY_EXISTS", status: 422, detail: "x")))
        XCTAssertNil(ProfileEdit.serverNameMessage(CancellationError()))
    }

    func testProfileChangesIgnoreSurroundingSpaces() {
        XCTAssertFalse(ProfileEdit.hasChanges(original: "Ramon", edited: " Ramon "))
        XCTAssertTrue(ProfileEdit.hasChanges(original: "Ramon", edited: "Ramon Mendez"))
    }

    func testProfileNameWordsHideForTheStoredName() {
        XCTAssertNil(ProfileEdit.shownNameProblem(name: "Ana\nSilva", original: "Ana\nSilva", showErrors: true, server: nil))
        XCTAssertNil(ProfileEdit.shownNameProblem(name: " Ana\nSilva ", original: "Ana\nSilva", showErrors: true, server: nil))
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "Ana\nSilvia", original: "Ana\nSilva", showErrors: true, server: nil), "Type your name again on one line. Some characters in it cannot be used.")
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "   ", original: "Ana\nSilva", showErrors: true, server: nil), "Add your name.")
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "", original: "", showErrors: true, server: nil), "Add your name.")
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "   ", original: "", showErrors: true, server: nil), "Add your name.")
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "\n", original: "", showErrors: true, server: nil), "Add your name.")
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "\u{00AD}", original: "", showErrors: true, server: nil), "Add your name.")
        XCTAssertNil(ProfileEdit.shownNameProblem(name: "Ana\nSilvia", original: "Ana\nSilva", showErrors: false, server: nil))
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "Ramon", original: "Ana\nSilva", showErrors: true, server: "Use 100 characters or fewer for your name."), "Use 100 characters or fewer for your name.")
        XCTAssertEqual(ProfileEdit.shownNameProblem(name: "", original: "Ana\nSilva", showErrors: true, server: "Use 100 characters or fewer for your name."), "Add your name.")
    }

    func testProfileInitialsFallBackToEmail() {
        XCTAssertEqual(ProfileEdit.initials(name: "ramon mendez", email: nil), "RM")
        XCTAssertEqual(ProfileEdit.initials(name: "", email: "ramon@example.com"), "RE")
        XCTAssertEqual(ProfileEdit.initials(name: "", email: nil), "?")
    }

    func testProfileSaveMessages() {
        XCTAssertEqual(ProfileEdit.saveMessage(status: 401, detail: "x"), "Your session ended. Sign in again to change your name.")
        XCTAssertEqual(ProfileEdit.saveMessage(status: 500, detail: "Server said no"), "Server said no")
        XCTAssertEqual(ProfileEdit.saveMessage(status: nil, detail: nil), "Your name wasn't saved. Try again.")
    }

    func testProfileUpdateBodyIsOnlyTheName() throws {
        let data = try JSONEncoder().encode(ProfileNameUpdate(name: "Ramon"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["name"])
    }

    // MARK: Change password

    func testPasswordLengthFollowsBetterAuth() {
        XCTAssertEqual(PasswordChange.minimumLength, 8)
        XCTAssertEqual(PasswordChange.maximumLength, 128)
        XCTAssertFalse(PasswordChange.longEnough("1234567"))
        XCTAssertTrue(PasswordChange.longEnough("12345678"))
        XCTAssertEqual(PasswordChange.newProblem(""), "Enter a new password.")
        XCTAssertEqual(PasswordChange.newProblem("short"), "Use at least 8 characters.")
        XCTAssertEqual(PasswordChange.newProblem(String(repeating: "a", count: 129)), "Use 128 characters or fewer.")
        XCTAssertNil(PasswordChange.newProblem("long enough"))
    }

    func testPasswordConfirmation() {
        XCTAssertFalse(PasswordChange.bothMatch("", ""))
        XCTAssertTrue(PasswordChange.bothMatch("same words", "same words"))
        XCTAssertEqual(PasswordChange.confirmProblem("a", ""), "Type the new password again.")
        XCTAssertEqual(PasswordChange.confirmProblem("a", "b"), "The two new passwords don't match.")
        XCTAssertNil(PasswordChange.confirmProblem("same", "same"))
        XCTAssertEqual(PasswordChange.currentProblem(""), "Enter your current password.")
    }

    func testPasswordServerMessagesNeverEchoThePassword() {
        XCTAssertEqual(PasswordChange.message(code: "INVALID_PASSWORD", status: 400, detail: "Invalid password"),
                       "That isn't your current password. Check it and try again.")
        XCTAssertEqual(PasswordChange.message(code: "PASSWORD_TOO_SHORT", status: 400, detail: nil), "Use at least 8 characters.")
        XCTAssertEqual(PasswordChange.message(code: nil, status: 429, detail: nil), "Too many tries. Wait a few minutes, then try again.")
        XCTAssertEqual(PasswordChange.message(code: "Network error", status: nil, detail: "No connection."), "No connection.")
    }

    func testPasswordRequestUsesBetterAuthFieldNames() throws {
        let body = PasswordChangeRequest(currentPassword: "old-secret", newPassword: "new-secret", revokeOtherSessions: true)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["currentPassword", "newPassword", "revokeOtherSessions"])
        XCTAssertEqual(object["revokeOtherSessions"] as? Bool, true)
    }

    func testResetLinkMessages() {
        XCTAssertEqual(PasswordChange.resetSentMessage(email: "a@b.co"), "We sent a reset link to a@b.co. It expires in 30 minutes.")
        XCTAssertEqual(PasswordChange.resetFailureMessage(Problem(title: nil, status: 404, detail: nil)),
                       "Password reset is unavailable here. Ask your workspace administrator for help.")
    }

    func testResetLinkWithNoSignalSaysConnection() {
        let lost = Problem(title: "Network error", status: nil,
                           detail: "This needs a connection. Try again when you have signal.", transportFailure: true)
        let words = PasswordChange.resetFailureMessage(lost)
        XCTAssertEqual(words, "This needs a connection. Try again when you have signal.")
        XCTAssertFalse(words.contains("We sent"), "A failure without a status must never read as sent")
        XCTAssertEqual(PasswordChange.resetFailureMessage(Problem(title: nil, status: 429, detail: nil)),
                       "Too many requests. Please try again later.")
        XCTAssertEqual(PasswordChange.resetFailureMessage(Problem(title: nil, status: 500, detail: nil)),
                       "We couldn’t request a reset link. Please try again.")
        // A missing status that is not a lost connection (a local check) is not blamed on the signal.
        XCTAssertEqual(PasswordChange.resetFailureMessage(Problem(title: "Bad API URL", status: nil, detail: nil)),
                       "We couldn’t request a reset link. Please try again.")
    }

    // MARK: My notifications

    func testNotificationPermissionWords() {
        XCTAssertEqual(NotificationPermissionWords.value(.authorized), "On")
        XCTAssertEqual(NotificationPermissionWords.value(.denied), "Off")
        XCTAssertEqual(NotificationPermissionWords.value(.notDetermined), "Turn on")
        XCTAssertNil(NotificationPermissionWords.value(nil))
        XCTAssertEqual(NotificationPermissionWords.hint(.notDetermined), "Asks to send you notifications")
    }

    // MARK: Privacy and permissions

    func testPermissionStatesReadAsWords() {
        XCTAssertEqual(DevicePermissionState.location(.authorizedWhenInUse).word, "While using")
        XCTAssertEqual(DevicePermissionState.location(.notDetermined).word, "Not asked")
        XCTAssertEqual(DevicePermissionState.capture(.authorized).word, "Allowed")
        XCTAssertEqual(DevicePermissionState.capture(.denied).word, "Off")
        XCTAssertEqual(DevicePermissionState.microphone(.granted).word, "Allowed")
        XCTAssertEqual(DevicePermissionState.speech(.restricted).word, "Restricted")
        XCTAssertEqual(DevicePermissionState.calendar(.writeOnly).word, "Add only")
        XCTAssertEqual(DevicePermissionState.notifications(.provisional).word, "Quietly")
    }

    func testPermissionRowsAreOnlyWhatTheAppAsksFor() {
        let rows = DevicePermissionRow.rows(location: .off, camera: .off, notifications: .off,
                                            microphone: .off, speech: .off, calendar: .off)
        XCTAssertEqual(rows.map(\.id), ["location", "camera", "notifications", "microphone", "speech", "calendar"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertTrue(rows.allSatisfy { !$0.purpose.isEmpty })
    }
}
