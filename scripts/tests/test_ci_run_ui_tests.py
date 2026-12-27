"""Drive scripts/ci-run-ui-tests.sh with stand-ins for xcodebuild and the simulator's log stream.

The stand-ins are small Python programs put first on PATH. They do not race the script: the
xcodebuild stand-in waits until the script has noted a test's start before it makes the stream
log a cancelled tap, and waits until that line has reached the script's log file before it
goes on. No verdict here reads the clock. Each wait is for an event and is bounded only by a
hang guard, so a broken script fails a test instead of hanging it: HANG_GUARD for the script and
the test's own waits, HANG_GUARD // 2 for the stand-ins' waits and STAND_IN_LIFE for how long they
live. A stand-in that gives up on a wait says so in the stub directory, and run_script fails on it.
Do not run this module twice at once: the script stops the log stream with pkill -f, which matches
across the machine.
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "ci-run-ui-tests.sh"
A = "ThorbisUITests/CustomerDocumentBookUITests/testEstimateReview"
B = "ThorbisUITests/JobEstimateHandoffUITests/testLongEstimateTitle"
SHARD = ["-only-testing:ThorbisUITests/CustomerDocumentBookUITests",
         "-only-testing:ThorbisUITests/JobEstimateHandoffUITests"]
# Ends only a run that never ends. A run of the script took about 3 s on one CPU shared with 3 busy
# loops, and about 30 s at about 0.24% of one CPU.
HANG_GUARD = 300
# How long a stand-in lives at most. Longer than HANG_GUARD, so a stand-in the script never
# signals is still running when run_script looks for it. Its waits give up at HANG_GUARD // 2.
# Two waits that give up in one run reach the script's guard first.
STAND_IN_LIFE = 2 * HANG_GUARD

# Shared by both stand-ins: where things are, and a bounded wait.
COMMON = textwrap.dedent(f"""\
    import glob, json, os, sys, time
    STUB = os.environ["STUB_DIR"]
    LIFE = {STAND_IN_LIFE}
    WAIT = {HANG_GUARD // 2}
    def scratch_file(name):
        found = glob.glob(os.path.join(os.environ["TMPDIR"], "ui-tests.*", name))
        return found[0] if found else None
    def wait_for(check, what):
        # Until the event, or WAIT, which ends before the script's guard. A wait that gives up says
        # so, for run_script, and the run goes on to its end.
        end = time.monotonic() + WAIT
        while time.monotonic() < end:
            if check():
                return True
            time.sleep(0.01)
        with open(os.path.join(STUB, "gave-up"), "a") as handle:
            handle.write(what + "\\n")
        return False
    def contains(name, text):
        path = scratch_file(name)
        if not path:
            return False
        with open(path, encoding="utf-8", errors="replace") as handle:
            return text in handle.read()
    """)

XCRUN = COMMON + textwrap.dedent("""\
    # `xcrun simctl spawn <id> log stream ...`: a header, then each event the xcodebuild
    # stand-in asks for, stamped with the local time it is written: a cancelled tap, or
    # backboardd's lines about a key (a message may span lines, as in compact style). Lives
    # until signalled, as the real stream does, and notes the signal; never longer than LIFE.
    import signal
    with open(os.path.join(STUB, "calls.jsonl"), "a") as calls:
        calls.write(json.dumps(["xcrun"] + sys.argv[1:]) + "\\n")
    if os.environ.get("STREAM_BROKEN"):
        sys.exit(1)
    def signalled(signum, frame):
        open(os.path.join(STUB, "stream-signalled"), "w").close()
        os._exit(0)
    signal.signal(signal.SIGTERM, signalled)
    print('Filtering the log data using "process == "backboardd" AND eventMessage CONTAINS "unknown digitizer""', flush=True)
    print("Timestamp               Ty Process[PID:TID]", flush=True)
    asked = os.path.join(STUB, "events")
    sent = 0
    end = time.monotonic() + LIFE
    while time.monotonic() < end:
        try:
            with open(asked) as handle:
                wanted = handle.read().splitlines()
        except FileNotFoundError:
            wanted = []
        for tag in wanted[sent:]:
            now = time.time()
            stamp = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(now)) + ".%03d" % int((now % 1) * 1000)
            if tag.startswith("{"):
                event = json.loads(tag)
                for message in event.get("key", []):
                    print(f"{stamp} Df backboardd[5334:466d] [com.apple.BackBoard:EventDelivery] {message}", flush=True)
                # testmanagerd's and runningboardd's lines about a launch of the app (BYR-1945).
                for process, message in event.get("daemon", []):
                    pid = {"testmanagerd": 9342, "runningboardd": 3413}[process]
                    print(f"{stamp} Df {process}[{pid}:1a2b] {message}", flush=True)
                continue
            print(f"{stamp} E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <BKIOHIDService: 0x{tag}>", flush=True)
        sent = len(wanted)
        time.sleep(0.01)
    """)

XCODEBUILD = COMMON + textwrap.dedent("""\
    args = sys.argv[1:]
    with open(os.path.join(STUB, "calls.jsonl"), "a") as calls:
        calls.write(json.dumps(["xcodebuild"] + args) + "\\n")
    # With the CPU load record on (BYR-1841), go on only once the recorder has written a sample
    # (after any note about ps), so the script cannot end before the recorder's first ps call does.
    cpu_load = os.environ.get("THORBIS_CPU_LOAD")
    if cpu_load and os.path.isdir(cpu_load):
        def sampled():
            try:
                with open(os.path.join(cpu_load, "cpu-load.txt"), encoding="utf-8", errors="replace") as handle:
                    return "\\tsample\\t" in handle.read()
            except OSError:
                return False
        wait_for(sampled, "the CPU load recorder's first sample")
    bundle = args[args.index("-resultBundlePath") + 1]
    os.makedirs(bundle, exist_ok=True)
    with open(os.path.join(STUB, "scenario.json")) as handle:
        scenario = json.load(handle)
    taps = 0
    began = None
    def say(line):
        print(line, flush=True)
    def step(text):
        if began is not None:     # a tap outside any test logs the error and no step
            say(f"    t = {time.time() - began:8.2f}s {text}")
    def case_name(name):
        module, klass, test = name.split("/")
        return f"-[{module}.{klass} {test}]"
    def tap():
        # A Tap step, the error logged at it, and the wait that comes next. The stand-in goes on
        # only once the line is in the script's file.
        global taps
        taps += 1
        step('Tap "row" Button')
        with open(os.path.join(STUB, "events"), "a") as handle:
            handle.write(f"{taps}\\n")
        wait_for(lambda: contains("cancelled-taps.log", f"0x{taps}>"), f"tap {taps} in the log")
        time.sleep(0.02)
        step('Waiting 10.0s for "next" Button to exist')
    def key_lines(marker, *messages):
        # backboardd's lines about a key. The stand-in goes on only once they are in the file.
        with open(os.path.join(STUB, "events"), "a") as handle:
            handle.write(json.dumps({"key": list(messages)}) + "\\n")
        wait_for(lambda: contains("cancelled-taps.log", marker), f"the key lines {marker} in the log")
        time.sleep(0.02)
    keyed = 0
    def connect(pid):
        key_lines(f"pid:{pid} process:Thorbis ", f"Connection added: IOHIDEventSystemConnection uuid:A pid:{pid} "
                  f"process:Thorbis type:Passive attributes:{{\\n    pid = {pid};\\n}}")
    def chord(pid, reached=False):
        # A ⌘K press: sent to the app as a command when it has reached it, else as a bare key.
        global keyed
        keyed += 1
        step("Type 'k' key with modifiers '⌘' (0x10)")
        if reached:
            key_lines(f"#c{keyed}", "KCMD: no match in pid:1558 systemKeyCommandOverlay",
                      f"KCMD: match in pid:{pid} keyboardFocus #c{keyed}")
        else:
            key_lines(f"0xc{keyed};", "KCMD: no match in pid:1558 systemKeyCommandOverlay",
                      "KCMD: no match in pid:1558 keyboardFocus", "cache miss for Keyboard event",
                      f"sequence starting with Keyboard event: <sq: 0xc{keyed}; (<keyboardFocus; display: builtin; "
                      f"pid: {pid}; token: 0xBDCDB732>)>")
        step('Waiting 4.0s for "search-field" TextField to exist')
    def register(pid):
        global keyed
        keyed += 1
        key_lines(f"(r{keyed})", f"new key command registrations for pid:{pid} environment: keyboardFocus; token: "
                  f"0xBDCDB732; keyCommands: {{\\n    cmd: (f, k, n),\\n    cmd|shft: (n),\\n    glb: (r{keyed})\\n}}")
    def daemon(marker, *pairs):
        # testmanagerd's and runningboardd's lines, as [process, message]. The stand-in goes on only once
        # they are in the file.
        with open(os.path.join(STUB, "events"), "a") as handle:
            handle.write(json.dumps({"daemon": [list(pair) for pair in pairs]}) + "\\n")
        wait_for(lambda: contains("cancelled-taps.log", marker), f"the launch lines {marker} in the log")
        time.sleep(0.02)
    def app_target(pid):
        return f"[app<com.thorbis.field((null))>:{pid}]"
    def runner_grant():
        # A request from testmanagerd for the test runner that went through, before any launch of the app.
        runner = "[app<com.thorbis.field.uitests.xctrunner((null))>:9769]"
        daemon(runner, ["runningboardd", f"Acquiring assertion targeting {runner} from originator "
                                         "[osservice<com.apple.testmanagerd>:9342] with description x"])
    def held_launch(name, pid):
        # A test that failed in Set Up because runningboardd never saw testmanagerd's request for the app it
        # launched, while the app was alive and ready; xcodebuild ended the app with SIGTERM after the test
        # gave up. XCTest writes step times to 10 ms, so the end lines wait 20 ms after the Tear Down step.
        started(name)
        step("Set Up")
        step("Open com.thorbis.field")
        daemon(f"{app_target(pid)} as ready", ["runningboardd", f"Now tracking process: {app_target(pid)}"],
               ["testmanagerd", f"Created process assertion for pid {pid}: <BKSProcessAssertion: 0x600002102120>, "
                                "waiting for response from assertiond."],
               ["runningboardd", f"Setting client for {app_target(pid)} as ready"])
        say(f"<unknown>:0: error: {case_name(name)} : Failed to get background assertion for target app with pid "
            f"{pid}: Timed out while acquiring background assertion.")
        step("Tear Down")
        time.sleep(0.02)
        daemon(f"process {app_target(pid)} exited with context",
               ["runningboardd", f"Removing process: {app_target(pid)}"],
               ["runningboardd", f"Notifying connection [osservice<com.apple.SpringBoard>:3410] that process "
                                 f"{app_target(pid)} exited with context <RBSProcessExitContext| specific, "
                                 "status:<RBSProcessExitStatus| domain:signal(2) code:SIGTERM(15)>>"])
        say(f"Test Case '{case_name(name)}' failed ({time.time() - began:.3f} seconds).")
    def release(*pids):
        # runningboardd at last logs the held requests, after the tests ended (20 ms on, past the end's
        # millisecond).
        time.sleep(0.02)
        daemon(f"targeting {pids[-1]} from originator",
               *[["runningboardd", f"Acquiring assertion targeting {pid} from originator "
                                   "[osservice<com.apple.testmanagerd>:9342] with description x"] for pid in pids])
    def started(name):
        global began
        say(f"Test Case '{case_name(name)}' started.")
        began = time.time()
        say("    t =     0.00s Start Test at " + time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(began))
            + ".%03d" % (int(began % 1 * 1000)))
        wait_for(lambda: contains("test-times.tsv", f"started\\t{name}"), f"{name} noted as started")
        time.sleep(0.02)
    def ended(name, outcome, message="XCTAssertTrue failed"):
        if outcome == "failed":
            step("Collecting debug information to assist test failure triage")
            say(f"/x/Tests.swift:94: error: {case_name(name)} : {message}")
        say(f"Test Case '{case_name(name)}' {outcome} ({time.time() - began:.3f} seconds).")
    if "/ui-test-evidence/rerun-" in bundle:
        # A re-run: by default the one test it names runs and passes.
        test = [arg for arg in args if arg.startswith("-only-testing:")][0].split(":", 1)[1]
        reruns = scenario["reruns"]
        index = int(bundle.rsplit("rerun-", 1)[1].split(".")[0]) - 1
        answer = reruns[index] if index < len(reruns) else "passed"
        say("Test Suite 'Selected tests' started at now.")
        say("the re-run's own output")
        if answer == "nothing":
            say("\\t Executed 0 tests, with 0 failures (0 unexpected) in 0.0 (0.0) seconds")
            sys.exit(0)
        started(test)
        ended(test, "failed" if answer == "failed" else answer)
        failures = 1 if answer == "failed" else 0
        noun = "failure" if failures == 1 else "failures"
        skipped = "1 test skipped and " if answer == "skipped" else ""
        say(f"\\t Executed 1 test, with {skipped}{failures} {noun} (0 unexpected) in 0.1 (0.1) seconds")
        sys.exit(65 if answer == "failed" else 0)
    if not os.environ.get("STREAM_BROKEN"):
        wait_for(lambda: contains("cancelled-taps.log", "Timestamp"), "the stream's header in the log")
    say("Test Suite 'Selected tests' started at now.")
    for item in scenario["first"]:
        kind = item[0]
        if kind == "tap":
            tap()
        elif kind == "connect":
            connect(item[1])
        elif kind == "chord":
            chord(*item[1:])
        elif kind == "register":
            register(item[1])
        elif kind == "runner_grant":
            runner_grant()
        elif kind == "held_launch":
            held_launch(item[1], item[2])
        elif kind == "release":
            release(*item[1:])
        elif kind == "started":
            started(item[1])
        elif kind == "say":
            say(item[1])
        elif kind == "stderr":
            print(item[1], file=sys.stderr, flush=True)
        elif kind == "hang":
            # A run still going when the job is cancelled: say so, then wait to be signalled.
            open(os.path.join(STUB, "hanging"), "w").close()
            time.sleep(LIFE)
        elif kind == "exit":
            sys.exit(item[1])
        else:
            ended(item[1], kind, *item[2:])
    """)


def run_case(name, outcome, *, tap=False, message=None):
    steps = [["started", name]]
    if tap:
        steps.append(["tap"])
    steps.append([outcome, name] + ([message] if message else []))
    return steps


def summary(executed, failures, unexpected=0):
    noun = "test" if executed == 1 else "tests"
    word = "failure" if failures == 1 else "failures"
    return [["say", f"\\t Executed {executed} {noun}, with {failures} {word} ({unexpected} unexpected) in 1.0 (1.0) seconds"]]


# `sleep` for the script: notes each pause it is asked for, then pauses. The script's only pauses
# are the recorder's waits after SIGTERM (0.1) and the stamper's after xcodebuild (0.2), so the
# count of each is a count of the script's waits, whatever this machine's speed.
SLEEP = textwrap.dedent("""\
    import os, sys, time
    with open(os.path.join(os.environ["STUB_DIR"], "sleeps"), "a") as handle:
        handle.write(sys.argv[1] + "\\n")
    time.sleep(float(sys.argv[1]))
    """)

# A CPU load recorder that ignores SIGTERM, put in a copy of the scripts as ci_cpu_load.py. It
# notes each call. On `record` it ignores SIGTERM first, then writes a start line with its pid and
# one sample line (the xcodebuild stand-in goes on only once it sees a sample, so SIGTERM is
# ignored before the script can send it), then lives until killed, at most STAND_IN_LIFE.
RECORDER = textwrap.dedent(f"""\
    import os, signal, sys, time
    with open(os.path.join(os.environ["STUB_DIR"], "recorder-calls"), "a") as calls:
        calls.write(" ".join(sys.argv[1:2]) + "\\n")
    if sys.argv[1:2] == ["record"]:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open(sys.argv[2], "w") as out:
            out.write(f"-\\tstart\\tpid {{os.getpid()}}\\n-\\tsample\\t1\\n")
        end = time.monotonic() + {STAND_IN_LIFE}
        while time.monotonic() < end:
            time.sleep(0.05)
    """)


def alive(pid):
    """True while pid runs (a zombie or a dead task counts as gone, as does one reaped while read)."""
    stat = Path(f"/proc/{pid}/stat")
    if stat.parent.parent.exists() and Path("/proc/self/stat").exists():
        try:
            return stat.read_text().rsplit(")", 1)[1].split()[0] not in ("Z", "X")
        except (FileNotFoundError, ProcessLookupError):
            return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


class RunUITestsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if shutil.which("pgrep") is None or shutil.which("pkill") is None:
            raise unittest.SkipTest("needs pgrep and pkill")

    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.addCleanup(self.kill_stand_ins)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        for name, body in (("xcrun", XCRUN), ("xcodebuild", XCODEBUILD)):
            path = self.bin / name
            path.write_text(f"#!{sys.executable}\n" + body)
            path.chmod(0o755)
        self.stub = self.dir / "stub"
        self.stub.mkdir()
        self.tmp = self.dir / "tmp"
        self.tmp.mkdir()
        self.evidence = self.dir / "ui-test-evidence"
        self.summary = self.dir / "summary.md"

    def stand_ins(self):
        return subprocess.run(["pgrep", "-f", str(self.bin)], capture_output=True, text=True).stdout.split()

    def kill_stand_ins(self):
        for pid in self.stand_ins():
            try:
                os.kill(int(pid), signal.SIGKILL)
            except (ProcessLookupError, ValueError):
                pass

    def run_script(self, first, reruns=(), stream_broken=False, script=SCRIPT):
        """Run the script once. `first` is the first run's steps; ["say", line] prints a line."""
        steps = []
        for step in first:
            steps.append(step)
        (self.stub / "scenario.json").write_text(json.dumps({"first": steps, "reruns": list(reruns)}))
        env = dict(os.environ, PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}", STUB_DIR=str(self.stub),
                   TMPDIR=str(self.tmp), GITHUB_STEP_SUMMARY=str(self.summary))
        env.pop("STREAM_BROKEN", None)
        if env.get("THORBIS_CPU_LOAD") and Path(env["THORBIS_CPU_LOAD"]).is_dir():
            # The xcodebuild stand-in waits for this run's first sample, not one left by a run before.
            for name in ("cpu-load.txt", "cpu-load-table.txt"):
                Path(env["THORBIS_CPU_LOAD"], name).unlink(missing_ok=True)
        if stream_broken:
            env["STREAM_BROKEN"] = "yes"
        for name in ("stream-signalled", "gave-up"):
            (self.stub / name).unlink(missing_ok=True)
        # Output goes to files, not pipes: a process the script leaves behind must not be able
        # to hold this test open by keeping a pipe of ours.
        with open(self.dir / "stdout.txt", "w+") as out, open(self.dir / "stderr.txt", "w+") as err:
            process = subprocess.Popen(["bash", str(script), "fake.xctestrun", "SIM-1", str(self.dir / "first.xcresult"),
                                        str(self.evidence), *SHARD], env=env, stdout=out, stderr=err,
                                       stdin=subprocess.DEVNULL)
            try:
                code = process.wait(timeout=HANG_GUARD)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                self.fail(f"the script did not finish within {HANG_GUARD} s")
            out.seek(0)
            err.seek(0)
            result = subprocess.CompletedProcess(process.args, code, out.read(), err.read())
        # Events, not times. The script must not wait for the stream: it signals it and goes on, so
        # the stream may still be ending when the script has ended. A stream the script never
        # signalled lives STAND_IN_LIFE, longer than this wait, so it is still found; one the script
        # waited for would have held the script until its guard. Every wait of a stand-in ended on
        # its event, or the stand-in said what it gave up on.
        deadline = time.monotonic() + HANG_GUARD
        left = self.stand_ins()
        while left and time.monotonic() < deadline:
            time.sleep(0.05)
            left = self.stand_ins()
        self.assertEqual(left, [], "a stand-in outlived the script")
        if not stream_broken:
            self.assertTrue((self.stub / "stream-signalled").exists(), "the script did not signal the log stream")
        gave_up = self.stub / "gave-up"
        self.assertFalse(gave_up.exists(), "a stand-in gave up waiting for: " + (gave_up.read_text() if gave_up.exists() else ""))
        self.assertEqual(os.listdir(self.tmp), [], "the script left its scratch directory behind")
        return result

    def calls(self):
        path = self.stub / "calls.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def reruns(self):
        return [call[1:] for call in self.calls()
                if call[0] == "xcodebuild" and "/ui-test-evidence/rerun-" in call[call.index("-resultBundlePath") + 1]]

    def assert_rerun_of(self, call, test, number):
        self.assertEqual(call, ["-xctestrun", "fake.xctestrun", "-destination", "platform=iOS Simulator,id=SIM-1",
                                "-resultBundlePath", str(self.evidence / f"rerun-{number}.xcresult"),
                                "-parallel-testing-enabled", "NO", f"-only-testing:{test}", "test-without-building"])

    def assert_evidence(self):
        self.assertLessEqual({"cancelled-taps.log", "test-times.tsv"}, set(os.listdir(self.evidence)))
        self.assertIn("unknown digitizer", (self.evidence / "cancelled-taps.log").read_text())
        self.assertIn("\tsession\tstarted", (self.evidence / "test-times.tsv").read_text())

    def test_a_shard_that_passes_leaves_no_evidence(self):
        result = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.reruns(), [])
        self.assertFalse(self.evidence.exists())
        self.assertFalse(self.summary.exists())
        self.assertIn(f"Test Case '-[ThorbisUITests.CustomerDocumentBookUITests testEstimateReview]' passed", result.stdout)
        first = [call for call in self.calls() if call[0] == "xcodebuild"][0]
        self.assertEqual(first[-3:], SHARD + ["test-without-building"])

    def test_a_failure_with_a_cancelled_tap_runs_that_test_once_more_and_passes_if_it_does(self):
        result = self.run_script(run_case(A, "failed", tap=True) + [["stderr", "error: on stderr"]] + summary(1, 1) + [["exit", 65]])
        self.assertEqual(result.returncode, 0, result.stderr)
        reruns = self.reruns()
        self.assertEqual(len(reruns), 1)
        self.assert_rerun_of(reruns[0], A, 1)
        self.assert_evidence()
        self.assertIn(f"::warning::Running {A} once more by itself", result.stdout)
        self.assertIn(f"- `{A}`", self.summary.read_text())
        self.assertIn("error: on stderr", result.stdout)    # xcodebuild's stderr reaches the log
        self.assertIn("the re-run's own output", result.stdout)
        self.assertIn("failed on the wait that came next", self.summary.read_text())
        self.assertTrue((self.evidence / "rerun-1-times.tsv").exists())
        self.assertTrue((self.evidence / "decision.txt").exists())

    def test_a_failure_with_a_cancelled_tap_that_fails_again_stands(self):
        result = self.run_script(run_case(A, "failed", tap=True) + summary(1, 1) + [["exit", 65]], reruns=["failed"])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(len(self.reruns()), 1)
        self.assertIn(f"::error::{A} did not pass when run once more", result.stdout)
        self.assertFalse(self.summary.exists())

    def test_a_failure_without_a_cancelled_tap_stands(self):
        result = self.run_script(run_case(A, "failed") + summary(1, 1) + [["exit", 65]])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])
        self.assertIn("This failure stands", result.stderr)
        self.assertTrue((self.evidence / "test-times.tsv").exists())
        self.assertFalse(self.summary.exists())

    def test_a_cancelled_tap_before_the_test_started_does_not_excuse_it(self):
        result = self.run_script([["tap"]] + run_case(A, "failed") + summary(1, 1) + [["exit", 65]])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])
        self.assert_evidence()

    def test_two_failures_and_one_cancelled_tap_stand(self):
        first = run_case(A, "failed", tap=True) + run_case(B, "failed") + summary(2, 2) + [["exit", 65]]
        result = self.run_script(first)
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])

    def test_two_failures_with_a_cancelled_tap_each_run_once_more_each_by_itself(self):
        self.note_pauses()
        first = run_case(A, "failed", tap=True) + run_case(B, "failed", tap=True) + summary(2, 2) + [["exit", 65]]
        result = self.run_script(first)
        self.assertEqual(result.returncode, 0, result.stderr)
        reruns = self.reruns()
        self.assertEqual(len(reruns), 2)
        self.assert_rerun_of(reruns[0], A, 1)
        self.assert_rerun_of(reruns[1], B, 2)
        # Three stamped runs, each with at most 50 waits for the stamper. All 150 means the script
        # waited out every one whether or not the stamper had ended.
        self.assertLess(self.pauses("0.2"), 3 * 50, "every run waited out the stamper's 50 waits")

    def test_the_second_rerun_failing_fails_the_step(self):
        first = run_case(A, "failed", tap=True) + run_case(B, "failed", tap=True) + summary(2, 2) + [["exit", 65]]
        result = self.run_script(first, reruns=["passed", "failed"])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(len(self.reruns()), 2)

    def test_a_crash_mid_test_keeps_xcodebuilds_status(self):
        result = self.run_script([["started", A], ["tap"], ["exit", 70]])
        self.assertEqual(result.returncode, 70)
        self.assertEqual(self.reruns(), [])
        self.assert_evidence()

    def test_a_failed_run_with_no_failed_test_keeps_its_status(self):
        result = self.run_script([["tap"]] + run_case(A, "passed", tap=True) + summary(1, 0) + [["exit", 70]])
        self.assertEqual(result.returncode, 70)
        self.assertEqual(self.reruns(), [])

    def test_a_broken_log_stream_means_no_rerun(self):
        result = self.run_script(run_case(A, "failed") + summary(1, 1) + [["exit", 65]], stream_broken=True)
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])
        self.assertTrue((self.evidence / "cancelled-taps.log").exists())
        self.assertIn("Simulator log filter: the log stream wrote nothing", result.stderr)

    def test_every_run_says_which_filter_the_log_stream_accepted(self):
        result = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
        self.assertEqual(result.returncode, 0)
        self.assertIn('Simulator log filter: Filtering the log data using "process == "backboardd"', result.stderr)
        broken = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]], stream_broken=True)
        self.assertEqual(broken.returncode, 0)
        self.assertIn("Simulator log filter: the log stream wrote nothing", broken.stderr)

    def test_a_rerun_that_skips_the_test_or_runs_nothing_stands(self):
        for answer in ("skipped", "nothing"):
            with self.subTest(answer=answer):
                result = self.run_script(run_case(A, "failed", tap=True) + summary(1, 1) + [["exit", 65]], reruns=[answer])
                self.assertEqual(result.returncode, 65)
                self.assertEqual(len(self.reruns()), 1)
                self.assertIn(f"::error::{A} did not pass when run once more", result.stdout)
                self.assertFalse(self.summary.exists())
                (self.stub / "calls.jsonl").unlink()
                shutil.rmtree(self.evidence)

    def test_a_crash_at_a_cancelled_tap_stands(self):
        first = run_case(A, "failed", tap=True, message="Thorbis crashed in JobOverview.body.getter") + summary(1, 1)
        result = self.run_script(first + [["exit", 65]])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])
        self.assertIn("is not a wait", result.stderr)
        result = self.run_script(run_case(A, "failed", tap=True) + summary(1, 1, unexpected=1) + [["exit", 65]])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])

    def test_a_failure_that_is_not_xcodebuilds_test_failure_status_stands(self):
        first = run_case(A, "failed", tap=True) + summary(1, 1)
        first += [["say", "Testing failed:"], ["say", "\tThorbis encountered an error outside any test"], ["exit", 70]]
        result = self.run_script(first)
        self.assertEqual(result.returncode, 70)
        self.assertEqual(self.reruns(), [])
        self.assertIn("not 65", result.stderr)

    def lost_chord(self, name, reached=False):
        """A test that pressed ⌘K twice, each time before the app (pid 4242) had registered."""
        return ([["started", name], ["connect", 4242], ["chord", 4242], ["chord", 4242, reached],
                 ["register", 4242], ["failed", name, "XCTAssertTrue failed - ⌘K opens Search"]])

    def test_a_failure_on_a_chord_the_simulator_did_not_deliver_runs_once_more_and_passes_if_it_does(self):
        result = self.run_script(self.lost_chord(A) + summary(1, 1) + [["exit", 65]])
        self.assertEqual(result.returncode, 0, result.stderr)
        reruns = self.reruns()
        self.assertEqual(len(reruns), 1)
        self.assert_rerun_of(reruns[0], A, 1)
        self.assertIn(f"::warning::Running {A} once more by itself: the simulator did not deliver the key chord",
                      result.stdout)
        self.assertIn("did not deliver the key chord it failed on", (self.evidence / "decision.txt").read_text())
        log = (self.evidence / "cancelled-taps.log").read_text()
        self.assertIn("cache miss for Keyboard event", log)
        self.assertIn("    glb: (r", log)       # a registration's later lines, as logged
        self.assertIn(f"- `{A}`", self.summary.read_text())
        self.assertIn("lost key chord", self.summary.read_text())

    def test_a_lost_chord_that_fails_again_stands(self):
        result = self.run_script(self.lost_chord(A) + summary(1, 1) + [["exit", 65]], reruns=["failed"])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(len(self.reruns()), 1)
        self.assertIn(f"::error::{A} did not pass when run once more", result.stdout)
        self.assertFalse(self.summary.exists())

    def test_a_chord_that_reached_the_app_stands(self):
        result = self.run_script(self.lost_chord(A, reached=True) + summary(1, 1) + [["exit", 65]])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])
        self.assertIn("so a chord reached it", result.stderr)
        self.assertFalse(self.summary.exists())

    def test_a_cancelled_tap_and_a_lost_chord_each_run_once_more_each_by_itself(self):
        first = run_case(A, "failed", tap=True) + self.lost_chord(B) + summary(2, 2) + [["exit", 65]]
        result = self.run_script(first)
        self.assertEqual(result.returncode, 0, result.stderr)
        reruns = self.reruns()
        self.assertEqual(len(reruns), 2)
        self.assert_rerun_of(reruns[0], A, 1)
        self.assert_rerun_of(reruns[1], B, 2)
        self.assertIn(f"::warning::Running {A} once more by itself: the simulator cancelled the tap", result.stdout)
        self.assertIn(f"::warning::Running {B} once more by itself: the simulator did not deliver the key chord",
                      result.stdout)

    def test_the_stream_keeps_the_key_lines_and_the_stopper_still_finds_it(self):
        self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
        stream = [call for call in self.calls() if call[0] == "xcrun"][0]
        predicate = stream[stream.index("--predicate") + 1]
        self.assertTrue(predicate.startswith('process == "backboardd" AND (eventMessage CONTAINS "unknown digitizer" OR '))
        for clause in ('eventMessage CONTAINS "KCMD: "', 'eventMessage CONTAINS "cache miss for Keyboard event"',
                       'eventMessage CONTAINS "sequence starting with Keyboard event"',
                       'eventMessage CONTAINS "new key command registrations for pid:"',
                       '(eventMessage CONTAINS "Connection added: " AND eventMessage CONTAINS " process:Thorbis ")'):
            self.assertIn(clause, predicate)
        self.assertEqual(predicate.count("("), predicate.count(")"))
        self.assertIn('eventMessage CONTAINS "unknown digitizer"', SCRIPT.read_text().split("stop_watcher() {", 1)[1])

    # A launch the test daemon never registered (BYR-1945).

    def test_the_stream_also_keeps_the_launch_lines(self):
        self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
        stream = [call for call in self.calls() if call[0] == "xcrun"][0]
        predicate = stream[stream.index("--predicate") + 1]
        self.assertTrue(predicate.startswith('process == "backboardd" AND (eventMessage CONTAINS "unknown digitizer" OR '))
        for clause in ('(process == "testmanagerd" AND eventMessage CONTAINS "Created process assertion for pid ")',
                       '(process == "runningboardd" AND ((eventMessage CONTAINS "Acquiring assertion targeting " AND '
                       'eventMessage CONTAINS " from originator [osservice<com.apple.testmanagerd>:")',
                       'eventMessage CONTAINS "Now tracking process: [app<com.thorbis.field"',
                       'eventMessage CONTAINS "Setting client for [app<com.thorbis.field"',
                       'eventMessage CONTAINS "Removing process: [app<com.thorbis.field"',
                       '(eventMessage CONTAINS " that process [app<com.thorbis.field" AND '
                       'eventMessage CONTAINS " exited with context ")'):
            self.assertIn(clause, predicate)
        self.assertEqual(predicate.count("("), predicate.count(")"))
        self.assertIn('eventMessage CONTAINS "unknown digitizer"', SCRIPT.read_text().split("stop_watcher() {", 1)[1])

    def test_every_run_prints_the_launch_hold_census(self):
        result = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
        self.assertEqual(result.returncode, 0)
        self.assertIn("SETTING launch-hold: read no (the log stream holds no request from testmanagerd)", result.stderr)
        broken = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]], stream_broken=True)
        self.assertEqual(broken.returncode, 0)
        self.assertIn("SETTING launch-hold: read no (the log stream wrote nothing)", broken.stderr)

    def test_a_held_launch_runs_once_more_and_passes_if_it_does(self):
        first = [["runner_grant"], ["held_launch", A, 4242], ["release", 4242]] + summary(1, 1) + [["exit", 65]]
        result = self.run_script(first)
        self.assertEqual(result.returncode, 0, result.stderr)
        reruns = self.reruns()
        self.assertEqual(len(reruns), 1)
        self.assert_rerun_of(reruns[0], A, 1)
        self.assertIn(f"::warning::Running {A} once more by itself: XCTest's request to keep the app running reached "
                      "runningboardd only after the test had ended", result.stdout)
        self.assertIn("only after the test had ended, though the app's process was running and ready while the test "
                      "waited (the decision gives the times). BYR-1945.", result.stdout)
        self.assertIn("the launch was never registered in time", (self.evidence / "decision.txt").read_text())
        self.assertIn(f"- `{A}`", self.summary.read_text())
        self.assertIn("only after the test had ended, though the app's process was running and ready while the test "
                      "waited (BYR-1945),", self.summary.read_text())
        self.assertIn("### Tests run once more after a cancelled tap, a lost key chord or a launch that was never registered",
                      self.summary.read_text())

    def test_a_held_launch_that_fails_again_stands(self):
        first = [["runner_grant"], ["held_launch", A, 4242], ["release", 4242]] + summary(1, 1) + [["exit", 65]]
        result = self.run_script(first, reruns=["failed"])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(len(self.reruns()), 1)
        self.assertIn(f"::error::{A} did not pass when run once more", result.stdout)
        self.assertFalse(self.summary.exists())

    def test_a_wrong_command_line_is_refused(self):
        result = subprocess.run(["bash", str(SCRIPT), "a", "b", "c", "d"], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 2)

    # The CPU load record (BYR-1841, scripts/ci_cpu_load.py): stand-ins for macOS's ps and sysctl,
    # and THORBIS_CPU_LOAD set as the workflow sets it.

    def cpu_stand_ins(self, ps="ok", sysctl="ok"):
        """ps prints macOS-form lines and notes each call; "fail" exits 1, "missing" exits 127."""
        bodies = {
            # The recorder gives ps only PATH and LC_ALL, so the stand-in is told where to write.
            "ps": textwrap.dedent(f"""\
                import os, sys
                with open({str(self.stub / "ps-calls")!r}, "a") as handle:
                    handle.write(" ".join(sys.argv[1:]) + "\\n")
                if {ps!r} == "fail":
                    print("ps: time: requires entitlement", file=sys.stderr)
                    sys.exit(1)
                if {ps!r} == "missing":
                    sys.exit(127)
                print("27095   0:12.34 Thorbis         ")
                print(" 6150   0:41.20 ThorbisUITests-R")
                print(" 4920   1:02.34 xcodebuild      ")
                """),
            "sysctl": textwrap.dedent(f"""\
                import sys
                if {sysctl!r} != "ok":
                    sys.exit(1)
                print("{{ 3.10 2.95 2.20 }}" if "vm.loadavg" in sys.argv else "3\\n3\\n3")
                """),
        }
        for name, body in bodies.items():
            path = self.bin / name
            path.write_text(f"#!{sys.executable}\n" + body)
            path.chmod(0o755)
        self.cpu_load = self.dir / "cpu-load"
        # After SIGTERM the script gives the recorder 20 waits of 0.1 s, then SIGKILL. Here it is given
        # HANG_GUARD, so whether it wrote its stop line and has ended does not depend on how fast
        # this machine is (THORBIS_SETTING_RECORDER_WAITS, tests only).
        return mock.patch.dict(os.environ, {"THORBIS_CPU_LOAD": str(self.cpu_load),
                                            "THORBIS_SETTING_RECORDER_WAITS": str(HANG_GUARD * 10)})

    def assert_recorder_stopped(self):
        record = (self.cpu_load / "cpu-load.txt").read_text().splitlines()
        self.assertIn("\tstart\t", record[0])
        self.assertIn("\tstop\t", record[-1])
        pid = int(record[0].rsplit("pid ", 1)[1])
        stat = Path(f"/proc/{pid}/stat")
        if stat.parent.parent.exists() and Path("/proc/self/stat").exists():
            alive = stat.exists() and stat.read_text().rsplit(")", 1)[1].split()[0] != "Z"
        else:
            try:
                os.kill(pid, 0)
                alive = True
            except ProcessLookupError:
                alive = False
        self.assertFalse(alive, "the CPU load recorder outlived the script")
        return "\n".join(record)

    def test_the_cpu_load_record_covers_a_passing_shard_and_leaves_no_evidence(self):
        with self.cpu_stand_ins():
            result = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
        self.assertEqual(result.returncode, 0)
        self.assertFalse(self.evidence.exists())
        record = self.assert_recorder_stopped()
        self.assertIn("\tsample\t1\t", record)
        self.assertIn("p\t27095   0:12.34 Thorbis", record)
        self.assertEqual(set((self.stub / "ps-calls").read_text().splitlines()), {"-Ao pid=,time=,ucomm="})
        table = (self.cpu_load / "cpu-load-table.txt").read_text()
        self.assertIn("CPU load during long steps", table)
        self.assertIn("Read: test-times.tsv.", table)
        self.assertIn("CPU load during long steps", result.stderr)
        self.assertNotIn("CPU load during long steps", result.stdout)

    def test_the_cpu_load_record_keeps_a_failures_status(self):
        with self.cpu_stand_ins():
            result = self.run_script(run_case(A, "failed") + summary(1, 1) + [["exit", 65]])
        self.assertEqual(result.returncode, 65)
        self.assertEqual(self.reruns(), [])
        self.assert_recorder_stopped()
        self.assertTrue((self.cpu_load / "cpu-load-table.txt").exists())
        with self.cpu_stand_ins():
            crashed = self.run_script([["started", A], ["tap"], ["exit", 70]])
        self.assertEqual(crashed.returncode, 70)
        self.assert_recorder_stopped()

    def test_the_cpu_load_record_reads_the_times_of_a_test_run_once_more(self):
        with self.cpu_stand_ins():
            result = self.run_script(run_case(A, "failed", tap=True) + summary(1, 1) + [["exit", 65]])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.reruns()), 1)
        self.assert_recorder_stopped()
        self.assertIn("Read: test-times.tsv, rerun-1-times.tsv.", (self.cpu_load / "cpu-load-table.txt").read_text())
        with self.cpu_stand_ins():
            stands = self.run_script(run_case(A, "failed", tap=True) + summary(1, 1) + [["exit", 65]], reruns=["failed"])
        self.assertEqual(stands.returncode, 65)

    def test_a_ps_or_sysctl_that_fails_changes_nothing(self):
        for ps, sysctl in (("fail", "fail"), ("missing", "ok")):
            with self.subTest(ps=ps, sysctl=sysctl):
                with self.cpu_stand_ins(ps=ps, sysctl=sysctl):
                    passed = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
                    failed = self.run_script(run_case(A, "failed") + summary(1, 1) + [["exit", 65]])
                self.assertEqual(passed.returncode, 0)
                self.assertEqual(failed.returncode, 65)
                self.assertEqual(self.reruns(), [])
                record = self.assert_recorder_stopped()
                self.assertIn("\tnote\tps exited", record)
                self.assertIn("\tps failed\t", record)
                shutil.rmtree(self.evidence, ignore_errors=True)

    def test_an_unusable_cpu_load_directory_changes_nothing(self):
        blocker = self.dir / "blocker"
        blocker.write_text("")
        with self.cpu_stand_ins(), mock.patch.dict(os.environ, {"THORBIS_CPU_LOAD": str(blocker / "cpu-load")}):
            passed = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
            failed = self.run_script(run_case(A, "failed", tap=True) + summary(1, 1) + [["exit", 65]], reruns=["failed"])
        self.assertEqual(passed.returncode, 0)
        self.assertEqual(failed.returncode, 65)
        self.assertNotIn("cpu load", passed.stderr.lower())
        self.assertFalse((self.stub / "ps-calls").exists())

    def test_a_cancel_to_the_whole_group_still_writes_the_table_and_fails_the_step(self):
        # A cancel signals every process of the step at once, so the stamper is gone before the
        # script's EXIT trap runs. The trap must still stop the recorder, write the table and
        # remove the scratch directory, and the script must still end killed by the signal.
        (self.stub / "scenario.json").write_text(json.dumps({"first": [["started", A], ["hang"]], "reruns": []}))
        with self.cpu_stand_ins():
            env = dict(os.environ, PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}", STUB_DIR=str(self.stub),
                       TMPDIR=str(self.tmp), GITHUB_STEP_SUMMARY=str(self.summary))
        with open(self.dir / "stdout.txt", "w") as out, open(self.dir / "stderr.txt", "w") as err:
            process = subprocess.Popen(["bash", str(SCRIPT), "fake.xctestrun", "SIM-1", str(self.dir / "first.xcresult"),
                                        str(self.evidence), *SHARD], env=env, stdout=out, stderr=err,
                                       stdin=subprocess.DEVNULL, start_new_session=True)
            try:
                end = time.monotonic() + HANG_GUARD
                while time.monotonic() < end and not (self.stub / "hanging").exists():
                    time.sleep(0.01)
                self.assertTrue((self.stub / "hanging").exists(), "the xcodebuild stand-in never started its tests")
                os.killpg(process.pid, signal.SIGTERM)
                code = process.wait(timeout=HANG_GUARD)
            finally:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
        self.assertEqual(code, -signal.SIGTERM)
        self.assertEqual(os.listdir(self.tmp), [], "the script left its scratch directory behind")
        self.assertIn("CPU load during long steps", (self.cpu_load / "cpu-load-table.txt").read_text())
        self.assert_recorder_stopped()

    def note_pauses(self):
        path = self.bin / "sleep"
        path.write_text(f"#!{sys.executable}\n" + SLEEP)
        path.chmod(0o755)

    def pauses(self, seconds):
        path = self.stub / "sleeps"
        return path.read_text().splitlines().count(seconds) if path.exists() else 0

    def ignoring_recorder(self, waits):
        """A copy of the script whose recorder ignores SIGTERM. waits: THORBIS_SETTING_RECORDER_WAITS, None for unset."""
        copy = self.dir / "scripts"
        copy.mkdir()
        shutil.copy2(SCRIPT, copy / SCRIPT.name)
        shutil.copy2(ROOT / "scripts" / "ci_cancelled_taps.py", copy / "ci_cancelled_taps.py")
        (copy / "ci_cpu_load.py").write_text(RECORDER)
        # A recorder the script failed to kill is not under self.bin, so kill_stand_ins would miss it.
        self.addCleanup(subprocess.run, ["pkill", "-KILL", "-f", str(copy / "ci_cpu_load.py")])
        self.note_pauses()
        self.cpu_load = self.dir / "cpu-load"
        patch = mock.patch.dict(os.environ, {"THORBIS_CPU_LOAD": str(self.cpu_load)})
        patch.start()
        self.addCleanup(patch.stop)
        if waits is None:
            os.environ.pop("THORBIS_SETTING_RECORDER_WAITS", None)
        else:
            os.environ["THORBIS_SETTING_RECORDER_WAITS"] = waits
        return copy / SCRIPT.name

    def assert_killed_after(self, waits):
        # Counts and events only: exactly this many waits, the recorder is gone although it ignored
        # SIGTERM (so SIGKILL ended it), and the script went on to read the record.
        self.assertEqual(self.pauses("0.1"), waits)
        record = (self.cpu_load / "cpu-load.txt").read_text().splitlines()
        pid = int(record[0].rsplit("pid ", 1)[1])
        # The script sends SIGKILL and does not wait, so the recorder may still be ending. One that
        # never got SIGKILL lives STAND_IN_LIFE, longer than the script's guard and this wait together.
        deadline = time.monotonic() + HANG_GUARD // 2
        while alive(pid) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertFalse(alive(pid), "a recorder that ignores SIGTERM outlived the script")
        self.assertEqual((self.stub / "recorder-calls").read_text().splitlines(), ["record", "read"])

    def test_unset_the_recorder_gets_twenty_waits_then_sigkill(self):
        script = self.ignoring_recorder(None)
        result = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]], script=script)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_killed_after(20)

    def test_a_recorder_that_ignores_sigterm_is_killed_and_the_step_still_reports(self):
        script = self.ignoring_recorder("3")
        passed = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]], script=script)
        self.assertEqual(passed.returncode, 0, passed.stderr)
        self.assertFalse(self.evidence.exists())
        self.assertIn("Simulator log filter: ", passed.stderr)
        self.assert_killed_after(3)
        for name in ("sleeps", "recorder-calls"):
            (self.stub / name).unlink()
        failed = self.run_script(run_case(A, "failed", tap=True) + summary(1, 1) + [["exit", 65]],
                                 reruns=["failed"], script=script)
        self.assertEqual(failed.returncode, 65)
        self.assertEqual(len(self.reruns()), 1)
        self.assert_killed_after(3)

    def test_without_thorbis_cpu_load_ps_is_never_called(self):
        self.cpu_stand_ins()
        with mock.patch.dict(os.environ):
            os.environ.pop("THORBIS_CPU_LOAD", None)
            result = self.run_script(run_case(A, "passed") + summary(1, 0) + [["exit", 0]])
        self.assertEqual(result.returncode, 0)
        self.assertFalse((self.stub / "ps-calls").exists())
        self.assertFalse(self.cpu_load.exists())
        self.assertNotIn("CPU load", result.stderr)


if __name__ == "__main__":
    unittest.main()
