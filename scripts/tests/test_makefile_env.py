"""The Makefile forwards every environment variable the UI tests read (`SpikeEnvironment.value`) to the test
runner (run with `make test-scripts`)."""
import glob
import os
import re
import subprocess
import unittest

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)


class MakefileEnvironmentTests(unittest.TestCase):
    def test_every_ui_test_variable_is_forwarded(self):
        names = set()
        for path in glob.glob(os.path.join(ROOT, "AstrenzaUITests", "*.swift")):
            with open(path, encoding="utf-8") as source:
                names |= set(re.findall(r'SpikeEnvironment\.value\("([A-Z_]+)"\)', source.read()))
        self.assertIn("TIMELINE_SEEDS", names)
        assignments = [f"{name}=value-of-{name}" for name in sorted(names)]
        dry_run = subprocess.run(
            ["make", "-n", "-C", ROOT, "test-app", "DESTINATION=fixture", *assignments],
            capture_output=True, text=True, check=True).stdout
        missing = [name for name in sorted(names) if f"TEST_RUNNER_{name}='value-of-{name}'" not in dry_run]
        self.assertEqual(missing, [], "variables the UI tests read that make test-app does not forward")

    def test_the_test_action_is_test_unless_given(self):
        def last_word(*assignments):
            dry_run = subprocess.run(["make", "-n", "-C", ROOT, "test-app", "DESTINATION=fixture", *assignments],
                                     capture_output=True, text=True, check=True).stdout
            return dry_run.split()[-1]
        self.assertEqual(last_word(), "test")
        self.assertEqual(last_word("TEST_ACTION=build-for-testing"), "build-for-testing")
        self.assertEqual(last_word("TEST_ACTION=test-without-building"), "test-without-building")

    def test_the_gate_gets_its_second_destination(self):
        # Read, not dry-run: `make -n gate-local` would run the gate (its recipe names $(MAKE)).
        with open(os.path.join(ROOT, "Makefile")) as handle:
            makefile = handle.read()
        recipe = makefile.partition("\ngate-local:\n")[2].partition("\n\n")[0]
        self.assertIn("DESTINATION_B='$(GATE_DESTINATION_B)'", recipe)
        self.assertIn("\nGATE_DESTINATION_B ?=\n", makefile)


if __name__ == "__main__":
    unittest.main()
