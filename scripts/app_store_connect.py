#!/usr/bin/env python3
"""Ask App Store Connect about TestFlight builds, for .github/workflows/testflight.yml.

  app_store_connect.py app-id           # the app's number at Apple
  app_store_connect.py next-build       # one above the highest build Apple has
  app_store_connect.py wait-build <n>   # until Apple lists build <n>

Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_P8 (the text of the .p8 file). Prints none of them.
"""

import argparse
import base64
import http.client
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

HOST = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "com.thorbis.field"
# Apple refuses a token that lives longer than 20 minutes.
TOKEN_SECONDS = 10 * 60


class Refused(Exception):
    """App Store Connect did not answer with what was asked."""


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def raw_signature(der):
    """The 64 bytes a JWT carries (r then s) from the DER signature openssl writes."""

    def integer(at):
        if der[at] != 0x02:
            raise ValueError("not an ECDSA signature")
        end = at + 2 + der[at + 1]
        return int.from_bytes(der[at + 2:end], "big").to_bytes(32, "big"), end

    # P-256 signatures are at most 72 bytes, so every length is one byte.
    if der[0] != 0x30 or der[1] != len(der) - 2:
        raise ValueError("not an ECDSA signature")
    r, after = integer(2)
    s, _ = integer(after)
    return r + s


def token(key_id, issuer, key, now=None):
    now = int(time.time() if now is None else now)
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    claims = {"iss": issuer, "iat": now, "exp": now + TOKEN_SECONDS, "aud": "appstoreconnect-v1"}
    signed = ".".join(b64url(json.dumps(part).encode()) for part in (header, claims))
    # Only this user can read the file, and it is gone once openssl has read it.
    with tempfile.NamedTemporaryFile("w") as key_file:
        key_file.write(key.strip() + "\n")
        key_file.flush()
        result = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_file.name],
                                input=signed.encode(), capture_output=True, check=False)
    if result.returncode:
        raise Refused("The API key could not sign. ASC_KEY_P8 must be the whole .p8 file, "
                      "with its BEGIN and END lines.")
    return f"{signed}.{b64url(raw_signature(result.stdout))}"


def get(url, bearer):
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {bearer}"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        why = {401: "Apple does not accept this key. Check ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_P8.",
               403: "This key may not read builds. Give it Admin access."}.get(error.code, "Try again later.")
        raise Refused(f"App Store Connect answered {error.code}. {why}") from None
    except (OSError, http.client.HTTPException, ValueError) as error:
        raise Refused(f"App Store Connect did not answer: {type(error).__name__}") from None


def everything(fetch, path, query):
    """Every item of a list. Apple sends at most 200 at a time, with a link to the rest."""
    url, items = f"{HOST}{path}?{urllib.parse.urlencode({**query, 'limit': 200})}", []
    while url:
        # The key goes with the request, so it never follows a link off Apple's host.
        if not url.startswith(f"{HOST}/"):
            raise Refused("App Store Connect sent a link to another host.")
        page = fetch(url)
        items += page["data"]
        url = page.get("links", {}).get("next")
    return items


def app_id(fetch):
    # Apple's filter also returns apps whose id only starts with this one.
    apps = [app for app in everything(fetch, "/v1/apps", {"filter[bundleId]": BUNDLE_ID})
            if app["attributes"]["bundleId"] == BUNDLE_ID]
    if len(apps) != 1:
        raise Refused(f"App Store Connect lists {len(apps)} apps for {BUNDLE_ID} with this key.")
    return apps[0]["id"]


def next_build(fetch):
    """One above the highest number, whatever its date: Apple refuses a number it has seen."""
    versions = [build["attributes"]["version"]
                for build in everything(fetch, "/v1/builds", {"filter[app]": app_id(fetch)})]
    numbers = [int(version) for version in versions if version.isascii() and version.isdigit()]
    if not numbers:
        raise Refused("App Store Connect lists no build of this app, so the next number is unknown.")
    return max(numbers) + 1


def wait_build(fetch, number, seconds=20 * 60, every=30, sleep=time.sleep, clock=time.monotonic):
    """Whether Apple lists the build in time and has not turned it down."""
    until = clock() + seconds
    while True:
        try:
            builds = everything(fetch, "/v1/builds", {"filter[app]": app_id(fetch), "filter[version]": str(number)})
            if builds:
                state = builds[0]["attributes"]["processingState"]
                print(f"App Store Connect lists build {number}: {state}")
                return state not in ("FAILED", "INVALID")
        except Refused as error:
            # The build is already uploaded, so one failed question does not fail it.
            print(error, file=sys.stderr)
        if clock() >= until:
            return False
        sleep(every)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("app-id")
    commands.add_parser("next-build")
    commands.add_parser("wait-build").add_argument("number", type=int)
    args = parser.parse_args()
    credentials = [os.environ.get(name, "") for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_P8")]
    if not all(credentials):
        print("There is no App Store Connect key yet. README.md, under TestFlight, says how to add one.",
              file=sys.stderr)
        return 2

    # A new token each time, because a long wait outlives one.
    def fetch(url):
        return get(url, token(*credentials))

    try:
        if args.command == "app-id":
            print(app_id(fetch))
            return 0
        if args.command == "next-build":
            print(next_build(fetch))
            return 0
        if wait_build(fetch, args.number):
            return 0
        print(f"Build {args.number} did not arrive, or Apple turned it down. Apple emails the account "
              "holder why.", file=sys.stderr)
        return 1
    except Refused as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
