"""Fail closed if any retired remote CI configuration returns."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
BANNED_CI_PATHS = (
    ".github/workflows",
    ".github/actions",
    ".github/codeql",
    ".github/dependabot.yml",
    ".depot",
    ".circleci",
    ".gitlab-ci.yml",
    ".travis.yml",
    "Jenkinsfile",
    "azure-pipelines.yml",
    "bitbucket-pipelines.yml",
    ".buildkite",
    ".eas/workflows",
)


class NoCiTests(unittest.TestCase):
    def test_no_retired_ci_configs_exist(self):
        found = [rel for rel in BANNED_CI_PATHS if (ROOT / rel).exists()]
        self.assertEqual(
            found,
            [],
            f"Remote CI is permanently retired; remove: {', '.join(found)}",
        )


if __name__ == "__main__":
    unittest.main()
