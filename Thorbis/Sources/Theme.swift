import SwiftUI
import UIKit

/// design.thorbis.com on iOS (25 December 2026). The site owns colour, type, shape and depth; the
/// iPhone sizes are its "Mobile app" rules (MA-08 commits, MA-09 type, MA-10 shape, MF-02 money).
enum Theme {
    /// The site's phone ramp at the default size. Each step scales with the Dynamic Type style
    /// closest to its size (HIG-008).
    /// Two weights, 400 and 500, and nothing smaller than 12 (MA-09). Heavier weights resolve to
    /// Medium and other sizes snap to the ramp, so every call site follows the rule.
    static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let size = onRamp(size)
        return Font.custom("Inter-Regular", size: size, relativeTo: textStyle(for: size)).weight(allowed(weight))
    }
    /// A record's title (MA "Record title", 24/500): a job, a customer, a stop's street.
    static func heading(weight: Font.Weight = .medium) -> Font {
        Font.custom("Inter-Regular", size: 24, relativeTo: .title).weight(allowed(weight))
    }
    /// The one figure a screen is about (MF-02 hero, 34 on a phone and 40 on iPad, tabular). Set it
    /// with `displayTracking(wide:)` and keep it on one line with `minimumScaleFactor`, so a long
    /// amount shrinks on a small phone or at an accessibility size instead of clipping.
    static func display(wide: Bool = false) -> Font {
        Font.custom("Inter-Regular", size: wide ? 40 : 34, relativeTo: .largeTitle).weight(.medium).monospacedDigit()
    }
    static func displayTracking(wide: Bool = false) -> CGFloat { wide ? -0.8 : -0.68 }
    /// The amount being collected, when it is the whole screen (Collect payment, Payment received,
    /// Scan to pay): the top of the customer range, 40, because the customer reads it too.
    static func paymentAmountFont() -> Font {
        Font.custom("Inter-Regular", size: 40, relativeTo: .largeTitle).weight(.medium).monospacedDigit()
    }
    static let paymentAmountTracking: CGFloat = -0.8
    /// Numbers, times and record numbers. Inter with tabular digits, so amounts line up in a
    /// column without a typewriter face (the 2026-10-30 modern pass retired Geist Mono here).
    static func monoFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let size = onRamp(size)
        return Font.custom("Inter-Regular", size: size, relativeTo: textStyle(for: size))
            .weight(allowed(weight)).monospacedDigit()
    }
    /// Customer-facing presentation (rule 13): the size asked for, on the older, larger ramp, so the
    /// 17pt floor holds while staff screens use the compact v2 ramp. Still scales with Dynamic Type.
    static func customerFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let size = customerRamp(size)
        return Font.custom("Inter-Regular", size: size, relativeTo: textStyle(for: size)).weight(allowed(weight))
    }
    static func customerMonoFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        customerFont(size, weight: weight).monospacedDigit()
    }
    static let minimumSize: CGFloat = 12
    /// design.thorbis.com MF-02: four money sizes, nothing smaller. Hero is what the screen is
    /// about (balance due, the amount being collected, an estimate's total); total sits in cards
    /// and Total / Paid rows; row is a list row's amount, the size of the row's own title; line is a
    /// line item. Hero is 34 on a phone and 40 on iPad; all scale with Dynamic Type.
    enum MoneySize {
        case hero, total, row, line
    }
    static func moneyFont(_ size: MoneySize, regular: Bool = false, wide: Bool = false) -> Font {
        let weight: Font.Weight = regular || size == .line ? .regular : .medium
        switch size {
        case .hero:
            return Font.custom("Inter-Regular", size: wide ? 40 : 34, relativeTo: .largeTitle).weight(weight).monospacedDigit()
        case .total: return monoFont(24, weight: weight)
        case .row: return monoFont(15, weight: weight)
        case .line: return monoFont(15, weight: weight)
        }
    }
    /// The site's seven sizes (MA-09): 12, 13, 15, 17, 20, 24, 30. Captions and chips 12 to 13,
    /// supporting lines 13, rows and body 15, sheet titles and commits 17, sub-heads 20, records and
    /// totals 24, every place title 30. Requested sizes snap to a step, so call sites follow together.
    ///
    /// requested: <13 → 12 · 13-14 → 13 · 15-16 → 15 · 17-19 → 17 · 20-23 → 20 · 24-28 → 24 · 29+ → 30.
    static func onRamp(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<13: minimumSize
        case 13..<15: 13
        case 15..<17: 15
        case 17..<20: 17
        case 20..<24: 20
        case 24..<29: 24
        default: 30
        }
    }
    /// The pre-v2 ramp 12/13/15/17/20/24/30/34, kept for customer-facing presentation only.
    static func customerRamp(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<13: minimumSize
        case 13..<14: 13
        case 14..<16: 15
        case 16..<17: 16
        case 17..<18.5: 17
        case 18.5..<22: 20
        case 22..<27: 24
        case 27..<32: 30
        default: 34
        }
    }
    /// 400 and 500 only (MA-09): anything heavier is Medium, anything lighter Regular.
    static func allowed(_ weight: Font.Weight) -> Font.Weight {
        let heavier: [Font.Weight] = [.medium, .semibold, .bold, .heavy, .black]
        return heavier.contains(weight) ? .medium : .regular
    }
    static func textStyle(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case 26...: .largeTitle
        case 24..<26: .title
        case 20..<24: .title2
        case 17..<20: .headline
        case 15..<17: .subheadline
        case 13..<15: .footnote
        case 12..<13: .caption
        default: .caption2
        }
    }
    /// The screen gutter (MA-10).
    static let gutter: CGFloat = 20
    /// MA-10's two radii: 12 for controls and fields, 14 for cards and sheets. Chips are capsules and
    /// icon-only buttons are circles; nothing else is drawn.
    static let controlRadius: CGFloat = 12
    static let cardRadius: CGFloat = 14
    /// MA-10: chips start at 28 tall and grow with accessible text.
    static let chipHeight: CGFloat = 28
    /// MA-08: the commit starts at 50 tall and grows with accessible text.
    static let commitHeight: CGFloat = 50
    // design.thorbis.com's palette. Dark is the first drawing: canvas #0a0a0a, panel #171717, cream
    // type #f7f4ee and a grey marker. Light is the warm cream sheet, a retune of lightness rather
    // than an invert. `card`/`well` is the panel rows sit on; `surface` is a sheet's panel; `fill`
    // is a chip or a circle, a step off the panel; `field` is the sunk well under a text field, a
    // step darker than the panel. Text holds 4.5:1 and marks 3:1 on every ground in both themes and
    // in Increase Contrast (`scripts/tests/contrast.py`).
    static let card = adaptive(light: 0xFDFCFA, dark: 0x171717)
    /// The panel grouped rows sit on. Same as `card`, named for what it is.
    static let well = card
    /// Supporting words that still matter: a note, an unchosen segment.
    static let subtle = adaptive(light: 0x534D46, dark: 0xB7B7B7, highLight: 0x201B14, highDark: 0xF7F4EE)
    /// A notice or a status sits on the same quiet step as any other chip: the hue lives on its mark,
    /// never on the ground (MA-10, MA-15). The names say what the block is for.
    static let successSurface = fill
    static let destructiveSurface = fill
    /// The canvas every screen is drawn on.
    static let background = adaptive(light: 0xF7F4EE, dark: 0x0A0A0A)
    /// A sheet's or an overlay's panel.
    static let surface = adaptive(light: 0xFDFCFA, dark: 0x171717)
    /// Top bars sit on the canvas.
    static let chrome = adaptive(light: 0xF7F4EE, dark: 0x0A0A0A)
    /// The drawer and the iPad sidebar, and the chosen place in it.
    static let sidebar = adaptive(light: 0xF7F4EE, dark: 0x0A0A0A)
    static let sidebarAccent = adaptive(light: 0xEDE9E2, dark: 0x262626)
    /// The phone drawer's floating panel, a step off the canvas the place behind it is drawn on.
    static let drawerPanel = adaptive(light: 0xFDFCFA, dark: 0x171717)
    /// Type: ink on cream in light, cream on near-black in dark.
    static let foreground = adaptive(light: 0x201B14, dark: 0xF7F4EE, highLight: 0x000000, highDark: 0xFFFFFF)
    /// The marker: times, counts, labels, a row's second line.
    static let muted = adaptive(light: 0x66615A, dark: 0x9A9A9A, highLight: 0x201B14, highDark: 0xF7F4EE)
    /// A chip's or a circle's ground.
    static let fill = adaptive(light: 0xEDE9E2, dark: 0x262626)
    /// Sink: the field well (`fieldWell()`), one step darker than the panel, with a 1px rim.
    static let field = adaptive(light: 0xF0ECE5, dark: 0x0F0F0F)
    /// The 1px rim. It belongs to a field, a commit, a chip or a photo; it never separates two rows.
    static let border = Color(uiColor: UIColor { traits in
        let high = traits.accessibilityContrast == .high
        return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
            .withAlphaComponent(high ? 0.6 : 0.10)
    })
    /// A line that means something: a signature line, a grid, a drawn edge. Never between rows.
    static let hairline = border
    /// The commit (MA-08) is ink, the type colour, with inverse type. One on a screen at most.
    static let ink = foreground
    static let onInk = adaptive(light: 0xFDFCFA, dark: 0x0A0A0A, highLight: 0xFFFFFF, highDark: 0x000000)
    /// The one accent, retuned per theme as the site paints it (oklch 52% / 61%, 0.17, 264.4):
    /// focus, a switch, a selection mark, the one live thing. Never a commit and never a wash.
    static let brand = adaptive(light: 0x3561C9, dark: 0x4E7DE8)
    /// The accent under white type (an unread count): the anchor #3A6AE0 in both themes, 4.8:1.
    static let brandFill = adaptive(light: 0x3A6AE0, dark: 0x3A6AE0)
    /// The accent as a word: a link.
    static let brandText = adaptive(light: 0x1F4AC0, dark: 0x78A2FC, highLight: 0x1A44B7, highDark: 0xBDD8FF)
    /// The ground of whatever is chosen (a row, a chip, a filter): a neutral step, because a
    /// selection is a fill or a mark on this product and never a blue wash.
    static let chosen = adaptive(light: 0xE4DFD6, dark: 0x2E2E2E)
    /// Older name for the chosen ground.
    static let brandSurface = chosen
    /// Success as a word; `statusDone` is the mark.
    static let success = adaptive(light: 0x007020, dark: 0x3FC167, highLight: 0x005E00, highDark: 0x94E4A3)
    /// Warning as a word; `statusPaused` is the mark.
    static let warning = adaptive(light: 0x8F5200, dark: 0xFFB800, highLight: 0x7E3E00, highDark: 0xFFD27A)
    static let warningSurface = fill
    /// Error as a word; `statusAttention` is the mark.
    static let destructive = adaptive(light: 0xBC2530, dark: 0xFF6B6D, highLight: 0xA10015, highDark: 0xFFB1AC)
    /// Red as a fill under white type or a white glyph (a badge, a destructive commit): 4.5:1 or better.
    static let destructiveFill = adaptive(light: 0xC82A36, dark: 0xB3262D)
    /// Green as a fill under white type (a photo's After pill): 4.5:1 or better. One tone in both
    /// themes, because the pill sits on the picture, not the page.
    static let successFill = adaptive(light: 0x157D3C, dark: 0x157D3C)
    /// Segments: a quiet track with the chosen one raised on it under a soft shadow.
    static let selectedSegment = adaptive(light: 0xFDFCFA, dark: 0x363636)
    static let segmentTrack = adaptive(light: 0xE9E4DC, dark: 0x1F1F1F)
    static let segmentShadow = Color.black.opacity(0.12)
    /// Suggestions and drafts wear the page's own quiet tones. The word says who wrote it; the site
    /// has one accent and no second hue for AI.
    static let ai = subtle
    static let aiSurface = fill
    static let aiBorder = border

    // Status hues. "Status is not a rainbow" and "accent is not info" (design.thorbis.com): work
    // that is simply on its way is the marker grey, work happening now is ink, and a hue is kept for
    // the three things worth a colour: finished well (green), stopped or part done (amber), late or
    // failed (red). The web app's lists follow the same table (contracts/design/record-page.md).
    // `status*` colours a mark (non-text, 3:1); `status*Text` is the word's twin (4.5:1 on canvas,
    // panel and its own surface); `status*Surface` is the quiet chip under it. A status is a word
    // first (`StatusLabel`); the mark sits beside it, never alone.
    static let statusUnscheduled = adaptive(light: 0x7C8186, dark: 0x82878C)
    /// Scheduled, sent, unpaid: nothing is wrong and nobody is on it yet.
    static let statusScheduled = statusUnscheduled
    static let statusScheduledText = muted
    static let statusScheduledSurface = fill
    /// Dispatched or on the way: the quarter ring says how far, the grey says all is well.
    static let statusDispatched = statusUnscheduled
    static let statusDispatchedText = muted
    static let statusDispatchedSurface = fill
    /// Someone is on it right now: ink, the strongest thing on the page after the title.
    static let statusLive = foreground
    static let statusLiveText = foreground
    static let statusLiveSurface = fill
    /// Stopped, or waiting on a fix.
    static let statusPaused = adaptive(light: 0xB57300, dark: 0xFFB800)
    static let statusPausedText = warning
    static let statusPausedSurface = warningSurface
    static let statusDone = adaptive(light: 0x0B9441, dark: 0x16A34A)
    static let statusDoneText = success
    static let statusDoneSurface = successSurface
    static let statusAttention = adaptive(light: 0xE5484D, dark: 0xE5484D)
    static let statusAttentionText = destructive
    static let statusAttentionSurface = destructiveSurface
    /// Paid reads as success too; the word ("Paid", "Invoiced") tells it from Done.
    static let statusInvoiced = statusDone
    static let statusInvoicedText = success
    static let statusInvoicedSurface = successSurface

    /// Place marks (design.thorbis.com Color): olive, forest, pumpkin, burnt, and the accent mixed
    /// down. Quiet colour on chrome: the mark is outlined at rest and filled when it is the place;
    /// the word beside it stays cream or body. Dark lifts lightness so each mark holds 3:1.
    static let markOlive = adaptive(light: 0x5C6140, dark: 0x979C79)
    static let markForest = adaptive(light: 0x2F4A32, dark: 0x7E9B80)
    static let markPumpkin = adaptive(light: 0xC45C19, dark: 0xDF8353)
    static let markBurnt = adaptive(light: 0xA33B24, dark: 0xCA6F5A)
    static let markAccent = adaptive(light: 0x5773AF, dark: 0x829ED7)
    /// Older names, folded onto the five: blue is the accent mixed down, teal is forest, red is burnt.
    static let markBlue = adaptive(light: 0x5773AF, dark: 0x829ED7)
    static let markTeal = adaptive(light: 0x2F4A32, dark: 0x7E9B80)
    static let markRed = adaptive(light: 0xA33B24, dark: 0xCA6F5A)
    static let markGrey = adaptive(light: 0x7C8186, dark: 0x82878C)

    private static func adaptive(light: UInt32, dark: UInt32,
                                 highLight: UInt32? = nil, highDark: UInt32? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let high = traits.accessibilityContrast == .high
            let value = isDark ? (high ? highDark ?? dark : dark) : (high ? highLight ?? light : light)
            return UIColor(red: CGFloat((value >> 16) & 0xFF) / 255,
                           green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// MA-10: a chip is a word on the neutral well. A status hue colours the glyph only, never the
/// word or the pill, so state reads the same in light, dark and for colour-blind people.
struct Chip: View {
    let text: String
    var icon: String? = nil
    var tint: Color = Theme.muted
    /// Kept so call sites read the same; chips always sit on `Theme.fill`.
    var bg: Color = Theme.fill
    var body: some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(tint) }
            Text(text).font(Theme.font(12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(tint == Theme.muted ? Theme.muted : Theme.foreground)
        }
        .padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: Theme.chipHeight)
        .background(Theme.fill, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
    }
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 24
    var fill: Color = Theme.fill
    var body: some View {
        Text(initials(name)).font(Theme.font(size * 0.38, weight: .medium))
            .foregroundStyle(Theme.subtle)
            .frame(width: size, height: size)
            .background(fill, in: Circle())
            .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

func initials(_ name: String) -> String {
    let parts = name.split(separator: " ").prefix(2)
    let s = parts.compactMap { $0.first }.map(String.init).joined()
    return s.isEmpty ? "?" : s.uppercased()
}

/// A grouped section's header: the one section label (`PaperSectionLabel`), kept under this
/// name for the list rooms that pass their own horizontal inset.
struct SectionHeader<Trailing: View>: View {
    let title: String
    var count: Int? = nil
    var horizontalPadding: CGFloat = 4
    @ViewBuilder var trailing: Trailing

    var body: some View {
        PaperSectionLabel(title: title, count: count, inset: horizontalPadding) { trailing }
            .accessibilityElement(children: .contain)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil, horizontalPadding: CGFloat = 4) {
        self.init(title: title, count: count, horizontalPadding: horizontalPadding) { EmptyView() }
    }
}

/// Lift (design.thorbis.com Depth): what every commit stands on, whatever its size. Ink with inverse
/// type, radius 12, a 1px rim and a short bevel: 1px of light from above and a 1px drop. Pressed, the
/// drop goes and it settles 1px onto the page. Off, the ink fades and keeps its shape.
private struct CommitGround: ViewModifier {
    let on: Bool
    var fill: Color = Theme.ink
    var type: Color = Theme.onInk
    @Environment(\.thorbisPressed) private var pressed

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
        content
            .foregroundStyle(type.opacity(on ? 1 : 0.8))
            .tint(type)
            .background(fill.opacity(on ? 1 : 0.4), in: shape)
            .overlay(shape.inset(by: 0.5).stroke(LinearGradient(colors: [Color.white.opacity(pressed || !on ? 0 : 0.22), .clear],
                                                                startPoint: .top, endPoint: .center), lineWidth: 1))
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(pressed || !on ? 0 : 0.28), radius: 0, x: 0, y: 1)
            .offset(y: pressed ? 1 : 0)
            .contentShape(shape)
    }
}

extension View {
    /// The commit's own ground for a label that sets its own size (a sheet bar's Done, a customer's
    /// Approve). Screens use `.inkCommit()` or `PaperButtonLabel`; this is what those stand on.
    func commitGround(enabled: Bool = true, fill: Color = Theme.ink, type: Color = Theme.onInk) -> some View {
        modifier(CommitGround(on: enabled, fill: fill, type: type))
    }
}

/// MA-08: the commit's size and words on `CommitGround`: 50 tall, 17/500, the width of its bar.
/// A disabled commit should carry a reason (`PaperActionBar`).
private struct InkCommit: ViewModifier {
    let enabled: Bool?
    let height: CGFloat
    var fill: Color = Theme.ink
    var type: Color = Theme.onInk
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .font(Theme.font(17, weight: .medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: height)
            .commitGround(enabled: enabled ?? isEnabled, fill: fill, type: type)
    }
}

// MARK: - Sheet surfaces

private struct ThorbisSheetCanvasKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True inside a sheet that rises partway (a picker, filters, a short task): its ground is the
    /// panel, and groups of rows sink one step below it. A sheet as tall as the screen is a page, so
    /// this stays false there (`paperPageGround`): the canvas with panels on it, like every page.
    var thorbisSheetCanvas: Bool {
        get { self[ThorbisSheetCanvasKey.self] }
        set { self[ThorbisSheetCanvasKey.self] = newValue }
    }
}

/// The ground a screen is drawn on: the canvas on a page, the panel in a sheet that rises partway.
struct ThorbisCanvasStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        (environment.thorbisSheetCanvas ? Theme.surface : Theme.background).resolve(in: environment)
    }
}

/// The ground a group of rows sits on: the panel (`Theme.well`) on a page; in a sheet that rises
/// partway, where the ground already is the panel, the sink (`Theme.field`).
struct ThorbisPanelStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        (environment.thorbisSheetCanvas ? Theme.field : Theme.well).resolve(in: environment)
    }
}

extension Theme {
    /// A screen's ground: `background` on a page, `surface` in a sheet that rises partway. Use for a
    /// screen's own background and for bars pinned to it, so nothing shows as a band of another tone.
    static let canvas = ThorbisCanvasStyle()
    /// A panel of rows on that ground: `card` on a page, the sink in a sheet that rises partway, so a
    /// panel never matches what it sits on.
    static let panel = ThorbisPanelStyle()
}

/// A group's rounded ground: the panel on a page, no rim; in a sheet that rises partway the sink with
/// its 1px rim.
private struct PanelBackground: ViewModifier {
    let radius: CGFloat
    @Environment(\.thorbisSheetCanvas) private var inSheet
    func body(content: Content) -> some View {
        content
            .background(ThorbisPanelStyle(), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if inSheet {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
                }
            }
    }
}

extension View {
    /// The rounded ground under a group of rows (`Well`, a card): see `PanelBackground`.
    func panelBackground(cornerRadius: CGFloat = Theme.cardRadius) -> some View {
        modifier(PanelBackground(radius: cornerRadius))
    }

    /// A sheet that rises partway (a picker, filters, a short task): the panel behind it (no Liquid
    /// Glass), and groups that sink into it. Put it outside the sheet's NavigationStack.
    func thorbisSheetSurface() -> some View { sheetGround(partway: true) }

    /// A sheet as tall as the screen (Settings, New estimate, Edit invoice, Collect payment) is a page:
    /// the page's canvas with panels on it, so it reads the same as the screen that opened it.
    func paperPageGround() -> some View { sheetGround(partway: false) }

    /// Either ground. It is painted behind the content as well as set on the presentation, so the
    /// inner of two nested grounds is the one that shows.
    func sheetGround(partway: Bool) -> some View {
        environment(\.thorbisSheetCanvas, partway)
            .background { SheetGround(color: partway ? Theme.surface : Theme.background) }
            .presentationBackground(partway ? Theme.surface : Theme.background)
    }
}

/// A sheet's ground, drawn far past the content's own edges; the sheet's shape clips it.
private struct SheetGround: View {
    let color: Color
    var body: some View {
        color.padding(-1200).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct ThorbisPressedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True while the enclosing `PressStyle` button is held, so a lifted commit can sink.
    var thorbisPressed: Bool {
        get { self[ThorbisPressedKey.self] }
        set { self[ThorbisPressedKey.self] = newValue }
    }
}

struct PrimaryButton: View {
    let title: String
    var icon: String? = nil
    var busy = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if busy { ProgressView() } else if let icon { Image(systemName: icon) }
                Text(title)
            }
            // MA-08: follows `.disabled(...)`, from the call site or busy, so disabled looks disabled.
            .inkCommit()
        }
        .buttonStyle(PressStyle())
        .disabled(busy)
    }
}

extension View {
    /// MA-08, the screen's one commit: ink with inverse 17/500 type, radius 12, 50 tall
    /// (`PaperControl.Size.commit`). `height` takes only the ramp's other values: 48 on a card, 60 in
    /// Field mode. Disabled fades the ink and says why beside it.
    /// With `enabled` left nil the commit follows the button's own `.disabled(...)`.
    func inkCommit(enabled: Bool? = nil, height: CGFloat = Theme.commitHeight) -> some View {
        modifier(InkCommit(enabled: enabled, height: height))
    }

    /// The same lifted commit in the danger tone (Cancel job, Void invoice): white type on red.
    func dangerCommit(enabled: Bool? = nil, height: CGFloat = Theme.commitHeight) -> some View {
        modifier(InkCommit(enabled: enabled, height: height, fill: Theme.destructiveFill, type: .white))
    }

    /// MF-02..MF-06: an amount in one of the four money sizes. Ink unless the call site tints it
    /// (red only when overdue), tabular, never truncated (scales to 70% on one line), and the
    /// digits roll when the amount changes.
    func moneyStyle(_ size: Theme.MoneySize, regular: Bool = false) -> some View {
        modifier(MoneyStyle(size: size, regular: regular))
    }
}

private struct MoneyStyle: ViewModifier {
    let size: Theme.MoneySize
    let regular: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            .font(Theme.moneyFont(size, regular: regular, wide: sizeClass == .regular))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .contentTransition(.numericText())
    }
}

/// MA-07: every button answers the finger at once. It dips to 0.97 and 85% opacity while
/// pressed and comes back in 120 ms ease-out; with Reduce Motion only the opacity changes. It also
/// tells its label it is pressed (`thorbisPressed`) so a lifted commit sinks.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.thorbisPressed, configuration.isPressed)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// MA-07: a list row shows the well fill while pressed, edge to edge of its content.
struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.fill : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

extension Date {
    /// One way to say when a visit is, used on every list and header (Paper 20): "Today, 4:00 PM",
    /// "Tomorrow, 9:00 AM", otherwise "Thu, Oct 30, 9:00 AM".
    func visitLabel(now: Date = .now, calendar: Calendar = .company) -> String {
        let time = tradeTime
        if calendar.isDate(self, inSameDayAs: now) { return "Today, \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(self, inSameDayAs: tomorrow) {
            return "Tomorrow, \(time)"
        }
        return weekdayStampLabel
    }
}

/// MA-03: with Reduce Motion on, every animation becomes a short 150ms ease-out
/// with no spring or travel; otherwise the given animation runs as written.
extension Theme {
    /// Phase 4: the small spring a chosen pill, segment or chip settles with; a short fade under
    /// Reduce Motion.
    /// v2 (design.thorbis.com Motion): 120ms ease-out, no spring or bounce on routine work. The name
    /// is kept so call sites follow; Reduce Motion gets the same short fade.
    static func selectionSpring(reduceMotion: Bool) -> Animation {
        .easeOut(duration: 0.12)
    }
    /// Menus, chips and segments: 120ms ease-out.
    static let quick: Animation = .easeOut(duration: 0.12)
}

@MainActor func withMotion<Result>(_ animation: Animation = .default, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.15) : animation, body)
}
