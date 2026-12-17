"""The local gate script (gate-local.sh) passes the growth-during-momentum measurement to the test runner only when
asked through GATE_GROWTH_DURING_MOMENTUM, and then marks the summary; on one simulator it runs the same commands and
writes the same files as before the second simulator was added; with DESTINATION_B it builds once and splits the steps
over two lanes that run at the same time (run with `make test-scripts`). A stub make records what each step receives,
and stub swift and xcrun fail at once or answer with fixed devices; no test runs and nothing is built."""
import contextlib
import os
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)
MARK = "Measurement, not a gate"

STUB_MAKE = """#!/bin/sh
{
  printf 'args:'
  for argument in "$@"; do printf ' %s' "$argument"; done
  printf '\\nenv: %s\\n' "${TIMELINE_GROWTH_DURING_MOMENTUM-unset}"
} >>"$STUB_LOG"
"""

FAIL = "#!/bin/sh\nexit 1\n"


def executable(path, text):
    with open(path, "w") as handle:
        handle.write(text)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)


class GateLocalGrowthMeasurementTests(unittest.TestCase):
    def run_gate(self, **environment):
        with tempfile.TemporaryDirectory() as directory:
            stub = os.path.join(directory, "make")
            executable(stub, STUB_MAKE)
            for tool in ("swift", "xcrun"):
                executable(os.path.join(directory, tool), FAIL)
            log = os.path.join(directory, "make.log")
            env = {key: value for key, value in os.environ.items()
                   if not key.startswith(("TIMELINE_", "GATE_", "TEST_RUNNER_"))}
            env.update(DESTINATION="platform=fixture", GATE_MODE="both", SEEDS="1", MAKE=stub, STUB_LOG=log,
                       PATH=directory + os.pathsep + os.environ.get("PATH", ""),
                       GATE_DIR=os.path.join(directory, "gate"), **environment)
            subprocess.run(["bash", os.path.join(ROOT, "scripts", "gate-local.sh")], env=env, cwd=ROOT,
                           capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
            with open(log) as handle:
                calls = handle.read()
            with open(os.path.join(directory, "gate", "summary.md")) as handle:
                summary = handle.read()
        return calls, summary

    def test_an_exported_runner_variable_does_not_reach_a_normal_gate(self):
        calls, summary = self.run_gate(TIMELINE_GROWTH_DURING_MOMENTUM="1")
        self.assertIn("args: test-app", calls)
        self.assertNotIn("TIMELINE_GROWTH_DURING_MOMENTUM", calls.replace("env: unset", ""))
        self.assertNotIn("env: 1", calls)
        self.assertNotIn(MARK, summary)

    def test_the_measurement_reaches_every_step_and_marks_the_summary(self):
        calls, summary = self.run_gate(GATE_GROWTH_DURING_MOMENTUM="1")
        steps = [line for line in calls.splitlines() if line.startswith("args: test-app")]
        self.assertEqual(len(steps), 4, "candidate, probe, home and soak")
        for step in steps:
            self.assertIn("TIMELINE_GROWTH_DURING_MOMENTUM=1", step)
        self.assertTrue(summary.startswith(f"**{MARK}"))


# Records each call's arguments (separated by the unit separator) and its TEST_ACTION from the environment, as one line
# written at once under a lock, since the two lanes' calls run at the same time. Fails the step whose TEST_ONLY is in
# STUB_FAIL, and the build when STUB_FAIL_BUILD is set. With STUB_BARRIER, the candidate and probe steps each wait for
# the other to start (at a generous cap), so they pass only when both lanes run at once. A call whose TEST_ONLY (or
# TEST_ACTION, for the build) is in STUB_HOLD writes its own and its parent's process ids to STUB_HOLD_DIR/<word> and
# waits there for STUB_HOLD_DIR/release (at a generous cap). A call whose TEST_ONLY is in STUB_KILL_LANE kills its lane.
STUB_RECORDING_MAKE = """#!/bin/sh
record=$(for argument in "$@"; do printf '%s\\037' "$argument"; done)
record="${record}env-TEST_ACTION=${TEST_ACTION-unset}"
count=0
until mkdir "$STUB_LOG.lock" 2>/dev/null; do
  count=$((count + 1))
  [ "$count" -gt 3000 ] && exit 8
  sleep 0.01
done
printf '%s\\n' "$record" >>"$STUB_LOG"
rmdir "$STUB_LOG.lock"
for held in $STUB_HOLD; do
  case " $* " in
  *" TEST_ONLY=$held "* | *" TEST_ACTION=$held"*)
    name=$(echo "$held" | tr '/' '-')
    echo "$$ $PPID" >"$STUB_HOLD_DIR/$name.tmp" && mv "$STUB_HOLD_DIR/$name.tmp" "$STUB_HOLD_DIR/$name"
    count=0
    while [ ! -e "$STUB_HOLD_DIR/release" ]; do
      count=$((count + 1))
      [ "$count" -gt 300 ] && exit 7
      sleep 0.1
    done
    ;;
  esac
done
for killed in $STUB_KILL_LANE; do
  case " $* " in *" TEST_ONLY=$killed "*) kill -KILL "$PPID"; exit 0 ;; esac
done
case " $* " in
*" TEST_ACTION=build-for-testing"*) [ -n "$STUB_FAIL_BUILD" ] && exit 4 ;;
esac
if [ -n "$STUB_BARRIER" ]; then
  case " $* " in
  *"TEST_ONLY=AstrenzaUITests/TimelineCandidateUITests "*) mine=candidate other=probe ;;
  *"TEST_ONLY=AstrenzaUITests/TimelineProbeUITests "*) mine=probe other=candidate ;;
  *) mine= ;;
  esac
  if [ -n "$mine" ]; then
    : >"$STUB_BARRIER/$mine"
    count=0
    while [ ! -e "$STUB_BARRIER/$other" ]; do
      count=$((count + 1))
      [ "$count" -gt 300 ] && exit 9
      sleep 0.1
    done
  fi
fi
for failing in $STUB_FAIL; do
  case " $* " in *" TEST_ONLY=$failing "*) exit 3 ;; esac
done
exit 0
"""

DEVICES = ('{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":['
           '{"udid":"AAA","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"},'
           '{"udid":"BBB","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"}]}}')

# `simctl list` prints the two simulators; `simctl get_app_container <id>` prints the id's folder under
# STUB_CONTAINERS when there is one.
STUB_XCRUN = """#!/bin/sh
if [ "$2" = list ]; then
  echo '%s'
  exit 0
fi
if [ "$2" = get_app_container ] && [ -d "$STUB_CONTAINERS/$3" ]; then
  echo "$STUB_CONTAINERS/$3"
  exit 0
fi
exit 1
""" % DEVICES

# The strict checkers pass (they are tested on their own) and every other python3 call runs the real one, so a gate
# whose steps all pass exits 0.
STUB_PYTHON = """#!/bin/sh
case "$1" in
scripts/spike-report.py) exit 0 ;;
esac
exec "%s" "$@"
""" % sys.executable

A = "platform=iOS Simulator,id=AAA"
B = "platform=iOS Simulator,id=BBB"
TEST_CLASS = {
    "candidate": "AstrenzaUITests/TimelineCandidateUITests",
    "probe": "AstrenzaUITests/TimelineProbeUITests",
    "home": "AstrenzaUITests/HomeReplayUITests",
    "soak": "AstrenzaUITests/TimelineSmoothnessUITests",
}
STEPS = {
    "both": ["candidate", "strict", "probe", "home", "home-strict", "soak"],
    "synthetic": ["candidate", "strict", "probe", "soak"],
    "real": ["home", "home-strict", "soak"],
}
LANE_A = ["probe", "soak"]


def wait_until(condition, cap=30):
    """Polls `condition` until it holds; False after the generous cap (a hang, not a timing judgement)."""
    deadline = time.monotonic() + cap
    while not condition():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.05)
    return True


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def clean_up(gate_process, hold_directory):
    """Kills whatever is left of the gate's process group, reaps the gate and releases every held call."""
    # Not only ProcessLookupError: once the gate has ended, its group can still hold children that have exited but
    # are not yet reaped, and macOS answers a signal to such a group with EPERM, not ESRCH. Nothing in the group is
    # left to stop then, and a cleanup error would fail a test that passed.
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(gate_process.pid, signal.SIGKILL)
    gate_process.wait()
    with open(os.path.join(hold_directory, "release"), "w"):
        pass


class GateRun:
    def __init__(self, code, stdout, stderr, calls, files, steps, summary, diagnostics, gate):
        self.code, self.stdout, self.stderr, self.calls = code, stdout, stderr, calls
        self.files, self.steps, self.summary, self.diagnostics, self.gate = files, steps, summary, diagnostics, gate

    def step_calls(self):
        """The test steps' calls by step name, each (arguments, TEST_ACTION from the environment)."""
        by_class = {test_class: name for name, test_class in TEST_CLASS.items()}
        found = {}
        for arguments, environment in self.calls:
            for argument in arguments:
                if argument.startswith("TEST_ONLY="):
                    found[by_class[argument.partition("=")[2]]] = (arguments, environment)
        return found


class GateLocalDestinationTests(unittest.TestCase):
    def run_gate(self, mode="both", destination=A, destination_b=None, fail=(), fail_build=False, barrier=False,
                 hold=(), interrupt=None, kill_lane=(), **environment):
        """`hold`: TEST_ONLY classes (or `build-for-testing`) whose calls wait until released; `interrupt`, a signal
        and whether it goes to the gate's process group (as Ctrl-C) or the gate alone, sent once every held call
        waits; the gate runs in a session of its own. The held calls' process ids and their lanes' are kept in
        `held`."""
        with tempfile.TemporaryDirectory() as directory:
            make = os.path.join(directory, "make")
            executable(make, STUB_RECORDING_MAKE)
            executable(os.path.join(directory, "swift"), FAIL)
            executable(os.path.join(directory, "xcrun"), STUB_XCRUN)
            executable(os.path.join(directory, "python3"), STUB_PYTHON)
            containers = os.path.join(directory, "containers")
            for udid in ("AAA", "BBB"):
                os.makedirs(os.path.join(containers, udid, "Documents"))
                with open(os.path.join(containers, udid, "Documents", "collection-diagnostics.json"), "w") as handle:
                    handle.write(udid)
            barrier_directory = os.path.join(directory, "barrier")
            os.makedirs(barrier_directory)
            log = os.path.join(directory, "make.log")
            gate = os.path.join(directory, "gate")
            env = {key: value for key, value in os.environ.items()
                   if not key.startswith(("TIMELINE_", "GATE_", "TEST_RUNNER_", "DESTINATION", "TEST_ACTION",
                                          "DERIVED_DATA", "STUB_"))}
            env.update(DESTINATION=destination, GATE_MODE=mode, SEEDS="1", MAKE=make, STUB_LOG=log,
                       STUB_CONTAINERS=containers, STUB_FAIL=" ".join(TEST_CLASS[step] for step in fail),
                       PATH=directory + os.pathsep + os.environ.get("PATH", ""), GATE_DIR=gate, **environment)
            if destination_b is not None:
                env["DESTINATION_B"] = destination_b
            if fail_build:
                env["STUB_FAIL_BUILD"] = "1"
            if barrier:
                env["STUB_BARRIER"] = barrier_directory
            hold_directory = os.path.join(directory, "hold")
            os.makedirs(hold_directory)
            env.update(STUB_HOLD=" ".join(hold), STUB_HOLD_DIR=hold_directory, STUB_KILL_LANE=" ".join(kill_lane))
            held = {}
            with open(os.path.join(directory, "stdout"), "w+") as stdout, \
                    open(os.path.join(directory, "stderr"), "w+") as stderr:
                gate_process = subprocess.Popen(["bash", os.path.join(ROOT, "scripts", "gate-local.sh")], env=env,
                                                cwd=ROOT, stdout=stdout, stderr=stderr, stdin=subprocess.DEVNULL,
                                                start_new_session=True)
                try:
                    if interrupt:
                        names = [word.replace("/", "-") for word in hold]
                        paths = [os.path.join(hold_directory, name) for name in names]
                        self.assertTrue(wait_until(lambda: all(os.path.exists(path) for path in paths)),
                                        "every held call started")
                        for name, path in zip(names, paths):
                            with open(path) as handle:
                                held[name] = [int(value) for value in handle.read().split()]
                        number, to_group = interrupt
                        if to_group:
                            os.killpg(gate_process.pid, number)
                        else:
                            os.kill(gate_process.pid, number)
                    returncode = gate_process.wait(timeout=120)
                    # Before the release: a held call or its lane that outlived the gate would go on from here.
                    survivors = [pid for pids in held.values() for pid in pids
                                 if not wait_until(lambda pid=pid: not alive(pid), cap=10)]
                finally:
                    clean_up(gate_process, hold_directory)
                stdout.seek(0)
                stderr.seek(0)
                result = subprocess.CompletedProcess(gate_process.args, returncode, stdout.read(), stderr.read())
            calls = []
            if os.path.exists(log):
                with open(log) as handle:
                    for line in handle.read().splitlines():
                        *arguments, environment_part = line.split("\x1f")
                        calls.append((arguments, environment_part.partition("=")[2]))
            files = []
            for folder, _, names in os.walk(gate):
                relative = os.path.relpath(folder, gate)
                files += [os.path.normpath(os.path.join(relative, name)) for name in names]
            steps = summary = None
            if os.path.exists(os.path.join(gate, "steps.tsv")):
                with open(os.path.join(gate, "steps.tsv")) as handle:
                    steps = [tuple(line.split("\t")) for line in handle.read().splitlines()]
            if os.path.exists(os.path.join(gate, "summary.md")):
                with open(os.path.join(gate, "summary.md")) as handle:
                    summary = handle.read()
            diagnostics = {}
            for name in sorted(files):
                if name.startswith("diagnostics"):
                    with open(os.path.join(gate, name)) as handle:
                        diagnostics[name] = handle.read()
        run = GateRun(result.returncode, result.stdout, result.stderr, calls, sorted(files), steps, summary,
                      diagnostics, gate)
        run.held, run.survivors = held, survivors
        return run

    def expected_test_call(self, run, name, destination, action=None):
        arguments = [run.gate.rpartition("/")[0] + "/make", "test-app", f"DESTINATION={destination}",
                     f"TEST_ONLY={TEST_CLASS[name]}", "TIMELINE_IMPL=collection", f"PROBE_REPORT_DIR={run.gate}/{name}",
                     f"RESULT_BUNDLE={run.gate}/{name}.xcresult"]
        if action:
            arguments.append(f"TEST_ACTION={action}")
        if name in ("candidate", "home"):
            arguments.append("TIMELINE_SEEDS=1")
        return arguments[1:]

    # One simulator: the commands, their order and the files are those of the gate before DESTINATION_B.

    def test_one_simulator_runs_the_same_commands_and_writes_the_same_files(self):
        run = self.run_gate(TEST_ACTION="build-for-testing")
        self.assertEqual(run.code, 0, run.stdout + run.stderr)
        self.assertEqual([arguments for arguments, _ in run.calls],
                         [self.expected_test_call(run, name, A) for name in ("candidate", "probe", "home", "soak")])
        self.assertEqual({environment for _, environment in run.calls}, {"unset"},
                         "an exported TEST_ACTION does not reach the steps")
        self.assertEqual(run.steps, [(name, "0") for name in STEPS["both"]])
        self.assertEqual(run.files, sorted([
            "devices.json", "steps.tsv", "summary.md", "diagnostics/collection-diagnostics.json",
            "logs/candidate.log", "logs/strict.log", "logs/probe.log", "logs/home.log", "logs/home-strict.log",
            "logs/soak.log"]))
        self.assertEqual(run.diagnostics, {"diagnostics/collection-diagnostics.json": "AAA"})
        announced = [line for line in run.stdout.splitlines() if line.startswith("== ") and ": exit " not in line]
        self.assertEqual(announced[0], f"== candidate: {run.gate.rpartition('/')[0]}/make "
                                       + " ".join(self.expected_test_call(run, "candidate", A)))
        self.assertEqual(announced[1], f"== strict: python3 scripts/spike-report.py --strict-candidate collection "
                                       f"--seeds 1 {run.gate}/candidate/uitest-probe-collection.json")
        self.assertEqual(announced[4], f"== home-strict: python3 scripts/spike-report.py --strict-home --seeds 1 "
                                       f"{run.gate}/home/uitest-home-replay.json")
        self.assertIn("- Device: iPhone 17, iOS 26.5 simulator\n", run.summary)
        self.assertNotIn("Devices:", run.summary)

    def test_one_simulator_runs_the_steps_of_each_mode_in_order(self):
        for mode in ("synthetic", "real"):
            with self.subTest(mode=mode):
                run = self.run_gate(mode=mode)
                self.assertEqual(run.code, 0, run.stdout + run.stderr)
                self.assertEqual(run.steps, [(name, "0") for name in STEPS[mode]])
                self.assertEqual([arguments for arguments, _ in run.calls],
                                 [self.expected_test_call(run, name, A) for name in STEPS[mode] if name in TEST_CLASS])

    # Two simulators.

    def test_two_simulators_build_once_then_test_each_step_on_its_lane_without_building(self):
        for mode in ("both", "synthetic", "real"):
            with self.subTest(mode=mode):
                run = self.run_gate(mode=mode, destination_b=B, barrier=mode != "real")
                self.assertEqual(run.code, 0, run.stdout + run.stderr)
                self.assertEqual(run.calls[0], (["test-app", f"DESTINATION={A}", "TEST_ACTION=build-for-testing"],
                                                "unset"))
                builds = [call for call in run.calls if any(argument.startswith("TEST_ACTION=build")
                                                            for argument in call[0])]
                self.assertEqual(len(builds), 1)
                tests = run.step_calls()
                expected = [name for name in STEPS[mode] if name in TEST_CLASS]
                self.assertEqual(sorted(tests), sorted(expected))
                self.assertEqual(len(run.calls), 1 + len(expected))
                for name in expected:
                    destination = A if name in LANE_A else B
                    self.assertEqual(tests[name][0],
                                     self.expected_test_call(run, name, destination, "test-without-building"))
                self.assertEqual(run.steps, [(name, "0") for name in STEPS[mode]], "steps.tsv in the old order")
                lanes = [line for line in run.summary.splitlines() if line.startswith("  - ")]
                self.assertEqual(lanes, [
                    "  - A: iPhone 17, iOS 26.5 simulator: "
                    + ", ".join(name for name in STEPS[mode] if name in LANE_A),
                    "  - B: iPhone 17 Pro, iOS 26.5 simulator: "
                    + ", ".join(name for name in STEPS[mode] if name not in LANE_A)])
                self.assertEqual(run.diagnostics, {"diagnostics/A/collection-diagnostics.json": "AAA",
                                                   "diagnostics/B/collection-diagnostics.json": "BBB"})
                self.assertEqual(sorted(name for name in run.files if not name.startswith("logs/")), sorted([
                    "devices.json", "steps.tsv", "summary.md", "diagnostics/A/collection-diagnostics.json",
                    "diagnostics/B/collection-diagnostics.json"]))
                self.assertIn("logs/build-for-testing.log", run.files)

    def test_a_failing_step_in_one_lane_stops_neither_lane_and_fails_the_gate(self):
        for failing in ("probe", "candidate"):
            with self.subTest(failing=failing):
                run = self.run_gate(destination_b=B, fail=[failing], barrier=True)
                self.assertEqual(run.code, 1, run.stdout + run.stderr)
                self.assertEqual(sorted(run.step_calls()), sorted(TEST_CLASS))
                self.assertEqual(run.steps, [(name, "3" if name == failing else "0") for name in STEPS["both"]])
                self.assertIn(f"| {failing} | **FAIL** (exit 3) |", run.summary)

    def test_a_failed_build_runs_no_step_and_fails_the_gate(self):
        run = self.run_gate(destination_b=B, fail_build=True)
        self.assertNotEqual(run.code, 0)
        self.assertEqual(len(run.calls), 1)
        self.assertIn("TEST_ACTION=build-for-testing", run.calls[0][0])
        self.assertIn("build-for-testing: exit 4; no step ran", run.stderr)
        self.assertEqual(run.steps, [])
        self.assertIsNone(run.summary)

    def test_an_interrupt_stops_both_lanes_inside_their_steps_and_no_later_step_starts(self):
        for number, to_group in ((signal.SIGINT, True), (signal.SIGTERM, False)):
            with self.subTest(signal=number.name, to_group=to_group):
                run = self.run_gate(destination_b=B, hold=[TEST_CLASS["candidate"], TEST_CLASS["probe"]],
                                    interrupt=(number, to_group))
                self.assertEqual(run.code, 128 + number, run.stdout + run.stderr)
                self.assertIn("interrupted", run.stderr)
                lanes = {pids[1] for pids in run.held.values()}
                self.assertEqual(len(lanes), 2, "each held step runs in its own lane")
                self.assertEqual(run.survivors, [], "the held steps and their lanes end with the gate")
                self.assertEqual(sorted(run.step_calls()), ["candidate", "probe"], "no later step started")
                self.assertEqual(len(run.calls), 3)
                self.assertIsNone(run.summary)

    def test_an_interrupt_during_the_build_stops_it_and_runs_no_step(self):
        run = self.run_gate(destination_b=B, hold=["build-for-testing"], interrupt=(signal.SIGINT, True))
        self.assertEqual(run.code, 130, run.stdout + run.stderr)
        self.assertIn("interrupted", run.stderr)
        self.assertEqual(run.survivors, [])
        self.assertEqual(len(run.calls), 1)
        self.assertIsNone(run.summary)

    def test_a_lane_that_ends_without_results_fails_its_steps_in_the_summary(self):
        run = self.run_gate(destination_b=B, kill_lane=[TEST_CLASS["probe"]])
        self.assertEqual(run.code, 1, run.stdout + run.stderr)
        self.assertEqual(sorted(run.step_calls()), ["candidate", "home", "probe"])
        self.assertEqual(run.steps, [("candidate", "0"), ("strict", "0"), ("probe", "no result"), ("home", "0"),
                                     ("home-strict", "0"), ("soak", "no result")])
        self.assertIn("| probe | **FAIL** (no result) |", run.summary)
        self.assertIn("| soak | **FAIL** (no result) |", run.summary)

    def test_the_cleanup_of_a_group_it_cannot_signal_raises_nothing_and_still_releases_the_held_calls(self):
        for error in (ProcessLookupError, PermissionError):
            with self.subTest(error=error.__name__), tempfile.TemporaryDirectory() as directory:
                ended = subprocess.Popen(["true"], start_new_session=True)
                ended.wait()
                with mock.patch.object(os, "killpg", side_effect=error) as killpg:
                    clean_up(ended, directory)
                killpg.assert_called_once_with(ended.pid, signal.SIGKILL)
                self.assertTrue(os.path.exists(os.path.join(directory, "release")))

    def test_two_simulators_must_be_different_simulators_given_by_id(self):
        for destination, destination_b in ((A, A), (A, "platform=iOS Simulator,id=AAA,arch=arm64"),
                                           (A, "platform=iOS Simulator,name=iPhone 17,OS=26.5"),
                                           ("platform=iOS Simulator,name=iPhone 17", B),
                                           (A, "platform=iOS,id=BBB"), (A, "platform=iOS Simulator,id=")):
            with self.subTest(destination=destination, destination_b=destination_b):
                run = self.run_gate(destination=destination, destination_b=destination_b)
                self.assertEqual(run.code, 2, run.stdout + run.stderr)
                self.assertEqual(run.calls, [])
                self.assertEqual(run.files, [])


if __name__ == "__main__":
    unittest.main()
