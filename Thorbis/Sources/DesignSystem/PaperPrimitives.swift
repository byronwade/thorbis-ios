import SwiftUI

// The app's shared parts, drawn from design.thorbis.com: one search-and-filter field per list,
// segments on a quiet track, groups as a 13/500 label over one card of rows with space and no rule
// between them, one ink commit per screen, quiet circles for icon-only actions. Every screen builds
// from these, so a change here is a change everywhere. The `Paper` names stay so call sites read the
// same; the values are the site's.

extension Theme {
    /// The quiet control fill: ink at 8% over whatever it sits on (the filter circle in the search
    /// field, the call and message circles on a card, a secondary button).
    static let quietFill = foreground.opacity(0.08)
    /// A chosen chip's or filter's ground: the neutral `chosen` step. Selection is a fill, not a wash.
    static let brandTint = chosen
    /// The ring of something not chosen or not started (white 40% / black 26%).
    static let borderStrong = Color(uiColor: UIColor { traits in
        let dark = traits.userInterfaceStyle == .dark
        let high = traits.accessibilityContrast == .high
        return (dark ? UIColor.white : UIColor.black).withAlphaComponent(high ? 0.75 : dark ? 0.40 : 0.26)
    })
    /// A drawer count, a drawer section label, the role under the person's name: the marker.
    static let subtleForeground = muted
}

// MARK: - Search and filter field

/// The typed-in twin of `PaperSearchBar`: the same card well, magnifier and 16pt "Search",
/// but the words are a real field that narrows the list under it (Paper 20E Estimates, 20F
/// Invoices, 55 Team). With a `filter` it takes Paper 87A's measures (46 tall, 12 leading, the
/// 40pt circle 6 from the right); alone it is 20E's 48-tall well.
///
///     PaperSearchInput(text: $search, label: "Search estimates") {
///         Button { showFilters = true } label: { PaperFilterCircle(active: filtered) }
///     }
///     .paperCardMargin()
struct PaperSearchInput<Filter: View>: View {
    @Binding var text: String
    /// Spoken name of the field ("Search estimates").
    let label: String
    var placeholder = "Search"
    @ViewBuilder var filter: Filter

    private var hasFilter: Bool { Filter.self != EmptyView.self }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if hasFilter { PaperIcon(.search, size: 18, color: Theme.muted) }
                else { PaperIcon(.searchField, size: 18, color: Theme.muted) }
            }
            .accessibilityHidden(true)
            TextField(label, text: $text, prompt: .placeholder(placeholder))
                .font(Theme.font(16)).foregroundStyle(Theme.foreground)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    PaperIcon(.close, size: 12, color: Theme.muted)
                        .frame(width: 22, height: 22).background(Theme.quietFill, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Clear search")
            }
            // The circle's 44pt target overhangs its 40pt face by 2, so 4 + 2 is Paper's 6.
            if hasFilter { filter.padding(.leading, -2) }
        }
        .padding(.leading, hasFilter ? 12 : 14)
        .padding(.trailing, hasFilter ? 4 : (text.isEmpty ? 14 : 2))
        .frame(minHeight: 48)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }
}

extension PaperSearchInput where Filter == EmptyView {
    init(text: Binding<String>, label: String, placeholder: String = "Search") {
        self.init(text: text, label: label, placeholder: placeholder) { EmptyView() }
    }
}

extension PaperGlyph {
    /// Paper 20E/20F's 18pt magnifier: a 5.5 circle and its handle, 1.6 strokes.
    static let searchField = PaperGlyph(box: 18, [.circle(8, 8, 5.5, 1.6), .stroke("M12.2 12.2L15.5 15.5", 1.6)])
}

/// A filter shown in the search field as a chip; × takes it off.
struct PaperFilterChip: Identifiable {
    let id: String
    let title: String
    let remove: () -> Void
}

/// The search field under the title. Card fill, radius 12 with a 1px rim, 48 tall, 12 in from the
/// leading edge and 6 from the trailing one, 8 between its parts. The 18pt glass and the words
/// ("Search", 15 Regular muted) open Search; what narrows the list sits inside as chips; the 40pt filter circle trails. Give it `.paperCardMargin()` (16 from the screen edges).
///
///     PaperSearchBar(placeholder: "Search", chips: chips) {
///         Button { showFilters = true } label: { PaperFilterCircle(active: filtered) }
///     }
///     .paperCardMargin()
struct PaperSearchBar<Filter: View>: View {
    let placeholder: String
    var chips: [PaperFilterChip] = []
    @ViewBuilder var filter: Filter
    @Environment(\.paperSearch) private var search

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
        if search == nil && chips.isEmpty {
            HStack {
                Spacer(minLength: 0)
                filter
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        } else {
            HStack(spacing: 0) {
                magnifier
                // Chips and the words when they fit; otherwise the chips scroll and the glass searches.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        chipRow
                        searchWords
                    }
                    ScrollView(.horizontal) { chipRow }
                        .scrollIndicators(.hidden)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The circle's 44pt target overhangs its 40pt face by 2, so 4 + 2 is Paper's 6.
                filter.padding(.leading, 6)
            }
            .padding(.leading, search == nil ? 12 : 0).padding(.trailing, 4)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Theme.panel, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
        }
    }

    /// Without the shell's Search (the iPad layout), the field never pretends to search: no glass
    /// and no words, only the chips and the filter circle.
    @ViewBuilder private var magnifier: some View {
        if let search {
            Button(action: search.run) {
                PaperIcon(.search, size: 18, color: Theme.muted)
                    .padding(.leading, 12).padding(.trailing, 8)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Search")
            .accessibilityIdentifier("header-search")
        }
    }

    @ViewBuilder private var searchWords: some View {
        if let search {
            // The glass is the one VoiceOver stop for Search; the words are a bigger target for a thumb.
            Button(action: search.run) {
                Text(placeholder).font(Theme.font(16)).foregroundStyle(Theme.muted).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityHidden(true)
        } else {
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var chipRow: some View {
        if !chips.isEmpty {
            HStack(spacing: 8) {
                ForEach(chips) { chip in PaperFilterChipButton(chip: chip) }
            }
        }
    }
}

/// One chip in the search field: what narrows the list, and an 11pt × that takes it off.
struct PaperFilterChipButton: View {
    let chip: PaperFilterChip

    var body: some View {
        Button(action: chip.remove) {
            HStack(spacing: 6) {
                Text(chip.title).lineLimit(1)
                PaperIcon(.close, size: 11, color: Theme.muted)
            }
            .choiceChip(isOn: true)
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .accessibilityLabel("\(chip.title) filter")
        .accessibilityHint("Removes this filter")
    }
}

/// The search field's filter circle: 36pt with the three shortening lines, an accent mark on it while a
/// filter narrows the list. A label only: wrap it in a `Button` or a `ThorbisMenu`.
struct PaperFilterCircle: View {
    var active = false
    var body: some View {
        PaperIcon(.filter, size: 16, color: active ? Theme.brandText : Theme.foreground)
            .frame(width: 36, height: 36)
            .background(active ? Theme.chosen : Theme.quietFill, in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

// MARK: - Groups and cards

// MARK: - Headers and labels (consistency pass, 2026-11-18)

/// Where a page's title sits: the 44pt circles 2 under the status bar, then 14 to the 30/500 title, so the title's box starts 60 under the status bar on every
/// page, whether the circles are the header's own row or sit in the navigation bar.
enum PaperHeaderMetrics {
    /// Status bar to the title's box.
    static let titleBelowStatusBar: CGFloat = 60
    /// The navigation bar that carries the back or menu circle: 54 tall from iOS 26, 44 before.
    static var barHeight: CGFloat { if #available(iOS 26.0, *) { 54 } else { 44 } }
    /// The space above a title that follows the navigation bar.
    static var titleTopUnderBar: CGFloat { titleBelowStatusBar - barHeight }
    /// The space above a title that follows the header's own 44pt circle row.
    static let titleTopUnderCircles: CGFloat = 14
}

/// The title block every page shares (MA-05): the 30/500 title 20 from the screen's edge and, 2 under
/// it, one 15/20 muted line. A long title wraps; it never truncates. The block ends at its last line:
/// a label or a card follows 22 under it, a search field or tabs 14.
///
///     PaperPageTitle(title: "Time and profit", subtitle: "AC repair · 2h 10m")   // full-width column
///     PaperPageTitle(title: "Checklist", subtitle: line, columnInset: 16)         // inside a 16pt column
struct PaperPageTitle: View {
    /// Only where Paper prints a record's reference over its name (63 "Role · 2 members", 51
    /// "CALL-0142 · (916) 555-0148"): one 15/20 muted line above the title. Never the parent page's name.
    var eyebrow: String? = nil
    let title: String
    var subtitle: String? = nil
    /// The space already between the screen's edge and this block: 0 in a full-width column,
    /// `PaperCardMetrics.margin` inside a card column.
    var columnInset: CGFloat = 0
    /// False where the page draws its own 44pt circle row straight above the title.
    var underBar = true
    /// Only where a container already places the block (a list section's own inset): the space above.
    var top: CGFloat? = nil
    var titleIdentifier: String? = nil
    var subtitleIdentifier: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let eyebrow, !eyebrow.isEmpty {
                Text(eyebrow).font(Theme.font(15)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(title).font(Theme.font(30, weight: .medium)).tracking(-0.6)
                .foregroundStyle(Theme.foreground)
                .lineLimit(typeSize.isAccessibilitySize ? 5 : 3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .modifier(OptionalIdentifier(identifier: titleIdentifier))
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(Theme.font(15)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 20, alignment: .leading)
                    .modifier(OptionalIdentifier(identifier: subtitleIdentifier))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, max(0, Theme.gutter - columnInset))
        .padding(.top, top ?? (underBar ? PaperHeaderMetrics.titleTopUnderBar : PaperHeaderMetrics.titleTopUnderCircles))
    }
}

/// A section's label: 13/500 muted, the count at the trailing
/// edge in 13 Regular, 4 in from the card's edge and 8 above the card. A page leaves 22 above it:
/// the caller's stack spacing or `.padding(.top, 22)` adds that. This is the one label; a column
/// that already sits 16 from the screen uses it as is, a full-width column uses `PaperCardLabel`.
///
///     PaperSectionLabel(title: "Hours")
///     PaperSectionLabel(title: "In progress", count: 2)
///     PaperSectionLabel(title: "Contacts") { addButton }
struct PaperSectionLabel<Trailing: View>: View {
    let title: String
    var count: Int? = nil
    /// The count with its unit ("4 jobs", "4 · 7.5h"); wins over `count`.
    var countText: String? = nil
    /// Today's and tomorrow's day label is muted; a later day is ink.
    var titleColor: Color = Theme.muted
    /// The label's inset from its column: 4 beside a card, 0 inside a sheet.
    var inset: CGFloat = 4
    /// The space to the card: Paper's 8. Pass 0 only inside a stack whose own spacing is that 8.
    var gap: CGFloat = 8
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title).font(Theme.font(13, weight: .medium)).foregroundStyle(titleColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let countText {
                Text(countText).font(Theme.font(13)).foregroundStyle(Theme.muted)
            } else if let count, count > 0 {
                Text("\(count)").font(Theme.font(13)).foregroundStyle(Theme.muted)
                    .accessibilityLabel("\(count)")
            }
            trailing
        }
        .frame(minHeight: 18)
        .padding(.horizontal, inset)
        .padding(.bottom, gap)
    }
}

extension PaperSectionLabel where Trailing == EmptyView {
    init(title: String, count: Int? = nil, countText: String? = nil, titleColor: Color = Theme.muted, inset: CGFloat = 4, gap: CGFloat = 8) {
        self.init(title: title, count: count, countText: countText, titleColor: titleColor, inset: inset, gap: gap) { EmptyView() }
    }
}

/// `PaperSectionLabel` for a full-width column: the same label, 20 from the screen's edge.
///
///     PaperCardLabel(title: "In progress", count: 2)
///     PaperCardLabel(title: "Later today", countText: "4 jobs")
struct PaperCardLabel<Trailing: View>: View {
    let title: String
    var count: Int? = nil
    /// The count with its unit ("4 jobs", "4 · 7.5h"); wins over `count`.
    var countText: String? = nil
    /// Today's and tomorrow's day label is muted; a later day is ink.
    var titleColor: Color = Theme.muted
    @ViewBuilder var trailing: Trailing

    var body: some View {
        PaperSectionLabel(title: title, count: count, countText: countText, titleColor: titleColor) { trailing }
            .padding(.horizontal, PaperCardMetrics.margin)
    }
}

extension PaperCardLabel where Trailing == EmptyView {
    init(title: String, count: Int? = nil, countText: String? = nil, titleColor: Color = Theme.muted) {
        self.init(title: title, count: count, countText: countText, titleColor: titleColor) { EmptyView() }
    }
}

/// A panel groups related rows. A lone row keeps its full tap and swipe area on the canvas.
enum PaperGroupFraming {
    static func framed(rowCount: Int) -> Bool { rowCount > 1 }
}

/// One card of rows: the card fill, radius 14, clipped, 16 from the screen's edges. Rows pad themselves
/// (16 leading and trailing, 10 above and below); that space is what tells them apart, never a line.
struct PaperRowsCard<Content: View>: View {
    var framed = true
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if framed { shape.fill(Theme.panel) } }
            .clipShape(shape)
            .paperCardMargin()
    }
}

extension View {
    /// One row of a `PaperRowsCard` drawn on its own, for long lists: the rows sit directly in the
    /// page's lazy stack, so only the rows on screen are built. Same fill, radius and margin as
    /// the card; the first row carries the top corners and the last the bottom ones.
    func paperRowsCardSlice(first: Bool, last: Bool, framed: Bool = true) -> some View {
        let r = Theme.cardRadius
        let shape = UnevenRoundedRectangle(topLeadingRadius: first ? r : 0, bottomLeadingRadius: last ? r : 0,
                                           bottomTrailingRadius: last ? r : 0, topTrailingRadius: first ? r : 0,
                                           style: .continuous)
        return frame(maxWidth: .infinity, alignment: .leading)
            .background { if framed { shape.fill(Theme.panel) } }
            .clipShape(shape)
            .paperCardMargin()
    }
}

/// A person's initials on a quiet circle, 28pt. One letter below 28, so the type never drops under 12.
struct PaperInitials: View {
    let name: String
    var size: CGFloat = 28

    var body: some View {
        Text(size < 28 ? String(initials(name).prefix(1)) : initials(name))
            .font(.custom("Inter-Regular", fixedSize: max(Theme.minimumSize, (size * 0.36).rounded())).weight(.medium))
            .foregroundStyle(Theme.subtle)
            .frame(width: size, height: size)
            .background(Theme.fill, in: Circle())
            .accessibilityLabel("Assigned to \(name)")
    }
}

// MARK: - Buttons

/// The app's control ramp. One ink commit on a screen, 50 tall; everything else is a quiet button or a
/// circle. Buttons share one shape, radius 12, whatever their size (D-023: role owns prominence, the
/// group owns geometry); chips are capsules. A feature file never types its own height, radius or
/// label font.
enum PaperControl {
    enum Size {
        /// Field mode's one action ("On my way"): 60 tall. Only on the gloves-on job screen.
        case field
        /// A screen's or a sheet's commit ("Show 7 jobs", "Save draft" beside it): 50 tall, 17/500.
        case commit
        /// The main action on a card ("Navigate"): 48 tall, 17/500.
        case card
        /// Every other button ("Text instead", "Resume", "Done"): 44 tall, 15/500.
        case secondary
        /// A button inside a row or a tight strip ("Schedule"): 36 tall to the eye, 44 to the finger,
        /// 13/500.
        case compact

        var height: CGFloat {
            switch self { case .field: 60; case .commit: 50; case .card: 48; case .secondary: 44; case .compact: 36 }
        }
        var type: CGFloat {
            switch self { case .field, .commit, .card: 17; case .secondary: 15; case .compact: 13 }
        }
        /// Either side of the words when the button hugs them.
        var inset: CGFloat {
            switch self { case .field, .commit: 20; case .card: 18; case .secondary: 16; case .compact: 12 }
        }
        var glyph: CGFloat {
            switch self { case .field: 20; case .commit, .card, .secondary: 16; case .compact: 14 }
        }
    }

    enum Tone {
        /// The one commit: ink with inverse type, lifted (MA-08).
        case ink
        /// Everything else: the type colour on a quiet fill with a 1px rim ("Save draft", "Add").
        case quiet
        /// A destructive commit: white on red ("Delete my account").
        case danger
        /// A destructive action that is not the commit: red words on the quiet fill.
        case dangerQuiet

        var type: Color {
            switch self {
            case .ink: Theme.onInk
            case .quiet: Theme.foreground
            case .danger: .white
            case .dangerQuiet: Theme.destructive
            }
        }
        /// The two tones that stand on `CommitGround`; the quiet ones are flat.
        var lifts: Bool { self == .ink || self == .danger }
    }

    /// A choice or filter chip: a 32-tall capsule, 44 to the finger, 13/500 whether or not it is chosen
    /// so the row never moves.
    static let chipHeight: CGFloat = 32
    /// A small status word on a row or a card ("Low", "Invite pending"): 28 tall, 12/500, 10 either side.
    static let statusHeight: CGFloat = 28
    /// A text field or a picker well: 48 tall, radius 12, 14 either side, 15 Regular.
    static let fieldHeight: CGFloat = 48
    static let fieldRadius: CGFloat = Theme.controlRadius
}

private struct PaperButtonFace: ViewModifier {
    let size: PaperControl.Size
    let tone: PaperControl.Tone
    let fills: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.thorbisPressed) private var pressed

    func body(content: Content) -> some View {
        let words = content
            .font(Theme.font(size.type, weight: .medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, fills ? 16 : size.inset).padding(.vertical, 8)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: size.height)
        Group {
            if tone.lifts {
                words.commitGround(enabled: isEnabled, fill: tone == .danger ? Theme.destructiveFill : Theme.ink, type: tone.type)
            } else {
                let shape = RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                words
                    .foregroundStyle(isEnabled ? tone.type : Theme.subtle)
                    .tint(tone.type)
                    .background(Theme.quietFill.opacity(isEnabled ? (pressed ? 0.7 : 1) : 0.6), in: shape)
                    .overlay(shape.strokeBorder(Theme.border.opacity(isEnabled ? 1 : 0.5), lineWidth: 1))
            }
        }
        // 36 to the eye is still 44 to the finger.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// A chip that turns one choice on or off, or names a chosen value: a 32-tall capsule in 13/500. Off, it
/// is a rim with quiet words; on, the neutral chosen ground with the type colour. The weight never
/// changes, so a row of chips holds still as the choice moves.
private struct ChoiceChipFace: ViewModifier {
    let isOn: Bool
    let compact: Bool
    func body(content: Content) -> some View {
        content
            .font(Theme.font(13, weight: .medium))
            .foregroundStyle(isOn ? Theme.foreground : Theme.subtle)
            .padding(.horizontal, compact ? 8 : 12)
            .frame(minWidth: compact ? 44 : nil)
            .frame(minHeight: PaperControl.chipHeight)
            .background(isOn ? Theme.chosen : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

extension View {
    /// A plain fact under a record's title ("Draft", "Renews Mar 2027", the customer): the chip's own
    /// 28-tall capsule on the card, with no press. The caller sets the words at 13/500.
    func factChip(leading: CGFloat = 10) -> some View {
        padding(.leading, leading).padding(.trailing, 10)
            .frame(minHeight: Theme.chipHeight)
            .background(Theme.panel, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
    }

    /// The one chip face (MA-10). A label only: the caller wraps it in a `Button` and marks it selected.
    func choiceChip(isOn: Bool, compact: Bool = false) -> some View {
        modifier(ChoiceChipFace(isOn: isOn, compact: compact))
    }
}

extension View {
    /// Dresses any label (words, or a glyph and words) as one of the app's buttons. Sizes and tones are
    /// `PaperControl`'s; a button that needs a different height needs a reason next to it.
    ///
    ///     Button(action: edit) { Text("Edit").paperButton(.secondary, tone: .quiet) }.buttonStyle(PressStyle())
    func paperButton(_ size: PaperControl.Size = .secondary, tone: PaperControl.Tone = .quiet,
                     fills: Bool = false) -> some View {
        modifier(PaperButtonFace(size: size, tone: tone, fills: fills))
    }
}

/// A button with words and an optional leading mark, in the control ramp. A label only: wrap it in a
/// `Button`, a `NavigationLink` or a `ThorbisMenu`.
///
///     Button(action: text) { PaperButtonLabel(title: "Text instead", symbol: "bubble.left") }.buttonStyle(PressStyle())
struct PaperButtonLabel: View {
    let title: String
    var glyph: PaperGlyph? = nil
    /// An SF Symbol, where Paper draws no glyph of its own for this action.
    var symbol: String? = nil
    var size: PaperControl.Size = .secondary
    var tone: PaperControl.Tone = .quiet
    /// True fills the row; false hugs the words.
    var fills = false
    var busy = false

    var body: some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView()
            } else if let glyph {
                PaperIcon(glyph, size: size.glyph, color: tone.type)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: size.glyph - 1, weight: .medium)).accessibilityHidden(true)
            }
            Text(title)
        }
        .paperButton(size, tone: tone, fills: fills)
    }
}

/// The commit at a card's size: 48 tall on a card ("Navigate"), 50 as a sheet's or a screen's commit
/// ("Show 7 jobs"). `quiet` is its secondary twin ("Create your first job" on an empty screen).
/// `PaperButtonLabel` in the ink tone; kept so the screens that already say `PaperPillLabel` read the same.
struct PaperPillLabel: View {
    let title: String
    var glyph: PaperGlyph? = nil
    var symbol: String? = nil
    /// 48 on a card, 50 as the commit. No other value: the ramp is `PaperControl.Size`.
    var height: CGFloat = 48
    var quiet = false
    var busy = false
    /// False hugs the words instead of filling the row.
    var fills = true

    var body: some View {
        PaperButtonLabel(title: title, glyph: glyph, symbol: symbol,
                         size: height >= 50 ? .commit : .card, tone: quiet ? .quiet : .ink,
                         fills: fills, busy: busy)
    }
}

/// A tappable row's trailing chevron: the 16pt drawn chevron in the muted
/// tone. Every row that opens something ends in this, never an SF Symbol at its own size.
struct PaperChevron: View {
    var body: some View {
        PaperIcon(.chevronRight, size: 16, color: Theme.muted).accessibilityHidden(true)
    }
}

/// The quiet round button: a 48pt circle with a 20pt glyph (the call and message circles beside
/// Navigate). 44 in a tighter row. A label only.
struct PaperRoundLabel: View {
    var glyph: PaperGlyph? = nil
    var symbol: String? = nil
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let glyph {
                PaperIcon(glyph, size: 20)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.foreground)
            }
        }
        .frame(width: size, height: size)
        .background(Theme.quietFill, in: Circle())
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Circle())
    }
}

/// `PaperRoundLabel` as a plain button with its spoken name.
struct PaperRoundButton: View {
    var glyph: PaperGlyph? = nil
    var symbol: String? = nil
    let label: String
    var size: CGFloat = 48
    let action: () -> Void

    var body: some View {
        Button(action: action) { PaperRoundLabel(glyph: glyph, symbol: symbol, size: size) }
            .buttonStyle(PressStyle())
            .accessibilityLabel(label)
    }
}

// MARK: - Chips and segments

/// A chip's face on its own, where the chip is a menu's or a link's label.
struct PaperChoiceChipLabel: View {
    let title: String
    let isOn: Bool

    var body: some View {
        Text(title).lineLimit(1).choiceChip(isOn: isOn)
    }
}

/// A chip that turns one choice on or off.
struct PaperChoiceChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) { PaperChoiceChipLabel(title: title, isOn: isOn) }
            .buttonStyle(PressStyle())
            .animation(Theme.selectionSpring(reduceMotion: reduceMotion), value: isOn)
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// A sheet's segmented choice: the same track as `PaperTabs` (radius 12, 3 inside it a 36-tall raised
/// segment of radius 9, so the corners stay concentric).
struct PaperSheetSegments: View {
    let options: [String]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let on = option == selection
                Button { selection = option } label: {
                    Text(option).font(Theme.font(13, weight: .medium))
                        .foregroundStyle(on ? Theme.foreground : Theme.subtle)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.selectedSegment)
                                    .shadow(color: Theme.segmentShadow, radius: 2.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle().inset(by: -4))
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.segmentTrack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .sensoryFeedback(.selection, trigger: selection)
    }
}
