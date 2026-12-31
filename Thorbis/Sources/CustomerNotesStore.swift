import Foundation

// Paper 48N "Notes": the last row of the customer's card ("Prefers texts · dog in back yard").
// Where the server keeps customer notes (`customer_notes`), a new note goes there and the whole
// company reads it. Without it, notes are kept on this phone for the workspace: anyone who signs
// in to this workspace on this phone reads them, and nobody else does. Each note says who wrote it
// and when.

/// A note about a customer as the company keeps it. It is never edited or deleted.
struct CustomerNoteRecord: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let customerId: String
    let authorUserId: String
    let body: String
    let createdAt: String
    /// Who wrote it. Missing right after adding one, and when the writer's account is gone.
    var authorName: String? = nil
}

/// A note about a customer, written on this phone.
struct CustomerPhoneNote: Codable, Identifiable, Equatable {
    let id: String
    let customerID: String
    var body: String
    /// Who wrote it: the account id, and the name as it was then.
    let authorID: String
    let authorName: String
    let createdAt: String
    /// Set when the words were changed after they were first saved.
    var editedAt: String?

    init(id: String = UUID().uuidString, customerID: String, body: String, authorID: String, authorName: String,
         createdAt: String = ThorbisAPICoding.makeISO8601Formatter().string(from: Date()), editedAt: String? = nil) {
        self.id = id; self.customerID = customerID; self.body = body; self.authorID = authorID
        self.authorName = authorName; self.createdAt = createdAt; self.editedAt = editedAt
    }
}

enum CustomerNoteRules {
    static let limit = 2_000

    /// Whether the server keeps this company's customer notes and this person may read them.
    @MainActor static func isShared(_ session: SessionController) -> Bool {
        session.can("customer.view", feature: ServerFlag.customerNotes.rawValue)
    }

    /// The words as they are kept: trimmed. Nil when there is nothing to keep or it is too long.
    static func clean(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.count > limit ? nil : trimmed
    }

    /// The first line of each of the newest notes ("Prefers texts · Dog in back yard").
    static func firstLines(_ bodies: [String], limit: Int = 2) -> String? {
        let lines = bodies.prefix(limit).compactMap { body in
            body.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
        }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: " · ")
    }

    /// The note a save whose answer was lost left on the server: the same words, by the same person,
    /// that this phone had not seen before.
    static func landed(_ body: String, by authorID: String?, in notes: [CustomerNoteRecord], known: Set<String>) -> CustomerNoteRecord? {
        guard let authorID else { return nil }
        return notes.first { $0.body == body && $0.authorUserId == authorID && !known.contains($0.id) }
    }

    static let uncertainSave = "This note may already be saved. Check the customer's notes before adding it again."

    static func saveProblem(_ error: Error) -> String {
        if error as? NoteSaveError == .inFlight {
            return "A note is still saving. Check the customer's notes before adding it again."
        }
        guard RetryKey<String>.isDefinite(error) || error.neverReachedServer else { return uncertainSave }
        return "The note was not saved. \(error.plainMessage(subject: "customer notes"))"
    }

    /// Newest first; notes saved in the same second keep a steady order.
    static func newestFirst(_ notes: [CustomerPhoneNote]) -> [CustomerPhoneNote] {
        notes.sorted { a, b in
            switch (JobFiltering.date(a.createdAt), JobFiltering.date(b.createdAt)) {
            case let (x?, y?): x == y ? a.id > b.id : x > y
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): a.createdAt == b.createdAt ? a.id > b.id : a.createdAt > b.createdAt
            }
        }
    }

    /// The hub row's line: the newest notes' first lines ("Prefers texts · dog in back yard").
    static func summary(_ notes: [CustomerPhoneNote], limit: Int = 2) -> String? {
        firstLines(newestFirst(notes).map { $0.body }, limit: limit)
    }

    /// "Ramon Mendez · Nov 17, 2026" and "edited" when it was.
    static func byline(_ note: CustomerPhoneNote, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var parts = [note.authorName.isEmpty ? "Someone on this phone" : note.authorName]
        if let day = dayLabel(note.createdAt, calendar: calendar, locale: locale) { parts.append(day) }
        if note.editedAt != nil { parts.append("edited") }
        return parts.joined(separator: " · ")
    }

    /// "Ramon Mendez · Nov 17, 2026" for a note the company keeps: "You" for the reader's own, and
    /// only the date when the server has no name for the writer.
    static func byline(_ note: CustomerNoteRecord, me: String?, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let sent = (note.authorName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let writer = me != nil && note.authorUserId == me ? "You" : sent
        let day = dayLabel(note.createdAt, calendar: calendar, locale: locale) ?? ""
        return [writer, day].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func dayLabel(_ stamp: String, calendar: Calendar, locale: Locale) -> String? {
        guard let date = JobFiltering.date(stamp) else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("MMMdyyyy")
        return formatter.string(from: date)
    }
}

private struct CustomerNotesBook: Codable {
    var notes: [CustomerPhoneNote] = []
}

/// The workspace's customer notes on this phone: one protected file per workspace, named by a
/// hash so no id is readable on disk. Every change is written before it shows.
@MainActor
final class CustomerNotesStore {
    let fileURL: URL
    private var book: CustomerNotesBook

    init(organizationID: String, directory: URL? = nil) throws {
        let name = try LearnPartition.name(kind: "customer-notes", actorID: nil, organizationID: organizationID)
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CustomerNotes", isDirectory: true)
        fileURL = root.appendingPathComponent("\(name).json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            book = try ThorbisAPICoding.makeDecoder().decode(CustomerNotesBook.self, from: Data(contentsOf: fileURL))
        } else {
            book = CustomerNotesBook()
        }
    }

    private func commit(_ next: CustomerNotesBook) throws {
        try LearnPartition.write(JSONEncoder().encode(next), to: fileURL)
        book = next
    }

    /// This customer's notes, newest first.
    func notes(for customerID: String) -> [CustomerPhoneNote] {
        CustomerNoteRules.newestFirst(book.notes.filter { $0.customerID.caseInsensitiveCompare(customerID) == .orderedSame })
    }

    @discardableResult
    func add(customerID: String, body: String, authorID: String, authorName: String, now: Date = Date()) throws -> CustomerPhoneNote {
        guard let text = CustomerNoteRules.clean(body) else {
            throw Problem(title: "Write the note first", status: nil, detail: "A note needs words, up to \(CustomerNoteRules.limit) characters.")
        }
        let note = CustomerPhoneNote(customerID: customerID, body: text, authorID: authorID,
                                     authorName: authorName.trimmingCharacters(in: .whitespacesAndNewlines),
                                     createdAt: ThorbisAPICoding.makeISO8601Formatter().string(from: now))
        var next = book
        next.notes.append(note)
        try commit(next)
        return note
    }

    /// Changes a note's words. Who wrote it and when stay; it is marked edited.
    @discardableResult
    func edit(_ id: String, body: String, now: Date = Date()) throws -> CustomerPhoneNote {
        guard let text = CustomerNoteRules.clean(body) else {
            throw Problem(title: "Write the note first", status: nil, detail: "A note needs words, up to \(CustomerNoteRules.limit) characters.")
        }
        guard let index = book.notes.firstIndex(where: { $0.id == id }) else {
            throw Problem(title: "That note is no longer on this phone", status: nil, detail: nil)
        }
        var next = book
        if next.notes[index].body != text {
            next.notes[index].body = text
            next.notes[index].editedAt = ThorbisAPICoding.makeISO8601Formatter().string(from: now)
            try commit(next)
        }
        return next.notes[index]
    }

    func remove(_ id: String) throws {
        var next = book
        next.notes.removeAll { $0.id == id }
        try commit(next)
    }
}

/// Owns the open store for the views. Another workspace hides the old one's notes at once.
@MainActor
final class CustomerNotesModel: ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var error: String?
    private var key: String?
    private var store: CustomerNotesStore?

    var isOpen: Bool { store != nil }

    func bind(organizationID: String?) {
        guard let organizationID else {
            store = nil; key = nil; error = nil; revision += 1
            return
        }
        let next = organizationID.lowercased()
        guard key != next || store == nil else { return }
        store = nil
        key = next
        do {
            store = try CustomerNotesStore(organizationID: organizationID)
            error = nil
        } catch {
            self.error = "Notes on this phone could not be opened. \(error.localizedDescription)"
        }
        revision += 1
    }

    func notes(for customerID: String) -> [CustomerPhoneNote] { store?.notes(for: customerID) ?? [] }

    private func open() throws -> CustomerNotesStore {
        guard let store else { throw Problem(title: "Notes are not open on this phone", status: nil, detail: nil) }
        return store
    }

    func add(customerID: String, body: String, authorID: String, authorName: String) throws {
        try open().add(customerID: customerID, body: body, authorID: authorID, authorName: authorName)
        revision += 1
    }

    func edit(_ id: String, body: String) throws {
        try open().edit(id, body: body)
        revision += 1
    }

    func remove(_ id: String) throws {
        try open().remove(id)
        revision += 1
    }
}

/// The customer's notes as the company keeps them, for the customer's page and its Notes page.
@MainActor
final class CustomerServerNotes: ObservableObject {
    /// Newest first. nil until they have been read.
    @Published private(set) var notes: [CustomerNoteRecord]?
    @Published private(set) var error: String?
    private var customerID: String?
    private var unconfirmed: UnconfirmedNote?
    private var hasBaseline = false
    private var saving = false
    private var readID: UUID?

    func load(_ customerID: String, api: APIClient) async {
        let request = UUID()
        readID = request
        if self.customerID != customerID {
            notes = nil
            error = nil
            unconfirmed = nil
            hasBaseline = false
            self.customerID = customerID
        }
        do {
            // One saved page invalidates the baseline, even if the final page is live.
            // Keep the ordinary offline reader available for display only.
            let read: [CustomerNoteRecord]
            let live: Bool
            if api.knownOffline {
                read = try await api.customerNotes(customerID)
                live = false
            } else {
                do {
                    read = try await SavedCopies.$liveOnly.withValue(true) { try await api.customerNotes(customerID) }
                    live = true
                } catch where error.isConnectivityFailure && api.savedCopyScope != nil && !SavedCopies.liveOnly && !Task.isCancelled {
                    read = try await api.customerNotes(customerID)
                    live = false
                }
            }
            guard self.customerID == customerID, readID == request else { return }
            notes = read
            hasBaseline = live
            error = nil
        } catch {
            guard !(error is CancellationError), self.customerID == customerID, readID == request else { return }
            hasBaseline = false
            // Notes already on screen stay; there is nothing newer to say.
            if notes == nil { self.error = error.plainMessage(subject: "the notes") }
        }
    }

    /// The server has no key for a repeated save. Compare a lost response only with
    /// the complete list from before that attempt, never a list learned on retry.
    func add(_ body: String, to customerID: String, by authorID: String?, api: APIClient) async throws {
        // The editor can be closed and reopened while its original task is still running.
        guard !saving else { throw NoteSaveError.inFlight }
        saving = true
        defer { saving = false }
        if self.customerID == nil { self.customerID = customerID }
        guard self.customerID == customerID else { throw CancellationError() }
        if let lost = unconfirmed, lost.body == body {
            guard lost.authorID == authorID else { throw NoteSaveError.uncertain }
            do {
                if try await landed(lost, api: api) { return }
            } catch {
                // A refusal to read notes says nothing about the earlier write.
                throw NoteSaveError.uncertain
            }
        }
        let attempt = UnconfirmedNote(customerID: customerID, authorID: authorID, body: body,
                                      known: hasBaseline ? notes.map { Set($0.map(\.id)) } : nil)
        do {
            let saved = try await api.addCustomerNote(customerID, body: body)
            guard self.customerID == customerID else { return }
            // A list requested before this save may omit the newly confirmed note.
            readID = nil
            unconfirmed = nil
            notes = [saved] + (notes ?? []).filter { $0.id != saved.id }
            error = nil
        } catch {
            guard self.customerID == customerID else { throw NoteSaveError.uncertain }
            guard !RetryKey<String>.isDefinite(error), !error.neverReachedServer else { unconfirmed = nil; throw error }
            unconfirmed = attempt
            guard (try? await landed(attempt, api: api)) == true else { throw NoteSaveError.uncertain }
        }
    }

    private func landed(_ attempt: UnconfirmedNote, api: APIClient) async throws -> Bool {
        let read = try await SavedCopies.$liveOnly.withValue(true) { try await api.customerNotes(attempt.customerID) }
        guard customerID == attempt.customerID, read.allSatisfy({ $0.customerId == attempt.customerID }) else {
            throw NoteSaveError.uncertain
        }
        readID = nil
        notes = read
        error = nil
        hasBaseline = true
        guard let authorID = attempt.authorID, !authorID.isEmpty else { throw NoteSaveError.uncertain }
        guard let known = attempt.known else {
            // The list is now visible, but an identical note could predate this attempt.
            if read.contains(where: { $0.body == attempt.body && $0.authorUserId == authorID }) {
                throw NoteSaveError.uncertain
            }
            return false
        }
        guard let saved = CustomerNoteRules.landed(attempt.body, by: authorID, in: read, known: known) else { return false }
        guard !saved.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteSaveError.uncertain }
        unconfirmed = nil
        return true
    }
}

private enum NoteSaveError: Error { case uncertain, inFlight }

private struct UnconfirmedNote {
    let customerID: String
    let authorID: String?
    let body: String
    /// Missing means the initial load failed. An empty set means it succeeded with no notes.
    let known: Set<String>?
}
