"""CI's docs-only filter (.github/workflows/ci.yml).

`classify` reads the changed paths, one per line (`git diff --name-only --no-renames`), and prints `code=false` only
when every one is documentation, else `code=true`. `verdict` decides the required `Build and test` check from the
results of the jobs it needs (`toJSON(needs)` in NEEDS) and exits non-zero when it fails. Lint runs for every change,
so it must have succeeded whatever the classification.

Documentation is a Markdown file or anything under docs/. A Markdown file is still code where a build or a check reads
it: under scripts/, .github/ or Config/, and inside the app, test and package folders, whose files Xcode's synchronized
folders and SwiftPM pick up. No changed path counts as code, so an empty diff never skips a test.
"""
import json
import os
import sys

CODE_FOLDERS = ("scripts/", ".github/", "Config/", "Astrenza/", "AstrenzaTests/", "AstrenzaUITests/", "Packages/",
                "Astrenza.xcodeproj/")


def is_documentation(path):
    if path.startswith(CODE_FOLDERS):
        return False
    return path.startswith("docs/") or path.endswith(".md")


def changes_code(paths):
    paths = [path for path in paths if path]
    return not paths or not all(is_documentation(path) for path in paths)


# Jobs that run for every change, documentation only included.
ALWAYS_RUN = ("lint",)


def verdict(needs):
    """Whether `Build and test` passes: the classification and every job of ALWAYS_RUN succeeded, and every other job
    it needs succeeded, or, for a documentation-only change, was skipped. A failed, cancelled, missing or unexpectedly
    skipped job fails it."""
    changes = needs.get("changes", {})
    jobs = {name: job for name, job in needs.items() if name != "changes" and name not in ALWAYS_RUN}
    if changes.get("result") != "success" or not jobs:
        return False
    if any(needs.get(name, {}).get("result") != "success" for name in ALWAYS_RUN):
        return False
    expected = "skipped" if changes.get("outputs", {}).get("code") == "false" else "success"
    return all(job.get("result") == expected for job in jobs.values())


def main(arguments):
    if arguments == ["classify"]:
        print("code=" + ("true" if changes_code(sys.stdin.read().splitlines()) else "false"))
        return 0
    if arguments == ["verdict"]:
        needs = json.loads(os.environ["NEEDS"])
        for name in sorted(needs):
            print(f"{name}: {needs[name].get('result')}")
        passed = verdict(needs)
        print("Build and test: " + ("pass" if passed else "fail"))
        return 0 if passed else 1
    print("usage: ci_changes.py classify|verdict", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
