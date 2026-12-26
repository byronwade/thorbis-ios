#!/usr/bin/env python3
"""Split the UI tests into shards of about equal time for CI.

The UI suite is too long for one runner, so `.github/workflows/ios.yml` runs it as a matrix.
Each matrix job asks this script which tests are its share:

    scripts/ui_test_shards.py --shards 4 --index 1      # -only-testing:ThorbisUITests/<Class> ...
    scripts/ui_test_shards.py --shards 4 --list          # every shard, with its planned seconds
    scripts/ui_test_shards.py --shards 4 --check         # exit 1 unless every test is in one shard
    scripts/ui_test_shards.py --tablet --shards 1 --index 1   # the iPad run's share (see below)

A class runs its own tests, those in its extensions (in any file), and those it inherits from a
base class declared here. It weighs the seconds it took in CI, read from scripts/ui_test_weights.tsv
and scaled by how many tests it has today. A class with no row there weighs the median seconds per
test of the classes that have one. A class heavier than one shard's share (the total over the
number of shards) is cut by test: its test names in order, dealt in turn into the fewest pieces
that fit. A piece prints one `-only-testing:ThorbisUITests/<Class>/<test>` per test. Whole classes
and pieces then go to the lightest shard, heaviest first. Only the checkout decides the split, in
whole numbers, so every job computes the same answer. README.md ("Shard weights") says when and
how to refresh the file.

Only the classes named here run in CI, so the planner refuses to guess. It stops with an error
when a `func test...` is not inside a test class it can name, when a class with tests (or a
class named ...Tests) inherits from a class it cannot see, when an extension of a type that is
not a test class declares tests, and when a test class is nested in another type.

`--tablet` narrows every mode to the classes with an iPad path: those where the class, one of its
extensions or a base class it inherits tests from sits in a file whose code mentions
`usesTabletLayout`. CI runs that share on an iPad simulator (BYR-1843), weighed by the file's
iPad rows.
"""
from __future__ import annotations

import argparse
import re
import statistics
import sys
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
UI_TESTS = ROOT / "ThorbisUITests"
TARGET = "ThorbisUITests"
BASE = "XCTestCase"
# What a test file's code mentions when it takes a different path on iPad.
TABLET_MARK = "usesTabletLayout"
# Measured seconds per class and device. README.md ("Shard weights") says how to refresh it.
WEIGHTS = ROOT / "scripts" / "ui_test_weights.tsv"
WEIGHTS_HEADER = "device\tclass\ttests\tseconds"
DEVICES = ("iPhone", "iPad")
# The rate for a class with no row when no class of the device has one: 30 s per test.
DEFAULT_MS_PER_TEST = 30000
# scripts/ci-run-ui-tests.sh starts no re-run of a failed test after this many seconds, so --check
# warns about a shard planned longer than this.
LONG_SHARD_S = 4200
SWIFT_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
WHOLE_NUMBER = re.compile(r"[0-9]+")

# A class or extension header. Comments and strings are blanked first (`_mask`), so the header
# and the braces read here are code.
DECLARATION = re.compile(
    r"(?:^|(?<=[\s;{}]))(?:@[\w.]+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|open|internal|fileprivate|private|final|nonisolated|indirect)\s+)*"
    r"\b(class|extension)\s+([A-Za-z_][\w.]*)"
)
TEST = re.compile(r"\bfunc\s+(test\w*)\s*[<(]")
NOT_A_TYPE = {"func", "var", "let", "subscript", "override", "final", "private", "fileprivate",
              "public", "open", "internal", "static", "nonisolated", "init", "deinit"}


@dataclass
class _Type:
    name: str
    file: str
    line: int
    superclass: str | None
    tests: list[str] = field(default_factory=list)


def _mask(text: str) -> str:
    """The source with comments and string literals blanked (newlines kept, so offsets and line
    numbers still match). Handles nested block comments, raw strings (#"..."#), multi-line strings
    and interpolation, which may hold strings of its own."""
    out = list(text)
    length = len(text)

    def blank(start: int, end: int) -> None:
        for index in range(start, min(end, length)):
            if out[index] != "\n":
                out[index] = " "

    def string_start(index: int) -> tuple[int, int, bool] | None:
        """(hashes, index after the opening quotes, multi-line) when a string literal starts here."""
        hashes = 0
        while index + hashes < length and text[index + hashes] == "#":
            hashes += 1
        quote = index + hashes
        if quote >= length or text[quote] != '"':
            return None
        if text.startswith('"""', quote):
            return hashes, quote + 3, True
        return hashes, quote + 1, False

    def skip_string(index: int) -> int:
        hashes, position, multiline = string_start(index)  # type: ignore[misc]
        closer = ('"""' if multiline else '"') + "#" * hashes
        escape = "\\" + "#" * hashes
        while position < length:
            if text.startswith(closer, position):
                return position + len(closer)
            if text.startswith(escape, position):
                after = position + len(escape)
                if after < length and text[after] == "(":
                    position = skip_code(after + 1, ")")
                    continue
                position = after + 1
                continue
            if text[position] == "\n" and not multiline:
                return position  # An unterminated literal ends at the line, as the compiler reports.
            position += 1
        return length

    def skip_code(index: int, stop: str | None) -> int:
        depth = 0
        while index < length:
            char = text[index]
            if text.startswith("//", index):
                end = text.find("\n", index)
                end = length if end < 0 else end
                blank(index, end)
                index = end
                continue
            if text.startswith("/*", index):
                start, level = index, 0
                while index < length:
                    if text.startswith("/*", index):
                        level += 1
                        index += 2
                    elif text.startswith("*/", index):
                        level -= 1
                        index += 2
                        if level == 0:
                            break
                    else:
                        index += 1
                blank(start, index)
                continue
            if char in '#"' and string_start(index) is not None:
                end = skip_string(index)
                blank(index, end)
                index = end
                continue
            if stop is not None:
                if char == "(":
                    depth += 1
                elif char == ")":
                    if depth == 0:
                        return index + 1
                    depth -= 1
            index += 1
        return length

    skip_code(0, None)
    return "".join(out)


def _matching_brace(masked: str, opening: int) -> int:
    depth = 0
    for index in range(opening, len(masked)):
        if masked[index] == "{":
            depth += 1
        elif masked[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    return len(masked)


def _superclass(clause: str) -> str | None:
    """The first name in an inheritance clause (`: XCTestCase, Sendable where ...`), if any."""
    clause = re.split(r"\bwhere\b", clause)[0].strip()
    if not clause.startswith(":"):
        return None
    first = clause[1:].split(",")[0]
    first = re.sub(r"@[\w.]+(?:\([^)]*\))?", "", first).strip()
    match = re.match(r"[A-Za-z_][\w.]*", first)
    return match.group(0).split(".")[-1] if match else None


def _scan(directory: Path) -> tuple[dict[str, _Type], dict[str, list[tuple[str, int, list[str]]]],
                                     list[str], list[tuple[str, int, str]]]:
    """Classes and extensions at file scope, problems found while reading, and every test function
    that is not a direct member of a class or extension body (file, line, name)."""
    classes: dict[str, _Type] = {}
    extensions: dict[str, list[tuple[str, int, list[str]]]] = {}
    problems: list[str] = []
    stray: list[tuple[str, int, str]] = []

    for path in sorted(directory.rglob("*.swift")):
        relative = path.relative_to(directory).as_posix()
        masked = _mask(path.read_text(encoding="utf-8"))
        depth_at = [0] * (len(masked) + 1)
        depth = 0
        for index, char in enumerate(masked):
            depth_at[index] = depth
            if char == "{":
                depth += 1
            elif char == "}":
                depth -= 1
        depth_at[len(masked)] = depth

        def line_of(offset: int) -> int:
            return masked.count("\n", 0, offset) + 1

        tests_here: dict[int, str] = {}
        for match in TEST.finditer(masked):
            prefix_start = max(masked.rfind(mark, 0, match.start()) for mark in "\n{};") + 1
            if re.search(r"\b(static|class)\b", masked[prefix_start:match.start()]):
                continue  # A type method is never a test.
            tests_here[match.start()] = match.group(1)

        members: set[int] = set()
        for match in DECLARATION.finditer(masked):
            kind, name = match.group(1), match.group(2)
            if name in NOT_A_TYPE:
                continue
            opening = masked.find("{", match.end())
            if opening < 0:
                continue
            between = masked[match.end():opening]
            if ";" in between or "}" in between:
                continue  # Not a type body.
            header = re.sub(r"^\s*<[^>{]*>", "", between)
            closing = _matching_brace(masked, opening)
            level = depth_at[match.start()]
            own = [offset for offset in tests_here if opening < offset < closing and depth_at[offset] == level + 1]
            line = line_of(match.start())
            superclass = _superclass(header)
            if level > 0:
                if kind == "class" and (superclass == BASE or superclass in classes):
                    problems.append(f"{relative}:{line}: test class {name} is nested in another type; "
                                    f"declare it at file scope so -only-testing can name it")
                continue
            members.update(own)
            names = [tests_here[offset] for offset in own]
            if kind == "extension":
                extensions.setdefault(name.split(".")[-1], []).append((relative, line, names))
            elif name in classes:
                problems.append(f"UI test class {name} is declared twice "
                                f"({classes[name].file}:{classes[name].line} and {relative}:{line})")
            else:
                classes[name] = _Type(name, relative, line, superclass, names)
        stray.extend((relative, line_of(offset), test) for offset, test in sorted(tests_here.items())
                     if offset not in members)
    return classes, extensions, problems, stray


def _chain(name: str, classes: dict[str, _Type]) -> tuple[list[str], str | None]:
    """The class and its ancestors declared here, and how the chain ends: BASE, None (no
    superclass), or the name of a superclass the planner cannot see."""
    chain: list[str] = []
    current: str | None = name
    while current is not None and current in classes and current not in chain:
        chain.append(current)
        current = classes[current].superclass
    if current is not None and current in chain:
        return chain, f"{current} (a cycle)"
    return chain, current


def test_names(directory: Path = UI_TESTS) -> dict[str, list[str]]:
    """Each XCTestCase class in the directory with the tests it runs (its own, its extensions'
    and those it inherits), in the order found. Exits with an error (SystemExit) naming every test
    the split could not account for."""
    classes, extensions, problems, stray = _scan(directory)

    def declared(name: str) -> list[str]:
        return classes[name].tests + [test for _, _, tests in extensions.get(name, []) for test in tests]

    result: dict[str, list[str]] = {}
    for name, declaration in classes.items():
        chain, end = _chain(name, classes)
        tests = [test for member in chain for test in declared(member)]
        where = f"{declaration.file}:{declaration.line}"
        if end == BASE:
            if tests:
                result[name] = tests
        elif end is None:
            if declared(name):
                problems.append(f"{where}: {name} declares tests but is not an {BASE}, so they never run")
        elif tests or name.endswith("Tests"):
            problems.append(f"{where}: {name} inherits from {end}, which is not declared in {TARGET}; "
                            f"the planner cannot tell which tests it runs")
    for name, blocks in extensions.items():
        if name in classes:
            continue
        for relative, line, tests in blocks:
            if tests:
                problems.append(f"{relative}:{line}: extension {name} declares {', '.join(tests)}, "
                                f"but {name} is not a UI test class declared in {TARGET}")
    for relative, line, test in stray:
        problems.append(f"{relative}:{line}: func {test} is not a direct member of a UI test class "
                        f"or its extension, so no shard would run it")
    if problems:
        raise SystemExit("The UI test shards cannot account for every test:\n  " + "\n  ".join(problems))
    return result


def test_classes(directory: Path = UI_TESTS) -> dict[str, int]:
    """Each XCTestCase class in the directory with the number of tests it runs. Exits with an
    error (SystemExit) naming every test the split could not account for."""
    return {name: len(tests) for name, tests in test_names(directory).items()}


def tablet_classes(directory: Path = UI_TESTS) -> dict[str, int]:
    """The classes from `test_classes` that have an iPad path, with their test counts. A class has
    one when its own file, a file holding one of its extensions, or the file of a base class it
    inherits from mentions `TABLET_MARK` in code (comments and strings do not count)."""
    return {name: len(tests) for name, tests in tablet_names(directory).items()}


def tablet_names(directory: Path = UI_TESTS) -> dict[str, list[str]]:
    """The classes from `test_names` that have an iPad path (the rule of `tablet_classes`), with
    their tests."""
    counted = test_names(directory)
    classes, extensions, _, _ = _scan(directory)
    marked = {path.relative_to(directory).as_posix() for path in directory.rglob("*.swift")
              if re.search(rf"\b{TABLET_MARK}\b", _mask(path.read_text(encoding="utf-8")))}

    def files(name: str) -> set[str]:
        chain, _ = _chain(name, classes)
        return ({classes[member].file for member in chain}
                | {relative for member in chain for relative, _, _ in extensions.get(member, [])})

    return {name: tests for name, tests in counted.items() if files(name) & marked}


@dataclass(frozen=True)
class Row:
    """One row of the weights file: the class took `seconds` in CI when it had `tests` tests."""
    line: int
    device: str
    name: str
    tests: int
    seconds: int


def _shown(path: Path) -> str:
    try:
        return path.resolve().relative_to(ROOT).as_posix()
    except ValueError:
        return str(path)


def read_weights(path: Path) -> list[Row]:
    """The rows of the weights file. Lines that start with `#` are comments; the first other line
    is the header. Exits with an error (SystemExit) naming the file and line for anything else
    it cannot read, so a broken file never splits by guesswork."""
    shown = _shown(path)
    try:
        lines = path.read_text(encoding="utf-8").split("\n")
    except FileNotFoundError:
        raise SystemExit(f"{shown}: the UI test weights file is missing; the shards are planned "
                         f"from it (README.md, Shard weights)") from None
    if lines and lines[-1] == "":
        lines.pop()
    rows: list[Row] = []
    first: dict[tuple[str, str], int] = {}
    header = False
    for number, line in enumerate(lines, start=1):
        if line.startswith("#"):
            continue
        where = f"{shown}:{number}"
        if not header:
            if line != WEIGHTS_HEADER:
                raise SystemExit(f"{where}: the header must be exactly "
                                 f"{WEIGHTS_HEADER.replace(chr(9), '<tab>')}")
            header = True
            continue
        fields = line.split("\t")
        if len(fields) != 4:
            raise SystemExit(f"{where}: a row has 4 tab-separated fields (device, class, tests, "
                             f"seconds); this one has {len(fields)}")
        device, name, tests, seconds = fields
        if device not in DEVICES:
            raise SystemExit(f"{where}: device {device!r} is not iPhone or iPad")
        if not SWIFT_NAME.fullmatch(name):
            raise SystemExit(f"{where}: class {name!r} is not a Swift type name")
        for label, value in (("tests", tests), ("seconds", seconds)):
            if not WHOLE_NUMBER.fullmatch(value) or int(value) < 1:
                raise SystemExit(f"{where}: {label} {value!r} is not a whole number of at least 1")
        if (device, name) in first:
            raise SystemExit(f"{where}: {device} row {name} repeats the row on line "
                             f"{first[(device, name)]}")
        first[(device, name)] = number
        rows.append(Row(number, device, name, int(tests), int(seconds)))
    if not header:
        raise SystemExit(f"{shown}: no header line; the first line that is not a comment must be "
                         f"{WEIGHTS_HEADER.replace(chr(9), '<tab>')}")
    return rows


@dataclass
class Weights:
    seconds: dict[str, int]  # each class's planned seconds
    rate: int                 # milliseconds per test for a class with no row
    stale: list[Row]          # rows of the device whose class is gone
    unmeasured: list[str]     # classes with no row, planned at the rate


def class_weights(counts: dict[str, int], rows: list[Row], device: str) -> Weights:
    """Each class's planned seconds. A row measured `s` seconds for `t` tests; with `n` tests
    today the class weighs s * n / t, rounded half up. A class with no row weighs the median
    milliseconds per test of the live rows (rounded down), or DEFAULT_MS_PER_TEST with none."""
    mine = [row for row in rows if row.device == device]
    live = {row.name: row for row in mine if row.name in counts}
    stale = sorted((row for row in mine if row.name not in counts), key=lambda row: row.line)
    rates = [row.seconds * 1000 // row.tests for row in live.values()]
    rate = statistics.median_low(rates) if rates else DEFAULT_MS_PER_TEST
    seconds: dict[str, int] = {}
    for name, count in counts.items():
        row = live.get(name)
        if row is None:
            seconds[name] = (count * rate + 500) // 1000
        else:
            seconds[name] = (2 * row.seconds * count + row.tests) // (2 * row.tests)
    unmeasured = sorted(name for name in counts if name not in live)
    return Weights(seconds, rate, stale, unmeasured)


@dataclass(frozen=True)
class Unit:
    """What one shard runs as one entry: a whole class (`piece` 0) or one piece of a cut class."""
    name: str           # `C` or `C/p`
    cls: str
    piece: int
    tests: tuple[str, ...]  # the piece's tests in name order; every unique test for a whole class
    total: int          # the class's test count
    seconds: int

    def arguments(self) -> list[str]:
        if self.piece == 0:
            return [f"-only-testing:{TARGET}/{self.cls}"]
        return [f"-only-testing:{TARGET}/{self.cls}/{test}" for test in self.tests]


def units(names: dict[str, list[str]], seconds: dict[str, int], count: int) -> list[Unit]:
    """Whole classes, and pieces of each class heavier than one share. The share is the total
    over `count`, rounded up. A class of w seconds over the share is cut into as many pieces as
    it takes to fit (never more than it has tests); its test names in order go to piece 1, 2, ...
    in turn. A piece weighs the class's seconds times its share of the tests, rounded half up."""
    share = (sum(seconds.values()) + count - 1) // count
    result: list[Unit] = []
    for name in sorted(names):
        weight, total = seconds[name], len(names[name])
        unique = sorted(set(names[name]))
        pieces = min((weight + share - 1) // share, len(unique)) if weight > share else 1
        if pieces <= 1:
            result.append(Unit(name, name, 0, tuple(unique), total, weight))
            continue
        for piece in range(1, pieces + 1):
            tests = tuple(unique[piece - 1::pieces])
            result.append(Unit(f"{name}/{piece}", name, piece, tests, total,
                               (2 * weight * len(tests) + total) // (2 * total)))
    return result


def shards(classes: dict[str, int], count: int) -> list[list[str]]:
    """Balanced shards: heaviest first, each onto whichever shard weighs least so far (lowest
    index on ties). The weight is whatever the caller gives: planned seconds for CI."""
    result: list[list[str]] = [[] for _ in range(count)]
    weights = [0] * count
    for name, weight in sorted(classes.items(), key=lambda item: (-item[1], item[0])):
        lightest = min(range(count), key=lambda shard: (weights[shard], shard))
        result[lightest].append(name)
        weights[lightest] += weight
    return [sorted(shard) for shard in result]


def _tenths(seconds: int) -> str:
    """Seconds as minutes with one decimal, rounded half up."""
    tenths = (seconds * 10 + 30) // 60
    return f"{tenths // 10}.{tenths % 10}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--shards", type=int, required=True, help="how many shards the matrix has")
    parser.add_argument("--index", type=int, help="which shard to print, counting from 1")
    parser.add_argument("--list", action="store_true", help="print every shard with its planned seconds")
    parser.add_argument("--check", action="store_true", help="verify the split covers every test once")
    parser.add_argument("--tablet", action="store_true",
                        help=f"only the classes with an iPad path (their files mention {TABLET_MARK})")
    args = parser.parse_args(argv)

    if args.shards < 1:
        parser.error("--shards must be at least 1")
    classes = tablet_classes(UI_TESTS) if args.tablet else test_classes(UI_TESTS)
    if not classes:
        kind = f"XCTestCase classes with tests and a mention of {TABLET_MARK}" if args.tablet else "XCTestCase classes with tests"
        print(f"No {kind} found in {UI_TESTS}", file=sys.stderr)
        return 1
    found = tablet_names(UI_TESTS) if args.tablet else test_names(UI_TESTS)
    names = {name: found[name] for name in classes}
    device = "iPad" if args.tablet else "iPhone"
    shown = _shown(WEIGHTS)
    weights = class_weights(classes, read_weights(WEIGHTS), device)
    planned = units(names, weights.seconds, args.shards)
    by_name = {unit.name: unit for unit in planned}
    split = [[by_name[name] for name in shard]
             for shard in shards({unit.name: unit.seconds for unit in planned}, args.shards)]
    every = test_classes(UI_TESTS) if args.tablet else classes
    stale = [f"{shown}:{row.line}: iPad row {row.name} names a class with no iPad path; delete the row"
             if row.name in every else
             f"{shown}:{row.line}: {device} row {row.name} names no UI test class; "
             f"rename or delete the row" for row in weights.stale]

    if args.check:
        expected = {(name, test) for name, tests in names.items() for test in tests}
        seen = Counter((unit.cls, test) for shard in split for unit in shard for test in unit.tests)
        missing = sorted(f"{name}/{test}" for name, test in expected - set(seen))
        repeated = sorted(f"{name}/{test}" for (name, test), times in seen.items() if times > 1)
        empty = [number for number, shard in enumerate(split, start=1) if not shard]
        failed = False
        if missing or repeated or empty:
            print(f"missing: {missing} repeated: {repeated} empty shards: {empty}", file=sys.stderr)
            failed = True
        for line in stale:
            print(line, file=sys.stderr)
            failed = True
        live = len(weights.unmeasured) < len(classes)
        rate = (f"{weights.rate} ms per test, the median of the measured classes" if live
                else f"the default {DEFAULT_MS_PER_TEST} ms per test")
        for name in weights.unmeasured:
            print(f"::warning::{name} ({classes[name]} tests) has no {device} row in {shown}; it is "
                  f"planned at {weights.seconds[name]} s ({rate}). Add its row after a green run "
                  f"(README.md, Shard weights).", file=sys.stderr)
        for number, shard in enumerate(split, start=1):
            total = sum(unit.seconds for unit in shard)
            if total > LONG_SHARD_S:
                largest = min(shard, key=lambda unit: (-unit.seconds, unit.name))
                print(f"::warning::shard {number} of {args.shards} is planned at {total} s, over "
                      f"{LONG_SHARD_S} s, after which scripts/ci-run-ui-tests.sh runs no failed test "
                      f"once more; its largest part is {largest.name} ({largest.seconds} s). "
                      f"Refresh {shown} (README.md, Shard weights).", file=sys.stderr)
        if failed:
            return 1
        print(f"{len(classes)} classes, {sum(classes.values())} tests, {args.shards} shards")
        return 0

    for line in stale:
        print(f"{line}. Ignored here; --check fails on it.", file=sys.stderr)

    if args.list:
        for number, shard in enumerate(split, start=1):
            total = sum(unit.seconds for unit in shard)
            tests = sum(unit.total if unit.piece == 0 else len(unit.tests) for unit in shard)
            print(f"shard {number}: {total} s planned ({_tenths(total)} min), {tests} tests")
            for unit in shard:
                if unit.piece == 0:
                    print(f"  {unit.name} ({unit.total} tests, {unit.seconds} s)")
                else:
                    print(f"  {unit.name} ({len(unit.tests)} of {unit.total} tests, {unit.seconds} s)")
        return 0

    if args.index is None or not 1 <= args.index <= args.shards:
        parser.error("--index must be between 1 and --shards")
    print(" ".join(argument for unit in split[args.index - 1] for argument in unit.arguments()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
