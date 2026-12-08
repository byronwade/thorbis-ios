#if DEBUG
/// BYR-1841, DEBUG only: every piece of text the first-open probe (FirstOpenProbe.swift) writes is
/// built here. Standard library only, no import, no clock read and no shared mutable state: every
/// input is a parameter, so a host program on Linux compiles this file unchanged and proves the line
/// format (length, wholeness, the legend) before the run. No function here traps on any value of its
/// parameter types: integer sums and differences use `&+` and `&-`, and every Double-to-Int
/// conversion goes through `milliseconds`, which gives -1 for a value that is not finite.
///
/// One line: `[first-open-probe] v=4 pid=.. rec=.. open=.. nth=.. mark=.. seq=nnnnnn part=i/n
/// kind=.. copy=i/n ag=.. <fields> end=<L>#`, at most 900 bytes, printable ASCII, where L counts the
/// bytes from `[` up to the space before `end=`. Only Swift property names, thread names, type names,
/// numbers and fixed labels reach a line.
enum FirstOpenFormat {
    // MARK: Moved from FirstOpenProbe.swift (version 3)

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

    struct ThreadTime {
        let port: UInt32
        let name: String
        let ms: Int
    }

    struct ThreadDelta {
        let thread: ThreadTime
        let ms: Int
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
                let gap = FirstOpenFormat.milliseconds(up - lastRun)
                gaps &+= 1
                maxGapMs = max(maxGapMs, gap)
                if gap > 50 { sum50Ms &+= gap; over50 &+= 1 }
            } else {
                headMs = FirstOpenFormat.milliseconds(up - startUp)
            }
            lastRun = up
        }

        mutating func end(at up: Double) {
            guard open else { return }
            open = false
            endUp = up
            tailMs = lastRun >= 0 ? FirstOpenFormat.milliseconds(up - lastRun) : -1
        }

        func fields(now up: Double) -> String {
            let span = startUp < 0 ? -1 : FirstOpenFormat.milliseconds((open ? up : endUp) - startUp)
            let lay = LayoutEvent.allCases.map { "\($0.label):\(FirstOpenFormat.item(layouts, $0.rawValue))" }.joined(separator: ",")
            return " gap_n=\(gaps) gap_max_ms=\(maxGapMs) gap_sum50_ms=\(sum50Ms) gap_n50=\(over50)"
                + " gap_head_ms=\(headMs) gap_tail_ms=\(tailMs) w_open=\(open ? 1 : 0) w_ms=\(span)"
                + " w_handoff=\(handoff) w_unlock=\(unlock) w_pushed=\(pushed) w_lay=\(lay) w_docs=\(documents)"
        }
    }

    /// Seconds to whole ms. -1 for a value that is not finite; clamped before converting, so it
    /// never traps. The same value as version 3's `Int((seconds * 1000).rounded())` for every finite
    /// input under 9e12 seconds.
    static func milliseconds(_ seconds: Double) -> Int {
        let v = (seconds * 1000).rounded()
        guard v.isFinite else { return -1 }
        return Int(min(max(v, -9.0e15), 9.0e15))
    }

    static func tenths(_ value: Double) -> String {
        guard value.isFinite, abs(value) < 1_000_000 else { return "nan" }
        let scaled = Int((abs(value) * 10).rounded())
        return "\(value < 0 && scaled != 0 ? "-" : "")\(scaled / 10).\(scaled % 10)"
    }

    /// Thread names are system labels; anything else is replaced so a line stays one greppable token.
    static func clean(_ raw: [Int8], limit: Int = 32) -> String {
        let bytes = raw.prefix { $0 != 0 }.prefix(max(0, limit)).map { UInt8(bitPattern: $0) }
        let text = String(decoding: bytes, as: UTF8.self)
        let kept = text.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") ? $0 : "_" }
        return kept.isEmpty ? "-" : String(kept)
    }

    // MARK: Limits and labels (version 4)

    static let maxLineBytes = 900
    static let copyLaterMs = 1000
    static let marker = "[first-open-probe] v=4"
    /// Captured runs of a window: runs 1 to captureAll, then every captureEvery-th, at most
    /// captureCap per body.
    static let captureAll = 64
    static let captureEvery = 7
    static let captureCap = 512
    static let firstHandoff = 16
    static let firstUnlock = 8
    static let lastKeep = 8
    static let topKeep = 4
    static let tableSize = 64
    static let unknownKeep = 3
    static let legendVersion = 1

    /// JobEstimateHandoffView's property wrappers in source order, after `@self` and `@identity`.
    static let handoffLegend: [(letter: Character, name: String)] = [
        ("s", "@self"), ("i", "@identity"), ("m", "_model"), ("z", "_sizeClass"), ("y", "_dynamicTypeSize"),
        ("a", "_api"), ("e", "_session"), ("r", "_reviewing"), ("k", "_checkpointID"), ("d", "_detailsID"),
        ("f", "_footerHeight"), ("n", "_batchName"), ("w", "_batchStrokes"), ("c", "_batchConsent"),
        ("p", "_preparingBatch"), ("b", "_batchError"),
    ]
    /// CustomerModeOwnerUnlockButton's.
    static let unlockLegend: [(letter: Character, name: String)] = [
        ("s", "@self"), ("i", "@identity"), ("u", "_unlock"), ("b", "_busy"),
    ]
    /// Groups by letters. SELF is the code `s` exactly; OTHER is `U`, or a letter code with none of
    /// the letters of the groups between SELF and OTHER and not exactly `s`; LOST is `N` or `Q`.
    static let handoffGroups: [(name: String, letters: String)] = [
        ("SELF", "s"), ("IDENT", "i"), ("STATE", "rkdfnwcpb"), ("ENV-SYS", "zy"), ("ENV-APP", "mae"),
        ("OTHER", "U+x"), ("LOST", "NQ"),
    ]
    static let unlockGroups: [(name: String, letters: String)] = [
        ("SELF", "s"), ("IDENT", "i"), ("STATE", "b"), ("ENV", "u"), ("OTHER", "U+x"), ("LOST", "NQ"),
    ]

    /// The legend line's body (READING-RULE-v4.md section 10), built from the constants above.
    static let legendBody: String = {
        func pairs(_ legend: [(letter: Character, name: String)]) -> String {
            legend.map { "\($0.letter):\($0.name)" }.joined(separator: ",")
        }
        func groups(_ list: [(name: String, letters: String)]) -> String {
            list.map { "\($0.name):\($0.letters)" }.joined(separator: ",")
        }
        return "lg=\(legendVersion) h=\(pairs(handoffLegend)) u=\(pairs(unlockLegend))"
            + " hg=\(groups(handoffGroups)) ug=\(groups(unlockGroups))"
            + " all=\(captureAll) every=\(captureEvery) cap=\(captureCap) hfirst=\(firstHandoff)"
            + " ufirst=\(firstUnlock) last=\(lastKeep) top=\(topKeep) table=\(tableSize) unk=\(unknownKeep)"
            + " copy2=\(copyLaterMs)"
    }()

    // MARK: Numbers

    /// An integer clamped to -9,999,999,999 ... 9,999,999,999 (at most 11 bytes).
    static func num(_ value: Int) -> String {
        "\(min(max(value, -9_999_999_999), 9_999_999_999))"
    }

    /// Seconds as whole ms through `milliseconds` and `num`: -1 when not finite.
    static func ms(_ seconds: Double) -> String {
        num(milliseconds(seconds))
    }

    /// The line counter as exactly 6 digits, clamped to 0...999999.
    static func seqText(_ n: Int) -> String {
        let text = "\(min(max(n, 0), 999_999))"
        return String(repeating: "0", count: max(0, 6 - text.utf8.count)) + text
    }

    /// The half: `unset` u, `0` 0, `1` 1, anything else o.
    static func agCode(_ asyncLayouts: String) -> String {
        switch asyncLayouts {
        case "unset": "u"
        case "0": "0"
        case "1": "1"
        default: "o"
        }
    }

    /// `list[index]`, or 0 when the index is outside the list.
    static func item(_ list: [Int], _ index: Int) -> Int {
        index >= 0 && index < list.count ? list[index] : 0
    }

    static func item(_ list: [Double], _ index: Int) -> Double {
        index >= 0 && index < list.count ? list[index] : 0
    }

    // MARK: One line

    struct Header {
        var pid: Int
        var rec: String
        var open: Int
        var nth: Int
        var mark: Int
        var seq: Int
        var part: Int
        var parts: Int
        var kind: String
        var copy: Int
        var copies: Int
        var ag: String
    }

    /// A fixed label (rec, kind, ag) as written: lower-case letters, digits and `-`, 1 to 12 bytes,
    /// else `?`. The probe's own labels always pass.
    static func label(_ text: String) -> String {
        let ok = !text.utf8.isEmpty && text.utf8.count <= 12
            && text.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
        return ok ? text : "?"
    }

    static func headerText(_ h: Header) -> String {
        "\(marker) pid=\(num(h.pid)) rec=\(label(h.rec)) open=\(num(h.open)) nth=\(num(h.nth)) mark=\(num(h.mark))"
            + " seq=\(seqText(h.seq)) part=\(num(h.part))/\(num(h.parts)) kind=\(label(h.kind))"
            + " copy=\(num(h.copy))/\(num(h.copies)) ag=\(label(h.ag))"
    }

    /// Whether a body may be written: printable ASCII without `#`, and fields `name=value` with
    /// non-empty names and values, single spaces, no field named `end`.
    static func bodyIsClean(_ body: String) -> Bool {
        let bytes = Array(body.utf8)
        guard !bytes.isEmpty, bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E && $0 != 0x23 }) else { return false }
        for field in bytes.split(separator: 0x20, omittingEmptySubsequences: false) {
            guard let eq = field.firstIndex(of: 0x3D), eq > field.startIndex, eq < field.endIndex - 1 else { return false }
            if Array(field[field.startIndex..<eq]) == Array("end".utf8) { return false }
        }
        return true
    }

    /// The whole line: header, body, ` end=<L>#`. A body that would make the line longer than
    /// 900 bytes, or is not clean, is written as the single field `overflow=1`; the rule counts
    /// that part as missing.
    static func frame(_ h: Header, _ body: String) -> String {
        let head = headerText(h)
        if bodyIsClean(body) {
            let full = head + " " + body
            let tail = " end=\(full.utf8.count)#"
            if full.utf8.count + tail.utf8.count <= maxLineBytes { return full + tail }
        }
        let full = head + " overflow=1"
        return full + " end=\(full.utf8.count)#"
    }

    // MARK: cpu and top parts

    /// Plain values of one mark's CPU snapshot and the counters since launch.
    struct CpuInput {
        var onMain: Bool
        var uptimeMs: Int
        var threads: [ThreadTime]
        var mainPort: UInt32
        var previous: [UInt32: ThreadTime]
        var previousUpMs: Int
        var previousMainMs: Int
        var previousProcMs: Int
        var processMs: Int
        var counts: [Int]
        var footerWrites: Int
        var footerOpenStart: Int
        var footerFirst: [Double]
        var anchorMs: Int
        var asyncLayouts: String
        var pushedBuilds: Int
        var layouts: [Int]
    }

    /// Version 3's line fields (FirstOpenProbe.swift at 530b161c, lines 207-248, 254 and 256), split
    /// at d_top: the cpu part's body and the top part's body.
    static func cpuAndTop(_ i: CpuInput) -> (cpu: String, top: String) {
        let mainMs = i.threads.first(where: { $0.port == i.mainPort && i.mainPort != 0 })?.ms ?? -1
        // Deltas since the previous line for every live thread but main. A port seen at the previous
        // line counts as the same thread only with the same name and no less CPU; otherwise it is new
        // (a port name can be reused after a thread exits) and its whole CPU time is its delta.
        var deltas: [ThreadDelta] = []
        var fresh = 0
        var matched = 0
        for thread in i.threads {
            let old = i.previous[thread.port]
            let same = old.map { $0.name == thread.name && $0.ms <= thread.ms } ?? false
            if same { matched &+= 1 }
            if thread.port == i.mainPort && i.mainPort != 0 { continue }
            if same, let old {
                deltas.append(ThreadDelta(thread: thread, ms: thread.ms &- old.ms))
            } else {
                fresh &+= 1
                deltas.append(ThreadDelta(thread: thread, ms: thread.ms))
            }
        }
        let gone = i.previous.count &- matched
        let ranked = deltas.sorted { $0.ms > $1.ms }
        let top = ranked.prefix(8)
        let topList = top.map { "\(num(Int($0.thread.port)))/\($0.thread.name)=\(num($0.ms)):\(num($0.thread.ms))" }.joined(separator: ",")
        let restMs = ranked.dropFirst(8).reduce(0) { $0 &+ $1.ms }
        let restCount = max(0, ranked.count - 8)
        let first = i.previous.isEmpty ? 1 : 0
        let dUp = i.previousUpMs < 0 ? -1 : i.uptimeMs &- i.previousUpMs
        let dMain = i.previousMainMs < 0 || mainMs < 0 ? -1 : mainMs &- i.previousMainMs
        let dProc = i.previousProcMs < 0 || i.processMs < 0 ? -1 : i.processMs &- i.previousProcMs
        let bodies = Counted.allCases.map { "\($0.label):\(num(item(i.counts, $0.rawValue)))" }.joined(separator: ",")
        let openWrites = i.footerWrites &- i.footerOpenStart
        let firstValues = i.footerFirst.prefix(max(0, min(openWrites, i.footerFirst.count))).map(tenths).joined(separator: ",")
        let sinceFirstBody = i.anchorMs < 0 ? -1 : i.uptimeMs &- i.anchorMs
        let layoutTotals = LayoutEvent.allCases.map { "\($0.label):\(num(item(i.layouts, $0.rawValue)))" }.joined(separator: ",")
        let cpu = "onmain=\(i.onMain ? 1 : 0)"
            + " up_ms=\(num(i.uptimeMs)) since_first_body_ms=\(num(sinceFirstBody)) main_ms=\(num(mainMs)) proc_ms=\(num(i.processMs))"
            + " threads=\(num(i.threads.count)) threads_ms=\(num(i.threads.reduce(0) { $0 &+ $1.ms }))"
            + " first_mark=\(first) d_up_ms=\(num(dUp)) d_main_ms=\(num(dMain)) d_proc_ms=\(num(dProc))"
            + " d_rest_ms=\(num(restMs)) d_rest_n=\(num(restCount))"
            + " d_new=\(num(fresh)) d_gone=\(num(gone))"
            + " body=\(bodies) footer_writes=\(num(i.footerWrites)) footer_open_writes=\(num(openWrites))"
            + " footer_first=\(firstValues.isEmpty ? "-" : firstValues)"
            + " ag_async=\(i.asyncLayouts)"
            + " pushed=\(num(i.pushedBuilds)) lay=\(layoutTotals)"
        return (cpu, "d_top=\(topList.isEmpty ? "-" : topList)")
    }

    // MARK: win part

    /// Version 3's window fields (HoldWindow.fields, unchanged text) and its layout and change counts.
    static func winBody(window: HoldWindow, now: Double, hookPage: Int, hookBar: Int, controller: String,
                        changeRuns: [Int], depth: Int, sizeB: String, sizeC: String, changeRunsAtB: [Int]) -> String {
        String(window.fields(now: now).dropFirst())
            + " lay_hook=page:\(num(hookPage)),bar:\(num(hookBar)) lay_vc=\(controller)"
            + " chg_n=handoff:\(num(item(changeRuns, 0))),unlock:\(num(item(changeRuns, 1)))"
            + " lay_depth=\(num(depth)) lay_size=b:\(sizeB),c:\(sizeC)"
            + " chg_b=handoff:\(num(item(changeRunsAtB, 0))),unlock:\(num(item(changeRunsAtB, 1)))"
    }

    // MARK: rl and tl parts: the main run loop in the window

    /// One run-loop notice. beforeWaitingFirst comes from the early observer, beforeWaitingLast
    /// from the late one (sleep starts there).
    enum LoopEvent {
        case entry, beforeTimers, beforeSources, beforeWaitingFirst, beforeWaitingLast, afterWaiting, exit
    }

    /// Where the main run loop is, b to c, from the two observers' notices; the time of each phase,
    /// passes, sleeps and the longest pass, over the window and over the tail (from the last handoff
    /// run, or b). Created at every b; fed on main only.
    struct RunLoopBudget {
        /// out: before the first notice after b; tmr: after "before timers"; src: after "before
        /// sources"; bw: after the early "before waiting"; slp: asleep; wak: after "after waiting";
        /// ext: after "exit".
        enum Phase: Int, CaseIterable {
            case out, tmr, src, bw, slp, wak, ext
            var label: String {
                switch self {
                case .out: "out"
                case .tmr: "tmr"
                case .src: "src"
                case .bw: "bw"
                case .slp: "slp"
                case .wak: "wak"
                case .ext: "ext"
                }
            }
        }

        var startUp = 0.0
        var endUp = -1.0
        var phase = Phase.out
        var phaseSince = 0.0
        var total = [Double](repeating: 0, count: Phase.allCases.count)
        var atRun = [Double](repeating: 0, count: Phase.allCases.count)
        /// Start of the tail: the last handoff run so far, or b.
        var runUp = 0.0
        var runs = 0
        var passes = 0
        var passesAtRun = 0
        var sleeps = 0
        var sleepsAtRun = 0
        var callbacks = 0
        var passStart = -1.0
        var passSleep = 0.0
        var passSleepTail = 0.0
        var sleepStart = -1.0
        var passMax = 0.0
        var passMaxAt = -1.0
        var tailPassMax = 0.0

        /// Opens the budget at b. The pass running at b (main is running a body then) is counted from
        /// b: it is measured when it ends, at the next "before timers" notice or at c.
        init(start: Double = 0) {
            startUp = start
            phaseSince = start
            runUp = start
            passStart = start
        }

        mutating func close(at now: Double) {
            let index = phase.rawValue
            if index < total.count { total[index] += max(0, now - phaseSince) }
            phaseSince = now
        }

        /// Busy time of the pass now ending (its sleep taken out), whole and after runUp.
        mutating func endPass(at now: Double) {
            guard passStart >= 0 else { return }
            let busy = (now - passStart) - passSleep
            if busy > passMax { passMax = busy; passMaxAt = passStart - startUp }
            let tailBusy = (now - max(passStart, runUp)) - passSleepTail
            tailPassMax = max(tailPassMax, tailBusy)
        }

        mutating func observe(_ event: LoopEvent, at now: Double) {
            callbacks &+= 1
            close(at: now)
            switch event {
            case .entry:
                phase = .tmr
            case .beforeTimers:
                endPass(at: now)
                passStart = now
                passSleep = 0
                passSleepTail = 0
                passes &+= 1
                phase = .tmr
            case .beforeSources:
                phase = .src
            case .beforeWaitingFirst:
                phase = .bw
            case .beforeWaitingLast:
                phase = .slp
                sleepStart = now
                sleeps &+= 1
            case .afterWaiting:
                if sleepStart >= 0 {
                    passSleep += now - sleepStart
                    passSleepTail += max(0, now - max(sleepStart, runUp))
                    sleepStart = -1
                }
                phase = .wak
            case .exit:
                phase = .ext
            }
        }

        /// A handoff body run in the window: the tail starts again here.
        mutating func handoffRun(at now: Double) {
            close(at: now)
            atRun = total
            passesAtRun = passes
            sleepsAtRun = sleeps
            runUp = now
            runs &+= 1
            tailPassMax = 0
            passSleepTail = 0
        }

        /// The c that closes the window.
        mutating func finish(at now: Double) {
            close(at: now)
            endPass(at: now)
            endUp = now
        }
    }

    /// The rl part: the run loop over the whole window, b to c. Times in ms; the seven phase times
    /// add up to rl_ms within rounding. `on` false: rl_on=0 and every other value -1.
    static func rlBody(_ b: RunLoopBudget, on: Bool, end: Double) -> String {
        let names = ["rl_ms"] + RunLoopBudget.Phase.allCases.map { "rl_\($0.label)" }
            + ["rl_pass", "rl_slpn", "rl_pmax", "rl_pmax_at", "rl_cb", "rl_runs"]
        guard on else { return (["rl_on=0"] + names.map { "\($0)=-1" }).joined(separator: " ") }
        let phases = RunLoopBudget.Phase.allCases.map { "rl_\($0.label)=\(ms(item(b.total, $0.rawValue)))" }.joined(separator: " ")
        return "rl_on=1 rl_ms=\(ms(end - b.startUp)) " + phases
            + " rl_pass=\(num(b.passes)) rl_slpn=\(num(b.sleeps)) rl_pmax=\(ms(b.passMax))"
            + " rl_pmax_at=\(b.passMaxAt < 0 ? "-1" : ms(b.passMaxAt))"
            + " rl_cb=\(num(b.callbacks)) rl_runs=\(num(b.runs))"
    }

    /// The tl part: the run loop in the tail, from the last handoff run (or b) to c, and each counted
    /// body's runs in the tail (`tailRuns`, by Counted). `on` false: rl_on=0, every other value -1
    /// but t_body.
    static func tlBody(_ b: RunLoopBudget, on: Bool, end: Double, tailRuns: [Int]) -> String {
        let bodies = "t_body=" + Counted.allCases.map { "\($0.label):\(num(item(tailRuns, $0.rawValue)))" }.joined(separator: ",")
        let names = ["tl_from", "tl_ms"] + RunLoopBudget.Phase.allCases.map { "tl_\($0.label)" }
            + ["tl_pass", "tl_slpn", "tl_pmax"]
        guard on else { return (["rl_on=0"] + names.map { "\($0)=-1" } + [bodies]).joined(separator: " ") }
        let phases = RunLoopBudget.Phase.allCases.map {
            "tl_\($0.label)=\(ms(item(b.total, $0.rawValue) - item(b.atRun, $0.rawValue)))"
        }.joined(separator: " ")
        return "rl_on=1 tl_from=\(ms(b.runUp - b.startUp)) tl_ms=\(ms(end - b.runUp)) " + phases
            + " tl_pass=\(num(b.passes &- b.passesAtRun)) tl_slpn=\(num(b.sleeps &- b.sleepsAtRun))"
            + " tl_pmax=\(ms(b.tailPassMax)) " + bodies
    }

    // MARK: seq, hsum and usum parts: the changed inputs of the window's runs

    enum Body {
        case handoff, unlock

        var legend: [(letter: Character, name: String)] {
            switch self {
            case .handoff: FirstOpenFormat.handoffLegend
            case .unlock: FirstOpenFormat.unlockLegend
            }
        }

        var groups: [(name: String, letters: String)] {
            switch self {
            case .handoff: FirstOpenFormat.handoffGroups
            case .unlock: FirstOpenFormat.unlockGroups
            }
        }

        var prefix: String {
            switch self {
            case .handoff: "hx"
            case .unlock: "ux"
            }
        }

        var firstLimit: Int {
            switch self {
            case .handoff: FirstOpenFormat.firstHandoff
            case .unlock: FirstOpenFormat.firstUnlock
            }
        }

        /// hx_name's keys: the legend letters, then x, U, N, Q.
        var nameKeys: [Character] { legend.map(\.letter) + ["x", "U", "N", "Q"] }
    }

    /// An unknown input name as written: letters, digits, `_` and `@`, 1 to 40 bytes; else `?`.
    static func cleanName(_ name: String) -> String {
        let bytes = Array(name.utf8)
        let ok = !bytes.isEmpty && bytes.count <= 40 && bytes.allSatisfy {
            ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x5F || $0 == 0x40
        }
        return ok ? name : "?"
    }

    /// Trims spaces and tabs at both ends.
    static func trimmed(_ text: Substring) -> Substring {
        var t = text
        while let c = t.first, c == " " || c == "\t" { t = t.dropFirst() }
        while let c = t.last, c == " " || c == "\t" { t = t.dropLast() }
        return t
    }

    /// One run's token from `_printChanges` text such as "SomeView: @self, _detailsID changed.":
    /// the legend letters of the names, in legend order, then `x` if a name is not in the legend
    /// (its cleaned text goes to `unknown`); `U` for "unchanged.", `N` when nothing was written, `Q`
    /// for text of another shape.
    static func tokenCode(_ text: String, body: Body) -> (code: String, unknown: [String]) {
        guard let line = text.split(separator: "\n").first(where: { $0.hasSuffix("changed.") }) else {
            return (text.isEmpty ? "N" : "Q", [])
        }
        let chars = Array(line)
        var restStart: Int?
        if chars.count >= 2 {
            for index in 0..<(chars.count - 1) where chars[index] == ":" && chars[index + 1] == " " {
                restStart = index + 2
                break
            }
        }
        guard let restStart else { return ("Q", []) }
        let rest = Substring(String(chars[restStart...]))
        if rest == "unchanged." { return ("U", []) }
        let suffix = " changed."
        guard rest.hasSuffix(suffix) else { return ("Q", []) }
        let names = rest.dropLast(suffix.count).split(separator: ",").map { String(trimmed($0)) }
        guard !names.isEmpty else { return ("Q", []) }
        let legend = body.legend
        var present = Set<Character>()
        var unknown: [String] = []
        for name in names {
            if let entry = legend.first(where: { $0.name == name }) {
                present.insert(entry.letter)
            } else {
                unknown.append(cleanName(name))
            }
        }
        var code = String(legend.map(\.letter).filter { present.contains($0) })
        if !unknown.isEmpty { code += "x" }
        return (code, unknown)
    }

    /// Group counts of one code, in the body's group order (one 0 or 1 per group).
    static func groupHits(_ code: String, body: Body) -> [Int] {
        let groups = body.groups
        if code == "N" || code == "Q" { return groups.map { $0.name == "LOST" ? 1 : 0 } }
        if code == "U" { return groups.map { $0.name == "OTHER" ? 1 : 0 } }
        let letters = Set(code)
        var hits: [Int] = []
        var any = false
        for group in groups {
            switch group.name {
            case "SELF": hits.append(code == "s" ? 1 : 0)
            case "OTHER", "LOST": hits.append(0)
            default:
                let hit = group.letters.contains(where: { letters.contains($0) })
                if hit { any = true }
                hits.append(hit ? 1 : 0)
            }
        }
        if !any && code != "s", let other = groups.firstIndex(where: { $0.name == "OTHER" }) { hits[other] = 1 }
        return hits
    }

    /// The window's runs of one body, as the capture saw them. One per body per window.
    struct TokenStats {
        struct Entry {
            var code: String
            var n: Int
        }

        let body: Body
        /// Every window run seen (hx_n), captured or not.
        var runs = 0
        var captured = 0
        var costSeconds = 0.0
        /// Run-length entries of the first `body.firstLimit` captured runs.
        var first: [Entry] = []
        var firstTaken = 0
        /// The last `lastKeep` captured codes, oldest first, and the run number of the last one.
        var last: [String] = []
        var lastAt = -1
        var names: [Int]
        var groups: [Int]
        /// Distinct codes with counts, in first-seen order, at most `tableSize`.
        var table: [Entry] = []
        var refused = false
        var unknown: [String] = []

        init(body: Body) {
            self.body = body
            names = [Int](repeating: 0, count: body.nameKeys.count)
            groups = [Int](repeating: 0, count: body.groups.count)
        }

        /// One window run of this body: returns its run number.
        mutating func seen() -> Int {
            runs &+= 1
            return runs
        }

        /// Runs 1 to 64, then every 7th (71, 78, ...), while fewer than 512 were captured.
        func shouldCapture(run: Int) -> Bool {
            guard captured < FirstOpenFormat.captureCap else { return false }
            if run >= 1 && run <= FirstOpenFormat.captureAll { return true }
            return run > FirstOpenFormat.captureAll && (run &- FirstOpenFormat.captureAll) % FirstOpenFormat.captureEvery == 0
        }

        mutating func add(code: String, unknown names: [String], run: Int, seconds: Double) {
            captured &+= 1
            costSeconds += seconds
            if firstTaken < body.firstLimit {
                firstTaken &+= 1
                if let lastIndex = first.indices.last, first[lastIndex].code == code {
                    first[lastIndex].n &+= 1
                } else {
                    first.append(Entry(code: code, n: 1))
                }
            }
            last.append(code)
            if last.count > FirstOpenFormat.lastKeep { last.removeFirst(last.count - FirstOpenFormat.lastKeep) }
            lastAt = run
            let keys = body.nameKeys
            for (index, key) in keys.enumerated() {
                let hit = key == "U" || key == "N" || key == "Q" ? code == String(key) : (code != "U" && code.contains(key))
                if hit { self.names[index] &+= 1 }
            }
            let hits = FirstOpenFormat.groupHits(code, body: body)
            for index in groups.indices where index < hits.count { groups[index] &+= hits[index] }
            if let index = table.firstIndex(where: { $0.code == code }) {
                table[index].n &+= 1
            } else if table.count < FirstOpenFormat.tableSize {
                table.append(Entry(code: code, n: 1))
            } else {
                refused = true
            }
            for name in names {
                let cleaned = FirstOpenFormat.cleanName(name)
                if unknown.count < FirstOpenFormat.unknownKeep && !unknown.contains(cleaned) { unknown.append(cleaned) }
            }
        }
    }

    /// Run-length coding: `tok*n` for n of the same token in a row (n 2 or more), `tok` alone for one;
    /// joined by `,`; `-` if none.
    static func runLength(_ entries: [TokenStats.Entry]) -> String {
        entries.isEmpty ? "-" : entries.map { $0.n >= 2 ? "\($0.code)*\(num($0.n))" : $0.code }.joined(separator: ",")
    }

    static func runLength(_ codes: [String]) -> String {
        var entries: [TokenStats.Entry] = []
        for code in codes {
            if let lastIndex = entries.indices.last, entries[lastIndex].code == code {
                entries[lastIndex].n &+= 1
            } else {
                entries.append(TokenStats.Entry(code: code, n: 1))
            }
        }
        return runLength(entries)
    }

    static func names(_ list: [String]) -> String {
        list.isEmpty ? "-" : list.joined(separator: ",")
    }

    /// The seq part: the order of the changed inputs in the window.
    static func seqBody(handoff: TokenStats, unlock: TokenStats) -> String {
        func one(_ t: TokenStats) -> String {
            let p = t.body.prefix
            return "\(p)_n=\(num(t.runs)) \(p)_first=\(runLength(t.first)) \(p)_last=\(runLength(t.last))"
                + " \(p)_last_at=\(num(t.lastAt))"
        }
        return "lg=\(legendVersion) " + one(handoff) + " " + one(unlock)
    }

    /// Counts over every captured run of one body: n, cap, cost, groups, names, top and rest.
    static func summary(_ t: TokenStats) -> String {
        let p = t.body.prefix
        let groups = t.body.groups.enumerated().map { "\($0.element.name):\(num(item(t.groups, $0.offset)))" }.joined(separator: ",")
        let names = t.body.nameKeys.enumerated().map { "\($0.element):\(num(item(t.names, $0.offset)))" }.joined(separator: ",")
        let order = t.table.indices.sorted { t.table[$0].n != t.table[$1].n ? t.table[$0].n > t.table[$1].n : $0 < $1 }
        let top = order.prefix(topKeep).map { t.table[$0] }
        let topText = top.isEmpty ? "-" : top.map { "\($0.code):\(num($0.n))" }.joined(separator: ",")
        let rest = top.reduce(t.captured) { $0 &- $1.n }
        let distinct = t.table.count - top.count
        return "\(p)_n=\(num(t.runs)) \(p)_cap=\(num(t.captured)) \(p)_cost_ms=\(ms(t.costSeconds))"
            + " \(p)_grp=\(groups) \(p)_name=\(names) \(p)_top=\(topText) \(p)_rest=\(num(rest)):\(num(distinct))\(t.refused ? "+" : "")"
    }

    static func hsumBody(_ h: TokenStats) -> String {
        "lg=\(legendVersion) " + summary(h)
    }

    static func usumBody(_ u: TokenStats, handoffUnknown: [String]) -> String {
        "lg=\(legendVersion) " + summary(u) + " hx_unk=\(names(handoffUnknown.map(cleanName)))"
            + " ux_unk=\(names(u.unknown.map(cleanName)))"
    }
}
#endif
