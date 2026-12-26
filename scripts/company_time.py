#!/usr/bin/env python3
"""Fail when app code counts or shows time in the phone's time zone instead of the company's.

A visit, a day on the schedule and an invoice's date belong to the company, so a phone in another
time zone must show them as the company does (Shared/CompanyTime.swift). The plain spellings use the
phone's zone, and nothing looks wrong until a phone travels. Each has a company one:

    Calendar.current        Calendar.company
    .dateTime               .companyTime
    .formatted(date:time:)  .companyFormatted(date:time:)
    TimeZone.current        TimeZone.company

A line about the phone itself (when a copy was saved on it, the zone sent with its push token) says
so with a trailing `// phone time` comment. Files that only hold sample data are not read.

Usage, from the repository root:
    python3 scripts/company_time.py --check    list the lines, exit 1 when there are any
    python3 scripts/company_time.py --fix      rewrite them (after a merge, for example)

Standard library only.
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

FOLDERS = ["Thorbis/Sources", "Shared", "ThorbisWidgets"]
SKIPPED = {"CompanyTime.swift", "PaperPreview.swift", "GlanceGallery.swift", "PlacesPreviewData.swift", "PerfProbe.swift"}
MARK = "// phone time"
RULES = [(re.compile(pattern), company) for pattern, company in [
    (r"\bCalendar\.(?:current|autoupdatingCurrent)\b", "Calendar.company"),
    (r"\b(Calendar = |calendar: )\.(?:current|autoupdatingCurrent)\b", r"\1.company"),
    (r"\bTimeZone\.(?:current|autoupdatingCurrent)\b", "TimeZone.company"),
    (r"\b(TimeZone = |timeZone: )\.(?:current|autoupdatingCurrent)\b", r"\1.company"),
    (r"\bDate\.FormatStyle\(\)", "Date.FormatStyle.companyTime"),
    (r"\.dateTime\b", ".companyTime"),
    (r"\.formatted\(date:", ".companyFormatted(date:"),
]]


def fixed(line: str) -> str:
    """The line as it should be; the same line when nothing is wrong with it."""
    if MARK in line or line.lstrip().startswith("//"):
        return line
    for pattern, company in RULES:
        line = pattern.sub(company, line)
    return line


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--check", action="store_true")
    action.add_argument("--fix", action="store_true")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    options = parser.parse_args()

    files = [path for folder in FOLDERS for path in sorted((options.root / folder).rglob("*.swift")) if path.name not in SKIPPED]
    if not files:
        print("error: no Swift sources found", file=sys.stderr)
        return 2
    wrong = 0
    for path in files:
        lines = path.read_text(encoding="utf-8").split("\n")
        right = [fixed(line) for line in lines]
        if right == lines:
            continue
        for number, (line, better) in enumerate(zip(lines, right), 1):
            if line != better:
                wrong += 1
                print(f"{path.relative_to(options.root).as_posix()}:{number}: {line.strip()}")
        if options.fix:
            path.write_text("\n".join(right), encoding="utf-8")
    if options.fix:
        print(f"rewrote {wrong} lines.")
        return 0
    if wrong:
        print(f"error: {wrong} lines use the phone's time zone. Use the company's (Shared/CompanyTime.swift), or end the line with `{MARK}`.")
        return 1
    print(f"ok: company time in {len(files)} files.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
