import SwiftUI

/// Knows which time zone the open company works in and tells `CompanyTime`. The zone is kept on
/// this phone for each company, so a cold start without signal already shows the right times.
///
/// People who may change the company's settings read it there. Everyone else reads it from the
/// schedule report, which needs no more than seeing jobs and names the zone it counted days in. A
/// server that says neither leaves every time as it was: by the phone's clock.
@MainActor
final class CompanyClock: ObservableObject {
    /// The open company's zone; nil while it is unknown or the company has not set one.
    @Published private(set) var zone: TimeZone?
    /// Goes up when a company's zone is learned for the first time and differs from the phone's.
    /// The screens drawn before that hold days and times cut in the phone's zone, so they are made
    /// again. It is learned right after the first sign-in, before anything is typed.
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

    init(defaults: UserDefaults = .standard, listens: Bool = true) {
        self.defaults = defaults
        self.listens = listens
    }

    /// The company on screen, or nil when none is open.
    func open(_ organizationID: String?) {
        guard listens else { return }
        if self.organizationID != organizationID { asked = nil }
        self.organizationID = organizationID
        apply(organizationID.flatMap { kept($0)?.zone })
    }

    /// What the server said about a company: its zone's name, or nil when it has not set one.
    func heard(_ name: String?, for organizationID: String, now: Date = Date()) {
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = name.isEmpty ? nil : TimeZone(identifier: name)
        // A zone this phone doesn't know is no reason to forget the one it has.
        guard listens, name.isEmpty || heard != nil else { return }
        let first = kept(organizationID) == nil
        var all = defaults.dictionary(forKey: Self.keptKey) ?? [:]
        all[organizationID] = ["zone": name, "read": now.timeIntervalSince1970] as [String: Any]
        defaults.set(all, forKey: Self.keptKey)
        guard organizationID == self.organizationID, zone != heard else { return }
        apply(heard)
        if first, CompanyTime.differs(at: now) { redraws += 1 }
    }

    /// Asks the server, at most once a day for each company.
    func refresh(api: APIClient, session: SessionController, now: Date = Date()) async {
        guard listens, session.phase == .ready, !session.isOffline, let organizationID = session.activeOrganization?.id,
              isDue(organizationID, now: now) else { return }
        if let asked, now.timeIntervalSince(asked) < Self.askAgainAfter { return }
        asked = now
        if session.can("organization.settings.edit") {
            // `onCompanyTimeZone` hears the answer, as it does each time a screen reads these facts.
            _ = try? await api.organizationProfile()
            return
        }
        guard session.can("job.view", feature: "jobs"), let report = try? await api.scheduleReport(),
              let name = report.timeZone else { return }
        heard(ReportPeriods.isCompanyTime(report.periodBasis) ? name : nil, for: organizationID, now: now)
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
