import Foundation
import Network

/// Watches the device's network path so the app can resync the moment signal returns.
@MainActor
final class ConnectivityMonitor: ObservableObject {
    @Published private(set) var isConnected = true
    var onReconnect: (() -> Void)?
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            let constrained = path.isConstrained
            Task { @MainActor in
                DayPrefetch.shared.constrained = constrained
                guard let self, self.isConnected != connected else { return }
                self.isConnected = connected
                if connected { self.onReconnect?() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.thorbis.field.connectivity"))
    }

    deinit { monitor.cancel() }
}

/// The last jobs and customers the server returned for one actor in one workspace,
/// kept on disk (complete file protection until first unlock) so the schedule opens
/// without signal. Cleared on sign-out.
struct WorkspaceCache {
    struct Contents: Codable {
        let savedAt: Date
        let jobs: [Job]
        let customers: [Customer]
        var readCacheID: UUID? = nil
    }

    private let directory: URL

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = base.appendingPathComponent("WorkspaceCache", isDirectory: true)
    }

    private func file(actorID: String, organizationID: String) -> URL {
        let safe = "\(actorID)_\(organizationID)".filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directory.appendingPathComponent("\(safe).json")
    }

    func load(actorID: String, organizationID: String) -> Contents? {
        guard let data = try? Data(contentsOf: file(actorID: actorID, organizationID: organizationID)) else { return nil }
        return try? JSONDecoder().decode(Contents.self, from: data)
    }

    func save(_ contents: Contents, actorID: String, organizationID: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(contents)
            try data.write(to: file(actorID: actorID, organizationID: organizationID),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A cache write failure only costs the offline copy; live data is unaffected.
        }
    }

    func remove(actorID: String, organizationID: String) {
        try? FileManager.default.removeItem(at: file(actorID: actorID, organizationID: organizationID))
    }

    func clearAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Job details, notes, the closeout checklist, invoices and payments as last read, so a job
/// opened before still opens and can be worked without signal (OF-04).
enum JobDetailCache {
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("JobDetailCache", isDirectory: true)
    }

    private static func write<T: Encodable>(_ value: T, _ name: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(name),
                                                  options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {}
    }

    private static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        (try? Data(contentsOf: directory.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    static func save(_ job: JobRecord) { write(job, "\(job.id).job.json") }
    static func save(notes: [JobNoteRecord], jobID: String) { write(notes, "\(jobID).notes.json") }
    static func save(closeout: FieldCloseout, jobID: String) { write(closeout, "\(jobID).closeout.json") }
    static func save(invoices: [InvoiceRecord], jobID: String) { write(invoices, "\(jobID).invoices.json") }
    static func save(invoice: InvoiceRecord) { write(invoice, "\(invoice.id).invoice.json") }
    static func save(estimate: EstimateRecord) { write(estimate, "\(estimate.id).estimate.json") }
    static func save(payments: [FieldPaymentRecord], invoiceID: String) { write(payments, "\(invoiceID).payments.json") }
    static func job(_ id: String) -> JobRecord? { read(JobRecord.self, "\(id).job.json") }
    static func save(stop: NextStopPlace) { write(stop, "\(stop.jobID).stop.json") }
    static func stop(_ id: String) -> NextStopPlace? { read(NextStopPlace.self, "\(id).stop.json") }
    static func closeout(_ jobID: String) -> FieldCloseout? { read(FieldCloseout.self, "\(jobID).closeout.json") }
    static func invoices(_ jobID: String) -> [InvoiceRecord]? { read([InvoiceRecord].self, "\(jobID).invoices.json") }
    static func invoice(_ id: String) -> InvoiceRecord? { read(InvoiceRecord.self, "\(id).invoice.json") }
    static func estimate(_ id: String) -> EstimateRecord? { read(EstimateRecord.self, "\(id).estimate.json") }
    static func payments(_ invoiceID: String) -> [FieldPaymentRecord]? { read([FieldPaymentRecord].self, "\(invoiceID).payments.json") }
    static func notes(_ id: String) -> [JobNoteRecord] { read([JobNoteRecord].self, "\(id).notes.json") ?? [] }
    /// "At this address": the last complete copy, so the section still shows without signal.
    struct SavedHistory: Codable { let savedAt: Date; let history: JobPropertyHistory }
    static func save(history: JobPropertyHistory) { write(SavedHistory(savedAt: .now, history: history), "\(history.jobId).history.json") }
    static func history(_ jobID: String) -> SavedHistory? { read(SavedHistory.self, "\(jobID).history.json") }
    static func clearAll() { try? FileManager.default.removeItem(at: directory) }
}

/// The estimate or invoice as this phone last read it, shown for the moment before the live one
/// arrives so the screen is never blank. It is only ever looked at: every action (send, approve,
/// issue, edit, take a payment) waits for the live read.
enum SavedDocumentPreview {
    static func estimate(_ saved: EstimateRecord?, id: String, organization: String?, scope: JobDocumentScope? = nil) -> EstimateRecord? {
        guard let saved, let organization, saved.id == id, saved.organizationId == organization else { return nil }
        if let scope, !scope.contains(saved, requestedID: id) { return nil }
        return saved
    }

    static func invoice(_ saved: InvoiceRecord?, id: String, organization: String?, scope: JobDocumentScope? = nil) -> InvoiceRecord? {
        guard let saved, let organization, saved.id == id, saved.organizationId == organization else { return nil }
        if let scope, !scope.contains(saved) { return nil }
        return saved
    }
}
