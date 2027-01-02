"""The app's sources add no gesture of their own outside the probe (gate rule for a late pan begin, decision
0001; run with `make test-scripts`).

An app gesture recognizer, a failure requirement or a SwiftUI gesture on the timeline could hold the list's pan
back and look exactly like a late UIKit pan begin. `AstrenzaTests/TimelineGestureTests` checks the recognizers
the list and its cells actually have; this keeps any new gesture API in the app's code from coming in silently.
The probe's passive finger observer and its pan recorder (a target on UIKit's pan, no recognizer of its own)
are the only users, in `Astrenza/Timeline/Probe`, beside four of the app's own (decision 0008): the swipe on a post,
one pan nothing waits for, and the menus of the post in the lists SwiftUI draws, where it can be dragged too, and of a
message, which are screens of their own; and the full-screen viewer's drag, tap, double tap, menu and the scrolling of
its long alt text (decision 0009), whose views lie over the tabs and hold no list. The composer, a sheet without a list,
has strips that scroll sideways, changes its text through the text view (decision 0013) and is pulled to another height
(decision 0016).
The button for a new post lies over the lists: a drag from it opens its fan, and a long press a menu.
The emoji to choose from and their index scroll in a sheet or in the keyboard's place, and the text of an event is a
text view in a sheet of its own (decision 0015). A pull reads where the list's own pan ends (decision 0011), as the
probe's recorder does: a target, no recognizer. The timeline logic the app uses from the package (`TimelineSources`) is
scanned too: it imports no UI framework, but a gesture behind `#if canImport(SwiftUI)` would still build there.
"""
import os
import re
import tempfile
import unittest

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", ".."))
APP = os.path.join(ROOT, "Astrenza")
SOURCES = os.path.join(ROOT, "Packages", "AstrenzaKit", "Sources", "TimelineSources")
PROBE = os.path.join("Astrenza", "Timeline", "Probe") + os.sep

# UIKit gesture recognizers, failure requirements, interactions, and SwiftUI gestures; and views that bring
# recognizers of their own: text selection, a nested SwiftUI scroll view, the video player and the text view.
FORBIDDEN = re.compile(
    r"GestureRecognizer|require\(toFail|shouldRequireFailure|shouldBeRequiredToFail|"
    r"shouldRecognizeSimultaneously|addInteraction|UIContextMenuInteraction\b|UIDragInteraction|"
    r"UIDropInteraction|\.gesture\(|\.simultaneousGesture\(|\.highPriorityGesture\(|"
    r"\bon(Tap|LongPress|LongTouch)Gesture\b|\b(Tap|LongPress|Drag|Magnify|Rotate|Spatial(Tap)?)Gesture\b|"
    r"\.contextMenu\b|\.swipeActions\b|\.onDrag\b|\.draggable\b|\.dropDestination\b|\.onDrop\b|"
    r"\.textSelection\(|\bScrollView\s*[({]|\bVideoPlayer\b|\bUITextView\b"
)
NAIVE_LIST = os.path.join("Astrenza", "Timeline", "Naive", "NaiveTimelineList.swift")
CONVERSATION = os.path.join("Astrenza", "Messages", "ConversationView.swift")
MESSAGE_ROW = os.path.join("Astrenza", "Messages", "MessageRow.swift")
ZOOMED_PICTURE = os.path.join("Astrenza", "Account", "ZoomedPicture.swift")
VIEWER_STAGE = os.path.join("Astrenza", "Account", "ViewerStage.swift")
VIEWER_MENU = os.path.join("Astrenza", "Account", "ViewerStage+Menu.swift")
VIEWER_ALT_TEXT = os.path.join("Astrenza", "Account", "ViewerAltText.swift")
LIST_PULL = os.path.join("Astrenza", "Loading", "ListPull.swift")
COMPOSER_TOOLS = os.path.join("Astrenza", "Account", "ComposerTools.swift")
COMPOSER_FOUND = os.path.join("Astrenza", "Account", "ComposerFound.swift")
COMPOSER_PREVIEW = os.path.join("Astrenza", "Account", "ComposerPreview.swift")
COMPOSER_LETTERS = os.path.join("Astrenza", "Account", "ComposerLetters.swift")
EMOJI_GRID = os.path.join("Astrenza", "Account", "Reactions", "EmojiGrid.swift")
EMOJI_INDEX = os.path.join("Astrenza", "Account", "Reactions", "EmojiIndex.swift")
COMPOSER_SHEET = os.path.join("Astrenza", "Account", "ComposerSheet.swift")
COMPOSER_SHEET_PULL = os.path.join("Astrenza", "Account", "ComposerSheetPull.swift")
COMPOSER_TEXT_EDIT = os.path.join("Astrenza", "Account", "ComposerTextEdit.swift")
EVENT_TEXT = os.path.join("Astrenza", "Account", "Events", "EventText.swift")
COMPOSE_SPOT = os.path.join("Astrenza", "Account", "Settings", "ComposeButtonSettingsView.swift")
COMPOSE_BUTTON = os.path.join("Astrenza", "Account", "ComposeButton.swift")
LISTED_POST = os.path.join("Astrenza", "Timeline", "Row", "ListedPost.swift")
LISTED_POST_MENUS = os.path.join("Astrenza", "Timeline", "Row", "ListedPostMenus.swift")
# What a file may use although it is forbidden elsewhere. The naive negative-control list is itself a SwiftUI scroll
# view (the list, not a scroll view nested in a row). So is a conversation of direct messages, a screen of its own: no
# list whose pan the probe judges is on it.
LIST_VIEWS = {NAIVE_LIST, CONVERSATION}
LIST_VIEW_ONLY = re.compile(r"\bScrollView\s*[({]")
# The other uses a file may make: the swipe's recognizer without any failure requirement, and the menus of
# the lists SwiftUI draws and of a message, those of the full-screen viewer, whose pages wait until its drag said no, and
# the composer's strip of suggestions and its text.
ALLOWED = {
    os.path.join("Astrenza", "Timeline", "Collection", "TimelineSwipe.swift"): re.compile(
        r"UIPanGestureRecognizer|UIGestureRecognizer(Delegate)?\b|addGestureRecognizer|gestureRecognizerShouldBegin"
    ),
    LIST_PULL: re.compile(r"UIPanGestureRecognizer|panGestureRecognizer\.(add|remove)Target"),
    MESSAGE_ROW: re.compile(r"\.contextMenu\b"),
    LISTED_POST: re.compile(r"\.onDrag\b"),
    LISTED_POST_MENUS: re.compile(r"addInteraction|UIContextMenuInteraction\b"),
    ZOOMED_PICTURE: re.compile(r"UITapGestureRecognizer|addGestureRecognizer"),
    VIEWER_STAGE: re.compile(
        r"UI(Pan|Tap)GestureRecognizer|UIGestureRecognizer(Delegate)?\b|addGestureRecognizer|"
        r"gestureRecognizerShouldBegin|panGestureRecognizer|require\(toFail|shouldBeRequiredToFail"
    ),
    VIEWER_MENU: re.compile(r"addInteraction|UIContextMenuInteraction\b"),
    # In a sheet of its own, to select from (decision 0015).
    EVENT_TEXT: re.compile(r"\bUITextView\b"),
    VIEWER_ALT_TEXT: re.compile(r"\bScrollView\s*[({]|\.onTapGesture\b"),
    COMPOSER_TOOLS: re.compile(r"\bScrollView\s*[({]"),
    COMPOSER_FOUND: re.compile(r"\bScrollView\s*[({]"),
    COMPOSER_LETTERS: re.compile(r"\bScrollView\s*[({]"),
    # In a sheet of their own or in the keyboard's place.
    COMPOSER_PREVIEW: re.compile(r"\bScrollView\s*[({]"),
    EMOJI_GRID: re.compile(r"\bScrollView\s*[({]"),
    EMOJI_INDEX: re.compile(r"\bScrollView\s*[({]"),
    COMPOSER_TEXT_EDIT: re.compile(r"\bUITextView\b"),
    # Over the whole screen, with the button for a new post over a sample that does not scroll.
    COMPOSE_SPOT: re.compile(r"\.highPriorityGesture\(|\bDragGesture\b"),
    # The button for a new post, which lies over the lists and in none of them.
    COMPOSE_BUTTON: re.compile(r"\.highPriorityGesture\(|\bDragGesture\b|\.contextMenu\b"),
    # The whole sheet's own, which the system's pan of the same sheet waits for.
    COMPOSER_SHEET: re.compile(r"\.gesture\("),
    COMPOSER_SHEET_PULL: re.compile(
        r"UI(Pan|LongPress)?GestureRecognizer(Representable|Delegate|Action)?|gestureRecognizerShouldBegin|"
        r"shouldBeRequiredToFail|shouldRecognizeSimultaneously|\bUITextView\b"
    ),
}


def swift_sources():
    for top in (APP, SOURCES):
        for directory, _, names in sorted(os.walk(top)):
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
                if relative in ALLOWED:
                    code = ALLOWED[relative].sub("", code)
                if not FORBIDDEN.search(code):
                    continue
                if relative in LIST_VIEWS and not FORBIDDEN.search(LIST_VIEW_ONLY.sub("", code)):
                    continue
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

    def test_the_scan_covers_the_timeline_sources(self):
        """The package target with the app's timeline logic is scanned like the app's own sources."""
        scanned = {relative for relative, _ in swift_sources()}
        sources = os.path.join("Packages", "AstrenzaKit", "Sources", "TimelineSources")
        self.assertIn(os.path.join(sources, "Home", "HomeTimelineSource.swift"), scanned)
        self.assertIn(os.path.join(sources, "TimelineSource.swift"), scanned)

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
            "Text(note).textSelection(.enabled)",
            "ScrollView(.horizontal) { cards }",
            "ScrollView { cards }",
            "VideoPlayer(player: player)",
            "let view = UITextView()",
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

    def test_only_the_naive_list_and_a_conversation_may_be_a_scroll_view(self):
        """The negative-control list and a conversation are SwiftUI scroll views; anything else in them is still
        caught, and a scroll view anywhere else is caught. `UIScrollView` (the list's own type) and a name in a string
        are not uses."""
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "list.swift")
            with open(path, "w", encoding="utf-8") as handle:
                handle.write('ScrollView {\n  row.onTapGesture { }\n}\nlet name = "SwiftUI ScrollView"\n')
                handle.write("extension UIScrollView: Source {}\n")
            for list_view in sorted(LIST_VIEWS):
                self.assertEqual([line for _, _, line in findings([(list_view, path)])], ["row.onTapGesture { }"])
            other = os.path.join("Astrenza", "Timeline", "Row", "list.swift")
            self.assertEqual(
                [line for _, _, line in findings([(other, path)])], ["ScrollView {", "row.onTapGesture { }"]
            )


if __name__ == "__main__":
    unittest.main()
