#if DEBUG
import Darwin
import Foundation
import UIKit

/// BYR-1841, DEBUG only: measures each opening of Customer view on its Estimates page. At three
/// points of each opening it writes one record, split into short NSLog lines (parts, some written
/// twice; see Version 4 below): CPU time of the main thread, of the process and of every other
/// thread since the previous record, how many times six view bodies have run, and the footer height
/// writes. On only under the Estimates UI tests' launch flag; otherwise every call
/// returns at once. It logs numbers, thread names and fixed labels only, never anything about a
/// person, a company, a job or an estimate.
/// Nothing here ships in Release: the whole file and every call site sit inside `#if DEBUG`.
///
/// Version 4 (one CI run, an experiment, not a fix) keeps every count and time of version 3 and
/// writes them as short, self-checking lines built by FirstOpenProbeFormat.swift: each at most 900
/// bytes, naming its launch, record, part and copy, and ending with its own byte count, the parts the
/// reading rule needs written twice. No probe NSLog runs on main: lines are built on main and written
/// by a background queue, and an opening's b and c lines wait until its c. Two observers on the main
/// run loop count passes, sleeps and the longest pass from b to c. Only Swift property names, thread
/// names, type names, numbers and fixed labels reach a line.
enum FirstOpenProbe {
    typealias Counted = FirstOpenFormat.Counted
    typealias Point = FirstOpenFormat.Point
    typealias LayoutEvent = FirstOpenFormat.LayoutEvent
    typealias ThreadTime = FirstOpenFormat.ThreadTime
    typealias HoldWindow = FirstOpenFormat.HoldWindow

    static let enabled = PaperPreview.isJobEstimateHandoff
    /// Body runs per body per opening counted in chg_n. The count captures nothing: changed inputs
    /// are captured, as tokens, only for runs inside the window (`count(_:changes:)`).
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
    /// This opening's body runs, [handoff, unlock], counted up to `changeCap` (chg_n).
    nonisolated(unsafe) private static var changeRuns = [0, 0]
    // Version 4.
    static let pid = Int(ProcessInfo.processInfo.processIdentifier)
    nonisolated(unsafe) private static var seq = 0
    nonisolated(unsafe) private static var legendSent = false
    nonisolated(unsafe) private static var nthB = 0
    nonisolated(unsafe) private static var nthC = 0
    nonisolated(unsafe) private static var held: [String] = []
    nonisolated(unsafe) private static var heldLater: [String] = []
    nonisolated(unsafe) private static var tokens = [FirstOpenFormat.TokenStats(body: .handoff), FirstOpenFormat.TokenStats(body: .unlock)]
    nonisolated(unsafe) private static var budget = FirstOpenFormat.RunLoopBudget()
    nonisolated(unsafe) private static var observersTried = false
    nonisolated(unsafe) private static var observersOn = false
    /// Body counts at the window's last handoff run (or at b): t_body is counts at c minus these.
    nonisolated(unsafe) private static var countsAtRun = [Int](repeating: 0, count: Counted.allCases.count)

    static func count(_ body: Counted) {
        guard enabled else { return }
        record(body)
    }

    /// Handoff and unlock: the count; chg_n, the runs of this opening since a, up to `changeCap`;
    /// and, in the window, for the runs the capture schedule picks, what `changes` (the body's
    /// `Self._printChanges()`) writes to standard output, read back here and coded as a token.
    static func count(_ body: Counted, changes: () -> Void) {
        guard enabled else { return }
        record(body)
        guard opens > 0, let slot = changeSlot(body) else { return }
        if changeRuns[slot] < changeCap { changeRuns[slot] += 1 }
        guard window.open else { return }
        let run = tokens[slot].seen()
        guard tokens[slot].shouldCapture(run: run) else { return }
        let start = ProcessInfo.processInfo.systemUptime
        let coded = FirstOpenFormat.tokenCode(captureStandardOutput(changes), body: slot == 0 ? .handoff : .unlock)
        tokens[slot].add(code: coded.code, unknown: coded.unknown, run: run,
                         seconds: ProcessInfo.processInfo.systemUptime - start)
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
        if !legendSent { legendSent = true; sendLegend() }
        if anchorMs < 0 { anchorMs = milliseconds(ProcessInfo.processInfo.systemUptime) }
        counts[body.rawValue] &+= 1
        guard window.open else { return }
        if body == .handoff {
            let up = ProcessInfo.processInfo.systemUptime
            window.handoffRun(at: up)
            budget.handoffRun(at: up)
            countsAtRun = counts
        }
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
            // An earlier opening's b that never reached a c: its lines go first.
            flushHeld()
            opens += 1
            footerOpenStart = footerWrites
            changeRuns = [0, 0]
            changeRunsAtB = [0, 0]
            window = HoldWindow()
            hookPage = 0
            hookBar = 0
            hookController = "-"
            hookDepth = 0
            sizeAtB = "-"
            sizeAtC = "-"
            nthB = 0
            nthC = 0
        }
        var closesWindow = false
        if point == .b {
            window.begin(at: uptime)
            changeRunsAtB = changeRuns
            nthB += 1
            tokens = [FirstOpenFormat.TokenStats(body: .handoff), FirstOpenFormat.TokenStats(body: .unlock)]
            countsAtRun = counts
            if !observersTried { observersTried = true; observersOn = addRunLoopObservers() }
            budget = FirstOpenFormat.RunLoopBudget(start: uptime)
        }
        if point == .c {
            closesWindow = window.open
            window.end(at: uptime)
            if closesWindow { budget.finish(at: uptime) }
            nthC += 1
        }
        if point == .b || point == .c { layoutHook(point) }
        marks += 1
        let onMain = pthread_main_np() != 0
        if onMain { mainPort = pthread_mach_thread_np(pthread_self()) }
        // c's CPU snapshot is taken before any line is built or sent.
        let threads = threadTimes()
        let processMs = processMilliseconds()
        holdRecord(point, closesWindow: closesWindow, uptime: uptime, uptimeMs: uptimeMs,
                   onMain: onMain, threads: threads, processMs: processMs)
        previous = Dictionary(threads.map { ($0.port, $0) }, uniquingKeysWith: { first, _ in first })
        previousUpMs = uptimeMs
        previousMainMs = threads.first(where: { $0.port == mainPort && mainPort != 0 })?.ms ?? -1
        previousProcMs = processMs
        // a and c send at once; b's lines wait for the c, so nothing is written between b and c.
        if point != .b { flushHeld() }
    }

    // MARK: Line

    private static func line(_ rec: String, nth: Int, part: Int, of parts: Int, kind: String,
                             copy: Int = 1, of copies: Int = 1, _ body: String) -> String {
        seq += 1
        return FirstOpenFormat.frame(FirstOpenFormat.Header(
            pid: pid, rec: rec, open: opens, nth: nth, mark: marks, seq: seq, part: part, parts: parts,
            kind: kind, copy: copy, copies: copies, ag: FirstOpenFormat.agCode(asyncLayouts)), body)
    }

    private static func sendLegend() {
        let body = FirstOpenFormat.legendBody
        let first = line("legend", nth: 0, part: 1, of: 1, kind: "legend", copy: 1, of: 2, body)
        let second = line("legend", nth: 0, part: 1, of: 1, kind: "legend", copy: 2, of: 2, body)
        send(now: [first], later: [second])
    }

    private static func flushHeld() {
        guard !held.isEmpty || !heldLater.isEmpty else { return }
        send(now: held, later: heldLater)
        held = []
        heldLater = []
    }

    /// Builds this mark's record and keeps it until it is sent: a and a-button 2 parts (cpu, top);
    /// b, and a c while no window is open, 3 parts (cpu, top, win); a c that closes a window 8 parts,
    /// cpu, win, rl, tl, hsum and usum twice (the second copies in `heldLater`).
    private static func holdRecord(_ point: Point, closesWindow: Bool, uptime: Double, uptimeMs: Int,
                                   onMain: Bool, threads: [ThreadTime], processMs: Int) {
        let input = FirstOpenFormat.CpuInput(
            onMain: onMain, uptimeMs: uptimeMs, threads: threads, mainPort: mainPort, previous: previous,
            previousUpMs: previousUpMs, previousMainMs: previousMainMs, previousProcMs: previousProcMs,
            processMs: processMs, counts: counts, footerWrites: footerWrites, footerOpenStart: footerOpenStart,
            footerFirst: footerFirst, anchorMs: anchorMs, asyncLayouts: asyncLayouts,
            pushedBuilds: pushedBuilds, layouts: layouts)
        let (cpu, top) = FirstOpenFormat.cpuAndTop(input)
        let rec = point.rawValue
        if point == .a || point == .aButton {
            held.append(line(rec, nth: 1, part: 1, of: 2, kind: "cpu", cpu))
            held.append(line(rec, nth: 1, part: 2, of: 2, kind: "top", top))
            return
        }
        let nth = point == .b ? nthB : nthC
        let win = FirstOpenFormat.winBody(
            window: window, now: uptime, hookPage: hookPage, hookBar: hookBar, controller: hookController,
            changeRuns: changeRuns, depth: hookDepth, sizeB: sizeAtB, sizeC: sizeAtC, changeRunsAtB: changeRunsAtB)
        guard point == .c, closesWindow else {
            held.append(line(rec, nth: nth, part: 1, of: 3, kind: "cpu", cpu))
            held.append(line(rec, nth: nth, part: 2, of: 3, kind: "top", top))
            held.append(line(rec, nth: nth, part: 3, of: 3, kind: "win", win))
            return
        }
        let rl = FirstOpenFormat.rlBody(budget, on: observersOn, end: uptime)
        let tl = FirstOpenFormat.tlBody(budget, on: observersOn, end: uptime,
                                        tailRuns: zip(counts, countsAtRun).map { $0 &- $1 })
        let order = FirstOpenFormat.seqBody(handoff: tokens[0], unlock: tokens[1])
        let hsum = FirstOpenFormat.hsumBody(tokens[0])
        let usum = FirstOpenFormat.usumBody(tokens[1], handoffUnknown: tokens[0].unknown)
        let parts: [(kind: String, body: String, copies: Int)] = [
            ("cpu", cpu, 2), ("top", top, 1), ("win", win, 2), ("rl", rl, 2),
            ("tl", tl, 2), ("seq", order, 1), ("hsum", hsum, 2), ("usum", usum, 2),
        ]
        for (index, part) in parts.enumerated() {
            held.append(line(rec, nth: nth, part: index + 1, of: parts.count, kind: part.kind,
                             copy: 1, of: part.copies, part.body))
        }
        for (index, part) in parts.enumerated() where part.copies == 2 {
            heldLater.append(line(rec, nth: nth, part: index + 1, of: parts.count, kind: part.kind,
                                  copy: 2, of: 2, part.body))
        }
    }

    /// Runs `body` with file descriptor 1 pointed at a pipe and returns what it wrote, at most 4 KB.
    /// The write end does not block, so a full pipe drops output instead of stopping main. Standard
    /// output is flushed before and after, and restored before this returns. Anything another thread
    /// writes to standard output in that moment is read here too; FirstOpenFormat.tokenCode turns the
    /// text into legend letters and keeps only names it cannot code.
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

    /// Read only, never set here: whether a test launched the app with AttributeGraph's async layout
    /// switch, so a later A/B run can be told apart in the same lines. Fixed values only.
    static let asyncLayouts: String = {
        guard let value = ProcessInfo.processInfo.environment["AG_ASYNC_LAYOUTS"] else { return "unset" }
        return value == "0" || value == "1" ? value : "other"
    }()

    static func milliseconds(_ seconds: Double) -> Int { FirstOpenFormat.milliseconds(seconds) }

    /// Thread names are system labels; anything else is replaced so a line stays one greppable token.
    static func clean(_ raw: [Int8], limit: Int = 32) -> String { FirstOpenFormat.clean(raw, limit: limit) }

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

// MARK: Run loop and writer (version 4)

extension FirstOpenProbe {
    /// Two observers on the main run loop, common modes, added once at the first b. Every CF name
    /// of version 4 is inside this one function, so its fallback is one body (fallbacks-v4.md R1).
    static func addRunLoopObservers() -> Bool {
        guard pthread_main_np() != 0 else { return false }
        let early = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.allActivities.rawValue,
                                                       true, Int.min / 2) { _, activity in
            if activity == .entry { FirstOpenProbe.runLoop(.entry) }
            else if activity == .beforeTimers { FirstOpenProbe.runLoop(.beforeTimers) }
            else if activity == .beforeSources { FirstOpenProbe.runLoop(.beforeSources) }
            else if activity == .beforeWaiting { FirstOpenProbe.runLoop(.beforeWaitingFirst) }
            else if activity == .afterWaiting { FirstOpenProbe.runLoop(.afterWaiting) }
            else if activity == .exit { FirstOpenProbe.runLoop(.exit) }
        }
        let late = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue,
                                                      true, Int.max / 2) { _, _ in
            FirstOpenProbe.runLoop(.beforeWaitingLast)
        }
        guard let early, let late else { return false }
        CFRunLoopAddObserver(CFRunLoopGetMain(), early, CFRunLoopMode.commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), late, CFRunLoopMode.commonModes)
        return true
    }

    /// One run-loop notice; counted only while the window is open.
    static func runLoop(_ event: FirstOpenFormat.LoopEvent) {
        guard window.open else { return }
        budget.observe(event, at: ProcessInfo.processInfo.systemUptime)
    }

    private static let writer = DispatchQueue(label: "first-open-probe.writer", qos: .userInitiated)

    /// Writes finished lines off main: `first` now, `second` one second later (the second copies).
    static func send(now first: [String], later second: [String]) {
        if !first.isEmpty { writer.async { for text in first { NSLog("%@", text) } } }
        if !second.isEmpty {
            writer.asyncAfter(deadline: .now() + 1.0) { for text in second { NSLog("%@", text) } }
        }
    }
}
#endif
