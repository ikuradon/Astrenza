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
# The seed whose fling holds a repost's growth (its media box grows in the drag instead); the other holds a media box's.
REPOST_HELD = 2
FLING = report_module.HOME_PHASES.index("fling")
DRAG = report_module.HOME_PHASES.index("drag")
MIDDLE, STALLED, CLOSED = sorted(report_module.HOME_GAP_STEPS)
NEWER_SCAN, OLDER_SCAN, EXCEPTION_SCAN = sorted(report_module.HOME_SCAN_STEPS)
RESTORE = report_module.HOME_RESTORE_STEP
# A media frame's height in a column 100 pt wide: the cap box's, then a 16:9 picture's (a growth), and a picture at
# most the cap's aspect, which keeps the cap height (only its box's width changes).
CAP_TO_WIDE = (87.719, 56.18)
CAP_TO_NARROW = (87.719, 87.719)


def home_phase(index, kind, requested, applied):
    """A measured phase of the home replay, built like the candidate's, with its step's requirements; the fling's hold
    has no tagged exercises, and the growth it holds is a media box's layout change (no points announced, its release
    batch logs the frame's heights before and after in `mediaFrames` and names the row in `mediaGrown`)."""
    phase = base.measured_phase(index, kind, iter(range(100 * (index + 1), 100 * (index + 2))), requested, applied)
    if kind == "fling":
        del phase["hold"]["exercise"]
        del phase["hold"]["insertExercise"]
        phase["hold"]["items"][0].update(kind="layout", points=None)
        release = phase["hold"]["releases"][0]
        for entry in applied:
            if entry["step"] == index and entry["sample"] == release["sample"]:
                entry["heightChanges"]["e00004"] = None
                entry["mediaFrames"] = {"e00004": list(CAP_TO_WIDE)}
                entry["mediaGrown"] = ["e00004"]
    phase["requirements"] = [{"name": name, "met": True} for name in report_module.HOME_STEP_REQUIREMENTS[index]]
    return phase


def gap_sample(frame, filled=(), changed=(), gap_height=76):
    """A gap step's sample: the top anchor e00003, the gap row at 520 (gap-100, the middle gap, or gap-50 at the
    bottom), and the posts of the load above it once applied."""
    entry = base.sample(changed=changed, secondary=False)
    entry.update(frame=frame, timestamp=frame / 60)
    for offset, row_id in enumerate(filled):
        entry["rows"].append(base.row(row_id, 100, 220 + 100 * offset))
    return entry


def home_gap_phase(index, applied):
    """A gap step as the replay reports it: the middle gap's load applies two posts above its row (logged, naming the
    row), the bottom gap's load stalls (the row stays with its reason), the next one closes it (the last row shows
    its range loaded)."""
    outcome = report_module.HOME_GAP_STEPS[index]
    row, lower, upper = ("gap-100", 100, 200) if outcome == "loaded" else ("gap-50", 50, 90)
    filled = ["f0001", "f0002"] if outcome == "loaded" else []
    samples = [gap_sample(frame, filled if frame >= 2 else (), filled if frame == 2 else ()) for frame in range(4)]
    for entry in samples:
        entry["rows"].append(base.row(row, 76, 520))
    if filled:
        applied.append({"batch": 10 + index, "frame": 2, "step": index, "sample": 2, "inserted": list(filled),
                        "removed": [], "heightChanges": {}, "scroll": 0, "requests": [], "filledGap": row})
    evidence = {"rowID": row, "lowerBound": lower, "upperBound": upper, "requested": [lower, upper], "delivered": True,
                "filled": list(filled), "gapClosed": outcome == "closed",
                "rowAfter": {"loaded": "idle", "failed": "failed", "closed": "loaded"}[outcome]}
    if filled:
        # The layout positions at the phase end (top minus the ruler 100), as the samples show them.
        evidence.update(placements=[{"rowID": item, "top": 120 + 100 * offset} for offset, item in enumerate(filled)],
                        boundary={"rowID": row, "top": 420})
    if outcome == "failed":
        evidence.update(failure="unreachable", reason="A relay could not be reached")
    return {"stepIndex": index, "kind": "gapLoad", "status": "passed", "maxDeviation": 0, "sampleCount": len(samples),
            "coveredFrames": len(samples), "expectedFrames": len(samples), "travel": 0, "failures": [],
            "inconclusive": [], "delivered": False, "attempts": [], "samples": samples, "gapLoad": evidence,
            "requirements": [{"name": name, "met": True} for name in report_module.HOME_STEP_REQUIREMENTS[index]]}


def home_restore_phase(index, applied):
    """The relaunch: a blank frame, then the saved post e00003 at the checkpoint (ruler 100, offset 20); the
    relaunch's first page, with the saved post, is logged with the step, without a sample."""
    samples = [{"frame": 0, "timestamp": 0, "appliedRequests": [], "changedRows": [], "rows": []}]
    for frame in range(1, 4):
        entry = base.sample(secondary=False)
        entry.update(frame=frame, timestamp=frame / 60, listViewport={"minY": 100, "maxY": 800})
        samples.append(entry)
    applied.append({"batch": 30, "frame": 1, "step": index, "sample": None,
                    "inserted": ["e00003", "r0002", "gap-50", "scan"],
                    "removed": [], "heightChanges": {}, "scroll": 0, "requests": []})
    return {"stepIndex": index, "kind": "relaunchRestore", "status": "passed", "maxDeviation": 0,
            "sampleCount": len(samples), "coveredFrames": len(samples), "expectedFrames": len(samples), "travel": 0,
            "failures": [], "inconclusive": [], "delivered": False, "attempts": [], "samples": samples,
            "requirements": [{"name": name, "met": True} for name in report_module.HOME_STEP_REQUIREMENTS[index]]}


# Where the scan row is in each scan step (layout points, the list's area 100 to 800, its middle 450): in the lower
# half for the newer end, in the upper half (below the top anchor e00003, 120 to 220) for the older end.
SCAN_ROW_TOP = {"newer": 520, "older": 230}
SCAN_ROW_HEIGHT = 52


# The scan row's lower neighbour in the exception step, and the token of each older scan step's tap.
NEIGHBOUR = "n0011"
NEIGHBOUR_HEIGHT = 80


def token_of(index):
    return 100 + index


def home_scan_phase(index, applied):
    """A scan step as the replay reports it: one tap on the scan row, with the frames it was decided on and its tap
    token (an older end's only); the read's two posts apply from frame 2 on, above the row for the newer end and below
    it for the older end, logged naming the row and the end. The older step's token is ended by an inset change before
    its fill, which keeps the post at the top; the exception step's is not (`home_exception_phase`)."""
    if index == report_module.HOME_EXCEPTION_STEP:
        return home_exception_phase(index, applied)
    end = report_module.HOME_SCAN_STEPS[index]
    top = SCAN_ROW_TOP[end]
    filled = [f"s{index}01", f"s{index}02"]
    places = [320, 420] if end == "newer" else [300, 400]
    samples = []
    for frame in range(4):
        entry = base.sample(changed=filled if frame == 2 else (), secondary=False)
        entry.update(frame=frame, timestamp=frame / 60)
        entry["rows"].append(base.row("scan", SCAN_ROW_HEIGHT, top))
        if frame >= 2:
            entry["rows"] += [base.row(item, 80, place) for item, place in zip(filled, places)]
        samples.append(entry)
    applied.append({"batch": 40 + index, "frame": 2, "step": index, "sample": 2, "inserted": list(filled),
                    "removed": [], "heightChanges": {}, "scroll": 0, "requests": [], "filledGap": "scan",
                    "filledEnd": end})
    token = token_of(index) if end == "older" else None
    tap = {"rowID": "scan", "end": end, "rowMinY": top, "rowHeight": SCAN_ROW_HEIGHT, "viewportMinY": 100,
           "viewportMaxY": 800, "tickTime": 10.0 + index, "token": token}
    record = {"ends": [], "fills": []}
    if token is not None:
        record["ends"].append({"token": token, "reason": "foreignOffset", "tickTime": 10.05 + index})
        record["fills"].append({"token": token, "tickTime": 10.1 + index, "kept": "e00003", "exception": False})
    return {"stepIndex": index, "kind": "gapLoad", "status": "passed", "maxDeviation": 0, "sampleCount": len(samples),
            "coveredFrames": len(samples), "expectedFrames": len(samples), "travel": 0, "failures": [],
            "inconclusive": [], "delivered": False, "attempts": [], "samples": samples, "loadTaps": [tap],
            "scanLoad": {"filled": list(filled)}, "tapTokens": record,
            "requirements": [{"name": name, "met": True} for name in report_module.HOME_STEP_REQUIREMENTS[index]]}


def home_exception_phase(index, applied):
    """The exception step: the scan row in the upper half below the post at the top (e00003), its lower neighbour
    pinned; the tap at the source's tick 0, the fill at the tick of frame 2 (the samples' clock), nothing ending the
    token between. The fill's two posts land below the row, the neighbour stays at 282 and the row and the post above
    it move up by the posts' 160 pt; the batch carries the token."""
    filled = [f"s{index}01", f"s{index}02"]
    token = token_of(index)
    samples = []
    for frame in range(4):
        moved = 160 if frame >= 2 else 0
        entry = {"timestamp": frame / 60, "frame": frame, "appliedRequests": [],
                 "changedRows": [{"rawValue": item} for item in (filled if frame == 2 else ())],
                 "rows": [base.row("scan", SCAN_ROW_HEIGHT, 230 - moved), base.row(NEIGHBOUR, NEIGHBOUR_HEIGHT, 282)],
                 "topAnchor": {"rowID": {"rawValue": NEIGHBOUR}, "minY": 282, "height": NEIGHBOUR_HEIGHT},
                 "rulerY": 100, "listViewport": {"minY": 100, "maxY": 800}, "touching": False}
        if frame < 2:
            entry["rows"].insert(0, base.row("e00003", 100, 120))
        else:
            entry["rows"] += [base.row(item, 80, place) for item, place in zip(filled, [122, 202])]
        samples.append(entry)
    applied.append({"batch": 40 + index, "frame": 2, "step": index, "sample": 2, "inserted": list(filled),
                    "removed": [], "heightChanges": {}, "scroll": 0, "requests": [], "filledGap": "scan",
                    "filledEnd": "older", "tapToken": token})
    tap = {"rowID": "scan", "end": "older", "rowMinY": 230, "rowHeight": SCAN_ROW_HEIGHT, "viewportMinY": 100,
           "viewportMaxY": 800, "tickTime": 0.0, "token": token}
    layout = {"anchor": "e00003", "anchorBefore": 20, "anchorAfter": -140, "keptBefore": 182, "keptAfter": 182,
              "fillHeight": 160}
    record = {"ends": [], "fills": [{"token": token, "tickTime": 2 / 60, "kept": NEIGHBOUR, "exception": True,
                                     "layout": layout}]}
    return {"stepIndex": index, "kind": "gapLoad", "status": "passed", "maxDeviation": 0, "sampleCount": len(samples),
            "coveredFrames": len(samples), "expectedFrames": len(samples), "travel": 0, "failures": [],
            "inconclusive": [], "delivered": False, "attempts": [], "samples": samples, "loadTaps": [tap],
            "scanLoad": {"filled": list(filled)}, "tapTokens": record,
            "requirements": [{"name": name, "met": True} for name in report_module.HOME_STEP_REQUIREMENTS[index]]}


def home_seed(seed):
    requested, applied = [], []
    phases = []
    for index, kind in enumerate(report_module.HOME_PHASES):
        if index in report_module.HOME_SCAN_STEPS:
            phases.append(home_scan_phase(index, applied))
        elif kind == "gapLoad":
            phases.append(home_gap_phase(index, applied))
        elif kind == "relaunchRestore":
            phases.append(home_restore_phase(index, applied))
        else:
            phases.append(home_phase(index, kind, requested, applied))
    # The first page, shown before the trace replays (no step, no sample; numbered apart from the fixture's batches).
    applied.insert(0, {"batch": 90, "frame": 1, "step": None, "sample": None, "inserted": ["p0001", "p0002"],
                       "removed": [], "heightChanges": {}, "scroll": 0, "requests": []})
    # A batch of the first phase: a top insert and a late insert, a removal, a repost whose target arrived, a quote
    # whose note arrived, and a quote card a tap revealed.
    applied.append({"batch": 2, "frame": 3, "step": 0, "sample": 3, "inserted": ["t0001", "l0001"],
                    "removed": ["e00009"], "heightChanges": {"r0003": 30, "q0005": 40, "q0006": 24}, "scroll": 0,
                    "requests": [], "repostGrown": ["r0003"], "quoteGrown": ["q0005"], "quoteRevealed": ["q0006"]})
    # A batch applied while the drag was sampled: a link card that grows its row.
    applied.append({"batch": 3, "frame": 40, "step": DRAG, "sample": 10, "inserted": [], "removed": [],
                    "heightChanges": {"e00003": 20}, "scroll": 0, "requests": [], "linkGrown": ["e00003"]})
    home = {"traceBatches": 27, "replayedBatches": 27, "duration": 63000, "virtualMilliseconds": 63000,
            "firstPage": 2, "topInserted": 3, "lateInserted": 1, "appended": 0, "removed": 1, "resolved": 5,
            "gapLoads": 3, "filled": 2, "restoredPage": 2, "waitedOnScreen": 1, "heldReleased": 1, "growths": 5,
            "growthsHeld": 1, "mediaGrowths": 1, "mediaGrowthsHeld": 1, "repostGrowths": 1, "repostGrowthsHeld": 0,
            "linkGrowths": 1, "linkGrowthsHeld": 0, "quoteGrowths": 1, "quoteGrowthsHeld": 0, "quoteReveals": 1,
            "scanned": 6, "problems": [],
            "requirements": [{"name": name, "met": True} for name in report_module.HOME_REQUIREMENTS]}
    if seed == REPOST_HELD:
        hold_repost_growth(applied, home)
    return {"seed": seed, "passed": True, "plannedPhases": list(report_module.HOME_PHASES), "phases": phases,
            "restorePending": False, "coldLaunch": False, "seconds": 20, "requestedMutations": requested,
            "appliedMutations": applied, "home": home, "checkpoint": dict(base.CHECKPOINT)}


def hold_repost_growth(applied, home):
    """The fling's held growth is a repost's whose target arrived (the release batch names it in `repostGrown`), the
    drag's link card growth is a media box's instead, and a later batch of the drag grows a link card."""
    fling = next(entry for entry in applied if entry["step"] == FLING and "mediaGrown" in entry)
    del fling["mediaGrown"], fling["mediaFrames"]
    fling["repostGrown"] = ["e00004"]
    drag = next(entry for entry in applied if entry["step"] == DRAG and "e00003" in entry["heightChanges"])
    drag.update(mediaFrames={"e00003": list(CAP_TO_WIDE)}, mediaGrown=["e00003"])
    del drag["linkGrown"]
    applied.append({"batch": 4, "frame": 41, "step": DRAG, "sample": 11, "inserted": [], "removed": [],
                    "heightChanges": {"e00005": 24}, "scroll": 0, "requests": [], "linkGrown": ["e00005"]})
    home.update(growths=home["growths"] + 1, mediaGrowthsHeld=0, repostGrowths=2, repostGrowthsHeld=1)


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

    def scan(self, reports, index):
        return next(phase for phase in self.seed(reports)["phases"] if phase["stepIndex"] == index)

    def test_relaunch_without_the_scan_row_fails(self):
        def drop(reports):
            entry = next(item for item in self.seed(reports)["appliedMutations"] if item["step"] == RESTORE)
            entry["inserted"].remove("scan")
        self.fails_with(drop, "do not insert the scan row")

    def test_scan_tap_whose_end_disagrees_with_its_frames_fails(self):
        # The row's top is in the upper half, its midpoint is not: the frames give the newer end.
        def entry_edge(reports):
            tap = self.scan(reports, OLDER_SCAN)["loadTaps"][0]
            tap.update(rowMinY=430)
        self.fails_with(entry_edge, f"step {OLDER_SCAN} tap 0 on scan names the 'older' end, its frames give the "
                                    f"'newer' end")

    def test_scan_tap_at_the_middle_loads_the_newer_end(self):
        def middle(reports):
            tap = self.scan(reports, NEWER_SCAN)["loadTaps"][0]
            tap.update(rowMinY=450 - SCAN_ROW_HEIGHT / 2)
        reports = copy.deepcopy(green())
        middle(reports)
        self.assertEqual(problems(reports), [])

    def test_scan_tap_of_the_wrong_end_fails(self):
        def wrong(reports):
            self.scan(reports, NEWER_SCAN)["loadTaps"][0]["end"] = "older"
        self.fails_with(wrong, "the step taps it where it loads the newer end")

    def test_scan_step_without_its_tap_fails(self):
        self.fails_with(lambda r: self.scan(r, NEWER_SCAN).pop("loadTaps"), "has no single tap on the scan row")

    def test_older_scan_posts_above_the_row_fail(self):
        def above(reports):
            for entry in self.scan(reports, OLDER_SCAN)["samples"][2:]:
                for item in entry["rows"]:
                    if item["rowID"]["rawValue"] == f"s{OLDER_SCAN}01":
                        item["minY"] = 150
        self.fails_with(above, "posts of the older end not below the scan row")

    def test_newer_scan_posts_below_the_row_fail(self):
        def below(reports):
            for entry in self.scan(reports, NEWER_SCAN)["samples"][2:]:
                for item in entry["rows"]:
                    if item["rowID"]["rawValue"] == f"s{NEWER_SCAN}02":
                        item["minY"] = 600
        self.fails_with(below, "posts of the newer end not above the scan row")

    def test_scan_row_as_the_top_anchor_fails(self):
        def anchored(reports):
            self.scan(reports, OLDER_SCAN)["samples"][1]["topAnchor"] = {
                "rowID": {"rawValue": "scan"}, "minY": 230, "height": SCAN_ROW_HEIGHT}
        self.fails_with(anchored, "the scan row is the top anchor")

    def test_scan_batch_without_its_end_fails(self):
        def unnamed(reports):
            entry = next(item for item in self.seed(reports)["appliedMutations"] if item["step"] == OLDER_SCAN)
            entry["filledEnd"] = "newer"
        self.fails_with(unnamed, "not the 2 of the scan row's older end")

    def test_scan_count_differing_from_its_evidence_fails(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(scanned=3), "counts 3 posts of scan loads")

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
            "inserted": [], "removed": ["e00010"], "heightChanges": {}, "scroll": 0, "requests": [],
            "decelerating": False})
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

    def test_no_growth_fails(self):
        def none(reports):
            self.seed(reports)["home"]["growths"] = 0
        self.fails_with(none, "seed 1 applied no growths")

    def test_growths_the_log_does_not_declare_fail(self):
        def more(reports):
            self.seed(reports)["home"]["growths"] = 6
        self.fails_with(more, "counts 6 growths, its workload log declares 5")

    def test_no_held_growth_fails(self):
        def none(reports):
            seed = self.seed(reports)
            seed["home"]["growthsHeld"] = 0
            seed["phases"][FLING]["hold"]["items"][0]["kind"] = "growth"
        self.fails_with(none, "seed 1 applied no growthsHeld")

    def test_held_growths_the_hold_evidence_does_not_show_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(growthsHeld=2),
                        "counts 2 held growths, its hold evidence shows 1")

    def fling_batch(self, reports, index=0):
        """The logged batch that applied the fling's held growth (the release's batch)."""
        seed = self.seed(reports, index)
        sequence = seed["phases"][FLING]["hold"]["releases"][0]["batch"]["sequence"]
        return next(entry for entry in seed["appliedMutations"]
                    if entry.get("step") == FLING and entry["batch"] == sequence)

    def repost_batch(self, reports):
        """The logged batch whose repost's target arrived."""
        return next(entry for entry in self.seed(reports)["appliedMutations"] if "repostGrown" in entry)

    def test_no_repost_growth_fails(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(repostGrowths=0), "seed 1 applied no repostGrowths")

    def test_repost_growths_the_log_does_not_name_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(repostGrowths=2),
                        "counts 2 repost growths, its workload log names 1, with 1 media growths of 5 growths")

    def test_more_media_and_repost_growths_than_growths_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(growths=1),
                        "counts 1 repost growths, its workload log names 1, with 1 media growths of 1 growths")

    def test_a_repost_growth_its_batch_does_not_declare_fails(self):
        for value in (["r0099"], [], "r0003", ["r0003", "r0003"], ["gap-100"], [3]):
            with self.subTest(value=value):
                def broken(reports, value=value):
                    batch = self.repost_batch(reports)
                    batch["repostGrown"] = value
                    batch["heightChanges"]["gap-100"] = 20
                self.fails_with(broken, "names repost growths")

    def test_no_media_growth_fails(self):
        def none(reports):
            self.seed(reports)["home"].update(mediaGrowths=0)
        self.fails_with(none, "seed 1 applied no mediaGrowths")

    def test_media_growths_the_log_does_not_name_fail(self):
        def more(reports):
            self.seed(reports)["home"].update(mediaGrowths=2)
        self.fails_with(more, "counts 2 media growths, its workload log names 1 of 5 growths")

    def test_more_media_growths_than_growths_fail(self):
        def more(reports):
            seed = self.seed(reports)
            seed["appliedMutations"][-1]["mediaFrames"] = {"e00003": list(CAP_TO_WIDE)}
            seed["appliedMutations"][-1]["mediaGrown"] = ["e00003"]
            seed["home"].update(mediaGrowths=2, growths=1)
        self.fails_with(more, "counts 2 media growths, its workload log names 2 of 1 growths")

    def test_a_media_growth_its_batch_does_not_declare_fails(self):
        def undeclared(reports):
            batch = self.fling_batch(reports)
            batch["mediaFrames"] = {"e00099": list(CAP_TO_WIDE)}
            batch["mediaGrown"] = ["e00099"]
        self.fails_with(undeclared, "logs media frames {'e00099': [87.719, 56.18]} that are not its declared rows'")

    def test_an_empty_or_malformed_media_list_fails(self):
        for value in ([], "e00004", [4], ["e00004", "e00004"]):
            with self.subTest(value=value):
                def broken(reports, value=value):
                    self.fling_batch(reports)["mediaGrown"] = value
                self.fails_with(broken, "names media growths")

    def test_malformed_media_frames_fail(self):
        for value in ({}, [], {"e00004": [87.7]}, {"e00004": [0, 56.18]}, {"e00004": ["a", 56.18]},
                      {"e00004": [True, 56.18]}, {"e00004": [float("inf"), 56.18]}, {"gap-100": list(CAP_TO_WIDE)}):
            with self.subTest(value=value):
                def broken(reports, value=value):
                    self.fling_batch(reports)["mediaFrames"] = value
                self.fails_with(broken, "logs media frames")

    def test_a_media_growth_without_its_frames_fails(self):
        self.fails_with(lambda r: self.fling_batch(r).pop("mediaFrames"),
                        "names media growths ['e00004'], its media frames changed the height of []")

    def test_a_frame_that_changed_its_height_unnamed_fails(self):
        self.fails_with(lambda r: self.fling_batch(r).pop("mediaGrown"),
                        "names media growths None, its media frames changed the height of ['e00004']")

    def width_only(self, reports):
        """The drag's batch that declares e00003 changes only its media box's width, in place of its link card's growth:
        logged, not named a growth of any kind. A later batch of the drag grows e00006's link card, the seed's link
        evidence."""
        seed = self.seed(reports)
        drag = next(entry for entry in seed["appliedMutations"]
                    if entry.get("step") == DRAG and "e00003" in entry["heightChanges"])
        drag["mediaFrames"] = {"e00003": list(CAP_TO_NARROW)}
        del drag["linkGrown"]
        seed["appliedMutations"].append({"batch": 5, "frame": 42, "step": DRAG, "sample": 12, "inserted": [],
                                         "removed": [], "heightChanges": {"e00006": 24}, "scroll": 0, "requests": [],
                                         "linkGrown": ["e00006"]})
        seed["home"].update(growths=seed["home"]["growths"] + 1)
        return drag

    def test_a_width_only_change_logged_and_not_named_passes(self):
        reports = copy.deepcopy(green())
        self.width_only(reports)
        self.assertEqual(problems(reports), [])

    def test_a_width_only_change_as_the_only_link_candidate_fails(self):
        # The width-only change without the later link card growth: five declared changes, a media, a repost and a
        # quote growth, a reveal, and a fifth declared change that is no link card's. The seed has no link growth.
        reports = copy.deepcopy(green())
        self.width_only(reports)
        seed = self.seed(reports)
        seed["appliedMutations"] = [entry for entry in seed["appliedMutations"] if entry.get("batch") != 5]
        seed["home"].update(growths=5, linkGrowths=0)
        self.assertEqual(problems(reports), ["seed 1 applied no linkGrowths"])

    def test_a_width_only_change_named_a_growth_fails(self):
        def named(reports):
            self.width_only(reports)["mediaGrown"] = ["e00003"]
        self.fails_with(named, "names media growths ['e00003'], its media frames changed the height of []")

    def test_a_width_only_change_counted_a_growth_fails(self):
        def counted(reports):
            self.width_only(reports)
            self.seed(reports)["home"].update(mediaGrowths=2)
        self.fails_with(counted, "counts 2 media growths, its workload log names 1 of 6 growths")

    def test_a_held_width_only_change_is_no_held_media_growth(self):
        def narrow(reports):
            batch = self.fling_batch(reports)
            batch["mediaFrames"] = {"e00004": list(CAP_TO_NARROW)}
            del batch["mediaGrown"]
            self.seed(reports)["home"].update(mediaGrowths=0)
        self.fails_with(narrow, "counts 1 held media growths, its hold evidence and workload log show 0")

    def test_held_media_growths_the_evidence_does_not_show_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(mediaGrowthsHeld=2),
                        "counts 2 held media growths, its hold evidence and workload log show 1")

    def test_a_held_link_growth_counted_as_media_fails(self):
        def link(reports):
            batch = self.fling_batch(reports)
            del batch["mediaGrown"], batch["mediaFrames"]
            self.seed(reports)["home"].update(mediaGrowths=0)
        self.fails_with(link, "counts 1 held media growths, its hold evidence and workload log show 0")

    def link_held(self, reports, index):
        """Seed `index` holds a link card's growth in its fling, and a media box grows in its drag instead."""
        batch = self.fling_batch(reports, index)
        del batch["mediaGrown"], batch["mediaFrames"]
        seed = self.seed(reports, index)
        drag = next(entry for entry in seed["appliedMutations"]
                    if entry.get("step") == DRAG and "e00003" in entry["heightChanges"])
        drag["mediaFrames"] = {"e00003": list(CAP_TO_WIDE)}
        drag["mediaGrown"] = ["e00003"]
        seed["home"].update(mediaGrowthsHeld=0)

    def test_a_run_without_a_held_media_growth_fails(self):
        def links(reports):
            for index in range(len(SEEDS)):
                if SEEDS[index] != REPOST_HELD:
                    self.link_held(reports, index)
        self.fails_with(links, "no media box's growth was held during a fling in the run")

    def test_a_run_without_a_held_repost_growth_fails(self):
        # The seed's fling holds a link card's growth instead: the run fails, and only for that (no seed needs a held
        # media or repost growth of its own, and the green run's repost seed holds no media growth).
        reports = copy.deepcopy(green())
        index = SEEDS.index(REPOST_HELD)
        del self.fling_batch(reports, index)["repostGrown"]
        self.seed(reports, index)["home"].update(repostGrowths=1, repostGrowthsHeld=0)
        self.assertEqual(problems(reports), ["no repost's growth was held during a fling in the run"])

    def test_held_repost_growths_the_evidence_does_not_show_fail(self):
        for index, held in ((0, 1), (SEEDS.index(REPOST_HELD), 0), (SEEDS.index(REPOST_HELD), 2)):
            with self.subTest(seed=SEEDS[index], held=held):
                self.fails_with(lambda r: self.seed(r, index)["home"].update(repostGrowthsHeld=held),
                                f"counts {held} held repost growths, its hold evidence and workload log show "
                                f"{1 if index else 0}")

    def test_a_held_growth_named_both_media_and_repost_fails(self):
        def both(reports):
            index = SEEDS.index(REPOST_HELD)
            batch = self.fling_batch(reports, index)
            batch.update(mediaFrames={"e00004": list(CAP_TO_WIDE)}, mediaGrown=["e00004"])
            self.seed(reports, index)["home"].update(mediaGrowths=2, mediaGrowthsHeld=1, growths=4)
        self.fails_with(both, "counts 1 held repost growths, its hold evidence and workload log show 1")

    def without_link(self, reports, index):
        """Seed `index` without its only link card growth (its batch stays, logged in its step, declaring nothing), every
        count still its log's."""
        seed = self.seed(reports, index)
        link = next(entry for entry in seed["appliedMutations"] if "linkGrown" in entry)
        seed["home"].update(growths=seed["home"]["growths"] - len(link["heightChanges"]), linkGrowths=0)
        del link["linkGrown"]
        link["heightChanges"] = {}
        return seed

    def test_no_link_growth_left_fails(self):
        # Each seed without its link card growth, everything else in agreement: the seed has no link growth.
        for index in range(len(SEEDS)):
            with self.subTest(seed=SEEDS[index]):
                reports = copy.deepcopy(green())
                self.without_link(reports, index)
                self.assertEqual(problems(reports), [f"seed {SEEDS[index]} applied no linkGrowths"])

    def test_a_net_zero_release_as_the_only_other_declaration_fails(self):
        # The repost seed without its link card growth, its fling holding a second layout item, e00005, that the release
        # measures with its layout unchanged (a held change undone before the release): four declared changes, three
        # of them growths, and the fourth no link card's.
        reports = copy.deepcopy(green())
        index = SEEDS.index(REPOST_HELD)
        self.without_link(reports, index)
        self.spare_held_growth(reports, index)
        self.assertEqual(problems(reports), ["seed 2 applied no linkGrowths"])

    def test_an_understated_class_count_fails(self):
        # The repost seed without its link card's batch but still counting its link growth, and counting one repost
        # growth of the two its log names: every declared change is named, and the counts leave one over for a link.
        reports = copy.deepcopy(green())
        seed = self.seed(reports, SEEDS.index(REPOST_HELD))
        seed["appliedMutations"] = [entry for entry in seed["appliedMutations"] if entry.get("batch") != 4]
        seed["home"].update(growths=5, repostGrowths=1)
        found = problems(reports)
        self.assertIn("seed 2 counts 1 link growths, its workload log names 0 of 5 growths", found)
        self.assertIn("seed 2 counts 1 repost growths, its workload log names 2, with 1 media growths of 5 growths",
                      found)
        self.assertEqual(len(found), 2, found)

    def test_every_declared_change_reclassified_as_a_repost_fails(self):
        # Seed 1's every declared row outside mediaGrown, quoteGrown and quoteRevealed named a repost growth in its own
        # batch (its link card's growth too): with the counts as reported, they disagree with the log; with the counts
        # the log gives, the seed has no link growth.
        for counts in ("reported", "logged"):
            with self.subTest(counts=counts):
                reports = copy.deepcopy(green())
                seed = self.seed(reports)
                for entry in seed["appliedMutations"]:
                    named = {row for key in ("mediaGrown", "quoteGrown", "quoteRevealed")
                             for row in entry.get(key) or []}
                    rows = sorted(row for row in entry.get("heightChanges") or {} if row not in named)
                    entry.pop("linkGrown", None)
                    entry.pop("repostGrown", None)
                    if rows:
                        entry["repostGrown"] = rows
                if counts == "logged":
                    seed["home"].update(repostGrowths=2, linkGrowths=0)
                    self.assertEqual(problems(reports), ["seed 1 applied no linkGrowths"])
                else:
                    found = problems(reports)
                    self.assertIn("seed 1 counts 1 link growths, its workload log names 0 of 5 growths", found)
                    self.assertIn("seed 1 counts 1 repost growths, its workload log names 2, with 1 media growths of "
                                  "5 growths", found)

    def test_a_link_growth_its_batch_does_not_declare_fails(self):
        for value in (["e00099"], [], "e00003", ["e00003", "e00003"], ["gap-100"], [3]):
            with self.subTest(value=value):
                def broken(reports, value=value):
                    batch = next(entry for entry in self.seed(reports)["appliedMutations"] if "linkGrown" in entry)
                    batch["linkGrown"] = value
                    batch["heightChanges"]["gap-100"] = 20
                self.fails_with(broken, "names link growths")

    def test_link_growths_the_log_does_not_name_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(linkGrowths=2),
                        "seed 1 counts 2 link growths, its workload log names 1 of 5 growths")

    def test_held_link_growths_the_evidence_does_not_show_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(linkGrowthsHeld=1),
                        "seed 1 counts 1 held link growths, its hold evidence and workload log show 0")

    def test_a_held_link_growth_counts_as_held(self):
        # Seed 1's fling holds a link card's growth (its release names it in `linkGrown`), and a media box grows in its
        # drag instead.
        reports = copy.deepcopy(green())
        self.link_held(reports, 0)
        seed = self.seed(reports)
        drag = next(entry for entry in seed["appliedMutations"] if entry.get("step") == DRAG and "mediaGrown" in entry)
        del drag["linkGrown"]
        self.fling_batch(reports)["linkGrown"] = ["e00004"]
        seed["home"].update(linkGrowthsHeld=1)
        self.assertNotIn("counts", " ".join(problems(reports)))

    def test_growths_named_before_the_trace_replays_fail(self):
        def first_page(reports):
            entry = next(entry for entry in self.seed(reports)["appliedMutations"] if entry.get("step") is None)
            entry["heightChanges"] = {"p0001": None}
            entry["linkGrown"] = ["p0001"]
        self.fails_with(first_page, "seed 1 batch 90 logged before the trace replays names growths")

    def test_a_link_and_a_media_growth_of_one_row_pass(self):
        # A post's link card and its media box changed in one batch: a growth of each kind, allowed.
        reports = copy.deepcopy(green())
        seed = self.seed(reports)
        drag = next(entry for entry in seed["appliedMutations"] if "linkGrown" in entry)
        drag.update(mediaFrames={"e00003": list(CAP_TO_WIDE)}, mediaGrown=["e00003"])
        seed["home"].update(mediaGrowths=2)
        self.assertEqual(problems(reports), [])

    def test_a_row_both_link_and_repost_growth_fails(self):
        def both(reports):
            batch = self.repost_batch(reports)
            batch["linkGrown"] = list(batch["repostGrown"])
            self.seed(reports)["home"].update(linkGrowths=2)
        self.fails_with(both, "seed 1 batch 2 names ['r0003'] both a link and a repost growth")

    def spare_held_growth(self, reports, index=0):
        """Seed `index`'s fling holds a second layout item, e00005, released and declared in the same batch as e00004:
        measured, its layout unchanged, so no growth of any kind."""
        seed = self.seed(reports, index)
        hold = seed["phases"][FLING]["hold"]
        hold["items"].append({"item": 3, "row": "e00005", "kind": "layout", "points": None, "request": 402})
        hold.update(held=hold["held"] + 1, released=hold["released"] + 1)
        release = hold["releases"][0]
        release["items"].append(3)
        release["rows"].append("e00005")
        release["requests"].append(402)
        release["batch"]["rows"] = sorted(release["batch"]["rows"] + ["e00005"])
        release["batch"]["requests"].append(402)
        sample = next(entry for entry in seed["phases"][FLING]["samples"] if entry["frame"] == release["sample"])
        sample["changedRows"].append({"rawValue": "e00005"})
        sample["appliedRequests"].append(402)
        seed["requestedMutations"].append({"step": FLING, "offset": 0.4, "kind": "holdExercise", "rowID": "e00005",
                                           "points": 40, "request": 402})
        batch = self.fling_batch(reports, index)
        batch["heightChanges"]["e00005"] = None
        batch["requests"].append(402)
        seed["home"].update(growths=seed["home"]["growths"] + 1, growthsHeld=seed["home"]["growthsHeld"] + 1)

    def test_a_spare_held_growth_passes(self):
        reports = copy.deepcopy(green())
        self.spare_held_growth(reports)
        self.assertEqual(problems(reports), [])

    def test_one_held_growth_counted_as_media_and_repost_fails(self):
        # Seed 1's first repost marker moved onto its held media growth's row, in the same release batch: one held
        # growth counted twice. Rejected for the overlap, with one held item and with a spare one that makes the held
        # totals fit.
        for spare in (False, True):
            with self.subTest(spare=spare):
                reports = copy.deepcopy(green())
                if spare:
                    self.spare_held_growth(reports)
                seed = self.seed(reports)
                del self.repost_batch(reports)["repostGrown"]
                batch = self.fling_batch(reports)
                batch["repostGrown"] = list(batch["mediaGrown"])
                seed["home"].update(repostGrowthsHeld=1)
                found = problems(reports)
                self.assertIn("seed 1 batch 1 names ['e00004'] both a media and a repost growth", found)
                if spare:
                    self.assertEqual(len(found), 1, found)

    def test_one_unheld_growth_counted_as_media_and_repost_fails(self):
        # The repost seed's first repost marker moved onto its drag's media growth, the held repost and its release
        # kept, its link card growth kept: every count and list fits, the overlap alone is wrong.
        reports = copy.deepcopy(green())
        index = SEEDS.index(REPOST_HELD)
        seed = self.seed(reports, index)
        del next(entry for entry in seed["appliedMutations"] if entry.get("batch") == 2)["repostGrown"]
        drag = next(entry for entry in seed["appliedMutations"] if entry.get("step") == DRAG and "mediaGrown" in entry)
        drag["repostGrown"] = list(drag["mediaGrown"])
        self.assertEqual(problems(reports), ["seed 2 batch 3 names ['e00003'] both a media and a repost growth"])

    def quote_batch(self, reports):
        """The logged batch whose quote's note arrived and whose quote card a tap revealed."""
        return next(entry for entry in self.seed(reports)["appliedMutations"] if "quoteGrown" in entry)

    def test_a_seed_without_a_quote_growth_passes(self):
        # Whether a quote card shown at rest waits for its note is up to the trace and the text layout, so no seed is
        # required to grow one (the home workload requires it); the row's change stays declared, a growth of no kind.
        reports = copy.deepcopy(green())
        del self.quote_batch(reports)["quoteGrown"]
        self.seed(reports)["home"].update(quoteGrowths=0)
        self.assertEqual(problems(reports), [])

    def test_quote_growths_the_log_does_not_name_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(quoteGrowths=2),
                        "counts 2 quote growths, its workload log names 1, with 1 media growths, 1 repost growths, "
                        "1 reveals of 5 growths")

    def test_more_card_growths_and_reveals_than_growths_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(growths=3),
                        "counts 1 quote growths, its workload log names 1, with 1 media growths, 1 repost growths, "
                        "1 reveals of 3 growths")

    def test_a_quote_growth_its_batch_does_not_declare_fails(self):
        for value in (["q0099"], [], "q0005", ["q0005", "q0005"], ["gap-100"], [3]):
            with self.subTest(value=value):
                def broken(reports, value=value):
                    batch = self.quote_batch(reports)
                    batch["quoteGrown"] = value
                    batch["heightChanges"]["gap-100"] = 20
                self.fails_with(broken, "names quote growths")

    def test_held_quote_growths_the_evidence_does_not_show_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(quoteGrowthsHeld=1),
                        "counts 1 held quote growths, its hold evidence and workload log show 0")

    def test_a_fling_holding_a_quote_growth_counts_it(self):
        # The first seed's fling holds a quote card's growth in place of the media box's (its media box grows in the
        # drag): the held quote growth agrees with the evidence, and the run fails only for the media box's.
        reports = copy.deepcopy(green())
        self.link_held(reports, 0)
        self.fling_batch(reports, 0)["quoteGrown"] = ["e00004"]
        self.seed(reports)["home"].update(quoteGrowths=2, quoteGrowthsHeld=1)
        self.assertEqual(problems(reports), ["no media box's growth was held during a fling in the run"])

    def test_a_held_growth_named_both_repost_and_quote_fails(self):
        def both(reports):
            index = SEEDS.index(REPOST_HELD)
            self.fling_batch(reports, index)["quoteGrown"] = ["e00004"]
            self.seed(reports, index)["home"].update(quoteGrowths=2, quoteGrowthsHeld=1, growths=6)
        self.fails_with(both, "counts 1 held quote growths, its hold evidence and workload log show 1")

    def test_a_run_without_a_reveal_passes(self):
        # Whether a covered quote card is on screen at rest is up to the trace and the text layout, so no run is
        # required to reveal one (the home workload requires it); the revealed row stays a declared growth.
        reports = copy.deepcopy(green())
        for index in range(len(SEEDS)):
            del self.quote_batch_of(reports, index)["quoteRevealed"]
            self.seed(reports, index)["home"].update(quoteReveals=0)
        self.assertEqual(problems(reports), [])

    def quote_batch_of(self, reports, index):
        return next(entry for entry in self.seed(reports, index)["appliedMutations"] if "quoteGrown" in entry)

    def test_a_row_both_quote_and_repost_growth_fails(self):
        # Seed 1's repost r0003 named a quote growth too, in the batch that drew its target, the counts fitting: a
        # repost row has no quote card of its own (its target's is in its repost layout), so one growth counted twice.
        reports = copy.deepcopy(green())
        self.quote_batch(reports)["quoteGrown"].append("r0003")
        self.seed(reports)["home"].update(quoteGrowths=2)
        self.assertEqual(problems(reports), ["seed 1 batch 2 names ['r0003'] both a quote and a repost growth"])

    def test_a_held_growth_named_quote_and_repost_fails_for_the_overlap(self):
        # The repost seed's held repost growth e00004 also named a quote growth in its release batch, with a spare held
        # item that makes the held totals fit: only the overlap is wrong.
        reports = copy.deepcopy(green())
        index = SEEDS.index(REPOST_HELD)
        self.spare_held_growth(reports, index)
        self.fling_batch(reports, index)["quoteGrown"] = ["e00004"]
        self.seed(reports, index)["home"].update(quoteGrowths=2, quoteGrowthsHeld=1)
        self.assertEqual(problems(reports), ["seed 2 batch 1 names ['e00004'] both a quote and a repost growth"])

    def test_a_quote_growth_left_unnamed_is_no_link_growth(self):
        # Each seed without its link card's evidence and its quote's quoteGrown, the quote's row still declared: the
        # leftover declared change is no link card's, so each seed has no link growth.
        for index in range(len(SEEDS)):
            with self.subTest(seed=SEEDS[index]):
                reports = copy.deepcopy(green())
                seed = self.without_link(reports, index)
                del self.quote_batch_of(reports, index)["quoteGrown"]
                seed["home"].update(quoteGrowths=0)
                self.assertEqual(problems(reports), [f"seed {SEEDS[index]} applied no linkGrowths"])

    def test_a_quote_growth_named_a_link_growth_too_passes_only_with_its_counts(self):
        # A post's link card and its quote card changed in one batch: a growth of each kind, allowed when both counts
        # name it; counting it only once leaves the other count short of its log.
        reports = copy.deepcopy(green())
        self.quote_batch(reports)["linkGrown"] = ["q0005"]
        self.seed(reports)["home"].update(linkGrowths=2)
        self.assertEqual(problems(reports), [])
        self.seed(reports)["home"].update(linkGrowths=1)
        self.assertEqual(problems(reports), ["seed 1 counts 1 link growths, its workload log names 2 of 5 growths"])

    def test_quote_growths_and_reveals_named_before_the_trace_replays_fail(self):
        for key, count in (("quoteGrown", "quoteGrowths"), ("quoteRevealed", "quoteReveals")):
            with self.subTest(key=key):
                reports = copy.deepcopy(green())
                seed = self.seed(reports)
                entry = next(entry for entry in seed["appliedMutations"] if entry.get("step") is None)
                entry["heightChanges"] = {"p0001": None}
                entry[key] = ["p0001"]
                seed["home"].update({count: seed["home"][count] + 1, "growths": seed["home"]["growths"] + 1})
                self.assertEqual(problems(reports), ["seed 1 batch 90 logged before the trace replays names growths"])

    def test_reveals_the_log_does_not_name_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(quoteReveals=2),
                        "counts 2 reveals, its workload log names 1")

    def test_fewer_reveals_than_the_log_names_fail(self):
        # The replay counts exactly the reveals it logs: a count short of the log is a disagreement too.
        reports = copy.deepcopy(green())
        self.seed(reports)["home"].update(quoteReveals=0)
        self.assertEqual(problems(reports), ["seed 1 counts 0 reveals, its workload log names 1"])

    def test_a_reveal_named_as_the_seeds_only_link_growth_fails(self):
        # Seed 1's drag batch no longer names its link card growth (its row's change stays declared), and the batch
        # that revealed q0006 names that row a link growth instead: every count fits, but a reveal is a declared
        # change named as no other growth, so it cannot stand in for the seed's link evidence.
        reports = copy.deepcopy(green())
        seed = self.seed(reports)
        del next(entry for entry in seed["appliedMutations"] if entry.get("step") == DRAG and "linkGrown" in entry)[
            "linkGrown"]
        self.quote_batch(reports)["linkGrown"] = ["q0006"]
        self.assertEqual(problems(reports), ["seed 1 batch 2 names reveals ['q0006'] that are not its declared rows, "
                                             "or that it names as growths"])

    def test_a_reveal_named_in_any_growth_list_of_its_batch_fails(self):
        for key in ("mediaGrown", "repostGrown", "linkGrown", "quoteGrown"):
            with self.subTest(key=key):
                def named(reports, key=key):
                    batch = self.quote_batch(reports)
                    batch[key] = sorted(batch.get(key, []) + ["q0006"])
                self.fails_with(named, "names reveals ['q0006']")

    def test_a_reveal_its_batch_does_not_declare_or_names_a_growth_fails(self):
        for value in (["q0099"], [], "q0006", ["q0006", "q0006"], ["gap-100"], [3], ["q0005"]):
            with self.subTest(value=value):
                def broken(reports, value=value):
                    batch = self.quote_batch(reports)
                    batch["quoteRevealed"] = value
                    batch["heightChanges"]["gap-100"] = 20
                self.fails_with(broken, "names reveals")

    def grown_while_coasting(self, reports, decelerating):
        """An extra growth during the fling's coast (lift at sample 23, stopped release at 168): at sample 61 a batch
        measures the last row on screen 20 pt taller, compensated (nothing above it moves), outside the release."""
        seed = self.seed(reports)
        phase = seed["phases"][FLING]
        samples = phase["samples"]
        self.assertEqual((phase["liftIndex"], phase["hold"]["releases"][0]["sample"]), (23, 168))
        grown = max(samples[61]["rows"], key=lambda item: item["minY"])
        for entry in samples[61:]:
            for item in entry["rows"]:
                if item["order"] > grown["order"]:
                    item["minY"] += 20
                elif item["rowID"] == grown["rowID"]:
                    item["height"] += 20
        samples[61].update(heightChangeApplied=True, batchApplied=True, changedRows=[grown["rowID"]],
                           changedOrders=[grown["order"]])
        seed["appliedMutations"].append({"batch": 50, "frame": samples[61]["frame"], "step": FLING, "sample": 61,
                                         "inserted": [], "removed": [],
                                         "heightChanges": {grown["rowID"]["rawValue"]: None}, "scroll": 0,
                                         "requests": [], "decelerating": decelerating})

    def test_a_growth_without_its_update_or_its_height_map_fails(self):
        # The same growth with its update left out or null, or its height changes left out: never skipped.
        for change, text in ((lambda entry: entry.pop("frame"), "has no logged update"),
                             (lambda entry: entry.update(frame=None), "has no logged update"),
                             (lambda entry: entry.pop("heightChanges"), "has no logged height changes")):
            def broken(reports):
                self.grown_while_coasting(reports, True)
                change(self.seed(reports)["appliedMutations"][-1])
            self.fails_with(broken, f"step {FLING} [fling] hold: batch 50 {text}")

    def test_a_growth_applied_while_the_fling_coasted_fails(self):
        # Logged as applied while the list coasted, or only placed between the lift and the release: either fails.
        for decelerating in (True, False):
            self.fails_with(lambda reports: self.grown_while_coasting(reports, decelerating),
                            f"step {FLING} [fling] hold: batch 50 at sample 61 changed the height of")

    def test_counts_disagreeing_with_the_log_fail(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(topInserted=30), "its workload log inserts 16")

    def gap(self, reports, index=MIDDLE):
        return self.seed(reports)["phases"][index]

    def test_gap_step_without_evidence_fails(self):
        self.fails_with(lambda r: self.gap(r).pop("gapLoad"), "step 5 [gapLoad] has no gap load evidence")

    def test_gap_tap_asking_another_range_fails(self):
        self.fails_with(lambda r: self.gap(r)["gapLoad"].update(requested=[100, 150]), "the tap on gap-100 asked")

    def test_gap_load_not_delivered_fails(self):
        self.fails_with(lambda r: self.gap(r)["gapLoad"].update(delivered=False), "delivered False")

    def test_gap_evidence_naming_another_row_fails(self):
        self.fails_with(lambda r: self.gap(r)["gapLoad"].update(rowID="gap-101"), "names no gap row and range")

    def test_middle_load_without_posts_fails(self):
        def none(reports):
            seed = self.seed(reports)
            self.gap(reports)["gapLoad"]["filled"] = []
            seed["appliedMutations"] = [entry for entry in seed["appliedMutations"] if entry["step"] != MIDDLE]
            seed["home"]["filled"] = 0
            seed["home"]["topInserted"] += 2
            for entry in self.gap(reports)["samples"]:
                entry["rows"] = [item for item in entry["rows"] if item["rowID"]["rawValue"][0] != "f"]
        self.fails_with(none, "did not end as loaded")

    def test_stalled_load_without_a_reason_fails(self):
        self.fails_with(lambda r: self.gap(r, STALLED)["gapLoad"].pop("reason"), "did not end as failed")

    def test_stalled_load_with_its_gap_closed_fails(self):
        self.fails_with(lambda r: self.gap(r, STALLED)["gapLoad"].update(gapClosed=True), "did not end as failed")

    def test_closing_load_with_the_gap_still_reported_fails(self):
        self.fails_with(lambda r: self.gap(r, CLOSED)["gapLoad"].update(gapClosed=False), "did not end as closed")

    def test_closing_load_with_a_failure_fails(self):
        self.fails_with(lambda r: self.gap(r, CLOSED)["gapLoad"].update(failure="silent"), "did not end as closed")

    def test_gap_row_off_screen_at_the_start_fails(self):
        def hidden(reports):
            row = next(item for item in self.gap(reports)["samples"][0]["rows"]
                       if item["rowID"]["rawValue"] == "gap-100")
            row["visible"] = False
        self.fails_with(hidden, "is not on screen when the phase starts")

    def test_gap_row_as_the_top_anchor_fails(self):
        def anchored(reports):
            for entry in self.gap(reports, STALLED)["samples"]:
                entry["rows"] = [base.row("gap-50", 76, 120)]
                entry["topAnchor"] = {"rowID": {"rawValue": "gap-50"}, "minY": 120, "height": 76}
        self.fails_with(anchored, "the gap row gap-50 is the top anchor")

    def test_gap_row_changing_height_fails(self):
        def grown(reports):
            row = next(item for item in self.gap(reports, STALLED)["samples"][-1]["rows"]
                       if item["rowID"]["rawValue"] == "gap-50")
            row["height"] = 96
        self.fails_with(grown, "the gap row gap-50 changed its height")

    def test_posts_of_the_load_below_the_gap_row_fail(self):
        def below(reports):
            for entry in self.gap(reports)["samples"][2:]:
                next(item for item in entry["rows"] if item["rowID"]["rawValue"] == "f0002")["minY"] = 600
        self.fails_with(below, "posts of the load below the gap row gap-100")

    def test_posts_of_the_load_in_no_sampled_frame_fail(self):
        def unseen(reports):
            self.gap(reports)["samples"][2]["changedRows"] = []
        self.fails_with(unseen, "posts of the load are in no sampled frame")

    def test_filled_posts_missing_from_the_row_observations_fail(self):
        """The gap's control: the posts of the load removed from every row observation of the gap step, their
        changedRows and logged inserts kept."""
        def unobserved(reports):
            for entry in self.gap(reports)["samples"]:
                entry["rows"] = [item for item in entry["rows"] if item["rowID"]["rawValue"] not in ("f0001", "f0002")]
        self.fails_with(unobserved, "f0001 is laid out on screen at 220.00, the last sample shows it at None")

    def test_gap_load_without_layout_positions_fails(self):
        self.fails_with(lambda r: self.gap(r)["gapLoad"].pop("placements"),
                        "has no layout position for every post of the load of gap-100")
        def partial(reports):
            self.gap(reports)["gapLoad"]["placements"].pop()
        self.fails_with(partial, "has no layout position for every post of the load of gap-100")

    def test_gap_load_without_the_row_to_stay_above_fails(self):
        self.fails_with(lambda r: self.gap(r)["gapLoad"].pop("boundary"),
                        "has no layout position of the row the load of gap-100 must stay above")
        self.fails_with(lambda r: self.gap(r)["gapLoad"]["boundary"].update(rowID="e00009"),
                        "has no layout position of the row the load of gap-100 must stay above")

    def test_post_of_the_load_laid_out_below_the_gap_row_fails(self):
        """Off screen: a post laid out 2000 pt down, below the gap row, which no sample shows."""
        self.fails_with(lambda r: self.gap(r)["gapLoad"]["placements"][1].update(top=2000),
                        "posts of the load laid out below gap-100: ['f0002']")

    def test_layout_position_away_from_the_sample_fails(self):
        self.fails_with(lambda r: self.gap(r)["gapLoad"]["placements"][0].update(top=125),
                        "f0001 is laid out on screen at 225.00, the last sample shows it at 220")

    def test_logged_batch_without_the_gap_row_fails(self):
        def unnamed(reports):
            entry = next(item for item in self.seed(reports)["appliedMutations"] if item["step"] == MIDDLE)
            entry.pop("filledGap")
        self.fails_with(unnamed, "the step's logged batches insert 2 posts, not the 2 of the load of gap-100")

    def test_logged_batch_inserting_other_posts_fails(self):
        def other(reports):
            entry = next(item for item in self.seed(reports)["appliedMutations"] if item["step"] == MIDDLE)
            entry["inserted"].append("t0009")
            self.seed(reports)["home"]["topInserted"] += 1
        self.fails_with(other, "the step's logged batches insert 3 posts")

    def test_filled_count_disagreeing_with_the_gap_steps_fails(self):
        def counted(reports):
            home = self.seed(reports)["home"]
            home["filled"] += 1
            home["topInserted"] -= 1
        self.fails_with(counted, "counts 3 posts of gap loads, its gap steps show 2")

    def test_missing_gap_load_fails(self):
        self.fails_with(lambda r: self.seed(r)["home"].update(gapLoads=2), "delivered 2 gap loads, 3 required")

    def test_removed_row_kept_by_its_evidence_fails(self):
        def removed(reports):
            self.seed(reports)["appliedMutations"].append({
                "batch": 20, "frame": 3, "step": CLOSED, "sample": 3, "inserted": [], "removed": ["gap-50"],
                "heightChanges": {}, "scroll": 0, "requests": []})
        self.fails_with(removed, "the gap row gap-50 was removed, its evidence keeps it")

    def test_row_left_without_a_removal_fails(self):
        self.fails_with(lambda r: self.gap(r, CLOSED)["gapLoad"].update(rowAfter="removed"),
                        "the gap row gap-50 left without a logged removal")

    def test_failed_row_off_screen_at_the_end_fails(self):
        def gone(reports):
            entry = self.gap(reports, STALLED)["samples"][-1]
            entry["rows"] = [item for item in entry["rows"] if item["rowID"]["rawValue"] != "gap-50"]
        self.fails_with(gone, "of the failed load is not on screen at the phase end")

    def test_relaunch_at_another_offset_fails(self):
        def moved(reports):
            for entry in self.seed(reports)["phases"][RESTORE]["samples"][1:]:
                entry["topAnchor"]["minY"] += 1.5
                entry["rows"][0]["minY"] += 1.5
        self.fails_with(moved, "pt from the saved position")

    def test_relaunch_showing_another_post_fails(self):
        def other(reports):
            entry = self.seed(reports)["phases"][RESTORE]["samples"][1]
            entry["topAnchor"]["rowID"] = {"rawValue": "e00009"}
            entry["rows"][0]["rowID"] = {"rawValue": "e00009"}
        self.fails_with(other, "not the saved e00003")

    def test_relaunch_without_a_checkpoint_fails(self):
        self.fails_with(lambda r: self.seed(r).pop("checkpoint"), "has no checkpoint of a post")

    def test_relaunch_checkpoint_on_a_gap_row_fails(self):
        self.fails_with(lambda r: self.seed(r)["checkpoint"].update(rowID={"rawValue": "gap-50"}),
                        "has no checkpoint of a post")

    def test_relaunch_without_its_first_page_fails(self):
        def none(reports):
            seed = self.seed(reports)
            seed["home"]["restoredPage"] = 0
            seed["home"]["topInserted"] += 2
        self.fails_with(none, "seed 1 applied no restoredPage")

    def test_relaunch_first_page_from_an_earlier_phase_fails(self):
        """The gate's control: every insert logged with the relaunch step removed, one row fewer counted for the
        relaunch's first page and one fewer top insert, so the seed's totals still balance."""
        def earlier(reports):
            seed = self.seed(reports)
            seed["appliedMutations"] = [entry for entry in seed["appliedMutations"] if entry["step"] != RESTORE]
            seed["home"]["restoredPage"] = 1
            seed["home"]["topInserted"] = 2
        self.fails_with(earlier,
                        "counts 1 rows of the relaunch's first page, the relaunch step's logged batches insert 0")

    def test_relaunch_first_page_without_the_saved_post_fails(self):
        def other(reports):
            entry = next(item for item in self.seed(reports)["appliedMutations"] if item["step"] == RESTORE)
            entry["inserted"][0] = "r0001"
        self.fails_with(other, "the relaunch's logged batches do not insert the saved post e00003")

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



class CoastInsertTests(unittest.TestCase):
    """A repeated fling's spare top insert (`check_coast_insert`): the fixture's fling releases its held top insert
    (rows i0001 and i0002) at the stop, so a final attempt after an earlier one passes when it stored one of them."""

    def fling(self, spare="i0001", earlier=True):
        seed = copy.deepcopy(green()[0]["seeds"][0])
        phase = seed["phases"][FLING]
        if earlier:
            phase["attempts"] = [{"stepIndex": FLING, "kind": "fling", "status": "inconclusive",
                                  "touchGapInconclusive": True}]
        if spare is not None:
            phase["coastInsert"] = spare
        return phase, seed["appliedMutations"]

    def found(self, phase, applied):
        problems = []
        report_module.check_coast_insert(phase, "fling", applied, problems)
        return problems

    def assert_fails(self, phase, applied, text):
        found = self.found(phase, applied)
        self.assertTrue(any(text in problem for problem in found), f"{text!r} not in {found}")

    def test_a_repeated_attempt_that_held_and_released_its_spare_passes(self):
        self.assertEqual(self.found(*self.fling()), [])

    def test_a_single_attempt_stores_no_spare(self):
        self.assertEqual(self.found(*self.fling(spare=None, earlier=False)), [])
        self.assert_fails(*self.fling(earlier=False), "attempt 1 stored the spare top insert i0001")

    def test_a_counted_repeated_attempt_without_a_spare_fails(self):
        self.assert_fails(*self.fling(spare=None), "attempt 2 of 2 stored no spare top insert to hold")

    def test_a_spare_the_release_did_not_insert_fails(self):
        phase, applied = self.fling(spare="t0009")
        applied.append({"batch": 7, "frame": 1, "step": FLING + 1, "sample": 1, "inserted": ["t0009"],
                        "removed": [], "heightChanges": {}, "scroll": 0, "requests": [], "decelerating": False})
        self.assert_fails(phase, applied, "its spare top insert t0009 was not held during the deceleration")

    def test_a_spare_released_by_a_touch_fails(self):
        phase, applied = self.fling()
        phase["hold"]["releases"][0]["reason"] = "touch"
        self.assert_fails(phase, applied, "was not held during the deceleration and released at the stop")

    def test_a_spare_whose_release_held_no_top_insert_fails(self):
        phase, applied = self.fling()
        for item in phase["hold"]["items"]:
            item["kind"] = "layout"
        self.assert_fails(phase, applied, "was not held during the deceleration and released at the stop")

    def test_a_spare_applied_while_decelerating_fails(self):
        phase, applied = self.fling()
        release = phase["hold"]["releases"][0]
        applied.append({"batch": 8, "frame": release["frame"] - 2, "step": FLING, "sample": release["sample"] - 2,
                        "inserted": ["i0001"], "removed": [], "heightChanges": {}, "scroll": 0, "requests": [],
                        "decelerating": True})
        self.assert_fails(phase, applied, "2 logged batches of the step inserted its spare top insert i0001")

    def test_the_relaunch_showing_the_spare_again_passes(self):
        phase, applied = self.fling()
        applied.append({"batch": 31, "frame": 1, "step": RESTORE, "sample": 0, "inserted": ["i0001", "e00003"],
                        "removed": [], "heightChanges": {}, "scroll": 0, "requests": [], "decelerating": False})
        self.assertEqual(self.found(phase, applied), [])

    def test_a_spare_logged_while_the_list_decelerated_fails(self):
        phase, applied = self.fling()
        for entry in applied:
            if "i0001" in entry["inserted"]:
                entry["decelerating"] = True
        self.assert_fails(phase, applied, "was not held during the deceleration and released at the stop")

    def test_a_spare_two_attempts_stored_fails(self):
        phase, applied = self.fling()
        phase["attempts"].append({"stepIndex": FLING, "kind": "fling", "status": "inconclusive",
                                  "coastInsert": "i0001"})
        self.assert_fails(phase, applied, "attempt 3 stored the spare top insert i0001 an earlier attempt stored")

    def test_a_malformed_spare_fails(self):
        for value in ("", 7, ["i0001"]):
            self.assert_fails(*self.fling(spare=value), "malformed spare top insert")

    def test_an_inconclusive_final_attempt_is_not_judged_for_its_spare(self):
        phase, applied = self.fling(spare=None)
        phase["status"] = "inconclusive"
        self.assertEqual(self.found(phase, applied), [])

    def three_attempts(self):
        """A first attempt that held no top insert, a second inconclusive for a touch gap whose spare c0001 batch 24
        inserted at rest, and the fixture's fling as the third, releasing its spare i0001 at the stop."""
        phase, applied = self.fling()
        hold = {"items": [], "releases": [], "pending": [], "structureWhileDecelerating": []}
        phase["attempts"] = [
            {"stepIndex": FLING, "kind": "fling", "status": "inconclusive", "hold": copy.deepcopy(hold)},
            {"stepIndex": FLING, "kind": "fling", "status": "inconclusive", "touchGapInconclusive": True,
             "coastInsert": "c0001", "hold": copy.deepcopy(hold)}]
        applied.append({"batch": 24, "frame": 844, "step": FLING, "sample": 157, "inserted": ["c0001"], "removed": [],
                        "heightChanges": {}, "scroll": 0, "requests": [], "decelerating": False})
        return phase, applied

    def test_an_earlier_attempt_whose_spare_applied_at_rest_passes(self):
        self.assertEqual(self.found(*self.three_attempts()), [])

    def test_an_earlier_attempt_that_never_coasted_or_still_held_its_spare_passes(self):
        phase, applied = self.three_attempts()
        del phase["attempts"][0]["hold"]
        self.assertEqual(self.found(phase, applied), [])
        applied.pop()
        self.assertEqual(self.found(phase, applied), [])
        del phase["attempts"][1]["coastInsert"]
        self.assertEqual(self.found(phase, applied), [])

    def test_an_earlier_spare_logged_while_the_list_decelerated_fails_the_retry(self):
        phase, applied = self.three_attempts()
        applied[-1]["decelerating"] = True
        self.assert_fails(phase, applied, "attempt 2 (inconclusive): batches [24] inserted its spare top insert c0001 "
                                          "while the list decelerated")

    def test_an_earlier_attempt_recording_rows_inserted_while_decelerating_fails_the_retry(self):
        phase, applied = self.three_attempts()
        phase["attempts"][1]["hold"]["structureWhileDecelerating"] = [24]
        self.assert_fails(phase, applied, "attempt 2 inserted or removed rows while the list decelerated: batches [24]")

    def test_a_release_sample_that_does_not_present_the_spare_fails(self):
        phase, applied = self.fling()
        sample = phase["samples"][phase["hold"]["releases"][0]["sample"]]
        sample["changedRows"] = [row if row != {"rawValue": "i0001"} else {"rawValue": "e00005"}
                                 for row in sample["changedRows"]]
        self.assert_fails(phase, applied, "presents the spare's row as changed")

    def test_a_spare_credited_from_another_batchs_insert_fails(self):
        phase, applied = self.fling(spare="t0009")
        applied.append({"batch": 2, "frame": 180, "step": FLING + 1, "sample": 1, "inserted": ["t0009"],
                        "removed": [], "heightChanges": {}, "scroll": 0, "requests": [], "decelerating": False})
        first = next(entry for entry in applied if entry["batch"] == 1)
        first["inserted"], applied[-1]["inserted"] = applied[-1]["inserted"], first["inserted"]
        phase["hold"]["releases"][0]["batch"]["rows"] = ["e00004", "t0009"]
        self.assert_fails(phase, applied, "presents the spare's row as changed")

    def test_the_strict_home_check_judges_the_spare(self):
        reports = copy.deepcopy(green())
        self.assertEqual(problems(reports), [])
        reports[0]["seeds"][0]["phases"][FLING]["coastInsert"] = "i0001"
        found = problems(reports)
        self.assertTrue(any("seed 1 step 3 [fling] attempt 1 stored the spare top insert i0001" in problem
                            for problem in found), found)

if __name__ == "__main__":
    unittest.main()
