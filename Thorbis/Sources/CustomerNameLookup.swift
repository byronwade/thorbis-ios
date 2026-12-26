import Foundation

/// The order customer names are read in, one customer at a time.
///
/// A technician gets an empty customer list by design and reads each customer through an assigned
/// job. The names a person needs next come first: today's visits, then upcoming ones, then other
/// open jobs. Those are read on every refresh, the first ones before the jobs show, so a corrected
/// name arrives too. Finished jobs only need a name once, so theirs are read only while unknown.
/// Nothing is left out; `APIClient.customerNames` keeps it to six reads at once.
enum CustomerNameLookup {
    /// Customers whose names a refresh does not have to read again: something else changed, and each
    /// name read by id is a request of its own.
    @TaskLocal static var kept = Set<String>()

    struct Order: Equatable {
        /// Customers of today's, upcoming and other open jobs.
        var open: [String] = []
        /// Customers who only have finished or canceled jobs, newest first.
        var finished: [String] = []
        var all: [String] { open + finished }
    }

    static func order(_ jobs: [Job], now: Date = Date(), calendar: Calendar = .company) -> Order {
        enum Turn: Int { case today, upcoming, open, finished }
        struct Place { let customerID: String; let turn: Turn; let distance: TimeInterval }
        let places = jobs.compactMap { job -> Place? in
            guard let customerID = job.customerId else { return nil }
            let visit = JobFiltering.date(job.scheduledFor)
            // Today's visits stay on the day's list after they are finished.
            if let visit, job.status != "canceled", calendar.isDate(visit, inSameDayAs: now) {
                return Place(customerID: customerID, turn: .today, distance: visit.timeIntervalSince(now))
            }
            if ["completed", "canceled"].contains(job.status) {
                let changed = JobFiltering.date(job.updatedAt) ?? visit ?? .distantPast
                return Place(customerID: customerID, turn: .finished, distance: now.timeIntervalSince(changed))
            }
            if let visit, visit > now {
                return Place(customerID: customerID, turn: .upcoming, distance: visit.timeIntervalSince(now))
            }
            // Overdue or not booked yet: the most recent first.
            let changed = visit ?? JobFiltering.date(job.updatedAt) ?? .distantPast
            return Place(customerID: customerID, turn: .open, distance: now.timeIntervalSince(changed))
        }.sorted { left, right in
            if left.turn != right.turn { return left.turn.rawValue < right.turn.rawValue }
            return left.distance == right.distance ? left.customerID < right.customerID : left.distance < right.distance
        }
        var order = Order(), seen = Set<String>()
        for place in places where seen.insert(place.customerID).inserted {
            if place.turn == .finished { order.finished.append(place.customerID) } else { order.open.append(place.customerID) }
        }
        return order
    }

    /// The new list with the names already known for these jobs' customers. A read that failed this
    /// time never turns a name back into "Customer".
    static func keepingKnown(_ customers: [Customer], jobs: [Job], known: [Customer]) -> [Customer] {
        let listed = Set(customers.map(\.id)), needed = Set(jobs.compactMap(\.customerId))
        return customers + known.filter { needed.contains($0.id) && !listed.contains($0.id) }
    }

    /// The list with what was just read: a customer already in it takes the new facts, in place.
    static func keepingRead(_ customers: [Customer], read: [Customer]) -> [Customer] {
        let latest = Dictionary(read.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = Set(customers.map(\.id))
        return customers.map { latest[$0.id] ?? $0 } + read.filter { !listed.contains($0.id) }
    }
}
