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
        return try? ThorbisAPICoding.makeDecoder().decode(Contents.self, from: data)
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
@MainActor
enum JobDetailCache {
    private static var directory: URL?
    private static var refusedDocuments = Set<String>()
    private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// A verified snapshot can reopen its own details offline. Rotate the directory
    /// before looking at any files, so even an interrupted cleanup cannot grant access.
    static func bind(readCacheID: UUID?, baseDirectory: URL? = nil) {
        guard let readCacheID else { directory = nil; refusedDocuments.removeAll(); return }
        let root = (baseDirectory ?? support).appendingPathComponent("JobDetailCache", isDirectory: true)
        let next = root.appendingPathComponent(readCacheID.uuidString, isDirectory: true)
        guard directory != next else { return }
        refusedDocuments.removeAll()
        directory = next
        refusedDocuments = read(Set<String>.self, "refused-documents.json") ?? []
        // Only read copies live here. Outbox, media and payment intents have their own stores.
        let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for file in files ?? [] where file.lastPathComponent != readCacheID.uuidString {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Discard only the refused document in the cache that made the read.
    static func setDocumentAccess(id: String, invoice: Bool, scope: String, allowed: Bool) {
        guard let directory, scope.hasSuffix("_" + directory.lastPathComponent),
              UUID(uuidString: id) != nil else { return }
        let name = invoice ? "\(id).invoice.json" : "\(id).estimate.json"
        if allowed {
            guard refusedDocuments.remove(name) != nil else { return }
        } else {
            refusedDocuments.insert(name)
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            if invoice { try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id).payments.json")) }
        }
        // Saved list pages have independent keys and can outlive the current session.
        write(refusedDocuments, "refused-documents.json")
    }

    static func permitsDocument(_ id: String, invoice: Bool) -> Bool {
        !refusedDocuments.contains(invoice ? "\(id).invoice.json" : "\(id).estimate.json")
    }

    static func visibleInvoices(_ rows: [InvoiceRecord]) -> [InvoiceRecord] {
        refusedDocuments.isEmpty ? rows : rows.filter { permitsDocument($0.id, invoice: true) }
    }

    static func visibleEstimates(_ rows: [EstimateRecord]) -> [EstimateRecord] {
        refusedDocuments.isEmpty ? rows : rows.filter { permitsDocument($0.id, invoice: false) }
    }

    private static func write<T: Encodable>(_ value: T, _ name: String) {
        guard let directory, !name.contains("/"), !refusedDocuments.contains(name) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(name),
                                                  options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {}
    }

    private static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let directory, !name.contains("/"), !refusedDocuments.contains(name) else { return nil }
        return (try? Data(contentsOf: directory.appendingPathComponent(name))).flatMap { try? ThorbisAPICoding.makeDecoder().decode(type, from: $0) }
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
    static func invoices(_ jobID: String) -> [InvoiceRecord]? {
        guard let rows = read([InvoiceRecord].self, "\(jobID).invoices.json") else { return nil }
        return visibleInvoices(rows)
    }
    static func invoice(_ id: String) -> InvoiceRecord? { read(InvoiceRecord.self, "\(id).invoice.json") }
    static func estimate(_ id: String) -> EstimateRecord? { read(EstimateRecord.self, "\(id).estimate.json") }
    static func payments(_ invoiceID: String) -> [FieldPaymentRecord]? { read([FieldPaymentRecord].self, "\(invoiceID).payments.json") }
    static func notes(_ id: String) -> [JobNoteRecord] { read([JobNoteRecord].self, "\(id).notes.json") ?? [] }
    /// "At this address": the last complete copy, so the section still shows without signal.
    struct SavedHistory: Codable { let savedAt: Date; let history: JobPropertyHistory }
    static func save(history: JobPropertyHistory) { write(SavedHistory(savedAt: .now, history: history), "\(history.jobId).history.json") }
    static func history(_ jobID: String) -> SavedHistory? { read(SavedHistory.self, "\(jobID).history.json") }
    static func clearAll() {
        directory = nil
        try? FileManager.default.removeItem(at: support.appendingPathComponent("JobDetailCache", isDirectory: true))
    }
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
