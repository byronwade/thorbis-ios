import SwiftUI

// Owner role editing (GET /v1/organization/role-presets, GET/POST /v1/organization/roles,
// POST /v1/organization/roles/{id}/revise). Online only; every save names the revision it edits.

struct RoleBuilderCatalog: Decodable {
    struct Scope: Decodable, Hashable { let id: String; let label: String }
    struct Condition: Decodable, Hashable {
        struct Input: Decodable, Hashable { let kind: String; let min: Int?; let max: Int?; let step: Int? }
        let id: String
        let label: String
        let input: Input
    }
    struct Capability: Decodable, Identifiable, Hashable {
        let id: String
        let label: String
        let description: String
        let resource: String
        let offlineLabel: String?
        let allowedScopes: [Scope]
        let supportedConditions: [Condition]
    }
    /// A ready-made role: a versioned set of grants to copy into one of the company's own roles.
    struct Preset: Decodable, Identifiable {
        let id: String
        let version: Int
        let label: String
        let description: String
        let grants: [RoleGrant]
    }
    /// Whether the company has locations and teams. "Their location" and "Their team" reach nobody
    /// in a company without them.
    struct Relationships: Decodable, Equatable { let locations: Bool; let teams: Bool }
    let capabilities: [Capability]
    let presets: [Preset]?
    /// Left out by a server that does not say; then every scope is offered, as before.
    var relationships: Relationships? = nil

    /// The scopes worth offering for one permission: Location and Team only where the company has
    /// them. A scope in `keeping` (the saved one, the one chosen now) always stays, so opening a
    /// choice never changes it.
    func scopes(for capability: Capability, keeping: [String?] = []) -> [Scope] {
        guard let relationships else { return capability.allowedScopes }
        return capability.allowedScopes.filter { scope in
            if keeping.contains(scope.id) { return true }
            return switch scope.id {
            case "location": relationships.locations
            case "team": relationships.teams
            default: true
            }
        }
    }

    /// The scope a permission starts with when it is turned on.
    func firstScope(for capability: Capability) -> String {
        scopes(for: capability).first?.id ?? "organization"
    }

    /// The ready-made roles to offer: not Owner, because handing over the company has its own page
    /// (Team, Ownership), and not one the company already made a role of.
    static func offered(_ presets: [Preset]?, besides names: [String]) -> [Preset] {
        let taken = Set(names.map { $0.lowercased() })
        return (presets ?? []).filter { $0.id != "owner" && !taken.contains($0.label.lowercased()) }
    }
}

struct RoleGrant: Codable, Hashable {
    var capability: String
    var scope: String
    var conditions: [String: Int]?
    var effect: String?
}

struct OrganizationRoleDetail: Decodable {
    struct Role: Decodable { let id: String; let currentRevision: Int }
    struct Revision: Decodable { let name: String; let description: String?; let grants: [RoleGrant] }
    let role: Role
    let revision: Revision
}

/// What creating or saving a role answers: the role at its new version, without its name or
/// grants. Those are read with `organizationRole(_:)`.
struct OrganizationRoleIdentity: Decodable {
    let id: String
    let currentRevision: Int
}

extension APIClient {
    func roleBuilderCatalog() async throws -> RoleBuilderCatalog {
        try await send("GET", "/v1/organization/role-presets")
    }

    func organizationRole(_ id: String) async throws -> OrganizationRoleDetail {
        guard UUID(uuidString: id) != nil else { throw Problem(title: "Invalid role ID", status: nil, detail: id) }
        return try await send("GET", "/v1/organization/roles/\(id)")
    }

    func createOrganizationRole(name: String, description: String, idempotencyKey: String) async throws -> OrganizationRoleIdentity {
        struct Body: Encodable { let idempotencyKey: String; let name: String; let description: String; let grants: [RoleGrant]; let reason: String }
        return try await send("POST", "/v1/organization/roles",
                              body: Body(idempotencyKey: idempotencyKey, name: name, description: description, grants: [],
                                         reason: "Created in the Thorbis iPhone app"))
    }

    /// A ready-made role becomes one of the company's own roles. The server copies the grants of
    /// that version, so the phone never sends a list of its own.
    func createOrganizationRole(from preset: RoleBuilderCatalog.Preset, idempotencyKey: String) async throws -> OrganizationRoleIdentity {
        struct Source: Encodable { let id: String; let version: Int }
        struct Body: Encodable { let idempotencyKey: String; let name: String; let description: String; let sourcePreset: Source; let reason: String }
        return try await send("POST", "/v1/organization/roles",
                              body: Body(idempotencyKey: idempotencyKey, name: preset.label, description: preset.description,
                                         sourcePreset: Source(id: preset.id, version: preset.version),
                                         reason: "Created in the Thorbis iPhone app"))
    }

    /// The role id comes from the route only.
    func reviseOrganizationRole(_ id: String, expectedRevision: Int, name: String, description: String,
                                grants: [RoleGrant]) async throws -> OrganizationRoleIdentity {
        struct Body: Encodable { let expectedRevision: Int; let name: String; let description: String; let grants: [RoleGrant]; let reason: String }
        guard UUID(uuidString: id) != nil else { throw Problem(title: "Invalid role ID", status: nil, detail: id) }
        return try await send("POST", "/v1/organization/roles/\(id)/revise",
                              body: Body(expectedRevision: expectedRevision, name: name, description: description, grants: grants,
                                         reason: "Changed in the Thorbis iPhone app"))
    }
}

/// The server's length rules for a role (domains/access-control/src/schemas.ts): it trims, then
/// allows 80 code points in a name and 400 in a description. Checked before sending so a long
/// name or description is said in plain words and nothing is sent. An empty name is not judged
/// here; the callers keep their own words for that.
enum RoleTextRules {
    static let nameLimit = 80
    static let descriptionLimit = 400

    static func nameProblem(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ServerTextLength.fitsCodePoints(trimmed, limit: nameLimit) ? nil : "Keep the role name to 80 characters."
    }

    static func descriptionProblem(_ description: String) -> String? {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return ServerTextLength.fitsCodePoints(trimmed, limit: descriptionLimit) ? nil : descriptionWords
    }

    /// The editor's error line after the Rename card is confirmed: the description words go once
    /// the description fits and stay while it is still too long; any other words are left alone.
    static func errorAfterRename(_ current: String?, description: String) -> String? {
        guard current == descriptionWords else { return current }
        return descriptionProblem(description)
    }

    private static let descriptionWords = "Keep the description to 400 characters."
}

/// Everything a role can do, in plain words, grouped by what it touches. Each switch turns a
/// permission on; "Whose" picks how far it reaches (their own jobs, their team, everything).
struct RoleEditorView: View {
    let roleID: String
    /// How many people hold this role, for Paper 63's "Role · 2 members"; nil leaves it out.
    var memberCount: Int? = nil
    let onSaved: () async -> Void
    @EnvironmentObject private var api: APIClient
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: RoleBuilderCatalog?
    @State private var detail: OrganizationRoleDetail?
    @State private var name = ""
    @State private var summary = ""
    @State private var grants: [String: RoleGrant] = [:]
    /// Explicit denies aren't edited here; they are kept exactly as they were.
    @State private var denies: [RoleGrant] = []
    @State private var busy = false
    @State private var error: String?
    /// Paper 63's •••: Rename role, which holds the name and what the role is for.
    @State private var renaming = false
    /// Said under the name when Save is pressed without one; clears as they type.
    @State private var nameProblem: String?
    @Environment(\.noSignal) private var noSignal

    private var groups: [(String, [RoleBuilderCatalog.Capability])] {
        let visible = catalog?.capabilities ?? []
        return Dictionary(grouping: visible, by: \.resource)
            .map { ($0.key, $0.value.sorted { $0.label < $1.label }) }
            .sorted { $0.0 < $1.0 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Paper 63: "Role · 2 members" small above the role's name in 34 Bold.
                PaperPageTitle(eyebrow: roleLine, title: name.isEmpty ? "Role" : name)
                NeedsSignalNote(words: "Changing a role needs a connection.").padding(.horizontal, Theme.gutter).padding(.top, 8)
                if let nameProblem { FieldProblem(message: nameProblem).padding(.horizontal, Theme.gutter).padding(.top, 2) }

                if catalog == nil && error == nil {
                    SkeletonRows(count: 6, leading: false).padding(.top, 16)
                }
                // A role with nothing turned on can start from a ready-made one. It only fills in the
                // switches below; nothing is saved until Save changes.
                if grants.isEmpty, !startingPoints.isEmpty {
                    PaperSection("Start from", count: nil) {
                        ForEach(startingPoints) { preset in
                            if preset.id != startingPoints.first?.id { WellDivider() }
                            startingPointRow(preset)
                        }
                    }
                    .paperCardMargin().padding(.top, 16)
                }
                // One card per thing a permission touches, a switch on each row.
                ForEach(groups, id: \.0) { resource, capabilities in
                    PaperSection(Self.groupTitle(resource), count: nil) {
                        ForEach(capabilities) { capability in
                            if capability.id != capabilities.first?.id { WellDivider() }
                            capabilityRow(capability)
                                .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 10)
                                .frame(minHeight: 56)
                        }
                    }
                    .paperCardMargin().padding(.top, 16)
                }
                if let error { ErrorBanner(message: error).padding(.top, 12) }
                // Paper 63: the one rule no role changes, centred under the last card.
                if catalog != nil {
                    Text("Owner always has full access and cannot be restricted")
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, Theme.gutter).padding(.top, 16)
                    // Paper 63 ends on one quiet full-width pill on the card tone. Paper's reads
                    // "Reset to default"; a custom role has no default to go back to, so the pill
                    // is the screen's one action: saving what the switches say.
                    Button { attemptSave() } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(Theme.foreground) }
                            Text("Save changes")
                        }
                        .paperButton(.commit, tone: .quiet, fills: true)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(busy || detail == nil || noSignal)
                    .paperCardMargin().padding(.top, 14)
                    .accessibilityIdentifier("role-save")
                }
            }
            .padding(.bottom, 32)
        }
        .foregroundStyle(Theme.foreground)
        .background(Theme.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ThorbisToolbarItem(placement: .topBarTrailing) {
                // Paper 63: the ••• circle. The name and what the role is for live behind it.
                ThorbisMenu(items: [ThorbisMenuItem("Rename role", icon: "pencil") { renaming = true }],
                            title: name.isEmpty ? "Role" : name, accessibilityLabel: "Role actions") {
                    CreamCircleLabel(symbol: "ellipsis", glyph: .more)
                }
            }
        }
        .thorbisConfirm("Rename role", message: "Save changes to keep the new name.", isPresented: $renaming,
                        fields: [ThorbisConfirmField(label: "Role name", text: $name),
                                 ThorbisConfirmField(label: "What this role is for", text: $summary)]) {
            nameProblem = nil
            error = RoleTextRules.errorAfterRename(error, description: summary)
        }
        .task { await load() }
    }

    /// "team_and_company" → "Team and company" (Paper 63's group labels are sentence case).
    private static func groupTitle(_ resource: String) -> String {
        let words = resource.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private var roleLine: String {
        guard let memberCount else { return "Role" }
        return "Role \u{00B7} \(memberCount) member\(memberCount == 1 ? "" : "s")"
    }

    /// Pressing Save with a blank name says what's missing under the title and opens Rename.
    /// A name or description longer than the server allows is said the same way (the
    /// description on the error line, as it has no line of its own) and nothing is sent.
    private func attemptSave() {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            nameProblem = "Name the role, like \u{201C}Lead technician.\u{201D}"
            renaming = true
        } else if let problem = RoleTextRules.nameProblem(name) {
            nameProblem = problem
            renaming = true
        } else if let problem = RoleTextRules.descriptionProblem(summary) {
            error = problem
            renaming = true
        } else {
            Task { await save() }
        }
    }

    /// Read before any switch is on, so a loaded role that already has permissions never shows them.
    private var startingPoints: [RoleBuilderCatalog.Preset] {
        guard detail != nil else { return [] }
        return RoleBuilderCatalog.offered(catalog?.presets, besides: [])
    }

    private func startingPointRow(_ preset: RoleBuilderCatalog.Preset) -> some View {
        Button { start(from: preset) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.label).font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                Text(preset.description).font(Theme.font(14)).foregroundStyle(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaperCardMetrics.inset).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Turns on the permissions this role usually has")
        .accessibilityIdentifier("role-start-\(preset.id)")
    }

    private func start(from preset: RoleBuilderCatalog.Preset) {
        grants = Dictionary(preset.grants.map { ($0.capability, $0) }, uniquingKeysWith: { first, _ in first })
        if summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { summary = preset.description }
    }

    /// Location and Team only where the company has them, plus what this role was saved with.
    private func offeredScopes(_ capability: RoleBuilderCatalog.Capability) -> [RoleBuilderCatalog.Scope] {
        let saved = detail?.revision.grants.first { $0.capability == capability.id }?.scope
        return catalog?.scopes(for: capability, keeping: [saved, grants[capability.id]?.scope]) ?? capability.allowedScopes
    }

    @ViewBuilder private func capabilityRow(_ capability: RoleBuilderCatalog.Capability) -> some View {
        let enabled = grants[capability.id] != nil
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { enabled }, set: { on in
                if on { grants[capability.id] = RoleGrant(capability: capability.id, scope: catalog?.firstScope(for: capability) ?? "organization") }
                else { grants[capability.id] = nil }
            })) {
                // Paper 63: one line per permission in 16 Medium; what it means is read to VoiceOver.
                Text(capability.label).font(Theme.font(16, weight: .medium)).tracking(-0.16).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(Theme.brand)
            .accessibilityHint(capability.description)
            let offered = offeredScopes(capability)
            if enabled, offered.count > 1 {
                ThorbisSelect(options: offered.map { ($0.id, $0.label) },
                              selection: Binding(get: { grants[capability.id]?.scope ?? "" },
                                                 set: { grants[capability.id]?.scope = $0 }),
                              label: "Whose")
            }
            if enabled {
                ForEach(capability.supportedConditions, id: \.id) { condition in
                    let value = grants[capability.id]?.conditions?[condition.id]
                    HStack {
                        Text(condition.label).font(Theme.font(13)).foregroundStyle(Theme.muted)
                        Spacer()
                        TextField(condition.input.kind == "percentage" ? "No limit %" : "No limit $",
                                  text: Binding(get: { value.map { condition.input.kind == "percentage" ? "\($0)" : paymentAmountText($0) } ?? "" },
                                                set: { text in setCondition(capability.id, condition, text) }), prompt: .placeholder(condition.input.kind == "percentage" ? "No limit %" : "No limit $"))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .font(Theme.monoFont(15)).frame(maxWidth: 120)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func setCondition(_ capability: String, _ condition: RoleBuilderCatalog.Condition, _ text: String) {
        var grant = grants[capability]
        var conditions = grant?.conditions ?? [:]
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            conditions[condition.id] = nil
        } else if condition.input.kind == "percentage", let number = Int(trimmed) {
            conditions[condition.id] = min(max(number, condition.input.min ?? 0), condition.input.max ?? 100)
        } else if let cents = MoneyInput.cents(trimmed, maximumCents: 100_000_000_000) {
            conditions[condition.id] = cents
        }
        grant?.conditions = conditions.isEmpty ? nil : conditions
        grants[capability] = grant
    }

    private func load() async {
        do {
            async let catalogRequest = api.roleBuilderCatalog()
            async let detailRequest = api.organizationRole(roleID)
            let (loadedCatalog, loadedDetail) = try await (catalogRequest, detailRequest)
            catalog = loadedCatalog
            detail = loadedDetail
            name = loadedDetail.revision.name
            summary = loadedDetail.revision.description ?? ""
            grants = Dictionary(loadedDetail.revision.grants.filter { $0.effect != "deny" }.map { ($0.capability, $0) },
                                uniquingKeysWith: { first, _ in first })
            denies = loadedDetail.revision.grants.filter { $0.effect == "deny" }
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard let detail else { return }
        busy = true
        defer { busy = false }
        do {
            let ordered = grants.values.sorted { $0.capability < $1.capability } + denies
            _ = try await api.reviseOrganizationRole(roleID, expectedRevision: detail.role.currentRevision,
                                                     name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                                     description: summary.trimmingCharacters(in: .whitespacesAndNewlines), grants: ordered)
            await onSaved()
            dismiss()
        } catch is CancellationError {
        } catch {
            self.error = error.isConnectivityFailure ? "Saving a role needs a connection." : error.localizedDescription
        }
    }
}
