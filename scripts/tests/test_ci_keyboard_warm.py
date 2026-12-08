"""Drive scripts/ci-keyboard-warm.sh (BYR-1843) with stand-ins for the macOS commands it runs.

This machine is Linux, so xcrun and ps are one small Python program put first on PATH under each
name. It notes every call and answers from a list of (pattern, answers) the test writes: the first
pattern that matches the command line gives the answer, the n-th call the n-th answer (the last one
repeats). The answers' texts are invented; nothing here has run on macOS or in a simulator. perl,
awk and bash are the real ones. Every wait is bounded.

No outcome may depend on how fast the machine is (one test failed once on a busy machine): the
number of polls is set by THORBIS_SETTING_POLLS, with a 60 s window no run here can reach, and a
cut at the limit is set off by a stand-in at a known call rather than by a clock. Two tests keep the
real window and the real limit, with assertions that hold at any speed.
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "ci-keyboard-warm.sh"
WORKFLOW = ROOT / ".github" / "workflows" / "ios.yml"
SCOPE = ROOT / "scripts" / "ci-ipad-scope.sh"
NAMES = ("xcrun", "ps")

STAND_IN = textwrap.dedent("""\
    import json, os, re, signal, sys, time
    stub = os.environ["STUB_DIR"]
    name = os.path.basename(sys.argv[0])
    line = " ".join([name] + sys.argv[1:])
    with open(os.path.join(stub, "calls.jsonl"), "a") as calls:
        calls.write(json.dumps([name] + sys.argv[1:]) + "\\n")
    with open(os.path.join(stub, "answers.json")) as handle:
        answers = json.load(handle)
    for index, (pattern, replies) in enumerate(answers):
        if re.search(pattern, line):
            count_file = os.path.join(stub, f"count-{index}")
            n = int(open(count_file).read()) if os.path.exists(count_file) else 0
            open(count_file, "w").write(str(n + 1))
            reply = replies[min(n, len(replies) - 1)]
            break
    else:
        reply = {}
    if reply.get("block"):
        for scratch in os.listdir(os.environ["TMPDIR"]):
            if scratch.startswith("ci-keyboard-warm."):
                os.mkdir(os.path.join(os.environ["TMPDIR"], scratch, reply["block"]))
    if reply.get("deaf"):
        signal.signal(signal.SIGALRM, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    if reply.get("watchdog_alarm"):
        # The script's bash leads its own process group and its parent is the perl watchdog: a
        # SIGALRM there is what the watchdog's own alarm does at the limit, but at this call.
        group = os.getpgrp()
        try:
            with open(f"/proc/{group}/stat") as stat:
                parent = int(stat.read().rsplit(")", 1)[1].split()[1])
        except OSError:
            import subprocess
            parent = int(subprocess.run(["/bin/ps", "-o", "ppid=", "-p", str(group)], capture_output=True,
                                        text=True).stdout)
        os.kill(parent, signal.SIGALRM)
    sys.stdout.write(reply.get("out", ""))
    sys.stdout.flush()
    sys.stderr.write(reply.get("err", ""))
    time.sleep(reply.get("sleep", 0))
    sys.exit(reply.get("rc", 0))
    """)

SIM = "AAAAAAAA-1111-2222-3333-444444444444"
CENSUS_CALL = r"^ps -Ao pid=,ppid=,etime=,ucomm=$"
LAUNCH = r"^xcrun simctl launch \S+ com\.thorbis\.field --paper-preview --paper-preview-screen onboard-signup$"
TERMINATE = r"^xcrun simctl terminate \S+ com\.thorbis\.field$"
CENSUS_TEXT = "ps -Ao pid=,ppid=,etime=,ucomm="
LAUNCH_TEXT = f"xcrun simctl launch {SIM} com.thorbis.field --paper-preview --paper-preview-screen onboard-signup"
TERMINATE_TEXT = f"xcrun simctl terminate {SIM} com.thorbis.field"

BASE = ("    1     0    10:00 launchd\n"
        "  900     1    08:00 launchd_sim\n"
        "   77   900    07:59 backboardd\n"
        "  412     1    09:00 Google Chrome He\n"
        " 5000     1    02:00 kbd\n")                 # a host process of that name: not under launchd_sim
STARTING = BASE + "10885   900    00:03 xpcproxy_sim\n10905   900    00:02 xpcproxy_sim\n"
UP = BASE + "10885   900    00:27 kbd\n10905   900    00:26 InputUI\n"
KBD_ONLY = BASE + "10885   900    00:27 kbd\n10905   900    00:26 xpcproxy_sim\n"


def census(*texts):
    return [{"out": text} for text in texts]


def answers_for(censuses, **change):
    """A run's answers: the process lists in order, a launch and stops that exit 0; `change` replaces one."""
    answers = {CENSUS_CALL: censuses, LAUNCH: [{"out": f"com.thorbis.field: 9850\n"}], TERMINATE: [{}]}
    answers.update(change)
    return [[pattern, replies] for pattern, replies in answers.items()]


class KeyboardWarmTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.addCleanup(self.kill_stand_ins)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        for name in NAMES:
            path = self.bin / name
            path.write_text(f"#!{sys.executable}\n" + STAND_IN)
            path.chmod(0o755)
        self.stub = self.dir / "stub"
        self.stub.mkdir()
        self.tmp = self.dir / "tmp"
        self.tmp.mkdir()
        self.cpu = self.dir / "cpu-load"
        self.summary = self.dir / "summary.md"
        self.answers([])

    def kill_stand_ins(self):
        found = subprocess.run(["pgrep", "-f", str(self.bin)], capture_output=True, text=True).stdout.split()
        for pid in found:
            try:
                os.kill(int(pid), signal.SIGKILL)
            except (ProcessLookupError, ValueError):
                pass

    def answers(self, items):
        (self.stub / "answers.json").write_text(json.dumps(items))

    def env(self, **extra):
        env = dict(os.environ, PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}", STUB_DIR=str(self.stub),
                   GITHUB_STEP_SUMMARY=str(self.summary), TMPDIR=str(self.tmp), THORBIS_SETTING_PAUSE="0.05",
                   THORBIS_SETTING_WINDOW="60", THORBIS_SETTING_POLLS="3")
        for key in ("THORBIS_SETTING_ALARM_CAP", "THORBIS_SETTING_LIMIT", "THORBIS_SETTING_GRACE",
                    "THORBIS_KEYBOARD_WARM_WATCHED"):
            env.pop(key, None)
        env.update(extra)
        return env

    def run_script(self, *args, sim=SIM, timeout=40, **extra):
        result = subprocess.run(["bash", str(SCRIPT), sim, str(self.cpu), *args], capture_output=True, text=True,
                                env=self.env(**extra), timeout=timeout)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def calls(self):
        path = self.stub / "calls.jsonl"
        return [" ".join(json.loads(line)) for line in path.read_text().splitlines()] if path.exists() else []

    def line(self):
        lines = (self.cpu / "treatment.txt").read_text().splitlines()
        self.assertEqual(len(lines), 1, lines)
        self.assertTrue(lines[0].startswith("SETTING keyboard-warm: started "), lines)
        self.assertLessEqual(len(lines[0]), 200)
        self.assertEqual(self.summary.read_text().splitlines(), ["- " + lines[0]])
        return lines[0]

    def assert_clean(self):
        # A stand-in killed with its process group may need a moment of CPU to end. The check ends
        # at the first look that finds none, and gives up at 10 s: a stand-in left running sleeps
        # 30 s, so it is still found, and a killed one needs far less than 10 s on any machine.
        deadline = time.monotonic() + 10
        while (subprocess.run(["pgrep", "-f", str(self.bin)], capture_output=True).returncode != 1
               and time.monotonic() < deadline):
            time.sleep(0.05)
        self.assertEqual(subprocess.run(["pgrep", "-f", str(self.bin)], capture_output=True).returncode, 1)
        self.assertEqual(list(self.tmp.iterdir()), [])

    def polls(self, n):
        """The calls of a run that launched and polled n times, then stopped the app and listed once more."""
        return [CENSUS_TEXT, TERMINATE_TEXT, LAUNCH_TEXT] + [CENSUS_TEXT] * n + [TERMINATE_TEXT, CENSUS_TEXT]

    # Yes

    def test_both_seen_and_still_running_after_the_app_stopped_is_yes(self):
        self.answers(answers_for(census(BASE, STARTING, UP, UP)))
        out = self.run_script()
        self.assertEqual(self.calls(), [CENSUS_TEXT, TERMINATE_TEXT, LAUNCH_TEXT, CENSUS_TEXT, CENSUS_TEXT,
                                        TERMINATE_TEXT, CENSUS_TEXT])
        self.assertRegex(self.line(), r"^SETTING keyboard-warm: started yes \(kbd 27 s, InputUI 26 s; launch exit 0; "
                                      r"kbd seen at \d+ s, InputUI seen at \d+ s; both still run after the app stopped\)$")
        self.assertIn("::notice::The keyboard processes ran at the warm-up's last process list", out)
        # The lower bound from the xpcproxy_sim rows, the commands and their exits are in the log.
        self.assertRegex(out, r"kbd seen: pid 10885, etime 27 s, \d+ s after the launch began; last seen as "
                              r"xpcproxy_sim at 3 s")
        self.assertRegex(out, r"InputUI seen: pid 10905, etime 26 s, .*xpcproxy_sim at 2 s")
        self.assertIn(f"+ {LAUNCH_TEXT} (alarm 90 s)\ncom.thorbis.field: 9850\nexit 0 (launch, ", out)
        self.assertIn(f"+ {CENSUS_TEXT} (alarm 30 s)\n", out)
        self.assert_clean()

    def test_already_running_before_the_launch_is_yes_and_launches_nothing(self):
        self.answers(answers_for(census(UP)))
        self.run_script()
        self.assertEqual(self.calls(), [CENSUS_TEXT])
        self.assertEqual(self.line(), "SETTING keyboard-warm: started yes (kbd - s, InputUI - s; already running "
                                      "before the launch; nothing was launched)")
        self.assert_clean()

    def test_one_already_running_gets_no_seconds(self):
        kbd_before = BASE + "10885   900    04:00 kbd\n"
        self.answers(answers_for(census(kbd_before, UP, UP)))
        self.run_script()
        self.assertRegex(self.line(), r"^SETTING keyboard-warm: started yes \(kbd - s, InputUI 26 s; launch exit 0; "
                                      r"kbd seen before the launch, InputUI seen at \d+ s;")

    def test_etime_forms_are_read_and_a_garbled_one_is_a_dash(self):
        for etime, shown in (("1-02:03:04", "93784"), ("01:02:03", "3723"), ("00:09", "9"), ("9", "-"),
                             ("1-02:03", "-"), ("abc", "-"), ("", None)):
            with self.subTest(etime=etime):
                for path in (self.cpu / "treatment.txt", self.summary, self.stub / "calls.jsonl"):
                    if path.exists():
                        path.unlink()
                for count in self.stub.glob("count-*"):
                    count.unlink()
                up = BASE + f"10885   900    {etime} kbd\n10905   900    00:26 InputUI\n"
                self.answers(answers_for(census(BASE, up, up)))
                self.run_script()
                line = self.line()
                if shown is None:
                    # Three fields: the row is ignored, so kbd is not there.
                    self.assertTrue(line.startswith("SETTING keyboard-warm: started no (kbd - s, InputUI 26 s; kbd "
                                                    "not running after the app stopped; kbd rows elsewhere 1;"), line)
                else:
                    self.assertTrue(line.startswith(f"SETTING keyboard-warm: started yes (kbd {shown} s, "
                                                    "InputUI 26 s;"), line)

    # No

    def test_never_seen_within_the_window_is_no(self):
        self.answers(answers_for(census(BASE)))
        began = time.monotonic()
        out = self.run_script()
        self.assertLess(time.monotonic() - began, 15)
        self.assertEqual(self.line(), "SETTING keyboard-warm: started no (kbd - s, InputUI - s; kbd and InputUI not "
                                      "running after the app stopped; kbd rows elsewhere 1; launch exit 0; kbd seen never, InputUI seen never)")
        self.assertIn("::warning::The keyboard processes were not seen running after the warm-up", out)
        self.assertEqual(self.calls()[-2:], [TERMINATE_TEXT, CENSUS_TEXT])
        self.assertEqual(self.calls(), self.polls(3))
        self.assert_clean()

    def test_input_ui_stuck_as_xpcproxy_sim_is_no(self):
        self.answers(answers_for(census(BASE, STARTING, KBD_ONLY)))
        self.run_script()
        self.assertEqual(self.calls(), self.polls(3))
        self.assertRegex(self.line(), r"^SETTING keyboard-warm: started no \(kbd 27 s, InputUI - s; InputUI not running "
                                      r"after the app stopped \(1 still xpcproxy_sim\); kbd rows elsewhere 1; launch exit 0; kbd seen at "
                                      r"\d+ s, InputUI seen never\)$")

    def test_seen_but_gone_after_the_app_stopped_is_no(self):
        self.answers(answers_for(census(BASE, UP, BASE)))
        self.run_script()
        self.assertTrue(self.line().startswith("SETTING keyboard-warm: started no (kbd 27 s, InputUI 26 s; kbd and "
                                               "InputUI not running after the app stopped; kbd rows elsewhere 1; launch exit 0;"))

    def test_kbd_under_another_parent_is_not_counted(self):
        stray = BASE + "10885     1    00:27 kbd\n10905   900    00:26 InputUI\n"
        self.answers(answers_for(census(BASE, stray, stray)))
        self.run_script()
        self.assertTrue(self.line().startswith("SETTING keyboard-warm: started no (kbd - s, InputUI 26 s; kbd not "
                                               "running after the app stopped; kbd rows elsewhere 2;"), self.line())

    def test_a_launch_that_fails_polls_nothing_and_is_no(self):
        self.answers(answers_for(census(BASE), **{LAUNCH: [{"rc": 4, "err": "An error was encountered\n"}]}))
        out = self.run_script()
        self.assertEqual(self.calls(), [CENSUS_TEXT, TERMINATE_TEXT, LAUNCH_TEXT, TERMINATE_TEXT, CENSUS_TEXT])
        self.assertIn("stderr:\nAn error was encountered\nexit 4 (launch, ", out)
        self.assertEqual(self.line(), "SETTING keyboard-warm: started no (kbd - s, InputUI - s; kbd and InputUI not "
                                      "running; the launch failed; kbd rows elsewhere 1; launch exit 4; kbd seen never, InputUI seen never)")

    def test_skip_mode_runs_nothing_and_is_no(self):
        self.answers(answers_for(census(UP)))
        out = self.run_script("skip", "the app could not be installed")
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.line(), "SETTING keyboard-warm: started no (kbd - s, InputUI - s; skipped: the app could "
                                      "not be installed; nothing was run)")
        self.assertIn("::warning::The keyboard processes were not seen running after the warm-up", out)
        self.assertEqual(list(self.tmp.iterdir()), [])

    def test_skip_mode_shows_odd_characters_as_question_marks(self):
        self.run_script("skip", "a$(b)`c`" + "x" * 100)
        self.assertEqual(self.line(), "SETTING keyboard-warm: started no (kbd - s, InputUI - s; skipped: a??b??c?"
                                      + "x" * 72 + "; nothing was run)")
        self.assertEqual(self.calls(), [])

    def test_no_simulator_id_runs_nothing_and_is_no(self):
        self.answers(answers_for(census(UP)))
        self.run_script(sim="")
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.line(), "SETTING keyboard-warm: started no (kbd - s, InputUI - s; no simulator id; "
                                      "nothing was run)")

    def test_near_names_under_launchd_sim_are_not_counted(self):
        near = BASE + ("10885   900    00:20 kbdx\n10886   900    00:20 xkbd\n"
                       "10905   900    00:20 InputUIx\n10906   900    00:20 TextInputUI\n")
        self.answers(answers_for(census(BASE, near, near)))
        out = self.run_script()
        self.assertEqual(self.line(), "SETTING keyboard-warm: started no (kbd - s, InputUI - s; kbd and InputUI not "
                                      "running after the app stopped; kbd rows elsewhere 1; launch exit 0; kbd seen never, "
                                      "InputUI seen never)")
        self.assertNotIn("kbdx", out)
        self.assertNotIn("TextInputUI", out)

    def test_no_kbd_row_anywhere_reads_kbd_rows_elsewhere_0(self):
        bare = "    1     0    10:00 launchd\n  900     1    08:00 launchd_sim\n"
        self.answers(answers_for(census(bare)))
        self.run_script()
        self.assertEqual(self.line(), "SETTING keyboard-warm: started no (kbd - s, InputUI - s; kbd and InputUI not "
                                      "running after the app stopped; kbd rows elsewhere 0; launch exit 0; kbd seen never, "
                                      "InputUI seen never)")

    def test_kbd_rows_elsewhere_is_the_most_in_any_one_list(self):
        bare = "    1     0    10:00 launchd\n  900     1    08:00 launchd_sim\n"
        stray = bare + "10885     1    00:27 kbd\n10886   777    00:27 kbd\n10905   900    00:26 InputUI\n"
        self.answers(answers_for(census(bare, stray, bare)))
        self.run_script()
        self.assertIn("; kbd rows elsewhere 2; ", self.line())

    def test_each_list_prints_its_row_count_and_only_the_rows_that_matter(self):
        crowd = "".join(f"{2000 + n:5d}     1    01:00 daemon{n}\n" for n in range(700))
        self.answers(answers_for(census(BASE + crowd, UP + crowd, UP + crowd)))
        out = self.run_script()
        self.assertNotIn("daemon", out)
        self.assertNotIn("backboardd", out)
        self.assertEqual(out.count("(705 rows; only launchd_sim, kbd, InputUI and xpcproxy_sim rows are shown)"), 1)
        self.assertEqual(out.count("(707 rows; only launchd_sim, kbd, InputUI and xpcproxy_sim rows are shown)"), 2)
        self.assertIn("10885   900    00:27 kbd\n10905   900    00:26 InputUI\n(707 rows;", out)
        self.assertTrue(self.line().startswith("SETTING keyboard-warm: started yes (kbd 27 s, InputUI 26 s;"))

    def test_a_list_in_an_odd_format_shows_its_first_rows(self):
        odd = "PID PPID ELAPSED USER UCOMM\n" + "".join(f"{n} 1 01:00 runner d{n}\n" for n in range(9))
        self.answers(answers_for(census(odd)))
        out = self.run_script()
        self.assertIn("PID PPID ELAPSED USER UCOMM\n0 1 01:00 runner d0\n1 1 01:00 runner d1\n2 1 01:00 runner d2\n"
                      "3 1 01:00 runner d3\n(10 rows; only", out)
        self.assertIn("started not known (", self.line())

    # Not known

    def test_a_final_list_that_fails_is_not_known_even_when_both_were_seen(self):
        self.answers(answers_for(census(BASE, UP) + [{"rc": 1, "err": "ps: bad\n"}]))
        self.run_script()
        self.assertRegex(self.line(), r"^SETTING keyboard-warm: started not known \(kbd 27 s, InputUI 26 s; last "
                                      r"process list exit 1, launchd_sim count -; launch exit 0;")

    def test_a_final_list_stopped_by_its_alarm_is_not_known_and_nothing_is_left(self):
        self.answers(answers_for(census(BASE, UP) + [{"sleep": 30, "deaf": True}]))
        began = time.monotonic()
        # A 3 s alarm: every other call here ends in well under 1 s, even on a busy machine.
        out = self.run_script(THORBIS_SETTING_ALARM_CAP="3")
        # The stand-in ignores SIGALRM, so it is killed 2 s after its alarm.
        self.assertLess(time.monotonic() - began, 12)
        self.assertIn("exit 142 (census-final: stopped by its 3 s alarm", out)
        self.assertTrue(self.line().startswith("SETTING keyboard-warm: started not known (kbd 27 s, InputUI 26 s; "
                                               "last process list exit 142,"), self.line())
        self.assert_clean()

    def test_a_poll_stopped_by_its_alarm_does_not_count_and_is_noted(self):
        self.answers(answers_for([{"out": BASE}, {"sleep": 30, "deaf": True}, {"out": BASE}]))
        out = self.run_script(THORBIS_SETTING_ALARM_CAP="3")
        self.assertIn("exit 142 (census-1: stopped by its 3 s alarm", out)
        self.assertIn("a poll could not be read", self.line())
        self.assert_clean()

    def test_a_final_result_that_cannot_be_read_never_keeps_the_last_polls_values(self):
        # The final list shows neither process, and its result file cannot be written or read: the
        # values from the poll that saw both must not carry over into a yes.
        self.answers(answers_for(census(BASE, UP) + [{"out": BASE, "block": "census-final.read"}]))
        out = self.run_script()
        self.assertIn("could not read", out)
        self.assertRegex(self.line(), r"^SETTING keyboard-warm: started not known \(kbd 27 s, InputUI 26 s; last "
                                      r"process list exit 0, launchd_sim count -; launch exit 0;")
        self.assert_clean()

    def test_a_poll_result_that_cannot_be_read_counts_as_a_poll_not_read(self):
        self.answers(answers_for([{"out": BASE}, {"out": UP, "block": "census-1.read"}, {"out": BASE}]))
        out = self.run_script()
        self.assertIn("could not read", out)
        self.assertNotIn("kbd seen: pid", out)
        self.assertIn("a poll could not be read", self.line())
        self.assert_clean()

    def test_a_first_result_that_cannot_be_read_is_not_taken_as_already_running(self):
        self.answers(answers_for([{"out": UP, "block": "census-0.read"}, {"out": BASE}]))
        self.run_script()
        self.assertNotIn("already running", self.line())
        self.assertTrue(self.line().startswith("SETTING keyboard-warm: started no (kbd - s, InputUI - s;"), self.line())

    def test_two_launchd_sim_is_not_known(self):
        two = UP + " 901     1    08:00 launchd_sim\n"
        self.answers(answers_for(census(BASE, two, two)))
        out = self.run_script()
        self.assertIn("After the app stopped: launchd_sim 2; kbd -; InputUI -", out)
        self.assertEqual(self.line(), "SETTING keyboard-warm: started not known (kbd - s, InputUI - s; last process list "
                                      "exit 0, launchd_sim count 2; launch exit 0; kbd seen never, InputUI seen never)")

    def test_no_launchd_sim_is_not_known(self):
        none = "    1     0    10:00 launchd\n10885     1    00:27 kbd\n"
        self.answers(answers_for(census(none)))
        self.run_script()
        self.assertTrue(self.line().startswith("SETTING keyboard-warm: started not known (kbd - s, InputUI - s; last "
                                               "process list exit 0, launchd_sim count 0;"))

    def test_empty_or_garbled_output_is_never_yes(self):
        for text in ("", "garbage\n", "kbd InputUI launchd_sim\n", "1 2 3 4 5 6\n", "x 900 00:01 kbd\n"):
            with self.subTest(text=text):
                for path in (self.cpu / "treatment.txt", self.summary):
                    if path.exists():
                        path.unlink()
                for count in self.stub.glob("count-*"):
                    count.unlink()
                self.answers(answers_for(census(text)))
                self.run_script()
                self.assertIn("started not known (", self.line())

    def test_a_launch_stopped_by_its_alarm_is_not_known_unless_both_run(self):
        self.answers(answers_for(census(BASE), **{LAUNCH: [{"sleep": 30, "deaf": True}]}))
        began = time.monotonic()
        out = self.run_script(THORBIS_SETTING_ALARM_CAP="3")
        self.assertLess(time.monotonic() - began, 15)
        self.assertIn("exit 142 (launch: stopped by its 3 s alarm", out)
        self.assertEqual(self.line(), "SETTING keyboard-warm: started not known (kbd - s, InputUI - s; the launch was "
                                      "stopped by its alarm and may still finish; launch exit 142; kbd seen never, InputUI seen never)")
        self.assert_clean()

    def test_the_whole_script_limit_reads_not_known(self):
        # The first list sets off the watchdog's limit while it runs, so the cut always lands in it.
        self.answers(answers_for([{"sleep": 30, "deaf": True, "watchdog_alarm": True}]))
        began = time.monotonic()
        out = self.run_script(THORBIS_SETTING_LIMIT="60", THORBIS_SETTING_GRACE="1")
        self.assertLess(time.monotonic() - began, 8)
        self.assertIn("Keyboard warm-up: the script ran past its 60 s limit; SIGALRM to it\n", out)
        self.assertIn("SIGKILL to its process group", out)
        self.assertEqual(self.line(), "SETTING keyboard-warm: started not known (kbd - s, InputUI - s; stopped at its "
                                      "60 s limit)")
        self.assertEqual(self.calls(), [CENSUS_TEXT])
        self.assert_clean()

    def test_the_limit_is_a_real_clock(self):
        # A real 1 s limit. Where the script is when it lands depends on the machine's speed, so only
        # what holds wherever it lands is asserted.
        self.answers(answers_for([{"sleep": 30, "deaf": True}]))
        began = time.monotonic()
        out = self.run_script(THORBIS_SETTING_LIMIT="1", THORBIS_SETTING_GRACE="1")
        self.assertLess(time.monotonic() - began, 8)
        self.assertIn("Keyboard warm-up: the script ran past its 1 s limit; SIGALRM to it\n", out)
        self.assertIn(self.line(), ["SETTING keyboard-warm: started not known (kbd - s, InputUI - s; stopped at its "
                                    "1 s limit)",
                                    "SETTING keyboard-warm: started not known (kbd - s, InputUI - s; the script ended "
                                    "with status 142 before its verdict)"])
        self.assertLessEqual(len(self.calls()), 1)
        self.assert_clean()

    def test_a_run_cut_short_writes_not_known_from_its_own_trap_and_stops_the_app(self):
        # The launch sets off the watchdog's limit while it runs, so the cut always lands in it. The
        # outer SIGALRM waits for the launch in hand (killed 2 s after its 5 s alarm); then the
        # script's trap writes the line and stops the app it launched, well inside the grace.
        self.answers(answers_for(census(BASE), **{LAUNCH: [{"sleep": 30, "deaf": True, "watchdog_alarm": True}]}))
        out = self.run_script(THORBIS_SETTING_LIMIT="60", THORBIS_SETTING_GRACE="15", THORBIS_SETTING_ALARM_CAP="5")
        self.assertIn("Keyboard warm-up: the script ran past its 60 s limit; SIGALRM to it\n", out)
        self.assertIn("Keyboard warm-up: got SIGALRM", out)
        self.assertNotIn("SIGKILL", out)
        self.assertEqual(self.line(), "SETTING keyboard-warm: started not known (kbd - s, InputUI - s; the script ended "
                                      "with status 142 before its verdict)")
        self.assertEqual(self.calls()[-2:], [LAUNCH_TEXT, TERMINATE_TEXT])
        self.assert_clean()

    def test_the_poll_ends_at_its_window(self):
        # A real 2 s window and no count. How many polls fit depends on the machine's speed, so only
        # what holds at any speed is asserted: no poll starts once the window has ended, and the
        # pauses alone (0.3 s each) pass 2 s by the 8th poll, so the window ends it by then.
        self.answers(answers_for(census(BASE)))
        out = self.run_script(THORBIS_SETTING_WINDOW="2", THORBIS_SETTING_PAUSE="0.3", THORBIS_SETTING_POLLS="")
        polls = re.findall(r"^Poll (\d+), (\d+) s after the launch began", out, re.M)
        self.assertGreaterEqual(len(polls), 1)
        self.assertLessEqual(len(polls), 8)
        self.assertEqual([int(k) for k, _ in polls], list(range(1, len(polls) + 1)))
        for _, seconds in polls[:-1]:
            self.assertLess(int(seconds), 2)
        self.assertEqual(self.calls(), self.polls(len(polls)))

    def test_a_window_of_0_makes_one_poll(self):
        self.answers(answers_for(census(BASE)))
        out = self.run_script(THORBIS_SETTING_WINDOW="0", THORBIS_SETTING_POLLS="")
        self.assertEqual(len(re.findall(r"^Poll \d+, ", out, re.M)), 1)
        self.assertEqual(self.calls(), self.polls(1))

    def test_a_window_not_yet_ended_lets_the_poll_run_to_30_polls(self):
        # 30 polls of a window no run reaches: only the loop's own 30 polls can end it.
        self.answers(answers_for(census(BASE)))
        out = self.run_script(THORBIS_SETTING_POLLS="", THORBIS_SETTING_WINDOW="100000", timeout=120)
        polls = re.findall(r"^Poll (\d+), ", out, re.M)
        self.assertEqual(polls, [str(k) for k in range(1, 31)])
        self.assertEqual(self.calls(), self.polls(30))
        self.assertTrue(self.line().startswith("SETTING keyboard-warm: started no (kbd - s, InputUI - s; kbd and "
                                               "InputUI not running after the app stopped;"), self.line())

    def test_the_poll_count_ends_the_poll(self):
        # Both run from the third poll on: a count of 2 ends the poll before it, so they are first
        # seen in the list after the app stopped, which gives no seconds.
        self.answers(answers_for(census(BASE, BASE, BASE, UP)))
        self.run_script(THORBIS_SETTING_POLLS="2")
        self.assertEqual(self.calls(), self.polls(2))
        self.assertEqual(self.line(), "SETTING keyboard-warm: started yes (kbd - s, InputUI - s; launch exit 0; kbd seen "
                                      "never, InputUI seen never; both still run after the app stopped)")

    def test_a_poll_count_that_is_not_a_plain_number_is_ignored(self):
        for value in ("2x", " 2", "2.0", "-2", "+2", "two"):
            with self.subTest(value=value):
                for path in (self.cpu / "treatment.txt", self.summary, self.stub / "calls.jsonl"):
                    if path.exists():
                        path.unlink()
                for count in self.stub.glob("count-*"):
                    count.unlink()
                self.answers(answers_for(census(BASE, BASE, BASE, UP)))
                self.run_script(THORBIS_SETTING_POLLS=value)
                self.assertEqual(self.calls(), self.polls(3))
                self.assertTrue(self.line().startswith("SETTING keyboard-warm: started yes (kbd 27 s, InputUI 26 s;"),
                                self.line())

    # The record

    def test_the_line_shows_in_the_cpu_load_tables_budget_block(self):
        self.answers(answers_for(census(BASE, UP, UP)))
        self.run_script()
        self.write_record()
        result = subprocess.run([sys.executable, "-I", str(ROOT / "scripts" / "ci_cpu_load.py"), "read",
                                 str(self.cpu / "cpu-load.txt")], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("\nbudget treatment " + self.line() + "\n", result.stdout)
        budget = [line for line in result.stdout.splitlines() if line.startswith("BUDGET 2 ")]
        self.assertEqual(len(budget), 1, result.stdout)
        self.assertIn(" plan=- applied=- ", budget[0])

    def write_record(self):
        t0 = 1795598000.0

        def iso(t):
            return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + ".000Z"
        record = [f"{iso(t0 - 1)}\tstart\tci_cpu_load 2\tinterval 1.0\tps -Ao pid=,time=,ucomm=\tpid 4971",
                  f"{iso(t0 - 1)}\tncpu\t2\tsysctl 2"]
        for k in range(5):
            record.append(f"{iso(t0 + k)}\tsample\t{k + 1}\tload 1.00 1.00 1.00\tps 100 ms\tlines 9\tunread 0\t"
                          f"busy {0 if k == 0 else 1.0:.2f}")
            record.append("p\t%5d %9s %-16s" % (27095, "0:%02d.00" % (10 + k), "Thorbis"))
        record.append(f"{iso(t0 + 5)}\tstop\tsamples 5\tmissed 0\trecorder cpu 0.10\tps cpu 0.10\twall 5.0\twhy signal")
        (self.cpu / "cpu-load.txt").write_text("\n".join(record) + "\n")

    def test_the_longest_reasons_keep_the_line_within_200_characters(self):
        long_etime = BASE + "10885   900    999-23:59:59 kbd\n10905   900    999-23:59:59 xpcproxy_sim\n"
        self.answers(answers_for(census(BASE, long_etime, long_etime)))
        self.run_script()
        self.line()

    # The script itself

    def test_the_script_keeps_to_bash_3_2_and_always_exits_zero(self):
        text = SCRIPT.read_text()
        code = "\n".join(line.split(" #", 1)[0] for line in text.splitlines() if not line.lstrip().startswith("#"))
        for construct in ("declare -A", "local -A", "mapfile", "readarray", "wait -n", ",,}", "^^}", "@Q}", "[[ -v",
                          "local -n", "coproc", "|&", "&>>", "[-1]}", "EPOCHSECONDS", "EPOCHREALTIME", "timeout ",
                          "date -d", "date -r", "sed -i", "grep -P", "stat -c", "readlink -f", ">/dev/null",
                          "2>/dev/null", "|| true", "set -e", "$(xcrun", "$(ps", "| xcrun", "| ps"):
            self.assertNotIn(construct, code, construct)
        self.assertTrue(os.access(SCRIPT, os.X_OK))
        self.assertTrue(text.startswith("#!/usr/bin/env bash\n"))
        self.assertEqual(subprocess.run(["bash", "-n", str(SCRIPT)]).returncode, 0)
        for args in ([], [SIM]):
            result = subprocess.run(["bash", str(SCRIPT)] + args, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, args)
            self.assertIn("usage", result.stdout)

    def test_shellcheck_passes_when_installed(self):
        shellcheck = shutil.which("shellcheck")
        if shellcheck is None:
            self.skipTest("shellcheck is not installed here")
        result = subprocess.run([shellcheck, str(SCRIPT)], capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_the_alarms_and_the_limit_are_the_ones_the_design_counts(self):
        text = SCRIPT.read_text()
        self.assertIn("\nlimit=240\n", text)
        self.assertIn("\ngrace=20\n", text)
        self.assertIn("\nwindow=120\n", text)
        self.assertIn("THORBIS_SETTING_POLLS ends the poll", text)
        alarms = {"run census-0 30 ": 1, "run stop-before 30 ": 1, "run launch 90 ": 1, 'run "census-$k" 30 ': 1,
                  "run stop-after 30 ": 1, "run census-final 30 ": 1, "run stop-late 10 ": 1}
        for call, count in alarms.items():
            self.assertEqual(text.count(call), count, call)
        self.assertEqual(len(re.findall(r"\n\s*run \S+ \d+ ", text)), len(alarms))
        # At most 30 polls, and the window ends them sooner.
        self.assertEqual(len(re.findall(r"for k in ((?:\d+ )+\d+); do", text)), 1)
        self.assertEqual(re.search(r"for k in ((?:\d+ )+\d+); do", text).group(1).split(), [str(n) for n in range(1, 31)])
        # The script can not outlast its limit and grace: 260 s, about 4.4 of the job's 120 minutes.
        self.assertEqual(240 + 20, 260)

    def test_the_app_is_launched_on_the_screen_that_focuses_a_field(self):
        text = SCRIPT.read_text()
        self.assertIn('"$bundle" --paper-preview --paper-preview-screen onboard-signup\n', text)
        self.assertIn("\nbundle=com.thorbis.field\n", text)

    # The workflow

    def test_both_ui_jobs_call_it_last_in_the_warm_step_and_in_skip_mode_when_nothing_was_installed(self):
        workflow = WORKFLOW.read_text()
        jobs = dict(re.findall(r"\n  ([a-z-]+):\n(.*?)(?=\n  [a-z-]+:\n|\Z)", workflow, re.S))
        call = ('          scripts/ci-keyboard-warm.sh "$simulator_id" "${{ runner.temp }}/cpu-load" \\\n'
                '            || echo "::warning::The keyboard warm-up exited $?; the tests run as planned"\n')

        def skip(reason):
            return ('            scripts/ci-keyboard-warm.sh "$simulator_id" "${{ runner.temp }}/cpu-load" skip '
                    f'"{reason}" \\\n'
                    '              || echo "::warning::The keyboard warm-up exited $?; the tests run as planned"\n'
                    '            exit 0\n')
        for job in ("ui", "ui-ipad"):
            with self.subTest(job=job):
                step = jobs[job].split("- name: Unpack the build and warm the simulator\n", 1)[1].split("\n      - ", 1)[0] + "\n"
                self.assertTrue(step.endswith(call), step[-400:])
                order = [step.index('xcrun simctl bootstatus "$simulator_id" -b\n'),
                         step.index(skip("the build carries no app")),
                         step.index(skip("the app could not be installed")),
                         step.index("while (( SECONDS - begun < 240 )); do\n"),
                         step.index('echo "Busiest processes:"\n'), step.index(call)]
                self.assertEqual(order, sorted(order))
                self.assertEqual(step.count("scripts/ci-keyboard-warm.sh"), 3)
                self.assertEqual(step.count("exit 0\n"), 2)
                self.assertNotIn("timeout-minutes", step)
                run_step = jobs[job].split("- name: Unpack the build and warm the simulator\n", 1)[1]
                self.assertIn("THORBIS_CPU_LOAD: ${{ runner.temp }}/cpu-load\n", run_step)
        self.assertEqual(workflow.count(call), 2)
        self.assertEqual(workflow.count("scripts/ci-keyboard-warm.sh \""), 6)
        self.assertIn("run: python3 -m unittest -v scripts.tests.test_ci_keyboard_warm\n", jobs["controls-lint"])

    def test_a_change_to_the_script_runs_the_ipad_jobs(self):
        self.assertIn("    scripts/ci-keyboard-warm.sh) echo true; exit 0 ;;\n", SCOPE.read_text())


if __name__ == "__main__":
    unittest.main()
