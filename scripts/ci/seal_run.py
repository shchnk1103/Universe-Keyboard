#!/usr/bin/env python3
"""Seal entry point: force the full job set, verify it ran, tag on green.

The 2026-12-01 seal typed `base_sha=c69c346` for a version starting at
`91ec0d7`. The classifier was right about what it could see; the parameter was
a guess, and the run went green without the tests the version needed. A
parameter saying "trust me, everything changed" cannot be checked. An explicit
`force_full` input can: the job set stops depending on the diff entirely.

This tool therefore does three things and nothing else:

1. dispatch `swift6-quality.yml` with `force_full=true` (no typed base needed);
2. wait for the run and require every job to have `steps > 0` and succeed;
3. only then create the annotated seal tag (never on a red run).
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
from typing import Mapping, Sequence

WORKFLOW_FILE = "swift6-quality.yml"
DEFAULT_RECORD_DIR = Path("docs/releases/seals")
DEFAULT_REPO = "shchnk1103/Universe-Keyboard"

# Jobs the workflow always runs, whatever the classification.
ALWAYS_JOB_NAMES = ("classify-change", "lightweight-checks", "final-quality-gate")


def _load_classifier():
    """Import scripts/ci/classify_changes.py so both tools share one matrix."""

    path = Path(__file__).with_name("classify_changes.py")
    spec = importlib.util.spec_from_file_location("classify_changes_for_seal", path)
    module = importlib.util.module_from_spec(spec)
    # dataclasses resolves annotations through sys.modules; register first.
    sys.modules[spec.name] = module
    if spec.loader is None:  # pragma: no cover - importlib always provides one
        raise RuntimeError(f"cannot load classifier from {path}")
    spec.loader.exec_module(module)
    return module


CLASSIFY = _load_classifier()
HEAVY_JOB_NAMES = tuple(CLASSIFY.JOB_NAMES[key] for key in CLASSIFY.JOB_KEYS)
REQUIRED_JOB_NAMES = HEAVY_JOB_NAMES + ALWAYS_JOB_NAMES


class SealError(Exception):
    """Environment or input problem; exit code 4."""


class PreflightError(Exception):
    """The seal must not start; exit code 2."""


class VerifyFailure(Exception):
    """The run finished but the seal is red; exit code 3."""


@dataclass(frozen=True)
class PlanRow:
    """One `module -> required job` pair, for the pre-run table."""

    module: str
    job: str
    will_run: bool


@dataclass(frozen=True)
class RunRow:
    """One table row after the run: who needed the job and whether it ran."""

    module: str
    job: str
    steps: str
    verdict: str


@dataclass(frozen=True)
class VerifyResult:
    passed: bool
    failures: tuple[str, ...]
    jobs: dict
    head_sha: str


# Which heavy jobs a changed module demands. Used only to label the table:
# under force_full every heavy job is required regardless of this mapping.
_FAMILY_JOBS = {
    "keyboard-ui": ("format", "app_keyboard", "build_release"),
    "rimebridge": ("format", "rimebridge", "app_keyboard", "build_release"),
    "keyboardcore": ("format", "keyboardcore"),
    "app": ("format", "app_keyboard", "build_release"),
    "localization": ("format", "build_release"),
    "ci-tooling": (),
    "other": tuple(CLASSIFY.JOB_KEYS),
    "docs-or-tools": (),
}
_SYNC_HINT_JOBS = ("keychain",)


def _git(repo_root: Path | str, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", *args],
        cwd=str(repo_root),
        check=False,
        capture_output=True,
        text=True,
    )


def _git_out(repo_root: Path | str, *args: str) -> str:
    result = _git(repo_root, *args)
    if result.returncode != 0:
        raise SealError(f"git {' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def changed_paths(repo_root: Path | str, base: str, tip: str) -> list[str]:
    """Paths changed between two commits, used for the module labels only."""

    raw = _git_out(repo_root, "diff", "--name-only", "--no-renames", "-z", base, tip)
    return [item for item in raw.split("\0") if item]


def _module_of(path: str) -> str:
    """Map a path to the module label the seal table prints."""

    from pathlib import PurePosixPath

    parts = PurePosixPath(path)
    if parts.is_absolute() or ".." in parts.parts or not parts.parts:
        return "other"
    if parts.suffix.lower() == ".pbxproj":
        return "other"
    if CLASSIFY.is_lightweight_path(path):
        return "docs-or-tools"
    family = CLASSIFY._family(path)
    return {
        "keyboard_ui": "keyboard-ui",
        "rimebridge": "rimebridge",
        "keyboardcore": "keyboardcore",
        "app": "app",
        "localization": "localization",
        "ci_tooling": "ci-tooling",
    }.get(family, "other")


def module_jobs(paths: Sequence[str]) -> dict[str, list[str]]:
    """Group changed paths into module -> the heavy jobs that module needs."""

    grouped: dict[str, list[str]] = {}
    for path in paths:
        module = _module_of(path)
        jobs = list(_FAMILY_JOBS.get(module, ()))
        # A sync/keychain path needs the signed integration job in the modules
        # that have a lighter tier; anything else is already on the full set.
        if any(marker in path.lower() for marker in ("sync", "keychain")):
            jobs.extend(_SYNC_HINT_JOBS)
        bucket = grouped.setdefault(module, [])
        for key in jobs:
            name = CLASSIFY.JOB_NAMES[key]
            if name not in bucket:
                bucket.append(name)
    for jobs in grouped.values():
        jobs.sort()
    return grouped


def plan_rows(grouped: Mapping[str, Sequence[str]]) -> list[PlanRow]:
    """Rows for the pre-run table; force_full makes every one of them run."""

    rows = [
        PlanRow(module=module, job=job, will_run=True)
        for module, jobs in sorted(grouped.items())
        for job in jobs
    ]
    attributed = {row.job for row in rows}
    for job in REQUIRED_JOB_NAMES:
        if job not in attributed:
            rows.append(PlanRow(module="force_full", job=job, will_run=True))
    return rows


def run_rows(
    grouped: Mapping[str, Sequence[str]],
    required: Sequence[str],
    jobs: Mapping[str, Mapping],
) -> list[RunRow]:
    """Rows for the post-run table: module -> required job -> real steps."""

    rows: list[RunRow] = []
    seen: set[str] = set()
    for module, module_job_names in sorted(grouped.items()):
        for job in module_job_names:
            rows.append(
                RunRow(module=module, job=job, **_job_cells(job, jobs))
            )
            seen.add(job)
    for job in required:
        if job not in seen:
            rows.append(RunRow(module="force_full", job=job, **_job_cells(job, jobs)))
    return rows


def _job_cells(job: str, jobs: Mapping[str, Mapping]) -> dict[str, str]:
    """Steps and verdict for one job; steps=0 is a failure, not a pass."""

    detail = jobs.get(job)
    if not detail:
        return {"steps": "-", "verdict": "MISSING"}
    steps = len(detail.get("steps") or [])
    if steps == 0:
        return {"steps": "0", "verdict": "STEPS=0"}
    if detail.get("conclusion") != "success":
        return {"steps": str(steps), "verdict": str(detail.get("conclusion") or "RUNNING")}
    return {"steps": str(steps), "verdict": "ok"}


def render_rows(rows: Sequence[PlanRow] | Sequence[RunRow]) -> str:
    """Fixed-width table; the same shape before and after the run."""

    if not rows:
        return "(no rows)\n"
    is_run = isinstance(rows[0], RunRow)
    headers = ["module", "required job", "steps" if is_run else "will run", "verdict" if is_run else ""]
    body = [
        [row.module, row.job, row.steps if is_run else ("yes" if row.will_run else "no"), row.verdict if is_run else ""]
        for row in rows
    ]
    widths = [max(len(head), *(len(line[i]) for line in body)) for i, head in enumerate(headers)]
    if not is_run:
        widths = widths[:3]
    lines = ["  ".join(head.ljust(widths[i]) for i, head in enumerate(headers if is_run else headers[:3])).rstrip()]
    lines.append("  ".join("-" * width for width in widths))
    for line in body:
        cells = line if is_run else line[:3]
        lines.append("  ".join(cell.ljust(widths[i]) for i, cell in enumerate(cells)).rstrip())
    return "\n".join(lines) + "\n"


def verify_run(
    payload: Mapping,
    required: Sequence[str],
    tip_sha: str,
    repo: str,
    run_id: str,
) -> VerifyResult:
    """A seal passes only when every required job actually executed green."""

    jobs = {job.get("name"): job for job in payload.get("jobs") or []}
    failures: list[str] = []

    head_sha = str(payload.get("headSha") or "")
    if head_sha != tip_sha:
        failures.append(f"run headSha {head_sha or '(missing)'} != seal tip {tip_sha}")
    if payload.get("status") != "completed":
        failures.append(f"run status is {payload.get('status')!r}, not 'completed'")
    if payload.get("conclusion") != "success":
        failures.append(f"run conclusion is {payload.get('conclusion')!r}, not 'success'")

    for name in required:
        detail = jobs.get(name)
        if detail is None:
            failures.append(f"required job {name} is missing from the run")
            continue
        steps = detail.get("steps") or []
        if not steps:
            database_id = detail.get("databaseId") or detail.get("database_id")
            rerun = (
                f"gh run rerun {run_id} --repo {repo} --job {database_id}"
                if database_id
                else f"gh run rerun {run_id} --repo {repo} --failed"
            )
            failures.append(
                f"required job {name} has steps=0 (never acquired by a Runner); rerun: {rerun}"
            )
            continue
        if detail.get("conclusion") != "success":
            failures.append(
                f"required job {name} concluded {detail.get('conclusion')!r}, not 'success'"
            )
    return VerifyResult(passed=not failures, failures=tuple(failures), jobs=jobs, head_sha=head_sha)


def tag_message(
    tag: str,
    run_id: str,
    tip_sha: str,
    repo: str,
    base_sha: str,
    required: Sequence[str],
    jobs: Mapping[str, Mapping],
) -> str:
    """Annotated tag body: run id, tip sha, and the real step count of each job."""

    lines = [
        f"seal {tag}",
        f"run: {run_id}",
        f"run-url: https://github.com/{repo}/actions/runs/{run_id}",
        f"tip: {tip_sha}",
        "force_full: true",
        f"diff-base (downstream scope only): {base_sha}",
        f"workflow: {WORKFLOW_FILE}",
        "jobs:",
    ]
    for name in required:
        detail = jobs.get(name) or {}
        steps = len(detail.get("steps") or [])
        lines.append(f"  {name}: {steps} steps, {detail.get('conclusion') or 'unknown'}")
    return "\n".join(lines)


def create_tag(repo_root: Path | str, tag: str, message: str) -> None:
    result = _git(repo_root, "tag", "-a", tag, "-m", message)
    if result.returncode != 0:
        raise SealError(f"git tag -a {tag} failed: {result.stderr.strip()}")


def tag_exists_local(repo_root: Path | str, tag: str) -> bool:
    return _git(repo_root, "rev-parse", "-q", "--verify", f"refs/tags/{tag}").returncode == 0


def build_record(
    repo: str,
    run_id: str,
    tip_sha: str,
    base_sha: str,
    required: Sequence[str],
    jobs: Mapping[str, Mapping],
    passed: bool,
    reason: str,
    tag: str | None,
) -> dict:
    return {
        "version": 1,
        "generated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "repo": repo,
        "workflow": WORKFLOW_FILE,
        "force_full": True,
        "run_id": run_id,
        "tip_sha": tip_sha,
        "base_sha": base_sha,
        "required_jobs": list(required),
        "per_job": {
            name: {
                "required": name in required,
                "present": name in jobs,
                "steps": len((jobs.get(name) or {}).get("steps") or []),
                "conclusion": (jobs.get(name) or {}).get("conclusion"),
                "status": (jobs.get(name) or {}).get("status"),
            }
            for name in required
        },
        "verdict": "pass" if passed else "fail",
        "reason": reason,
        "tag": tag,
    }


def write_json(path: Path, payload: Mapping) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def _repo_slug(explicit: str | None) -> str:
    if explicit:
        return explicit
    return DEFAULT_REPO


class SealGithub:
    """The three `gh` calls a seal needs, isolated so tests can stub them."""

    def __init__(self, repo: str) -> None:
        self.repo = repo

    def dispatch(self, ref: str, force_full: bool = True, base_sha: str | None = None) -> None:
        command = [
            "gh", "workflow", "run", WORKFLOW_FILE,
            "--repo", self.repo,
            "--ref", ref,
            "-f", f"force_full={'true' if force_full else 'false'}",
        ]
        if base_sha:
            command += ["-f", f"base_sha={base_sha}"]
        result = subprocess.run(command, check=False, capture_output=True, text=True)
        if result.returncode != 0:
            raise SealError(f"gh workflow run failed: {result.stderr.strip()}")

    def find_dispatched_run(self, tip_sha: str, since_epoch: float) -> str:
        result = subprocess.run(
            [
                "gh", "run", "list", "--repo", self.repo,
                "--workflow", WORKFLOW_FILE,
                "--json", "databaseId,headSha,createdAt,status",
                "--limit", "30",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            raise SealError(f"gh run list failed: {result.stderr.strip()}")
        for item in json.loads(result.stdout or "[]"):
            if item.get("headSha") == tip_sha and _created_at_epoch(item.get("createdAt")) >= since_epoch - 120:
                return str(item["databaseId"])
        raise SealError(f"no dispatched run found for tip {tip_sha}")

    def run_detail(self, run_id: str) -> dict:
        result = subprocess.run(
            [
                "gh", "run", "view", run_id,
                "--repo", self.repo,
                "--json", "status,conclusion,headSha,jobs",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            raise SealError(f"gh run view failed: {result.stderr.strip()}")
        payload = json.loads(result.stdout)
        normalised = []
        for job in payload.get("jobs") or []:
            steps = job.get("steps") or []
            normalised.append(
                {
                    "name": job.get("name"),
                    "status": job.get("status"),
                    "conclusion": job.get("conclusion"),
                    "databaseId": job.get("databaseId"),
                    "steps": steps,
                }
            )
        return {
            "status": payload.get("status"),
            "conclusion": payload.get("conclusion"),
            "headSha": payload.get("headSha"),
            "jobs": normalised,
        }

    def remote_tag_exists(self, tag: str) -> bool | None:
        """True/False, or None when origin cannot be asked (offline)."""

        result = subprocess.run(
            ["git", "ls-remote", "--tags", "origin", f"refs/tags/{tag}"],
            check=False,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            return None
        return bool(result.stdout.strip())


def _created_at_epoch(raw: str | None) -> float:
    if not raw:
        return 0.0
    try:
        return datetime.datetime.fromisoformat(raw.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def _wait_for_run(github: SealGithub, run_id: str, timeout: float, interval: float) -> dict:
    deadline = time.monotonic() + timeout
    while True:
        payload = github.run_detail(run_id)
        if payload.get("status") == "completed":
            return payload
        if time.monotonic() > deadline:
            raise VerifyFailure(f"timed out after {int(timeout)}s waiting for run {run_id}")
        time.sleep(interval)


def execute(
    repo_root: Path | str,
    github: SealGithub,
    tip: str,
    ref: str,
    tag: str,
    base: str | None = None,
    record_path: Path | None = None,
    timeout: float = 5400.0,
    interval: float = 30.0,
) -> dict:
    """Dispatch force_full, wait, verify, and tag only on a passing seal."""

    repo_root = Path(repo_root)
    tip_sha = _git_out(repo_root, "rev-parse", f"{tip}^{{commit}}")

    # Refuse before anything leaves the machine.
    if tag_exists_local(repo_root, tag):
        raise PreflightError(f"tag {tag} already exists locally; refusing to reseal")
    remote = github.remote_tag_exists(tag)
    if remote:
        raise PreflightError(f"tag {tag} already exists on origin; refusing to reseal")

    try:
        base_sha = CLASSIFY.downstream_base(tip_sha, base, cwd=repo_root)
    except (ValueError, subprocess.CalledProcessError) as error:
        raise SealError(f"cannot resolve diff base: {error}") from error

    grouped = module_jobs(changed_paths(repo_root, base_sha, tip_sha))
    print(f"seal tip: {tip_sha}")
    print(f"force_full: true (the job set does not depend on the diff)")
    print(f"diff base (downstream scope only): {base_sha}")
    print(render_rows(plan_rows(grouped)), end="")

    since = time.time()
    github.dispatch(ref, force_full=True, base_sha=base)
    run_id = github.find_dispatched_run(tip_sha, since)
    print(f"dispatched run: {run_id}")
    payload = _wait_for_run(github, run_id, timeout, interval)

    result = verify_run(payload, REQUIRED_JOB_NAMES, tip_sha, github.repo, run_id)
    print(render_rows(run_rows(grouped, REQUIRED_JOB_NAMES, result.jobs)), end="")

    record_path = record_path or DEFAULT_RECORD_DIR / f"{tip_sha[:12]}-{run_id}.json"
    record = build_record(
        github.repo, run_id, tip_sha, base_sha, REQUIRED_JOB_NAMES,
        result.jobs, result.passed, "; ".join(result.failures), tag if result.passed else None,
    )
    write_json(record_path, record)

    if not result.passed:
        for failure in result.failures:
            print(f"FAIL: {failure}", file=sys.stderr)
        raise VerifyFailure(f"seal failed: {'; '.join(result.failures)} (record: {record_path})")

    create_tag(repo_root, tag, tag_message(tag, run_id, tip_sha, github.repo, base_sha, REQUIRED_JOB_NAMES, result.jobs))
    print(f"SEAL PASS: tag {tag} created, run {run_id}, tip {tip_sha}")
    print(f"record: {record_path}")
    return record


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    plan = subparsers.add_parser("plan", help="Print the module table without dispatching")
    plan.add_argument("--tip", required=True)
    plan.add_argument("--base", help="Explicit diff base for the module labels only")
    plan.add_argument("--repo", default=None)

    run = subparsers.add_parser("run", help="Dispatch force_full, verify, and tag on green")
    run.add_argument("--tip", required=True)
    run.add_argument("--tag", required=True, help="Annotated tag to create when the seal passes")
    run.add_argument("--base", default=None, help="Explicit diff base for downstream scope only")
    run.add_argument("--ref", default="main", help="Branch that contains the tip")
    run.add_argument("--repo", default=None)
    run.add_argument("--record", default=None)
    run.add_argument("--timeout", type=float, default=5400.0)
    run.add_argument("--interval", type=float, default=30.0)

    args = parser.parse_args(argv)
    repo = _repo_slug(args.repo)

    try:
        if args.command == "plan":
            tip_sha = _git_out(Path.cwd(), "rev-parse", f"{args.tip}^{{commit}}")
            base_sha = CLASSIFY.downstream_base(tip_sha, args.base)
            grouped = module_jobs(changed_paths(Path.cwd(), base_sha, tip_sha))
            print(f"seal tip: {tip_sha}")
            print("force_full: true (the job set does not depend on the diff)")
            print(f"diff base (downstream scope only): {base_sha}")
            print(render_rows(plan_rows(grouped)), end="")
            return 0

        record = execute(
            repo_root=Path.cwd(),
            github=SealGithub(repo),
            tip=args.tip,
            ref=args.ref,
            tag=args.tag,
            base=args.base,
            record_path=Path(args.record) if args.record else None,
            timeout=args.timeout,
            interval=args.interval,
        )
        return 0 if record["verdict"] == "pass" else 3
    except PreflightError as error:
        print(f"REFUSED: {error}", file=sys.stderr)
        return 2
    except VerifyFailure as error:
        print(f"SEAL FAIL: {error}", file=sys.stderr)
        return 3
    except SealError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 4


if __name__ == "__main__":
    raise SystemExit(main())
