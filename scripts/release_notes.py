#!/usr/bin/env python3
"""Checks the What's new notes that have a file of their own (BYR-2016).

Each note is one file, Thorbis/Resources/ReleaseNotes/<id>.json, so two pull requests never edit
the same lines. The rules are design.thorbis.com MA-20 and MA-21, the same ones WhatsNewTests holds
on a simulator; this runs on any computer in a second. It cannot tell whether a symbol exists:
only the simulator test can.

    python3 scripts/release_notes.py --check
"""

import argparse
import datetime
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NOTES = Path("Thorbis/Resources/ReleaseNotes")
ARCHIVE = Path("Thorbis/Sources/ReleaseNotes.swift")
# The newest entry in the closed archive. A new entry above it belongs in a file instead.
ARCHIVE_TOP = "2026-12-09-email-estimate"
MAX_TITLE = 40
MAX_DETAIL = 110
MAX_HIGHLIGHTS = 5
ID = re.compile(r"\d{4}-\d{2}-\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*")
TICKET = re.compile(r"(?:BYR|THOR)-\d+|#\d+")


def text_problems(value, name, limit):
    if not isinstance(value, str) or not value.strip():
        return [f"{name} is missing"]
    problems = []
    if value != value.strip():
        problems.append(f"{name} starts or ends with a space")
    if len(value) > limit:
        problems.append(f"{name} is {len(value)} characters, at most {limit}: {value}")
    if TICKET.search(value):
        problems.append(f"{name} names a ticket: {value}")
    return problems


def note_problems(stem, note):
    if not isinstance(note, dict):
        return ["the file is not one note"]
    problems = []
    unknown = sorted(set(note) - {"id", "date", "highlights", "fixes"})
    if unknown:
        problems.append(f"unknown field {', '.join(unknown)}")
    note_id, date = note.get("id"), note.get("date")
    if note_id != stem:
        problems.append(f"id is {note_id!r}, but the file is named {stem}")
    if not ID.fullmatch(stem):
        problems.append("the name must be yyyy-MM-dd-short-name in small letters")
    try:
        datetime.date.fromisoformat(date if re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(date)) else "")
    except ValueError:
        problems.append(f"date is {date!r}, not yyyy-MM-dd")
    else:
        if not stem.startswith(date):
            problems.append(f"the name does not start with its date {date}")
    fixes = note.get("fixes", 0)
    if isinstance(fixes, bool) or not isinstance(fixes, int) or fixes < 0:
        problems.append(f"fixes is {fixes!r}, not a count")
    highlights = note.get("highlights")
    if not isinstance(highlights, list) or not 1 <= len(highlights) <= MAX_HIGHLIGHTS:
        return problems + [f"one to {MAX_HIGHLIGHTS} highlights are needed"]
    for number, item in enumerate(highlights, start=1):
        if not isinstance(item, dict) or set(item) != {"symbol", "title", "detail"}:
            problems.append(f"highlight {number} needs symbol, title and detail, and nothing else")
            continue
        problems += text_problems(item["symbol"], f"highlight {number} symbol", 80)
        problems += text_problems(item["title"], f"highlight {number} title", MAX_TITLE)
        problems += text_problems(item["detail"], f"highlight {number} detail", MAX_DETAIL)
    return problems


def check(root):
    """Every problem in the notes under root, as lines to print."""
    found = []
    folder = root / NOTES
    archive = re.findall(r'\bid: "([^"]+)"', (root / ARCHIVE).read_text(encoding="utf-8"))
    if not archive or archive[0] != ARCHIVE_TOP:
        found.append(
            f"{ARCHIVE}: the archive is closed. Move the new entry to its own file in {NOTES}."
        )
    if not folder.is_dir():
        return found + [f"{NOTES}: the folder is missing"]
    for path in sorted(folder.iterdir()):
        where = path.relative_to(root)
        if path.suffix != ".json" or not path.is_file():
            found.append(f"{where}: only .json notes belong here, everything here ships in the app")
            continue
        try:
            note = json.loads(path.read_text(encoding="utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            found.append(f"{where}: cannot be read: {error}")
            continue
        found += [f"{where}: {problem}" for problem in note_problems(path.stem, note)]
        if path.stem in archive:
            found.append(f"{where}: this id is already used in the archive")
    return found


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", required=True)
    parser.add_argument("--root", type=Path, default=ROOT, help=argparse.SUPPRESS)
    root = parser.parse_args(argv).root
    found = check(root)
    for line in found:
        print(line)
    if found:
        return 1
    count = len(list((root / NOTES).glob("*.json")))
    print(f"{count} note file{'' if count == 1 else 's'}, all within the rules")
    return 0


if __name__ == "__main__":
    sys.exit(main())
