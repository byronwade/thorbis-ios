#if DEBUG
import Darwin
import Foundation
import UIKit

/// BYR-1841, DEBUG only: measures each opening of Customer view on its Estimates page. At three
/// points of each opening it writes one NSLog line: CPU time of the main thread, of the process and
/// of every other thread since the previous line, how many times six view bodies have run, and the
/// footer height writes. On only under the Estimates UI tests' launch flag; otherwise every call
/// returns at once. It logs numbers, thread names and fixed labels only, never anything about a
/// person, a company, a job or an estimate.
/// Nothing here ships in Release: the whole file and every call site sit inside `#if DEBUG`.
///
/// Version 3 (one CI run, an experiment, not a fix) appends: the gaps between handoff body runs
/// from b to c, how often documents builds the pushed entry, KVO counts of the pushed page's and the
/// navigation bar's layer bounds (attached from mark(.b), not from any view), and, for the first 20 handoff and unlock body runs of each opening, the input names SwiftUI's
/// `_printChanges` reports. Only Swift property names and fixed labels reach the line.
enum FirstOpenProbe {
    /// The bodies counted. `count` is one integer increment per body run.
    enum Counted: Int, CaseIterable {
        case handoff, documents, owner, container, unlock, jobDetail
        var label: String {
            switch self {
            case .handoff: "handoff"
            case .documents: "documents"
            case .owner: "owner"
            case .container: "container"
            case .unlock: "unlock"
            case .jobDetail: "jobdetail"
            }
        }
    }

    /// a: just before `approving = true` (door opening or the Review estimates button);
    /// b: the Estimates page's onAppear; c: the first turn of its keyed task.
    enum Point: String {
        case a = "a", aButton = "a-button", b = "b", c = "c"
    }

    /// What the layout hook saw (version 3). page: KVO notices of the bounds setter of the pushed
    /// page's layer (the top view controller's view); bar: the same for the navigation bar's layer.
    enum LayoutEvent: Int, CaseIterable {
        case page, bar
        var label: String {
            switch self {
            case .page: "page"
            case .bar: "bar"
            }
        }
    }

    static let enabled = PaperPreview.isJobEstimateHandoff
    /// Body runs per body per opening whose changed inputs are recorded.
    static let changeCap = 20

    nonisolated(unsafe) private static var counts = [Int](repeating: 0, count: Counted.allCases.count)
    nonisolated(unsafe) private static var footerWrites = 0
    /// Count of footer writes when this opening's a line ran; footer_first holds the 8 after it.
    nonisolated(unsafe) private static var footerOpenStart = 0
    nonisolated(unsafe) private static var footerFirst = [Double](repeating: 0, count: 8)
    nonisolated(unsafe) private static var opens = 0
    nonisolated(unsafe) private static var marks = 0
    nonisolated(unsafe) private static var mainPort: UInt32 = 0
    nonisolated(unsafe) private static var anchorMs = -1
    /// Every live thread at the previous line, by Mach port, for the per-thread deltas.
    nonisolated(unsafe) private static var previous: [UInt32: ThreadTime] = [:]
    nonisolated(unsafe) private static var previousUpMs = -1
    nonisolated(unsafe) private static var previousMainMs = -1
    nonisolated(unsafe) private static var previousProcMs = -1
    // Version 3.
    nonisolated(unsafe) private static var window = HoldWindow()
    nonisolated(unsafe) private static var pushedBuilds = 0
    nonisolated(unsafe) private static var layouts = [Int](repeating: 0, count: LayoutEvent.allCases.count)
    nonisolated(unsafe) private static var hookPage = 0
    nonisolated(unsafe) private static var hookBar = 0
    nonisolated(unsafe) private static var hookController = "-"
    nonisolated(unsafe) private static var hookDepth = 0
    /// The page's bounds size read at b (when hooked) and at c, "-" when there is no page.
    nonisolated(unsafe) private static var sizeAtB = "-"
    nonisolated(unsafe) private static var sizeAtC = "-"
    /// This opening's recorded change runs, [handoff, unlock], at the latest b.
    nonisolated(unsafe) private static var changeRunsAtB = [0, 0]
    /// This opening's recorded runs, [handoff, unlock], and one token per run.
    nonisolated(unsafe) private static var changeRuns = [0, 0]
    nonisolated(unsafe) private static var changeTokens: [[String]] = [[], []]

    static func count(_ body: Counted) {
        guard enabled else { return }
        record(body)
    }

    /// Handoff and unlock: the count, plus, for the first `changeCap` runs of an opening, what
    /// `changes` (the body's `Self._printChanges()`) writes to standard output, read back here.
    static func count(_ body: Counted, changes: () -> Void) {
        guard enabled else { return }
        record(body)
        guard opens > 0, let slot = changeSlot(body), changeRuns[slot] < changeCap else { return }
        changeRuns[slot] += 1
        changeTokens[slot].append(changeToken(captureStandardOutput(changes)))
    }

    /// Documents' destination builder for the Estimates page ran (it is called inside documents' body).
    static func pushed() {
        guard enabled else { return }
        pushedBuilds &+= 1
        if window.open { window.pushed &+= 1 }
    }

    static func layout(_ event: LayoutEvent) {
        guard enabled else { return }
        layouts[event.rawValue] &+= 1
        if window.open { window.layouts[event.rawValue] &+= 1 }
    }

    /// Which observations the layout hook attached at b, the top controller's type, the navigation
    /// stack's depth and the page's size then.
    static func hooked(page: Bool, bar: Bool, controller: String, depth: Int, size: String) {
        guard enabled else { return }
        hookPage = page ? 1 : 0
        hookBar = bar ? 1 : 0
        hookController = clean(controller.utf8.map { Int8(bitPattern: $0) }, limit: 48)
        hookDepth = depth
        sizeAtB = size
    }

    /// The page's size read at c, a check on the KVO count that does not depend on KVO.
    static func sampled(size: String) {
        guard enabled else { return }
        sizeAtC = size
    }

    private static func record(_ body: Counted) {
        if anchorMs < 0 { anchorMs = milliseconds(ProcessInfo.processInfo.systemUptime) }
        counts[body.rawValue] &+= 1
        guard window.open else { return }
        if body == .handoff { window.handoffRun(at: ProcessInfo.processInfo.systemUptime) }
        if body == .unlock { window.unlock &+= 1 }
        if body == .documents { window.documents &+= 1 }
    }

    static func changeSlot(_ body: Counted) -> Int? {
        switch body {
        case .handoff: 0
        case .unlock: 1
        default: nil
        }
    }

    static func footer(_ height: Double) {
        guard enabled else { return }
        let index = footerWrites - footerOpenStart
        if index >= 0, index < footerFirst.count { footerFirst[index] = height }
        footerWrites &+= 1
    }

    static func mark(_ point: Point) {
        guard enabled else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let uptimeMs = milliseconds(uptime)
        if point == .a || point == .aButton {
            opens += 1
            footerOpenStart = footerWrites
            changeRuns = [0, 0]
            changeTokens = [[], []]
            changeRunsAtB = [0, 0]
            window = HoldWindow()
            hookPage = 0
            hookBar = 0
            hookController = "-"
            hookDepth = 0
            sizeAtB = "-"
            sizeAtC = "-"
        }
        if point == .b {
            window.begin(at: uptime)
            changeRunsAtB = changeRuns
        }
        if point == .c { window.end(at: uptime) }
        if point == .b || point == .c { layoutHook(point) }
        marks += 1
        let onMain = pthread_main_np() != 0
        if onMain { mainPort = pthread_mach_thread_np(pthread_self()) }
        let threads = threadTimes()
        let processMs = processMilliseconds()
        NSLog("%@", line(point: point, onMain: onMain, uptimeMs: uptimeMs, threads: threads, processMs: processMs)
            + v3Fields(uptime: uptime))
        previous = Dictionary(threads.map { ($0.port, $0) }, uniquingKeysWith: { first, _ in first })
        previousUpMs = uptimeMs
        previousMainMs = threads.first(where: { $0.port == mainPort && mainPort != 0 })?.ms ?? -1
        previousProcMs = processMs
    }

    // MARK: Line

    struct ThreadTime {
        let port: UInt32
        let name: String
        let ms: Int
    }

    struct ThreadDelta {
        let thread: ThreadTime
        let ms: Int
    }

    static func line(point: Point, onMain: Bool, uptimeMs: Int, threads: [ThreadTime], processMs: Int) -> String {
        let mainMs = threads.first(where: { $0.port == mainPort && mainPort != 0 })?.ms ?? -1
        // Deltas since the previous line for every live thread but main. A port seen at the previous
        // line counts as the same thread only with the same name and no less CPU; otherwise it is new
        // (a port name can be reused after a thread exits) and its whole CPU time is its delta.
        var deltas: [ThreadDelta] = []
        var fresh = 0
        var matched = 0
        for thread in threads {
            let old = previous[thread.port]
            let same = old.map { $0.name == thread.name && $0.ms <= thread.ms } ?? false
            if same { matched += 1 }
            if thread.port == mainPort && mainPort != 0 { continue }
            if same, let old {
                deltas.append(ThreadDelta(thread: thread, ms: thread.ms - old.ms))
            } else {
                fresh += 1
                deltas.append(ThreadDelta(thread: thread, ms: thread.ms))
            }
        }
        let gone = previous.count - matched
        let ranked = deltas.sorted { $0.ms > $1.ms }
        let top = ranked.prefix(8)
        let topList = top.map { "\($0.thread.port)/\($0.thread.name)=\($0.ms):\($0.thread.ms)" }.joined(separator: ",")
        let restMs = ranked.dropFirst(8).reduce(0) { $0 + $1.ms }
        let restCount = max(0, ranked.count - 8)
        let first = previous.isEmpty ? 1 : 0
        let dUp = previousUpMs < 0 ? -1 : uptimeMs - previousUpMs
        let dMain = previousMainMs < 0 || mainMs < 0 ? -1 : mainMs - previousMainMs
        let dProc = previousProcMs < 0 || processMs < 0 ? -1 : processMs - previousProcMs
        let bodies = Counted.allCases.map { "\($0.label):\(counts[$0.rawValue])" }.joined(separator: ",")
        let openWrites = footerWrites - footerOpenStart
        let firstValues = footerFirst.prefix(max(0, min(openWrites, footerFirst.count))).map(tenths).joined(separator: ",")
        let sinceFirstBody = anchorMs < 0 ? -1 : uptimeMs - anchorMs
        return "[first-open-probe] v=3 point=\(point.rawValue) open=\(opens) mark=\(marks) onmain=\(onMain ? 1 : 0)"
            + " up_ms=\(uptimeMs) since_first_body_ms=\(sinceFirstBody) main_ms=\(mainMs) proc_ms=\(processMs)"
            + " threads=\(threads.count) threads_ms=\(threads.reduce(0) { $0 + $1.ms })"
            + " first_mark=\(first) d_up_ms=\(dUp) d_main_ms=\(dMain) d_proc_ms=\(dProc)"
            + " d_top=\(topList.isEmpty ? "-" : topList) d_rest_ms=\(restMs) d_rest_n=\(restCount)"
            + " d_new=\(fresh) d_gone=\(gone)"
            + " body=\(bodies) footer_writes=\(footerWrites) footer_open_writes=\(openWrites)"
            + " footer_first=\(firstValues.isEmpty ? "-" : firstValues)"
            + " ag_async=\(asyncLayouts)"
    }

    /// Version 3 fields, appended after ag_async. w_ and gap_ fields cover the latest b to the c after
    /// it (to this line while no c has come); the others are totals since launch or this opening.
    static func v3Fields(uptime: Double) -> String {
        let layoutTotals = LayoutEvent.allCases.map { "\($0.label):\(layouts[$0.rawValue])" }.joined(separator: ",")
        return window.fields(now: uptime)
            + " pushed=\(pushedBuilds) lay=\(layoutTotals) lay_hook=page:\(hookPage),bar:\(hookBar) lay_vc=\(hookController)"
            + " chg_n=handoff:\(changeRuns[0]),unlock:\(changeRuns[1])"
            + " chg_h=\(changeTokens[0].isEmpty ? "-" : changeTokens[0].joined(separator: ","))"
            + " chg_u=\(changeTokens[1].isEmpty ? "-" : changeTokens[1].joined(separator: ","))"
            + " lay_depth=\(hookDepth) lay_size=b:\(sizeAtB),c:\(sizeAtC)"
            + " chg_b=handoff:\(changeRunsAtB[0]),unlock:\(changeRunsAtB[1])"
    }

    /// From one b to the c after it: handoff run times, and counts that only grow while it is open.
    struct HoldWindow {
        var open = false
        var startUp = -1.0
        var endUp = -1.0
        var lastRun = -1.0
        var gaps = 0
        var maxGapMs = -1
        var sum50Ms = 0
        var over50 = 0
        var headMs = -1
        var tailMs = -1
        var handoff = 0
        var unlock = 0
        var pushed = 0
        var documents = 0
        var layouts = [Int](repeating: 0, count: LayoutEvent.allCases.count)

        mutating func begin(at up: Double) {
            self = HoldWindow()
            open = true
            startUp = up
        }

        /// A gap is the time from one handoff body run to the next, rounded to ms. Over 50 means
        /// more than 50 ms; such a gap counts whole in gap_sum50_ms.
        mutating func handoffRun(at up: Double) {
            guard open else { return }
            handoff &+= 1
            if lastRun >= 0 {
                let gap = FirstOpenProbe.milliseconds(up - lastRun)
                gaps += 1
                maxGapMs = max(maxGapMs, gap)
                if gap > 50 { sum50Ms += gap; over50 += 1 }
            } else {
                headMs = FirstOpenProbe.milliseconds(up - startUp)
            }
            lastRun = up
        }

        mutating func end(at up: Double) {
            guard open else { return }
            open = false
            endUp = up
            tailMs = lastRun >= 0 ? FirstOpenProbe.milliseconds(up - lastRun) : -1
        }

        func fields(now up: Double) -> String {
            let span = startUp < 0 ? -1 : FirstOpenProbe.milliseconds((open ? up : endUp) - startUp)
            let lay = LayoutEvent.allCases.map { "\($0.label):\(layouts[$0.rawValue])" }.joined(separator: ",")
            return " gap_n=\(gaps) gap_max_ms=\(maxGapMs) gap_sum50_ms=\(sum50Ms) gap_n50=\(over50)"
                + " gap_head_ms=\(headMs) gap_tail_ms=\(tailMs) w_open=\(open ? 1 : 0) w_ms=\(span)"
                + " w_handoff=\(handoff) w_unlock=\(unlock) w_pushed=\(pushed) w_lay=\(lay) w_docs=\(documents)"
        }
    }

    /// Runs `body` with file descriptor 1 pointed at a pipe and returns what it wrote, at most 4 KB.
    /// The write end does not block, so a full pipe drops output instead of stopping main. Standard
    /// output is flushed before and after, and restored before this returns. Anything another thread
    /// writes to standard output in that moment is read here too; changeToken keeps only names.
    static func captureStandardOutput(_ body: () -> Void) -> String {
        fflush(nil)
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { body(); return "" }
        _ = fcntl(ends[1], F_SETFL, O_NONBLOCK)
        _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
        let saved = dup(STDOUT_FILENO)
        guard saved >= 0, dup2(ends[1], STDOUT_FILENO) >= 0 else {
            if saved >= 0 { close(saved) }
            close(ends[0]); close(ends[1])
            body()
            return ""
        }
        close(ends[1])
        body()
        fflush(nil)
        dup2(saved, STDOUT_FILENO)
        close(saved)
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 1024)
        while bytes.count < 4096 {
            let n = read(ends[0], &buffer, buffer.count)
            if n <= 0 { break }
            bytes.append(contentsOf: buffer[0..<n])
        }
        close(ends[0])
        return String(decoding: bytes.prefix(4096), as: UTF8.self)
    }

    /// One run's token from `_printChanges` text such as "SomeView: @self, _detailsID changed.":
    /// the names joined by "+", "unchanged", "none" when nothing was written, "?" for text of another
    /// shape. The view's type name is dropped; a name with any character outside letters, digits,
    /// "_" and "@", or longer than 40, becomes "?".
    static func changeToken(_ text: String) -> String {
        guard let line = text.split(separator: "\n").first(where: { $0.hasSuffix("changed.") }) else {
            return text.isEmpty ? "none" : "?"
        }
        guard let colon = line.range(of: ": ") else { return "?" }
        let rest = line[colon.upperBound...]
        if rest == "unchanged." { return "unchanged" }
        guard rest.hasSuffix(" changed.") else { return "?" }
        let names = rest.dropLast(" changed.".count).split(separator: ",").map { name -> String in
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            let safe = !trimmed.isEmpty && trimmed.count <= 40
                && trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "@") }
            return safe ? trimmed : "?"
        }
        return names.isEmpty ? "?" : names.joined(separator: "+")
    }

    /// Read only, never set here: whether a test launched the app with AttributeGraph's async layout
    /// switch, so a later A/B run can be told apart in the same lines. Fixed values only.
    static let asyncLayouts: String = {
        guard let value = ProcessInfo.processInfo.environment["AG_ASYNC_LAYOUTS"] else { return "unset" }
        return value == "0" || value == "1" ? value : "other"
    }()

    static func milliseconds(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }

    static func tenths(_ value: Double) -> String {
        guard value.isFinite, abs(value) < 1_000_000 else { return "nan" }
        let scaled = Int((abs(value) * 10).rounded())
        return "\(value < 0 && scaled != 0 ? "-" : "")\(scaled / 10).\(scaled % 10)"
    }

    /// Thread names are system labels; anything else is replaced so a line stays one greppable token.
    static func clean(_ raw: [Int8], limit: Int = 32) -> String {
        let bytes = raw.prefix { $0 != 0 }.prefix(limit).map { UInt8(bitPattern: $0) }
        let text = String(decoding: bytes, as: UTF8.self)
        let kept = text.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") ? $0 : "_" }
        return kept.isEmpty ? "-" : String(kept)
    }

    // MARK: CPU time

    /// This task's own Mach port. Swift 6 refuses a direct read of the C global `mach_task_self_`
    /// as shared mutable state, so its value is read once through dlsym. -2 is RTLD_DEFAULT, which
    /// dlfcn.h defines as `((void *) -2)`, a macro Swift does not import. nil turns the thread reads off.
    static let taskPort: mach_port_t? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "mach_task_self_") else { return nil }
        return symbol.load(as: mach_port_t.self)
    }()

    /// User plus system time of every live thread, from task_threads and THREAD_BASIC_INFO, spelled
    /// as Sentry's SentrySystemWrapper.cpuUsage, with the same cleanup of the list and its ports.
    static func threadTimes() -> [ThreadTime] {
        guard let task = taskPort else { return [] }
        var count: mach_msg_type_number_t = 0
        var list: thread_act_array_t?
        guard task_threads(task, &list, &count) == KERN_SUCCESS, let threadList = list else { return [] }
        defer {
            for i in 0..<Int(count) {
                mach_port_deallocate(task, threadList[i])
            }
            vm_deallocate(task, vm_address_t(bitPattern: threadList), vm_size_t(MemoryLayout<thread_t>.size) * vm_size_t(count))
        }
        var result: [ThreadTime] = []
        result.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let thread = threadList[i]
            var infoSize = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
            var data = thread_basic_info_data_t()
            let status = withUnsafeMutablePointer(to: &data) { dataPtr in
                dataPtr.withMemoryRebound(to: integer_t.self, capacity: Int(infoSize)) { rawPtr in
                    thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), rawPtr, &infoSize)
                }
            }
            guard status == KERN_SUCCESS else { continue }
            let micros = (Int(data.user_time.seconds) + Int(data.system_time.seconds)) * 1_000_000
                + Int(data.user_time.microseconds) + Int(data.system_time.microseconds)
            // Names as EmergeTools' ETTrace reads them; an unnamed worker is "-", the main thread "main".
            var name = "-"
            if thread == mainPort && mainPort != 0 {
                name = "main"
            } else if let pthread = pthread_from_mach_thread_np(thread) {
                var buffer = [Int8](repeating: 0, count: 256)
                if pthread_getname_np(pthread, &buffer, buffer.count) == 0 { name = clean(buffer) }
            }
            result.append(ThreadTime(port: thread, name: name, ms: (micros + 500) / 1000))
        }
        return result
    }

    /// Whole process, threads that have ended included.
    static func processMilliseconds() -> Int {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return -1 }
        let micros = (Int(usage.ru_utime.tv_sec) + Int(usage.ru_stime.tv_sec)) * 1_000_000
            + Int(usage.ru_utime.tv_usec) + Int(usage.ru_stime.tv_usec)
        return (micros + 500) / 1000
    }
}

// MARK: Layout hook (version 3)

extension FirstOpenProbe {
    /// At b, attach the hook; at c, read the page's size. Called from mark only, which is called on
    /// main (onAppear and the keyed task). Off main, nothing is done.
    static func layoutHook(_ point: Point) {
        guard pthread_main_np() != 0 else { return }
        MainActor.assumeIsolated {
            if point == .b { FirstOpenLayoutHook.attach() } else { FirstOpenLayoutHook.sample() }
        }
    }
}

/// BYR-1841 probe v3, DEBUG only, there only while the probe is on (mark returns at once when it is
/// off). It adds no view and no modifier to any SwiftUI body, and changes no UIKit class: at b it
/// finds the visible navigation stack from the key window, and watches (KVO) two layers, the top
/// view controller's view's layer (the pushed page) and the navigation bar's layer. A notice comes
/// for each call of a layer's bounds setter, if UIKit's frame and bounds setters reach it through
/// KVO; that is not shown here, so the line also carries the page's size read at b and at c. A
/// layout pass that sets no bounds is not seen.
@MainActor enum FirstOpenLayoutHook {
    private static var observations: [NSKeyValueObservation] = []
    private static weak var page: UIView?

    static func attach() {
        observations.forEach { $0.invalidate() }
        observations = []
        page = nil
        guard let navigation = visibleNavigation(), let top = navigation.topViewController,
              let view = top.viewIfLoaded else {
            FirstOpenProbe.hooked(page: false, bar: false, controller: "-", depth: 0, size: "-")
            return
        }
        page = view
        observations.append(view.layer.observe(\.bounds, options: []) { @Sendable _, _ in FirstOpenProbe.layout(.page) })
        observations.append(navigation.navigationBar.layer.observe(\.bounds, options: []) { @Sendable _, _ in FirstOpenProbe.layout(.bar) })
        FirstOpenProbe.hooked(page: true, bar: true, controller: String(describing: type(of: top)),
                              depth: navigation.viewControllers.count, size: size(of: view))
    }

    static func sample() {
        FirstOpenProbe.sampled(size: page.map { size(of: $0) } ?? "-")
    }

    static func size(of view: UIView) -> String {
        "\(Int(view.bounds.width.rounded()))x\(Int(view.bounds.height.rounded()))"
    }

    /// The deepest navigation controller on screen, under the topmost presented controller.
    static func visibleNavigation() -> UINavigationController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        guard var top = (windows.first(where: { $0.isKeyWindow }) ?? windows.first)?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return deepestNavigation(in: top)
    }

    static func deepestNavigation(in controller: UIViewController) -> UINavigationController? {
        for child in controller.children.reversed() where child.viewIfLoaded?.window != nil {
            if let found = deepestNavigation(in: child) { return found }
        }
        if let navigation = controller as? UINavigationController, navigation.viewIfLoaded?.window != nil {
            return navigation
        }
        return nil
    }
}
#endif
