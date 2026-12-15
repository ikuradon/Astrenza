"""The automatic rerun of CI jobs no runner picked up: which runs are rerun, how the API answers are read, and that the
rerun workflow runs nothing from a pull request (run with `make test-scripts`)."""
import copy
import glob
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)
SCRIPT = os.path.join(ROOT, "scripts", "ci_rerun.py")
FIXTURES = os.path.join(os.path.dirname(__file__), "fixtures", "ci_rerun")
WORKFLOW = os.path.join(ROOT, ".github", "workflows", "ci-rerun.yml")
CI_WORKFLOW = os.path.join(ROOT, ".github", "workflows", "ci.yml")
STUB_GH = """#!/bin/sh
echo "$*" >> "$STUB_LOG"
for last; do :; done
key="$(printf '%s' "$last" | tr '/?=&' '____')"
[ -f "$STUB_RESPONSES/$key" ] || exit 1
cat "$STUB_RESPONSES/$key"
"""

# Each fixture, whether it is rerun, and the reason printed for it.
DECISIONS = {
    "all-not-acquired": (True, "never acquired by a runner"),
    "all-not-acquired-attempt-2": (True, "never acquired by a runner"),
    "all-not-acquired-run-cancelled": (True, "never acquired by a runner"),
    "attempt-3": (False, "attempt 3 is the last one retried automatically"),
    "not-acquired-and-test-failure": (False, "(App tests (rest)), failure: ran steps"),
    "only-build-and-test-failed": (False, "no job but Build and test failed"),
    "success": (False, "the run concluded success"),
    "cancelled-by-newer-push": (False, "a failure other than not acquired"),
    "annotations-unreadable": (False, "annotations could not be read"),
    "timeout": (False, "(App tests (rest)), failure: ran steps"),
    "newer-run-exists": (False, "a newer run of the same branch exists"),
    "annotation-printed-by-a-step": (False, "ran steps"),
    "not-the-ci-workflow": (False, "not a run of .github/workflows/ci.yml"),
}


def fixture(name):
    with open(os.path.join(FIXTURES, name + ".json"), encoding="utf-8") as document:
        return json.load(document)


def decide(document):
    """The script's output lines for one document (a value, or raw text)."""
    text = document if isinstance(document, str) else json.dumps(document)
    result = subprocess.run([sys.executable, "-I", SCRIPT, "decide"], input=text, capture_output=True, text=True,
                            check=True)
    return result.stdout.splitlines()


def run_check(responses, arguments=("example/app", "5001")):
    """Runs `check` with a stub gh that answers each API path from `responses` (path: value; a missing path fails);
    returns the exit status, the output lines and the gh calls."""
    with tempfile.TemporaryDirectory() as directory:
        stub, log = os.path.join(directory, "gh"), os.path.join(directory, "gh.log")
        with open(stub, "w", encoding="utf-8") as script:
            script.write(STUB_GH)
        os.chmod(stub, 0o755)
        answers = os.path.join(directory, "responses")
        os.mkdir(answers)
        for path, value in responses.items():
            with open(os.path.join(answers, re.sub(r"[/?=&]", "_", path)), "w", encoding="utf-8") as answer:
                json.dump(value, answer)
        open(log, "w").close()
        environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], STUB_LOG=log,
                           STUB_RESPONSES=answers)
        result = subprocess.run([sys.executable, "-I", SCRIPT, "check", *arguments], env=environment,
                                capture_output=True, text=True)
        with open(log, encoding="utf-8") as calls:
            return result.returncode, result.stdout.splitlines(), calls.read().splitlines()


def api_responses(name):
    """The API answers that make up one fixture."""
    document = fixture(name)
    run = dict(document["run"])
    prefix = f"repos/example/app/actions/runs/{run['id']}"
    jobs = [{key: value for key, value in job.items() if key != "annotations"} for job in document["jobs"]]
    responses = {
        prefix: run,
        f"{prefix}/attempts/{run['run_attempt']}/jobs?per_page=100": {"total_count": len(jobs), "jobs": jobs},
        f"repos/example/app/actions/workflows/{run['workflow_id']}/runs?per_page=100":
            {"total_count": len(document["recent_runs"]), "workflow_runs": document["recent_runs"]},
    }
    for job in document["jobs"]:
        if job.get("annotations") is not None:
            responses[f"repos/example/app/check-runs/{job['id']}/annotations?per_page=100"] = job["annotations"]
    return responses


class DecisionTests(unittest.TestCase):
    def test_every_fixture_has_its_decision(self):
        names = sorted(os.path.splitext(os.path.basename(path))[0]
                       for path in glob.glob(os.path.join(FIXTURES, "*.json")))
        self.assertEqual(names, sorted(DECISIONS))
        for name, (rerun, reason) in sorted(DECISIONS.items()):
            lines = decide(fixture(name))
            self.assertEqual(lines[-1], "rerun=" + ("true" if rerun else "false"), name)
            self.assertTrue(any(reason in line for line in lines[:-1]), (name, lines))

    def test_only_jobs_never_acquired_are_rerun_and_build_and_test_is_ignored(self):
        lines = decide(fixture("all-not-acquired"))
        self.assertEqual(lines, ["job 1004 (App tests (container)), cancelled: never acquired by a runner",
                                 "job 1005 (App tests (rest)), cancelled: never acquired by a runner", "rerun=true"])

    def test_attempts_one_and_two_are_rerun_and_no_later_one(self):
        document = fixture("all-not-acquired")
        for attempt, rerun in ((1, "true"), (2, "true"), (3, "false"), (4, "false"), (0, "true")):
            document["run"]["run_attempt"] = attempt
            self.assertEqual(decide(document)[-1], "rerun=" + rerun, attempt)
        for attempt in ("1", None, True, -1, 1.0):
            document["run"]["run_attempt"] = attempt
            self.assertEqual(decide(document)[-1], "rerun=false", attempt)

    def test_a_run_still_running_or_concluded_otherwise_is_not_rerun(self):
        for status, conclusion in (("in_progress", "failure"), ("queued", None), ("completed", "timed_out"),
                                   ("completed", "startup_failure"), ("completed", "skipped")):
            document = fixture("all-not-acquired")
            document["run"].update(status=status, conclusion=conclusion)
            self.assertEqual(decide(document)[-1], "rerun=false", (status, conclusion))

    def test_one_job_that_was_not_never_acquired_stops_the_rerun(self):
        variants = {
            "no annotation": [],
            "only the capacity notice": [{"annotation_level": "notice", "message": "Due to capacity constraints"}],
            "an extra failure": [{"annotation_level": "failure", "message": "The job was not acquired by Runner of "
                                  "type hosted even after multiple attempts"},
                                 {"annotation_level": "failure", "message": "Process completed with exit code 1."}],
            "a warning level not acquired": [{"annotation_level": "warning", "message": "The job was not acquired "
                                              "by Runner of type hosted even after multiple attempts"}],
            "an unreadable entry": ["The job was not acquired by Runner of type hosted"],
            "a message that is not text": [{"annotation_level": "failure", "message": None}],
            "not a list": {"message": "The job was not acquired by Runner of type hosted"},
        }
        for label, annotations in variants.items():
            document = fixture("all-not-acquired")
            document["jobs"][-2]["annotations"] = annotations
            self.assertEqual(decide(document)[-1], "rerun=false", label)

    def test_a_job_that_timed_out_or_failed_in_any_other_way_counts_as_failed(self):
        for conclusion in ("failure", "timed_out", "action_required", "startup_failure", None):
            document = fixture("only-build-and-test-failed")
            document["jobs"][1]["conclusion"] = conclusion
            lines = decide(document)
            self.assertEqual(lines[-1], "rerun=false", conclusion)
            self.assertTrue(any(line.startswith("job 1002 (Lint)") for line in lines), (conclusion, lines))

    def test_a_newer_run_of_the_same_branch_stops_the_rerun_and_other_branches_do_not(self):
        document = fixture("all-not-acquired")
        newer = {"id": 5020, "run_number": 50, "event": "pull_request", "head_branch": "feature/example",
                 "head_repository": {"id": 7}}
        for change, rerun in (({}, "false"), ({"head_branch": "feature/other"}, "true"),
                              ({"head_repository": {"id": 8}}, "true"), ({"event": "push"}, "true"),
                              ({"run_number": 30}, "true"), ({"run_number": None}, "false")):
            variant = copy.deepcopy(document)
            variant["recent_runs"].insert(0, dict(newer, **change))
            self.assertEqual(decide(variant)[-1], "rerun=" + rerun, change)

    def test_a_run_missing_from_the_recent_runs_is_not_rerun(self):
        document = fixture("all-not-acquired")
        document["recent_runs"] = [run for run in document["recent_runs"] if run["id"] != document["run"]["id"]]
        lines = decide(document)
        self.assertEqual(lines[-1], "rerun=false")
        self.assertIn("newer one cannot be ruled out", lines[0])

    def test_unreadable_input_is_not_rerun(self):
        document = fixture("all-not-acquired")
        for text in ("", "not json", "[]", "null", json.dumps({"run": None}),
                     json.dumps(dict(document, jobs=None)), json.dumps(dict(document, jobs=["a job"])),
                     json.dumps(dict(document, recent_runs=None)), json.dumps({k: v for k, v in document.items()
                                                                               if k != "recent_runs"})):
            self.assertEqual(decide(text)[-1], "rerun=false", text[:60])

    def test_a_job_name_cannot_become_a_workflow_command_or_an_output_line(self):
        document = fixture("not-acquired-and-test-failure")
        document["jobs"][-2]["name"] = "x\n::error::forged\nrerun=true\r\n::add-mask::"
        lines = decide(document)
        self.assertEqual(lines[-1], "rerun=false")
        self.assertEqual([line for line in lines if line.startswith("rerun=")], ["rerun=false"])
        self.assertFalse(any("::" in line for line in lines), lines)


class CheckTests(unittest.TestCase):
    def test_the_api_answers_make_the_same_decision_as_the_fixture(self):
        for name in ("all-not-acquired", "not-acquired-and-test-failure", "timeout", "newer-run-exists"):
            status, lines, calls = run_check(api_responses(name))
            self.assertEqual(status, 0, name)
            self.assertEqual(lines[-1], "rerun=" + ("true" if DECISIONS[name][0] else "false"), name)
            self.assertTrue(all(call.startswith("api --method GET repos/example/app/") for call in calls), calls)

    def test_only_jobs_that_did_not_pass_have_their_annotations_read(self):
        _, _, calls = run_check(api_responses("all-not-acquired"))
        read = sorted(re.findall(r"check-runs/(\d+)/annotations", " ".join(calls)))
        self.assertEqual(read, ["1004", "1005", "1009"])

    def test_annotations_that_cannot_be_fetched_are_not_rerun(self):
        responses = api_responses("all-not-acquired")
        del responses["repos/example/app/check-runs/1005/annotations?per_page=100"]
        status, lines, _ = run_check(responses)
        self.assertEqual(status, 0)
        self.assertEqual(lines[-1], "rerun=false")
        self.assertIn("job 1005 (App tests (rest)), cancelled: annotations could not be read", lines)

    def test_a_run_jobs_or_runs_list_that_cannot_be_fetched_fails_without_a_decision(self):
        responses = api_responses("all-not-acquired")
        for path in sorted(path for path in responses if "check-runs" not in path):
            partial = {key: value for key, value in responses.items() if key != path}
            status, lines, _ = run_check(partial)
            self.assertNotEqual(status, 0, path)
            self.assertNotIn("rerun=true", lines, path)

    def test_jobs_on_more_than_one_page_fail_without_a_decision(self):
        responses = api_responses("all-not-acquired")
        listing = next(path for path in responses if "/jobs?" in path)
        responses[listing] = dict(responses[listing], total_count=150)
        status, lines, _ = run_check(responses)
        self.assertNotEqual(status, 0)
        self.assertNotIn("rerun=true", lines)

    def test_only_a_repository_name_and_a_numeric_run_id_are_accepted(self):
        for arguments in (("example/app", "5001; rm -rf /"), ("example/app", "-1"), ("example/app", "５００１"),
                          ("example/app/extra", "5001"), ("../app", "5001x"), ("example/app $(id)", "5001"),
                          ("example/app",)):
            status, lines, calls = run_check(api_responses("all-not-acquired"), arguments)
            self.assertEqual(status, 2, arguments)
            self.assertEqual(calls, [], arguments)


def workflow_text():
    with open(WORKFLOW, encoding="utf-8") as workflow:
        return workflow.read()


def run_blocks(text):
    """The shell of every `run:` step."""
    blocks, lines = [], text.splitlines()
    for index, line in enumerate(lines):
        match = re.match(r"^(\s*)(- )?run: ?(.*)$", line)
        if not match:
            continue
        if match.group(3) not in ("|", ">"):
            blocks.append(match.group(3))
            continue
        indent, body = len(match.group(1)) + (2 if match.group(2) else 0), []
        for following in lines[index + 1:]:
            if following.strip() and len(following) - len(following.lstrip()) <= indent:
                break
            body.append(following)
        blocks.append("\n".join(body))
    return blocks


class WorkflowTests(unittest.TestCase):
    def test_it_runs_after_the_ci_workflow_completes(self):
        text = workflow_text()
        self.assertRegex(text, r"(?m)^on:\n  workflow_run:\n    workflows: \[CI\]\n    types: \[completed\]\n")
        with open(CI_WORKFLOW, encoding="utf-8") as workflow:
            self.assertRegex(workflow.read(), r"(?m)^name: CI$")
        for trigger in ("pull_request", "pull_request_target", "push:", "workflow_dispatch", "issue_comment"):
            self.assertNotIn(trigger, text.split("\njobs:")[0].split("\non:")[1], trigger)

    def test_it_has_the_least_permissions_and_no_secret(self):
        text = workflow_text()
        self.assertRegex(text, r"(?m)^permissions:\n  actions: write\n  checks: read\n  contents: read\n\n")
        self.assertEqual(len(re.findall(r"(?m)^\s*permissions:", text)), 1, "no job widens the permissions")
        self.assertNotIn("secrets.", text)

    def test_it_checks_out_only_the_default_branch_and_keeps_no_token(self):
        text = workflow_text()
        self.assertEqual(len(re.findall(r"uses: actions/checkout@", text)), 1)
        self.assertNotRegex(text, r"(?m)^\s*(ref|repository|path):")
        self.assertIn("persist-credentials: false", text)
        self.assertIn("sparse-checkout: scripts/ci_rerun.py", text)
        self.assertEqual(re.findall(r"(?m)^\s*- uses: (\S+)", text),
                         ["actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09"])

    def test_no_event_text_reaches_a_shell(self):
        text = workflow_text()
        for block in run_blocks(text):
            self.assertNotIn("${{", block)
        expressions = sorted(set(re.findall(r"\$\{\{\s*(.*?)\s*\}\}", text)))
        self.assertEqual(expressions, ["github.event.workflow_run.id", "github.repository", "github.token"])
        self.assertIn("if: github.event.workflow_run.conclusion == 'failure' || "
                      "github.event.workflow_run.conclusion == 'cancelled'", text)

    def test_it_reruns_only_on_the_scripts_last_line(self):
        blocks = run_blocks(workflow_text())
        self.assertEqual(len(blocks), 1)
        self.assertIn('python3 -I scripts/ci_rerun.py check "$REPOSITORY" "$RUN_ID"', blocks[0])
        self.assertIn('tail -n 1)" = rerun=true ]', blocks[0])
        self.assertEqual(re.findall(r"gh run rerun [^\n]*", blocks[0]),
                         ['gh run rerun "$RUN_ID" --failed --repo "$REPOSITORY"'])

    def test_the_rerun_step_stops_when_the_script_fails(self):
        block = run_blocks(workflow_text())[0]
        with tempfile.TemporaryDirectory() as directory:
            for name, text in (("python3", "#!/bin/sh\necho rerun=true\nexit 1\n"),
                               ("gh", "#!/bin/sh\necho \"$*\" >> \"$STUB_LOG\"\n")):
                stub = os.path.join(directory, name)
                with open(stub, "w", encoding="utf-8") as script:
                    script.write(text)
                os.chmod(stub, 0o755)
            log = os.path.join(directory, "gh.log")
            open(log, "w").close()
            environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], STUB_LOG=log,
                               REPOSITORY="example/app", RUN_ID="5001")
            # GitHub runs a `run:` step with `bash -e {0}`.
            result = subprocess.run(["bash", "-e", "-c", block], env=environment, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            with open(log, encoding="utf-8") as calls:
                self.assertEqual(calls.read(), "")

    def test_the_rerun_step_reruns_on_a_yes_and_not_on_a_no(self):
        block = run_blocks(workflow_text())[0]
        for output, expected in (("job 1 (A), cancelled: never acquired by a runner\\nrerun=true", True),
                                 ("rerun=true\\nrerun=false", False), ("rerun=false", False)):
            with tempfile.TemporaryDirectory() as directory:
                for name, text in (("python3", f"#!/bin/sh\nprintf '{output}\\n'\n"),
                                   ("gh", "#!/bin/sh\necho \"$*\" >> \"$STUB_LOG\"\n")):
                    stub = os.path.join(directory, name)
                    with open(stub, "w", encoding="utf-8") as script:
                        script.write(text)
                    os.chmod(stub, 0o755)
                log = os.path.join(directory, "gh.log")
                open(log, "w").close()
                environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], STUB_LOG=log,
                                   REPOSITORY="example/app", RUN_ID="5001")
                subprocess.run(["bash", "-e", "-c", block], env=environment, capture_output=True, check=True)
                with open(log, encoding="utf-8") as calls:
                    self.assertEqual(calls.read().splitlines(),
                                     ["run rerun 5001 --failed --repo example/app"] if expected else [], output)


if __name__ == "__main__":
    unittest.main()
