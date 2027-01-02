"""Searches the Release app bundle and its link file lists for the four module names and for the spike harness and
probe names (decision 0002, "Debug harness" for the modules, "Release harness" for the harness names).

The debug timeline harness (`DebugTimelineWorld`: the world loop, the fake relays and the throwaway-key test signer) is
linked by the test bundles only (`AstrenzaTests`, `AstrenzaUITests`); the app target does not link it. The app's own
spike harness, anchor probe and home replay, and its page of design samples, are compiled into Debug builds only: the
Release configuration excludes their sources (`EXCLUDED_SOURCE_FILE_NAMES`). This searches a built app for the four
module names (`NostrTestSupport`, `FakeRelay`, `RelayWorld`, `DebugTimelineWorld`) and for the harness names
(`HARNESS_NAMES`: every type those sources declare at top level and every file name they compile to, the launch argument
keys longer than 15 bytes that they or the Debug-only code of the other app sources read, and every type of the probe's
judges and scenarios, which `TimelineSpikeKit` compiles only in debug builds), and inspects these, and nothing else:

- the bytes of every file of the app bundle (a name, bare or mangled: force-load symbols, debug-map rows, type metadata
  and reflection strings carry the bare module name, so a bare search covers the mangled forms too);
- the name of every file and directory of the bundle (a resource bundle such as `AstrenzaKit_RelayWorld.bundle` carries
  its module's name even when its files do not);
- `nm -a` and `otool -L` of every architecture slice of every Mach-O file of the bundle (thin or universal);
- every `*.LinkFileList` under the build directories of the app target and of its extension (an object file of one of
  the modules).

It fails (exit 1) when it finds one of the names. It fails closed (exit 2, never a pass) when it cannot inspect them in
full:

- a missing bundle, a bundle that is a symbolic link, or one that holds a symbolic link (to a file or a directory),
  anything other than regular files and directories, a directory it cannot list, or an entry whose status (`lstat`) or
  a file whose bytes it cannot read. An iOS app bundle has no link, and a link could point outside the bundle or hide
  a file from the walk, so it is rejected rather than followed;
- an Info.plist that cannot be read or parsed, no CFBundleExecutable, a name that is not a plain file name, or a main
  executable that is not a regular Mach-O file inside the bundle, whose file type `otool -hv` does not read as EXECUTE
  on every architecture slice (an object file, a library or a loadable bundle is not an app), or that the scan did not
  inspect;
- no Mach-O file inspected, a Mach-O file whose architectures `lipo -archs` cannot list or that do not match its
  header's slice count, an architecture slice whose symbol table `nm -a` reports empty, or a failing `lipo`, `nm` or
  `otool`;
- a missing build directory, one that is a symbolic link, or one that holds a symbolic link (to a file or a directory),
  anything other than regular files and directories, a directory it cannot list or an entry whose status (`lstat`) it
  cannot read, since a link file list there could escape the walk; a `*.LinkFileList` that is not a regular file or
  cannot be read; no non-empty link file list. Other files of the build directory are listed, never read, so one that
  cannot be read does not fail the check;
- any other error.

A type's name is found in the bytes of any binary that holds the type: its nominal type descriptor carries the name as a
plain string, whatever the mangling does to it elsewhere. A launch argument key of at most 15 bytes is a Swift small
string, stored inside the instructions that use it rather than as bytes of its own, so it cannot be searched for; the
short keys of the spike harness (`TimelineSpike`, `TimelineSeeds`, ...) are found through the configuration types that
read them. The names are whole identifiers, never a prefix: `TimelineSpikeKit` ships in Release (it holds the anchor
picker and the viewport type the product list uses, and the synthetic timeline; the rows it re-exports are in
`TimelineRows`), and a mangled name may abbreviate it to `TimelineSpike` followed by a substitution.

A pass means it finds no artifact that names the four modules or a harness name; it does not show that no harness code
could reach the app under another name.

Run with `make check-release-symbols`.
"""
import os
import plistlib
import re
import stat
import struct
import subprocess
import sys
import traceback

# The debug-only modules.
MODULES = ["NostrTestSupport", "FakeRelay", "RelayWorld", "DebugTimelineWorld"]
NAMES = [name.encode() for name in MODULES]

# The spike harness, the anchor probe and the home replay, which only Debug builds compile: the types their sources
# declare at top level, the file names that are not a type's (each source is an object file named after it), and the
# launch argument keys longer than 15 bytes that they or the `#if DEBUG` code of the other app sources read (the
# product list's debug switches, the fixture account). `scripts/tests/test_check_release_symbols.py` derives the same
# names from the sources the Release configuration excludes and from the `#if DEBUG` code of the others, and fails when
# one is missing here, and fails when an app source outside the exclusions is named like the harness.
HARNESS_TYPES = [
    "ActivePhase", "AnchorProbe", "FingerObserver", "FrameWaiter", "GrowthRequest", "HitchEstimator", "HoldRecorder",
    "HoldWaits", "HomeHoldRecorder", "HomeReplayBatch", "HomeReplayBatchGrowths", "HomeReplayClock", "HomeReplayCoast",
    "HomeReplayConfiguration", "HomeReplayFeed", "HomeReplayFill", "HomeReplayGapOutcome", "HomeReplayGrowthLog",
    "HomeReplayHarness", "HomeReplayPreviews", "HomeReplayScanPlace", "HomeReplayScanTap", "HomeReplayScreen",
    "HomeReplaySeedWorkload", "HomeReplayStep", "HomeReplayStore", "HomeReplayTokenState", "InteractionTimes",
    "NaiveTimelineList", "ObserverOrderReport", "PanGestureRecorder", "PendingChanges", "PhaseWorkload",
    "PostChangeStalls", "ProbeDisplayLinkTarget", "ProbeGeometry", "ProbePhaseDiagnostics", "ProbePhaseSpec",
    "ProbeRunLoopOrder", "ProbeTopAnchor", "ScriptedScroller", "ScrollTracker", "SoakDriver", "SpikeAppliedMutation",
    "SpikeCheckpoint", "SpikeCheckpointSummary", "SpikeFault", "SpikeGapLoadEvidence", "SpikeGapPlacement",
    "SpikeHeldItem", "SpikeHoldEvidence", "SpikeHoldExercise", "SpikeHoldFailure", "SpikeHoldRelease",
    "SpikeInsertExercise", "SpikeInteractionRequest", "SpikeLoadTap", "SpikeMutationRecord", "SpikePhaseFault",
    "SpikePhaseReport", "SpikePhaseStatus", "SpikeReportWriter", "SpikeRequestedMutation", "SpikeRequirement",
    "SpikeRunReport", "SpikeRunState", "SpikeScanLoadEvidence", "SpikeSeedReport", "SpikeStatusElement",
    "SpikeTapTokenEnd", "SpikeTapTokenFill", "SpikeTapTokenLayout", "SpikeTapTokenRecord", "SwiftUIListTimelineList",
    "SwiftUIScrollTimelineList", "TimedActions", "TimelineImplementation", "TimelineListView",
    "TimelineNotImplementedView", "TimelineSpikeConfiguration", "TimelineSpikeHarness", "TimelineSpikeScreen",
    "UpdateOrderCheck", "WindowReader", "WindowReaderView",
]
# The page that shows what `AstrenzaDesign` has, in the Debug app.
HARNESS_TYPES += [
    "BannerSamples", "ButtonSamples", "ColourSamples", "DesignSamples", "LetterSamples", "MeasureSamples",
    "PartSamples", "SampleColumn", "SampleSize", "SampleWords",
]
HARNESS_FILES = ["DesignSampleParts", "ProbeSupport", "SpikeFaultsAndStalls", "SpikeWorkloadLog"]
HARNESS_KEYS = [
    "AstrenzaAccountFixture", "AstrenzaFixturePicker", "AstrenzaFixturePositions", "AstrenzaHomeReplay",
    "AstrenzaLaunchShow", "AstrenzaLaunchStands", "AstrenzaPullDrawing", "HomeWindowTimingLog",
    "TimelineCollectionDiagnostics", "TimelineCollectionMutant", "TimelineCollectionVerifyMeasurements",
    "TimelineDumpSamples", "TimelineGrowthDuringMomentum", "TimelineHitchRetries", "TimelineImplementation",
    "TimelineInteractive", "TimelineReportCopyDirectory", "TimelineReportName", "TimelineScenario",
    "TimelineTimeScale",
]
# The probe's judges and the spike scenarios in `TimelineSpikeKit`, compiled only in debug builds (`#if DEBUG` around
# each of their files): the types those files declare at top level, except `UNSEARCHED_PROBE_JUDGE_TYPES`. The source
# test derives them and fails when one is missing here, and when a file of the package is neither wholly `#if DEBUG`
# nor one it names as kept in Release.
PROBE_JUDGE_TYPES = [
    "AnchorChain", "AnchorHandoff", "AnchorObservation", "AtTopPolicy", "DecayCalibration", "DeviationEvaluator",
    "FingerLock", "FlingGapRun", "FlingJudge", "FlingOnset", "FlingPoint", "FlingRowPair", "FlingSampleClasses",
    "FlingStart", "FlingState", "FlingWalker", "GestureRecord", "GrowthInjection", "GrowthPlacement",
    "InteractionAttempts", "LatePanBegin", "MutationOverlap", "MutationWindows", "PhaseContext",
    "ProbeEvaluationReport", "ProbeFailure", "ProbeFailureReason", "ProbeJudgeInput", "ProbePhaseKind",
    "ProbePhaseRecord", "ProbePhaseResult", "ProbeSample", "ProbeVerdict", "RejudgedPhase", "RejudgedReport",
    "RejudgedSeed", "RelativeRowTarget", "ReportLoadEnds", "ReportRejudge", "RowObservation", "RowOrder",
    "ScenarioAction", "ScenarioKind", "ScenarioStep", "SpikeDynamicTypeSize", "SpikeScenario", "StepBuilder",
    "TopInsert",
]
# Not searched: the product's own late change types (`TimelineLateChange`, `HomeLateChange`, `LateChangeLog`) put
# `LateChange` where an identifier starts, as a word their mangled names repeat (`0B10LateChangeO`), so the spike
# scenarios' `LateChange` cannot be told from them. Its file declares nothing else, and the scenarios it extends are
# searched for.
UNSEARCHED_PROBE_JUDGE_TYPES = ["LateChange"]
HARNESS_NAMES = sorted(set(HARNESS_TYPES + HARNESS_FILES + HARNESS_KEYS + PROBE_JUDGE_TYPES))
# A harness name where an identifier starts: no letter or underscore right before it (a mangled name puts the length of
# an identifier before it, `11AnchorProbeC`, so a digit is a boundary), so `HoldRecorder` is not found inside another
# identifier that ends with it. Anything may follow (`C` after a mangled class name, `.o` after an object file). The
# longest names come first, so a finding names the longest one that matches.
HARNESS_PATTERN = re.compile(
    rb"(?<![A-Za-z_])("
    + b"|".join(re.escape(name.encode()) for name in sorted(HARNESS_NAMES, key=lambda name: (-len(name), name)))
    + rb")")

# Mach-O magic numbers of a single-architecture file, and of a universal (fat) file, as its first four bytes. A fat
# header is big-endian on disk; the swapped forms are listed as well so that no Mach-O is mistaken for a plain file.
THIN_MAGICS = {bytes.fromhex(magic) for magic in ["feedface", "feedfacf", "cefaedfe", "cffaedfe"]}
FAT_MAGICS = {bytes.fromhex("cafebabe"): ">", bytes.fromhex("cafebabf"): ">",
              bytes.fromhex("bebafeca"): "<", bytes.fromhex("bfbafeca"): "<"}
MACHO_MAGICS = THIN_MAGICS | set(FAT_MAGICS)


class CheckError(Exception):
    """The artifact could not be inspected, which fails the check."""


def byte_findings(data):
    """The debug-only module names and the harness names found in a file's bytes."""
    modules = {name.decode() for name in NAMES if name in data}
    return sorted(modules | {match.decode() for match in HARNESS_PATTERN.findall(data)})


def line_findings(text):
    """Lines of tool output (`nm`, `otool -L`, a link file list) that name a debug-only module or a harness name."""
    return sorted({line.strip() for line in text.splitlines()
                   if any(name in line for name in MODULES) or HARNESS_PATTERN.search(line.encode())})


def read_file(path, size=-1):
    """The bytes of a file (its first `size` bytes, if given); a file that cannot be read is a `CheckError`."""
    try:
        with open(path, "rb") as handle:
            return handle.read(size)
    except OSError as error:
        raise CheckError(f"{path}: cannot read ({error.strerror})") from error


def is_macho(path):
    return read_file(path, 4) in MACHO_MAGICS


def slice_count(data):
    """The number of architecture slices the Mach-O header declares: 1 for a thin file, `nfat_arch` for a fat one."""
    order = FAT_MAGICS.get(data[:4])
    if order is None:
        return 1
    if len(data) < 8:
        raise CheckError("truncated universal header")
    return struct.unpack(f"{order}I", data[4:8])[0]


def symbol_lines(text):
    """`nm` output lines that are symbols: not blank and not an `<file> (for architecture <arch>):` heading."""
    return [line for line in text.splitlines()
            if line.strip() and not (line.endswith("):") and " (for architecture " in line)]


def run_tool(arguments):
    """The tool's standard output; a failure or a missing tool is a `CheckError`."""
    try:
        # Module names are ASCII, so a byte that is not UTF-8 is replaced without hiding one.
        result = subprocess.run(arguments, capture_output=True, encoding="utf-8", errors="replace", check=False)
    except OSError as error:
        raise CheckError(f"{arguments[0]}: {error}") from error
    if result.returncode != 0:
        raise CheckError(f"{' '.join(arguments)} exited {result.returncode}: {result.stderr.strip()}")
    return result.stdout


def architectures(path, data):
    """Every architecture of a Mach-O file, as `lipo -archs` names them; it must name each slice once."""
    names = run_tool(["lipo", "-archs", path]).split()
    expected = slice_count(data)
    if not names or len(names) != expected or len(set(names)) != len(names):
        raise CheckError(f"{path}: lipo -archs lists {names or 'nothing'}, the header declares {expected} slice(s)")
    return names


def main_executable(bundle):
    """The bundle's main executable, from its Info.plist: a plain file name at the bundle's top level."""
    info = os.path.join(bundle, "Info.plist")
    data = read_file(info)
    try:
        plist = plistlib.loads(data)
    except Exception as error:  # noqa: BLE001 - a malformed property list raises many kinds (ExpatError among them)
        raise CheckError(f"{info}: not a readable property list ({type(error).__name__}: {error})") from error
    if not isinstance(plist, dict) or "CFBundleExecutable" not in plist:
        raise CheckError(f"{info}: no CFBundleExecutable")
    name = plist["CFBundleExecutable"]
    if not isinstance(name, str) or name in ("", ".", "..") or "/" in name or "\0" in name:
        raise CheckError(f"{info}: CFBundleExecutable {name!r} is not a file name")
    return os.path.join(bundle, name)


def walk_tree(root, what):
    """[(path, name, mode)] of every file and directory under `root`, read with `lstat`.

    `root` must be a directory, not a symbolic link. A symbolic link (to a file or a directory) or a special file under
    it is a `CheckError`, raised after the walk with every such path in the message, so a module name in one shows
    there; a directory or an entry that cannot be read is a `CheckError` at once. Nothing is skipped.
    """
    if os.path.islink(root):
        raise CheckError(f"{root}: the {what} is a symbolic link")
    if not os.path.isdir(root):
        raise CheckError(f"{root}: no {what}")

    def walk_error(error):
        raise CheckError(f"{error.filename}: cannot read ({error.strerror})")

    entries, unreadable = [], []
    for directory, subdirectories, names in os.walk(root, onerror=walk_error):
        for name in subdirectories + names:
            path = os.path.join(directory, name)
            try:
                mode = os.lstat(path).st_mode
                if stat.S_ISLNK(mode):
                    unreadable.append(f"{path}: a symbolic link in the {what} ({os.readlink(path)})")
                elif stat.S_ISREG(mode) or stat.S_ISDIR(mode):
                    entries.append((path, name, mode))
                else:
                    unreadable.append(f"{path}: not a regular file or directory")
            except OSError as error:
                raise CheckError(f"{path}: cannot read ({error.strerror})") from error
    if unreadable:
        raise CheckError("; ".join(sorted(unreadable)))
    return entries


def walk_bundle(bundle):
    """(every file of the bundle, findings in the names of its files and directories); see `walk_tree`."""
    files, findings = [], []
    for path, name, mode in walk_tree(bundle, "app bundle"):
        relative = os.path.relpath(path, bundle)
        findings += [f"{relative}: path: {module}" for module in byte_findings(os.fsencode(name))]
        if stat.S_ISREG(mode):
            files.append(path)
    return sorted(files), sorted(findings)


def link_file_lists(build_directory):
    """Every `*.LinkFileList` under the app target's build directory; see `walk_tree`. One that is not a regular file
    is a `CheckError`."""
    lists = []
    for path, name, mode in walk_tree(build_directory, "build directory"):
        if name.endswith(".LinkFileList"):
            if not stat.S_ISREG(mode):
                raise CheckError(f"{path}: not a regular file")
            lists.append(path)
    return sorted(lists)


def file_type(path, arch):
    """The Mach-O file type of one architecture slice (`EXECUTE`, `OBJECT`, `DYLIB`, ...), as `otool -hv` prints it.

    `otool` exits 0 with no header for an architecture the file lacks, and with "is not an object file" for a file it
    cannot read, so anything but exactly one header with a file type is a `CheckError`.
    """
    lines = [line.split() for line in run_tool(["otool", "-arch", arch, "-hv", path]).splitlines()]
    headings = [index for index, words in enumerate(lines) if words == ["Mach", "header"]]
    if len(headings) == 1 and headings[0] + 2 < len(lines) and "filetype" in lines[headings[0] + 1]:
        columns, values = lines[headings[0] + 1], lines[headings[0] + 2]
        if len(values) > columns.index("filetype"):
            return values[columns.index("filetype")]
    raise CheckError(f"{path}: otool -hv lists no single Mach-O header for architecture {arch}")


def inspect_macho(path, data, executable=False):
    """Findings in one Mach-O file, per architecture slice; an empty symbol table in any slice is a `CheckError`, and so
    is, for the main executable, a slice whose file type is not `EXECUTE` (an object file, a library, a bundle)."""
    findings = []
    for arch in architectures(path, data):
        if executable and (kind := file_type(path, arch)) != "EXECUTE":
            raise CheckError(f"{path}: the main executable is Mach-O file type {kind}, not EXECUTE, for "
                             f"architecture {arch}")
        symbols = run_tool(["nm", "-arch", arch, "-a", path])
        if not symbol_lines(symbols):
            raise CheckError(f"{path}: empty symbol table for architecture {arch}")
        findings += [f"nm ({arch}): {line}" for line in line_findings(symbols)]
        libraries = run_tool(["otool", "-arch", arch, "-L", path])
        findings += [f"otool -L ({arch}): {line}" for line in line_findings(libraries)]
    return findings


def inspect_bundle(bundle):
    """(findings, number of Mach-O files) for an app bundle; raises `CheckError` when it cannot be inspected."""
    files, findings = walk_bundle(bundle)
    executable = main_executable(bundle)
    if executable not in files:
        raise CheckError(f"{executable}: no main executable (a regular file in the bundle)")
    if not is_macho(executable):
        raise CheckError(f"{executable}: not a Mach-O file")
    inspected = []
    for path in files:
        relative = os.path.relpath(path, bundle)
        data = read_file(path)
        findings += [f"{relative}: bytes: {name}" for name in byte_findings(data)]
        if data[:4] not in MACHO_MAGICS:
            continue
        findings += [f"{relative}: {finding}" for finding in inspect_macho(path, data, path == executable)]
        inspected.append(path)
    if not inspected:
        raise CheckError(f"{bundle}: no Mach-O file inspected")
    if executable not in inspected:
        raise CheckError(f"{executable}: the main executable was not inspected")
    return findings, len(inspected)


def inspect_link_inputs(build_directory):
    """(findings, number of link file lists) for one target's build directory."""
    lists = link_file_lists(build_directory)
    if not lists:
        raise CheckError(f"{build_directory}: no link file list")
    findings = []
    for path in lists:
        text = read_file(path).decode("utf-8", errors="replace")
        if not text.strip():
            raise CheckError(f"{path}: empty link file list")
        relative = os.path.relpath(path, build_directory)
        findings += [f"{relative}: {line}" for line in line_findings(text)]
    return findings, len(lists)


def main(argv):
    if len(argv) < 3:
        print("usage: check_release_symbols.py <app bundle> <target build directory>...", file=sys.stderr)
        return 2
    # A trailing slash would make a symbolic link to the bundle or the build directory look like a directory.
    bundle, build_directories = os.path.normpath(argv[1]), [os.path.normpath(path) for path in argv[2:]]
    try:
        findings, machos = inspect_bundle(bundle)
        lists = 0
        for build_directory in build_directories:
            link_findings, count = inspect_link_inputs(build_directory)
            findings += link_findings
            lists += count
    except CheckError as error:
        print(f"check_release_symbols: {error}", file=sys.stderr)
        return 2
    except Exception:  # noqa: BLE001 - anything unforeseen is an artifact that was not inspected, never a finding
        print("check_release_symbols: the artifact could not be inspected:", file=sys.stderr)
        traceback.print_exc()
        return 2
    if findings:
        print(f"{bundle}: debug-only modules or harness names in a Release build ({len(findings)} findings):",
              file=sys.stderr)
        for item in findings[:40]:
            print(f"  {item}", file=sys.stderr)
        return 1
    print(f"{bundle}: no artifact names {', '.join(MODULES)} or one of the {len(HARNESS_NAMES)} harness names; "
          f"inspected {machos} Mach-O file(s), every architecture, and {lists} link file list(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
