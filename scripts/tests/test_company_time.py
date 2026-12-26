import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/company_time.py"


class CompanyTimeTests(unittest.TestCase):
    def run_script(self, action, source, name="Visits.swift"):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Thorbis/Sources" / name
            path.parent.mkdir(parents=True)
            path.write_text(source, encoding="utf-8")
            result = subprocess.run([sys.executable, str(SCRIPT), action, "--root", directory],
                                    capture_output=True, text=True, check=False)
            return result, path.read_text(encoding="utf-8")

    def test_every_phone_spelling_is_found_and_rewritten(self):
        pairs = [
            ("let c = Calendar.current", "let c = Calendar.company"),
            ("func day(_ calendar: Calendar = .current)", "func day(_ calendar: Calendar = .company)"),
            ("weeks(entries, calendar: .current)", "weeks(entries, calendar: .company)"),
            ("body(timeZone: TimeZone.current.identifier)", "body(timeZone: TimeZone.company.identifier)"),
            ("request(timeZone: .current)", "request(timeZone: .company)"),
            ("date.formatted(.dateTime.month())", "date.formatted(.companyTime.month())"),
            ("Date.FormatStyle().month()", "Date.FormatStyle.companyTime.month()"),
            ('Text("\\(d.formatted(date: .omitted, time: .shortened))")', 'Text("\\(d.companyFormatted(date: .omitted, time: .shortened))")'),
        ]
        for phone, company in pairs:
            with self.subTest(phone):
                result, _ = self.run_script("--check", phone + "\n")
                self.assertEqual(result.returncode, 1)
                self.assertIn("Thorbis/Sources/Visits.swift:1:", result.stdout)
                result, text = self.run_script("--fix", phone + "\n")
                self.assertEqual(result.returncode, 0)
                self.assertEqual(text, company + "\n")

    def test_marked_lines_comments_and_sample_data_are_left_alone(self):
        for source in ["Calendar.current.isDateInToday(savedAt) // phone time\n", "/// Not `Calendar.current`.\n",
                       "locale: Locale = .current\n", "x.formatted(.number)\n"]:
            with self.subTest(source):
                result, text = self.run_script("--fix", source)
                self.assertEqual((result.returncode, text), (0, source))
                self.assertEqual(self.run_script("--check", source)[0].returncode, 0)
        self.assertEqual(self.run_script("--check", "Calendar.current\n", name="PaperPreview.swift")[0].returncode, 2,
                         "nothing left to read is a mistake, not a pass")

    def test_the_app_is_clean(self):
        result = subprocess.run([sys.executable, str(SCRIPT), "--check"], capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
