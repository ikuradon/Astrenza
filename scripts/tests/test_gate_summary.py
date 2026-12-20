"""The local gate's pull request summary (gate-summary.py) on the strict checker's fixture runs (run with
`make test-scripts`)."""
import contextlib
import importlib.util
import io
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
home_fixtures = load("home_fixtures", os.path.join(HERE, "test_strict_home.py"))


def write_run(directory, reports):
    for report in reports:
        if report["mode"] == "scenario":
            name = f"uitest-probe-{fixtures.IMPL}.json"
        else:
            name = f"uitest-restore-{fixtures.IMPL}-{report['seeds'][0]['seed']}.json"
        with open(os.path.join(directory, name), "w") as handle:
            json.dump(report, handle)


def render(reports, steps=(("candidate", 0), ("strict", 0)), logs=None, others=()):
    """The summary of a run with the candidate `reports` and `others`, reports of another step (probe)."""
    return render_with_late_pans(reports, steps, logs, others)[0]


def render_with_late_pans(reports, steps=(("candidate", 0), ("strict", 0)), logs=None, others=()):
    with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as other:
        write_run(directory, reports)
        for index, report in enumerate(others):
            with open(os.path.join(other, f"uitest-static-{index}.json"), "w") as handle:
                json.dump(report, handle)
        return summary_module.summary_and_late_pans(
            fixtures.IMPL, "1-2", directory, "abc123", "iPhone, iOS 27.3 simulator", list(steps), [other],
            log_directory=logs, rejudge=fixtures.report_module.swift_rejudge(fixtures.rejudge_path()))


def pan_index_of(attempt):
    return fixtures.pan_index(attempt)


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
        self.assertIn("Late pan begins (inconclusive, max 1): 0", text)
        self.assertTrue(text.rstrip().endswith("None."))

    def test_one_late_pan_begin_is_listed(self):
        text, failed = render_with_late_pans(fixtures.with_late_pan(fixtures.green()))
        self.assertFalse(failed)
        self.assertIn("--strict-candidate collection --seeds 1-2`): PASS", text)
        self.assertIn("Late pan begins (inconclusive, max 1): 1\n"
                      "- candidate: seed 1 step 6 [drag] attempt 1/2: pan began 7 frames late\n", text)
        self.assertNotIn("more than 1 late pan begin", text)

    def test_a_second_late_pan_begin_in_another_step_fails_the_run(self):
        """One in the candidate run (strict passes) and one the probe test's report states."""
        probe_test = fixtures.with_late_pan(fixtures.green())[0]
        text, failed = render_with_late_pans(fixtures.with_late_pan(fixtures.green()), others=[probe_test])
        self.assertTrue(failed)
        self.assertIn("--strict-candidate collection --seeds 1-2`): PASS", text)
        self.assertIn("Late pan begins (inconclusive, max 1): 2", text)
        self.assertIn("- uitest-static-0.json: seed 1 step 6 [drag] attempt 1/2: pan began 7 frames late", text)
        self.assertIn("- **FAIL**: more than 1 late pan begin in the run", text)

    def test_probe_report_late_pans_are_re_derived(self):
        """Finding 7 (gatepan-r1): the probe tests' late pans meet the same rules, or the run fails."""
        def logged(attempt, seed):
            seed["appliedMutations"].append({"batch": 7, "frame": attempt["samples"][2]["frame"], "step": 6,
                                             "sample": 2, "inserted": [], "removed": [], "heightChanges": {},
                                             "scroll": 0, "requests": []})
        probe_test = fixtures.with_late_pan(fixtures.green(), change=logged)[0]
        text, failed = render_with_late_pans(fixtures.green(), others=[probe_test])
        self.assertTrue(failed)
        self.assertIn("- **FAIL**: uitest-static-0.json: seed 1 step 6 [drag] attempt 1/2: late pan begin (7 frames) "
                      "does not qualify: the workload log applied batches [7]", text)
        def stripped(attempt, _):
            attempt.pop("samples")
        probe_test = fixtures.with_late_pan(fixtures.green(), change=stripped)[0]
        text, failed = render_with_late_pans(fixtures.green(), others=[probe_test])
        self.assertTrue(failed)
        self.assertIn("- **FAIL**: uitest-static-0.json: seed 1 step 6 [drag] attempt 1/2: states a late pan begin, "
                      "but its dump shows none", text)
        # A failure shaped like a late pan that no one states is a failure, not a late pan; repeated, it fails the
        # run as a repeated failure.
        def failure(attempt, _):
            attempt["inconclusive"] = []
            attempt["samples"][pan_index_of(attempt) - 2]["batchApplied"] = True
        probe_test = fixtures.with_late_pan(fixtures.green(), change=failure)[0]
        text, failed = render_with_late_pans(fixtures.green(), others=[probe_test])
        self.assertIn("Late pan begins (inconclusive, max 1): 0", text)
        self.assertTrue(failed, text)
        self.assertIn("- **FAIL**: uitest-static-0.json: seed 1 step 6 [drag] attempt 1 of 2 judged again from its "
                      "samples: failed", text)

    def test_probe_tests_follow_the_retry_rule(self):
        """The probe tests' reports (the fault-matrix controls') are checked against the retry rule and counted."""
        probe_test = json.loads(json.dumps(fixtures.green()[0]))
        text, failed = render_with_late_pans(fixtures.green(), others=[probe_test])
        self.assertFalse(failed, text)
        self.assertIn("Probe tests' drags and flings: Inconclusive attempts: 0 with a touch gap (not counted), 0 "
                      "other; at most 1 attempts at one step.", text)
        attempt = fixtures.late_attempt()
        attempt["status"] = "failed"
        probe_test["seeds"][0]["phases"][attempt["stepIndex"]]["attempts"] = [attempt]
        text, failed = render_with_late_pans(fixtures.green(), others=[probe_test])
        self.assertTrue(failed, text)
        self.assertIn("- **FAIL**: uitest-static-0.json: seed 1 step 6 [drag] attempt 2 of 2 breaks the retry rule "
                      "after ['failed']", text)
        self.assertIn("at most 2 attempts at one step.", text)

    def test_a_probe_test_that_repeated_a_failure_fails_the_run(self):
        """A fault control's earlier attempt reports inconclusive, but the re-judge fails it (a jump of the whole list
        20 samples after the lift); its final failure is the control's own verdict."""
        jumped = fixtures.shift_rows(fixtures.recorded_release(), {20: 2.0}, "whole")
        probe_test = fixtures.probe_with_attempts(
            fixtures.reported(jumped, "failed"), [fixtures.reported(jumped, "inconclusive", [fixtures.OTHER_REASON])])
        text, failed = render_with_late_pans(fixtures.green(), others=[probe_test])
        self.assertTrue(failed, text)
        self.assertIn("- **FAIL**: uitest-static-0.json: seed 15 step 7 [fling] attempt 1 of 2 judged again from its "
                      "samples: failed", text)
        repeated = fixtures.reported(fixtures.recorded_release(), "inconclusive", [fixtures.OTHER_REASON])
        control = fixtures.probe_with_attempts(fixtures.reported(jumped, "failed"), [repeated])
        text, failed = render_with_late_pans(fixtures.green(), others=[control])
        self.assertFalse(failed, text)

    def test_a_probe_test_whose_flings_share_a_step_fails_the_run(self):
        """A repeated failure followed by a clean fling with the same step index: neither has a verdict of its own."""
        report = fixtures.ProbeRetryTests().shared_step(7)
        text, failed = render_with_late_pans(fixtures.green(), others=[report])
        self.assertTrue(failed, text)
        self.assertIn("- **FAIL**: uitest-static-0.json: seed 15 step 7 [fling] attempt 1 of 2 has no verdict of its "
                      "own", text)

    def test_probe_tests_without_dumped_samples_follow_the_retry_rule(self):
        """A probe test that dumps no samples (the negative control): the re-judge cannot judge its attempts, so a
        touch gap is the one the report lists, and the retry rule holds as with samples."""
        def control(statuses):
            report = json.loads(json.dumps(fixtures.green()[0]))
            for seed in report["seeds"]:
                for phase in seed["phases"]:
                    phase.pop("samples", None)
            fling = report["seeds"][0]["phases"][7]
            self.assertEqual(fling["kind"], "fling")
            def attempt(status):
                reasons = {"gap": [fixtures.GAP_REASON], "other": [fixtures.OTHER_REASON]}.get(status, [])
                return dict({key: value for key, value in fling.items() if key != "attempts"},
                            status="inconclusive" if reasons else status, inconclusive=reasons)
            fling.update(attempt(statuses[-1]), attempts=[attempt(status) for status in statuses[:-1]])
            return report
        for statuses in (["gap", "gap", "gap", "failed"], ["other", "gap", "other", "failed"],
                         ["gap", "other", "gap", "other", "gap", "failed"]):
            with self.subTest(statuses=statuses):
                text, failed = render_with_late_pans(fixtures.green(), others=[control(statuses)])
                self.assertFalse(failed, text)
                self.assertNotIn("breaks the retry rule", text)
        text, _ = render_with_late_pans(fixtures.green(), others=[control(["gap", "gap", "gap", "failed"])])
        self.assertIn("Probe tests' drags and flings: Inconclusive attempts: 3 with a touch gap (not counted), 0 "
                      "other; at most 4 attempts at one step.", text)
        for statuses, attempt in ((["gap"] * 6 + ["failed"], 7), (["gap", "gap", "gap", "failed", "failed"], 5),
                                  (["other", "gap", "other", "other", "failed"], 5)):
            with self.subTest(statuses=statuses):
                text, failed = render_with_late_pans(fixtures.green(), others=[control(statuses)])
                self.assertTrue(failed, text)
                self.assertIn(f"- **FAIL**: uitest-static-0.json: seed 1 step 7 [fling] attempt {attempt} of "
                              f"{len(statuses)} breaks the retry rule", text)

    def test_main_exits_non_zero_above_the_cap(self):
        with tempfile.TemporaryDirectory() as candidate, tempfile.TemporaryDirectory() as other:
            write_run(candidate, fixtures.with_late_pan(fixtures.green()))
            arguments = ["--seeds", "1-2", "--candidate", candidate, "--rejudge", fixtures.rejudge_path()]
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(summary_module.main(arguments + ["--reports", other]), 0)
            with open(os.path.join(other, "uitest-static.json"), "w") as handle:
                json.dump(fixtures.with_late_pan(fixtures.green())[0], handle)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(summary_module.main(arguments + ["--reports", other]), 1)
            self.assertIn("Late pan begins (inconclusive, max 1): 2", output.getvalue())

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

    def render_modes(self, candidate, home, rejudge=None):
        """The summary of a run with the synthetic candidate's reports and the home replay's report (either None)."""
        with tempfile.TemporaryDirectory() as root:
            candidate_directory = home_directory = None
            if candidate is not None:
                candidate_directory = os.path.join(root, "candidate")
                os.mkdir(candidate_directory)
                write_run(candidate_directory, candidate)
            if home is not None:
                home_directory = os.path.join(root, "home")
                os.mkdir(home_directory)
                with open(os.path.join(home_directory, "uitest-home-replay.json"), "w") as handle:
                    json.dump(home[0], handle)
            return summary_module.summary_and_late_pans(
                fixtures.IMPL, "1-2", candidate_directory, "abc123", "iPhone, iOS 27.3 simulator",
                [("home", 0), ("home-strict", 0)], [], rejudge=rejudge or fixtures.report_module.swift_rejudge(
                    fixtures.rejudge_path()), home_directory=home_directory)

    def test_real_data_mode_alone(self):
        text, failed = self.render_modes(None, home_fixtures.green())
        self.assertFalse(failed)
        self.assertIn("- Modes: real data", text)
        self.assertNotIn("--strict-candidate", text)
        self.assertIn("(`spike-report.py --strict-home --seeds 1-2`): PASS", text)
        self.assertIn("| 1 | pass | 0.200 | 0 | 27/27 | 3 | 1 | 1 | 5 | 1 | 1 | 3 (2) | 0.000 |", text)
        self.assertIn("| 3 | fling | 0.200 | 2 | 0 | 0 | 0 |", text)
        self.assertIn("Late pan begins (inconclusive, max 1): 0", text)

    def test_both_modes(self):
        text, failed = self.render_modes(fixtures.green(), home_fixtures.green())
        self.assertFalse(failed)
        self.assertIn("- Modes: synthetic and real data", text)
        self.assertIn("--strict-candidate collection --seeds 1-2`): PASS", text)
        self.assertIn("(`spike-report.py --strict-home --seeds 1-2`): PASS", text)
        self.assertIn("### Real-data mode (home replay)", text)

    def test_failed_real_data_mode(self):
        home = home_fixtures.green()
        home[0]["seeds"][1]["home"]["heldReleased"] = 0
        text, _ = self.render_modes(fixtures.green(), home)
        self.assertIn("(`spike-report.py --strict-home --seeds 1-2`): **FAIL**", text)
        self.assertIn("- seed 2 applied no heldReleased", text)

    def test_late_pan_begins_count_over_both_modes(self):
        text, failed = self.render_modes(fixtures.with_late_pan(fixtures.green()), home_fixtures.green())
        self.assertFalse(failed, text)
        self.assertIn("Late pan begins (inconclusive, max 1): 1", text)
        self.assertIn("- candidate: seed 1 step 6 [drag] attempt 1/2: pan began 7 frames late", text)

    def home_with_late_pan(self):
        """The home replay's fixture with the late interaction as an earlier attempt of seed 1's drag."""
        home = home_fixtures.green()
        attempt = fixtures.late_attempt()
        attempt["stepIndex"] = home_fixtures.DRAG
        home[0]["seeds"][0]["phases"][home_fixtures.DRAG]["attempts"] = [attempt]
        return home

    def test_a_home_late_pan_begin_is_labelled_home(self):
        text, failed = self.render_modes(None, self.home_with_late_pan())
        self.assertFalse(failed, text)
        self.assertIn("Late pan begins (inconclusive, max 1): 1", text)
        self.assertIn("- home: seed 1 step 1 [drag] attempt 1/2: pan began 7 frames late", text)
        self.assertNotIn("- candidate:", text)

    def test_late_pan_begins_of_both_modes_keep_their_labels_and_fail_over_the_cap(self):
        text, failed = self.render_modes(fixtures.with_late_pan(fixtures.green()), self.home_with_late_pan())
        self.assertTrue(failed, text)
        self.assertIn("- candidate: seed 1 step 6 [drag]", text)
        self.assertIn("- home: seed 1 step 1 [drag]", text)

    def test_each_mode_prints_its_lift_delivery_and_old_reports_summarise(self):
        candidate = fixtures.green()
        fixtures.with_lift_delivery(candidate[0], [(2.0, True), (6.0, False)])
        text, failed = self.render_modes(candidate, home_fixtures.green())
        self.assertFalse(failed, text)
        self.assertEqual(text.count("Lift delivery (recorded only, no rule reads it): "), 2, text)
        self.assertIn("- pan ended minus the lift update's model time (2 flings): min 2.0 ms, median 4.0 ms, p99 6.0 "
                      "ms, max 6.0 ms", text)
        self.assertIn("- not yet decelerating at the lift update's first callback: 1 of 2 recorded", text)
        self.assertIn("- pan ended minus the lift update's model time: not recorded", text)
        self.assertIn("--strict-candidate collection --seeds 1-2`): PASS", text)
        self.assertIn("(`spike-report.py --strict-home --seeds 1-2`): PASS", text)

    def test_the_lift_delivery_changes_no_line_but_its_own(self):
        without, _ = self.render_modes(fixtures.green(), home_fixtures.green())
        candidate = fixtures.green()
        fixtures.with_lift_delivery(candidate[0], [(2.0, True), (6.0, False)])
        home = home_fixtures.green()
        fixtures.with_lift_delivery(home[0], [(3.0, True), (4.0, True)])
        with_fields, _ = self.render_modes(candidate, home)
        changed = [line for line in set(without.splitlines()) ^ set(with_fields.splitlines())]
        self.assertTrue(changed)
        self.assertTrue(all(line.startswith(("- pan ended minus", "- not yet decelerating", "- decelerating at"))
                            for line in changed), changed)

    def test_a_malformed_fling_keeps_the_summary_and_its_verdict(self):
        candidate = fixtures.green()
        candidate[0]["seeds"][0]["phases"][7]["gesture"] = "not an object"
        home = home_fixtures.green()
        fling = home[0]["seeds"][1]["phases"][home_fixtures.FLING]
        fling["samples"][fling["liftIndex"]] = 5
        # The summary's own module's re-judge: its error class is the one the strict checker catches.
        rejudge = summary_module.spike_report.swift_rejudge(fixtures.rejudge_path())
        text, failed = self.render_modes(candidate, home, rejudge)
        self.assertFalse(failed, text)
        self.assertEqual(text.count("Lift delivery (recorded only, no rule reads it): 2 flings"), 2, text)
        self.assertIn("--strict-candidate collection --seeds 1-2`): **FAIL**", text)
        self.assertIn("(`spike-report.py --strict-home --seeds 1-2`): **FAIL**", text)
        self.assertTrue(text.rstrip().endswith("None."), text)

    def test_main_needs_a_mode(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            summary_module.main(["--seeds", "1-2", "--rejudge", fixtures.rejudge_path()])

    def test_destination(self):
        devices = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-3": [
            {"udid": "ABC", "name": "my simulator",
             "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"}]}}
        describe = summary_module.describe_destination
        self.assertEqual(describe("platform=iOS Simulator,id=ABC", devices), "iPhone 17 Pro, iOS 27.3 simulator")
        self.assertEqual(describe("platform=iOS Simulator,name=iPhone 17,OS=26.5", None),
                         "iPhone 17, iOS 26.5 simulator")

    def test_two_simulators_name_both_devices_and_their_steps_and_keep_the_verdict(self):
        devices = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
            {"udid": "AAA", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"},
            {"udid": "BBB", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"}]}}
        with tempfile.TemporaryDirectory() as candidate, tempfile.TemporaryDirectory() as other, \
                tempfile.TemporaryDirectory() as files:
            write_run(candidate, fixtures.with_late_pan(fixtures.green()))
            with open(os.path.join(other, "uitest-static.json"), "w") as handle:
                json.dump(fixtures.with_late_pan(fixtures.green())[0], handle)
            devices_path = os.path.join(files, "devices.json")
            with open(devices_path, "w") as handle:
                json.dump(devices, handle)
            steps_path = os.path.join(files, "steps.tsv")
            with open(steps_path, "w") as handle:
                handle.write("candidate\t0\nstrict\t1\nprobe\t0\nsoak\t0\n")
            arguments = ["--seeds", "1-2", "--candidate", candidate, "--reports", other, "--steps", steps_path,
                         "--destination", "platform=iOS Simulator,id=AAA", "--devices", devices_path,
                         "--rejudge", fixtures.rejudge_path()]
            outputs = {}
            for name, extra in (("one", []), ("two", ["--destination-b", "platform=iOS Simulator,id=BBB",
                                                      "--lane-a", "probe,soak", "--lane-b", "candidate,strict"])):
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    outputs[name] = (summary_module.main(arguments + extra), output.getvalue())
        (one_code, one), (two_code, two) = outputs["one"], outputs["two"]
        self.assertEqual(one_code, 1, one)
        self.assertEqual(two_code, one_code)
        self.assertIn("- Device: iPhone 17, iOS 26.5 simulator\n", one)
        self.assertNotIn("- Device: ", two)
        lane_lines = ["- Devices: two simulators, the steps split between them; the app built once for testing, then "
                      "tested on both without building",
                      "  - A: iPhone 17, iOS 26.5 simulator: probe, soak",
                      "  - B: iPhone 17 Pro, iOS 26.5 simulator: candidate, strict"]
        self.assertIn("\n".join(lane_lines) + "\n", two)
        self.assertEqual(two.replace("\n".join(lane_lines), "- Device: iPhone 17, iOS 26.5 simulator"), one)


if __name__ == "__main__":
    unittest.main()
