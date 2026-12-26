import Foundation

enum StartupDestination: String, CaseIterable {
    case automatic, home, schedule, jobs, customers, properties, attention, inbox, estimates, invoices
    case billing, priceBook, money, reports, scorecard, team, notices, drafts, businessSettings
    case timeClock, receipts, truckStock, training, pipeline, vendors, marketing
    case localFleet = "local-fleet", localEquipment = "local-equipment"
    case localAgreements = "local-agreements", localTeam = "local-team"

    static func searchRoot(current: String, remembered: String?, phoneVisible: Bool, rememberedAllowed: Bool) -> String {
        guard !phoneVisible, rememberedAllowed, let remembered else { return current }
        return remembered
    }

    func launchTarget(isPermitted: Bool, openedForReason: Bool) -> StartupDestination? {
        guard self != .automatic, isPermitted, !openedForReason else { return nil }
        return self
    }
}

struct StartupDestinationScope {
    let actor: String
    let workspace: String
    let origin: String

    var key: String {
        // Encode each component separately to avoid ambiguous delimiter collisions.
        let parts = [workspace, origin].map { Data($0.utf8).base64EncodedString() }
        return Self.prefix(actor: actor) + parts.joined(separator: ".")
    }

    /// What every key of one person starts with, whatever the workspace.
    static func prefix(actor: String) -> String {
        "thorbis.startupDestination.v1.\(Data(actor.utf8).base64EncodedString())."
    }
}

struct StartupDestinationPreferences {
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func get(for scope: StartupDestinationScope) -> StartupDestination {
        defaults.string(forKey: scope.key).flatMap(StartupDestination.init(rawValue:)) ?? .automatic
    }
    func set(_ destination: StartupDestination, for scope: StartupDestinationScope) {
        if destination == .automatic { defaults.removeObject(forKey: scope.key) }
        else { defaults.set(destination.rawValue, forKey: scope.key) }
    }
}
