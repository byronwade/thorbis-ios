import SwiftUI

/// The current API reports existing requests. Contacting support opens a draft on
/// the person's device. Reading this screen never submits or executes a request.
struct AccountDeletionStatus: Decodable, Equatable {
    struct Request: Decodable, Equatable {
        let id: String
        let status: String?
        let requestedAt: String?

        var message: String {
            switch status {
            case "requested": "Thorbis received your request to delete this account."
            case "on_hold": "Your account deletion request is on hold."
            case "processing": "Thorbis is processing your account deletion request."
            case "failed": "Thorbis could not complete your account deletion request."
            case "canceled": "Your account deletion request was canceled."
            case "completed": "Thorbis marked your account deletion request complete."
            default: "Thorbis has a record of your account deletion request."
            }
        }
    }

    let request: Request?
}

extension APIClient {
    /// A missing record means there is no request. A missing route, an unreadable
    /// reply, or no connection tells us nothing about the last confirmed request.
    func currentAccountDeletion() async -> AccountDeletionStatus? {
        do {
            let status: AccountDeletionStatus = try await send(
                "GET", "/v1/account-lifecycle/deletion-requests/current", requireFresh: true
            )
            guard let id = status.request?.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return status
        } catch let problem as Problem where problem.status == 404
            && problem.detail?.hasPrefix("account lifecycle request not found:") == true {
            return AccountDeletionStatus(request: nil)
        } catch {
            return nil
        }
    }
}

enum AccountRequestState: Equatable {
    case checking
    case noRequest
    case unavailable
    case confirmed(AccountDeletionStatus.Request, stale: Bool)

    func updating(with status: AccountDeletionStatus?) -> Self {
        if let status {
            guard let request = status.request else { return .noRequest }
            return .confirmed(request, stale: false)
        }
        if case .confirmed(let request, _) = self { return .confirmed(request, stale: true) }
        return .unavailable
    }

    static var supportMail: MailDraft? {
        MailDraft(recipients: [SupportReport.address], cc: [], bcc: [], subject: "Account deletion request",
                  body: "Please help me with my Thorbis account deletion request.")
    }
}

struct AccountDeletionSection: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @State private var state = AccountRequestState.checking
    @State private var retry = UUID()

    private struct Check: Equatable {
        let verification: UUID
        let retry: UUID
    }

    var body: some View {
        AccountRequestCard(state: state, retry: { retry = UUID() })
            .task(id: Check(verification: session.verificationRevision, retry: retry)) {
                guard let actor = session.user?.id else { state = .unavailable; return }
                let status = await api.currentAccountDeletion()
                guard !Task.isCancelled, actor == session.user?.id else { return }
                state = state.updating(with: status)
            }
    }
}

struct AccountRequestCard: View {
    let state: AccountRequestState
    var retry: (() -> Void)?
    @State private var handoff: DeviceHandoff?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaperSectionLabel(title: "Account deletion")
            switch state {
            case .checking:
                ThorbisLoadingLine(message: "Checking for a request")
            case .confirmed(let request, let stale):
                if stale {
                    Text("Last confirmed status")
                        .font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
                }
                Text(request.message)
                    .font(Theme.font(15, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("account-deletion-pending")
                if stale { unavailable }
            case .unavailable:
                unavailable
            case .noRequest:
                Text("To request account deletion, email Thorbis support.")
                    .font(Theme.font(15, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Review the draft to \(SupportReport.address) in your mail app before sending.")
                .font(Theme.font(14)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Button { handoff = AccountRequestState.supportMail.map(DeviceHandoff.mail) } label: {
                Text("Email Thorbis support").paperButton(.card, tone: .quiet, fills: true)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Opens an email draft to Thorbis support")
            .accessibilityIdentifier("account-delete-support")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .deviceHandoffs($handoff)
    }

    @ViewBuilder private var unavailable: some View {
        Text("Thorbis couldn’t check your request. You can still contact support.")
            .font(Theme.font(14)).foregroundStyle(Theme.warning)
            .fixedSize(horizontal: false, vertical: true)
        if let retry {
            Button(action: retry) {
                Text("Check again").paperButton(.card, tone: .quiet, fills: true)
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("account-delete-reload")
        }
    }
}
