"""Whether a completed CI run is rerun because GitHub never gave some of its jobs a runner
(.github/workflows/ci-rerun.yml).

A hosted macOS job that no runner picks up is cancelled after about 15 minutes with the failure annotation "The job
was not acquired by Runner of type hosted even after multiple attempts", and the required `Build and test` check fails
with it. Rerunning the failed jobs is then the whole fix. Anything else is never retried: a test failure, a timeout, a
cancellation by a newer push, a job whose annotations cannot be read.

`decide` reads one JSON document on stdin and prints `rerun=true` or `rerun=false` as its last line, the reasons
before it:

    {"run": {"id", "run_number", "run_attempt", "status", "conclusion", "event", "head_branch",
             "head_repository": {"id"}, "path"},
     "jobs": [{"id", "name", "conclusion", "steps", "annotations": [{"annotation_level", "message"}] or null}],
     "recent_runs": [{"id", "run_number", "event", "head_branch", "head_repository": {"id"}}]}

`jobs` are the jobs of the run's latest attempt, `recent_runs` the workflow's most recent runs. The run is rerun only
when it completed with `failure` or `cancelled` on attempt 1 or 2 (so attempt 3 is the last), it is the CI workflow's
run, no newer run of the same branch exists (rerunning an older run would cancel the newer one through the concurrency
group), at least one job other than `Build and test` failed, and every such failed job was never acquired: it ran no
step and every failure annotation it has is the "not acquired" one, with at least one. `Build and test` fails because
of the others, and `gh run rerun --failed` reruns it with them.

`check REPOSITORY RUN_ID` builds that document through `gh api` and decides; a job whose annotations cannot be fetched
gets null, which is never retried. Only the repository and the numeric run id come in as arguments, and the script
prints no text from the run but numbers and job names reduced to letters, digits and a few punctuation marks, so a
job name cannot become a workflow command or an output line.
"""
import json
import re
import subprocess
import sys

WORKFLOW_PATH = ".github/workflows/ci.yml"
AGGREGATOR = "Build and test"
NOT_ACQUIRED = "The job was not acquired by Runner of type hosted"
RETRIED_CONCLUSIONS = ("failure", "cancelled")
PASSED_CONCLUSIONS = ("success", "skipped", "neutral")
LAST_RETRIED_ATTEMPT = 2
REPOSITORY = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")


def printable(name):
    """A job name for the log: letters, digits, spaces and `()_.,-` only, at most 80 characters."""
    return re.sub(r"[^A-Za-z0-9 ()_.,-]", "?", str(name))[:80]


def number(value):
    """A non-negative integer from the API, or None (a bool is not a number here)."""
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 0 else None


def never_acquired(job):
    """Whether the job was cancelled before any runner took it, judged by its steps and annotations; the reason."""
    if job.get("steps"):
        return False, "ran steps"
    annotations = job.get("annotations")
    if not isinstance(annotations, list):
        return False, "annotations could not be read"
    if not all(isinstance(annotation, dict) for annotation in annotations):
        return False, "annotations could not be read"
    failures = [annotation.get("message") for annotation in annotations
                if annotation.get("annotation_level") == "failure"]
    if not failures:
        return False, "no failure annotation"
    if not all(isinstance(message, str) and message.startswith(NOT_ACQUIRED) for message in failures):
        return False, "a failure other than not acquired"
    return True, "never acquired by a runner"


def same_branch(run, other):
    return (other.get("event") == run.get("event") and other.get("head_branch") == run.get("head_branch")
            and isinstance(other.get("head_repository"), dict) and isinstance(run.get("head_repository"), dict)
            and other["head_repository"].get("id") == run["head_repository"].get("id"))


def decide(document):
    """(rerun, reasons) for one document (see the module docstring)."""
    if not isinstance(document, dict) or not isinstance(document.get("run"), dict):
        return False, ["the run could not be read"]
    run, jobs, recent = document["run"], document.get("jobs"), document.get("recent_runs")
    if not isinstance(jobs, list) or not all(isinstance(job, dict) for job in jobs):
        return False, ["the jobs could not be read"]
    if not isinstance(recent, list) or not all(isinstance(other, dict) for other in recent):
        return False, ["the recent runs could not be read"]
    if run.get("path") != WORKFLOW_PATH:
        return False, ["not a run of " + WORKFLOW_PATH]
    if run.get("status") != "completed":
        return False, ["the run is not completed (a newer attempt may be running)"]
    conclusion = run.get("conclusion")
    if conclusion not in RETRIED_CONCLUSIONS:
        return False, [f"the run concluded {printable(conclusion)}"]
    attempt, run_number = number(run.get("run_attempt")), number(run.get("run_number"))
    if attempt is None or run_number is None:
        return False, ["the run's attempt or number could not be read"]
    if attempt > LAST_RETRIED_ATTEMPT:
        return False, [f"attempt {attempt} is the last one retried automatically"]
    run_id = number(run.get("id"))
    if run_id is None or not any(number(other.get("id")) == run_id for other in recent):
        return False, ["the run is not among the workflow's recent runs, so a newer one cannot be ruled out"]
    newer = [other for other in recent if same_branch(run, other)
             and (number(other.get("run_number")) is None or number(other.get("run_number")) > run_number)]
    if newer:
        return False, ["a newer run of the same branch exists"]
    failed = [job for job in jobs if job.get("name") != AGGREGATOR and job.get("conclusion") not in PASSED_CONCLUSIONS]
    if not failed:
        return False, [f"no job but {AGGREGATOR} failed"]
    reasons, rerun = [], True
    for job in failed:
        acquired_never, why = never_acquired(job)
        rerun = rerun and acquired_never
        reasons.append(f"job {number(job.get('id'))} ({printable(job.get('name'))}), "
                       f"{printable(job.get('conclusion'))}: {why}")
    return rerun, reasons


def gh_json(path):
    """The JSON of one `gh api` GET, or raises."""
    result = subprocess.run(["gh", "api", "--method", "GET", path], capture_output=True, text=True, check=True)
    return json.loads(result.stdout)


def fetch(repository, run_id):
    """The document for `decide`, from the API: the run, its latest attempt's jobs with the annotations of each one
    that did not pass, and the workflow's 100 most recent runs."""
    run = gh_json(f"repos/{repository}/actions/runs/{run_id}")
    attempt, workflow = number(run.get("run_attempt")), number(run.get("workflow_id"))
    if attempt is None or workflow is None:
        raise ValueError("the run has no attempt or workflow id")
    listing = gh_json(f"repos/{repository}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    jobs = listing.get("jobs")
    if not isinstance(jobs, list) or listing.get("total_count") != len(jobs):
        raise ValueError("the attempt's jobs are not all on one page")
    for job in jobs:
        job_id = number(job.get("id"))
        if job.get("conclusion") in PASSED_CONCLUSIONS or job_id is None:
            continue
        try:
            job["annotations"] = gh_json(f"repos/{repository}/check-runs/{job_id}/annotations?per_page=100")
        except (subprocess.CalledProcessError, ValueError):
            job["annotations"] = None
    recent = gh_json(f"repos/{repository}/actions/workflows/{workflow}/runs?per_page=100").get("workflow_runs")
    return {"run": run, "jobs": jobs, "recent_runs": recent}


def report(rerun, reasons):
    for reason in reasons:
        print(reason)
    print("rerun=" + ("true" if rerun else "false"))


def main(arguments):
    if arguments == ["decide"]:
        try:
            document = json.loads(sys.stdin.read())
        except ValueError:
            document = None
        report(*decide(document))
        return 0
    if len(arguments) == 3 and arguments[0] == "check":
        repository, run_id = arguments[1:]
        if not REPOSITORY.match(repository) or not run_id.isascii() or not run_id.isdigit():
            print("usage: ci_rerun.py check OWNER/REPOSITORY RUN_ID", file=sys.stderr)
            return 2
        report(*decide(fetch(repository, run_id)))
        return 0
    print("usage: ci_rerun.py decide < document | ci_rerun.py check OWNER/REPOSITORY RUN_ID", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
