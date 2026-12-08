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


if __name__ == "__main__":
    unittest.main()
