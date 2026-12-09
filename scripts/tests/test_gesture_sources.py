"""The app's sources add no gesture of their own outside the probe (gate rule for a late pan begin, decision
0001; run with `make test-scripts`).

An app gesture recognizer, a failure requirement or a SwiftUI gesture on the timeline could hold the list's pan
back and look exactly like a late UIKit pan begin. `AstrenzaTests/TimelineGestureTests` checks the recognizers
the list and its cells actually have; this keeps any new gesture API in the app's code from coming in silently.
The probe's passive finger observer and its pan recorder (a target on UIKit's pan, no recognizer of its own)
are the only users, in `Astrenza/Timeline/Probe`.
"""
import os
import re
import tempfile
import unittest

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", ".."))
APP = os.path.join(ROOT, "Astrenza")
PROBE = os.path.join("Astrenza", "Timeline", "Probe") + os.sep

# UIKit gesture recognizers, failure requirements, interactions, and SwiftUI gestures.
FORBIDDEN = re.compile(
    r"GestureRecognizer|require\(toFail|shouldRequireFailure|shouldBeRequiredToFail|"
    r"shouldRecognizeSimultaneously|addInteraction|UIContextMenuInteraction|UIDragInteraction|"
    r"UIDropInteraction|\.gesture\(|\.simultaneousGesture\(|\.highPriorityGesture\(|"
    r"\bon(Tap|LongPress|LongTouch)Gesture\b|\b(Tap|LongPress|Drag|Magnify|Rotate|Spatial(Tap)?)Gesture\b|"
    r"\.contextMenu\b|\.swipeActions\b|\.onDrag\b|\.draggable\b|\.dropDestination\b|\.onDrop\b"
)


def swift_sources():
    for directory, _, names in os.walk(APP):
        for name in sorted(names):
            if name.endswith(".swift"):
                path = os.path.join(directory, name)
                yield os.path.relpath(path, ROOT), path


def findings(sources):
    """(relative path, line number, line) of every gesture API use outside the probe."""
    found = []
    for relative, path in sources:
        if relative.startswith(PROBE):
            continue
        with open(path, encoding="utf-8") as handle:
            for number, line in enumerate(handle, 1):
                code = line.split("//", 1)[0]
                if FORBIDDEN.search(code):
                    found.append((relative, number, line.strip()))
    return found


class GestureSourceTests(unittest.TestCase):
    def test_app_sources_add_no_gesture_outside_the_probe(self):
        sources = list(swift_sources())
        self.assertTrue(any(relative.startswith(PROBE) for relative, _ in sources))
        self.assertEqual(findings(sources), [])

    def test_the_scan_covers_every_row_view(self):
        """The views that draw a row of each kind are app sources the scan reads (not moved out of its reach): the
        shared row with the synthetic rows and the media box, and the home timeline's text, media and repost rows."""
        scanned = {relative for relative, _ in swift_sources()}
        row = os.path.join("Astrenza", "Timeline", "Row")
        for name in ("TimelineRowView.swift", "HomePostRowContent.swift"):
            self.assertIn(os.path.join(row, name), scanned)

    def test_the_scan_catches_each_kind(self):
        samples = [
            "view.addGestureRecognizer(tap)",
            "pan.require(toFail: press)",
            "func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer)",
            "cell.addInteraction(UIContextMenuInteraction(delegate: self))",
            "Text(row).onTapGesture { open() }",
            "row.onLongPressGesture { }",
            "row.gesture(DragGesture())",
            "row.simultaneousGesture(TapGesture())",
            "row.contextMenu { }",
            "row.swipeActions { }",
        ]
        with tempfile.TemporaryDirectory() as directory:
            sources = []
            for index, sample in enumerate(samples):
                path = os.path.join(directory, f"{index}.swift")
                with open(path, "w", encoding="utf-8") as handle:
                    handle.write(sample + "\n// view.addGestureRecognizer(in a comment)\n")
                sources.append((os.path.join("Astrenza", "Timeline", "Row", f"{index}.swift"), path))
            found = findings(sources)
            self.assertEqual([line for _, _, line in found], samples)
            probe = [(os.path.join("Astrenza", "Timeline", "Probe", "0.swift"), sources[0][1])]
            self.assertEqual(findings(probe), [])


if __name__ == "__main__":
    unittest.main()
