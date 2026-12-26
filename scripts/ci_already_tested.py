#!/usr/bin/env python3
"""Say whether a push to main merges code whose UI tests already passed (BYR-2018).

The UI tests hold most of the five macOS runners GitHub gives this account for about an hour.
A pull request that already held all of main is merged as the exact files its own check tested,
so testing them again on main only makes every open pull request wait. Then this prints "true"
and main runs the build, the unit tests and the Release build, and no UI test.

"true" needs all of this, and anything else, an unreadable answer included, is "false":

- the push to main is one merge of two commits;
- the pull request held everything main had, so its check ran on the files it was merged as;
- the merge has the pull request's files, all the same;
- "UI tests" passed on the pull request's last commit, and no iPad UI test failed there.

Reads EVENT_NAME, BEFORE_SHA, GITHUB_REPOSITORY and, through `gh`, GH_TOKEN. Needs full history.
"""

import json
import os
import subprocess
import sys

VERDICT = "UI tests"
IPAD = "iPad UI tests"


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True).stdout.strip()


def merged_commit(before):
    """The pull request's last commit when HEAD is an exact merge of it onto `before`, or None."""
    parents = git("rev-list", "--parents", "-n", "1", "HEAD").split()[1:]
    if len(parents) != 2 or parents[0] != before:
        return None
    main, merged = parents
    if subprocess.run(["git", "merge-base", "--is-ancestor", main, merged], check=False).returncode != 0:
        return None
    if git("rev-parse", "HEAD^{tree}") != git("rev-parse", f"{merged}^{{tree}}"):
        return None
    return merged


def passed(checks):
    """Whether GitHub's own checks on a commit say that its UI tests passed."""
    results = [(check["name"], check["conclusion"]) for check in checks if check["app"] == "github-actions"]
    verdicts = [conclusion for name, conclusion in results if name == VERDICT]
    ipad = [conclusion for name, conclusion in results if name.startswith(IPAD)]
    return bool(verdicts) and set(verdicts) == {"success"} and set(ipad) <= {"success", "skipped"}


def checks_of(repository, commit):
    answer = subprocess.run(
        ["gh", "api", f"repos/{repository}/commits/{commit}/check-runs?per_page=100",
         "--jq", "[.check_runs[] | {name, conclusion, app: .app.slug}]"],
        check=True, capture_output=True, text=True, timeout=60)
    return json.loads(answer.stdout)


def already_tested(environment):
    if environment.get("EVENT_NAME") != "push":
        return False
    merged = merged_commit(environment.get("BEFORE_SHA", ""))
    return merged is not None and passed(checks_of(environment["GITHUB_REPOSITORY"], merged))


if __name__ == "__main__":
    try:
        answer = already_tested(os.environ)
    except Exception as problem:  # Running the tests is the safe mistake.
        print(f"::warning::Could not tell whether this was tested, so the UI tests run: {problem}", file=sys.stderr)
        answer = False
    print("true" if answer else "false")
