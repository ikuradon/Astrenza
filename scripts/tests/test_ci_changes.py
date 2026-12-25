"""CI's docs-only filter: which changes skip the macOS jobs, when the required `Build and test` check passes, and the
workflow's wiring of both (run with `make test-scripts`)."""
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
GATE = "if: needs.changes.outputs.code == 'true'"
STUB_GIT = """#!/bin/sh
echo "$*" >> "$STUB_LOG"
case " $* " in
  *" fetch "*) exit "${STUB_FETCH_STATUS:-0}" ;;
  *" diff "*) printf '%s' "$STUB_DIFF"; exit "${STUB_DIFF_STATUS:-0}" ;;
esac
exit 1
"""


def classify(*paths):
    result = subprocess.run([sys.executable, SCRIPT, "classify"], input="".join(f"{path}\n" for path in paths),
                            capture_output=True, text=True, check=True)
    return result.stdout.strip()


def verdict(needs):
    environment = dict(os.environ, NEEDS=json.dumps(needs))
    return subprocess.run([sys.executable, SCRIPT, "verdict"], env=environment, capture_output=True,
                          text=True).returncode


def needs(code, **results):
    """The `needs` of `Build and test`: the classification, lint (succeeded unless given) and the given jobs."""
    jobs = {"changes": {"result": "success", "outputs": {"code": code}}, "lint": {"result": "success", "outputs": {}}}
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


def run_classify_step(event, base_ref="main", base_sha="b" * 40, diff="", fetch_status=0, diff_status=0,
                      classifier=None):
    """Runs the classify step with a stub git (and, given `classifier`, a stub python3 that runs that shell code);
    returns its output value and the git commands it ran."""
    with tempfile.TemporaryDirectory() as directory:
        stubs = {"git": STUB_GIT}
        if classifier is not None:
            stubs["python3"] = "#!/bin/sh\n" + classifier + "\n"
        for name, text in stubs.items():
            stub = os.path.join(directory, name)
            with open(stub, "w", encoding="utf-8") as script:
                script.write(text)
            os.chmod(stub, 0o755)
        output, log = os.path.join(directory, "output"), os.path.join(directory, "git.log")
        open(output, "w").close()
        open(log, "w").close()
        environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], GITHUB_OUTPUT=output,
                           EVENT=event, BASE_REF=base_ref, BASE_SHA=base_sha, STUB_LOG=log, STUB_DIFF=diff,
                           STUB_FETCH_STATUS=str(fetch_status), STUB_DIFF_STATUS=str(diff_status))
        subprocess.run(["bash", "-e", "-c", classify_step()], cwd=ROOT, env=environment, capture_output=True,
                       check=True)
        with open(output, encoding="utf-8") as result, open(log, encoding="utf-8") as commands:
            return result.read().strip(), commands.read().splitlines()


class ClassifyTests(unittest.TestCase):
    def test_documentation_alone_skips_the_code_checks(self):
        self.assertEqual(classify("docs/plan/v1-plan.md"), "code=false")
        self.assertEqual(classify("README.md", "AGENTS.md", "docs/decisions/0005-example.md"), "code=false")
        self.assertEqual(classify("docs/images/diagram.svg"), "code=false")

    def test_a_source_file_is_code(self):
        self.assertEqual(classify("docs/plan/v1-plan.md", "Astrenza/Account/AppModel.swift"), "code=true")
        self.assertEqual(classify("Packages/AstrenzaKit/Sources/SyncCore/OutboxPlanner.swift"), "code=true")

    def test_the_build_and_its_checks_are_always_code(self):
        for path in ("Makefile", "scripts/gate-local.sh", "scripts/notes.md", ".github/workflows/ci.yml",
                     ".github/notes.md", "Config/Local.xcconfig.example", "Config/notes.md",
                     "Astrenza.xcodeproj/project.pbxproj", "Astrenza.xcodeproj/notes.md",
                     "Packages/AstrenzaKit/Package.swift", "Packages/AstrenzaKit/Package.resolved", ".swiftlint.yml"):
            self.assertEqual(classify(path), "code=true", path)
            self.assertEqual(classify("README.md", path), "code=true", path)

    def test_markdown_that_a_target_or_test_can_read_is_code(self):
        for path in ("Packages/AstrenzaKit/Tests/RelayPoolTests/Traces/README.md", "Astrenza/Notes.md",
                     "AstrenzaTests/Notes.md", "AstrenzaUITests/Notes.md"):
            self.assertEqual(classify(path), "code=true", path)

    def test_no_changed_path_is_code(self):
        self.assertEqual(classify(), "code=true")
        self.assertEqual(classify(""), "code=true")

    def test_a_quoted_or_differently_cased_name_is_code(self):
        self.assertEqual(classify('"docs/\\346\\227\\245.md"'), "code=true")
        self.assertEqual(classify("NOTES.MD"), "code=true")


class WorkflowTests(unittest.TestCase):
    def test_a_docs_only_pull_request_into_main_skips_the_code_checks(self):
        result, commands = run_classify_step("pull_request", diff="docs/plan/v1-plan.md\nREADME.md\n")
        self.assertEqual(result, "code=false")
        diffs = [command for command in commands if command.split()[2:3] == ["diff"]]
        self.assertEqual(len(diffs), 1, commands)
        self.assertIn("--no-renames", diffs[0].split(), "a moved file must be listed under its old path too")
        self.assertTrue(diffs[0].endswith(f"{'b' * 40} HEAD"), diffs[0])

    def test_a_code_change_runs_the_code_checks(self):
        result, _ = run_classify_step("pull_request", diff="docs/plan/v1-plan.md\nMakefile\n")
        self.assertEqual(result, "code=true")

    def test_everything_but_a_pull_request_into_main_runs_the_code_checks(self):
        docs = "docs/plan/v1-plan.md\n"
        for arguments in ({"event": "push"}, {"event": "pull_request", "base_ref": "feature/stacked"},
                          {"event": "pull_request", "base_ref": ""}, {"event": "pull_request", "base_sha": ""}):
            result, commands = run_classify_step(diff=docs, **arguments)
            self.assertEqual(result, "code=true", arguments)
            self.assertEqual(commands, [], arguments)

    def test_a_diff_that_cannot_be_computed_runs_the_code_checks(self):
        docs = "docs/plan/v1-plan.md\n"
        self.assertEqual(run_classify_step("pull_request", diff=docs, fetch_status=1)[0], "code=true")
        self.assertEqual(run_classify_step("pull_request", diff=docs, diff_status=128)[0], "code=true")
        self.assertEqual(run_classify_step("pull_request", diff="")[0], "code=true")

    def test_only_an_exact_docs_verdict_skips_the_code_checks(self):
        docs = "docs/plan/v1-plan.md\n"
        self.assertEqual(run_classify_step("pull_request", diff=docs, classifier="echo code=false")[0], "code=false")
        for classifier in ("echo code=FALSE", "echo", "printf 'code=false\\ncode=false\\n'", "echo code=false; exit 1",
                           "exit 1"):
            self.assertEqual(run_classify_step("pull_request", diff=docs, classifier=classifier)[0], "code=true",
                             classifier)

    def test_every_job_gated_on_the_classification_is_in_the_required_check(self):
        jobs = workflow_jobs()
        aggregators = [job for job, lines in jobs.items() if "    name: Build and test" in lines]
        self.assertEqual(len(aggregators), 1)
        lines = jobs[aggregators[0]]
        self.assertIn("    if: always()", lines)
        needs = [re.match(r"^    needs: \[(.*)\]$", line) for line in lines]
        needs = [name.strip() for match in needs if match for name in match.group(1).split(",")]
        gated = sorted(job for job, lines in jobs.items() if f"    {GATE}" in lines)
        self.assertEqual(gated, ["app-tests", "linux", "package"])
        self.assertEqual(sorted(needs), sorted(["changes", "lint"] + gated))
        for job, lines in jobs.items():
            if "    needs: changes" in lines:
                self.assertIn(f"    {GATE}", lines, job)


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

    def test_the_script_tests_run_on_macos(self):
        # GitHub names its images with macOS after the system or after the Xcode they carry.
        self.assertRegex(job_value("package", "runs-on"), r"^(macos|xcode)-")
        runs = [job for job, lines in workflow_jobs().items() if "        run: make test-scripts" in lines]
        self.assertEqual(runs, ["package"])


class VerdictTests(unittest.TestCase):
    def test_a_code_change_passes_only_when_every_test_job_succeeded(self):
        self.assertEqual(verdict(needs("true", package="success", app_tests="success")), 0)
        for result in ("failure", "cancelled", "skipped"):
            self.assertNotEqual(verdict(needs("true", package="success", app_tests=result)), 0, result)
            self.assertNotEqual(verdict(needs("true", package=result, app_tests="success")), 0, result)

    def test_a_documentation_change_passes_when_the_test_jobs_were_skipped(self):
        self.assertEqual(verdict(needs("false", package="skipped", app_tests="skipped")), 0)
        for result in ("failure", "cancelled", "success"):
            self.assertNotEqual(verdict(needs("false", package="skipped", app_tests=result)), 0, result)

    def test_lint_must_succeed_for_every_change(self):
        for code, others in (("true", "success"), ("false", "skipped")):
            self.assertEqual(verdict(needs(code, lint="success", package=others, app_tests=others)), 0, code)
            for result in ("failure", "cancelled", "skipped"):
                self.assertNotEqual(verdict(needs(code, lint=result, package=others, app_tests=others)), 0,
                                    (code, result))
            without_lint = needs(code, package=others, app_tests=others)
            del without_lint["lint"]
            self.assertNotEqual(verdict(without_lint), 0, code)

    def test_a_documentation_change_fails_when_lint_fails_although_the_test_jobs_were_skipped(self):
        self.assertNotEqual(verdict(needs("false", lint="failure", package="skipped", app_tests="skipped")), 0)
        self.assertNotEqual(verdict(needs("false", lint="skipped", package="skipped", app_tests="skipped")), 0)

    def test_lint_alone_is_not_enough(self):
        self.assertNotEqual(verdict(needs("true")), 0)
        self.assertNotEqual(verdict(needs("false")), 0)

    def test_a_failed_or_missing_classification_fails(self):
        for result in ("failure", "cancelled", "skipped"):
            jobs = needs("false", package="skipped", app_tests="skipped")
            jobs["changes"]["result"] = result
            self.assertNotEqual(verdict(jobs), 0, result)
        unclassified = needs("", package="skipped", app_tests="skipped")
        self.assertNotEqual(verdict(unclassified), 0)
        without_changes = needs("true", package="success", app_tests="success")
        del without_changes["changes"]
        self.assertNotEqual(verdict(without_changes), 0)
        self.assertNotEqual(verdict(needs("false")), 0)

    def test_unreadable_results_fail(self):
        environment = dict(os.environ, NEEDS="not json")
        self.assertNotEqual(subprocess.run([sys.executable, SCRIPT, "verdict"], env=environment,
                                           capture_output=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
