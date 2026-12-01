#!/usr/bin/env python3
"""Derived-base seal entry point for the hosted Swift 6 quality gate.

Why this exists
---------------
On 2026-12-01 a release seal was dispatched with a hand-typed ``base_sha`` that
covered only the last two of the four commits in the version. ``classify-change``
therefore saw a two-file diff, typed the version as ``rimebridge_only`` and
skipped ``test-keyboardcore`` with ``steps=0``. The run concluded ``success``
and the green check looked like a full seal although the changed module was
never tested.

The tool refuses that shape of failure:

1. The base is *derived* from the previous sealed commit recorded in the repo
   (``.kos/seal-ledger.json`` by default), never typed on the command line.
2. Before dispatching it prints ``module -> required job -> will run`` and
   exits non-zero without dispatching when a changed module's job is not in the
   run set that ``classify_changes.py`` will select.
3. After the run it checks the *executed* jobs: every required job must be
   present, have at least one step and conclude ``success``. ``steps=0`` (the
   job was never acquired by a Runner) fails the seal and prints a rerun
   command.
4. The verdict is written as JSON with run id, tip, base, per-job step counts
   and the reason, so a later reader does not have to trust prose.

Usage
-----
    python3 scripts/ci/seal_run.py plan --tip <sha-or-ref>
    python3 scripts/ci/seal_run.py run  --tip <sha-or-ref> [--ref main]
    python3 scripts/ci/seal_run.py bootstrap --from-run <run-id>

The ledger only advances after a passing seal, so a failed seal leaves the next
attempt's base where the last good seal left it.
"""

from __future__ import annotations

import argparse
import datetime
import importlib.util
import json
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

WORKFLOW_FILE = "swift6-quality.yml"
DEFAULT_LEDGER = Path(".kos/seal-ledger.json")
DEFAULT_RECORD_DIR = Path("docs/releases/seals")

# Jobs the workflow always runs; a seal that loses one of them is not a seal.
ALWAYS_JOB_NAMES = ("classify-change", "lightweight-checks", "final-quality-gate")


def _load_classifier():
    """Import the sibling classifier so the tier matrix has one owner."""

    path = Path(__file__).with_name("classify_changes.py")
    spec = importlib.util.spec_from_file_location("classify_changes", path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load classifier at {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules.setdefault(spec.name, module)
    spec.loader.exec_module(module)
    return module


CLASSIFY = _load_classifier()

HEAVY_JOB_NAMES = tuple(CLASSIFY.JOB_NAMES[key] for key in CLASSIFY.JOB_KEYS)


class SealError(Exception):
    """Environment or usage problem; nothing was sealed."""

    exit_code = 4


class PreflightError(SealError):
    """The derived plan is unsafe; no run was dispatched."""

    exit_code = 2


class VerifyFailure(SealError):
    """The dispatched run did not prove what the plan required."""

    exit_code = 3


# --------------------------------------------------------------------------
# git side
# --------------------------------------------------------------------------


def _git(repo_root: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(repo_root), *args],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise SealError(
            f"git {' '.join(args)} failed in {repo_root}: {result.stderr.strip()}"
        )
    return result.stdout.strip()


def resolve_commit(repo_root: Path, reference: str) -> str:
    return _git(repo_root, "rev-parse", "--verify", f"{reference}^{{commit}}")


def is_ancestor(repo_root: Path, ancestor: str, descendant: str) -> bool:
    result = subprocess.run(
        ["git", "-C", str(repo_root), "merge-base", "--is-ancestor", ancestor, descendant],
        check=False,
        capture_output=True,
    )
    return result.returncode == 0


def changed_paths(repo_root: Path, base: str, tip: str) -> list[str]:
    """Rename detection stays off, matching the classifier's own comparison."""

    raw = subprocess.run(
        [
            "git",
            "-C",
            str(repo_root),
            "diff",
            "--name-only",
            "--no-renames",
            "--diff-filter=ACDMRTUXB",
            "-z",
            base,
            tip,
        ],
        check=False,
        capture_output=True,
    )
    if raw.returncode != 0:
        raise SealError(raw.stderr.decode("utf-8", "replace").strip())
    return [item.decode("utf-8", "surrogateescape") for item in raw.stdout.split(b"\0") if item]


# --------------------------------------------------------------------------
# ledger
# --------------------------------------------------------------------------


def load_ledger(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise SealError(
            f"no seal ledger at {path}. The base cannot be derived; bootstrap it "
            "from a passing run with `seal_run.py bootstrap --from-run <id>`."
        ) from error
    except (OSError, ValueError) as error:
        raise SealError(f"seal ledger {path} is unreadable: {error}") from error
    if not isinstance(data, dict) or not data.get("sealed_tip"):
        raise SealError(f"seal ledger {path} has no sealed_tip")
    return data


def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )


def derive_base(repo_root: Path, ledger_path: Path, tip_ref: str) -> str:
    """Return the recorded sealed commit, or refuse.

    The caller cannot pass a base directly; the only inputs are the seal tip and
    the repository's own seal record. A ledger from another lineage, a tip that
    is already sealed, or a missing ledger all refuse rather than guess.
    """

    tip = resolve_commit(repo_root, tip_ref)
    ledger = load_ledger(ledger_path)
    sealed = resolve_commit(repo_root, ledger["sealed_tip"])
    if sealed == tip:
        raise SealError(f"tip {tip} is already the sealed commit; nothing to seal")
    if not is_ancestor(repo_root, sealed, tip):
        raise SealError(
            f"recorded seal {sealed} is not an ancestor of tip {tip}; "
            "refusing to derive a base from a foreign or rewritten history"
        )
    return sealed


def _now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def update_ledger(
    ledger_path: Path, tip: str, base: str, run_id: int, record_path: Path
) -> None:
    write_json(
        ledger_path,
        {
            "version": 1,
            "sealed_tip": tip,
            "sealed_at": _now(),
            "run_id": run_id,
            "base_sha": base,
            "record": str(record_path),
        },
    )


# --------------------------------------------------------------------------
# plan: which jobs does the change set require, and will they run?
# --------------------------------------------------------------------------


# Families the classifier can name, and the heavy jobs such a change needs.
# ``other`` fails closed to every heavy job, exactly like the classifier.
_FAMILY_JOBS = {
    "keyboard_ui": ("format", "app_keyboard", "build_release"),
    "app": ("format", "app_keyboard", "build_release"),
    "rimebridge": ("format", "rimebridge", "app_keyboard", "build_release"),
    "keyboardcore": ("format", "keyboardcore"),
    "ci_tooling": (),
    "other": tuple(CLASSIFY.JOB_KEYS),
}

_FAMILY_LABELS = {
    "keyboard_ui": "keyboard-ui",
    "app": "app",
    "rimebridge": "rimebridge",
    "keyboardcore": "keyboardcore",
    "ci_tooling": "ci-tooling",
    "other": "unclassified",
}


@dataclass(frozen=True)
class PlanRow:
    module: str
    job: str
    will_run: bool


@dataclass
class Plan:
    rows: list
    errors: list
    classification: str
    changed_count: int

    @property
    def required_job_names(self) -> list:
        names = [CLASSIFY.JOB_NAMES[key] for key in CLASSIFY.JOB_KEYS]
        # Keep workflow order, and include the always-on jobs for verification.
        required = [name for name in names if any(row.job == name for row in self.rows)]
        return list(ALWAYS_JOB_NAMES) + required


def _module_of(raw_path: str) -> str:
    family = CLASSIFY._family(raw_path)
    # Documentation, KOS records and PM tooling run only the always-on jobs.
    if family == "other" and CLASSIFY.is_lightweight_path(raw_path):
        return "docs-or-tools"
    return family


def _required_keys(raw_path: str, module: str) -> tuple:
    if module in ("docs-or-tools", "ci_tooling"):
        return ()
    if module not in _FAMILY_JOBS:
        raise SealError(f"unknown change module: {module}")
    keys = list(_FAMILY_JOBS[module])
    if module in ("rimebridge", "app") and (
        "sync" in raw_path.lower() or "keychain" in raw_path.lower()
    ):
        keys.append("keychain")
    return tuple(dict.fromkeys(keys))


def build_plan(paths: list, classification_name: str) -> Plan:
    """Compute required jobs per changed module and compare to the run set."""

    try:
        run_map = {
            CLASSIFY.JOB_NAMES[key]: selected
            for key, selected in CLASSIFY.selected_jobs(classification_name).items()
        }
    except ValueError as error:
        raise SealError(str(error)) from error

    rows = []
    errors = []
    seen = set()
    for raw_path in sorted(set(paths)):
        family = _module_of(raw_path)
        module = _FAMILY_LABELS.get(family, family)
        for key in _required_keys(raw_path, family):
            job = CLASSIFY.JOB_NAMES[key]
            if (module, job) in seen:
                continue
            seen.add((module, job))
            will_run = run_map.get(job, False)
            rows.append(PlanRow(module, job, will_run))
            if not will_run:
                errors.append(
                    f"{module} change requires {job} "
                    f"but the run set ({classification_name}) skips it"
                )
    rows.sort(key=lambda row: (row.module, row.job))
    return Plan(rows, errors, classification_name, len(set(paths)))


def render_plan(plan: Plan) -> str:
    lines = [
        f"seal plan: classification={plan.classification} changed_paths={plan.changed_count}",
        "",
        f"{'module':<14} {'required job':<24} {'will run':<8}",
        f"{'-' * 14} {'-' * 24} {'-' * 8}",
    ]
    if not plan.rows:
        lines.append(f"{'docs-or-tools':<14} {'(no heavy job)':<24} {'yes':<8}")
    for row in plan.rows:
        lines.append(f"{row.module:<14} {row.job:<24} {'yes' if row.will_run else 'no':<8}")
    lines.append("")
    if plan.errors:
        lines.append("REFUSED: the plan requires jobs the run set will skip:")
        lines.extend(f"  - {error}" for error in plan.errors)
    else:
        lines.append("OK: every required job is in the run set")
    return "\n".join(lines)


# --------------------------------------------------------------------------
# verify: what actually ran
# --------------------------------------------------------------------------


@dataclass
class JobResult:
    name: str
    present: bool
    steps: int
    conclusion: str
    status: str
    database_id: int = 0


@dataclass
class VerifyResult:
    passed: bool
    failures: list
    jobs: dict
    head_sha: str


def verify_run(
    payload: dict,
    required_job_names: list,
    tip: str,
    repo: str = "owner/repo",
    run_id: int = 0,
) -> VerifyResult:
    """Check the executed job graph, not the workflow definition."""

    jobs = {job.get("name"): job for job in payload.get("jobs") or []}
    failures = []
    results = {}

    for name in required_job_names:
        job = jobs.get(name)
        if job is None:
            result = JobResult(name, False, 0, "missing", "missing")
            failures.append(f"{name}: missing from the run (no job with this name ran)")
            results[name] = result
            continue

        steps = len(job.get("steps") or [])
        conclusion = job.get("conclusion") or "unknown"
        database_id = int(job.get("databaseId") or 0)
        result = JobResult(name, True, steps, conclusion, job.get("status") or "", database_id)
        results[name] = result

        if steps == 0:
            failures.append(
                f"{name}: steps=0 (the job was never acquired by a Runner) "
                f"conclusion={conclusion}; rerun: "
                f"{_rerun_command(repo, run_id, database_id)}"
            )
        elif conclusion != "success":
            failures.append(
                f"{name}: conclusion={conclusion} with steps={steps}; rerun: "
                f"{_rerun_command(repo, run_id, database_id)}"
            )

    head_sha = payload.get("headSha") or ""
    if head_sha != tip:
        failures.append(f"headSha={head_sha} does not match the seal tip {tip}")
    if payload.get("status") != "completed":
        failures.append(f"run status={payload.get('status')} is not completed")
    if payload.get("conclusion") != "success":
        failures.append(f"run conclusion={payload.get('conclusion')}")

    return VerifyResult(not failures, failures, results, head_sha)


def _rerun_command(repo: str, run_id: int, database_id: int) -> str:
    if database_id:
        return f"gh run rerun {run_id} --repo {repo} --job {database_id}"
    return f"gh run rerun {run_id} --repo {repo} --failed"


def build_record(
    plan: Plan,
    verify: VerifyResult,
    tip: str,
    base: str,
    run_id: int,
    repo: str,
    verdict: str,
    reason: str,
) -> dict:
    required = set(plan.required_job_names)
    per_job = {}
    for name, job in verify.jobs.items():
        per_job[name] = {
            "required": name in required,
            "present": job.present,
            "steps": job.steps,
            "conclusion": job.conclusion,
            "status": job.status,
            "database_id": job.database_id,
        }
    return {
        "version": 1,
        "generated_at": _now(),
        "repo": repo,
        "workflow": WORKFLOW_FILE,
        "run_id": run_id,
        "tip_sha": tip,
        "base_sha": base,
        "classification": plan.classification,
        "required_jobs": list(plan.required_job_names),
        "per_job": per_job,
        "verdict": verdict,
        "reason": reason,
    }


# --------------------------------------------------------------------------
# GitHub side (all calls go through this class so tests can stub it)
# --------------------------------------------------------------------------


class SealGithub:
    def __init__(self, repo: str):
        self.repo = repo

    def _gh(self, *args: str) -> str:
        result = subprocess.run(
            ["gh", *args, "--repo", self.repo],
            check=False,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            raise SealError(f"gh {' '.join(args)} failed: {result.stderr.strip()}")
        return result.stdout

    def dispatch(self, ref: str, base_sha: str) -> None:
        self._gh(
            "workflow",
            "run",
            WORKFLOW_FILE,
            "--ref",
            ref,
            "-f",
            f"base_sha={base_sha}",
        )

    def find_dispatched_run(self, tip_sha: str, since_epoch: float) -> dict:
        data = json.loads(
            self._gh(
                "run",
                "list",
                "--workflow",
                WORKFLOW_FILE,
                "--event",
                "workflow_dispatch",
                "--limit",
                "20",
                "--json",
                "databaseId,headSha,createdAt,status,conclusion",
            )
        )
        candidates = [
            run
            for run in data
            if run.get("headSha") == tip_sha
            and _epoch(run.get("createdAt", "")) >= since_epoch - 120
        ]
        if not candidates:
            raise SealError(
                f"no workflow_dispatch run for tip {tip_sha} appeared after dispatch"
            )
        return max(candidates, key=lambda run: _epoch(run.get("createdAt", "")))

    def run_detail(self, run_id: int) -> dict:
        return json.loads(
            self._gh(
                "run",
                "view",
                str(run_id),
                "--json",
                "status,conclusion,headSha,jobs",
            )
        )


def _epoch(timestamp: str) -> float:
    if not timestamp:
        return 0.0
    try:
        return datetime.datetime.fromisoformat(timestamp.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def detect_repo() -> str:
    result = subprocess.run(
        ["gh", "repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0 or not result.stdout.strip():
        raise SealError("cannot detect repository; pass --repo owner/name")
    return result.stdout.strip()


# --------------------------------------------------------------------------
# orchestration
# --------------------------------------------------------------------------


def execute(
    repo_root: Path,
    github,
    ledger_path: Path,
    tip: str,
    ref: str,
    record_path: Path,
    timeout: float,
    interval: float,
    classifier=None,
) -> VerifyResult:
    classifier = classifier or CLASSIFY.classify_paths

    base = derive_base(repo_root, ledger_path, tip)
    tip = resolve_commit(repo_root, tip)
    paths = changed_paths(repo_root, base, tip)
    classification = classifier(paths)
    plan = build_plan(paths, classification.name)

    print(f"derived base: {base} (from {ledger_path})")
    print(f"seal tip:     {tip}")
    print(render_plan(plan))
    if plan.errors:
        raise PreflightError("\n".join(plan.errors))

    start = time.time()
    github.dispatch(ref, base)
    run = github.find_dispatched_run(tip, start)
    run_id = int(run["databaseId"])
    repo = getattr(github, "repo", "owner/repo")

    deadline = start + timeout
    while True:
        payload = github.run_detail(run_id)
        if payload.get("status") == "completed":
            break
        if time.time() >= deadline:
            record = build_record(
                plan,
                VerifyResult(False, ["timed out waiting for the run"], {}, payload.get("headSha", "")),
                tip,
                base,
                run_id,
                repo,
                "fail",
                f"timed out after {timeout:.0f}s waiting for run {run_id}",
            )
            write_json(record_path, record)
            raise VerifyFailure(f"timed out after {timeout:.0f}s waiting for run {run_id}")
        time.sleep(interval)

    verify = verify_run(payload, plan.required_job_names, tip, repo=repo, run_id=run_id)
    record = build_record(
        plan,
        verify,
        tip,
        base,
        run_id,
        repo,
        "pass" if verify.passed else "fail",
        "every required job ran with steps>0 and succeeded"
        if verify.passed
        else "; ".join(verify.failures),
    )
    write_json(record_path, record)

    if not verify.passed:
        raise VerifyFailure("\n".join(verify.failures))

    update_ledger(ledger_path, tip, base, run_id, record_path)
    print(f"SEAL PASS: run {run_id}, tip {tip}, base {base}")
    print(f"record: {record_path}")
    return verify


def bootstrap(github, run_id: int, ledger_path: Path) -> dict:
    """Seed the ledger from a known-good run instead of a typed SHA."""

    payload = github.run_detail(run_id)
    if payload.get("status") != "completed" or payload.get("conclusion") != "success":
        raise SealError(
            f"run {run_id} is not a completed success; refusing to bootstrap from it"
        )
    tip = payload.get("headSha") or ""
    if len(tip) != 40:
        raise SealError(f"run {run_id} has no usable headSha")
    ledger = {"version": 1, "sealed_tip": tip, "sealed_at": _now(), "run_id": run_id}
    write_json(ledger_path, ledger)
    return ledger


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)

    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--ledger", type=Path, default=DEFAULT_LEDGER)

    plan_parser = sub.add_parser("plan", parents=[common], help="print the preflight table only")
    plan_parser.add_argument("--tip", required=True)

    run_parser = sub.add_parser("run", parents=[common], help="plan, dispatch, verify, record")
    run_parser.add_argument("--tip", required=True)
    run_parser.add_argument("--ref", default="main")
    run_parser.add_argument("--repo")
    run_parser.add_argument("--record", type=Path)
    run_parser.add_argument("--timeout", type=float, default=3600)
    run_parser.add_argument("--interval", type=float, default=30)

    boot_parser = sub.add_parser("bootstrap", parents=[common], help="seed the ledger from a run")
    boot_parser.add_argument("--from-run", type=int, required=True)
    boot_parser.add_argument("--repo")

    args = parser.parse_args(argv)

    try:
        if args.command == "plan":
            base = derive_base(Path.cwd(), args.ledger, args.tip)
            tip = resolve_commit(Path.cwd(), args.tip)
            paths = changed_paths(Path.cwd(), base, tip)
            classification = CLASSIFY.classify_paths(paths)
            plan = build_plan(paths, classification.name)
            print(f"derived base: {base}")
            print(f"seal tip:     {tip}")
            print(render_plan(plan))
            return 0 if not plan.errors else PreflightError.exit_code

        if args.command == "bootstrap":
            github = SealGithub(args.repo or detect_repo())
            ledger = bootstrap(github, args.from_run, args.ledger)
            print(f"ledger seeded: {args.ledger} sealed_tip={ledger['sealed_tip']}")
            return 0

        repo = args.repo or detect_repo()
        github = SealGithub(repo)
        tip = resolve_commit(Path.cwd(), args.tip)
        record = args.record or DEFAULT_RECORD_DIR / f"{tip[:12]}-pending.json"
        result = execute(
            repo_root=Path.cwd(),
            github=github,
            ledger_path=args.ledger,
            tip=args.tip,
            ref=args.ref,
            record_path=record,
            timeout=args.timeout,
            interval=args.interval,
        )
        return 0 if result.passed else VerifyFailure.exit_code
    except PreflightError as error:
        print(f"PREFLIGHT REFUSED: {error}", file=sys.stderr)
        return error.exit_code
    except VerifyFailure as error:
        print(f"SEAL FAILED: {error}", file=sys.stderr)
        return error.exit_code
    except SealError as error:
        print(f"SEAL ERROR: {error}", file=sys.stderr)
        return error.exit_code


if __name__ == "__main__":
    raise SystemExit(main())
