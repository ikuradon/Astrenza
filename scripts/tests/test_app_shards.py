"""`make test-app` takes lists of test filters, and `make test-app-shard` splits AstrenzaTests so that every suite runs
in exactly one shard, but for those that only run on a real Mac, and CI runs every shard for main (run with
`make test-scripts`). The Makefile is read from make's dry run, which does not run xcodebuild."""
import glob
import json
import os
import re
import subprocess
import sys
import unittest

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)
WORKFLOW = os.path.join(ROOT, ".github", "workflows", "ci.yml")
# In no shard: tests with a video never ended on GitHub's virtual Macs (Makefile, SHARD_NEEDS_VIDEO).
LOCAL_ONLY = ["AstrenzaTests/MediaViewerTests"]


def dry_run(*arguments):
    return subprocess.run(["make", "-n", "-C", ROOT, *arguments, "DESTINATION=fixture"], capture_output=True, text=True)


def filters(output, flag):
    return re.findall(rf"(?<!\S)-{flag}:(\S+)", output)


def shard_names():
    message = dry_run("test-app-shard").stderr
    match = re.search(r"SHARD must be one of: ([^.]+)\.", message)
    if match is None:
        raise AssertionError(f"no shard list in: {message}")
    return match.group(1).split()


def shard_filters(name):
    result = dry_run("test-app-shard", f"SHARD={name}")
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    return filters(result.stdout, "only-testing"), filters(result.stdout, "skip-testing")


def ci_shards(for_main):
    """The shards of a CI run for an ordinary change of code."""
    result = subprocess.run([sys.executable, os.path.join(ROOT, "scripts", "ci_changes.py"), "classify"],
                            input="Astrenza/Account/AppModel.swift\n", env=dict(os.environ, FOR_MAIN=for_main),
                            capture_output=True, text=True, check=True)
    return json.loads(dict(line.split("=", 1) for line in result.stdout.splitlines())["shards"])


class TestFilterTests(unittest.TestCase):
    def test_a_single_filter_is_one_flag(self):
        output = dry_run("test-app", "TEST_ONLY=AstrenzaTests", "TEST_SKIP=AstrenzaTests/AppModelTests").stdout
        self.assertEqual(filters(output, "only-testing"), ["AstrenzaTests"])
        self.assertEqual(filters(output, "skip-testing"), ["AstrenzaTests/AppModelTests"])

    def test_each_entry_of_a_list_is_its_own_flag(self):
        output = dry_run("test-app", "TEST_ONLY=Target/One Target/Two", "TEST_SKIP=Target/Three Target/Four").stdout
        self.assertEqual(filters(output, "only-testing"), ["Target/One", "Target/Two"])
        self.assertEqual(filters(output, "skip-testing"), ["Target/Three", "Target/Four"])

    def test_no_filter_runs_every_test(self):
        output = dry_run("test-app").stdout
        self.assertIn("xcodebuild", output)
        self.assertEqual(filters(output, "only-testing") + filters(output, "skip-testing"), [])


class AppShardTests(unittest.TestCase):
    def test_rest_runs_the_unit_tests_without_every_other_shard(self):
        names = shard_names()
        self.assertIn("rest", names)
        others = [entry for name in names if name != "rest" for entry in shard_filters(name)[0]]
        self.assertGreater(len(others), 0)
        for name in names:
            if name != "rest":
                only, skip = shard_filters(name)
                self.assertNotEqual(only, [], f"shard {name} names no suite, so it would run every test")
                self.assertEqual(skip, [], f"shard {name} skips tests")
        self.assertEqual(len(others), len(set(others)), "a suite is listed in two shards")
        self.assertTrue(all(entry.startswith("AstrenzaTests/") for entry in others), others)
        only, skip = shard_filters("rest")
        self.assertEqual(only, ["AstrenzaTests"])
        self.assertEqual(sorted(skip), sorted(others + LOCAL_ONLY))

    def test_every_listed_suite_exists(self):
        sources = ""
        for path in sorted(glob.glob(os.path.join(ROOT, "AstrenzaTests", "**", "*.swift"), recursive=True)):
            with open(path, encoding="utf-8") as source:
                sources += source.read()
        for name in shard_names():
            if name == "rest":
                continue
            for entry in shard_filters(name)[0] + LOCAL_ONLY:
                suite = entry.split("/", 1)[1]
                self.assertRegex(sources, rf"\b(struct|class|enum|actor) {re.escape(suite)}\b",
                                 f"shard {name} names {suite}, which no test file declares")

    def test_ci_runs_every_shard_for_main_and_leaves_out_only_the_slow_suites(self):
        """The shards CI runs are chosen in scripts/ci_changes.py; the job takes them from there."""
        self.assertEqual(ci_shards("true"), shard_names())
        light = ci_shards("false")
        self.assertEqual(light, ["rest"])
        slow = filters(dry_run("test-timeline").stdout, "only-testing")
        self.assertEqual(sorted(shard_filters("rest")[1]), sorted(slow + LOCAL_ONLY))
        with open(WORKFLOW, encoding="utf-8") as workflow:
            text = workflow.read()
        self.assertEqual(re.findall(r"^ *shard: (.*)$", text, re.MULTILINE),
                         ["${{ fromJSON(needs.changes.outputs.shards) }}"])
        runs = re.findall(r"make test-app-shard (\S*\$\{\{[^}]*\}\}|\S+)", text)
        self.assertEqual(runs, ["SHARD=${{ matrix.shard }}"], "the shard job passes the matrix value as SHARD")

    def test_every_run_measures_the_profiles_header(self):
        # The one suite that compares the heights of the header and the end row, and of Home's rows at the accessibility
        # sizes. What they are put together from is spread over files that no light run knows as placing a row.
        self.assertNotIn("AstrenzaTests/ProfileLayoutTests", shard_filters("rest")[1])

    def test_an_unknown_or_missing_shard_fails(self):
        for arguments in (["SHARD=unknown"], [], ["SHARD=rest container"]):
            result = dry_run("test-app-shard", *arguments)
            self.assertNotEqual(result.returncode, 0, arguments)
            self.assertNotIn("xcodebuild", result.stdout, arguments)


if __name__ == "__main__":
    unittest.main()
