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
from unittest import mock

SCRIPT = os.path.join(os.path.dirname(__file__), os.pardir, "spike-report.py")
spec = importlib.util.spec_from_file_location("spike_report", SCRIPT)
report_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report_module)

FIXTURES = os.path.join(os.path.dirname(__file__), "fixtures")
# A drag and a fling built like real ones, with their judge input (written by the package's
# ReportRejudgeFixtureTests); both pass the Swift judge.
with open(os.path.join(FIXTURES, "rejudge-interactions.json")) as fixture_file:
    INTERACTIONS = json.load(fixture_file)

_rejudge = {}


def rejudge_path():
    """The `spike-rejudge` executable, built once per test run (`swift build`, deterministic)."""
    if "path" not in _rejudge:
        _rejudge["path"] = report_module.build_rejudge()
    return _rejudge["path"]


def strict_arguments(seeds="1-2"):
    return ["--strict-candidate", IMPL, "--seeds", seeds, "--rejudge", rejudge_path()]


IMPL = "collection"
SEEDS = [1, 2]
ORDER = {
    "sampling": "test", "frameChecks": 10, "frameCommittedAtSample": 10, "nextChecks": 10,
    "nextCommittedAtNextUpdate": 10, "outOfCycleCommits": 0, "scrollFrameChecks": 5,
    "scrollFrameCommittedAtSample": 5, "scrollNextChecks": 5, "scrollNextCommittedAtNextUpdate": 5,
    "displayFramesWithoutUpdate": 0, "samplingAfterCommitVerified": True, "verifiedDuringScroll": True,
}


def row(row_id, height=100, min_y=120):
    return {"rowID": {"rawValue": row_id}, "minY": min_y, "height": height, "order": 3, "visible": True}


CHECKPOINT = {"rowID": {"rawValue": "e00003"}, "offset": 20, "rulerY": 100}


def sample(applied=(), changed=(), height=100, secondary=True):
    """One dumped sample: the top anchor (and the secondary anchor) with the rows they were read from."""
    entry = {"timestamp": 0, "appliedRequests": list(applied), "changedRows": [{"rawValue": item} for item in changed],
             "rows": [row("e00003", height)],
             "topAnchor": {"rowID": {"rawValue": "e00003"}, "minY": 120, "height": height}, "rulerY": 100}
    if secondary:
        entry["rows"].append(row("e00009", 100, 500))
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


def interaction(kind, samples):
    """The fixture's drag or fling samples and judge input, carrying the workload's applied requests."""
    dumped = copy.deepcopy(INTERACTIONS[kind])
    applied = [request for entry in samples for request in entry["appliedRequests"]]
    dumped["samples"][len(dumped["samples"]) // 3]["appliedRequests"] = applied
    return dumped


def add_exercise_row(samples, release, points):
    """The hold exercise row e00004 below the last recorded row, from the sample before the release on: 100 pt
    tall, `points` taller from the release (the list is at rest there)."""
    for at in range(release - 1, len(samples)):
        rows = samples[at]["rows"]
        last = max(rows, key=lambda entry: entry["minY"])
        rows.append({"rowID": {"rawValue": "e00004"}, "minY": last["minY"] + last["height"],
                     "height": 100 + (points if at >= release else 0), "order": last["order"] + 1,
                     "visible": False})


LATE_STEP = 12


def add_late_exercise(index, ids, requirements, requested, samples, applied):
    """The last resolves step's late exercise (rule R11): an insert below e00090 and a removal of e00095, far off
    screen (in no sample's rows), applied at once in one presented batch; an insert below e00003 (e00009 is on
    screen below its bottom) and a removal of e00009, on screen in every sample, waiting to the phase end. Each is
    queued at the sample count that the presenting sample then takes."""
    names = [("late insert below e00090 off screen (request {request}) applied at once", "lateInsert", "e00090", 2),
             ("late removal of e00095 off screen (request {request}) applied at once", "lateRemove", "e00095", None),
             ("late insert below e00003 on screen (request {request}) waited to the phase end", "lateInsert",
              "e00003", 1),
             ("late removal of e00009 on screen (request {request}) waited to the phase end", "lateRemove", "e00009",
              None)]
    off = []
    for name, mutation, row_id, count in names:
        request = next(ids)
        requirements.append({"name": name.format(request=request), "met": True})
        requested.append({"step": index, "offset": 0.4, "kind": mutation, "rowID": row_id, "points": count,
                          "request": request, "sample": len(samples)})
        if "off screen" in name:
            off.append(request)
    presenting = sample(applied=off)
    samples.append(presenting)
    if applied is not None:
        applied.append({"batch": 2, "frame": len(samples) - 1, "step": index, "sample": len(samples) - 1,
                        "inserted": ["l00000", "l00001"], "removed": ["e00095"], "heightChanges": {}, "scroll": 0,
                        "requests": off})


def measured_phase(index, kind, ids=None, requested=None, applied=None):
    requirements, mutations, samples = step_workload(index, kind, ids if ids is not None else iter(range(1, 999)))
    if index == LATE_STEP and kind == "resolves":
        add_late_exercise(index, ids if ids is not None else iter(range(800, 899)), requirements, mutations, samples,
                          applied)
    if requested is not None:
        requested += mutations
    dumped = interaction(kind, samples) if kind in ("drag", "fling") else None
    if dumped:
        samples = dumped["samples"]
    else:
        for frame, entry in enumerate(samples):
            entry["frame"] = frame
            entry["timestamp"] = frame / 60
    phase = {
        "stepIndex": index, "kind": kind, "status": "passed", "maxDeviation": 0.2, "sampleCount": len(samples),
        "coveredFrames": len(samples), "expectedFrames": len(samples), "travel": 400, "failures": [],
        "inconclusive": [], "delivered": kind in ("drag", "fling"), "requirements": requirements, "attempts": [],
        "samples": samples,
    }
    if dumped:
        phase.update(travel=report_module.anchor_travel(samples), gesture=dumped["gesture"],
                     judgeInput=dumped["judgeInput"])
        if "liftIndex" in dumped:
            phase["liftIndex"] = dumped["liftIndex"]
    if kind == "fling":
        # The momentum hold (check_hold): the hold exercise, +40 pt on e00004, and the insert exercise, two rows
        # at the top, held during the deceleration and released with the list at rest in one batch, presented by
        # a judged sample that five samples at rest follow.
        request = next(ids) if ids is not None else 900
        insert = next(ids) if ids is not None else 901
        inserted = ["i0001", "i0002"]
        if requested is not None:
            requested.append({"step": index, "offset": 0.4, "kind": "holdExercise", "rowID": "e00004",
                              "points": 40, "request": request})
            requested.append({"step": index, "offset": 0.45, "kind": "insertExercise", "rowID": None,
                              "points": 2, "request": insert})
        requirements.append({"name": "hold exercise: growth of a visible row held during the deceleration and "
                                     "released in the phase", "met": True})
        requirements.append({"name": "insert exercise: top insert held during the deceleration and released in "
                                     "the phase", "met": True})
        # The recorded interaction's samples stay as the judge input has them: the release is a sample that
        # five recorded samples at rest follow.
        release = len(samples) - 6
        samples[release]["changedRows"] += [{"rawValue": row} for row in ["e00004"] + inserted]
        samples[release]["appliedRequests"] += [request, insert]
        add_exercise_row(samples, release, 40)
        if applied is not None:
            applied.append({"batch": 1, "frame": samples[release]["frame"], "step": index, "sample": release,
                            "inserted": list(inserted), "removed": [], "heightChanges": {"e00004": 40},
                            "scroll": 0, "requests": [request, insert], "decelerating": False})
        phase["hold"] = {
            "held": 2, "released": 2, "releasedWhileDecelerating": 0, "pendingAtEnd": 0,
            "releaseSamples": [release], "releaseReasons": ["stopped"],
            "items": [{"item": 1, "row": "e00004", "kind": "growth", "points": 40, "request": request},
                      {"item": 2, "row": "", "kind": "insert", "points": None, "count": 2, "request": insert}],
            "releases": [{"reason": "stopped", "decelerating": False, "tracking": False, "items": [1, 2],
                          "rows": ["e00004", ""], "requests": [request, insert], "sample": release,
                          "frame": samples[release]["frame"],
                          "batch": {"sequence": 1, "rows": ["e00004"] + inserted, "requests": [request, insert]}}],
            "pending": [], "exercise": {"request": request, "row": "e00004", "points": 40, "item": 1, "release": 0},
            "insertExercise": {"request": insert, "count": 2, "item": 2, "release": 0},
            "structureWhileDecelerating": [],
            "waits": {"listStopped": True, "drained": True, "releaseSettled": True}}
    return phase


def seed_report(seed):
    phases = []
    requested = []
    applied = []
    ids = iter(range(1, 999))
    for index, kind in enumerate(report_module.EXPECTED_PHASES):
        if kind == "relaunchRestore":
            phases.append({"stepIndex": index, "kind": kind, "status": "skipped", "skipped": "measured after relaunch",
                           "failures": [], "inconclusive": [], "requirements": [], "attempts": []})
        else:
            phases.append(measured_phase(index, kind, ids, requested, applied))
    return {"seed": seed, "passed": True, "plannedPhases": list(report_module.EXPECTED_PHASES), "phases": phases,
            "restorePending": True, "coldLaunch": False, "seconds": 60, "requestedMutations": requested,
            "appliedMutations": applied, "checkpoint": dict(CHECKPOINT)}


def base_report(mode, seeds, state):
    return {"implementation": IMPL, "scenario": "full", "mode": mode, "timeScale": 1, "interactive": True,
            "plannedSeeds": seeds, "state": state, "seeds": [], "observerOrder": dict(ORDER),
            "hitchMillisecondsPerSecond": 0, "hitchMeasuredSeconds": 0, "notes": [], "passed": True,
            "viewport": [100, 100, 800]}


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
    return report_module.strict_candidate(IMPL, SEEDS, reports, report_module.swift_rejudge(rejudge_path()))


class StrictCandidateTests(unittest.TestCase):
    def test_complete_run_passes(self):
        self.assertEqual(problems(green()), [])

    def fails(self, change, reason):
        reports = copy.deepcopy(green())
        change(reports)
        self.assertNotEqual(problems(reports), [], reason)

    def fails_with(self, change, text):
        reports = copy.deepcopy(green())
        change(reports)
        found = problems(reports)
        self.assertTrue(any(text in problem for problem in found), f"{text!r} not in {found}")

    def late(self, reports, seed=0):
        """The late exercise's step, its requirements' requests by row, and the seed."""
        phase = reports[0]["seeds"][seed]["phases"][LATE_STEP]
        requests = {item["rowID"]: item["request"] for item in reports[0]["seeds"][seed]["requestedMutations"]
                    if item["kind"].startswith("late")}
        return phase, requests, reports[0]["seeds"][seed]

    def test_late_change_on_screen_applied_fails(self):
        # What the r11Ignored mutant produces: the on-screen insert applied in a presented batch.
        def change(reports):
            phase, requests, seed = self.late(reports)
            phase["samples"][-1]["appliedRequests"].append(requests["e00003"])
            seed["appliedMutations"][-1]["requests"].append(requests["e00003"])
        self.fails_with(change, "applied although on screen")
        self.fails_with(change, "applied (workload log)")

    def test_late_change_on_screen_position_not_shown_fails(self):
        def change(reports):
            phase, _, _ = self.late(reports)
            phase["samples"][1]["rows"] = [entry for entry in phase["samples"][1]["rows"]
                                           if entry["rowID"]["rawValue"] != "e00009"]
        self.fails_with(change, "is not on screen in sample 1")

    def test_late_change_off_screen_seen_before_it_applied_fails(self):
        def change(reports):
            phase, _, _ = self.late(reports)
            phase["samples"][0]["rows"].append(row("e00095", 100, 700))
        self.fails_with(change, "was on screen before it applied")

    def test_late_change_off_screen_without_its_batch_fails(self):
        def change(reports):
            _, _, seed = self.late(reports)
            seed["appliedMutations"][-1]["removed"] = []
        self.fails_with(change, "no logged batch of request")

    def test_late_change_off_screen_never_presented_fails(self):
        def change(reports):
            phase, _, _ = self.late(reports)
            phase["samples"][-1]["appliedRequests"] = []
        self.fails_with(change, "is in no dumped sample")

    def delay_late(self, reports, extra):
        """Presents the off-screen late changes `extra` samples later: copies of the sample before the presenting
        one are inserted before it (frames, counts and the logged batch follow)."""
        phase, _, seed = self.late(reports)
        samples = phase["samples"]
        samples[-1:-1] = [copy.deepcopy(samples[-2]) for _ in range(extra)]
        for frame, entry in enumerate(samples):
            entry["frame"] = frame
            entry["timestamp"] = frame / 60
        phase.update(sampleCount=len(samples), coveredFrames=len(samples), expectedFrames=len(samples))
        seed["appliedMutations"][-1].update(frame=len(samples) - 1, sample=len(samples) - 1)

    def test_late_change_off_screen_presented_within_the_bound_passes(self):
        reports = copy.deepcopy(green())
        self.delay_late(reports, report_module.LATE_APPLY_SAMPLES)
        self.assertEqual(problems(reports), [])

    def test_late_change_off_screen_presented_late_fails(self):
        # The review's fixture: 200 samples (about 3.3 s) between the request and the presenting sample.
        self.fails_with(lambda reports: self.delay_late(reports, 200), "not within 3 samples")

    def test_late_change_off_screen_without_queued_sample_fails(self):
        def change(reports):
            _, _, seed = self.late(reports)
            for item in seed["requestedMutations"]:
                item.pop("sample", None)
        self.fails_with(change, "has no queued sample")

    def test_missing_late_requirement_fails(self):
        def change(reports):
            phase, _, _ = self.late(reports)
            phase["requirements"] = [item for item in phase["requirements"] if "on screen (request" not in item["name"]]
        self.fails_with(change, "0 met lateInsertOnScreen requirements")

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

    def test_fling_without_hold_evidence_fails(self):
        def change(reports):
            fling = next(phase for phase in reports[0]["seeds"][0]["phases"] if phase["kind"] == "fling")
            del fling["hold"]
        self.fails(change, "fling phase without hold evidence")

    def test_fling_released_while_decelerating_fails(self):
        def change(reports):
            fling = next(phase for phase in reports[0]["seeds"][1]["phases"] if phase["kind"] == "fling")
            fling["hold"]["releasedWhileDecelerating"] = 1
        self.fails(change, "held growth released mid-momentum")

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
                self.assertEqual(report_module.main(strict_arguments() + paths), 1)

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
            entry["timestamp"] = frame / 60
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
                    self.assertEqual(report_module.main(strict_arguments() + paths), 1,
                                     strip.__name__)

    # Incomplete evidence (G1e item 2): each replay of the review starts from green() and must fail through
    # the CLI, as the review ran it.

    def cli_exit(self, reports):
        with tempfile.TemporaryDirectory() as directory:
            paths = []
            for index, report in enumerate(reports):
                path = os.path.join(directory, f"report{index}.json")
                with open(path, "w") as handle:
                    json.dump(report, handle)
                paths.append(path)
            with contextlib.redirect_stdout(io.StringIO()):
                return report_module.main(strict_arguments() + paths)

    def replay_fails(self, change, reason):
        reports = copy.deepcopy(green())
        change(reports)
        self.assertNotEqual(problems(reports), [], reason)
        self.assertEqual(self.cli_exit(reports), 1, reason)

    def test_cli_runs_green_fixture(self):
        self.assertEqual(self.cli_exit(green()), 0)

    @staticmethod
    def fling_samples(reports):
        return reports[0]["seeds"][0]["phases"][7]["samples"]

    def test_replay_unusable_fling_trajectory_fails(self):
        """B2.1: seed 1 step 7 without timestamps, with rows [{}], frame identities with holes (100 + 2 *
        index, summary counters unchanged) and sample 1's top anchor 9 pt off its row."""
        def no_timestamps(reports):
            for entry in self.fling_samples(reports):
                entry.pop("timestamp")
        def empty_rows(reports):
            for entry in self.fling_samples(reports):
                entry["rows"] = [{}]
        def holes(reports):
            for index, entry in enumerate(self.fling_samples(reports)):
                entry["frame"] = 100 + 2 * index
        def anchor_off_its_row(reports):
            self.fling_samples(reports)[1]["topAnchor"]["minY"] += 9
        def all_of_them(reports):
            for change in (no_timestamps, empty_rows, holes, anchor_off_its_row):
                change(reports)
        for change in (all_of_them, no_timestamps, empty_rows, holes, anchor_off_its_row):
            self.replay_fails(change, change.__name__)

    def test_fling_samples_out_of_order_fail(self):
        def backwards(reports):
            samples = self.fling_samples(reports)
            samples[1]["timestamp"] = samples[0]["timestamp"] - 0.001
        self.replay_fails(backwards, "a fling sample earlier than the one before it")
        def unidentified_row(reports):
            self.fling_samples(reports)[2]["rows"].append({"minY": 300, "height": 50, "visible": True})
        self.replay_fails(unidentified_row, "a row without an id")
        def frame_counter_short(reports):
            reports[0]["seeds"][0]["phases"][7].update(coveredFrames=2, expectedFrames=2)
        self.replay_fails(frame_counter_short, "summary counters below the dumped frames")

    def test_out_of_cycle_commit_sharing_its_update_is_rejected(self):
        """A second commit in one update (`outOfCycle`, sampled with the same frame identity and update time)
        is rejected by the strict frame and time order: a false rejection the gate accepts (the current reports have none), never
        a false acceptance."""
        def out_of_cycle(reports):
            phase = reports[0]["seeds"][0]["phases"][7]
            extra = copy.deepcopy(phase["samples"][1])
            extra["outOfCycle"] = True
            phase["samples"].insert(2, extra)
            phase["sampleCount"] = len(phase["samples"])
        reports = copy.deepcopy(green())
        out_of_cycle(reports)
        self.assertTrue(any("strictly increasing frame identities" in problem or "strictly increasing timestamps"
                            in problem for problem in problems(reports)))

    def test_replay_secondary_without_position_fails(self):
        """B2.2: secondaryAnchor.minY removed from every required secondary step of seed 1."""
        def no_position(reports):
            for phase in reports[0]["seeds"][0]["phases"]:
                if phase["stepIndex"] in report_module.SECONDARY_STEPS:
                    for entry in phase["samples"]:
                        entry["secondaryAnchor"].pop("minY")
        self.replay_fails(no_position, "secondary identity only")
        def no_height(reports):
            for entry in reports[0]["seeds"][0]["phases"][1]["samples"]:
                entry["secondaryAnchor"].pop("height")
        self.replay_fails(no_height, "secondary without height")
        def off_its_row(reports):
            reports[0]["seeds"][0]["phases"][3]["samples"][1]["secondaryAnchor"]["minY"] += 2
        self.replay_fails(off_its_row, "secondary position differs from its row")
        def moved(reports):
            entry = reports[0]["seeds"][0]["phases"][8]["samples"][2]
            entry["secondaryAnchor"]["minY"] += 1.5
            next(row for row in entry["rows"] if row["rowID"]["rawValue"] == "e00009")["minY"] += 1.5
        self.replay_fails(moved, "pinned secondary anchor 1.5 pt off in one dumped sample")

    def test_replay_restore_without_save_side_offset_fails(self):
        """B2.3: the scenario checkpoint without its offset; the restore checkpoint at offset 0 and the
        restored samples at their ruler. There is no save-side offset to judge against."""
        def stripped(reports):
            reports[0]["seeds"][0]["checkpoint"].pop("offset")
            reports[1]["seeds"][0]["checkpoint"]["offset"] = 0
            for entry in reports[1]["seeds"][0]["phases"][0]["samples"]:
                entry["topAnchor"]["minY"] = entry["rulerY"]
                entry["rows"][0]["minY"] = entry["rulerY"]
        self.replay_fails(stripped, "save-side checkpoint without an offset")
        def null_offset(reports):
            reports[0]["seeds"][0]["checkpoint"]["offset"] = None
        self.replay_fails(null_offset, "save-side offset null")

    def test_restore_judged_against_the_save_side_offset(self):
        """Both checkpoints agree only in the restore's copy: the restore is judged against the save side."""
        def moved_copy(reports):
            reports[0]["seeds"][0]["checkpoint"]["offset"] = 25
        self.replay_fails(moved_copy, "restore copy differs from the save side")

    def test_replay_restore_row_outside_the_viewport_fails(self):
        """B2.3, second replay: matching checkpoint offsets of -280, ruler 100, the saved row at -180 with
        height 100 (wholly above the viewport 100-800) and marked not visible."""
        def offscreen(reports, visible=False):
            for report in reports[:2]:
                report["seeds"][0]["checkpoint"]["offset"] = -280
            for entry in reports[1]["seeds"][0]["phases"][0]["samples"]:
                entry["rulerY"] = 100
                entry["topAnchor"].update(minY=-180, height=100)
                entry["rows"][0].update(minY=-180, height=100, visible=visible)
        self.replay_fails(offscreen, "saved row outside the viewport and not visible")
        self.replay_fails(lambda reports: offscreen(reports, visible=True), "saved row outside the viewport")
        def not_visible(reports):
            for entry in reports[1]["seeds"][0]["phases"][0]["samples"]:
                entry["rows"][0]["visible"] = False
        self.replay_fails(not_visible, "saved row in the viewport but marked not visible")
        def own_viewport(reports):
            for entry in reports[1]["seeds"][0]["phases"][0]["samples"]:
                entry["listViewport"] = {"minY": 300, "maxY": 800}
        self.replay_fails(own_viewport, "saved row outside the sample's own viewport")
        def no_viewport(reports):
            reports[1].pop("viewport")
        self.replay_fails(no_viewport, "no viewport to check the saved row against")

    # Judged again (second review, item 2): drags and flings are re-judged by the Swift judge from their
    # dumped samples and judge input, travel is recomputed from the samples, and every number is finite.

    def rejudged_problem(self, reports, step="seed 1 step 7 [fling]"):
        return [problem for problem in problems(reports) if problem.startswith(f"{step} judged again")]

    def test_replay_drawn_jump_fails(self):
        """9 pt added to seed 1 step 7 sample 1, in its top anchor and in the anchor's row (consistent
        geometry, a drawn jump); the report still says passed."""
        def jump(reports):
            entry = self.fling_samples(reports)[1]
            entry["topAnchor"]["minY"] += 9
            next(row for row in entry["rows"] if row["rowID"] == entry["topAnchor"]["rowID"])["minY"] += 9
        self.replay_fails(jump, "drawn 9 pt jump")
        reports = copy.deepcopy(green())
        jump(reports)
        self.assertTrue(any("failed" in problem for problem in self.rejudged_problem(reports)), problems(reports))

    def test_replay_jump_in_the_deceleration_fails(self):
        """A 3 pt jump of the whole content mid-deceleration (anchor and every row) in seed 2's fling."""
        def jump(reports):
            for entry in reports[0]["seeds"][1]["phases"][7]["samples"][100:]:
                entry["topAnchor"]["minY"] -= 3
                for row_entry in entry["rows"]:
                    row_entry["minY"] -= 3
        self.replay_fails(jump, "3 pt jump mid-deceleration")

    def test_replay_zero_timestamps_with_claimed_travel_fails(self):
        """Every timestamp of seed 1's fling set to zero; the phase still claims its travel."""
        def zero(reports):
            for entry in self.fling_samples(reports):
                entry["timestamp"] = 0
        self.replay_fails(zero, "all timestamps zero")
        reports = copy.deepcopy(green())
        zero(reports)
        self.assertTrue(self.rejudged_problem(reports), problems(reports))

    def test_claimed_travel_is_recomputed(self):
        def overclaimed(reports):
            reports[0]["seeds"][0]["phases"][6]["travel"] += 50
        self.replay_fails(overclaimed, "drag claims 50 pt more travel than its samples show")
        def unmoved(reports):
            phase = reports[0]["seeds"][0]["phases"][6]
            for entry in phase["samples"]:
                entry["topAnchor"] = copy.deepcopy(phase["samples"][0]["topAnchor"])
                entry["rows"] = copy.deepcopy(phase["samples"][0]["rows"])
            phase["travel"] = 400
        self.replay_fails(unmoved, "a drag that never moved claims 400 pt")

    def test_replay_nan_checkpoint_offsets_fail(self):
        """Both of seed 1's checkpoint offsets NaN, the restored row at 600 pt."""
        def nan_offsets(reports):
            for report in reports[:2]:
                report["seeds"][0]["checkpoint"]["offset"] = float("nan")
            for entry in reports[1]["seeds"][0]["phases"][0]["samples"]:
                entry["topAnchor"]["minY"] = 600
                entry["rows"][0]["minY"] = 600
        self.replay_fails(nan_offsets, "NaN checkpoint offsets")

    def test_non_finite_numbers_fail_anywhere(self):
        def infinite_row(reports):
            reports[0]["seeds"][0]["phases"][0]["samples"][1]["rows"][1]["minY"] = float("inf")
        self.replay_fails(infinite_row, "an infinite secondary row position")
        def nan_counter(reports):
            reports[1]["hitchMillisecondsPerSecond"] = float("nan")
        self.replay_fails(nan_counter, "NaN in a summary number")
        def nan_string(reports):
            reports[0]["seeds"][1]["phases"][7]["samples"][50]["topAnchor"]["minY"] = "nan"
        self.replay_fails(nan_string, "the app's string for NaN")

    def test_drag_and_fling_need_their_judge_input(self):
        self.replay_fails(lambda reports: reports[0]["seeds"][0]["phases"][7].pop("judgeInput"), "no judge input")
        def other_lift(reports):
            reports[0]["seeds"][1]["phases"][7]["judgeInput"]["liftIndex"] += 2
        self.replay_fails(other_lift, "judge input lift differs from the reported lift")
        def no_pre_touch(reports):
            reports[0]["seeds"][0]["phases"][6]["judgeInput"].pop("preTouchSample")
        self.replay_fails(no_pre_touch, "drag judged without the commit before the touch-down")

    def test_strict_needs_the_swift_rejudge(self):
        found = report_module.strict_candidate(IMPL, SEEDS, green())
        self.assertEqual(found, ["drags and flings were not judged again (no Swift re-judge)"])

    # Hold evidence through the strict path (second re-review, R2-1): the workload log and the requested
    # exercise are required, and the exercise row is observed growing. Replays A, B and C of the review, each
    # alone and together, fail through strict_candidate and the CLI.

    @staticmethod
    def replay_a(reports):
        """A: no workload log in any seed, every release batch renumbered 999999."""
        for seed in reports[0]["seeds"]:
            seed.pop("appliedMutations", None)
            for release in seed["phases"][7]["hold"]["releases"]:
                release["batch"]["sequence"] = 999999

    @staticmethod
    def replay_b(reports):
        """B: the holdExercise request and the hold-exercise requirement removed from every fling."""
        for seed in reports[0]["seeds"]:
            seed["requestedMutations"] = [entry for entry in seed["requestedMutations"]
                                          if entry["kind"] != "holdExercise"]
            fling = seed["phases"][7]
            fling["requirements"] = [item for item in fling["requirements"]
                                     if not item["name"].startswith("hold exercise: ")]

    @staticmethod
    def replay_c(reports):
        """C: the exercise row removed from every fling sample."""
        for seed in reports[0]["seeds"]:
            exercise = seed["phases"][7]["hold"]["exercise"]["row"]
            for entry in seed["phases"][7]["samples"]:
                entry["rows"] = [row_entry for row_entry in entry["rows"]
                                 if row_entry["rowID"]["rawValue"] != exercise]

    def test_review_replays_a_b_c_fail(self):
        expected = {
            self.replay_a: "no workload log",
            self.replay_b: "not exactly one holdExercise request",
            self.replay_c: "the exercise row e00004 is not seen once",
        }
        for replay, message in expected.items():
            self.replay_fails(replay, replay.__doc__)
            reports = copy.deepcopy(green())
            replay(reports)
            found = problems(reports)
            self.assertTrue(any(message in problem for problem in found), f"{replay.__doc__}: {found}")
        def together(reports):
            for replay in expected:
                replay(reports)
        self.replay_fails(together, "A, B and C together")

    def test_missing_or_malformed_workload_log_fails(self):
        for value in (None, {}, [None]):
            def change(reports, value=value):
                reports[0]["seeds"][1]["appliedMutations"] = value
            self.replay_fails(change, f"appliedMutations {value!r}")

    def test_hold_exercise_requirement_is_required(self):
        def unmet(reports):
            for item in reports[0]["seeds"][0]["phases"][7]["requirements"]:
                if item["name"].startswith("hold exercise: "):
                    item["met"] = False
        self.replay_fails(unmet, "hold-exercise requirement not met")
        def dropped(reports):
            fling = reports[0]["seeds"][1]["phases"][7]
            fling["requirements"] = [item for item in fling["requirements"]
                                     if not item["name"].startswith("hold exercise: ")]
        reports = copy.deepcopy(green())
        dropped(reports)
        self.assertTrue(any("met holdExercise requirements" in problem for problem in problems(reports)),
                        problems(reports))
        self.replay_fails(dropped, "hold-exercise requirement removed")

    def test_strict_path_passes_the_log_and_requests_to_check_hold(self):
        """spike-report.py hands check_hold the seed's appliedMutations and requestedMutations, and the Swift
        judge's verdict of the fling (its handoff classification): a release batch that is not in the log is
        reported as such (not as a missing log), and so is a logged growth that differs from the announced one."""
        calls = []
        original = report_module.check_hold
        def recording(phase, step, found, *arguments, **keywords):
            calls.append((phase.get("kind"), arguments, keywords.get("handoffs"), phase.get("stepIndex")))
            return original(phase, step, found, *arguments, **keywords)
        reports = green()
        with mock.patch.object(report_module, "check_hold", recording):
            self.assertEqual(problems(reports), [])
        seeds = reports[0]["seeds"]
        flings = [(arguments, handoffs, step) for kind, arguments, handoffs, step in calls if kind == "fling"]
        self.assertEqual([arguments for arguments, _, _ in flings],
                         [(seed["appliedMutations"], seed["requestedMutations"]) for seed in seeds])
        self.assertEqual([(handoffs.get("seed"), handoffs.get("step"), handoffs.get("attempt"), "handoffs" in handoffs)
                          for _, handoffs, _ in flings],
                         [(seed["seed"], step, None, True) for seed, (_, _, step) in zip(seeds, flings)])
        def renumbered(reports):
            reports[0]["seeds"][0]["phases"][7]["hold"]["releases"][0]["batch"]["sequence"] = 999999
        reports = copy.deepcopy(green())
        renumbered(reports)
        self.assertTrue(any("not exactly one entry of the workload log" in problem for problem in problems(reports)),
                        problems(reports))
        reports = copy.deepcopy(green())
        reports[0]["seeds"][1]["appliedMutations"][0]["heightChanges"]["e00004"] = 4
        self.assertTrue(any("e00004 was logged with 4" in problem for problem in problems(reports)),
                        problems(reports))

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
            arguments = strict_arguments()
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(report_module.main(arguments + ["--expect", "fail"] + paths), 1)
                self.assertEqual(report_module.main(arguments + paths), 1)



# Late UIKit pan begin (decision 0002, gate tooling): the fixture's drag with its pan begun 7 frames late
# (`lateDrag`, written by ReportRejudgeFixtureTests) as an earlier attempt of step 6.
LATE_PAN_DELAY = 7


def late_attempt(name="lateDrag"):
    """A late interaction of the fixture (`lateDrag`, `lateDragLong`, `lateFlingShort`) as the harness reports an
    inconclusive earlier attempt."""
    dumped = copy.deepcopy(INTERACTIONS[name])
    samples = dumped["samples"]
    attempt = {"stepIndex": dumped["stepIndex"], "kind": dumped["kind"], "status": "inconclusive", "maxDeviation": 0, "sampleCount": len(samples),
            "coveredFrames": len(samples), "expectedFrames": len(samples),
            "travel": report_module.anchor_travel(samples), "failures": [],
            "inconclusive": [f"seed 1 step 6 [drag] top anchor sample 6: latePanBegin(delayFrames: {LATE_PAN_DELAY}) "
                             f"(inconclusive)"],
            "delivered": True, "requirements": [], "attempts": [], "samples": samples,
            "gesture": dumped["gesture"], "judgeInput": dumped["judgeInput"]}
    if "liftIndex" in dumped:
        attempt["liftIndex"] = dumped["liftIndex"]
    return attempt


def pan_index(attempt):
    frame = attempt["judgeInput"]["gesture"]["panBeganFrame"]
    return next(index for index, entry in enumerate(attempt["samples"]) if entry["frame"] >= frame)


def with_late_pan(reports, seed=0, change=None, name="lateDrag"):
    """`reports` with a late interaction of the fixture as an earlier attempt of seed `seed`'s step (6 for a drag,
    7 for a fling), changed by `change`."""
    attempt = late_attempt(name)
    if change:
        change(attempt, reports[0]["seeds"][seed])
    reports[0]["seeds"][seed]["phases"][attempt["stepIndex"]]["attempts"] = [attempt]
    return reports


def details(reports):
    return report_module.strict_candidate_details(IMPL, SEEDS, reports, report_module.swift_rejudge(rejudge_path()))


def cli(reports):
    """The strict CLI on `reports`: (exit code, output)."""
    output = io.StringIO()
    with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(output):
        paths = []
        for index, report in enumerate(reports):
            paths.append(os.path.join(directory, f"report{index}.json"))
            with open(paths[-1], "w") as handle:
                json.dump(report, handle)
        code = report_module.main(strict_arguments() + paths)
    return code, output.getvalue()


class LatePanBeginTests(unittest.TestCase):
    def assert_not_qualifying(self, change, text, name="lateDrag", delay=LATE_PAN_DELAY):
        reports = with_late_pan(green(), change=change, name=name)
        found, events = details(reports)
        self.assertEqual(events, [], text)
        self.assertTrue(any(f"late pan begin ({delay} frames) does not qualify" in problem and text in problem
                            for problem in found), found)
        self.assertEqual(cli(reports)[0], 1)

    def test_fixture_is_a_late_pan_begin(self):
        attempt = late_attempt()
        self.assertGreater(pan_index(attempt), 3)
        self.assertEqual(report_module.late_pan(attempt, []), (LATE_PAN_DELAY, []))

    def test_correct_pan_is_unchanged(self):
        found, events = details(green())
        self.assertEqual((found, events), ([], []))
        for kind in ("drag", "fling"):
            self.assertIsNone(report_module.late_pan(INTERACTIONS[kind], []))

    def test_one_qualifying_late_pan_is_counted_and_the_run_passes(self):
        reports = with_late_pan(green())
        found, events = details(reports)
        self.assertEqual(found, [])
        self.assertEqual(events, [{"seed": 1, "step": 6, "kind": "drag", "attempt": 1, "attempts": 2,
                                   "delay": LATE_PAN_DELAY}])
        code, output = cli(reports)
        self.assertEqual(code, 0)
        self.assertIn("late pan begins (inconclusive, max 1): 1", output)
        self.assertIn("seed 1 step 6 [drag] attempt 1/2: pan began 7 frames late", output)

    def test_two_qualifying_late_pans_fail_the_run(self):
        reports = with_late_pan(with_late_pan(green()), seed=1)
        found, events = details(reports)
        self.assertEqual(len(events), 2)
        self.assertEqual([problem for problem in found if "late pan begins in the run" in problem],
                         ["2 late pan begins in the run, at most 1: seed 1 step 6 [drag] attempt 1/2: pan began 7 "
                          "frames late, seed 2 step 6 [drag] attempt 1/2: pan began 7 frames late"])
        self.assertEqual(cli(reports)[0], 1)

    def test_late_pan_in_the_final_attempt_fails(self):
        reports = green()
        phase = reports[0]["seeds"][0]["phases"][6]
        attempt = late_attempt()
        for key in ("samples", "judgeInput", "gesture", "sampleCount", "coveredFrames", "expectedFrames", "travel"):
            phase[key] = attempt[key]
        found, events = details(reports)
        self.assertEqual(len(events), 1)
        self.assertTrue(any(problem.startswith("seed 1 step 6 [drag] judged again from its samples: inconclusive")
                            for problem in found), found)

    def test_batch_before_the_pan_fails(self):
        def applied(attempt, _):
            attempt["samples"][pan_index(attempt) - 2]["appliedRequests"] = [41]
        self.assert_not_qualifying(applied, "a batch applied between the touch-down and the pan")
        # The Swift re-judge agrees: the attempt is a failure, which is never repeated.
        reports = with_late_pan(green(), change=applied)
        self.assertTrue(any("attempt 1 judged again from its samples: failed" in problem
                            for problem in details(reports)[0]))
        def logged(attempt, seed):
            seed["appliedMutations"].append({"batch": 7, "frame": attempt["samples"][2]["frame"], "step": 6,
                                             "sample": 2, "inserted": [], "removed": [],
                                             "heightChanges": {"e00099": 4}, "scroll": 0, "requests": []})
        self.assert_not_qualifying(logged, "the workload log applied batches [7]")
        def just_before(attempt, _):
            attempt["judgeInput"]["commitsSinceChangeBeforeStart"] = 2
        self.assert_not_qualifying(just_before, "a batch tagged 2 commits before the touch-down")

    def test_any_batch_before_the_pan_fails(self):
        """Finding 1 (gatepan-r1): content-only batches count, from the commit before the touch-down on."""
        def content_only(attempt, _):
            attempt["samples"][pan_index(attempt) - 2]["batchApplied"] = True
        self.assert_not_qualifying(content_only, "a store batch was presented")
        def at_pan(attempt, _):
            attempt["samples"][pan_index(attempt)]["batchApplied"] = True
        self.assert_not_qualifying(at_pan, "a store batch was presented")
        def pre_touch(attempt, _):
            attempt["judgeInput"]["preTouchSample"]["batchApplied"] = True
        self.assert_not_qualifying(pre_touch, "a store batch was presented")
        def unlogged(attempt, _):
            attempt["samples"][pan_index(attempt) - 2].pop("batchApplied")
        self.assert_not_qualifying(unlogged, "a store batch was presented")
        def last_before(attempt, _):
            attempt["judgeInput"]["lastBatchFrameBeforeStart"] = attempt["judgeInput"]["preTouchSample"]["frame"]
        self.assert_not_qualifying(last_before, "the last batch before the phase")
        def earlier(attempt, _):
            attempt["judgeInput"]["lastBatchFrameBeforeStart"] = attempt["judgeInput"]["preTouchSample"]["frame"] - 1
        reports = with_late_pan(green(), change=earlier)
        self.assertEqual(details(reports), ([], [{"seed": 1, "step": 6, "kind": "drag", "attempt": 1, "attempts": 2,
                                                  "delay": LATE_PAN_DELAY}]))
        def after(attempt, _):
            attempt["samples"][pan_index(attempt) + 1]["batchApplied"] = True
        self.assertEqual(details(with_late_pan(green(), change=after))[0], [])

    def test_row_moved_or_resized_before_the_pan_fails(self):
        def moved(attempt, _):
            attempt["samples"][pan_index(attempt) - 2]["rows"][-1]["minY"] += 5
        self.assert_not_qualifying(moved, "a row moved or resized between the touch-down and the pan")
        def resized(attempt, _):
            for entry in attempt["samples"][pan_index(attempt):]:
                entry["rows"][-1]["height"] += 4
        self.assert_not_qualifying(resized, "a row height changed up to the pan's sample")

    def test_late_frame_before_the_pan_fails(self):
        def late(attempt, _):
            for entry in attempt["samples"][pan_index(attempt) - 3:]:
                entry["timestamp"] += 0.05
        self.assert_not_qualifying(late, "a late frame between the touch-down and the pan")

    def test_late_or_skipped_frame_before_the_first_sample_fails(self):
        """Finding 3 (gatepan-r1): the commit before the touch-down to sample 0 is one frame, on time."""
        def skipped(attempt, _):
            attempt["judgeInput"]["preTouchSample"]["frame"] -= 4
        self.assert_not_qualifying(skipped, "the commit before the touch-down is not the frame before sample 0")
        def late(attempt, _):
            attempt["judgeInput"]["preTouchSample"]["timestamp"] -= 0.15
        self.assert_not_qualifying(late, "the commit before the touch-down is not the frame before sample 0")

    def test_delay_ceiling_and_follow_samples(self):
        """Finding 4 (gatepan-r1): at most 15 frames (250 ms at 60 Hz); the content follows in at least 3
        finger-down samples after the pan's."""
        self.assert_not_qualifying(None, "pan delay 120 frames is above 15 (250 ms at 60 Hz)", name="lateDragLong",
                                   delay=120)
        self.assert_not_qualifying(None, "pan delay 18 frames is above 15", name="lateFlingShort", delay=18)
        self.assert_not_qualifying(None, "the content follows in 1 finger-down samples after the pan's, fewer than 3",
                                   name="lateFlingShort", delay=18)
        def lifted(attempt, _):
            for entry in attempt["samples"][pan_index(attempt) + 3:]:
                entry["touching"] = False
        self.assert_not_qualifying(lifted, "the content follows in 2 finger-down samples after the pan's, fewer than 3")

    def test_touches_not_delivered_fails(self):
        def lifted(attempt, _):
            attempt["samples"][pan_index(attempt) - 2]["touching"] = False
        self.assert_not_qualifying(lifted, "touches not delivered")

    def test_content_not_following_fails(self):
        def still(attempt, _):
            first = attempt["samples"][0]
            for entry in attempt["samples"]:
                entry["topAnchor"] = copy.deepcopy(first["topAnchor"])
                entry["rows"] = copy.deepcopy(first["rows"])
        self.assert_not_qualifying(still, "the content never followed after the pan began")

    def test_other_inconclusive_reason_fails(self):
        """Finding 5 (gatepan-r1): a row height change after the pan, outside every mutation window."""
        def resized_later(attempt, _):
            for entry in attempt["samples"][pan_index(attempt) + 5:]:
                entry["rows"][-1]["height"] += 4
        self.assert_not_qualifying(resized_later, "judged again: failed")

    def test_earlier_attempt_missing_or_unjudgeable_fails(self):
        """Finding 6 (gatepan-r1): an earlier drag or fling attempt that cannot be judged again is a problem."""
        def stripped(attempt, _):
            attempt.pop("samples")
        found, events = details(with_late_pan(green(), change=stripped))
        self.assertEqual(events, [])
        self.assertIn("seed 1 step 6 [drag] attempt 1 judged again from its samples: unjudgeable no dumped samples",
                      found)
        def no_input(attempt, _):
            attempt.pop("judgeInput")
        found, _ = details(with_late_pan(green(), change=no_input))
        self.assertIn("seed 1 step 6 [drag] attempt 1 judged again from its samples: unjudgeable no judge input", found)
        # A re-judge that leaves an earlier attempt out.
        real = report_module.swift_rejudge(rejudge_path())
        def dropping(report):
            return [verdict for verdict in real(report) if verdict.get("attempt") is None]
        found, _ = report_module.strict_candidate_details(IMPL, SEEDS, with_late_pan(green()), dropping)
        self.assertIn("seed 1 step 6 [drag] attempt 1 was not judged again", found)

    # Finding 2 (gatepan-r1): every protection has a fixture that fails without it.

    @staticmethod
    def stub(change):
        """The real re-judge with its verdicts changed by `change(verdict)`."""
        real = report_module.swift_rejudge(rejudge_path())
        def rejudge(report):
            verdicts = real(report)
            for verdict in verdicts:
                change(verdict)
            return verdicts
        return rejudge

    def stubbed(self, reports, change):
        return report_module.strict_candidate_details(IMPL, SEEDS, reports, self.stub(change))

    def test_judge_says_late_pan_but_the_dump_shows_none(self):
        def claim(verdict):
            if (verdict["seed"], verdict["step"], verdict.get("attempt")) == (1, 6, None):
                verdict["latePanBeginFrames"] = 7
        found, events = self.stubbed(green(), claim)
        self.assertIn("seed 1 step 6 [drag] attempt 1/1: judged a late pan begin, but its dump shows none", found)
        self.assertEqual(events, [])

    def test_report_states_late_pan_but_the_dump_shows_none(self):
        reports = green()
        reports[0]["seeds"][0]["phases"][6]["inconclusive"] = ["x: latePanBegin(delayFrames: 7) (inconclusive)"]
        found, _ = details(reports)
        self.assertIn("seed 1 step 6 [drag] attempt 1/1: states a late pan begin, but its dump shows none", found)

    def test_judge_and_dump_disagree_on_the_delay(self):
        def other(verdict):
            if verdict.get("attempt") == 0:
                verdict["latePanBeginFrames"] = 6
        found, events = self.stubbed(with_late_pan(green()), other)
        self.assertEqual(events, [])
        self.assertTrue(any("late pan begin (7 frames) does not qualify: judged again: inconclusive, pan delay 6"
                            in problem for problem in found), found)
        reports = with_late_pan(green())
        reports[0]["seeds"][0]["phases"][6]["attempts"][0]["inconclusive"] = [
            "x: latePanBegin(delayFrames: 8) (inconclusive)"]
        self.assertTrue(any("the report states a pan delay of 8 frames" in problem for problem in details(reports)[0]))

    def test_rejudge_failures_on_a_late_attempt(self):
        def failing(verdict):
            if verdict.get("attempt") == 0:
                verdict["failures"] = ["seed 1 step 6 [drag] top anchor: deviationExceeded(points: 3.0)"]
        found, events = self.stubbed(with_late_pan(green()), failing)
        self.assertEqual(events, [])
        self.assertTrue(any("does not qualify: judged again: inconclusive, pan delay 7 ['seed 1 step 6 [drag] top "
                            "anchor: deviationExceeded" in problem for problem in found), found)

    def test_rejudge_other_inconclusive_on_a_late_attempt(self):
        def other(verdict):
            if verdict.get("attempt") == 0:
                verdict["inconclusive"].append("x: unattributedHeightChange (inconclusive)")
        found, _ = self.stubbed(with_late_pan(green()), other)
        self.assertTrue(any("judged again with another inconclusive reason" in problem for problem in found), found)

    def test_late_attempt_not_judged_again(self):
        def drop(verdict):
            if verdict.get("attempt") == 0:
                verdict["attempt"] = 99
        found, events = self.stubbed(with_late_pan(green()), drop)
        self.assertEqual(events, [])
        self.assertTrue(any("late pan begin (7 frames) does not qualify: not judged again" in problem
                            for problem in found), found)

    def test_non_contiguous_frames_before_the_pan(self):
        def skipped(attempt, _):
            for entry in attempt["samples"][pan_index(attempt) - 3:]:
                entry["frame"] += 1
            attempt["judgeInput"]["gesture"]["panBeganFrame"] += 1
            attempt["gesture"]["panBeganFrame"] += 1
        self.assert_not_qualifying(skipped, "frame identities are not contiguous between the touch-down and the pan",
                                   delay=LATE_PAN_DELAY + 1)

    def test_display_frame_without_a_sample(self):
        def unsampled(attempt, _):
            attempt["judgeInput"]["framesWithoutSample"] = 1
        self.assert_not_qualifying(unsampled, "a display frame without a sampled commit")

    def test_hysteresis_sample_without_a_frame(self):
        def frameless(attempt, _):
            touch = attempt["judgeInput"]["gesture"]["touchDownFingerY"]
            first = next(entry for entry in attempt["samples"] if abs(entry["fingerY"] - touch) > 10)
            first["frame"] = None
        found, events = details(with_late_pan(green(), change=frameless))
        self.assertEqual(events, [])
        self.assertTrue(any("no sample with finger travel past the pan hysteresis has a frame before the pan's"
                            in problem for problem in found), found)

    def test_probe_test_late_pans_are_re_derived(self):
        report = with_late_pan(green())[0]
        events, found, attempts = report_module.check_probe_test(report, report_module.swift_rejudge(rejudge_path()))
        self.assertEqual((events, found, attempts), ([{"seed": 1, "step": 6, "kind": "drag", "attempt": 1,
                                                       "attempts": 2, "delay": LATE_PAN_DELAY}], [], []))
        events, found, _ = report_module.check_probe_test(report, None)
        self.assertEqual(events, [])
        self.assertTrue(any("not judged again" in problem for problem in found), found)



def with_batch_drag(reports, change=None):
    """Seed 1's drag (step 6) replaced by the fixture's batch drag: a batch grows the pinned row while R6 names
    the row below it, the list keeps that row in place, and the probe pins it from the batch's sample on.
    `change(samples, index)` changes the samples first (`index`: the batch's sample)."""
    phase = reports[0]["seeds"][0]["phases"][6]
    dumped = copy.deepcopy(INTERACTIONS["batchDrag"])
    samples = dumped["samples"]
    samples[len(samples) // 3]["appliedRequests"] = [request for entry in phase["samples"]
                                                     for request in entry["appliedRequests"]]
    if change:
        change(samples, next(index for index, entry in enumerate(samples) if entry["changedRows"]))
    phase.update(samples=samples, sampleCount=len(samples), coveredFrames=len(samples), expectedFrames=len(samples),
                 travel=report_module.anchor_travel(samples), gesture=dumped["gesture"],
                 judgeInput=dumped["judgeInput"])
    return reports


def row_id(entry):
    return report_module.raw_id(entry["rowID"])


def pin(samples, index, row, while_pinned):
    """From sample `index` on, while the probe pinned `while_pinned`, pin `row` instead (where it is seen)."""
    for entry in samples[index:]:
        found = [item for item in entry["rows"] if row_id(item) == row]
        if row_id(entry["topAnchor"]) != while_pinned or not found:
            break
        entry["topAnchor"] = {"rowID": found[0]["rowID"], "minY": found[0]["minY"], "height": found[0]["height"],
                              "hiddenByClipping": False}


class AnchorHandoffAtBatchTests(unittest.TestCase):
    """The Swift judge's handoff at a batch that changes the pinned row's height, through the strict checker:
    from that sample on the row judged is the R6 anchor the list compensated against."""

    def judged(self, change=None):
        return [problem for problem in problems(with_batch_drag(copy.deepcopy(green()), change))
                if problem.startswith("seed 1 step 6 [drag] judged again")]

    def test_the_handoff_to_the_kept_row_passes(self):
        self.assertEqual(problems(with_batch_drag(copy.deepcopy(green()))), [])

    def assert_fails(self, change, reason):
        found = self.judged(change)
        self.assertTrue(found and "failed" in found[0], found)
        self.assertIn(reason, found[0])

    def test_compensation_against_the_pinned_row_fails(self):
        # The pinned row keeps its top: every row sits 40 pt (its growth) lower than where the list kept them.
        def change(samples, index):
            for entry in samples[index:]:
                entry["topAnchor"]["minY"] += 40
                for item in entry["rows"]:
                    item["minY"] += 40
        self.assert_fails(change, "deviationExceeded(points: 40.0)")

    def test_compensation_against_the_row_below_the_top_anchor_fails(self):
        # The row below keeps its top: the R6 anchor, which grew 20 pt, sits 20 pt higher.
        def change(samples, index):
            for entry in samples[index:]:
                entry["topAnchor"]["minY"] -= 20
                for item in entry["rows"]:
                    item["minY"] -= 20
        self.assert_fails(change, "deviationExceeded(points: 20.0)")

    def test_a_handoff_at_the_batch_to_another_row_fails(self):
        def change(samples, index):
            kept = row_id(samples[index]["topAnchor"])
            rows = [row_id(item) for item in sorted(samples[index]["rows"], key=lambda item: item["minY"])]
            pin(samples, index, rows[rows.index(kept) + 1], kept)
        self.assert_fails(change, "illegalRepick")

    def test_judging_the_pinned_row_fails_the_kept_compensation(self):
        # The pinned row stays pinned through the batch instead of the row R6 named, and moved by its 40 pt growth.
        def change(samples, index):
            pin(samples, index, row_id(samples[index - 1]["topAnchor"]), row_id(samples[index]["topAnchor"]))
        self.assert_fails(change, "deviationExceeded(points: 40.0)")

    @staticmethod
    def outgoing(samples, index):
        """The pinned row before the batch, as seen in the batch's sample."""
        pinned = row_id(samples[index - 1]["topAnchor"])
        return next(item for item in samples[index]["rows"] if row_id(item) == pinned)

    def test_a_handoff_without_a_presented_batch_fails(self):
        self.assert_fails(lambda samples, index: samples[index].update(batchApplied=False), "illegalRepick")

    def test_a_handoff_at_an_unlogged_batch_fails(self):
        # A batch flag the report did not log (key left out, or null) is no evidence that a batch was presented.
        def omitted(samples, index):
            del samples[index]["batchApplied"]
        self.assert_fails(omitted, "illegalRepick")
        self.assert_fails(lambda samples, index: samples[index].update(batchApplied=None), "illegalRepick")

    def test_a_handoff_without_a_layout_change_fails(self):
        self.assert_fails(lambda samples, index: samples[index].update(heightChangeApplied=False), "illegalRepick")

    def test_a_handoff_at_a_structural_tag_fails(self):
        # The pinned row is tagged but keeps its height (its bottom where the batch left it).
        def change(samples, index):
            pinned = self.outgoing(samples, index)
            before = next(item for item in samples[index - 1]["rows"] if row_id(item) == row_id(pinned))
            pinned.update(minY=pinned["minY"] + pinned["height"] - before["height"], height=before["height"])
        self.assert_fails(change, "illegalRepick")

    def test_an_early_repick_on_a_stale_tag_fails(self):
        # No batch presented at the repick: the pinned row is tagged from an earlier batch and drawn 10 pt off.
        def change(samples, index):
            samples[index].update(batchApplied=False)
            self.outgoing(samples, index)["minY"] += 10
        self.assert_fails(change, "illegalRepick")


class HoldHandoffClassificationTests(unittest.TestCase):
    """The hold check reads the anchor's travel after a stopped release across each handoff the way the Swift judge
    classified it, from the strict checker's re-judge."""

    def test_a_handoff_the_judge_finds_illegal_is_not_reconciled(self):
        # Two samples after the release the probe re-pins the row below the pinned one, which still shows: an illegal
        # repick, whose step the hold check does not read from the old row either.
        reports = copy.deepcopy(green())
        phase = reports[0]["seeds"][0]["phases"][7]
        samples = phase["samples"]
        release = phase["hold"]["releases"][0]["sample"]
        pinned = row_id(samples[release + 2]["topAnchor"])
        below = sorted(samples[release + 2]["rows"], key=lambda item: item["minY"])
        pin(samples, release + 2, row_id(below[[row_id(item) for item in below].index(pinned) + 1]), pinned)
        phase["travel"] = report_module.anchor_travel(samples)
        found = problems(reports)
        self.assertTrue(any("step 7 [fling] judged again" in problem and "illegalRepick" in problem
                            for problem in found), found)
        self.assertTrue(any(f"handoff at sample {release + 2}" in problem and "cannot be reconciled" in problem
                            for problem in found), found)


class GrowthWhileCoastingTests(unittest.TestCase):
    """The synthetic gate's fling: a height change applied while it coasted, outside the release, fails the hold
    check like the home replay's."""

    @staticmethod
    def grown_while_coasting(decelerating=True):
        """Seed 1's fling with a measured growth at sample 61 (lift at 23, stopped release at 168) outside the release;
        returns the reports and the batch's log entry."""
        reports = copy.deepcopy(green())
        seed = reports[0]["seeds"][0]
        samples = seed["phases"][7]["samples"]
        grown = max(samples[61]["rows"], key=lambda item: item["minY"])
        for entry in samples[61:]:
            for item in entry["rows"]:
                if item["order"] > grown["order"]:
                    item["minY"] += 20
                elif item["rowID"] == grown["rowID"]:
                    item["height"] += 20
        samples[61].update(heightChangeApplied=True, batchApplied=True, changedRows=[grown["rowID"]],
                           changedOrders=[grown["order"]])
        entry = {"batch": 50, "frame": samples[61]["frame"], "step": 7, "sample": 61, "inserted": [], "removed": [],
                 "heightChanges": {grown["rowID"]["rawValue"]: 20}, "scroll": 0, "requests": [],
                 "decelerating": decelerating}
        seed["appliedMutations"].append(entry)
        return reports, entry

    def test_a_growth_without_its_update_or_its_height_map_fails(self):
        # Its update left out or null, or its height changes left out: never skipped, never read as no change.
        for change, text in ((lambda entry: entry.pop("frame"), "has no logged update"),
                             (lambda entry: entry.update(frame=None), "has no logged update"),
                             (lambda entry: entry.pop("heightChanges"), "has no logged height changes")):
            reports, entry = self.grown_while_coasting()
            change(entry)
            found = problems(reports)
            self.assertTrue(any("step 7 [fling] hold: batch 50" in problem and text in problem for problem in found),
                            f"{text}: {found}")

    def test_a_growth_applied_while_the_fling_coasted_fails(self):
        for decelerating in (True, False):
            reports = copy.deepcopy(green())
            seed = reports[0]["seeds"][0]
            samples = seed["phases"][7]["samples"]
            grown = max(samples[61]["rows"], key=lambda item: item["minY"])
            for entry in samples[61:]:
                for item in entry["rows"]:
                    if item["order"] > grown["order"]:
                        item["minY"] += 20
                    elif item["rowID"] == grown["rowID"]:
                        item["height"] += 20
            samples[61].update(heightChangeApplied=True, batchApplied=True, changedRows=[grown["rowID"]],
                               changedOrders=[grown["order"]])
            seed["appliedMutations"].append({"batch": 50, "frame": samples[61]["frame"], "step": 7, "sample": 61,
                                             "inserted": [], "removed": [],
                                             "heightChanges": {grown["rowID"]["rawValue"]: 20}, "scroll": 0,
                                             "requests": [], "decelerating": decelerating})
            found = problems(reports)
            self.assertTrue(any("step 7 [fling] hold: batch 50 at sample 61 changed the height of" in problem
                                for problem in found), f"{decelerating}: {found}")


GAP_REASON = "seed 1 step 7 [fling] top anchor sample 35 t=0.6: touchGapBeforeLift (inconclusive)"
OTHER_REASON = "seed 1 step 7 [fling] top anchor sample 40 t=0.7: unresolvedOnset (inconclusive)"
HITCH_REASON = "seed 1 step 7 [fling] top anchor sample 40 t=0.7: unevaluableHitchWindow (inconclusive)"
# The re-judge's verdict on an attempt without dumped samples (the negative control's): no reasons.
UNJUDGEABLE = {"verdict": "unjudgeable", "inconclusive": [], "failures": [], "problem": "no dumped samples"}


def attempt_report(statuses, dumped=True, final_verdict=None, hitch_retries=None):
    """A probe report with one fling (seed 1, step 7) whose attempts end with the given statuses, in order: "gap"
    (inconclusive with a touch gap), "other" (inconclusive without), "hitch" (inconclusive only for a hitch window),
    "passed" or "failed"; and the re-judge's verdicts of each, keyed as `check_rejudged` returns them: the reported
    ones, `UNJUDGEABLE` for every attempt when not `dumped`, `final_verdict` for the final attempt when given.
    `hitch_retries`: the phase's reported `hitchRetries`."""
    def entry(status):
        inconclusive = {"gap": [GAP_REASON], "other": [OTHER_REASON], "hitch": [HITCH_REASON]}.get(status, [])
        reported = "inconclusive" if inconclusive else status
        attempt = {"stepIndex": 7, "kind": "fling", "status": reported, "inconclusive": inconclusive,
                   "hitchWindowInconclusive": status == "hitch"}
        verdict = {"verdict": reported, "inconclusive": inconclusive, "failures": []} if dumped else UNJUDGEABLE
        return attempt, verdict
    entries = [entry(status) for status in statuses]
    phase = dict(entries[-1][0], attempts=[attempt for attempt, _ in entries[:-1]])
    if hitch_retries is not None:
        phase["hitchRetries"] = hitch_retries
    judged = {(1, 7, index): verdict for index, (_, verdict) in enumerate(entries[:-1])}
    judged[(1, 7, None)] = final_verdict or entries[-1][1]
    return {"seeds": [{"seed": 1, "phases": [phase]}]}, judged


def attempt_problems(statuses, **options):
    probe, judged = attempt_report(statuses, **options)
    found = []
    report_module.check_attempts(probe, judged, found)
    return found


class RetryRuleTests(unittest.TestCase):
    """The strict checker re-derives the harnesses' retry rule (`InteractionAttempts`): at most three attempts that
    count, a touch-gap attempt not counted, six in all, a failure or a pass final, a touch gap never a pass."""

    def test_touch_gap_attempts_do_not_count(self):
        self.assertEqual(attempt_problems(["gap", "gap", "gap", "passed"]), [])
        self.assertEqual(attempt_problems(["other", "gap", "other", "gap", "gap", "passed"]), [])
        self.assertEqual(attempt_problems(["other", "other", "other"]), [])

    def test_seven_attempts_fail(self):
        found = attempt_problems(["gap"] * 6 + ["passed"])
        self.assertTrue(any("attempt 7 of 7 breaks the retry rule" in problem for problem in found), found)

    def test_a_fourth_attempt_that_counts_fails(self):
        found = attempt_problems(["other", "other", "other", "passed"])
        self.assertTrue(any("attempt 4 of 4 breaks the retry rule" in problem for problem in found), found)
        found = attempt_problems(["other", "gap", "other", "other", "gap"])
        self.assertTrue(any("attempt 5 of 5 breaks the retry rule" in problem for problem in found), found)

    def test_a_repeat_after_a_failure_or_a_pass_fails(self):
        for first in ("failed", "passed"):
            found = attempt_problems([first, "passed"])
            self.assertTrue(any("attempt 2 of 2 breaks the retry rule" in problem for problem in found), found)

    def test_a_pass_with_a_touch_gap_fails(self):
        """A reported pass the re-judge finds inconclusive with a touch gap."""
        gapped = {"verdict": "inconclusive", "inconclusive": [GAP_REASON], "failures": []}
        found = attempt_problems(["gap", "passed"], final_verdict=gapped)
        self.assertTrue(any("passed with a touch gap before the lift" in problem for problem in found), found)

    def test_without_dumped_samples_the_report_names_the_touch_gap(self):
        """The re-judge lists no reasons for an attempt without dumped samples (the negative control): its touch
        gap is the one the report lists, so a run that follows the rule passes and one that breaks it fails."""
        for statuses in (["gap", "gap", "gap", "failed"], ["other", "gap", "other", "failed"],
                         ["gap", "other", "gap", "other", "gap", "failed"]):
            with self.subTest(statuses=statuses):
                self.assertEqual(attempt_problems(statuses, dumped=False), [])
        for statuses, attempt in ((["gap"] * 6 + ["failed"], 7), (["gap", "gap", "gap", "failed", "failed"], 5),
                                  (["other", "gap", "other", "other", "failed"], 5)):
            with self.subTest(statuses=statuses):
                found = attempt_problems(statuses, dumped=False)
                self.assertEqual(len(found), 1, found)
                self.assertIn(f"attempt {attempt} of {len(statuses)} breaks the retry rule", found[0])

    def test_no_hitch_window_retries(self):
        """The gate allows no hitch-window retries, whatever the report says it allowed."""
        found = attempt_problems(["other", "other", "hitch", "passed"], hitch_retries=1)
        self.assertTrue(any("attempt 4 of 4 breaks the retry rule" in problem for problem in found), found)

    def test_the_limits_and_the_reason_are_the_swift_ones(self):
        """The constants and the reason name the checker copies are those of the Swift sources."""
        sources = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir, "Packages", "AstrenzaKit", "Sources",
                               "TimelineSpikeKit")
        with open(os.path.join(sources, "InteractionAttempts.swift")) as handle:
            attempts = handle.read()
        self.assertRegex(attempts, rf"public static let counted = {report_module.ATTEMPTS_COUNTED}\n")
        self.assertRegex(attempts, rf"public static let maximum = {report_module.ATTEMPTS_MAXIMUM}\n")
        with open(os.path.join(sources, "ProbeResults.swift")) as handle:
            results = handle.read()
        reasons = results[results.index("public enum ProbeFailureReason"):]
        reasons = reasons[:reasons.index("\n  }\n")]
        self.assertRegex(reasons, rf"\n\s*case {report_module.TOUCH_GAP_REASON}\n")

    def test_the_rule_is_the_harness_rule(self):
        repeats = report_module.repeats_after
        gap, other = ("inconclusive", True, False), ("inconclusive", False, False)
        hitch = ("inconclusive", False, True)
        self.assertTrue(repeats([gap] * 5))
        self.assertFalse(repeats([gap] * 6))
        self.assertFalse(repeats([other] * 3))
        self.assertTrue(repeats([other, other, hitch], hitch_retries=1))
        self.assertFalse(repeats([other, other, hitch, hitch], hitch_retries=1))
        self.assertFalse(repeats([("failed", False, False)]))

    def test_both_strict_modes_check_the_attempts(self):
        with mock.patch.object(report_module, "check_attempts", wraps=report_module.check_attempts) as checked:
            problems(green())
            self.assertEqual(checked.call_count, 1)
            report_module.strict_home(SEEDS, [base_report(report_module.HOME_MODE, SEEDS, "done")],
                                      report_module.swift_rejudge(rejudge_path()))
            self.assertEqual(checked.call_count, 2)

    def test_a_repeated_failure_fails_the_candidate(self):
        def change(reports):
            attempt = late_attempt()
            attempt["status"] = "failed"
            reports[0]["seeds"][0]["phases"][attempt["stepIndex"]]["attempts"] = [attempt]
        reports = copy.deepcopy(green())
        change(reports)
        found = problems(reports)
        self.assertTrue(any("attempt 2 of 2 breaks the retry rule" in problem for problem in found), found)


def flings_of(report):
    """Every fling attempt of a report, earlier attempts first."""
    return [attempt for seed in report["seeds"] for phase in seed["phases"] if phase["kind"] == "fling"
            for attempt in (phase.get("attempts") or []) + [phase]]


def with_lift_delivery(report, values):
    """`report` with its flings' lift delivery recorded, one (ms after the lift update's model time, decelerating at
    its first callback) per fling in order, in the gesture and in the judge input as the probe writes both."""
    for fling, (offset, decelerating) in zip(flings_of(report), values):
        ended = fling["samples"][fling["liftIndex"]]["timestamp"] + offset / 1000
        for gesture in (fling["gesture"], fling["judgeInput"]["gesture"]):
            gesture["panEndedTime"] = ended
            gesture["listAtLiftUpdate"] = "decelerating" if decelerating else "notYetDecelerating"
    return report


def short_first_step(fling, points=1.5):
    """The fling's content `points` behind from its first deceleration step on (the fault control's real jump at
    lift+1), in every row and the top anchor."""
    for entry in fling["samples"][fling["liftIndex"] + 1:]:
        for row in entry["rows"]:
            row["minY"] += points
        entry["topAnchor"]["minY"] += points


RECORDED_TRACES = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir, "Packages", "AstrenzaKit", "Tests",
                               "Fixtures", "RecordedTraces")
RELEASE_TRACE = "fling passed: release a few milliseconds into the first deceleration frame"
CLEAN_TRACE = "fling passed: clean onset"
HANDOFF_TRACE = "fling passed: onset handoff"


def recorded_trace(name=RELEASE_TRACE, file="gate-release-in-first-frame.json"):
    """A fling of the local gate (the package's recorded traces) as a probe report: by default seed 15, whose release
    UIKit applied a few milliseconds into the first deceleration frame, so its first step fell short."""
    with open(os.path.join(RECORDED_TRACES, file)) as handle:
        traces = json.load(handle)["traces"]
    trace = next(trace for trace in traces if trace["name"] == name)
    return {"seeds": [{"seed": trace["seed"], "phases": [copy.deepcopy(trace["phase"])]}]}


def recorded_release():
    return recorded_trace()


def recorded_clean_onset():
    """The local gate's seed 11 fling: a clean onset."""
    return recorded_trace(CLEAN_TRACE, "gate-clean-onset.json")


def recorded_handoff():
    """The local gate's seed 10 fling: its pin is handed over in the second deceleration step."""
    return recorded_trace(HANDOFF_TRACE, "gate-onset-handoff.json")


def first_handoff(report):
    """The first sample after the lift whose top anchor is another row."""
    samples = report["seeds"][0]["phases"][0]["samples"]
    lift = report["seeds"][0]["phases"][0]["liftIndex"]
    return next(index for index in range(lift + 1, len(samples))
                if samples[index]["topAnchor"]["rowID"] != samples[index - 1]["topAnchor"]["rowID"])


def shift_each(report, offset):
    """Every row moved by `offset(sample, row id)` points (its marker in the rows, and in the top anchor while it
    names the row)."""
    for index, entry in enumerate(report["seeds"][0]["phases"][0]["samples"]):
        for row in entry["rows"]:
            row["minY"] += offset(index, row["rowID"])
        entry["topAnchor"]["minY"] += offset(index, entry["topAnchor"]["rowID"])
    return report


def handoff_rows(report):
    """The first handoff after the lift: its sample, the outgoing post (pinned in the sample before it) and the
    incoming post (pinned at it)."""
    samples = report["seeds"][0]["phases"][0]["samples"]
    index = first_handoff(report)
    return index, samples[index - 1]["topAnchor"]["rowID"], samples[index]["topAnchor"]["rowID"]


def seen_in(report, sample, row):
    """Whether `row` is seen once in `sample`, and whether it is visible there."""
    rows = [entry for entry in report["seeds"][0]["phases"][0]["samples"][sample]["rows"] if entry["rowID"] == row]
    return len(rows) == 1, len(rows) == 1 and rows[0]["visible"]


def handoff_jump(report, index, incoming, others, uniform=0.0):
    """From the handoff at `index` on, the incoming post moved by `incoming` points and every other row but the
    outgoing post by `others`; with `uniform`, every row also by that much from the first deceleration sample on."""
    fling = report["seeds"][0]["phases"][0]
    lift = fling["liftIndex"]
    outgoing = fling["samples"][index - 1]["topAnchor"]["rowID"]
    post = fling["samples"][index]["topAnchor"]["rowID"]

    def offset(sample, row):
        release = uniform if sample > lift else 0.0
        if sample < index or row == outgoing:
            return release
        return release + (incoming if row == post else others)
    return shift_each(report, offset)


def shift_rows(report, plan, rows="post"):
    """`rows` ("post": the row pinned at the lift; "post+next": it and the row after it; "whole": every row) moved by
    `plan[offset]` points in the sample `offset` samples after the lift, for each offset the plan names (their markers
    in the rows, and in the top anchor while it names one of them)."""
    fling = report["seeds"][0]["phases"][0]
    lift = fling["liftIndex"]
    post = fling["samples"][lift]["topAnchor"]["rowID"]
    order = next(row["order"] for row in fling["samples"][lift]["rows"] if row["rowID"] == post)
    after = [row["rowID"] for row in fling["samples"][lift]["rows"] if row["order"] == order + 1]
    moved = {"post": [post], "post+next": [post] + after}.get(rows)
    for offset, points in plan.items():
        entry = fling["samples"][lift + offset]
        for row in entry["rows"]:
            if moved is None or row["rowID"] in moved:
                row["minY"] += points
        if moved is None or entry["topAnchor"]["rowID"] in moved:
            entry["topAnchor"]["minY"] += points
    return report


def shift_onset(report, points, start_offset, whole_list=False):
    """The row pinned at the lift moved alone by `points` from `start_offset` samples after the lift on, or every row
    with it when `whole_list`."""
    fling = report["seeds"][0]["phases"][0]
    count = len(fling["samples"]) - fling["liftIndex"]
    return shift_rows(report, {offset: points for offset in range(start_offset, count)}, "whole" if whole_list else "post")


def from_offset(report, points, start_offset):
    fling = report["seeds"][0]["phases"][0]
    return {offset: points for offset in range(start_offset, len(fling["samples"]) - fling["liftIndex"])}


class FlingRejudgeCase(unittest.TestCase):
    """Re-judges one recorded fling through the strict checker."""

    def verdict(self, report):
        problems = []
        judged = report_module.check_rejudged(report, report_module.swift_rejudge(rejudge_path()), problems)
        seed = report["seeds"][0]
        return judged[(seed["seed"], seed["phases"][0]["stepIndex"], None)], problems

    def assert_fails(self, report, label, sample_offset=None, on_rows=False):
        verdict, found = self.verdict(report)
        self.assertEqual(verdict["verdict"], "failed", (label, verdict))
        self.assertTrue(any("judged again from its samples: failed" in item for item in found), found)
        if sample_offset is not None:
            sample = report["seeds"][0]["phases"][0]["liftIndex"] + sample_offset
            where = f"rows anchor sample {sample} " if on_rows else f"sample {sample} "
            self.assertTrue(any(where in item for item in verdict["failures"]), (label, verdict))


class FlingReleaseTests(FlingRejudgeCase):
    """The strict checker's re-judge of three recorded flings (`FlingReleaseTests` in the Swift package): the release a
    few milliseconds into the first frame passes; a jump of the post, alone or with some rows, the incoming post of a
    handoff included, and a shift of the whole list without a release's shape fail."""

    def test_the_recorded_flings_pass(self):
        verdict, found = self.verdict(recorded_release())
        self.assertEqual(verdict["verdict"], "passed", verdict)
        self.assertEqual(found, [])
        self.assertLess(verdict["onsetResidual"], -0.8)
        verdict, found = self.verdict(recorded_clean_onset())
        self.assertEqual(verdict["verdict"], "passed", verdict)
        self.assertEqual(found, [])

    def test_a_jump_of_the_post_alone_at_the_onset_fails(self):
        for start in (1, 2, 3):
            for points in (1.2, -1.2):
                self.assert_fails(shift_onset(recorded_release(), points, start), (start, points))

    def test_the_fault_matrix_shifts_of_the_whole_list_at_the_first_step_fail(self):
        """Permanent 1.5 pt against the fling, and one commit of 2 pt either way."""
        self.assert_fails(shift_onset(recorded_release(), 1.5, 1, whole_list=True), "permanent 1.5")
        for points in (2.0, -2.0):
            self.assert_fails(shift_rows(recorded_release(), {1: points}, "whole"), ("one commit", points))

    def test_a_small_move_of_the_post_does_not_hide_a_larger_one_back(self):
        """1/3 pt one way in the lift sample, 1.2 pt the other way from the second step on: the post's offset from the
        rows changes by 1.2 pt."""
        report = recorded_clean_onset()
        plan = from_offset(report, 1.2, 2)
        plan[0] = 1 / 3
        self.assert_fails(shift_rows(report, plan, "post"), "post", sample_offset=2)

    def test_the_rows_beside_the_post_show_a_jump_its_neighbour_made_too(self):
        for start, points in ((2, 4 / 3), (1, 1.2)):
            report = recorded_clean_onset()
            self.assert_fails(shift_rows(report, from_offset(report, points, start), "post+next"), (start, points),
                              sample_offset=start)

    def test_a_shift_of_the_whole_list_after_the_lift_fails_frame_to_frame(self):
        report = recorded_clean_onset()
        self.assert_fails(shift_rows(report, from_offset(report, 4 / 3, 2), "whole"), "from lift+2", sample_offset=2)
        for points in (-2 / 3, -1.0):
            self.assert_fails(shift_rows(recorded_clean_onset(), {1: points}, "whole"), ("one commit", points))

    def test_a_first_step_caught_up_in_the_next_gets_no_credit(self):
        report = recorded_clean_onset()
        plan = from_offset(report, -1 / 3, 3)
        plan[1] = 2 / 3
        self.assert_fails(shift_rows(report, plan, "whole"), "caught up", sample_offset=2)

    def test_the_release_credit_needs_the_incoming_post_to_move_with_the_list(self):
        """The pin is handed over in the second step: the whole list 1 pt short in the first step passes as a release;
        with the incoming post 2/3 pt further from the handoff on there is no credit, and with another 2/3 pt three
        samples later its offset from the rows has changed by 4/3 pt."""
        report = recorded_handoff()
        lift, index = report["seeds"][0]["phases"][0]["liftIndex"], first_handoff(report)
        self.assertEqual(index, lift + 2)
        verdict, found = self.verdict(handoff_jump(recorded_handoff(), index, 0.0, 0.0, uniform=1.0))
        self.assertEqual(verdict["verdict"], "passed", verdict)
        self.assertEqual(found, [])
        self.assert_fails(handoff_jump(recorded_handoff(), index, 2 / 3, 0.0, uniform=1.0), "incoming",
                          sample_offset=2)
        incoming = report["seeds"][0]["phases"][0]["samples"][index]["topAnchor"]["rowID"]

        def twice(sample, row):
            if sample <= lift:
                return 0.0
            if row != incoming or sample < index:
                return 1.0
            return 1.0 + (4 / 3 if sample >= index + 3 else 2 / 3)
        self.assert_fails(shift_each(report, twice), "twice", sample_offset=5)

    def test_a_jump_of_the_incoming_post_against_the_rows_around_it_fails(self):
        """At the handoff the incoming post moves 2/3 pt one way and the other rows 2/3 pt the other, the outgoing post
        keeps its place: 4/3 pt within the list in one frame, with or without a release's shape before it."""
        for uniform in (0.0, 1.0):
            report = recorded_handoff()
            self.assert_fails(handoff_jump(report, first_handoff(report), 2 / 3, -2 / 3, uniform=uniform), uniform,
                              sample_offset=2)

    def test_a_jump_at_a_later_handoff_fails(self):
        """The same jump at a handoff after the onset span of the recorded release, whose first steps are credited."""
        report = recorded_release()
        index = first_handoff(report)
        self.assert_fails(handoff_jump(report, index, 2 / 3, -2 / 3), "later",
                          sample_offset=index - report["seeds"][0]["phases"][0]["liftIndex"])


class FlingRowGapTests(FlingRejudgeCase):
    """The strict checker's re-judge of the rows against each other (`FlingRowGapTests` in the Swift package): every
    two rows seen once in consecutive samples (on screen or just off it) keep their measured gap within 1 pt over their
    run, across every handoff; a pair is the same two rows throughout."""

    def test_an_incoming_post_that_moves_from_the_frame_before_the_handoff_fails(self):
        """2/3 pt one frame before the handoff and another 2/3 pt at it, or one frame after it: 4/3 pt against the
        rows beside it, while the outgoing post is already off screen."""
        for delay in (0, 1):
            report = recorded_release()
            index, outgoing, incoming = handoff_rows(report)
            self.assertEqual(seen_in(report, index - 1, outgoing), (True, False))
            second = index + delay

            def offset(sample, row):
                if row != incoming:
                    return 0.0
                return (2 / 3 if sample >= index - 1 else 0.0) + (2 / 3 if sample >= second else 0.0)
            lift = report["seeds"][0]["phases"][0]["liftIndex"]
            self.assert_fails(shift_each(report, offset), delay, sample_offset=second - lift, on_rows=True)

    def test_a_split_of_the_list_one_frame_before_the_handoff_fails(self):
        """One frame before the handoff the incoming post moves 2/3 pt one way and every other row but the outgoing
        post 2/3 pt the other."""
        report = recorded_release()
        index, outgoing, incoming = handoff_rows(report)

        def offset(sample, row):
            if sample < index - 1 or row == outgoing:
                return 0.0
            return 2 / 3 if row == incoming else -2 / 3
        lift = report["seeds"][0]["phases"][0]["liftIndex"]
        self.assert_fails(shift_each(report, offset), "split", sample_offset=index - 1 - lift, on_rows=True)

    def test_the_list_drifting_away_from_the_post_just_off_screen_fails(self):
        """From the handoff on every row but the outgoing post moves 1/3 pt further each frame up to 4/3 pt: 1/3 pt a
        frame for the list on screen, 4/3 pt against the post it handed over."""
        report = recorded_release()
        index, outgoing, _ = handoff_rows(report)
        for sample in range(index - 1, index + 4):
            self.assertTrue(seen_in(report, sample, outgoing)[0])

        def offset(sample, row):
            return 0.0 if sample < index or row == outgoing else min(sample - index + 1, 4) / 3
        lift = report["seeds"][0]["phases"][0]["liftIndex"]
        self.assert_fails(shift_each(report, offset), "drift", sample_offset=index + 3 - lift, on_rows=True)

    def test_two_posts_that_each_move_less_than_the_threshold_pass(self):
        """The outgoing post moves 2/3 pt in the frame before the handoff and the incoming post 2/3 pt at it: no row
        moves more than 2/3 pt against another."""
        report = recorded_handoff()
        index, outgoing, incoming = handoff_rows(report)
        self.assertEqual(seen_in(report, index - 1, outgoing), (True, False))

        def offset(sample, row):
            moved = (row == outgoing and sample >= index - 1) or (row == incoming and sample >= index)
            return 2 / 3 if moved else 0.0
        verdict, found = self.verdict(shift_each(report, offset))
        self.assertEqual(verdict["verdict"], "passed", verdict)
        self.assertEqual(found, [])
        self.assertLess(verdict["maxDeviation"], 1)

    def test_a_post_brought_by_a_handoff_before_the_lift_is_judged_against_the_rows(self):
        """The post pinned at the lift moves 1/3 pt in the lift sample and 4/3 pt from the second step on."""
        report = recorded_release()
        fling = report["seeds"][0]["phases"][0]
        lift = fling["liftIndex"]
        post = fling["samples"][lift]["topAnchor"]["rowID"]
        self.assertNotEqual(fling["samples"][0]["topAnchor"]["rowID"], post)

        def offset(sample, row):
            if row != post:
                return 0.0
            return 1 / 3 if sample == lift else (4 / 3 if sample >= lift + 2 else 0.0)
        self.assert_fails(shift_each(report, offset), "pinned at the lift", sample_offset=2, on_rows=True)


def tag_batch(report, sample):
    """`sample` presents a batch that tags its last row (a remeasure at an unchanged height): a mutation window over it
    and the three samples after it."""
    entry = report["seeds"][0]["phases"][0]["samples"][sample]
    last = max(entry["rows"], key=lambda row: row["order"])
    entry.update(batchApplied=True, changedRows=[last["rowID"]], changedOrders=[last["order"]])
    return report


def show_twice(report, sample, row, min_y, visible):
    """A second marker of `row` in `sample`: a copy of its row at `min_y`, visible or not."""
    entry = report["seeds"][0]["phases"][0]["samples"][sample]
    original = next(item for item in entry["rows"] if item["rowID"] == row)
    entry["rows"].append(dict(copy.deepcopy(original), minY=min_y, visible=visible))
    return report


class FlingPostMovementTests(FlingRejudgeCase):
    """The strict checker's re-judge of movements of the post that the chain fails wherever the rows around it hide
    them (`FlingPostMovementTests` in the Swift package), of rows shown twice, of the credit's timing, and of a gap that
    changes by exactly the threshold."""

    def test_a_post_that_moves_through_a_window_and_its_exit_fails(self):
        """0.8 pt in the first sample of a batch's window and another 0.8 pt in the first sample after it."""
        window = 95
        report = tag_batch(recorded_release(), window)
        self.assertEqual(self.verdict(copy.deepcopy(report))[0]["verdict"], "passed")
        post = report["seeds"][0]["phases"][0]["samples"][window]["topAnchor"]["rowID"]

        def offset(sample, row):
            return (-0.8 if sample >= window else 0.0) + (-0.8 if sample >= window + 4 else 0.0) if row == post else 0.0
        lift = report["seeds"][0]["phases"][0]["liftIndex"]
        self.assert_fails(shift_each(report, offset), "window exit", sample_offset=window + 4 - lift)

    def test_a_post_that_moves_through_a_batch_under_the_finger_fails(self):
        """2/3 pt in one sample and another 2/3 pt in the next, which presents a batch, while the finger holds the
        list."""
        batch = 31
        report = tag_batch(recorded_release(), batch)
        self.assertEqual(self.verdict(copy.deepcopy(report))[0]["verdict"], "passed")
        post = report["seeds"][0]["phases"][0]["samples"][batch]["topAnchor"]["rowID"]

        def offset(sample, row):
            return (2 / 3 if sample >= batch - 1 else 0.0) + (2 / 3 if sample >= batch else 0.0) if row == post else 0.0
        lift = report["seeds"][0]["phases"][0]["liftIndex"]
        self.assert_fails(shift_each(report, offset), "finger", sample_offset=batch - lift)

    def test_the_post_and_the_list_share_one_threshold(self):
        """The whole list 0.9 pt in one frame and the post another 0.9 pt with it, on a clean onset and in the onset
        span after a credited release."""
        for report, offset in ((recorded_clean_onset(), 6), (recorded_release(), 5)):
            fling = report["seeds"][0]["phases"][0]
            start = fling["liftIndex"] + offset
            post = fling["samples"][start]["topAnchor"]["rowID"]
            shifted = shift_each(report, lambda sample, row: 0.0 if sample < start else 1.8 if row == post else 0.9)
            self.assert_fails(shifted, offset, sample_offset=offset)

    def test_a_row_shown_twice_is_inconclusive(self):
        """One sample before a handoff the incoming post, on screen, jumps 4 pt (or not) and a second marker of it
        shows just below the screen."""
        for jump in (-4.0, 0.0):
            report = recorded_release()
            index, _, incoming = handoff_rows(report)
            self.assertEqual(seen_in(report, index - 1, incoming), (True, True))
            shift_each(report, lambda sample, row: jump if sample == index - 1 and row == incoming else 0.0)
            show_twice(report, index - 1, incoming, 842.0, False)
            verdict, found = self.verdict(report)
            self.assertEqual(verdict["verdict"], "inconclusive", (jump, verdict))
            self.assertTrue(any("rowObservedTwice" in item for item in verdict["inconclusive"]), verdict)
            self.assertTrue(any("judged again from its samples: inconclusive" in item for item in found), found)

    def test_a_post_shown_twice_that_jumps_fails(self):
        """The post jumps 4 pt in one sample, and a second marker shows it there too."""
        sample = 70
        report = recorded_release()
        fling = report["seeds"][0]["phases"][0]
        post = fling["samples"][sample]["topAnchor"]["rowID"]
        shift_each(report, lambda index, row: -4.0 if index == sample and row == post else 0.0)
        moved = next(item for item in fling["samples"][sample]["rows"] if item["rowID"] == post)
        show_twice(report, sample, post, moved["minY"], moved["visible"])
        self.assert_fails(report, "post twice", sample_offset=sample - fling["liftIndex"])

    def test_a_gap_that_changes_by_exactly_the_threshold_passes(self):
        """After the handoff the post, or the row after it, moves 1/3 pt in one sample and 1 pt in all from the next:
        exactly 1 pt passes, 4/3 pt fails."""
        start = 55
        for which in ("post", "next"):
            for total, passes in ((1.0, True), (4 / 3, False)):
                report = recorded_handoff()
                index, _, incoming = handoff_rows(report)
                rows = report["seeds"][0]["phases"][0]["samples"][start]["rows"]
                order = next(row["order"] for row in rows if row["rowID"] == incoming)
                row_id = incoming if which == "post" else next(row["rowID"] for row in rows if row["order"] == order + 1)

                def offset(sample, row, row_id=row_id, total=total):
                    if row != row_id or sample < start:
                        return 0.0
                    return 1 / 3 if sample == start else total
                shifted = shift_each(report, offset)
                if passes:
                    verdict, found = self.verdict(shifted)
                    self.assertEqual(verdict["verdict"], "passed", (which, verdict))
                    self.assertEqual(found, [])
                else:
                    lift = report["seeds"][0]["phases"][0]["liftIndex"]
                    self.assert_fails(shifted, which, sample_offset=start + 1 - lift, on_rows=True)

    def test_the_credit_needs_the_interval_into_the_origin_on_time(self):
        """The three samples before the origin 4, 8 and 12 ms earlier: the interval into it is late, the recorded
        release gets no credit, and its second step fails."""
        report = recorded_release()
        fling = report["seeds"][0]["phases"][0]
        origin = fling["liftIndex"]
        for offset, milliseconds in ((3, 4), (2, 8), (1, 12)):
            fling["samples"][origin - offset]["timestamp"] -= milliseconds / 1000
        self.assert_fails(report, "late into the origin", sample_offset=2)


def handover(report, list_points):
    """From the first handoff after the lift on, every row moved by `list_points` and the incoming post as much
    again."""
    index, _, incoming = handoff_rows(report)
    return shift_each(report, lambda sample, row: 0.0 if sample < index else (2 if row == incoming else 1) * list_points)


def broken_chain(report, points):
    """The post handed over at the first handoff after the lift missing from that sample (its rows and store orders),
    so the chain breaks there, and every row moved by `points` in the sample after it."""
    index, outgoing, _ = handoff_rows(report)
    entry = report["seeds"][0]["phases"][0]["samples"][index]
    entry["rows"] = [row for row in entry["rows"] if row["rowID"] != outgoing]
    entry["anchorOrders"] = [row for row in entry["anchorOrders"] if row["rowID"] != outgoing]
    return shift_each(report, lambda sample, row: points if sample == index + 1 else 0.0), index


class FlingHandoffAndRebaseTests(FlingRejudgeCase):
    """The strict checker's re-judge of the incoming post's step at a handoff (`FlingIncomingStepTests` in the Swift
    package) and of the release credit used once (`FlingReleaseOnceTests`)."""

    def test_an_incoming_post_that_moves_with_and_against_the_list_fails(self):
        """At the handoff the whole list moves 2/3 or 0.9 pt and the incoming post as much again: after the recorded
        release, and at the second deceleration step."""
        for make in (recorded_release, recorded_handoff):
            for points in (2 / 3, 0.9):
                report = make()
                index = handoff_rows(report)[0]
                lift = report["seeds"][0]["phases"][0]["liftIndex"]
                verdict, found = self.verdict(handover(report, points))
                self.assertEqual(verdict["verdict"], "failed", (make.__name__, points, verdict))
                self.assertTrue(any(f"incoming anchor sample {index} " in item for item in verdict["failures"]),
                                (make.__name__, points, verdict))
                self.assertTrue(any("judged again from its samples: failed" in item for item in found), found)

    def test_a_jump_after_a_broken_chain_fails_and_its_control_does_not(self):
        """0.9 pt for one sample after a break: the step after it fails as without the credit; without the jump
        nothing fails there."""
        report, index = broken_chain(recorded_release(), 0.9)
        verdict, _ = self.verdict(report)
        self.assertEqual(verdict["verdict"], "failed", verdict)
        self.assertTrue(any(f"sample {index + 2} " in item for item in verdict["failures"]), verdict)
        control, index = broken_chain(recorded_release(), 0.0)
        verdict, _ = self.verdict(control)
        self.assertEqual(verdict["verdict"], "inconclusive", verdict)
        self.assertFalse(any(f"sample {index + 2} " in item for item in verdict["failures"]), verdict)

    def test_a_retry_after_a_jump_after_a_broken_chain_is_rejected(self):
        """The broken trace with its jump as an earlier attempt, and a passing final attempt: the earlier attempt
        failed, and a failure is never repeated."""
        earlier, _ = broken_chain(recorded_release(), 0.9)
        report = shift_onset(recorded_release(), -1.2, 1, whole_list=True)
        fling = report["seeds"][0]["phases"][0]
        final, _ = self.verdict(copy.deepcopy(report))
        self.assertEqual(final["verdict"], "passed", final)
        fling["attempts"] = [earlier["seeds"][0]["phases"][0]]
        _, found = self.verdict(report)
        self.assertTrue(any("attempt 1 judged again from its samples: failed" in item for item in found), found)


def with_touch_gap(report, offset=2):
    """The fling with a touch skipped `offset` samples before the lift: the finger and the list stand still for that
    sample (every row and the top anchor where they were in the sample before) and catch up in the next."""
    fling = report["seeds"][0]["phases"][0]
    samples, gap = fling["samples"], fling["liftIndex"] - offset
    samples[gap]["fingerY"] = samples[gap - 1]["fingerY"]
    back = samples[gap - 1]["topAnchor"]["minY"] - samples[gap]["topAnchor"]["minY"]
    for row in samples[gap]["rows"]:
        row["minY"] += back
    samples[gap]["topAnchor"]["minY"] += back
    return report


def tag_layout(report, sample):
    """`sample` presents a batch that changed layout and tags its last row (`tag_batch`, with the height change
    flag)."""
    report["seeds"][0]["phases"][0]["samples"][sample]["heightChangeApplied"] = True
    return tag_batch(report, sample)


class TouchGapChangeTests(FlingRejudgeCase):
    """The strict checker's re-judge of a touch gap before the lift with a layout change at the lift
    (`FlingTouchGapChangeTests` in the Swift package): the onset stays inconclusive, the touch gap is named, and the
    rest of the deceleration is judged."""

    def test_a_change_at_the_lift_after_a_touch_gap_is_inconclusive(self):
        for make in (recorded_release, recorded_clean_onset):
            report = with_touch_gap(make())
            verdict, _ = self.verdict(tag_layout(report, report["seeds"][0]["phases"][0]["liftIndex"]))
            self.assertEqual(verdict["verdict"], "inconclusive", (make.__name__, verdict))
            self.assertTrue(any("touchGapBeforeLift" in item for item in verdict["inconclusive"]), verdict)
            self.assertTrue(any("mutationOverlaps(TimelineSpikeKit.MutationOverlap.liftSample)" in item
                                for item in verdict["inconclusive"]), verdict)

    def test_a_later_jump_after_a_touch_gap_and_a_change_at_the_lift_fails(self):
        """2 pt for one sample, 20 samples after the lift, of the post alone or of the whole list, with the change
        tagged at the lift or in the sample after it."""
        for make in (recorded_release, recorded_clean_onset):
            for tagged in (0, 1):
                for rows in ("post", "whole"):
                    report = with_touch_gap(make())
                    tag_layout(report, report["seeds"][0]["phases"][0]["liftIndex"] + tagged)
                    label = f"{make.__name__}, change at lift+{tagged}, {rows}"
                    self.assert_fails(shift_rows(report, {20: 2.0}, rows), label, sample_offset=20)

    def broken_at_the_lift(self, make, jump):
        """The pinned post loses its marker in the lift sample, which presents a layout change (no bridge), and the
        whole list is `jump` points off 20 samples after the lift."""
        report = shift_rows(with_touch_gap(make()), {20: jump}, "whole")
        fling = report["seeds"][0]["phases"][0]
        tag_layout(report, fling["liftIndex"])
        entry = fling["samples"][fling["liftIndex"]]
        entry["rows"] = [row for row in entry["rows"] if row["rowID"] != entry["topAnchor"]["rowID"]]
        entry["topAnchor"].update(minY=None, height=0)
        return report

    def test_a_touch_gap_is_named_when_the_chain_breaks_at_the_lift(self):
        """The onset is unresolved and the touch gap is still named."""
        for make in (recorded_release, recorded_clean_onset):
            verdict, _ = self.verdict(self.broken_at_the_lift(make, 0))
            self.assertEqual(verdict["verdict"], "inconclusive", (make.__name__, verdict))
            self.assertTrue(any("unresolvedOnset" in item for item in verdict["inconclusive"]), verdict)
            self.assertTrue(any("touchGapBeforeLift" in item for item in verdict["inconclusive"]), verdict)

    def test_a_later_jump_fails_when_the_chain_breaks_at_the_lift(self):
        """The walk seeds at the first clean pair once the chain recovers: a 2 pt jump of the whole list fails."""
        for make in (recorded_release, recorded_clean_onset):
            report = self.broken_at_the_lift(make, 2.0)
            self.assert_fails(report, make.__name__, sample_offset=20)
            verdict, _ = self.verdict(report)
            self.assertTrue(any("unresolvedOnset" in item for item in verdict["inconclusive"]), verdict)
            self.assertTrue(any("touchGapBeforeLift" in item for item in verdict["inconclusive"]), verdict)


def probe_with_attempts(final, earlier):
    """A probe test's report whose fling (seed 15, step 7) ends with `final` after the `earlier` attempts (fling
    phases, in order, each with the status it reports)."""
    phase = copy.deepcopy(final)
    phase["attempts"] = [copy.deepcopy(attempt) for attempt in earlier]
    return {"seeds": [{"seed": 15, "phases": [phase]}]}


def reported(report, status, reasons=()):
    """The recorded fling of `report` as an attempt that reports `status` with `reasons`."""
    fling = copy.deepcopy(report["seeds"][0]["phases"][0])
    fling.update(status=status, inconclusive=list(reasons), failures=[])
    return fling


class ProbeRetryTests(unittest.TestCase):
    """A probe test's repeated drags and flings against the re-judge (`check_probe_test`): a retry after an attempt
    the re-judge failed, whatever the report says, a missing verdict and a re-judge error are problems; the count and
    the reported statuses are always checked."""

    def attempts(self, report):
        _, _, attempts = report_module.check_probe_test(report, report_module.swift_rejudge(rejudge_path()))
        return attempts

    def test_a_retry_after_an_attempt_the_rejudge_failed_is_rejected(self):
        """The earlier attempt reports inconclusive, but a 2 pt jump 20 samples after the lift, of the post alone or of
        the whole list, fails it."""
        for rows in ("post", "whole"):
            jumped = reported(shift_rows(recorded_release(), {20: 2.0}, rows), "inconclusive", [OTHER_REASON])
            found = self.attempts(probe_with_attempts(reported(recorded_release(), "passed"), [jumped]))
            self.assertTrue(any("attempt 1 of 2 judged again from its samples: failed" in item for item in found),
                            (rows, found))

    def test_a_run_that_follows_the_rule_passes(self):
        """A judge pass the report made inconclusive (a workload requirement) may be repeated, and a final failure is
        the probe test's own verdict (a fault control's)."""
        repeated = reported(recorded_release(), "inconclusive", [OTHER_REASON])
        self.assertEqual(self.attempts(probe_with_attempts(reported(recorded_release(), "passed"), [repeated])), [])
        final = reported(shift_rows(recorded_release(), {20: 2.0}, "whole"), "failed")
        self.assertEqual(self.attempts(probe_with_attempts(final, [repeated])), [])

    def shared_step(self, later_step):
        """A fling whose earlier attempt the re-judge fails, then a clean fling of the same seed given step
        `later_step` (the first fling is step 7)."""
        jumped = reported(shift_rows(recorded_release(), {20: 2.0}, "whole"), "inconclusive", [OTHER_REASON])
        report = probe_with_attempts(reported(recorded_release(), "passed"), [jumped])
        clean = reported(recorded_release(), "inconclusive", [OTHER_REASON])
        second = probe_with_attempts(reported(recorded_release(), "passed"), [clean])["seeds"][0]["phases"][0]
        for phase in [second] + second["attempts"]:
            phase["stepIndex"] = later_step
        report["seeds"][0]["phases"].append(second)
        return report

    def test_two_flings_that_share_a_step_have_no_verdict_of_their_own(self):
        """The re-judge's verdicts are keyed by seed, step and attempt: two flings with one step index, the clean one
        last, must not lend the first the clean verdict. With distinct steps the failure is found as usual."""
        self.assertTrue(any("attempt 1 of 2 judged again from its samples: failed" in item
                            for item in self.attempts(self.shared_step(8))))
        found = self.attempts(self.shared_step(7))
        self.assertTrue(any("step 7 [fling] attempt 1 of 2 has no verdict of its own" in item for item in found), found)
        self.assertTrue(any("step 7 [fling] attempt 2 of 2 has no verdict of its own" in item for item in found), found)

    def test_a_shared_step_fails_the_strict_check_too(self):
        problems = []
        report_module.check_rejudged(self.shared_step(7), report_module.swift_rejudge(rejudge_path()), problems)
        self.assertTrue(any("judged again from its samples: duplicate" in item for item in problems), problems)

    def seven(self):
        """Six attempts with a touch gap, then a pass: one attempt more than the rule allows."""
        gapped = reported(with_touch_gap(recorded_release()), "inconclusive", [GAP_REASON])
        return probe_with_attempts(reported(recorded_release(), "passed"), [gapped] * 6)

    def test_seven_attempts_fail(self):
        found = self.attempts(self.seven())
        self.assertTrue(any("attempt 7 of 7 breaks the retry rule" in item for item in found), found)

    def test_seven_attempts_fail_without_a_verdict_for_one(self):
        report = self.seven()
        report["seeds"][0]["phases"][0]["attempts"][0]["stepIndex"] = 500
        found = self.attempts(report)
        self.assertTrue(any("attempt 1 of 7 was not judged again" in item for item in found), found)
        self.assertTrue(any("attempt 7 of 7 breaks the retry rule" in item for item in found), found)

    def test_seven_attempts_fail_when_the_rejudge_cannot_run(self):
        report = self.seven()
        del report["seeds"][0]["phases"][0]["attempts"][0]["samples"][10]["timestamp"]
        found = self.attempts(report)
        self.assertTrue(any("could not be judged again" in item for item in found), found)
        self.assertTrue(any("attempt 7 of 7 breaks the retry rule" in item for item in found), found)


class LiftDeliveryTests(unittest.TestCase):
    """The lift delivery is printed and changes no verdict: a report with the recorded fields and one without both
    summarise, with the same verdicts."""

    def judged(self, report):
        return report_module.check_rejudged(report, report_module.swift_rejudge(rejudge_path()), [])

    def with_earlier_attempt(self, reports, short=False):
        """`reports` with an inconclusive earlier attempt of seed 1's fling (the fixture's fling), its first
        deceleration step short when `short`: three flings in all, the earlier attempt first."""
        attempt = late_attempt("fling")
        attempt["stepIndex"] = 7
        attempt["inconclusive"] = []
        if short:
            short_first_step(attempt)
        reports[0]["seeds"][0]["phases"][7]["attempts"] = [attempt]
        return reports

    def test_a_report_without_the_fields_summarises(self):
        probe = green()[0]
        lines = report_module.describe_lift_delivery(probe, self.judged(probe))
        self.assertEqual(lines[0], "Lift delivery (recorded only, no rule reads it): 2 flings")
        self.assertIn("- pan ended minus the lift update's model time: not recorded", lines)
        self.assertIn("- decelerating at the lift update's first callback: not recorded", lines)
        self.assertIn("- onset residual of the first deceleration step below -0.5 pt: 0 of 2 fitted onsets", lines)

    def test_an_even_count_has_the_mean_of_the_two_middle_values_as_its_median(self):
        probe = with_lift_delivery(green()[0], [(2.0, True), (6.0, False)])
        lines = report_module.describe_lift_delivery(probe, self.judged(probe))
        self.assertIn("- pan ended minus the lift update's model time (2 flings): min 2.0 ms, median 4.0 ms, p99 6.0 "
                      "ms, max 6.0 ms", lines)

    def test_an_odd_count_has_the_middle_value_as_its_median(self):
        reports = self.with_earlier_attempt(green())
        probe = with_lift_delivery(reports[0], [(6.5, True), (2.0, True), (3.0, True)])
        lines = report_module.describe_lift_delivery(probe, None)
        self.assertIn("- pan ended minus the lift update's model time (3 flings): min 2.0 ms, median 3.0 ms, p99 6.5 "
                      "ms, max 6.5 ms", lines)
        four = [9.0, 1.0, 5.0, 2.0]
        self.assertEqual(report_module.median(sorted(four)), 3.5)
        self.assertEqual(report_module.median([1.0, 2.0, 7.0]), 2.0)
        self.assertEqual(report_module.percentile(sorted(four), 0.99), 9.0)

    def test_the_count_is_of_the_flings_not_yet_decelerating(self):
        for flags, expected in (([True, True, False], "1 of 3"), ([False, True, False], "2 of 3")):
            reports = self.with_earlier_attempt(green())
            probe = with_lift_delivery(reports[0], [(3.0, flag) for flag in flags])
            lines = report_module.describe_lift_delivery(probe, None)
            self.assertIn(f"- not yet decelerating at the lift update's first callback: {expected} recorded", lines)

    def test_an_earlier_attempt_with_a_short_first_step_is_listed(self):
        reports = self.with_earlier_attempt(green(), short=True)
        probe = with_lift_delivery(reports[0], [(7.5, False), (2.0, True), (3.0, True)])
        judged = self.judged(probe)
        self.assertEqual(judged[(1, 7, 0)]["verdict"], "failed")
        self.assertEqual(judged[(1, 7, None)]["verdict"], "passed")
        lines = report_module.describe_lift_delivery(probe, judged)
        self.assertEqual(lines[0], "Lift delivery (recorded only, no rule reads it): 3 flings")
        self.assertIn("- onset residual of the first deceleration step below -0.5 pt: 1 of 3 fitted onsets", lines)
        listed = [line for line in lines if line.startswith("  - ")]
        self.assertEqual(len(listed), 1, lines)
        residual = judged[(1, 7, 0)]["onsetResidual"]
        self.assertLess(residual, -0.5)
        self.assertEqual(listed[0], f"  - seed 1 step 7 attempt 1/2: onset residual {residual:.3f} pt, pan ended "
                                    "+7.5 ms, decelerating at the first callback: no")

    def test_a_short_first_step_is_listed_with_its_delivery(self):
        reports = green()
        short_first_step(reports[0]["seeds"][1]["phases"][7])
        probe = with_lift_delivery(reports[0], [(2.0, True), (6.5, False)])
        judged = self.judged(probe)
        self.assertEqual(judged[(2, 7, None)]["verdict"], "failed")
        lines = report_module.describe_lift_delivery(probe, judged)
        self.assertIn("- onset residual of the first deceleration step below -0.5 pt: 1 of 2 fitted onsets", lines)
        listed = [line for line in lines if line.startswith("  - seed 2 step 7 attempt 1/1: onset residual -")]
        self.assertEqual(len(listed), 1, lines)
        self.assertTrue(listed[0].endswith("pan ended +6.5 ms, decelerating at the first callback: no"), listed)
        self.assertFalse(any("r1" in line for line in lines), lines)

    def test_without_a_rejudge_no_residual_is_printed(self):
        lines = report_module.describe_lift_delivery(green()[0], None)
        self.assertIn("- onset residual of the first deceleration step below -0.5 pt: 0 of 0 fitted onsets", lines)

    def test_entries_that_are_not_objects_are_skipped(self):
        probe = with_lift_delivery(green()[0], [(2.0, True), (6.0, False)])
        first = probe["seeds"][0]["phases"][7]
        first["gesture"] = "not an object"
        second = probe["seeds"][1]["phases"][7]
        second["samples"][second["liftIndex"]] = 5
        second["attempts"] = [7]
        probe["seeds"].append(3)
        probe["seeds"][0]["phases"].append("not a phase")
        judged = {(1, 7, None): "not a verdict", (2, 7, None): {"onsetResidual": "x"}}
        lines = report_module.describe_lift_delivery(probe, judged)
        self.assertEqual(lines[0], "Lift delivery (recorded only, no rule reads it): 2 flings")
        self.assertIn("- pan ended minus the lift update's model time: not recorded", lines)
        self.assertIn("- not yet decelerating at the lift update's first callback: 1 of 1 recorded", lines)
        for value in ("x", 4, None, [], {"samples": 3, "liftIndex": 0, "gesture": {}}):
            report = with_lift_delivery(green()[0], [(2.0, True), (6.0, False)])
            report["seeds"][0]["phases"][7]["samples"] = value
            report_module.describe_lift_delivery(report, None)

    def test_a_malformed_fling_keeps_its_verdict_lines_and_exit_code(self):
        reports = green()
        reports[0]["seeds"][0]["phases"][7]["gesture"] = "not an object"
        with tempfile.TemporaryDirectory() as directory:
            paths = []
            for index, report in enumerate(reports):
                paths.append(os.path.join(directory, f"report-{index}.json"))
                with open(paths[-1], "w") as handle:
                    json.dump(report, handle)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = report_module.main(strict_arguments() + paths)
        text = output.getvalue()
        self.assertEqual(code, 1, text)
        self.assertIn("  strict: Lift delivery (recorded only, no rule reads it): 2 flings", text)
        self.assertTrue(text.rstrip().endswith("overall: FAIL (strict candidate gate)"), text)

    def test_the_fields_change_no_verdict(self):
        cases = {"green": lambda reports: None,
                 "short first step": lambda reports: short_first_step(reports[0]["seeds"][1]["phases"][7])}
        for name, change in cases.items():
            without = green()
            change(without)
            with_fields = copy.deepcopy(without)
            with_lift_delivery(with_fields[0], [(2.0, True), (9.0, False)])
            rejudge = report_module.swift_rejudge(rejudge_path())
            self.assertEqual(rejudge(with_fields[0]), rejudge(without[0]), name)
            self.assertEqual(problems(with_fields), problems(without), name)
        self.assertEqual(problems(copy.deepcopy(green())), [])

    def test_strict_output_prints_the_lift_delivery_and_the_same_verdict(self):
        outputs = []
        for reports in (green(), [with_lift_delivery(green()[0], [(2.0, True), (6.0, False)])] + green()[1:]):
            with tempfile.TemporaryDirectory() as directory:
                paths = []
                for index, report in enumerate(reports):
                    paths.append(os.path.join(directory, f"report-{index}.json"))
                    with open(paths[-1], "w") as handle:
                        json.dump(report, handle)
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    code = report_module.main(strict_arguments() + paths)
                outputs.append((code, output.getvalue()))
        for code, text in outputs:
            self.assertEqual(code, 0, text)
            self.assertIn("  strict: Lift delivery (recorded only, no rule reads it): 2 flings", text)
            self.assertIn("overall: PASS (strict candidate gate)", text)
        self.assertIn("  strict: - pan ended minus the lift update's model time (2 flings): min 2.0 ms, median 4.0 ms",
                      outputs[1][1])

if __name__ == "__main__":
    unittest.main()
