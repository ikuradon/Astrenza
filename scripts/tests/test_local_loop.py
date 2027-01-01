"""`make check` and `make test-timeline` split AstrenzaTests between them, `make test-smoke` names screen tests that are
there, and `make test-app-ci-runtime` runs on an existing simulator of CI's model and iOS version (run with
`make test-scripts`). The Makefile is read from make's dry run, which runs no command of these targets."""
import glob
import io
import json
import os
import re
import subprocess
import sys
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), os.pardir))

import ci_simulator  # noqa: E402

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)


def dry_run(*arguments, destination="DESTINATION=fixture"):
    result = subprocess.run(["make", "-n", "-C", ROOT, *arguments, destination], capture_output=True, text=True)
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    return result.stdout


def filters(output, flag):
    return re.findall(rf"(?<!\S)-{flag}:(\S+)", output)


def screen_tests():
    """Every screen test as "Suite/testName": a suite is one class, in its own file or in extensions of it."""
    tests = set()
    for path in glob.glob(os.path.join(ROOT, "AstrenzaUITests", "**", "*.swift"), recursive=True):
        suite = None
        with open(path, encoding="utf-8") as source:
            for line in source:
                if declared := re.match(r"(?:final )?(?:class|extension) (\w+)", line):
                    suite = declared.group(1)
                elif test := re.match(r"\s+func (test\w+)\(\)", line):
                    tests.add(f"{suite}/{test.group(1)}")
    return tests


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

    def test_every_screen_test_of_the_short_round_exists(self):
        # xcodebuild runs the others and says nothing about a name it does not find.
        listed = filters(dry_run("test-smoke"), "only-testing")
        self.assertGreater(len(listed), 0)
        self.assertEqual(len(listed), len(set(listed)), "a test is listed twice")
        missing = {entry.removeprefix("AstrenzaUITests/") for entry in listed} - screen_tests()
        self.assertEqual(missing, set(), "these are listed, but no file has them")

    def test_check_lints_then_tests_the_package_then_the_app(self):
        lines = dry_run("check").splitlines()

        def first(pattern):
            return next(index for index, line in enumerate(lines) if re.search(pattern, line))

        self.assertLess(first(r"swiftlint lint"), first(r"swift test"))
        self.assertLess(first(r"swift-format lint"), first(r"swift test"))
        self.assertLess(first(r"swift test"), first(r"xcodebuild"))

    def test_the_ci_runtime_target_runs_the_unit_tests_on_the_simulator_found(self):
        output = dry_run("test-app-ci-runtime", destination="CI_DESTINATION=platform=iOS Simulator,id=found")
        self.assertIn("-destination 'platform=iOS Simulator,id=found'", output)
        self.assertEqual(filters(output, "only-testing"), ["AstrenzaTests"])
        output = dry_run("test-app-ci-runtime", "TEST_ONLY=AstrenzaTests/HomeWorkloadTests",
                         destination="CI_DESTINATION=found")
        self.assertEqual(filters(output, "only-testing"), ["AstrenzaTests/HomeWorkloadTests"])

    def test_a_destination_on_the_command_line_does_not_replace_the_simulator_found(self):
        output = dry_run("test-app-ci-runtime", "CI_DESTINATION=found", destination="DESTINATION=another")
        self.assertIn("-destination 'found'", output)
        self.assertNotIn("another", output)

    def test_the_ci_runtime_target_stops_without_a_simulator(self):
        for given in ([], ["DESTINATION=another"]):
            result = subprocess.run(["make", "-n", "-C", ROOT, "test-app-ci-runtime", "CI_DESTINATION=", *given],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0, given)
            self.assertNotIn("xcodebuild", result.stdout, given)
            self.assertIn("No iPhone 17 simulator on iOS 27.2", result.stderr, given)


def device(udid, model, available=True):
    return {"udid": udid, "isAvailable": available, "name": f"my {model}",
            "deviceTypeIdentifier": ci_simulator.device_type_id(model)}


class SimulatorPickTests(unittest.TestCase):
    devices = {
        "com.apple.CoreSimulator.SimRuntime.iOS-27-3": [device("newer-os", "iPhone 17 Pro")],
        "com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
            device("other-model", "iPhone 17"),
            device("unavailable", "iPhone 17 Pro", available=False),
            device("match", "iPhone 17 Pro"),
            device("second-match", "iPhone 17 Pro"),
        ],
    }

    def test_an_available_device_of_the_model_and_version_is_picked_by_type_not_name(self):
        self.assertEqual(ci_simulator.pick(self.devices, "iPhone 17 Pro", "26.5"), "match")

    def test_no_device_of_the_model_or_version_picks_none(self):
        self.assertIsNone(ci_simulator.pick(self.devices, "iPhone 17 Pro Max", "26.5"))
        self.assertIsNone(ci_simulator.pick(self.devices, "iPhone 17 Pro", "26.4"))

    def run_main(self, devices):
        listing = mock.Mock(stdout=json.dumps({"devices": devices}))
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(ci_simulator.subprocess, "run", return_value=listing) as run, \
                redirect_stdout(out), redirect_stderr(err):
            code = ci_simulator.main(["iPhone 17 Pro", "26.5"])
        self.assertEqual(run.call_args.args[0][:3], ["xcrun", "simctl", "list"])
        return code, out.getvalue(), err.getvalue()

    def test_the_destination_of_the_device_found_is_printed(self):
        code, out, _ = self.run_main(self.devices)
        self.assertEqual((code, out), (0, "platform=iOS Simulator,id=match\n"))

    def test_without_a_device_it_fails_and_tells_how_to_create_one(self):
        code, out, err = self.run_main({})
        self.assertEqual((code, out), (1, ""))
        self.assertIn("xcrun simctl create 'iPhone 17 Pro (iOS 26.5)' "
                      "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "
                      "com.apple.CoreSimulator.SimRuntime.iOS-26-5", err)


if __name__ == "__main__":
    unittest.main()
