#!/usr/bin/env python3
"""Check that a signed Thorbis.app kept every entitlement its source files declare.

  audit_release_entitlements.py <Thorbis.app>

A build archived without a certificate is signed later, at export. If its entitlements are lost on
the way, it still installs and opens, and then notifications, widgets and shared data fail quietly.
"""

from pathlib import Path
import plistlib
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
APP = "Thorbis/Resources/Thorbis.entitlements"
EXTENSIONS = {"ThorbisWidgets.appex": "ThorbisWidgets/ThorbisWidgets.entitlements"}


def expected(source):
    """What the App Store signature must hold: the same, with Apple's production push service."""
    wanted = dict(source)
    if "aps-environment" in wanted:
        wanted["aps-environment"] = "production"
    return wanted


def problems(name, source, signed):
    found = [f"{name} lost {key}: it is {signed.get(key)!r}, not {value!r}"
             for key, value in expected(source).items() if signed.get(key) != value]
    if signed.get("get-task-allow") is True:
        found.append(f"{name} is signed for development (get-task-allow)")
    return found


def signed_entitlements(bundle):
    result = subprocess.run(["codesign", "--display", "--entitlements", "-", "--xml", str(bundle)],
                            capture_output=True, check=False)
    if result.returncode or not result.stdout:
        return {}
    return plistlib.loads(result.stdout)


def audit(app):
    found = []
    bundles = {app: APP}
    present = {bundle.name for bundle in (app / "PlugIns").glob("*.appex")}
    for name in sorted(present | EXTENSIONS.keys()):
        if name not in EXTENSIONS:
            found.append(f"{name} is new: name its entitlements file in {Path(__file__).name}")
        elif name not in present:
            found.append(f"{name} is missing from the app")
        else:
            bundles[app / "PlugIns" / name] = EXTENSIONS[name]
    for bundle, source in bundles.items():
        found += problems(bundle.name, plistlib.loads((ROOT / source).read_bytes()), signed_entitlements(bundle))
    return found


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    found = audit(Path(sys.argv[1]))
    for line in found:
        print(line, file=sys.stderr)
    if not found:
        print("Entitlements audit passed: the app and its extension kept every one")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
