"""Which simulator CI tests on (.github/scripts/pick-simulator.sh), run with `make test-scripts`."""
import json
import os
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)
SCRIPT = os.path.join(ROOT, ".github", "scripts", "pick-simulator.sh")
RUNTIME = "com.apple.CoreSimulator.SimRuntime."
STUB_XCRUN = """#!/bin/sh
printf '%s' "$STUB_DEVICES"
"""


def pick(**runtimes):
    """The script's result with these runtimes installed, each with the simulators of these models."""
    devices = {RUNTIME + runtime.replace("_", "-"):
               [{"name": model, "udid": f"{runtime} {model}", "isAvailable": True} for model in models]
               for runtime, models in runtimes.items()}
    with tempfile.TemporaryDirectory() as directory:
        stub = os.path.join(directory, "xcrun")
        with open(stub, "w", encoding="utf-8") as script:
            script.write(STUB_XCRUN)
        os.chmod(stub, 0o755)
        environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], IOS_RUNTIME_MAJOR="27",
                           STUB_DEVICES=json.dumps({"devices": devices}))
        return subprocess.run([SCRIPT], env=environment, capture_output=True, text=True)


class PickSimulatorTests(unittest.TestCase):
    def test_a_runtime_for_one_model_alone_is_passed_over(self):
        result = pick(iOS_27_2_iPhone19_4=["iPhone Duo"], iOS_27_2=["iPhone 18 Pro", "iPhone 17"],
                      iOS_26_5=["iPhone 17"])
        self.assertEqual(result.stdout, "DESTINATION=platform=iOS Simulator,id=iOS_27_2 iPhone 17\n", result.stderr)

    def test_without_the_runtime_it_fails_and_leaves_the_environment_alone(self):
        result = pick(iOS_26_5=["iPhone 17"])
        self.assertEqual((result.returncode, result.stdout), (1, ""), result.stderr)
        self.assertIn("No iPhone simulator with an iOS 27.x runtime is available.", result.stderr)


if __name__ == "__main__":
    unittest.main()
