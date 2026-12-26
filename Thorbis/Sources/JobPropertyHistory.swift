import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Copies a gate or alarm code so it stays on this phone and goes away on its own. A plain copy
/// is handed to the person's other Apple devices and stays on the clipboard until something
/// replaces it.
enum AccessCodeCopy {
    static let lifetime: TimeInterval = 120

    @MainActor
    static func copy(_ code: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: code]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(lifetime)])
    }
}

/// "Before you go in": what the technician should know about the place, read from data the app
/// already has (the job, the customer's locations, equipment and the job's visit history).
///
/// Jobs carry an optional `locationId`. When it is set the section is "At this address" and only
/// shows facts tied to that location. When it isn't (BYR-1593 tracks job service locations), the
/// section is "Customer history" and never presents an account address as the job site.
struct JobPropertyHistory: Codable, Hashable {
    enum Scope: String, Codable { case address, customer }

    struct Fact: Codable, Hashable, Identifiable {
        let label: String
        let value: String
        /// Gate and alarm codes read in tabular digits and copy on a long press.
        let isCode: Bool
        var id: String { label }
    }

    struct Unit: Codable, Hashable, Identifiable {
        let id: String
        let name: String
        let detail: String?
    }

    struct Visit: Codable, Hashable, Identifiable {
        let id: String
        let title: String
        let date: Date?
        /// "You", the coworker's name, or "Another tech" when this phone was not told their name.
        let technician: String?
        let status: String
        /// What was done, from the visit's own notes, when it has any.
        var notes: String? = nil
    }

    let organizationId: String
    let jobId: String
    let customerId: String
    let scope: Scope
    /// Where the access facts come from, e.g. "Home · 412 Birchwood Ln".
    let place: String?
    let facts: [Fact]
    let equipment: [Unit]
    let visits: [Visit]

    var title: String { scope == .address ? "At this address" : "Customer history" }
    var isEmpty: Bool { facts.isEmpty && equipment.isEmpty && visits.isEmpty }

    static let visitLimit = 3

    /// Builds the section from what is loaded. `listedJobs` (the cached job list) is the only
    /// place a past visit's location is known, so at an address a visit without one is left out.
    static func make(job: JobRecord, locations: [ServiceLocationRecord], equipment: [EquipmentRecord],
                     visits: [JobVisitRecord], listedJobs: [Job], currentUserID: String?, names: [String: String] = [:],
                     now: Date = .now) -> JobPropertyHistory {
        let scope: Scope = job.locationId == nil ? .customer : .address
        let place = accessPlace(job: job, locations: locations)

        let units = equipment
            .filter { $0.customerId == job.customerId }
            .filter { scope == .customer || $0.locationId == job.locationId }
            .map { Unit(id: $0.id, name: $0.name, detail: unitDetail($0, now: now)) }

        let locationByJob = Dictionary(listedJobs.map { ($0.id, $0.locationId) }, uniquingKeysWith: { first, _ in first })
        let shownVisits = visits
            .filter { $0.id != job.id }
            .filter { visit in
                guard scope == .address else { return true }
                return locationByJob[visit.id].flatMap { $0 } == job.locationId
            }
            .sorted { ($0.when ?? .distantPast) > ($1.when ?? .distantPast) }
            .prefix(visitLimit)
            .map { visit in
                Visit(id: visit.id, title: visit.title, date: visit.when,
                      technician: visit.assignedToUserId.map { $0 == currentUserID ? "You" : names[$0] ?? "Another tech" },
                      status: visit.status,
                      notes: visit.notes.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })
            }

        return JobPropertyHistory(organizationId: job.organizationId, jobId: job.id, customerId: job.customerId,
                                  scope: scope, place: place.map(placeLine), facts: place.map(facts) ?? [],
                                  equipment: units, visits: Array(shownVisits))
    }

    /// The place whose access facts apply: the job's own location, or, without one, the account's
    /// only service address (shown with that caveat). Never a guess between several addresses.
    static func accessPlace(job: JobRecord, locations: [ServiceLocationRecord]) -> ServiceLocationRecord? {
        let ownLocations = locations.filter { $0.customerId == job.customerId && $0.organizationId == job.organizationId }
        if let locationID = job.locationId {
            return ownLocations.first { $0.id == locationID && $0.kind != "billing" }
        }
        // Without a job site, access facts are shown only when the account has one service address.
        let service = ownLocations.filter { $0.kind != "billing" }
        return service.count == 1 ? service.first : nil
    }

    /// The job's street (the first line of its own location's address), or nil when the job
    /// records no site (BYR-1593). A job without one may be shown at the customer's own address
    /// (`JobFallbackAddress`), with its caveat, never as if it were the job's own site.
    static func street(job: JobRecord, locations: [ServiceLocationRecord]) -> String? {
        guard let locationID = job.locationId,
              let place = locations.first(where: {
                  $0.id == locationID && $0.customerId == job.customerId && $0.organizationId == job.organizationId && $0.kind != "billing"
              })
        else { return nil }
        let first = place.address.split(separator: ",", maxSplits: 1).first.map(String.init) ?? place.address
        let street = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return street.isEmpty ? nil : street
    }

    static func facts(_ place: ServiceLocationRecord) -> [Fact] {
        func clean(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        // In the order they matter at the curb (C-Job): the gate, the dog, then the rest.
        return [clean(place.gateCode).map { Fact(label: "Gate code", value: $0, isCode: true) },
                clean(place.dogOnSite).map { Fact(label: "Dog", value: $0, isCode: false) },
                clean(place.alarmCode).map { Fact(label: "Alarm code", value: $0, isCode: true) },
                clean(place.parking).map { Fact(label: "Parking", value: $0, isCode: false) },
                clean(place.notes).map { Fact(label: "Site notes", value: $0, isCode: false) }].compactMap { $0 }
    }

    private static func placeLine(_ place: ServiceLocationRecord) -> String {
        place.label.isEmpty ? place.address : "\(place.label) · \(place.address)"
    }

    /// "Carrier 24ACC636 · Installed 2019 · 7 yrs". Service dates aren't recorded on equipment.
    static func unitDetail(_ unit: EquipmentRecord, now: Date) -> String? {
        var parts: [String] = []
        let make = [unit.brand, unit.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        if !make.isEmpty { parts.append(make) }
        if let installed = unit.installedOn.flatMap(EquipmentRecord.day) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .company
            parts.append("Installed \(calendar.component(.year, from: installed))")
            let years = calendar.dateComponents([.year], from: installed, to: now).year ?? 0
            parts.append(years < 1 ? "Under a year" : "\(years) \(years == 1 ? "yr" : "yrs")")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Where a job that records no site of its own is shown to be, until BYR-1593 settles which field
/// holds a job's site: the customer's own address (`customers.address`), as the server's job
/// notices and the web job page already show it, when it is their only address on file. That is
/// when no service location says otherwise: they have none, or only the property made from that
/// same address (New customer and Book job's new caller make one). Every surface that shows it says
/// `caveat`. A service location's own address is never promoted to the job's, and nothing shows
/// while the customer's locations are unread.
struct JobFallbackAddress: Equatable {
    static let caveat = "From the customer's only address on file"

    let address: String
    /// The pin of a property at this same address, when one has it.
    let coordinates: FieldCoordinates?

    /// The street line, as a stop's own address reads it.
    var street: String? { NextStopPlace.firstLine(address) }
    var directions: URL? { Directions.url(address: address, coordinates: coordinates) }

    /// - Parameters:
    ///   - locationID: the job's own `locationId`; a job that has one gets no fallback.
    ///   - locations: the customer's locations as read, or nil while they are unread or failed.
    ///   - customerAddress: the customer record's own address.
    static func make(locationID: String?, customerID: String?, organizationID: String?,
                     locations: [ServiceLocationRecord]?, customerAddress: String?) -> JobFallbackAddress? {
        guard locationID == nil, let customerID, let organizationID, let locations else { return nil }
        let address = customerAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !address.isEmpty else { return nil }
        let own = locations.filter { $0.customerId == customerID && $0.organizationId == organizationID }
        let service = own.filter { $0.kind != "billing" }
        if service.isEmpty, own.contains(where: { sameAddress($0.address, address) }) { return nil }
        // A property somewhere else means the account's address is not the only one on file.
        guard service.allSatisfy({ sameAddress($0.address, address) }) else { return nil }
        return JobFallbackAddress(address: address, coordinates: service.lazy.compactMap(\.coordinates).first)
    }

    /// The same words, ignoring case and spacing: the property made from a typed address is that address.
    static func sameAddress(_ lhs: String, _ rhs: String) -> Bool {
        func words(_ value: String) -> [Substring] { value.lowercased().split(whereSeparator: \.isWhitespace) }
        return words(lhs) == words(rhs)
    }
}
