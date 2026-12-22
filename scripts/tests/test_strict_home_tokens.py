"""Fixtures for the upper-half exception in the strict home replay gate of spike-report.py (decision 0002, "Gap load,
Anchoring"): the exception step's fill passes only when its tap token held from the tap to the fill and the fill kept
the row's lower neighbour, the step before it only when an inset change ended its token, and a report recorded before
the tap token is judged as it was then (run with `make test-scripts`)."""
import copy
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_strict_home as home  # noqa: E402  (the home replay's fixtures)

report_module = home.report_module
EXCEPTION = report_module.HOME_EXCEPTION_STEP
CLEARED = report_module.HOME_CLEARED_STEP


def untokened(reports):
    """`reports` as the app recorded them before the tap token: without the exception step, without any token, and
    with the older scan step's requirements of then."""
    for seed in reports[0]["seeds"]:
        seed["phases"] = [phase for phase in seed["phases"] if phase["stepIndex"] != EXCEPTION]
        seed["plannedPhases"] = seed["plannedPhases"][:EXCEPTION]
        seed["appliedMutations"] = [entry for entry in seed["appliedMutations"] if entry.get("step") != EXCEPTION]
        seed["home"]["scanned"] -= 2
        for phase in seed["phases"]:
            phase.pop("tapTokens", None)
            for tap in phase.get("loadTaps") or []:
                tap.pop("token", None)
        seed["phases"][CLEARED]["requirements"] = [{"name": report_module.HOME_SCAN_REQUIREMENT, "met": True}]
    return reports


class TapTokenTests(unittest.TestCase):
    def fails_with(self, change, text):
        reports = home.green()
        change(reports)
        found = home.problems(reports)
        self.assertTrue(any(text in problem for problem in found), f"{text!r} not in {found}")

    def phase(self, reports, index=EXCEPTION, seed=0):
        return reports[0]["seeds"][seed]["phases"][index]

    def fill(self, reports, index=EXCEPTION):
        return self.phase(reports, index)["tapTokens"]["fills"][0]

    def batch(self, reports, index=EXCEPTION):
        return next(entry for entry in reports[0]["seeds"][0]["appliedMutations"]
                    if entry.get("step") == index and entry.get("filledGap") == "scan")

    def test_the_exception_step_with_its_token_held_passes(self):
        self.assertEqual(home.problems(home.green()), [])

    # The row the exception keeps.

    def test_a_kept_row_that_moves_in_the_fills_frame_fails(self):
        def moved(reports):
            for sample in self.phase(reports)["samples"][2:]:
                sample["topAnchor"]["minY"] = 284
                next(row for row in sample["rows"] if row["rowID"]["rawValue"] == home.NEIGHBOUR)["minY"] = 284
        self.fails_with(moved, f"kept {home.NEIGHBOUR}, which moved in the fill's frame")

    def test_a_kept_row_that_moves_in_the_layout_fails(self):
        self.fails_with(lambda r: self.fill(r)["layout"].update(keptAfter=184), "moved 2.000 pt in the layout")

    def test_a_kept_row_off_screen_before_the_fill_fails(self):
        def off(reports):
            row = next(row for row in self.phase(reports)["samples"][1]["rows"]
                       if row["rowID"]["rawValue"] == home.NEIGHBOUR)
            row["visible"] = False
        self.fails_with(off, "which was not on screen before the fill")

    def test_a_step_pinning_another_row_than_the_one_kept_fails(self):
        def other(reports):
            self.fill(reports)["kept"] = "e00003"
        self.fails_with(other, "kept e00003, the step pins")

    def test_a_post_at_the_top_that_moves_by_more_than_the_fill_fails(self):
        # A row between the two grew by 20 pt in the fill's update without being part of the fill: the rows the batch
        # names add 160 pt, the kept row stays, and the post at the top moves by 180.
        self.fails_with(lambda r: self.fill(r)["layout"].update(anchorAfter=-160), "moved -180.000 pt, the fill added "
                                                                                    "160.000 pt")

    def test_an_exception_without_its_layout_fails(self):
        self.fails_with(lambda r: self.fill(r).pop("layout"), "has no layout of the post that held the top")

    # A token that is not valid at the fill.

    def test_an_exception_without_a_tap_fails(self):
        self.fails_with(lambda r: self.fill(r).update(token=999), "the exception of token 999 has no older-end tap")

    def test_a_token_on_a_newer_ends_tap_fails(self):
        def newer(reports):
            self.phase(reports, home.NEWER_SCAN)["loadTaps"][0]["token"] = 5
        self.fails_with(newer, "loading the 'newer' end carries token 5: only an older end's tap takes one")

    def test_an_exception_whose_tap_names_the_newer_end_fails(self):
        def newer(reports):
            tap = self.phase(reports)["loadTaps"][0]
            tap.update(end="newer", rowMinY=600)
        self.fails_with(newer, "has no older-end tap of the step")

    def test_an_older_end_its_frames_do_not_give_fails(self):
        self.fails_with(lambda r: self.phase(r)["loadTaps"][0].update(rowMinY=600), "its frames give the 'newer' end")

    def test_an_exception_after_a_touch_in_the_samples_fails(self):
        self.fails_with(lambda r: self.phase(r)["samples"][1].update(touching=True), "applied after a touch")

    def test_an_exception_after_a_scroll_in_the_samples_fails(self):
        def scrolled(reports):
            for row in self.phase(reports)["samples"][1]["rows"]:
                row["minY"] -= 10
            self.phase(reports)["samples"][1]["topAnchor"]["minY"] -= 10
        self.fails_with(scrolled, "applied after the list scrolled")

    def test_an_exception_after_an_inset_change_in_the_samples_fails(self):
        self.fails_with(lambda r: self.phase(r)["samples"][1].update(rulerY=110), "applied after the list's insets")

    def test_an_exception_after_a_change_of_the_lists_viewport_in_the_samples_fails(self):
        self.fails_with(lambda r: self.phase(r)["samples"][1]["listViewport"].update(maxY=799),
                        "applied after the list's insets")

    def test_an_exception_whose_samples_lack_the_lists_ruler_or_viewport_fails(self):
        for key in ("rulerY", "listViewport"):
            def lacking(reports, key=key):
                for sample in self.phase(reports)["samples"]:
                    sample.pop(key)
            with self.subTest(key=key):
                self.fails_with(lacking, "has a sample without the list's ruler and viewport")

    def test_an_exception_with_fewer_than_two_samples_before_the_fill_fails(self):
        self.fails_with(lambda r: self.phase(r)["loadTaps"][0].update(tickTime=1 / 60),
                        "has 1 samples between its tap and the fill")

    def test_an_exception_after_each_recorded_end_of_its_token_fails(self):
        for reason in sorted(report_module.TAP_TOKEN_ENDS):
            def ended(reports, reason=reason):
                record = self.phase(reports)["tapTokens"]
                record["ends"].append({"token": home.token_of(EXCEPTION), "reason": reason, "tickTime": 1 / 60})
            with self.subTest(reason=reason):
                self.fails_with(ended, f"applied after the list ended the token: ['{reason}']")

    def test_an_end_recorded_after_the_fill_passes(self):
        reports = home.green()
        self.phase(reports)["tapTokens"]["ends"].append(
            {"token": home.token_of(EXCEPTION), "reason": "touch", "tickTime": 3 / 60})
        self.assertEqual(home.problems(reports), [])

    def test_an_exception_in_a_batch_with_another_insert_fails(self):
        def mixed(reports):
            self.batch(reports)["inserted"].append("t0099")
        self.fails_with(mixed, "its batch applies more than the older end of scan: ['t0099']")

    def test_an_exception_in_a_batch_with_a_declared_growth_fails(self):
        self.fails_with(lambda r: self.batch(r)["heightChanges"].update(e00003=20), "its batch applies more than")

    def test_an_exception_in_a_batch_with_a_scroll_request_fails(self):
        self.fails_with(lambda r: self.batch(r).update(requests=[7]), "its batch applies more than")

    def test_an_exception_whose_batch_carries_no_token_fails(self):
        self.fails_with(lambda r: self.batch(r).pop("tapToken"), "has 0 logged batches carrying the token")

    # The steps.

    def test_an_exception_step_whose_fill_took_the_usual_rule_fails(self):
        self.fails_with(lambda r: self.fill(r).update(exception=False), "took the exception 0 times, not once")

    def test_an_exception_step_without_its_record_fails(self):
        self.fails_with(lambda r: self.phase(r).pop("tapTokens"), f"step {EXCEPTION} [gapLoad] has no tap token record")

    def test_an_exception_in_the_step_set_up_for_the_usual_rule_fails(self):
        self.fails_with(lambda r: self.fill(r, CLEARED).update(exception=True),
                        "a fill took the upper-half exception in a step set up for the usual rule")

    def test_an_older_scan_step_whose_token_no_inset_change_ended_fails(self):
        self.fails_with(lambda r: self.phase(r, CLEARED)["tapTokens"].update(ends=[]),
                        "no inset change ended the scan row's tap token before its fill")

    def test_an_older_scan_step_whose_token_ended_after_its_fill_fails(self):
        self.fails_with(lambda r: self.phase(r, CLEARED)["tapTokens"]["ends"][0].update(tickTime=99.0),
                        "no inset change ended the scan row's tap token before its fill")

    def test_a_report_with_tokens_and_without_the_exception_step_fails(self):
        def drop(reports):
            for seed in reports[0]["seeds"]:
                seed["phases"] = [phase for phase in seed["phases"] if phase["stepIndex"] != EXCEPTION]
                seed["plannedPhases"] = seed["plannedPhases"][:EXCEPTION]
                seed["appliedMutations"] = [entry for entry in seed["appliedMutations"]
                                            if entry.get("step") != EXCEPTION]
        self.fails_with(drop, "expected the home replay's steps")

    def test_an_exception_step_whose_requirement_is_unmet_fails(self):
        def unmet(reports):
            for requirement in self.phase(reports)["requirements"]:
                if requirement["name"] == report_module.HOME_EXCEPTION_REQUIREMENT:
                    requirement["met"] = False
        self.fails_with(unmet, report_module.HOME_EXCEPTION_REQUIREMENT)

    def test_a_tap_without_its_token_fails(self):
        self.fails_with(lambda r: self.phase(r, home.NEWER_SCAN)["loadTaps"][0].pop("token"),
                        "a tap on scan names no tap token")

    def test_a_malformed_end_fails(self):
        self.fails_with(lambda r: self.phase(r)["tapTokens"]["ends"].append({"token": 1, "reason": "wave"}),
                        "a recorded end of a tap token is malformed")

    # Reports recorded before the tap token.

    def test_a_report_recorded_before_the_tap_token_is_judged_as_then(self):
        self.assertEqual(home.problems(untokened(home.green())), [])

    def test_a_report_recorded_before_the_tap_token_still_fails_as_then(self):
        reports = untokened(home.green())
        reports[0]["seeds"][0]["phases"][home.NEWER_SCAN]["loadTaps"][0]["end"] = "older"
        found = home.problems(reports)
        self.assertTrue(any("the scan row's tap loaded the 'older' end" in problem for problem in found), found)
        self.assertFalse(any("token" in problem for problem in found), found)

    def test_a_current_report_without_its_tokens_fails(self):
        reports = home.green()
        stripped = untokened(copy.deepcopy(reports))
        for seed, full in zip(stripped[0]["seeds"], reports[0]["seeds"]):
            seed["phases"].append(full["phases"][EXCEPTION])
            seed["phases"][-1].pop("tapTokens")
            seed["phases"][-1]["loadTaps"][0].pop("token")
            seed["plannedPhases"] = full["plannedPhases"]
        found = home.problems(stripped)
        self.assertTrue(any("expected the home replay's steps" in problem for problem in found), found)


if __name__ == "__main__":
    unittest.main()
