#!/usr/bin/env python3
r"""Fail when a tracked source file holds a raw hidden, bidi or format character (BYR-1967).

A reviewer cannot see these characters in a diff, and an editor can drop or add one silently.
Tests spell them as escapes (`\u{202E}` in Swift, `\u202e` in Python) so a reader sees what a
string holds. This check fails when a source file holds one raw. It is the iPhone twin of the
web gate tooling/architecture/hidden-characters-check.mjs (BYR-1949).

What is scanned: every file git tracks (`git ls-files`) whose name ends in .swift, .py or .sh,
anywhere in the repository: app sources, widgets, shared code, tests, UI tests and scripts alike.
The whole file is read, comments included; string literals are not parsed. Files git does not
track are not read, nor are tracked paths missing from disk or that are not regular files. A file
that is not valid UTF-8 is decoded with replacement characters (U+FFFD), which are not hits.

What is NOT scanned (decision for the issue's sixth acceptance line): data and prose files, that
is .json, .md, .yml, .plist, .strings, .xcstrings, .tsv and every other extension.
ThorbisTests/person-name-vectors.json holds these characters as DATA and is pinned byte for byte
with the web's copy, so a lint cannot rewrite it. A check for data files is a separate decision.

The classes are CLASSES below, checked in that order; the first class that holds a code point
names it. Names, code points and order are the web gate's HIDDEN_CHARACTER_CLASSES, with two
differences:
- Five more code points are in other-default-ignorable: U+034F, U+180B, U+180C, U+180D and
  U+180F. They are invisible (Unicode calls them default ignorable) and are not of category Cf,
  so neither list had a class for them. The web gate gets the same five in a follow-up under
  BYR-1949. (U+180E is Cf and is in format.)
- format is every other code point of general category Cf, taken from the Python in use
  (unicodedata.category), as the web takes it from the Node in use.
Control characters (category Cc) are not a class, as on the web.

No emoji allowance (decision for the issue's third acceptance line: those are escaped too). A
joiner (U+200D), a variation selector (U+FE0F) or a tag character is a hit wherever it stands,
also inside an emoji sequence. An emoji that needs one is written with escapes in the source
(`\u{FE0F}` in Swift). Reasons: Python has no list of the emoji sequences Unicode recommends (the
web gate uses the one built into its regular expression engine), the tree holds no such sequence
today, and a rule without a list cannot change with the Python version. This is the one rule
where this check and the web gate differ.

U+FEFF is allowed only as the very first character of a file (a byte order mark); anywhere else
it is bom-inside. As on the web.

Output: one line per hit, `<path>:<line>:<column> U+XXXX <class>`, sorted by path, line and
column, then a count line, `hidden characters: H hits in F files; N files scanned.`, and, when H
is over 0, a sentence that says to write each as an escape. Lines count line feeds only (a CRLF
file has the line numbers an editor shows). Columns count code points from 1 (a character above
U+FFFF takes one column). The line's text is never printed. Exit 1 when there is a hit, 0 when
clean, 2 for a usage error or when `git ls-files` fails.

Usage, from the repository root: python3 scripts/hidden_characters.py --check [--root <dir>]

Standard library only, Python 3.9 or newer. No network or clock input, and no environment input
except what git reads (its GIT_* variables).
"""
from __future__ import annotations

import argparse
import dataclasses
import os
import subprocess
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

SCANNED_EXTENSIONS = (".swift", ".py", ".sh")


@dataclasses.dataclass(frozen=True)
class HiddenClass:
    name: str
    # Inclusive code point ranges.
    ranges: tuple[tuple[int, int], ...]
    # A Unicode general category, tested after every listed range of the class.
    category: str | None = None


CLASSES = (
    HiddenClass("soft-hyphen", ((0x00AD, 0x00AD),)),
    HiddenClass("zero-width", ((0x200B, 0x200D), (0x2060, 0x2060))),
    # U+FEFF as the very first character of a file is a byte order mark and is allowed.
    HiddenClass("bom-inside", ((0xFEFF, 0xFEFF),)),
    HiddenClass("bidi", ((0x061C, 0x061C), (0x200E, 0x200F), (0x202A, 0x202E), (0x2066, 0x2069))),
    HiddenClass("line-separator", ((0x2028, 0x2029),)),
    HiddenClass("hangul-filler", ((0x115F, 0x1160), (0x3164, 0x3164), (0xFFA0, 0xFFA0))),
    HiddenClass("braille-blank", ((0x2800, 0x2800),)),
    HiddenClass("variation-selector", ((0xFE00, 0xFE0F), (0xE0100, 0xE01EF))),
    HiddenClass("tag", ((0xE0000, 0xE007F),)),
    # The web's list (two Khmer inherent vowels, U+2065, U+FFF0-FFF8 and unassigned code points
    # in plane 14), plus the five added here: U+034F, U+180B-180D and U+180F.
    HiddenClass("other-default-ignorable", (
        (0x034F, 0x034F),
        (0x17B4, 0x17B5),
        (0x180B, 0x180D),
        (0x180F, 0x180F),
        (0x2065, 0x2065),
        (0xFFF0, 0xFFF8),
        (0xE0080, 0xE00FF),
        (0xE01F0, 0xE0FFF),
    )),
    HiddenClass("format", (), category="Cf"),
)

ESCAPE_ADVICE = ("Write each as an escape (\\u{XXXX} in Swift, \\uXXXX in Python or a shell "
                 "$'...' string); see the header of scripts/hidden_characters.py.")


@dataclasses.dataclass(frozen=True, order=True)
class Hit:
    path: str
    line: int
    column: int
    code_point: int
    class_name: str


def classify(code_point: int, file_start: bool = False) -> str | None:
    """The class name of one code point, or None. `file_start` is True for the file's first one."""
    if code_point < 0x80:
        return None
    if code_point == 0xFEFF and file_start:
        return None
    for entry in CLASSES:
        for first, last in entry.ranges:
            if first <= code_point <= last:
                return entry.name
        if entry.category is not None and unicodedata.category(chr(code_point)) == entry.category:
            return entry.name
    return None


def find_hidden_characters(text: str, path: str) -> list[Hit]:
    """Hits in one file's text. Lines are split on line feeds only; columns count code points."""
    hits = []
    for index, line in enumerate(text.split("\n")):
        if line.isascii():
            continue
        for offset, character in enumerate(line):
            name = classify(ord(character), file_start=index == 0 and offset == 0)
            if name is not None:
                hits.append(Hit(path, index + 1, offset + 1, ord(character), name))
    return hits


def format_hit(hit: Hit) -> str:
    """One output line for a hit. It never holds the line's text."""
    return f"{hit.path}:{hit.line}:{hit.column} U+{hit.code_point:04X} {hit.class_name}"


def is_scanned_path(relative: str) -> bool:
    """True when a repository-relative path is a source file this check reads."""
    return os.path.splitext(relative)[1].lower() in SCANNED_EXTENSIONS


class GitError(Exception):
    pass


def list_tracked_files(root: Path) -> list[str]:
    """Every path git tracks under `root`, repository-relative with forward slashes."""
    try:
        result = subprocess.run(["git", "-C", str(root), "ls-files", "-z"],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    except OSError as error:
        raise GitError(f"git ls-files could not run in {root}: {error}") from error
    if result.returncode != 0:
        message = result.stderr.decode("utf-8", "replace").strip()
        raise GitError(f"git ls-files failed in {root}: {message}")
    return [name for name in result.stdout.decode("utf-8", "surrogateescape").split("\0") if name]


def scan(root: Path, files: list[str] | None = None) -> tuple[list[Hit], list[str]]:
    """Hits (sorted) and the scanned paths, for the given files or every tracked source file."""
    candidates = sorted(name for name in (list_tracked_files(root) if files is None else files)
                        if is_scanned_path(name))
    hits: list[Hit] = []
    scanned = []
    for name in candidates:
        path = root / name
        if path.is_symlink() or not path.is_file():
            continue
        scanned.append(name)
        text = path.read_bytes().decode("utf-8", "replace")
        hits.extend(find_hidden_characters(text, name))
    return sorted(hits), scanned


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--check", action="store_true", help="fail on a raw hidden character")
    parser.add_argument("--root", type=Path, default=ROOT, help="the repository to read")
    args = parser.parse_args(argv)
    if not args.check:
        parser.error("give --check")
    try:
        hits, scanned = scan(args.root.resolve())
    except GitError as error:
        print(f"hidden characters: {error}", file=sys.stderr)
        return 2
    files = len({hit.path for hit in hits})
    count = f"hidden characters: {len(hits)} hits in {files} files; {len(scanned)} files scanned."
    if hits:
        for hit in hits:
            print(format_hit(hit), file=sys.stderr)
        print(f"{count} {ESCAPE_ADVICE}", file=sys.stderr)
        return 1
    print(count)
    return 0


if __name__ == "__main__":
    sys.exit(main())
