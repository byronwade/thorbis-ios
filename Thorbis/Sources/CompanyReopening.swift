import SwiftUI

// One sign-in has one company open on the server. This app shows the company the person chose
// here, so every change names it (`Thorbis-Expected-Organization`), and the server refuses one that
// is meant for another company before anything is saved (409 `organization_changed`). The company
// on screen is then opened again and the same change is sent once more, so nothing typed or queued
// is lost and nothing lands in the wrong company. A server without the check ignores the header.

/// What came of opening the company on screen again.
enum CompanyReopening: Equatable {
    /// The server has it open again; the change can be sent once more.
    case opened
    /// No signal: nothing was saved, and the change can wait on this phone.
    case noSignal
    /// The server did not do it now.
    case unanswered(company: String)
    /// The person is no longer in that company, or signed out meanwhile: the app shows what is theirs.
    case moved
}

enum CompanyMismatch {
    static let header = "Thorbis-Expected-Organization"
    static let code = "organization_changed"

    /// The server's own detail speaks of a browser and of reloading a page, so it is never shown.
    /// There is no status: the change itself was not judged, and queued work keeps waiting.
    static func problem(company: String?) -> Problem {
        Problem(title: "Another company is open", status: nil, detail: words(company: company), code: code, wordsAreOurs: true)
    }

    static func words(company: String?) -> String {
        let name = company.map { "\u{201C}\($0)\u{201D}" } ?? "your company"
        return "Nothing was saved. This app is in \(name), but Thorbis had another company open. Try again in a minute."
    }

    static func reopened(_ company: String) -> String { "You\u{2019}re in \(company). It was opened again and reloaded." }

    static func isRefusal(_ data: Data, status: Int) -> Bool {
        status == 409 && (try? JSONDecoder().decode(Problem.self, from: data))?.code == code
    }
}

/// Said once, when the company on screen was opened again.
struct ReopenedCompanyNotice: Equatable, Identifiable {
    let id = UUID()
    let company: String
}

private struct ReopenedCompanyPresenter: ViewModifier {
    @EnvironmentObject private var session: SessionController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let notice = session.reopenedCompany {
                ThorbisToast(symbol: "building.2", message: CompanyMismatch.reopened(notice.company))
                    .padding(.horizontal, 16).padding(.bottom, 96)
                    .transition(ThorbisToast.transition(reduceMotion: reduceMotion))
                    .accessibilityIdentifier("company-reopened")
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(6))
                        guard !Task.isCancelled else { return }
                        withMotion { session.reopenedCompany = nil }
                    }
            }
        }
    }
}

extension View {
    func reopenedCompanyNotice() -> some View { modifier(ReopenedCompanyPresenter()) }
}
