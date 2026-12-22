#!/usr/bin/env python3
"""Prints a timeline probe report (one line per phase) and checks it against an expectation.

Usage:
  spike-report.py [--expect pass|fail] REPORT.json [RESTORE_REPORT.json ...]
  spike-report.py --strict-candidate IMPL --seeds 1-20 REPORT.json RESTORE_REPORT.json ...
  spike-report.py --strict-home --seeds 1-20 HOME_REPLAY_REPORT.json

Exit 0 when the reports meet the expectation, 1 otherwise.

--strict-candidate is the candidate gate. It is not the same set of checks as the candidate XCTest
(`TimelineCandidateUITests`, which reads the reported status and hold counters): it reads the full reports
and re-derives the verdicts from the dumped evidence. The probe report must be the named implementation, the full scenario without a phase filter, in its terminal state and passed,
exactly the given seeds, each with the full scenario's steps in order (step indices and kinds), every
phase passed (none skipped or inconclusive) with every committed frame sampled, every real interaction
delivered and measured, every required mutation observed, the sampling order verified while scrolling,
and exactly one cold restore launch per seed (no duplicates) that finished, passed, measured the restore
phase with full coverage and verified the observer order. Strict mode ignores --expect: only an actual
pass exits 0. A static-only, filtered or partial run is never green.

The workload evidence of each mandatory step is required independently of what the report lists
(`STEP_EVIDENCE`, from the full scenario): the minimum number of met requirements of each kind, each tagged
request id distinct, requested in that step (the seed's requestedMutations) and presented by one of the
phase's dumped samples (the candidate gate always dumps samples), the loaded gap row and a Dynamic Type
height change visible in those samples, the secondary anchor held where the step holds one, and the fling's
met hold-exercise and insert-exercise requirements, and the last resolves step's late exercise (rule R11,
`check_late`): each far off-screen late insert and removal applied at once, its row in no dumped sample up to
the one presenting it, and the seed's workload log shows the batch that inserted or removed it; each on-screen
one waited to the phase end, presented by no sample and absent from the workload log, its position on screen
in every dumped sample (the removed row, or the insert's row with a row below its bottom). Each fling's momentum hold evidence is re-derived by
`check_hold.py` against the seed's workload log (`appliedMutations`) and requested mutations
(`requestedMutations`), both required.

The verdict's raw evidence is required too: every measured phase (scenario and cold restore) dumps one
sample per counted sample, each with a timestamp (strictly increasing), with strictly increasing, contiguous
frame identities whose count equals the claimed covered and expected frames (an out-of-cycle commit that
shares its update's frame identity is rejected too: a false rejection, never a false acceptance), and
every sample carries usable rows (id, position, height, visibility) and top-anchor geometry that matches
the anchor's own row (a restore may start with blank frames). Static phases are re-judged from those
samples (the pinned anchor stays within 1 pt), and so is the secondary anchor where the step holds one
(position and height, matching its row). Each cold restore is re-judged against the checkpoint the probe
report saved for its seed (an explicit numeric offset; there is no default): every presented sample shows
the saved row, unclipped, marked visible and intersecting the viewport, at its own ruler plus the
save-side offset.

Drags and flings are judged again from their dumped samples and judge input (gesture, lift, the commit
before the touch-down, commits since a change before the start: `judgeInput`) by the shared Swift judge
(`spike-rejudge`, built from Packages/AstrenzaKit with `swift build` unless --rejudge names it): the final
attempt of every drag and fling must pass that re-judge, whatever verdict the report states. Their
travel is recomputed from the samples (the claimed travel must match it, and exceed 30 pt). Every number
in every report must be finite (no NaN or infinity, also not as the strings the app writes for them),
and dumped sample timestamps must strictly increase (one presentation per sample).

--strict-home is the real-data mode of the local gate (decision 0002, M2b-6b part 2): one home replay report
(`HomeReplayUITests`), the collection list, mode `home-replay`, scenario `home`, done and passed, without a phase
filter, exactly the given seeds, each with the home replay's steps in order (`HOME_PHASES`), every phase passed (none
skipped or inconclusive) with every committed frame sampled and exactly its step's requirements listed and met
(`HOME_STEP_REQUIREMENTS`: each reading phase applied batches of the trace, the drag applied one while it was
sampled, the fling held a top insert of the trace, each gap step's tap asked for its row's range and got the trace's
load of it, which ended as the step expects, the relaunch read the saved post back), the sampling order verified while
scrolling, and per seed a batch logged at the drag's step with a sample, and the whole trace replayed with top
inserts, late inserts, removals and resolves applied on screen, link cards, media boxes and reposts' targets that
grew their rows (each a declared height change in the workload log, a media box's named in its batch's `mediaGrown`
when its logged `mediaFrames` heights differ, never when the box changed only its width, a repost's named in its
batch's `repostGrown`, a link card's in its `linkGrown`; a quote card's growth, named in its `quoteGrown`, is checked
when there is one but not required; each kind counted exactly as its log names it, never inferred from what the
others leave over, none named in a batch logged before the trace replays, and no row named both a repost growth and
a media, link or quote growth), a growth (link, media, repost or quote) and a top insert held during the fling and released at its end,
every gap load of the trace delivered on a tap with posts applied, and the relaunch's first page shown. Each seed's counts must agree with its workload log (rows
inserted and removed by the logged batches, gap rows apart; the first page's and the relaunch's rows are counted on
their own, never as top inserts; the posts of gap loads are those the gap steps list; a held media, repost or quote
growth is a layout item of the hold evidence whose release batch grew that row's media box, drew that repost's target
or that quote card's note; a quote card a tap revealed is named in its batch's `quoteRevealed`, a declared height
change named as no other growth), and in the run late changes must have waited on screen, a media box's growth and a
repost's must each have been held during a fling. Each gap step (UX-3) is
re-derived from its evidence, samples and logged batches (`check_home_gap`: the gap row on screen at the start, never
the top anchor, at one height; the load's posts presented in a sampled frame, none below the row, and exactly those
inserted by the step's batches, which name the row; the middle gap's load applied posts, the bottom gap's first load
failed with a reason and left its row on screen, the next one closed the gap), and the relaunch (UX-2) is re-judged
against the seed's checkpoint like a cold restore, its first window with the scan row (the trace's relaunch notes put
more posts above the saved one than the window reads). Each scan step taps the scan row once, in the lower half of the
list for the newer end and in the upper half for the older end (`check_home_scan`: the row on screen at the start,
never the top anchor, at one height; the read's posts above the row for the newer end and below it for the older
end, exactly those inserted by the step's batches, which name the row and the end); and the end of every load-row tap
is derived again from the frames it recorded by the Swift tool (`spike-rejudge --load-ends`, `check_load_ends`).
The upper-half exception (decision 0002, "Gap load, Anchoring"; `check_tap_tokens`): every tap names its tap token, one
only for the older end; the older scan step's token is ended by an inset change before its fill, so the usual rule
keeps the post at the top; the last scan step's fill takes the exception once and no other step's does, and that fill
is judged again (`check_exception`): no recorded end of its token up to the fill's tick, no touch, scroll or inset
change in the raw samples between the tap's and the fill's tick times, its logged batch carries the token and applies
that fill alone, the row it kept (the filled row's lower neighbour) was on screen before it, stays within 1 pt and is
the row the step pins, and the post that held the top moves up by what the fill added. A report whose taps carry no
token (recorded before the exception) is judged against the steps it had then, exactly as then (`home_steps`).
The evidence is
re-derived as for the candidate gate: static phases from their dumped samples (the pinned anchor within 1 pt), the
fling's hold by `check_hold.py` (without the synthetic exercises, with a held top insert of the trace instead; a
fling that passed after earlier attempts must have held and released at its stop, in a sample that shows its row
changed, the spare top insert it stored, which no first attempt stores, and no earlier attempt may have inserted rows,
its spare included, while the list decelerated, whatever status it reports, `check_coast_insert`), and every drag and
fling, earlier attempts included, by the Swift judge, with the same late pan begin rule.

Earlier attempts of a repeated drag or fling are judged again too: none may fail. The attempts must follow the
retry rule (`InteractionAttempts` in the Swift package; `check_attempts`): each earlier attempt is inconclusive (a
failure or a pass is never repeated), at most three attempts count, a touch-gap attempt (`touchGapBeforeLift` among
the re-judge's reasons, or the report's own for an attempt without dumped samples) does not, and no drag or fling has
more than six attempts; a final attempt with a touch gap is never a pass. The gate allows no hitch-window retries,
and neither does this check. A late UIKit pan begin
(decision 0002, gate tooling; `LatePanBegin` in the Swift judge) is the one inconclusive interaction the run
counts: the content stayed still while the finger travelled 40 pt because the list's pan began late. Each one
is re-derived here from the attempt's dump (`late_pan`), independently of the judge: it qualifies only when
the touches were delivered (finger positions while touching up to the pan), frames were on time (contiguous
from the commit before the touch-down, no interval above 1.5x the attempt's median up to the pan's sample), no
batch applied and no row moved or resized between the touch-down and the pan begin (no store batch at all,
content-only ones included, from the commit before the touch-down through the pan's sample, no tagged or
logged batch, no scripted scroll, no batch just before the touch-down, the rows of the commit before the
touch-down unchanged), the pan began at most 15 frames (250 ms at 60 Hz) after the finger passed the pan
hysteresis, and the content follows once the pan began (it moves in at least 3 finger-down samples after the
pan's, and the Swift re-judge of the attempt has no failure and reports the same delay). A late pan begin that
does not qualify fails the run, a qualifying one is counted (`late_pan_events`), and more than one fails the
run.

Both strict modes also print the lift delivery of every fling, earlier attempts included (`describe_lift_delivery`):
the pan end minus the lift update's model time (min, median, 99th percentile, max), the flings not yet decelerating at
the probe's first callback of the lift update, and each onset residual of the first deceleration step below
`ONSET_RESIDUAL_BAND`. Print only: no verdict, bound or retry reads them.
"""
import argparse
import json
import math
import os
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_hold import check_hold  # noqa: E402  (sibling module; the script also runs from other directories)


def describe(report):
    order = report["observerOrder"]
    print(
        f"{report['implementation']} {report['scenario']} {report['mode']} timeScale={report['timeScale']} "
        f"fault={report.get('fault')} state={report['state']} passed={report['passed']} "
        f"secondsPerSeed={report.get('secondsPerSeed')}"
    )
    print(
        f"  observer order (verified={order.get('samplingAfterCommitVerified')}, during scroll="
        f"{order.get('verifiedDuringScroll')}): {order.get('sampling')}; frame changes at sample "
        f"{order.get('frameCommittedAtSample')}/{order.get('frameChecks')}; next-update changes "
        f"{order.get('nextCommittedAtNextUpdate')}/{order.get('nextChecks')}; scroll "
        f"{order.get('scrollFrameCommittedAtSample')}/{order.get('scrollFrameChecks')} and "
        f"{order.get('scrollNextCommittedAtNextUpdate')}/{order.get('scrollNextChecks')}; out-of-cycle commits "
        f"{order.get('outOfCycleCommits')}; display frames without update {order.get('displayFramesWithoutUpdate')}"
    )
    print(f"  hitch estimate: {report['hitchMillisecondsPerSecond']:.2f} ms/s over {report['hitchMeasuredSeconds']:.1f} s")
    if report.get("soakMutations") or report.get("soakMutationsWhileScrolling"):
        print(f"  soak mutations: {report.get('soakMutations')}; while scrolling: "
              f"{report.get('soakMutationsWhileScrolling')}")
    if report.get("mode") in ("scenario", HOME_MODE):
        print(f"  flings: {describe_stalls(post_change_stalls(report))}")
        phases = [phase for seed in report["seeds"] for phase in seed["phases"]]
        interactions = [phase for phase in phases if phase["kind"] in ("drag", "fling")]
        repeated = sum(len(phase.get("attempts", [])) for phase in interactions)
        hitch = sum(phase.get("hitchRetries") or 0 for phase in interactions)
        final = sum(1 for phase in interactions if phase["status"] == "inconclusive")
        print(f"  interactions {len(interactions)}, repeated attempts {repeated} (beyond 3 for hitch windows: "
              f"{hitch}), inconclusive after retries {final}")
    for note in report.get("notes", []):
        print(f"  note: {note}")
    for seed in report["seeds"]:
        status = "PASS" if seed["passed"] else "FAIL"
        print(f"  seed {seed['seed']}: {status} max {max_deviation(seed):.2f} pt, {seed['seconds']:.1f} s"
              + (f", setup error: {seed['setupError']}" if seed.get("setupError") else ""))
        for phase in seed["phases"]:
            if phase.get("skipped"):
                print(f"    step {phase['stepIndex']:2} {phase['kind']:<18} skipped: {phase['skipped']}")
                continue
            print(
                f"    step {phase['stepIndex']:2} {phase['kind']:<18} {phase['status']:<12} "
                f"max {phase.get('maxDeviation') or 0:8.3f} pt  frames {phase.get('coveredFrames')}/"
                f"{phase.get('expectedFrames')}  samples {phase.get('sampleCount')}  travel {phase.get('travel') or 0:.0f}"
                f"  longest frame {(phase.get('diagnostics') or {}).get('longestFrameInterval', 0) * 1000:.0f} ms"
                + (f"  excused {phase.get('excusedSamples')} stalls {phase.get('stalledSamples')}"
                   if phase["kind"] == "fling" else "")
                + (f"  attempts {len(phase.get('attempts', [])) + 1}" if phase["kind"] in ("drag", "fling") else "")
            )
            for failure in phase.get("failures", [])[:3] + phase.get("inconclusive", [])[:3]:
                print(f"        {failure}")


# The full scenario's steps, in order (`SpikeScenario.fullSteps`): step index = position.
EXPECTED_PHASES = [
    "idle", "resolves", "resolves", "topInserts", "expandBelowAnchor", "scriptedScroll", "drag", "fling",
    "gapLoad", "dynamicType", "dynamicType", "mute", "resolves", "relaunchRestore",
]
RESTORE_STEP = len(EXPECTED_PHASES) - 1
KNOWN_MODES = {"scenario", "restore", "soak"}
# The home replay (the real-data mode of the local gate): its mode, and its steps in order (`HomeReplayStep.all`).
HOME_MODE = "home-replay"
HOME_PHASES = ["topInserts", "drag", "resolves", "fling", "resolves", "gapLoad", "gapLoad", "gapLoad",
               "relaunchRestore", "gapLoad", "gapLoad", "gapLoad"]
# The lists a logged batch of the home replay names its growths and reveals in, each read from its own layout.
GROWTH_LISTS = ("mediaGrown", "repostGrown", "linkGrown", "quoteGrown", "quoteRevealed")
# The seed-level requirements of the home replay (`HomeReplayHarness.finishSeed`), all of them met.
HOME_REQUIREMENTS = [
    "the whole trace replayed", "top inserts applied", "late inserts applied", "removals applied", "resolves applied",
    "link cards grew their rows, declared", "media boxes grew their rows, declared",
    "repost targets grew their rows, declared",
    "a growth (link, media, repost or quote) held during a fling and released at its end",
    "top inserts held during a fling and released at its end",
    "every gap load of the trace delivered on a tap", "posts of a gap load applied", "the relaunch showed its first page",
    "the relaunch showed the scan row",
]
# The home source's rows that are not posts: the row closing the window (`HomeTimelineSource.gapRowID`) and the gap
# rows of the sync's gaps (`HomeGap.rowID`), all named with this prefix, and the scan row between the window's stretches
# (`HomeTimelineSource.scanRowID`).
HOME_GAP_ROW_PREFIX = "gap-"
HOME_SCAN_ROW = "scan"
# The gap steps of the home replay (UX-3) and how each load must end (`HomeReplayGapOutcome`): the middle gap's load
# applies posts above its row, the bottom gap's load stalls while relay A drops, the next one closes the gap.
HOME_GAP_STEPS = {5: "loaded", 6: "failed", 7: "closed"}
HOME_GAP_TAP_REQUIREMENT = "the gap row's tap asked for its range and the trace's load of it was delivered"
HOME_GAP_OUTCOME_REQUIREMENTS = {
    "loaded": "the tapped gap row's load applied posts above it",
    "failed": "the tapped gap row's stalled load left it tappable with its reason",
    "closed": "the tapped gap row's load ended and its gap closed",
}
# The in-process relaunch (UX-2), judged against the seed's checkpoint.
HOME_RESTORE_STEP = HOME_PHASES.index("relaunchRestore")
# The scan steps after the relaunch and the end each taps the scan row to load (the half-screen rule): in the lower
# half of the list, the newer end; in the upper half, the older end.
HOME_SCAN_STEPS = {9: "newer", 10: "older", 11: "older"}
HOME_SCAN_REQUIREMENT = "the scan row's tap loaded posts at the end its place names"
# The upper-half exception (decision 0002, "Gap load, Anchoring"): the scan step whose upper-half tap's fill keeps the
# row's lower neighbour in place, and the older scan step before it, whose tap's token an inset change ends before its
# fill, so the usual rule keeps the post at the top.
HOME_EXCEPTION_STEP = 11
HOME_CLEARED_STEP = 10
HOME_EXCEPTION_REQUIREMENT = "the scan row's upper-half tap kept its lower neighbour by the upper-half exception"
# The samples an exception needs between its tap and its fill: a scroll shows only between two of them.
EXCEPTION_SAMPLES = 2
HOME_CLEARED_REQUIREMENT = "an inset change ended the scan row's tap token before its fill"
# Why the list ends a tap token (`TapTokenEnd`).
TAP_TOKEN_ENDS = {"touch", "tracking", "deceleration", "scrollRequest", "scrollToTop", "restore", "jump",
                  "showWaiting", "foreignOffset", "rebuild", "layoutReset", "leftScreen", "otherTap"}
# Points a gap row's height may differ by while it loads, fails or shows its range loaded (the same height).
GAP_ROW_HEIGHT_TOLERANCE = 0.5
# The requirements each home replay step registers, in order (`HomeReplayStep.swift` and the harness's phases): a
# reading phase applies batches of the trace, the drag applies one while it is sampled, the fling holds a top insert of
# the trace.
HOME_READING_REQUIREMENT = "batches of the trace applied in the phase"
HOME_STEP_REQUIREMENTS = [
    [HOME_READING_REQUIREMENT],
    ["a batch of the trace applied while the drag was sampled"],
    [HOME_READING_REQUIREMENT],
    ["a top insert of the trace held during the deceleration and released in the phase"],
    [HOME_READING_REQUIREMENT],
    [HOME_GAP_TAP_REQUIREMENT, HOME_GAP_OUTCOME_REQUIREMENTS[HOME_GAP_STEPS[5]]],
    [HOME_GAP_TAP_REQUIREMENT, HOME_GAP_OUTCOME_REQUIREMENTS[HOME_GAP_STEPS[6]]],
    [HOME_GAP_TAP_REQUIREMENT, HOME_GAP_OUTCOME_REQUIREMENTS[HOME_GAP_STEPS[7]]],
    ["the relaunch read the saved post back from the store"],
    [HOME_SCAN_REQUIREMENT],
    [HOME_SCAN_REQUIREMENT, HOME_CLEARED_REQUIREMENT],
    [HOME_SCAN_REQUIREMENT, HOME_EXCEPTION_REQUIREMENT],
]
HOME_DRAG_STEP = HOME_PHASES.index("drag")


class HomeSteps:
    """The steps a home replay report is judged against. A report whose taps carry no tap token (one the app recorded
    before the upper-half exception) is judged against the steps it had then, exactly as then; one that carries them,
    against the current steps, and its tokens are judged too."""

    def __init__(self, tokens):
        self.tokens = tokens
        cut = None if tokens else HOME_EXCEPTION_STEP
        self.phases = HOME_PHASES[:cut]
        self.scan_steps = {index: end for index, end in HOME_SCAN_STEPS.items() if cut is None or index < cut}
        self.requirements = [list(names) for names in HOME_STEP_REQUIREMENTS[:cut]]
        if not tokens:
            self.requirements[HOME_CLEARED_STEP] = [HOME_SCAN_REQUIREMENT]


def home_steps(report):
    """The steps `report` is judged against (`HomeSteps`): the current ones when any tap, phase or logged batch of it
    names a tap token."""
    for seed in report.get("seeds") or []:
        if not isinstance(seed, dict):
            continue
        for phase in seed.get("phases") or []:
            if not isinstance(phase, dict):
                continue
            if "tapTokens" in phase or any(isinstance(tap, dict) and "token" in tap
                                           for tap in phase.get("loadTaps") or []):
                return HomeSteps(True)
        if any(isinstance(entry, dict) and "tapToken" in entry for entry in seed.get("appliedMutations") or []):
            return HomeSteps(True)
    return HomeSteps(False)

# Requirement kinds: name pattern (first group = request id where tagged) and the requested mutation kind.
EVIDENCE_KINDS = {
    "growth": (r"^growth .+ \(request (\d+)\) applied, presented and observed$", "growth"),
    "topInsert": (r"^top insert of \d+ \(request (\d+)\) applied and presented$", "insertAtTop"),
    "allTopInserts": (r"^every top insert applied in a sampled frame$", None),
    "expand": (r"^expand \S+ \(request (\d+)\) presented and grows the visible row$", "expand"),
    "gap": (r"^gap \S+ \(request (\d+)\) loaded with \d+ rows in a sampled frame$", "loadGap"),
    "dynamicType": (r"^Dynamic Type \S+ changed an observed row height$", None),
    "mute": (r"^mute of \S+'s author \(request (\d+)\) applied, presented and dimmed$", "mute"),
    # The fling's momentum hold exercise; check_hold ties it to its holdExercise request.
    "holdExercise": (r"^hold exercise: growth of a visible row held during the deceleration and released in the "
                     r"phase$", None),
    # The fling's insert exercise; check_hold ties it to its insertExercise request.
    "insertExercise": (r"^insert exercise: top insert held during the deceleration and released in the phase$",
                       None),
    # The last resolves step's late exercise (rule R11); check_late re-derives each from the samples.
    "lateInsertOffScreen": (r"^late insert below (?:\S+) off screen \(request (\d+)\) applied at once$", "lateInsert"),
    "lateRemovalOffScreen": (r"^late removal of (?:\S+) off screen \(request (\d+)\) applied at once$", "lateRemove"),
    "lateInsertOnScreen": (r"^late insert below (?:\S+) on screen \(request (\d+)\) waited to the phase end$",
                           "lateInsert"),
    "lateRemovalOnScreen": (r"^late removal of (?:\S+) on screen \(request (\d+)\) waited to the phase end$",
                            "lateRemove"),
}
# Evidence kinds whose request must not apply in the phase (rule R11: on screen, it waits).
WAITING_KINDS = {"lateInsertOnScreen", "lateRemovalOnScreen"}
# Rule R11 "applied at once": an off-screen late change is presented within this many samples of the sample
# count when it was queued (the store releases it in the tick that queues it; the list presents it next frame).
LATE_APPLY_SAMPLES = 3
# Minimum met requirements per step of the full scenario (`SpikeScenario.fullSteps`). Exact injection
# counts in timed phases (a timed action that did not fire is inconclusive); drags and flings may drop
# gated injections but must exercise at least one.
STEP_EVIDENCE = {
    1: {"growth": 3}, 2: {"growth": 2}, 3: {"topInsert": 1, "allTopInserts": 1}, 4: {"expand": 1},
    5: {"growth": 3}, 6: {"growth": 1}, 7: {"growth": 1, "holdExercise": 1, "insertExercise": 1}, 8: {"gap": 1},
    9: {"dynamicType": 1}, 10: {"dynamicType": 1}, 11: {"mute": 1},
    12: {"growth": 2, "lateInsertOffScreen": 1, "lateRemovalOffScreen": 1, "lateInsertOnScreen": 1,
         "lateRemovalOnScreen": 1},
}
# Steps that hold a secondary anchor (`ScenarioStep.checksSecondaryAnchor`).
SECONDARY_STEPS = {0, 1, 3, 8, 11, 12}
MISSING_SECONDARY = "secondary-unavailable"


def raw_id(value):
    """A row id as the report encodes it ({"rawValue": ...} or a plain string)."""
    return value.get("rawValue") if isinstance(value, dict) else value


def observed_height_change(samples, minimum=0.5):
    """A row seen once in two consecutive samples changed height by more than `minimum`."""
    for previous, sample in zip(samples, samples[1:]):
        def unique(rows):
            ids = [raw_id(row.get("rowID")) for row in rows]
            return {raw_id(row.get("rowID")): row for row in rows if ids.count(raw_id(row.get("rowID"))) == 1}
        before, after = unique(previous.get("rows", [])), unique(sample.get("rows", []))
        if any(abs(after[key].get("height", 0) - before[key].get("height", 0)) > minimum
               for key in after.keys() & before.keys()):
            return True
    return False


def check_late(seed, kind, request, samples, step, problems):
    """Rule R11 re-derived for one late change from the dumped samples (their rows are the rows inside the list's
    bounds) and the seed's workload log: off screen, its row is in no sample up to the one presenting it and a
    logged batch with its request inserted its rows or removed its row; on screen, no logged batch applied it and
    its position is on screen in every sample (the removed row; the insert's row with a row below its bottom).
    Off screen, it is also presented within LATE_APPLY_SAMPLES samples of the phase's sample count when it was
    queued (the requested mutation's `sample`)."""
    requested = [item for item in seed.get("requestedMutations", []) if item.get("request") == request]
    row = requested[0].get("rowID") if len(requested) == 1 else None
    if row is None:
        problems.append(f"{step} late: request {request} ({kind}) has no requested row")
        return
    insert = kind.startswith("lateInsert")
    log = seed.get("appliedMutations")
    # A missing or malformed log is reported by check_hold; here it has no batch.
    batches = [batch for batch in (log if isinstance(log, list) else [])
               if isinstance(batch, dict) and request in (batch.get("requests") or [])]
    def present(sample):
        return [entry for entry in sample.get("rows", []) if raw_id(entry.get("rowID")) == row]
    if kind in WAITING_KINDS:
        if batches:
            problems.append(f"{step} late: on-screen request {request} applied (workload log)")
        for index, sample in enumerate(samples):
            shown = present(sample)
            below = shown and any(entry.get("minY", 0) >= shown[0].get("minY", 0) + shown[0].get("height", 0) - 0.5
                                  for entry in sample.get("rows", []))
            if not shown or (insert and not below):
                problems.append(f"{step} late: the position of on-screen request {request} ({row}) is not on screen "
                                f"in sample {index}")
                break
        return
    presenting = next((index for index, sample in enumerate(samples)
                       if request in sample.get("appliedRequests", [])), None)
    if presenting is None:
        return  # reported by check_evidence
    queued = requested[0].get("sample")
    if not isinstance(queued, int):
        problems.append(f"{step} late: off-screen request {request} has no queued sample")
    elif not queued <= presenting <= queued + LATE_APPLY_SAMPLES:
        problems.append(f"{step} late: off-screen request {request} queued at sample {queued} was presented in "
                        f"sample {presenting}, not within {LATE_APPLY_SAMPLES} samples")
    if any(present(sample) for sample in samples[:presenting + 1]):
        problems.append(f"{step} late: off-screen request {request} ({row}) was on screen before it applied")
    count = int(requested[0].get("points") or 0)
    if not any((len(batch.get("inserted", [])) >= max(count, 1)) if insert else (row in batch.get("removed", []))
               for batch in batches):
        problems.append(f"{step} late: no logged batch of request {request} {'inserted' if insert else 'removed'} "
                        f"its rows")


def check_evidence(seed, phase, step, problems):
    """The step's workload evidence, independent of which requirements the report lists."""
    index = phase.get("stepIndex")
    samples = phase.get("samples") or []
    if not samples or len(samples) != phase.get("sampleCount"):
        problems.append(f"{step} has no dumped samples to check its evidence against")
    applied = {request for sample in samples for request in sample.get("appliedRequests", [])}
    requested = {(item.get("request"), item.get("kind")) for item in seed.get("requestedMutations", [])
                 if item.get("step") == index}
    met = [item["name"] for item in phase.get("requirements", []) if item.get("met")]
    seen_ids = []
    for kind, minimum in STEP_EVIDENCE.get(index, {}).items():
        pattern, mutation = EVIDENCE_KINDS[kind]
        matches = [re.match(pattern, name) for name in met]
        matches = [match for match in matches if match]
        if len(matches) < minimum:
            problems.append(f"{step} evidence: {len(matches)} met {kind} requirements, at least {minimum} required")
        for match in matches:
            if not match.groups():
                continue
            request = int(match.group(1))
            seen_ids.append(request)
            if (request, mutation) not in requested:
                problems.append(f"{step} evidence: request {request} ({kind}) was not requested in this step")
            if kind in WAITING_KINDS:
                if request in applied:
                    problems.append(f"{step} evidence: request {request} ({kind}) applied although on screen")
            elif request not in applied:
                problems.append(f"{step} evidence: request {request} ({kind}) is in no dumped sample")
            if kind.startswith("late"):
                check_late(seed, kind, request, samples, step, problems)
        if kind == "gap" and matches:
            gaps = {item.get("rowID") for item in seed.get("requestedMutations", [])
                    if item.get("step") == index and item.get("kind") == "loadGap"}
            changed = {raw_id(row) for sample in samples for row in sample.get("changedRows", [])}
            if not gaps & changed:
                problems.append(f"{step} evidence: the loaded gap row is in no dumped sample")
        if kind == "dynamicType" and matches and not observed_height_change(samples):
            problems.append(f"{step} evidence: no observed row height change in the dumped samples")
    duplicates = sorted({request for request in seen_ids if seen_ids.count(request) > 1})
    if duplicates:
        problems.append(f"{step} evidence: requests {duplicates} counted twice")
    if index in SECONDARY_STEPS:
        if "secondary anchor picked" not in met:
            problems.append(f"{step} evidence: no secondary anchor picked")
        if samples and any(raw_id((sample.get("secondaryAnchor") or {}).get("rowID")) in (None, MISSING_SECONDARY)
                           for sample in samples):
            problems.append(f"{step} evidence: a dumped sample holds no secondary anchor")


THRESHOLD = 1.0
# Steps whose pinned top anchor must not move (`ProbePhaseKind` static phases).
STATIC_KINDS = {"idle", "resolves", "topInserts", "expandBelowAnchor", "gapLoad", "dynamicType", "mute"}


# Anchor geometry must equal its row's (both come from the same presentation frame).
GEOMETRY_TOLERANCE = 1e-6
# Points a rect must overlap the viewport by to count as visible (`ProbeViewport.visibilityTolerance`).
VISIBILITY_TOLERANCE = 0.01


def number(value):
    """A finite JSON number (not a bool, NaN or infinity)."""
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


# How the app encodes non-finite numbers (`SpikeRunReport.json`).
NON_FINITE_STRINGS = {"nan", "inf", "-inf"}


def non_finite(value, path="report"):
    """Paths of every non-finite number in `value` (NaN or infinity, or the app's strings for them)."""
    if isinstance(value, float) and not math.isfinite(value):
        return [path]
    if isinstance(value, str) and value.lower() in NON_FINITE_STRINGS:
        return [path]
    if isinstance(value, dict):
        return [found for key, item in value.items() for found in non_finite(item, f"{path}.{key}")]
    if isinstance(value, list):
        return [found for index, item in enumerate(value) for found in non_finite(item, f"{path}[{index}]")]
    return []


def anchor_travel(samples):
    """Sum of |frame-to-frame movement| of the top anchor while it stays on one row (the harness's
    `travel`), from the dumped samples."""
    total = 0.0
    for previous, sample in zip(samples, samples[1:]):
        before, after = previous.get("topAnchor") or {}, sample.get("topAnchor") or {}
        if (raw_id(before.get("rowID")) is not None and raw_id(before.get("rowID")) == raw_id(after.get("rowID"))
                and number(before.get("minY")) and number(after.get("minY"))):
            total += abs(after["minY"] - before["minY"])
    return total


def usable_anchor(sample, key="topAnchor"):
    """The sample's anchor when it carries the geometry the verdict uses (row, position, height)."""
    anchor = sample.get(key) or {}
    if raw_id(anchor.get("rowID")) is None or not number(anchor.get("minY")):
        return None
    if not number(anchor.get("height")) or anchor["height"] <= 0:
        return None
    return anchor


def usable_row(row):
    """A row observation with id, position, height and visibility."""
    return (isinstance(row, dict) and raw_id(row.get("rowID")) is not None and number(row.get("minY"))
            and number(row.get("height")) and row["height"] > 0 and isinstance(row.get("visible"), bool))


def anchor_row(sample, anchor):
    """The sample's single row of `anchor`'s id when its geometry matches the anchor's, else None."""
    rows = [row for row in sample.get("rows") or [] if raw_id(row.get("rowID")) == raw_id(anchor.get("rowID"))]
    if len(rows) != 1:
        return None
    row = rows[0]
    if (abs(row["minY"] - anchor["minY"]) > GEOMETRY_TOLERANCE
            or abs(row["height"] - anchor["height"]) > GEOMETRY_TOLERANCE):
        return None
    return row


def check_samples(phase, step, problems, blank_prefix=False):
    """The phase's dumped samples: one per counted sample, each with a timestamp (strictly increasing), with
    unique, contiguous frames in order whose count is the claimed coverage, and each with usable rows and
    top-anchor geometry that matches the anchor's row (a restore may start with blank frames before the
    list presents content: `blank_prefix`). Returns the samples with usable geometry, or None."""
    samples = phase.get("samples")
    if not isinstance(samples, list) or not samples or len(samples) != phase.get("sampleCount"):
        problems.append(f"{step} has no dumped samples matching its sample count")
        return None
    if any(not isinstance(sample, dict) for sample in samples):
        problems.append(f"{step} dumps a sample that is not an object")
        return None
    times = [sample.get("timestamp") for sample in samples]
    if any(not number(time) for time in times) or any(b <= a for a, b in zip(times, times[1:])):
        problems.append(f"{step} dumped samples have no strictly increasing timestamps")
        return None
    frames = [sample.get("frame") for sample in samples]
    if any(not isinstance(frame, int) or isinstance(frame, bool) for frame in frames) or any(
            b <= a for a, b in zip(frames, frames[1:])):
        problems.append(f"{step} dumped samples have no strictly increasing frame identities")
        return None
    if any(b != a + 1 for a, b in zip(frames, frames[1:])):
        problems.append(f"{step} dumped frame identities have holes ({frames[0]}..{frames[-1]} for {len(frames)} "
                        f"samples)")
        return None
    if not (len(frames) == phase.get("coveredFrames") == phase.get("expectedFrames")):
        problems.append(f"{step} claims {phase.get('coveredFrames')}/{phase.get('expectedFrames')} covered frames "
                        f"but dumps {len(frames)} sampled frames")
    usable = []
    presented = not blank_prefix
    for index, sample in enumerate(samples):
        anchor = usable_anchor(sample)
        rows = sample.get("rows")
        if not presented:
            shows = anchor is not None or any(isinstance(row, dict) and row.get("visible") for row in rows or [])
            if not shows:
                continue
            presented = True
        if anchor is None or not isinstance(rows, list) or not rows:
            problems.append(f"{step} sample {index} has no rows or no top-anchor geometry")
            return None
        if not all(usable_row(row) for row in rows):
            problems.append(f"{step} sample {index} has a row without id, position, height or visibility")
            return None
        if anchor_row(sample, anchor) is None:
            problems.append(f"{step} sample {index}: the top anchor's position or height differs from its row")
            return None
        usable.append(sample)
    if not usable:
        problems.append(f"{step} no dumped sample presents the timeline")
        return None
    return usable


def check_static_geometry(phase, step, problems):
    """A static phase: the pinned top anchor, re-read from the dumped samples, never moves more than the
    threshold from its first observed position."""
    samples = check_samples(phase, step, problems)
    if not samples or phase.get("kind") not in STATIC_KINDS:
        return
    pinned = raw_id(samples[0]["topAnchor"]["rowID"])
    start = samples[0]["topAnchor"]["minY"]
    for index, sample in enumerate(samples):
        anchor = sample["topAnchor"]
        if raw_id(anchor["rowID"]) != pinned:
            problems.append(f"{step} sample {index}: top anchor {raw_id(anchor['rowID'])} is not the pinned {pinned}")
            return
        if abs(anchor["minY"] - start) > THRESHOLD:
            problems.append(f"{step} sample {index}: pinned anchor moved {abs(anchor['minY'] - start):.3f} pt "
                            f"in the dumped samples")
            return


def check_secondary_geometry(phase, step, problems):
    """A step that holds a secondary anchor: every dumped sample carries its position and height, matching
    its row, and the pinned secondary anchor never moves more than the threshold."""
    samples = phase.get("samples")
    if not isinstance(samples, list) or not samples:
        return
    pinned = None
    start = None
    for index, sample in enumerate(samples):
        anchor = usable_anchor(sample, "secondaryAnchor") if isinstance(sample, dict) else None
        if anchor is None or raw_id(anchor.get("rowID")) == MISSING_SECONDARY:
            problems.append(f"{step} sample {index} has no secondary-anchor position and height")
            return
        if anchor_row(sample, anchor) is None:
            problems.append(f"{step} sample {index}: the secondary anchor's position or height differs from its row")
            return
        if pinned is None:
            pinned, start = raw_id(anchor["rowID"]), anchor["minY"]
        if raw_id(anchor["rowID"]) != pinned:
            problems.append(f"{step} sample {index}: secondary anchor {raw_id(anchor['rowID'])} is not the pinned "
                            f"{pinned}")
            return
        if abs(anchor["minY"] - start) > THRESHOLD:
            problems.append(f"{step} sample {index}: pinned secondary anchor moved {abs(anchor['minY'] - start):.3f} "
                            f"pt in the dumped samples")
            return


def sample_viewport(sample, viewport):
    """The sample's visible region: its own (contemporaneous) one, else the report's (ruler, minY, maxY)."""
    own = sample.get("listViewport") or {}
    if number(own.get("minY")) and number(own.get("maxY")):
        return own["minY"], own["maxY"]
    if isinstance(viewport, list) and len(viewport) == 3 and all(number(value) for value in viewport):
        return viewport[1], viewport[2]
    return None


def check_restore_geometry(phase, checkpoint, viewport, label, problems):
    """Re-judges a cold restore from its dumped samples against the save-side `checkpoint`: blank frames
    may come first; the first sample that presents content and every later one shows the saved row,
    unclipped, marked visible and intersecting the viewport, at its own ruler plus the saved offset."""
    samples = check_samples(phase, label, problems, blank_prefix=True)
    if not samples:
        return
    saved = raw_id((checkpoint or {}).get("rowID"))
    offset = (checkpoint or {}).get("offset")
    if saved is None or not number(offset):
        problems.append(f"{label} has no save-side checkpoint (row and offset) to judge the restore against")
        return
    for index, sample in enumerate(samples):
        anchor = sample["topAnchor"]
        ruler = sample.get("rulerY")
        if raw_id(anchor["rowID"]) != saved:
            problems.append(f"{label}: presented sample {index} shows {raw_id(anchor['rowID'])}, not the saved {saved}")
            return
        if anchor.get("hiddenByClipping"):
            problems.append(f"{label}: presented sample {index} shows the saved row clipped")
            return
        row = anchor_row(sample, anchor)
        region = sample_viewport(sample, viewport)
        if row is None or region is None or row.get("visible") is not True or (
                min(region[1], row["minY"] + row["height"]) - max(region[0], row["minY"]) <= VISIBILITY_TOLERANCE):
            problems.append(f"{label}: presented sample {index} does not show the saved row visible in the viewport")
            return
        if not number(ruler):
            problems.append(f"{label}: presented sample {index} has no contemporaneous ruler")
            return
        if abs(anchor["minY"] - (ruler + offset)) > THRESHOLD:
            problems.append(f"{label}: presented sample {index} is {abs(anchor['minY'] - (ruler + offset)):.3f} pt "
                            f"from the saved position")
            return


def seed_list(text):
    seeds = []
    for part in text.split(","):
        bounds = [int(value) for value in part.split("-")]
        seeds += list(range(bounds[0], bounds[1] + 1)) if len(bounds) == 2 else bounds
    return seeds


def check_measured(phase, step, problems):
    """A measured phase: passed, sampled, every committed frame covered, requirements observed."""
    if phase.get("skipped") or phase.get("status") != "passed":
        problems.append(f"{step} {phase.get('skipped') or phase.get('status')}")
    if not phase.get("sampleCount"):
        problems.append(f"{step} has no samples")
    expected = phase.get("expectedFrames") or 0
    if expected <= 0 or (phase.get("coveredFrames") or 0) < expected:
        problems.append(f"{step} frame coverage {phase.get('coveredFrames')}/{phase.get('expectedFrames')}")
    unmet = [item["name"] for item in phase.get("requirements", []) if not item["met"]]
    if unmet:
        problems.append(f"{step} required but not observed: {unmet}")


def phase_verdict(judged, seed, phase):
    """The Swift judge's verdict of a seed's final drag or fling (`check_rejudged`), or None."""
    return (judged or {}).get((seed.get("seed"), phase.get("stepIndex"), None))


def check_seed(seed, problems, judged=None):
    """One seed of the probe report; `judged`: the Swift judge's verdicts (`check_rejudged`), whose handoff
    classification the hold check reads."""
    label = f"seed {seed['seed']}"
    if not seed.get("passed") or seed.get("setupError"):
        problems.append(f"{label} did not pass {seed.get('setupError') or ''}".rstrip())
    if not seed.get("restorePending"):
        problems.append(f"{label} saved no relaunch checkpoint")
    if raw_id((seed.get("checkpoint") or {}).get("rowID")) is None or not number(
            (seed.get("checkpoint") or {}).get("offset")):
        problems.append(f"{label} reports no saved checkpoint with a measured offset")
    if seed.get("plannedPhases") != EXPECTED_PHASES:
        problems.append(f"{label} plans {seed.get('plannedPhases')}, expected the full scenario")
    measured = [(phase.get("stepIndex"), phase.get("kind")) for phase in seed.get("phases", [])]
    if measured != list(enumerate(EXPECTED_PHASES)):
        problems.append(f"{label} phases {measured} differ from the full scenario's ordered steps")
    for phase in seed.get("phases", []):
        step = f"{label} step {phase.get('stepIndex')} [{phase.get('kind')}]"
        if phase.get("kind") == "relaunchRestore":
            if phase.get("skipped") != "measured after relaunch":
                problems.append(f"{step} checkpoint not saved")
            continue
        check_measured(phase, step, problems)
        check_static_geometry(phase, step, problems)
        if phase.get("stepIndex") in SECONDARY_STEPS:
            check_secondary_geometry(phase, step, problems)
        check_evidence(seed, phase, step, problems)
        check_hold(phase, step, problems, seed.get("appliedMutations"), seed.get("requestedMutations"),
                   handoffs=phase_verdict(judged, seed, phase))
        if phase.get("kind") in ("drag", "fling"):
            check_interaction(phase, step, problems)


# Points an interaction must move the content (`travel`) to count as measured.
MINIMUM_TRAVEL = 30


def check_interaction(phase, step, problems):
    """A drag or fling: delivered, and its travel, recomputed from the dumped samples, matches the claimed
    one and is long enough to measure. (The verdict is judged again by `check_rejudged`.)"""
    samples = phase.get("samples")
    travel = anchor_travel(samples) if isinstance(samples, list) and all(isinstance(x, dict) for x in samples) else 0
    claimed = phase.get("travel")
    if not number(claimed) or abs(claimed - travel) > GEOMETRY_TOLERANCE * max(1.0, travel):
        problems.append(f"{step} claims {claimed} pt of travel; its dumped samples travel {travel:.3f} pt")
    if not phase.get("delivered") or travel <= MINIMUM_TRAVEL:
        problems.append(f"{step} interaction not delivered or not measured")


class RejudgeError(Exception):
    """The Swift re-judge could not run on a report."""


PACKAGE_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "Packages", "AstrenzaKit")


def build_rejudge():
    """Builds `spike-rejudge` from the package (`swift build`) and returns its path."""
    command = ["swift", "build", "--package-path", PACKAGE_DIR, "--product", "spike-rejudge"]
    built = subprocess.run(command, capture_output=True, text=True)
    if built.returncode != 0:
        raise RejudgeError(f"swift build failed: {(built.stderr or built.stdout).strip()[-400:]}")
    path = subprocess.run(command[:4] + ["--show-bin-path"], capture_output=True, text=True)
    executable = os.path.join(path.stdout.strip(), "spike-rejudge")
    if path.returncode != 0 or not os.access(executable, os.X_OK):
        raise RejudgeError("spike-rejudge was not built")
    return executable


def swift_rejudge(executable):
    """A re-judge function: runs `executable` on a report (a dict) and returns its verdicts. Its `load_ends` runs it
    with `--load-ends` and returns the end of every load-row tap derived again from the tap's frames."""
    def run(report, *options):
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "report.json")
            with open(path, "w") as handle:
                json.dump(report, handle, allow_nan=False)
            completed = subprocess.run([executable, *options, path], capture_output=True, text=True)
        if completed.returncode != 0:
            raise RejudgeError(completed.stderr.strip()[-400:] or f"exit {completed.returncode}")
        return json.loads(completed.stdout)

    def rejudge(report):
        return run(report)
    rejudge.load_ends = lambda report: run(report, "--load-ends")
    return rejudge


# The retry rule of the harnesses (`InteractionAttempts` in the Swift package; a script test reads both there).
ATTEMPTS_COUNTED = 3  # InteractionAttempts.counted: attempts that count, touch-gap ones not
ATTEMPTS_MAXIMUM = 6  # InteractionAttempts.maximum: attempts in all
TOUCH_GAP_REASON = "touchGapBeforeLift"  # ProbeFailureReason.touchGapBeforeLift, as a reason prints it


def repeats_after(outcomes, hitch_retries=0):
    """`InteractionAttempts.repeats`: whether another attempt follows `outcomes`, each (verdict, touch gap, hitch
    window only) of an attempt made so far, in order."""
    if not outcomes or outcomes[-1][0] != "inconclusive" or len(outcomes) >= ATTEMPTS_MAXIMUM:
        return False
    _, touch_gap, hitch_only = outcomes[-1]
    if touch_gap:
        return True
    made = sum(1 for _, gapped, _ in outcomes if not gapped)
    extra = min(max(hitch_retries, 0), ATTEMPTS_MAXIMUM - ATTEMPTS_COUNTED)
    return made < ATTEMPTS_COUNTED or (hitch_only and made < ATTEMPTS_COUNTED + extra)


def lists_touch_gap(reasons):
    """Whether inconclusive reasons (a report's or the re-judge's) list a touch gap before the lift."""
    return any(TOUCH_GAP_REASON in str(reason) for reason in reasons or [])


# The verdict `check_rejudged` gives every attempt whose seed, step and attempt index another attempt shares.
DUPLICATE = {"verdict": "duplicate", "failures": [], "inconclusive": [],
             "problem": "more than one drag or fling has this seed, step and attempt"}


def touch_gap(attempt, verdict):
    """Whether an attempt had a touch gap before the lift: by the re-judge's reasons, or by the report's own when the
    re-judge could not judge it (`unjudgeable`: no dumped samples, as in the negative control, which lists none) or
    gave it no verdict of its own (`None` or `DUPLICATE`, a problem of its own: `check_rejudged`,
    `check_probe_verdicts`)."""
    if verdict is None or verdict.get("verdict") in ("unjudgeable", DUPLICATE["verdict"]):
        return lists_touch_gap(attempt.get("inconclusive"))
    return lists_touch_gap(verdict.get("inconclusive"))


def check_attempts(probe, judged, problems):
    """Every repeated drag and fling followed the retry rule (`repeats_after`) with no hitch-window retries (the gate
    allows none), by each attempt's reported status and its touch gap (`touch_gap`): an attempt follows only an
    inconclusive one the rule repeats (never a failure or a pass, at most three that count, six in all), and a final
    attempt with a touch gap is never a pass. The count and the reported statuses are checked even when the re-judge
    gave no verdict for an attempt or none at all (`judged` None): the touch gap is then the report's own; the missing
    verdicts are problems of their own (`check_rejudged`, `check_probe_verdicts`)."""
    judged = judged or {}
    for seed in probe.get("seeds", []):
        for phase in seed.get("phases", []):
            if phase.get("kind") not in ("drag", "fling"):
                continue
            step = f"seed {seed.get('seed')} step {phase.get('stepIndex')} [{phase.get('kind')}]"
            earlier = [item for item in phase.get("attempts") or [] if isinstance(item, dict)]
            verdicts = [judged.get((seed.get("seed"), phase.get("stepIndex"), index)) for index in range(len(earlier))]
            verdicts.append(judged.get((seed.get("seed"), phase.get("stepIndex"), None)))
            final = verdicts[-1]
            passed = phase.get("status") == "passed" or (final or {}).get("verdict") == "passed"
            if touch_gap(phase, final) and passed:
                problems.append(f"{step} passed with a touch gap before the lift (never a pass)")
            outcomes = []
            for index, (attempt, verdict) in enumerate(zip(earlier + [phase], verdicts)):
                if index > 0 and not repeats_after(outcomes):
                    problems.append(f"{step} attempt {index + 1} of {len(verdicts)} breaks the retry rule after "
                                    f"{[outcome[0] + (' (touch gap)' if outcome[1] else '') for outcome in outcomes]} "
                                    f"(a failure or a pass is final; at most {ATTEMPTS_COUNTED} attempts count, a "
                                    f"touch-gap one not; at most {ATTEMPTS_MAXIMUM} in all)")
                    break
                # The reported status: the harness also makes an attempt inconclusive for an unmet requirement the
                # judge does not see; a failure the re-judge finds is reported by `check_rejudged`.
                outcomes.append((attempt.get("status"), touch_gap(attempt, verdict),
                                 bool(attempt.get("hitchWindowInconclusive"))))


def check_rejudged(probe, rejudge, problems):
    """Every seed's final drag and fling, judged again by the Swift judge from the dumped samples and
    judge input, passes; no earlier attempt of one fails. Returns the verdicts by (seed, step, attempt index,
    None for the final attempt), or None when they could not be judged again."""
    if rejudge is None:
        problems.append("drags and flings were not judged again (no Swift re-judge)")
        return None
    try:
        verdicts = rejudge(probe)
    except (RejudgeError, ValueError, OSError) as error:
        problems.append(f"drags and flings could not be judged again: {error}")
        return None
    judged = {}
    shared = set()
    for item in verdicts:
        if isinstance(item, dict):
            key = (item.get("seed"), item.get("step"), item.get("attempt"))
            if key in judged:
                shared.add(key)
            judged[key] = item
    # Two drags or flings that share a seed, step and attempt cannot be told apart: neither gets the other's verdict.
    for key in shared:
        judged[key] = DUPLICATE
    for seed in probe.get("seeds", []):
        for phase in seed.get("phases", []):
            if phase.get("kind") not in ("drag", "fling"):
                continue
            step = f"seed {seed.get('seed')} step {phase.get('stepIndex')} [{phase.get('kind')}]"
            verdict = judged.get((seed.get("seed"), phase.get("stepIndex"), None))
            if verdict is None:
                problems.append(f"{step} was not judged again")
            elif verdict.get("verdict") != "passed":
                reasons = (verdict.get("failures") or []) + (verdict.get("inconclusive") or [])
                problems.append(f"{step} judged again from its samples: {verdict.get('verdict')} "
                                f"{verdict.get('problem') or ''} {reasons[:2]}".rstrip())
            for index, _ in enumerate(phase.get("attempts") or []):
                earlier = judged.get((seed.get("seed"), phase.get("stepIndex"), index))
                if earlier is None:
                    problems.append(f"{step} attempt {index + 1} was not judged again")
                elif earlier.get("verdict") == "failed":
                    problems.append(f"{step} attempt {index + 1} judged again from its samples: failed "
                                    f"{(earlier.get('failures') or [])[:2]} (a failure is never repeated)")
                elif earlier.get("verdict") not in ("passed", "inconclusive"):
                    problems.append(f"{step} attempt {index + 1} judged again from its samples: "
                                    f"{earlier.get('verdict')} {earlier.get('problem') or ''}".rstrip())
    return judged


# Late UIKit pan begin (`LatePanBegin` in the Swift judge; the constants are the judge's).
MAXIMUM_SLOP = 40.0  # FingerLock.maximumSlop
PAN_HYSTERESIS = 10.0  # FingerLock.panHysteresis
STILL_TOLERANCE = 0.01  # FingerLock.stillTolerance
LATE_FACTOR = 1.5  # FlingJudge.lateFactor: the hitch threshold
TRAILING_SAMPLES = 3  # MutationWindows.trailingSamples
ROW_TOLERANCE = 0.01  # MutationWindows.heightTolerance
# The longest pan delay that qualifies (`LatePanBegin.maximumDelayFrames`): 15 frames, 250 ms at 60 Hz.
MAXIMUM_PAN_DELAY_FRAMES = 15
# Finger-down samples after the pan's sample in which the content must follow (`LatePanBegin.minimumFollowSamples`).
MINIMUM_FOLLOW_SAMPLES = 3
# Qualifying late pan begins allowed per gate run (decision 0002); one more fails the run.
LATE_PAN_CAP = 1
LATE_PAN_PATTERN = re.compile(r"latePanBegin\(delayFrames: (\d+)\)")


def same_rows(sample, reference):
    """The sample shows exactly the reference's rows, each once, at the same position and height."""
    def geometry(entry):
        rows = [row for row in entry.get("rows") or [] if isinstance(row, dict)]
        ids = [raw_id(row.get("rowID")) for row in rows]
        if len(ids) != len(set(ids)) or not all(number(row.get("minY")) and number(row.get("height")) for row in rows):
            return None
        return {raw_id(row.get("rowID")): (row["minY"], row["height"]) for row in rows}
    now, before = geometry(sample), geometry(reference or {})
    if not now or before is None or now.keys() != before.keys():
        return False
    return all(abs(now[key][0] - before[key][0]) <= ROW_TOLERANCE and abs(now[key][1] - before[key][1]) <= ROW_TOLERANCE
               for key in now)


def late_pan(attempt, applied_log):
    """One drag or fling attempt: None when it is no late pan begin (the pan never began, or the content did not
    stay still while the finger travelled MAXIMUM_SLOP before it); else (delay, reasons): the frames from the
    first sample with finger travel past PAN_HYSTERESIS to the pan's frame, and why it does not qualify (empty
    when it does), re-derived from the dumped samples, judge input and the seed's workload log (`applied_log`).
    The judge's verdict on the attempt is checked by `late_pan_events`."""
    samples = attempt.get("samples")
    if not isinstance(samples, list) or not samples or not all(isinstance(entry, dict) for entry in samples):
        return None
    judge = attempt.get("judgeInput") or {}
    gesture = judge.get("gesture") or {}
    pan_frame = gesture.get("panBeganFrame")
    touch = gesture.get("touchDownFingerY")
    touch_reference = touch if number(touch) else samples[0].get("fingerY")
    start = samples[0].get("topAnchor") or {}
    if not gesture.get("panBegan") or not isinstance(pan_frame, int) or not number(touch_reference):
        return None
    def still(entry):
        anchor = entry.get("topAnchor") or {}
        return (raw_id(anchor.get("rowID")) == raw_id(start.get("rowID")) and number(anchor.get("minY"))
                and number(start.get("minY")) and abs(anchor["minY"] - start["minY"]) <= STILL_TOLERANCE)
    def travel(entry):
        return abs(entry["fingerY"] - touch_reference) if number(entry.get("fingerY")) else 0
    frames = [entry.get("frame") for entry in samples]
    if not any(isinstance(frame, int) and frame < pan_frame and travel(entry) >= MAXIMUM_SLOP and still(entry)
               for frame, entry in zip(frames, samples)):
        return None
    reasons = []
    passed = next((entry.get("frame") for entry in samples if travel(entry) > PAN_HYSTERESIS), None)
    delay = pan_frame - passed if isinstance(passed, int) else None
    if delay is None or delay <= 0:
        reasons.append("no sample with finger travel past the pan hysteresis has a frame before the pan's")
    pan = next((index for index, frame in enumerate(frames) if isinstance(frame, int) and frame >= pan_frame), None)
    if not pan:
        return delay, reasons + ["no sample from the pan's frame on after the touch-down"]
    before = samples[:pan]
    # Touches delivered to the app.
    if not number(touch) or not all(number(entry.get("fingerY")) and entry.get("touching") is True
                                    for entry in before):
        reasons.append("touches not delivered (a sample before the pan has no finger position while touching)")
    # Frames on time from the commit before the touch-down through the pan's sample.
    times = [entry.get("timestamp") for entry in samples]
    usable = all(number(time) for time in times)
    intervals = sorted(b - a for a, b in zip(times, times[1:])) if usable else []
    median = intervals[len(intervals) // 2] if intervals else 0
    if median <= 0:
        reasons.append("no usable timestamps")
    elif any(times[index] - times[index - 1] > LATE_FACTOR * median for index in range(1, pan + 1)):
        reasons.append("a late frame between the touch-down and the pan")
    if any(not isinstance(frames[index], int) or not isinstance(frames[index - 1], int)
           or frames[index] != frames[index - 1] + 1 for index in range(1, pan + 1)):
        reasons.append("frame identities are not contiguous between the touch-down and the pan")
    if judge.get("framesWithoutSample"):
        reasons.append("a display frame without a sampled commit")
    reference = judge.get("preTouchSample")
    if not (isinstance(reference, dict) and isinstance(reference.get("frame"), int) and isinstance(frames[0], int)
            and frames[0] == reference["frame"] + 1 and number(reference.get("timestamp")) and median > 0
            and times[0] - reference["timestamp"] <= LATE_FACTOR * median):
        reasons.append("the commit before the touch-down is not the frame before sample 0, on time")
    # No batch and no row movement between the touch-down and the pan begin.
    window = samples[:pan + 1]
    if any(entry.get("appliedRequests") or entry.get("changedRows") or entry.get("heightChangeApplied")
           or entry.get("intendedScrollDelta") for entry in window):
        reasons.append("a batch applied between the touch-down and the pan")
    distance = judge.get("commitsSinceChangeBeforeStart")
    if isinstance(distance, int) and distance - 1 <= TRAILING_SAMPLES:
        reasons.append(f"a batch tagged {distance} commits before the touch-down")
    first, last = window[0].get("frame"), window[-1].get("frame")
    logged = [batch.get("batch") for batch in (applied_log if isinstance(applied_log, list) else [])
              if isinstance(batch, dict) and batch.get("step") == attempt.get("stepIndex")
              and isinstance(batch.get("frame"), int) and isinstance(first, int) and first <= batch["frame"] <= last]
    if logged:
        reasons.append(f"the workload log applied batches {logged} between the touch-down and the pan")
    # Any store batch, content-only resolves included (`batchApplied`, logged on every sample).
    if not isinstance(reference, dict) or any(entry.get("batchApplied") is not False for entry in [reference] + window):
        reasons.append("a store batch was presented (or not logged) from the commit before the touch-down through "
                       "the pan's sample")
    last_batch = judge.get("lastBatchFrameBeforeStart")
    if last_batch is not None and not (isinstance(last_batch, int) and isinstance(reference, dict)
                                       and isinstance(reference.get("frame"), int) and last_batch < reference["frame"]):
        reasons.append(f"the last batch before the phase was presented in update {last_batch}, not before the commit "
                       f"before the touch-down")
    if not isinstance(reference, dict) or not all(same_rows(entry, reference) for entry in before):
        reasons.append("a row moved or resized between the touch-down and the pan (against the commit before it)")
    if observed_height_change(window if not isinstance(reference, dict) else [reference] + window,
                              minimum=ROW_TOLERANCE):
        reasons.append("a row height changed up to the pan's sample")
    # The content follows once the pan began, finger down, in at least MINIMUM_FOLLOW_SAMPLES samples.
    if all(still(entry) for entry in samples[pan:]):
        reasons.append("the content never followed after the pan began")
    following = sum(1 for entry in samples[pan + 1:] if entry.get("touching") is True and not still(entry))
    if following < MINIMUM_FOLLOW_SAMPLES:
        reasons.append(f"the content follows in {following} finger-down samples after the pan's, fewer than "
                       f"{MINIMUM_FOLLOW_SAMPLES}")
    if delay is not None and delay > MAXIMUM_PAN_DELAY_FRAMES:
        reasons.append(f"pan delay {delay} frames is above {MAXIMUM_PAN_DELAY_FRAMES} (250 ms at 60 Hz)")
    return delay, reasons


def stated_late_pan(attempt):
    """The pan delay an attempt's report states (`latePanBegin(delayFrames: N)` among its inconclusive reasons)."""
    for reason in attempt.get("inconclusive") or []:
        match = LATE_PAN_PATTERN.search(str(reason))
        if match:
            return int(match.group(1))
    return None


def late_pan_events(probe, judged, stated_only=False):
    """The qualifying late pan begins of the probe report's drags and flings (every attempt), and the problems:
    a late pan begin that does not qualify, one the re-judge (`judged`, from `check_rejudged`), the report and the
    dump disagree on, and more than LATE_PAN_CAP in the report. Events are dicts: seed, step, kind, attempt
    (1-based), attempts (of the step), delay (frames). `stated_only` (the probe tests' reports, whose failures
    belong to those tests): only the attempts the report or the re-judge states as late pan begins are
    re-derived."""
    events, problems = [], []
    for seed in probe.get("seeds", []):
        for phase in seed.get("phases", []):
            if phase.get("kind") not in ("drag", "fling"):
                continue
            attempts = list(phase.get("attempts") or []) + [phase]
            for number_, attempt in enumerate(attempts, start=1):
                index = None if number_ == len(attempts) else number_ - 1
                label = (f"seed {seed.get('seed')} step {phase.get('stepIndex')} [{phase.get('kind')}] attempt "
                         f"{number_}/{len(attempts)}")
                verdict = (judged or {}).get((seed.get("seed"), phase.get("stepIndex"), index))
                judged_delay = (verdict or {}).get("latePanBeginFrames")
                stated = stated_late_pan(attempt)
                found = late_pan(attempt, seed.get("appliedMutations"))
                if found is None:
                    if judged_delay is not None:
                        problems.append(f"{label}: judged a late pan begin, but its dump shows none")
                    if stated is not None:
                        problems.append(f"{label}: states a late pan begin, but its dump shows none")
                    continue
                if stated_only and stated is None and judged_delay is None:
                    continue
                delay, reasons = found
                if verdict is None:
                    reasons.append("not judged again")
                elif verdict.get("failures") or judged_delay != delay:
                    reasons.append(f"judged again: {verdict.get('verdict')}, pan delay {judged_delay} "
                                   f"{(verdict.get('failures') or [])[:2]}")
                elif any("latePanBegin" not in str(reason) for reason in verdict.get("inconclusive") or []):
                    reasons.append(f"judged again with another inconclusive reason "
                                   f"{[r for r in verdict['inconclusive'] if 'latePanBegin' not in str(r)][:2]}")
                if stated is not None and stated != delay:
                    reasons.append(f"the report states a pan delay of {stated} frames")
                if reasons:
                    problems.append(f"{label}: late pan begin ({delay} frames) does not qualify: "
                                    f"{'; '.join(reasons)}")
                else:
                    events.append({"seed": seed.get("seed"), "step": phase.get("stepIndex"), "kind": phase.get("kind"),
                                   "attempt": number_, "attempts": len(attempts), "delay": delay})
    if len(events) > LATE_PAN_CAP:
        problems.append(f"{len(events)} late pan begins in the run, at most {LATE_PAN_CAP}: "
                        + ", ".join(describe_late_pan(event) for event in events))
    return events, problems


def describe_late_pan(event):
    return (f"seed {event['seed']} step {event['step']} [{event['kind']}] attempt {event['attempt']}/"
            f"{event['attempts']}: pan began {event['delay']} frames late")


def check_probe_test(report, rejudge):
    """A report the strict candidate checker does not read (a probe test's, the fault-matrix controls' among them),
    with the re-judge's verdicts: its late pan begins, re-derived with the same rules (`late_pan_events`,
    `stated_only`), and its repeated drags and flings (`check_attempts`). Returns (events, late pan problems, retry
    rule problems). A late pan begin the report or the re-judge states that cannot be re-derived, or that does not
    qualify, is a problem (one the re-judge could not see is "not judged again")."""
    if not any(phase.get("kind") in ("drag", "fling") for seed in report.get("seeds", [])
               for phase in seed.get("phases", [])):
        return [], [], []
    # The probe tests judge their own final verdicts (a fault control's final attempt fails by design); the
    # re-judge's verdicts are checked here for what the retry rule needs (`check_probe_verdicts`).
    rejudged = []
    judged = check_rejudged(report, rejudge, rejudged) if rejudge is not None else None
    events, problems = late_pan_events(report, judged, stated_only=True)
    attempts = []
    if judged is None:
        attempts += rejudged or ["drags and flings were not judged again (no Swift re-judge)"]
    check_probe_verdicts(report, judged, attempts)
    check_attempts(report, judged, attempts)
    return events, problems, attempts


def check_probe_verdicts(report, judged, problems):
    """A probe test's drags and flings against the re-judge's verdicts (`check_rejudged`'s, None when it could not
    run): every attempt has one of its own (none, or one it shares with another attempt, `DUPLICATE`, is a problem),
    and no attempt followed by another failed, whatever status the report gives it (a harness that repeated a failure
    as inconclusive). A final failure is the probe test's own verdict (a fault control's, by design), an earlier
    attempt the judge passed but the report made inconclusive for a workload requirement may be repeated, and an
    attempt without dumped samples is `unjudgeable`, never a problem here."""
    if judged is None:
        return
    for seed in report.get("seeds", []):
        for phase in seed.get("phases", []):
            if phase.get("kind") not in ("drag", "fling"):
                continue
            step = f"seed {seed.get('seed')} step {phase.get('stepIndex')} [{phase.get('kind')}]"
            earlier = phase.get("attempts") or []
            keys = list(range(len(earlier))) + [None]
            for number, key in enumerate(keys, start=1):
                verdict = judged.get((seed.get("seed"), phase.get("stepIndex"), key))
                if verdict is None:
                    problems.append(f"{step} attempt {number} of {len(keys)} was not judged again")
                elif verdict.get("verdict") == DUPLICATE["verdict"]:
                    problems.append(f"{step} attempt {number} of {len(keys)} has no verdict of its own: "
                                    f"{DUPLICATE['problem']}")
                elif key is not None and verdict.get("verdict") == "failed":
                    problems.append(f"{step} attempt {number} of {len(keys)} judged again from its samples: failed "
                                    f"{(verdict.get('failures') or [])[:2]} (a failure is never repeated)")


def check_restore(report, implementation, problems, saved=None):
    """One cold restore launch; returns its seed number, or None when it is not one. `saved`: the
    checkpoint the probe report recorded for each seed."""
    seeds = report.get("seeds", [])
    if report.get("implementation") != implementation or len(seeds) != 1:
        problems.append("a restore report is not a single-seed launch of this implementation")
        return None
    seed = seeds[0]
    label = f"restore of seed {seed.get('seed')}"
    if report.get("state") != "done":
        problems.append(f"{label} ended in state {report.get('state')!r}")
    if not report.get("passed") or not seed.get("passed") or seed.get("setupError"):
        problems.append(f"{label} did not pass {seed.get('setupError') or ''}".rstrip())
    if not seed.get("coldLaunch"):
        problems.append(f"{label} was not cold")
    if not (report.get("observerOrder") or {}).get("samplingAfterCommitVerified"):
        problems.append(f"{label}: observer order not verified in the restore launch")
    phases = seed.get("phases", [])
    if [(phase.get("stepIndex"), phase.get("kind")) for phase in phases] != [(RESTORE_STEP, "relaunchRestore")]:
        problems.append(f"{label} has no measured relaunchRestore phase")
    checkpoint = seed.get("checkpoint") or {}
    expected = (saved or {}).get(seed.get("seed")) or {}
    if raw_id(expected.get("rowID")) is None or not number(expected.get("offset")):
        problems.append(f"{label} has no save-side checkpoint with a measured offset")
    elif (raw_id(checkpoint.get("rowID")) != raw_id(expected.get("rowID")) or not number(checkpoint.get("offset"))
            or abs(checkpoint["offset"] - expected["offset"]) > 1e-6):
        problems.append(f"{label} restored checkpoint {checkpoint} differs from the saved one {expected}")
    for phase in phases:
        check_measured(phase, label, problems)
        # Judged against the save side: the restore's own copy of the checkpoint is not independent.
        check_restore_geometry(phase, expected, report.get("viewport"), label, problems)
    return seed.get("seed")


def strict_candidate(implementation, seeds, reports, rejudge=None):
    """Returns the reasons the reports are not a green candidate run (empty when they are). Not the same
    checks as the candidate XCTest (`TimelineCandidateUITests`, which reads the reported status and hold
    counters): this checker re-derives the verdicts from the dumped evidence (samples, workload log, hold
    releases) and judges drags and flings again with the Swift judge (`rejudge`: a report dict to its
    verdicts, see `swift_rejudge`; without it the run is not green)."""
    return strict_candidate_details(implementation, seeds, reports, rejudge)[0]


def strict_candidate_details(implementation, seeds, reports, rejudge=None):
    """`strict_candidate`'s problems and the run's qualifying late pan begins (`late_pan_events`)."""
    problems = []
    for report in reports:
        if report.get("mode") not in KNOWN_MODES or report.get("mode") == "soak":
            problems.append(f"unexpected report mode {report.get('mode')!r}")
        found = non_finite(report)
        if found:
            problems.append(f"{report.get('mode')} report has non-finite numbers at {found[:3]}")
    probes = [report for report in reports if report.get("mode") == "scenario"]
    restores = [report for report in reports if report.get("mode") == "restore"]
    if len(probes) != 1:
        return problems + [f"expected one probe report, found {len(probes)}"], []
    probe = probes[0]
    order = probe.get("observerOrder") or {}
    expected = [("implementation", implementation), ("scenario", "full"), ("plannedSeeds", seeds),
                ("state", "awaitingRelaunch"), ("phaseFilter", None)]
    for key, value in expected:
        if probe.get(key) != value:
            problems.append(f"{key} is {probe.get(key)!r}, expected {value!r}")
    if not probe.get("passed"):
        problems.append("the probe report did not pass")
    if [seed.get("seed") for seed in probe.get("seeds", [])] != seeds:
        problems.append("measured seeds differ from the planned seeds")
    if not order.get("samplingAfterCommitVerified") or not order.get("verifiedDuringScroll"):
        problems.append("sampling order not verified while scrolling")
    judged = check_rejudged(probe, rejudge, problems)
    check_attempts(probe, judged, problems)
    for seed in probe.get("seeds", []):
        check_seed(seed, problems, judged)
    late_pans, late_problems = late_pan_events(probe, judged)
    problems += late_problems
    restored = []
    saved = {seed.get("seed"): seed.get("checkpoint") for seed in probe.get("seeds", []) if seed.get("checkpoint")}
    for report in restores:
        seed = check_restore(report, implementation, problems, saved)
        if seed is not None:
            restored.append(seed)
    duplicates = sorted({seed for seed in restored if restored.count(seed) > 1})
    if duplicates:
        problems.append(f"duplicate restore reports for seeds {duplicates}")
    if sorted(set(restored)) != sorted(seeds):
        problems.append(f"restored seeds {sorted(set(restored))} differ from the planned seeds")
    return problems, late_pans


def count_of(value):
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def check_home_workload(seed, label, problems):
    """The seed's home workload: the whole trace replayed, every kind of change applied, and its counts in agreement
    with the seed's workload log. Returns the late changes that waited on screen, the media, repost and quote growths
    held during a fling and the quote cards revealed (0 when unusable)."""
    home = seed.get("home")
    counts = ("traceBatches", "replayedBatches", "duration", "virtualMilliseconds", "firstPage", "topInserted",
              "lateInserted", "appended", "removed", "resolved", "gapLoads", "filled", "restoredPage", "waitedOnScreen",
              "heldReleased", "growths", "growthsHeld", "mediaGrowths", "mediaGrowthsHeld", "repostGrowths",
              "repostGrowthsHeld", "linkGrowths", "linkGrowthsHeld", "quoteGrowths", "quoteGrowthsHeld", "quoteReveals",
              "scanned")
    if not isinstance(home, dict) or not all(count_of(home.get(key)) for key in counts):
        problems.append(f"{label} reports no home workload")
        return 0, 0, 0, 0, 0
    requirements = home.get("requirements")
    if not isinstance(requirements, list) or [item.get("name") for item in requirements if isinstance(item, dict)] \
            != HOME_REQUIREMENTS:
        problems.append(f"{label} home requirements {requirements!r} are not the replay's")
    elif not all(item.get("met") is True for item in requirements):
        problems.append(f"{label} home requirements not met: {[i['name'] for i in requirements if not i.get('met')]}")
    if home.get("problems") != []:
        problems.append(f"{label} replay problems {home.get('problems')!r}")
    if home["traceBatches"] == 0 or home["replayedBatches"] != home["traceBatches"] \
            or home["duration"] == 0 or home["virtualMilliseconds"] < home["duration"]:
        problems.append(f"{label} replayed {home['replayedBatches']}/{home['traceBatches']} batches, "
                        f"{home['virtualMilliseconds']}/{home['duration']} ms")
    if home["firstPage"] == 0:
        problems.append(f"{label} showed no first page")
    for key in ("topInserted", "lateInserted", "removed", "resolved", "heldReleased", "filled", "restoredPage",
                "growths", "growthsHeld", "mediaGrowths", "repostGrowths", "linkGrowths"):
        if home[key] == 0:
            problems.append(f"{label} applied no {key}")
    if home["gapLoads"] != len(HOME_GAP_STEPS):
        problems.append(f"{label} delivered {home['gapLoads']} gap loads, {len(HOME_GAP_STEPS)} required")
    evidence = [phase.get("gapLoad") for phase in seed.get("phases", []) if isinstance(phase, dict)]
    filled = sum(len(item.get("filled")) for item in evidence
                 if isinstance(item, dict) and isinstance(item.get("filled"), list))
    if filled != home["filled"]:
        problems.append(f"{label} counts {home['filled']} posts of gap loads, its gap steps show {filled}")
    scans = [phase.get("scanLoad") for phase in seed.get("phases", []) if isinstance(phase, dict)]
    scanned = sum(len(item.get("filled")) for item in scans
                  if isinstance(item, dict) and isinstance(item.get("filled"), list))
    if scanned != home["scanned"] or scanned == 0:
        problems.append(f"{label} counts {home['scanned']} posts of scan loads, its scan steps show {scanned}")
    applied = seed.get("appliedMutations")
    if not isinstance(applied, list) or not all(isinstance(entry, dict) for entry in applied):
        problems.append(f"{label} has no workload log")
        return home["waitedOnScreen"], 0, 0, 0, 0
    # The relaunch's first page is the posts the relaunch step's logged batches inserted, and only those: an insert
    # logged in an earlier phase cannot stand in for it.
    restored = sum(1 for entry in applied if entry.get("step") == HOME_RESTORE_STEP
                   for row in entry.get("inserted") or [] if not home_gap_row(row))
    if restored != home["restoredPage"]:
        problems.append(f"{label} counts {home['restoredPage']} rows of the relaunch's first page, the relaunch step's "
                        f"logged batches insert {restored}")
    # Every growth counted is a post's declared height change in a logged batch (the first pages' batches declare none).
    declared = sum(1 for entry in applied if isinstance(entry.get("heightChanges"), dict)
                   for row in entry["heightChanges"] if not home_gap_row(row))
    if home["growths"] > declared:
        problems.append(f"{label} counts {home['growths']} growths, its workload log declares {declared}")
    # Every held growth counted is a layout item of a fling's hold evidence, in the phase or one of its attempts.
    held = sum(1 for phase in seed.get("phases", []) if isinstance(phase, dict)
               for report in [phase] + [item for item in phase.get("attempts") or [] if isinstance(item, dict)]
               if isinstance(report.get("hold"), dict)
               for item in report["hold"].get("items") or []
               if isinstance(item, dict) and item.get("kind") == "layout")
    if home["growthsHeld"] != held:
        problems.append(f"{label} counts {home['growthsHeld']} held growths, its hold evidence shows {held}")
    media_held = check_home_media(seed, home, applied, label, problems)
    repost_held = check_home_reposts(seed, home, applied, label, problems)
    check_home_links(seed, home, applied, label, problems)
    quote_held = check_home_quotes(seed, home, applied, label, problems)
    reveals = check_home_reveals(home, applied, label, problems)
    check_growth_classes(applied, label, problems)
    inserted = sum(1 for entry in applied for row in entry.get("inserted") or [] if not home_gap_row(row))
    removed = sum(1 for entry in applied for row in entry.get("removed") or [] if not home_gap_row(row))
    if inserted != home["firstPage"] + home["topInserted"] + home["lateInserted"] + home["appended"] \
            + home["filled"] + home["restoredPage"] + home["scanned"] or removed != home["removed"]:
        problems.append(f"{label} counts first page {home['firstPage']} top {home['topInserted']} late "
                        f"{home['lateInserted']} appended {home['appended']} filled {home['filled']} restored page "
                        f"{home['restoredPage']} scanned {home['scanned']} removed {home['removed']}, its workload log "
                        f"inserts {inserted} and removes {removed} rows")
    return home["waitedOnScreen"], media_held, repost_held, quote_held, reveals


def media_frames(entry):
    """A logged batch's `mediaFrames` (row to the media frame's height before and after, in a column 100 pt wide), or
    None when it is malformed: every row a post's declared height change, every height a positive finite number."""
    frames = entry.get("mediaFrames", {})
    declared = entry.get("heightChanges") if isinstance(entry.get("heightChanges"), dict) else {}
    if not isinstance(frames, dict) or ("mediaFrames" in entry and not frames):
        return None
    for row, pair in frames.items():
        if row not in declared or home_gap_row(row) or not isinstance(pair, list) or len(pair) != 2 \
                or not all(isinstance(value, (int, float)) and not isinstance(value, bool)
                           and math.isfinite(value) and value > 0 for value in pair):
            return None
    return frames


def check_home_media(seed, home, applied, label, problems):
    """The seed's media growths: every logged batch's `mediaFrames` are declared height changes with the frame's
    heights, and its `mediaGrown` names exactly those whose frame changed its height (a media key change that keeps the
    height changed only a box's width: declared, but no growth); the media growths counted are exactly those logged
    (the replay classifies no first page's batch) and at most the growths, and the held ones are exactly the layout items of the
    hold evidence whose release batch names their row in `mediaGrown`. Returns the media growths held (0 when the log
    disagrees)."""
    grown = {}
    for entry in applied:
        rows = entry.get("mediaGrown")
        frames = media_frames(entry)
        if frames is None:
            problems.append(f"{label} batch {entry.get('batch')} logs media frames {entry.get('mediaFrames')!r} that "
                            f"are not its declared rows' heights")
            return 0
        changed = sorted(row for row, (before, after) in frames.items() if before != after)
        if rows is None and not changed:
            continue
        if not isinstance(rows, list) or sorted(rows) != changed or len(set(rows)) != len(rows):
            problems.append(f"{label} batch {entry.get('batch')} names media growths {rows!r}, its media frames "
                            f"changed the height of {changed!r}")
            return 0
        grown[entry.get("batch")] = set(rows)
    logged = sum(len(rows) for rows in grown.values())
    if home["mediaGrowths"] != logged or home["mediaGrowths"] > home["growths"]:
        problems.append(f"{label} counts {home['mediaGrowths']} media growths, its workload log names {logged} "
                        f"of {home['growths']} growths")
    held = held_growths(seed, grown)
    if home["mediaGrowthsHeld"] != held or held > home["growthsHeld"]:
        problems.append(f"{label} counts {home['mediaGrowthsHeld']} held media growths, its hold evidence and "
                        f"workload log show {held}")
        return 0
    return held


def logged_rows(entry, key):
    """A logged batch's rows named in `key` (a list of post ids whose height change the batch declared, once each), or
    None when it is malformed."""
    rows = entry[key]
    declared = entry.get("heightChanges") if isinstance(entry.get("heightChanges"), dict) else {}
    if not isinstance(rows, list) or not rows or len(set(map(repr, rows))) != len(rows) \
            or not all(isinstance(row, str) and row in declared and not home_gap_row(row) for row in rows):
        return None
    return rows


def named_growths(applied, key, kind, label, problems):
    """The logged batches' `key` lists (`repostGrown`, `linkGrown`, `quoteGrown`): each names, once each, posts whose
    height change its batch declared. Returns a logged batch's sequence to the rows it names, or None when a list is
    malformed."""
    grown = {}
    for entry in applied:
        if key not in entry:
            continue
        rows = logged_rows(entry, key)
        if rows is None:
            problems.append(f"{label} batch {entry.get('batch')} names {kind} growths {entry[key]!r} that are not its "
                            f"declared rows")
            return None
        grown[entry.get("batch")] = set(rows)
    return grown


def check_home_reposts(seed, home, applied, label, problems):
    """The seed's repost growths: every logged batch's `repostGrown` names, once each, posts whose height change it
    declared; the repost growths counted are exactly those logged (the replay classifies no first page's batch), and
    with the media growths at most the growths; the held ones are exactly the layout items of the hold evidence whose
    release batch names their row in `repostGrown`. Returns the repost growths held (0 when the log disagrees)."""
    return check_home_cards(seed, home, applied, label, problems, "repost", ("mediaGrowths",), ("mediaGrowthsHeld",))


def check_home_quotes(seed, home, applied, label, problems):
    """The seed's quote card growths, as `check_home_reposts` with `quoteGrown`: with the media and repost growths and
    the reveals at most the growths, and held with the media and repost growths held at most the growths held. Returns
    the quote growths held (0 when the log disagrees)."""
    return check_home_cards(seed, home, applied, label, problems, "quote",
                            ("mediaGrowths", "repostGrowths", "quoteReveals"), ("mediaGrowthsHeld", "repostGrowthsHeld"))


def check_home_cards(seed, home, applied, label, problems, kind, other_growths, other_held):
    """The seed's growths of one kind of card (`kind`: its batches' `<kind>Grown`, its counts `<kind>Growths` and
    `<kind>GrowthsHeld`): every logged batch names, once each, posts whose height change it declared; the growths
    counted are exactly those logged (the replay classifies no first page's batch), and with `other_growths` at most
    the growths; the held ones are exactly the layout items of the hold evidence whose release batch names their row,
    and with `other_held` at most the growths held. Returns the growths held (0 when the log disagrees)."""
    key, count, held_count = f"{kind}Grown", f"{kind}Growths", f"{kind}GrowthsHeld"
    grown = named_growths(applied, key, kind, label, problems)
    if grown is None:
        return 0
    logged = sum(len(rows) for rows in grown.values())
    labels = {"mediaGrowths": "media growths", "repostGrowths": "repost growths", "quoteReveals": "reveals"}
    others = ", ".join(f"{home[other]} {labels[other]}" for other in other_growths)
    if home[count] != logged or home[count] + sum(home[other] for other in other_growths) > home["growths"]:
        problems.append(f"{label} counts {home[count]} {kind} growths, its workload log names {logged}, with {others} "
                        f"of {home['growths']} growths")
    held = held_growths(seed, grown)
    if home[held_count] != held or held + sum(home[other] for other in other_held) > home["growthsHeld"]:
        problems.append(f"{label} counts {home[held_count]} held {kind} growths, its hold evidence and workload log "
                        f"show {held}")
        return 0
    return held


def check_home_links(seed, home, applied, label, problems):
    """The seed's link card growths, each proven by its own evidence: every logged batch's `linkGrown` names, once each,
    posts whose height change it declared and whose link card the replay saw change its layout. The link growths
    counted are exactly those logged, never inferred from the growths the other kinds leave over: a release that
    measures a row whose layout came back, or a box that changed only its width, declares a change that is no growth
    of any kind. The held ones are exactly the layout items of the hold evidence whose release batch names their row in
    `linkGrown`."""
    grown = named_growths(applied, "linkGrown", "link", label, problems)
    if grown is None:
        return
    logged = sum(len(rows) for rows in grown.values())
    if home["linkGrowths"] != logged or home["linkGrowths"] > home["growths"]:
        problems.append(f"{label} counts {home['linkGrowths']} link growths, its workload log names {logged} of "
                        f"{home['growths']} growths")
    held = held_growths(seed, grown)
    if home["linkGrowthsHeld"] != held or held + home["repostGrowthsHeld"] > home["growthsHeld"]:
        problems.append(f"{label} counts {home['linkGrowthsHeld']} held link growths, its hold evidence and workload "
                        f"log show {held}")


def check_growth_classes(applied, label, problems):
    """A repost row has no media boxes, no link card and no quote card of its own (its target's are in its repost
    layout), so no logged batch names a row both a repost growth and a media, link or quote growth: the totals alone
    accept one growth counted twice when another growth makes them fit. A post's link card, its media box and its quote
    card are three parts of one post that can change in one batch, so a row may be more than one of those. The replay
    classifies no batch logged before its trace replays (the first page)."""
    for entry in applied:
        reposts = entry.get("repostGrown")
        if entry.get("step") is None and any(key in entry for key in GROWTH_LISTS):
            problems.append(f"{label} batch {entry.get('batch')} logged before the trace replays names growths")
        if not isinstance(reposts, list):
            continue
        for key, kind in (("mediaGrown", "media"), ("linkGrown", "link"), ("quoteGrown", "quote")):
            rows = entry.get(key)
            if not isinstance(rows, list):
                continue
            both = sorted({row for row in rows if isinstance(row, str)}
                          & {row for row in reposts if isinstance(row, str)})
            if both:
                problems.append(f"{label} batch {entry.get('batch')} names {both} both a {kind} and a repost growth")


def check_home_reveals(home, applied, label, problems):
    """The seed's quote cards a tap revealed: every logged batch's `quoteRevealed` names, once each, posts whose height
    change it declared and that it names in none of its growth lists (a reveal is a declared change of no growth class,
    so it never stands in for a class's evidence); the reveals counted are exactly those logged. Returns the reveals
    counted (0 when the log disagrees)."""
    logged = 0
    for entry in applied:
        if "quoteRevealed" not in entry:
            continue
        rows = logged_rows(entry, "quoteRevealed")
        grown = {row for key in GROWTH_LISTS if key != "quoteRevealed"
                 if isinstance(entry.get(key), list) for row in entry[key]}
        if rows is None or grown.intersection(rows):
            problems.append(f"{label} batch {entry.get('batch')} names reveals {entry['quoteRevealed']!r} that are not "
                            f"its declared rows, or that it names as growths")
            return 0
        logged += len(rows)
    if home["quoteReveals"] != logged:
        problems.append(f"{label} counts {home['quoteReveals']} reveals, its workload log names {logged}")
        return 0
    return home["quoteReveals"]


def held_growths(seed, grown):
    """The layout items of the seed's hold evidence (each fling's, attempts included) whose release batch names their
    row in `grown` (a logged batch's sequence to the rows it grew)."""
    held = 0
    for phase in seed.get("phases", []):
        if not isinstance(phase, dict):
            continue
        for report in [phase] + [item for item in phase.get("attempts") or [] if isinstance(item, dict)]:
            hold = report.get("hold")
            if not isinstance(hold, dict):
                continue
            releases = [item for item in hold.get("releases") or [] if isinstance(item, dict)]
            for item in hold.get("items") or []:
                if not isinstance(item, dict) or item.get("kind") != "layout":
                    continue
                held += any(item.get("item") in (release.get("items") or [])
                            and isinstance(release.get("batch"), dict)
                            and item.get("row") in grown.get(release["batch"].get("sequence"), ())
                            for release in releases)
    return held


def home_gap_row(row):
    """A row of the home source that is not a post (a gap row, the row closing the window, or the scan row)."""
    return not isinstance(row, str) or row.startswith(HOME_GAP_ROW_PREFIX) or row == HOME_SCAN_ROW


def check_home_seed(seed, problems, viewport=None, judged=None, steps=None):
    """One seed of the home replay; returns the late changes that waited on screen, the media, repost and quote growths
    held during a fling and the quote cards revealed. `judged`: as for `check_seed`. `steps`: the steps the report is
    judged against (`home_steps`; the current ones by default)."""
    steps = steps or HomeSteps(True)
    label = f"seed {seed.get('seed')}"
    if not seed.get("passed") or seed.get("setupError"):
        problems.append(f"{label} did not pass {seed.get('setupError') or ''}".rstrip())
    if seed.get("plannedPhases") != steps.phases:
        problems.append(f"{label} plans {seed.get('plannedPhases')}, expected the home replay's steps")
    measured = [(phase.get("stepIndex"), phase.get("kind")) for phase in seed.get("phases", [])]
    if measured != list(enumerate(steps.phases)):
        problems.append(f"{label} phases {measured} differ from the home replay's ordered steps")
    for phase in seed.get("phases", []):
        step = f"{label} step {phase.get('stepIndex')} [{phase.get('kind')}]"
        check_measured(phase, step, problems)
        check_home_requirements(phase, step, problems, steps.requirements)
        if phase.get("kind") == "relaunchRestore":
            check_home_restore(seed, phase, step, viewport, problems)
        else:
            check_static_geometry(phase, step, problems)
        if phase.get("stepIndex") in HOME_GAP_STEPS and phase.get("kind") == "gapLoad":
            check_home_gap(seed, phase, step, HOME_GAP_STEPS[phase["stepIndex"]], viewport, problems)
        if phase.get("stepIndex") in steps.scan_steps and phase.get("kind") == "gapLoad":
            check_home_scan(seed, phase, step, steps.scan_steps[phase["stepIndex"]], problems)
        if steps.tokens:
            check_tap_tokens(seed, phase, step, problems)
        check_hold(phase, step, problems, seed.get("appliedMutations"), seed.get("requestedMutations"),
                   exercises=False, handoffs=phase_verdict(judged, seed, phase))
        if phase.get("kind") in ("drag", "fling"):
            check_interaction(phase, step, problems)
        if phase.get("kind") == "fling":
            check_coast_insert(phase, step, seed.get("appliedMutations"), problems)
    check_home_drag_batch(seed, label, problems)
    return check_home_workload(seed, label, problems)


def check_home_restore(seed, phase, step, viewport, problems):
    """The in-process relaunch: re-judged from its dumped samples against the seed's checkpoint, as a cold restore of
    the synthetic gate (blank frames first, then the saved post at its ruler plus the checkpoint's offset); the saved
    row is a post, and the relaunch step's logged batches (its first page) insert it, with the scan row: the trace's
    relaunch notes put more posts above the saved one than the window reads."""
    checkpoint = seed.get("checkpoint")
    saved = raw_id((checkpoint or {}).get("rowID"))
    if home_gap_row(saved):
        problems.append(f"{step} has no checkpoint of a post to judge the relaunch against")
        return
    inserted = {row for entry in seed.get("appliedMutations") or [] if isinstance(entry, dict)
                and entry.get("step") == phase.get("stepIndex") for row in entry.get("inserted") or []}
    if saved not in inserted:
        problems.append(f"{step} the relaunch's logged batches do not insert the saved post {saved}")
    if HOME_SCAN_ROW not in inserted:
        problems.append(f"{step} the relaunch's logged batches do not insert the scan row")
    check_restore_geometry(phase, checkpoint, viewport, step, problems)


def gap_load_evidence(phase, step, outcome, problems):
    """The gap step's evidence when it is well formed and ended as `outcome` says, else None."""
    evidence = phase.get("gapLoad")
    if not isinstance(evidence, dict):
        problems.append(f"{step} has no gap load evidence")
        return None
    lower, upper, row = evidence.get("lowerBound"), evidence.get("upperBound"), evidence.get("rowID")
    if not count_of(lower) or not count_of(upper) or lower > upper or row != f"{HOME_GAP_ROW_PREFIX}{lower}":
        problems.append(f"{step} gap load evidence names no gap row and range: {row!r} {lower!r}...{upper!r}")
        return None
    if evidence.get("requested") != [lower, upper] or evidence.get("delivered") is not True:
        problems.append(f"{step} the tap on {row} asked for {evidence.get('requested')!r} (its range {[lower, upper]}),"
                        f" delivered {evidence.get('delivered')!r}")
    filled = evidence.get("filled")
    if not isinstance(filled, list) or any(home_gap_row(item) for item in filled) or len(set(filled)) != len(filled):
        problems.append(f"{step} gap load evidence lists no distinct posts it applied")
        return None
    failure, reason, closed, after = (evidence.get("failure"), evidence.get("reason"), evidence.get("gapClosed"),
                                      evidence.get("rowAfter"))
    if outcome == "loaded":
        expected = ("removed", "loaded") if closed is True else ("idle",)
        ended = failure is None and bool(filled) and closed in (True, False) and after in expected
    elif outcome == "failed":
        ended = (isinstance(failure, str) and bool(failure) and isinstance(reason, str) and bool(reason)
                 and after == "failed" and not filled and closed is False)
    else:
        ended = failure is None and closed is True and after in ("removed", "loaded")
    if not ended:
        problems.append(f"{step} the load of {row} did not end as {outcome}: failure {failure!r} reason {reason!r} "
                        f"closed {closed!r} row {after!r} posts {len(filled)}")
    return evidence


def check_home_gap(seed, phase, step, outcome, viewport, problems):
    """A gap step (UX-3), re-derived from its evidence, its dumped samples and the seed's workload log: the tap asked
    for the row's range and the trace's load of it was delivered; the load ended as the step expects; the gap row is on
    screen when the phase starts, never the top anchor, at one height throughout; the posts the load applied were
    presented in a sampled frame, none below the gap row; every one of them has a layout position at the phase end, on
    screen or not, above the row they must stay above, and the last sample shows each position that is on screen
    (`check_gap_placements`); the step's logged batches inserted exactly those posts, naming the gap row; a row that
    left was removed by one of them, one that stays was not; the row of a failed load is on screen at the end."""
    evidence = gap_load_evidence(phase, step, outcome, problems)
    samples = [sample for sample in phase.get("samples") or [] if isinstance(sample, dict)]
    if evidence is None or not samples:
        return
    row, filled, index = evidence["rowID"], set(evidence["filled"]), phase.get("stepIndex")
    rows_of = lambda sample, wanted: [item for item in sample.get("rows") or []
                                      if isinstance(item, dict) and raw_id(item.get("rowID")) in wanted]
    if not any(item.get("visible") is True for item in rows_of(samples[0], {row})):
        problems.append(f"{step} the gap row {row} is not on screen when the phase starts")
    if any(raw_id((sample.get("topAnchor") or {}).get("rowID")) == row for sample in samples):
        problems.append(f"{step} the gap row {row} is the top anchor")
    heights = [item.get("height") for sample in samples for item in rows_of(sample, {row})]
    if any(not number(height) for height in heights) or (
            heights and max(heights) - min(heights) > GAP_ROW_HEIGHT_TOLERANCE):
        problems.append(f"{step} the gap row {row} changed its height: {sorted(set(heights))[:4]}")
    presented = {raw_id(changed) for sample in samples for changed in sample.get("changedRows") or []}
    if filled - presented:
        problems.append(f"{step} posts of the load are in no sampled frame: {sorted(filled - presented)[:3]}")
    for number_, sample in enumerate(samples):
        gaps = rows_of(sample, {row})
        if not gaps or not number(gaps[0].get("minY")):
            continue
        below = [raw_id(item.get("rowID")) for item in rows_of(sample, filled)
                 if not number(item.get("minY")) or item["minY"] >= gaps[0]["minY"]]
        if below:
            problems.append(f"{step} sample {number_}: posts of the load below the gap row {row}: {below[:3]}")
            break
    check_gap_placements(evidence, samples[-1], step, viewport, problems)
    entries = [entry for entry in seed.get("appliedMutations") or []
               if isinstance(entry, dict) and entry.get("step") == index]
    logged = {item for entry in entries for item in entry.get("inserted") or [] if not home_gap_row(item)}
    if logged != filled or any(entry.get("filledGap") != row for entry in entries
                               if any(not home_gap_row(item) for item in entry.get("inserted") or [])):
        problems.append(f"{step} the step's logged batches insert {len(logged)} posts, not the {len(filled)} of the "
                        f"load of {row}")
    removed = any(row in (entry.get("removed") or []) for entry in entries)
    if evidence.get("rowAfter") == "removed" and not removed:
        problems.append(f"{step} the gap row {row} left without a logged removal")
    if evidence.get("rowAfter") != "removed" and removed:
        problems.append(f"{step} the gap row {row} was removed, its evidence keeps it")
    if outcome == "failed" and not any(item.get("visible") is True for item in rows_of(samples[-1], {row})):
        problems.append(f"{step} the gap row {row} of the failed load is not on screen at the phase end")


def check_home_scan(seed, phase, step, end, problems):
    """A scan step, re-derived from its evidence, its dumped samples and the seed's workload log: one tap, on the scan
    row, whose recorded end is `end` (the end the step's place for the row names; `check_load_ends` derives it again
    from the tap's frames); the scan row on screen when the phase starts, never the top anchor, at one height
    throughout; posts the read applied, distinct, at least one of them presented in a sampled frame, each above the scan
    row in every sample showing both for the newer end and below it for the older end; the step's logged batches
    insert exactly those posts, naming the scan row as filled from that end."""
    taps = phase.get("loadTaps")
    if not isinstance(taps, list) or len(taps) != 1 or not isinstance(taps[0], dict) \
            or taps[0].get("rowID") != HOME_SCAN_ROW:
        problems.append(f"{step} has no single tap on the scan row: {taps!r}"[:300])
        return
    if taps[0].get("end") != end:
        problems.append(f"{step} the scan row's tap loaded the {taps[0].get('end')!r} end, the step taps it where it "
                        f"loads the {end} end")
    evidence = phase.get("scanLoad")
    filled = evidence.get("filled") if isinstance(evidence, dict) else None
    if not isinstance(filled, list) or not filled or any(home_gap_row(item) for item in filled) \
            or len(set(filled)) != len(filled):
        problems.append(f"{step} scan load evidence lists no distinct posts it applied")
        return
    samples = [sample for sample in phase.get("samples") or [] if isinstance(sample, dict)]
    if not samples:
        return
    filled = set(filled)
    rows_of = lambda sample, wanted: [item for item in sample.get("rows") or []
                                      if isinstance(item, dict) and raw_id(item.get("rowID")) in wanted]
    if not any(item.get("visible") is True for item in rows_of(samples[0], {HOME_SCAN_ROW})):
        problems.append(f"{step} the scan row is not on screen when the phase starts")
    if any(raw_id((sample.get("topAnchor") or {}).get("rowID")) == HOME_SCAN_ROW for sample in samples):
        problems.append(f"{step} the scan row is the top anchor")
    heights = [item.get("height") for sample in samples for item in rows_of(sample, {HOME_SCAN_ROW})]
    if any(not number(height) for height in heights) or (
            heights and max(heights) - min(heights) > GAP_ROW_HEIGHT_TOLERANCE):
        problems.append(f"{step} the scan row changed its height: {sorted(set(heights))[:4]}")
    presented = {raw_id(changed) for sample in samples for changed in sample.get("changedRows") or []}
    if not filled & presented:
        problems.append(f"{step} no post of the scan load is in a sampled frame")
    for number_, sample in enumerate(samples):
        scans = rows_of(sample, {HOME_SCAN_ROW})
        if not scans or not number(scans[0].get("minY")) or not number(scans[0].get("height")):
            continue
        top, bottom = scans[0]["minY"], scans[0]["minY"] + scans[0]["height"]
        wrong = [raw_id(item.get("rowID")) for item in rows_of(sample, filled)
                 if not number(item.get("minY"))
                 or (item["minY"] >= top if end == "newer" else item["minY"] < bottom)]
        if wrong:
            side = "above" if end == "newer" else "below"
            problems.append(f"{step} sample {number_}: posts of the {end} end not {side} the scan row: {wrong[:3]}")
            break
    entries = [entry for entry in seed.get("appliedMutations") or []
               if isinstance(entry, dict) and entry.get("step") == phase.get("stepIndex")]
    loading = [entry for entry in entries if any(not home_gap_row(item) for item in entry.get("inserted") or [])]
    logged = {item for entry in loading for item in entry.get("inserted") or [] if not home_gap_row(item)}
    if logged != filled or any(entry.get("filledGap") != HOME_SCAN_ROW or entry.get("filledEnd") != end
                               for entry in loading):
        problems.append(f"{step} the step's logged batches insert {len(logged)} posts, not the {len(filled)} of the "
                        f"scan row's {end} end")


def check_tap_tokens(seed, phase, step, problems):
    """The tap tokens of a step (decision 0002, "Gap load, Anchoring"): every load-row tap names its token, one only
    for the older end; the step's record lists the tokens the list ended (with why, at the source's tick time) and the
    fills that applied under a token (the row kept, whether by the upper-half exception, and the layout around it);
    every fill that took the exception is judged again from the recorded frames and the raw samples
    (`check_exception`); the exception step's tap took it once, the step before it had its token ended by an inset
    change before its fill, and no other step took it."""
    taps = [tap for tap in phase.get("loadTaps") or [] if isinstance(tap, dict)]
    index = phase.get("stepIndex")
    record = phase.get("tapTokens")
    if not taps and record is None:
        if index in (HOME_EXCEPTION_STEP, HOME_CLEARED_STEP):
            problems.append(f"{step} has no tap token record")
        return
    if not isinstance(record, dict) or not isinstance(record.get("ends"), list) \
            or not isinstance(record.get("fills"), list):
        problems.append(f"{step} has no tap token record: {record!r}"[:300])
        return
    tokens = {}
    for tap in taps:
        if "token" not in tap:
            problems.append(f"{step} a tap on {tap.get('rowID')} names no tap token")
            continue
        token = tap.get("token")
        if token is not None and (not isinstance(token, int) or isinstance(token, bool)):
            problems.append(f"{step} a tap on {tap.get('rowID')} names token {token!r}")
        elif (token is not None) != (tap.get("end") == "older"):
            problems.append(f"{step} the tap on {tap.get('rowID')} loading the {tap.get('end')!r} end carries token "
                            f"{token!r}: only an older end's tap takes one")
        elif token is not None:
            tokens[token] = tap
    ends = {}
    for item in record["ends"]:
        if not isinstance(item, dict) or item.get("reason") not in TAP_TOKEN_ENDS or not number(item.get("tickTime")):
            problems.append(f"{step} a recorded end of a tap token is malformed: {item!r}"[:300])
            continue
        ends.setdefault(item.get("token"), []).append(item)
    fills = [item for item in record["fills"] if isinstance(item, dict)]
    if len(fills) != len(record["fills"]) or any(not isinstance(item.get("exception"), bool) for item in fills):
        problems.append(f"{step} a recorded fill of a tap token is malformed")
        return
    exceptions = [item for item in fills if item["exception"]]
    for fill in exceptions:
        check_exception(seed, phase, step, fill, tokens.get(fill.get("token")), ends.get(fill.get("token"), []),
                        problems)
    if index == HOME_EXCEPTION_STEP and len(exceptions) != 1:
        problems.append(f"{step} the upper-half tap's fill took the exception {len(exceptions)} times, not once")
    elif index != HOME_EXCEPTION_STEP and exceptions:
        problems.append(f"{step} a fill took the upper-half exception in a step set up for the usual rule")
    if index == HOME_CLEARED_STEP:
        cleared = [item for token in tokens for item in ends.get(token, []) if item["reason"] == "foreignOffset"
                   and all(number(fill.get("tickTime")) and item["tickTime"] <= fill["tickTime"]
                           for fill in fills if fill.get("token") == token)]
        if not tokens or not cleared:
            problems.append(f"{step} no inset change ended the scan row's tap token before its fill")


def check_exception(seed, phase, step, fill, tap, ended, problems):
    """A fill that took the upper-half exception, judged again: its token is an older-end tap's of the step; nothing
    ended it up to the fill's tick (no recorded end, and in the raw samples between the tap's and the fill's tick
    times, two at least and each with the list's ruler and viewport, no touch, no scroll, no change of the ruler or of
    the list's area); its logged batch carries the token and
    applies that fill and nothing else; the row it kept, the filled row's lower neighbour, was on screen in the sample
    before the batch and stays within 1 pt in the sample after it, and in the layout; the step pins that row; and the
    post that held the top moves up by what the fill added, which the app measures from the heights of the rows its batch
    names, not from where the two rows stand."""
    token = fill.get("token")
    label = f"{step} the exception of token {token!r}"
    if tap is None:
        problems.append(f"{label} has no older-end tap of the step")
        return
    start, at = tap.get("tickTime"), fill.get("tickTime")
    if not number(start) or not number(at) or at <= start:
        problems.append(f"{label} has no tick times after its tap: {start!r}, {at!r}")
        return
    early = sorted(item["reason"] for item in ended if item["tickTime"] <= at)
    if early:
        problems.append(f"{label} applied after the list ended the token: {early}")
    samples = [sample for sample in phase.get("samples") or [] if isinstance(sample, dict)]
    between = [sample for sample in samples if number(sample.get("timestamp")) and start <= sample["timestamp"] < at]
    if len(between) < EXCEPTION_SAMPLES:
        problems.append(f"{label} has {len(between)} samples between its tap and the fill, not {EXCEPTION_SAMPLES} or "
                        f"more to judge what happened there")
    area = lambda sample: [sample.get("rulerY")] + [(sample.get("listViewport") or {}).get(key)
                                                    for key in ("minY", "maxY")]
    if not all(number(value) for sample in between for value in area(sample)):
        problems.append(f"{label} has a sample without the list's ruler and viewport between its tap and the fill")
    if any(sample.get("touching") is True for sample in between):
        problems.append(f"{label} applied after a touch on the list")
    if any(len({json.dumps(sample.get(key), sort_keys=True) for sample in between}) > 1
           for key in ("rulerY", "listViewport")):
        problems.append(f"{label} applied after the list's insets changed")
    for earlier, later in zip(between, between[1:]):
        rows = lambda sample: {raw_id(item.get("rowID")): item.get("minY") for item in sample.get("rows") or []
                               if isinstance(item, dict) and number(item.get("minY"))}
        before, after = rows(earlier), rows(later)
        moves = {round(after[row] - before[row], 2) for row in before.keys() & after.keys()}
        if len(moves) == 1 and abs(next(iter(moves))) > THRESHOLD:
            problems.append(f"{label} applied after the list scrolled")
            break
    entries = [entry for entry in seed.get("appliedMutations") or []
               if isinstance(entry, dict) and entry.get("step") == phase.get("stepIndex")
               and entry.get("tapToken") == token]
    if len(entries) != 1:
        problems.append(f"{label} has {len(entries)} logged batches carrying the token, not one")
        return
    batch, row = entries[0], tap.get("rowID")
    filled = set(((phase.get("scanLoad") or {}).get("filled")) or []) | set(
        ((phase.get("gapLoad") or {}).get("filled")) or [])
    other = [item for item in batch.get("inserted") or [] if item not in filled and not home_gap_row(item)]
    other += [item for item in batch.get("removed") or [] if not home_gap_row(item)]
    if batch.get("filledGap") != row or batch.get("filledEnd") != "older" or batch.get("heightChanges") \
            or batch.get("requests") or batch.get("scroll") or other:
        problems.append(f"{label}: its batch applies more than the older end of {row}: {other[:3]}")
    kept = fill.get("kept")
    sample_index = batch.get("sample")
    if not isinstance(kept, str) or kept in filled or kept == row or not count_of(sample_index) \
            or not 0 < sample_index < len(samples):
        problems.append(f"{label} names no kept row below {row} in a sampled frame: {kept!r}")
        return
    shown = lambda sample: next((item for item in sample.get("rows") or [] if isinstance(item, dict)
                                 and raw_id(item.get("rowID")) == kept and number(item.get("minY"))), None)
    before, after = shown(samples[sample_index - 1]), shown(samples[sample_index])
    if before is None or before.get("visible") is not True:
        problems.append(f"{label} kept {kept}, which was not on screen before the fill")
    elif after is None or abs(after["minY"] - before["minY"]) > THRESHOLD:
        problems.append(f"{label} kept {kept}, which moved in the fill's frame: "
                        f"{before['minY']!r} -> {(after or {}).get('minY')!r}")
    pinned = {raw_id((sample.get("topAnchor") or {}).get("rowID")) for sample in samples}
    if pinned != {kept}:
        problems.append(f"{label} kept {kept}, the step pins {sorted(map(str, pinned))[:3]}")
    layout = fill.get("layout")
    keys = ("anchor", "anchorBefore", "anchorAfter", "keptBefore", "keptAfter", "fillHeight")
    if not isinstance(layout, dict) or not isinstance(layout.get("anchor"), str) \
            or not all(number(layout.get(key)) for key in keys[1:]):
        problems.append(f"{label} has no layout of the post that held the top and the row kept")
        return
    if abs(layout["keptAfter"] - layout["keptBefore"]) > THRESHOLD:
        problems.append(f"{label} kept {kept}, which moved {layout['keptAfter'] - layout['keptBefore']:.3f} pt "
                        f"in the layout")
    moved = layout["anchorAfter"] - layout["anchorBefore"]
    if layout["fillHeight"] <= THRESHOLD or abs(moved + layout["fillHeight"]) > THRESHOLD:
        problems.append(f"{label}: the post that held the top, {layout['anchor']}, moved {moved:.3f} pt, the fill "
                        f"added {layout['fillHeight']:.3f} pt")


def check_load_ends(report, rejudge, problems):
    """Every load-row tap of the report names the end its recorded frames give (`LoadEnd.at`, derived again by the
    Swift tool, never by a copy of the rule here): the row's layout frame and the area between the insets at the
    tap."""
    taps = [(seed.get("seed"), phase.get("stepIndex"), index, tap)
            for seed in report.get("seeds", []) if isinstance(seed, dict)
            for phase in seed.get("phases", []) if isinstance(phase, dict)
            for index, tap in enumerate(phase.get("loadTaps") or [])]
    if not taps:
        return
    derive = getattr(rejudge, "load_ends", None)
    if derive is None:
        problems.append("the load rows' ends were not derived again (no Swift re-judge)")
        return
    try:
        derived = derive(report)
    except (RejudgeError, ValueError, OSError) as error:
        problems.append(f"the load rows' ends could not be derived again: {error}")
        return
    ends = {(item.get("seed"), item.get("step"), item.get("tap")): item for item in derived if isinstance(item, dict)}
    for seed, step, index, tap in taps:
        item = ends.get((seed, step, index))
        label = f"seed {seed} step {step} tap {index}"
        if not isinstance(tap, dict) or item is None or item.get("rowID") != tap.get("rowID"):
            problems.append(f"{label} has no end derived from its frames")
        elif item.get("end") != tap.get("end"):
            problems.append(f"{label} on {tap.get('rowID')} names the {tap.get('end')!r} end, its frames give the "
                            f"{item.get('end')!r} end")


def check_gap_placements(evidence, last, step, viewport, problems):
    """The layout evidence of a gap load (logged even for rows off screen): every post it applied has a position (its
    top minus the ruler), and so does the row they must stay above (the gap row while it stays, else the first row
    below the gap's range); every post lies above that row; a position on screen at the phase end is where the phase's
    last sample shows that row, within 1 pt (the sample's ruler, else the report's)."""
    row, filled = evidence["rowID"], evidence["filled"]
    if not filled:
        return
    placed = lambda item: isinstance(item, dict) and isinstance(item.get("rowID"), str) and number(item.get("top"))
    placements, boundary = evidence.get("placements"), evidence.get("boundary")
    if not isinstance(placements, list) or not all(placed(item) for item in placements) \
            or sorted(item["rowID"] for item in placements) != sorted(filled):
        problems.append(f"{step} has no layout position for every post of the load of {row}")
        return
    if not placed(boundary) or boundary["rowID"] in filled or (
            evidence.get("rowAfter") != "removed" and boundary["rowID"] != row):
        problems.append(f"{step} has no layout position of the row the load of {row} must stay above: {boundary!r}")
        return
    below = [item["rowID"] for item in placements if item["top"] >= boundary["top"]]
    if below:
        problems.append(f"{step} posts of the load laid out below {boundary['rowID']}: {below[:3]}")
    ruler, region = last.get("rulerY"), sample_viewport(last, viewport)
    if not number(ruler) and isinstance(viewport, list) and len(viewport) == 3:
        ruler = viewport[0]
    if not number(ruler) or region is None:
        problems.append(f"{step} the last sample has no ruler or viewport to place the load's posts in")
        return
    shown = {raw_id(item.get("rowID")): item for item in last.get("rows") or [] if isinstance(item, dict)}
    for item in placements + [boundary]:
        top = ruler + item["top"]
        if not region[0] <= top < region[1]:
            continue
        seen = shown.get(item["rowID"])
        if seen is None or not number(seen.get("minY")) or abs(seen["minY"] - top) > THRESHOLD:
            problems.append(f"{step} {item['rowID']} is laid out on screen at {top:.2f}, the last sample shows it at "
                            f"{(seen or {}).get('minY')!r}")
            return


def check_home_requirements(phase, step, problems, requirements=None):
    """The phase lists exactly the requirements its step registers (`HOME_STEP_REQUIREMENTS`, or `requirements` of the
    steps the report is judged against), so a phase that registered none, or another one, fails as well as one whose
    requirement is unmet (`check_measured`)."""
    requirements = HOME_STEP_REQUIREMENTS if requirements is None else requirements
    index = phase.get("stepIndex")
    known = isinstance(index, int) and not isinstance(index, bool) and 0 <= index < len(requirements)
    expected = requirements[index] if known else None
    listed = phase.get("requirements")
    names = [item.get("name") for item in listed if isinstance(item, dict)] if isinstance(listed, list) else None
    if expected is None or names != expected:
        problems.append(f"{step} lists requirements {names!r}, expected {expected!r}")


def check_home_drag_batch(seed, label, problems):
    """The seed's workload log holds a batch applied while the drag was sampled: an entry of the drag's step with a
    sample (the harness logs every batch that changed the layout)."""
    applied = seed.get("appliedMutations")
    entries = applied if isinstance(applied, list) else []
    if not any(isinstance(entry, dict) and entry.get("step") == HOME_DRAG_STEP and count_of(entry.get("sample"))
               and entry["sample"] > 0 for entry in entries):
        problems.append(f"{label} logged no batch applied while the drag (step {HOME_DRAG_STEP}) was sampled")


def check_coast_insert(phase, step, applied, problems):
    """The fling step's spare top inserts (`HomeReplayCoast`): the first attempt stores none, and no two attempts store
    the same one. An earlier attempt, whatever status it reports, shows no row inserted or removed while the list
    decelerated: its hold recorded none, and no logged batch of the step inserted its spare while decelerating (an
    earlier attempt that never coasted, stored no spare, or still held it at its end shows neither). When the final
    attempt passed after earlier ones, it stored one, and its hold held and released it at the stop: a stopped
    release applying a held top insert, whose batch names the spare and is the one logged batch of this step that
    inserted it, with the list at rest, and whose sample presents the spare's own row as changed. (The relaunch's
    first page shows every stored post again, the spare included, in a new list.)"""
    earlier = phase.get("attempts") if isinstance(phase.get("attempts"), list) else []
    attempts = [attempt for attempt in earlier if isinstance(attempt, dict)] + [phase]
    stored = []
    for number, attempt in enumerate(attempts, start=1):
        spare = attempt.get("coastInsert")
        if spare is None:
            continue
        if not isinstance(spare, str) or not spare:
            problems.append(f"{step} attempt {number} has a malformed spare top insert {spare!r}")
            continue
        if number == 1:
            problems.append(f"{step} attempt 1 stored the spare top insert {spare}; only a repeated attempt stores one")
        if spare in stored:
            problems.append(f"{step} attempt {number} stored the spare top insert {spare} an earlier attempt stored")
        stored.append(spare)
        if number < len(attempts):
            check_earlier_spare(attempt, number, spare, step, phase.get("stepIndex"), applied, problems)
    for number, attempt in enumerate(attempts[:-1], start=1):
        hold = attempt.get("hold") if isinstance(attempt.get("hold"), dict) else {}
        if hold.get("structureWhileDecelerating") not in (None, []):
            problems.append(f"{step} attempt {number} inserted or removed rows while the list decelerated: batches "
                            f"{hold['structureWhileDecelerating']!r}")
    if len(attempts) == 1 or phase.get("status") != "passed":
        return
    label = f"{step} attempt {len(attempts)} of {len(attempts)}"
    spare = phase.get("coastInsert")
    if not isinstance(spare, str) or not spare:
        problems.append(f"{label} stored no spare top insert to hold")
        return
    hold = phase.get("hold") if isinstance(phase.get("hold"), dict) else {}
    items = {item.get("item"): item for item in hold.get("items") or [] if isinstance(item, dict)}
    entries = [entry for entry in applied or [] if isinstance(entry, dict)
               and entry.get("step") == phase.get("stepIndex")
               and isinstance(entry.get("inserted"), list) and spare in entry["inserted"]]
    samples = phase.get("samples") if isinstance(phase.get("samples"), list) else []
    released, presented = [], False
    for release in hold.get("releases") or []:
        if not isinstance(release, dict) or release.get("reason") != "stopped" or not count_of(release.get("sample")) \
                or not isinstance(release.get("batch"), dict):
            continue
        if not any(isinstance(items.get(item), dict) and items[item].get("kind") == "insert"
                   for item in release.get("items") or []):
            continue
        sequence = release["batch"].get("sequence")
        if not any(entry.get("batch") == sequence and entry.get("decelerating") is False for entry in entries):
            continue
        released.append(release["sample"])
        rows = release["batch"].get("rows")
        sample = samples[release["sample"]] if release["sample"] < len(samples) else None
        changed = sample.get("changedRows") if isinstance(sample, dict) else None
        presented = presented or (isinstance(rows, list) and spare in rows and isinstance(changed, list)
                                  and spare in [raw_id(row) for row in changed])
    if not released:
        problems.append(f"{label}: its spare top insert {spare} was not held during the deceleration and released at "
                        f"the stop")
    elif not presented:
        problems.append(f"{label}: no release sample of its spare top insert {spare} (samples {released}) presents the "
                        f"spare's row as changed")
    if len(entries) != 1:
        problems.append(f"{label}: {len(entries)} logged batches of the step inserted its spare top insert {spare}, "
                        f"expected the release's alone")


def check_earlier_spare(attempt, number, spare, step, step_index, applied, problems):
    """An earlier attempt's spare was not inserted while the list decelerated, whatever status the attempt reports."""
    batches = [entry.get("batch") for entry in applied or [] if isinstance(entry, dict)
               and entry.get("step") == step_index and isinstance(entry.get("inserted"), list)
               and spare in entry["inserted"] and entry.get("decelerating") is True]
    if batches:
        problems.append(f"{step} attempt {number} ({attempt.get('status')}): batches {batches} inserted its spare top "
                        f"insert {spare} while the list decelerated")


def strict_home(seeds, reports, rejudge=None):
    """Returns the reasons the reports are not a green home replay run (empty when they are), and the run's
    qualifying late pan begins. Re-derives the verdicts from the dumped evidence like `strict_candidate`."""
    if len(reports) != 1:
        return [f"expected one home replay report, found {len(reports)}"], []
    report = reports[0]
    problems = []
    found = non_finite(report)
    if found:
        problems.append(f"the home replay report has non-finite numbers at {found[:3]}")
    expected = [("mode", HOME_MODE), ("implementation", "collection"), ("scenario", "home"), ("plannedSeeds", seeds),
                ("state", "done"), ("phaseFilter", None), ("interactive", True)]
    for key, value in expected:
        if report.get(key) != value:
            problems.append(f"{key} is {report.get(key)!r}, expected {value!r}")
    if not report.get("passed"):
        problems.append("the home replay report did not pass")
    if [seed.get("seed") for seed in report.get("seeds", [])] != seeds:
        problems.append("measured seeds differ from the planned seeds")
    order = report.get("observerOrder") or {}
    if not order.get("samplingAfterCommitVerified") or not order.get("verifiedDuringScroll"):
        problems.append("sampling order not verified while scrolling")
    judged = check_rejudged(report, rejudge, problems)
    check_attempts(report, judged, problems)
    check_load_ends(report, rejudge, problems)
    steps = home_steps(report)
    counts = [check_home_seed(seed, problems, report.get("viewport"), judged, steps)
              for seed in report.get("seeds", [])]
    if sum(count[0] for count in counts) == 0:
        problems.append("no late change waited on screen in the run")
    if sum(count[1] for count in counts) == 0:
        problems.append("no media box's growth was held during a fling in the run")
    if sum(count[2] for count in counts) == 0:
        problems.append("no repost's growth was held during a fling in the run")
    late_pans, late_problems = late_pan_events(report, judged)
    return problems + late_problems, late_pans


# Lift delivery (decision 0001, how the probe judges): recorded for every drag and fling, read by no rule yet. A
# fling's onset residual below this is outside the band normal flings showed.
ONSET_RESIDUAL_BAND = -0.5
# `GestureRecord.ListState`: whether the list was decelerating at the probe's first callback of the lift update.
LIST_STATES = {"decelerating": True, "notYetDecelerating": False}


def remembering(rejudge):
    """`rejudge` judging each report once: the lift delivery reads the verdicts the strict checker got."""
    if rejudge is None:
        return None
    verdicts = {}

    def judge(report):
        # The report is kept with its verdicts, so its id is not reused while they are.
        if id(report) not in verdicts:
            verdicts[id(report)] = (report, rejudge(report))
        return verdicts[id(report)][1]
    if hasattr(rejudge, "load_ends"):
        judge.load_ends = rejudge.load_ends
    return judge


def percentile(values, fraction):
    """Nearest-rank percentile of sorted `values`."""
    return values[max(0, math.ceil(fraction * len(values)) - 1)]


def median(values):
    """The median of sorted `values`: the middle value, or the mean of the two middle values for an even count."""
    middle = len(values) // 2
    return values[middle] if len(values) % 2 else (values[middle - 1] + values[middle]) / 2


def lift_delivery(report, judged):
    """Every fling attempt of the report (earlier attempts included): its pan end minus the lift update's model time,
    in ms (`gesture.panEndedTime`; `None` when not recorded or the lift update was not sampled), whether the list was
    decelerating at the probe's first callback of the lift update (`gesture.listAtLiftUpdate`; `None` when not
    recorded), and the onset
    residual of its first deceleration step as the Swift re-judge fitted it (`onsetResidual`), as dicts. Print only:
    nothing here changes a verdict, so an entry that is not an object is skipped (the strict checks report it)."""
    objects = lambda values: [value for value in values if isinstance(value, dict)] if isinstance(values, list) else []
    flings = []
    for seed in objects(report.get("seeds")):
        for phase in objects(seed.get("phases")):
            if phase.get("kind") != "fling":
                continue
            earlier = objects(phase.get("attempts"))
            for index, attempt in enumerate(earlier + [phase]):
                key = (seed.get("seed"), phase.get("stepIndex"), index if index < len(earlier) else None)
                gesture = attempt.get("gesture") if isinstance(attempt.get("gesture"), dict) else {}
                samples = attempt.get("samples") if isinstance(attempt.get("samples"), list) else []
                lift = attempt.get("liftIndex")
                sample = samples[lift] if isinstance(lift, int) and 0 <= lift < len(samples) else None
                offset = None
                ended = gesture.get("panEndedTime")
                if (number(ended) and isinstance(sample, dict) and sample.get("frame") == gesture.get("liftFrame")
                        and number(sample.get("timestamp"))):
                    offset = (ended - sample["timestamp"]) * 1000
                verdict = (judged or {}).get(key)
                residual = verdict.get("onsetResidual") if isinstance(verdict, dict) else None
                state = gesture.get("listAtLiftUpdate")
                decelerating = LIST_STATES.get(state) if isinstance(state, str) else None
                flings.append({"seed": key[0], "step": key[1], "attempt": index + 1, "attempts": len(earlier) + 1,
                               "offset": offset, "decelerating": decelerating,
                               "residual": residual if number(residual) else None})
    return flings


def describe_lift_delivery(report, judged):
    """The lift delivery of a report's flings (`lift_delivery`) as lines: the distribution of the pan end minus the
    lift update's model time, the flings not yet decelerating at the lift update's first callback, and each fling whose
    onset residual lies below `ONSET_RESIDUAL_BAND`."""
    flings = lift_delivery(report, judged)
    offsets = sorted(fling["offset"] for fling in flings if fling["offset"] is not None)
    flags = [fling["decelerating"] for fling in flings if isinstance(fling["decelerating"], bool)]
    lines = [f"Lift delivery (recorded only, no rule reads it): {len(flings)} flings"]
    if offsets:
        lines.append(f"- pan ended minus the lift update's model time ({len(offsets)} flings): min "
                     f"{offsets[0]:.1f} ms, median {median(offsets):.1f} ms, p99 {percentile(offsets, 0.99):.1f} "
                     f"ms, max {offsets[-1]:.1f} ms")
    else:
        lines.append("- pan ended minus the lift update's model time: not recorded")
    lines.append(f"- not yet decelerating at the lift update's first callback: {flags.count(False)} of {len(flags)} "
                 "recorded" if flags else "- decelerating at the lift update's first callback: not recorded")
    fitted = [fling for fling in flings if fling["residual"] is not None]
    outside = [fling for fling in fitted if fling["residual"] < ONSET_RESIDUAL_BAND]
    lines.append(f"- onset residual of the first deceleration step below {ONSET_RESIDUAL_BAND} pt: {len(outside)} of "
                 f"{len(fitted)} fitted onsets")
    for fling in outside:
        offset = f"{fling['offset']:+.1f} ms" if fling["offset"] is not None else "n/a"
        flag = {True: "yes", False: "no"}.get(fling["decelerating"], "n/a")
        lines.append(f"  - seed {fling['seed']} step {fling['step']} attempt {fling['attempt']}/{fling['attempts']}: "
                     f"onset residual {fling['residual']:.3f} pt, pan ended {offset}, decelerating at the first "
                     f"callback: {flag}")
    return lines


def post_change_stalls(report):
    """The post-change stall metric of a report: (change samples, followed by a stall, other samples,
    followed by a stall)."""
    stalls = report.get("postChangeStalls") or {}
    return (stalls.get("changeSamples", 0), stalls.get("changeFollowedByStall", 0), stalls.get("otherSamples", 0),
            stalls.get("otherFollowedByStall", 0))


def describe_stalls(stalls):
    change, change_stalls, other, other_stalls = stalls
    rate = lambda count, total: f"{count}/{total} ({count / total:.1%})" if total else f"{count}/0"
    ratio = (change_stalls / change) / (other_stalls / other) if change and other and other_stalls else None
    return (f"stall after a height-change sample {rate(change_stalls, change)}, after other samples "
            f"{rate(other_stalls, other)}, ratio {f'{ratio:.1f}' if ratio is not None else 'n/a'}")


def max_deviation(seed):
    return max([p.get("maxDeviation") or 0 for p in seed["phases"]] or [0])


def print_lift_delivery(report, rejudge):
    """The strict output's lift delivery lines, with the verdicts the strict checker already got."""
    judged = check_rejudged(report, rejudge, []) if rejudge is not None else None
    for line in describe_lift_delivery(report, judged):
        print(f"  strict: {line}")


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--expect", choices=["pass", "fail"], default="pass")
    parser.add_argument("--strict-candidate", metavar="IMPL", help="candidate gate for this implementation")
    parser.add_argument("--strict-home", action="store_true",
                        help="the real-data mode of the gate: one home replay report")
    parser.add_argument("--seeds", default="1-20", help="candidate seeds (strict mode)")
    parser.add_argument("--rejudge", metavar="PATH",
                        help="spike-rejudge executable (strict mode; default: built with swift build)")
    parser.add_argument("reports", nargs="+")
    options = parser.parse_args(argv)
    reports = []
    for path in options.reports:
        with open(path) as handle:
            reports.append(json.load(handle))
    for report in reports:
        describe(report)
    if options.strict_home:
        # The real-data gate requires an actual pass: the expectation flag does not apply.
        rejudge = None
        try:
            rejudge = remembering(swift_rejudge(options.rejudge or build_rejudge()))
        except RejudgeError as error:
            print(f"  strict: no Swift re-judge: {error}")
        problems, late_pans = strict_home(seed_list(options.seeds), reports, rejudge)
        for problem in problems[:40]:
            print(f"  strict: {problem}")
        print(f"  strict: late pan begins (inconclusive, max {LATE_PAN_CAP}): {len(late_pans)}")
        for event in late_pans:
            print(f"    {describe_late_pan(event)}")
        if len(reports) == 1:
            print_lift_delivery(reports[0], rejudge)
        print(f"  strict summary: {describe_stalls(post_change_stalls(reports[0]))}" if reports else "")
        print(f"overall: {'PASS' if not problems else 'FAIL'} (strict home replay gate)")
        return 0 if not problems else 1
    if options.strict_candidate:
        # The candidate gate requires an actual pass: the expectation flag does not apply.
        rejudge = None
        try:
            rejudge = remembering(swift_rejudge(options.rejudge or build_rejudge()))
        except RejudgeError as error:
            print(f"  strict: no Swift re-judge: {error}")
        problems, late_pans = strict_candidate_details(options.strict_candidate, seed_list(options.seeds), reports,
                                                       rejudge)
        for problem in problems[:40]:
            print(f"  strict: {problem}")
        print(f"  strict: late pan begins (inconclusive, max {LATE_PAN_CAP}): {len(late_pans)}")
        for event in late_pans:
            print(f"    {describe_late_pan(event)}")
        probe = next((report for report in reports if report.get("mode") == "scenario"), None)
        if probe is not None:
            print_lift_delivery(probe, rejudge)
            print(f"  strict summary: {describe_stalls(post_change_stalls(probe))}")
        print(f"overall: {'PASS' if not problems else 'FAIL'} (strict candidate gate)")
        return 0 if not problems else 1
    passed = all(report["passed"] for report in reports)
    print(f"overall: {'PASS' if passed else 'FAIL'} (expected {options.expect})")
    return 0 if passed == (options.expect == "pass") else 1


if __name__ == "__main__":
    sys.exit(main())
