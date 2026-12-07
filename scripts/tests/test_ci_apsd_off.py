"""Drive scripts/ci-apsd-off.sh (BYR-1896) with stand-ins for the macOS commands it runs.

This machine is Linux, so xcrun and ps are one small Python program put first on PATH under each
name. It notes every call and answers from a list of (pattern, answers) the test writes: the first
pattern that matches the command line gives the answer, the n-th call the n-th answer (the last one
repeats). The answers' texts are invented; nothing here has run on macOS or in a simulator. perl,
awk and bash are the real ones. Every wait is bounded.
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
SCRIPT = ROOT / "scripts" / "ci-apsd-off.sh"
WORKFLOW = ROOT / ".github" / "workflows" / "ios.yml"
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
    if reply.get("deaf"):
        signal.signal(signal.SIGALRM, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    sys.stdout.write(reply.get("out", ""))
    sys.stdout.flush()
    sys.stderr.write(reply.get("err", ""))
    time.sleep(reply.get("sleep", 0))
    sys.exit(reply.get("rc", 0))
    """)

SIM = "AAAAAAAA-1111-2222-3333-444444444444"
LIST = "PID\tStatus\tLabel\n1450\t0\tcom.apple.apsd\n77\t0\tcom.apple.backboardd\n"
LIST_NO_APSD = "PID\tStatus\tLabel\n77\t0\tcom.apple.backboardd\n"
CENSUS = (" 1   0 root 10:00 launchd\n"
          " 900      1 runner 08:00 launchd_sim\n"
          " 1450   900 runner 07:00 apsd\n"
          " 2793     1 root 09:00 diagnosticd\n"
          " 1460     1 root 09:00 apsd\n")
CENSUS_NO_APSD = CENSUS.replace(" 1450   900 runner 07:00 apsd\n", "")
LIST_CALL = r"^xcrun simctl spawn \S+ launchctl list$"
BOOTOUT = r"^xcrun simctl spawn \S+ launchctl bootout system/com\.apple\.apsd$"
GONE = r"^ps -p 1450 -o pid=,ucomm=$"
CENSUS_CALL = r"^ps -Ao pid=,ppid=,user=,etime=,ucomm=$"
# The plan of the one swapped repeat (BYR-1896): these shards stop the push daemon, the rest are left alone.
STOPPED = ("phone2", "phone3", "phone6", "ipad1")
LEFT_ALONE = ("phone1", "phone4", "phone5", "ipad2")


def left_line(shown):
    """The line of a shard left alone; `shown` is the shard name as the line shows it."""
    return f"SETTING apsd-off: left alone (shard {shown}; plan: stopped on phone2 phone3 phone6 ipad1)"


def good(**change):
    """The answers of a run in which apsd is booted out and gone; `change` replaces one of them."""
    answers = {LIST_CALL: [{"out": LIST}, {"out": LIST_NO_APSD}], BOOTOUT: [{}], GONE: [{"rc": 1}],
               CENSUS_CALL: [{"out": CENSUS_NO_APSD}]}
    answers.update(change)
    return [[pattern, replies] for pattern, replies in answers.items()]


class ApsdOffTests(unittest.TestCase):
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

    def run_script(self, sim=SIM, timeout=30, shard="phone2", **extra):
        env = dict(os.environ, PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}", STUB_DIR=str(self.stub),
                   GITHUB_STEP_SUMMARY=str(self.summary), TMPDIR=str(self.tmp), THORBIS_SETTING_PAUSE="0.05")
        for key in ("THORBIS_SETTING_ALARM_CAP", "THORBIS_SETTING_LIMIT", "THORBIS_SETTING_GRACE",
                    "THORBIS_APSD_OFF_WATCHED"):
            env.pop(key, None)
        env.update(extra)
        result = subprocess.run(["bash", str(SCRIPT), sim, str(self.cpu), shard], capture_output=True, text=True,
                                env=env, timeout=timeout)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def calls(self):
        path = self.stub / "calls.jsonl"
        return [" ".join(json.loads(line)) for line in path.read_text().splitlines()] if path.exists() else []

    def line(self):
        lines = (self.cpu / "treatment.txt").read_text().splitlines()
        self.assertEqual(len(lines), 1, lines)
        self.assertTrue(lines[0].startswith("SETTING apsd-off: applied "), lines)
        self.assertLessEqual(len(lines[0]), 200)
        return lines[0]

    def assert_no_stand_in_left(self):
        time.sleep(0.2)
        self.assertEqual(subprocess.run(["pgrep", "-f", str(self.bin)], capture_output=True).returncode, 1)

    def test_boots_apsd_out_and_proves_it_gone(self):
        self.answers(good())
        out = self.run_script()
        self.assertEqual(self.calls(), [
            f"xcrun simctl spawn {SIM} launchctl list",
            f"xcrun simctl spawn {SIM} launchctl bootout system/com.apple.apsd",
            "ps -p 1450 -o pid=,ucomm=",
            f"xcrun simctl spawn {SIM} launchctl list",
            "ps -Ao pid=,ppid=,user=,etime=,ucomm="])
        self.assertEqual(self.line(), "SETTING apsd-off: applied yes (bootout exit 0; launchctl list has no "
                                      "com.apple.apsd; no apsd under launchd_sim; old pid gone: yes)")
        self.assertIn("::notice::The simulator's push daemon is stopped", out)
        self.assertIn("- SETTING apsd-off: applied yes (", self.summary.read_text())
        self.assertEqual(list(self.tmp.iterdir()), [])

    def test_a_bootout_that_fails_is_no(self):
        self.answers(good(**{BOOTOUT: [{"rc": 5, "err": "Boot-out failed: 5: Input/output error\n"}],
                             LIST_CALL: [{"out": LIST}], GONE: [{"out": " 1450 apsd\n"}]}))
        out = self.run_script()
        self.assertIn("stderr:\nBoot-out failed: 5: Input/output error\nexit 5 (bootout)", out)
        self.assertIn("apsd pid 1450 gone: no", out)
        self.assertEqual(self.calls().count("ps -p 1450 -o pid=,ucomm="), 5)
        self.assertEqual(self.line(), "SETTING apsd-off: applied no (bootout exit 5; launchctl list still has com.apple.apsd)")

    def test_a_bootout_stopped_by_its_alarm_is_not_known_whatever_follows(self):
        self.answers(good(**{BOOTOUT: [{"sleep": 30, "deaf": True}]}))
        began = time.monotonic()
        out = self.run_script(THORBIS_SETTING_ALARM_CAP="1")
        # The stand-in ignores SIGALRM, so it is killed 2 s after its alarm.
        self.assertLess(time.monotonic() - began, 10)
        self.assertIn("exit 142 (bootout: stopped by its 1 s alarm)", out)
        self.assertIn("applied not known (bootout stopped by its alarm", self.line())
        self.assert_no_stand_in_left()

    def test_no_apsd_in_the_list_stops_nothing(self):
        self.answers(good(**{LIST_CALL: [{"out": LIST_NO_APSD}]}))
        self.run_script()
        self.assertEqual(self.calls(), [f"xcrun simctl spawn {SIM} launchctl list"])
        self.assertEqual(self.line(), "SETTING apsd-off: applied no (launchctl list (exit 0) has no com.apple.apsd; "
                                      "nothing was stopped)")

    def test_a_list_that_fails_stops_nothing(self):
        self.answers(good(**{LIST_CALL: [{"rc": 1, "err": "no such device\n"}]}))
        self.run_script()
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(self.line(), "SETTING apsd-off: applied no (launchctl list in the simulator exited 1; "
                                      "nothing was stopped)")

    def test_apsd_still_listed_after_is_no(self):
        self.answers(good(**{LIST_CALL: [{"out": LIST}]}))
        self.run_script()
        self.assertEqual(self.line(), "SETTING apsd-off: applied no (bootout exit 0; launchctl list still has com.apple.apsd)")

    def test_apsd_still_under_launchd_sim_is_no(self):
        self.answers(good(**{CENSUS_CALL: [{"out": CENSUS}]}))
        out = self.run_script()
        # The host's own apsd (pid 1460, parent launchd) is not counted.
        self.assertIn("apsd under launchd_sim now: 1450\n", out)
        self.assertEqual(self.line(), "SETTING apsd-off: applied no (bootout exit 0; apsd under launchd_sim: pid 1450)")

    def test_a_census_that_fails_is_not_known(self):
        self.answers(good(**{CENSUS_CALL: [{"rc": 1}]}))
        self.run_script()
        self.assertEqual(self.line(), "SETTING apsd-off: applied not known (bootout exit 0, launchctl list after "
                                      "exit 0, census exit 1)")

    def test_no_simulator_id_stops_nothing(self):
        self.answers(good())
        self.run_script(sim="")
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.line(), "SETTING apsd-off: applied no (no simulator id, so nothing was stopped)")

    def test_cut_by_its_outer_limit_reads_not_known(self):
        self.answers(good(**{LIST_CALL: [{"sleep": 30, "deaf": True}]}))
        began = time.monotonic()
        out = self.run_script(THORBIS_SETTING_LIMIT="1", THORBIS_SETTING_GRACE="1")
        self.assertLess(time.monotonic() - began, 8)
        self.assertIn("SIGKILL to its process group", out)
        self.assertEqual(self.line(), "SETTING apsd-off: applied not known (stopped at its 1 s limit)")
        self.assertIn("- SETTING apsd-off: applied not known (stopped at its 1 s limit)", self.summary.read_text())
        self.assert_no_stand_in_left()
        self.assertEqual(list(self.tmp.iterdir()), [])

    def test_a_run_cut_short_writes_not_known_from_its_own_trap(self):
        # The outer SIGALRM waits for the command in hand (killed 2 s after its 2 s alarm); then the
        # script's trap writes the line itself, well inside the grace.
        self.answers(good(**{LIST_CALL: [{"sleep": 30, "deaf": True}]}))
        out = self.run_script(THORBIS_SETTING_LIMIT="1", THORBIS_SETTING_GRACE="15", THORBIS_SETTING_ALARM_CAP="2")
        self.assertIn("Push daemon off: got SIGALRM", out)
        self.assertNotIn("SIGKILL", out)
        self.assertEqual(self.line(), "SETTING apsd-off: applied not known (the script ended with status 142 "
                                      "before its verdict)")
        self.assertEqual(list(self.tmp.iterdir()), [])

    def test_the_line_shows_in_the_cpu_load_tables_budget_block(self):
        self.answers(good())
        self.run_script()
        self.write_record()
        result = subprocess.run([sys.executable, "-I", str(ROOT / "scripts" / "ci_cpu_load.py"), "read",
                                 str(self.cpu / "cpu-load.txt")], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("budget treatment SETTING apsd-off: applied yes (", result.stdout)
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

    def left_alone_line(self, shown):
        lines = (self.cpu / "treatment.txt").read_text().splitlines()
        self.assertEqual(lines, [left_line(shown)])
        self.assertEqual(self.summary.read_text().splitlines(), ["- " + left_line(shown)])
        return lines[0]

    def test_each_of_the_eight_shards_takes_its_branch_of_the_plan(self):
        for shard in STOPPED + LEFT_ALONE:
            with self.subTest(shard=shard):
                for path in (self.cpu / "treatment.txt", self.summary, self.stub / "calls.jsonl"):
                    if path.exists():
                        path.unlink()
                for count in self.stub.glob("count-*"):
                    count.unlink()
                self.answers(good())
                out = self.run_script(shard=shard)
                if shard in STOPPED:
                    self.assertEqual(len(self.calls()), 5)
                    self.assertTrue(self.line().startswith("SETTING apsd-off: applied yes ("))
                    self.assertNotIn("left alone", out)
                else:
                    self.assertEqual(self.calls(), [])
                    self.left_alone_line(shard)
                    self.assertIn(left_line(shard) + "\n", out)
                    self.assertNotIn("::warning::", out)
                self.assertEqual(list(self.tmp.iterdir()), [])

    def test_a_shard_left_alone_runs_nothing_and_writes_the_left_alone_line(self):
        self.answers(good())
        out = self.run_script(shard="phone4")
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.left_alone_line("phone4"), left_line("phone4"))
        self.assertNotIn("applied", out)
        self.assertNotIn("::warning::", out)

    def test_an_unknown_shard_name_runs_nothing_warns_and_is_left_alone(self):
        shown = {"phone7": "phone7", "ipad3": "ipad3", "Phone2": "Phone2", "phone2 phone3": "phone2?phone3",
                 "2": "2", "*": "?", "a;b)" + "x" * 50: "a?b?" + "x" * 36}
        for shard in shown:
            with self.subTest(shard=shard):
                for path in (self.cpu / "treatment.txt", self.summary):
                    if path.exists():
                        path.unlink()
                self.answers(good())
                out = self.run_script(shard=shard)
                self.assertEqual(self.calls(), [])
                self.left_alone_line(shown[shard])
                self.assertIn(f"::warning::Push daemon off: the shard name '{shard[:40]}' is not one of", out)

    def test_an_empty_shard_name_runs_nothing_warns_and_is_left_alone(self):
        self.answers(good())
        out = self.run_script(shard="")
        self.assertEqual(self.calls(), [])
        self.left_alone_line("none")
        self.assertIn("::warning::Push daemon off: no shard name was given", out)
        # A call with no third argument at all is the same.
        (self.cpu / "treatment.txt").unlink()
        self.summary.unlink()
        env = dict(os.environ, PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}", STUB_DIR=str(self.stub),
                   GITHUB_STEP_SUMMARY=str(self.summary), TMPDIR=str(self.tmp))
        env.pop("THORBIS_APSD_OFF_WATCHED", None)
        result = subprocess.run(["bash", str(SCRIPT), SIM, str(self.cpu)], capture_output=True, text=True,
                                env=env, timeout=30)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [])
        self.left_alone_line("none")
        self.assertIn("::warning::Push daemon off: no shard name was given", result.stdout)

    def test_the_plan_in_the_script_is_the_four_stopped_shards(self):
        text = SCRIPT.read_text()
        plans = re.findall(r'^stopped="([^"]*)"$', text, re.M)
        self.assertEqual(plans, ["phone2 phone3 phone6 ipad1"])
        self.assertEqual(tuple(plans[0].split()), STOPPED)
        self.assertEqual(sorted(STOPPED + LEFT_ALONE),
                         sorted([f"phone{n}" for n in range(1, 7)] + ["ipad1", "ipad2"]))

    def test_the_left_alone_line_shows_whole_in_the_cpu_load_tables_budget_block(self):
        self.run_script(shard="ipad2")
        self.write_record()
        result = subprocess.run([sys.executable, "-I", str(ROOT / "scripts" / "ci_cpu_load.py"), "read",
                                 str(self.cpu / "cpu-load.txt")], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("\nbudget treatment " + left_line("ipad2") + "\n", result.stdout)

    def test_the_script_keeps_to_bash_3_2_and_always_exits_zero(self):
        text = SCRIPT.read_text()
        code = "\n".join(line.split(" #", 1)[0] for line in text.splitlines() if not line.lstrip().startswith("#"))
        for construct in ("declare -A", "mapfile", "readarray", "wait -n", ",,}", "^^}", "@Q}", "[[ -v", "local -n",
                          "coproc", "|&", "&>>", "[-1]}", "EPOCHSECONDS", "timeout ", "date -d", "date -r", "sed -i",
                          "grep -P", "stat -c", "readlink -f", ">/dev/null", "2>/dev/null", "|| true", "set -e",
                          "$(xcrun", "$(ps", "| xcrun", "| ps"):
            self.assertNotIn(construct, code, construct)
        self.assertTrue(os.access(SCRIPT, os.X_OK))
        self.assertTrue(text.startswith("#!/usr/bin/env bash\n"))
        self.assertEqual(subprocess.run(["bash", "-n", str(SCRIPT)]).returncode, 0)
        for args in ([], [SIM]):
            result = subprocess.run(["bash", str(SCRIPT)] + args, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, args)
            self.assertIn("usage", result.stdout)

    def test_the_alarms_and_the_limit_are_the_ones_the_message_counts(self):
        # The worst case in the commit message (about 95 s, 140 s at the limit) rests on these values;
        # its seconds come out of the warm loop's 180 s from boot.
        text = SCRIPT.read_text()
        self.assertIn("\nlimit=120\n", text)
        self.assertIn("\ngrace=20\n", text)
        alarms = {"run list-before 15 ": 15, "run bootout 15 ": 15, 'run "gone-$k" 3 ': 3, "run list-after 15 ": 15,
                  "run census 10 ": 10}
        for call in alarms:
            self.assertEqual(text.count(call), 1, call)
        self.assertEqual(len(re.findall(r"\n\s*run \S+ \d+ ", text)), len(alarms))
        self.assertIn("for k in 1 2 3 4 5; do\n", text)
        # Every command may take its alarm plus the 2 s kill; the gone loop adds a 1 s pause per try.
        worst = (15 + 2) + (15 + 2) + 5 * (3 + 2 + 1) + (15 + 2) + (10 + 2)
        self.assertEqual(worst, 93)
        self.assertLessEqual(worst, 120)
        self.assertLess(120 + 20, 180)

    def test_both_ui_jobs_call_it_after_boot_and_before_install(self):
        workflow = WORKFLOW.read_text()
        jobs = dict(re.findall(r"\n  ([a-z-]+):\n(.*?)(?=\n  [a-z-]+:\n|\Z)", workflow, re.S))
        def call(kind):
            return ('          scripts/ci-apsd-off.sh "$simulator_id" "${{ runner.temp }}/cpu-load" '
                    f'"{kind}${{{{ matrix.shard }}}}" \\\n'
                    '            || echo "::warning::Stopping the push daemon exited $?; the tests run as planned"\n')
        for job, device, kind in (("ui", "", "phone"), ("ui-ipad", " iPad", "ipad")):
            with self.subTest(job=job):
                step = jobs[job].split("- name: Unpack the build and warm the simulator\n", 1)[1].split("\n      - ", 1)[0]
                order = [step.index(f"simulator_id=$(scripts/ci-simulator-id.sh{device})\n"),
                         step.index('xcrun simctl bootstatus "$simulator_id" -b\n'), step.index("booted=$SECONDS\n"),
                         step.index(call(kind)), step.index("app=$(find "), step.index('xcrun simctl install "$simulator_id"')]
                self.assertEqual(order, sorted(order))
                self.assertEqual(step.count("scripts/ci-apsd-off.sh"), 2)    # the comment and the call
                self.assertEqual(workflow.count(call(kind)), 1)
                self.assertIn("shard: [1, 2, 3, 4, 5, 6]\n" if kind == "phone" else "shard: [1, 2]\n", jobs[job])
        self.assertEqual(workflow.count("scripts/ci-apsd-off.sh \""), 2)
        self.assertIn("run: python3 -m unittest scripts.tests.test_ci_apsd_off\n", jobs["controls-lint"])


if __name__ == "__main__":
    unittest.main()
