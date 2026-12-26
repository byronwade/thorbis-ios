import SwiftUI

/// Asks for a newer Thorbis when the office has moved past this build (design.thorbis.com MA-23).
/// The API names the oldest build it still works with in a response header; no header means
/// nothing happens. It only ever asks: the app keeps opening, and work keeps being saved.
@MainActor
final class AppUpdateGate: ObservableObject {
    nonisolated static let header = "X-Thorbis-Minimum-Ios-Build"
    /// The TestFlight app itself: the one address this opens, written here and never read from a server.
    nonisolated static let testFlight = URL(string: "itms-beta://")!
    nonisolated static let byHand = "Open TestFlight and update Thorbis."
    static let minimumKey = "thorbis.update.minimumBuild"
    static let askedKey = "thorbis.update.askedAt"

    /// This build is older than the office works with.
    @Published private(set) var isNeeded: Bool
    /// The sheet is up.
    @Published var asking = false

    private let defaults: UserDefaults
    private let build: Int?
    /// The app has just opened or come back from the background, the only two moments to ask.
    /// Control Center, a call banner or Face ID only makes it inactive for a moment.
    private var arrived = true

    init(defaults: UserDefaults = .standard, build: String = WhatsNew.currentBuild, debug: Bool = AppUpdateGate.isDebugBuild) {
        let own = Self.comparable(build, debug: debug)
        self.defaults = defaults
        self.build = own
        isNeeded = Self.needsUpdate(build: own, minimum: defaults.integer(forKey: Self.minimumKey))
    }

    /// One response's header. The highest number heard is kept, so the phone still knows with no signal.
    func heard(_ value: String) {
        guard let minimum = Self.number(value), minimum > defaults.integer(forKey: Self.minimumKey) else { return }
        defaults.set(minimum, forKey: Self.minimumKey)
        let needed = Self.needsUpdate(build: build, minimum: minimum)
        if isNeeded != needed { isNeeded = needed }
    }

    func wentToBackground() { arrived = true }

    /// Opens the sheet at most once a day, once per arrival, and only on a quiet screen. However it
    /// is closed, it was asked today.
    func askIfNeeded(on screen: AppUpdateScreen, now: Date = Date(), calendar: Calendar = .current) { // phone time
        guard arrived else { return }
        arrived = false
        guard isNeeded, !asking, screen.isQuiet else { return }
        if let last = defaults.object(forKey: Self.askedKey) as? Date, calendar.isDate(last, inSameDayAs: now) { return }
        defaults.set(now, forKey: Self.askedKey)
        asking = true
    }

    /// False when TestFlight did not open, so the screen can say what to do by hand.
    static func openTestFlight() async -> Bool { await UIApplication.shared.open(testFlight) }

    nonisolated static func needsUpdate(build: Int?, minimum: Int) -> Bool {
        guard let build else { return false }
        return build < minimum
    }

    /// The build number to compare, or nil when it says nothing about the build's age: it is not a
    /// whole number, or it is the "1" every debug build made on a Mac has.
    nonisolated static func comparable(_ build: String, debug: Bool) -> Int? {
        guard let value = number(build), !(debug && value == 1) else { return nil }
        return value
    }

    /// A whole number above zero, or nil for anything else.
    nonisolated static func number(_ text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(digits), value > 0 else { return nil }
        return value
    }

    nonisolated static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}

/// What is in front of the person when the app opens or comes back. The sheet waits for the next
/// time unless all of it is quiet.
struct AppUpdateScreen: Equatable {
    var signedIn = true
    /// The phone is with the customer.
    var customerMode = false
    /// Any sheet or cover. Collecting a payment, signing and What's new are each one.
    var sheetUp = false
    var typing = false
    /// A link or notification opened the app: the person came for something else (MA-19).
    var openedForRecord = false

    var isQuiet: Bool { signedIn && !customerMode && !sheetUp && !typing && !openedForRecord }
}

/// Asks from the signed-in app, a moment after it opens or comes back from the background. Never in the
/// middle of work: a number heard while the person is busy waits for the next time.
struct AppUpdatePrompt: ViewModifier {
    @EnvironmentObject private var appUpdate: AppUpdateGate
    @EnvironmentObject private var whatsNew: WhatsNew
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var estimateHandoff: JobEstimateHandoffPresenter
    @EnvironmentObject private var legacyHandoff: LegacyCustomerPresenter
    @Environment(\.scenePhase) private var scenePhase
    /// True until the app first goes to the background.
    @State private var launching = true

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                guard phase == .background else { return }
                // Coming back is judged on its own. What's new still waits for the next launch.
                if store.openedForRecord { whatsNew.skipThisLaunch = true }
                store.openedForRecord = false
                launching = false
                appUpdate.wentToBackground()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                // After What's new, which goes first (RootView waits 600 ms).
                try? await Task.sleep(for: .milliseconds(1000))
                guard !Task.isCancelled else { return }
                appUpdate.askIfNeeded(on: screen)
            }
            .sheet(isPresented: $appUpdate.asking) { SheetSurface { AppUpdateSheet { appUpdate.asking = false } } }
            .onDisappear { appUpdate.asking = false }
    }

    private var screen: AppUpdateScreen {
        AppUpdateScreen(
            signedIn: session.phase == .ready,
            customerMode: estimateHandoff.idleRevision == nil || estimateHandoff.active != nil || legacyHandoff.active != nil,
            sheetUp: whatsNew.showing != nil || Self.somethingIsPresented,
            typing: ThorbisKeyboard.visible,
            openedForRecord: store.openedForRecord || (launching && whatsNew.skipThisLaunch)
        )
    }

    /// Whether the front window presents anything. No front window counts as yes.
    private static var somethingIsPresented: Bool {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard let root = scene?.keyWindow?.rootViewController else { return true }
        return root.presentedViewController != nil
    }
}

/// MA-23: what is wrong, what is safe, then the way to fix it. "Not now" and a swipe down both
/// close it until tomorrow.
struct AppUpdateSheet: View {
    let onClose: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var detent: PresentationDetent = .medium
    @State private var couldNotOpen = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Update Thorbis")
                    .font(Theme.font(34, weight: .bold)).tracking(-0.85).foregroundStyle(Theme.foreground)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    Text("This version is too old to work with the office.")
                    Text("Work saved on this phone stays here and sends after you update.")
                }
                .font(Theme.font(16)).foregroundStyle(Theme.muted)
                if couldNotOpen {
                    Text(AppUpdateGate.byHand)
                        .font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.foreground)
                        .accessibilityIdentifier("app-update-by-hand")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 28).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                PrimaryButton(title: "Open TestFlight") {
                    Task {
                        if await AppUpdateGate.openTestFlight() { onClose() } else { couldNotOpen = true }
                    }
                }
                .accessibilityIdentifier("app-update-open")
                Button(action: onClose) {
                    Text("Not now").paperButton(.commit, tone: .quiet, fills: true)
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("app-update-later")
            }
            .paperActionBarGround(Theme.canvas)
        }
        .background(Theme.canvas)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Theme.cardRadius)
        .thorbisSheetSurface()
        .onAppear { if typeSize.isAccessibilitySize { detent = .large } }
    }
}

/// Settings: one quiet row over the version, only while an update is needed.
struct AppUpdateRow: View {
    @EnvironmentObject private var appUpdate: AppUpdateGate
    @State private var couldNotOpen = false

    var body: some View {
        if appUpdate.isNeeded {
            AccountGroup(title: nil) {
                Button {
                    Task { couldNotOpen = await !AppUpdateGate.openTestFlight() }
                } label: {
                    AccountRow(symbol: "arrow.down.circle", title: "Update Thorbis",
                               subtitle: couldNotOpen ? AppUpdateGate.byHand : "This version is too old to work with the office.",
                               end: .arrowOut)
                }
                .buttonStyle(RowPressStyle())
                .accessibilityHint("Opens TestFlight")
                .accessibilityIdentifier("settings-update")
            }
            .padding(.top, 22)
        }
    }
}
