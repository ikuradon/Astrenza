"""What a CI run does for which change, when the required `Build and test` check passes, above all that a light run
never counts for main, and the workflow's wiring of both (run with `make test-scripts`)."""
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)
SCRIPT = os.path.join(ROOT, "scripts", "ci_changes.py")
WORKFLOW = os.path.join(ROOT, ".github", "workflows", "ci.yml")
# The run is main's. GitHub compares strings without regard to case, so only its own expression may say it.
FOR_MAIN = "github.event_name == 'push' || github.base_ref == 'main'"
# What `classify` prints: for main or an unknown change, for documentation, and for a light run that touches nothing
# guarded.
EVERYTHING = {"code": "true", "shards": '["container", "workloads", "rest"]', "release": "true"}
NOTHING = {"code": "false", "shards": "[]", "release": "false"}
LIGHT = {"code": "true", "shards": '["rest"]', "release": "false"}
STUB_GIT = """#!/bin/sh
echo "$*" >> "$STUB_LOG"
case " $* " in
  *" fetch "*) exit "${STUB_FETCH_STATUS:-0}" ;;
  *" diff "*) printf '%s' "$STUB_DIFF"; exit "${STUB_DIFF_STATUS:-0}" ;;
esac
exit 1
"""


def parsed(text):
    return dict(line.split("=", 1) for line in text.splitlines())


def classify(*paths, for_main="true"):
    result = subprocess.run([sys.executable, SCRIPT, "classify"], input="".join(f"{path}\n" for path in paths),
                            env=dict(os.environ, FOR_MAIN=for_main), capture_output=True, text=True, check=True)
    return parsed(result.stdout)


def verdict(needs, for_main="true"):
    environment = dict(os.environ, NEEDS=json.dumps(needs), FOR_MAIN=for_main)
    return subprocess.run([sys.executable, SCRIPT, "verdict"], env=environment, capture_output=True,
                          text=True).returncode


def needs(outputs, **results):
    """The `needs` of `Build and test`: the classification, lint (succeeded unless given) and the given jobs."""
    jobs = {"changes": {"result": "success", "outputs": dict(outputs)}, "lint": {"result": "success", "outputs": {}}}
    jobs.update({name.replace("_", "-"): {"result": result, "outputs": {}} for name, result in results.items()})
    return jobs


def workflow_jobs():
    """The lines of each job in ci.yml, by job id."""
    jobs, current = {}, None
    with open(WORKFLOW, encoding="utf-8") as workflow:
        lines = workflow.read().splitlines()
    for line in lines[lines.index("jobs:") + 1:]:
        match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if match:
            current = match.group(1)
            jobs[current] = []
        elif line.strip() and not line.startswith(" "):
            break
        elif current:
            jobs[current].append(line)
    return jobs


def classify_step():
    """The shell script of the `changes` job's classify step."""
    lines = workflow_jobs()["changes"]
    starts = [index for index, line in enumerate(lines) if line.strip() == "run: |"]
    if len(starts) != 1:
        raise AssertionError("the changes job has one multi-line run step")
    body, indent = [], None
    for line in lines[starts[0] + 1:]:
        if line.strip():
            if indent is None:
                indent = len(line) - len(line.lstrip())
            if len(line) - len(line.lstrip()) < indent:
                break
            body.append(line[indent:])
        else:
            body.append("")
    return "\n".join(body) + "\n"


def run_classify_step(for_main="true", base_sha="b" * 40, diff="", fetch_status=0, diff_status=0):
    """Runs the classify step with a stub git; returns its outputs and the git commands it ran."""
    with tempfile.TemporaryDirectory() as directory:
        stub = os.path.join(directory, "git")
        with open(stub, "w", encoding="utf-8") as script:
            script.write(STUB_GIT)
        os.chmod(stub, 0o755)
        output, log = os.path.join(directory, "output"), os.path.join(directory, "git.log")
        open(output, "w").close()
        open(log, "w").close()
        environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], GITHUB_OUTPUT=output,
                           FOR_MAIN=for_main, BASE_SHA=base_sha, STUB_LOG=log, STUB_DIFF=diff,
                           STUB_FETCH_STATUS=str(fetch_status), STUB_DIFF_STATUS=str(diff_status))
        subprocess.run(["bash", "-e", "-c", classify_step()], cwd=ROOT, env=environment, capture_output=True,
                       check=True)
        with open(output, encoding="utf-8") as result, open(log, encoding="utf-8") as commands:
            return parsed(result.read()), commands.read().splitlines()


class ClassifyTests(unittest.TestCase):
    def test_documentation_alone_needs_nothing_but_lint(self):
        for paths in (["docs/plan/v1-plan.md"], ["README.md", "AGENTS.md", "docs/decisions/0005-example.md"],
                      ["docs/images/diagram.svg"]):
            self.assertEqual(classify(*paths), NOTHING, paths)
            self.assertEqual(classify(*paths, for_main="false"), NOTHING, paths)

    def test_any_code_runs_everything_for_main(self):
        for path in ("Makefile", "scripts/gate-local.sh", "scripts/notes.md", ".github/workflows/ci.yml",
                     ".github/notes.md", "Config/Local.xcconfig.example", "Config/notes.md",
                     "Astrenza.xcodeproj/project.pbxproj", "Astrenza.xcodeproj/notes.md",
                     "Packages/AstrenzaKit/Package.swift", "Packages/AstrenzaKit/Package.resolved", ".swiftlint.yml",
                     "Packages/AstrenzaKit/Sources/SyncCore/OutboxPlanner.swift",
                     "Packages/AstrenzaKit/Tests/RelayPoolTests/Traces/README.md", "Astrenza/Notes.md",
                     "AstrenzaTests/Notes.md", "AstrenzaUITests/Notes.md", "NotificationService/Notes.md", "NOTES.MD", '"docs/\\346\\227\\245.md"'):
            self.assertEqual(classify(path), EVERYTHING, path)
            self.assertEqual(classify("README.md", path), EVERYTHING, path)

    def test_only_the_exact_word_makes_a_run_light(self):
        path = "Astrenza/Account/AppModel.swift"
        self.assertEqual(classify(path, for_main="false"), LIGHT)
        for for_main in ("", "False", "true", "no"):
            self.assertEqual(classify(path, for_main=for_main), EVERYTHING, for_main)

    def test_a_light_run_runs_the_slow_suites_for_what_places_a_row(self):
        kit = "Packages/AstrenzaKit/Sources/"
        for path in ("Astrenza/Timeline/Collection/TimelineStackLayout.swift", "Astrenza/Timeline/TimelineStore.swift",
                     "Astrenza/Timeline/Home/HomeGapRow.swift", "Astrenza/Timeline/Row/TimelineLayoutPolicy.swift",
                     "Astrenza/Timeline/Profile/ProfileRows.swift", kit + "TimelineSources/TimelineGrowthHold.swift",
                     kit + "TimelineSources/Home/HomeTimelineSource+Gaps.swift",
                     kit + "TimelineSpikeKit/AnchorPicker.swift", kit + "HomeTimeline/HomeMaterializer+Rows.swift",
                     kit + "RelayWorld/World.swift",
                     "AstrenzaTests/Timeline/Simulation/ContainerSimulation.swift",
                     "AstrenzaTests/Timeline/Home/HomeWorkloadTests.swift"):
            self.assertEqual(classify("README.md", path, for_main="false"),
                             dict(LIGHT, shards=EVERYTHING["shards"]), path)
        for path in ("Astrenza/Timeline/Row/PostMenu.swift", "Astrenza/Timeline/Search/SearchView.swift",
                     kit + "TimelineSources/Mentions/MentionsFeed.swift", kit + "HomeTimeline/EmojiLists.swift",
                     "Packages/AstrenzaKit/Tests/TimelineSourcesTests/MomentumLatchTests.swift",
                     "AstrenzaTests/Timeline/PostMenuTests.swift"):
            self.assertEqual(classify(path, for_main="false"), LIGHT, path)

    def test_a_light_run_checks_the_release_app_when_its_link_or_its_sources_change(self):
        paths = ["Packages/AstrenzaKit/Package.swift", "Packages/AstrenzaKit/Package.resolved", "Config/Info.plist",
                 "Astrenza.xcodeproj/project.pbxproj", "scripts/check_release_symbols.py",
                 "NotificationService/NotificationService.swift"]
        # Read from the project, so that a folder left out of the Release app later is not forgotten here.
        with open(os.path.join(ROOT, "Astrenza.xcodeproj", "project.pbxproj"), encoding="utf-8") as project:
            lists = re.findall(r"EXCLUDED_SOURCE_FILE_NAMES = \((.*?)\);", project.read(), re.DOTALL)
        left_out = [path for paths in lists for path in re.findall(r'"\$\(SRCROOT\)/([^"]+)"', paths)]
        self.assertGreater(len(left_out), 0)
        for path in paths + [path.replace("*", "Some.swift") for path in left_out]:
            self.assertEqual(classify(path, for_main="false")["release"], "true", path)

    def test_what_decides_the_jobs_runs_them_all(self):
        for path in ("Makefile", ".github/workflows/ci.yml", ".github/scripts/select-xcode.sh", "scripts/ci_changes.py",
                     '"Astrenza/a\\tb.swift"'):
            self.assertEqual(classify(path, for_main="false"), EVERYTHING, path)

    def test_a_change_that_cannot_be_read_runs_everything(self):
        self.assertEqual(classify(for_main="false"), EVERYTHING)
        self.assertEqual(classify("", for_main="false"), EVERYTHING)


class WorkflowTests(unittest.TestCase):
    def test_the_change_is_compared_with_its_base_and_a_moved_file_listed_twice(self):
        result, commands = run_classify_step(for_main="false", diff="docs/spec.md\nAstrenza/Account/AppModel.swift\n")
        self.assertEqual(result, LIGHT)
        diffs = [command for command in commands if command.split()[2:3] == ["diff"]]
        self.assertEqual(len(diffs), 1, commands)
        self.assertIn("--no-renames", diffs[0].split(), "a moved file must be listed under its old path too")
        self.assertTrue(diffs[0].endswith(f"{'b' * 40} HEAD"), diffs[0])

    def test_a_push_and_a_diff_that_cannot_be_computed_run_everything(self):
        docs = "docs/plan/v1-plan.md\n"
        for failure in ({"base_sha": ""}, {"fetch_status": 1}, {"diff_status": 128}, {"diff": ""}):
            for for_main in ("true", "false"):
                arguments = dict({"diff": docs, "for_main": for_main}, **failure)
                self.assertEqual(run_classify_step(**arguments)[0], EVERYTHING, arguments)

    def test_every_job_gated_on_the_classification_is_in_the_required_check(self):
        jobs = workflow_jobs()
        gates = {job: job_value(job, "if") for job in jobs if job_value(job, "needs") == "changes"}
        self.assertEqual(gates, {"app-tests": "needs.changes.outputs.code == 'true'",
                                 "linux": "needs.changes.outputs.code == 'true'",
                                 "package": "needs.changes.outputs.release == 'true'"})
        self.assertEqual(sorted(re.findall(r"[\w-]+", job_value("build-test", "needs"))),
                         sorted(["changes", "lint", *gates]))

    def test_only_the_package_tests_are_left_out_of_a_job_that_runs(self):
        conditions = [line.strip() for job in ("package", "linux", "lint") for line in workflow_jobs()[job]
                      if line.startswith("        if:")]
        self.assertEqual(conditions, ["if: env.FOR_MAIN == 'true'"])


class LightRunTests(unittest.TestCase):
    """A light run never counts for main. A stacked pull request that gets main as its base keeps its checks without a
    new run, and GitHub takes a skipped job for a passed one, so the required name must be missing from a light run."""

    def test_no_job_of_a_light_run_has_the_name_main_requires(self):
        with open(WORKFLOW, encoding="utf-8") as workflow:
            text = workflow.read()
        self.assertEqual(re.findall(r"^  FOR_MAIN: (.*)$", text, re.MULTILINE), ["${{ " + FOR_MAIN + " }}"])
        names = {job: job_value(job, "name") for job in workflow_jobs()}
        self.assertEqual(names.pop("build-test"),
                         "${{ (" + FOR_MAIN + ") && 'Build and test' || 'Light run, no check for main' }}")
        self.assertEqual([name for name in names.values() if name is None or "build and test" in name.lower()], [])

    def test_the_required_check_is_never_skipped(self):
        self.assertEqual(job_value("build-test", "if"), "always()")
        self.assertEqual([line for line in workflow_jobs()["build-test"] if line.startswith("        if:")], [])

    def test_an_edit_of_a_pull_request_starts_no_run(self):
        # `edited` stands for the title as well, and its run would take the place of a red check.
        with open(WORKFLOW, encoding="utf-8") as workflow:
            triggers = workflow.read().split("\non:\n", 1)[1].split("\n\n", 1)[0]
        self.assertEqual(triggers, "  pull_request:\n  push:\n    branches: [main]")

    def test_the_verdict_refuses_a_light_run_for_main(self):
        slow = dict(LIGHT, shards=EVERYTHING["shards"])
        for outputs in (LIGHT, slow, dict(LIGHT, release="true"), dict(EVERYTHING, shards='["rest"]')):
            for package in ("success", "skipped"):
                jobs = needs(outputs, package=package, app_tests="success", linux="success")
                self.assertNotEqual(verdict(jobs), 0, (outputs, package))

    def test_a_light_run_reports_through_its_jobs_alone(self):
        # Green whatever they say: a red one here would keep ci_rerun.py from rerunning a job that got no Mac.
        for result in ("success", "failure"):
            jobs = needs(LIGHT, package="skipped", app_tests=result, linux="success")
            self.assertEqual(verdict(jobs, for_main="false"), 0, result)


def job_value(job, key):
    """A job's value for a key at job level, such as `runs-on`, or None."""
    values = [line.split(":", 1)[1].strip() for line in workflow_jobs()[job] if line.startswith(f"    {key}:")]
    return values[0] if len(values) == 1 else None


def lint_environment():
    lines = workflow_jobs()["lint"]
    start = lines.index("    env:")
    entries = {}
    for line in lines[start + 1:]:
        if not line.startswith("      "):
            break
        if not line.strip().startswith("#"):
            name, value = line.strip().split(":", 1)
            entries[name] = value.strip()
    return entries


class LintJobTests(unittest.TestCase):
    """Lint runs on Linux for every change, with pinned linters, as strict as `make lint`; the script tests run on
    macOS, since they build a macOS-only package tool and run Xcode's tools."""

    def test_lint_runs_on_linux_for_every_change(self):
        self.assertEqual(job_value("lint", "runs-on"), "ubuntu-24.04")
        self.assertIsNone(job_value("lint", "needs"))
        self.assertIsNone(job_value("lint", "if"), "lint runs for every change, documentation only included")
        runs = [line.strip() for line in workflow_jobs()["lint"] if line.strip().startswith(("run:", "make "))]
        self.assertEqual([run for run in runs if "make " in run],
                         ['make lint SWIFTLINT="$run $SWIFTLINT_IMAGE" SWIFT_FORMAT="$run $SWIFT_IMAGE swift-format"'])

    def test_the_linters_are_pinned_by_digest_and_swift_format_is_the_linux_jobs(self):
        images = lint_environment()
        self.assertRegex(images["SWIFTLINT_IMAGE"], r"^ghcr\.io/realm/swiftlint:\d+\.\d+\.\d+@sha256:[0-9a-f]{64}$")
        self.assertRegex(images["SWIFT_IMAGE"], r"^swift:\d+\.\d+\.\d+-noble@sha256:[0-9a-f]{64}$")
        linux = [line.split("image:", 1)[1].strip() for line in workflow_jobs()["linux"] if "image:" in line]
        self.assertEqual(linux, [images["SWIFT_IMAGE"]])
        version = images["SWIFTLINT_IMAGE"].split(":")[1].split("@")[0]
        self.assertIn(f'test "$swiftlint" = {version}', "\n".join(workflow_jobs()["lint"]))

    def test_lint_is_as_strict_as_make_lint(self):
        result = subprocess.run(["make", "-n", "-C", ROOT, "lint", "SWIFTLINT=lint-tool", "SWIFT_FORMAT=format-tool"],
                                capture_output=True, text=True, check=True)
        commands = [line for line in result.stdout.splitlines() if line.startswith(("lint-tool", "format-tool"))]
        self.assertEqual(commands[0], "lint-tool lint --strict --quiet")
        self.assertTrue(commands[1].startswith("format-tool lint --strict --recursive Astrenza "), commands[1])

    def test_the_script_tests_run_on_macos_once_for_every_change_of_code(self):
        # GitHub names its images with macOS after the system or after the Xcode they carry.
        self.assertRegex(job_value("app-tests", "runs-on"), r"^(macos|xcode)-")
        runs = [job for job, lines in workflow_jobs().items() if "        run: make test-scripts" in lines]
        self.assertEqual(runs, ["app-tests"])
        self.assertIn("        if: ${{ !cancelled() && matrix.shard == 'rest' }}", workflow_jobs()["app-tests"])


class VerdictTests(unittest.TestCase):
    def test_a_code_change_passes_only_when_every_test_job_succeeded(self):
        self.assertEqual(verdict(needs(EVERYTHING, package="success", app_tests="success")), 0)
        for result in ("failure", "cancelled", "skipped"):
            self.assertNotEqual(verdict(needs(EVERYTHING, package="success", app_tests=result)), 0, result)
            self.assertNotEqual(verdict(needs(EVERYTHING, package=result, app_tests="success")), 0, result)

    def test_a_documentation_change_passes_when_the_test_jobs_were_skipped(self):
        self.assertEqual(verdict(needs(NOTHING, package="skipped", app_tests="skipped")), 0)
        for result in ("failure", "cancelled", "success"):
            self.assertNotEqual(verdict(needs(NOTHING, package="skipped", app_tests=result)), 0, result)

    def test_lint_must_succeed_for_every_change(self):
        for outputs, others in ((EVERYTHING, "success"), (NOTHING, "skipped")):
            self.assertEqual(verdict(needs(outputs, lint="success", package=others, app_tests=others)), 0, outputs)
            for result in ("failure", "cancelled", "skipped"):
                self.assertNotEqual(verdict(needs(outputs, lint=result, package=others, app_tests=others)), 0,
                                    (outputs, result))
            without_lint = needs(outputs, package=others, app_tests=others)
            del without_lint["lint"]
            self.assertNotEqual(verdict(without_lint), 0, outputs)

    def test_a_documentation_change_fails_when_lint_fails_although_the_test_jobs_were_skipped(self):
        self.assertNotEqual(verdict(needs(NOTHING, lint="failure", package="skipped", app_tests="skipped")), 0)
        self.assertNotEqual(verdict(needs(NOTHING, lint="skipped", package="skipped", app_tests="skipped")), 0)

    def test_lint_alone_is_not_enough(self):
        self.assertNotEqual(verdict(needs(EVERYTHING)), 0)
        self.assertNotEqual(verdict(needs(NOTHING)), 0)

    def test_a_failed_or_missing_classification_fails(self):
        for result in ("failure", "cancelled", "skipped"):
            jobs = needs(NOTHING, package="skipped", app_tests="skipped")
            jobs["changes"]["result"] = result
            self.assertNotEqual(verdict(jobs), 0, result)
        unclassified = needs({"code": "", "shards": "", "release": ""}, package="skipped", app_tests="skipped")
        self.assertNotEqual(verdict(unclassified), 0)
        without_changes = needs(EVERYTHING, package="success", app_tests="success")
        del without_changes["changes"]
        self.assertNotEqual(verdict(without_changes), 0)
        self.assertNotEqual(verdict(needs(NOTHING)), 0)

    def test_unreadable_results_fail(self):
        environment = dict(os.environ, NEEDS="not json")
        self.assertNotEqual(subprocess.run([sys.executable, SCRIPT, "verdict"], env=environment,
                                           capture_output=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
