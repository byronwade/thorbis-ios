import contextlib
import functools
import io
import os
import select
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_cancelled_taps as taps  # noqa: E402

TOOL = ROOT / "scripts" / "ci_cancelled_taps.py"
A = "ThorbisUITests/CustomerDocumentBookUITests/testEstimateReview"
B = "ThorbisUITests/JobEstimateHandoffUITests/testLongEstimateTitle"
C = "ThorbisUITests/JobOverviewUITests/testJobOverview"

# The shape of the failure in run 45119132156, shard 4: a tap, the wait for what it should have
# opened, and the failure of that wait.
STEPS = (
    (10.61, 'Tap "Job actions" Button'),
    (13.30, "Waiting 15.0s for Button (First Match) to exist"),
    (16.70, 'Tap "customer-estimate-2218" Button'),
    (17.44, 'Waiting 10.0s for "customer-book-review-sign" Button to exist'),
    (27.60, "Collecting debug information to assist test failure triage"),
)
TAP = 17.148    # where backboardd logged the error, as an offset from the test's start


def starts(index):
    """A test's own start time, as XCTest prints it: one test every 100 s."""
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(1795400000 + index * 100)) + ".002"


def at(index, offset):
    """An offset into test `index`, in seconds since the epoch."""
    return taps.local_seconds(starts(index)) + offset


def case(name, outcome, index=0, took=29.788, steps=STEPS, error="XCTAssertTrue failed", begin=True):
    """Rows as `stamp` writes them for one test case."""
    rows = [(float(index), "started", name)]
    if begin:
        rows.append((float(index), "begin", starts(index)))
    rows += [(float(index), "step", f"{offset} {text}") for offset, text in steps]
    if outcome == "failed" and error is not None:
        rows.append((float(index), "error", f"{name} {error}"))
    if outcome is not None:
        rows.append((float(index), outcome, name if took is None else f"{name} {took}"))
    return rows


def session(*cases, executed=None, failures=None, unexpected=0, sessions=1):
    rows = [(0.0, "session", "started")] * sessions
    ended = failed = 0
    for rows_of_case in cases:
        rows += rows_of_case
        kinds = [kind for _, kind, _ in rows_of_case]
        ended += any(kind in ("passed", "failed", "skipped") for kind in kinds)
        failed += kinds.count("error")
    rows.append((9999.0, "executed", f"{ended if executed is None else executed} "
                                     f"{failed if failures is None else failures} {unexpected}"))
    return rows


class DecideTests(unittest.TestCase):
    def test_a_test_that_failed_on_the_wait_after_a_cancelled_tap_is_run_again(self):
        rows = session(case(A, "passed", 0), case(B, "failed", 1))
        again, reasons = taps.decide(rows, [at(1, TAP)])
        self.assertEqual(again, [B])
        self.assertIn("cancelled the tap at t = 16.70s", reasons[0])

    def test_a_failed_test_without_one_stands(self):
        again, reasons = taps.decide(session(case(B, "failed", 1)), [])
        self.assertEqual(again, [])
        self.assertIn("This failure stands", reasons[0])

    def test_an_error_anywhere_but_at_the_last_tap_does_not_excuse_the_failure(self):
        rows = session(case(A, "passed", 0), case(B, "failed", 1))
        for event in (at(0, TAP),            # inside the test that passed
                      at(1, 10.9),           # at an earlier tap of this test
                      at(1, 5.0),            # while it launched
                      at(1, 25.0),           # during the wait that failed
                      at(1, 31.0)):          # after it had failed
            with self.subTest(event=event):
                self.assertEqual(taps.decide(rows, [event])[0], [])

    def test_the_error_may_fall_a_little_before_the_tap_and_just_after_the_wait_began(self):
        rows = session(case(B, "failed", 1))
        self.assertEqual(taps.decide(rows, [at(1, 16.70 - 0.19)])[0], [B])    # as in shard 1
        self.assertEqual(taps.decide(rows, [at(1, 16.70 - 1.0)])[0], [B])
        self.assertEqual(taps.decide(rows, [at(1, 16.70 - 1.2)])[0], [])
        self.assertEqual(taps.decide(rows, [at(1, 17.44 + 0.5)])[0], [B])
        self.assertEqual(taps.decide(rows, [at(1, 17.44 + 0.7)])[0], [])

    def test_a_failure_that_is_not_the_wait_right_after_a_tap_stands(self):
        swipe = STEPS[:2] + ((16.70, 'Swipe up "form" ScrollView'),) + STEPS[3:]
        typed = STEPS[:3] + ((17.44, "Type 'abc' into TextField"),) + STEPS[4:]
        more = STEPS[:4] + ((19.0, 'Tap "other" Button'), (19.5, "Waiting 2.0s for x to exist")) + STEPS[4:]
        for steps in (swipe, typed, more, STEPS[3:], ()):
            with self.subTest(steps=steps):
                again, reasons = taps.decide(session(case(B, "failed", 1, steps=steps)), [at(1, TAP)])
                self.assertEqual(again, [])
                self.assertIn("This failure stands", reasons[0])

    def test_a_first_failure_before_the_cancelled_tap_stands(self):
        # continueAfterFailure is left on: an assertion fails first, then a later tap is cancelled.
        rows = [(0.0, "session", "started")] + case(B, None, 1, steps=STEPS[:2])
        rows.append((1.0, "error", f"{B} XCTAssertEqual failed: (\"3\") is not equal to (\"4\")"))
        rows += [(1.0, "step", f"{offset} {text}") for offset, text in STEPS[2:]]
        rows += [(1.0, "error", f"{B} XCTAssertTrue failed"), (1.0, "failed", f"{B} 29.788")]
        rows.append((9999.0, "executed", "1 2 0"))
        again, reasons = taps.decide(rows, [at(1, TAP)])
        self.assertEqual(again, [])
        self.assertIn("This failure stands", reasons[0])

    def test_an_error_line_of_another_test_is_not_this_ones(self):
        rows = [(0.0, "session", "started")] + case(B, None, 1, steps=STEPS[:2])
        rows.append((1.0, "error", f"{A} XCTAssertTrue failed"))
        rows += [(1.0, "step", f"{offset} {text}") for offset, text in STEPS[2:]]
        rows += [(1.0, "error", f"{B} XCTAssertTrue failed"), (1.0, "failed", f"{B} 29.788")]
        rows.append((9999.0, "executed", "1 1 0"))
        self.assertEqual(taps.decide(rows, [at(1, TAP)])[0], [B])

    def test_a_crash_a_launch_failure_or_an_unexpected_failure_stands(self):
        for error in ("Thorbis crashed in specialized JobOverview.body.getter",
                      "Failed to launch <XCUIApplicationImpl com.thorbis.field>",
                      "Failed to terminate com.thorbis.field:4511",
                      "Application com.thorbis.field is not running",
                      "Lost connection to the test manager service",
                      "Test crashed with signal kill",
                      "failed: caught error: \"NSInternalInconsistencyException\""):
            with self.subTest(error=error):
                again, reasons = taps.decide(session(case(B, "failed", 1, error=error)), [at(1, TAP)])
                self.assertEqual(again, [])
                self.assertIn("is not a wait", reasons[0])
        again, reasons = taps.decide(session(case(B, "failed", 1), unexpected=1), [at(1, TAP)])
        self.assertEqual(again, [])
        self.assertIn("unexpected", reasons[0])

    def test_a_failure_without_xctests_own_record_stands(self):
        for rows in (case(B, "failed", 1, begin=False), case(B, "failed", 1, took=None),
                     case(B, "failed", 1, error=None)):
            with self.subTest(rows=rows):
                self.assertEqual(taps.decide(session(rows), [at(1, TAP)])[0], [])
        twice = case(B, "failed", 1)
        twice.insert(2, (1.0, "begin", starts(1)))
        self.assertEqual(taps.decide(session(twice), [at(1, TAP)])[0], [])

    def test_one_failure_without_a_cancelled_tap_stops_every_rerun(self):
        rows = session(case(A, "failed", 0), case(B, "failed", 1))
        again, reasons = taps.decide(rows, [at(1, TAP)])
        self.assertEqual(again, [])
        self.assertIn("Not every failed test", reasons[-1])

    def test_every_failure_with_one_is_run_again_in_order(self):
        rows = session(case(A, "failed", 0), case(C, "passed", 1), case(B, "failed", 2))
        self.assertEqual(taps.decide(rows, [at(2, TAP), at(0, TAP)])[0], [A, B])

    def test_more_than_the_limit_is_not_a_cancelled_tap_problem(self):
        cases = [case(f"T/K/test{i}", "failed", i) for i in range(4)]
        events = [at(i, TAP) for i in range(4)]
        self.assertEqual(taps.decide(session(*cases), events)[0], [])
        self.assertEqual(len(taps.decide(session(*cases[:3]), events)[0]), 3)
        self.assertEqual(len(taps.decide(session(*cases), events, limit=4)[0]), 4)
        self.assertEqual(taps.decide(session(*cases[:1]), events, limit=0)[0], [])

    def test_a_test_that_never_finished_stops_every_rerun(self):
        rows = session(case(A, "failed", 0), case(B, None, 1), executed=1, failures=1)
        again, reasons = taps.decide(rows, [at(0, TAP)])
        self.assertEqual(again, [])
        self.assertIn("never finished", reasons[0])

    def test_a_test_that_started_while_another_ran_stops_every_rerun(self):
        rows = session(case(A, None, 0) + case(B, "failed", 1), executed=1, failures=1)
        again, reasons = taps.decide(rows, [at(1, TAP)])
        self.assertEqual(again, [])
        self.assertIn(f"{A} started and never finished", reasons[0])

    def test_a_test_that_ended_without_starting_stops_every_rerun(self):
        rows = session([row for row in case(B, "failed", 1) if row[1] != "started"])
        again, reasons = taps.decide(rows, [at(1, TAP)])
        self.assertEqual(again, [])
        self.assertIn("without having started", reasons[0])
        rows = session(case(A, None, 1)[:1] + [row for row in case(B, "failed", 1) if row[1] != "started"])
        self.assertEqual(taps.decide(rows, [at(1, TAP)])[0], [])

    def test_a_test_that_failed_twice_stops_every_rerun(self):
        rows = session(case(B, "failed", 0), case(B, "failed", 1))
        again, reasons = taps.decide(rows, [at(0, TAP), at(1, TAP)])
        self.assertEqual(again, [])
        self.assertIn("more than once", reasons[0])

    def test_a_restarted_runner_stops_every_rerun(self):
        again, reasons = taps.decide(session(case(B, "failed", 1), sessions=2), [at(1, TAP)])
        self.assertEqual(again, [])
        self.assertIn("2 times", reasons[0])
        self.assertEqual(taps.decide(session(case(B, "failed", 1), sessions=0), [at(1, TAP)])[0], [])

    def test_counts_that_disagree_with_xcodebuild_stop_every_rerun(self):
        self.assertEqual(taps.decide(session(case(B, "failed", 1), failures=2), [at(1, TAP)])[0], [])
        self.assertEqual(taps.decide(session(case(B, "failed", 1), executed=2), [at(1, TAP)])[0], [])
        rows = [row for row in session(case(B, "failed", 1)) if row[1] != "executed"]
        self.assertEqual(taps.decide(rows, [at(1, TAP)])[0], [])
        rows = session(case(B, "failed", 1))
        rows[-1] = (9999.0, "executed", "1 1")
        self.assertEqual(taps.decide(rows, [at(1, TAP)])[0], [])

    def test_xcodebuild_counts_failures_not_failed_tests(self):
        # Run 45325427169, iPad shard 2: one test failed its wait and then a later tap, so
        # xcodebuild counted two failures for one failed test.
        rows = case(B, "failed", 1)
        rows.insert(-1, (1.0, "error", f"{B} Failed to not hittable: Button, identifier: 'header-filter'"))
        self.assertEqual(taps.decide(session(rows), [at(1, TAP)])[0], [B])
        for failures in (1, 3):     # a failure message the log lost, or one it never had
            with self.subTest(failures=failures):
                again, reasons = taps.decide(session(rows, failures=failures), [at(1, TAP)])
                self.assertEqual(again, [])
                self.assertIn("xcodebuild counted", reasons[0])

    def test_xctests_notice_that_the_app_never_went_idle_is_not_a_step(self):
        # Run 45325427169, shard 5: inside one tap XCTest waited 60 s twice for the app's animations
        # to finish and wrote a notice each time. It sent the tap between the two notices, backboardd
        # logged the cancelled tap there, and the wait that failed came next.
        notice = "App animations complete notification not received, will attempt to continue."
        steps = (
            (36.87, 'Tap "close-line" Button'),
            (96.90, notice),
            (157.85, notice),
            (157.88, 'Waiting 5.0s for "invoice-line-price-310D7268" TextField to not exist'),
            (163.39, "Collecting debug information to assist test failure triage"),
        )
        rows = session(case(B, "failed", 1, took=171.678, steps=steps))
        again, reasons = taps.decide(rows, [at(1, 97.554)])
        self.assertEqual(again, [B])
        self.assertIn("the simulator cancelled the tap at t = 36.87s", reasons[0])
        # The notices change nothing else: with no cancelled tap from the tap to the wait, it stands.
        for events in ([at(1, 30.0)], [at(1, 160.0)]):
            with self.subTest(events=events):
                again, reasons = taps.decide(rows, events)
                self.assertEqual(again, [])
                self.assertIn("no cancelled tap in the simulator's log at its last tap", reasons[0])
        # And a notice is not a wait: a tap followed only by notices is not "the wait right after a tap".
        rows = session(case(B, "failed", 1, took=171.678, steps=steps[:3]))
        again, reasons = taps.decide(rows, [at(1, 97.554)])
        self.assertEqual(again, [])
        self.assertIn("This failure stands", reasons[0])

    def test_a_failed_run_with_no_failed_test_is_not_rerun(self):
        again, reasons = taps.decide(session(case(A, "passed", 0)), [at(0, TAP)])
        self.assertEqual(again, [])
        self.assertIn("No test case failed", reasons[0])

    def test_skipped_tests_count_as_finished(self):
        rows = session(case(A, "skipped", 0, steps=()), case(B, "failed", 1))
        self.assertEqual(taps.decide(rows, [at(1, TAP)])[0], [B])

    def test_the_last_summary_is_the_sessions(self):
        rows = session(case(A, "passed", 0), case(B, "failed", 1))
        rows.insert(len(case(A, "passed", 0)) + 1, (41.0, "executed", "1 0 0"))     # a class's own summary
        self.assertEqual(taps.decide(rows, [at(1, TAP)])[0], [B])


# Run 45532660760, phone shard 5: the simulator cancelled the "Job actions" tap (backboardd logged
# "unknown digitizer" 10.531 s into the test), so the More sheet never opened. The test's helper
# tapped the sheet's Customer view row straight after, with no wait, and failed on that tap.
MORE_STEPS = (
    (0.04, "Set Up"),
    (0.04, "Open com.thorbis.field"),
    (7.34, 'Waiting 15.0s for "Job actions" Button to exist'),
    (9.15, 'Tap "Job actions" Button'),
)
MORE_TAP = 10.531
D = "ThorbisUITests/CustomerDocumentBookRecoveryUITests/testZeroIssuedRevisionWithARealLineRemainsReviewable"


class MoreSheetRowTests(unittest.TestCase):
    def test_a_row_tapped_straight_after_the_lost_more_tap_stands(self):
        steps = MORE_STEPS + ((10.81, "Tap Button (First Match)"),
                              (14.27, "Requesting snapshot of accessibility hierarchy for app with pid 13763"))
        error = ("Failed to tap Button (First Match): No matches found for first query match sequence: "
                 "`Descendants matching type Button` -> `Elements matching predicate 'label BEGINSWITH "
                 "\"Customer view\"'`, given input App element pid: 13763")
        rows = session(case(D, "failed", 1, took=15.056, steps=steps, error=error))
        again, reasons = taps.decide(rows, [at(1, MORE_TAP)])
        self.assertEqual(again, [])
        self.assertIn("it did not fail on the wait right after a tap", reasons[0])

    def test_the_wait_for_the_row_after_the_lost_more_tap_is_run_again(self):
        # The same failure once the helper waits for the row before tapping it.
        steps = MORE_STEPS + ((10.81, "Waiting 10.0s for Button (First Match) to exist"),
                              (20.89, "Collecting debug information to assist test failure triage"))
        error = "XCTAssertTrue failed - More shows Customer view once Job actions is tapped"
        rows = session(case(D, "failed", 1, took=21.7, steps=steps, error=error))
        again, reasons = taps.decide(rows, [at(1, MORE_TAP)])
        self.assertEqual(again, [D])
        self.assertIn('cancelled the tap at t = 9.15s (Tap "Job actions" Button)', reasons[0])
        # Without the cancelled tap in that window it still stands.
        for event in (at(1, 9.15 - 1.2), at(1, 10.81 + 0.7)):
            with self.subTest(event=event):
                self.assertEqual(taps.decide(rows, [event])[0], [])


# Run 45558161330 (head 8894c9b7), phone shard 3: the simulator cancelled the "saved-work-done" tap
# (backboardd logged "unknown digitizer" 33.677 s into the test, its only such line in the shard),
# and the test failed in waitForSchedule(), an XCTWaiter wait on a predicate. XCTest logs that wait
# as one "Checking `Expect predicate ...`" step a second, with no "Waiting" step to mark where a
# wait begins. These are the test's steps as stamp noted them, from the earlier summary tap on.
E = "ThorbisUITests/SavedWorkReviewUITests/testUncachedJobBackAndNestedBannerReturnUseSameSheet"
CHECK = 'Checking `Expect predicate `hittable == 1` for object "schedule-title" StaticText`'
DONE_STEPS = (
    (29.03, 'Waiting 10.0s for "saved-work-review" ScrollView to not exist'),
    (30.22, "Get all elements bound by index for: Elements matching predicate '\"saved-work-summary\" IN identifiers'"),
    (30.31, 'Find the "saved-work-summary" Button'),
    (30.46, 'Find the "saved-work-summary" Button'),
    (30.58, 'Tap "saved-work-summary" Button'),
    (31.67, 'Checking existence of `"Saved on this phone" NavigationBar`'),
    (31.90, 'Waiting 5.0s for "Saved on this phone" NavigationBar to exist'),
    (32.99, 'Find the "saved-work-done" Button'),
    (33.07, "Find the Target Application 'com.thorbis.field'"),
    (33.30, "Added attachment named 'Nested job banner returns to same review'"),
    (33.47, "Added attachment named 'Full screen Nested job banner returns to same review'"),
    (33.47, 'Tap "saved-work-done" Button'),
    (34.97, CHECK),
    (35.97, CHECK),
    (36.97, CHECK),
    (37.97, CHECK),
    (38.95, CHECK),
)
DONE_TAP = 33.677
DONE_ERROR = "XCTAssertTrue failed - Leaving the review returns to Schedule"


def done_case(steps=DONE_STEPS, index=1):
    return case(E, "failed", index, took=46.430, steps=steps, error=DONE_ERROR)


class XCTWaiterWaitTests(unittest.TestCase):
    """A failure on an XCTWaiter predicate wait after a tap stands, even with the simulator's line.

    Its record cannot show that the checks are one wait: a wait that passed, then a second wait on
    the same predicate that failed, writes the same steps, each about a second after the last.
    """

    def test_the_xctwaiter_wait_after_the_cancelled_done_tap_stands(self):
        again, reasons = taps.decide(session(case(A, "passed", 0), done_case()), [at(1, DONE_TAP)])
        self.assertEqual(again, [])
        self.assertIn("it did not fail on the wait right after a tap", reasons[0])
        self.assertIn("This failure stands", reasons[0])
        self.assertIn("Not every failed test", reasons[-1])

    def test_a_passed_wait_then_a_failed_wait_on_the_same_predicate_stands_the_same_way(self):
        # The wait after the tap passed at its check at 34.97 s, and the next one began at once; its
        # first check came 1.05 s after the one that passed, within the spacing of one wait's checks.
        # With one check only, it could still be a wait that passed and a failure after it.
        merged = DONE_STEPS[:12] + tuple((offset, CHECK) for offset in (34.97, 36.02, 37.02, 38.02, 39.02, 40.00))
        for steps in (merged, DONE_STEPS[:13]):
            with self.subTest(checks=len(steps) - 12):
                again, reasons = taps.decide(session(done_case(steps)), [at(1, DONE_TAP)])
                self.assertEqual(again, [])
                self.assertIn("it did not fail on the wait right after a tap", reasons[0])

    def test_a_block_predicate_that_acts_at_each_check_stands(self):
        block = "Checking `Expect predicate `BLOCKPREDICATE(0x600000c2a0d0)` for object Target Application 'com.thorbis.field'`"
        steps = DONE_STEPS[:12] + tuple((offset, block) for offset in (34.97, 35.97, 36.97, 37.97, 38.97))
        self.assertEqual(taps.decide(session(done_case(steps)), [at(1, DONE_TAP)])[0], [])

    def test_the_same_tap_followed_by_a_waiting_step_is_run_again(self):
        # The wait the rule does recognise: the same tap, then a "Waiting" step that failed.
        steps = DONE_STEPS[:12] + ((33.97, 'Waiting 5.0s for "saved-work-review" ScrollView to not exist'),)
        again, reasons = taps.decide(session(done_case(steps)), [at(1, DONE_TAP)])
        self.assertEqual(again, [E])
        self.assertIn('cancelled the tap at t = 33.47s (Tap "saved-work-done" Button)', reasons[0])

    def test_stamp_notes_the_checks_of_an_xctwaiter_wait_and_not_those_inside_a_waiting_step(self):
        # Lines in the form xcodebuild printed them in that shard.
        text = (
            "Test Suite 'Selected tests' started at 2026-11-25 06:39:46.000.\n"
            "Test Case '-[ThorbisUITests.SavedWorkReviewUITests testUncachedJobBackAndNestedBannerReturnUseSameSheet]' started.\n"
            "    t =     0.00s Start Test at 2026-11-25 06:54:08.918\n"
            '    t =    31.90s Waiting 5.0s for "Saved on this phone" NavigationBar to exist\n'
            '    t =    32.91s     Checking `Expect predicate `existsNoRetry == 1` for object "Saved on this phone" NavigationBar`\n'
            '    t =    32.91s         Checking existence of `"Saved on this phone" NavigationBar`\n'
            '    t =    33.47s Tap "saved-work-done" Button\n'
            "    t =    33.64s     Synthesize event\n"
            f"    t =    34.97s {CHECK}\n"
            '    t =    34.97s     Find the "schedule-title" StaticText\n'
            f"    t =    35.97s {CHECK}\n"
            "/Users/runner/work/thorbis-ios/thorbis-ios/ThorbisUITests/SavedWorkReviewUITests.swift:111: error: "
            "-[ThorbisUITests.SavedWorkReviewUITests testUncachedJobBackAndNestedBannerReturnUseSameSheet] : "
            f"{DONE_ERROR}\n"
            "    t =    39.81s Tear Down\n"
            "Test Case '-[ThorbisUITests.SavedWorkReviewUITests testUncachedJobBackAndNestedBannerReturnUseSameSheet]' "
            "failed (46.430 seconds).\n"
        )
        with tempfile.TemporaryDirectory() as folder:
            times = os.path.join(folder, "times.tsv")
            subprocess.run([sys.executable, str(TOOL), "stamp", times], input=text.encode(), capture_output=True,
                           check=True, timeout=30)
            steps = [value for _, kind, value in taps.read_times(times) if kind == "step"]
        self.assertEqual(steps, ['31.90 Waiting 5.0s for "Saved on this phone" NavigationBar to exist',
                                 '33.47 Tap "saved-work-done" Button', f"34.97 {CHECK}", f"35.97 {CHECK}",
                                 "39.81 Tear Down"])


# Run 47869226316 (head 823b3724), phone shard 1: the simulator cancelled the tap on the owner
# unlock button (backboardd logged "unknown digitizer" at 17:14:09.163, 69.823 s into the test that
# started at 17:12:59.340), and the test failed in waitForOwnerAuthentication's predicate wait. The
# helper now waits for the receipt to exist once its value holds the count: an existence wait, so
# XCTest writes a "Waiting 10.0s for ... to exist" step. Its exact text for this query (an identifier
# and then a value predicate among any descendants) is not known until CI runs it; the step below is a
# stand-in. The rule checks only that the step after the tap starts with "Waiting ".
OWNER = "ThorbisUITests/JobEstimateHandoffUITests/testDeniedUnlockOnSigningScreenKeepsLockThenHandBackForgetsTheSignature"


class OwnerUnlockWaitTests(unittest.TestCase):
    def test_the_wait_for_any_element_by_identifier_after_the_lost_unlock_tap_is_run_again(self):
        began = "2026-12-07 17:12:59.340"
        steps = [(69.26, 'Find the "customer-mode-owner-exit" Button'),
                 (69.47, 'Tap "customer-mode-owner-exit" Button'),
                 (71.18, 'Waiting 10.0s for "handoff-canonical-receipt" Any to exist'),
                 (81.30, "Collecting debug information to assist test failure triage")]
        test = {"name": OWNER, "began": [began], "took": 84.169, "steps_before_error": steps,
                "first_error": "XCTAssertTrue failed - The owner authentication must be answered before the screen is read"}
        lost = taps.local_seconds(began) + 69.823
        found, reason = taps.lost_tap(test, [lost])
        self.assertEqual(found, lost)
        self.assertIn('cancelled the tap at t = 69.47s (Tap "customer-mode-owner-exit" Button)', reason)
        self.assertIn("failed on the wait that came next", reason)
        # The same answer as the accepted shape: a "Waiting" step for a Button found by identifier.
        button = dict(test, steps_before_error=steps[:2] + [(71.18, 'Waiting 10.0s for "handoff-canonical-receipt" Button to exist')])
        self.assertEqual(taps.lost_tap(button, [lost]), (found, reason))


# The shape of the failure in run 45148171838, iPad shard 2 (app pid 15145, SpringBoard 1558): two
# presses of ⌘K, each sent to the app as a bare 'k' before it had registered its key commands, the
# registration 0.17 s after the second, and the wait that failed. Offsets are from the test's start.
K = "ThorbisUITests/KeyboardShortcutUITests/testCommandKOpensSearch"
N = "ThorbisUITests/KeyboardShortcutUITests/testShiftCommandNOpensTheCreateMenu"
CHORD_STEPS = (
    (6.77, "Waiting 30.0s for StaticText (First Match) to exist"),
    (10.74, "Waiting 30.0s for Button (First Match) to exist"),
    (11.80, 'Checking existence of `"search-field" TextField`'),
    (11.94, "Type 'k' key with modifiers '⌘' (0x10)"),
    (12.72, 'Waiting 4.0s for "search-field" TextField to exist'),
    (16.91, "Collecting debug information to assist test failure triage"),
    (17.11, "Type 'k' key with modifiers '⌘' (0x10)"),
    (17.74, 'Waiting 4.0s for "search-field" TextField to exist'),
    (22.04, "Collecting debug information to assist test failure triage"),
)
APP, SPRINGBOARD = 15145, 1558
CONNECTED, MISSES, REGISTERED = 4.790, (12.224, 17.405), 17.579
COMMANDS = (
    "    cmd|opt|shft: (v),\n"
    '    cmd: ((51:downArrow), (52:upArrow), ",", c, 8, 9, f, 1, "?", v, 2, "[", w, 3, x, 4, k, 5, z, 6, 7, n, a, '
    "(4F:rightArrow), (50:leftArrow)),\n"
    '    glb|ctrl|opt|shft|capslock|numpad: (" "),\n'
    "    cmd|shft: (n, z),\n"
    "    glb: (e, d),\n"
    "    cmd|opt: (w),\n"
    '    cmd|ctrl: (s, " ")'
)


def connected(pid=APP):
    return (f"Connection added: IOHIDEventSystemConnection uuid:7835800A-AF22-4F3A-B5A5-2D73BC0F71A4 pid:{pid} "
            "process:Thorbis type:Passive entitlements:0x0 caller:BackBoardServices: ___getHIDEventSystemClient_"
            'block_invoke + 276 attributes:{\n    HighFrequency = 0;\n    bundleID = "com.thorbis.field";\n}')


def bare_key(pid=APP):
    """What backboardd logs for a chord it finds no command for: the bare key goes to `pid`."""
    return [f"KCMD: no match in pid:{SPRINGBOARD} systemKeyCommandOverlay",
            f"KCMD: no match in pid:{SPRINGBOARD} keyboardFocus",
            "cache miss for Keyboard event",
            f"sequence starting with Keyboard event: <sq: 0x6000029317a0; (<keyboardFocus; display: builtin; "
            f"pid: {pid}; token: 0xBDCDB732>)>"]


def registration(pid=APP, commands=COMMANDS, environment="keyboardFocus"):
    return (f"new key command registrations for pid:{pid} environment: {environment}; token: 0xBDCDB732; "
            f"keyCommands: {{\n{commands}\n}}")


def chord_keys(index=1, *, connect=(CONNECTED,), misses=MISSES, routed_to=APP, registered=(REGISTERED,),
               commands=COMMANDS, extra=()):
    """backboardd's records for test `index`, as read_keys returns them."""
    records = [(at(index, offset), connected()) for offset in connect]
    for offset in misses:
        records += [(at(index, offset) + n * 0.0002, text) for n, text in enumerate(bare_key(routed_to))]
    records += [(at(index, offset), registration(commands=commands)) for offset in registered]
    records += [(at(index, offset), text) for offset, text in extra]
    return sorted(records)


def chord_case(name=K, index=1, steps=CHORD_STEPS, error="XCTAssertTrue failed - ⌘K opens Search", **extra):
    return case(name, "failed", index, took=23.300, steps=steps, error=error, **extra)


def compact(seconds, text):
    """A record as `log stream --style compact` prints it."""
    return (time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(int(seconds))) + f".{round(seconds % 1 * 1000) % 1000:03d}"
            f" Df backboardd[1580:466d] [com.apple.BackBoard:EventDelivery] {text}\n")


class LostChordTests(unittest.TestCase):
    def test_a_test_that_failed_on_the_wait_after_a_chord_sent_as_a_bare_key_is_run_again(self):
        rows = session(case(A, "passed", 0), chord_case())
        again, reasons = taps.decide(rows, [], keys=chord_keys())
        self.assertEqual(again, [K])
        self.assertIn("did not deliver the key chord it failed on", reasons[0])
        self.assertIn("pid 15145", reasons[0])
        self.assertIn("failed on the wait that came next", reasons[0])

    def test_without_the_key_lines_the_failure_stands(self):
        again, reasons = taps.decide(session(chord_case()), [])
        self.assertEqual(again, [])
        self.assertIn("connections from the app", reasons[0])

    def test_the_never_idle_notice_between_a_chord_and_its_wait_is_not_a_step(self):
        notice = (17.40, "App animations complete notification not received, will attempt to continue.")
        steps = CHORD_STEPS[:7] + (notice,) + CHORD_STEPS[7:]
        again, reasons = taps.decide(session(chord_case(steps=steps)), [], keys=chord_keys())
        self.assertEqual(again, [K])
        self.assertIn("did not deliver the key chord it failed on", reasons[0])

    def test_a_chord_that_reached_the_app_stands(self):
        # The app was handed ⌘K as a command, matched or not: whatever happened next is the app's.
        for line in (f"KCMD: match in pid:{APP} keyboardFocus", f"KCMD: no match in pid:{APP} keyboardFocus"):
            for offset in (12.225, 17.406, 20.0):
                with self.subTest(line=line, offset=offset):
                    keys = chord_keys(extra=((offset, line),))
                    again, reasons = taps.decide(session(chord_case()), [], keys=keys)
                    self.assertEqual(again, [])
                    self.assertIn("so a chord reached it", reasons[0])

    def test_a_registration_before_the_last_chord_stands(self):
        for offset in (5.0, 12.5, 17.40):
            with self.subTest(offset=offset):
                keys = chord_keys(registered=(offset, REGISTERED))
                again, reasons = taps.decide(session(chord_case()), [], keys=keys)
                self.assertEqual(again, [])
                self.assertIn("before its last chord", reasons[0])

    def test_no_registration_after_the_chord_or_one_after_the_test_stands(self):
        for registered in ((), (23.5,), (40.0,)):
            with self.subTest(registered=registered):
                again, reasons = taps.decide(session(chord_case()), [], keys=chord_keys(registered=registered))
                self.assertEqual(again, [])
                self.assertIn("registered no key commands", reasons[0])

    def test_a_registration_without_that_chord_stands(self):
        without_k = COMMANDS.replace(" k,", "")
        only_shifted = COMMANDS.replace(" k,", "").replace("cmd|shft: (n, z)", "cmd|shft: (n, z, k)")
        for commands in (without_k, only_shifted):
            with self.subTest(commands=commands):
                keys = chord_keys(commands=commands)
                again, reasons = taps.decide(session(chord_case()), [], keys=keys)
                self.assertEqual(again, [])
                self.assertIn("do not include", reasons[0])
        keys = chord_keys(registered=()) + [(at(1, REGISTERED), registration(environment="systemKeyCommandOverlay"))]
        self.assertEqual(taps.decide(session(chord_case()), [], keys=sorted(keys))[0], [])

    def test_a_registration_that_cannot_be_read_stands(self):
        cut = registration().rsplit("\n", 1)[0]          # the stream stopped before its last line
        keys = chord_keys(registered=()) + [(at(1, REGISTERED), cut)]
        self.assertEqual(taps.decide(session(chord_case()), [], keys=sorted(keys))[0], [])
        odd = registration(commands=COMMANDS + "\n    something else")
        keys = chord_keys(registered=()) + [(at(1, REGISTERED), odd)]
        self.assertEqual(taps.decide(session(chord_case()), [], keys=sorted(keys))[0], [])

    def test_the_app_must_be_known_by_one_connection_before_the_first_chord(self):
        for connect, words in (((), "0 connections"), ((1.0, 4.79), "2 connections"),
                               ((12.5,), "only after its first chord"), ((-1.0,), "0 connections")):
            with self.subTest(connect=connect):
                again, reasons = taps.decide(session(chord_case()), [], keys=chord_keys(connect=connect))
                self.assertEqual(again, [])
                self.assertIn(words, reasons[0])

    def test_a_bare_key_sent_to_another_process_stands(self):
        again, reasons = taps.decide(session(chord_case()), [], keys=chord_keys(routed_to=SPRINGBOARD))
        self.assertEqual(again, [])
        self.assertIn("another process than the app", reasons[0])

    def test_every_chord_of_the_test_must_have_been_sent_as_a_bare_key(self):
        for misses in ((17.405,), (12.224,), (10.5, 17.405), (12.224, 18.6), (12.224, 16.0)):
            with self.subTest(misses=misses):
                again, reasons = taps.decide(session(chord_case()), [], keys=chord_keys(misses=misses))
                self.assertEqual(again, [])
                self.assertIn("This failure stands", reasons[0])
        # A bare key logged before the cache miss is not the chord's.
        keys = [(when, text) for when, text in chord_keys() if not text.startswith("cache miss")]
        keys.append((at(1, 17.41), "cache miss for Keyboard event"))
        self.assertEqual(taps.decide(session(chord_case()), [], keys=sorted(keys))[0], [])

    def test_the_bare_key_may_fall_a_little_before_the_chord_and_just_after_the_wait_began(self):
        self.assertEqual(taps.decide(session(chord_case()), [], keys=chord_keys(misses=(10.95, 17.405)))[0], [K])
        self.assertEqual(taps.decide(session(chord_case()), [], keys=chord_keys(misses=(13.21, 17.405)))[0], [K])
        self.assertEqual(taps.decide(session(chord_case()), [], keys=chord_keys(misses=(10.90, 17.405)))[0], [])
        self.assertEqual(taps.decide(session(chord_case()), [], keys=chord_keys(misses=(13.25, 17.405)))[0], [])

    def test_a_failure_that_is_not_the_wait_right_after_a_chord_stands(self):
        tap = CHORD_STEPS[:6] + ((17.11, 'Tap "search" Button'),) + CHORD_STEPS[7:]
        typed = CHORD_STEPS[:6] + ((17.11, "Type 'k' into TextField"),) + CHORD_STEPS[7:]
        later = CHORD_STEPS[:8] + ((19.0, "Type 'Kitchen' into Target Application 'com.thorbis.field'"),)
        found = CHORD_STEPS[:7] + ((17.74, 'Find the "search-field" TextField'),)
        for steps in (tap, typed, later, found, CHORD_STEPS[:3], ()):
            with self.subTest(steps=steps):
                again, reasons = taps.decide(session(chord_case(steps=steps)), [], keys=chord_keys())
                self.assertEqual(again, [])
                self.assertIn("This failure stands", reasons[0])

    def test_a_crash_a_launch_failure_or_an_unexpected_failure_at_a_lost_chord_stands(self):
        for error in ("Thorbis crashed in KeyboardCommand.search.post()",
                      "Failed to launch <XCUIApplicationImpl com.thorbis.field>",
                      "Application com.thorbis.field is not running",
                      "failed: caught error: \"NSInternalInconsistencyException\""):
            with self.subTest(error=error):
                again, reasons = taps.decide(session(chord_case(error=error)), [], keys=chord_keys())
                self.assertEqual(again, [])
                self.assertIn("is not a wait", reasons[0])
        self.assertEqual(taps.decide(session(chord_case(), unexpected=1), [], keys=chord_keys())[0], [])
        self.assertEqual(taps.decide(session(chord_case(error=None)), [], keys=chord_keys())[0], [])
        self.assertEqual(taps.decide(session(chord_case(begin=False)), [], keys=chord_keys())[0], [])

    def test_the_chord_must_be_a_command_key_the_app_registered_with_those_modifiers(self):
        def pressed(text):
            return tuple((offset, text if step.startswith("Type") else step) for offset, step in CHORD_STEPS)
        for text, expected in (("Type 'n' key with modifiers '⌘⇧' (0x12)", [N]),
                               ("Type 's' key with modifiers '⌘⌃' (0x14)", [N]),
                               ("Type 's' key with modifiers '⌘' (0x10)", []),
                               ("Type 'n' key with modifiers '⇧' (0x2)", []),
                               ("Type 'n' key with modifiers '⌘⇪' (0x11)", []),
                               ("Type 'n' key with modifiers '⌘' (0x30)", []),
                               ("Type 'kk' key with modifiers '⌘' (0x10)", [])):
            with self.subTest(text=text):
                rows = session(chord_case(name=N, steps=pressed(text), error="XCTAssertTrue failed"))
                self.assertEqual(taps.decide(rows, [], keys=chord_keys())[0], expected)

    def test_two_different_chords_stand(self):
        steps = tuple((offset, "Type 'f' key with modifiers '⌘' (0x10)" if offset == 11.94 else text)
                      for offset, text in CHORD_STEPS)
        again, reasons = taps.decide(session(chord_case(steps=steps)), [], keys=chord_keys())
        self.assertEqual(again, [])
        self.assertIn("more than one chord", reasons[0])

    def test_only_the_lines_inside_the_failed_test_count(self):
        rows = session(case(A, "passed", 0), chord_case(index=1))
        self.assertEqual(taps.decide(rows, [], keys=chord_keys(index=0))[0], [])
        self.assertEqual(taps.decide(rows, [], keys=chord_keys(index=2))[0], [])

    def test_a_cancelled_tap_and_a_lost_chord_in_one_shard_are_both_run_again(self):
        rows = session(case(A, "failed", 0), chord_case(index=1), case(C, "passed", 2))
        self.assertEqual(taps.decide(rows, [at(0, TAP)], keys=chord_keys(index=1))[0], [A, K])
        again, reasons = taps.decide(rows, [], keys=chord_keys(index=1))
        self.assertEqual(again, [])
        self.assertIn("Not every failed test", reasons[-1])
        self.assertEqual(taps.decide(rows, [at(0, TAP)], keys=chord_keys(index=1, registered=()))[0], [])
        # A cancelled tap never excuses a chord, and a lost chord never excuses a tap.
        self.assertEqual(taps.decide(session(chord_case()), [at(1, 17.2)], keys=[])[0], [])
        rows = session(case(B, "failed", 1))
        self.assertEqual(taps.decide(rows, [], keys=chord_keys(misses=(TAP - 0.3, TAP)))[0], [])

    def test_the_limit_counts_lost_chords_too(self):
        cases = [case(f"T/K/test{i}", "failed", i) for i in range(3)] + [chord_case(index=3)]
        events = [at(i, TAP) for i in range(3)]
        self.assertEqual(taps.decide(session(*cases), events, keys=chord_keys(index=3))[0], [])
        self.assertEqual(len(taps.decide(session(*cases), events, limit=4, keys=chord_keys(index=3))[0]), 4)


# Run 45573322329, iPad shard 1, head 1daa44b4: the real lines. backboardd's records come from the job's
# cancelled-taps.log (lines 138-157, 327-344 and 394-411) and the steps from its test-times.tsv (lines 985-1000
# and 1036-1052). SpringBoard (pid 1378) had registered ⌘F and ⌃⌘S in its own keyboardFocus table; the app had
# not registered yet, so backboardd matched each press in SpringBoard's table and sent the app nothing. The
# app's first registration came 0.47 s and 0.33 s after the second and last press.
F = "ThorbisUITests/KeyboardShortcutUITests/testCommandFOpensSearch"
S = "ThorbisUITests/KeyboardShortcutUITests/testTabletSidebarAndPlaceShortcuts"
# SpringBoard's system overlay table, logged at the same instant just before its keyboardFocus table (lines 138-148).
REAL_SPRINGBOARD_OVERLAY = r"""2026-11-25 08:23:59.963 Df backboardd[1400:7747] [com.apple.BackBoard:EventDelivery] new key command registrations for pid:1378 environment: systemKeyCommandOverlay; token: 0xFAD1D109; keyCommands: {
    glb|shft: ("`", a),
    cmd: (q, h, m, " ", "\134t", "`"),
    glb|opt: ((50:leftArrow), (4F:rightArrow)),
    glb|ctrl: ((4F:rightArrow), (50:leftArrow), "\134\134", c, (51:downArrow), (52:upArrow)),
    cmd|shft: ("\134t", "/", "`", (20:3), (21:4)),
    cmd|opt: (d, h),
    glb: ("`", h, a, q, (4F:rightArrow), c, "\134\134", (52:upArrow), s, (50:leftArrow), (51:downArrow), m, f, n),
    glb|ctrl|shft: ((52:upArrow), (4F:rightArrow), (50:leftArrow), (51:downArrow)),
    cmd|ctrl: (q)
}
"""
REAL_SPRINGBOARD_TABLE = REAL_SPRINGBOARD_OVERLAY + """\
2026-11-25 08:23:59.963 Df backboardd[1400:7747] [com.apple.BackBoard:EventDelivery] new key command registrations for pid:1378 environment: keyboardFocus; token: 0xFAD1D109; keyCommands: {
    cmd|opt|shft: (v),
    cmd: ("+", (code: 29), ",", b, c, "-", (50:leftArrow), (51:downArrow), (52:upArrow), e, f, g, u, "?", v, i, w, x, z, "{", "|", a, (4F:rightArrow), "}"),
    glb|ctrl|opt|shft|capslock|numpad: (" "),
    cmd|shft: (z, g),
    glb: (e, d),
    cmd|opt: (f, w),
    cmd|ctrl: (s, " ")
}
"""
REAL_F_LOG = """\
2026-11-25 08:35:26.370 Df backboardd[1400:161f4] [com.apple.iohid:default] Connection added: IOHIDEventSystemConnection uuid:89D57CE1-7F1A-4BB4-8324-A6E8DF4A3156 pid:33422 process:Thorbis type:Passive entitlements:0x0 caller:BackBoardServices: ___getHIDEventSystemClient_block_invoke + 276 attributes:{
    HighFrequency = 0;
    bundleID = "com.thorbis.field";
    pid = 33422;
} state:0x0 events:0 mask:0x0 dropped:0 dropStatus:0 droppedMask:0x0 lastDroppedTime:NONE
2026-11-25 08:35:35.691 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 systemKeyCommandOverlay
2026-11-25 08:35:35.691 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:1378 keyboardFocus
2026-11-25 08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 systemKeyCommandOverlay
2026-11-25 08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:1378 keyboardFocus
2026-11-25 08:35:41.402 Df backboardd[1400:176df] [com.apple.BackBoard:EventDelivery] new key command registrations for pid:33422 environment: keyboardFocus; token: 0xBBC770A7; keyCommands: {
    cmd|opt|shft: (v),
    cmd: ((51:downArrow), (52:upArrow), ",", c, 8, 9, f, 1, "?", v, 2, "[", w, 3, x, 4, k, 5, z, 6, 7, n, a, (4F:rightArrow), (50:leftArrow)),
    glb|ctrl|opt|shft|capslock|numpad: (" "),
    cmd|shft: (n, z),
    glb: (e, d),
    cmd|opt: (w),
    cmd|ctrl: (s, " ")
}
"""
REAL_S_LOG = """\
2026-11-25 08:37:17.634 Df backboardd[1400:1a2f0] [com.apple.iohid:default] Connection added: IOHIDEventSystemConnection uuid:C35B4BD6-12F7-4397-BBA8-B02E1E2E1182 pid:38131 process:Thorbis type:Passive entitlements:0x0 caller:BackBoardServices: ___getHIDEventSystemClient_block_invoke + 276 attributes:{
    HighFrequency = 0;
    bundleID = "com.thorbis.field";
    pid = 38131;
} state:0x0 events:0 mask:0x0 dropped:0 dropStatus:0 droppedMask:0x0 lastDroppedTime:NONE
2026-11-25 08:37:24.968 Df backboardd[1400:17e21] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 systemKeyCommandOverlay
2026-11-25 08:37:24.968 Df backboardd[1400:17e21] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:1378 keyboardFocus
2026-11-25 08:37:30.256 Df backboardd[1400:19d62] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 systemKeyCommandOverlay
2026-11-25 08:37:30.256 Df backboardd[1400:19d62] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:1378 keyboardFocus
2026-11-25 08:37:30.582 Df backboardd[1400:19d62] [com.apple.BackBoard:EventDelivery] new key command registrations for pid:38131 environment: keyboardFocus; token: 0xA50B9F97; keyCommands: {
    cmd|opt|shft: (v),
    cmd: ((51:downArrow), (52:upArrow), ",", c, 8, 9, f, 1, "?", v, 2, "[", w, 3, x, 4, k, 5, z, 6, 7, n, a, (4F:rightArrow), (50:leftArrow)),
    glb|ctrl|opt|shft|capslock|numpad: (" "),
    cmd|shft: (n, z),
    glb: (e, d),
    cmd|opt: (w),
    cmd|ctrl: (s, " ")
}
"""
REAL_F_TIMES = """\
1795595722.320\tstarted\tThorbisUITests/KeyboardShortcutUITests/testCommandFOpensSearch
1795595722.331\tbegin\t2026-11-25 08:35:22.320
1795595722.480\tstep\t0.13 Set Up
1795595723.267\tstep\t0.13 Open com.thorbis.field
1795595728.580\tstep\t6.23 Waiting 30.0s for StaticText (First Match) to exist
1795595734.188\tstep\t11.84 Waiting 30.0s for Button (First Match) to exist
1795595735.209\tstep\t12.90 Checking existence of `"search-field" TextField`
1795595735.371\tstep\t13.06 Type 'f' key with modifiers '⌘' (0x10)
1795595736.057\tstep\t13.75 Waiting 4.0s for "search-field" TextField to exist
1795595740.324\tstep\t18.02 Collecting debug information to assist test failure triage
1795595740.552\tstep\t18.24 Type 'f' key with modifiers '⌘' (0x10)
1795595741.583\tstep\t19.28 Waiting 4.0s for "search-field" TextField to exist
1795595745.809\tstep\t23.51 Collecting debug information to assist test failure triage
1795595746.802\terror\tThorbisUITests/KeyboardShortcutUITests/testCommandFOpensSearch XCTAssertTrue failed - ⌘F opens Search
1795595746.802\tstep\t24.49 Tear Down
1795595747.075\tfailed\tThorbisUITests/KeyboardShortcutUITests/testCommandFOpensSearch 24.737
"""
REAL_S_TIMES = """\
1795595832.192\tstarted\tThorbisUITests/KeyboardShortcutUITests/testTabletSidebarAndPlaceShortcuts
1795595832.192\tbegin\t2026-11-25 08:37:12.111
1795595832.265\tstep\t0.12 Set Up
1795595832.265\tstep\t0.13 Open com.thorbis.field
1795595839.648\tstep\t7.52 Waiting 30.0s for StaticText (First Match) to exist
1795595843.300\tstep\t11.15 Waiting 30.0s for Button (First Match) to exist
1795595844.359\tstep\t12.24 Checking existence of `"Toggle sidebar" Button`
1795595844.546\tstep\t12.43 Checking existence of `"sidebar-search" Button`
1795595844.686\tstep\t12.57 Type 's' key with modifiers '⌘⌃' (0x14)
1795595845.326\tstep\t13.19 Waiting 4.0s for "sidebar-search" Button to exist
1795595849.622\tstep\t17.51 Collecting debug information to assist test failure triage
1795595849.875\tstep\t17.75 Type 's' key with modifiers '⌘⌃' (0x14)
1795595850.811\tstep\t18.70 Waiting 4.0s for "sidebar-search" Button to exist
1795595855.222\tstep\t23.07 Collecting debug information to assist test failure triage
1795595855.436\terror\tThorbisUITests/KeyboardShortcutUITests/testTabletSidebarAndPlaceShortcuts XCTAssertTrue failed - ⌃⌘S shows the sidebar
1795595855.436\tstep\t23.30 Tear Down
1795595855.703\tfailed\tThorbisUITests/KeyboardShortcutUITests/testTabletSidebarAndPlaceShortcuts 23.564
"""
F_APP, S_APP = 33422, 38131
F_TAKEN = "2026-11-25 08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:1378 keyboardFocus\n"
F_FIRST_TAKEN = "2026-11-25 08:35:35.691 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:1378 keyboardFocus\n"
F_REGISTERED_AT = "2026-11-25 08:35:41.402"
S_REGISTERED_AT = "2026-11-25 08:37:30.582"


def real_rows(*times, executed=None):
    """One session holding the given tests' real rows, summed up the way xcodebuild does."""
    rows = [(0.0, "session", "started")]
    for text in times:
        for line in text.splitlines():
            stamped, kind, value = line.split("\t")
            rows.append((float(stamped), kind, value))
    tests = sum(kind in ("passed", "failed", "skipped") for _, kind, _ in rows)
    errors = sum(kind == "error" for _, kind, _ in rows)
    rows.append((9999999999.0, "executed", executed or f"{tests} {errors} 0"))
    return rows


def real_keys(*logs):
    """backboardd's records, read from the given log text the way `decide` reads the job's log."""
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "cancelled-taps.log")
        Path(path).write_text("Timestamp               Ty Process[PID:TID]\n" + "".join(logs), encoding="utf-8")
        return taps.read_keys(path)


def line_at(stamp, message, subsystem="EventDeliveryMatching"):
    """A backboardd line as the job's log stream wrote them."""
    return f"{stamp} Df backboardd[1400:15c15] [com.apple.BackBoard:{subsystem}] {message}\n"


def registration_block(log, stamp):
    """The app's registration message in `log`, from its stamp to the end (it is the log's last message)."""
    return log[log.index(stamp):]


class SpringBoardTookTheChordTests(unittest.TestCase):
    """The second form: before the app had registered, backboardd matched the chord in SpringBoard's own
    keyboardFocus table and sent the app nothing."""

    def decide(self, logs=(REAL_SPRINGBOARD_TABLE, REAL_F_LOG), times=(REAL_F_TIMES,)):
        return taps.decide(real_rows(*times), [], keys=real_keys(*logs))

    def test_both_real_failures_are_run_again(self):
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, REAL_S_LOG), (REAL_F_TIMES, REAL_S_TIMES))
        self.assertEqual(again, [F, S], reasons)
        self.assertEqual(reasons[0], (
            f"{F}: the simulator did not deliver the key chord it failed on: at t = 18.24s (Type 'f' key with "
            f"modifiers '⌘' (0x10)) backboardd matched it in the system's own key commands (pid 1378), not the "
            f"app's (pid 33422), at {taps.clock(taps.local_seconds('2026-11-25 08:35:40.934'))}, and sent the app "
            "nothing, as it did for every chord of the test, before the app had registered any key commands; the "
            f"app registered that chord at {taps.clock(taps.local_seconds(F_REGISTERED_AT))}, and the test failed "
            "on the wait that came next."))
        self.assertIn("(pid 1378), not the app's (pid 38131)", reasons[1])
        self.assertIn(f"registered that chord at {taps.clock(taps.local_seconds(S_REGISTERED_AT))}", reasons[1])

    def test_each_real_failure_alone_is_run_again(self):
        again, reasons = self.decide()
        self.assertEqual(again, [F])
        self.assertIn(f"{F}: the simulator did not deliver", reasons[0])
        self.assertIn("matched it in the system's own key commands (pid 1378), not the app's (pid 33422)", reasons[0])
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_S_LOG), (REAL_S_TIMES,))
        self.assertEqual(again, [S])
        self.assertIn(f"{S}: the simulator did not deliver", reasons[0])
        self.assertIn("matched it in the system's own key commands (pid 1378), not the app's (pid 38131)", reasons[0])

    def test_today_the_rule_stopped_at_the_first_chord(self):
        # The reason CI printed on the real run is still the reason when neither form is there.
        no_match = REAL_F_LOG.replace("KCMD: match in pid:1378 keyboardFocus", "KCMD: no match in pid:1378 keyboardFocus")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, no_match))
        self.assertEqual(again, [])
        self.assertEqual(reasons[0], f"{F}: no chord the simulator failed to deliver at t = 13.06s "
                                     f"({taps.clock(taps.local_seconds('2026-11-25 08:35:34.380'))} to "
                                     f"{taps.clock(taps.local_seconds('2026-11-25 08:35:36.570'))}): backboardd did "
                                     "not log a cache miss and a bare key to the app. This failure stands.")

    def test_a_registration_by_the_app_before_the_last_chord_stands(self):
        for log, old, new in ((REAL_F_LOG, F_REGISTERED_AT, "2026-11-25 08:35:38.000"),   # between the presses
                              (REAL_F_LOG, F_REGISTERED_AT, "2026-11-25 08:35:30.000"),   # before the first
                              (REAL_F_LOG, F_REGISTERED_AT, "2026-11-25 08:35:40.934"),   # with the last press
                              (REAL_S_LOG, S_REGISTERED_AT, "2026-11-25 08:37:27.000")):
            with self.subTest(new=new):
                times = (REAL_F_TIMES,) if log is REAL_F_LOG else (REAL_S_TIMES,)
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, log.replace(old, new)), times)
                self.assertEqual(again, [])
                self.assertIn("before its last chord", reasons[0])
        # A registration before the last press as well as the real one after it.
        early = registration_block(REAL_F_LOG, F_REGISTERED_AT).replace(F_REGISTERED_AT, "2026-11-25 08:35:38.000")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, early))
        self.assertEqual(again, [])
        self.assertIn("before its last chord", reasons[0])

    def test_a_key_command_matched_or_refused_in_the_app_during_the_test_stands(self):
        for message in (f"KCMD: match in pid:{F_APP} keyboardFocus", f"KCMD: no match in pid:{F_APP} keyboardFocus"):
            for stamp in ("2026-11-25 08:35:35.692", "2026-11-25 08:35:40.935", "2026-11-25 08:35:44.000"):
                with self.subTest(message=message, stamp=stamp):
                    again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, line_at(stamp, message)))
                    self.assertEqual(again, [])
                    self.assertIn("so a chord reached it", reasons[0])

    def test_the_apps_registration_must_list_the_pressed_key_under_exactly_the_pressed_modifiers(self):
        cases = (
            (REAL_F_LOG.replace(" 9, f, 1,", " 9, 1,"), REAL_F_TIMES),                                  # no ⌘F
            (REAL_F_LOG.replace(" 9, f, 1,", " 9, 1,").replace("cmd|shft: (n, z)", "cmd|shft: (n, z, f)"),
             REAL_F_TIMES),                                                                              # only ⇧⌘F
            (REAL_S_LOG.replace('cmd|ctrl: (s, " ")', 'cmd|ctrl: (" ")'), REAL_S_TIMES),                 # no ⌃⌘S
            (REAL_S_LOG.replace('cmd|ctrl: (s, " ")', 'cmd|ctrl: (" ")').replace(" z, 6,", " z, s, 6,"),
             REAL_S_TIMES),                                                                              # only ⌘S
        )
        for log, times in cases:
            with self.subTest(log=log[-200:]):
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, log), (times,))
                self.assertEqual(again, [])
                self.assertIn("do not include", reasons[0])

    def test_no_registration_by_the_app_after_the_last_chord_stands(self):
        removed = REAL_F_LOG.split(F_REGISTERED_AT)[0]
        after_the_test = REAL_F_LOG.replace(F_REGISTERED_AT, "2026-11-25 08:35:50.000")
        for log in (removed, after_the_test):
            with self.subTest(log=log[-120:]):
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, log))
                self.assertEqual(again, [])
                self.assertIn("registered no key commands", reasons[0])

    def test_a_match_that_names_the_apps_own_pid_is_not_this_form(self):
        own = REAL_F_LOG.replace("KCMD: match in pid:1378 keyboardFocus", f"KCMD: match in pid:{F_APP} keyboardFocus")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, own))
        self.assertEqual(again, [])
        self.assertIn("This failure stands", reasons[0])

    def test_only_a_match_in_another_processs_keyboard_focus_table_counts(self):
        for replacement in ("KCMD: no match in pid:1378 keyboardFocus",
                            "KCMD: match in pid:1378 systemKeyCommandOverlay",
                            "KCMD: match in pid:1378 somethingElse"):
            with self.subTest(replacement=replacement):
                log = REAL_F_LOG.replace("KCMD: match in pid:1378 keyboardFocus", replacement)
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, log))
                self.assertEqual(again, [])
                self.assertIn("no chord the simulator failed to deliver at t = 13.06s", reasons[0])

    def test_the_other_processs_own_table_must_hold_the_pressed_chord(self):
        # Without SpringBoard's registration in the log, or with one that lacks ⌘F, the match line does not show
        # that it was this chord SpringBoard took.
        without_f = REAL_SPRINGBOARD_TABLE.replace(" e, f, g,", " e, g,")
        overlay = REAL_SPRINGBOARD_TABLE.replace("environment: keyboardFocus", "environment: systemKeyCommandOverlay")
        for logs in ((REAL_F_LOG,), (without_f, REAL_F_LOG), (overlay, REAL_F_LOG)):
            with self.subTest(logs=logs[0][:60]):
                again, reasons = self.decide(logs)
                self.assertEqual(again, [])
                self.assertIn("no chord the simulator failed to deliver at t = 13.06s", reasons[0])
        # Its table as it stood at the press counts, not one it registered later.
        later = REAL_SPRINGBOARD_TABLE.replace("2026-11-25 08:23:59.963", "2026-11-25 08:35:41.000")
        self.assertEqual(self.decide((later, REAL_F_LOG))[0], [])
        # Its latest table before the press counts: one that held ⌘F and was then replaced by one without it does not.
        replaced = without_f.replace("2026-11-25 08:23:59.963", "2026-11-25 08:30:00.000")
        self.assertEqual(self.decide((REAL_SPRINGBOARD_TABLE, replaced, REAL_F_LOG))[0], [])
        # ⌃⌘S is looked up under {cmd, ctrl}: a table with s only under ⌘ does not hold it.
        ctrl = REAL_SPRINGBOARD_TABLE.replace('cmd|ctrl: (s, " ")', 'cmd|ctrl: (" ")')
        self.assertEqual(self.decide((ctrl, REAL_S_LOG), (REAL_S_TIMES,))[0], [])

    def test_a_process_that_connected_as_the_app_is_not_another_process(self):
        # An earlier launch of the app (pid 32425 connected at 08:35:02.165, before this test) is not SpringBoard,
        # even when its table holds the chord.
        earlier = (line_at("2026-11-25 08:35:02.165", "Connection added: IOHIDEventSystemConnection uuid:92A9CABA-0D88-"
                           "43B3-8D3F-6736F42CBCEF pid:32425 process:Thorbis type:Passive entitlements:0x0", "default")
                   + registration_block(REAL_F_LOG, F_REGISTERED_AT).replace(F_REGISTERED_AT, "2026-11-25 08:35:03.000")
                   .replace("pid:33422", "pid:32425"))
        log = REAL_F_LOG.replace("KCMD: match in pid:1378 keyboardFocus", "KCMD: match in pid:32425 keyboardFocus")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, earlier, log))
        self.assertEqual(again, [])
        self.assertIn("This failure stands", reasons[0])

    def test_a_key_sequence_sent_to_the_app_for_a_chord_stands(self):
        sequence = (f"sequence starting with Keyboard event: <sq: 0x600002934af0; (<keyboardFocus; display: builtin; "
                    f"pid: {F_APP}; token: 0xBBC770A7>)>")
        for stamp in ("2026-11-25 08:35:35.692", "2026-11-25 08:35:40.935"):
            with self.subTest(stamp=stamp):
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG,
                                              line_at(stamp, sequence, "EventDelivery")))
                self.assertEqual(again, [])
                self.assertIn("This failure stands", reasons[0])
        # And to another process: as before, that stands too.
        to_springboard = sequence.replace(f"pid: {F_APP};", "pid: 1378;")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG,
                                      line_at("2026-11-25 08:35:35.692", to_springboard, "EventDelivery")))
        self.assertEqual(again, [])
        self.assertIn("another process than the app", reasons[0])

    def test_one_chord_in_this_form_and_one_with_neither_form_stands(self):
        first_gone = REAL_F_LOG.replace(F_FIRST_TAKEN, "")
        second_gone = REAL_F_LOG.replace(F_TAKEN, "")
        for log, at_ in ((first_gone, "13.06"), (second_gone, "18.24")):
            with self.subTest(at=at_):
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, log))
                self.assertEqual(again, [])
                self.assertIn(f"no chord the simulator failed to deliver at t = {at_}s", reasons[0])

    def test_one_match_does_not_stand_for_two_chords(self):
        # Two presses close enough for their windows to overlap, and one SpringBoard match between them.
        steps = REAL_F_TIMES.replace("18.24 Type 'f'", "14.00 Type 'f'").replace("19.28 Waiting", "14.50 Waiting")
        steps = steps.replace("18.02 Collecting", "13.90 Collecting")
        one = REAL_F_LOG.replace(F_TAKEN, "").replace(F_REGISTERED_AT, "2026-11-25 08:35:37.500")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, one), (steps,))
        self.assertEqual(again, [])
        self.assertIn("no chord the simulator failed to deliver at t = 14.00s", reasons[0])

    def test_a_cache_miss_alone_is_not_proof(self):
        def miss(stamp):
            return (line_at(stamp, "KCMD: no match in pid:1378 keyboardFocus")
                    + line_at(stamp, "cache miss for Keyboard event"))
        missed = REAL_F_LOG.replace(F_FIRST_TAKEN, miss("2026-11-25 08:35:35.691")).replace(
            F_TAKEN, miss("2026-11-25 08:35:40.934"))
        self.assertEqual(missed.count("cache miss for Keyboard event"), 2)
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, missed))
        self.assertEqual(again, [])
        self.assertIn("did not log a cache miss and a bare key", reasons[0])

    def test_two_app_connections_before_the_first_chord_stand(self):
        second = line_at("2026-11-25 08:35:30.000", "Connection added: IOHIDEventSystemConnection uuid:0 pid:33500 "
                         "process:Thorbis type:Passive entitlements:0x0", "default")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, second))
        self.assertEqual(again, [])
        self.assertIn("2 connections", reasons[0])

    def test_a_second_failed_test_in_the_shard_that_does_not_qualify_stops_every_rerun(self):
        rows = real_rows(REAL_F_TIMES, REAL_S_TIMES)
        tapped = session(case(B, "failed", 1))[1:-1]
        rows = rows[:-1] + tapped + [(9999999999.0, "executed", "3 3 0")]
        again, reasons = taps.decide(rows, [], keys=real_keys(REAL_SPRINGBOARD_TABLE, REAL_F_LOG, REAL_S_LOG))
        self.assertEqual(again, [])
        self.assertIn("did not deliver the key chord it failed on", reasons[0])
        self.assertIn("did not deliver the key chord it failed on", reasons[1])
        self.assertIn("no cancelled tap", reasons[2])
        self.assertIn("Not every failed test", reasons[-1])
        # With the cancelled tap in the log all three are run again; the limit of 3 still holds.
        self.assertEqual(taps.decide(rows, [at(1, TAP)], keys=real_keys(REAL_SPRINGBOARD_TABLE, REAL_F_LOG,
                                                                        REAL_S_LOG))[0], [F, S, B])
        self.assertEqual(taps.decide(rows, [at(1, TAP)], limit=2,
                                     keys=real_keys(REAL_SPRINGBOARD_TABLE, REAL_F_LOG, REAL_S_LOG))[0], [])

    def test_the_bare_key_form_decides_exactly_as_before(self):
        again, reasons = taps.decide(session(case(A, "passed", 0), chord_case()), [], keys=chord_keys())
        self.assertEqual(again, [K])
        self.assertEqual(reasons, [
            f"{K}: the simulator did not deliver the key chord it failed on: at t = 17.11s (Type 'k' key with "
            f"modifiers '⌘' (0x10)) backboardd sent the app (pid 15145) the bare key at "
            f"{taps.clock(at(1, 17.405) + 3 * 0.0002)}, as it did for every chord of the test, before the app had "
            f"registered any key commands; the app registered that chord at {taps.clock(at(1, REGISTERED))}, and the "
            "test failed on the wait that came next."])

    def test_a_bare_key_and_a_springboard_match_in_one_test_stand(self):
        # One press reached the app as the bare letter (backboardd found no match in SpringBoard's table for it),
        # the other matched in that same table. No real log shows this; the log contradicts itself, so it proves
        # nothing, in either order.
        bare = (line_at("2026-11-25 08:35:35.691", "KCMD: no match in pid:1378 keyboardFocus")
                + line_at("2026-11-25 08:35:35.691", "cache miss for Keyboard event")
                + line_at("2026-11-25 08:35:35.692", "sequence starting with Keyboard event: <sq: 0x600002934af0; "
                          f"(<keyboardFocus; display: builtin; pid: {F_APP}; token: 0xBBC770A7>)>", "EventDelivery"))
        mixed = REAL_F_LOG.replace(F_FIRST_TAKEN, bare)
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, mixed))
        self.assertEqual(again, [])
        self.assertIn("at t = 18.24s its chords had taken both routes", reasons[0])
        # The other way round (taken first, bare key last).
        second = bare.replace("08:35:35.69", "08:35:40.93")
        reverse = REAL_F_LOG.replace(F_TAKEN, second)
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, reverse))
        self.assertEqual(again, [])
        self.assertIn("at t = 18.24s its chords had taken both routes", reasons[0])
        # A first press that logged both a SpringBoard match and a bare key counts as a bare key, so with a second
        # press taken by SpringBoard the test still took both routes.
        both = REAL_F_LOG.replace(F_FIRST_TAKEN, F_FIRST_TAKEN + bare.split("\n", 1)[1])
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, both))
        self.assertEqual(again, [])
        self.assertIn("both routes", reasons[0])

    def test_three_chords_bare_then_taken_twice_stand(self):
        steps = REAL_F_TIMES.replace(
            "1795595746.802\terror",
            "1795595746.100\tstep\t23.80 Type 'f' key with modifiers '⌘' (0x10)\n"
            "1795595746.200\tstep\t23.90 Waiting 4.0s for \"search-field\" TextField to exist\n"
            "1795595746.802\terror").replace("19.28 Waiting", "19.28 Collecting")
        third = (line_at("2026-11-25 08:35:46.000", "KCMD: no match in pid:1378 systemKeyCommandOverlay")
                 + line_at("2026-11-25 08:35:46.000", "KCMD: match in pid:1378 keyboardFocus"))
        bare = (line_at("2026-11-25 08:35:35.691", "KCMD: no match in pid:1378 keyboardFocus")
                + line_at("2026-11-25 08:35:35.691", "cache miss for Keyboard event")
                + line_at("2026-11-25 08:35:35.692", "sequence starting with Keyboard event: <sq: 0x600002934af0; "
                          f"(<keyboardFocus; display: builtin; pid: {F_APP}; token: 0xBBC770A7>)>", "EventDelivery"))
        log = REAL_F_LOG.replace(F_FIRST_TAKEN, bare).replace(F_REGISTERED_AT, "2026-11-25 08:35:46.300")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, log + third), (steps,))
        self.assertEqual(again, [])
        self.assertIn("This failure stands", reasons[0])

    def test_only_springboards_own_table_counts(self):
        # Review round 1, A5: another process (here pid 6682, or a new pid 4242) whose keyboardFocus table holds ⌘F
        # matches the press, as when another app is in front. It never registered a system overlay table, so it is
        # not SpringBoard, whatever the overlay line names.
        other = REAL_SPRINGBOARD_TABLE.split("2026-11-25 08:23:59.963", 2)[2].join(["2026-11-25 08:30:00.000", ""])
        for pid in ("6682", "4242"):
            table = other.replace("pid:1378", f"pid:{pid}")
            for overlay_too in (False, True):
                with self.subTest(pid=pid, overlay_too=overlay_too):
                    log = REAL_F_LOG.replace("KCMD: match in pid:1378 keyboardFocus", f"KCMD: match in pid:{pid} keyboardFocus")
                    if overlay_too:
                        log = log.replace("KCMD: no match in pid:1378 systemKeyCommandOverlay",
                                          f"KCMD: no match in pid:{pid} systemKeyCommandOverlay")
                    again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, table, log))
                    self.assertEqual(again, [])
                    self.assertIn("no chord the simulator failed to deliver at t = 13.06s", reasons[0])
        # The overlay refusal must be the record right before the match, at the same instant, in the same pid.
        for old, new in (("2026-11-25 08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] "
                          "KCMD: no match in pid:1378 systemKeyCommandOverlay\n", ""),
                         ("08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no",
                          "08:35:40.900 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no")):
            with self.subTest(old=old[-50:]):
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG.replace(old, new)))
                self.assertEqual(again, [])
                self.assertIn("no chord the simulator failed to deliver at t = 18.24s", reasons[0])
        # Without SpringBoard's overlay registration in the log, the match is not shown to be SpringBoard's.
        without_overlay = REAL_SPRINGBOARD_TABLE.replace(REAL_SPRINGBOARD_OVERLAY, "")
        self.assertEqual(self.decide((without_overlay, REAL_F_LOG))[0], [])

    def test_every_chord_is_taken_by_the_same_process(self):
        twin = REAL_SPRINGBOARD_TABLE.replace("pid:1378", "pid:1379")
        log = REAL_F_LOG.replace(F_TAKEN, F_TAKEN.replace("pid:1378", "pid:1379")).replace(
            "08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378",
            "08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1379")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, twin, log))
        self.assertEqual(again, [])
        self.assertIn("no chord the simulator failed to deliver at t = 18.24s", reasons[0])

    def test_springboard_refusing_a_key_in_its_table_during_the_test_stands(self):
        # Review round 1: backboardd found no command for some key in SpringBoard's keyboardFocus table while the test
        # ran. Then it is not shown that SpringBoard's table took every chord.
        for stamp in ("2026-11-25 08:35:30.000", "2026-11-25 08:35:44.000"):
            with self.subTest(stamp=stamp):
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG,
                                              line_at(stamp, "KCMD: no match in pid:1378 keyboardFocus")))
                self.assertEqual(again, [])
                self.assertIn("also found no command for a key in the table of pid 1378", reasons[0])

    def test_a_key_sent_on_after_the_first_chord_stands(self):
        # Review round 1, A4e: a key sequence outside the chords' windows but during the test, to the app or not.
        for pid in (F_APP, 1378):
            with self.subTest(pid=pid):
                sequence = ("sequence starting with Keyboard event: <sq: 0x600002934af0; (<keyboardFocus; display: "
                            f"builtin; pid: {pid}; token: 0xBBC770A7>)>")
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG,
                                              line_at("2026-11-25 08:35:43.000", sequence, "EventDelivery")))
                self.assertEqual(again, [])
                self.assertIn("sent a key on at", reasons[0])

    def test_the_apps_registration_must_follow_the_last_match_within_a_second(self):
        # Review round 1, A2: a registration 4 s after the last press, or after the failed assertion, is not the
        # app answering a keyboard that came to it. Observed gaps: 0.47 s and 0.33 s.
        for stamp in ("2026-11-25 08:35:42.034", "2026-11-25 08:35:45.000", "2026-11-25 08:35:47.000"):
            with self.subTest(stamp=stamp):
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG.replace(F_REGISTERED_AT, stamp)))
                self.assertEqual(again, [])
                self.assertIn("more than 1.0 s after its last chord was taken", reasons[0])
        self.assertEqual(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG.replace(F_REGISTERED_AT,
                                                                                "2026-11-25 08:35:41.834")))[0], [F])

    def test_the_apps_registration_must_be_for_its_keyboard_focus(self):
        # Review round 1: the app's later registration in another environment does not show it declares the chord.
        log = REAL_F_LOG.replace("pid:33422 environment: keyboardFocus", "pid:33422 environment: systemKeyCommandOverlay")
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, log))
        self.assertEqual(again, [])
        self.assertIn("do not include", reasons[0])

    def test_the_last_of_two_matches_in_the_last_window_counts(self):
        # Review round 1: two SpringBoard matches in the last chord's window with the app's registration between
        # them. The later match is the chord's, so the app had registered before it.
        extra = (line_at("2026-11-25 08:35:41.600", "KCMD: no match in pid:1378 systemKeyCommandOverlay")
                 + line_at("2026-11-25 08:35:41.600", "KCMD: match in pid:1378 keyboardFocus"))
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, extra))
        self.assertEqual(again, [])
        self.assertIn("before its last chord", reasons[0])

    def test_the_real_command_k_test_whose_second_press_reached_the_app_stands(self):
        # Lines 345-364 of the same log: ⌘K's first press reached the app as a bare 'k', the app registered, and the
        # second press matched in the app's own table. Had that test failed after it, the failure would stand.
        log = (
            "2026-11-25 08:36:17.428 Df backboardd[1400:16a94] [com.apple.iohid:default] Connection added: IOHIDEventSystemConnection uuid:4265FB9F-AECF-44F1-B078-F6F319F06317 pid:34161 process:Thorbis type:Passive entitlements:0x0 caller:BackBoardServices: ___getHIDEventSystemClient_block_invoke + 276 attributes:{\n"
            "2026-11-25 08:36:27.721 Df backboardd[1400:17e21] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 systemKeyCommandOverlay\n"
            "2026-11-25 08:36:27.721 Df backboardd[1400:17e21] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 keyboardFocus\n"
            "2026-11-25 08:36:27.721 Df backboardd[1400:17e21] [com.apple.BackBoard:EventDeliveryMatching] cache miss for Keyboard event\n"
            "2026-11-25 08:36:27.722 Df backboardd[1400:17e21] [com.apple.BackBoard:EventDelivery] sequence starting with Keyboard event: <sq: 0x600002934af0; (<keyboardFocus; display: builtin; pid: 34161; token: 0xC17DB904>)>\n"
            + registration_block(REAL_F_LOG, F_REGISTERED_AT).replace(F_REGISTERED_AT, "2026-11-25 08:36:28.325")
            .replace("pid:33422", "pid:34161")
            + "2026-11-25 08:36:33.267 Df backboardd[1400:189dd] [com.apple.BackBoard:EventDeliveryMatching] KCMD: no match in pid:1378 systemKeyCommandOverlay\n"
            "2026-11-25 08:36:33.267 Df backboardd[1400:189dd] [com.apple.BackBoard:EventDeliveryMatching] KCMD: match in pid:34161 keyboardFocus\n")
        times = "\n".join([
            "1795595747.075\tstarted\tThorbisUITests/KeyboardShortcutUITests/testCommandKOpensSearch",
            "1795595747.075\tbegin\t2026-11-25 08:35:47.037",
            "1795595779.945\tstep\t32.90 Waiting 30.0s for StaticText (First Match) to exist",
            "1795595785.998\tstep\t38.76 Waiting 30.0s for Button (First Match) to exist",
            "1795595787.012\tstep\t39.92 Checking existence of `\"search-field\" TextField`",
            "1795595787.298\tstep\t40.24 Type 'k' key with modifiers '⌘' (0x10)",
            "1795595788.675\tstep\t41.60 Waiting 4.0s for \"search-field\" TextField to exist",
            "1795595792.857\tstep\t45.82 Collecting debug information to assist test failure triage",
            "1795595793.066\tstep\t46.01 Type 'k' key with modifiers '⌘' (0x10)",
            "1795595795.917\tstep\t48.87 Waiting 4.0s for \"search-field\" TextField to exist",
            "1795595800.000\terror\tThorbisUITests/KeyboardShortcutUITests/testCommandKOpensSearch XCTAssertTrue failed - ⌘K opens Search",
            "1795595801.888\tfailed\tThorbisUITests/KeyboardShortcutUITests/testCommandKOpensSearch 54.842"])
        again, reasons = taps.decide(real_rows(times), [], keys=real_keys(REAL_SPRINGBOARD_TABLE, log))
        self.assertEqual(again, [])
        self.assertIn("no chord the simulator failed to deliver at t = 46.01s", reasons[0])


# Review round 2. The real failures' last steps: the wait after the last chord began at 19.28 s (⌘F) and 18.70 s
# (⌃⌘S), each "Waiting 4.0s", and XCTest wrote "Collecting debug information" at 23.51 s and 23.07 s, after the
# wait had run out, before the failure. In the job's log (ipad1.log) each of its ten such notices follows a
# "Waiting <N>s" step at least N seconds later; the one assertion that failed without a "Waiting" step in run
# 45558161330, shard 3, has none before it.
F_NOTICE = "1795595745.809\tstep\t23.51 Collecting debug information to assist test failure triage\n"
F_ASSERT = "1795595746.802\terror\tThorbisUITests/KeyboardShortcutUITests/testCommandFOpensSearch XCTAssertTrue failed - ⌘F opens Search\n"
# Review round 2, case B7c: the last wait passed at once, and a different assertion failed 0.6 s after it began.
F_OTHER_ASSERT = ("1795595741.900\terror\tThorbisUITests/KeyboardShortcutUITests/testCommandFOpensSearch XCTAssertEqual "
                  'failed: ("3") is not equal to ("4") - job count\n')
F_PASSED_WAIT_TIMES = REAL_F_TIMES.replace(F_NOTICE + F_ASSERT, F_OTHER_ASSERT)


def bare_route(stamp, pid=F_APP):
    """What backboardd logs for a press SpringBoard's table has no command for: the bare key goes to `pid`."""
    later = stamp[:-1] + str(int(stamp[-1]) + 1)
    return (line_at(stamp, "KCMD: no match in pid:1378 keyboardFocus") + line_at(stamp, "cache miss for Keyboard event")
            + line_at(later, "sequence starting with Keyboard event: <sq: 0x600002934af0; (<keyboardFocus; display: "
                             f"builtin; pid: {pid}; token: 0xBBC770A7>)>", "EventDelivery"))


# Review round 2, case N8: the real ⌘F lines with each press sent to the app as a bare key (the first form).
REAL_F_BARE_LOG = REAL_F_LOG.replace(F_FIRST_TAKEN, bare_route("2026-11-25 08:35:35.691")).replace(
    F_TAKEN, bare_route("2026-11-25 08:35:40.934"))
# Review round 2, cases B5a and B10b: another pid that registered SpringBoard's two tables, named on both lines.
OTHER_TABLES = REAL_SPRINGBOARD_TABLE.replace("2026-11-25 08:23:59.963", "2026-11-25 08:35:30.000")


# What each route's reason says.
TAKEN_ROUTE = "matched it in the system's own key commands (pid 1378), not the app's (pid 33422)"
BARE_ROUTE = "backboardd sent the app (pid 33422) the bare key"
NOT_RAN_OUT = "XCTest's record does not show that its last wait"


def taken_by(pid, log=REAL_F_LOG):
    return log.replace("pid:1378 ", f"pid:{pid} ").replace("pid:1378\n", f"pid:{pid}\n")


class LastWaitAndSystemProcessTests(unittest.TestCase):
    """Review round 2: the wait after the last chord must have run out (both forms), and the process that took the
    chord must be the only one in the log that registered the system's own key commands."""

    def decide(self, logs=(REAL_SPRINGBOARD_TABLE, REAL_F_LOG), times=(REAL_F_TIMES,)):
        return taps.decide(real_rows(*times), [], keys=real_keys(*logs))

    def assertRunAgain(self, result, route, tests=(F,)):
        """`result` runs `tests` again, and its first reason names `route` (TAKEN_ROUTE or BARE_ROUTE)."""
        again, reasons = result
        self.assertEqual(again, list(tests), reasons)
        self.assertIn(f"{tests[0]}: the simulator did not deliver the key chord it failed on", reasons[0])
        self.assertIn(route, reasons[0])

    def assertStands(self, result, reason):
        again, reasons = result
        self.assertEqual(again, [], reasons)
        self.assertIn(reason, reasons[0])
        self.assertIn("This failure stands", reasons[0])

    def test_the_fixtures_change_only_what_they_name(self):
        self.assertIn(F_NOTICE + F_ASSERT, REAL_F_TIMES)
        self.assertNotIn("Collecting debug information to assist test failure triage\n1795595746", F_PASSED_WAIT_TIMES)
        self.assertEqual(REAL_F_BARE_LOG.count("cache miss for Keyboard event"), 2)
        self.assertNotIn("KCMD: match in pid:1378", REAL_F_BARE_LOG)

    def test_the_real_failures_waits_ran_out_and_they_are_run_again(self):
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, REAL_S_LOG), (REAL_F_TIMES, REAL_S_TIMES))
        self.assertEqual(again, [F, S], reasons)
        # The same real steps with the chords sent as bare keys: the first form, also run again.
        self.assertRunAgain(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG)), BARE_ROUTE)

    def test_a_last_wait_that_passed_then_another_failed_assertion_stands_in_the_second_form(self):
        # B7c: SpringBoard took both presses, the app registered, the wait found the field and a later assertion
        # failed. Every other proof is there; only XCTest's notice that the wait ran out is not.
        again, reasons = self.decide(times=(F_PASSED_WAIT_TIMES,))
        self.assertEqual(again, [])
        self.assertIn(f"{F}: XCTest's record does not show that its last wait", reasons[0])
        self.assertIn("This failure stands", reasons[0])

    def test_a_last_wait_that_passed_then_another_failed_assertion_stands_in_the_bare_key_form(self):
        # N8: the same on the real lines turned into the first form, and on the ⌘K fixture of run 45148171838.
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG), (F_PASSED_WAIT_TIMES,))
        self.assertEqual(again, [])
        self.assertIn("does not show that its last wait", reasons[0])
        passed = CHORD_STEPS[:-1]
        again, reasons = taps.decide(session(chord_case(steps=passed, error='XCTAssertEqual failed: ("3") is not '
                                                                            'equal to ("4") - job count')),
                                     [], keys=chord_keys())
        self.assertEqual(again, [])
        self.assertIn(f"{K}: XCTest's record does not show that its last wait", reasons[0])

    def test_in_the_second_form_the_notice_must_come_no_sooner_than_the_wait_could_run_out(self):
        # The last wait began at 19.28 s with 4.0 s to run: a notice at 23.27 s is too soon, one at 23.28 s is not.
        for offset, expected in (("23.27", []), ("23.28", [F]), ("19.30", [])):
            with self.subTest(offset=offset):
                times = REAL_F_TIMES.replace("23.51 Collecting", f"{offset} Collecting")
                if expected:
                    self.assertRunAgain(self.decide(times=(times,)), TAKEN_ROUTE)
                else:
                    self.assertStands(self.decide(times=(times,)), NOT_RAN_OUT)
        # The first wait's notice (18.02 s) is before the last wait, so it does not count for it, in either form.
        for logs in ((REAL_SPRINGBOARD_TABLE, REAL_F_LOG), (REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG)):
            again, reasons = self.decide(logs, (REAL_F_TIMES.replace(F_NOTICE, ""),))
            self.assertEqual(again, [])
            self.assertIn("does not show that its last wait", reasons[0])

    def test_in_the_bare_key_form_a_notice_no_sooner_than_the_last_wait_began_counts(self):
        # The bare-key form keeps one thing from before: scripts/tests/test_ci_run_ui_tests.py (unchanged since HEAD)
        # writes its lost chords with the notice straight after the wait, as a stand-in that does not wait, and
        # expects them to be run again. So in this form the notice must follow the last wait and come no sooner than
        # the wait began, but not N seconds after it.
        for offset in ("23.27", "19.28"):
            with self.subTest(offset=offset):
                times = REAL_F_TIMES.replace("23.51 Collecting", f"{offset} Collecting")
                self.assertRunAgain(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG), (times,)), BARE_ROUTE)
        steps = CHORD_STEPS[:-1] + ((17.74, CHORD_STEPS[-1][1]),)
        again, reasons = taps.decide(session(chord_case(steps=steps)), [], keys=chord_keys())
        self.assertEqual(again, [K], reasons)
        self.assertIn("the bare key", reasons[0])
        # Review round 3, C09 and C13: a notice whose offset is earlier than the last wait's own does not count,
        # wherever it is written (the first wait's 18.02 s copied after the last wait, or 19.27 s).
        for offset in ("18.02", "19.27"):
            with self.subTest(offset=offset):
                times = REAL_F_TIMES.replace("23.51 Collecting", f"{offset} Collecting")
                self.assertStands(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG), (times,)), NOT_RAN_OUT)

    def test_only_xctests_collecting_notice_counts(self):
        notice = "App animations complete notification not received, will attempt to continue."
        times = REAL_F_TIMES.replace("23.51 Collecting debug information to assist test failure triage",
                                     f"23.51 {notice}")
        self.assertStands(self.decide(times=(times,)), NOT_RAN_OUT)
        self.assertStands(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG), (times,)), NOT_RAN_OUT)
        # Both notices after the last wait: the Collecting one still counts.
        both = REAL_F_TIMES.replace(F_NOTICE, F_NOTICE.replace("23.51 Collecting debug information to assist test "
                                                               "failure triage", f"23.40 {notice}") + F_NOTICE)
        self.assertRunAgain(self.decide(times=(both,)), TAKEN_ROUTE)
        self.assertRunAgain(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG), (both,)), BARE_ROUTE)

    def test_a_wait_whose_time_cannot_be_read_stands(self):
        for wait in ('Waiting for "search-field" TextField to exist', "Waiting 4.0 s for \"search-field\" TextField",
                     "Waiting s for \"search-field\" TextField to exist"):
            with self.subTest(wait=wait):
                times = REAL_F_TIMES.replace('19.28 Waiting 4.0s for "search-field" TextField to exist', f"19.28 {wait}")
                self.assertNotEqual(times, REAL_F_TIMES)
                for logs in ((REAL_SPRINGBOARD_TABLE, REAL_F_LOG), (REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG)):
                    again, reasons = self.decide(logs, (times,))
                    self.assertEqual(again, [])
                    self.assertIn("does not show that its last wait", reasons[0])
        # A whole number of seconds is read too.
        times = REAL_F_TIMES.replace('19.28 Waiting 4.0s for', "19.28 Waiting 4s for")
        self.assertRunAgain(self.decide(times=(times,)), TAKEN_ROUTE)

    def test_a_second_process_with_the_systems_own_table_stands(self):
        # B5a: pid 4242 registered both of SpringBoard's tables and is named on both lines at each press.
        for stamp in ("2026-11-25 08:35:30.000", "2026-11-25 08:20:00.000"):
            with self.subTest(stamp=stamp):
                tables = REAL_SPRINGBOARD_TABLE.replace("2026-11-25 08:23:59.963", stamp).replace("pid:1378", "pid:4242")
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, tables, taken_by(4242)))
                self.assertEqual(again, [])
                self.assertIn(f"{F}: more than one process registered the system's own key commands (pids 1378, "
                              "4242)", reasons[0])
        # And when 1378 took the presses but another pid registered an overlay table too, at any time in the log.
        for stamp in ("2026-11-25 08:35:30.000", "2026-11-25 08:50:00.000"):
            with self.subTest(taker=1378, stamp=stamp):
                tables = OTHER_TABLES.replace("2026-11-25 08:35:30.000", stamp).replace("pid:1378", "pid:4242")
                again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, tables, REAL_F_LOG))
                self.assertEqual(again, [])
                self.assertIn("more than one process registered the system's own key commands (pids 1378, 4242)",
                              reasons[0])
        # A keyboardFocus table alone, without an overlay table, does not make a process a system one.
        focus_only = OTHER_TABLES.replace(REAL_SPRINGBOARD_OVERLAY.replace("2026-11-25 08:23:59.963",
                                                                           "2026-11-25 08:35:30.000"), "")
        self.assertNotIn("systemKeyCommandOverlay", focus_only)
        self.assertRunAgain(self.decide((REAL_SPRINGBOARD_TABLE, focus_only.replace("pid:1378", "pid:4242"),
                                         REAL_F_LOG)), TAKEN_ROUTE)

    def test_springboard_restarted_under_a_new_pid_stands(self):
        # B10b: SpringBoard came back as pid 5555, registered both tables again, and took both presses.
        again, reasons = self.decide((REAL_SPRINGBOARD_TABLE, OTHER_TABLES.replace("pid:1378", "pid:5555"),
                                      taken_by(5555)))
        self.assertEqual(again, [])
        self.assertIn("(pids 1378, 5555)", reasons[0])
        # With only the new pid's tables in the log it is the one system process, and the presses are run again.
        self.assertRunAgain(self.decide((OTHER_TABLES.replace("pid:1378", "pid:5555"), taken_by(5555))),
                            TAKEN_ROUTE.replace("1378", "5555"))

    def test_an_earlier_launch_of_the_app_with_the_systems_tables_is_not_springboard(self):
        # Review round 2 (mut-r2/extra_launches.py): an earlier Thorbis launch, pid 32425, registered both tables
        # holding ⌘F and backboardd refused and matched the presses in it. With SpringBoard's tables in the log there
        # are two system processes; without them 32425 is the only one, and it is still not SpringBoard, because it
        # connected as the app.
        launch = line_at("2026-11-25 08:35:02.165", "Connection added: IOHIDEventSystemConnection uuid:0 pid:32425 "
                         "process:Thorbis type:Passive entitlements:0x0", "default")
        tables = OTHER_TABLES.replace("pid:1378", "pid:32425").replace("2026-11-25 08:35:30.000",
                                                                       "2026-11-25 08:35:03.000")
        log = taken_by(32425)
        self.assertNotIn("pid:1378", log)
        for logs in ((REAL_SPRINGBOARD_TABLE, launch, tables, log), (launch, tables, log)):
            with self.subTest(with_springboard=len(logs) == 4):
                self.assertStands(self.decide(logs), "no chord the simulator failed to deliver at t = 13.06s")
        # The same tables under a pid that never connected as Thorbis are taken for SpringBoard's.
        self.assertRunAgain(self.decide((tables.replace("pid:32425", "pid:5555"), taken_by(5555))),
                            TAKEN_ROUTE.replace("1378", "5555"))



# Review round 3, C32: three ⌘F presses, each matched in pid 1378's table. The wait after the middle press, at 18.10 s,
# passed (no notice after it), so that press did its job; the waits after the first and last ran out.
F_FIRST_NOTICE = "1795595740.324\tstep\t18.02 Collecting debug information to assist test failure triage\n"
F_THREE_TIMES = REAL_F_TIMES.replace(F_FIRST_NOTICE, F_FIRST_NOTICE
                                     + "1795595740.370\tstep\t18.05 Type 'f' key with modifiers '⌘' (0x10)\n"
                                     + "1795595740.420\tstep\t18.10 Waiting 4.0s for \"search-field\" TextField to exist\n")
F_MIDDLE_TAKEN = (line_at("2026-11-25 08:35:40.600", "KCMD: no match in pid:1378 systemKeyCommandOverlay")
                  + line_at("2026-11-25 08:35:40.600", "KCMD: match in pid:1378 keyboardFocus"))


class EveryChordAndTheSystemsRecordTests(unittest.TestCase):
    """Review round 3: in the second form the wait after EVERY chord ran out; any overlay registration counts as a
    system process; the record before each match is the overlay refusal in that pid; and no key is sent on between
    the presses."""

    decide = LastWaitAndSystemProcessTests.decide
    assertRunAgain = LastWaitAndSystemProcessTests.assertRunAgain
    assertStands = LastWaitAndSystemProcessTests.assertStands

    def test_the_three_chord_fixture_changes_only_what_it_names(self):
        self.assertEqual(F_THREE_TIMES.count("Type 'f' key"), 3)
        self.assertEqual(F_THREE_TIMES.count("Collecting debug information"), 2)
        self.assertEqual(F_THREE_TIMES.replace("1795595740.370\tstep\t18.05 Type 'f' key with modifiers '⌘' (0x10)\n"
                                               "1795595740.420\tstep\t18.10 Waiting 4.0s for \"search-field\" TextField "
                                               "to exist\n", ""), REAL_F_TIMES)

    def test_a_wait_that_passed_after_an_earlier_chord_stands_in_the_second_form(self):
        # C32: the middle press's wait passed. Every other proof is there, so the reason names that press.
        self.assertStands(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, F_MIDDLE_TAKEN), (F_THREE_TIMES,)),
                          f"{F}: XCTest's record does not show that the wait after its chord at t = 18.05s ran out")
        # The real two presses with the first wait's notice gone, or 3.99 s after that wait began (13.75 s + 4.0 s).
        for first in ("", F_FIRST_NOTICE.replace("18.02 Collecting", "17.74 Collecting")):
            with self.subTest(first=first[15:30]):
                self.assertStands(self.decide(times=(REAL_F_TIMES.replace(F_FIRST_NOTICE, first),)),
                                  "the wait after its chord at t = 13.06s ran out")
        # The step after the first chord is not a wait.
        checking = REAL_F_TIMES.replace('13.75 Waiting 4.0s for "search-field" TextField to exist',
                                        '13.75 Checking existence of `"search-field" TextField`')
        self.assertStands(self.decide(times=(checking,)), "the wait after its chord at t = 13.06s ran out")
        # With the first wait's notice 4.0 s after it began, both presses are run again.
        self.assertRunAgain(self.decide(times=(REAL_F_TIMES.replace("18.02 Collecting", "17.75 Collecting"),)),
                            TAKEN_ROUTE)

    def test_in_the_bare_key_form_only_the_last_wait_is_checked(self):
        # HEAD's form, as scripts/tests/test_ci_run_ui_tests.py writes it: one notice, after the last wait.
        self.assertRunAgain(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_BARE_LOG),
                                        (REAL_F_TIMES.replace(F_FIRST_NOTICE, ""),)), BARE_ROUTE)

    def test_an_overlay_registration_that_cannot_be_read_still_counts(self):
        # C22: pid 4242's overlay registration is an empty table on one line, which REGISTERED does not read.
        for message in ("new key command registrations for pid:4242 environment: systemKeyCommandOverlay; "
                        "keyCommands: {}",
                        "new key command registrations for pid:4242 environment: systemKeyCommandOverlay"):
            for stamp in ("2026-11-25 08:35:30.000", "2026-11-25 08:50:00.000"):
                with self.subTest(message=message[-20:], stamp=stamp):
                    extra = line_at(stamp, message, "EventDelivery")
                    self.assertStands(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, extra)),
                                      "more than one process registered the system's own key commands (pids 1378, "
                                      "4242)")
        # Another environment for that pid, or the word only as a prefix, is not an overlay registration.
        for message in ("new key command registrations for pid:4242 environment: keyboardFocus; keyCommands: {}",
                        "new key command registrations for pid:4242 environment: systemKeyCommandOverlayX; "
                        "keyCommands: {}"):
            with self.subTest(message=message[50:80]):
                extra = line_at("2026-11-25 08:35:30.000", message, "EventDelivery")
                self.assertRunAgain(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG, extra)), TAKEN_ROUTE)

    def test_the_record_before_each_match_must_be_the_overlay_refusal_in_that_pid(self):
        # The refusal at both presses replaced by another line at the same instant, or by the same refusal in
        # another pid's overlay.
        for line in ("KCMD: something else entirely", "KCMD: no match in pid:4242 systemKeyCommandOverlay",
                     "KCMD: no match in pid:1378 keyboardFocus"):
            with self.subTest(line=line):
                log = REAL_F_LOG.replace("KCMD: no match in pid:1378 systemKeyCommandOverlay", line)
                self.assertEqual(log.count(line), 2)
                self.assertStands(self.decide((REAL_SPRINGBOARD_TABLE, log)),
                                  f"{F}: no chord the simulator failed to deliver at t = 13.06s")
        # At the last press only.
        log = REAL_F_LOG.replace("08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] "
                                 "KCMD: no match in pid:1378 systemKeyCommandOverlay",
                                 "08:35:40.934 Df backboardd[1400:15c15] [com.apple.BackBoard:EventDeliveryMatching] "
                                 "KCMD: no match in pid:4242 systemKeyCommandOverlay")
        self.assertStands(self.decide((REAL_SPRINGBOARD_TABLE, log)),
                          f"{F}: no chord the simulator failed to deliver at t = 18.24s")

    def test_a_key_sent_on_between_the_presses_stands(self):
        # A key sent to the app (or to SpringBoard) at 08:35:38.000: after the first press's window (to 08:35:36.570)
        # and before the second's (from 08:35:39.560), so neither press's own check sees it.
        for pid in (F_APP, 1378):
            with self.subTest(pid=pid):
                sequence = ("sequence starting with Keyboard event: <sq: 0x600002934af0; (<keyboardFocus; display: "
                            f"builtin; pid: {pid}; token: 0xBBC770A7>)>")
                self.assertStands(self.decide((REAL_SPRINGBOARD_TABLE, REAL_F_LOG,
                                               line_at("2026-11-25 08:35:38.000", sequence, "EventDelivery"))),
                                  f"backboardd sent a key on at {taps.clock(taps.local_seconds('2026-11-25 08:35:38.000'))}"
                                  ", after the test's first chord")

def looked(rows, lead=0.12):
    """`rows` as the tests' own waitForExistence writes them (BYR-2018): one look at the element `lead`
    seconds before each wait for it."""
    out = []
    for when, kind, value in rows:
        offset, _, text = value.partition(" ")
        if kind == "step" and text.startswith("Waiting ") and text.endswith(" to exist"):
            element = text.split(" for ", 1)[1].removesuffix(" to exist")
            out.append((when, kind, f"{float(offset) - lead:.2f} Checking existence of `{element}`"))
        out.append((when, kind, value))
    return out


class LookBeforeTheWaitTests(unittest.TestCase):
    """The tests' own waitForExistence looks at the element once before it waits (BYR-2018)."""

    def failed_after(self, *steps, event=TAP):
        steps = ((16.70, 'Tap "row" Button'),) + steps + ((27.60, "Collecting debug information to assist"),)
        return taps.decide(session(case(B, "failed", 1, steps=steps)), [at(1, event)])

    def test_every_kind_of_lost_tap_and_chord_is_still_known(self):
        rows = looked(session(case(A, "passed", 0), case(B, "failed", 1)))
        self.assertEqual(sum("Checking existence" in value for _, _, value in rows), 4)
        self.assertEqual(taps.decide(rows, [at(1, TAP)])[0], [B])
        again, reasons = taps.decide(looked(session(chord_case())), [], keys=chord_keys())
        self.assertEqual(again, [K], reasons)
        again, reasons = taps.decide(looked(real_rows(REAL_F_TIMES, REAL_S_TIMES)), [],
                                     keys=real_keys(REAL_SPRINGBOARD_TABLE, REAL_F_LOG, REAL_S_LOG))
        self.assertEqual(again, [F, S], reasons)

    def test_a_failure_without_its_evidence_still_stands(self):
        self.assertEqual(taps.decide(looked(session(case(B, "failed", 1))), [])[0], [])
        self.assertEqual(taps.decide(looked(session(case(B, "failed", 1))), [at(1, 25.0)])[0], [])
        self.assertEqual(taps.decide(looked(session(chord_case())), [])[0], [])

    def test_the_tap_must_have_been_cancelled_before_the_look(self):
        look, wait = (17.00, 'Checking existence of `"form" Any`'), (18.00, 'Waiting 9.0s for "form" Any to exist')
        self.assertEqual(self.failed_after(look, wait, event=17.00 + 0.5)[0], [B])
        self.assertEqual(self.failed_after(look, wait, event=17.00 + 0.6)[0], [])
        self.assertEqual(self.failed_after(wait, event=17.00 + 0.6)[0], [B])

    def test_the_chord_must_have_been_lost_before_the_look(self):
        # The last chord's bare key, 17.405, came more than half a second after a look at 16.80.
        steps = [(16.60 if offset == 17.11 else offset, text) for offset, text in CHORD_STEPS]
        steps.insert(7, (16.80, 'Checking existence of `"search-field" TextField`'))
        again, reasons = taps.decide(session(chord_case(steps=steps)), [], keys=chord_keys())
        self.assertEqual(again, [])
        self.assertIn("no chord the simulator failed to deliver", reasons[0])
        self.assertEqual(taps.decide(session(chord_case(steps=steps[:7] + steps[8:])), [], keys=chord_keys())[0], [K])

    def test_a_wait_after_a_chord_runs_from_its_own_step_not_from_the_look(self):
        # SpringBoard's form needs the notice at least 4.0 s after the wait began. The look, 0.5 s sooner, is no help.
        rows = looked(real_rows(REAL_F_TIMES), lead=0.3)
        keys = real_keys(REAL_SPRINGBOARD_TABLE, REAL_F_LOG)
        self.assertEqual(taps.decide(rows, [], keys=keys)[0], [F])
        last = max(index for index, row in enumerate(rows) if row[1] == "step" and " Waiting 4.0s " in row[2])
        waited = float(rows[last][2].split(" ", 1)[0])
        notice = next(index for index in range(last, len(rows)) if "Collecting debug information" in rows[index][2])
        rows[notice] = rows[notice][:2] + (f"{waited + 3.8:.2f} Collecting debug information to assist",)
        again, reasons = taps.decide(rows, [], keys=keys)
        self.assertEqual(again, [])
        self.assertIn("does not show that its last wait", reasons[0])

    def test_only_one_look_at_the_same_element_is_part_of_the_wait(self):
        look = (17.10, 'Checking existence of `"form" Any`')
        wait = (17.44, 'Waiting 10.0s for "form" Any to exist')
        self.assertEqual(self.failed_after(look, wait)[0], [B])
        for steps in ((look, (17.20, look[1]), wait),                                       # two looks
                      ((17.10, 'Checking existence of `"other" Any`'), wait),               # at something else
                      ((17.10, 'Checking existence of `"form" Any, more`'), wait),
                      (look,),                                                              # nothing waited for
                      (look, (17.30, 'Tap "form" Any')),
                      (look, (17.44, 'Waiting 10.0s for "form" Any to not exist')),
                      (look, (17.30, "Find the Window (First Match)"), wait),
                      (wait, (27.50, look[1]))):                                            # the look came after
            with self.subTest(steps=steps):
                again, reasons = self.failed_after(*steps)
                self.assertEqual(again, [])
                self.assertIn("This failure stands", reasons[0])

    def test_a_name_too_long_for_the_record_is_compared_as_far_as_it_goes(self):
        def kept(text):
            return text[:taps.STEP_WIDTH]

        for length in range(80, 125):
            name = "x" * length
            look, wait = kept(f"Checking existence of `{name}`"), kept(f"Waiting 10.0s for {name} to exist")
            with self.subTest(length=length):
                self.assertTrue(taps.looked_before(look, wait))
                self.assertFalse(taps.looked_before(kept(f"Checking existence of `y{name}`"), wait))


class ReadKeysTests(unittest.TestCase):
    def test_messages_are_joined_and_only_backboardds_count(self):
        with tempfile.TemporaryDirectory() as folder:
            log = os.path.join(folder, "taps.log")
            start = taps.local_seconds("2026-11-23 09:55:31.098")
            Path(log).write_text(
                'Filtering the log data using "process == "backboardd" AND (eventMessage CONTAINS "unknown digitizer" OR ...)"\n'
                "Timestamp               Ty Process[PID:TID]\n"
                + compact(start, registration())
                + compact(start - 5, "cache miss for Keyboard event")
                + "2026-11-23 09:55:32.000 E  backboardd[1580:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <x>\n"
                + "2026-11-23 09:55:33.000 Df Thorbis[15145:1] [app] new key command registrations for pid:15145 a\n"
                + "    a later line of the app's own message\n"
                + compact(start + 3, "KCMD: match in pid:15145 keyboardFocus"))
            records = taps.read_keys(log)
        self.assertEqual([text for _, text in records],
                         ["cache miss for Keyboard event", registration(), "KCMD: match in pid:15145 keyboardFocus"])
        self.assertAlmostEqual(records[1][0], start, places=3)
        self.assertEqual(taps.key_commands(records[1][1])[0:2], (15145, "keyboardFocus"))
        groups = taps.key_commands(records[1][1])[2]
        self.assertIn("k", groups[frozenset({"cmd"})])
        self.assertEqual(groups[frozenset({"cmd", "ctrl"})], {"s", '" "'})
        self.assertIsNone(taps.key_commands("cache miss for Keyboard event"))

    def test_the_command_reads_both_kinds_of_line_from_the_one_log(self):
        with tempfile.TemporaryDirectory() as folder:
            times = os.path.join(folder, "times.tsv")
            log = os.path.join(folder, "taps.log")
            rows = session(case(A, "failed", 0), chord_case(index=1))
            Path(times).write_text("".join(f"{at_:.3f}\t{kind}\t{value}\n" for at_, kind, value in rows))
            Path(log).write_text(
                'Filtering the log data using "process == "backboardd" AND (eventMessage CONTAINS "unknown digitizer" OR ...)"\n'
                + time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(int(at(0, TAP)))) + f".{round(at(0, TAP) % 1 * 1000):03d}"
                + " E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <x>\n"
                + "".join(compact(when, text) for when, text in chord_keys(index=1)))
            result = subprocess.run([sys.executable, str(TOOL), "decide", times, log], capture_output=True, text=True,
                                    stdin=subprocess.DEVNULL, timeout=30)
        self.assertEqual((result.returncode, result.stdout), (0, f"{A}\n{K}\n"), result.stderr)
        self.assertIn("did not deliver the key chord", result.stderr)
        self.assertIn("cancelled the tap", result.stderr)

class ConfirmTests(unittest.TestCase):
    def test_the_one_test_passing_alone_counts(self):
        self.assertIsNone(taps.confirm(session(case(B, "passed", 0, steps=())), B))

    def test_anything_else_does_not(self):
        for rows in (session(),                                         # nothing ran
                     session(case(B, "skipped", 0, steps=())),          # skipped on the re-run
                     session(case(A, "passed", 0, steps=())),           # another test ran
                     session(case(B, "passed", 0), case(A, "passed", 1)),
                     session(case(B, "failed", 0)),
                     session(case(B, "passed", 0, steps=()), sessions=2),
                     session(case(B, "passed", 0, steps=()), executed=0),
                     session(case(B, "passed", 0, steps=()), unexpected=1),
                     [row for row in session(case(B, "passed", 0)) if row[1] != "executed"]):
            with self.subTest(rows=rows):
                self.assertIsNotNone(taps.confirm(rows, B))
        passed_with_an_error = session(case(B, "passed", 0, steps=()))
        passed_with_an_error.insert(3, (0.0, "error", f"{B} XCTAssertTrue failed"))
        self.assertIsNotNone(taps.confirm(passed_with_an_error, B))


class FileTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.times = os.path.join(self.dir.name, "times.tsv")
        self.log = os.path.join(self.dir.name, "taps.log")

    def stamp(self, text):
        data = text if isinstance(text, bytes) else text.encode()
        copied = subprocess.run([sys.executable, str(TOOL), "stamp", self.times], input=data,
                                capture_output=True, check=True, timeout=30).stdout
        return copied if isinstance(text, bytes) else copied.decode()

    def test_stamp_copies_every_line_and_notes_the_test_facts(self):
        text = (
            "Test Suite 'Selected tests' started at 2026-11-23 05:58:04.722.\n"
            "Test Suite 'ThorbisUITests.xctest' started at 2026-11-23 05:58:04.723.\n"
            "Test Suite 'JobEstimateHandoffUITests' started at 2026-11-23 05:58:04.724.\n"
            "Test Case '-[ThorbisUITests.JobEstimateHandoffUITests testLongEstimateTitle]' started.\n"
            "    t =     0.00s Start Test at 2026-11-23 06:33:21.636\n"
            "    t =     0.08s     Launch com.thorbis.field\n"
            "    t =    34.83s Tap \"job-money-customer-view\" Button\n"
            "    t =    35.17s     Synthesize event\n"
            "    t =    35.54s Waiting 45.0s for \"handoff-select\" Button to exist\n"
            "    t =    80.65s Collecting debug information to assist test failure triage\n"
            "/x/JobEstimateHandoffUITests.swift:234: error: -[ThorbisUITests.JobEstimateHandoffUITests testLongEstimateTitle] : XCTAssertTrue failed\n"
            "Test Case '-[ThorbisUITests.JobEstimateHandoffUITests testLongEstimateTitle]' failed (82.206 seconds).\n"
            "\t Executed 1 test, with 1 failure (0 unexpected) in 82.206 (82.210) seconds\n"
            "Test Case '-[ThorbisUITests.RowSwipeUITests testEdgeSwipe]' started. \xff\n"
            "Test Case '-[ThorbisUITests.RowSwipeUITests testEdgeSwipe]' skipped (0.159 seconds).\n"
            "\t Executed 47 tests, with 1 test skipped and 5 failures (2 unexpected) in 1349.561 (1349.604) seconds\n"
            "\t Executed 77 tests, with 1 failure (0 unexpected) in 2558.273 (2558.416) seconds\n"
        ).encode("latin-1") + b"not text: \xff\xfe and no newline at the end"
        before = time.time()
        self.assertEqual(self.stamp(text), text)
        rows = taps.read_times(self.times)
        self.assertEqual([(kind, value) for _, kind, value in rows], [
            ("session", "started"),
            ("started", B),
            ("begin", "2026-11-23 06:33:21.636"),
            ("step", '34.83 Tap "job-money-customer-view" Button'),
            ("step", '35.54 Waiting 45.0s for "handoff-select" Button to exist'),
            ("step", "80.65 Collecting debug information to assist test failure triage"),
            ("error", f"{B} XCTAssertTrue failed"),
            ("failed", f"{B} 82.206"),
            ("executed", "1 1 0"),
            ("started", "ThorbisUITests/RowSwipeUITests/testEdgeSwipe"),
            ("skipped", "ThorbisUITests/RowSwipeUITests/testEdgeSwipe 0.159"),
            ("executed", "47 5 2"),
            ("executed", "77 1 0"),
        ])
        self.assertTrue(all(before - 1 <= at <= time.time() + 1 for at, _, _ in rows))
        for line in Path(self.times).read_text().splitlines():
            self.assertRegex(line, r"^\d+\.\d{3}\t")

    def test_stamp_keeps_copying_when_it_cannot_write_the_times(self):
        self.times = os.path.join(self.dir.name, "no-such-directory", "times.tsv")
        text = "Test Case '-[A.B testC]' started.\nmore\n"
        self.assertEqual(self.stamp(text), text)

    @unittest.skipUnless(os.path.exists("/dev/full"), "needs /dev/full")
    def test_stamp_keeps_copying_when_writing_the_times_fails(self):
        self.times = "/dev/full"
        text = "Test Case '-[A.B testC]' started.\nmore\n" * 50
        self.assertEqual(self.stamp(text), text)

    def test_stamp_passes_each_line_on_and_times_it_as_it_arrives(self):
        env = {key: value for key, value in os.environ.items() if key != "PYTHONUNBUFFERED"}
        process = subprocess.Popen([sys.executable, str(TOOL), "stamp", self.times], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, env=env)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.kill)
        process.stdin.write(b"Test Case '-[ThorbisUITests.JobEstimateHandoffUITests testLongEstimateTitle]' started.\n")
        process.stdin.flush()
        ready, _, _ = select.select([process.stdout], [], [], 10)
        self.assertTrue(ready, "stamp held the line back")
        self.assertIn(b"started", process.stdout.readline())
        time.sleep(0.3)
        process.stdin.write(b"Test Case '-[ThorbisUITests.JobEstimateHandoffUITests testLongEstimateTitle]' failed (0.3 seconds).\n")
        process.stdin.close()
        process.stdout.read()
        self.assertEqual(process.wait(timeout=10), 0)
        (began, _, _), (ended, _, _) = taps.read_times(self.times)
        self.assertGreaterEqual(ended - began, 0.25)

    def test_events_are_read_from_the_stream_and_its_header_is_not_one(self):
        Path(self.log).write_text(
            'Filtering the log data using "process == "backboardd" AND eventMessage CONTAINS "unknown digitizer""\n'
            "Timestamp               Ty Process[PID:TID]\n"
            "2026-11-23 06:33:58.000 E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <BKIOHIDService: 0x2>\n"
            "2026-11-23 06:33:56.274 E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <BKIOHIDService: 0x600002c08d00; serviceStatus: <unknown>>\n"
            "2026-11-23 06:33:56.275 E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] didn't see a previous touch down or range-in event for pathIndex:2; skipping event\n"
            "2026-11-23 06:40:00.000 E  Thorbis[4511:1] the words unknown digitizer in an app's own line\n"
            "2026-11-23 06:40:01.000 E  Thorbis[4511:1] [app] forwarded from backboardd: unknown digitizer\n"
            "2026-11-23 06:40:02.000 E  backboardd[5334:1] [com.apple.BackBoard:TouchEvents] unknown service\n"
        )
        expected = taps.local_seconds("2026-11-23 06:33:56.274")
        events = taps.read_events(self.log)
        self.assertEqual(len(events), 2)
        self.assertAlmostEqual(events[0], expected, places=3)
        self.assertAlmostEqual(events[1] - events[0], 1.726, places=3)

    def test_the_tests_clock_and_the_logs_clock_are_read_in_the_same_local_time(self):
        code = ("import sys, time; sys.path.insert(0, sys.argv[1]); import ci_cancelled_taps as t; "
                "s = time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(1795400000)) + '.250'; "
                "print(t.local_seconds(s))")
        for zone in ("UTC", "America/Los_Angeles", "Asia/Kolkata"):
            with self.subTest(zone=zone):
                result = subprocess.run([sys.executable, "-c", code, str(ROOT / "scripts")], capture_output=True,
                                        text=True, env=dict(os.environ, TZ=zone), timeout=30, check=True)
                self.assertAlmostEqual(float(result.stdout), 1795400000.25, places=3)

    def run_tool(self, *args):
        return subprocess.run([sys.executable, str(TOOL), *args], capture_output=True, text=True,
                              stdin=subprocess.DEVNULL, timeout=30)

    def decide(self, *extra):
        return self.run_tool("decide", self.times, self.log, *extra)

    def write_run(self, offset):
        rows = session(case(A, "failed", 0), case(B, "failed", 1))
        Path(self.times).write_text("".join(f"{at_:.3f}\t{kind}\t{value}\n" for at_, kind, value in rows))
        events = (at(0, TAP), at(1, offset))
        Path(self.log).write_text("".join(
            time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(int(event))) + f".{round(event % 1 * 1000):03d}"
            " E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <x>\n"
            for event in events))

    def test_the_command_prints_the_tests_to_run_again(self):
        self.write_run(TAP)
        result = self.decide()
        self.assertEqual((result.returncode, result.stdout), (0, f"{A}\n{B}\n"))
        self.assertIn(taps.clock(at(1, TAP)), result.stderr)

    def test_the_command_prints_nothing_when_the_failure_stands(self):
        self.write_run(25.0)
        result = self.decide()
        self.assertEqual((result.returncode, result.stdout), (1, ""))
        self.assertIn("This failure stands", result.stderr)

    def test_the_limit_can_be_set(self):
        self.write_run(TAP)
        self.assertEqual((self.decide("--limit", "1").returncode, self.decide("--limit", "1").stdout), (1, ""))
        self.assertEqual(self.decide("--limit", "2").returncode, 0)
        for extra in (("--other", "1"), ("--limit",), ("--limit", "x")):
            with self.subTest(extra=extra):
                self.assertEqual(self.decide(*extra).returncode, 2)

    def test_a_missing_or_damaged_file_stops_every_rerun(self):
        self.write_run(TAP)
        good = Path(self.times).read_text().splitlines(keepends=True)
        after = next(i for i, line in enumerate(good) if f"\tstarted\t{B}" in line) + 1
        for junk in ("junk\n", "1.0\tstarted\n", "1.0\tstarted\tA\textra\n", "x\tstarted\tA\n",
                     "1.0\tbegin\tnot a time\n", "1.0\tstep\tx Tap\n"):
            with self.subTest(junk=junk):
                Path(self.times).write_text("".join(good[:after] + [junk] + good[after:]))
                result = self.decide()
                self.assertEqual((result.returncode, result.stdout), (1, ""))
                self.assertNotIn("Traceback", result.stderr)
        Path(self.times).write_text("".join(good))
        os.remove(self.log)
        result = self.decide()
        self.assertEqual((result.returncode, result.stdout), (1, ""))
        self.assertIn("could not be read", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_confirm_exits_0_only_for_the_one_test_passing(self):
        rows = session(case(B, "passed", 0, steps=()))
        Path(self.times).write_text("".join(f"{at_:.3f}\t{kind}\t{value}\n" for at_, kind, value in rows))
        self.assertEqual(self.run_tool("confirm", self.times, B).returncode, 0)
        result = self.run_tool("confirm", self.times, A)
        self.assertEqual(result.returncode, 1)
        self.assertIn("alone", result.stderr)
        Path(self.times).write_text("")
        self.assertEqual(self.run_tool("confirm", self.times, B).returncode, 1)
        os.remove(self.times)
        self.assertEqual(self.run_tool("confirm", self.times, B).returncode, 1)

    def test_a_wrong_command_line_is_refused(self):
        for args in ([], ["decide", self.times], ["decide", self.times, self.log, "--limit", "x"], ["stamp"],
                     ["confirm", self.times], ["other", "a", "b"]):
            with self.subTest(args=args):
                self.assertEqual(self.run_tool(*args).returncode, 2)


# Run 47971579115 (head 530b161c), iPhone shard 5, job 147165486279 (BYR-1945). Four tests in a row failed in
# Set Up: XCTest launched the app and waited 10 s for testmanagerd's request to keep it running, and runningboardd
# saw none of the four requests until after each test had ended, while each app was alive and ready.
LAUNCH_CLASS = "ThorbisUITests/CustomerDocumentBookRecoveryUITests/"
H1 = LAUNCH_CLASS + "testEmptyDraftDoesNotInventCurrencyOrShowZero"
H2 = LAUNCH_CLASS + "testEmptyIssuedPackageCannotOfferReview"
H3 = LAUNCH_CLASS + "testEmptyIssuedRevisionCannotOfferReviewEvenWithExplicitCurrency"
H4 = LAUNCH_CLASS + "testEmptyIssuedRevisionWithMismatchedTotalCannotShowZeroOrOfferReview"
H5 = LAUNCH_CLASS + "testInvalidDraftAmountsShowAnExplicitUnavailableStateWithoutCrashing"
H6 = LAUNCH_CLASS + "testIssuedPackageWithMismatchedTotalCannotOfferReview"
HELD = [H1, H2, H3, H4]
# The job log's line 747, then its lines 750 to 829 (tests 1 to 5), with the Actions time prefix removed.
# After the first launch timed out, XCTest wrote every later test's steps further in.
SHARD5_SESSION = "Test Suite 'Selected tests' started at 2026-12-08 03:28:57.574.\n"
SHARD5_JOB = """\
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyDraftDoesNotInventCurrencyOrShowZero]' started.
    t =     0.00s Start Test at 2026-12-08 03:28:57.583
    t =     0.93s Set Up
    t =     0.95s Open com.thorbis.field
    t =     0.95s     Launch com.thorbis.field
<unknown>:0: error: -[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyDraftDoesNotInventCurrencyOrShowZero] : Failed to get background assertion for target app with pid 10800: Timed out while acquiring background assertion.
    t =    72.25s Tear Down
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyDraftDoesNotInventCurrencyOrShowZero]' failed (72.683 seconds).
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedPackageCannotOfferReview]' started.
    t =     0.00s Start Test at 2026-12-08 03:30:10.266
    t =     0.12s Set Up
    t =     0.12s         Open com.thorbis.field
    t =     0.12s             Launch com.thorbis.field
    t =     0.13s                 Terminate com.thorbis.field:10800
<unknown>:0: error: -[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedPackageCannotOfferReview] : Failed to get background assertion for target app with pid 13443: Timed out while acquiring background assertion.
    t =    30.65s Tear Down
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedPackageCannotOfferReview]' failed (30.753 seconds).
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedRevisionCannotOfferReviewEvenWithExplicitCurrency]' started.
    t =     0.00s Start Test at 2026-12-08 03:30:41.020
    t =     0.13s Set Up
    t =     0.14s                 Open com.thorbis.field
    t =     0.14s                     Launch com.thorbis.field
    t =     0.14s                         Terminate com.thorbis.field:13443
<unknown>:0: error: -[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedRevisionCannotOfferReviewEvenWithExplicitCurrency] : Failed to get background assertion for target app with pid 14464: Timed out while acquiring background assertion.
    t =    17.23s Tear Down
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedRevisionCannotOfferReviewEvenWithExplicitCurrency]' failed (17.284 seconds).
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedRevisionWithMismatchedTotalCannotShowZeroOrOfferReview]' started.
    t =     0.00s Start Test at 2026-12-08 03:30:58.304
    t =     0.05s Set Up
    t =     0.05s                         Open com.thorbis.field
    t =     0.06s                             Launch com.thorbis.field
    t =     0.06s                                 Terminate com.thorbis.field:14464
<unknown>:0: error: -[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedRevisionWithMismatchedTotalCannotShowZeroOrOfferReview] : Failed to get background assertion for target app with pid 14903: Timed out while acquiring background assertion.
    t =    14.75s Tear Down
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testEmptyIssuedRevisionWithMismatchedTotalCannotShowZeroOrOfferReview]' failed (14.832 seconds).
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testInvalidDraftAmountsShowAnExplicitUnavailableStateWithoutCrashing]' started.
    t =     0.00s Start Test at 2026-12-08 03:31:13.137
    t =     0.09s Set Up
    t =     0.09s                                 Open com.thorbis.field
    t =     0.09s                                     Launch com.thorbis.field
    t =     0.09s                                         Terminate com.thorbis.field:14903
    t =    11.68s                                         Setting up automation session
    t =    14.60s                                         Wait for com.thorbis.field to idle
    t =    16.56s                                 Waiting 15.0s for "Job actions" Button to exist
    t =    17.59s                                     Checking `Expect predicate `existsNoRetry == 1` for object "Job actions" Button`
    t =    17.59s                                         Checking existence of `"Job actions" Button`
    t =    19.13s                                 Tap "Job actions" Button
    t =    19.13s                                     Wait for com.thorbis.field to idle
    t =    19.63s                                     Find the "Job actions" Button
    t =    20.32s                                     Check for interrupting elements affecting "Job actions" Button
    t =    20.67s                                     Synthesize event
    t =    21.24s                                     Wait for com.thorbis.field to idle
    t =    21.76s                                 Waiting 10.0s for Button (First Match) to exist
    t =    22.82s                                     Checking `Expect predicate `existsNoRetry == 1` for object Button (First Match)`
    t =    22.83s                                         Checking existence of `Button (First Match)`
    t =    23.13s                                 Tap Button (First Match)
    t =    23.13s                                     Wait for com.thorbis.field to idle
    t =    23.13s                                     Find the Button (First Match)
    t =    23.40s                                     Check for interrupting elements affecting "Customer view" Button
    t =    23.57s                                     Synthesize event
    t =    23.90s                                     Wait for com.thorbis.field to idle
    t =    24.39s                                 Waiting 10.0s for "customer-estimate-00000000-0000-4000-8000-000000002238" Button to exist
    t =    25.42s                                     Checking `Expect predicate `existsNoRetry == 1` for object "customer-estimate-00000000-0000-4000-8000-000000002238" Button`
    t =    25.42s                                         Checking existence of `"customer-estimate-00000000-0000-4000-8000-000000002238" Button`
    t =    25.57s                                 Tap "customer-estimate-00000000-0000-4000-8000-000000002238" Button
    t =    25.57s                                     Wait for com.thorbis.field to idle
    t =    25.58s                                     Find the "customer-estimate-00000000-0000-4000-8000-000000002238" Button
    t =    25.75s                                     Check for interrupting elements affecting "customer-estimate-00000000-0000-4000-8000-000000002238" Button
    t =    25.93s                                     Synthesize event
    t =    26.27s                                     Wait for com.thorbis.field to idle
    t =    26.67s                                 Waiting 10.0s for StaticText (First Match) to exist
    t =    27.74s                                     Checking `Expect predicate `existsNoRetry == 1` for object StaticText (First Match)`
    t =    27.74s                                         Checking existence of `StaticText (First Match)`
    t =    28.26s                                 Checking existence of `"Next document" Button`
    t =    28.43s                                 Checking existence of `"Review and sign" Button`
    t =    28.59s                                 Checking existence of `"Sign for the work" Button`
    t =    28.77s                                 Find the Target Application 'com.thorbis.field'
    t =    29.24s Added attachment named 'Unverifiable draft estimate amounts'
    t =    29.25s Tear Down
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testInvalidDraftAmountsShowAnExplicitUnavailableStateWithoutCrashing]' passed (29.563 seconds).
"""
# The same log's lines 830 to 856: test 6, from its start to the wait after its second tap.
SHARD5_TEST6 = """\
Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests testIssuedPackageWithMismatchedTotalCannotOfferReview]' started.
    t =     0.00s Start Test at 2026-12-08 03:31:42.701
    t =     0.05s Set Up
    t =     0.05s                                 Open com.thorbis.field
    t =     0.05s                                     Launch com.thorbis.field
    t =     0.05s                                         Terminate com.thorbis.field:15588
    t =     4.70s                                         Setting up automation session
    t =     7.18s                                         Wait for com.thorbis.field to idle
    t =     9.14s                                 Waiting 15.0s for "Job actions" Button to exist
    t =    10.23s                                     Checking `Expect predicate `existsNoRetry == 1` for object "Job actions" Button`
    t =    10.24s                                         Checking existence of `"Job actions" Button`
    t =    11.75s                                 Tap "Job actions" Button
    t =    11.75s                                     Wait for com.thorbis.field to idle
    t =    12.35s                                     Find the "Job actions" Button
    t =    13.12s                                     Check for interrupting elements affecting "Job actions" Button
    t =    13.25s                                     Synthesize event
    t =    13.72s                                     Wait for com.thorbis.field to idle
    t =    14.42s                                 Waiting 10.0s for Button (First Match) to exist
    t =    15.44s                                     Checking `Expect predicate `existsNoRetry == 1` for object Button (First Match)`
    t =    15.44s                                         Checking existence of `Button (First Match)`
    t =    16.00s                                 Tap Button (First Match)
    t =    16.00s                                     Wait for com.thorbis.field to idle
    t =    16.06s                                     Find the Button (First Match)
    t =    16.29s                                     Check for interrupting elements affecting "Customer view" Button
    t =    16.44s                                     Synthesize event
    t =    16.78s                                     Wait for com.thorbis.field to idle
    t =    16.83s                                 Waiting 10.0s for "customer-estimate-00000000-0000-4000-8000-000000002218" Button to exist
"""
# The simulator's log stream for those minutes. The first two lines are the job's own stream header, and the
# two backboardd records are real lines of that stream. The testmanagerd and runningboardd lines are composed
# from the results bundle's decoded entries (format and arguments): no testmanagerd or runningboardd line has
# been captured by the job's stream yet, because its filter did not ask for them. Some carry a made-up
# [subsystem:category] bracket and some none, since how a live stream shows them is not known. A continuation
# line of each held request names backboardd and "unknown digitizer", which the tap reader must not take.
SHARD5_STREAM = """\
Filtering the log data using "process == "backboardd" AND (composedMessage CONTAINS "unknown digitizer" OR composedMessage CONTAINS "KCMD: " OR composedMessage CONTAINS "cache miss for Keyboard event" OR composedMessage CONTAINS "sequence starting with Keyboard event" OR composedMessage CONTAINS "new key command registrations for pid:" OR (composedMessage CONTAINS "Connection added: " AND composedMessage CONTAINS " process:Thorbis "))"
Timestamp               Ty Process[PID:TID]
2026-12-08 03:28:45.848 Df runningboardd[3413:8940] Acquiring assertion targeting [app<com.thorbis.field.uitests.xctrunner((null))>:9769] from originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| "Developer testing" ID:3413-9342-918 target:9769 attributes:[
\t]>
2026-12-08 03:28:45.910 Df testmanagerd[9342:888f] Created process assertion for pid 9769: <BKSProcessAssertion: 0x600002108ff0>, waiting for response from assertiond.
2026-12-08 03:28:57.156 Df runningboardd[3413:8940] Acquiring assertion targeting [app<com.thorbis.field.uitests.xctrunner((null))>:9769] from originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| "Developer testing" ID:3413-9342-919 target:9769 attributes:[
\t]>
2026-12-08 03:28:57.218 Df testmanagerd[9342:90cb] Created process assertion for pid 9769: <BKSProcessAssertion: 0x600002103750>, waiting for response from assertiond.
2026-12-08 03:29:19.418 Df runningboardd[3413:6ade] Now tracking process: [app<com.thorbis.field((null))>:10800]
2026-12-08 03:29:20.899 Df testmanagerd[9342:93bd] [com.example.unknown:subsystem] Created process assertion for pid 10800: <BKSProcessAssertion: 0x600002102120>, waiting for response from assertiond.
2026-12-08 03:29:24.990 Df runningboardd[3413:6a5d] Setting client for [app<com.thorbis.field((null))>:10800] as ready
2026-12-08 03:29:25.046 Df backboardd[3432:96f6] [com.apple.iohid:default] Connection added: IOHIDEventSystemConnection uuid:B323A899-42CB-4E13-AC0A-F1840D22A774 pid:10800 process:Thorbis type:Passive entitlements:0x0 caller:BackBoardServices: ___getHIDEventSystemClient_block_invoke + 276 attributes:{
    HighFrequency = 0;
    bundleID = "com.thorbis.field";
    pid = 10800;
} state:0x0 events:0 mask:0x0 dropped:0 dropStatus:0 droppedMask:0x0 lastDroppedTime:NONE
2026-12-08 03:30:10.563 Df runningboardd[3413:6ade] [com.example.unknown:process] Removing process: [app<com.thorbis.field((null))>:10800]
2026-12-08 03:30:10.568 Df runningboardd[3413:376f] Notifying connection [osservice<com.apple.SpringBoard>:3410] that process [app<com.thorbis.field((null))>:10800] exited with context <RBSProcessExitContext| specific, status:<RBSProcessExitStatus| domain:signal(2) code:SIGTERM(15)>>
2026-12-08 03:30:29.346 Df runningboardd[3413:95c2] Now tracking process: [app<com.thorbis.field((null))>:13443]
2026-12-08 03:30:30.767 Df testmanagerd[9342:b2f1] [com.example.unknown:subsystem] Created process assertion for pid 13443: <BKSProcessAssertion: 0x6000021035c0>, waiting for response from assertiond.
2026-12-08 03:30:33.954 Df runningboardd[3413:6a5d] Setting client for [app<com.thorbis.field((null))>:13443] as ready
2026-12-08 03:30:34.032 Df backboardd[3432:96f6] [com.apple.iohid:default] Connection added: IOHIDEventSystemConnection uuid:2DEF3FD4-DED6-491E-93E8-70C0C4BEF4E7 pid:13443 process:Thorbis type:Passive entitlements:0x0 caller:BackBoardServices: ___getHIDEventSystemClient_block_invoke + 276 attributes:{
    HighFrequency = 0;
    bundleID = "com.thorbis.field";
    pid = 13443;
} state:0x0 events:0 mask:0x0 dropped:0 dropStatus:0 droppedMask:0x0 lastDroppedTime:NONE
2026-12-08 03:30:42.572 Df runningboardd[3413:8940] [com.example.unknown:process] Removing process: [app<com.thorbis.field((null))>:13443]
2026-12-08 03:30:42.574 Df runningboardd[3413:376f] Notifying connection [osservice<com.apple.SpringBoard>:3410] that process [app<com.thorbis.field((null))>:13443] exited with context <RBSProcessExitContext| specific, status:<RBSProcessExitStatus| domain:signal(2) code:SIGTERM(15)>>
2026-12-08 03:30:46.621 Df runningboardd[3413:376f] Now tracking process: [app<com.thorbis.field((null))>:14464]
2026-12-08 03:30:48.125 Df testmanagerd[9342:bc0a] [com.example.unknown:subsystem] Created process assertion for pid 14464: <BKSProcessAssertion: 0x600002106710>, waiting for response from assertiond.
2026-12-08 03:30:50.177 Df runningboardd[3413:6a5d] Setting client for [app<com.thorbis.field((null))>:14464] as ready
2026-12-08 03:30:58.326 Df runningboardd[3413:8923] [com.example.unknown:process] Removing process: [app<com.thorbis.field((null))>:14464]
2026-12-08 03:30:58.329 Df runningboardd[3413:95c2] Notifying connection [osservice<com.apple.SpringBoard>:3410] that process [app<com.thorbis.field((null))>:14464] exited with context <RBSProcessExitContext| specific, status:<RBSProcessExitStatus| domain:signal(2) code:SIGTERM(15)>>
2026-12-08 03:31:01.411 Df runningboardd[3413:8940] Now tracking process: [app<com.thorbis.field((null))>:14903]
2026-12-08 03:31:02.937 Df testmanagerd[9342:c611] [com.example.unknown:subsystem] Created process assertion for pid 14903: <BKSProcessAssertion: 0x60000210aad0>, waiting for response from assertiond.
2026-12-08 03:31:04.301 Df runningboardd[3413:37f1] Setting client for [app<com.thorbis.field((null))>:14903] as ready
2026-12-08 03:31:13.370 Df runningboardd[3413:95c2] [com.example.unknown:process] Removing process: [app<com.thorbis.field((null))>:14903]
2026-12-08 03:31:13.375 Df runningboardd[3413:6ade] Notifying connection [osservice<com.apple.SpringBoard>:3410] that process [app<com.thorbis.field((null))>:14903] exited with context <RBSProcessExitContext| specific, status:<RBSProcessExitStatus| domain:signal(2) code:SIGTERM(15)>>
2026-12-08 03:31:22.502 E  testmanagerd[9342:90cb] Error acquiring assertion: <Error Domain=RBSAssertionErrorDomain Code=2 "Specified target process 10800 does not exist" UserInfo={NSLocalizedFailureReason=Specified target process 10800 does not exist}>
2026-12-08 03:31:22.504 E  testmanagerd[9342:90cb] Error acquiring assertion: <Error Domain=RBSAssertionErrorDomain Code=2 "Specified target process 13443 does not exist" UserInfo={NSLocalizedFailureReason=Specified target process 13443 does not exist}>
2026-12-08 03:31:22.504 E  testmanagerd[9342:90cb] Error acquiring assertion: <Error Domain=RBSAssertionErrorDomain Code=2 "Specified target process 14464 does not exist" UserInfo={NSLocalizedFailureReason=Specified target process 14464 does not exist}>
2026-12-08 03:31:22.504 E  testmanagerd[9342:90cb] Error acquiring assertion: <Error Domain=RBSAssertionErrorDomain Code=2 "Specified target process 14903 does not exist" UserInfo={NSLocalizedFailureReason=Specified target process 14903 does not exist}>
2026-12-08 03:31:22.525 Df runningboardd[3413:6ade] [com.example.unknown:assertion] Acquiring assertion targeting 10800 from originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| "Developer testing" ID:3413-9342-1167 target:10800 attributes:[
\t<RBSLegacyAttribute| requestedReason:BackgroundUI reason:BackgroundUI flags:( PreventTaskSuspend )> (invented continuation; also says backboardd[1:2] unknown digitizer to test the readers)
\t]>
2026-12-08 03:31:22.539 Df runningboardd[3413:8940] [com.example.unknown:assertion] Acquiring assertion targeting 13443 from originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| "Developer testing" ID:3413-9342-1168 target:13443 attributes:[
\t<RBSLegacyAttribute| requestedReason:BackgroundUI reason:BackgroundUI flags:( PreventTaskSuspend )> (invented continuation; also says backboardd[1:2] unknown digitizer to test the readers)
\t]>
2026-12-08 03:31:22.540 Df runningboardd[3413:6ade] [com.example.unknown:assertion] Acquiring assertion targeting 14464 from originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| "Developer testing" ID:3413-9342-1169 target:14464 attributes:[
\t<RBSLegacyAttribute| requestedReason:BackgroundUI reason:BackgroundUI flags:( PreventTaskSuspend )> (invented continuation; also says backboardd[1:2] unknown digitizer to test the readers)
\t]>
2026-12-08 03:31:22.540 Df runningboardd[3413:8940] [com.example.unknown:assertion] Acquiring assertion targeting 14903 from originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| "Developer testing" ID:3413-9342-1170 target:14903 attributes:[
\t<RBSLegacyAttribute| requestedReason:BackgroundUI reason:BackgroundUI flags:( PreventTaskSuspend )> (invented continuation; also says backboardd[1:2] unknown digitizer to test the readers)
\t]>
2026-12-08 03:31:24.521 Df runningboardd[3413:8941] Now tracking process: [app<com.thorbis.field((null))>:15588]
2026-12-08 03:31:24.687 Df testmanagerd[9342:90cb] [com.example.unknown:subsystem] Created process assertion for pid 15588: <BKSProcessAssertion: 0x600002100640>, waiting for response from assertiond.
2026-12-08 03:31:24.723 Df runningboardd[3413:6a5d] [com.example.unknown:assertion] Acquiring assertion targeting [app<com.thorbis.field((null))>:15588] from originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| "Developer testing" ID:3413-9342-1174 target:15588 attributes:[
\t<RBSLegacyAttribute| requestedReason:BackgroundUI reason:BackgroundUI flags:( PreventTaskSuspend )> (invented continuation; also says backboardd[1:2] unknown digitizer to test the readers)
\t]>
2026-12-08 03:31:27.209 Df runningboardd[3413:6a5d] Setting client for [app<com.thorbis.field((null))>:15588] as ready
"""


def shard5_summary(executed, failures):
    """xcodebuild's summary of a session. Made up: the real one comes after all 77 tests of the shard."""
    return f"\t Executed {executed} tests, with {failures} failures (0 unexpected) in 1.0 (1.0) seconds\n"


def stamped(text):
    """The rows `stamp` writes for the given xcodebuild output."""
    with tempfile.TemporaryDirectory() as folder:
        times = os.path.join(folder, "times.tsv")
        subprocess.run([sys.executable, str(TOOL), "stamp", times], input=text.encode(), capture_output=True,
                       check=True, timeout=30)
        return taps.read_times(times)


@functools.lru_cache(maxsize=None)
def _shard5_rows():
    return tuple(stamped(SHARD5_SESSION + SHARD5_JOB + shard5_summary(5, 4)))


def shard5_rows():
    """Tests 1 to 5 of shard 5 as `stamp` notes them, in a session of five tests with four failures."""
    return list(_shard5_rows())


def steps_by_test(rows):
    """Each test's steps, as "offset text", in the order `stamp` noted them."""
    found, name = {}, None
    for _, kind, value in rows:
        if kind == "started":
            name = value
            found[name] = []
        elif kind in ("passed", "failed", "skipped"):
            name = None
        elif name and kind == "step":
            found[name].append(value)
    return found


def write_rows(path, rows):
    Path(path).write_text("".join(f"{at_:.3f}\t{kind}\t{value}\n" for at_, kind, value in rows), encoding="utf-8")


# Composed lines in the shape of the stream's daemon lines, for the cases below.
def app_target(pid, bundle="com.thorbis.field"):
    return f"[app<{bundle}((null))>:{pid}]"


def daemon(clock_, process, message):
    ids = {"testmanagerd": "9342:93bd", "runningboardd": "3413:6ade"}
    return f"2026-12-08 {clock_} Df {process}[{ids[process]}] {message}\n"


def tracked_line(clock_, pid):
    return daemon(clock_, "runningboardd", f"Now tracking process: {app_target(pid)}")


def asked_line(clock_, pid):
    return daemon(clock_, "testmanagerd", f"Created process assertion for pid {pid}: <BKSProcessAssertion: "
                                          "0x600002102120>, waiting for response from assertiond.")


def granted_line(clock_, target):
    pid = target if isinstance(target, int) else int(target.rsplit(":", 1)[1].rstrip("]"))
    return daemon(clock_, "runningboardd", f"Acquiring assertion targeting {target} from originator "
                                           "[osservice<com.apple.testmanagerd>:9342] with description "
                                           f'<RBSAssertionDescriptor| "Developer testing" ID:3413-9342-1 '
                                           f"target:{pid} attributes:[\n\t]>")


def ready_line(clock_, pid):
    return daemon(clock_, "runningboardd", f"Setting client for {app_target(pid)} as ready")


def removed_line(clock_, pid):
    return daemon(clock_, "runningboardd", f"Removing process: {app_target(pid)}")


def exited_line(clock_, pid, code="SIGTERM(15)"):
    return daemon(clock_, "runningboardd", "Notifying connection [osservice<com.apple.SpringBoard>:3410] that process "
                                           f"{app_target(pid)} exited with context <RBSProcessExitContext| specific, "
                                           f"status:<RBSProcessExitStatus| domain:signal(2) code:{code}>>")


def shard5_stream(drop=(), add=()):
    """SHARD5_STREAM without the records whose first line holds any text in `drop`, with the lines of `add`
    put in by time (after the records of the same time)."""
    lines = SHARD5_STREAM.splitlines(keepends=True)
    header, records = lines[:2], []
    for line in lines[2:]:
        if taps.STAMPED.match(line):
            records.append(line)
        else:
            records[-1] += line
    records = [record for record in records if not any(text in record.split("\n", 1)[0] for text in drop)]
    records = sorted(records + list(add), key=lambda record: record[:23])
    return "".join(header + records)


def t5(clock_):
    return taps.local_seconds("2026-12-08 " + clock_)


HELD_LINE_1 = (
    f"{H1}: the launch was never registered in time: testmanagerd asked for the app (pid 10800) at 03:29:20.899, and "
    "runningboardd first logged that request at 03:31:22.525, after the test had ended at 03:30:10.266. runningboardd "
    "had the app's process ready at 03:29:24.990, and it ran until runningboardd logged its end at 03:30:10.568 with "
    "SIGTERM, after XCTest gave up at 03:30:09.833.")
NOT_EVERY = ("Not every failed test failed on a tap the simulator cancelled, a key chord it did not deliver, or a launch "
             "that was never registered in time. Nothing is run again.")


class StepLevelTests(unittest.TestCase):
    """After a launch that timed out, XCTest writes every later test's steps further in (BYR-1945)."""

    def test_steps_written_further_in_after_a_failed_launch_are_the_tests_own(self):
        found = steps_by_test(shard5_rows())
        self.assertEqual(found[H1], ["0.93 Set Up", "0.95 Open com.thorbis.field", "72.25 Tear Down"])
        self.assertEqual(found[H2], ["0.12 Set Up", "0.12 Open com.thorbis.field", "30.65 Tear Down"])
        self.assertEqual(found[H3], ["0.13 Set Up", "0.14 Open com.thorbis.field", "17.23 Tear Down"])
        self.assertEqual(found[H4], ["0.05 Set Up", "0.05 Open com.thorbis.field", "14.75 Tear Down"])
        self.assertEqual(found[H5], [
            "0.09 Set Up", "0.09 Open com.thorbis.field", '16.56 Waiting 15.0s for "Job actions" Button to exist',
            '19.13 Tap "Job actions" Button', "21.76 Waiting 10.0s for Button (First Match) to exist",
            "23.13 Tap Button (First Match)",
            '24.39 Waiting 10.0s for "customer-estimate-00000000-0000-4000-8000-000000002238" Button to exist',
            '25.57 Tap "customer-estimate-00000000-0000-4000-8000-000000002238" Button',
            "26.67 Waiting 10.0s for StaticText (First Match) to exist",
            '28.26 Checking existence of `"Next document" Button`', '28.43 Checking existence of `"Review and sign" Button`',
            '28.59 Checking existence of `"Sign for the work" Button`',
            "28.77 Find the Target Application 'com.thorbis.field'",
            "29.24 Added attachment named 'Unverifiable draft estimate amounts'", "29.25 Tear Down"])

    def test_a_later_test_that_lost_a_tap_is_run_again_though_its_steps_are_written_further_in(self):
        # Test 6's real lines, from its start to the wait after its second tap. It passed; the failure of that
        # wait, its Tear Down, its end and the cancelled tap 0.2 s after the tap are made up.
        text = (SHARD5_SESSION + SHARD5_TEST6
                + "/x/CustomerDocumentBookRecoveryUITests.swift:90: error: -[ThorbisUITests."
                  "CustomerDocumentBookRecoveryUITests testIssuedPackageWithMismatchedTotalCannotOfferReview] : "
                  "XCTAssertTrue failed\n"
                + "    t =    27.00s Tear Down\n"
                + "Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests "
                  "testIssuedPackageWithMismatchedTotalCannotOfferReview]' failed (27.100 seconds).\n"
                + shard5_summary(1, 1))
        again, reasons = taps.decide(stamped(text), [t5("03:31:42.701") + 16.00 + 0.2])
        self.assertEqual(again, [H6], reasons)
        self.assertIn("cancelled the tap at t = 16.00s (Tap Button (First Match))", reasons[0])

    def test_lines_under_tear_down_never_set_the_level(self):
        # Guard. A test that follows no failure and was skipped: the lines under its Tear Down are one level in
        # (run 47957091830 on a5ad02bb, iPhone shard 2, job log lines 4390 to 4397).
        text = (SHARD5_SESSION
                + "Test Case '-[ThorbisUITests.DrawerGearMenuUITests testTabletShowSidebarButtonTakesItsLeadingEdge]' "
                  "started.\n"
                + "    t =     0.00s Start Test at 2026-12-08 02:05:41.727\n"
                + "    t =     0.04s Set Up\n"
                + "/Users/runner/work/thorbis-ios/thorbis-ios/ThorbisUITests/DrawerGearMenuUITests.swift:312: "
                  "-[ThorbisUITests.DrawerGearMenuUITests testTabletShowSidebarButtonTakesItsLeadingEdge] : Test "
                  "skipped - iPad layout only: the phone has no Show sidebar button.\n"
                + "    t =     0.05s Tear Down\n"
                + "    t =     0.05s     Setting device orientation to Portrait\n"
                + "    t =     0.06s         Wait for com.thorbis.field to idle\n"
                + "Test Case '-[ThorbisUITests.DrawerGearMenuUITests testTabletShowSidebarButtonTakesItsLeadingEdge]' "
                  "skipped (0.107 seconds).\n")
        self.assertEqual(list(steps_by_test(stamped(text)).values()), [["0.04 Set Up", "0.05 Tear Down"]])

    def test_each_test_starts_at_the_left_whatever_the_level_of_the_test_before(self):
        # Composed: a step at the left between a test's start and its Set Up. Tests 1 to 5 end with test 5's own
        # steps written 33 spaces in; the next test's level is one again until the line after its Set Up.
        text = (SHARD5_SESSION + SHARD5_JOB
                + "Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests "
                  "testIssuedPackageWithMismatchedTotalCannotOfferReview]' started.\n"
                + "    t =     0.00s Start Test at 2026-12-08 03:31:42.701\n"
                + "    t =     0.01s Wait for com.thorbis.field to idle\n"
                + "    t =     0.05s Set Up\n"
                + "    t =     0.05s                                 Open com.thorbis.field\n"
                + "    t =     0.06s                                     Launch com.thorbis.field\n"
                + "    t =     9.14s Tear Down\n"
                + "Test Case '-[ThorbisUITests.CustomerDocumentBookRecoveryUITests "
                  "testIssuedPackageWithMismatchedTotalCannotOfferReview]' passed (9.200 seconds).\n")
        self.assertEqual(steps_by_test(stamped(text))[H6], ["0.01 Wait for com.thorbis.field to idle", "0.05 Set Up",
                                                            "0.05 Open com.thorbis.field", "9.14 Tear Down"])


class HeldLaunchTests(unittest.TestCase):
    """A launch runningboardd never registered in time (BYR-1945), on the real times of run 47971579115 shard 5."""

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.count = 0

    def log(self, text):
        self.count += 1
        path = os.path.join(self.dir.name, f"cancelled-taps-{self.count}.log")
        Path(path).write_text(text, encoding="utf-8")
        return path

    def decide(self, stream=SHARD5_STREAM, rows=None, events=(), **kwargs):
        path = self.log(stream)
        return taps.decide(shard5_rows() if rows is None else rows, sorted(list(events) + taps.read_events(path)),
                           keys=taps.read_keys(path), launches=taps.read_launches(path), **kwargs)

    def run_main(self, stream=SHARD5_STREAM, rows=None):
        """`decide` as the script runs it: (exit code, standard output, standard error)."""
        times = os.path.join(self.dir.name, "test-times.tsv")
        write_rows(times, shard5_rows() if rows is None else rows)
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = taps.main(["x", "decide", times, self.log(stream)])
        return code, out.getvalue(), err.getvalue()

    def assertStands(self, result, index, line):
        again, reasons = result
        self.assertEqual(again, [])
        self.assertEqual(reasons[index], line)

    def test_four_launches_held_together_while_the_apps_were_alive_are_run_again(self):
        code, out, err = self.run_main()
        self.assertEqual((code, out), (0, "".join(name + "\n" for name in HELD)), err)
        lines = err.splitlines()
        self.assertEqual(lines[0], HELD_LINE_1)
        self.assertEqual(len(lines), 4)
        for name, line in zip(HELD, lines):
            self.assertTrue(line.startswith(f"{name}: the launch was never registered in time: "), line)
        self.assertIn("its end at 03:31:13.375 with SIGTERM, after XCTest gave up at 03:31:13.054.", lines[3])

    def test_without_launch_lines_every_launch_failure_stands(self):
        stream = shard5_stream(drop=("testmanagerd[", "runningboardd["))
        self.assertNotIn("runningboardd", stream)
        self.assertIn("backboardd", stream)
        code, out, err = self.run_main(stream)
        self.assertEqual((code, out), (1, ""))
        self.assertEqual(err.splitlines(), [
            f"{name}: the simulator's log holds no launch lines from testmanagerd or runningboardd, so nothing shows "
            "the launch was held. This failure stands." for name in HELD] + [NOT_EVERY])

    def test_a_crash_at_launch_stands(self):
        stream = shard5_stream(drop=(app_target(10800) + " as ready", f"Removing process: {app_target(10800)}",
                                     f"that process {app_target(10800)}"),
                               add=(removed_line("03:29:21.500", 10800), exited_line("03:29:21.500", 10800, "SIGSEGV(11)")))
        self.assertStands(self.decide(stream), 0, f"{H1}: runningboardd did not mark the app (pid 10800) ready before "
                                                  "XCTest stopped waiting at 03:29:30.899. This failure stands.")

    def test_a_crash_after_ready_and_before_the_error_stands(self):
        stream = shard5_stream(drop=(f"Removing process: {app_target(13443)}", f"that process {app_target(13443)}"),
                               add=(removed_line("03:30:36.000", 13443), exited_line("03:30:36.000", 13443, "SIGABRT(6)")))
        self.assertStands(self.decide(stream), 1, f"{H2}: runningboardd logged the end of the app (pid 13443) at "
                                                  "03:30:36.000, before XCTest gave up at 03:30:40.916. This failure stands.")

    def test_an_app_that_did_not_end_only_by_sigterm_stands(self):
        exit_14464 = f"that process {app_target(14464)}"
        for name, stream in (
                ("killed", shard5_stream(drop=(exit_14464,), add=(exited_line("03:30:58.329", 14464, "SIGKILL(9)"),))),
                ("no exit line", shard5_stream(drop=(exit_14464,))),
                ("two exit lines", shard5_stream(add=(exited_line("03:30:58.400", 14464, "SIGKILL(9)"),)))):
            with self.subTest(name):
                self.assertStands(self.decide(stream), 2, (
                    f"{H3}: runningboardd did not log the app (pid 14464) ending only by SIGTERM after XCTest gave "
                    "up, so it may have crashed, exited or been killed by the system. This failure stands."))

    def test_a_request_logged_after_xcode_gave_up_stands(self):
        # After XCTest gave up (03:30:40.916) and before the test ended (03:30:41.019).
        stream = shard5_stream(drop=("Created process assertion for pid 13443",), add=(asked_line("03:30:41.000", 13443),))
        code, out, err = self.run_main(stream)
        self.assertEqual((code, out), (1, ""))
        lines = err.splitlines()
        self.assertEqual(lines[1], (
            f"{H2}: testmanagerd's request for the app (pid 13443) came at 03:30:41.000, after XCTest gave up at "
            "03:30:40.916, so it is not the request the test waited on. This failure stands."))
        self.assertEqual(lines[-1], NOT_EVERY)

    def test_each_missing_line_leaves_the_failure_standing(self):
        for missing, line in (
                ("Created process assertion for pid 14903", f"{H4}: the simulator's log shows 0 requests from "
                 "testmanagerd for the app (pid 14903) while the test ran, not one. This failure stands."),
                (f"Now tracking process: {app_target(14903)}", f"{H4}: the simulator's log does not show "
                 "runningboardd starting to track pid 14903 as com.thorbis.field after the test began and before the "
                 "request. This failure stands."),
                ("Acquiring assertion targeting 14903 ", f"{H4}: runningboardd never logged testmanagerd's request for "
                 "the app (pid 14903), so the log cannot show that it was held and not lost. This failure stands."),
                (f"{app_target(14903)} as ready", f"{H4}: runningboardd did not mark the app (pid 14903) ready before "
                 "XCTest stopped waiting at 03:31:12.937. This failure stands.")):
            with self.subTest(missing=missing):
                self.assertStands(self.decide(shard5_stream(drop=(missing,))), 3, line)

    def test_a_request_logged_before_the_test_ended_stands(self):
        stream = shard5_stream(add=(granted_line("03:30:35.000", 13443),))
        self.assertStands(self.decide(stream), 1, f"{H2}: runningboardd logged testmanagerd's request for the app (pid "
                                                  "13443) at 03:30:35.000, before the test ended at 03:30:41.019. This "
                                                  "failure stands.")

    def test_ready_later_than_the_wait_stands(self):
        stream = shard5_stream(drop=(f"{app_target(10800)} as ready",), add=(ready_line("03:29:31.000", 10800),))
        self.assertStands(self.decide(stream), 0, f"{H1}: runningboardd did not mark the app (pid 10800) ready before "
                                                  "XCTest stopped waiting at 03:29:30.899. This failure stands.")

    def test_a_second_failure_in_the_same_test_stands(self):
        rows = shard5_rows()
        at_ = next(i for i, row in enumerate(rows) if row[1] == "failed" and row[2].startswith(H2 + " "))
        rows.insert(at_, (rows[at_][0], "error", f"{H2} XCTAssertTrue failed - tearDown"))
        rows[-1] = (rows[-1][0], "executed", "5 5 0")
        self.assertStands(self.decide(rows=rows), 1, f"{H2}: it failed 2 times, so the launch is not all that went "
                                                     "wrong. This failure stands.")

    def test_a_launch_timeout_after_a_step_of_the_test_body_stands(self):
        rows = shard5_rows()
        at_ = next(i for i, row in enumerate(rows) if row[1] == "error" and row[2].startswith(H3 + " "))
        rows.insert(at_, (rows[at_][0], "step", '5.00 Tap "Job actions" Button'))
        self.assertStands(self.decide(rows=rows), 2, (
            f"{H3}: its steps before the failure were not just Set Up and opening the app ('Set Up', "
            "'Open com.thorbis.field', 'Tap \"Job actions\" Button'). This failure stands."))

    def test_a_launch_timeout_without_tear_down_stands(self):
        rows = shard5_rows()
        began = next(i for i, row in enumerate(rows) if row[1] == "started" and row[2] == H4)
        rows = [row for i, row in enumerate(rows) if not (i > began and row[1] == "step" and row[2].endswith(" Tear Down")
                                                         and row[2].startswith("14.75 "))]
        self.assertStands(self.decide(rows=rows), 3, f"{H4}: XCTest's record shows no Tear Down step after the "
                                                     "failure, so when it gave up is not known. This failure stands.")

    def test_a_set_up_failure_of_the_tests_own_stands(self):
        # Guard: a first failure that is not the launch timeout keeps today's tap path. Only test 1's own reason,
        # the exit code and the empty output are asserted; the closing line's words change with this rule.
        rows = [(at_, kind, f"{H1} XCTAssertTrue failed" if kind == "error" and value.startswith(H1 + " ") else value)
                for at_, kind, value in shard5_rows()]
        code, out, err = self.run_main(rows=rows)
        self.assertEqual((code, out), (1, ""))
        self.assertEqual(err.splitlines()[0], (
            f"{H1}: it did not fail on the wait right after a tap (its last two steps: 'Set Up', "
            "'Open com.thorbis.field'). This failure stands."))

    def test_more_held_launches_than_the_limit_run_nothing(self):
        again, reasons = self.decide(launch_limit=3)
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "4 tests failed on a launch that was never registered in time, more than the 3 "
                                      "this would run again. Nothing is run again.")

    def test_launches_not_held_together_run_nothing(self):
        stream = shard5_stream(drop=("Acquiring assertion targeting 14903 ",), add=(granted_line("03:31:25.000", 14903),))
        again, reasons = self.decide(stream)
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "The held launch requests reached runningboardd at 03:31:22.525 and 03:31:25.000, "
                                      "more than 1.0 s apart, so they were not held together. Nothing is run again.")

    def test_a_request_that_went_through_during_the_hold_runs_nothing(self):
        again, reasons = self.decide(shard5_stream(add=(granted_line("03:30:00.000", 3410),)))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "runningboardd took a request from testmanagerd for pid 3410 at 03:30:00.000, "
                                      "while the held requests waited, so it was not one hold of every request. "
                                      "Nothing is run again.")

    def test_no_request_through_before_the_hold_runs_nothing(self):
        again, reasons = self.decide(shard5_stream(drop=("Acquiring assertion targeting [app<com.thorbis.field.uitests",)))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "The log shows no request from testmanagerd that went through before the hold, so "
                                      "when it began is not known. Nothing is run again.")

    def test_a_hold_that_began_after_the_app_started_runs_nothing(self):
        runner = app_target(9769, "com.thorbis.field.uitests.xctrunner")
        again, reasons = self.decide(shard5_stream(add=(granted_line("03:29:19.500", runner),)))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "The last request from testmanagerd that went through came at 03:29:19.500, after "
                                      "runningboardd started tracking the first held app at 03:29:19.418, so the app "
                                      "may have held the requests. Nothing is run again.")

    def test_a_copy_of_the_app_running_when_the_hold_began_runs_nothing(self):
        again, reasons = self.decide(shard5_stream(add=(tracked_line("03:28:50.000", 7000),)))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "A copy of the app (pid 7000) was running after 03:28:57.156, the last time a "
                                      "request from testmanagerd went through, so the app may have held the requests. "
                                      "Nothing is run again.")

    def test_the_previous_tests_app_still_running_runs_nothing(self):
        # XCTest ends a test's app only at the next launch, so a hold that begins after the session's first
        # launch finds the previous app alive, and that app's own request is the last one that went through.
        stream = shard5_stream(add=(tracked_line("03:28:50.000", 7000), granted_line("03:28:58.000", app_target(7000)),
                                    removed_line("03:29:19.300", 7000), exited_line("03:29:19.300", 7000)))
        again, reasons = self.decide(stream)
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "A copy of the app (pid 7000) was running after 03:28:58.000, the last time a "
                                      "request from testmanagerd went through, so the app may have held the requests. "
                                      "Nothing is run again.")

    def test_a_request_or_launch_not_held_with_the_others_runs_nothing(self):
        # A request from testmanagerd, or a launch of the app, while the held requests waited, with no line of
        # runningboardd taking it: its line may have been lost, so one hold of every request is not shown.
        again, reasons = self.decide(shard5_stream(add=(asked_line("03:30:00.000", 7100),)))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "testmanagerd asked for pid 7100 at 03:30:00.000, while the held requests "
                                      "waited, and that request was not held with them, so it was not one hold of "
                                      "every request. Nothing is run again.")
        again, reasons = self.decide(shard5_stream(add=(tracked_line("03:30:00.000", 7100),)))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "runningboardd started tracking pid 7100 at 03:30:00.000, while the held "
                                      "requests waited, and that launch was not held with them, so it was not one "
                                      "hold of every request. Nothing is run again.")

    def test_a_lone_line_of_another_app_process_while_the_held_requests_waited_runs_nothing(self):
        # A ready or exit line of a process that is not one of the held ones (another pid, or a held pid before its
        # own tracked line), or a second request or launch with a held pid, while the held requests waited: that
        # process's other lines may have been lost.
        other = ("while the held requests waited, and that process was not one of theirs, so it was not one hold of "
                 "every request.")
        for added, words in (
                (ready_line("03:30:00.000", 7100), f"runningboardd logged pid 7100 at 03:30:00.000, {other}"),
                (exited_line("03:30:00.000", 7100), f"runningboardd logged pid 7100 at 03:30:00.000, {other}"),
                (ready_line("03:30:00.000", 14464), f"runningboardd logged pid 14464 at 03:30:00.000, {other}"),
                (exited_line("03:30:00.000", 13443, "SIGSEGV(11)"),
                 f"runningboardd logged pid 13443 at 03:30:00.000, {other}"),
                (asked_line("03:30:45.000", 10800), "testmanagerd asked for pid 10800 at 03:30:45.000, while the held "
                 "requests waited, and that request was not held with them, so it was not one hold of every request."),
                (tracked_line("03:30:00.000", 14464), "runningboardd started tracking pid 14464 at 03:30:00.000, while "
                 "the held requests waited, and that launch was not held with them, so it was not one hold of every "
                 "request.")):
            with self.subTest(added=added[:60]):
                again, reasons = self.decide(shard5_stream(add=(added,)))
                self.assertEqual(again, [])
                self.assertEqual(reasons[-1], f"{words} Nothing is run again.")

    def test_a_line_of_a_held_pid_after_its_own_end_runs_nothing(self):
        # A held app ends with one Removing line and one exit line. A ready line of its pid after that end, or a
        # second Removing or exit line, while the held requests waited, is a later process with that pid, whose
        # other lines may have been lost.
        other = ("while the held requests waited, and that process was not one of theirs, so it was not one hold of "
                 "every request.")
        for added, words in (
                (ready_line("03:30:21.000", 10800), f"runningboardd logged pid 10800 at 03:30:21.000, {other}"),
                (exited_line("03:30:30.000", 10800), f"runningboardd logged pid 10800 at 03:30:30.000, {other}"),
                (removed_line("03:31:00.000", 13443), f"runningboardd logged pid 13443 at 03:31:00.000, {other}")):
            with self.subTest(added=added[:60]):
                again, reasons = self.decide(shard5_stream(add=(added,)))
                self.assertEqual(again, [])
                self.assertEqual(reasons[-1], f"{words} Nothing is run again.")

    def test_a_lone_line_counts_from_the_first_held_tracked_line_and_a_removing_line_counts(self):
        # The first held app was tracked at 03:29:19.418 and its request made at 03:29:20.899. A line between
        # them, a lone Removing line, or another pid's request at the very time of a held request, is not theirs.
        other = ("while the held requests waited, and that process was not one of theirs, so it was not one hold of "
                 "every request.")
        not_held = ("while the held requests waited, and that request was not held with them, so it was not one hold of "
                    "every request.")
        for added, words in (
                (ready_line("03:29:20.000", 7100), f"runningboardd logged pid 7100 at 03:29:20.000, {other}"),
                (removed_line("03:30:00.000", 7100), f"runningboardd logged pid 7100 at 03:30:00.000, {other}"),
                (tracked_line("03:29:20.000", 7100), "runningboardd started tracking pid 7100 at 03:29:20.000, while "
                 "the held requests waited, and that launch was not held with them, so it was not one hold of every "
                 "request."),
                (asked_line("03:29:20.899", 7100), f"testmanagerd asked for pid 7100 at 03:29:20.899, {not_held}"),
                (asked_line("03:30:30.767", 7100), f"testmanagerd asked for pid 7100 at 03:30:30.767, {not_held}")):
            with self.subTest(added=added[:60]):
                again, reasons = self.decide(shard5_stream(add=(added,)))
                self.assertEqual(again, [])
                self.assertEqual(reasons[-1], f"{words} Nothing is run again.")

    def test_a_held_apps_own_ready_line_from_its_tracked_line_on_counts_as_its_own(self):
        # Guard: a held app's ready line at its own tracked time, or before its request, is that app's own.
        for name, stream in (
                ("at the tracked time", shard5_stream(drop=(f"{app_target(14464)} as ready",),
                                                      add=(ready_line("03:30:46.621", 14464),))),
                ("before the request", shard5_stream(drop=(f"{app_target(10800)} as ready",),
                                                     add=(ready_line("03:29:20.000", 10800),)))):
            with self.subTest(name):
                again, reasons = self.decide(stream)
                self.assertEqual(again, HELD, reasons)

    def test_a_line_of_another_process_at_the_first_held_grant_runs_nothing(self):
        # runningboardd first logged a held request (10800's) at 03:31:22.525. A line of another process at that
        # very instant cannot be put before or after it, so it is not proof of one hold: it counts as while the
        # held requests waited. So do a held pid's lines after its own end at that instant.
        other = ("while the held requests waited, and that process was not one of theirs, so it was not one hold of "
                 "every request.")
        not_held = ("while the held requests waited, and that request was not held with them, so it was not one hold of "
                    "every request.")
        for added, words in (
                (ready_line("03:31:22.525", 7100), f"runningboardd logged pid 7100 at 03:31:22.525, {other}"),
                (removed_line("03:31:22.525", 7100), f"runningboardd logged pid 7100 at 03:31:22.525, {other}"),
                (exited_line("03:31:22.525", 7100), f"runningboardd logged pid 7100 at 03:31:22.525, {other}"),
                (tracked_line("03:31:22.525", 7100), "runningboardd started tracking pid 7100 at 03:31:22.525, while "
                 "the held requests waited, and that launch was not held with them, so it was not one hold of every "
                 "request."),
                (asked_line("03:31:22.525", 7100), f"testmanagerd asked for pid 7100 at 03:31:22.525, {not_held}"),
                (granted_line("03:31:22.525", 7100), "runningboardd took a request from testmanagerd for pid 7100 at "
                 "03:31:22.525, while the held requests waited, so it was not one hold of every request."),
                (ready_line("03:31:22.525", 10800), f"runningboardd logged pid 10800 at 03:31:22.525, {other}"),
                (exited_line("03:31:22.525", 13443), f"runningboardd logged pid 13443 at 03:31:22.525, {other}")):
            with self.subTest(added=added[:60]):
                again, reasons = self.decide(shard5_stream(add=(added,)))
                self.assertEqual(again, [])
                self.assertEqual(reasons[-1], f"{words} Nothing is run again.")

    def test_the_held_requests_wait_until_the_first_held_grant_and_no_longer(self):
        # Guard: the held app's own grant at 03:31:22.525 is no refusal (the real stream runs its four), and the
        # wait ends there: a line of another process after it, even among the other held grants (up to .540), is
        # after the hold.
        for name, stream in (
                ("the real stream", SHARD5_STREAM),
                ("a ready line 1 ms after the first held grant", shard5_stream(add=(ready_line("03:31:22.526", 7100),))),
                ("a ready line among the held grants", shard5_stream(add=(ready_line("03:31:22.539", 7100),)))):
            with self.subTest(name):
                again, reasons = self.decide(stream)
                self.assertEqual(again, HELD, reasons)

    def test_a_lone_request_counts_from_the_first_held_tracked_line(self):
        # The first held app was tracked at 03:29:19.418 and its request made at 03:29:20.899. A request of another
        # pid from that tracked line on, before the first held request, is not theirs either.
        not_held = ("while the held requests waited, and that request was not held with them, so it was not one hold of "
                    "every request.")
        for clock_ in ("03:29:19.418", "03:29:20.000", "03:29:20.898"):
            with self.subTest(clock_=clock_):
                again, reasons = self.decide(shard5_stream(add=(asked_line(clock_, 7100),)))
                self.assertEqual(again, [])
                self.assertEqual(reasons[-1], f"testmanagerd asked for pid 7100 at {clock_}, {not_held} Nothing is run "
                                              "again.")

    def test_an_end_line_of_a_held_pid_for_another_bundle_after_its_own_end_runs_nothing(self):
        # A held pid's lines are read whatever bundle they name: a Removing line, or a SIGTERM exit, of that pid for
        # another bundle after the held app's own end is a later process with that pid.
        other = ("while the held requests waited, and that process was not one of theirs, so it was not one hold of "
                 "every request.")
        widgets = "com.thorbis.field.widgets"
        for added, words in (
                (daemon("03:30:30.000", "runningboardd", f"Removing process: {app_target(10800, widgets)}"),
                 f"runningboardd logged pid 10800 at 03:30:30.000, {other}"),
                (daemon("03:31:00.000", "runningboardd", "Notifying connection [osservice<com.apple.SpringBoard>:3410] "
                        f"that process {app_target(13443, widgets)} exited with context <RBSProcessExitContext| "
                        "specific, status:<RBSProcessExitStatus| domain:signal(2) code:SIGTERM(15)>>"),
                 f"runningboardd logged pid 13443 at 03:31:00.000, {other}")):
            with self.subTest(added=added[:60]):
                again, reasons = self.decide(shard5_stream(add=(added,)))
                self.assertEqual(again, [])
                self.assertEqual(reasons[-1], f"{words} Nothing is run again.")

    def test_the_earliest_line_of_another_process_is_the_one_named(self):
        # A ready line of pid 7100 at 03:31:00 and a ready line of held pid 10800 after its own end, at 03:30:21: the
        # reason names the earlier of the two, whichever check found it.
        again, reasons = self.decide(shard5_stream(add=(ready_line("03:31:00.000", 7100), ready_line("03:30:21.000", 10800))))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "runningboardd logged pid 10800 at 03:30:21.000, while the held requests waited, and "
                                      "that process was not one of theirs, so it was not one hold of every request. "
                                      "Nothing is run again.")

    def test_a_tracked_line_counts_from_exactly_one_second_before_the_test_began(self):
        # Test 4 began at 03:30:58.304. Its app's tracked line exactly 1.0 s before counts; 1 ms earlier does not.
        stream = shard5_stream(drop=(f"Now tracking process: {app_target(14903)}",),
                               add=(tracked_line("03:30:57.304", 14903),))
        again, reasons = self.decide(stream)
        self.assertEqual(again, HELD, reasons)
        stream = shard5_stream(drop=(f"Now tracking process: {app_target(14903)}",),
                               add=(tracked_line("03:30:57.303", 14903),))
        self.assertStands(self.decide(stream), 3, (
            f"{H4}: the simulator's log does not show runningboardd starting to track pid 14903 as "
            "com.thorbis.field after the test began and before the request. This failure stands."))

    def test_a_failure_text_with_more_after_the_timeout_is_not_a_held_launch(self):
        rows = [(at_, kind, value + " The app crashed." if kind == "error" and value.startswith(H2 + " ") else value)
                for at_, kind, value in shard5_rows()]
        again, reasons = self.decide(rows=rows)
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], NOT_EVERY)
        self.assertNotIn("the launch was never registered in time", reasons[1])

    def test_two_requests_for_the_pid_while_the_test_ran_stand(self):
        again, reasons = self.decide(shard5_stream(add=(asked_line("03:29:50.000", 10800),)))
        self.assertEqual(again, [])
        self.assertEqual(reasons[0], f"{H1}: the simulator's log shows 2 requests from testmanagerd for the app "
                                     "(pid 10800) while the test ran, not one. This failure stands.")

    def test_a_tracked_line_counts_from_a_second_before_the_test_began(self):
        # Test 4 began at 03:30:58.304; its app's tracked line is moved earlier.
        for clock_ in ("03:30:57.204", "03:29:00.000"):
            with self.subTest(clock_=clock_):
                stream = shard5_stream(drop=(f"Now tracking process: {app_target(14903)}",),
                                       add=(tracked_line(clock_, 14903),))
                self.assertStands(self.decide(stream), 3, (
                    f"{H4}: the simulator's log does not show runningboardd starting to track pid 14903 as "
                    "com.thorbis.field after the test began and before the request. This failure stands."))
        stream = shard5_stream(drop=(f"Now tracking process: {app_target(14903)}",),
                               add=(tracked_line("03:30:57.404", 14903),))
        again, reasons = self.decide(stream)
        self.assertEqual(again, HELD, reasons)

    def test_a_ready_line_for_another_bundle_does_not_count(self):
        runner_like = "com.thorbis.field.uitests.xctrunner"
        stream = shard5_stream(drop=(f"{app_target(14903)} as ready",),
                               add=(daemon("03:31:04.301", "runningboardd",
                                           f"Setting client for {app_target(14903, runner_like)} as ready"),))
        self.assertStands(self.decide(stream), 3, f"{H4}: runningboardd did not mark the app (pid 14903) ready before "
                                                  "XCTest stopped waiting at 03:31:12.937. This failure stands.")

    def test_the_steps_before_the_launch_failure_must_be_exactly_set_up_then_opening_the_app(self):
        rows = shard5_rows()
        opened = next(i for i, row in enumerate(rows) if row[1] == "step" and row[2] == "0.14 Open com.thorbis.field")
        tapped = rows[:opened] + [(rows[opened][0], "step", '0.14 Tap "Job actions" Button')] + rows[opened:]
        alone = [row for row in rows if not (row[1] == "step" and row[2] == "0.13 Set Up")]
        self.assertEqual(len(alone), len(rows) - 1)
        instead = [(at_, kind, '0.13 Tap "Job actions" Button' if kind == "step" and value == "0.13 Set Up" else value)
                   for at_, kind, value in rows]
        for name, changed, listed in (
                ("a tap between", tapped, "'Set Up', 'Tap \"Job actions\" Button', 'Open com.thorbis.field'"),
                ("no Set Up", alone, "'Open com.thorbis.field'"),
                ("a tap instead of Set Up", instead, "'Tap \"Job actions\" Button', 'Open com.thorbis.field'")):
            with self.subTest(name):
                self.assertStands(self.decide(rows=changed), 2, (
                    f"{H3}: its steps before the failure were not just Set Up and opening the app ({listed}). This "
                    "failure stands."))

    def test_a_request_logged_after_xcode_gave_up_and_before_the_test_ended_stands(self):
        stream = shard5_stream(drop=("Acquiring assertion targeting 13443 ",), add=(granted_line("03:30:40.950", 13443),))
        self.assertStands(self.decide(stream), 1, f"{H2}: runningboardd logged testmanagerd's request for the app (pid "
                                                  "13443) at 03:30:40.950, before the test ended at 03:30:41.019. This "
                                                  "failure stands.")

    def test_a_tracked_line_for_another_bundle_does_not_count(self):
        runner_like = "com.thorbis.field.uitests.xctrunner"
        stream = shard5_stream(drop=(f"Now tracking process: {app_target(14903)}",),
                               add=(daemon("03:31:01.411", "runningboardd",
                                           f"Now tracking process: {app_target(14903, runner_like)}"),))
        self.assertStands(self.decide(stream), 3, f"{H4}: the simulator's log does not show runningboardd starting to "
                                                  "track pid 14903 as com.thorbis.field after the test began and before "
                                                  "the request. This failure stands.")

    def earlier_13443(self, gone):
        """An earlier process of the app that had pid 13443 too, ended at `gone`."""
        return (tracked_line("03:28:45.000", 13443), asked_line("03:28:45.500", 13443),
                granted_line("03:28:45.600", 13443), ready_line("03:28:46.000", 13443),
                removed_line(gone, 13443), exited_line(gone, 13443))

    def test_a_held_pid_seen_earlier_in_the_shard_does_not_move_the_hold(self):
        again, reasons = self.decide(shard5_stream(add=self.earlier_13443("03:28:50.000")))
        self.assertEqual(again, HELD, reasons)

    def test_an_earlier_copy_with_a_held_pid_alive_after_t0_runs_nothing(self):
        again, reasons = self.decide(shard5_stream(add=self.earlier_13443("03:29:00.000")))
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], "A copy of the app (pid 13443) was running after 03:28:57.156, the last time a "
                                      "request from testmanagerd went through, so the app may have held the requests. "
                                      "Nothing is run again.")

    def test_a_later_process_with_the_held_pid_does_not_supply_the_grant(self):
        stream = shard5_stream(drop=("Acquiring assertion targeting 13443 ",),
                               add=(tracked_line("03:31:30.000", 13443), granted_line("03:31:30.400", app_target(13443))))
        code, out, err = self.run_main(stream)
        self.assertEqual((code, out), (1, ""))
        lines = err.splitlines()
        self.assertEqual(lines[1], f"{H2}: runningboardd never logged testmanagerd's request for the app (pid 13443), so "
                                   "the log cannot show that it was held and not lost. This failure stands.")
        self.assertEqual(lines[-1], NOT_EVERY)

    def with_a_tap_test(self):
        """The four held tests and test 5, then a test that failed on the wait after a tap (as in DecideTests)."""
        rows = shard5_rows()[:-1] + case(B, "failed", 1)
        return rows + [(9999.0, "executed", "6 5 0")]

    def test_a_held_launch_and_a_cancelled_tap_in_one_shard_both_run_again(self):
        again, reasons = self.decide(rows=self.with_a_tap_test(), events=[at(1, TAP)])
        self.assertEqual(again, HELD + [B], reasons)
        self.assertIn("cancelled the tap", reasons[4])

    def test_a_held_launch_with_one_unexplained_failure_runs_nothing(self):
        again, reasons = self.decide(rows=self.with_a_tap_test())
        self.assertEqual(again, [])
        self.assertEqual(reasons[-1], NOT_EVERY)

    def test_read_launches_reads_every_line_shape(self):
        runner = app_target(9769, "com.thorbis.field.uitests.xctrunner")
        path = self.log(
            "Timestamp               Ty Process[PID:TID]\n"
            "2026-12-08 03:28:57.156 Df runningboardd[3413:8940] Acquiring assertion targeting " + runner + " from "
            "originator [osservice<com.apple.testmanagerd>:9342] with description <RBSAssertionDescriptor| \"Developer "
            "testing\" ID:3413-9342-919 target:9769 attributes:[\n\t]>\n"
            "2026-12-08 03:29:19.418 Df runningboardd[3413:6ade] Now tracking process: " + app_target(10800) + "\n"
            "2026-12-08 03:29:20.899 Df testmanagerd[9342:93bd] [com.example.unknown:subsystem] Created process "
            "assertion for pid 10800: <BKSProcessAssertion: 0x600002102120>, waiting for response from assertiond.\n"
            "2026-12-08 03:29:24.990 Df runningboardd[3413:6a5d] [com.example.unknown:process] Setting client for "
            + app_target(10800) + " as ready\n"
            "2026-12-08 03:30:10.563 Df runningboardd[3413:6ade] Removing process: " + app_target(10800) + "\n"
            "2026-12-08 03:30:10.568 Df runningboardd[3413:376f] [com.example.unknown:process] Notifying connection "
            "[osservice<com.apple.SpringBoard>:3410] that process " + app_target(10800) + " exited with context "
            "<RBSProcessExitContext| specific, status:<RBSProcessExitStatus|\n"
            "\tdomain:signal(2) code:SIGTERM(15)>>\n"
            "2026-12-08 03:30:42.574 Df runningboardd[3413:376f] Notifying connection [osservice<com.apple.SpringBoard>"
            ":3410] that process " + app_target(13443) + " exited with context <RBSProcessExitContext| specific, "
            "status:<RBSProcessExitStatus| domain:signal(2) code:SIGKILL(9)>>\n"
            "2026-12-08 03:31:22.502 E  testmanagerd[9342:90cb] Error acquiring assertion: <Error Domain="
            "RBSAssertionErrorDomain Code=2 \"Specified target process 10800 does not exist\">\n"
            "2026-12-08 03:31:22.525 Df runningboardd[3413:6ade] [com.example.unknown:assertion] Acquiring assertion "
            "targeting 10800 from originator [osservice<com.apple.testmanagerd>:9342] with description "
            "<RBSAssertionDescriptor| \"Developer testing\" ID:3413-9342-1167 target:10800 attributes:[\n\t]>\n"
            "2026-12-08 03:31:23.000 Df runningboardd[3413:6ade] Acquiring assertion targeting 10900 from originator "
            "[osservice<com.apple.SpringBoard>:3410] with description <RBSAssertionDescriptor| \"x\">\n"
            "2026-12-08 03:31:23.100 Df backboardd[3432:96f6] [com.apple.BackBoard:EventDelivery] Now tracking process: "
            + app_target(10901) + "\n"
            "2026-12-08 03:31:23.200 Df Thorbis[15588:1] Created process assertion for pid 10902: x, waiting for "
            "response from assertiond.\n"
            "2026-12-08 03:31:23.300 Df runningboardd[3413:6ade] Now tracking process: "
            "[xpcservice<com.thorbis.field.widgets([osservice<com.apple.chronod>:3501])>{vt hash: 0}:15600]\n"
            "2026-12-08 03:31:24.687 Df testmanagerd[9342:90cb] Created process assertion for pid 15588: "
            "<BKSProcessAssertion: 0x600002100640>, waiting for response from assertiond.\n"
            "2026-12-08 03:31:24.723 Df runningboardd[3413:6a5d] [com.example.unknown:assertion] Acquiring assertion "
            "targeting " + app_target(15588) + " from originator [osservice<com.apple.testmanagerd>:9342] with "
            "description <RBSAssertionDescriptor| \"Developer testing\" ID:3413-9342-1174 target:15588 attributes:[\n"
            "\t]>\n")
        app = "com.thorbis.field"
        self.assertEqual(taps.read_launches(path), {
            "asked": [(t5("03:29:20.899"), 10800), (t5("03:31:24.687"), 15588)],
            "granted": [(t5("03:28:57.156"), 9769, "com.thorbis.field.uitests.xctrunner"),
                        (t5("03:31:22.525"), 10800, None), (t5("03:31:24.723"), 15588, app)],
            "tracked": [(t5("03:29:19.418"), 10800, app)],
            "ready": [(t5("03:29:24.990"), 10800, app)],
            "ended": [(t5("03:30:10.563"), 10800, app, "removed", None),
                      (t5("03:30:10.568"), 10800, app, "exited", True),
                      (t5("03:30:42.574"), 13443, app, "exited", False)],
        })

    def test_launch_lines_do_not_change_the_tap_and_chord_reading(self):
        # Guard: the tap and chord readers, and every decision they lead to, are the same with daemon records
        # put before every dated line. One continuation line names backboardd and both kinds of key line.
        def interleaved(log):
            out = []
            for line in log.splitlines(keepends=True):
                if taps.STAMPED.match(line):
                    stamp_ = line[:23]
                    out.append(f"{stamp_} Df testmanagerd[9342:93bd] Created process assertion for pid 4242: "
                               "<BKSProcessAssertion: 0x1>, waiting for response from assertiond.\n"
                               f"{stamp_} Df runningboardd[3413:6ade] [com.example.unknown:assertion] Acquiring "
                               "assertion targeting 4242 from originator [osservice<com.apple.testmanagerd>:9342] with "
                               "description <RBSAssertionDescriptor| \"Developer testing\" target:4242 attributes:[\n"
                               "\tbackboardd[1:2] *** unknown digitizer KCMD: match in pid:1 keyboardFocus\n"
                               "\t]>\n"
                               f"{stamp_} Df runningboardd[3413:6ade] Now tracking process: "
                               "[app<com.thorbis.field((null))>:4242]\n")
                out.append(line)
            return "".join(out)

        tap_and_chord = (time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(int(at(0, TAP))))
                         + f".{round(at(0, TAP) % 1 * 1000):03d}"
                         + " E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <x>\n"
                         + "".join(compact(when, text) for when, text in chord_keys(index=1)))
        two_taps = "".join(time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(int(event)))
                           + f".{round(event % 1 * 1000):03d}"
                           " E  backboardd[5334:3fcd5] [com.apple.BackBoard:TouchEvents] *** unknown digitizer <x>\n"
                           for event in (at(0, TAP), at(1, TAP)))
        header = "Timestamp               Ty Process[PID:TID]\n"
        fixtures = (
            ("SpringBoard took ⌘F", header + REAL_SPRINGBOARD_TABLE + REAL_F_LOG, real_rows(REAL_F_TIMES)),
            ("SpringBoard took ⌃⌘S", header + REAL_SPRINGBOARD_TABLE + REAL_S_LOG, real_rows(REAL_S_TIMES)),
            ("a tap and a bare key", header + tap_and_chord, session(case(A, "failed", 0), chord_case(index=1))),
            ("two taps", header + two_taps, session(case(A, "failed", 0), case(B, "failed", 1))),
        )
        for name, log, rows in fixtures:
            with self.subTest(name):
                times = os.path.join(self.dir.name, "times.tsv")
                write_rows(times, rows)
                seen = []
                for text in (log, interleaved(log)):
                    path = self.log(text)
                    out, err = io.StringIO(), io.StringIO()
                    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                        code = taps.main(["x", "decide", times, path])
                    seen.append((taps.read_events(path), taps.read_keys(path), code, out.getvalue(), err.getvalue()))
                self.assertIn("unknown digitizer KCMD: match in pid:1", interleaved(log))
                self.assertEqual(seen[0], seen[1])
                self.assertTrue(seen[0][1] or seen[0][0])

    def census(self, path):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = taps.main(["x", "census", path])
        self.assertEqual(code, 0)
        return out.getvalue()

    def test_the_census_line(self):
        head = "SETTING launch-hold: read"
        missing = os.path.join(self.dir.name, "no-such.log")
        cases = (
            ("the composed lines", self.log(SHARD5_STREAM),
             f"{head} yes (app launches 5, both lines 5, longest 121.6 s for pid 10800, over 10 s 4, never logged 0; of "
             "the app's pids 5: tracked 5, ready 5, ended by SIGTERM 4)"),
            ("the saved stream", self.log(shard5_stream(drop=("testmanagerd[", "runningboardd["))),
             f"{head} no (the log stream holds no request from testmanagerd)"),
            ("an empty file", self.log(""), f"{head} no (the log stream wrote nothing)"),
            ("a missing file", missing, f"{head} no (the log stream wrote nothing)"),
            ("asks only", self.log(shard5_stream(drop=("runningboardd[",))),
             f"{head} no (testmanagerd asked 7 times and runningboardd logged none of them)"),
            ("asks and bare grants", self.log(shard5_stream(drop=("Now tracking", "Setting client", "Removing process",
                                                                  "exited with context", "targeting [app<"))),
             f"{head} no (runningboardd named no launch of the app, so no request from testmanagerd can be tied to one)"),
            ("no grant of the app's requests", self.log(
                "Timestamp               Ty Process[PID:TID]\n" + tracked_line("03:29:19.418", 10800)
                + asked_line("03:29:20.899", 10800) + granted_line("03:29:21.000", 9769)),
             f"{head} no (testmanagerd asked 1 times and runningboardd logged none of them)"),
            ("no tracked, ready or end line", self.log(shard5_stream(drop=("Now tracking", "Setting client",
                                                                           "Removing process", "exited with context"))),
             f"{head} no (runningboardd named launches of the app but logged no tracked line for them, so a held "
             "launch could not qualify)"),
            ("no ready line", self.log(shard5_stream(drop=("Setting client",))),
             f"{head} no (runningboardd named launches of the app but logged no ready line for them, so a held launch "
             "could not qualify)"),
            ("no exit line", self.log(shard5_stream(drop=("exited with context",))),
             f"{head} no (runningboardd named launches of the app but logged no exit line for them, so a held launch "
             "could not qualify)"),
        )
        for name, path, line in cases:
            with self.subTest(name):
                self.assertEqual(self.census(path), line + "\n")
        with mock.patch.object(taps, "read_launches", side_effect=RuntimeError("cannot read")):
            self.assertEqual(self.census(self.log(SHARD5_STREAM)), f"{head} no (the census could not run: RuntimeError)\n")

    def test_the_census_pairs_a_request_only_with_a_line_from_a_second_before_it_on(self):
        # testmanagerd asked for pid 10800 at 03:29:20.899. A line of runningboardd for it more than a second before
        # is not that request's; one less than a second before is.
        head = "SETTING launch-hold: read"
        for clock_, line in (
                ("03:29:19.800", f"{head} yes (app launches 5, both lines 5, longest 121.6 s for pid 10800, over 10 s 4, "
                                 "never logged 0; of the app's pids 5: tracked 5, ready 5, ended by SIGTERM 4)"),
                ("03:29:20.000", f"{head} yes (app launches 5, both lines 5, longest 51.8 s for pid 13443, over 10 s 3, "
                                 "never logged 0; of the app's pids 5: tracked 5, ready 5, ended by SIGTERM 4)")):
            with self.subTest(clock_=clock_):
                path = self.log(shard5_stream(add=(granted_line(clock_, 10800),)))
                self.assertEqual(self.census(path), line + "\n")

    def test_the_census_pairs_a_line_from_exactly_a_second_before_the_request(self):
        # testmanagerd asked for pid 10800 at 03:29:20.899. A line of runningboardd for it exactly 1.0 s before is
        # that request's; 1 ms earlier is not.
        head = "SETTING launch-hold: read"
        for clock_, line in (
                ("03:29:19.899", f"{head} yes (app launches 5, both lines 5, longest 51.8 s for pid 13443, over 10 s 3, "
                                 "never logged 0; of the app's pids 5: tracked 5, ready 5, ended by SIGTERM 4)"),
                ("03:29:19.898", f"{head} yes (app launches 5, both lines 5, longest 121.6 s for pid 10800, over 10 s 4, "
                                 "never logged 0; of the app's pids 5: tracked 5, ready 5, ended by SIGTERM 4)")):
            with self.subTest(clock_=clock_):
                path = self.log(shard5_stream(add=(granted_line(clock_, 10800),)))
                self.assertEqual(self.census(path), line + "\n")


LAUNCH_TIMEOUT_TEXT = ("Failed to get background assertion for target app with pid 4511: Timed out while acquiring "
                       "background assertion.")


class LaunchTimeoutIsNeverATapOrAChordTests(unittest.TestCase):
    """The assertion timeout is a launch's failure: only the held-launch rule, with its own proof, may run it again."""

    def test_a_launch_timeout_on_the_wait_after_a_cancelled_tap_stands(self):
        # The launch inside a deeper step, so the last two counted steps are a tap and a wait, and the simulator
        # cancelled that tap.
        rows = session(case(B, "failed", 1, error=LAUNCH_TIMEOUT_TEXT))
        test = taps.read_run(rows)[0]
        at_, reason = taps.lost_tap(test, [at(1, TAP)])
        self.assertIsNone(at_)
        self.assertEqual(reason, f"{B}: its first failure is not a wait ({LAUNCH_TIMEOUT_TEXT}). This failure stands.")
        empty = {kind: [] for kind in ("asked", "granted", "tracked", "ready", "ended")}
        for launches in (None, empty):
            with self.subTest(launches=launches):
                again, reasons = taps.decide(rows, [at(1, TAP)], launches=launches)
                self.assertEqual(again, [])
                self.assertNotIn("cancelled the tap", reasons[0])
                self.assertTrue(reasons[0].endswith("This failure stands."), reasons[0])
                self.assertEqual(reasons[-1], NOT_EVERY)

    def test_a_launch_timeout_on_the_wait_after_a_lost_chord_stands(self):
        rows = session(chord_case(error=LAUNCH_TIMEOUT_TEXT))
        again, reasons = taps.decide(rows, [], keys=chord_keys())
        self.assertEqual(again, [])
        self.assertEqual(reasons[0], f"{K}: its first failure is not a wait ({LAUNCH_TIMEOUT_TEXT}). This failure "
                                     "stands.")
        self.assertEqual(reasons[-1], NOT_EVERY)

    def test_any_failure_naming_a_background_assertion_is_never_a_lost_tap(self):
        # Not only the launch timeout's exact words: a shorter text that names a background assertion stands too.
        text = "Timed out while acquiring background assertion."
        rows = session(case(B, "failed", 1, error=text))
        again, reasons = taps.decide(rows, [at(1, TAP)])
        self.assertEqual(again, [])
        self.assertEqual(reasons[0], f"{B}: its first failure is not a wait ({text}). This failure stands.")
        self.assertEqual(reasons[-1], NOT_EVERY)

    def test_any_words_naming_a_background_assertion_are_never_a_lost_tap_or_chord(self):
        # Words that name a background assertion but say nothing of a timeout, a target app or a pid stand too, on
        # the wait after a cancelled tap and on the wait after a lost chord.
        text = "Could not acquire background assertion."
        for name, rows, again_reasons in (
                ("tap", session(case(B, "failed", 1, error=text)), lambda rows: taps.decide(rows, [at(1, TAP)])),
                ("chord", session(chord_case(error=text)), lambda rows: taps.decide(rows, [], keys=chord_keys()))):
            with self.subTest(name):
                again, reasons = again_reasons(rows)
                self.assertEqual(again, [])
                test = B if name == "tap" else K
                self.assertEqual(reasons[0], f"{test}: its first failure is not a wait ({text}). This failure stands.")
                self.assertEqual(reasons[-1], NOT_EVERY)


# Run 48097482496 (head 90e80ce9), job "UI tests (2 of 4)": the simulator cancelled the tap on the second
# estimate's select button (backboardd logged "unknown digitizer" at 16:44:15.027, 41.874 s into the test that
# started at 16:43:33.153, its only such line in the job), and the test failed in selectEstimate's XCTWaiter
# predicate wait, which wrote only "Checking `Expect predicate ...`" steps. The helper now waits for the button to
# exist once its value begins "Selected,": an existence wait, so XCTest writes a "Waiting 10.0s for ... to exist"
# step. Its text for this query (an identifier and then a value predicate among any descendants) is the one the
# same job wrote for the owner check's receipt ('Waiting 10.0s for "handoff-canonical-receipt" Any to exist').
# Its time is a stand-in: the old wait's first check came at 43.28 s, and a wait's first check comes about a
# second after the wait begins, so the wait is put at 42.28 s.
SELECT = "ThorbisUITests/JobEstimateHandoffUITests/testLeavingDuringARunSendsNothingAfterwards"
SELECT_TAP = 'Tap "handoff-select-00000000-0000-4000-8000-000000008102" Button'
SELECT_CHECK = ('Checking `Expect predicate `BLOCKPREDICATE(0x600000d49e30)` for object '
                '"handoff-select-00000000-0000-4000-8000-000000008102" Button`')
SELECT_ERROR = ('XCTAssertEqual failed: ("XCTWaiterResult(rawValue: 2)") is not equal to ("XCTWaiterResult(rawValue: 1)") '
                '- Each real selection must stick before the next tap')
# What the helper's assert writes now that the wait is an existence wait (a stand-in too: not yet seen in a run).
SELECT_ERROR_NOW = "XCTAssertTrue failed - Each real selection must stick before the next tap"


class SelectEstimateWaitTests(unittest.TestCase):
    def select_case(self, after_tap, error=SELECT_ERROR):
        began = "2026-12-08 16:43:33.153"
        steps = [(41.60, "Find the Window (First Match)"), (41.61, SELECT_TAP)] + after_tap
        test = {"name": SELECT, "began": [began], "took": 60.656, "steps_before_error": steps,
                "first_error": error}
        return test, taps.local_seconds(began) + 41.874

    def test_the_existence_wait_after_the_lost_select_tap_is_run_again(self):
        test, lost = self.select_case([(42.28, 'Waiting 10.0s for "handoff-select-00000000-0000-4000-8000-000000008102" '
                                               'Any to exist')], error=SELECT_ERROR_NOW)
        found, reason = taps.lost_tap(test, [lost])
        self.assertEqual(found, lost)
        self.assertIn(f"cancelled the tap at t = 41.61s ({SELECT_TAP})", reason)
        self.assertIn("failed on the wait that came next", reason)

    def test_the_predicate_wait_after_the_lost_select_tap_stands_as_it_did_in_that_run(self):
        # That run's own record: seven checks of one predicate wait after the tap, the last two straight
        # before the failure.
        checks = [(offset, SELECT_CHECK) for offset in (43.28, 44.28, 45.23, 47.28, 48.28, 49.28, 51.24)]
        test, lost = self.select_case(checks)
        found, reason = taps.lost_tap(test, [lost])
        self.assertIsNone(found)
        self.assertIn("it did not fail on the wait right after a tap", reason)
        self.assertEqual(reason, f"{SELECT}: it did not fail on the wait right after a tap (its last two steps: "
                                 "'Checking `Expect predicate `BLOCKPREDICATE(0x600000d49e30)` for object \"handoff-', "
                                 "'Checking `Expect predicate `BLOCKPREDICATE(0x600000d49e30)` for object \"handoff-'). "
                                 "This failure stands.")


if __name__ == "__main__":
    unittest.main()
