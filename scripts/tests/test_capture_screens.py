"""Exercise the screen workflow with sample files and stand-ins for the Mac and GitHub."""
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / ".github/workflows/screens.yml").read_text()


class CaptureScreensTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        self.output = self.work / "pictures"
        self.calls = self.work / "calls"
        (self.work / "tmp").mkdir()
        self.env = {
            "PATH": f"{self.work}:/usr/bin:/bin",
            "THORBIS_SCREEN_SETTLE": "0",
            "GITHUB_REPOSITORY": "example/sample",
            "CALLS": str(self.calls),
            "DATA": str(self.work),
        }
        self.stub("xcrun", r"""
            echo "$*" >> "$CALLS"
            if [[ "$2" == "$MISS" ]]; then exit 1; fi
            if [[ "$2" == get_app_container ]]; then echo "$DATA"; fi
            if [[ "$2" == launch && -n "$SIMCTL_CHILD_THORBIS_PREVIEW_SHEET" ]]; then
                echo "sheet $SIMCTL_CHILD_THORBIS_PREVIEW_SHEET" >> "$CALLS"
                if [[ "$MISS" != sheet ]]; then echo "$SIMCTL_CHILD_THORBIS_PREVIEW_SHEET" > "$DATA/pending"; fi
            fi
            if [[ "$2" == io ]]; then echo capture > "$5"; fi
        """)
        self.stub("sleep", r"""
            if [[ "$1" != 0 && -f "$DATA/pending" ]]; then
                echo "ready" >> "$CALLS"
                mv "$DATA/pending" "$DATA/tmp/thorbis-sheet-ready"
            fi
        """)
        self.stub("sips", r"""
            if [[ "$1" == -g ]]; then echo 'pixelWidth: 200'; else echo image > "${!#}"; fi
        """)
        self.stub("gh", r"""
            echo "gh $*" >> "$CALLS"
            echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        """)

    def stub(self, name, script):
        path = self.work / name
        path.write_text("#!/bin/bash\n" + script)
        path.chmod(0o755)

    def invoke(self, script, *arguments, **env):
        return subprocess.run(["bash", str(ROOT / "scripts" / script), *arguments],
                              env={**self.env, **env}, cwd=self.work, capture_output=True,
                              timeout=15, text=True)

    def capture(self, *names, **env):
        return self.invoke("capture-screens.sh", "test-simulator", self.output, "light", *names, **env)

    def share(self):
        return self.invoke("ci-share-screens.sh", self.output, "test-commit", "light")

    def test_named_pictures_use_the_manifest_arguments(self):
        result = self.capture("job+bottom", "book-job+errors", "job")
        self.assertEqual(result.returncode, 0, result.stderr)
        launches = [line.split("--paper-preview-screen ")[-1] for line in self.calls.read_text().splitlines()
                    if line.startswith("simctl launch ")]
        self.assertEqual(launches, ["job --paper-preview-scroll bottom", "book-job --paper-preview-form-errors", "job"])
        self.assertEqual(sorted(path.name for path in (self.output / "light").glob("*.jpg")),
                         ["book-job+errors.jpg", "job+bottom.jpg", "job.jpg"])

    def test_missing_launch_or_screenshot_fails_the_job(self):
        for step in ("launch", "io"):
            with self.subTest(step=step):
                result = self.capture("job", MISS=step)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("light/job", result.stdout + result.stderr)

    def test_waits_for_each_sheet_including_the_materials_picker_above_the_editor(self):
        result = self.capture("jobs-filters", "builder-picker", "job+edit", "job")
        self.assertEqual(result.returncode, 0, result.stderr)
        events = [line.split(" ", 1)[0] if not line.startswith("simctl io ") else "shot"
                  for line in self.calls.read_text().splitlines()
                  if line.startswith(("sheet ", "ready", "simctl io "))]
        self.assertEqual(events, ["sheet", "ready", "shot"] * 3 + ["shot"])
        tickets = [line.split()[1] for line in self.calls.read_text().splitlines() if line.startswith("sheet ")]
        self.assertEqual([ticket.split("-")[0] for ticket in tickets], ["1", "2", "1"])
        self.assertEqual(len(set(tickets)), len(tickets))

    def test_a_previous_launch_cannot_mark_a_missing_sheet_ready(self):
        self.assertEqual(self.capture("jobs-filters").returncode, 0)
        result = self.capture("jobs-filters", MISS="sheet")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("light/jobs-filters", result.stderr)
        self.assertEqual(self.calls.read_text().count("simctl io "), 1)
        self.assertNotEqual(self.share().returncode, 0)

    def test_a_missing_app_container_is_not_a_picture_of_the_parent(self):
        result = self.capture("job+edit", MISS="get_app_container")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("simctl io ", self.calls.read_text())

    def test_unknown_name_does_not_silently_open_a_default_screen(self):
        result = self.capture("job+typo")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("job+typo", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_incomplete_or_old_captures_cannot_be_shared(self):
        self.assertEqual(self.capture("job").returncode, 0)
        self.capture("job", MISS="io")
        self.assertNotEqual(self.share().returncode, 0)
        self.assertNotIn("gh ", self.calls.read_text())

    def test_completed_capture_can_be_shared(self):
        self.assertEqual(self.capture("job").returncode, 0)
        result = self.share()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("state=success", self.calls.read_text())

    def test_workflow_bounds_warmup_and_only_shares_successful_runs(self):
        self.assertIn('bounded 60 xcrun simctl launch "$simulator_id"', WORKFLOW)
        self.assertIn("if: success() &&", WORKFLOW.split("- name: Point the commit at the pictures")[1])
        self.assertIn('read -r -a screens', WORKFLOW)
        self.assertIn('.state == "success"', (ROOT / "scripts/fetch-screens.sh").read_text())
