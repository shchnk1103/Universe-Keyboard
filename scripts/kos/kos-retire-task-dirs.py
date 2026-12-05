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


IDLE_BOARD_STATE = "空闲"


def board_occupied_tasks(kos_root: Path):
    """Task ids whose board row is not idle, or ``None`` when the board is unreadable.

    Only an explicit 空闲 row is free. 待转达, 工作中, 已预占 and any other
    unrecognised status still occupy the seat, so they must block retirement.
    A missing or unreadable board returns ``None`` (fail closed): the caller
    keeps every candidate instead of assuming no task is active.
    """
    board = kos_root / "KOS-ROLES-001" / "BOARD.md"
    if not board.is_file():
        return None
    try:
        lines = board.read_text(encoding="utf-8").splitlines()
    except OSError:
        return None
    occupied = set()
    for line in lines:
        if not line.lstrip().startswith("|"):
            continue
        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
        if len(cells) < 3:
            continue
        status = cells[1]
        if status and status != IDLE_BOARD_STATE:
            occupied.add(cells[2])
    return occupied


def task_branches(task_dir: Path):
    """``(branch names, error)`` for this task; ``error`` keeps the task.

    Missing or malformed branch metadata is never read as "no branch": the
    caller must keep the directory when anything is unprovable.
    """
    current = task_dir / "CURRENT.json"
    if not current.is_file():
        return [], "branch metadata missing: CURRENT.json absent"
    try:
        payload = json.loads(current.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return [], "branch metadata unparseable: CURRENT.json is not valid JSON"
    if not isinstance(payload, dict):
        return [], "branch metadata malformed: CURRENT.json is not an object"
    names = []
    for key in ("branch", "branches"):
        value = payload.get(key)
        if isinstance(value, str):
            if value.strip():
                names.append(value.strip())
        elif isinstance(value, list):
            for item in value:
                if not isinstance(item, str) or not item.strip():
                    return [], "branch metadata malformed: non-string entry in %s" % key
                names.append(item.strip())
        elif value is not None:
            return [], "branch metadata malformed: %s is not a string or list" % key
    if not names:
        return [], "branch metadata missing: no branch field in CURRENT.json"
    return names, None


GIT_OK = 0
GIT_ABSENT = 1
GIT_ERROR = 2


def branch_state(repo: Path, branch: str):
    """``(state, detail)`` for one branch: merged, unmerged, absent or error."""
    git_dir = subprocess.run(["git", "-C", str(repo), "rev-parse", "--git-dir"],
                             capture_output=True, text=True)
    if git_dir.returncode != GIT_OK:
        return GIT_ERROR, "git query failed: not a usable repository"
    exists = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "--verify", "--quiet",
         "refs/heads/" + branch],
        capture_output=True, text=True)
    if exists.returncode == GIT_ABSENT:
        return GIT_ABSENT, "no local branch"
    if exists.returncode != GIT_OK:
        return GIT_ERROR, "git query failed while resolving the branch"
    ancestor = subprocess.run(
        ["git", "-C", str(repo), "merge-base", "--is-ancestor",
         "refs/heads/" + branch, "origin/main"],
        capture_output=True, text=True)
    if ancestor.returncode == 0:
        return GIT_OK, "merged"
    if ancestor.returncode == 1:
        return GIT_OK, "unmerged"
    return GIT_ERROR, "git query failed while checking merge state"


def evaluate(task_dir: Path, acks: dict, occupied, current_task: str,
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
    if occupied is None:
        reasons.append("board state unavailable: cannot prove the task is idle")
    elif name in occupied:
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
    branches, branch_error = task_branches(task_dir)
    if branch_error:
        reasons.append(branch_error)
    for branch in branches:
        state, detail = branch_state(repo, branch)
        if state == GIT_ERROR:
            reasons.append("branch state unprovable: %s (%s)" % (branch, detail))
        elif state == GIT_OK and detail == "unmerged":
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
    occupied = board_occupied_tasks(kos_root)
    rows = []

    def protected(name):
        return (name.startswith("_") or name.startswith(".")
                or name in PROTECTED_NAMES)

    selected = set(args.task)
    for task_dir in sorted(kos_root.iterdir()):
        name = task_dir.name
        # --task limits the evaluated set: unselected directories are never
        # read, never evaluated and (below) never deleted.
        if selected and name not in selected:
            continue
        if task_dir.is_symlink() or not task_dir.is_dir():
            continue  # never a retirement candidate; silently skipped
        if protected(name) and name not in selected:
            # Protected/system directories are not task rows at all. Only an
            # explicit --task request surfaces one, and the guard in
            # evaluate() then keeps it with the reason printed.
            continue
        rows.append(evaluate(task_dir, acks, occupied, args.current_task, args.repo))

    removed = []
    for row in rows:
        # Defense in depth: deletion is limited to the selected set as well.
        if selected and row["task"] not in selected:
            continue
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
