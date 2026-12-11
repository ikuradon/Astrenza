"""`make check` and `make test-timeline` split AstrenzaTests between them (run with `make test-scripts`). The Makefile
is read from make's dry run, which runs no command of these targets."""
import glob
import os
import re
import subprocess
import unittest

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)


def dry_run(*arguments):
    result = subprocess.run(["make", "-n", "-C", ROOT, *arguments, "DESTINATION=fixture"], capture_output=True,
                            text=True)
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    return result.stdout


def filters(output, flag):
    return re.findall(rf"(?<!\S)-{flag}:(\S+)", output)


def dedicated_shard_suites():
    """The suites CI runs in a shard of their own: the ones that dominate the app test run."""
    message = subprocess.run(["make", "-n", "-C", ROOT, "test-app-shard"], capture_output=True, text=True).stderr
    names = re.search(r"SHARD must be one of: ([^.]+)\.", message).group(1).split()
    return [suite for name in names if name != "rest"
            for suite in filters(dry_run("test-app-shard", f"SHARD={name}"), "only-testing")]


class LocalLoopTests(unittest.TestCase):
    def test_check_and_test_timeline_split_the_unit_tests(self):
        timeline = dry_run("test-timeline")
        self.assertEqual(filters(timeline, "skip-testing"), [])
        suites = filters(timeline, "only-testing")
        self.assertGreater(len(suites), 0)
        self.assertEqual(len(suites), len(set(suites)), "a suite is listed twice")
        self.assertTrue(all(re.fullmatch(r"AstrenzaTests/\w+", suite) for suite in suites), suites)
        check = [line for line in dry_run("check").splitlines() if "xcodebuild" in line]
        self.assertEqual(len(check), 1, check)
        self.assertEqual(filters(check[0], "only-testing"), ["AstrenzaTests"])
        self.assertEqual(sorted(filters(check[0], "skip-testing")), sorted(suites))

    def test_the_timeline_suites_include_every_suite_ci_runs_on_its_own(self):
        timeline = filters(dry_run("test-timeline"), "only-testing")
        dedicated = dedicated_shard_suites()
        self.assertGreater(len(dedicated), 0)
        self.assertEqual([suite for suite in dedicated if suite not in timeline], [])

    def test_every_timeline_suite_exists(self):
        sources = ""
        for path in sorted(glob.glob(os.path.join(ROOT, "AstrenzaTests", "**", "*.swift"), recursive=True)):
            with open(path, encoding="utf-8") as source:
                sources += source.read()
        for entry in filters(dry_run("test-timeline"), "only-testing"):
            suite = entry.split("/", 1)[1]
            self.assertRegex(sources, rf"\b(struct|class|enum|actor) {re.escape(suite)}\b",
                             f"{suite} is listed, but no test file declares it")

    def test_check_lints_then_tests_the_package_then_the_app(self):
        lines = dry_run("check").splitlines()

        def first(pattern):
            return next(index for index, line in enumerate(lines) if re.search(pattern, line))

        self.assertLess(first(r"swiftlint lint"), first(r"swift test"))
        self.assertLess(first(r"swift-format lint"), first(r"swift test"))
        self.assertLess(first(r"swift test"), first(r"xcodebuild"))


if __name__ == "__main__":
    unittest.main()
