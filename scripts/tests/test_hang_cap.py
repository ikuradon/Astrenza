"""Every time limit in the package and app tests is the one generous hang cap (run with `make test-scripts`).

Swift Testing counts a test's time limit from the start of the run, waiting for a thread or the main actor included,
so a tighter limit fails on runner speed, not on the code under test. Each test target defines the cap once, as
`hangCap`, and its tests name it; a `.timeLimit(` anywhere else fails here.
"""
import os
import re
import tempfile
import unittest

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", ".."))
PACKAGE_TESTS = os.path.join(ROOT, "Packages", "AstrenzaKit", "Tests")
APP_TESTS = os.path.join(ROOT, "AstrenzaTests")

TIME_LIMIT = re.compile(r"\.timeLimit\(")
DEFINITION = "static var hangCap: Self { .timeLimit(.minutes(20)) }"


def target_of(path, package_tests, app_tests):
    """The test target a source belongs to: the folder under the package's Tests, or the app's test bundle."""
    if os.path.commonpath([path, app_tests]) == app_tests:
        return "AstrenzaTests"
    return os.path.relpath(path, package_tests).split(os.sep)[0]


def scan(package_tests=PACKAGE_TESTS, app_tests=APP_TESTS):
    """Returns the stray time limits (`path:line`) and the cap definitions per test target."""
    strays, definitions = [], {}
    for base in (package_tests, app_tests):
        for folder, folders, names in os.walk(base):
            folders.sort()
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(folder, name)
                with open(path, encoding="utf-8") as source:
                    for number, line in enumerate(source, 1):
                        if not TIME_LIMIT.search(line):
                            continue
                        where = f"{os.path.relpath(path, ROOT)}:{number}"
                        if line.strip() == DEFINITION:
                            definitions.setdefault(target_of(path, package_tests, app_tests), []).append(where)
                        else:
                            strays.append(where)
    return strays, definitions


def write(path, text):
    with open(path, "w", encoding="utf-8") as file:
        file.write(text)


class HangCapTests(unittest.TestCase):
    def test_everyTimeLimitIsTheSharedCap(self):
        strays, _ = scan()
        self.assertEqual(strays, [], "a time limit other than the target's hangCap definition")

    def test_eachTargetDefinesTheCapOnce(self):
        _, definitions = scan()
        self.assertIn("AstrenzaTests", definitions)
        self.assertIn("TimelineSourcesTests", definitions)
        twice = {target: places for target, places in definitions.items() if len(places) > 1}
        self.assertEqual(twice, {})

    def test_aTighterLimitOrASecondDefinitionIsFound(self):
        with tempfile.TemporaryDirectory() as scratch:
            package_tests = os.path.join(scratch, "Tests")
            app_tests = os.path.join(scratch, "AstrenzaTests")
            for folder in ("ATests", "BTests"):
                os.makedirs(os.path.join(package_tests, folder))
            os.makedirs(app_tests)
            write(os.path.join(package_tests, "ATests", "HangCap.swift"), f"  {DEFINITION}\n")
            write(os.path.join(package_tests, "ATests", "Other.swift"), f"  {DEFINITION}\n")
            write(os.path.join(package_tests, "BTests", "T.swift"), "@Suite(.serialized, .timeLimit(.minutes(1)))\n")
            write(os.path.join(app_tests, "U.swift"), "  static var hangCap: Self { .timeLimit(.minutes(1)) }\n")
            write(os.path.join(app_tests, "V.swift"), "#expect(stop == .stopped(.timeLimit))\n")
            strays, definitions = scan(package_tests, app_tests)
            self.assertEqual([os.path.basename(stray.split(":")[0]) for stray in strays], ["T.swift", "U.swift"])
            self.assertEqual(sorted(definitions), ["ATests"])
            self.assertEqual(len(definitions["ATests"]), 2)


if __name__ == "__main__":
    unittest.main()
