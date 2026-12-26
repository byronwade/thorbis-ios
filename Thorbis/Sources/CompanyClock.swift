import SwiftUI

/// Knows which time zone the open company works in and tells `CompanyTime`. The zone is kept on
/// this phone for each company, so a cold start without signal already shows the right times.
///
/// People who may change the company's settings read it there. Everyone else reads it from the
/// schedule report, which needs no more than seeing jobs and names the zone it counted days in. A
/// server that says neither leaves every time as it was: by the phone's clock.
///
/// The answer can come late: the first launch may have had no signal. By then someone may be typing,
/// and screens keep days cut in the zone they were made in. So a zone that would change the times on
/// screen waits until the main screen is at rest (`CompanyTimeRedraw`), and then every time changes at once.
@MainActor
final class CompanyClock: ObservableObject {
    /// The open company's zone; nil while it is unknown or the company has not set one.
    @Published private(set) var zone: TimeZone?
    /// A zone was heard that shows other times than the ones on screen, and it isn't used yet.
    @Published private(set) var redrawWaiting = false
    /// Goes up when that zone is taken into use: the main screen is then made again from the start.
    @Published private(set) var redraws = 0

    static let keptKey = "company-time-zones"
    /// How long an answer is good for before the server is asked again.
    static let keptFor: TimeInterval = 24 * 60 * 60

    /// A question that got no answer is not asked again on every return to the app.
    static let askAgainAfter: TimeInterval = 10 * 60

    private let defaults: UserDefaults
    /// Off for the sample company, whose zone is given once.
    private let listens: Bool
    private var organizationID: String?
    private var asked: Date?
    /// The question on its way. It outlives the view that asked, whose task ends at every check of
    /// the session; a slow answer would otherwise be thrown away each time the app is reopened.
    private var asking: (organizationID: String, task: Task<Void, Never>)?

    init(defaults: UserDefaults = .standard, listens: Bool = true) {
        self.defaults = defaults
        self.listens = listens
    }

    /// The company on screen, or nil when none is open. The session has just opened it, so no screen
    /// has been drawn for it yet and the zone kept here can be used at once.
    func open(_ organizationID: String?) {
        guard listens else { return }
        if self.organizationID != organizationID { asked = nil }
        self.organizationID = organizationID
        apply(organizationID.flatMap { kept($0)?.zone })
        wait(false)
    }

    /// What the server said about a company: its zone's name, or nil when it has not set one.
    func heard(_ name: String?, for organizationID: String, now: Date = Date()) {
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = name.isEmpty ? nil : TimeZone(identifier: name)
        // A zone this phone doesn't know is no reason to forget the one it has.
        guard listens, name.isEmpty || heard != nil else { return }
        var all = defaults.dictionary(forKey: Self.keptKey) ?? [:]
        all[organizationID] = ["zone": name, "read": now.timeIntervalSince1970] as [String: Any]
        defaults.set(all, forKey: Self.keptKey)
        guard organizationID == self.organizationID else { return }
        let changes = !CompanyTime.sameClock(heard ?? TimeZone.current, CompanyTime.zone, around: now) // phone time
        if !changes { apply(heard) }
        wait(changes)
    }

    /// The main screen is at rest: every time on it changes to the zone that was heard.
    func useWaitingZone() {
        guard redrawWaiting else { return }
        apply(organizationID.flatMap { kept($0)?.zone })
        redraws += 1
        wait(false)
    }

    private func wait(_ next: Bool) {
        if redrawWaiting != next { redrawWaiting = next }
    }

    /// Asks the server, at most once a day for each company.
    func refresh(api: APIClient, session: SessionController, now: Date = Date()) async {
        guard listens, session.phase == .ready, !session.isOffline, let organizationID = session.activeOrganization?.id,
              isDue(organizationID, now: now) else { return }
        if let asking, asking.organizationID == organizationID { return await asking.task.value }
        if let asked, now.timeIntervalSince(asked) < Self.askAgainAfter { return }
        let task = Task { await ask(api: api, session: session, organizationID: organizationID, now: now) }
        asking = (organizationID, task)
        await task.value
        if asking?.task == task { asking = nil }
    }

    private func ask(api: APIClient, session: SessionController, organizationID: String, now: Date) async {
        do {
            if session.can("organization.settings.edit") {
                // `onCompanyTimeZone` hears the answer, as it does each time a screen reads these
                // facts. A copy saved on this phone is no answer.
                _ = try await SavedCopies.$liveOnly.withValue(true) { try await api.organizationProfile() }
            } else if session.can("job.view", feature: "jobs") {
                let report = try await api.scheduleReport()
                if let name = report.timeZone {
                    heard(ReportPeriods.isCompanyTime(report.periodBasis) ? name : nil, for: organizationID, now: now)
                }
            } else { return }
        } catch {
            // Called off, or never sent: nobody was asked, so the next chance is taken.
            if error is CancellationError || error.neverReachedServer { return }
        }
        if organizationID == self.organizationID { asked = now }
    }

    /// Signing out leaves nothing about the company on this phone.
    func forgetAll() {
        defaults.removeObject(forKey: Self.keptKey)
        open(nil)
    }

    func isDue(_ organizationID: String, now: Date = Date()) -> Bool {
        kept(organizationID).map { now.timeIntervalSince($0.read) >= Self.keptFor } ?? true
    }

    func apply(_ next: TimeZone?) {
        CompanyTime.use(next)
        if zone != next { zone = next }
    }

    private func kept(_ organizationID: String) -> (zone: TimeZone?, read: Date)? {
        guard let entry = defaults.dictionary(forKey: Self.keptKey)?[organizationID] as? [String: Any],
              let name = entry["zone"] as? String, let read = entry["read"] as? Double else { return nil }
        return (name.isEmpty ? nil : TimeZone(identifier: name), Date(timeIntervalSince1970: read))
    }
}

/// Makes the main screen again once the company's zone is known and shows other times than the ones
/// on screen. That takes away whatever is open, so it waits until nothing is: no page over a place's
/// first one, no sheet, no keyboard, no words in a field, and not while a customer holds the phone.
struct CompanyTimeRedraw: ViewModifier {
    @ObservedObject var clock: CompanyClock
    @EnvironmentObject private var estimateHandoff: JobEstimateHandoffPresenter
    @EnvironmentObject private var legacyHandoff: LegacyCustomerPresenter

    func body(content: Content) -> some View {
        content.task(id: clock.redrawWaiting) {
            var wasBusy = false
            while clock.redrawWaiting, !Task.isCancelled {
                let atRest = !withCustomer && ScreenAtRest.now
                // After a wait, the page that was open may still be sliding away: look once more.
                if atRest, !wasBusy { return clock.useWaitingZone() }
                wasBusy = !atRest
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var withCustomer: Bool {
        estimateHandoff.idleRevision == nil || estimateHandoff.active != nil || legacyHandoff.active != nil
    }
}

/// Under a schedule and beside every time picked for a visit, only while the phone's clock shows
/// another time than the company's: "Visit times are in Pacific Time, your company's time. This
/// phone is in Eastern Time."
struct CompanyTimeNote: View {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    /// The space on both sides; 0 inside a column that has its own.
    var margin: CGFloat = 0

    var body: some View {
        if let words = CompanyTime.note() {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "clock").font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
                Text(words).fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.font(13)).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, margin + 4).padding(.top, top).padding(.bottom, bottom)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("company-time-note")
        }
    }
}
