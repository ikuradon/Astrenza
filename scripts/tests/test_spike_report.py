"""Fixtures for the strict candidate gate of spike-report.py: a complete green run passes, and every
weaker report fails (run with `make test-scripts`)."""
import contextlib
import copy
import importlib.util
import io
import json
import os
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), os.pardir, "spike-report.py")
spec = importlib.util.spec_from_file_location("spike_report", SCRIPT)
report_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report_module)

IMPL = "collection"
SEEDS = [1, 2]
ORDER = {
    "sampling": "test", "frameChecks": 10, "frameCommittedAtSample": 10, "nextChecks": 10,
    "nextCommittedAtNextUpdate": 10, "outOfCycleCommits": 0, "scrollFrameChecks": 5,
    "scrollFrameCommittedAtSample": 5, "scrollNextChecks": 5, "scrollNextCommittedAtNextUpdate": 5,
    "displayFramesWithoutUpdate": 0, "samplingAfterCommitVerified": True, "verifiedDuringScroll": True,
}


def measured_phase(index, kind):
    phase = {
        "stepIndex": index, "kind": kind, "status": "passed", "maxDeviation": 0.2, "sampleCount": 99,
        "coveredFrames": 99, "expectedFrames": 99, "travel": 400, "failures": [], "inconclusive": [],
        "delivered": kind in ("drag", "fling"), "requirements": [{"name": "growth", "met": True}], "attempts": [],
    }
    return phase


def seed_report(seed):
    phases = []
    for index, kind in enumerate(report_module.EXPECTED_PHASES):
        if kind == "relaunchRestore":
            phases.append({"stepIndex": index, "kind": kind, "status": "skipped", "skipped": "measured after relaunch",
                           "failures": [], "inconclusive": [], "requirements": [], "attempts": []})
        else:
            phases.append(measured_phase(index, kind))
    return {"seed": seed, "passed": True, "plannedPhases": list(report_module.EXPECTED_PHASES), "phases": phases,
            "restorePending": True, "coldLaunch": False, "seconds": 60}


def base_report(mode, seeds, state):
    return {"implementation": IMPL, "scenario": "full", "mode": mode, "timeScale": 1, "interactive": True,
            "plannedSeeds": seeds, "state": state, "seeds": [], "observerOrder": dict(ORDER),
            "hitchMillisecondsPerSecond": 0, "hitchMeasuredSeconds": 0, "notes": [], "passed": True}


def probe_report():
    report = base_report("scenario", SEEDS, "awaitingRelaunch")
    report["seeds"] = [seed_report(seed) for seed in SEEDS]
    return report


def restore_report(seed):
    report = base_report("restore", [seed], "done")
    phase = measured_phase(report_module.RESTORE_STEP, "relaunchRestore")
    report["seeds"] = [{"seed": seed, "passed": True, "plannedPhases": [], "phases": [phase],
                        "restorePending": False, "coldLaunch": True, "seconds": 3}]
    return report


def green():
    return [probe_report()] + [restore_report(seed) for seed in SEEDS]


def problems(reports):
    return report_module.strict_candidate(IMPL, SEEDS, reports)


class StrictCandidateTests(unittest.TestCase):
    def test_complete_run_passes(self):
        self.assertEqual(problems(green()), [])

    def fails(self, change, reason):
        reports = copy.deepcopy(green())
        change(reports)
        self.assertNotEqual(problems(reports), [], reason)

    def test_low_coverage_fails(self):
        def change(reports):
            for phase in reports[0]["seeds"][0]["phases"]:
                if phase.get("expectedFrames"):
                    phase["coveredFrames"] = 1
        self.fails(change, "1 of 99 frames covered")

    def test_running_restore_without_phase_fails(self):
        def change(reports):
            reports[1]["state"] = "running"
            reports[1]["seeds"][0]["phases"] = []
        self.fails(change, "cold-flagged restore still running with no phase")

    def test_restore_not_measured_fails(self):
        self.fails(lambda reports: reports[1]["seeds"][0]["phases"][0].update(sampleCount=0), "no restore samples")

    def test_duplicate_restore_seed_fails(self):
        def change(reports):
            reports[2] = restore_report(1)
        self.fails(change, "seed 1 restored twice, seed 2 never")
        reports = green() + [restore_report(1)]
        self.assertTrue(any("duplicate" in problem for problem in problems(reports)))

    def test_unknown_mode_fails(self):
        def change(reports):
            extra = restore_report(1)
            extra["mode"] = "replay"
            reports.append(extra)
        self.fails(change, "unknown report mode")

    def test_aggregate_verdict_fails(self):
        self.fails(lambda reports: reports[0].update(passed=False), "probe report did not pass")
        self.fails(lambda reports: reports[1].update(passed=False), "restore report did not pass")

    def test_omitted_repeat_in_plan_and_phases_fails(self):
        def change(reports):
            seed = reports[0]["seeds"][0]
            seed["plannedPhases"].pop(2)
            del seed["phases"][2]
        self.fails(change, "a repeated resolves step omitted from both the plan and the phases")

    def test_reordered_phases_fail(self):
        def change(reports):
            phases = reports[0]["seeds"][0]["phases"]
            phases[6], phases[7] = phases[7], phases[6]
        self.fails(change, "drag and fling swapped")

    def test_restore_observer_order_unverified_fails(self):
        self.fails(lambda reports: reports[1]["observerOrder"].update(samplingAfterCommitVerified=False),
                   "restore launch dropped its observer order")

    def test_warm_restore_fails(self):
        self.fails(lambda reports: reports[1]["seeds"][0].update(coldLaunch=False), "warm restore")

    def test_inconclusive_phase_fails(self):
        self.fails(lambda reports: reports[0]["seeds"][1]["phases"][7].update(status="inconclusive"),
                   "inconclusive fling")

    def test_unmet_requirement_fails(self):
        self.fails(lambda reports: reports[0]["seeds"][0]["phases"][1]["requirements"][0].update(met=False),
                   "required mutation not observed")

    def test_undelivered_interaction_fails(self):
        self.fails(lambda reports: reports[0]["seeds"][0]["phases"][6].update(delivered=False), "drag not delivered")

    def test_wrong_terminal_state_fails(self):
        self.fails(lambda reports: reports[0].update(state="running"), "probe still running")

    def test_phase_filter_fails(self):
        self.fails(lambda reports: reports[0].update(phaseFilter=["idle"]), "filtered run")

    def test_strict_ignores_the_expectation_flag(self):
        with tempfile.TemporaryDirectory() as directory:
            paths = []
            for index, report in enumerate(green()):
                if index == 1:
                    report["seeds"][0]["passed"] = False
                path = os.path.join(directory, f"report{index}.json")
                with open(path, "w") as handle:
                    json.dump(report, handle)
                paths.append(path)
            arguments = ["--strict-candidate", IMPL, "--seeds", "1-2"]
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(report_module.main(arguments + ["--expect", "fail"] + paths), 1)
                self.assertEqual(report_module.main(arguments + paths), 1)


if __name__ == "__main__":
    unittest.main()
