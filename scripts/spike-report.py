#!/usr/bin/env python3
"""Prints a timeline probe report (one line per phase) and checks it against an expectation.

Usage: spike-report.py [--expect pass|fail] REPORT.json [RESTORE_REPORT.json]
Exit 0 when the reports meet the expectation, 1 otherwise.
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
            )
            for failure in phase.get("failures", [])[:3] + phase.get("inconclusive", [])[:3]:
                print(f"        {failure}")


def max_deviation(seed):
    return max([p.get("maxDeviation") or 0 for p in seed["phases"]] or [0])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--expect", choices=["pass", "fail"], default="pass")
    parser.add_argument("reports", nargs="+")
    options = parser.parse_args()
    reports = [json.load(open(path)) for path in options.reports]
    for report in reports:
        describe(report)
    passed = all(report["passed"] for report in reports)
    print(f"overall: {'PASS' if passed else 'FAIL'} (expected {options.expect})")
    return 0 if passed == (options.expect == "pass") else 1


if __name__ == "__main__":
    sys.exit(main())
