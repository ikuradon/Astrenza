"""Fixtures for the strict home replay gate of spike-report.py (the real-data mode of the local gate): a complete
green run passes, and every weaker report fails (run with `make test-scripts`)."""
import contextlib
import copy
import io
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_spike_report as base  # noqa: E402  (the candidate gate's fixtures: phases, samples, the Swift judge)
import check_hold as hold_module  # noqa: E402  (on the path: spike-report.py adds its directory)

report_module = base.report_module
SEEDS = [1, 2]
FLING = report_module.HOME_PHASES.index("fling")
DRAG = report_module.HOME_PHASES.index("drag")


def home_phase(index, kind, requested, applied):
    """A measured phase of the home replay, built like the candidate's, with its step's requirements; the fling's hold
    has no tagged exercises."""
    phase = base.measured_phase(index, kind, iter(range(100 * (index + 1), 100 * (index + 2))), requested, applied)
    if kind == "fling":
        del phase["hold"]["exercise"]
        del phase["hold"]["insertExercise"]
    phase["requirements"] = [{"name": name, "met": True} for name in report_module.HOME_STEP_REQUIREMENTS[index]]
    return phase


def home_seed(seed):
    requested, applied = [], []
    phases = [home_phase(index, kind, requested, applied) for index, kind in enumerate(report_module.HOME_PHASES)]
    # The first page, shown before the trace replays (no step, no sample; numbered apart from the fixture's batches).
    applied.insert(0, {"batch": 90, "frame": 1, "step": None, "sample": None, "inserted": ["p0001", "p0002"],
                       "removed": [], "heightChanges": {}, "scroll": 0, "requests": []})
    # A batch of the first phase: a top insert and a late insert, and a removal.
    applied.append({"batch": 2, "frame": 3, "step": 0, "sample": 3, "inserted": ["t0001", "l0001"],
                    "removed": ["e00009"], "heightChanges": {}, "scroll": 0, "requests": []})
    # A batch applied while the drag was sampled: a profile resolve that grows a row.
    applied.append({"batch": 3, "frame": 40, "step": DRAG, "sample": 10, "inserted": [], "removed": [],
                    "heightChanges": {"e00003": 20}, "scroll": 0, "requests": []})
    home = {"traceBatches": 27, "replayedBatches": 27, "duration": 63000, "virtualMilliseconds": 63000,
            "firstPage": 2, "topInserted": 3, "lateInserted": 1, "appended": 0, "removed": 1, "resolved": 5, "waitedOnScreen": 1,
            "heldReleased": 1, "problems": [],
            "requirements": [{"name": name, "met": True} for name in report_module.HOME_REQUIREMENTS]}
    return {"seed": seed, "passed": True, "plannedPhases": list(report_module.HOME_PHASES), "phases": phases,
            "restorePending": False, "coldLaunch": False, "seconds": 20, "requestedMutations": requested,
            "appliedMutations": applied, "home": home}


def green():
    report = base.base_report(report_module.HOME_MODE, SEEDS, "done")
    report["scenario"] = "home"
    report["seeds"] = [home_seed(seed) for seed in SEEDS]
    return [report]


def problems(reports):
    return report_module.strict_home(SEEDS, reports, report_module.swift_rejudge(base.rejudge_path()))[0]


class StrictHomeTests(unittest.TestCase):
    def test_complete_run_passes(self):
        self.assertEqual(problems(green()), [])

    def fails_with(self, change, text):
        reports = copy.deepcopy(green())
        change(reports)
        found = problems(reports)
        self.assertTrue(any(text in problem for problem in found), f"{text!r} not in {found}")

    def seed(self, reports, index=0):
        return reports[0]["seeds"][index]

    def test_candidate_report_fails(self):
        self.assertNotEqual(problems(base.green()[:1]), [])

    def test_two_reports_fail(self):
        self.assertNotEqual(problems(green() + green()), [])

    def test_wrong_mode_fails(self):
        self.fails_with(lambda r: r[0].update(mode="scenario"), "mode is 'scenario'")

    def test_wrong_scenario_fails(self):
        self.fails_with(lambda r: r[0].update(scenario="full"), "scenario is 'full'")

    def test_not_done_fails(self):
        self.fails_with(lambda r: r[0].update(state="running"), "state is 'running'")

    def test_not_interactive_fails(self):
        self.fails_with(lambda r: r[0].update(interactive=False), "interactive is False")

    def test_missing_seed_fails(self):
        self.fails_with(lambda r: r[0]["seeds"].pop(), "measured seeds differ")

    def test_failed_seed_fails(self):
        self.fails_with(lambda r: self.seed(r).update(passed=False), "seed 1 did not pass")

    def test_reordered_phases_fail(self):
        self.fails_with(lambda r: self.seed(r)["phases"].reverse(), "differ from the home replay's ordered steps")

    def test_skipped_interaction_fails(self):
        def skip(reports):
            phase = self.seed(reports)["phases"][1]
            phase.update(status="skipped", skipped="real drag needs XCUITest")
        self.fails_with(skip, "seed 1 step 1 [drag] real drag needs XCUITest")

    def test_inconclusive_phase_fails(self):
        self.fails_with(lambda r: self.seed(r)["phases"][2].update(status="inconclusive"), "step 2 [resolves] inconclusive")

    def test_unmet_phase_requirement_fails(self):
        def unmet(reports):
            self.seed(reports)["phases"][FLING]["requirements"][0]["met"] = False
        self.fails_with(unmet, "required but not observed")

    def test_phases_without_requirements_fail(self):
        def none(reports):
            for seed in reports[0]["seeds"]:
                for phase in seed["phases"]:
                    phase["requirements"] = []
        self.fails_with(none, "step 1 [drag] lists requirements [], expected ['a batch of the trace applied while "
                              "the drag was sampled']")

    def test_another_requirement_than_the_steps_fails(self):
        def other(reports):
            self.seed(reports)["phases"][0]["requirements"][0]["name"] = "something else"
        self.fails_with(other, "step 0 [topInserts] lists requirements ['something else']")

    def test_an_extra_requirement_fails(self):
        def extra(reports):
            self.seed(reports)["phases"][DRAG]["requirements"].append({"name": "something else", "met": True})
        self.fails_with(extra, "step 1 [drag] lists requirements ['a batch of the trace applied while the drag was "
                               "sampled', 'something else']")

    def test_drag_without_a_logged_batch_fails(self):
        def none(reports):
            seed = self.seed(reports)
            seed["appliedMutations"] = [entry for entry in seed["appliedMutations"] if entry["step"] != DRAG]
        self.fails_with(none, "seed 1 logged no batch applied while the drag (step 1) was sampled")

    def test_drag_batch_before_the_first_sample_fails(self):
        def unsampled(reports):
            for entry in self.seed(reports)["appliedMutations"]:
                if entry["step"] == DRAG:
                    entry["sample"] = None
        self.fails_with(unsampled, "seed 1 logged no batch applied while the drag (step 1) was sampled")

    def test_static_anchor_moving_in_the_samples_fails(self):
        def move(reports):
            samples = self.seed(reports)["phases"][0]["samples"]
            samples[-1]["topAnchor"]["minY"] += 1.5
            samples[-1]["rows"][0]["minY"] += 1.5
        self.fails_with(move, "pinned anchor moved")

    def test_fling_without_a_held_top_insert_fails(self):
        def no_insert(reports):
            hold = self.seed(reports)["phases"][FLING]["hold"]
            hold["items"] = hold["items"][:1]
            hold["releases"][0]["items"] = [1]
            hold["releases"][0]["rows"] = ["e00004"]
            hold.update(held=1, released=1)
        self.fails_with(no_insert, "no top insert was held during the deceleration")

    def test_fling_without_hold_evidence_fails(self):
        self.fails_with(lambda r: self.seed(r)["phases"][FLING].pop("hold"), "has no hold evidence")

    def test_rows_inserted_while_decelerating_fail(self):
        def inserted(reports):
            seed = self.seed(reports)
            release = seed["phases"][FLING]["hold"]["releases"][0]
            seed["appliedMutations"].append({
                "batch": 3, "frame": release["frame"] - 2, "step": FLING, "sample": release["sample"] - 2,
                "inserted": ["t0009"], "removed": [], "heightChanges": {}, "scroll": 0, "requests": []})
            seed["home"]["topInserted"] += 1
        self.fails_with(inserted, "outside a release")

    def test_late_change_at_rest_after_the_release_passes(self):
        # After the stopped release the list is at rest: a late change off screen applies at once (rule R11).
        reports = copy.deepcopy(green())
        seed = self.seed(reports)
        release = seed["phases"][FLING]["hold"]["releases"][0]
        seed["appliedMutations"].append({
            "batch": 3, "frame": release["frame"] + 2, "step": FLING, "sample": release["sample"] + 2,
            "inserted": [], "removed": ["e00010"], "heightChanges": {}, "scroll": 0, "requests": []})
        seed["home"]["removed"] += 1
        self.assertEqual(problems(reports), [])
        # The synthetic gate keeps judging every batch of the step.
        found = []
        report_module.check_hold(seed["phases"][FLING], "fling", found, seed["appliedMutations"],
                                 seed["requestedMutations"], exercises=False)
        self.assertEqual(found, [])
        hold_module.check_structure(seed["phases"][FLING]["hold"], seed["phases"][FLING]["hold"]["releases"],
                                      seed["appliedMutations"], seed["phases"][FLING]["samples"], FLING, "fling",
                                      found)
        self.assertTrue(any("outside a release" in problem for problem in found), found)

    def test_missing_home_workload_fails(self):
        self.fails_with(lambda r: self.seed(r).pop("home"), "reports no home workload")

    def test_partial_trace_fails(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(replayedBatches=26), "replayed 26/27 batches")

    def test_short_virtual_time_fails(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(virtualMilliseconds=60000), "60000/63000 ms")

    def test_replay_problem_fails(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(problems=["stopped"]), "replay problems")

    def test_unmet_home_requirement_fails(self):
        def unmet(reports):
            self.seed(reports)["home"]["requirements"][3]["met"] = False
        self.fails_with(unmet, "home requirements not met: ['removals applied']")

    def test_stripped_home_requirements_fail(self):
        def strip(reports):
            self.seed(reports)["home"]["requirements"].pop()
        self.fails_with(strip, "are not the replay's")

    def test_no_removal_fails(self):
        def none(reports):
            seed = self.seed(reports)
            seed["home"]["removed"] = 0
            next(entry for entry in seed["appliedMutations"] if entry["removed"])["removed"] = []
        self.fails_with(none, "applied no removed")

    def test_no_top_insert_fails(self):
        def none(reports):
            home = self.seed(reports)["home"]
            # The rows stay in the log: counted as appended, the counts still agree with it.
            home["appended"] += home["topInserted"]
            home["topInserted"] = 0
        self.fails_with(none, "seed 1 applied no topInserted")

    def test_counts_disagreeing_with_the_log_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(topInserted=30), "its workload log inserts 6")

    def test_first_page_counted_as_top_inserts_fails(self):
        def counted(reports):
            home = self.seed(reports)["home"]
            home["topInserted"] += home["firstPage"]
            home["firstPage"] = 0
        self.fails_with(counted, "seed 1 showed no first page")

    def test_no_late_change_waiting_on_screen_fails(self):
        def none(reports):
            for seed in reports[0]["seeds"]:
                seed["home"]["waitedOnScreen"] = 0
        self.fails_with(none, "no late change waited on screen")

    def test_non_finite_number_fails(self):
        self.fails_with(lambda r: self.seed(r)["phases"][0].update(maxDeviation="nan"), "non-finite numbers")

    def test_rejudged_drag_failure_fails(self):
        def drawn(reports):
            samples = self.seed(reports)["phases"][1]["samples"]
            for entry in samples[len(samples) // 2:]:
                if entry.get("topAnchor"):
                    entry["topAnchor"]["minY"] += 25
                for item in entry.get("rows") or []:
                    item["minY"] += 25
        self.fails_with(drawn, "judged again from its samples")

    def cli_exit(self, reports):
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "home.json")
            with open(path, "w") as handle:
                json.dump(reports[0], handle)
            with contextlib.redirect_stdout(io.StringIO()):
                return report_module.main(
                    ["--strict-home", "--seeds", "1-2", "--rejudge", base.rejudge_path(), path])

    def test_cli_passes_green_and_fails_weaker(self):
        self.assertEqual(self.cli_exit(green()), 0)
        reports = copy.deepcopy(green())
        self.seed(reports)["home"]["heldReleased"] = 0
        self.assertEqual(self.cli_exit(reports), 1)


if __name__ == "__main__":
    unittest.main()
