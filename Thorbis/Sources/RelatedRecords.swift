import Foundation

/// A job or an invoice that came from another record: enough to name it and open it.
struct RelatedRecord: Decodable, Identifiable, Hashable {
    let id: String
    let label: String?
}

private struct RelatedRecordPage: Decodable {
    let items: [RelatedRecord]
}

/// Whose a location is, from the one field of its row that says so.
private struct LocationOwnerPage: Decodable {
    struct Item: Decodable {
        let customerID: String?

        private enum Key: String, CodingKey { case fields }
        private enum Field: String, CodingKey { case customer = "locations.customer_id" }

        init(from decoder: Decoder) throws {
            let item = try decoder.container(keyedBy: Key.self)
            let fields = try item.nestedContainer(keyedBy: Field.self, forKey: .fields)
            customerID = try fields.decodeIfPresent(String.self, forKey: .customer)
        }
    }
    let items: [Item]
}

extension APIClient {
    /// The customer a service location belongs to, for a page that knows only the location. Nil when
    /// the location is gone.
    func customerID(ofLocation id: String) async throws -> String? {
        guard let filter = Self.relationFilter("locations.id", ids: [id]) else { return nil }
        let page: LocationOwnerPage = try await send("GET", "/v1/query", queryItems: [
            URLQueryItem(name: "resourceId", value: "locations"),
            URLQueryItem(name: "viewId", value: "locations.all"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "filter", value: filter),
        ])
        return page.items.first?.customerID
    }

    /// The records of one kind that point at `id`, as the web's record pages ask for them
    /// (`GET /v1/query` with one relation filter). A few at most: this feeds a page's related pills.
    func relatedRecords(_ resource: String, field: String, id: String) async throws -> [RelatedRecord] {
        guard let filter = Self.relationFilter(field, ids: [id]) else { return [] }
        let page: RelatedRecordPage = try await send("GET", "/v1/query", queryItems: [
            URLQueryItem(name: "resourceId", value: resource),
            URLQueryItem(name: "viewId", value: "\(resource).all"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "filter", value: filter),
        ])
        return page.items
    }

    /// "This field is one of these records": the server takes 1 to 32 record ids. nil when there is
    /// no id to ask about, so a bad one is never sent as text.
    nonisolated static func relationFilter(_ field: String, ids: [String]) -> String? {
        let known = Set(ids.filter { UUID(uuidString: $0) != nil }.map { $0.lowercased() })
        let values = known.sorted().prefix(32).map { "\"\($0)\"" }
        guard !values.isEmpty else { return nil }
        let isOne = values.count == 1
        let test = isOne ? "is" : "is_any_of"
        let value = isOne ? values[0] : "[" + values.joined(separator: ",") + "]"
        return #"{"schemaVersion":1,"root":{"type":"condition","field":"\#(field)","operator":"\#(test)","value":\#(value)}}"#
    }
}
