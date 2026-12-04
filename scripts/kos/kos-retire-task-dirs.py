#!/usr/bin/env python3
"""Retire merged, fully closed KOS task directories (KOS-TASK-DIR-RETIRE-001).

Post-merge hygiene (PF-023) removes worktrees and branches; this tool is the
next step: the task directory itself. It is fail-closed and dry-run by
default:

  * a task directory is retired only when every guard below passes;
  * one failing guard keeps the whole directory, with the reason printed;
  * --apply is required to delete anything.

Guards, in order:

  * the name is a safe single path component and the directory is not a
    symlink (a link is a human decision, never a deletion target);
  * protected/system directories are never touched (``_cache``,
    ``KOS-ROLES-001``, ``tools``, ``archives``, ``PM-LOG``, any ``_``- or
    ``.``-prefixed name);
  * the currently running task (env ``KOS_TASK_ID`` or ``--current-task``)
    is kept;
  * a task named by a busy board row is kept;
  * a task with a ``worktree/`` entry is kept (live worktree);
  * a task without any report is kept (nothing proves it finished);
  * every report must be a passing terminal report (DONE/PASS) and must be
    acked in REPORT_ACK.json with the same SHA-256; a report that changed
    after its ack is kept;
  * branches named by CURRENT.json must not exist locally unless they are
    already ancestors of origin/main.

The tool never follows a symlink and only deletes exact child directories of
the KOS root. Tests run against isolated fixture trees, never the live root.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

PASSING_TERMINAL = {"DONE", "PASS"}
TERMINAL_ANY = {"DONE", "PASS", "STOPPED", "BLOCKED", "FAIL",
                "CHANGES_REQUESTED", "PARTIAL", "WAITING_CI"}
PROTECTED_NAMES = {"KOS-ROLES-001", "tools", "archives", "archive", "PM-LOG", "logs"}
SAFE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
BUSY_TOKENS = ("工作中",)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def status_token(path: Path) -> str:
    """The first line's bare status word (empty when unreadable/blank)."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return ""
    return lines[0].strip().split()[0] if lines and lines[0].strip() else ""


def load_acks(kos_root: Path) -> dict:
    ack_file = kos_root / "REPORT_ACK.json"
    if not ack_file.is_file():
        return {}
    try:
        payload = json.loads(ack_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return payload.get("acked", {}) if isinstance(payload, dict) else {}


def board_busy_tasks(kos_root: Path) -> set:
    """Task ids named on board rows that are still busy (工作中)."""
    board = kos_root / "KOS-ROLES-001" / "BOARD.md"
    busy = set()
    if not board.is_file():
        return busy
    try:
        lines = board.read_text(encoding="utf-8").splitlines()
    except OSError:
        return busy
    for line in lines:
        if not line.lstrip().startswith("|"):
            continue
        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
        if len(cells) < 3:
            continue
        if any(token in cell for token in BUSY_TOKENS for cell in cells[:2]):
            busy.add(cells[2])
    return busy


def task_branches(task_dir: Path) -> list:
    """Branch names CURRENT.json records for this task (read-only)."""
    current = task_dir / "CURRENT.json"
    if not current.is_file():
        return []
    try:
        payload = json.loads(current.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    names = []
    for key in ("branch", "branches"):
        value = payload.get(key) if isinstance(payload, dict) else None
        if isinstance(value, str):
            names.append(value)
        elif isinstance(value, list):
            names.extend(v for v in value if isinstance(v, str))
    return names


def branch_unmerged(repo: Path, branch: str) -> bool:
    """True when the branch exists locally and is not in origin/main yet."""
    exists = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "--verify", "--quiet",
         "refs/heads/" + branch],
        capture_output=True, text=True)
    if exists.returncode != 0:
        return False  # no local branch, nothing unmerged
    ancestor = subprocess.run(
        ["git", "-C", str(repo), "merge-base", "--is-ancestor",
         "refs/heads/" + branch, "origin/main"],
        capture_output=True, text=True)
    return ancestor.returncode != 0


def evaluate(task_dir: Path, acks: dict, busy: set, current_task: str,
             repo: Path) -> dict:
    """(row dict): one guard table row for a single task directory."""
    row = {"task": task_dir.name, "status": "KEEP"}
    reasons = []
    name = task_dir.name
    if not SAFE_NAME.fullmatch(name):
        reasons.append("unsafe directory name")
    if name.startswith("_") or name.startswith(".") or name in PROTECTED_NAMES:
        reasons.append("protected/system directory")
    if task_dir.is_symlink():
        reasons.append("refused: task directory is a symlink")
    if current_task and name == current_task:
        reasons.append("current task")
    if name in busy:
        reasons.append("active board claim")
    if (task_dir / "worktree").exists() or (task_dir / "worktree").is_symlink():
        reasons.append("live worktree")
    reports_dir = task_dir / "reports"
    reports = sorted(p for p in reports_dir.glob("*.md")) if reports_dir.is_dir() else []
    if not reports:
        reasons.append("no reports: completion unproven")
    for report in reports:
        rel = "%s/%s" % (name, report.relative_to(task_dir).as_posix())
        token = status_token(report)
        if token not in TERMINAL_ANY:
            reasons.append("non-terminal report: %s (%r)" % (report.name, token))
            continue
        if token not in PASSING_TERMINAL:
            reasons.append("terminal report not passing: %s (%s)" % (report.name, token))
            continue
        ack = acks.get(rel)
        if ack is None:
            reasons.append("unacked report: %s" % report.name)
            continue
        if ack.get("sha256") != sha256(report):
            reasons.append("report changed since ack: %s" % report.name)
    for branch in task_branches(task_dir):
        if branch_unmerged(repo, branch):
            reasons.append("unmerged branch: %s" % branch)
    if reasons:
        row["reasons"] = reasons
    else:
        row["status"] = "RETIRE"
    return row


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="Retire merged KOS task directories (dry-run by default)")
    parser.add_argument("--kos-root", type=Path,
                        default=Path(os.environ.get("KOS_HOME",
                                    str(Path.home() / ".kos-work")))
                             / os.environ.get("KOS_PROJECT", "Universe-Keyboard"))
    parser.add_argument("--repo", type=Path,
                        default=Path(__file__).resolve().parents[2])
    parser.add_argument("--apply", action="store_true",
                        help="actually remove eligible task directories")
    parser.add_argument("--task", action="append", default=[],
                        help="limit to specific task ids (repeatable)")
    parser.add_argument("--current-task",
                        default=os.environ.get("KOS_TASK_ID", ""),
                        help="task id that must never be retired")
    parser.add_argument("--json", action="store_true", dest="as_json",
                        help="machine-readable output")
    args = parser.parse_args(argv)

    kos_root = args.kos_root.expanduser()
    if not kos_root.is_dir():
        print("STOPPED: kos root is not a directory: %s" % kos_root,
              file=sys.stderr)
        return 2
    if kos_root.is_symlink():
        print("STOPPED: kos root is a symlink: %s" % kos_root, file=sys.stderr)
        return 2

    acks = load_acks(kos_root)
    busy = board_busy_tasks(kos_root)
    rows = []

    def protected(name):
        return (name.startswith("_") or name.startswith(".")
                or name in PROTECTED_NAMES)

    for task_dir in sorted(kos_root.iterdir()):
        name = task_dir.name
        if task_dir.is_symlink() or not task_dir.is_dir():
            continue  # never a retirement candidate; silently skipped
        if protected(name) and name not in args.task:
            # Protected/system directories are not task rows at all. Only an
            # explicit --task request surfaces one, and the guard in
            # evaluate() then keeps it with the reason printed.
            continue
        rows.append(evaluate(task_dir, acks, busy, args.current_task, args.repo))

    removed = []
    for row in rows:
        if row["status"] == "RETIRE" and args.apply:
            task_dir = kos_root / row["task"]
            # Re-assert the guards' invariants right before the deletion:
            # a real directory (never a symlink) inside the real root.
            if task_dir.is_symlink() or not task_dir.is_dir():
                row["status"] = "KEEP"
                row["reasons"] = ["vanished or replaced before deletion"]
                continue
            shutil.rmtree(task_dir)
            removed.append(row["task"])

    if args.as_json:
        print(json.dumps({"apply": args.apply, "tasks": rows,
                          "removed": removed}, ensure_ascii=False, indent=1))
        return 0
    for row in rows:
        if row["status"] == "RETIRE":
            print("RETIRE %s%s" % (row["task"],
                                   "" if args.apply else " (dry run)"))
        else:
            print("KEEP   %s" % row["task"])
            for reason in row.get("reasons", []):
                print("       - %s" % reason)
    print("removed: %d" % len(removed))
    return 0


if __name__ == "__main__":
    sys.exit(main())
