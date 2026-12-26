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
        self.env = {
            "PATH": f"{self.work}:/usr/bin:/bin",
            "THORBIS_SCREEN_SETTLE": "0",
            "GITHUB_REPOSITORY": "example/sample",
            "CALLS": str(self.calls),
        }
        self.stub("xcrun", r"""
            echo "$*" >> "$CALLS"
            if [[ "$2" == "$MISS" ]]; then exit 1; fi
            if [[ "$2" == io ]]; then echo capture > "$5"; fi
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
