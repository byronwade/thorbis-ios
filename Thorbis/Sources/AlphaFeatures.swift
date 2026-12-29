import Foundation

/// Features held out of the alpha (BYR-2004). Each is a @thorbis/features key at stage `internal`
/// on the server (packages/features/src/catalog.ts): off for every company until an operator
/// override turns it on, and the server refuses its routes while it is off. The app hides the
/// place the same way, from `GET /v1/features`, so one switch turns a feature back on for testing.
enum AlphaFeature {
    /// Equipment units, membership plans, memberships and member pricing.
    static let equipmentMemberships = "equipment_memberships"
    /// Team goals and the technician scorecard.
    static let teamGoals = "team_goals"
    /// Books kept on one phone with no server record: time clock, receipts, truck stock, training,
    /// vendors, marketing, pipeline and the local fleet, equipment, agreements and team additions.
    static let deviceBooks = "device_books"
    /// Messages: calls, texts and email in one place. Not in the server catalog, so always off.
    static let messaging = InboxMessaging.feature
    /// Job texts, which also carry review requests.
    static let jobTexts = "job_sms_notices"
}
