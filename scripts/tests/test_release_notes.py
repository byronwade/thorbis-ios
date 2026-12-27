"""The What's new note files (BYR-2016): scripts/release_notes.py finds each way one can be wrong."""

import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from scripts import release_notes

GOOD = {
    "id": "2026-12-25-finish-a-job",
    "date": "2026-12-25",
    "highlights": [{"symbol": "checkmark", "title": "Finish a job", "detail": "It goes at once."}],
    "fixes": 2,
}


class ReleaseNoteFiles(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / release_notes.NOTES).mkdir(parents=True)
        (self.root / release_notes.ARCHIVE).parent.mkdir(parents=True)
        self.archive(release_notes.ARCHIVE_TOP, "2026-10-28-whats-new")

    def archive(self, *ids):
        entries = "".join(f'ReleaseNote(\n    id: "{note_id}",\n)\n' for note_id in ids)
        (self.root / release_notes.ARCHIVE).write_text(entries, encoding="utf-8")

    def write(self, note, name=None):
        path = self.root / release_notes.NOTES / f"{name or note['id']}.json"
        path.write_text(json.dumps(note, ensure_ascii=False), encoding="utf-8")

    def problems(self, **changes):
        self.write({**GOOD, **changes}, GOOD["id"])
        return "\n".join(release_notes.check(self.root))

    def highlight(self, **changes):
        return self.problems(highlights=[{**GOOD["highlights"][0], **changes}])

    def test_a_good_note_passes(self):
        self.assertEqual(self.problems(), "")

    def test_fixes_may_be_left_out(self):
        note = {key: value for key, value in GOOD.items() if key != "fixes"}
        self.write(note)
        self.assertEqual(release_notes.check(self.root), [])

    def test_the_limits_are_the_design_rules(self):
        self.assertEqual(self.highlight(title="t" * 40, detail="d" * 110), "")
        self.assertIn("41 characters, at most 40", self.highlight(title="t" * 41))
        self.assertIn("111 characters, at most 110", self.highlight(detail="d" * 111))
        self.assertIn("one to 5 highlights", self.problems(highlights=GOOD["highlights"] * 6))
        self.assertIn("one to 5 highlights", self.problems(highlights=[]))

    def test_words_no_person_should_read_are_refused(self):
        self.assertIn("names a ticket", self.highlight(detail="Fixes BYR-2016."))
        self.assertIn("names a ticket", self.highlight(title="Fixes #12"))
        self.assertIn("title is missing", self.highlight(title="  "))

    def test_the_name_the_id_and_the_date_agree(self):
        self.assertIn("but the file is named", self.problems(id="2026-12-25-other"))
        self.assertIn("does not start with its date", self.problems(date="2026-12-24"))
        self.assertIn("not yyyy-MM-dd", self.problems(date="25 December"))
        self.assertIn("not yyyy-MM-dd", self.problems(date=None))
        self.write({**GOOD, "id": "2026-12-25-Finish"})
        self.assertIn("small letters", "\n".join(release_notes.check(self.root)))

    def test_a_misspelt_field_is_named(self):
        self.assertIn("unknown field fix", self.problems(fix=1))
        self.assertIn("needs symbol, title and detail", self.highlight(text="x"))
        self.assertIn("not a count", self.problems(fixes="2"))
        self.assertIn("not a count", self.problems(fixes=True))

    def test_a_file_that_is_not_a_note_is_refused(self):
        folder = self.root / release_notes.NOTES
        (folder / "README.md").write_text("words", encoding="utf-8")
        (folder / "2026-12-25-broken.json").write_text("{", encoding="utf-8")
        (folder / "2026-12-25-list.json").write_text("[]", encoding="utf-8")
        found = "\n".join(release_notes.check(self.root))
        self.assertIn("only .json notes belong here", found)
        self.assertIn("cannot be read", found)
        self.assertIn("not one note", found)

    def test_an_id_is_never_used_twice(self):
        self.archive(release_notes.ARCHIVE_TOP, GOOD["id"])
        self.assertIn("already used in the archive", self.problems())

    def test_the_archive_takes_no_new_entries(self):
        self.archive("2026-12-25-new", release_notes.ARCHIVE_TOP)
        self.assertIn("the archive is closed", self.problems())

    def test_the_exit_code_follows_the_check(self):
        self.write(GOOD)
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(release_notes.main(["--check", "--root", str(self.root)]), 0)
            self.write({**GOOD, "fixes": -1})
            self.assertEqual(release_notes.main(["--check", "--root", str(self.root)]), 1)
        self.assertIn("1 note file, all within the rules", output.getvalue())

    def test_the_notes_in_this_repository_pass(self):
        self.assertEqual(release_notes.check(release_notes.ROOT), [])


if __name__ == "__main__":
    unittest.main()
