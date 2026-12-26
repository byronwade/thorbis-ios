"""The TestFlight build on GitHub's Macs, with Apple and Xcode faked. Nothing here is uploaded."""
import base64
import http.client
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock
import urllib.error
import urllib.parse

from scripts import app_store_connect as asc
from scripts import audit_release_entitlements as entitlements

ROOT = Path(__file__).resolve().parents[2]


def new_key():
    return subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256"],
                          capture_output=True, text=True, check=True).stdout


def decoded(part):
    return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))


def der_integer(value):
    body = value.lstrip(b"\0") or b"\0"
    body = b"\0" + body if body[0] & 0x80 else body
    return bytes([2, len(body)]) + body


def apple(*pages, app="42"):
    """A fake App Store Connect: one app, and builds on the given pages."""
    asked = []

    def fetch(url):
        asked.append(url)
        if "/v1/apps?" in url:
            return {"data": [{"id": "7", "attributes": {"bundleId": "com.thorbis.field.beta"}},
                             {"id": app, "attributes": {"bundleId": "com.thorbis.field"}}]}
        index = int(url.rsplit("page=", 1)[1]) if "page=" in url else 0
        page = {"data": [{"attributes": {"version": version, "processingState": "VALID"}} for version in pages[index]]}
        if index + 1 < len(pages):
            page["links"] = {"next": f"{asc.HOST}/v1/builds?page={index + 1}"}
        return page

    fetch.asked = asked
    return fetch


class AppStoreConnectTests(unittest.TestCase):
    def test_the_token_is_one_apple_can_verify(self):
        key = new_key()
        with tempfile.TemporaryDirectory() as folder:
            work = Path(folder)
            (work / "key").write_text(key)
            subprocess.run(["openssl", "pkey", "-in", str(work / "key"), "-pubout", "-out", str(work / "public")],
                           check=True, capture_output=True)
            # Enough of them to meet the short and the padded numbers a signature can hold.
            for second in range(40):
                header, claims, signature = asc.token("KEY", "issuer", f"\n{key}\n", now=1_000 + second).split(".")
                raw = decoded(signature)
                self.assertEqual(len(raw), 64)
                body = der_integer(raw[:32]) + der_integer(raw[32:])
                (work / "signature").write_bytes(bytes([0x30, len(body)]) + body)
                subprocess.run(["openssl", "dgst", "-sha256", "-verify", str(work / "public"), "-signature",
                                str(work / "signature")], input=f"{header}.{claims}".encode(), check=True,
                               capture_output=True)
        self.assertEqual(json.loads(decoded(header)), {"alg": "ES256", "kid": "KEY", "typ": "JWT"})
        self.assertEqual(json.loads(decoded(claims)), {"iss": "issuer", "iat": 1_039, "exp": 1_639,
                                                       "aud": "appstoreconnect-v1"})

    def test_a_key_that_is_not_whole_says_so_and_is_not_repeated(self):
        with self.assertRaises(asc.Refused) as refused:
            asc.token("KEY", "issuer", "not-a-key")
        self.assertIn("whole .p8 file", str(refused.exception))
        self.assertNotIn("not-a-key", str(refused.exception))

    def test_the_next_number_is_above_every_page_and_every_date(self):
        fetch = apple(["286", "9"], ["287", "1.2"], ["12"])
        self.assertEqual(asc.next_build(fetch), 288)
        asked = [urllib.parse.parse_qs(urllib.parse.urlsplit(url).query) for url in fetch.asked]
        self.assertEqual(asked, [{"filter[bundleId]": ["com.thorbis.field"], "limit": ["200"]},
                                 {"filter[app]": ["42"], "limit": ["200"]}, {"page": ["1"]}, {"page": ["2"]}])

    def test_no_build_at_all_is_not_build_one(self):
        with self.assertRaises(asc.Refused):
            asc.next_build(apple([]))

    def test_the_app_is_the_one_with_exactly_this_id(self):
        self.assertEqual(asc.app_id(apple([])), "42")
        with self.assertRaises(asc.Refused):
            asc.app_id(lambda url: {"data": [{"id": "7", "attributes": {"bundleId": "com.thorbis.field.beta"}}]})

    def test_the_key_never_goes_to_another_host(self):
        with self.assertRaises(asc.Refused):
            asc.everything(lambda url: {"data": [], "links": {"next": "https://example.com/v1/builds"}}, "/v1/builds", {})

    def test_waiting_ends_when_the_build_is_listed_and_survives_one_failed_question(self):
        none, listed, failed = apple([]), apple(["288"]), asc.Refused("App Store Connect answered 500.")
        # The app's number, then the build, each time round; the second round fails on the first of them.
        answers = iter([none, none, failed, listed, failed, listed, listed])
        asked = []

        def fetch(url):
            asked.append(url)
            answer = next(answers)
            if isinstance(answer, Exception):
                raise answer
            return answer(url)

        waits = []
        self.assertTrue(asc.wait_build(fetch, 288, sleep=waits.append))
        self.assertEqual(waits, [30, 30, 30])
        self.assertEqual(urllib.parse.parse_qs(urllib.parse.urlsplit(asked[-1]).query),
                         {"filter[app]": ["42"], "filter[version]": ["288"], "limit": ["200"]})

    def test_a_build_apple_turned_down_has_not_arrived(self):
        for state, arrived in (("PROCESSING", True), ("VALID", True), ("INVALID", False), ("FAILED", False)):
            fake = apple([])
            build = {"data": [{"attributes": {"version": "288", "processingState": state}}]}
            self.assertEqual(asc.wait_build(lambda url: fake(url) if "/v1/apps?" in url else build, 288), arrived, state)

    def test_the_request_carries_the_token_and_every_failure_reads_the_same(self):
        class Answer(io.BytesIO):
            status = 200

        with mock.patch("urllib.request.urlopen", return_value=Answer(b'{"data": []}')) as sent:
            self.assertEqual(asc.get(f"{asc.HOST}/v1/apps", "a-token"), {"data": []})
        self.assertEqual(sent.call_args.args[0].get_header("Authorization"), "Bearer a-token")
        failures = [urllib.error.HTTPError(asc.HOST, 401, "", {}, None), urllib.error.URLError("no route"),
                    http.client.RemoteDisconnected("gone"), http.client.IncompleteRead(b""), TimeoutError()]
        for failure in failures:
            with mock.patch("urllib.request.urlopen", side_effect=failure), self.assertRaises(asc.Refused):
                asc.get(f"{asc.HOST}/v1/apps", "a-token")
        with mock.patch("urllib.request.urlopen", return_value=Answer(b"<html>")), self.assertRaises(asc.Refused):
            asc.get(f"{asc.HOST}/v1/apps", "a-token")

    def test_a_build_that_never_arrives_is_a_failure(self):
        times = iter(range(0, 10_000, 600))
        self.assertFalse(asc.wait_build(apple([]), 288, sleep=lambda _: None, clock=lambda: next(times)))

    def test_without_a_key_it_says_where_to_add_one(self):
        env = {name: value for name, value in os.environ.items() if not name.startswith("ASC_")}
        result = subprocess.run(["python3", str(ROOT / "scripts/app_store_connect.py"), "next-build"], env=env,
                                capture_output=True, text=True, check=False)
        self.assertEqual((result.returncode, result.stdout), (2, ""))
        self.assertIn("README.md", result.stderr)


class EntitlementTests(unittest.TestCase):
    GROUP = "com.apple.security.application-groups"

    def signed_app(self, folder, extensions=("ThorbisWidgets.appex",)):
        app = Path(folder) / "Thorbis.app"
        for name in extensions:
            (app / "PlugIns" / name).mkdir(parents=True)
        app.mkdir(exist_ok=True)
        return app

    def audit(self, app, **changed):
        held = {"Thorbis.app": {"aps-environment": "production", self.GROUP: ["group.com.thorbis.field"]},
                "ThorbisWidgets.appex": {self.GROUP: ["group.com.thorbis.field"]}}
        held["Thorbis.app"].update(changed)
        with mock.patch.object(entitlements, "signed_entitlements", lambda bundle: held.get(bundle.name, {})):
            return entitlements.audit(app)

    def test_a_build_that_kept_everything_passes(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(self.audit(self.signed_app(folder)), [])

    def test_a_lost_or_development_entitlement_is_named(self):
        with tempfile.TemporaryDirectory() as folder:
            app = self.signed_app(folder)
            self.assertIn("lost aps-environment", self.audit(app, **{"aps-environment": "development"})[0])
            self.assertIn(f"lost {self.GROUP}", self.audit(app, **{self.GROUP: None})[0])
            self.assertIn("get-task-allow", self.audit(app, **{"get-task-allow": True})[0])

    def test_it_reads_what_codesign_says_the_bundle_holds(self):
        answer = subprocess.CompletedProcess([], 0, plistlib.dumps({"aps-environment": "production"}), b"")
        with mock.patch("subprocess.run", return_value=answer) as run:
            self.assertEqual(entitlements.signed_entitlements(Path("/x/Thorbis.app")), {"aps-environment": "production"})
        self.assertEqual(run.call_args.args[0],
                         ["codesign", "--display", "--entitlements", "-", "--xml", "/x/Thorbis.app"])
        with mock.patch("subprocess.run", return_value=subprocess.CompletedProcess([], 1, b"", b"not signed")):
            self.assertEqual(entitlements.signed_entitlements(Path("/x/Thorbis.app")), {})

    def test_a_missing_or_new_extension_is_named(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertIn("is missing", self.audit(self.signed_app(folder, extensions=()))[0])
        with tempfile.TemporaryDirectory() as folder:
            app = self.signed_app(folder, extensions=("ThorbisWidgets.appex", "Share.appex"))
            self.assertIn("Share.appex is new", self.audit(app)[0])

    def test_every_entitlements_file_in_the_project_is_checked(self):
        files = {line.split(":", 1)[1].strip() for line in (ROOT / "project.yml").read_text().splitlines()
                 if line.strip().startswith("CODE_SIGN_ENTITLEMENTS:")}
        self.assertEqual(files, {entitlements.APP, *entitlements.EXTENSIONS.values()})


FAKE = '''#!/usr/bin/env python3
import json, os, plistlib, sys, zipfile
from pathlib import Path
name, args = Path(sys.argv[0]).name, sys.argv[1:]
def arg(flag): return args[args.index(flag) + 1]
def log(*what):
    with open(os.environ["EVENTS"], "a") as out: out.write(json.dumps([name, *what, "ASC_KEY_P8" in os.environ]) + "\\n")
if name == "xcodebuild" and "archive" in args:
    app = Path(arg("-archivePath")) / "Products/Applications/Thorbis.app"
    (app / "Frameworks/A.framework").mkdir(parents=True)
    (app / "PlugIns/ThorbisWidgets.appex").mkdir(parents=True)
    log("archive", *args)
elif name == "xcodebuild":
    with open(arg("-exportOptionsPlist"), "rb") as source: options = plistlib.load(source)
    key = Path(arg("-authenticationKeyPath"))
    log("export", options, key.name, key.read_text(), oct(key.stat().st_mode & 0o777), args)
    target = Path(arg("-exportPath")); target.mkdir()
    with zipfile.ZipFile(target / "Thorbis.ipa", "w") as ipa: ipa.writestr("Payload/Thorbis.app/Info.plist", "")
elif name == "xcrun":
    log("upload", os.path.isfile(os.path.join(os.environ["API_PRIVATE_KEYS_DIR"], "AuthKey_KEY.p8")), *args)
else:
    log(*args)
if name == "app_store_connect.py" and args == ["app-id"]: print("42")
sys.exit(1 if os.environ.get("FAIL") in (name, " ".join([name, *args[:1]])) else 0)
'''
SCRIPTS = ("app_store_connect.py", "audit_release_entitlements.py", "audit_tap_to_pay_build.py")


class TwoHalvesTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.repo = Path(folder.name) / "repo"
        self.out = Path(folder.name) / "out"
        (self.repo / "docs/release").mkdir(parents=True)
        (self.repo / "scripts").mkdir()
        (self.repo / "bin").mkdir()
        shutil.copy(ROOT / "scripts/testflight-ci.sh", self.repo / "scripts")
        shutil.copy(ROOT / "docs/release/ExportOptions.plist", self.repo / "docs/release")
        for path in [f"scripts/{name}" for name in SCRIPTS] + ["bin/xcodebuild", "bin/xcodegen", "bin/xcrun", "bin/codesign"]:
            (self.repo / path).write_text(FAKE)
            (self.repo / path).chmod(0o755)

    def run_half(self, *args, fail="", **env):
        events = self.repo / "events"
        events.write_text("")
        result = subprocess.run(
            ["bash", str(self.repo / "scripts/testflight-ci.sh"), *args], capture_output=True, text=True, check=False,
            env={"PATH": f"{self.repo / 'bin'}:{os.environ['PATH']}", "EVENTS": str(events), "FAIL": fail, **env})
        return result, [json.loads(line) for line in events.read_text().splitlines()]

    def upload(self, *flags, fail=""):
        self.assertEqual(self.run_half("archive", "288", str(self.out))[0].returncode, 0)
        summary = self.repo / "summary"
        result, events = self.run_half("upload", "288", str(self.out), *flags, fail=fail, ASC_KEY_ID="KEY",
                                       ASC_ISSUER_ID="issuer", ASC_KEY_P8="secret-text", GITHUB_STEP_SUMMARY=str(summary))
        self.assertNotIn("secret-text", result.stdout + result.stderr)
        self.assertEqual(list(self.out.glob("keys.*")), [], "the key file must be gone")
        return result, events, summary.read_text() if summary.exists() else ""

    def test_the_archive_is_unsigned_then_given_its_entitlements_inside_out(self):
        result, events = self.run_half("archive", "288", str(self.out))
        self.assertEqual(result.returncode, 0, result.stderr)
        build = next(event for event in events if event[1] == "archive")
        self.assertIn("CURRENT_PROJECT_VERSION=288", build)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", build)
        app = self.out / "Thorbis.xcarchive/Products/Applications/Thorbis.app"
        ad_hoc = ["--force", "--sign", "-"]
        self.assertEqual([event[1:-1] for event in events if event[0] == "codesign"], [
            [*ad_hoc, str(app / "Frameworks/A.framework")],
            [*ad_hoc, "--entitlements", "ThorbisWidgets/ThorbisWidgets.entitlements", str(app / "PlugIns/ThorbisWidgets.appex")],
            [*ad_hoc, "--entitlements", "Thorbis/Resources/Thorbis.entitlements", str(app)]])

    def test_a_failed_step_stops_the_archive(self):
        for step, after in (("xcodebuild", "codesign"), ("codesign", "audit_tap_to_pay_build.py")):
            with self.subTest(step):
                shutil.rmtree(self.out, ignore_errors=True)
                result, events = self.run_half("archive", "288", str(self.out), fail=step)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(after, [event[0] for event in events])

    def test_the_file_that_was_checked_is_the_file_that_is_uploaded(self):
        result, events, summary = self.upload()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([event[0] if event[0] != "xcodebuild" else event[1] for event in events],
                         ["export", "audit_release_entitlements.py", "audit_tap_to_pay_build.py", "app_store_connect.py",
                          "xcrun", "app_store_connect.py"])
        _, _, options, key_name, key_text, mode, args, _ = events[0]
        self.assertEqual(options, {"destination": "export", "manageAppVersionAndBuildNumber": False, "teamID": "T677262U5B",
                                   "method": "app-store-connect", "signingStyle": "automatic", "uploadSymbols": True})
        self.assertIn("-allowProvisioningUpdates", args)
        self.assertEqual(args[args.index("-archivePath") + 1], str(self.out / "Thorbis.xcarchive"))
        self.assertEqual((key_name, key_text, mode), ("AuthKey_KEY.p8", "secret-text\n", "0o600"))
        exported = str(self.out / "audit/Payload/Thorbis.app")
        self.assertEqual((events[1][1:-1], events[2][1:-1]), ([exported], [exported, "--distribution"]))
        self.assertEqual(events[4][2:-1], [True, "altool", "--upload-app", "-f", str(self.out / "export/Thorbis.ipa"),
                                           "-t", "ios", "--apple-id", "42", "--apiKey", "KEY", "--apiIssuer", "issuer"])
        self.assertEqual(events[5][1:3], ["wait-build", "288"])
        self.assertIn("Build 288 is in App Store Connect", summary)

    def test_nothing_is_uploaded_when_a_check_fails(self):
        for check in ("audit_release_entitlements.py", "audit_tap_to_pay_build.py"):
            with self.subTest(check):
                shutil.rmtree(self.out, ignore_errors=True)
                self.assertEqual(self.run_half("archive", "288", str(self.out))[0].returncode, 0)
                result, events = self.run_half("upload", "288", str(self.out), fail=check, ASC_KEY_ID="KEY",
                                               ASC_ISSUER_ID="issuer", ASC_KEY_P8="secret-text")
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("xcrun", [event[0] for event in events])
                self.assertEqual(list(self.out.glob("keys.*")), [])

    def test_a_failed_upload_or_a_build_that_never_arrives_is_not_reported_as_done(self):
        for step in ("xcrun", "app_store_connect.py app-id", "app_store_connect.py wait-build"):
            with self.subTest(step):
                shutil.rmtree(self.out, ignore_errors=True)
                result, _, summary = self.upload(fail=step)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(summary, "")

    def test_it_can_stop_before_the_upload(self):
        result, events, summary = self.upload("--no-upload")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("xcrun", [event[0] for event in events])
        self.assertIn("It was not uploaded", summary)

    def test_it_needs_a_number_and_a_key(self):
        for args in (["archive"], ["archive", "0", "/x"], ["archive", "2; ls", "/x"], ["other", "288", str(self.out)]):
            self.assertEqual(self.run_half(*args)[0].returncode, 2, args)
        self.assertNotEqual(self.run_half("upload", "288", str(self.out))[0].returncode, 0)


class WorkflowTests(unittest.TestCase):
    TEXT = (ROOT / ".github/workflows/testflight.yml").read_text()
    LINES = TEXT.splitlines()

    def job(self, name):
        return self.TEXT.split(f"\n  {name}:\n")[1].split("\n\n")[0].splitlines()

    def test_only_a_person_starts_it_and_only_on_main(self):
        self.assertIn("\non:\n  workflow_dispatch:\n", self.TEXT)
        for trigger in ("push:", "pull_request", "schedule:", "workflow_run:"):
            self.assertNotIn(trigger, self.TEXT)
        self.assertIn("    if: github.ref == 'refs/heads/main'", self.job("ready"))
        self.assertIn("    needs: ready", self.job("archive"))
        self.assertIn("    needs: [ready, archive]", self.job("upload"))

    def test_the_job_that_runs_other_peoples_code_can_reach_no_secret(self):
        archive = self.job("archive")
        self.assertTrue(any("testflight-ci.sh archive" in line for line in archive))
        self.assertFalse([line for line in archive if "secrets" in line or "environment:" in line])
        for name in ("ready", "upload"):
            self.assertIn("    environment: testflight", self.job(name))
            self.assertFalse([line for line in self.job(name) if "brew " in line or "actions/cache" in line or "xcodegen" in line])
        # Only a step's own env may hold a secret, never a job's or the whole workflow's.
        for line in self.LINES:
            if "secrets." in line:
                self.assertTrue(line.startswith("          ASC_"), line)

    def test_its_two_options_do_what_they_say(self):
        self.assertIn("        if: ${{ !inputs.skip_checks }}", self.LINES)
        self.assertIn("ios.yml/runs?head_sha=$GITHUB_SHA&event=push&status=success", self.TEXT)
        self.assertIn('"$RUNNER_TEMP/testflight" ${{ !inputs.upload && \'--no-upload\' || \'\' }}', self.TEXT)

    def test_it_uses_the_packages_the_ios_checks_saved(self):
        key = "          key: swift-packages-${{ hashFiles('project.yml') }}"
        self.assertIn(key, self.job("archive"))
        self.assertIn(key, (ROOT / ".github/workflows/ios.yml").read_text().splitlines())


if __name__ == "__main__":
    unittest.main()
