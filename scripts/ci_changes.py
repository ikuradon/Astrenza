"""What a CI run has to do for the paths that changed, and whether it counts for main (.github/workflows/ci.yml).

`classify` reads the changed paths, one per line (`git diff --name-only --no-renames`), and prints the workflow's
outputs: `code` (the app tests and the Linux job run), `shards` (which shards of `make test-app-shard`) and `release`
(the Release check runs, and for main the package's tests before it). A change of documentation alone needs nothing but
lint. With FOR_MAIN=false, a pull request into another branch, the run is light: the slow timeline shards and the
Release check run only for the paths they guard. Any other run does everything, and so does one without a path, whose
change could not be read.

`verdict` decides the required check `Build and test` from the jobs it needs (`toJSON(needs)` in NEEDS) and exits
non-zero when it fails. It passes a run that did everything or that needed nothing, never a light one. With
FOR_MAIN=false it decides nothing: that run has no such check, and its jobs report for themselves.

Documentation is a Markdown file or anything under docs/. A Markdown file is still code where a build or a check reads
it: under scripts/, .github/ or Config/, and inside the app, test and package folders, whose files Xcode's synchronized
folders and SwiftPM pick up.
"""
import json
import os
import re
import sys

CODE_FOLDERS = ("scripts/", ".github/", "Config/", "Astrenza/", "AstrenzaTests/", "AstrenzaUITests/",
                "NotificationService/", "Packages/", "Astrenza.xcodeproj/")

# What decides what runs, and a name git could only print in quotes.
GUARDS_EVERYTHING = ("Makefile", ".github/", "scripts/ci_changes.py", '"')

# What places a row: the container, the synthetic timeline and its harness; the sources' anchors, holds and gaps; which
# rows there are and how high they are; the suites themselves and the world that feeds them. All of Timeline/ would be
# too much, as nearly every branch changes something there. The views inside a row, the parts of a profile's header and
# the end row are left out: the suites that measure them are in the shard that always runs.
TIMELINE = re.compile(r"""
    Astrenza/Timeline/ (
        [^/]+ $ | (Collection | Harness)/ | Home/ (HomeGapRow | HomeScanRow | HomeReplayFeed) \.swift $
      | Row/ (TimelineLayoutPolicy | TimelineRowView | HomePostRowContent) \.swift $ | Profile/ProfileRows \.swift $ )
  | Packages/AstrenzaKit/Sources/ (
        TimelineSources/ ([^/]+ $ | Home/) | HomeTimeline/Home (Materializer | Window | RowLayout | MediaLayout)
      | (TimelineRows | TimelineSpikeKit | DebugTimelineWorld | RelayWorld | FakeRelay)/ )
  | AstrenzaTests/Timeline/ (
        Simulation/ | Home/ (HomeWorkload | Workload | HomeReplay | HomeFixtures) | Profile/ProfileWorkload
      | TimelineRowLayoutPolicyTests \.swift $ )
""", re.VERBOSE)

# What the Release app is linked from, the sources its configuration leaves out (EXCLUDED_SOURCE_FILE_NAMES), and the
# check itself.
RELEASE = re.compile(r"""
    Packages/AstrenzaKit/Package \. (swift | resolved) $ | Astrenza\.xcodeproj/ | Config/ | NotificationService/
  | scripts/check_release_symbols\.py $
  | Astrenza/ (DesignPage | DevIcon | Timeline/ (Harness | Probe | Naive | SwiftUI))/
  | Astrenza/Timeline/ (Home/HomeReplayFeed | TimelineImplementation | TimelineListView | TimelineSpikeScreen) \.swift $
""", re.VERBOSE)


def outputs(code, shards, release):
    return {"code": json.dumps(code), "shards": json.dumps(shards), "release": json.dumps(release)}


# The shards of the Makefile: `rest` is every app unit test but the slow timeline suites, which the others hold.
EVERYTHING = outputs(True, ["container", "workloads", "rest"], True)
NOTHING = outputs(False, [], False)


def is_documentation(path):
    if path.startswith(CODE_FOLDERS):
        return False
    return path.startswith("docs/") or path.endswith(".md")


def classify(paths, for_main):
    paths = [path for path in paths if path]
    if paths and all(is_documentation(path) for path in paths):
        return NOTHING
    if for_main or not paths or any(path.startswith(GUARDS_EVERYTHING) for path in paths):
        return EVERYTHING
    light = outputs(True, ["rest"], any(RELEASE.match(path) for path in paths))
    return dict(light, shards=EVERYTHING["shards"]) if any(TIMELINE.match(path) for path in paths) else light


# Jobs that run for every change, documentation only included.
ALWAYS_RUN = ("changes", "lint")


def verdict(needs):
    """Whether `Build and test` passes: the classification and lint succeeded, and every other job succeeded when all
    had to run, or was skipped when none had to. Outputs that say anything else, a light run's among them, fail it, as
    does a failed, cancelled, missing or unexpectedly skipped job."""
    if any(needs.get(name, {}).get("result") != "success" for name in ALWAYS_RUN):
        return False
    expected = {"success": EVERYTHING, "skipped": NOTHING}
    results = {job.get("result") for name, job in needs.items() if name not in ALWAYS_RUN}
    return any(results == {result} and needs["changes"].get("outputs") == decided
               for result, decided in expected.items())


def main(arguments):
    # Only the exact word makes a run light.
    for_main = os.environ.get("FOR_MAIN") != "false"
    if arguments == ["classify"]:
        for name, value in classify(sys.stdin.read().splitlines(), for_main).items():
            print(f"{name}={value}")
        return 0
    if arguments == ["verdict"]:
        needs = json.loads(os.environ["NEEDS"])
        for name in sorted(needs):
            print(f"{name}: {needs[name].get('result')}")
        if not for_main:
            print("::notice::This run is no check for main. When main becomes the base of the pull request, close it "
                  "and open it again: that starts the full run.")
            return 0
        passed = verdict(needs)
        print("Build and test: " + ("pass" if passed else "fail"))
        return 0 if passed else 1
    print("usage: ci_changes.py classify|verdict", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
