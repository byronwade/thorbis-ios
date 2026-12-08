import contextlib
import dataclasses
import io
import math
import re
import tempfile
import unittest
from collections import Counter
from pathlib import Path
from unittest import mock

from scripts import ui_test_shards
from scripts.ui_test_shards import (WEIGHTS, _mask, class_weights, main, read_weights, shards,
                                    tablet_classes, tablet_names, test_classes, test_names, units)

HEADER = "device\tclass\ttests\tseconds\n"


class UITestShardTests(unittest.TestCase):
    def test_every_class_lands_in_exactly_one_shard(self):
        classes = test_classes()
        self.assertGreater(len(classes), 0)
        for count in (1, 2, 6, 8, len(classes)):
            split = shards(classes, count)
            self.assertEqual(len(split), count)
            self.assertEqual(sorted(name for shard in split for name in shard), sorted(classes))

    def test_shards_are_balanced_by_test_count(self):
        classes = {"A": 6, "B": 5, "C": 4, "D": 3, "E": 2, "F": 1}
        split = shards(classes, 3)
        weights = [sum(classes[name] for name in shard) for shard in split]
        self.assertEqual(weights, [7, 7, 7])
        self.assertEqual(split, [["A", "F"], ["B", "E"], ["C", "D"]])

    def test_split_is_the_same_on_every_call(self):
        classes = test_classes()
        self.assertEqual(shards(classes, 6), shards(dict(reversed(list(classes.items()))), 6))

    def plan(self, files: dict[str, str]) -> dict[str, int]:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, text in files.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text("import XCTest\n\n" + text)
            return test_classes(root)

    def refusal(self, files: dict[str, str]) -> str:
        with self.assertRaises(SystemExit) as caught:
            self.plan(files)
        return str(caught.exception.code)

    def test_only_classes_with_tests_are_counted(self):
        self.assertEqual(self.plan({
            "Support.swift": "extension XCUIApplication {\n    func helper() {}\n}\n",
            "FlowUITests.swift": (
                "final class FlowUITests: XCTestCase {\n"
                "    func testOpens() {}\n"
                "    @MainActor func testCloses() async throws {}\n"
                "    private func open() {}\n"
                "}\n\n"
                "final class EmptyUITests: XCTestCase {\n"
                "    func helper() {}\n"
                "}\n"
            ),
        }), {"FlowUITests": 2})

    def test_a_subclass_of_a_shared_base_runs_its_own_and_inherited_tests(self):
        self.assertEqual(self.plan({
            "Base.swift": "class BaseUITestCase: XCTestCase {\n    func launch() {}\n}\n",
            "InheritedUITests.swift": (
                "final class InheritedUITests: BaseUITestCase {\n"
                "    func testOne() {}\n"
                "    func testTwo() {}\n"
                "}\n"
            ),
            "SharedUITests.swift": (
                "class SharedChecksUITests: XCTestCase {\n    func testShared() {}\n}\n"
                "final class MoreChecksUITests: SharedChecksUITests {\n    func testMore() {}\n}\n"
            ),
        }), {"InheritedUITests": 2, "SharedChecksUITests": 1, "MoreChecksUITests": 2})

    def test_tests_in_an_extension_in_another_file_count_for_their_class(self):
        self.assertEqual(self.plan({
            "SplitUITests.swift": "final class SplitUITests: XCTestCase {\n    func helper() {}\n}\n",
            "SplitUITests+More.swift": "extension SplitUITests {\n    func testInExtension() {}\n}\n",
            "PlainUITests.swift": "final class PlainUITests: XCTestCase {\n    func testPlain() {}\n}\n",
        }), {"SplitUITests": 1, "PlainUITests": 1})

    def test_classes_in_subfolders_are_read(self):
        self.assertEqual(self.plan({
            "Jobs/JobFlowUITests.swift": "final class JobFlowUITests: XCTestCase {\n    func testOpens() {}\n}\n",
        }), {"JobFlowUITests": 1})

    def test_a_test_class_whose_base_the_planner_cannot_see_is_refused(self):
        message = self.refusal({
            "ElsewhereUITests.swift": "final class ElsewhereUITests: SharedBaseCase {\n    func testOne() {}\n}\n",
        })
        self.assertIn("ElsewhereUITests inherits from SharedBaseCase", message)
        # A class named like a test class is refused even before it declares a test here.
        self.assertIn("LaterUITests inherits from SharedBaseCase", self.refusal({
            "LaterUITests.swift": "final class LaterUITests: SharedBaseCase {}\n",
        }))

    def test_tests_outside_a_test_class_are_refused(self):
        message = self.refusal({
            "Stray.swift": (
                "struct Fixture {\n    func testFixture() {}\n}\n"
                "extension XCTestCase {\n    func testEverywhere() {}\n}\n"
                "func testAtFileScope() {}\n"
                "final class Helper {\n    func testHelper() {}\n}\n"
                "final class FlowUITests: XCTestCase {\n"
                "    func testOpens() {\n        func testInside() {}\n    }\n"
                "}\n"
            ),
        })
        for expected in ("func testFixture", "extension XCTestCase declares testEverywhere",
                         "func testAtFileScope", "Helper declares tests but is not an XCTestCase",
                         "func testInside"):
            self.assertIn(expected, message)

    def test_a_nested_test_class_is_refused(self):
        message = self.refusal({
            "Nested.swift": "enum Group {\n    final class InnerUITests: XCTestCase {\n        func testOne() {}\n    }\n}\n",
        })
        self.assertIn("InnerUITests is nested", message)

    def test_a_class_declared_twice_is_refused(self):
        self.assertIn("declared twice", self.refusal({
            "A.swift": "final class TwiceUITests: XCTestCase {\n    func testA() {}\n}\n",
            "B.swift": "final class TwiceUITests: XCTestCase {\n    func testB() {}\n}\n",
        }))

    def test_type_methods_are_not_tests(self):
        self.assertEqual(self.plan({
            "FlowUITests.swift": (
                "final class FlowUITests: XCTestCase {\n"
                "    static func testFixture() -> String { \"\" }\n"
                "    override class func setUp() {}\n"
                "    func testOpens() {}\n"
                "}\n"
            ),
        }), {"FlowUITests": 1})

    def test_strings_and_comments_cannot_open_or_close_a_class(self):
        self.assertEqual(self.plan({
            "FlowUITests.swift": (
                "// final class FakeUITests: XCTestCase { func testFake() {} }\n"
                "/* nested /* block */ class AlsoFakeUITests: XCTestCase { */\n"
                "final class FlowUITests: XCTestCase {\n"
                "    let reply = #\"{\"items\":[{\"id\":\"\\#(\"}\")\"}]}\"#\n"
                "    let text = \"}} \\(\"{\" + \"}\") func testInString() {\"\n"
                "    let block = \"\"\"\n        }\n        func testInBlock() {}\n        \"\"\"\n"
                "    func testOpens() {}\n"
                "    func testCloses() {}\n"
                "}\n"
            ),
        }), {"FlowUITests": 2})

    def tablet_plan(self, files: dict[str, str]) -> dict[str, int]:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, text in files.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text("import XCTest\n\n" + text)
            return tablet_classes(root)

    def test_tablet_classes_are_those_whose_code_mentions_the_ipad_layout(self):
        self.assertEqual(self.tablet_plan({
            "Support.swift": "extension XCUIApplication {\n    var usesTabletLayout: Bool { true }\n}\n",
            "PhoneUITests.swift": "final class PhoneUITests: XCTestCase {\n    func testOpens() {}\n}\n",
            "BothUITests.swift": (
                "final class BothUITests: XCTestCase {\n"
                "    func testOpens() { if app.usesTabletLayout { return } }\n"
                "    func testCloses() {}\n"
                "}\n"
            ),
        }), {"BothUITests": 2})

    def test_a_mention_in_a_comment_or_a_string_is_not_an_ipad_path(self):
        self.assertEqual(self.tablet_plan({
            "TalkUITests.swift": (
                "final class TalkUITests: XCTestCase {\n"
                "    // usesTabletLayout is read elsewhere\n"
                "    func testOpens() { print(\"usesTabletLayout\") }\n"
                "}\n"
            ),
        }), {})

    def test_an_extension_or_a_base_class_file_gives_its_class_the_ipad_path(self):
        self.assertEqual(self.tablet_plan({
            "Base.swift": "class BaseUITestCase: XCTestCase {\n    func open() { _ = app.usesTabletLayout }\n}\n",
            "InheritedUITests.swift": "final class InheritedUITests: BaseUITestCase {\n    func testOpens() {}\n}\n",
            "SplitUITests.swift": "final class SplitUITests: XCTestCase {\n    func testOne() {}\n}\n",
            "SplitUITests+Pad.swift": (
                "extension SplitUITests {\n    func testTwo() { _ = app.usesTabletLayout }\n}\n"
            ),
            "PlainUITests.swift": "final class PlainUITests: XCTestCase {\n    func testOpens() {}\n}\n",
        }), {"InheritedUITests": 1, "SplitUITests": 2})

    def test_the_tablet_share_of_this_repository_splits_like_any_other(self):
        classes = tablet_classes()
        self.assertGreater(len(classes), 0)
        self.assertLessEqual(set(classes), set(test_classes()))
        split = shards(classes, 2)
        self.assertEqual(sorted(name for shard in split for name in shard), sorted(classes))

    def test_an_extension_of_a_base_class_gives_its_subclasses_the_ipad_path(self):
        self.assertEqual(self.tablet_plan({
            "Base.swift": "class BaseUITestCase: XCTestCase {\n    func open() {}\n}\n",
            "Base+Pad.swift": "extension BaseUITestCase {\n    func sidebar() { _ = app.usesTabletLayout }\n}\n",
            "InheritedUITests.swift": "final class InheritedUITests: BaseUITestCase {\n    func testOpens() {}\n}\n",
        }), {"InheritedUITests": 1})

    def run_main(self, *arguments: str) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = main(list(arguments))
        return code, out.getvalue(), err.getvalue()

    def test_the_tablet_flag_narrows_the_printed_share_and_the_check(self):
        tablet = tablet_classes()
        printed: list[str] = []
        for index in (1, 2):
            code, out, _ = self.run_main("--tablet", "--shards", "2", "--index", str(index))
            self.assertEqual(code, 0)
            printed += [argument.split("/")[1] for argument in out.split()]
        self.assertEqual(set(printed), set(tablet))
        code, out, _ = self.run_main("--tablet", "--shards", "2", "--check")
        self.assertEqual(code, 0)
        self.assertEqual(out.strip(), f"{len(tablet)} classes, {sum(tablet.values())} tests, 2 shards")
        # Without the flag the same commands still cover every class.
        code, out, _ = self.run_main("--shards", "6", "--check")
        self.assertEqual(code, 0)
        self.assertTrue(out.startswith(f"{len(test_classes())} classes, "))

    def test_no_class_with_an_ipad_path_is_an_error_not_an_empty_run(self):
        with mock.patch.object(ui_test_shards, "tablet_classes", return_value={}):
            code, out, err = self.run_main("--tablet", "--shards", "2", "--index", "1")
        self.assertEqual(code, 1)
        self.assertEqual(out, "")
        self.assertIn("usesTabletLayout", err)

    def test_mask_keeps_offsets_and_lines(self):
        source = 'let a = "x\\"y" // }\nlet b = #"{"#\n'
        masked = _mask(source)
        self.assertEqual(len(masked), len(source))
        self.assertEqual(masked.count("\n"), source.count("\n"))
        self.assertNotIn("{", masked)
        self.assertNotIn("}", masked)


def plan_split(names: dict[str, list[str]], rows, device: str, count: int):
    """The planner's split as main() makes it: lists of units per shard."""
    weights = class_weights({name: len(tests) for name, tests in names.items()}, rows, device)
    planned = units(names, weights.seconds, count)
    by_name = {unit.name: unit for unit in planned}
    return [[by_name[name] for name in shard]
            for shard in shards({unit.name: unit.seconds for unit in planned}, count)]


def toy_class(name: str, tests: list[str]) -> str:
    body = "".join(f"    func {test}() {{}}\n" for test in tests)
    return f"final class {name}: XCTestCase {{\n{body}}}\n"


class WeightedShardTests(unittest.TestCase):
    """The split by measured seconds (BYR-1897). Each test pins a rule, not today's seconds."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def toy(self, classes: dict[str, list[str]], weights: str | None) -> None:
        """A toy UI test folder and weights file for main(). weights None leaves no file."""
        tests = self.root / "ThorbisUITests"
        tests.mkdir()
        for name, names in classes.items():
            (tests / f"{name}.swift").write_text("import XCTest\n\n" + toy_class(name, names))
        self.weights = self.root / "ui_test_weights.tsv"
        if weights is not None:
            self.weights.write_text(weights)
        for name, value in (("UI_TESTS", tests), ("WEIGHTS", self.weights)):
            patcher = mock.patch.object(ui_test_shards, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def weights_file(self, text: str) -> Path:
        path = self.root / "weights.tsv"
        path.write_text(text, encoding="utf-8")
        return path

    def run_main(self, *arguments: str) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = main(list(arguments))
        return code, out.getvalue(), err.getvalue()

    def assert_covers(self, names: dict[str, list[str]], split) -> None:
        seen = Counter((unit.cls, test) for shard in split for unit in shard for test in unit.tests)
        expected = {(name, test) for name, tests in names.items() for test in tests}
        self.assertEqual(set(seen), expected)
        self.assertEqual([pair for pair, times in seen.items() if times > 1], [])
        self.assertEqual([number for number, shard in enumerate(split, start=1) if not shard], [])

    # 1. Real tree and real file: every test in exactly one shard, no shard empty.
    def test_every_test_of_this_repository_lands_in_exactly_one_shard(self):
        rows = read_weights(WEIGHTS)
        for device, names in (("iPhone", test_names()), ("iPad", tablet_names())):
            self.assertGreater(len(names), 0)
            for count in (1, 2, 4, 6, 8):
                with self.subTest(device=device, shards=count):
                    split = plan_split(names, rows, device, count)
                    self.assertEqual(len(split), count)
                    self.assert_covers(names, split)

    # 2. Real file: the guard's two commands pass with no stale row.
    def test_the_guard_passes_on_this_repository(self):
        for arguments, count in ((("--shards", "4", "--check"), 4),
                                 (("--tablet", "--shards", "1", "--check"), 1)):
            with self.subTest(arguments=arguments):
                code, out, err = self.run_main(*arguments)
                self.assertEqual(code, 0, err)
                self.assertRegex(out.strip(), rf"^\d+ classes, \d+ tests, {count} shards$")
                self.assertNotIn("names no UI test class", err)

    # 3. The workflow's matrices and the guard's --check lines agree.
    def test_the_workflow_matrices_match_the_guard_and_fit_five_macos_jobs(self):
        workflow = (ui_test_shards.ROOT / ".github" / "workflows" / "ios.yml").read_text(encoding="utf-8")
        lines = workflow.splitlines()

        def matrix(job: str) -> int:
            start = lines.index(f"  {job}:")
            for line in lines[start + 1:]:
                if re.match(r"^  \S", line):
                    break
                found = re.match(r"^\s+shard: \[([^\]]*)\]\s*$", line)
                if found:
                    return len([entry for entry in found.group(1).split(",") if entry.strip()])
            self.fail(f"no shard: [...] list in job {job}")

        checks = re.findall(r"ui_test_shards\.py (--tablet )?--shards (\d+) --check", workflow)
        guard = {bool(tablet): int(count) for tablet, count in checks}
        self.assertEqual(len(checks), 2, checks)
        phone, pad = matrix("ui"), matrix("ui-ipad")
        self.assertEqual(phone, guard[False], "the ui matrix and the guard's --shards differ")
        self.assertEqual(pad, guard[True], "the ui-ipad matrix and the guard's --tablet --shards differ")
        self.assertLessEqual(phone + pad, 5,
                             "BYR-1897: the iPhone and iPad UI jobs must fit the five macOS jobs "
                             "that run at once")

    # 4. Scale, fallback and no-row rules.
    def test_a_row_scales_with_todays_test_count(self):
        rows = read_weights(self.weights_file(HEADER + "iPhone\tScaleUITests\t10\t100\n"))
        self.assertEqual(class_weights({"ScaleUITests": 12}, rows, "iPhone").seconds, {"ScaleUITests": 120})
        self.assertEqual(class_weights({"ScaleUITests": 10}, rows, "iPhone").seconds, {"ScaleUITests": 100})
        # Half a second rounds up: 7 tests at 100 s per 10 tests is 70; 1 test of 3 s per 2 is 2.
        rows = read_weights(self.weights_file(HEADER + "iPhone\tHalfUITests\t2\t3\n"))
        self.assertEqual(class_weights({"HalfUITests": 1}, rows, "iPhone").seconds, {"HalfUITests": 2})

    def test_a_class_with_no_row_weighs_the_median_rate_of_the_live_rows(self):
        rows = read_weights(self.weights_file(HEADER + "".join([
            "iPad\tPadOnlyUITests\t1\t900\n",       # another device: no part in the rate
            "iPhone\tAUITests\t10\t100\n",          # 10000 ms per test
            "iPhone\tBUITests\t10\t200\n",          # 20000
            "iPhone\tCUITests\t4\t120\n",           # 30000
            "iPhone\tDUITests\t10\t400\n",          # 40000
            "iPhone\tGoneUITests\t1\t999\n",        # stale: no part in the rate
        ])))
        counts = {"AUITests": 10, "BUITests": 10, "CUITests": 4, "DUITests": 10, "NewUITests": 3}
        weights = class_weights(counts, rows, "iPhone")
        self.assertEqual(weights.rate, 20000)  # median_low of the four live rates
        self.assertEqual(weights.seconds["NewUITests"], (3 * 20000 + 500) // 1000)
        self.assertEqual(weights.unmeasured, ["NewUITests"])
        self.assertEqual([row.name for row in weights.stale], ["GoneUITests"])
        # Half a second rounds up: one test at 1500 ms is 2 s, not 1.
        rows = read_weights(self.weights_file(HEADER + "iPhone\tAUITests\t2\t3\n"))
        weights = class_weights({"AUITests": 2, "NewUITests": 1}, rows, "iPhone")
        self.assertEqual(weights.rate, 1500)
        self.assertEqual(weights.seconds["NewUITests"], 2)

    def test_with_no_live_rows_a_class_weighs_thirty_seconds_a_test(self):
        rows = read_weights(self.weights_file(HEADER + "iPad\tPadUITests\t1\t5\n"))
        weights = class_weights({"OneUITests": 7, "TwoUITests": 1}, rows, "iPhone")
        self.assertEqual(weights.rate, 30000)
        self.assertEqual(weights.seconds, {"OneUITests": 210, "TwoUITests": 30})

    # 5. The cut.
    def test_a_class_heavier_than_the_share_is_cut_round_robin_by_name(self):
        big = [f"test{number:02d}" for number in range(10)]
        names = {"BigUITests": list(reversed(big)), "AUITests": ["testA1", "testA2"],
                 "BUITests": ["testB1", "testB2"]}
        rows = read_weights(self.weights_file(HEADER + "iPhone\tAUITests\t2\t50\n"
                                              "iPhone\tBUITests\t2\t50\n"
                                              "iPhone\tBigUITests\t10\t900\n"))
        for count in (2, 3):
            with self.subTest(shards=count):
                share = math.ceil(1000 / count)
                planned = units(names, class_weights({n: len(t) for n, t in names.items()}, rows,
                                                     "iPhone").seconds, count)
                pieces = [unit for unit in planned if unit.cls == "BigUITests"]
                self.assertEqual(len(pieces), math.ceil(900 / share))
                for number, unit in enumerate(pieces, start=1):
                    self.assertEqual(unit.name, f"BigUITests/{number}")
                    self.assertEqual(list(unit.tests), big[number - 1::len(pieces)])
                    self.assertEqual(unit.seconds, (2 * 900 * len(unit.tests) + 10) // 20)
                self.assertEqual([unit.name for unit in planned if unit.cls != "BigUITests"],
                                 ["AUITests", "BUITests"])
                self.assert_covers(names, plan_split(names, rows, "iPhone", count))
        # A piece's seconds round half up: 5 s over 3 tests in pieces of 2 and 1 is 3 and 2, not 3 and 1.
        planned = units({"CUITests": ["t1", "t2", "t3"], "DUITests": ["d1"]},
                        {"CUITests": 5, "DUITests": 1}, 2)
        self.assertEqual([(unit.name, unit.tests, unit.seconds) for unit in planned],
                         [("CUITests/1", ("t1", "t3"), 3), ("CUITests/2", ("t2",), 2),
                          ("DUITests", ("d1",), 1)])

    def test_the_share_is_the_total_over_the_shards_rounded_up_and_a_class_at_the_share_stays_whole(self):
        def names_of(rows: str, tests: dict[str, int], count: int) -> list[str]:
            names = {name: [f"test{number}" for number in range(size)] for name, size in tests.items()}
            seconds = class_weights(tests, read_weights(self.weights_file(HEADER + rows)), "iPhone").seconds
            return [unit.name for unit in units(names, seconds, count)]

        # Total 100 over 2 shards: the share is 50, and a class of exactly 50 s is not cut.
        self.assertEqual(names_of("iPhone\tAUITests\t2\t50\niPhone\tBUITests\t2\t50\n",
                                  {"AUITests": 2, "BUITests": 2}, 2), ["AUITests", "BUITests"])
        # Total 10 over 3 shards: the share is 4 (rounded up, not 3), so the 4 s class stays whole.
        self.assertEqual(names_of("iPhone\tAUITests\t2\t4\niPhone\tBUITests\t1\t3\n"
                                  "iPhone\tCUITests\t1\t3\n",
                                  {"AUITests": 2, "BUITests": 1, "CUITests": 1}, 3),
                         ["AUITests", "BUITests", "CUITests"])
        # Total 10 over 2 shards: the share is 5 (not 6), so the 6 s class is cut in two.
        self.assertEqual(names_of("iPhone\tAUITests\t2\t6\niPhone\tBUITests\t1\t4\n",
                                  {"AUITests": 2, "BUITests": 1}, 2),
                         ["AUITests/1", "AUITests/2", "BUITests"])

    def test_index_prints_class_words_for_a_whole_class_and_test_words_for_a_piece(self):
        big = [f"test{number:02d}" for number in range(10)]
        self.toy({"BigUITests": big, "AUITests": ["testA1", "testA2"], "BUITests": ["testB1", "testB2"]},
                 HEADER + "iPhone\tAUITests\t2\t50\niPhone\tBUITests\t2\t50\n"
                          "iPhone\tBigUITests\t10\t900\n")
        code, out, err = self.run_main("--shards", "2", "--index", "1")
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(out.split(), ["-only-testing:ThorbisUITests/AUITests"]
                         + [f"-only-testing:ThorbisUITests/BigUITests/{test}" for test in big[0::2]])
        code, out, _ = self.run_main("--shards", "2", "--index", "2")
        self.assertEqual(out.split(), ["-only-testing:ThorbisUITests/BUITests"]
                         + [f"-only-testing:ThorbisUITests/BigUITests/{test}" for test in big[1::2]])
        code, out, _ = self.run_main("--shards", "2", "--list")
        self.assertEqual(code, 0)
        self.assertIn("  BigUITests/1 (5 of 10 tests, 450 s)", out.splitlines())
        self.assertIn("  AUITests (2 tests, 50 s)", out.splitlines())
        self.assertRegex(out.splitlines()[0], r"^shard 1: 500 s planned \(8\.3 min\), 7 tests$")
        # One shard: its share is the total, so nothing is cut.
        code, out, _ = self.run_main("--shards", "1", "--index", "1")
        self.assertEqual(out.split(), [f"-only-testing:ThorbisUITests/{name}"
                                       for name in ("AUITests", "BUITests", "BigUITests")])
        code, out, err = self.run_main("--shards", "2", "--check")
        self.assertEqual((code, out.strip(), err), (0, "3 classes, 14 tests, 2 shards", ""))

    def test_a_one_test_class_over_the_share_is_not_cut_into_an_empty_piece(self):
        names = {"LoneUITests": ["testOnly"], "AUITests": ["testA"]}
        rows = read_weights(self.weights_file(HEADER + "iPhone\tAUITests\t1\t10\n"
                                              "iPhone\tLoneUITests\t1\t1000\n"))
        planned = units(names, class_weights({"LoneUITests": 1, "AUITests": 1}, rows, "iPhone").seconds, 2)
        self.assertEqual([(unit.name, unit.tests) for unit in planned],
                         [("AUITests", ("testA",)), ("LoneUITests", ("testOnly",))])
        self.assertTrue(all(unit.tests for unit in planned))

    # 6. Ties and order.
    def test_equal_weights_go_by_name_then_lowest_shard_whatever_the_order(self):
        names = {name: ["testOne", "testTwo"] for name in ("ZUITests", "XUITests", "YUITests")}
        lines = [f"iPhone\t{name}\t2\t100\n" for name in sorted(names)]
        rows = read_weights(self.weights_file(HEADER + "".join(lines)))
        split = plan_split(names, rows, "iPhone", 2)
        self.assertEqual([[unit.name for unit in shard] for shard in split],
                         [["XUITests", "ZUITests"], ["YUITests"]])
        reversed_rows = read_weights(self.weights_file(HEADER + "".join(reversed(lines))))
        reversed_names = dict(reversed(list(names.items())))
        for count in (1, 2, 3):
            self.assertEqual(plan_split(names, rows, "iPhone", count),
                             plan_split(reversed_names, reversed_rows, "iPhone", count))

    # 7. Refusals, each naming its line.
    def test_a_weights_file_it_cannot_read_is_refused_with_its_line(self):
        comment = "# a comment\n"
        cases = [
            (comment + "device\tclass\ttests\n", 2, "header"),
            (comment + HEADER + "iPhone\tAUITests\t10\n", 3, "4 tab-separated fields"),
            (comment + HEADER + "iPhone AUITests 10 100\n", 3, "4 tab-separated fields"),
            (HEADER + "iPhone\tAUITests\t\uff11\t100\n", 2, "tests '\uff11'"),
            (HEADER + "iPhone\tAUITests\t10\t\uff11\n", 2, "seconds '\uff11'"),
            (comment + HEADER + "iPod\tAUITests\t10\t100\n", 3, "iPod"),
            (comment + HEADER + "iPhone\t9UITests\t10\t100\n", 3, "Swift type name"),
            (comment + HEADER + "iPhone\tA-UITests\t10\t100\n", 3, "Swift type name"),
            (HEADER + "iPhone\tAUITests\t0\t100\n", 2, "tests '0'"),
            (HEADER + "iPhone\tAUITests\t1.5\t100\n", 2, "tests '1.5'"),
            (HEADER + "iPhone\tAUITests\t-2\t100\n", 2, "tests '-2'"),
            (HEADER + "iPhone\tAUITests\t10\t0\n", 2, "seconds '0'"),
            (HEADER + "iPhone\tAUITests\t10\t1.5\n", 2, "seconds '1.5'"),
            (HEADER + "iPhone\tAUITests\t10\t-2\n", 2, "seconds '-2'"),
            (HEADER + "iPhone\tAUITests\t10\t100\niPad\tAUITests\t10\t100\n"
             "iPhone\tAUITests\t5\t50\n", 4, "repeats the row on line 2"),
        ]
        for text, line, words in cases:
            with self.subTest(words=words, text=text):
                path = self.weights_file(text)
                with self.assertRaises(SystemExit) as caught:
                    read_weights(path)
                message = str(caught.exception.code)
                self.assertIn(f"{path}:{line}: ", message)
                self.assertIn(words, message)
        missing = self.root / "nowhere.tsv"
        with self.assertRaises(SystemExit) as caught:
            read_weights(missing)
        self.assertIn(f"{missing}: ", str(caught.exception.code))
        self.assertIn("missing", str(caught.exception.code))
        # A comment line after the header is still a comment, not a row.
        rows = read_weights(self.weights_file(HEADER + "# note\n" + "iPhone\tAUITests\t10\t100\n"))
        self.assertEqual([(row.line, row.device, row.name, row.tests, row.seconds) for row in rows],
                         [(3, "iPhone", "AUITests", 10, 100)])

    def test_every_mode_refuses_a_broken_weights_file(self):
        self.toy({"AUITests": ["testA"]}, HEADER + "iPhone\tAUITests\tten\t100\n")
        for arguments in (("--index", "1"), ("--list",), ("--check",)):
            with self.subTest(arguments=arguments):
                with self.assertRaises(SystemExit) as caught:
                    self.run_main("--shards", "1", *arguments)
                self.assertIn(f"{self.weights}:2: ", str(caught.exception.code))

    # 8. Stale rows, missing rows and long shards.
    def test_a_stale_row_fails_the_check_but_not_the_split(self):
        self.toy({"AUITests": ["testA"], "BUITests": ["testB"]},
                 HEADER + "iPad\tGonePadUITests\t1\t10\n"
                          "iPhone\tAUITests\t1\t10\niPhone\tBUITests\t1\t10\n"
                          "iPhone\tGoneUITests\t1\t10\n")
        code, out, err = self.run_main("--shards", "2", "--check")
        self.assertEqual((code, out), (1, ""))
        self.assertIn(f"{self.weights}:5: iPhone row GoneUITests names no UI test class; "
                      f"rename or delete the row", err)
        self.assertNotIn("GonePadUITests", err)  # the iPad rows are the tablet check's
        for arguments in (("--index", "1"), ("--list",)):
            with self.subTest(arguments=arguments):
                code, out, err = self.run_main("--shards", "2", *arguments)
                self.assertEqual(code, 0)
                self.assertTrue(out.strip())
                self.assertEqual(len(err.strip().splitlines()), 1)
                self.assertIn(f"{self.weights}:5: iPhone row GoneUITests", err)

    def test_an_ipad_row_for_a_class_with_no_ipad_path_fails_the_tablet_check_but_not_the_split(self):
        self.toy({"PadUITests": ["testP"], "PhoneUITests": ["testQ"]},
                 HEADER + "iPad\tPadUITests\t1\t10\niPad\tPhoneUITests\t1\t10\n"
                          "iPad\tGonePadUITests\t1\t10\n")
        (self.root / "ThorbisUITests" / "PadUITests.swift").write_text(
            "import XCTest\n\nfinal class PadUITests: XCTestCase {\n"
            "    func testP() { _ = app.usesTabletLayout }\n}\n")
        lines = [f"{self.weights}:3: iPad row PhoneUITests names a class with no iPad path; delete the row",
                 f"{self.weights}:4: iPad row GonePadUITests names no UI test class; rename or delete the row"]
        code, out, err = self.run_main("--tablet", "--shards", "1", "--check")
        self.assertEqual((code, out), (1, ""))
        self.assertEqual(err.splitlines(), lines)
        for arguments in (("--index", "1"), ("--list",)):
            with self.subTest(arguments=arguments):
                code, out, err = self.run_main("--tablet", "--shards", "1", *arguments)
                self.assertEqual(code, 0)
                self.assertTrue(out.strip())
                self.assertEqual(err.splitlines(),
                                 [f"{line}. Ignored here; --check fails on it." for line in lines])

    def test_check_fails_and_names_a_missing_a_repeated_and_an_empty_shard(self):
        self.toy({"AUITests": ["testA"], "BUITests": ["testB"]},
                 HEADER + "iPhone\tAUITests\t1\t10\niPhone\tBUITests\t1\t10\n")
        # Two classes in three shards: the third shard is empty.
        code, out, err = self.run_main("--shards", "3", "--check")
        self.assertEqual((code, out), (1, ""))
        self.assertIn("empty shards: [3]", err)
        real_units = ui_test_shards.units
        # A plan that drops the last unit leaves its test out.
        with mock.patch.object(ui_test_shards, "units",
                               side_effect=lambda n, s, c: real_units(n, s, c)[:-1]):
            code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out), (1, ""))
        self.assertIn("missing: ['BUITests/testB'] repeated: [] empty shards: []", err)

        # A plan that holds the first unit twice, under a second name, runs its test twice.
        def twice(n, s, c):
            real = real_units(n, s, c)
            return real + [dataclasses.replace(real[0], name="AUITests/9", piece=9)]

        with mock.patch.object(ui_test_shards, "units", side_effect=twice):
            code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out), (1, ""))
        self.assertIn("missing: [] repeated: ['AUITests/testA'] empty shards: []", err)

    def test_a_class_with_no_row_and_a_long_shard_only_warn(self):
        self.toy({"AUITests": ["testA"], "NewUITests": ["testN1", "testN2"]},
                 HEADER + f"iPhone\tAUITests\t1\t{ui_test_shards.LONG_SHARD_S + 1}\n")
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual(code, 0)
        self.assertEqual(out.strip(), "2 classes, 3 tests, 1 shards")
        warnings = [line for line in err.splitlines() if line.startswith("::warning::")]
        self.assertEqual(len(warnings), 2, err)
        self.assertTrue(any("NewUITests" in line and "no iPhone row" in line for line in warnings))
        # The new class weighs two tests at the only live rate, so it is the shard's largest part.
        self.assertTrue(any("shard 1 of 1" in line and f"NewUITests ({2 * (ui_test_shards.LONG_SHARD_S + 1)} s)"
                            in line for line in warnings), err)
        code, out, err = self.run_main("--shards", "1", "--index", "1")
        self.assertEqual((code, err), (0, ""))

    def test_the_missing_row_warning_names_the_median_or_the_default_rate(self):
        self.toy({"AUITests": ["testA"], "NewUITests": ["testN"]}, HEADER + "iPhone\tAUITests\t1\t10\n")
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual(code, 0, err)
        self.assertEqual(err.splitlines(), [
            f"::warning::NewUITests (1 tests) has no iPhone row in {self.weights}; it is planned at 10 s "
            f"(10000 ms per test, the median of the measured classes). Add its row after a green run "
            f"(README.md, Shard weights)."])
        # With no live row the rate is the default, not a median.
        self.weights.write_text(HEADER)
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual(code, 0, err)
        default = ui_test_shards.DEFAULT_MS_PER_TEST
        self.assertEqual(err.splitlines(), [
            f"::warning::{name} (1 tests) has no iPhone row in {self.weights}; it is planned at "
            f"{(default + 500) // 1000} s (the default {default} ms per test). Add its row after a "
            f"green run (README.md, Shard weights)." for name in ("AUITests", "NewUITests")])

    def test_a_shard_planned_at_the_limit_does_not_warn_and_one_second_over_does(self):
        self.toy({"AUITests": ["testA"]}, HEADER + f"iPhone\tAUITests\t1\t{ui_test_shards.LONG_SHARD_S}\n")
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out.strip()), (0, "1 classes, 1 tests, 1 shards"))
        self.assertNotIn("::warning::", err)
        self.weights.write_text(HEADER + f"iPhone\tAUITests\t1\t{ui_test_shards.LONG_SHARD_S + 1}\n")
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out.strip()), (0, "1 classes, 1 tests, 1 shards"))
        warnings = [line for line in err.splitlines() if line.startswith("::warning::")]
        self.assertEqual(len(warnings), 1, err)
        self.assertIn("shard 1 of 1", warnings[0])

    # 9. With no rows, the split equals the count split when no class is over the share.
    def test_with_no_rows_the_split_is_the_count_split(self):
        rows = read_weights(self.weights_file("# no rows yet\n" + HEADER))
        self.assertEqual(rows, [])
        toy = {"AUITests": ["t1", "t2", "t3"], "BUITests": ["t1", "t2"], "CUITests": ["t1", "t2"],
               "DUITests": ["t1"], "EUITests": ["t1"]}
        cases = [(toy, 2), (toy, 3), (test_names(), 4)]
        for names, count in cases:
            with self.subTest(classes=len(names), shards=count):
                counts = {name: len(tests) for name, tests in names.items()}
                seconds = class_weights(counts, rows, "iPhone").seconds
                share = (sum(seconds.values()) + count - 1) // count
                split = plan_split(names, rows, "iPhone", count)
                if max(seconds.values()) <= share:
                    self.assertEqual([[unit.name for unit in shard] for shard in split],
                                     shards(counts, count))
                self.assert_covers(names, split)
        # The toy cases always meet the condition, so the comparison ran at least there.
        counts = {name: len(tests) for name, tests in toy.items()}
        self.assertLessEqual(max(counts.values()) * 30, (sum(counts.values()) * 30 + 2) // 3)

    # 10. Rules no test above reaches on its own.
    def test_an_ipad_row_for_a_class_with_no_ipad_path_alone_fails_the_tablet_check(self):
        # The only problem in the file: no gone class beside it to fail the check instead.
        self.toy({"PadUITests": ["testP"], "PhoneUITests": ["testQ"]},
                 HEADER + "iPad\tPadUITests\t1\t10\niPad\tPhoneUITests\t1\t10\n")
        (self.root / "ThorbisUITests" / "PadUITests.swift").write_text(
            "import XCTest\n\nfinal class PadUITests: XCTestCase {\n"
            "    func testP() { _ = app.usesTabletLayout }\n}\n")
        line = f"{self.weights}:3: iPad row PhoneUITests names a class with no iPad path; delete the row"
        code, out, err = self.run_main("--tablet", "--shards", "1", "--check")
        self.assertEqual((code, out, err.splitlines()), (1, "", [line]))
        code, out, err = self.run_main("--tablet", "--shards", "1", "--index", "1")
        self.assertEqual((code, out.split(), err.splitlines()),
                         (0, ["-only-testing:ThorbisUITests/PadUITests"],
                          [f"{line}. Ignored here; --check fails on it."]))

    def test_a_class_of_exactly_k_shares_is_cut_into_k_pieces(self):
        # ceil(w / T) pieces: w = 2T gives 2 pieces and w = 3T gives 3, never one more.
        for size, seconds, count, k in ((4, 200, 3, 2), (6, 300, 4, 3)):
            with self.subTest(tests=size, seconds=seconds, shards=count):
                names = {"AUITests": [f"test{number}" for number in range(size)], "BUITests": ["testB"]}
                rows = read_weights(self.weights_file(HEADER + f"iPhone\tAUITests\t{size}\t{seconds}\n"
                                                               "iPhone\tBUITests\t1\t100\n"))
                weights = class_weights({name: len(tests) for name, tests in names.items()}, rows,
                                        "iPhone").seconds
                share = (sum(weights.values()) + count - 1) // count
                self.assertEqual((share, weights["AUITests"]), (100, k * 100))
                pieces = [unit for unit in units(names, weights, count) if unit.cls == "AUITests"]
                self.assertEqual(len(pieces), math.ceil(weights["AUITests"] / share))
                self.assertEqual([unit.name for unit in pieces], [f"AUITests/{p}" for p in range(1, k + 1)])
                self.assertEqual([unit.seconds for unit in pieces], [share] * k)
                split = plan_split(names, rows, "iPhone", count)
                self.assertEqual([sum(unit.seconds for unit in shard) for shard in split], [share] * count)
                self.assert_covers(names, split)

    def test_the_fallback_rate_is_rounded_down_to_whole_milliseconds(self):
        self.toy({"AUITests": ["testA1", "testA2", "testA3"], "NewUITests": ["testN1", "testN2", "testN3"]},
                 HEADER + "iPhone\tAUITests\t3\t20\n")

        def warning(seconds: int, rate: int) -> list[str]:
            return [f"::warning::NewUITests (3 tests) has no iPhone row in {self.weights}; it is planned "
                    f"at {seconds} s ({rate} ms per test, the median of the measured classes). Add its "
                    f"row after a green run (README.md, Shard weights)."]

        # 20 s over 3 tests is 6666.67 ms a test: the rate is 6666, not 6667.
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, err.splitlines()), (0, warning((3 * 6666 + 500) // 1000, 6666)))
        # 1 s over 6 tests is 166.67 ms a test: 166, so three new tests weigh 0 s (167 would give 1 s).
        self.weights.write_text(HEADER + "iPhone\tAUITests\t6\t1\n")
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, err.splitlines()), (0, warning(0, 166)))
        code, out, err = self.run_main("--shards", "1", "--list")
        self.assertIn("  NewUITests (3 tests, 0 s)", out.splitlines())

    def test_a_row_with_more_than_four_fields_is_refused_with_its_line(self):
        for extra, fields in (("\tnote", 5), ("\tnote\tmore", 6), ("\t", 5)):
            with self.subTest(fields=fields, extra=extra):
                path = self.weights_file("# a comment\n" + HEADER + "iPhone\tAUITests\t10\t100\n"
                                         f"iPhone\tBUITests\t10\t100{extra}\n")
                with self.assertRaises(SystemExit) as caught:
                    read_weights(path)
                self.assertEqual(str(caught.exception.code),
                                 f"{path}:4: a row has 4 tab-separated fields (device, class, tests, "
                                 f"seconds); this one has {fields}")
        # The same refusal in every mode of main(), not a traceback.
        self.toy({"AUITests": ["testA"]}, HEADER + "iPhone\tAUITests\t1\t10\tnote\n")
        for arguments in (("--index", "1"), ("--list",), ("--check",)):
            with self.subTest(arguments=arguments):
                with self.assertRaises(SystemExit) as caught:
                    self.run_main("--shards", "1", *arguments)
                self.assertIn(f"{self.weights}:2: a row has 4 tab-separated fields",
                              str(caught.exception.code))

    def test_any_line_that_starts_with_a_hash_is_a_comment(self):
        # No space is needed after the hash, before the header or between rows.
        text = "#x\n#\n" + HEADER + "iPhone\tAUITests\t10\t100\n#y\n#\tz\niPhone\tBUITests\t1\t5\n"
        rows = read_weights(self.weights_file(text))
        self.assertEqual([(row.line, row.name, row.tests, row.seconds) for row in rows],
                         [(4, "AUITests", 10, 100), (7, "BUITests", 1, 5)])
        self.toy({"AUITests": ["testA"]}, "#x\n" + HEADER + "#y\niPhone\tAUITests\t1\t10\n")
        self.assertEqual(self.run_main("--shards", "1", "--check"),
                         (0, "1 classes, 1 tests, 1 shards\n", ""))

    def test_classes_that_all_plan_at_zero_seconds_split_without_a_crash(self):
        # A row's seconds are at least 1, but 1 s for 100 tests scales to 0 s for 1 test today,
        # so the total and the share are 0.
        self.toy({"AUITests": ["testA"], "BUITests": ["testB"]},
                 HEADER + "iPhone\tAUITests\t100\t1\niPhone\tBUITests\t100\t1\n")
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out.strip(), err), (0, "2 classes, 2 tests, 1 shards", ""))
        code, out, err = self.run_main("--shards", "1", "--list")
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(out.splitlines(), ["shard 1: 0 s planned (0.0 min), 2 tests",
                                            "  AUITests (1 tests, 0 s)", "  BUITests (1 tests, 0 s)"])
        # Two shards: nothing is cut, and every test is still in exactly one shard.
        words = []
        for index in ("1", "2"):
            code, out, err = self.run_main("--shards", "2", "--index", index)
            self.assertEqual((code, err), (0, ""))
            words += out.split()
        self.assertEqual(sorted(words), ["-only-testing:ThorbisUITests/AUITests",
                                         "-only-testing:ThorbisUITests/BUITests"])
        # Equal weights go to the lowest shard (the split rule), so both land in shard 1 and the
        # check names shard 2 as empty instead of passing.
        code, out, err = self.run_main("--shards", "2", "--check")
        self.assertEqual((code, out, err.splitlines()),
                         (1, "", ["missing: [] repeated: [] empty shards: [2]"]))

    def test_a_class_that_overrides_an_inherited_test_counts_as_test_classes_counts_it(self):
        self.toy({}, HEADER + "iPhone\tBaseUITests\t1\t10\niPhone\tSubUITests\t2\t20\n")
        folder = self.root / "ThorbisUITests"
        (folder / "BaseUITests.swift").write_text(
            "import XCTest\n\nclass BaseUITests: XCTestCase {\n    func testA() {}\n}\n")
        (folder / "SubUITests.swift").write_text(
            "import XCTest\n\nfinal class SubUITests: BaseUITests {\n"
            "    override func testA() {}\n    func testB() {}\n}\n")
        # A class's list holds its own tests, then its base's, so the overridden name comes twice.
        self.assertEqual(test_names(folder),
                         {"BaseUITests": ["testA"], "SubUITests": ["testA", "testB", "testA"]})
        self.assertEqual(test_classes(folder), {"BaseUITests": 1, "SubUITests": 3})
        # --check prints the classes and the sum of test_classes, as before BYR-1897: 4, not the
        # 3 distinct (class, test) pairs.
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out, err), (0, "2 classes, 4 tests, 1 shards\n", ""))
        # Each class still runs once, by its class word.
        code, out, err = self.run_main("--shards", "1", "--index", "1")
        self.assertEqual((code, out.split(), err), (0, ["-only-testing:ThorbisUITests/BaseUITests",
                                                        "-only-testing:ThorbisUITests/SubUITests"], ""))

    # 11. More rules no test above reaches on its own.
    def usage_error(self, *arguments: str) -> str:
        """The last stderr line of a main() call that must stop as a usage error (exit 2)."""
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            with self.assertRaises(SystemExit) as caught:
                main(list(arguments))
        self.assertEqual((caught.exception.code, out.getvalue()), (2, ""))
        return err.getvalue().splitlines()[-1]

    def test_a_weights_file_with_no_header_line_is_refused(self):
        message = ": no header line; the first line that is not a comment must be " \
                  "device<tab>class<tab>tests<tab>seconds"
        for text in ("", "# only a comment\n", "#a\n#b\n"):
            with self.subTest(text=text):
                path = self.weights_file(text)
                with self.assertRaises(SystemExit) as caught:
                    read_weights(path)
                self.assertEqual(str(caught.exception.code), f"{path}{message}")
        # Every mode stops on it; none plans the classes at the default rate.
        self.toy({"AUITests": ["testA"]}, "# only a comment\n")
        for arguments in (("--index", "1"), ("--list",), ("--check",)):
            with self.subTest(arguments=arguments):
                with self.assertRaises(SystemExit) as caught:
                    self.run_main("--shards", "1", *arguments)
                self.assertEqual(str(caught.exception.code), f"{self.weights}{message}")

    def test_a_header_with_anything_after_seconds_is_refused(self):
        for comment, tail in (("", "\textra"), ("# a comment\n", "\textra"), ("", "\t"), ("", " ")):
            with self.subTest(comment=comment, tail=tail):
                path = self.weights_file(comment + HEADER.rstrip("\n") + tail + "\n"
                                         "iPhone\tAUITests\t1\t10\n")
                with self.assertRaises(SystemExit) as caught:
                    read_weights(path)
                line = 2 if comment else 1
                self.assertEqual(str(caught.exception.code),
                                 f"{path}:{line}: the header must be exactly "
                                 f"device<tab>class<tab>tests<tab>seconds")

    def test_a_class_name_with_a_dot_is_refused(self):
        for name in ("A.BUITests", "AUITests.", "ThorbisUITests.AUITests"):
            with self.subTest(name=name):
                path = self.weights_file(HEADER + "iPhone\tAUITests\t1\t10\n"
                                                  f"iPhone\t{name}\t1\t10\n")
                with self.assertRaises(SystemExit) as caught:
                    read_weights(path)
                self.assertEqual(str(caught.exception.code),
                                 f"{path}:3: class {name!r} is not a Swift type name")

    def test_list_prints_a_whole_class_with_the_count_test_classes_gives(self):
        # The override toy of the test above: SubUITests counts 3 (testA twice), 2 unique names.
        self.toy({}, HEADER + "iPhone\tBaseUITests\t1\t10\niPhone\tSubUITests\t2\t20\n")
        folder = self.root / "ThorbisUITests"
        (folder / "BaseUITests.swift").write_text(
            "import XCTest\n\nclass BaseUITests: XCTestCase {\n    func testA() {}\n}\n")
        (folder / "SubUITests.swift").write_text(
            "import XCTest\n\nfinal class SubUITests: BaseUITests {\n"
            "    override func testA() {}\n    func testB() {}\n}\n")
        self.assertEqual(test_classes(folder)["SubUITests"], 3)
        # n = 3 for SubUITests: (2 * 20 * 3 + 2) // 4 = 30 s; the shard has 40 s, 4 tests.
        code, out, err = self.run_main("--shards", "1", "--list")
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(out.splitlines(), ["shard 1: 40 s planned (0.7 min), 4 tests",
                                            "  BaseUITests (1 tests, 10 s)",
                                            "  SubUITests (3 tests, 30 s)"])

    def test_list_minutes_round_half_up(self):
        self.toy({"AUITests": ["testA"]}, HEADER + "iPhone\tAUITests\t1\t100\n")
        # 100 s is 1.67 min: 1.7. 9 s is 0.15 min: 0.2. 8 s is 0.133 min: 0.1. 3 s is 0.05: 0.1.
        for seconds, minutes in ((100, "1.7"), (9, "0.2"), (8, "0.1"), (3, "0.1"), (2, "0.0"),
                                 (60, "1.0")):
            with self.subTest(seconds=seconds):
                self.weights.write_text(HEADER + f"iPhone\tAUITests\t1\t{seconds}\n")
                code, out, err = self.run_main("--shards", "1", "--list")
                self.assertEqual((code, err), (0, ""))
                self.assertEqual(out.splitlines()[0],
                                 f"shard 1: {seconds} s planned ({minutes} min), 1 tests")

    def test_messages_name_the_weights_file_from_the_repository_root(self):
        # The file at its real place, ROOT/scripts/ui_test_weights.tsv, in a toy root.
        self.toy({"AUITests": ["testA"], "NewUITests": ["testN"]}, None)
        root = self.root.resolve()
        weights = root / "scripts" / "ui_test_weights.tsv"
        weights.parent.mkdir()
        weights.write_text(HEADER + "iPhone\tAUITests\t1\t10\niPhone\tGoneUITests\t1\t10\n")
        for name, value in (("ROOT", root), ("WEIGHTS", weights)):
            patcher = mock.patch.object(ui_test_shards, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        stale = ("scripts/ui_test_weights.tsv:3: iPhone row GoneUITests names no UI test class; "
                 "rename or delete the row")
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out), (1, ""))
        self.assertEqual(err.splitlines(), [
            stale,
            "::warning::NewUITests (1 tests) has no iPhone row in scripts/ui_test_weights.tsv; it is "
            "planned at 10 s (10000 ms per test, the median of the measured classes). Add its row "
            "after a green run (README.md, Shard weights)."])
        code, out, err = self.run_main("--shards", "1", "--index", "1")
        self.assertEqual((code, err.splitlines()), (0, [f"{stale}. Ignored here; --check fails on it."]))
        # A refusal names the same relative path.
        weights.write_text(HEADER + "iPhone\tAUITests\t1\tten\n")
        with self.assertRaises(SystemExit) as caught:
            read_weights(weights)
        self.assertEqual(str(caught.exception.code),
                         "scripts/ui_test_weights.tsv:2: seconds 'ten' is not a whole number of at least 1")

    def test_missing_row_warnings_come_in_class_name_order(self):
        # One file declares the classes as Z, A, M, so the scan finds them in that order.
        self.toy({}, HEADER + "iPhone\tMUITests\t1\t10\n")
        (self.root / "ThorbisUITests" / "All.swift").write_text(
            "import XCTest\n\n" + "".join(toy_class(name, ["testOne"])
                                          for name in ("ZUITests", "AUITests", "MUITests")))
        self.assertEqual(list(test_classes(self.root / "ThorbisUITests")),
                         ["ZUITests", "AUITests", "MUITests"])
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out), (0, "3 classes, 3 tests, 1 shards\n"))
        self.assertEqual(err.splitlines(), [
            f"::warning::{name} (1 tests) has no iPhone row in {self.weights}; it is planned at 10 s "
            f"(10000 ms per test, the median of the measured classes). Add its row after a green run "
            f"(README.md, Shard weights)." for name in ("AUITests", "ZUITests")])

    def test_index_outside_one_to_shards_is_a_usage_error(self):
        self.toy({"AUITests": ["testA"], "BUITests": ["testB"]},
                 HEADER + "iPhone\tAUITests\t1\t10\niPhone\tBUITests\t1\t10\n")
        for index in ("1", "2"):
            code, out, err = self.run_main("--shards", "2", "--index", index)
            self.assertEqual((code, len(out.split()), err), (0, 1, ""))
        for arguments in (("--index", "0"), ("--index", "3"), ("--index", "-1"), ()):
            with self.subTest(arguments=arguments):
                self.assertTrue(self.usage_error("--shards", "2", *arguments).endswith(
                    "error: --index must be between 1 and --shards"))

    def test_shards_below_one_is_a_usage_error_not_a_traceback(self):
        self.toy({"AUITests": ["testA"]}, HEADER + "iPhone\tAUITests\t1\t10\n")
        for count in ("0", "-1"):
            for mode in (("--index", "1"), ("--list",), ("--check",)):
                with self.subTest(shards=count, mode=mode):
                    self.assertTrue(self.usage_error("--shards", count, *mode).endswith(
                        "error: --shards must be at least 1"))

    # 12. A line of the weights file ends at "\n" and nowhere else.
    def test_a_weights_file_line_ends_only_at_a_newline(self):
        # str.splitlines() also ends a line at each of these characters; the file does not.
        for char in ("\x0b", "\x0c", "\x1c", "\x1d", "\x1e", "\x85", "\u2028", "\u2029"):
            with self.subTest(char=repr(char)):
                # Inside a comment, before the header and between rows: one comment line, and
                # the rows keep the line numbers counted at "\n".
                path = self.weights_file(f"# runs: one{char}two\n" + HEADER +
                                         f"iPhone\tAUITests\t1\t10\n#{char}\niPhone\tBUITests\t2\t20\n")
                rows = read_weights(path)
                self.assertEqual([(row.line, row.name, row.tests, row.seconds) for row in rows],
                                 [(3, "AUITests", 1, 10), (5, "BUITests", 2, 20)])
                # At the end of a number it is part of the field, so the field is not digits only.
                for label, tests, seconds in (("seconds", "1", f"10{char}"), ("tests", f"1{char}", "10")):
                    path = self.weights_file(HEADER + "iPhone\tAUITests\t1\t10\n"
                                                      f"iPhone\tBUITests\t{tests}\t{seconds}\n")
                    with self.assertRaises(SystemExit) as caught:
                        read_weights(path)
                    value = seconds if label == "seconds" else tests
                    self.assertEqual(str(caught.exception.code),
                                     f"{path}:3: {label} {value!r} is not a whole number of at least 1")
        # Through main(): a stale row after such a comment is named at its line counted at "\n".
        self.toy({"AUITests": ["testA"]}, None)
        self.weights.write_text("# note \u2028 here\x0c\n" + HEADER + "iPhone\tAUITests\t1\t10\n"
                                "iPhone\tGoneUITests\t1\t10\n", encoding="utf-8")
        stale = f"{self.weights}:4: iPhone row GoneUITests names no UI test class; rename or delete the row"
        code, out, err = self.run_main("--shards", "1", "--index", "1")
        self.assertEqual((code, out.split(), err.split("\n")),
                         (0, ["-only-testing:ThorbisUITests/AUITests"],
                          [f"{stale}. Ignored here; --check fails on it.", ""]))
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out, err.split("\n")), (1, "", [stale, ""]))

    def test_check_compares_every_test_not_one_test_per_class(self):
        self.toy({"AUITests": ["testA", "testB"], "BUITests": ["testC"],
                  "CUITests": ["testD", "testE", "testF", "testG"]},
                 HEADER + "iPhone\tAUITests\t2\t100\niPhone\tBUITests\t1\t100\niPhone\tCUITests\t4\t200\n")
        for count, words in (("1", "3 classes, 7 tests, 1 shards\n"), ("4", "3 classes, 7 tests, 4 shards\n")):
            self.assertEqual(self.run_main("--shards", count, "--check"), (0, words, ""))
        # Four shards: the share is 100 s, so CUITests (200 s) is cut into two pieces.
        names = {"AUITests": ["testA", "testB"], "BUITests": ["testC"],
                 "CUITests": ["testD", "testE", "testF", "testG"]}
        self.assertEqual([(unit.name, unit.tests) for unit in
                          units(names, {"AUITests": 100, "BUITests": 100, "CUITests": 200}, 4)],
                         [("AUITests", ("testA", "testB")), ("BUITests", ("testC",)),
                          ("CUITests/1", ("testD", "testF")), ("CUITests/2", ("testE", "testG"))])
        real_units = ui_test_shards.units

        def dropping(target: str):
            """A plan whose unit `target` loses its last test and keeps its first."""
            return lambda n, s, c: [dataclasses.replace(unit, tests=unit.tests[:-1])
                                    if unit.name == target else unit for unit in real_units(n, s, c)]

        for count, target, lost in (("1", "AUITests", "AUITests/testB"),
                                    ("4", "CUITests/2", "CUITests/testG")):
            with self.subTest(target=target):
                with mock.patch.object(ui_test_shards, "units", side_effect=dropping(target)):
                    code, out, err = self.run_main("--shards", count, "--check")
                self.assertEqual((code, out, err.splitlines()),
                                 (1, "", [f"missing: [{lost!r}] repeated: [] empty shards: []"]))

    # 13. Only rows of the planned device are live; the warning counts as test_classes counts.
    def test_only_rows_of_the_planned_device_are_live(self):
        # iPhone plan: BUITests has only an iPad row, so it has no iPhone row and is planned at
        # the fallback rate, the median of the live iPhone rows: AUITests, 30 s over 2 tests.
        # The iPad row is faster per test (10 s) so that a rate taken over every device shows.
        self.toy({"AUITests": ["testA1", "testA2"], "BUITests": ["testB1", "testB2", "testB3"]},
                 HEADER + "iPhone\tAUITests\t2\t30\niPad\tBUITests\t3\t30\n")
        rate = 30 * 1000 // 2
        fallback = (3 * rate + 500) // 1000
        measured = (2 * 30 * 2 + 2) // (2 * 2)
        self.assertEqual((rate, fallback, measured), (15000, 45, 30))
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out), (0, "2 classes, 5 tests, 1 shards\n"))
        self.assertEqual(err.splitlines(), [
            f"::warning::BUITests (3 tests) has no iPhone row in {self.weights}; it is planned at "
            f"{fallback} s ({rate} ms per test, the median of the measured classes). Add its row "
            f"after a green run (README.md, Shard weights)."])
        # --list shows the fallback seconds, not the 30 s of the iPad row.
        code, out, err = self.run_main("--shards", "1", "--list")
        self.assertEqual((code, err), (0, ""))
        total = measured + fallback
        self.assertEqual(out.splitlines(), [
            f"shard 1: {total} s planned ({(total * 10 + 30) // 60 // 10}."
            f"{(total * 10 + 30) // 60 % 10} min), 5 tests",
            f"  AUITests (2 tests, {measured} s)", f"  BUITests (3 tests, {fallback} s)"])
        # --tablet plan: PadUITests has an iPad row and an iPhone row of very different seconds;
        # it is planned at the iPad row, in either row order, and the iPhone row is not stale.
        (self.root / "ThorbisUITests" / "PadUITests.swift").write_text(
            "import XCTest\n\nfinal class PadUITests: XCTestCase {\n"
            "    func testP() { _ = app.usesTabletLayout }\n    func testQ() {}\n}\n")
        pad = (2 * 40 * 2 + 2) // (2 * 2)
        phone = (2 * 400 * 2 + 2) // (2 * 2)
        self.assertEqual((pad, phone), (40, 400))
        ipad, iphone = "iPad\tPadUITests\t2\t40\n", "iPhone\tPadUITests\t2\t400\n"
        for rows in (ipad + iphone, iphone + ipad):
            with self.subTest(rows=rows):
                self.weights.write_text(HEADER + "iPhone\tAUITests\t2\t30\n" + rows)
                code, out, err = self.run_main("--tablet", "--shards", "1", "--list")
                self.assertEqual((code, err), (0, ""))
                self.assertEqual(out.splitlines(), [
                    f"shard 1: {pad} s planned ({(pad * 10 + 30) // 60 // 10}."
                    f"{(pad * 10 + 30) // 60 % 10} min), 2 tests",
                    f"  PadUITests (2 tests, {pad} s)"])
                self.assertEqual(self.run_main("--tablet", "--shards", "1", "--check"),
                                 (0, "1 classes, 2 tests, 1 shards\n", ""))
                # The iPhone plan of the same file takes the iPhone row.
                code, out, err = self.run_main("--shards", "1", "--list")
                self.assertIn(f"  PadUITests (2 tests, {phone} s)", out.splitlines())

    def test_the_missing_row_warning_counts_tests_as_test_classes_counts_them(self):
        # The override toy of G7, with no row for SubUITests: it counts 3 (testA twice), 2 unique
        # names, and is planned at 3 tests times the fallback rate of BaseUITests (7 s for 1 test).
        self.toy({}, HEADER + "iPhone\tBaseUITests\t1\t7\n")
        folder = self.root / "ThorbisUITests"
        (folder / "BaseUITests.swift").write_text(
            "import XCTest\n\nclass BaseUITests: XCTestCase {\n    func testA() {}\n}\n")
        (folder / "SubUITests.swift").write_text(
            "import XCTest\n\nfinal class SubUITests: BaseUITests {\n"
            "    override func testA() {}\n    func testB() {}\n}\n")
        count = test_classes(folder)["SubUITests"]
        self.assertEqual((count, len(set(test_names(folder)["SubUITests"]))), (3, 2))
        rate = 7 * 1000 // 1
        planned = (count * rate + 500) // 1000
        self.assertEqual((rate, planned), (7000, 21))
        code, out, err = self.run_main("--shards", "1", "--check")
        self.assertEqual((code, out), (0, "2 classes, 4 tests, 1 shards\n"))
        self.assertEqual(err.splitlines(), [
            f"::warning::SubUITests ({count} tests) has no iPhone row in {self.weights}; it is planned "
            f"at {planned} s ({rate} ms per test, the median of the measured classes). Add its row "
            f"after a green run (README.md, Shard weights)."])
        code, out, err = self.run_main("--shards", "1", "--list")
        self.assertEqual((code, err), (0, ""))
        self.assertIn(f"  SubUITests ({count} tests, {planned} s)", out.splitlines())


if __name__ == "__main__":
    unittest.main()
