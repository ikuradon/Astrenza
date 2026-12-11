"""CI's docs-only filter: which changes skip the macOS jobs, and when the required `Build and test` check passes (run
with `make test-scripts`)."""
import json
import os
import subprocess
import sys
import unittest

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)
SCRIPT = os.path.join(ROOT, "scripts", "ci_changes.py")


def classify(*paths):
    result = subprocess.run([sys.executable, SCRIPT, "classify"], input="".join(f"{path}\n" for path in paths),
                            capture_output=True, text=True, check=True)
    return result.stdout.strip()


def verdict(needs):
    environment = dict(os.environ, NEEDS=json.dumps(needs))
    return subprocess.run([sys.executable, SCRIPT, "verdict"], env=environment, capture_output=True,
                          text=True).returncode


def needs(code, **results):
    jobs = {"changes": {"result": "success", "outputs": {"code": code}}}
    jobs.update({name.replace("_", "-"): {"result": result, "outputs": {}} for name, result in results.items()})
    return jobs


class ClassifyTests(unittest.TestCase):
    def test_documentation_alone_skips_the_code_checks(self):
        self.assertEqual(classify("docs/plan/v1-plan.md"), "code=false")
        self.assertEqual(classify("README.md", "AGENTS.md", "docs/decisions/0005-example.md"), "code=false")
        self.assertEqual(classify("docs/images/diagram.svg"), "code=false")

    def test_a_source_file_is_code(self):
        self.assertEqual(classify("docs/plan/v1-plan.md", "Astrenza/Account/AppModel.swift"), "code=true")
        self.assertEqual(classify("Packages/AstrenzaKit/Sources/SyncCore/OutboxPlanner.swift"), "code=true")

    def test_the_build_and_its_checks_are_always_code(self):
        for path in ("Makefile", "scripts/gate-local.sh", "scripts/notes.md", ".github/workflows/ci.yml",
                     ".github/notes.md", "Config/Local.xcconfig.example", "Config/notes.md",
                     "Astrenza.xcodeproj/project.pbxproj", "Astrenza.xcodeproj/notes.md",
                     "Packages/AstrenzaKit/Package.swift", "Packages/AstrenzaKit/Package.resolved", ".swiftlint.yml"):
            self.assertEqual(classify(path), "code=true", path)
            self.assertEqual(classify("README.md", path), "code=true", path)

    def test_markdown_that_a_target_or_test_can_read_is_code(self):
        for path in ("Packages/AstrenzaKit/Tests/RelayPoolTests/Traces/README.md", "Astrenza/Notes.md",
                     "AstrenzaTests/Notes.md", "AstrenzaUITests/Notes.md"):
            self.assertEqual(classify(path), "code=true", path)

    def test_no_changed_path_is_code(self):
        self.assertEqual(classify(), "code=true")
        self.assertEqual(classify(""), "code=true")

    def test_a_quoted_or_differently_cased_name_is_code(self):
        self.assertEqual(classify('"docs/\\346\\227\\245.md"'), "code=true")
        self.assertEqual(classify("NOTES.MD"), "code=true")


class VerdictTests(unittest.TestCase):
    def test_a_code_change_passes_only_when_every_test_job_succeeded(self):
        self.assertEqual(verdict(needs("true", package="success", app_tests="success")), 0)
        for result in ("failure", "cancelled", "skipped"):
            self.assertNotEqual(verdict(needs("true", package="success", app_tests=result)), 0, result)
            self.assertNotEqual(verdict(needs("true", package=result, app_tests="success")), 0, result)

    def test_a_documentation_change_passes_when_the_test_jobs_were_skipped(self):
        self.assertEqual(verdict(needs("false", package="skipped", app_tests="skipped")), 0)
        for result in ("failure", "cancelled", "success"):
            self.assertNotEqual(verdict(needs("false", package="skipped", app_tests=result)), 0, result)

    def test_a_failed_or_missing_classification_fails(self):
        for result in ("failure", "cancelled", "skipped"):
            jobs = needs("false", package="skipped", app_tests="skipped")
            jobs["changes"]["result"] = result
            self.assertNotEqual(verdict(jobs), 0, result)
        unclassified = needs("", package="skipped", app_tests="skipped")
        self.assertNotEqual(verdict(unclassified), 0)
        without_changes = needs("true", package="success", app_tests="success")
        del without_changes["changes"]
        self.assertNotEqual(verdict(without_changes), 0)
        self.assertNotEqual(verdict(needs("false")), 0)

    def test_unreadable_results_fail(self):
        environment = dict(os.environ, NEEDS="not json")
        self.assertNotEqual(subprocess.run([sys.executable, SCRIPT, "verdict"], env=environment,
                                           capture_output=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
