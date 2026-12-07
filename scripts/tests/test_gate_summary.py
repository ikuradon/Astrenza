"""The local gate's pull request summary (gate-summary.py) on the strict checker's fixture runs (run with
`make test-scripts`)."""
import importlib.util
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(__file__)


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


summary_module = load("gate_summary", os.path.join(HERE, os.pardir, "gate-summary.py"))
fixtures = load("strict_fixtures", os.path.join(HERE, "test_spike_report.py"))


def write_run(directory, reports):
    for report in reports:
        if report["mode"] == "scenario":
            name = f"uitest-probe-{fixtures.IMPL}.json"
        else:
            name = f"uitest-restore-{fixtures.IMPL}-{report['seeds'][0]['seed']}.json"
        with open(os.path.join(directory, name), "w") as handle:
            json.dump(report, handle)


def render(reports, steps=(("candidate", 0), ("strict", 0)), logs=None):
    with tempfile.TemporaryDirectory() as directory:
        write_run(directory, reports)
        return summary_module.summary(fixtures.IMPL, "1-2", directory, "abc123", "iPhone, iOS 27.3 simulator",
                                      list(steps), log_directory=logs,
                                      rejudge=fixtures.report_module.swift_rejudge(fixtures.rejudge_path()))


class GateSummaryTests(unittest.TestCase):
    def test_green_run(self):
        text = render(fixtures.green())
        self.assertIn("- Commit: `abc123`", text)
        self.assertIn("--strict-candidate collection --seeds 1-2`): PASS", text)
        self.assertIn("| 1 | pass | 0.200 | 0 | 0 | passed 0.200 pt |", text)
        self.assertIn("| 7 | fling | 0.200 | 2 | 0 | 0 | 0 |", text)
        self.assertIn("| 13 | relaunchRestore | n/a | 0 | 0 | 0 | 2 |", text)
        self.assertIn("| 13 | relaunchRestore (cold) | 0.200 | 2 | 0 | 0 | 0 |", text)
        self.assertIn("| candidate | pass |", text)
        self.assertTrue(text.rstrip().endswith("None."))

    def test_failed_seed_and_missing_restore(self):
        reports = fixtures.green()
        seed = reports[0]["seeds"][1]
        seed["passed"] = False
        seed["phases"][7].update(status="failed", maxDeviation=3.5)
        reports[0]["passed"] = False
        text = render(reports[:2], steps=(("candidate", 65), ("strict", 1)))
        self.assertIn("): **FAIL**", text)
        self.assertIn("- the probe report did not pass", text)
        self.assertIn("| 2 | **FAIL** | 3.500 | 0 | 0 | missing |", text)
        self.assertIn("| 7 | fling | 3.500 | 1 | 0 | 1 | 0 |", text)
        self.assertIn("| candidate | **FAIL** (exit 65) |", text)

    def test_setup_detours_and_relaunches_are_listed(self):
        reports = fixtures.green()
        reports[0]["notes"] = ["seed 2 setup: detour to e00000 before jump 2", "gap setup: post e05000"]
        with tempfile.TemporaryDirectory() as logs:
            with open(os.path.join(logs, "probe.log"), "w") as handle:
                handle.write("noise\nfault drop: setup error in seeds [1] (x); launching again\n")
            text = render(reports, logs=logs)
        self.assertIn("uitest-probe-collection.json: seed 2 setup: detour to e00000 before jump 2", text)
        self.assertIn("probe.log: fault drop: setup error in seeds [1] (x); launching again", text)
        self.assertNotIn("gap setup", text)

    def test_destination(self):
        devices = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-3": [
            {"udid": "ABC", "name": "my simulator",
             "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"}]}}
        describe = summary_module.describe_destination
        self.assertEqual(describe("platform=iOS Simulator,id=ABC", devices), "iPhone 17 Pro, iOS 27.3 simulator")
        self.assertEqual(describe("platform=iOS Simulator,name=iPhone 17,OS=26.5", None),
                         "iPhone 17, iOS 26.5 simulator")


if __name__ == "__main__":
    unittest.main()
