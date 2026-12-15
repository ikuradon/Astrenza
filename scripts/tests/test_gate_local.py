"""The local gate script (gate-local.sh) passes the growth-during-momentum measurement to the test runner only when
asked through GATE_GROWTH_DURING_MOMENTUM, and then marks the summary (run with `make test-scripts`). A stub make
records what each step receives, and stub swift and xcrun fail at once; no test runs and nothing is built."""
import os
import stat
import subprocess
import tempfile
import unittest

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


if __name__ == "__main__":
    unittest.main()
