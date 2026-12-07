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


def row(row_id, height=100):
    return {"rowID": {"rawValue": row_id}, "minY": 120, "height": height, "order": 3, "visible": True}


CHECKPOINT = {"rowID": {"rawValue": "e00003"}, "offset": 20, "rulerY": 100}


def sample(applied=(), changed=(), height=100, secondary=True):
    entry = {"timestamp": 0, "appliedRequests": list(applied), "changedRows": [{"rawValue": item} for item in changed],
             "rows": [row("e00003", height)], "topAnchor": {"rowID": {"rawValue": "e00003"}, "minY": 120, "height": 100},
             "rulerY": 100}
    if secondary:
        entry["secondaryAnchor"] = {"rowID": {"rawValue": "e00009"}, "minY": 500, "height": 100}
    return entry


def step_workload(index, kind, ids):
    """Requirements, requested mutations and dumped samples of one step, as the harness reports them."""
    requirements, requested, samples = [], [], [sample(), sample()]
    def tagged(name, mutation, row_id=None):
        request = next(ids)
        requirements.append({"name": name.format(request=request), "met": True})
        requested.append({"step": index, "offset": 0, "kind": mutation, "rowID": row_id, "request": request})
        samples.append(sample(applied=[request], changed=[row_id] if row_id else []))
    evidence = report_module.STEP_EVIDENCE.get(index, {})
    for _ in range(evidence.get("growth", 0)):
        tagged("growth aboveTopAnchor(rows: 2) +40 on e00002 (request {request}) applied, presented and observed",
               "growth", "e00002")
    if kind == "topInserts":
        tagged("top insert of 3 (request {request}) applied and presented", "insertAtTop")
        requirements.append({"name": "every top insert applied in a sampled frame", "met": True})
    if kind == "expandBelowAnchor":
        tagged("expand e00004 (request {request}) presented and grows the visible row", "expand", "e00004")
    if kind == "gapLoad":
        tagged("gap gap-1 (request {request}) loaded with 30 rows in a sampled frame", "loadGap", "gap-1")
    if kind == "mute":
        tagged("mute of e00004's author (request {request}) applied, presented and dimmed", "mute", "e00004")
    if kind == "dynamicType":
        requirements.append({"name": "Dynamic Type xLarge changed an observed row height", "met": True})
        requested.append({"step": index, "offset": 0, "kind": "dynamicType xLarge"})
        samples.append(sample(height=130))
    if index in report_module.SECONDARY_STEPS:
        requirements.append({"name": "secondary anchor picked", "met": True})
    return requirements, requested, samples


def measured_phase(index, kind, ids=None, requested=None):
    requirements, mutations, samples = step_workload(index, kind, ids if ids is not None else iter(range(1, 999)))
    if requested is not None:
        requested += mutations
    phase = {
        "stepIndex": index, "kind": kind, "status": "passed", "maxDeviation": 0.2, "sampleCount": len(samples),
        "coveredFrames": len(samples), "expectedFrames": len(samples), "travel": 400, "failures": [],
        "inconclusive": [], "delivered": kind in ("drag", "fling"), "requirements": requirements, "attempts": [],
        "samples": samples,
    }
    for frame, entry in enumerate(samples):
        entry["frame"] = frame
    return phase


def seed_report(seed):
    phases = []
    requested = []
    ids = iter(range(1, 999))
    for index, kind in enumerate(report_module.EXPECTED_PHASES):
        if kind == "relaunchRestore":
            phases.append({"stepIndex": index, "kind": kind, "status": "skipped", "skipped": "measured after relaunch",
                           "failures": [], "inconclusive": [], "requirements": [], "attempts": []})
        else:
            phases.append(measured_phase(index, kind, ids, requested))
    return {"seed": seed, "passed": True, "plannedPhases": list(report_module.EXPECTED_PHASES), "phases": phases,
            "restorePending": True, "coldLaunch": False, "seconds": 60, "requestedMutations": requested,
            "checkpoint": dict(CHECKPOINT)}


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
    phase["requirements"] = []
    report["seeds"] = [{"seed": seed, "passed": True, "plannedPhases": [], "phases": [phase],
                        "restorePending": False, "coldLaunch": True, "seconds": 3, "checkpoint": dict(CHECKPOINT)}]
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

    # Stripped evidence (G1c B5): the checker requires the scenario's evidence, not what the report lists.

    def test_stripped_requirements_fail(self):
        def change(reports):
            for seed in reports[0]["seeds"]:
                for phase in seed["phases"]:
                    phase.pop("requirements", None)
        self.fails(change, "every phase's requirements deleted")
        def empty(reports):
            for phase in reports[0]["seeds"][0]["phases"]:
                phase["requirements"] = []
        self.fails(empty, "empty requirement arrays")

    def test_missing_samples_fail(self):
        self.fails(lambda reports: reports[0]["seeds"][0]["phases"][3].pop("samples"), "no dumped samples")

    def test_fewer_growth_requirements_than_the_scenario_fail(self):
        self.fails(lambda reports: reports[0]["seeds"][0]["phases"][1]["requirements"].pop(0),
                   "two of three growth requirements")
        self.fails(lambda reports: reports[0]["seeds"][1]["phases"][7].update(requirements=[]), "fling without growth")

    def test_request_not_requested_in_the_step_fails(self):
        self.fails(lambda reports: reports[0]["seeds"][0].update(requestedMutations=[]), "no requested mutations")

    def test_request_in_no_sample_fails(self):
        def change(reports):
            for sample in reports[0]["seeds"][0]["phases"][4]["samples"]:
                sample["appliedRequests"] = []
        self.fails(change, "expand request presented by no sample")

    def test_duplicate_request_fails(self):
        def change(reports):
            requirements = reports[0]["seeds"][0]["phases"][1]["requirements"]
            requirements.append(dict(requirements[0]))
            requirements.pop(1)
        self.fails(change, "one growth request counted twice")

    def test_gap_row_in_no_sample_fails(self):
        def change(reports):
            for sample in reports[0]["seeds"][0]["phases"][8]["samples"]:
                sample["changedRows"] = []
        self.fails(change, "gap row never presented")

    def test_dynamic_type_without_observed_change_fails(self):
        def change(reports):
            for sample in reports[0]["seeds"][0]["phases"][9]["samples"]:
                sample["rows"] = [row("e00003")]
        self.fails(change, "no observed height change")

    def test_missing_secondary_fails(self):
        self.fails(lambda reports: reports[0]["seeds"][0]["phases"][1]["samples"][0].pop("secondaryAnchor"),
                   "a sample without the secondary anchor")

    def test_stripped_evidence_cli_replay_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            paths = []
            for index, report in enumerate(green()):
                for seed in report["seeds"]:
                    for phase in seed["phases"]:
                        phase.pop("requirements", None)
                path = os.path.join(directory, f"report{index}.json")
                with open(path, "w") as handle:
                    json.dump(report, handle)
                paths.append(path)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(report_module.main(["--strict-candidate", IMPL, "--seeds", "1-2"] + paths), 1)

    # Raw evidence for the verdict (G1d item 2): samples, frame identities and geometry are re-checked.

    def test_restore_without_dumped_samples_fails(self):
        def change(reports):
            for report in reports[1:]:
                report["seeds"][0]["phases"][0].pop("samples")
        self.fails(change, "cold restore phases without samples")

    def test_samples_without_anchor_geometry_fail(self):
        def change(reports):
            for seed in reports[0]["seeds"]:
                for phase in seed["phases"]:
                    if phase["kind"] == "dynamicType":
                        continue
                    for entry in phase.get("samples", []):
                        entry.pop("rows", None)
                        entry.pop("topAnchor", None)
        self.fails(change, "rows and top anchor removed from every non-Dynamic-Type sample")
        self.fails(lambda reports: reports[0]["seeds"][0]["phases"][7]["samples"][1]["topAnchor"].pop("minY"),
                   "one fling sample without the anchor position")

    def test_restore_samples_without_geometry_fail(self):
        self.fails(lambda reports: reports[1]["seeds"][0]["phases"][0]["samples"][0].pop("rulerY"),
                   "restore sample without its ruler")
        def anchorless(reports):
            for entry in reports[1]["seeds"][0]["phases"][0]["samples"]:
                entry.pop("topAnchor")
        self.fails(anchorless, "restore samples without the anchor")

    def test_frame_identities_must_account_for_coverage(self):
        def duplicate(reports):
            samples = reports[0]["seeds"][0]["phases"][1]["samples"]
            samples[1]["frame"] = samples[0]["frame"]
        self.fails(duplicate, "two samples of one frame")
        def unframed(reports):
            for entry in reports[1]["seeds"][0]["phases"][0]["samples"]:
                entry.pop("frame")
        self.fails(unframed, "restore samples without frame identities")
        def overclaimed(reports):
            phase = reports[0]["seeds"][0]["phases"][0]
            phase.update(coveredFrames=phase["coveredFrames"] + 5, expectedFrames=phase["expectedFrames"] + 5)
        self.fails(overclaimed, "coverage claims more frames than were dumped")

    def test_restore_rejudged_from_samples(self):
        self.fails(lambda reports: reports[1]["seeds"][0]["phases"][0]["samples"][1]["topAnchor"].update(minY=122),
                   "restored row 2 pt off in one dumped sample")
        self.fails(lambda reports: reports[1]["seeds"][0]["phases"][0]["samples"][0]["topAnchor"].update(
            rowID={"rawValue": "e00009"}), "first presented sample shows another row")
        self.fails(lambda reports: reports[1]["seeds"][0].update(checkpoint=None), "restore without checkpoint")
        self.fails(lambda reports: reports[1]["seeds"][0]["checkpoint"].update(offset=25),
                   "restored checkpoint differs from the saved one")
        self.fails(lambda reports: reports[0]["seeds"][0].pop("checkpoint"), "probe saved no checkpoint")

    def test_blank_frames_before_a_restore_presents_pass(self):
        reports = green()
        phase = reports[1]["seeds"][0]["phases"][0]
        blank = {"timestamp": 0, "appliedRequests": [], "changedRows": [], "rows": [], "topAnchor": None}
        phase["samples"] = [dict(blank, frame=0), dict(blank, frame=1)] + phase["samples"]
        for frame, entry in enumerate(phase["samples"]):
            entry["frame"] = frame
        phase.update(sampleCount=len(phase["samples"]), coveredFrames=len(phase["samples"]),
                     expectedFrames=len(phase["samples"]))
        self.assertEqual(problems(reports), [])

    def test_static_anchor_moving_in_the_samples_fails(self):
        self.fails(lambda reports: reports[0]["seeds"][0]["phases"][3]["samples"][2]["topAnchor"].update(minY=121.5),
                   "top inserts: pinned anchor 1.5 pt off in one dumped sample")

    def test_missing_evidence_cli_replays_fail(self):
        def restore_samples_removed(report):
            if report["mode"] == "restore":
                report["seeds"][0]["phases"][0].pop("samples")
        def geometry_removed(report):
            for seed in report["seeds"]:
                for phase in seed["phases"]:
                    if phase["kind"] != "dynamicType":
                        for entry in phase.get("samples", []):
                            entry.pop("rows", None)
                            entry.pop("topAnchor", None)
        for strip in (restore_samples_removed, geometry_removed):
            with tempfile.TemporaryDirectory() as directory:
                paths = []
                for index, report in enumerate(green()):
                    strip(report)
                    path = os.path.join(directory, f"report{index}.json")
                    with open(path, "w") as handle:
                        json.dump(report, handle)
                    paths.append(path)
                with contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(report_module.main(["--strict-candidate", IMPL, "--seeds", "1-2"] + paths), 1,
                                     strip.__name__)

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
