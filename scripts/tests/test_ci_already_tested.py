"""The rule that lets a merge to main skip UI tests its pull request already passed (BYR-2018)."""

import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "ci_already_tested.py"
WORKFLOW = (ROOT / ".github" / "workflows" / "ios.yml").read_text(encoding="utf-8")


def check(name, conclusion, app="github-actions"):
    return {"name": name, "conclusion": conclusion, "app": app}


GREEN = [check("build", "success"), check("UI tests (1 of 4)", "success"), check("UI tests", "success"),
         check("iPad UI tests (1 of 1)", "skipped")]


class AlreadyTestedTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.repo = pathlib.Path(scratch.name) / "repo"
        self.bin = pathlib.Path(scratch.name) / "bin"
        self.repo.mkdir()
        self.bin.mkdir()
        self.git("init", "-q", "-b", "main")
        self.commit("a.swift", "one")
        self.git("checkout", "-q", "-b", "change")
        self.commit("b.swift", "two")

    def git(self, *arguments):
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"]
        return subprocess.run(["git", *identity, *arguments], cwd=self.repo, check=True,
                              capture_output=True, text=True).stdout.strip()

    def commit(self, name, text):
        (self.repo / name).write_text(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", name)

    def merge(self):
        """Merges `change` the way GitHub does; returns main's commit before it."""
        self.git("checkout", "-q", "main")
        before = self.git("rev-parse", "HEAD")
        self.git("merge", "-q", "--no-ff", "--no-edit", "change")
        return before

    def ask(self, before, checks=GREEN, event="push"):
        (self.bin / "gh").write_text(
            "#!/bin/sh\n"
            f"echo \"$@\" > '{self.bin}/asked'\n"
            + ("exit 1\n" if checks is None else f"cat <<'EOF'\n{json.dumps(checks)}\nEOF\n"))
        (self.bin / "gh").chmod(0o755)
        environment = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}", "EVENT_NAME": event,
                       "BEFORE_SHA": before, "GITHUB_REPOSITORY": "owner/app"}
        run = subprocess.run([sys.executable, str(SCRIPT)], cwd=self.repo, env=environment,
                             check=True, capture_output=True, text=True)
        return run.stdout.strip()

    def test_the_exact_merge_of_a_tested_pull_request_is_not_tested_again(self):
        before = self.merge()
        self.assertEqual(self.ask(before), "true")
        tested = self.git("rev-parse", "change")
        self.assertIn(f"repos/owner/app/commits/{tested}/check-runs", (self.bin / "asked").read_text())

    def test_main_moved_after_the_pull_request_was_tested(self):
        self.git("checkout", "-q", "main")
        self.commit("c.swift", "three")
        self.assertEqual(self.ask(self.merge()), "false")

    def test_the_merge_holds_a_change_of_its_own(self):
        self.git("checkout", "-q", "main")
        before = self.git("rev-parse", "HEAD")
        self.git("merge", "-q", "--no-ff", "--no-commit", "change")
        self.commit("d.swift", "slipped in")
        self.assertEqual(self.ask(before), "false")

    def test_a_push_that_is_not_one_merge(self):
        before = self.merge()
        self.commit("e.swift", "straight to main")
        self.assertEqual(self.ask(before), "false")
        # Two merges in one push: the first one's parent is not where main was.
        self.git("checkout", "-q", "change")
        self.git("merge", "-q", "--no-edit", "main")
        self.commit("f.swift", "more")
        self.merge()
        self.assertEqual(self.ask(before), "false")

    def test_a_pull_request_whose_ui_tests_did_not_pass(self):
        before = self.merge()
        for checks in (
                [],
                [check("UI tests (1 of 4)", "success")],
                [*GREEN, check("UI tests", "failure")],
                [check("UI tests", None)],
                [check("UI tests", "success", app="some-other-app")],
                [check("UI tests", "success"), check("iPad UI tests (1 of 1)", "failure")],
                None):
            with self.subTest(checks=checks):
                self.assertEqual(self.ask(before, checks), "false")

    def test_pull_requests_and_runs_by_hand_always_test(self):
        before = self.merge()
        for event in ("pull_request", "workflow_dispatch", ""):
            self.assertEqual(self.ask(before, event=event), "false")

    def test_the_workflow_skips_only_the_ui_tests_and_only_on_a_yes(self):
        rule = "!cancelled() && needs.build.outputs.handed == 'success' && needs.already-tested.outputs.tested != 'true'"
        self.assertEqual(WORKFLOW.count(rule), 2)
        self.assertIn("handed: ${{ steps.hand.outcome }}", WORKFLOW)
        # Before the unit tests, so that a failing one does not hide what the UI tests find.
        self.assertLess(WORKFLOW.index("        id: hand"), WORKFLOW.index("      - name: Unit tests"))
        self.assertEqual(WORKFLOW.count("needs.already-tested.outputs.tested != 'true'"), 2)
        self.assertIn(rule + " && needs.ipad-scope.outputs.run == 'true'", WORKFLOW)
        self.assertIn('[[ "$UI" == "success" || ( "$UI" == "skipped" && "$TESTED" == "true" ) ]]', WORKFLOW)

    def test_both_ui_matrices_wait_for_a_passing_guard(self):
        for name in ("ui", "ui-ipad"):
            job = WORKFLOW.split(f"\n  {name}:\n", 1)[1].split("    steps:", 1)[0]
            self.assertIn("needs: [build, controls-lint,", job)
            self.assertIn("needs.controls-lint.result == 'success'", job)
            self.assertIn("needs.already-tested.result == 'success'", job)

    def test_ui_verdict_rejects_failed_and_missing_inputs(self):
        job = WORKFLOW.split("\n  ui-tests:\n", 1)[1]
        self.assertIn("if: always()", job)
        self.assertIn("needs: [ui, controls-lint, already-tested]", job)
        script = job.split("        run: |\n", 1)[1]
        for ui, tested, expect in (("success", "false", True), ("skipped", "true", True),
                                  ("skipped", "false", False), ("cancelled", "true", False),
                                  ("failure", "true", False), ("", "true", False),
                                  ("success", "", False), ("skipped", "unknown", False)):
            env = dict(os.environ, UI=ui, TESTED=tested, GUARD="success", CLASSIFIER="success")
            with self.subTest(ui=ui, tested=tested):
                self.assertEqual(subprocess.run(["bash", "-c", script], env=env,
                                                capture_output=True).returncode == 0, expect)
        for key in ("GUARD", "CLASSIFIER"):
            for state in ("failure", "cancelled", "skipped", ""):
                env = dict(os.environ, UI="skipped", TESTED="true", GUARD="success", CLASSIFIER="success")
                env[key] = state
                with self.subTest(key=key, state=state):
                    self.assertNotEqual(subprocess.run(["bash", "-c", script], env=env,
                                                       capture_output=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
