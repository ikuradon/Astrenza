"""Fixtures for check_hold.py: a fling whose hold held growth and released it after the momentum passes;
missing or violated hold evidence fails (run with `make test-scripts`)."""
import copy
import importlib.util
import os
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), os.pardir, "check_hold.py")
spec = importlib.util.spec_from_file_location("check_hold", SCRIPT)
hold_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hold_module)


def sample(index, min_y, row="e00003", changed=()):
    return {"timestamp": index / 60, "frame": index, "topAnchor": {"rowID": {"rawValue": row}, "minY": min_y,
                                                                     "height": 100},
            "rows": [{"rowID": {"rawValue": row}, "minY": min_y, "height": 100, "visible": True}],
            "changedRows": [{"rawValue": item} for item in changed], "appliedRequests": []}


def green_fling():
    """A decelerating fling that comes to rest at sample 6; the held growth is released at sample 7."""
    positions = [400, 360, 330, 310, 300, 296, 295, 295, 295, 295]
    samples = [sample(index, y, changed=("e00001",) if index == 7 else ()) for index, y in enumerate(positions)]
    return {"stepIndex": 7, "kind": "fling", "status": "passed", "sampleCount": len(samples), "samples": samples,
            "hold": {"held": 2, "released": 2, "releasedWhileDecelerating": 0, "pendingAtEnd": 0,
                     "releaseSamples": [7], "releaseReasons": ["stopped"]}}


def problems(phase):
    found = []
    hold_module.check_hold(phase, "seed 1 step 7 [fling]", found)
    return found


class CheckHoldTests(unittest.TestCase):
    def fails(self, change, label):
        phase = green_fling()
        change(phase)
        self.assertTrue(problems(phase), f"{label}: accepted")

    def test_green_fling_passes(self):
        self.assertEqual(problems(green_fling()), [])

    def test_touch_release_passes(self):
        phase = green_fling()
        phase["hold"]["releaseReasons"] = ["touch"]
        self.assertEqual(problems(phase), [])

    def test_other_phases_are_not_checked(self):
        phase = green_fling()
        phase["kind"] = "drag"
        del phase["hold"]
        self.assertEqual(problems(phase), [])

    def test_missing_hold_evidence_fails(self):
        self.fails(lambda phase: phase.pop("hold"), "no hold evidence")
        self.fails(lambda phase: phase.update(hold=None), "null hold evidence")
        self.fails(lambda phase: phase["hold"].pop("pendingAtEnd"), "a missing field")
        self.fails(lambda phase: phase["hold"].update(held="2"), "a count that is not an integer")
        self.fails(lambda phase: phase["hold"].update(releaseSamples=None), "no release list")

    def test_released_while_decelerating_fails(self):
        self.fails(lambda phase: phase["hold"].update(releasedWhileDecelerating=1), "released while decelerating")

    def test_pending_at_end_fails(self):
        self.fails(lambda phase: phase["hold"].update(pendingAtEnd=1, released=1), "pending at the end")

    def test_nothing_held_fails(self):
        def change(phase):
            phase["hold"].update(held=0, released=0, releaseSamples=[], releaseReasons=[])
        self.fails(change, "hold not exercised")

    def test_held_and_released_must_match(self):
        self.fails(lambda phase: phase["hold"].update(released=1), "fewer released than held")
        self.fails(lambda phase: phase["hold"].update(released=3), "more released than held")

    def test_release_records_must_be_complete(self):
        self.fails(lambda phase: phase["hold"].update(releaseSamples=[], releaseReasons=[]), "no release recorded")
        self.fails(lambda phase: phase["hold"].update(releaseReasons=[]), "a release without a reason")
        self.fails(lambda phase: phase["hold"].update(releaseReasons=["perFrame"]), "the per-frame mutant's reason")
        self.fails(lambda phase: phase["hold"].update(releaseReasons=["detached"]), "a detached list")

    def test_release_must_be_a_judged_sample(self):
        self.fails(lambda phase: phase["hold"].update(releaseSamples=[10]), "release after the last sample")
        self.fails(lambda phase: phase["hold"].update(releaseSamples=[-1]), "negative release sample")
        self.fails(lambda phase: phase["samples"][7].update(changedRows=[]), "release frame without a change")

    def test_samples_are_required(self):
        self.fails(lambda phase: phase.pop("samples"), "no dumped samples")
        self.fails(lambda phase: phase.update(sampleCount=11), "sample count differs from the dump")

    def test_motion_after_a_stopped_release_fails(self):
        # The counters say "stopped", but the list kept decelerating after the release (re-derived).
        def change(phase):
            phase["hold"]["releaseSamples"] = [2]
            phase["samples"][2]["changedRows"] = [{"rawValue": "e00001"}]
        self.fails(change, "release mid-deceleration with a stopped reason")

    def test_fixture_is_not_mutated(self):
        phase = green_fling()
        before = copy.deepcopy(phase)
        problems(phase)
        self.assertEqual(phase, before)


if __name__ == "__main__":
    unittest.main()
