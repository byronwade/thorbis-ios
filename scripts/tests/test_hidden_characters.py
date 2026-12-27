"""Tests for scripts/hidden_characters.py: no raw hidden, bidi or format character in a source file (BYR-1967).

The check reads this file too, so every hidden character here is built with chr() or written as
an escape. The command line tests make small git repositories in a temporary folder (git init
and git add; no commit).
"""
import contextlib
import io
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from scripts import hidden_characters
from scripts.hidden_characters import (CLASSES, ROOT, SCANNED_EXTENSIONS, classify,
                                       find_hidden_characters, format_hit, is_scanned_path, main,
                                       scan)

SCRIPT = ROOT / "scripts" / "hidden_characters.py"
FILE = "ThorbisTests/NameRuleTests.swift"
MARKER = "PLUMTREE"


def ch(*points: int) -> str:
    return "".join(chr(point) for point in points)


def hits(text: str, path: str = FILE) -> list:
    return [(h.line, h.column, f"U+{h.code_point:04X}", h.class_name)
            for h in find_hidden_characters(text, path)]


# The web gate's red cases, class by class, plus the five code points this check adds.
RED_CASES = [
    ("soft-hyphen", [0x00AD]),
    ("zero-width", [0x200B, 0x200C, 0x200D, 0x2060]),
    ("bom-inside", [0xFEFF]),
    ("bidi", [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
              0x2066, 0x2067, 0x2068, 0x2069]),
    ("line-separator", [0x2028, 0x2029]),
    ("hangul-filler", [0x115F, 0x1160, 0x3164, 0xFFA0]),
    ("braille-blank", [0x2800]),
    ("variation-selector", [0xFE00, 0xFE0E, 0xFE0F, 0xE0100, 0xE01EF]),
    ("tag", [0xE0000, 0xE0001, 0xE0020, 0xE0067, 0xE007F]),
    ("other-default-ignorable", [0x17B4, 0x17B5, 0x2065, 0xFFF0, 0xFFF8, 0xE0080, 0xE00FF,
                                 0xE01F0, 0xE0FFF]),
    ("format", [0x0600, 0x06DD, 0x070F, 0x180E, 0x2061, 0x206A, 0xFFF9, 0x110BD, 0x1BCA0,
                0x1D173]),
]
ADDED = [0x034F, 0x180B, 0x180C, 0x180D, 0x180F]
EVERY_RED = [(name, point) for name, points in RED_CASES for point in points] + \
            [("other-default-ignorable", point) for point in ADDED]


class GitRepo:
    """A temporary git repository; files are written with `write` and tracked with `add`."""

    def __init__(self, test: unittest.TestCase):
        self._dir = tempfile.TemporaryDirectory()
        test.addCleanup(self._dir.cleanup)
        self.root = Path(self._dir.name)
        self.git("init", "-q")

    def git(self, *args: str) -> None:
        subprocess.run(["git", "-C", str(self.root), *args], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def write(self, name: str, data, add: bool = True) -> None:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(data, str):
            data = data.encode("utf-8")
        path.write_bytes(data)
        if add:
            self.git("add", "--", name)


def run_main(*argv: str):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = main(list(argv))
    return code, out.getvalue(), err.getvalue()


class ClassListTests(unittest.TestCase):
    def test_the_classes_are_the_web_gates_names_in_its_order(self):
        self.assertEqual([entry.name for entry in CLASSES], [name for name, _ in RED_CASES])

    def test_the_class_ranges_are_the_web_gates_plus_the_five_added_code_points(self):
        ranges = {entry.name: list(entry.ranges) for entry in CLASSES}
        self.assertEqual(ranges["other-default-ignorable"], [
            (0x034F, 0x034F), (0x17B4, 0x17B5), (0x180B, 0x180D), (0x180F, 0x180F),
            (0x2065, 0x2065), (0xFFF0, 0xFFF8), (0xE0080, 0xE00FF), (0xE01F0, 0xE0FFF)])
        self.assertEqual(ranges["bidi"], [(0x061C, 0x061C), (0x200E, 0x200F), (0x202A, 0x202E),
                                          (0x2066, 0x2069)])
        self.assertEqual(ranges["format"], [])
        self.assertEqual([entry.category for entry in CLASSES], [None] * 10 + ["Cf"])

    def test_every_code_point_of_every_range_is_named_by_its_class(self):
        for entry in CLASSES:
            for first, last in entry.ranges:
                for point in range(first, last + 1):
                    self.assertEqual(classify(point), entry.name, f"U+{point:04X}")

    def test_plain_text_letters_and_controls_are_not_hits(self):
        for point in [0x09, 0x0D, 0x41, 0x7F, 0x85, 0xA0, 0xE9, 0x20AC, 0x1F600, 0x1F468, 0x20E3,
                      0x26A0, 0x1F3F4, 0x1F1FA, 0xFFFD, 0x10FFFF]:
            self.assertIsNone(classify(point), f"U+{point:04X}")


class RedTests(unittest.TestCase):
    def test_each_class_and_each_added_code_point_is_reported_with_path_line_column_and_class(self):
        for name, point in EVERY_RED:
            with self.subTest(code_point=f"U+{point:04X}"):
                text = f'let a = 1\nlet s = "ab{ch(point)}c"\n'
                found = find_hidden_characters(text, "ThorbisTests/A.swift")
                self.assertEqual(found, [hidden_characters.Hit("ThorbisTests/A.swift", 2, 12, point, name)])
                self.assertEqual(format_hit(found[0]), f"ThorbisTests/A.swift:2:12 U+{point:04X} {name}")

    def test_the_hex_has_at_least_four_upper_case_digits(self):
        self.assertEqual(hits(f"x{ch(0xAD)}"), [(1, 2, "U+00AD", "soft-hyphen")])
        self.assertEqual(hits(f"x{ch(0xE01EF)}"), [(1, 2, "U+E01EF", "variation-selector")])

    def test_the_output_of_a_red_case_does_not_hold_the_line(self):
        found = find_hidden_characters(f'let s = "{MARKER} {ch(0x202E)} {MARKER}"\n', FILE)
        self.assertEqual([format_hit(hit) for hit in found], [f"{FILE}:1:19 U+202E bidi"])
        self.assertNotIn(MARKER, repr(found))


class GreenTests(unittest.TestCase):
    def test_the_same_characters_spelled_as_escapes_are_not_hits(self):
        lines = []
        for _, point in EVERY_RED:
            lines.append(f'let s = "\\u{{{point:04X}}}"')        # Swift
            if point <= 0xFFFF:
                lines.append(f's = "\\u{point:04x}"')             # Python
            else:
                lines.append(f's = "\\U{point:08x}"')
        self.assertGreater(len(lines), 100)
        text = "\n".join(lines) + "\n"
        self.assertIn('let s = "\\u{202B}"', text)
        self.assertEqual(hits(text), [])

    def test_ordinary_non_ascii_text_is_not_a_hit(self):
        self.assertEqual(hits(f"// caf{ch(0xE9)} {ch(0x20AC)}5 {ch(0x1F600)} {ch(0x1F1FA, 0x1F1F8)}\n"), [])


class EmojiTests(unittest.TestCase):
    """Decision 4: no emoji allowance. Joiners, selectors and tags are hits inside emoji too."""

    def test_the_joiners_of_a_family_emoji_are_hits(self):
        family = ch(0x1F468, 0x200D, 0x1F469, 0x200D, 0x1F467)
        self.assertEqual(hits(f'"{family}"'), [(1, 3, "U+200D", "zero-width"),
                                               (1, 5, "U+200D", "zero-width")])

    def test_the_selector_after_a_warning_sign_is_a_hit(self):
        self.assertEqual(hits(f'"{ch(0x26A0, 0xFE0F)}"'), [(1, 3, "U+FE0F", "variation-selector")])

    def test_the_selector_of_a_keycap_is_a_hit(self):
        self.assertEqual(hits(f'"{ch(0x31, 0xFE0F, 0x20E3)}"'), [(1, 3, "U+FE0F", "variation-selector")])

    def test_the_tags_of_a_tag_sequence_flag_are_hits(self):
        flag = ch(0x1F3F4, 0xE0067, 0xE0062, 0xE0065, 0xE006E, 0xE0067, 0xE007F)
        self.assertEqual(hits(f'"{flag}"'), [(1, column, f"U+{point:04X}", "tag") for column, point in
                                             [(3, 0xE0067), (4, 0xE0062), (5, 0xE0065), (6, 0xE006E),
                                              (7, 0xE0067), (8, 0xE007F)]])


class ByteOrderMarkTests(unittest.TestCase):
    def test_a_bom_as_the_first_character_is_allowed(self):
        self.assertEqual(hits(f"{ch(0xFEFF)}import Foundation\n"), [])

    def test_a_bom_anywhere_else_is_a_hit(self):
        self.assertEqual(hits(f"import Foundation{ch(0xFEFF)}\n"), [(1, 18, "U+FEFF", "bom-inside")])
        self.assertEqual(hits(f"import Foundation\n{ch(0xFEFF)}let a = 1\n"), [(2, 1, "U+FEFF", "bom-inside")])
        self.assertEqual(hits(f"{ch(0xFEFF, 0xFEFF)}x"), [(1, 2, "U+FEFF", "bom-inside")])


class PositionTests(unittest.TestCase):
    def test_columns_count_code_points_after_a_character_above_ffff(self):
        # U+1D11E takes one column (UTF-16 would say two), so the hit is column 3, not 4.
        self.assertEqual(hits(f"a{ch(0x1D11E)}{ch(0x202E)}"), [(1, 3, "U+202E", "bidi")])
        family = ch(0x1F468, 0x1F469, 0x1F467)
        self.assertEqual(hits(f"a{family}{ch(0x200B)}"), [(1, 5, "U+200B", "zero-width")])

    def test_lines_count_line_feeds_only_so_a_crlf_file_says_line_three(self):
        self.assertEqual(hits(f"a\r\nb\r\nc{ch(0x2060)}\r\n"), [(3, 2, "U+2060", "zero-width")])

    def test_other_line_breaks_python_knows_do_not_start_a_line(self):
        # str.splitlines would split on U+000B, U+000C, U+001C to U+001E and U+0085.
        self.assertEqual(hits(f"a\x0b\x0c\x1c\x1d\x1e{ch(0x85)}b{ch(0x200B)}\nc"),
                         [(1, 9, "U+200B", "zero-width")])

    def test_a_lone_carriage_return_does_not_start_a_line(self):
        # Universal newlines (a split on \r\n, \r or \n, or Path.read_text) would say 2:2.
        self.assertEqual(hits(f"a\rb{ch(0x202E)}"), [(1, 4, "U+202E", "bidi")])
        repo = GitRepo(self)
        repo.write("lonecr.swift", f"a\rb{ch(0x202E)}\n")
        found, scanned = scan(repo.root)
        self.assertEqual(scanned, ["lonecr.swift"])
        self.assertEqual([format_hit(hit) for hit in found], ["lonecr.swift:1:4 U+202E bidi"])

    def test_a_hit_far_along_a_long_line_is_reported(self):
        self.assertEqual(hits(f"// {'x' * 300}{ch(0x200B)}\n"), [(1, 304, "U+200B", "zero-width")])

    def test_hits_are_sorted_by_path_line_and_column(self):
        repo = GitRepo(self)
        repo.write("b.swift", f"{ch(0x200B)}\nx{ch(0x202E)}{ch(0xAD)}\n")
        repo.write("a.py", f"\n\n{ch(0x2060)}\n")
        expected = ["a.py:3:1 U+2060 zero-width", "b.swift:1:1 U+200B zero-width",
                    "b.swift:2:2 U+202E bidi", "b.swift:2:3 U+00AD soft-hyphen"]
        found, scanned = scan(repo.root)
        self.assertEqual(scanned, ["a.py", "b.swift"])
        self.assertEqual([format_hit(hit) for hit in found], expected)
        # git ls-files already lists names in order, so also give the files out of order.
        found, scanned = scan(repo.root, ["b.swift", "a.py"])
        self.assertEqual(scanned, ["a.py", "b.swift"])
        self.assertEqual([format_hit(hit) for hit in found], expected)


class FileTests(unittest.TestCase):
    def test_swift_python_and_shell_files_are_scanned_and_data_files_are_not(self):
        self.assertEqual(SCANNED_EXTENSIONS, (".swift", ".py", ".sh"))
        for name in ["Thorbis/Sources/App.swift", "ThorbisUITests/A.swift", "scripts/a.py",
                     "scripts/a.sh", "Shared/X.SWIFT"]:
            self.assertTrue(is_scanned_path(name), name)
        for name in ["ThorbisTests/person-name-vectors.json", "README.md", ".github/workflows/ios.yml",
                     "Thorbis/Info.plist", "a.strings", "a.xcstrings", "scripts/ui_test_weights.tsv",
                     "project.yml", "a.swift.orig", "swift", "a.txt"]:
            self.assertFalse(is_scanned_path(name), name)

    def test_the_file_list_comes_from_git_ls_files(self):
        repo = GitRepo(self)
        raw = f"// {ch(0x202E)}\n"
        for name in ["Thorbis/A.swift", "scripts/a.py", "scripts/a.sh", "data.json", "notes.md",
                     "ci.yml", "Info.plist"]:
            repo.write(name, raw)
        repo.write("Thorbis/Untracked.swift", raw, add=False)
        found, scanned = scan(repo.root)
        self.assertEqual(scanned, ["Thorbis/A.swift", "scripts/a.py", "scripts/a.sh"])
        self.assertEqual([format_hit(hit) for hit in found], [
            "Thorbis/A.swift:1:4 U+202E bidi", "scripts/a.py:1:4 U+202E bidi",
            "scripts/a.sh:1:4 U+202E bidi"])

    def test_a_tracked_file_missing_from_disk_is_left_out(self):
        repo = GitRepo(self)
        repo.write("a.swift", "let a = 1\n")
        repo.write("b.swift", f"// {ch(0x200B)}\n")
        (repo.root / "b.swift").unlink()
        self.assertEqual(scan(repo.root), ([], ["a.swift"]))

    def test_a_tracked_symlink_is_left_out(self):
        # As the web gate's lstat: a link to a source file would scan that file twice.
        repo = GitRepo(self)
        repo.write("real.swift", f"// {ch(0x202E)}\n")
        os.symlink("real.swift", repo.root / "link.swift")
        repo.git("add", "--", "link.swift")
        found, scanned = scan(repo.root)
        self.assertEqual(scanned, ["real.swift"])
        self.assertEqual([format_hit(hit) for hit in found], ["real.swift:1:4 U+202E bidi"])

    def test_a_file_that_is_not_utf8_gives_no_hit_and_no_crash(self):
        repo = GitRepo(self)
        repo.write("a.swift", b"let s = \"\xff\xfe\xc3\x28 \xe2\x80\"\n// \xed\xa0\x80\n")
        found, scanned = scan(repo.root)
        self.assertEqual((found, scanned), ([], ["a.swift"]))
        repo.write("b.swift", b"\xff\n\xe2\x80\xae\n")   # a raw U+202E after a bad byte still counts
        found, _ = scan(repo.root)
        self.assertEqual([format_hit(hit) for hit in found], ["b.swift:2:1 U+202E bidi"])

    def test_each_bad_byte_sequence_is_one_replacement_character_for_the_column(self):
        # As on the web: a cut-off sequence (E2 80) and a lone FF each become one U+FFFD, so the
        # raw U+202E after them are columns 3 and 6 (dropping bad bytes would say 2 and 4,
        # keeping each byte as its own character would say 4 and 7).
        repo = GitRepo(self)
        repo.write("x.swift", b"a\xe2\x80\xe2\x80\xaeb\xff\xe2\x80\xae\n")
        found, scanned = scan(repo.root)
        self.assertEqual(scanned, ["x.swift"])
        self.assertEqual([format_hit(hit) for hit in found],
                         ["x.swift:1:3 U+202E bidi", "x.swift:1:6 U+202E bidi"])

    def test_a_tracked_path_that_is_a_directory_is_left_out(self):
        # A gitlink (a submodule) is tracked, and on disk it is a folder; it is not read.
        repo = GitRepo(self)
        repo.write("a.swift", "let a = 1\n")
        repo.git("update-index", "--add", "--cacheinfo",
                 "160000,1111111111111111111111111111111111111111,sub.swift")
        (repo.root / "sub.swift").mkdir()
        self.assertEqual(scan(repo.root), ([], ["a.swift"]))


class CommandLineTests(unittest.TestCase):
    def test_a_clean_repository_exits_0_with_the_count_line(self):
        repo = GitRepo(self)
        repo.write("A.swift", "let a = 1\n")
        repo.write("b.sh", "#!/bin/sh\n")
        repo.write("data.json", f'"{ch(0x202E)}"\n')
        code, out, err = run_main("--check", "--root", str(repo.root))
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(out, "hidden characters: 0 hits in 0 files; 2 files scanned.\n")

    def test_a_repository_with_hits_exits_1_with_the_hit_lines_and_the_count_line(self):
        repo = GitRepo(self)
        repo.write("Tests/A.swift", f'let s = "{MARKER}{ch(0x202E)}{MARKER}"\nlet t = "{ch(0x200B)}"\n')
        repo.write("scripts/a.py", f"# {MARKER}{ch(0xAD)}\n")
        repo.write("clean.sh", "true\n")
        code, out, err = run_main("--check", "--root", str(repo.root))
        self.assertEqual(code, 1)
        self.assertEqual(out, "")
        lines = err.splitlines()
        self.assertEqual(lines[:3], ["Tests/A.swift:1:18 U+202E bidi",
                                     "Tests/A.swift:2:10 U+200B zero-width",
                                     "scripts/a.py:1:11 U+00AD soft-hyphen"])
        self.assertEqual(len(lines), 4)
        self.assertTrue(lines[3].startswith("hidden characters: 3 hits in 2 files; 3 files scanned. "
                                            "Write each as an escape"), lines[3])
        self.assertIn("scripts/hidden_characters.py", lines[3])
        self.assertNotIn(MARKER, out + err)

    def test_an_unknown_argument_or_no_check_exits_2(self):
        for argv in (["--check", "--nope"], [], ["--root", "."]):
            with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as raised:
                    main(argv)
                self.assertEqual(raised.exception.code, 2)

    def test_a_failing_git_ls_files_exits_2(self):
        with tempfile.TemporaryDirectory() as folder:
            # Keep git from finding a repository above the temporary folder.
            with mock.patch.dict(os.environ, {"GIT_CEILING_DIRECTORIES": str(Path(folder).parent)}):
                code, out, err = run_main("--check", "--root", folder)
        self.assertEqual((code, out), (2, ""))
        self.assertTrue(err.startswith("hidden characters: git ls-files failed in "), err)

    def test_the_script_runs_as_a_command(self):
        repo = GitRepo(self)
        repo.write("A.swift", f"// {MARKER}{ch(0x2028)}\n")
        result = subprocess.run([sys.executable, str(SCRIPT), "--check", "--root", str(repo.root)],
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stderr.splitlines()[0], "A.swift:1:12 U+2028 line-separator")
        self.assertNotIn(MARKER, result.stdout + result.stderr)


class RepositoryTests(unittest.TestCase):
    def test_the_check_and_its_tests_hold_no_raw_hidden_character(self):
        files = ["scripts/hidden_characters.py", "scripts/tests/test_hidden_characters.py"]
        found, scanned = scan(ROOT, files)
        self.assertEqual(scanned, files)
        self.assertEqual([format_hit(hit) for hit in found], [])

    def test_the_guard_job_runs_the_check_and_its_tests(self):
        workflow = (ROOT / ".github" / "workflows" / "ios.yml").read_text(encoding="utf-8")
        job = re.search(r"\n  controls-lint:\n(.*?)(?=\n  [a-z-]+:\n)", workflow, re.S).group(1)
        self.assertIn("      - name: Check no source file holds a raw hidden character\n"
                      "        run: python3 scripts/hidden_characters.py --check\n"
                      "      - name: Test the hidden character check\n"
                      "        run: python3 -m unittest -v scripts.tests.test_hidden_characters\n", job)


if __name__ == "__main__":
    unittest.main()
