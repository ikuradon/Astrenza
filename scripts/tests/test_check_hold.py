"""Fixtures for check_hold.py: a fling whose hold held growth and a top insert and released them, in one
presented batch, after the momentum passes; missing, inconsistent or violated hold evidence fails, including the
review replays and a top insert applied while the list decelerated (run with `make test-scripts`)."""
import copy
import importlib.util
import os
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), os.pardir, "check_hold.py")
spec = importlib.util.spec_from_file_location("check_hold", SCRIPT)
hold_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hold_module)

RELEASE = 7
# The hold check's problem for a handoff after a stopped release whose step it does not read.
UNRECONCILED = "cannot be reconciled"
EXERCISE_REQUEST = 11
INSERT_REQUEST = 13
# Rows the insert exercise inserts at the top (off screen above the anchor).
INSERTED = ["i0001", "i0002"]


def row(row_id, min_y, height=100):
    return {"rowID": {"rawValue": row_id}, "minY": min_y, "height": height, "visible": True}


def sample(index, min_y, released=False):
    """The top anchor e00003 at `min_y` and the exercise row e00001 below it (40 pt taller once released)."""
    grown = 140 if released else 100
    return {"timestamp": index / 60, "frame": index, "touching": False,
            "topAnchor": {"rowID": {"rawValue": "e00003"}, "minY": min_y, "height": 100},
            "rows": [row("e00003", min_y), row("e00001", min_y + 100, grown)],
            "changedRows": [], "appliedRequests": []}


def present(samples, index):
    samples[index]["changedRows"] = [{"rawValue": row} for row in ["e00001", "e00005"] + INSERTED]
    samples[index]["appliedRequests"] = [EXERCISE_REQUEST, INSERT_REQUEST]


def green_fling():
    """A decelerating fling that comes to rest at sample 6; the hold exercise (+40 pt on e00001), a held
    resolve of the off-screen row e00005 and the insert exercise (two rows at the top) are released in one batch
    presented by sample 7, then six samples at rest."""
    positions = [400, 360, 330, 310, 300, 296, 295, 295, 295, 295, 295, 295, 295, 295]
    samples = [sample(index, y, released=index >= RELEASE) for index, y in enumerate(positions)]
    present(samples, RELEASE)
    hold = {
        "held": 3, "released": 3, "releasedWhileDecelerating": 0, "pendingAtEnd": 0,
        "releaseSamples": [RELEASE], "releaseReasons": ["stopped"],
        "items": [{"item": 1, "row": "e00001", "kind": "growth", "points": 40, "request": EXERCISE_REQUEST},
                  {"item": 2, "row": "e00005", "kind": "resolve", "points": 25},
                  {"item": 3, "row": "", "kind": "insert", "points": None, "count": 2, "request": INSERT_REQUEST}],
        "releases": [{"reason": "stopped", "decelerating": False, "tracking": False, "items": [1, 2, 3],
                      "rows": ["e00001", "e00005", ""], "requests": [EXERCISE_REQUEST, INSERT_REQUEST],
                      "sample": RELEASE, "frame": RELEASE,
                      "batch": {"sequence": 3, "rows": INSERTED + ["e00001", "e00005"],
                                "requests": [EXERCISE_REQUEST, INSERT_REQUEST]}}],
        "pending": [],
        "exercise": {"request": EXERCISE_REQUEST, "row": "e00001", "points": 40, "item": 1, "release": 0},
        "insertExercise": {"request": INSERT_REQUEST, "count": 2, "item": 3, "release": 0},
        "structureWhileDecelerating": [],
        "waits": {"listStopped": True, "drained": True, "releaseSettled": True},
    }
    return {"stepIndex": 7, "kind": "fling", "status": "passed", "sampleCount": len(samples), "samples": samples,
            "hold": hold}


def applied_log(phase=None):
    """The seed's workload log: the release's batch, logged at the release's sample and update."""
    hold = (phase or {}).get("hold")
    releases = hold.get("releases") if isinstance(hold, dict) else None
    release = releases[0] if isinstance(releases, list) and releases and isinstance(releases[0], dict) else {}
    at = release.get("sample", RELEASE)
    return [{"batch": 3, "frame": at, "step": 7, "sample": at, "inserted": list(INSERTED), "removed": [],
             "heightChanges": {"e00001": 40, "e00005": 25}, "scroll": 0,
             "requests": [EXERCISE_REQUEST, INSERT_REQUEST], "decelerating": False}]


def requested_log():
    """The seed's requested mutations: the hold and insert exercises of step 7 and an unrelated growth of step 6."""
    return [{"step": 6, "offset": 0.2, "kind": "growth", "rowID": "e00002", "points": 40, "request": 10},
            {"step": 7, "offset": 0.4, "kind": "holdExercise", "rowID": "e00001", "points": 40,
             "request": EXERCISE_REQUEST},
            {"step": 7, "offset": 0.45, "kind": "insertExercise", "rowID": None, "points": 2,
             "request": INSERT_REQUEST}]


DEFAULT = object()


def verdict(allowed=(), batch=(), illegal=()):
    """The Swift judge's verdict of the phase as far as the hold check reads it: the samples at which it saw the
    anchor handed over, allowed by the rule, at a batch that changed the old anchor's height, or illegal."""
    return {"handoffs": sorted([*allowed, *batch, *illegal]), "batchHandoffs": list(batch),
            "illegalHandoffs": list(illegal)}


def problems(phase, applied=DEFAULT, requested=DEFAULT, handoffs=None):
    """check_hold's problems with the seed's workload log and requested mutations (by default the ones that
    match the phase's release; pass None to leave one out) and the judge's verdict (by default one without
    handoffs)."""
    found = []
    hold_module.check_hold(phase, "seed 1 step 7 [fling]", found,
                           applied_log(phase) if applied is DEFAULT else applied,
                           requested_log() if requested is DEFAULT else requested,
                           handoffs=handoffs if handoffs is not None else verdict())
    return found


def move_release(phase, index, reason):
    """The single release presented at sample `index` with `reason` (and its scroll state)."""
    hold = phase["hold"]
    release = hold["releases"][0]
    for at, entry in enumerate(phase["samples"]):
        entry["changedRows"], entry["appliedRequests"] = [], []
        entry["rows"][1]["height"] = 140 if at >= index else 100
    present(phase["samples"], index)
    release.update(sample=index, frame=index, reason=reason, tracking=reason == "touch",
                   decelerating=reason == "touch")
    hold["releaseSamples"], hold["releaseReasons"] = [index], [reason]


class CheckHoldTests(unittest.TestCase):
    def fails(self, change, label, expect=None, handoffs=None):
        phase = green_fling()
        change(phase)
        found = problems(phase, handoffs=handoffs)
        self.assertTrue(found, f"{label}: accepted")
        if expect:
            self.assertTrue(any(expect in problem for problem in found), f"{label}: {found}")

    def test_green_fling_passes(self):
        self.assertEqual(problems(green_fling()), [])

    def test_touch_release_with_a_touch_passes(self):
        phase = green_fling()
        move_release(phase, RELEASE, "touch")
        phase["samples"][RELEASE]["touching"] = True
        self.assertEqual(problems(phase), [])

    def test_reconciled_handoff_after_a_stopped_release_passes(self):
        # The anchor hands over to e00001 at rest: the previous anchor row is seen in both samples, unmoved.
        phase = green_fling()
        for entry in phase["samples"][10:]:
            entry["topAnchor"] = {"rowID": {"rawValue": "e00001"}, "minY": 395, "height": 140}
        self.assertEqual(problems(phase, handoffs=verdict(allowed=[10])), [])

    def test_a_handoff_the_judge_did_not_allow_cannot_be_reconciled(self):
        # The same handoff, judged illegal or not seen by the Swift judge: its step is never read.
        phase = green_fling()
        for entry in phase["samples"][10:]:
            entry["topAnchor"] = {"rowID": {"rawValue": "e00001"}, "minY": 395, "height": 140}
        for handoffs in (verdict(illegal=[10]), verdict(), verdict(allowed=[11])):
            found = problems(phase, handoffs=handoffs)
            self.assertTrue(any("handoff at sample 10" in problem and "cannot be reconciled" in problem
                                for problem in found), f"{handoffs}: {found}")

    def test_held_layout_change_is_measured_and_announces_no_points(self):
        # A resolve that changes its row's layout: the release's batch measures the row (logged as null).
        phase = green_fling()
        phase["hold"]["items"][1].update(kind="layout", points=None)
        measured = applied_log(phase)
        measured[0]["heightChanges"]["e00005"] = None
        self.assertEqual(problems(phase, applied=measured), [])
        found = problems(phase)
        self.assertTrue(any("e00005 was logged with 25 pt, announced None" in problem for problem in found), found)
        self.fails(lambda phase: phase["hold"]["items"][1].update(kind="layout"), "a layout change with points",
                   "is a measured layout that announces points")

    def test_held_layout_change_whose_row_the_release_removes_passes(self):
        # A deletion removed the post while its growth was held: the release's batch removes the row, nothing to
        # measure. Only a layout change is exempt, and only when the batch removes its row.
        phase = green_fling()
        phase["hold"]["items"][1].update(kind="layout", points=None)
        removed = applied_log(phase)
        del removed[0]["heightChanges"]["e00005"]
        removed[0]["removed"] = ["e00005"]
        self.assertEqual(problems(phase, applied=removed), [])
        neither = applied_log(phase)
        del neither[0]["heightChanges"]["e00005"]
        found = problems(phase, applied=neither)
        self.assertTrue(any("does not apply its items" in problem for problem in found), found)
        found = problems(green_fling(), applied=removed)
        self.assertTrue(any("does not apply its items" in problem for problem in found), found)

    def test_other_phases_are_not_checked(self):
        phase = green_fling()
        phase["kind"] = "drag"
        del phase["hold"]
        self.assertEqual(problems(phase), [])

    # Review replays (finding 2).

    def test_review_counters_without_items_fail(self):
        self.fails(lambda phase: phase["hold"].update(held=999, released=999), "held = released = 999", "999")

    def test_review_touch_release_without_a_touch_fails(self):
        def change(phase):
            move_release(phase, 1, "touch")
            for entry in phase["samples"][2:]:
                entry["topAnchor"]["minY"] -= 20
                for observed in entry["rows"]:
                    observed["minY"] -= 20
        self.fails(change, "touch release at sample 1, 20 pt more motion, no touch", "without a touch")

    def test_review_stopped_release_followed_by_a_handoff_fails(self):
        def change(phase):
            move_release(phase, 1, "stopped")
            moved = phase["samples"][2]
            moved["topAnchor"] = {"rowID": {"rawValue": "e00009"}, "minY": moved["topAnchor"]["minY"] - 30,
                                  "height": 100}
            moved["rows"] = [row("e00009", moved["topAnchor"]["minY"])]
        self.fails(change, "stopped release, then a new anchor row 30 pt away", "cannot be reconciled")

    def test_stopped_release_followed_by_a_moving_handoff_fails(self):
        # The previous anchor row is still seen: the handoff is reconciled and the 30 pt travel counted.
        def change(phase):
            for entry in phase["samples"][9:]:
                entry["topAnchor"]["minY"] -= 30
                for observed in entry["rows"]:
                    observed["minY"] -= 30
            phase["samples"][9]["topAnchor"] = {"rowID": {"rawValue": "e00001"},
                                                "minY": phase["samples"][9]["rows"][1]["minY"], "height": 140}
        self.fails(change, "stopped release, then 30 pt across a handoff", "travelled 30.000",
                   handoffs=verdict(allowed=[9]))

    @staticmethod
    def grow_pinned_at_rest(phase, kept_moves=0):
        """At rest after the stopped release, sample 10 presents a batch that grows the pinned row e00003 by
        50 pt; the probe pins e00001, the row R6 names below it, which moves `kept_moves` pt (0: the list kept
        it in place)."""
        for entry in phase["samples"][10:]:
            entry["rows"][0].update(minY=entry["rows"][0]["minY"] - 50 + kept_moves, height=150)
            entry["rows"][1]["minY"] += kept_moves
            entry["topAnchor"] = {"rowID": {"rawValue": "e00001"}, "minY": entry["rows"][1]["minY"], "height": 140}
        phase["samples"][10].update(changedRows=[{"rawValue": "e00003"}], batchApplied=True, heightChangeApplied=True,
                                    anchorOrders=[{"rowID": {"rawValue": "e00003"}, "order": 3},
                                                  {"rowID": {"rawValue": "e00001"}, "order": 4}])

    def test_a_handoff_at_a_batch_that_grew_the_anchor_is_read_from_the_new_anchor(self):
        phase = green_fling()
        self.grow_pinned_at_rest(phase)
        self.assertEqual(problems(phase, handoffs=verdict(batch=[10])), [])

    def test_a_handoff_at_a_batch_whose_new_anchor_moves_fails(self):
        self.fails(lambda phase: self.grow_pinned_at_rest(phase, kept_moves=20), "the kept row moves 20 pt",
                   "travelled 20.000", handoffs=verdict(batch=[10]))

    def test_a_handoff_without_a_batch_on_the_old_anchor_reads_the_old_anchor(self):
        def change(phase):
            self.grow_pinned_at_rest(phase)
            phase["samples"][10]["changedRows"] = []
        self.fails(change, "the old anchor moved 50 pt without a batch that changed it", "travelled 50.000",
                   handoffs=verdict(allowed=[10]))

    def test_a_handoff_at_a_batch_without_evidence_of_the_growth_cannot_be_reconciled(self):
        # The new anchor is read at a handoff at a batch only when the later sample presents a batch that changed the
        # old anchor's height: a batch, a layout change, the old anchor tagged, and its height different in both
        # samples. Without that the hold check reads no step, whatever the judge's classification says.
        def missing(field):
            def change(phase):
                self.grow_pinned_at_rest(phase)
                phase["samples"][10][field] = False
            return change
        self.fails(missing("batchApplied"), "no batch presented", UNRECONCILED, handoffs=verdict(batch=[10]))
        self.fails(missing("heightChangeApplied"), "no layout change", UNRECONCILED, handoffs=verdict(batch=[10]))
        def unlogged(phase):
            self.grow_pinned_at_rest(phase)
            del phase["samples"][10]["batchApplied"]
        self.fails(unlogged, "no batch logged", UNRECONCILED, handoffs=verdict(batch=[10]))

    def test_a_handoff_at_a_batch_to_a_removed_anchor_cannot_be_reconciled(self):
        # Without a store order the old anchor is no longer in the store: no handoff at a batch.
        def change(phase):
            self.grow_pinned_at_rest(phase)
            phase["samples"][10]["anchorOrders"] = phase["samples"][10]["anchorOrders"][1:]
        self.fails(change, "the old anchor out of the store", UNRECONCILED, handoffs=verdict(batch=[10]))

    def test_a_handoff_at_a_batch_at_a_structural_tag_cannot_be_reconciled(self):
        # The old anchor is tagged at its unchanged height (a structural tag): it moved 50 pt without growing.
        def change(phase):
            self.grow_pinned_at_rest(phase)
            phase["samples"][10]["rows"][0]["height"] = 100
        self.fails(change, "tagged at an unchanged height", UNRECONCILED, handoffs=verdict(batch=[10]))

    def test_an_early_repick_on_a_stale_tag_fails(self):
        # No batch changes e00003's height: the probe re-pins e00001 at sample 10, where e00003, tagged as changed by
        # an earlier batch, is drawn 10 pt off.
        def change(phase):
            for entry in phase["samples"][10:]:
                entry["topAnchor"] = {"rowID": {"rawValue": "e00001"}, "minY": entry["rows"][1]["minY"],
                                      "height": 140}
            phase["samples"][10]["rows"][0]["minY"] -= 10
            phase["samples"][10].update(changedRows=[{"rawValue": "e00003"}], heightChangeApplied=True)
        for handoffs in (verdict(batch=[10]), verdict(illegal=[10])):
            self.fails(change, "stale tag, the old anchor 10 pt off", UNRECONCILED, handoffs=handoffs)

    def test_a_removed_outgoing_row_is_not_read_from_the_incoming_row(self):
        # e00003 grows at sample 10 and leaves the store and the screen there; the probe pins e00001, which moves
        # 12 pt. The judge finds no batch handoff (the old anchor is gone): the hold check reads no step from the
        # incoming row.
        def change(phase):
            self.grow_pinned_at_rest(phase, kept_moves=-12)
            for entry in phase["samples"][10:]:
                entry["rows"] = entry["rows"][1:]
            phase["samples"][10]["anchorOrders"] = phase["samples"][10]["anchorOrders"][1:]
        for handoffs in (verdict(illegal=[10]), verdict()):
            self.fails(change, "the outgoing row removed, the incoming one 12 pt off", UNRECONCILED,
                       handoffs=handoffs)

    @staticmethod
    def grown_while_coasting(phase, log, decelerating=True, inserted=()):
        """A measured growth of the off-screen row e00005, applied at sample 3 while the fling coasted (lift at
        sample 1, released at sample 7), outside the release."""
        phase["liftIndex"] = 1
        log.append({"batch": 5, "frame": 3, "step": 7, "sample": 3, "inserted": list(inserted), "removed": [],
                    "heightChanges": {"e00005": None}, "scroll": 0, "requests": [], "decelerating": decelerating})
        return log

    def test_a_growth_applied_while_the_list_decelerated_fails(self):
        # Logged as applied while the list coasted, or only placed between the lift and the release: either fails.
        for decelerating in (True, False):
            phase = green_fling()
            log = self.grown_while_coasting(phase, applied_log(phase), decelerating)
            found = problems(phase, applied=log)
            self.assertTrue(any("batch 5 at sample 3 changed the height of ['e00005'] while the list decelerated"
                                in problem for problem in found), f"{decelerating}: {found}")
        # Without a lift in the report, the logged motion state alone places it.
        phase = green_fling()
        self.assertNotIn("liftIndex", phase)
        log = applied_log(phase)
        log.append({"batch": 5, "frame": 3, "step": 7, "sample": 3, "inserted": [], "removed": [],
                    "heightChanges": {"e00005": None}, "scroll": 0, "requests": [], "decelerating": True})
        self.assertTrue(any("batch 5" in problem for problem in problems(phase, applied=log)))

    def test_a_growth_without_its_update_or_its_height_map_fails(self):
        # Its update left out or null, or its height changes left out: never skipped, never read as no change.
        for change, text in ((lambda entry: entry.pop("frame"), "batch 5 has no logged update"),
                             (lambda entry: entry.update(frame=None), "batch 5 has no logged update"),
                             (lambda entry: entry.pop("heightChanges"), "batch 5 has no logged height changes")):
            phase = green_fling()
            log = self.grown_while_coasting(phase, applied_log(phase))
            change(log[-1])
            found = problems(phase, applied=log)
            self.assertTrue(any(text in problem for problem in found), f"{text}: {found}")

    def test_another_steps_batch_without_its_update_is_not_judged_here(self):
        phase = green_fling()
        log = self.grown_while_coasting(phase, applied_log(phase))
        log[-1].update(step=6, frame=None)
        del log[-1]["heightChanges"]
        self.assertEqual(problems(phase, applied=log), [])

    def test_a_handoff_at_a_batch_with_a_null_flag_cannot_be_reconciled(self):
        def change(phase):
            self.grow_pinned_at_rest(phase)
            phase["samples"][10]["batchApplied"] = None
        self.fails(change, "batch flag null", UNRECONCILED, handoffs=verdict(batch=[10]))

    def test_a_row_measured_with_its_insert_while_coasting_is_no_growth(self):
        # The row the batch inserts is measured for the first time; check_structure judges the insert itself.
        phase = green_fling()
        log = self.grown_while_coasting(phase, applied_log(phase), inserted=["e00005"])
        found = problems(phase, applied=log)
        self.assertFalse(any("changed the height" in problem for problem in found), found)
        self.assertTrue(any("inserted 1 and removed" in problem for problem in found), found)

    def test_a_growth_at_rest_after_the_release_passes(self):
        phase = green_fling()
        phase["liftIndex"] = 1
        log = applied_log(phase)
        log.append({"batch": 5, "frame": 9, "step": 7, "sample": 9, "inserted": [], "removed": [],
                    "heightChanges": {"e00005": None}, "scroll": 0, "requests": [], "decelerating": False})
        self.assertEqual(problems(phase, applied=log), [])

    def test_a_batch_without_its_motion_state_fails(self):
        phase = green_fling()
        log = applied_log(phase)
        del log[0]["decelerating"]
        found = problems(phase, applied=log)
        self.assertTrue(any("batch 3 has no logged motion state" in problem for problem in found), found)

    def test_release_on_the_last_sample_fails(self):
        def change(phase):
            last = len(phase["samples"]) - 1
            move_release(phase, last, "stopped")
            phase["hold"]["exercise"]["release"] = 0
        self.fails(change, "release on the last sample", "followed by 0 samples")
        self.fails(lambda phase: move_release(phase, 10, "stopped"), "three samples after", "followed by 3")

    # Counters against items.

    def test_counters_must_match_the_items(self):
        self.fails(lambda phase: phase["hold"].update(held=4), "held count", "held 4")
        self.fails(lambda phase: phase["hold"].update(released=1), "released count", "released 1")
        self.fails(lambda phase: phase["hold"].update(pendingAtEnd=1), "pending count", "pendingAtEnd 1")
        self.fails(lambda phase: phase["hold"]["items"].pop(1), "a released item that was not held")
        self.fails(lambda phase: phase["hold"]["releases"][0].update(items=[1, 1]), "an item released twice")

    def test_pending_items_fail(self):
        def change(phase):
            hold = phase["hold"]
            hold["releases"][0].update(items=[1], rows=["e00001"])
            hold.update(released=1, pending=[2], pendingAtEnd=1)
        self.fails(change, "an item still held at the closure", "pending at the phase end")

    def test_released_while_decelerating_fails(self):
        def change(phase):
            phase["hold"]["releases"][0].update(decelerating=True)
            phase["hold"]["releasedWhileDecelerating"] = 2
        self.fails(change, "released while decelerating", "released while decelerating")
        self.fails(lambda phase: phase["hold"].update(releasedWhileDecelerating=1), "counter without a release")

    def test_nothing_held_fails(self):
        def change(phase):
            phase["hold"].update(held=0, released=0, items=[], releases=[], releaseSamples=[], releaseReasons=[])
        self.fails(change, "hold not exercised", "not exercised")

    def test_missing_hold_evidence_fails(self):
        self.fails(lambda phase: phase.pop("hold"), "no hold evidence")
        self.fails(lambda phase: phase.update(hold=None), "null hold evidence")
        for field in hold_module.HOLD_FIELDS:
            self.fails(lambda phase, field=field: phase["hold"].pop(field), f"missing {field}")
        self.fails(lambda phase: phase["hold"].update(held="2"), "a count that is not an integer")
        self.fails(lambda phase: phase["hold"].update(held=True), "a boolean count")
        self.fails(lambda phase: phase["hold"].update(releases=None), "no release list")

    # Releases.

    def test_release_reason_and_state(self):
        self.fails(lambda phase: move_release(phase, RELEASE, "perFrame"), "the per-frame mutant's reason")
        self.fails(lambda phase: move_release(phase, RELEASE, "detached"), "a detached list")
        self.fails(lambda phase: phase["hold"]["releases"][0].update(tracking=True), "stopped while touched")
        self.fails(lambda phase: phase["hold"]["releases"][0].pop("decelerating"), "no scroll state")

        def touch_without_tracking(phase):
            move_release(phase, RELEASE, "touch")
            phase["samples"][RELEASE]["touching"] = True
            phase["hold"]["releases"][0]["tracking"] = False
        self.fails(touch_without_tracking, "touch without tracking", "no finger")

    def test_release_lists_must_match_the_releases(self):
        self.fails(lambda phase: phase["hold"].update(releaseSamples=[8]), "release samples differ")
        self.fails(lambda phase: phase["hold"].update(releaseReasons=["touch"]), "release reasons differ")

    def test_release_must_be_a_presented_judged_sample(self):
        def change(sample_index):
            return lambda phase: (phase["hold"]["releases"][0].update(sample=sample_index),
                                  phase["hold"].update(releaseSamples=[sample_index]))
        self.fails(change(14), "release after the last sample")
        self.fails(change(-1), "negative release sample")
        self.fails(change(None), "no presenting sample")
        self.fails(lambda phase: phase["hold"]["releases"][0].update(frame=8), "another update", "update 8")
        self.fails(lambda phase: phase["samples"][RELEASE].update(changedRows=[]), "release frame without a change")
        self.fails(lambda phase: phase["samples"][RELEASE].update(appliedRequests=[]), "requests not presented")

    def test_release_rows_and_requests_are_its_items(self):
        self.fails(lambda phase: phase["hold"]["releases"][0].update(rows=["e00001", "e00099"]), "foreign row")
        self.fails(lambda phase: phase["hold"]["releases"][0].update(requests=[]), "requests dropped")

    def test_release_needs_its_batch(self):
        self.fails(lambda phase: phase["hold"]["releases"][0].pop("batch"), "no batch")
        self.fails(lambda phase: phase["hold"]["releases"][0]["batch"].update(rows=["e00001"]), "partial batch")
        phase = green_fling()
        self.assertTrue(problems(phase, []), "batch missing from the workload log: accepted")
        log = applied_log()
        log[0]["step"] = 6
        self.assertTrue(problems(green_fling(), log), "batch logged in another step: accepted")
        log = applied_log()
        log[0]["requests"] = []
        self.assertTrue(problems(green_fling(), log), "logged batch without the exercise request: accepted")
        log = applied_log()
        log[0]["heightChanges"]["e00007"] = 10
        self.assertTrue(problems(green_fling(), log), "logged batch with a row the release batch lacks: accepted")
        log = applied_log()
        log[0]["heightChanges"]["e00001"] = 4
        self.assertTrue(any("logged with 4" in problem for problem in problems(green_fling(), log)),
                        "logged growth other than the announced points: accepted")
        log = applied_log() + applied_log()
        self.assertTrue(problems(green_fling(), log), "the batch logged twice: accepted")
        log = applied_log()
        log[0]["sample"] = 8
        self.assertTrue(problems(green_fling(), log), "batch logged at another sample: accepted")
        log = applied_log()
        log[0]["heightChanges"] = {"e00001": 40}
        self.assertTrue(problems(green_fling(), log), "logged batch without a released row: accepted")

    def test_observed_growth_must_match_the_announced_points(self):
        def change(phase):
            for entry in phase["samples"][RELEASE:]:
                entry["rows"][1]["height"] = 100
        self.fails(change, "a released row seen in both samples did not grow", "grew 0.000")

    def test_motion_after_a_stopped_release_fails(self):
        # The counters say "stopped", but the list kept decelerating after the release (re-derived).
        self.fails(lambda phase: move_release(phase, 2, "stopped"), "release mid-deceleration", "travelled")

    # Waits, exercise, numbers.

    def test_wait_timeouts_fail(self):
        for wait in hold_module.WAITS:
            self.fails(lambda phase, wait=wait: phase["hold"]["waits"].update({wait: False}), f"{wait} timed out",
                       "timed out")

    def test_exercise_must_be_held_and_released(self):
        self.fails(lambda phase: phase["hold"].update(exercise=None), "no exercise", "no hold exercise")
        self.fails(lambda phase: phase["hold"]["exercise"].update(item=2), "exercise tied to a resolve")
        self.fails(lambda phase: phase["hold"]["exercise"].update(request=12), "another request")
        self.fails(lambda phase: phase["hold"]["exercise"].update(release=1), "a release that does not exist")
        self.fails(lambda phase: phase["hold"]["exercise"].update(points=35), "other points")

    def test_numbers_must_be_finite(self):
        self.fails(lambda phase: phase["samples"][9]["topAnchor"].update(minY=float("nan")), "NaN anchor", "finite")
        self.fails(lambda phase: phase["samples"][3]["rows"][1].update(minY=float("inf")), "infinite row")
        self.fails(lambda phase: phase["samples"][0].update(timestamp=float("nan")), "NaN timestamp")
        self.fails(lambda phase: phase["hold"]["items"][1].update(points=float("nan")), "NaN points")

    def test_items_must_be_well_formed(self):
        self.fails(lambda phase: phase["hold"]["items"][1].update(item=1), "duplicate item number")
        self.fails(lambda phase: phase["hold"]["items"][1].update(kind="insert"), "unknown kind")
        self.fails(lambda phase: phase["hold"]["items"][1].pop("points"), "growth without points")

    def test_samples_are_required(self):
        self.fails(lambda phase: phase.pop("samples"), "no dumped samples")
        self.fails(lambda phase: phase.update(sampleCount=15), "sample count differs from the dump")

    # Second review (R2-1): the workload log and the requested exercise are required, and the exercise row is
    # observed growing at its release.

    def test_replay_a_missing_log_and_unknown_batch_fails(self):
        """A: no workload log and the release's batch renumbered 999999."""
        def renumbered(phase):
            phase["hold"]["releases"][0]["batch"]["sequence"] = 999999
        phase = green_fling()
        renumbered(phase)
        for applied in (None, {}, "log", [1]):
            found = problems(phase, applied)
            self.assertTrue(any("no workload log" in problem for problem in found), f"{applied!r}: {found}")
        self.assertTrue(any("no workload log" in problem for problem in problems(green_fling(), None)))
        self.fails(renumbered, "batch 999999 against the log", "not exactly one entry of the workload log")

    def test_replay_b_exercise_not_requested_fails(self):
        """B: no holdExercise request in the seed's requested mutations."""
        without = [entry for entry in requested_log() if entry["kind"] != "holdExercise"]
        found = problems(green_fling(), requested=without)
        self.assertTrue(any("not exactly one holdExercise request" in problem for problem in found), found)
        found = problems(green_fling(), requested=None)
        self.assertTrue(any("no requested mutations" in problem for problem in found), found)

    def test_exercise_must_match_its_request(self):
        def requested(**change):
            entries = requested_log()
            entries[1].update(change)
            return entries
        for change in ({"points": 35}, {"rowID": "e00009"}, {"request": 12}, {"step": 6}, {"kind": "growth"}):
            found = problems(green_fling(), requested=requested(**change))
            self.assertTrue(any("holdExercise request" in problem for problem in found), f"{change}: {found}")
        twice = requested_log() + [requested_log()[1]]
        self.assertTrue(problems(green_fling(), requested=twice), "the exercise requested twice: accepted")

    def test_replay_c_exercise_row_not_in_the_samples_fails(self):
        """C: the exercise row deleted from every sample (and, separately, from one of the two samples)."""
        def without_row(indices):
            def change(phase):
                for index in indices(phase):
                    phase["samples"][index]["rows"] = [entry for entry in phase["samples"][index]["rows"]
                                                       if entry["rowID"]["rawValue"] != "e00001"]
            return change
        self.fails(without_row(lambda phase: range(len(phase["samples"]))), "exercise row in no sample",
                   "is not seen once")
        self.fails(without_row(lambda phase: [RELEASE - 1]), "exercise row not in the sample before", "not seen once")
        self.fails(without_row(lambda phase: [RELEASE]), "exercise row not in the release sample", "not seen once")

    def test_exercise_row_must_grow_at_its_release(self):
        """Control E: the exercise row present but never growing."""
        def flat(phase):
            for entry in phase["samples"]:
                entry["rows"][1]["height"] = 100
        self.fails(flat, "exercise row never grows", "the exercise row e00001 grew 0.000")

    def test_touch_release_at_sample_zero_needs_a_touch(self):
        def change(phase):
            move_release(phase, 0, "touch")
            phase["hold"]["exercise"]["release"] = 0
        self.fails(change, "touch release at sample 0 without a touch", "without a touch")
        phase = green_fling()
        change(phase)
        phase["samples"][0]["touching"] = True
        self.assertFalse(any("without a touch" in problem for problem in problems(phase)))

    # Top inserts and gap loads (decision 0002 "Hold").

    def test_insert_exercise_must_be_held_and_released(self):
        self.fails(lambda phase: phase["hold"].update(insertExercise=None), "no insert exercise",
                   "no insert exercise")
        self.fails(lambda phase: phase["hold"]["insertExercise"].update(item=1), "tied to the growth",
                   "not a held top insert")
        self.fails(lambda phase: phase["hold"]["insertExercise"].update(count=3), "another count")
        self.fails(lambda phase: phase["hold"]["insertExercise"].update(request=12), "another request")
        self.fails(lambda phase: phase["hold"]["insertExercise"].update(release=1), "a release that does not exist",
                   "not applied by release 1")
        self.fails(lambda phase: phase["samples"][RELEASE].update(appliedRequests=[EXERCISE_REQUEST]),
                   "insert request not presented", "not presented by its release")

    def test_insert_exercise_must_be_requested(self):
        without = [entry for entry in requested_log() if entry["kind"] != "insertExercise"]
        found = problems(green_fling(), requested=without)
        self.assertTrue(any("not exactly one insertExercise request" in problem for problem in found), found)
        entries = requested_log()
        entries[2]["points"] = 3
        self.assertTrue(problems(green_fling(), requested=entries), "another requested count: accepted")

    def test_release_batch_must_insert_the_held_rows(self):
        log = applied_log()
        log[0]["inserted"] = INSERTED[:1]
        found = problems(green_fling(), log)
        self.assertTrue(any("inserts 1 of 2 held rows" in problem for problem in found), found)

    def mutant_fling(self, recorded):
        """The insertsNotHeld mutant: the insert exercise applied at sample 3, mid-deceleration, in its own batch
        (not held, so no insert item and no release of it); `recorded`: the harness noted that batch."""
        phase = green_fling()
        hold = phase["hold"]
        hold.update(held=2, released=2, structureWhileDecelerating=[2] if recorded else [])
        hold["items"].pop()
        release = hold["releases"][0]
        release.update(items=[1, 2], rows=["e00001", "e00005"], requests=[EXERCISE_REQUEST])
        release["batch"].update(rows=["e00001", "e00005"], requests=[EXERCISE_REQUEST])
        hold["insertExercise"].update(item=None, release=None)
        phase["samples"][RELEASE]["changedRows"] = [{"rawValue": "e00001"}, {"rawValue": "e00005"}]
        phase["samples"][RELEASE]["appliedRequests"] = [EXERCISE_REQUEST]
        phase["samples"][3]["changedRows"] = [{"rawValue": row} for row in INSERTED]
        phase["samples"][3]["appliedRequests"] = [INSERT_REQUEST]
        log = applied_log(phase)
        log[0].update(inserted=[], requests=[EXERCISE_REQUEST])
        log.append({"batch": 2, "frame": 3, "step": 7, "sample": 3, "inserted": list(INSERTED), "removed": [],
                    "heightChanges": {}, "scroll": 0, "requests": [INSERT_REQUEST], "decelerating": True})
        return phase, log

    def test_mutant_insert_applied_while_decelerating_fails(self):
        for recorded in (True, False):
            phase, log = self.mutant_fling(recorded)
            found = problems(phase, log)
            self.assertTrue(any("rows outside a release" in problem for problem in found), f"{recorded}: {found}")
            self.assertTrue(any("not a held top insert" in problem for problem in found), f"{recorded}: {found}")
            self.assertEqual(any("removed rows while the list decelerated" in problem for problem in found), recorded,
                             found)

    def gap_fling(self):
        """The green fling with a held gap load (gap-0 replaced by three rows) in the same release."""
        phase = green_fling()
        hold = phase["hold"]
        hold.update(held=4, released=4)
        hold["items"].append({"item": 4, "row": "gap-0", "kind": "gapLoad", "points": None, "count": 3,
                              "request": 14})
        release = hold["releases"][0]
        release.update(items=[1, 2, 3, 4], rows=["e00001", "e00005", "", "gap-0"],
                       requests=[EXERCISE_REQUEST, INSERT_REQUEST, 14])
        filled = ["g0001", "g0002", "g0003"]
        release["batch"].update(rows=release["batch"]["rows"] + filled + ["gap-0"],
                                requests=[EXERCISE_REQUEST, INSERT_REQUEST, 14])
        sample = phase["samples"][RELEASE]
        sample["changedRows"] += [{"rawValue": row} for row in filled + ["gap-0"]]
        sample["appliedRequests"].append(14)
        log = applied_log(phase)
        log[0].update(inserted=log[0]["inserted"] + filled, removed=["gap-0"],
                      requests=[EXERCISE_REQUEST, INSERT_REQUEST, 14])
        return phase, log

    def test_held_gap_load_passes_and_must_remove_the_gap(self):
        phase, log = self.gap_fling()
        self.assertEqual(problems(phase, log), [])
        log[0]["removed"] = []
        phase["hold"]["releases"][0]["batch"]["rows"].remove("gap-0")
        found = problems(phase, log)
        self.assertTrue(any("does not apply its items" in problem for problem in found), found)

    def test_structure_items_must_be_well_formed(self):
        self.fails(lambda phase: phase["hold"]["items"][2].update(points=2), "an insert with points")
        self.fails(lambda phase: phase["hold"]["items"][2].update(count=0), "an insert of no rows")
        self.fails(lambda phase: phase["hold"]["items"][2].update(row="e00009"), "an insert with a row")
        self.fails(lambda phase: phase["hold"]["items"][0].update(count=2), "a growth with a row count")
        phase, log = self.gap_fling()
        phase["hold"]["items"][3]["row"] = ""
        self.assertTrue(problems(phase, log), "a gap load without its gap row: accepted")

    def test_structure_while_decelerating_must_be_a_list(self):
        self.fails(lambda phase: phase["hold"].update(structureWhileDecelerating=None), "no structure record")
        self.fails(lambda phase: phase["hold"].update(structureWhileDecelerating=[5]), "a recorded batch",
                   "while the list decelerated")

    def repeated_fling(self, earlier_frame):
        """The green fling as the second attempt of a repeated interaction: its samples start at update 100, and
        the seed's log also holds a structural batch of the same step logged at `earlier_frame` (by default the
        first attempt's stop release, which inserted its held top insert; that attempt's evidence was discarded)."""
        phase = green_fling()
        for sample in phase["samples"]:
            sample["frame"] += 100
        phase["hold"]["releases"][0]["frame"] += 100
        log = applied_log(phase)
        log[0]["frame"] += 100
        log.insert(0, {"batch": 1, "frame": earlier_frame, "step": 7, "sample": RELEASE, "inserted": ["i0000"],
                       "removed": [], "heightChanges": {"e00001": 40}, "scroll": 0, "requests": [5, 6]})
        return phase, log

    def test_earlier_attempts_structural_release_is_not_judged(self):
        phase, log = self.repeated_fling(earlier_frame=40)
        self.assertEqual(problems(phase, log), [])

    def test_structural_batch_inside_the_judged_attempt_fails(self):
        # Mid-deceleration (sample 3, before the stop at sample 6), and at the attempt's first update.
        for frame in (103, 100):
            phase, log = self.repeated_fling(earlier_frame=frame)
            found = problems(phase, log)
            self.assertTrue(any("batch 1 at sample" in problem and "rows outside a release" in problem
                                for problem in found), f"{frame}: {found}")

    def test_structural_batch_without_a_logged_update_fails(self):
        for frame in (None, -1, 2.5, "40"):
            phase, log = self.repeated_fling(earlier_frame=frame)
            if frame is None:
                del log[0]["frame"]
            found = problems(phase, log)
            self.assertTrue(any("batch 1 inserted or removed rows but has no logged update" in problem
                                for problem in found), f"{frame!r}: {found}")

    def test_mutant_still_fails_as_a_later_attempt(self):
        for recorded in (True, False):
            phase, log = self.mutant_fling(recorded)
            for sample in phase["samples"]:
                sample["frame"] += 100
            phase["hold"]["releases"][0]["frame"] += 100
            for entry in log:
                entry["frame"] += 100
            found = problems(phase, log)
            self.assertTrue(any("rows outside a release" in problem for problem in found), f"{recorded}: {found}")

    def test_fixture_is_not_mutated(self):
        phase = green_fling()
        before = copy.deepcopy(phase)
        problems(phase, applied_log())
        self.assertEqual(phase, before)


if __name__ == "__main__":
    unittest.main()
