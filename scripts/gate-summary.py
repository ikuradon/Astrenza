#!/usr/bin/env python3
"""Prints a markdown summary of a local timeline gate run (`make gate-local`, `scripts/gate-local.sh`) for a
pull request body: the commit, the simulator (or both simulators and the steps each ran, when the gate split its
steps over two), every step's result, the result of every seed (probe and cold restore), the largest deviation of
every phase over all seeds, the strict checker's verdict, the run's late UIKit pan begins and, per mode, the lift
delivery of the flings (`spike-report.py`'s `describe_lift_delivery`; print only, no verdict reads it).

The strict verdict is computed here with the strict checker itself (`spike-report.py --strict-candidate`)
from the candidate gate's reports, so the summary cannot disagree with it. The real-data mode (`--home`, the home
replay: decision 0002, M2b-6b part 2) gets its own section, with the verdict of `spike-report.py --strict-home` on
its report, the result and workload of every seed and the largest deviation of every phase. A run of one mode
summarises that mode only. Late pan begins (decision 0002, gate tooling) are the candidate's and the home replay's
qualifying ones as the strict checker re-derives them, plus those the probe tests' reports state, re-derived from
their dumps with the same rules; more than one in the run (both modes together), or one of the probe tests' that
does not qualify, fails it: the summary says so and exits 1. The probe tests' repeated drags and flings (the
fault-matrix controls') are checked against the retry rule as the strict checker checks the candidate's and the
home replay's, and counted; a repeat the rule does not allow fails the run the same way."""
import argparse
import glob
import importlib.util
import json
import os
import re

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "spike-report.py")
spec = importlib.util.spec_from_file_location("spike_report", SCRIPT)
spike_report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(spike_report)

# Lines a step's log may contain that the run should mention: the harness's setup detour (a report note) and
# the fault test's repeated launch after a setup error (test output).
LOG_MARKERS = ("launching again",)
NOTE_MARKERS = ("setup: detour to",)


def load_reports(directory):
    reports = {}
    for path in sorted(glob.glob(os.path.join(directory, "*.json"))):
        if "diagnostics" in os.path.basename(path):
            continue
        with open(path) as handle:
            reports[os.path.basename(path)] = json.load(handle)
    return reports


def describe_destination(destination, devices):
    """`device type, runtime` of the destination: from `simctl list devices -j` output for an `id=`
    destination, else from its `name=` and `OS=` keys."""
    keys = dict(part.split("=", 1) for part in destination.split(",") if "=" in part)
    udid = keys.get("id")
    if udid and devices:
        for runtime, entries in devices.get("devices", {}).items():
            for device in entries:
                if device.get("udid") == udid:
                    match = re.search(r"SimRuntime\.(\w+)-(\d+)-(\d+)", runtime)
                    version = f"{match.group(1)} {match.group(2)}.{match.group(3)}" if match else runtime
                    # The device type, not the simulator's own name (which is whatever its creator chose).
                    kind = (device.get("deviceTypeIdentifier") or "").rpartition("SimDeviceType.")[2]
                    return f"{kind.replace('-', ' ') or 'unknown device'}, {version} simulator"
    name = keys.get("name", "unknown device")
    return f"{name}, iOS {keys['OS']} simulator" if "OS" in keys else f"{name} simulator"


def number(value):
    return f"{value:.3f}" if isinstance(value, (int, float)) else "n/a"


def interactions(seed):
    """Repeated attempts and hitch-window retries of the seed's drags and flings."""
    phases = [phase for phase in seed.get("phases", []) if phase.get("kind") in ("drag", "fling")]
    return sum(len(phase.get("attempts", [])) for phase in phases), sum(phase.get("hitchRetries") or 0 for phase in phases)


def attempt_counts(*reports):
    """The drag and fling attempts of reports: (touch-gap attempts, other inconclusive attempts, the largest number
    of attempts of one step). A touch-gap attempt is inconclusive with `touchGapBeforeLift` among its reasons."""
    gapped = other = largest = 0
    for seed in (seed for report in reports for seed in (report or {}).get("seeds", [])):
        for phase in seed.get("phases", []):
            if phase.get("kind") not in ("drag", "fling"):
                continue
            attempts = [item for item in phase.get("attempts") or [] if isinstance(item, dict)] + [phase]
            largest = max(largest, len(attempts))
            for attempt in attempts:
                if attempt.get("status") != "inconclusive":
                    continue
                if spike_report.lists_touch_gap(attempt.get("inconclusive")):
                    gapped += 1
                else:
                    other += 1
    return gapped, other, largest


def describe_attempts(*reports):
    gapped, other, largest = attempt_counts(*reports)
    return (f"Inconclusive attempts: {gapped} with a touch gap (not counted), {other} other; at most {largest} "
            f"attempts at one step.")


def restore_by_seed(reports):
    restores = {}
    for report in reports.values():
        if report.get("mode") != "restore":
            continue
        for seed in report.get("seeds", []):
            phase = next((p for p in seed.get("phases", []) if p.get("kind") == "relaunchRestore"), None)
            restores[seed.get("seed")] = (seed, phase)
    return restores


def seed_rows(probe, restores, seeds):
    lines = ["| Seed | Probe | Max deviation (pt) | Repeated attempts | Inconclusive phases | Cold restore |",
             "| ---: | --- | ---: | ---: | ---: | --- |"]
    measured = {seed.get("seed"): seed for seed in (probe or {}).get("seeds", [])}
    for number_ in seeds:
        seed = measured.get(number_)
        restored = restores.get(number_)
        if restored and restored[1]:
            restore = f"{restored[1].get('status')} {number(restored[1].get('maxDeviation'))} pt"
        else:
            restore = "missing"
        if seed is None:
            lines.append(f"| {number_} | missing | n/a | n/a | n/a | {restore} |")
            continue
        result = "pass" if seed.get("passed") else "**FAIL**"
        if seed.get("setupError"):
            result += f" (setup error: {seed['setupError']})"
        repeated, _ = interactions(seed)
        inconclusive = sum(1 for p in seed.get("phases", []) if p.get("status") == "inconclusive")
        lines.append(f"| {number_} | {result} | {number(spike_report.max_deviation(seed))} | {repeated} | "
                     f"{inconclusive} | {restore} |")
    return lines


def phase_rows(probe, restores):
    """Largest deviation of every step over all seeds, with its status counts."""
    steps = {}
    for seed in (probe or {}).get("seeds", []):
        for phase in seed.get("phases", []):
            steps.setdefault((phase.get("stepIndex"), phase.get("kind")), []).append(phase)
    for seed, phase in restores.values():
        if phase:
            steps.setdefault((phase.get("stepIndex"), "relaunchRestore (cold)"), []).append(phase)
    lines = ["| Step | Phase | Max deviation (pt) | Passed | Inconclusive | Failed | Skipped |",
             "| ---: | --- | ---: | ---: | ---: | ---: | ---: |"]
    for (step, kind), phases in sorted(steps.items(), key=lambda item: (item[0][0] or 0, item[0][1] or "")):
        deviations = [p.get("maxDeviation") for p in phases if isinstance(p.get("maxDeviation"), (int, float))]
        count = lambda status: sum(1 for p in phases if p.get("status") == status and not p.get("skipped"))
        skipped = sum(1 for p in phases if p.get("skipped"))
        lines.append(f"| {step} | {kind} | {number(max(deviations) if deviations else None)} | {count('passed')} | "
                     f"{count('inconclusive')} | {count('failed')} | {skipped} |")
    return lines


def markers(report_directories, log_directory):
    found = []
    for directory in report_directories:
        for name, report in load_reports(directory).items():
            for note in report.get("notes", []):
                if any(marker in note for marker in NOTE_MARKERS):
                    found.append(f"{name}: {note}")
    for path in sorted(glob.glob(os.path.join(log_directory, "*.log"))) if log_directory else []:
        with open(path, errors="replace") as handle:
            for line in handle:
                if any(marker in line for marker in LOG_MARKERS):
                    found.append(f"{os.path.basename(path)}: {line.strip()}")
    return list(dict.fromkeys(found))


def read_steps(path):
    steps = []
    if path and os.path.exists(path):
        with open(path) as handle:
            for line in handle:
                name, _, code = line.rstrip("\n").partition("\t")
                if name:
                    steps.append((name, int(code) if code.strip().lstrip("-").isdigit() else None))
    return steps


def probe_tests(report_directories, rejudge):
    """The other reports (the probe tests', the fault-matrix controls' among them), checked with the re-judge
    (`spike_report.check_probe_test`): (late pan begins as (report name, event) pairs, the problems with them, the
    lines on their repeated drags and flings, whether one broke the retry rule)."""
    events, problems, broken, reports = [], [], [], []
    for directory in report_directories:
        for name, report in load_reports(directory).items():
            found, issues, attempts = spike_report.check_probe_test(report, rejudge)
            events += [(name, event) for event in found]
            problems += [f"{name}: {issue}" for issue in issues]
            broken += [f"{name}: {issue}" for issue in attempts]
            reports.append(report)
    lines = [f"Probe tests' drags and flings: {describe_attempts(*reports)}"]
    lines += [f"- **FAIL**: {problem}" for problem in broken]
    return events, problems, lines, bool(broken)


def late_pan_rows(checked_events, probe_events, probe_problems):
    """The run's late pan begins: the candidate's and the home replay's (re-derived by the strict checkers), as
    (mode label, event) pairs, and the probe tests' (`probe_tests`), re-derived with the same rules. Returns (lines,
    failed): failed when more than the cap occur or a probe test's late pan begin does not qualify or cannot be
    re-derived."""
    events = list(checked_events) + list(probe_events)
    problems = list(probe_problems)
    cap = spike_report.LATE_PAN_CAP
    lines = [f"Late pan begins (inconclusive, max {cap}): {len(events)}"]
    lines += [f"- {source}: {spike_report.describe_late_pan(event)}" for source, event in events]
    lines += [f"- **FAIL**: {problem}" for problem in problems]
    if len(events) > cap:
        lines.append(f"- **FAIL**: more than {cap} late pan begin in the run")
    return lines, len(events) > cap or bool(problems)


def summary(implementation, seeds_text, candidate_directory, commit, device, steps, report_directories=(),
            log_directory=None, rejudge=None, home_directory=None):
    """`rejudge`: the strict checker's Swift re-judge of drags and flings (`spike_report.swift_rejudge`)."""
    return summary_and_late_pans(implementation, seeds_text, candidate_directory, commit, device, steps,
                                 report_directories, log_directory, rejudge, home_directory)[0]


def home_seed_rows(report, seeds):
    """The home replay's seeds: verdict, largest deviation, repeated attempts and what the trace brought on screen."""
    lines = ["| Seed | Replay | Max deviation (pt) | Repeated attempts | Batches | Top | Late | Removed | Resolved | "
             "Waited on screen | Held in a fling | Gap loads (posts) | Relaunch (pt) |",
             "| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    measured = {seed.get("seed"): seed for seed in (report or {}).get("seeds", [])}
    for number_ in seeds:
        seed = measured.get(number_)
        if seed is None:
            lines.append(f"| {number_} | missing | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a |")
            continue
        result = "pass" if seed.get("passed") else "**FAIL**"
        if seed.get("setupError"):
            result += f" (setup error: {seed['setupError']})"
        home = seed.get("home") or {}
        value = lambda key: home.get(key, "n/a")
        lines.append(f"| {number_} | {result} | {number(spike_report.max_deviation(seed))} | {interactions(seed)[0]} | "
                     f"{value('replayedBatches')}/{value('traceBatches')} | {value('topInserted')} | "
                     f"{value('lateInserted')} | {value('removed')} | {value('resolved')} | "
                     f"{value('waitedOnScreen')} | {value('heldReleased')} | {value('gapLoads')} ({value('filled')}) | "
                     f"{relaunch_deviation(seed)} |")
    return lines


def relaunch_deviation(seed):
    """The largest deviation of the seed's relaunch restore (the home replay's relaunch step), or n/a."""
    phase = next((phase for phase in seed.get("phases", []) if phase.get("kind") == "relaunchRestore"), None)
    return number(phase.get("maxDeviation")) if phase and phase.get("maxDeviation") is not None else "n/a"


def home_section(seeds_text, home_directory, rejudge):
    """The real-data mode's section and its qualifying late pan begins."""
    seeds = spike_report.seed_list(seeds_text)
    reports = list(load_reports(home_directory).values())
    report = next((r for r in reports if r.get("mode") == spike_report.HOME_MODE), None)
    problems, late_pans = spike_report.strict_home(seeds, reports, rejudge)
    verdict = "PASS" if not problems else "**FAIL**"
    lines = ["### Real-data mode (home replay)", "",
             f"Seeds {seeds_text}: each seed's world-loop trace replayed through a verified in-memory store, "
             "`HomeFeed`, `HomeTimelineSource` and the collection list; steps "
             f"{', '.join(spike_report.HOME_PHASES)}.", "",
             f"Strict checker (`spike-report.py --strict-home --seeds {seeds_text}`): {verdict}"]
    lines += [f"- {problem}" for problem in problems[:20]]
    if len(problems) > 20:
        lines.append(f"- … {len(problems) - 20} more")
    if report is not None:
        repeated = sum(interactions(seed)[0] for seed in report.get("seeds", []))
        lines += ["", f"Repeated interaction attempts: {repeated}. {describe_attempts(report)} "
                  f"{spike_report.describe_stalls(spike_report.post_change_stalls(report)).capitalize()}."]
        lines += [""] + lift_delivery(report, rejudge)
    lines += ["", "#### Seeds", ""] + home_seed_rows(report, seeds)
    lines += ["", "#### Max deviation per phase (all seeds)", ""] + phase_rows(report, {})
    return lines, late_pans


def summary_and_late_pans(implementation, seeds_text, candidate_directory, commit, device, steps,
                          report_directories=(), log_directory=None, rejudge=None, home_directory=None, lanes=None):
    """The summary and whether the run's late pan begins or the probe tests' retries fail it (`late_pan_rows`,
    `probe_tests`). `candidate_directory` or
    `home_directory` may be None when the run left that mode out. `lanes`: when the gate split its steps over two
    simulators, (lane, device, steps) of each, and `device` is unused."""
    seeds = spike_report.seed_list(seeds_text)
    rejudge = spike_report.remembering(rejudge)
    modes = [name for name, directory in (("synthetic", candidate_directory), ("real data", home_directory))
             if directory]
    lines = ["## Local timeline gate", "",
             f"- Commit: `{commit}`"]
    if lanes:
        lines.append("- Devices: two simulators, the steps split between them; the app built once for testing, then "
                     "tested on both without building")
        lines += [f"  - {lane}: {lane_device}: {', '.join(lane_steps) or 'no step'}"
                  for lane, lane_device, lane_steps in lanes]
    else:
        lines.append(f"- Device: {device}")
    lines.append(f"- Modes: {' and '.join(modes)}")
    if candidate_directory:
        lines.append(f"- Candidate: `{implementation}`, seeds {seeds_text}, full scenario, then a cold restore per seed")
    if home_directory:
        lines.append(f"- Real data: the home replay, seeds {seeds_text}")
    lines += ["- Interactions: an inconclusive drag or fling is repeated, failures never: at most "
              f"{spike_report.ATTEMPTS_COUNTED} attempts count, an attempt inconclusive for a touch gap before the lift "
              f"does not (never a pass), at most {spike_report.ATTEMPTS_MAXIMUM} in all; no extra "
              "hitch-window retries; a late UIKit pan begin is inconclusive only when the strict checker re-derives "
              f"its conditions, at most {spike_report.LATE_PAN_CAP} per run", ""]
    if steps:
        lines += ["| Step | Result |", "| --- | --- |"]
        results = {0: "pass", None: "**FAIL** (no result)"}
        lines += [f"| {name} | {results.get(code, f'**FAIL** (exit {code})')} |" for name, code in steps]
        lines.append("")
    late_pans = []
    if candidate_directory:
        candidate_lines, candidate_late_pans = candidate_section(implementation, seeds_text, candidate_directory,
                                                                 rejudge)
        lines += candidate_lines
        late_pans += [("candidate", event) for event in candidate_late_pans]
    home_lines = []
    if home_directory:
        home_lines, home_late_pans = home_section(seeds_text, home_directory, rejudge)
        late_pans += [("home", event) for event in home_late_pans]
    probe_events, probe_problems, probe_lines, probe_failed = probe_tests(report_directories, rejudge)
    late_lines, late_failed = late_pan_rows(late_pans, probe_events, probe_problems)
    lines += [""] + late_lines
    if report_directories:
        lines += [""] + probe_lines
    if candidate_directory:
        reports = load_reports(candidate_directory)
        probe = next((r for r in reports.values() if r.get("mode") == "scenario"), None)
        restores = restore_by_seed(reports)
        lines += ["", "### Seeds", ""] + seed_rows(probe, restores, seeds)
        lines += ["", "### Max deviation per phase (all seeds)", ""] + phase_rows(probe, restores)
    if home_lines:
        lines += [""] + home_lines
    found = markers([directory for directory in (candidate_directory, home_directory) if directory]
                    + list(report_directories), log_directory)
    lines += ["", "### Setup detours and repeated launches", ""]
    lines += [f"- {line}" for line in found] if found else ["None."]
    return "\n".join(lines) + "\n", late_failed or probe_failed


def candidate_section(implementation, seeds_text, candidate_directory, rejudge):
    """The synthetic candidate gate's verdict and interactions, and its qualifying late pan begins."""
    seeds = spike_report.seed_list(seeds_text)
    reports = load_reports(candidate_directory)
    probe = next((r for r in reports.values() if r.get("mode") == "scenario"), None)
    problems, late_pans = spike_report.strict_candidate_details(implementation, seeds, list(reports.values()),
                                                                rejudge)
    lines = []
    verdict = "PASS" if not problems else "**FAIL**"
    lines.append(f"Strict checker (`spike-report.py --strict-candidate {implementation} --seeds {seeds_text}`): "
                 f"{verdict}")
    lines += [f"- {problem}" for problem in problems[:20]]
    if len(problems) > 20:
        lines.append(f"- … {len(problems) - 20} more")
    if probe is not None:
        repeated = sum(interactions(seed)[0] for seed in probe.get("seeds", []))
        hitch = sum(interactions(seed)[1] for seed in probe.get("seeds", []))
        lines += ["", f"Repeated interaction attempts: {repeated} (hitch-window retries: {hitch}). "
                  f"{describe_attempts(probe)} "
                  f"{spike_report.describe_stalls(spike_report.post_change_stalls(probe)).capitalize()}."]
        lines += [""] + lift_delivery(probe, rejudge)
    return lines, late_pans


def lift_delivery(report, rejudge):
    """The lift delivery of a mode's flings (`spike_report.describe_lift_delivery`), with the verdicts the strict
    checker got. Print only."""
    judged = spike_report.check_rejudged(report, rejudge, []) if rejudge is not None else None
    return spike_report.describe_lift_delivery(report, judged)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--implementation", default="collection")
    parser.add_argument("--seeds", default="1-20")
    parser.add_argument("--candidate", help="report directory of the candidate gate (the synthetic mode)")
    parser.add_argument("--home", help="report directory of the home replay (the real-data mode)")
    parser.add_argument("--reports", action="append", default=[], help="other report directories")
    parser.add_argument("--logs", help="directory of the steps' logs")
    parser.add_argument("--steps", help="tab-separated step name and exit code per line")
    parser.add_argument("--commit", default="unknown")
    parser.add_argument("--destination", default="")
    parser.add_argument("--devices", help="`xcrun simctl list devices -j` output")
    parser.add_argument("--destination-b", default="",
                        help="the second simulator, when the gate split its steps over two (lane B)")
    parser.add_argument("--lane-a", default="", help="comma-separated steps that ran on --destination (lane A)")
    parser.add_argument("--lane-b", default="", help="comma-separated steps that ran on --destination-b (lane B)")
    parser.add_argument("--rejudge", metavar="PATH",
                        help="spike-rejudge executable (default: built with swift build, as spike-report.py does)")
    options = parser.parse_args(argv)
    if not options.candidate and not options.home:
        parser.error("give --candidate, --home or both")
    rejudge = None
    try:
        rejudge = spike_report.swift_rejudge(options.rejudge or spike_report.build_rejudge())
    except spike_report.RejudgeError:
        pass  # The strict checker's problems then say the drags and flings were not judged again.
    devices = None
    if options.devices and os.path.exists(options.devices):
        with open(options.devices) as handle:
            devices = json.load(handle)
    lanes = None
    if options.destination_b:
        lanes = [(lane, describe_destination(destination, devices), [step for step in names.split(",") if step])
                 for lane, destination, names in (("A", options.destination, options.lane_a),
                                                  ("B", options.destination_b, options.lane_b))]
    text, late_failed = summary_and_late_pans(
        options.implementation, options.seeds, options.candidate, options.commit,
        describe_destination(options.destination, devices), read_steps(options.steps), options.reports, options.logs,
        rejudge, options.home, lanes)
    print(text, end="")
    # More late pan begins than the cap, a probe test's that does not qualify, or a probe test's repeat the retry
    # rule does not allow fail the run (the candidate's alone already fail the strict step).
    return 1 if late_failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
