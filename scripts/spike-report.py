#!/usr/bin/env python3
"""Prints a timeline probe report (one line per phase) and checks it against an expectation.

Usage:
  spike-report.py [--expect pass|fail] REPORT.json [RESTORE_REPORT.json ...]
  spike-report.py --strict-candidate IMPL --seeds 1-20 REPORT.json RESTORE_REPORT.json ...

Exit 0 when the reports meet the expectation, 1 otherwise.

--strict-candidate is the candidate gate: the probe report must be the named implementation, the full
scenario without a phase filter, exactly the given seeds, each with the full phase inventory, every
phase passed (none skipped or inconclusive), every real interaction delivered and measured, every
required mutation observed, the sampling order verified while scrolling, and one cold restore report
per seed that passed. A static-only, filtered or partial run is never green.
"""
import argparse
import json
import sys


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
            )
            for failure in phase.get("failures", [])[:3] + phase.get("inconclusive", [])[:3]:
                print(f"        {failure}")


REQUIRED_PHASES = {
    "idle", "resolves", "topInserts", "expandBelowAnchor", "scriptedScroll", "drag", "fling", "gapLoad",
    "dynamicType", "mute", "relaunchRestore",
}


def seed_list(text):
    seeds = []
    for part in text.split(","):
        bounds = [int(value) for value in part.split("-")]
        seeds += list(range(bounds[0], bounds[1] + 1)) if len(bounds) == 2 else bounds
    return seeds


def check_seed(seed, problems):
    label = f"seed {seed['seed']}"
    if not seed["passed"] or seed.get("setupError"):
        problems.append(f"{label} did not pass {seed.get('setupError') or ''}".rstrip())
    if not seed.get("restorePending"):
        problems.append(f"{label} saved no relaunch checkpoint")
    planned = seed.get("plannedPhases", [])
    missing = REQUIRED_PHASES - set(planned)
    if missing:
        problems.append(f"{label} does not plan {sorted(missing)}")
    if [phase["kind"] for phase in seed["phases"]] != planned:
        problems.append(f"{label} phase inventory differs from the plan")
    for phase in seed["phases"]:
        step = f"{label} step {phase['stepIndex']} [{phase['kind']}]"
        if phase["kind"] == "relaunchRestore":
            if phase.get("skipped") != "measured after relaunch":
                problems.append(f"{step} checkpoint not saved")
            continue
        if phase.get("skipped") or phase["status"] != "passed":
            problems.append(f"{step} {phase.get('skipped') or phase['status']}")
        if not phase.get("sampleCount"):
            problems.append(f"{step} has no samples")
        unmet = [item["name"] for item in phase.get("requirements", []) if not item["met"]]
        if unmet:
            problems.append(f"{step} required but not observed: {unmet}")
        if phase["kind"] in ("drag", "fling") and (not phase.get("delivered") or (phase.get("travel") or 0) <= 30):
            problems.append(f"{step} interaction not delivered or not measured")


def strict_candidate(implementation, seeds, reports):
    """Returns the reasons the reports are not a green candidate run (empty when they are)."""
    problems = []
    probes = [report for report in reports if report["mode"] == "scenario"]
    restores = [report for report in reports if report["mode"] == "restore"]
    if len(probes) != 1:
        return [f"expected one probe report, found {len(probes)}"]
    probe = probes[0]
    order = probe["observerOrder"]
    expected = [("implementation", implementation), ("scenario", "full"), ("plannedSeeds", seeds),
                ("state", "awaitingRelaunch"), ("phaseFilter", None)]
    for key, value in expected:
        if probe.get(key) != value:
            problems.append(f"{key} is {probe.get(key)!r}, expected {value!r}")
    if [seed["seed"] for seed in probe["seeds"]] != seeds:
        problems.append("measured seeds differ from the planned seeds")
    if not order.get("samplingAfterCommitVerified") or not order.get("verifiedDuringScroll"):
        problems.append("sampling order not verified while scrolling")
    for seed in probe["seeds"]:
        check_seed(seed, problems)
    restored = {}
    for report in restores:
        if report.get("implementation") != implementation or len(report["seeds"]) != 1:
            problems.append("a restore report is not a single-seed launch of this implementation")
            continue
        restored[report["seeds"][0]["seed"]] = report["seeds"][0]
    for seed in seeds:
        result = restored.get(seed)
        if result is None or not result.get("coldLaunch") or not result["passed"]:
            problems.append(f"seed {seed}: no passed cold restore")
    return problems


def max_deviation(seed):
    return max([p.get("maxDeviation") or 0 for p in seed["phases"]] or [0])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--expect", choices=["pass", "fail"], default="pass")
    parser.add_argument("--strict-candidate", metavar="IMPL", help="candidate gate for this implementation")
    parser.add_argument("--seeds", default="1-20", help="candidate seeds (strict mode)")
    parser.add_argument("reports", nargs="+")
    options = parser.parse_args()
    reports = [json.load(open(path)) for path in options.reports]
    for report in reports:
        describe(report)
    passed = all(report["passed"] for report in reports)
    if options.strict_candidate:
        problems = strict_candidate(options.strict_candidate, seed_list(options.seeds), reports)
        for problem in problems[:40]:
            print(f"  strict: {problem}")
        passed = not problems
    print(f"overall: {'PASS' if passed else 'FAIL'} (expected {options.expect})")
    return 0 if passed == (options.expect == "pass") else 1


if __name__ == "__main__":
    sys.exit(main())
