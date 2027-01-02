"""The Release symbol check finds every trace of a debug-only module and fails closed (run with `make test-scripts`)."""
import contextlib
import io
import os
import glob
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import check_release_symbols as check  # noqa: E402

MACHO = bytes.fromhex("cffaedfe") + b"\x0c\x00\x00\x01 synthetic image"
# A universal header declaring two slices (the slices themselves are left out: the tools are stand-ins).
FAT_MACHO = bytes.fromhex("cafebabe") + struct.pack(">I", 2) + b" synthetic slices"
CLEAN_NM = "0000000100000000 T _main\n0000000100001000 S _$s8NostrKit5EventVMn\n"
CLEAN_OTOOL = "Astrenza:\n\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n"


def header(file_type="EXECUTE"):
    """`otool -arch <arch> -hv` output for one slice of the given Mach-O file type."""
    return ("Astrenza:\nMach header\n"
            "      magic  cputype cpusubtype  caps    filetype ncmds sizeofcmds      flags\n"
            f"MH_MAGIC_64    ARM64        ALL  0x00 {file_type:>11}    16        744   NOUNDEFS DYLDLINK PIE\n")


class FakeTools:
    """Stands in for `lipo`, `nm`, `otool -L` and `otool -hv`: outputs per file and architecture, statuses and
    missing tools.

    An output is a string, or a function of the file's path and the architecture (None for `lipo -archs`). A call is
    recorded as (tool, file name, architecture), the tool being `otool -L` or `otool -hv` for `otool`.
    """

    def __init__(self, nm=CLEAN_NM, otool=CLEAN_OTOOL, lipo="arm64\n", header=header(), nm_status=0, otool_status=0,
                 lipo_status=0, header_status=0, missing=None):
        self.outputs = {"nm": (nm, nm_status), "otool -L": (otool, otool_status), "lipo": (lipo, lipo_status),
                        "otool -hv": (header, header_status)}
        self.missing = missing
        self.calls = []

    def run(self, arguments, **_):
        tool, path = arguments[0], arguments[-1]
        arch = arguments[arguments.index("-arch") + 1] if "-arch" in arguments else None
        if tool == "otool":
            tool = "otool -hv" if "-hv" in arguments else "otool -L"
        self.calls.append((tool, os.path.basename(path), arch))
        if self.missing in (tool, tool.split()[0]):
            raise FileNotFoundError(tool)
        output, status = self.outputs[tool]
        if callable(output):
            output = output(path, arch)
        return subprocess.CompletedProcess(arguments, status, stdout=output, stderr="" if status == 0 else "bad file")


class Artifact:
    """A synthetic app bundle and the app target's build directory with one link file list."""

    def __init__(self, directory):
        self.bundle = os.path.join(directory, "Astrenza.app")
        self.build = os.path.join(directory, "Astrenza.build")
        os.makedirs(self.bundle)
        os.makedirs(os.path.join(self.build, "Objects-normal", "arm64"))
        with open(os.path.join(self.bundle, "Info.plist"), "wb") as handle:
            plistlib.dump({"CFBundleExecutable": "Astrenza"}, handle)
        self.write("Astrenza", MACHO)
        self.write("Assets.car", b"\x00asset bytes")
        self.link_list = os.path.join(self.build, "Objects-normal", "arm64", "Astrenza.LinkFileList")
        self.write_link_list("/build/Astrenza.o\n/build/NostrKit.o\n/build/HomeTimeline.o\n")

    def write_plist(self, contents):
        with open(os.path.join(self.bundle, "Info.plist"), "wb") as handle:
            plistlib.dump(contents, handle)

    def write(self, relative, data):
        path = os.path.join(self.bundle, relative)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as handle:
            handle.write(data)
        return path

    def write_link_list(self, text):
        with open(self.link_list, "w", encoding="utf-8") as handle:
            handle.write(text)

    def check(self, tools=None, bundle=None, build=None):
        """(exit status, stderr) of the checker on this artifact, or on other paths."""
        tools = tools or FakeTools()
        error = io.StringIO()
        with mock.patch.object(check.subprocess, "run", tools.run), contextlib.redirect_stderr(error):
            with contextlib.redirect_stdout(io.StringIO()):
                status = check.main(["check", bundle or self.bundle, build or self.build])
        return status, error.getvalue()


class FindingTests(unittest.TestCase):
    def test_each_debug_module_is_found_in_the_bytes_bare_or_mangled(self):
        for name in check.MODULES:
            self.assertEqual(check.byte_findings(b"\x00junk " + name.encode() + b"\x00"), [name], name)
            mangled = b"\x00junk$s" + f"{len(name)}{name}".encode() + b"6Signer\x00"
            self.assertEqual(check.byte_findings(mangled), [name], name)

    def test_other_modules_are_not_findings(self):
        data = b"$s9RelayPool13FakeTransport $s8NostrKit5EventV $s9SyncCore5Relay world"
        self.assertEqual(check.byte_findings(data), [])

    def test_a_bare_force_load_symbol_is_found(self):
        symbols = (
            "0000 S __swift_FORCE_LOAD_$_swiftFoundation_$_NostrTestSupport\n"
            "0000 S __swift_FORCE_LOAD_$_swiftFoundation_$_NostrKit\n"
        )
        self.assertEqual(
            check.line_findings(symbols), ["0000 S __swift_FORCE_LOAD_$_swiftFoundation_$_NostrTestSupport"])

    def test_a_debug_map_row_is_found(self):
        symbols = "0000 - 00 0000    OSO /build/Objects-normal/arm64/FakeRelay.o\n"
        self.assertEqual(len(check.line_findings(symbols)), 1)


class HarnessNameTests(unittest.TestCase):
    def test_each_harness_name_is_found_in_the_bytes_and_in_tool_output(self):
        for name in check.HARNESS_NAMES:
            self.assertEqual(check.byte_findings(b"\x00" + name.encode() + b"\x00"), [name], name)
            mangled = f"0000 T _$s8Astrenza{len(name)}{name}C5startyyF"
            self.assertEqual(check.line_findings(mangled), [mangled], name)
            self.assertEqual(len(check.line_findings(f"/build/Objects-normal/arm64/{name}.o\n")), 1, name)

    def test_the_spike_kit_and_identifiers_that_end_with_a_harness_name_are_not_findings(self):
        # TimelineSpikeKit ships in Release (the anchor picker), and a mangled name may abbreviate it to `TimelineSpike`
        # followed by a substitution; `HomeTimelineSource` and `MyHoldRecorder` only contain harness-like words.
        data = (b"$s16TimelineSpikeKit12AnchorPickerO 013TimelineSpikeB00e3RowD0V TimelineSpikeKitMXM "
                b"$s8Astrenza18HomeTimelineSourceC 14MyHoldRecorderV")
        self.assertEqual(check.byte_findings(data), [])
        self.assertEqual(check.line_findings(data.decode()), [])

    def test_the_planted_harness_leaks_fail(self):
        # Positive controls: the probe's type descriptor, a spike harness object file, a long launch argument key.
        for plant, finding in [
            (lambda artifact: artifact.write("Astrenza", MACHO + b"\x00AnchorProbe\x00"), "Astrenza: bytes: AnchorProbe"),
            (lambda artifact: artifact.write_link_list("/build/Astrenza.o\n/build/TimelineSpikeHarness+Faults.o\n"),
             "TimelineSpikeHarness+Faults.o"),
            (lambda artifact: artifact.write("Astrenza", MACHO + b"\x00TimelineCollectionMutant\x00"),
             "Astrenza: bytes: TimelineCollectionMutant"),
            # The probe's judges, which the spike kit compiles only in debug builds.
            (lambda artifact: artifact.write("Astrenza", MACHO + b"\x00ProbeJudgeInput\x00"),
             "Astrenza: bytes: ProbeJudgeInput"),
            (lambda artifact: artifact.write("Astrenza", MACHO + b"\x00$s16TimelineSpikeKit18DeviationEvaluatorV\x00"),
             "Astrenza: bytes: DeviationEvaluator"),
            (lambda artifact: artifact.write("Astrenza", MACHO + b"\x0010FlingJudgeO\x00"),
             "Astrenza: bytes: FlingJudge"),
            (lambda artifact: artifact.write("Astrenza", MACHO + b"\x00AstrenzaAccountFixture\x00"),
             "Astrenza: bytes: AstrenzaAccountFixture"),
        ]:
            with self.subTest(finding=finding):
                directory = tempfile.TemporaryDirectory()
                self.addCleanup(directory.cleanup)
                artifact = Artifact(directory.name)
                plant(artifact)
                status, error = artifact.check()
                self.assertEqual(status, 1, error)
                self.assertIn(finding, error)

    def test_a_harness_symbol_in_nm_fails(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        tools = FakeTools(nm=CLEAN_NM + "0000 T _$s8Astrenza20TimelineSpikeHarnessC3runyyYaF\n")
        status, error = Artifact(directory.name).check(tools)
        self.assertEqual(status, 1)
        self.assertIn("TimelineSpikeHarnessC3runyyYaF", error)


# A top-level type declaration, its indentation and its name.
DECLARATION = re.compile(
    r"^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|package|open|private|fileprivate|internal|final|nonisolated|indirect)\s+)*"
    r"(?:class|struct|enum|actor|protocol|typealias)\s+([A-Z]\w*)")
# A string literal without escapes or interpolation, as a constant's value or a key.
LITERAL = r'"([^"\\\n]*)"'
# A `let` constant set to a string literal, at any level (`let key = "..."`, `static let key: String = "..."`).
STRING_CONSTANT = re.compile(r"\blet\s+(\w+)\s*(?::\s*String\s*)?=\s*" + LITERAL)
# A key read with `forKey:`: a string literal (with escapes or interpolation in it, the literal is a key made at run
# time), or a name (bare, `Self.name` or `Type.name`) that is not called. A coding key (`forKey: .name`) and a key made
# by a call (`forKey: key(seed: 1)`) are not matched.
KEY_READ = re.compile(r'forKey:\s*(?:"((?:[^"\\\n]|\\.)*)"|(?:\w+\.)?(\w+)\b(?!\s*[(.]))')
# A dictionary's `forKey:` (`removeValue(forKey:)`, `updateValue(_:forKey:)`, `index(forKey:)`), which is no defaults key.
DICTIONARY_CALL = re.compile(r"\b(?:removeValue|updateValue|index)\([^()]*$")
# A launch argument the app reads from its arguments itself (`"-AstrenzaAccountFixture"`), not through the defaults.
LAUNCH_ARGUMENT = re.compile(r'"-([A-Za-z][\w.]*)"')
# The words the harness, the probe and the home replay put in their file and type names.
HARNESS_WORD = re.compile(r"Spike|Probe|Replay|Harness")
# Long keys the Release app reads (outside `#if DEBUG`): the accounts it opened. Such a key ships, so it cannot be a
# harness name; a new one is listed here only once it is known to be no debug switch.
RELEASE_KEYS = ["confirmedAccounts"]
# Names read with `forKey:` outside `#if DEBUG` whose key is made at run time, so the test cannot derive it: the
# synthetic timeline's reading position (`timeline.readingAnchor.<scope>.<seed>`), a persistence key; the names of
# `AppPreferences`, the raw values of an enum; and two that name an animation of a layer and are in no defaults: what
# `MovingView.once` calls its own, and what one of the start screen moves (`LaunchStage.play`).
RELEASE_MADE_KEYS = ["anchorDefaultsKey", "rawValue", r"once \(path)", "keyPath"]
# The files of `TimelineSpikeKit` that a Release app keeps: the anchor picker and its viewport type, which the product
# list uses, and the synthetic timeline and resolve coalescer of the synthetic timeline store (its rows are in
# `TimelineRows`, which the module re-exports). Every other file is wholly `#if DEBUG`.
RELEASE_SPIKE_KIT_FILES = ["AnchorPicker.swift", "ResolveCoalescer.swift", "SyntheticTimeline.swift"]


def excluded_files(root, patterns):
    """The Swift files under `root` that the Release exclusion patterns (relative to the project) match."""
    files = {path for pattern in patterns for path in glob.glob(os.path.join(root, pattern))}
    return sorted(os.path.relpath(path, root) for path in files if path.endswith(".swift"))


def read_sources(root, files):
    texts = {}
    for relative in files:
        with open(os.path.join(root, relative), encoding="utf-8") as handle:
            texts[relative] = handle.read()
    return texts


def top_level_types(text):
    """The types `text` declares at top level, inside `#if` blocks or not."""
    types, depth = set(), 0
    for line in text.splitlines():
        # Top level: indented only by the `#if` blocks around it (swift-format indents their contents), and so is an
        # `#if` block at top level.
        directive = line.lstrip()
        indent = len(line) - len(directive)
        if directive.startswith("#if") and indent == 2 * depth:
            depth += 1
        elif directive.startswith("#endif") and indent == 2 * (depth - 1):
            depth -= 1
        match = DECLARATION.match(line)
        if match and len(match.group(1)) == 2 * depth:
            types.add(match.group(2))
    return types


def debug_lines(text):
    """Per line of `text`, whether only Debug builds compile it: inside an `#if DEBUG` branch (not its `#else`)."""
    branches, flags = [], []
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("#if"):
            condition = stripped[len("#if"):]
            branches.append("debug" if re.search(r"(?<!!)\bDEBUG\b", condition)
                            else "release" if "!DEBUG" in condition else "other")
        elif stripped.startswith(("#else", "#elseif")) and branches:
            branches[-1] = {"debug": "release", "release": "debug"}.get(branches[-1], "other")
        elif stripped.startswith("#endif") and branches:
            branches.pop()
        flags.append("debug" in branches)
    return flags


def key_reads(text, constants):
    """The keys `text` reads, as (line index, key or None, name): a `forKey:` literal or a `let` constant of the app
    set to one (`None` and the name when the name is no such constant or the literal is made at run time), and every
    launch argument literal."""
    reads = []
    for match in KEY_READ.finditer(text):
        line_start = text.rfind("\n", 0, match.start()) + 1
        if DICTIONARY_CALL.search(text[line_start:match.start()]):
            continue
        line = text.count("\n", 0, match.start())
        literal, name = match.group(1), match.group(2)
        if literal is not None and "\\" not in literal:
            reads.append((line, literal, literal))
        elif literal is not None:
            reads.append((line, None, literal))
        else:
            reads.append((line, constants.get(name), name))
    for match in LAUNCH_ARGUMENT.finditer(text):
        reads.append((text.count("\n", 0, match.start()), match.group(1), match.group(1)))
    return reads


def long_key(key):
    return len(key.encode()) > 15


def harness_names(root, files):
    """What `files` (the excluded sources) declare and read: their top-level types, their file names, the launch
    argument keys longer than 15 bytes they read with `forKey:` (a literal, or a `let` constant of these files set to a
    literal) or as a launch argument literal, and the names read with `forKey:` that are no such constant (a key made
    at run time is not derived)."""
    types, stems, keys, unresolved = set(), set(), set(), set()
    texts = read_sources(root, files)
    constants = {name: value for text in texts.values() for name, value in STRING_CONSTANT.findall(text)}
    for relative, text in texts.items():
        types |= top_level_types(text)
        stems.add(os.path.basename(relative)[:-len(".swift")].split("+")[0])
        for _, key, name in key_reads(text, constants):
            if key is None:
                unresolved.add(name)
            elif long_key(key):
                keys.add(key)
    return types, stems, keys, unresolved


# The package target that holds the app's timeline logic: product code the app compiles into Release like its own
# sources, so the same naming and key rules apply to it.
APP_PACKAGE_SOURCES = os.path.join("Packages", "AstrenzaKit", "Sources", "TimelineSources")


def app_sources(root):
    """The app's own sources and those of `APP_PACKAGE_SOURCES`."""
    paths = glob.glob(os.path.join(root, "Astrenza", "**", "*.swift"), recursive=True)
    paths += glob.glob(os.path.join(root, APP_PACKAGE_SOURCES, "**", "*.swift"), recursive=True)
    return sorted(os.path.relpath(path, root) for path in paths)


def product_keys(root, excluded):
    """The keys the app sources outside `excluded` read: the long keys read in `#if DEBUG` code, the long keys read
    elsewhere (they ship in Release), and the names whose key is made at run time, each with where it is read."""
    texts = read_sources(root, app_sources(root))
    constants = {name: value for text in texts.values() for name, value in STRING_CONSTANT.findall(text)}
    debug, release, unresolved = {}, {}, {}
    for relative, text in texts.items():
        if relative in excluded:
            continue
        flags = debug_lines(text)
        for line, key, name in key_reads(text, constants):
            where = f"{relative}:{line + 1}"
            if key is None:
                unresolved.setdefault(name, []).append(where)
            elif long_key(key):
                (debug if flags[line] else release).setdefault(key, []).append(where)
    return debug, release, unresolved


def unexcluded_harness_sources(root, excluded):
    """The app sources outside `excluded` whose file name, or the name of a type they declare at any level, has a
    harness word in it: the harness, the probe or the home replay compiled into Release."""
    findings = []
    for relative in app_sources(root):
        if relative in excluded:
            continue
        if HARNESS_WORD.search(os.path.basename(relative)):
            findings.append(relative + ": file name")
        with open(os.path.join(root, relative), encoding="utf-8") as handle:
            for line in handle:
                match = DECLARATION.match(line)
                if match and HARNESS_WORD.search(match.group(2)):
                    findings.append(relative + ": " + match.group(2))
    return findings


def wholly_debug(text):
    """Whether everything `text` declares is inside one `#if DEBUG` block without an `#else`: only imports, comments
    and blank lines before it, nothing after its `#endif`."""
    lines = [line.strip() for line in text.splitlines() if line.strip() and not line.startswith(("import ", "//"))]
    if not lines or lines[0] != "#if DEBUG" or lines[-1] != "#endif":
        return False
    depth = 0
    for index, line in enumerate(lines):
        if line.startswith("#if"):
            depth += 1
        elif line.startswith("#endif"):
            depth -= 1
        elif line.startswith("#else") and depth == 1:
            return False
        if depth == 0 and index < len(lines) - 1:
            return False
    return True


def spike_kit_debug_types(directory):
    """The top-level types of the files of `directory` (the package's `TimelineSpikeKit`) that are wholly `#if DEBUG`,
    and the other files."""
    types, others = set(), []
    for path in sorted(glob.glob(os.path.join(directory, "*.swift"))):
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
        if wholly_debug(text):
            types |= top_level_types(text)
        else:
            others.append(os.path.basename(path))
    return types, others


class HarnessSourceTests(unittest.TestCase):
    """The names the check searches for come from the sources the Release configuration excludes, and every app source
    named like the harness is one of them."""

    ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)

    def app_target_settings(self, configuration):
        """The app target's build settings block of one configuration, from the project file."""
        with open(os.path.join(self.ROOT, "Astrenza.xcodeproj", "project.pbxproj"), encoding="utf-8") as handle:
            text = handle.read()
        blocks = re.findall(r"/\* " + configuration + r" \*/ = \{\s*isa = XCBuildConfiguration;\s*buildSettings = \{"
                            r"(.*?)\n\t\t\t\};", text, re.S)
        app = [block for block in blocks if "INFOPLIST_FILE = Config/Info.plist;" in block]
        self.assertEqual(len(app), 1, configuration)
        return app[0]

    def excluded_sources(self):
        block = self.app_target_settings("Release")
        match = re.search(r"EXCLUDED_SOURCE_FILE_NAMES = \((.*?)\);", block, re.S)
        self.assertIsNotNone(match, "the Release configuration excludes the harness sources")
        patterns = re.findall(r'"\$\(SRCROOT\)/([^"]+)"', match.group(1))
        return patterns, excluded_files(self.ROOT, patterns)

    def test_release_excludes_the_spike_harness_the_probe_and_the_home_replay(self):
        patterns, files = self.excluded_sources()
        for required in ["Astrenza/Timeline/Harness/*", "Astrenza/Timeline/Probe/*",
                         "Astrenza/Timeline/TimelineSpikeScreen.swift", "Astrenza/Timeline/Home/HomeReplayFeed.swift"]:
            self.assertIn(required, patterns)
        self.assertIn("Astrenza/Timeline/Harness/TimelineSpikeConfiguration.swift", files)
        self.assertIn("Astrenza/Timeline/Probe/AnchorProbe.swift", files)
        self.assertNotIn("EXCLUDED_SOURCE_FILE_NAMES", self.app_target_settings("Debug"))

    def test_every_name_the_excluded_sources_declare_is_searched_for(self):
        _, files = self.excluded_sources()
        types, stems, keys, unresolved = harness_names(self.ROOT, files)
        self.assertGreater(len(types), 50)
        self.assertEqual(sorted(types - set(check.HARNESS_TYPES)), [])
        self.assertEqual(sorted(stems - set(check.HARNESS_NAMES)), [])
        self.assertEqual(sorted(keys - set(check.HARNESS_KEYS)), [])
        self.assertEqual(sorted(unresolved), [], "a key read through a name that is no string constant")

    def test_the_first_spike_kit_file_by_name_is_kept_in_release(self):
        # A Release build's debug map names the module after its first source file (the whole module compiles as
        # one unit), even when that file compiles to nothing, so a Debug-only file first by name ships its name.
        directory = os.path.join(self.ROOT, "Packages", "AstrenzaKit", "Sources", "TimelineSpikeKit")
        first = sorted(os.path.basename(path) for path in glob.glob(os.path.join(directory, "*.swift")))[0]
        self.assertIn(first, RELEASE_SPIKE_KIT_FILES)

    def test_every_app_source_named_like_the_harness_is_excluded_from_release(self):
        _, files = self.excluded_sources()
        self.assertEqual(unexcluded_harness_sources(self.ROOT, files), [])

    def test_the_timeline_logic_package_target_is_searched_as_app_source(self):
        sources = app_sources(self.ROOT)
        self.assertIn(os.path.join(APP_PACKAGE_SOURCES, "Home", "HomeTimelineSource.swift"), sources)
        self.assertIn(os.path.join("Astrenza", "Timeline", "TimelineStore.swift"), sources)

    def test_every_long_key_the_debug_code_of_the_other_app_sources_reads_is_searched_for(self):
        _, files = self.excluded_sources()
        debug, release, unresolved = product_keys(self.ROOT, files)
        for key in ["TimelineCollectionMutant", "TimelineCollectionDiagnostics", "TimelineCollectionVerifyMeasurements",
                    "AstrenzaAccountFixture"]:
            self.assertIn(key, debug)
        self.assertEqual(sorted(set(debug) - set(check.HARNESS_KEYS)), [])
        self.assertEqual(sorted(set(release) - set(RELEASE_KEYS)), [], "a long key read in Release code")
        self.assertEqual(sorted(set(release) & set(check.HARNESS_NAMES)), [])
        self.assertEqual(sorted(set(unresolved) - set(RELEASE_MADE_KEYS)), [],
                         "a key read through a name that is no string constant")

    def test_every_type_of_the_debug_only_spike_kit_files_is_searched_for(self):
        types, others = spike_kit_debug_types(
            os.path.join(self.ROOT, "Packages", "AstrenzaKit", "Sources", "TimelineSpikeKit"))
        for name in ["DeviationEvaluator", "FlingJudge", "ProbeJudgeInput", "ProbePhaseKind", "DecayCalibration"]:
            self.assertIn(name, types)
        self.assertEqual(sorted(types - set(check.PROBE_JUDGE_TYPES) - set(check.UNSEARCHED_PROBE_JUDGE_TYPES)), [])
        self.assertEqual(sorted(set(check.UNSEARCHED_PROBE_JUDGE_TYPES) - types), [])
        self.assertEqual(sorted(set(others) - set(RELEASE_SPIKE_KIT_FILES)), [], "a file neither Debug only nor kept")
        kept = set()
        for name in others:
            with open(os.path.join(self.ROOT, "Packages", "AstrenzaKit", "Sources", "TimelineSpikeKit", name),
                      encoding="utf-8") as handle:
                kept |= top_level_types(handle.read())
        self.assertIn("AnchorPicker", kept)
        self.assertEqual(sorted(kept & set(check.HARNESS_NAMES)), [])


class PlantedHarnessSourceTests(unittest.TestCase):
    """The source rules on a synthetic app tree: what they catch, and what they do not look at."""

    PATTERNS = ["Astrenza/Timeline/Harness/*"]

    def tree(self, sources):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        for relative, text in sources.items():
            path = os.path.join(directory.name, relative)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)
        return directory.name

    def test_a_harness_source_outside_the_excluded_folders_is_found(self):
        root = self.tree({
            "Astrenza/Timeline/TimelineStressHarness.swift":
                'struct TimelineStress {\n  let on = UserDefaults.standard.bool(forKey: "TimelineStressEnabled")\n}\n',
            "Astrenza/Timeline/Stress.swift": "package struct StressProbe {}\n",
            "Astrenza/Timeline/Home/Feed.swift": "struct HomeFeed {\n  enum ReplayMode { case off }\n}\n",
            "Astrenza/Timeline/Harness/Excluded.swift": "struct ExcludedHarness {}\n",
            "Astrenza/Timeline/Row/NoteRow.swift":
                "import TimelineSpikeKit\n\nstruct NoteRow { let pick = AnchorPicker() }\n",
        })
        self.assertEqual(unexcluded_harness_sources(root, excluded_files(root, self.PATTERNS)), [
            "Astrenza/Timeline/Home/Feed.swift: ReplayMode", "Astrenza/Timeline/Stress.swift: StressProbe",
            "Astrenza/Timeline/TimelineStressHarness.swift: file name",
        ])

    def test_package_and_open_types_and_keys_read_through_a_constant_are_derived(self):
        root = self.tree({
            "Astrenza/Timeline/Harness/Planted.swift": (
                "package struct PlantedPackageType {}\n"
                "open class PlantedOpenType {}\n"
                "#if DEBUG\n  public final class PlantedDebugType {}\n#endif\n"
                "enum PlantedKeys {\n"
                '  static let stress: String = "PlantedStaticLaunchKey"\n'
                "}\n"
                "struct PlantedReader {\n"
                '  let plantedKey = "PlantedLongLaunchKey"\n'
                "  func read(_ defaults: UserDefaults) {\n"
                "    _ = defaults.bool(forKey: plantedKey)\n"
                "    _ = defaults.bool(forKey: PlantedKeys.stress)\n"
                '    _ = defaults.bool(forKey: "ShortKey")\n'
                "    _ = defaults.data(forKey: key(seed: 1))\n"
                "    _ = defaults.data(forKey: Self.key(seed: 1))\n"
                "    _ = try container.decode(Int.self, forKey: .seed)\n"
                "    _ = defaults.bool(forKey: unknownKey)\n"
                "  }\n"
                "}\n"),
        })
        types, stems, keys, unresolved = harness_names(root, excluded_files(root, self.PATTERNS))
        self.assertEqual(sorted(types), [
            "PlantedDebugType", "PlantedKeys", "PlantedOpenType", "PlantedPackageType", "PlantedReader"])
        self.assertEqual(sorted(stems), ["Planted"])
        self.assertEqual(sorted(keys), ["PlantedLongLaunchKey", "PlantedStaticLaunchKey"])
        self.assertEqual(sorted(unresolved), ["unknownKey"])

    def test_keys_with_punctuation_are_derived_as_literals_and_through_constants(self):
        root = self.tree({
            "Astrenza/Timeline/Harness/Dotted.swift": (
                "struct DottedReader {\n"
                '  static let exportKey = "Timeline.Probe.ExportPath"\n'
                "  func read(_ defaults: UserDefaults) {\n"
                '    _ = defaults.string(forKey: "Timeline.Probe.ExportDirectory")\n'
                "    _ = defaults.string(forKey: Self.exportKey)\n"
                '    _ = defaults.string(forKey: "Timeline-Probe/Export Name")\n'
                '    _ = defaults.string(forKey: "Timeline.Probe.\\(seed).Export")\n'
                "  }\n"
                "}\n"),
        })
        _, _, keys, unresolved = harness_names(root, excluded_files(root, self.PATTERNS))
        self.assertEqual(sorted(keys), [
            "Timeline-Probe/Export Name", "Timeline.Probe.ExportDirectory", "Timeline.Probe.ExportPath"])
        self.assertEqual(sorted(unresolved), ["Timeline.Probe.\\(seed).Export"])

    def test_long_keys_of_product_sources_are_derived_by_where_they_are_compiled(self):
        root = self.tree({
            "Astrenza/Timeline/Collection/RowHeightCache.swift": (
                "struct RowHeightCache {\n"
                "  #if DEBUG\n"
                '    static let exports = UserDefaults.standard.bool(forKey: "TimelineCollectionProbeExport")\n'
                '    static let dotted = UserDefaults.standard.bool(forKey: "Timeline.Collection.Export")\n'
                "  #else\n"
                '    static let shipped = UserDefaults.standard.bool(forKey: "TimelineCollectionShipped")\n'
                "  #endif\n"
                '  static let alsoShipped = UserDefaults.standard.bool(forKey: "TimelineCollectionAlsoShipped")\n'
                '  static let short = UserDefaults.standard.bool(forKey: "ShortKey")\n'
                "  func drop(_ heights: inout [Int: Double], lower: Int) { heights.removeValue(forKey: lower) }\n"
                "  func made(_ defaults: UserDefaults) { _ = defaults.data(forKey: madeKey) }\n"
                "}\n"),
            "Astrenza/Account/Fixture.swift": (
                "#if DEBUG\n"
                "  struct Fixture {\n"
                '    static let launchArgument = "-AstrenzaPlantedFixture"\n'
                '    static let suffixes = ["-wal", "-shm"]\n'
                "  }\n"
                "#endif\n"),
            "Astrenza/Timeline/Harness/Excluded.swift": 'let key = "TimelineExcludedOnlyKey"\n',
        })
        debug, release, unresolved = product_keys(root, excluded_files(root, self.PATTERNS))
        self.assertEqual(sorted(debug), [
            "AstrenzaPlantedFixture", "Timeline.Collection.Export", "TimelineCollectionProbeExport"])
        self.assertEqual(sorted(release), ["TimelineCollectionAlsoShipped", "TimelineCollectionShipped"])
        self.assertEqual(debug["TimelineCollectionProbeExport"], ["Astrenza/Timeline/Collection/RowHeightCache.swift:3"])
        self.assertEqual(sorted(unresolved), ["madeKey"])

    def test_a_spike_kit_file_is_debug_only_when_one_debug_block_holds_all_it_declares(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        for name, text in {
            "Judge.swift": "import Foundation\n\n// Why.\n#if DEBUG\n  public struct PlantedJudge {}\n  #if os(iOS)\n"
                           "    struct PlantedNested {}\n  #endif\n#endif\n",
            "Kept.swift": "import Foundation\n\npublic struct PlantedKept {}\n",
            "Tail.swift": "#if DEBUG\n  struct PlantedTail {}\n#endif\nstruct PlantedAfter {}\n",
            "Else.swift": "#if DEBUG\n  struct PlantedDebug {}\n#else\n  struct PlantedRelease {}\n#endif\n",
            "Release.swift": "#if !DEBUG\n  struct PlantedReleaseOnly {}\n#endif\n",
        }.items():
            with open(os.path.join(directory.name, name), "w", encoding="utf-8") as handle:
                handle.write(text)
        types, others = spike_kit_debug_types(directory.name)
        self.assertEqual(sorted(types), ["PlantedJudge", "PlantedNested"])
        self.assertEqual(others, ["Else.swift", "Kept.swift", "Release.swift", "Tail.swift"])


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.artifact = Artifact(directory.name)

    def assertFailsClosed(self, result, reason):
        status, error = result
        self.assertEqual(status, 2, error)
        self.assertIn(reason, error)

    def test_a_clean_artifact_passes_and_every_macho_is_inspected(self):
        self.artifact.write("Frameworks/Helper.framework/Helper", MACHO)
        tools = FakeTools()
        self.assertEqual(self.artifact.check(tools), (0, ""))
        inspected = sorted({path for _, path, _ in tools.calls})
        self.assertEqual(inspected, ["Astrenza", "Helper"])

    def test_the_planted_signer_leak_fails(self):
        # The positive control: the test signer compiled into the app leaves its type metadata.
        tools = FakeTools(nm=CLEAN_NM + "0000 S _$s16NostrTestSupport0B6SignerVMn\n")
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 1)
        self.assertIn("NostrTestSupport0B6SignerVMn", error)

    def test_a_bare_force_load_symbol_fails(self):
        tools = FakeTools(nm=CLEAN_NM + "0000 S __swift_FORCE_LOAD_$_swiftXPC_$_RelayWorld\n")
        self.assertEqual(self.artifact.check(tools)[0], 1)

    def test_a_linked_library_name_fails(self):
        tools = FakeTools(otool=CLEAN_OTOOL + "\t@rpath/DebugTimelineWorld.framework/DebugTimelineWorld (1.0.0)\n")
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 1)
        self.assertIn("otool -L", error)

    def test_a_leak_in_a_nested_macho_fails(self):
        helper = self.artifact.write("Frameworks/Helper.framework/Helper", MACHO)
        tools = FakeTools(nm=lambda path, _: CLEAN_NM + ("0000 T _FakeRelay_start\n" if path == helper else ""))
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 1)
        self.assertIn("Frameworks/Helper.framework/Helper: nm (arm64)", error)

    def test_a_name_in_any_file_of_the_bundle_fails(self):
        self.artifact.write("Resources/notes.json", b'{"module": "FakeRelay"}')
        self.assertEqual(self.artifact.check()[0], 1)

    def test_a_name_in_a_bundle_path_fails(self):
        # A resource bundle carries its module's name although its files hold none (neutral content).
        self.artifact.write("AstrenzaKit_RelayWorld.bundle/events.json", b'{"events": []}')
        status, error = self.artifact.check()
        self.assertEqual(status, 1)
        self.assertIn("AstrenzaKit_RelayWorld.bundle: path: RelayWorld", error)
        self.assertNotIn("events.json", error)

    def test_a_name_in_a_file_or_directory_name_anywhere_in_the_bundle_fails(self):
        for relative, finding in [
            ("Resources/FakeRelay-trace.json", "Resources/FakeRelay-trace.json: path: FakeRelay"),
            ("PlugIns/DebugTimelineWorld/readme.txt", "PlugIns/DebugTimelineWorld: path: DebugTimelineWorld"),
            ("Frameworks/NostrTestSupport.framework/Info.plist",
             "Frameworks/NostrTestSupport.framework: path: NostrTestSupport"),
        ]:
            with self.subTest(relative=relative):
                directory = tempfile.TemporaryDirectory()
                self.addCleanup(directory.cleanup)
                artifact = Artifact(directory.name)
                artifact.write(relative, b"neutral\n")
                status, error = artifact.check()
                self.assertEqual(status, 1)
                self.assertIn(finding, error)

    def test_a_symbolic_link_with_a_module_name_fails_closed_and_names_it(self):
        os.symlink("Assets.car", os.path.join(self.artifact.bundle, "RelayWorld.car"))
        self.assertFailsClosed(self.artifact.check(), "Astrenza.app/RelayWorld.car: a symbolic link")

    def test_an_object_file_in_the_link_inputs_fails(self):
        self.artifact.write_link_list("/build/Astrenza.o\n/build/DebugTimelineWorld.build/DebugTimelineWorld.o\n")
        status, error = self.artifact.check()
        self.assertEqual(status, 1)
        self.assertIn("DebugTimelineWorld.o", error)

    def test_an_absent_bundle_fails_closed(self):
        status, error = self.artifact.check(bundle=self.artifact.bundle + "-missing")
        self.assertEqual(status, 2)
        self.assertIn("no app bundle", error)

    def test_an_absent_executable_fails_closed(self):
        os.remove(os.path.join(self.artifact.bundle, "Astrenza"))
        self.assertFailsClosed(self.artifact.check(), "no main executable")

    def test_a_bundle_without_an_executable_name_fails_closed(self):
        self.artifact.write_plist({"CFBundleName": "Astrenza"})
        self.assertFailsClosed(self.artifact.check(), "no CFBundleExecutable")

    def test_an_executable_name_that_is_not_a_plain_file_name_fails_closed(self):
        self.artifact.write("Frameworks/Helper.framework/Helper", MACHO)
        for name in ["../Astrenza", "Frameworks/Helper.framework/Helper", "", ".", 7]:
            self.artifact.write_plist({"CFBundleExecutable": name})
            status, error = self.artifact.check()
            self.assertEqual(status, 2, name)
            self.assertIn("is not a file name", error, name)

    def test_an_executable_that_is_a_directory_fails_closed(self):
        os.remove(os.path.join(self.artifact.bundle, "Astrenza"))
        self.artifact.write("Astrenza/Astrenza", MACHO)
        status, error = self.artifact.check()
        self.assertEqual(status, 2)
        self.assertIn("no main executable", error)

    def test_a_symlinked_main_executable_fails_closed(self):
        # It reaches a Mach-O outside the bundle, which the check must not pass uninspected.
        outside = os.path.join(os.path.dirname(self.artifact.bundle), "outside")
        with open(outside, "wb") as handle:
            handle.write(MACHO)
        os.remove(os.path.join(self.artifact.bundle, "Astrenza"))
        os.symlink(outside, os.path.join(self.artifact.bundle, "Astrenza"))
        tools = FakeTools(nm=CLEAN_NM + "0000 T _NostrTestSupportGateMarker\n")
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 2)
        self.assertIn("symbolic link", error)

    def test_any_symbolic_link_in_the_bundle_fails_closed(self):
        # A link to a file inside the bundle, a link to a directory outside it (which a walk would not enter), and a
        # dangling link.
        outside = os.path.join(os.path.dirname(self.artifact.bundle), "outside-frameworks")
        os.makedirs(outside)
        with open(os.path.join(outside, "Helper"), "wb") as handle:
            handle.write(MACHO)
        for relative, target in [
            ("Copy.car", os.path.join(self.artifact.bundle, "Assets.car")),
            ("Frameworks", outside),
            ("Dangling", os.path.join(outside, "missing")),
        ]:
            path = os.path.join(self.artifact.bundle, relative)
            os.symlink(target, path)
            status, error = self.artifact.check()
            self.assertEqual(status, 2, relative)
            self.assertIn("symbolic link", error, relative)
            os.remove(path)
        self.assertEqual(self.artifact.check()[0], 0)

    def test_a_bundle_that_is_a_symbolic_link_fails_closed(self):
        link = self.artifact.bundle + "-link"
        os.symlink(self.artifact.bundle, link)
        for path in [link, link + "/"]:
            status, error = self.artifact.check(bundle=path)
            self.assertEqual(status, 2, path)
            self.assertIn("the app bundle is a symbolic link", error, path)

    def test_a_special_file_in_the_bundle_fails_closed(self):
        os.mkfifo(os.path.join(self.artifact.bundle, "pipe"))
        status, error = self.artifact.check()
        self.assertEqual(status, 2)
        self.assertIn("not a regular file or directory", error)

    def test_a_main_executable_left_uninspected_fails_closed(self):
        # The scan and the executable check judge Mach-O files the same way; if they ever disagreed, the main
        # executable (or every file) would be skipped, which must not pass.
        self.artifact.write("Astrenza", b"plain text where the app should be\n")
        with mock.patch.object(check, "is_macho", return_value=True):
            status, error = self.artifact.check()
            self.assertEqual((status, "no Mach-O file inspected" in error), (2, True))
            self.artifact.write("Frameworks/Helper.framework/Helper", MACHO)
            status, error = self.artifact.check()
            self.assertEqual((status, "the main executable was not inspected" in error), (2, True))

    def test_an_executable_that_is_not_macho_fails_closed(self):
        self.artifact.write("Astrenza", b"plain text where the app should be\n")
        status, error = self.artifact.check()
        self.assertEqual(status, 2)
        self.assertIn("not a Mach-O file", error)

    def test_a_main_executable_that_is_not_of_file_type_execute_fails_closed(self):
        # An object file, a library or a loadable bundle at the CFBundleExecutable path is no app executable.
        for file_type in ["OBJECT", "DYLIB", "BUNDLE", "DYLINKER", "KEXT_BUNDLE"]:
            status, error = self.artifact.check(FakeTools(header=header(file_type)))
            self.assertEqual(status, 2, file_type)
            self.assertIn(f"Mach-O file type {file_type}, not EXECUTE, for architecture arm64", error, file_type)

    def test_only_the_main_executable_must_be_of_file_type_execute(self):
        self.artifact.write("Frameworks/Helper.framework/Helper", MACHO)
        tools = FakeTools(header=lambda path, _: header("EXECUTE" if path.endswith("Astrenza") else "DYLIB"))
        self.assertEqual(self.artifact.check(tools), (0, ""))
        self.assertEqual([call for call in tools.calls if call[0] == "otool -hv"], [("otool -hv", "Astrenza", "arm64")])

    def test_one_architecture_of_the_main_executable_that_is_not_execute_fails_closed(self):
        self.artifact.write("Astrenza", FAT_MACHO)
        for other in ["x86_64", "arm64"]:
            tools = FakeTools(
                lipo="x86_64 arm64\n", header=lambda _, arch: header("OBJECT" if arch == other else "EXECUTE"))
            status, error = self.artifact.check(tools)
            self.assertEqual(status, 2, other)
            self.assertIn(f"Mach-O file type OBJECT, not EXECUTE, for architecture {other}", error, other)

    def test_a_main_executable_header_otool_cannot_read_fails_closed(self):
        # `otool -arch <arch> -hv` exits 0 with no output for an architecture the file lacks, and with "is not an object
        # file" for a file it cannot read.
        for output in ["", "Astrenza:\n", "Astrenza: is not an object file\n", header() + header(),
                       "Astrenza:\nMach header\n", "Astrenza:\nMach header\n      magic  cputype\nMH_MAGIC_64 ARM64\n"]:
            status, error = self.artifact.check(FakeTools(header=output))
            self.assertEqual(status, 2, output)
            self.assertIn("otool -hv lists no single Mach-O header for architecture arm64", error, output)
        self.assertFailsClosed(self.artifact.check(FakeTools(header_status=1)), "otool -arch arm64 -hv")

    def test_a_failing_nm_fails_closed(self):
        self.assertFailsClosed(self.artifact.check(FakeTools(nm_status=1)), "nm -arch arm64 -a")

    def test_a_failing_otool_fails_closed(self):
        self.assertFailsClosed(self.artifact.check(FakeTools(otool_status=1)), "otool -arch arm64 -L")

    def test_a_missing_tool_fails_closed(self):
        self.assertFailsClosed(self.artifact.check(FakeTools(missing="nm")), "nm: nm")

    def test_an_empty_symbol_table_fails_closed(self):
        status, error = self.artifact.check(FakeTools(nm="\n"))
        self.assertEqual(status, 2)
        self.assertIn("empty symbol table for architecture arm64", error)

    def test_a_symbol_table_of_architecture_headings_only_fails_closed(self):
        # `nm -arch all -a` of a universal file without symbols prints only the headings (and "no symbols" on
        # stderr) and exits 0.
        self.artifact.write("Frameworks/Empty.dylib", FAT_MACHO)
        dylib = os.path.join(self.artifact.bundle, "Frameworks", "Empty.dylib")
        headings = f"\n{dylib} (for architecture x86_64):\n\n{dylib} (for architecture arm64):\n"
        tools = FakeTools(
            lipo=lambda path, _: "x86_64 arm64\n" if path == dylib else "arm64\n",
            nm=lambda path, _: headings if path == dylib else CLEAN_NM)
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 2)
        self.assertIn("Frameworks/Empty.dylib: empty symbol table for architecture x86_64", error)

    def test_every_architecture_is_inspected_on_its_own(self):
        self.artifact.write("Astrenza", FAT_MACHO)
        tools = FakeTools(lipo="x86_64 arm64\n")
        self.assertEqual(self.artifact.check(tools)[0], 0)
        self.assertEqual(
            [call for call in tools.calls if call[0] != "lipo"],
            [("otool -hv", "Astrenza", "x86_64"), ("nm", "Astrenza", "x86_64"), ("otool -L", "Astrenza", "x86_64"),
             ("otool -hv", "Astrenza", "arm64"), ("nm", "Astrenza", "arm64"), ("otool -L", "Astrenza", "arm64")])

    def test_one_architecture_without_symbols_fails_closed(self):
        self.artifact.write("Astrenza", FAT_MACHO)
        for empty in ["x86_64", "arm64"]:
            tools = FakeTools(lipo="x86_64 arm64\n", nm=lambda _, arch: "" if arch == empty else CLEAN_NM)
            status, error = self.artifact.check(tools)
            self.assertEqual(status, 2, empty)
            self.assertIn(f"empty symbol table for architecture {empty}", error)

    def test_a_leak_in_one_architecture_fails(self):
        self.artifact.write("Astrenza", FAT_MACHO)
        tools = FakeTools(
            lipo="x86_64 arm64\n",
            nm=lambda _, arch: CLEAN_NM + ("0000 T _RelayWorld_step\n" if arch == "arm64" else ""))
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 1)
        self.assertIn("Astrenza: nm (arm64): 0000 T _RelayWorld_step", error)

    def test_architectures_that_do_not_match_the_header_fail_closed(self):
        self.artifact.write("Astrenza", FAT_MACHO)
        for archs in ["arm64\n", "x86_64 arm64 arm64e\n", "arm64 arm64\n", ""]:
            status, error = self.artifact.check(FakeTools(lipo=archs))
            self.assertEqual(status, 2, archs)
            self.assertIn("the header declares 2 slice(s)", error, archs)

    def test_a_failing_lipo_fails_closed(self):
        self.assertFailsClosed(self.artifact.check(FakeTools(lipo_status=1)), "lipo -archs")
        self.assertFailsClosed(self.artifact.check(FakeTools(missing="lipo")), "lipo: lipo")

    def test_missing_link_inputs_fail_closed(self):
        os.remove(self.artifact.link_list)
        self.assertFailsClosed(self.artifact.check(), "no link file list")

    def test_an_empty_link_file_list_fails_closed(self):
        self.artifact.write_link_list("")
        self.assertFailsClosed(self.artifact.check(), "empty link file list")

    def unreadable(self, path, mode=0):
        """Makes a file or directory unreadable for this test (restored for the cleanup)."""
        if os.geteuid() == 0:
            self.skipTest("root reads every directory")
        os.chmod(path, mode)
        self.addCleanup(os.chmod, path, 0o755)

    def harness_link_list(self, directory):
        """A second link file list in `directory` that names a harness object."""
        os.makedirs(directory, exist_ok=True)
        path = os.path.join(directory, "Astrenza.LinkFileList")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("/build/Astrenza.o\n/build/NostrTestSupport.build/Objects-normal/arm64/TestSigner.o\n")
        return path

    def test_a_harness_object_in_a_second_link_file_list_fails(self):
        # The control for the two cases below: the same list in a regular directory is read.
        self.harness_link_list(os.path.join(self.artifact.build, "Objects-normal", "x86_64"))
        status, error = self.artifact.check()
        self.assertEqual(status, 1)
        self.assertIn("NostrTestSupport.build/Objects-normal/arm64/TestSigner.o", error)

    def test_a_link_file_list_in_a_symlinked_directory_fails_closed(self):
        # `os.walk` does not enter a symbolic link to a directory, so a list behind one would go unread.
        outside = os.path.join(os.path.dirname(self.artifact.build), "outside-objects")
        self.harness_link_list(outside)
        os.symlink(outside, os.path.join(self.artifact.build, "Objects-linked"))
        self.assertFailsClosed(self.artifact.check(), "Astrenza.build/Objects-linked: a symbolic link in the build "
                                                      "directory")

    def test_a_link_file_list_in_an_unreadable_directory_fails_closed(self):
        directory = os.path.join(self.artifact.build, "Objects-normal", "x86_64")
        self.harness_link_list(directory)
        self.unreadable(directory)
        self.assertFailsClosed(self.artifact.check(), "Objects-normal/x86_64: cannot read")

    def test_an_entry_that_cannot_be_read_fails_closed(self):
        # A directory that can be listed but not searched (mode 0400): the walk sees its entries but cannot `lstat`
        # them. Skipping them would leave a link file list or a bundle file that names a harness module unread.
        build_directory = os.path.join(self.artifact.build, "Objects-normal", "x86_64")
        self.harness_link_list(build_directory)
        self.unreadable(build_directory, 0o400)
        self.assertFailsClosed(self.artifact.check(), "Objects-normal/x86_64/Astrenza.LinkFileList: cannot read")
        os.chmod(build_directory, 0o755)
        bundle_directory = os.path.dirname(self.artifact.write("Resources/notes.txt", b"FakeRelay"))
        self.unreadable(bundle_directory, 0o400)
        self.assertFailsClosed(self.artifact.check(), "Resources/notes.txt: cannot read")

    def test_any_symbolic_link_or_special_file_in_the_build_directory_fails_closed(self):
        for relative, make, reason in [
            ("Astrenza.LinkFileList", lambda path: os.symlink(self.artifact.link_list, path), "a symbolic link"),
            ("Dangling.LinkFileList", lambda path: os.symlink(path + "-missing", path), "a symbolic link"),
            ("Script-1.sh", lambda path: os.symlink(self.artifact.link_list, path), "a symbolic link"),
            ("pipe", os.mkfifo, "not a regular file or directory"),
            ("Pipe.LinkFileList", os.mkfifo, "not a regular file or directory"),
        ]:
            path = os.path.join(self.artifact.build, relative)
            make(path)
            status, error = self.artifact.check()
            self.assertEqual(status, 2, relative)
            self.assertIn(f"Astrenza.build/{relative}: {reason}", error, relative)
            os.remove(path)
        self.assertEqual(self.artifact.check()[0], 0)

    def test_a_link_file_list_that_is_a_directory_fails_closed(self):
        os.makedirs(os.path.join(self.artifact.build, "Folder.LinkFileList"))
        self.assertFailsClosed(self.artifact.check(), "Folder.LinkFileList: not a regular file")

    def test_a_build_directory_that_is_a_symbolic_link_fails_closed(self):
        link = self.artifact.build + "-link"
        os.symlink(self.artifact.build, link)
        for path in [link, link + "/"]:
            self.assertFailsClosed(self.artifact.check(build=path), "the build directory is a symbolic link")

    def test_an_unreadable_bundle_directory_fails_closed(self):
        directory = os.path.dirname(self.artifact.write("Frameworks/Helper.framework/Helper", MACHO))
        self.unreadable(directory)
        self.assertFailsClosed(self.artifact.check(), "Frameworks/Helper.framework: cannot read")

    def test_a_malformed_info_plist_fails_closed(self):
        # Each fails closed (exit 2) with a reason, never with a traceback and the findings status.
        for data, reason in [
            (b"<?xml version=\"1.0\"?><plist><dict><key>CFBundleExecutable</key>", "ExpatError"),
            (b"<plist><dict><key>CFBundleExecutable</key><string>Astrenza</dict></plist>", "ExpatError"),
            (b"bplist00\xff\xff\xff\xff truncated", "not a readable property list"),
            (b"", "not a readable property list"),
            (b"\x00\x01 not a property list", "not a readable property list"),
            (plistlib.dumps(["CFBundleExecutable", "Astrenza"]), "no CFBundleExecutable"),
        ]:
            self.artifact.write("Info.plist", data)
            status, error = self.artifact.check()
            self.assertEqual(status, 2, data)
            self.assertIn(reason, error, data)
            self.assertNotIn("Traceback", error, data)

    def test_an_unreadable_file_fails_closed(self):
        for relative in ["Info.plist", "Assets.car", "Astrenza"]:
            with self.subTest(relative=relative):
                self.setUp()
                self.unreadable(os.path.join(self.artifact.bundle, relative))
                status, error = self.artifact.check()
                self.assertEqual(status, 2)
                self.assertIn(f"Astrenza.app/{relative}: cannot read", error)
                self.assertNotIn("Traceback", error)

    def test_an_unreadable_link_file_list_fails_closed(self):
        self.unreadable(self.artifact.link_list)
        self.assertFailsClosed(self.artifact.check(), "arm64/Astrenza.LinkFileList: cannot read")

    def test_tool_output_that_is_not_utf8_is_still_searched(self):
        # Module names are ASCII; a byte that is not UTF-8 around one hides nothing.
        tool = os.path.join(os.path.dirname(self.artifact.bundle), "printer")
        with open(tool, "w", encoding="utf-8") as handle:
            handle.write("#!/bin/sh\nprintf '0000 T _\\377\\376FakeRelay_start\\n'\n")
        os.chmod(tool, 0o755)
        self.assertIn("FakeRelay_start", check.run_tool([tool]))

    def test_an_unforeseen_error_fails_closed(self):
        with mock.patch.object(check, "walk_bundle", side_effect=RuntimeError("unforeseen")):
            status, error = self.artifact.check()
        self.assertEqual(status, 2)
        self.assertIn("could not be inspected", error)
        self.assertIn("RuntimeError: unforeseen", error)

    def test_a_missing_build_directory_fails_closed(self):
        status, error = self.artifact.check(build=self.artifact.build + "-missing")
        self.assertEqual(status, 2)
        self.assertIn("no build directory", error)

    def test_the_link_inputs_of_every_target_are_inspected(self):
        extension = Artifact(os.path.join(os.path.dirname(self.artifact.build), "extension"))
        tools = FakeTools()
        with mock.patch.object(check.subprocess, "run", tools.run), contextlib.redirect_stderr(io.StringIO()):
            with contextlib.redirect_stdout(io.StringIO()) as output:
                paths = ["check", self.artifact.bundle, self.artifact.build, extension.build]
                self.assertEqual(check.main(paths), 0)
                self.assertIn("2 link file list(s)", output.getvalue())
                extension.write_link_list("/build/NostrTestSupport.build/TestSigner.o\n")
                self.assertEqual(check.main(paths), 1)
                self.assertEqual(check.main(paths + [extension.build + "-missing"]), 2)

    def test_the_usage_needs_both_paths(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(check.main(["check", self.artifact.bundle]), 2)


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "needs Xcode's clang, lipo, nm and otool")
class RealBinaryTests(unittest.TestCase):
    """The check on real Mach-O files built here, with the real tools. The marker is a synthetic symbol."""

    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(directory.cleanup)
        cls.root = directory.name
        sources = {
            "clean.c": "int main(void) { return 0; }\n",
            "marker.c": "int NostrTestSupportGateMarker(void) { return 0; }\n"
                        "int main(void) { return NostrTestSupportGateMarker(); }\n",
            "harness.c": "const char *key = \"TimelineReportCopyDirectory\";\n"
                         "int main(void) { return key[0] == 0; }\n",
            "helper.c": "int helper(void) { return 0; }\n",
            "empty.c": "",
        }
        for name, text in sources.items():
            with open(os.path.join(cls.root, name), "w", encoding="utf-8") as handle:
                handle.write(text)
        cls.clean = cls.compile("clean.c", "arm64")
        cls.marker = cls.compile("marker.c", "arm64")
        cls.harness = cls.compile("harness.c", "arm64")
        cls.object = cls.compile("clean.c", "arm64", kind="object")
        cls.executable_and_object = cls.lipo(
            "executable-and-object", cls.clean, cls.compile("clean.c", "x86_64", kind="object"))
        slices = {
            (name, arch): cls.compile(name, arch, kind="dylib")
            for name in ["helper.c", "empty.c"] for arch in ["x86_64", "arm64"]
        }
        cls.universal_empty = cls.lipo("empty", slices["empty.c", "x86_64"], slices["empty.c", "arm64"])
        cls.universal_helper = cls.lipo("helper", slices["helper.c", "x86_64"], slices["helper.c", "arm64"])
        cls.half_empty = {
            "arm64": cls.lipo("empty-arm64", slices["helper.c", "x86_64"], slices["empty.c", "arm64"]),
            "x86_64": cls.lipo("empty-x86_64", slices["empty.c", "x86_64"], slices["helper.c", "arm64"]),
        }

    @classmethod
    def compile(cls, source, arch, kind="executable"):
        """An executable, a `dylib` or a relocatable `object` (`clang -c`) for the iOS Simulator."""
        suffix = {"executable": "", "dylib": ".dylib", "object": ".o"}[kind]
        output = os.path.join(cls.root, f"{source[:-2]}-{arch}{suffix}")
        subprocess.run(
            ["xcrun", "--sdk", "iphonesimulator", "clang", "-target", f"{arch}-apple-ios17.0-simulator"]
            + {"executable": [], "dylib": ["-dynamiclib"], "object": ["-c"]}[kind]
            + [os.path.join(cls.root, source), "-o", output],
            check=True, capture_output=True)
        return output

    @classmethod
    def lipo(cls, name, *slices):
        output = os.path.join(cls.root, f"{name}.dylib")
        subprocess.run(["xcrun", "lipo", "-create", *slices, "-output", output], check=True, capture_output=True)
        return output

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.artifact = Artifact(directory.name)
        shutil.copyfile(self.clean, os.path.join(self.artifact.bundle, "Astrenza"))

    def check(self):
        error = io.StringIO()
        with contextlib.redirect_stderr(error), contextlib.redirect_stdout(io.StringIO()):
            status = check.main(["check", self.artifact.bundle, self.artifact.build])
        return status, error.getvalue()

    def embed(self, dylib):
        os.makedirs(os.path.join(self.artifact.bundle, "Frameworks"))
        shutil.copyfile(dylib, os.path.join(self.artifact.bundle, "Frameworks", "Embedded.dylib"))

    def test_a_clean_executable_and_a_universal_dylib_with_symbols_pass(self):
        self.embed(self.universal_helper)
        self.assertEqual(self.check(), (0, ""))

    def test_the_marker_in_the_main_executable_fails(self):
        shutil.copyfile(self.marker, os.path.join(self.artifact.bundle, "Astrenza"))
        status, error = self.check()
        self.assertEqual(status, 1)
        self.assertIn("Astrenza: nm (arm64):", error)
        self.assertIn("_NostrTestSupportGateMarker", error)

    def test_a_harness_launch_argument_in_the_main_executable_fails(self):
        shutil.copyfile(self.harness, os.path.join(self.artifact.bundle, "Astrenza"))
        status, error = self.check()
        self.assertEqual(status, 1)
        self.assertIn("Astrenza: bytes: TimelineReportCopyDirectory", error)

    def test_a_symlinked_main_executable_reaching_the_marker_fails_closed(self):
        executable = os.path.join(self.artifact.bundle, "Astrenza")
        os.remove(executable)
        os.symlink(self.marker, executable)
        status, error = self.check()
        self.assertEqual(status, 2)
        self.assertIn("symbolic link", error)

    def test_a_relocatable_object_as_the_main_executable_fails_closed(self):
        # A clean `clang -c` object at the CFBundleExecutable path is a Mach-O file with symbols, but no app.
        shutil.copyfile(self.object, os.path.join(self.artifact.bundle, "Astrenza"))
        status, error = self.check()
        self.assertEqual(status, 2)
        self.assertIn("Astrenza: the main executable is Mach-O file type OBJECT, not EXECUTE, for architecture arm64",
                      error)

    def test_a_dylib_as_the_main_executable_fails_closed(self):
        shutil.copyfile(self.universal_helper, os.path.join(self.artifact.bundle, "Astrenza"))
        status, error = self.check()
        self.assertEqual(status, 2)
        self.assertIn("Mach-O file type DYLIB, not EXECUTE, for architecture x86_64", error)

    def test_a_universal_main_executable_with_an_object_slice_fails_closed(self):
        # The arm64 slice is an executable, the x86_64 slice a relocatable object.
        shutil.copyfile(self.executable_and_object, os.path.join(self.artifact.bundle, "Astrenza"))
        status, error = self.check()
        self.assertEqual(status, 2)
        self.assertIn("Mach-O file type OBJECT, not EXECUTE, for architecture x86_64", error)

    def test_a_universal_dylib_with_empty_symbol_tables_fails_closed(self):
        self.embed(self.universal_empty)
        status, error = self.check()
        self.assertEqual(status, 2)
        self.assertIn("Frameworks/Embedded.dylib: empty symbol table for architecture", error)

    def test_a_universal_dylib_with_one_empty_slice_fails_closed(self):
        for empty, dylib in self.half_empty.items():
            with self.subTest(empty=empty):
                self.setUp()
                self.embed(dylib)
                status, error = self.check()
                self.assertEqual(status, 2)
                self.assertIn(f"empty symbol table for architecture {empty}", error)


class MakeTargetTests(unittest.TestCase):
    ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)

    def dry_run(self, destination):
        return subprocess.run(
            ["make", "-n", "-C", self.ROOT, "check-release-symbols", f"DESTINATION={destination}"],
            capture_output=True, text=True, check=True).stdout.splitlines()

    def test_the_target_removes_the_artifact_builds_release_and_checks_bundle_and_link_inputs(self):
        for destination, platform in [
            ("platform=iOS Simulator,name=iPhone 17", "iphonesimulator"),
            ("generic/platform=iOS", "iphoneos"),
        ]:
            app = f"DerivedData/Build/Products/Release-{platform}/Astrenza.app"
            project = f"DerivedData/Build/Intermediates.noindex/Astrenza.build/Release-{platform}"
            builds = f"'{project}/Astrenza.build' '{project}/NotificationService.build'"
            lines = [line for line in self.dry_run(destination) if not line.startswith("make")]
            self.assertEqual(lines[0], f"rm -rf '{app}' {builds}", destination)
            self.assertIn("CODE_SIGNING_ALLOWED=NO -configuration Release build", lines[1], destination)
            self.assertEqual(lines[2], f"python3 scripts/check_release_symbols.py '{app}' {builds}", destination)


if __name__ == "__main__":
    unittest.main()
