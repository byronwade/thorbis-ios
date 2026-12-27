#!/usr/bin/env python3
"""Tell a UI test that failed on its own from one the simulator failed: a lost tap, a lost key chord, or a launch it never registered in time.

XCTest sends each tap through a virtual touchscreen it attaches for that one gesture. On a busy
runner the simulator's input server (backboardd) now and then registers that touchscreen twice.
It then drops the events that follow the touch down, the lift among them, and cancels the touch
when the touchscreen goes away. It says so in the simulator's log:

    backboardd[...] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <BKIOHIDService ...>

The app sees a finger that went down and was cancelled, and rightly does nothing. The test then
fails waiting for what the tap should have opened (BYR-1835; first shown in CI run 45119132156,
where it happened once in each of two shards and nowhere in a test that passed).

That the error happened while a test ran is not enough. It must be the reason the test failed,
as far as XCTest's own record of the test shows it:

  - the error falls within a second of a "Tap" step, on XCTest's own clock (the test's
    "Start Test at" time plus the step's offset), before the next step began;
  - the next step is a "Waiting ..." step, and it is the one that failed: no other step comes
    between it and the test's first failure. A wait made with XCTWaiter on a predicate does not
    count. XCTest writes no "Waiting ..." step for it, only a "Checking `Expect predicate `...`"
    step each time it checks, about once a second, and nothing that marks where the wait begins
    or ends. In run 45558161330, shard 3, the checks of one wait came 0.92 to 1.07 s apart, and a
    wait's first check came about a second after it began. So a wait that passed, followed by a
    wait on the same predicate that failed, can write the same steps as one wait that failed, and
    that record cannot show that the test failed on the wait right after its tap. Such a failure
    stands;
  - one look at the same element may stand between the tap and that wait. The tests' own
    waitForExistence (ThorbisUITests/LayoutUITestSupport.swift) looks once before it waits, so a
    wait for something not there yet is written as "Checking existence of `X`" and then
    "Waiting 10.0s for X to exist" (BYR-2018). XCTest named X alike in both, in all 2,688 waits of
    run 51846975658. The look is then the start of the wait: the simulator must have cancelled the
    tap before the look, not only before the "Waiting" step. A look cannot fail a test, and only a
    look at something not there is followed by its wait. A second look, or a look at anything
    else, is a step of its own and the failure stands;
  - that first failure does not speak of a crash, a launch, a termination, a lost connection,
    an exception, a background assertion or anything unexpected, and xcodebuild counted no
    unexpected failure.

The same input server loses a hardware-keyboard chord in a second way (BYR-1843; CI runs
45133610900 and 45148171838, the iPad ⌘K test). XCTest attaches a virtual keyboard for each
typeKey call and removes it about 0.2 s later. backboardd hands a ⌘ chord to the app as a key
command only once the app has told it which key commands it has:

    backboardd[...] [com.apple.BackBoard:EventDelivery] new key command registrations for pid:15145
        environment: keyboardFocus; ... keyCommands: { ... cmd: (... k ...), ... }

Until then the chord takes one of two routes, and neither reaches the app as the chord. If
SpringBoard's own keyboardFocus table holds no command for it (⌘K, ⇧⌘N), backboardd finds none
and hands the app the bare letter:

    backboardd[...] [com.apple.BackBoard:EventDeliveryMatching] cache miss for Keyboard event
    backboardd[...] [com.apple.BackBoard:EventDelivery] sequence starting with Keyboard event:
        <sq: ...; (<keyboardFocus; display: builtin; pid: 15145; token: ...>)>

If SpringBoard's table holds it (⌘F, ⌃⌘S), backboardd refuses it in SpringBoard's system overlay,
matches it in SpringBoard's keyboardFocus table, SpringBoard takes it, and the app is sent nothing
(CI run 45573322329, SpringBoard pid 1378):

    backboardd[...] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 systemKeyCommandOverlay
    backboardd[...] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:1378 keyboardFocus

On the iPad the app usually registers 0.2 to 0.7 s after the first keyboard comes, but now and
then not until a later one, and a test that pressed its chord twice before that fails. A
failure counts as that, and as nothing else, only when ALL of these hold:

  - the same rules about the first failure as for a tap, and its last two steps are a
    "Type '<key>' key with modifiers '<m>' (0x..)" step and then a "Waiting <N>s ..." step;
  - that wait ran out: between it and the first failure XCTest wrote its "Collecting debug
    information" notice, no sooner than the wait began, and for the second route below at
    least N seconds after it began. For the second route the same holds for the wait after
    EVERY chord of the test: the next step after each chord is a "Waiting <N>s" step, and the
    notice follows it, before the step after it, at least N seconds after it began. Without
    that the failure stands, whatever it was: a wait that passed, a wait step whose N cannot
    be read, or a wait that ran out without the notice. (In run 45573322329 the notices came
    4.23 and 4.37 s after the last 4.0 s waits, and after each first wait too; each of the ten
    notices in that job's log came at least N seconds after a "Waiting <N>s" step, and none
    followed a wait that passed. The bare-key route checks neither the N seconds nor the
    earlier chords' waits, because the tests of ci-run-ui-tests.sh write its lost chords with
    one notice, straight after the last wait.)
  - backboardd logged exactly one connection from a process named Thorbis while the test ran,
    before its first chord, which names the app's pid;
  - for EVERY chord of the test, between a second before its step and half a second after the
    next step began on XCTest's clock, backboardd sent the key to no pid but the app's, and
    EITHER every chord logged a cache miss and then the key sent to the app's pid as a bare
    "Keyboard event", OR every chord took the second route: no key sent at all, and "KCMD: match
    in pid:<P> keyboardFocus" right after "KCMD: no match in pid:<P> systemKeyCommandOverlay" at
    the same instant, for one pid P that registered a systemKeyCommandOverlay table (in run 45573322329 only
    SpringBoard, pid 1378, did; in the iPad shard 1 log of head b1f4a10 a second process, pid
    3252, registered one too, which is why the next bullet requires exactly one), never
    connected as Thorbis, and whose last keyboardFocus
    registration before the match lists the key under exactly the modifiers pressed. Each
    chord's match comes after the previous chord's. A test whose chords took both routes, a
    cache miss alone, or a match in any other process or table counts as neither;
  - for the second route also: P is the only process whose systemKeyCommandOverlay
    registration appears anywhere in the log, whether or not the rest of that line can be read
    (a second one, or SpringBoard back under a new pid, stands); from a second before the
    first chord to the end of the test, backboardd sent no key on to anyone; while the test
    ran, it never logged "KCMD: no match in pid:<P> keyboardFocus"; and the app's first
    registration came at most REGISTERED_WITHIN (1.0 s) after the last match (0.33 and 0.47 s
    in run 45573322329);
  - backboardd matched or refused no key command for the app's pid during the test ("KCMD: ...
    in pid:<app>" never appears), so no chord reached the app as a command;
  - the app registered no key commands before its last chord was sent, and its first
    registration after it, during the test, lists the key under exactly the modifiers pressed:
    the app does declare the chord, and the chord came before it had said so.

XCTest can fail a test before it does anything. When it launches the app, it asks the test daemon
(testmanagerd) to ask runningboardd to keep the app running, and it waits 10 s for the answer. In
CI run 47971579115, shard 5, runningboardd saw none of testmanagerd's requests for about two
minutes. Four tests in a row failed in Set Up with "Failed to get background assertion for target
app with pid N: Timed out while acquiring background assertion." Each app was alive and ready the
whole time, and the four requests reached runningboardd together, after all four tests had ended
(BYR-1945). A failure counts as that, and as nothing else, only when ALL of these hold, on the
simulator's own clock:

  - its only failure is that text, and its own steps before it are "Set Up" and "Open <app>",
    with a "Tear Down" step after it (the time XCTest gave up is no later than that step);
  - the simulator's log shows one request from testmanagerd for pid N while the test ran, no later
    than XCTest gave up, and runningboardd starting to track pid N as that app no earlier than
    1.0 s before the test began and no later than the request;
  - runningboardd logged that request, and only after the test had ended;
  - runningboardd had the app's process ready no later than 10 s after the request (that is only
    its handshake with the process; it does not show the app drew anything);
  - runningboardd logged no end of the app before XCTest gave up, and every exit it logged for
    the app says SIGTERM: it did not crash, exit or get killed by the system before;
  - every such test in the shard belongs to one hold: runningboardd saw their requests within a
    second of each other and took no other request from testmanagerd while they waited;
    testmanagerd made no other request, and runningboardd tracked no other launch of the app and
    logged no other app process as ready or ended, while they waited (a held app's own lines run
    from its tracked line to its end: a ready line before that end, one Removing line and one exit
    line; any other ready or end line of its pid is another process). They waited from
    runningboardd's tracked line of the first of their apps up to and including the instant it
    first logged one of their requests: a line at that very instant cannot be put before or after
    it, so it counts. The last request that went through before them came before runningboardd
    tracked the first of their apps, and no other copy of the app was running after it. So only a
    hold that covers the session's first launch of the app can qualify: a later hold always finds
    the previous test's app still running, because XCTest ends it only at the next launch;
  - there are at most six of them.

After such a failure XCTest leaves its steps open, and every later test in the session writes its
steps further in. A test's own steps are those at the level of the line right after its "Set Up";
"Set Up", "Tear Down" and "Added attachment" stay at the left at any level.

What the log cannot show, and what the rule assumes. First, that a late first registration is the
simulator's doing (it follows XCTest's keyboard), not the app being slow to set up its commands;
the log cannot tell the two apart. Second, for the second route only, that the app was the one
that should have had the keyboard when SpringBoard took the chord. Nothing in the log proves it,
and a SpringBoard alert over the app would most likely log the same lines. The rule accepts that,
on these grounds: the app registering the pressed chord within a second of the last press shows
it became the keyboard's target then, which it would not under an alert that stayed; a test that
is run again must pass on its own, and a second failure fails the step. What the log cannot show
is why the simulator had not yet made the app the keyboard's target. For a held launch, it cannot
show why the requests were held, or exactly when the hold began, or which process sent the SIGTERM,
and it cannot tell an app that hangs at launch from a healthy one while they are held. Crash
reports are not collected in the job, and where the simulator writes them is not known;
runningboardd's exit lines stand in for them. A test run again must pass on its own.

Four commands, all used by scripts/ci-run-ui-tests.sh:

  ci_cancelled_taps.py stamp <times.tsv>
      Copy standard input to standard output unchanged. For every line in which xcodebuild says
      a test case started, passed, failed or was skipped, a test began on XCTest's clock, a test
      took a step of its own, a test failed an assertion, a test session started, or a session was summed
      up ("Executed N tests, with F failures"), append the time and the fact to <times.tsv>.
      Nothing it cannot write stops the copying.

  ci_cancelled_taps.py decide <times.tsv> <simulator-log> [--limit N]
      Print the failed tests that may be run once more, one "Target/Class/test" per line, and
      exit 0. That is only when the run is fully accounted for and EVERY failed test failed on
      the wait right after a tap the simulator cancelled, right after a key chord it did not
      deliver in either of the two ways above, or on a launch it never registered in time. At
      most N taps and chords together (3 unless --limit says), and at most six launches, all
      from one hold. Otherwise print nothing, say why on standard error, and exit 1. A failure
      without that evidence is a failure. The simulator log holds every kind of line.

  ci_cancelled_taps.py confirm <times.tsv> <Target/Class/test>
      Exit 0 only when <times.tsv> shows one session in which exactly that one test ran and
      passed, with no failure and no skip. Otherwise say why on standard error and exit 1.

  ci_cancelled_taps.py census <simulator-log>
      Print one "SETTING launch-hold: read yes|no (...)" line: how many launches of the app had
      both testmanagerd's request and runningboardd's line for it, the longest time between
      them, and how many of the app's processes runningboardd logged as tracked, ready and
      ended by SIGTERM; or why the log could not show that. Always exit 0.
"""
from __future__ import annotations

import re
import sys
import time

CASE = re.compile(r"Test Case '-\[(\w+)\.(\w+) (\w+)\]' (started|passed|failed|skipped)\b"
                  r"(?: \((\d+(?:\.\d+)?) seconds\))?")
SESSION = re.compile(r"Test Suite 'Selected tests' started\b")
EXECUTED = re.compile(r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures? \((\d+) unexpected\)")
# XCTest's activity log: "t = N.NNs ", then the step. The parts of a step are indented four more
# spaces for each level. A test's own steps are at its own level, and the line right after its
# "Set Up" is at that level. That is one space after "t = N.NNs" in a test that follows no failure.
# After a failure inside a step (a launch that timed out, run 47971579115 shard 5), XCTest leaves
# that step open, and every later test in the session writes its steps further in, while "Set Up",
# "Tear Down" and "Added attachment named ..." stay one space in. Those three are steps at any level.
BEGIN = re.compile(r"\bt =\s+\d+(?:\.\d+)?s Start Test at (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d(?:\.\d+)?)")
STEP = re.compile(r"^\s*t =\s+(\d+(?:\.\d+)?)s( +)(\S[^\t\r\n]*)")
LEFT = ("Set Up", "Tear Down", "Added attachment named ")
ERROR = re.compile(r": error: -\[(\w+)\.(\w+) (\w+)\] : ([^\t\r\n]*)")
# A log line from `log stream --style compact`: local time, then the process. The stream's own
# header quotes the filter and names both words, but it does not start with a time.
EVENT = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)(\.\d+)?\S*\s.*\bbackboardd\[\d+.*unknown digitizer")
DEFAULT_LIMIT = 3
# How far before a Tap step's own time the error may fall. In run 45119132156 it fell 0.19 s
# before one tap and 0.45 s after another.
BEFORE_TAP = 1.0
# How far after the next step began it may still fall.
AFTER_NEXT = 0.5
# How soon after a chord the system's own table took the app's first registration must follow. Observed:
# 0.33 s and 0.47 s in run 45573322329; after a bare key 0.2 to 0.7 s.
REGISTERED_WITHIN = 1.0
# A first failure that says any of these is the app's or the runner's, never a lost tap. A launch that
# timed out ("Failed to get background assertion ...") is never a lost tap or chord either: only the
# held-launch rule may run it again, on its own proof.
NOT_A_LOST_TAP = ("crash", "launch", "terminate", "lost connection", "not running", "exception",
                  "unexpected", "signal", "background assertion")
# Lines XCTest writes among a test's steps that are its own notices, not steps the test took. The
# second is what it says after waiting 60 s for the app's animations to finish, which can happen
# inside a tap: the tap is still the step, and the wait after it is still the next one.
NOT_A_STEP = ("Collecting debug information", "App animations complete notification not received")
# The tests' own waitForExistence looks once and then, if nothing is there, waits (BYR-2018).
LOOK = re.compile(r"^Checking existence of `(.*)$")
WAIT_FOR = re.compile(r"^Waiting \d+(?:\.\d+)?s for (.*)$")
# How much of a step `stamp` keeps.
STEP_WIDTH = 120
# Any line of that log that names backboardd, with the message after the subsystem. A message
# can span lines; in compact style only its first line carries a time.
STAMPED = re.compile(r"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d")
KEY_LINE = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)(\.\d+)?\S*\s+\S+\s+backboardd\[\d+:[0-9a-fA-F]+\]\s+"
                      r"(?:\[[^\]\s]*\]\s+)?(\S.*)$")
# What backboardd says about a key, as logged in runs 45133610900 and 45148171838.
CONNECTED = re.compile(r"^Connection added: IOHIDEventSystemConnection\b.*?\bpid:(\d+) process:Thorbis\s")
MATCHING = re.compile(r"^KCMD: .*?\bin pid:(\d+)\b")
# A chord matched in a process's own keyboardFocus table, as logged in run 45573322329 for SpringBoard.
TAKEN = re.compile(r"^KCMD: match in pid:(\d+) keyboardFocus$")
MISSED = re.compile(r"^cache miss for Keyboard event\b")
ROUTED = re.compile(r"^sequence starting with Keyboard event: ")
ROUTED_TO = re.compile(r"\bpid: (\d+);")
REGISTERED = re.compile(r"^new key command registrations for pid:(\d+) environment: (\w+); [^\n]*keyCommands: \{\n(.*)\n\}\s*$",
                        re.S)
REGISTERED_GROUP = re.compile(r"^\s*([a-z|]+): \((.*)\),?\s*$")
REGISTERED_KEY = re.compile(r'\(\w+:\w+\)|"[^"]*"|[^\s,()"]+')
# XCTest's own step for typeKey(_:modifierFlags:), and its modifier bits as backboardd names them.
CHORD = re.compile(r"^Type '(.)' key with modifiers '[^']*' \(0x([0-9a-fA-F]+)\)$")
MODIFIERS = {0x02: "shft", 0x04: "ctrl", 0x08: "opt", 0x10: "cmd"}
# Any registration of the system's own overlay table, whether or not REGISTERED can read the rest of it.
OVERLAY_ANY = re.compile(r"^new key command registrations for pid:(\d+) environment: systemKeyCommandOverlay\b")
# How long XCTest's own "Waiting 4.0s for ..." step may wait.
WAIT_TIME = re.compile(r"^Waiting (\d+(?:\.\d+)?)s ")
# XCTest's error when testmanagerd's request for the app it launched got no answer in time.
LAUNCH_TIMEOUT = re.compile(r"^Failed to get background assertion for target app with pid (\d+): "
                            r"Timed out while acquiring background assertion\.?$")
OPEN = re.compile(r"^Open (\S+)$")
# How long XCTest waits for that answer: "Creating future for 'acquiring background assertion' with
# timeout 10.00" in the runner's log of run 47971579115.
ASSERTION_WAIT = 10.0
# The held requests of one hold reach runningboardd together: within 15 ms of each other in run
# 47971579115 (four requests, 03:31:22.525 to .540).
TOGETHER = 1.0
# At most this many tests of one shard may be run again for one hold. Run 47971579115 had four.
LAUNCH_LIMIT = 6
# The app whose launches the census counts. The stream's filter names the same bundle.
APP_BUNDLE = "com.thorbis.field"


def stamp(times_path: str) -> int:
    """Copy stdin to stdout; note each test fact with the time it was read."""
    try:
        times = open(times_path, "a", encoding="utf-8")
    except OSError:
        times = None

    def note(kind: str, value: str) -> None:
        nonlocal times
        if times is None:
            return
        try:
            times.write(f"{time.time():.3f}\t{kind}\t{value}\n")
            times.flush()
        except OSError:
            times = None

    out = sys.stdout.buffer
    # The current test's own level, as the number of spaces after "t = N.NNs": one, unless the line
    # right after its "Set Up" says otherwise. A line after its "Tear Down" never changes it.
    level = 1
    after_set_up = False
    for raw in sys.stdin.buffer:
        try:
            out.write(raw)
            out.flush()
        except BrokenPipeError:
            return 0
        line = raw.decode("utf-8", errors="replace")
        match = CASE.search(line)
        if match:
            module, klass, name, what, took = match.groups()
            note(what, f"{module}/{klass}/{name}" + (f" {took}" if took and what != "started" else ""))
            level, after_set_up = 1, False
            continue
        match = BEGIN.search(line)
        if match:
            note("begin", match.group(1))
            continue
        match = STEP.search(line)
        if match:
            offset, spaces, text = match.group(1), len(match.group(2)), match.group(3)
            if spaces == 1 and text.startswith(LEFT):
                if text == "Set Up" or text == "Tear Down":
                    after_set_up = text == "Set Up"
                note("step", f"{offset} {text[:STEP_WIDTH]}")
            elif after_set_up or spaces == level:
                level, after_set_up = spaces, False
                note("step", f"{offset} {text[:STEP_WIDTH]}")
            continue
        match = ERROR.search(line)
        if match:
            module, klass, name, message = match.groups()
            note("error", f"{module}/{klass}/{name} {message[:300]}")
            continue
        if SESSION.search(line):
            note("session", "started")
            continue
        match = EXECUTED.search(line)
        if match:
            note("executed", f"{match.group(1)} {match.group(3)} {match.group(4)}")
    return 0


def read_times(path: str):
    """The facts `stamp` wrote, as (time, kind, value), oldest first."""
    rows = []
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 3:
                raise ValueError(f"not a line this tool wrote: {line!r}")
            rows.append((float(parts[0]), parts[1], parts[2]))
    return rows


def local_seconds(text: str) -> float:
    """"2026-11-23 06:20:25.002" in this machine's local time, as seconds since the epoch."""
    whole, _, fraction = text.partition(".")
    return time.mktime(time.strptime(whole, "%Y-%m-%d %H:%M:%S")) + (float("0." + fraction) if fraction else 0.0)


def read_events(path: str):
    """When backboardd logged the error, as seconds since the epoch, oldest first."""
    events = []
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            match = EVENT.match(line)
            if not match:
                continue
            whole = time.mktime(time.strptime(match.group(1), "%Y-%m-%d %H:%M:%S"))
            events.append(whole + float(match.group(2) or 0))
    return sorted(events)


def read_keys(path: str):
    """What backboardd said about keys and the app, as (seconds since the epoch, message), oldest
    first. A message's later lines are joined to its first with newlines."""
    records = []
    current = None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.rstrip("\r\n")
            if STAMPED.match(line):
                match = KEY_LINE.match(line)
                current = None
                if match and "unknown digitizer" not in match.group(3):
                    whole = time.mktime(time.strptime(match.group(1), "%Y-%m-%d %H:%M:%S"))
                    current = [whole + float(match.group(2) or 0), match.group(3)]
                    records.append(current)
            elif current is not None:
                current[1] += "\n" + line
    # By time alone: lines logged in the same millisecond keep the order backboardd logged them in.
    return sorted(((at, text) for at, text in records), key=lambda record: record[0])


def key_commands(text: str):
    """A registration's pid, environment and {modifier set: keys}, or None if it is not one."""
    match = REGISTERED.match(text)
    if not match:
        return None
    groups = {}
    for line in match.group(3).split("\n"):
        group = REGISTERED_GROUP.match(line)
        if not group:
            return None
        keys = set(REGISTERED_KEY.findall(group.group(2)))
        groups[frozenset(group.group(1).split("|"))] = keys
    return int(match.group(1)), match.group(2), groups


def clock(seconds: float) -> str:
    return time.strftime("%H:%M:%S", time.localtime(seconds)) + f".{int(round(seconds % 1 * 1000)) % 1000:03d}"


class Refused(Exception):
    """The run cannot be accounted for; nothing is run again."""


def read_run(rows):
    """Every test of the one session: [{name, outcome, began, took, steps, first_error}]."""
    sessions = sum(1 for _, kind, _ in rows if kind == "session")
    if sessions != 1:
        raise Refused(f"The test session started {sessions} times, not once (no start seen, or the "
                      "runner was restarted after a crash).")
    tests = []
    running = None
    for _, kind, value in rows:
        if kind == "started":
            if running is not None:
                raise Refused(f"{running['name']} started and never finished.")
            running = {"name": value, "outcome": None, "began": [], "took": None, "steps": [],
                       "first_error": None, "steps_before_error": None, "errors": 0}
        elif kind in ("passed", "failed", "skipped"):
            name, _, took = value.partition(" ")
            if running is None or running["name"] != name:
                raise Refused(f"{name} {kind} without having started.")
            running["outcome"] = kind
            running["took"] = float(took) if took else None
            tests.append(running)
            running = None
        elif running is None:
            continue
        elif kind == "begin":
            running["began"].append(value)
        elif kind == "step":
            offset, _, text = value.partition(" ")
            running["steps"].append((float(offset), text))
        elif kind == "error":
            name, _, message = value.partition(" ")
            if name == running["name"]:
                running["errors"] += 1
            if name == running["name"] and running["first_error"] is None:
                running["first_error"] = message
                running["steps_before_error"] = list(running["steps"])
    if running is not None:
        raise Refused(f"{running['name']} started and never finished.")

    summaries = [value for _, kind, value in rows if kind == "executed"]
    if not summaries:
        raise Refused("xcodebuild never summed the session up.")
    parts = summaries[-1].split()
    if len(parts) != 3:
        raise Refused(f"xcodebuild's summary could not be read ({summaries[-1]!r}).")
    executed, failures, unexpected = (int(part) for part in parts)
    # xcodebuild counts failure records, not failed tests: a test that fails a wait and then a
    # later step counts twice. Compare it with the error lines recorded under the tests.
    recorded = sum(test["errors"] for test in tests)
    if executed != len(tests) or failures != recorded:
        raise Refused(f"xcodebuild counted {executed} tests and {failures} failures; the log shows "
                      f"{len(tests)} and {recorded}.")
    if unexpected:
        raise Refused(f"xcodebuild counted {unexpected} unexpected failures (a crash or a thrown "
                      "error, not a failed wait).")
    return tests


def looked_before(look, wait):
    """Whether `look` checks for the very element that `wait` then waits for."""
    looked, waited = LOOK.match(look), WAIT_FOR.match(wait)
    if not looked or not waited:
        return False
    # `stamp` keeps the first STEP_WIDTH characters of a step, so a long name may be cut short in one
    # line or both. What is left of it must agree.
    seen, awaited = looked.group(1).removesuffix("`"), waited.group(1).removesuffix(" to exist")
    if STEP_WIDTH in (len(look), len(wait)):
        kept = min(len(seen), len(awaited))
        return seen[:kept] == awaited[:kept]
    return seen == awaited


def own_steps(test):
    """The test's steps before its first failure, when each began, and XCTest's notices after each. A
    look at an element right before the wait for it is the start of that wait, not a step of its own."""
    steps, starts, notices = [], [], []
    for at, text in test["steps_before_error"] or ():
        if text.startswith(NOT_A_STEP):
            if notices:
                notices[-1].append((at, text))
            continue
        start = at
        if steps and looked_before(steps[-1][1], text):
            start = steps.pop()[0]
            starts.pop()
            notices.pop()
        steps.append((at, text))
        starts.append(start)
        notices.append([])
    return steps, starts, notices


def lost_tap(test, events):
    """When the simulator cancelled the tap this test failed on, or a reason it did not."""
    name = test["name"]
    if len(test["began"]) != 1 or test["took"] is None:
        return None, f"{name}: XCTest's own start time or duration is missing. This failure stands."
    began = local_seconds(test["began"][0])
    finished = began + test["took"]
    message = test["first_error"]
    if message is None:
        return None, f"{name}: no failure message from XCTest was seen. This failure stands."
    if any(word in message.lower() for word in NOT_A_LOST_TAP):
        return None, f"{name}: its first failure is not a wait ({message[:160]}). This failure stands."
    steps, starts, _ = own_steps(test)
    if len(steps) < 2:
        return None, f"{name}: fewer than two steps came before its first failure. This failure stands."
    (tapped_at, tap), (_, wait), waited_at = steps[-2], steps[-1], starts[-1]
    if not (tap.startswith("Tap ") or tap.startswith("Double tap ")) or not wait.startswith("Waiting "):
        return None, (f"{name}: it did not fail on the wait right after a tap (its last two steps: "
                      f"{tap[:80]!r}, {wait[:80]!r}). This failure stands.")
    low = max(began, began + tapped_at - BEFORE_TAP)
    high = min(finished, began + waited_at + AFTER_NEXT)
    inside = [event for event in events if low <= event <= high]
    if not inside:
        return None, (f"{name}: no cancelled tap in the simulator's log at its last tap ({clock(low)} "
                      f"to {clock(high)}). This failure stands.")
    return inside[0], (f"{name}: the simulator cancelled the tap at t = {tapped_at:.2f}s ({tap[:80]}) at "
                       f"{clock(inside[0])} (backboardd logged \"unknown digitizer\"), and the test "
                       f"failed on the wait that came next.")


def chord_shaped(steps):
    """Whether the test failed on the wait after a chord."""
    return len(steps) >= 2 and CHORD.match(steps[-2][1]) is not None and steps[-1][1].startswith("Waiting ")


def lost_chord(test, keys):
    """When the simulator sent the chord this test failed on to the app as a bare key, or let the system's
    own key commands take it, or a reason it did neither."""
    name = test["name"]
    if len(test["began"]) != 1 or test["took"] is None:
        return None, f"{name}: XCTest's own start time or duration is missing. This failure stands."
    began = local_seconds(test["began"][0])
    finished = began + test["took"]
    message = test["first_error"]
    if message is None:
        return None, f"{name}: no failure message from XCTest was seen. This failure stands."
    if any(word in message.lower() for word in NOT_A_LOST_TAP):
        return None, f"{name}: its first failure is not a wait ({message[:160]}). This failure stands."
    steps, starts, notices = own_steps(test)
    if not chord_shaped(steps):
        return None, f"{name}: it did not fail on the wait right after a key chord. This failure stands."
    last_at, last_chord = steps[-2]
    key, mask = CHORD.match(last_chord).groups()
    bits = int(mask, 16)
    pressed = frozenset(word for bit, word in MODIFIERS.items() if bits & bit)
    if "cmd" not in pressed or bits & ~sum(MODIFIERS):
        return None, f"{name}: its last chord ({last_chord[:80]}) is not a ⌘ key command. This failure stands."

    apps = [(at, int(CONNECTED.match(text).group(1))) for at, text in keys
            if began <= at <= finished and CONNECTED.match(text)]
    if len(apps) != 1:
        return None, (f"{name}: backboardd logged {len(apps)} connections from the app while it ran, not one, "
                      "so the app's pid is not known. This failure stands.")
    connected, app = apps[0]
    chords = [(index, at, text) for index, (at, text) in enumerate(steps[:-1]) if CHORD.match(text)]
    if connected >= began + chords[0][1]:
        return None, f"{name}: the app connected to backboardd only after its first chord. This failure stands."
    launches = {int(CONNECTED.match(text).group(1)) for _, text in keys if CONNECTED.match(text)}

    def tables(pid, environment, when):
        """`pid`'s registrations for `environment` logged at or before `when`, parsed."""
        return [key_commands(text) for at, text in keys if at <= when and REGISTERED.match(text)
                and REGISTERED.match(text).groups()[:2] == (str(pid), environment)]

    def holds(pid, when):
        """Whether `pid`'s last keyboardFocus registration before `when` lists the pressed chord."""
        found = tables(pid, "keyboardFocus", when)
        listed = found[-1][2].get(pressed, set()) if found and found[-1] is not None else set()
        return key in listed or f'"{key}"' in listed

    def system(pid, position, inside):
        """Whether the match at `inside[position]` is in the system's own table: `pid` registered the
        system key command overlay, and backboardd refused the chord in that overlay, in that very pid,
        in the record just before the match and at the same instant."""
        if not position or not tables(pid, "systemKeyCommandOverlay", inside[position][0]):
            return False
        when, line = inside[position - 1]
        return when == inside[position][0] and line == f"KCMD: no match in pid:{pid} systemKeyCommandOverlay"

    sent = taker = None
    forms = set()
    for index, at, text in chords:
        if CHORD.match(text).groups() != (key, mask):
            return None, (f"{name}: it pressed more than one chord ({text[:60]!r} and {last_chord[:60]!r}). "
                          "This failure stands.")
        low = max(began, began + at - BEFORE_TAP)
        high = min(finished, began + starts[index + 1] + AFTER_NEXT)
        inside = [(when, line) for when, line in keys if low <= when <= high]
        missed = [when for when, line in inside if MISSED.match(line)]
        routed = [(when, ROUTED_TO.findall(line)) for when, line in inside if ROUTED.match(line)]
        if any(pids != [str(app)] for _, pids in routed):
            return None, (f"{name}: at t = {at:.2f}s backboardd sent a key to another process than the app "
                          f"(pid {app}). This failure stands.")
        bare = [when for when, _ in routed if missed and missed[0] <= when]
        # The second form: matched in the system's own keyboardFocus table, one that holds this chord, with
        # nothing sent to the app. Each chord needs its own match, later than the last chord's, in the same pid.
        taken = [(when, int(TAKEN.match(line).group(1))) for position, (when, line) in enumerate(inside)
                 if TAKEN.match(line) and int(TAKEN.match(line).group(1)) not in launches | {app}
                 and (sent is None or when > sent) and (taker is None or int(TAKEN.match(line).group(1)) == taker)
                 and holds(int(TAKEN.match(line).group(1)), when)
                 and system(int(TAKEN.match(line).group(1)), position, inside)]
        if bare:
            sent = bare[-1]
            forms.add("bare")
        elif taken and not routed:
            sent, taker = taken[-1]
            forms.add("taken")
        else:
            return None, (f"{name}: no chord the simulator failed to deliver at t = {at:.2f}s ({clock(low)} to "
                          f"{clock(high)}): backboardd did not log a cache miss and a bare key to the app. "
                          "This failure stands.")
        if len(forms) > 1:
            return None, (f"{name}: at t = {at:.2f}s its chords had taken both routes, a bare key to the app and "
                          "a match in the system's own table, which no lost chord shows. This failure stands.")
    matched = [when for when, line in keys if began <= when <= finished + AFTER_NEXT
               and MATCHING.match(line) and int(MATCHING.match(line).group(1)) == app]
    if matched:
        return None, (f"{name}: backboardd matched a key command against the app (pid {app}) at "
                      f"{clock(matched[0])}, so a chord reached it. This failure stands.")
    registrations = [(when, key_commands(line)) for when, line in keys
                     if REGISTERED.match(line) and int(REGISTERED.match(line).group(1)) == app]
    early = [when for when, _ in registrations if when <= sent]
    if early:
        return None, (f"{name}: the app (pid {app}) had registered its key commands at {clock(early[0])}, "
                      "before its last chord. This failure stands.")
    later = [(when, parsed) for when, parsed in registrations if sent < when <= finished]
    if not later or later[0][1] is None:
        return None, (f"{name}: the app (pid {app}) registered no key commands that could be read after its "
                      "last chord, so nothing shows it declares that chord. This failure stands.")
    registered_at, (_, environment, groups) = later[0]
    listed = groups.get(pressed, set())
    if environment != "keyboardFocus" or (key not in listed and f'"{key}"' not in listed):
        return None, (f"{name}: the key commands the app (pid {app}) registered at {clock(registered_at)} do not "
                      f"include {last_chord[5:40]!r}. This failure stands.")
    def ran_out(position, timed):
        """Whether steps[position] is a "Waiting <N>s" step after which, before the next step, XCTest wrote its
        "Collecting debug information" notice no sooner than the wait began, and if `timed`, at least N s after it."""
        waited_at, wait = steps[position]
        timeout = WAIT_TIME.match(wait)
        least = float(timeout.group(1)) if timeout and timed else 0.0
        return timeout is not None and any(text.startswith(NOT_A_STEP[0]) and round(when - waited_at, 2) >= least
                                           for when, text in notices[position])

    # The wait after the last chord ran out, in the second form no sooner than the wait's own time after it began.
    if not ran_out(len(steps) - 1, forms == {"taken"}):
        return None, (f"{name}: XCTest's record does not show that its last wait ({steps[-1][1][:60]!r}) ran out, so "
                      "the test may have failed on something else. This failure stands.")
    if forms == {"taken"}:
        # So did the wait after every earlier chord: a wait that passed shows that its chord did its job.
        for index, at, _ in chords:
            if not ran_out(index + 1, True):
                return None, (f"{name}: XCTest's record does not show that the wait after its chord at t = {at:.2f}s "
                              "ran out, so that chord may have reached the app. This failure stands.")
        systems = sorted({int(OVERLAY_ANY.match(line).group(1)) for _, line in keys if OVERLAY_ANY.match(line)})
        if systems != [taker]:
            return None, (f"{name}: more than one process registered the system's own key commands (pids "
                          f"{', '.join(map(str, systems))}), so pid {taker} is not known to be SpringBoard. "
                          "This failure stands.")
        first = began + chords[0][1] - BEFORE_TAP
        refused = [when for when, line in keys if began <= when <= finished
                   and line == f"KCMD: no match in pid:{taker} keyboardFocus"]
        if refused:
            return None, (f"{name}: backboardd also found no command for a key in the table of pid {taker} at "
                          f"{clock(refused[0])}, while the test ran. This failure stands.")
        handed = [when for when, line in keys if first <= when <= finished and ROUTED.match(line)]
        if handed:
            return None, (f"{name}: backboardd sent a key on at {clock(handed[0])}, after the test's first chord, "
                          "so not every key of the test was taken. This failure stands.")
        if registered_at - sent > REGISTERED_WITHIN:
            return None, (f"{name}: the app (pid {app}) registered its key commands at {clock(registered_at)}, "
                          f"more than {REGISTERED_WITHIN:.1f} s after its last chord was taken at {clock(sent)}. "
                          "This failure stands.")
        return sent, (f"{name}: the simulator did not deliver the key chord it failed on: at t = {last_at:.2f}s "
                      f"({last_chord[:60]}) backboardd matched it in the system's own key commands (pid {taker}), "
                      f"not the app's (pid {app}), at {clock(sent)}, and sent the app nothing, as it did for every "
                      "chord of the test, before the app had registered any key commands; the app registered "
                      f"that chord at {clock(registered_at)}, and the test failed on the wait that came next.")
    return sent, (f"{name}: the simulator did not deliver the key chord it failed on: at t = {last_at:.2f}s "
                  f"({last_chord[:60]}) backboardd sent the app (pid {app}) the bare key at {clock(sent)}, as it "
                  f"did for every chord of the test, before the app had registered any key commands; the app "
                  f"registered that chord at {clock(registered_at)}, and the test failed on the wait that "
                  "came next.")


# A line from testmanagerd or runningboardd in the stream (compact style). The subsystem bracket is
# optional; the message rules below search the rest of the line, so an unexpected bracket costs nothing.
DAEMON_LINE = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)(\.\d+)?\S*\s+\S+\s+(testmanagerd|runningboardd)"
                         r"\[\d+:[0-9a-fA-F]+\]\s+(.*)$")
ASKED = re.compile(r"\bCreated process assertion for pid (\d+): .*\bwaiting for response from assertiond\b")
GRANTED = re.compile(r"\bAcquiring assertion targeting (?:(\d+)|\[[^\]\s]*:(\d+)\]) from originator "
                     r"\[osservice<com\.apple\.testmanagerd>:\d+\]")
APP = r"\[app<([^<>\s]+?)\(\(null\)\)>:(\d+)\]"
TRACKED = re.compile(r"\bNow tracking process: " + APP)
READY = re.compile(r"\bSetting client for " + APP + r" as ready\b")
REMOVED = re.compile(r"\bRemoving process: " + APP)
EXITED = re.compile(r"\bthat process " + APP + r" exited with context ")
SIGTERM = "code:SIGTERM(15)"
APP_IN_TARGET = re.compile(APP)


def read_launches(path: str):
    """What testmanagerd and runningboardd said about app launches, as one dict of lists of
    (seconds, ...) records. A message's later lines are joined to its first."""
    records = []
    current = None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.rstrip("\r\n")
            if STAMPED.match(line):
                current = None
                match = DAEMON_LINE.match(line)
                if match:
                    whole = time.mktime(time.strptime(match.group(1), "%Y-%m-%d %H:%M:%S"))
                    current = [whole + float(match.group(2) or 0), match.group(3), match.group(4)]
                    records.append(current)
            elif current is not None:
                current[2] += "\n" + line
    facts = {"asked": [], "granted": [], "tracked": [], "ready": [], "ended": []}
    for at, process, text in sorted(records, key=lambda record: record[0]):
        first = text.split("\n", 1)[0]
        if process == "testmanagerd":
            match = ASKED.search(first)
            if match:
                facts["asked"].append((at, int(match.group(1))))
            continue
        match = GRANTED.search(first)
        if match:
            target = int(match.group(1) or match.group(2))
            app = APP_IN_TARGET.search(first.split(" from originator ", 1)[0])
            facts["granted"].append((at, target, app.group(1) if app else None))
            continue
        for kind, rule in (("tracked", TRACKED), ("ready", READY)):
            match = rule.search(first)
            if match:
                facts[kind].append((at, int(match.group(2)), match.group(1)))
                break
        else:
            match = REMOVED.search(first)
            if match:
                facts["ended"].append((at, int(match.group(2)), match.group(1), "removed", None))
                continue
            match = EXITED.search(first)
            if match:
                facts["ended"].append((at, int(match.group(2)), match.group(1), "exited", SIGTERM in text))
    return facts


def launch_shaped(test):
    match = LAUNCH_TIMEOUT.match(test["first_error"] or "")
    return int(match.group(1)) if match else None


def held_launch(test, facts):
    name = test["name"]
    pid = launch_shaped(test)
    if len(test["began"]) != 1 or test["took"] is None:
        return None, f"{name}: XCTest's own start time or duration is missing. This failure stands."
    if test["errors"] != 1:
        return None, (f"{name}: it failed {test['errors']} times, so the launch is not all that went wrong. "
                      "This failure stands.")
    steps = [text for _, text in test["steps_before_error"] if not text.startswith(NOT_A_STEP)]
    if len(steps) != 2 or steps[0] != "Set Up" or not OPEN.match(steps[1]):
        return None, (f"{name}: its steps before the failure were not just Set Up and opening the app "
                      f"({', '.join(repr(step[:60]) for step in steps[:4])}). This failure stands.")
    app = OPEN.match(steps[1]).group(1)
    began = local_seconds(test["began"][0])
    ended = began + test["took"]
    after = test["steps"][len(test["steps_before_error"]):]
    tear = [offset for offset, text in after if text == "Tear Down"]
    if not tear:
        return None, (f"{name}: XCTest's record shows no Tear Down step after the failure, so when it gave up "
                      "is not known. This failure stands.")
    gave_up = began + tear[0]
    if not any(facts[kind] for kind in facts):
        return None, (f"{name}: the simulator's log holds no launch lines from testmanagerd or runningboardd, so "
                      "nothing shows the launch was held. This failure stands.")
    asked = [at for at, who in facts["asked"] if who == pid and began - 1.0 <= at <= ended]
    if len(asked) != 1:
        return None, (f"{name}: the simulator's log shows {len(asked)} requests from testmanagerd for the app "
                      f"(pid {pid}) while the test ran, not one. This failure stands.")
    asked = asked[0]
    if asked > gave_up:
        return None, (f"{name}: testmanagerd's request for the app (pid {pid}) came at {clock(asked)}, after XCTest "
                      f"gave up at {clock(gave_up)}, so it is not the request the test waited on. This failure stands.")
    tracked = [at for at, who, bundle in facts["tracked"]
               if who == pid and bundle == app and began - 1.0 <= at <= asked]
    if not tracked:
        return None, (f"{name}: the simulator's log does not show runningboardd starting to track pid {pid} as "
                      f"{app} after the test began and before the request. This failure stands.")
    start = tracked[-1]
    # Only this process's lines count: from its own tracked line up to the next process with the same pid.
    until = min((at for at, who, _ in facts["tracked"] if who == pid and at > start), default=float("inf"))

    def mine(at):
        return start <= at < until

    seen = sorted(at for at, target, _ in facts["granted"] if target == pid and mine(at))
    if not seen:
        return None, (f"{name}: runningboardd never logged testmanagerd's request for the app (pid {pid}), so "
                      "the log cannot show that it was held and not lost. This failure stands.")
    if seen[0] <= ended:
        return None, (f"{name}: runningboardd logged testmanagerd's request for the app (pid {pid}) at "
                      f"{clock(seen[0])}, before the test ended at {clock(ended)}. This failure stands.")
    ready = [at for at, who, bundle in facts["ready"] if who == pid and bundle == app and mine(at)]
    if not ready or ready[0] > asked + ASSERTION_WAIT:
        return None, (f"{name}: runningboardd did not mark the app (pid {pid}) ready before XCTest stopped "
                      f"waiting at {clock(asked + ASSERTION_WAIT)}. This failure stands.")
    endings = [(at, kind, sigterm) for at, who, _, kind, sigterm in facts["ended"] if who == pid and mine(at)]
    early = [at for at, _, _ in endings if at < gave_up]
    if early:
        return None, (f"{name}: runningboardd logged the end of the app (pid {pid}) at {clock(early[0])}, before "
                      f"XCTest gave up at {clock(gave_up)}. This failure stands.")
    exits = [sigterm for _, kind, sigterm in endings if kind == "exited"]
    if not exits or not all(exits):
        return None, (f"{name}: runningboardd did not log the app (pid {pid}) ending only by SIGTERM after XCTest "
                      "gave up, so it may have crashed, exited or been killed by the system. This failure stands.")
    finish = min(at for at, kind, _ in endings if kind == "exited")
    return (seen[0], asked, start), (f"{name}: the launch was never registered in time: testmanagerd asked for the app "
                     f"(pid {pid}) at {clock(asked)}, and runningboardd first logged that request at "
                     f"{clock(seen[0])}, after the test had ended at {clock(ended)}. runningboardd had the app's "
                     f"process ready at {clock(ready[0])}, and it ran until runningboardd logged its end at "
                     f"{clock(finish)} with SIGTERM, after XCTest gave up at {clock(gave_up)}.")


def one_hold(held, facts):
    seen = [at for _, _, at, _, _ in held]
    if max(seen) - min(seen) > TOGETHER:
        return (f"The held launch requests reached runningboardd at {clock(min(seen))} and {clock(max(seen))}, "
                f"more than {TOGETHER:.1f} s apart, so they were not held together.")
    pids = {pid for _, pid, _, _, _ in held}
    first_ask = min(asked for _, _, _, asked, _ in held)
    # The held requests waited up to and including the instant runningboardd first logged one of them. A line
    # of another process at that very instant cannot be put before or after it, so it counts as while they waited.
    through = [(at, target) for at, target, _ in facts["granted"]
               if first_ask <= at <= min(seen) and target not in pids]
    if through:
        return (f"runningboardd took a request from testmanagerd for pid {through[0][1]} at {clock(through[0][0])}, "
                "while the held requests waited, so it was not one hold of every request.")
    # A request or a launch of the app that the log shows while the held requests waited, with no line of
    # runningboardd taking it, may be one whose line was lost; then the log cannot show one hold of every request.
    # Both are read from runningboardd's tracked line of the first held app on.
    first_tracked = min(tracked for _, _, _, _, tracked in held)
    own_asks = {(asked, pid) for _, pid, _, asked, _ in held}
    waited = [(at, who) for at, who in facts["asked"] if first_tracked <= at <= min(seen) and (at, who) not in own_asks]
    if waited:
        return (f"testmanagerd asked for pid {waited[0][1]} at {clock(waited[0][0])}, while the held requests waited, "
                "and that request was not held with them, so it was not one hold of every request.")
    own_tracked = {(tracked, pid) for _, pid, _, _, tracked in held}
    launched = [(at, who) for at, who, _ in facts["tracked"]
                if first_tracked <= at <= min(seen) and (at, who) not in own_tracked]
    if launched:
        return (f"runningboardd started tracking pid {launched[0][1]} at {clock(launched[0][0])}, while the held "
                "requests waited, and that launch was not held with them, so it was not one hold of every request.")
    # A ready or end line of a process that is not one of the held ones (another pid, or a held pid before its own
    # tracked line) while they waited: that process's other lines may have been lost.
    own = {pid: tracked for _, pid, _, _, tracked in held}
    unknown = sorted((record[0], record[1]) for kind in ("ready", "ended") for record in facts[kind]
                     if first_tracked <= record[0] <= min(seen) and (record[1] not in own or record[0] < own[record[1]]))
    # A held app ends with one Removing line and one exit line. A ready line of its pid after its first end line,
    # or a second Removing or exit line, belongs to a later process with that pid.
    for pid, tracked in own.items():
        ends = set()
        its = [(record[0], "ready") for record in facts["ready"] if record[1] == pid]
        its += [(record[0], record[3]) for record in facts["ended"] if record[1] == pid]
        for at, what in sorted(line for line in its if tracked <= line[0] <= min(seen)):
            if (what == "ready" and ends) or what in ends:
                unknown.append((at, pid))
            elif what != "ready":
                ends.add(what)
    unknown.sort()
    if unknown:
        return (f"runningboardd logged pid {unknown[0][1]} at {clock(unknown[0][0])}, while the held requests waited, "
                "and that process was not one of theirs, so it was not one hold of every request.")
    before = [at for at, _, _ in facts["granted"] if at < first_ask]
    if not before:
        return ("The log shows no request from testmanagerd that went through before the hold, so when it began "
                "is not known.")
    start = max(before)
    first_spawn = min(tracked for _, _, _, _, tracked in held)
    if start >= first_spawn:
        return (f"The last request from testmanagerd that went through came at {clock(start)}, after runningboardd "
                f"started tracking the first held app at {clock(first_spawn)}, so the app may have held the requests.")
    bundles = {bundle for at, who, bundle in facts["tracked"] if who in pids}

    def other(who, at):
        # A held pid's lines before its own tracked line belong to an earlier process with that pid.
        return who not in own or at < own[who]

    lines = {}
    for kind in ("tracked", "ready", "ended"):
        for record in facts[kind]:
            at, who, bundle = record[0], record[1], record[2]
            if bundle in bundles and other(who, at):
                lines.setdefault(who, []).append((at, kind))
    for target_at, target, bundle in facts["granted"]:
        if bundle in bundles and other(target, target_at):
            lines.setdefault(target, []).append((target_at, "granted"))
    for who, seen_lines in sorted(lines.items()):
        first = min(at for at, _ in seen_lines)
        gone = min((at for at, kind in seen_lines if kind == "ended"), default=None)
        if first < first_spawn and (gone is None or gone > start):
            return (f"A copy of the app (pid {who}) was running after {clock(start)}, the last time a request from "
                    "testmanagerd went through, so the app may have held the requests.")
    return None


def census(path: str) -> str:
    head = "SETTING launch-hold: read"
    try:
        try:
            with open(path, encoding="utf-8", errors="replace") as handle:
                empty = not handle.read(1)
        except OSError:
            empty = True
        if empty:
            return f"{head} no (the log stream wrote nothing)"
        facts = read_launches(path)
        if not facts["asked"]:
            return f"{head} no (the log stream holds no request from testmanagerd)"
        apps = ({who for _, who, bundle in facts["tracked"] + facts["ready"] if bundle == APP_BUNDLE}
                | {who for _, who, bundle, _, _ in facts["ended"] if bundle == APP_BUNDLE}
                | {target for _, target, bundle in facts["granted"] if bundle == APP_BUNDLE})
        launches = [(at, who) for at, who in facts["asked"] if who in apps]
        if not facts["granted"]:
            return f"{head} no (testmanagerd asked {len(facts['asked'])} times and runningboardd logged none of them)"
        if not launches:
            return (f"{head} no (runningboardd named no launch of the app, so no request from testmanagerd can be "
                    "tied to one)")
        used = set()
        waits = []
        for at, who in launches:
            match = next((index for index, (when, target, _) in enumerate(facts["granted"])
                          if index not in used and target == who and when >= at - 1.0), None)
            if match is not None:
                used.add(match)
                waits.append((facts["granted"][match][0] - at, who))
        if not waits:
            return f"{head} no (testmanagerd asked {len(launches)} times and runningboardd logged none of them)"
        named = ({who for _, who, bundle in facts["tracked"] + facts["ready"] if bundle == APP_BUNDLE}
                 | {who for _, who, bundle, _, _ in facts["ended"] if bundle == APP_BUNDLE})
        tracked = {who for _, who, bundle in facts["tracked"] if bundle == APP_BUNDLE and who in named}
        ready = {who for _, who, bundle in facts["ready"] if bundle == APP_BUNDLE and who in named}
        exited = {who for _, who, bundle, kind, _ in facts["ended"]
                  if bundle == APP_BUNDLE and kind == "exited" and who in named}
        by_sigterm = {who for _, who, bundle, kind, sigterm in facts["ended"]
                      if bundle == APP_BUNDLE and kind == "exited" and sigterm and who in named}
        for word, found in (("tracked", tracked), ("ready", ready), ("exit", exited)):
            if not found:
                return (f"{head} no (runningboardd named launches of the app but logged no {word} line for them, so "
                        "a held launch could not qualify)")
        longest, pid = max(waits)
        over = sum(1 for wait, _ in waits if wait > ASSERTION_WAIT)
        return (f"{head} yes (app launches {len(launches)}, both lines {len(waits)}, longest {longest:.1f} s for pid "
                f"{pid}, over 10 s {over}, never logged {len(launches) - len(waits)}; of the app's pids "
                f"{len(named)}: tracked {len(tracked)}, ready {len(ready)}, ended by SIGTERM {len(by_sigterm)})")
    except Exception as problem:  # the census never fails a job
        return f"{head} no (the census could not run: {type(problem).__name__})"


def decide(rows, events, limit: int = DEFAULT_LIMIT, keys=(), launches=None, launch_limit: int = LAUNCH_LIMIT):
    """Return (tests to run once more, the reasons to print).

    The list is empty unless every failed test may be run again.
    """
    try:
        tests = read_run(rows)
    except Refused as problem:
        return [], [f"{problem} Nothing is run again."]
    failed = [test for test in tests if test["outcome"] == "failed"]
    if not failed:
        return [], ["No test case failed, so the failure is not a test's. Nothing is run again."]
    names = [test["name"] for test in failed]
    if len(set(names)) != len(names):
        return [], ["A test failed more than once in one session. Nothing is run again."]

    reasons = []
    without = 0
    held = []
    for test in failed:
        at, reason = lost_tap(test, events)
        if at is None and chord_shaped(own_steps(test)[0]):
            at, reason = lost_chord(test, keys)
        elif at is None and launch_shaped(test) is not None:
            if launches is None:
                reason = f"{test['name']}: the simulator's log was not read for launches. This failure stands."
            else:
                found, reason = held_launch(test, launches)
                at = found
                if found is not None:
                    held.append((test["name"], launch_shaped(test)) + found)
        reasons.append(reason)
        if at is None:
            without += 1
    if without:
        reasons.append("Not every failed test failed on a tap the simulator cancelled, a key chord it did not "
                       "deliver, or a launch that was never registered in time. Nothing is run again.")
        return [], reasons
    others = len(failed) - len(held)
    if others > limit:
        reasons.append(f"{others} tests had a cancelled tap or a lost key chord, more than the {limit} this "
                       "would run again. Nothing is run again.")
        return [], reasons
    if len(held) > launch_limit:
        reasons.append(f"{len(held)} tests failed on a launch that was never registered in time, more than the "
                       f"{launch_limit} this would run again. Nothing is run again.")
        return [], reasons
    if held:
        problem = one_hold(held, launches)
        if problem:
            reasons.append(f"{problem} Nothing is run again.")
            return [], reasons
    return names, reasons


def confirm(rows, name: str):
    """Return a reason the re-run of `name` does not count as passed, or None when it does."""
    try:
        tests = read_run(rows)
    except Refused as problem:
        return str(problem)
    outcomes = [(test["name"], test["outcome"]) for test in tests]
    if outcomes != [(name, "passed")]:
        return f"The re-run was to run {name} alone and see it pass; it ran {outcomes or 'nothing'}."
    if tests[0]["first_error"] is not None:
        return f"{name} passed but reported a failure ({tests[0]['first_error'][:160]})."
    return None


def main(argv) -> int:
    if len(argv) == 3 and argv[1] == "census":
        print(census(argv[2]))
        return 0
    if len(argv) == 3 and argv[1] == "stamp":
        return stamp(argv[2])
    if len(argv) == 4 and argv[1] == "confirm":
        try:
            rows = read_times(argv[2])
        except (OSError, ValueError) as problem:
            print(f"The re-run's times could not be read ({problem}).", file=sys.stderr)
            return 1
        problem = confirm(rows, argv[3])
        if problem:
            print(problem, file=sys.stderr)
            return 1
        return 0
    if len(argv) in (4, 6) and argv[1] == "decide":
        limit = DEFAULT_LIMIT
        if len(argv) == 6:
            if argv[4] != "--limit" or not argv[5].isdigit():
                print(__doc__, file=sys.stderr)
                return 2
            limit = int(argv[5])
        try:
            rows = read_times(argv[2])
            events = read_events(argv[3])
            keys = read_keys(argv[3])
            launches = read_launches(argv[3])
        except (OSError, ValueError) as problem:
            print(f"The run's times or the simulator's log could not be read ({problem}). "
                  "Nothing is run again.", file=sys.stderr)
            return 1
        try:
            again, reasons = decide(rows, events, limit, keys, launches)
        except (ValueError, OverflowError) as problem:
            print(f"The run's times could not be read ({problem}). Nothing is run again.", file=sys.stderr)
            return 1
        for reason in reasons:
            print(reason, file=sys.stderr)
        if not again:
            return 1
        print("\n".join(again))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
