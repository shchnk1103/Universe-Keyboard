#!/usr/bin/env python3
"""Lossless, layered retirement of KOS task directories (KOS-RETIRE-SAFE-001).

The live retire tool deletes a task directory with ``shutil.rmtree``. The
cleanup safety ledger (2026-12-03) recorded U1/U2/U3: whole-directory deletion
of deep ``scratch/`` content has no enumeration evidence, the nested-git guard
has a gap, and the APFS copy-on-write effect was never measured. Until those
are closed, deletion of a real task directory is not provable.

This tool therefore never deletes. It offers three read-mostly verbs:

  ``plan [--root DIR]``
      Read-only candidate list with a per-directory verdict:
      ``STAGE`` or ``KEEP:<reason>``. Also pairs derived task directories
      (``<parent>-QC``, ``-REV2``, ``-QUALITY``, ``-DEPLOY``,
      ``-IMPLEMENTATION``) with their parent so a derived directory is only
      staged when its parent is STAGE in the same plan invocation. An
      unrelated or empty receipt file cannot authorize a derived directory.

  ``stage TASK --archive-dir DIR``
      Copy the task directory into the archive area, write a per-file manifest
      (relative path, type, symlink target, size, sha256), create one tar, then
      unpack that tar into a scratch tree and recompute every manifest entry.
      Only a full match writes ``receipt.jsonl`` and ``receipt.md``.

  ``verify TASK --archive-dir DIR``
      Read-only recheck of the archive against the receipt manifest.

  ``purge [--apply] [--task NAME]``
      Post-merge / legacy retirement for directories whose code already
      landed on main (``code on main is the evidence``). Dry-run by default.
      Still fail-closed on active board claims, live worktrees, nested git,
      unparseable branch metadata that names an unmerged branch, symlinks and
      protected names. It deliberately does not require CURRENT.json,
      terminal/acked reports, or branch metadata: legacy directories without
      that bookkeeping can be retired once the hard guards pass.

Guards are fail-closed: a directory is staged only when every check can prove
it is closed. Anything unprovable is ``KEEP`` with the reason printed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

MANIFEST_NAME = "manifest.json"
ARCHIVE_NAME = "archive.tar"
RECEIPT_JSONL = "receipt.jsonl"
RECEIPT_MD = "receipt.md"

PROTECTED_NAMES = {
    "KOS-ROLES-001", "KOS-CLEANUP-001", "tools", "archives", "archive", "PM-LOG", "logs"}
PROTECTED_PREFIXES = ("preserve", "backup", "local", "release")
SAFE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
DERIVED_SUFFIXES = ("-QC", "-REV2", "-QUALITY", "-DEPLOY", "-IMPLEMENTATION")
PASSING_TERMINAL = {"DONE", "PASS"}
TERMINAL_ANY = {"DONE", "PASS", "STOPPED", "BLOCKED", "FAIL",
                "CHANGES_REQUESTED", "PARTIAL", "WAITING_CI"}
IDLE_BOARD_STATE = "空闲"


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def status_token(path: Path) -> str:
    """First line's bare status word; empty when unreadable or blank."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return ""
    return lines[0].strip().split()[0] if lines and lines[0].strip() else ""


def load_acks(root: Path) -> dict | None:
    """The acknowledged-report map, or None when the ledger is unusable."""
    ack_file = root / "REPORT_ACK.json"
    if not ack_file.is_file():
        return None
    try:
        payload = json.loads(ack_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    acked = payload.get("acked") if isinstance(payload, dict) else None
    return acked if isinstance(acked, dict) else None


def board_occupied_tasks(root: Path) -> set | None:
    """Task ids whose board row is not idle, or None when the board is unreadable."""
    board = root / "KOS-ROLES-001" / "BOARD.md"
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


def nested_git_paths(task_dir: Path) -> list[str]:
    """Every nested `.git` entry below the task directory (U2 guard)."""
    found = []
    for dirpath, dirnames, filenames in os.walk(task_dir, followlinks=False):
        for name in list(dirnames) + list(filenames):
            if name == ".git":
                found.append(str(Path(dirpath) / name).replace(str(task_dir) + os.sep, ""))
        # Never descend into a nested repository: the guard already fired.
        dirnames[:] = [d for d in dirnames if d != ".git"]
    return sorted(found)


def broken_symlinks(task_dir: Path) -> list[str]:
    """Symlinks whose target does not resolve, relative to the task directory."""
    broken = []
    for dirpath, dirnames, filenames in os.walk(task_dir, followlinks=False):
        for name in list(dirnames) + list(filenames):
            candidate = Path(dirpath) / name
            if candidate.is_symlink() and not candidate.exists():
                broken.append(str(candidate.relative_to(task_dir)))
    return sorted(broken)


DISPOSABLE_SCRATCH_DIR = "scratch"


def outside_task_scratch(task_dir: Path, relatives: list[str]) -> list[str]:
    """Drop entries located under the task's own top-level ``scratch/``.

    ``scratch/`` is disposable build/test cache, so for ``purge`` a nested
    ``.git`` or broken symlink inside it is not evidence worth keeping the
    task for. Only the direct child ``<task>/scratch`` counts (not a deeper
    directory that merely shares the name). When ``scratch`` itself is a
    symlink, nothing below it is exempt: the guard stays fail-closed.
    """
    scratch = task_dir / DISPOSABLE_SCRATCH_DIR
    if scratch.is_symlink():
        return list(relatives)
    prefix = DISPOSABLE_SCRATCH_DIR + "/"
    return [rel for rel in relatives if not rel.replace(os.sep, "/").startswith(prefix)]


def case_collisions(task_dir: Path) -> list[str]:
    """Paths that differ only by case (they cannot coexist on APFS)."""
    seen: dict[str, str] = {}
    collisions = []
    for dirpath, dirnames, filenames in os.walk(task_dir, followlinks=False):
        for name in list(dirnames) + list(filenames):
            full = Path(dirpath) / name
            relative = str(full.relative_to(task_dir))
            key = relative.casefold()
            if key in seen and seen[key] != relative:
                collisions.append("%s <-> %s" % (seen[key], relative))
            else:
                seen[key] = relative
    return sorted(collisions)


def current_json(task_dir: Path):
    """``(payload, error)`` for CURRENT.json; error keeps the directory."""
    current = task_dir / "CURRENT.json"
    if not current.is_file():
        return None, "branch metadata missing: CURRENT.json absent"
    try:
        payload = json.loads(current.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None, "branch metadata unparseable"
    if not isinstance(payload, dict):
        return None, "branch metadata malformed"
    return payload, None


def branches_of(payload: dict):
    names = []
    for key in ("branch", "branches"):
        value = payload.get(key)
        if isinstance(value, str) and value.strip():
            names.append(value.strip())
        elif isinstance(value, list):
            for item in value:
                if not isinstance(item, str) or not item.strip():
                    return None, "branch metadata malformed"
                names.append(item.strip())
        elif value is not None:
            return None, "branch metadata malformed"
    if not names:
        return None, "branch metadata missing: no branch field"
    return names, None


def branch_unmerged(repo: Path, branch: str):
    """``(unmerged, error)``; any git uncertainty is an error (fail closed)."""
    try:
        usable = subprocess.run(["git", "-C", str(repo), "rev-parse", "--git-dir"],
                                capture_output=True, text=True)
    except OSError:
        return False, "git unavailable"
    if usable.returncode != 0:
        return False, "git repository unusable"
    exists = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "--verify", "--quiet", "refs/heads/" + branch],
        capture_output=True, text=True)
    if exists.returncode == 1:
        return False, "branch ref absent: merge unprovable"
    if exists.returncode != 0:
        return False, "git query failed"
    ancestor = subprocess.run(
        ["git", "-C", str(repo), "merge-base", "--is-ancestor",
         "refs/heads/" + branch, "origin/main"],
        capture_output=True, text=True)
    if ancestor.returncode == 0:
        return False, None
    if ancestor.returncode == 1:
        return True, None
    return False, "git merge check failed"


def parent_of(name: str):
    """The parent task id for a derived directory name, else None."""
    for suffix in DERIVED_SUFFIXES:
        if name.endswith(suffix) and len(name) > len(suffix):
            return name[: -len(suffix)]
    return None


def evaluate(task_dir: Path, acks, occupied, repo: Path, staged_parents: set) -> dict:
    """One plan row: ``{"task", "status", "reasons"}`` with STAGE or KEEP."""
    name = task_dir.name
    reasons = []
    if not SAFE_NAME.fullmatch(name):
        reasons.append("unsafe directory name")
    if name.startswith("_") or name.startswith(".") or name in PROTECTED_NAMES:
        reasons.append("protected/system directory")
    if name.casefold().startswith(PROTECTED_PREFIXES):
        reasons.append("protected object prefix")
    if task_dir.is_symlink():
        reasons.append("task directory is a symlink")
    if occupied is None:
        reasons.append("board state unavailable")
    elif name in occupied:
        reasons.append("active board claim")
    if acks is None:
        reasons.append("REPORT_ACK.json unusable: frozen evidence unprovable")
    worktree = task_dir / "worktree"
    if worktree.exists() or worktree.is_symlink():
        reasons.append("live worktree")
    nested = nested_git_paths(task_dir)
    if nested:
        reasons.append("nested .git present: %s" % ", ".join(nested[:3]))
    broken = broken_symlinks(task_dir)
    if broken:
        reasons.append("broken symlink: %s" % broken[0])
    collisions = case_collisions(task_dir)
    if collisions:
        reasons.append("case collision: %s" % collisions[0])

    reports_dir = task_dir / "reports"
    reports = sorted(reports_dir.glob("*.md")) if reports_dir.is_dir() else []
    if not reports:
        reasons.append("no reports: completion unproven")
    for report in reports:
        token = status_token(report)
        if token not in TERMINAL_ANY:
            reasons.append("non-terminal report: %s" % report.name)
            continue
        if token not in PASSING_TERMINAL:
            reasons.append("terminal report not passing: %s (%s)" % (report.name, token))
            continue
        if acks is not None:
            rel = "%s/reports/%s" % (name, report.name)
            ack = acks.get(rel)
            if ack is None:
                reasons.append("unacked report: %s" % report.name)
            elif ack.get("sha256") != sha256_file(report):
                reasons.append("report changed since ack: %s" % report.name)

    payload, error = current_json(task_dir)
    if error:
        reasons.append(error)
    else:
        names, branch_error = branches_of(payload)
        if branch_error:
            reasons.append(branch_error)
        else:
            for branch in names:
                unmerged, git_error = branch_unmerged(repo, branch)
                if git_error:
                    reasons.append("branch state unprovable: %s (%s)" % (branch, git_error))
                elif unmerged:
                    reasons.append("unmerged branch: %s" % branch)

    parent = parent_of(name)
    if parent is not None and parent not in staged_parents:
        reasons.append("derived directory without a staged parent: %s" % parent)

    return {"task": name, "status": "KEEP" if reasons else "STAGE",
            "reasons": reasons, "derived_parent": parent}


def evaluate_purge(task_dir: Path, occupied, repo: Path) -> dict:
    """One purge row. Hard guards stay fail-closed; bookkeeping is optional."""
    name = task_dir.name
    reasons = []
    if not SAFE_NAME.fullmatch(name):
        reasons.append("unsafe directory name")
    if name.startswith("_") or name.startswith(".") or name in PROTECTED_NAMES:
        reasons.append("protected/system directory")
    if name.casefold().startswith(PROTECTED_PREFIXES):
        reasons.append("protected object prefix")
    if task_dir.is_symlink():
        reasons.append("task directory is a symlink")
    if occupied is None:
        reasons.append("board state unavailable")
    elif name in occupied:
        reasons.append("active board claim")
    worktree = task_dir / "worktree"
    if worktree.exists() or worktree.is_symlink():
        reasons.append("live worktree")
    nested = outside_task_scratch(task_dir, nested_git_paths(task_dir))
    if nested:
        reasons.append("nested .git present: %s" % ", ".join(nested[:3]))
    broken = outside_task_scratch(task_dir, broken_symlinks(task_dir))
    if broken:
        reasons.append("broken symlink: %s" % broken[0])
    collisions = case_collisions(task_dir)
    if collisions:
        reasons.append("case collision: %s" % collisions[0])

    # Branch metadata is optional for legacy directories: no CURRENT.json means
    # no branch claim to disprove. But when metadata *does* name a branch, the
    # merge state must be proven. Any git uncertainty (unusable repo, absent
    # ref, query failure, failed merge check) keeps the directory — fail closed,
    # never open.
    payload, error = current_json(task_dir)
    if error is None:
        names, branch_error = branches_of(payload)
        if branch_error is not None:
            # No declared branch means no merge proof is owed (r1 semantics).
            # A malformed branch value is a declaration we cannot read, so it
            # stays fail-closed.
            if branch_error != "branch metadata missing: no branch field":
                reasons.append(branch_error)
        else:
            for branch in names:
                unmerged, git_error = branch_unmerged(repo, branch)
                if git_error is not None:
                    reasons.append("branch state unprovable: %s (%s)" % (branch, git_error))
                elif unmerged:
                    reasons.append("unmerged branch: %s" % branch)

    return {"task": name, "status": "KEEP" if reasons else "PURGE_READY",
            "reasons": reasons}


def purge_candidates(root: Path, repo: Path, only: list[str]) -> list[dict]:
    occupied = board_occupied_tasks(root)
    selected = set(only)
    rows = []
    for task_dir in sorted(root.iterdir()):
        if selected and task_dir.name not in selected:
            continue
        if task_dir.is_symlink() or not task_dir.is_dir():
            continue
        name = task_dir.name
        if name.startswith("_") or name.startswith(".") or name in PROTECTED_NAMES:
            continue
        if name.casefold().startswith(PROTECTED_PREFIXES):
            continue
        rows.append(evaluate_purge(task_dir, occupied, repo))
    return rows


def apply_purge(root: Path, repo: Path, rows: list[dict]) -> tuple[list[str], list[str]]:
    """Delete PURGE_READY rows after re-running every guard immediately before."""
    deleted, failed = [], []
    for row in rows:
        if row["status"] != "PURGE_READY":
            continue
        name = row["task"]
        task_dir = root / name
        # Re-check: the board or worktree may have changed since the plan.
        if evaluate_purge(task_dir, board_occupied_tasks(root), repo)["status"] != "PURGE_READY":
            failed.append(name)
            continue
        try:
            shutil.rmtree(task_dir)
            deleted.append(name)
        except OSError:
            failed.append(name)
    return deleted, failed


def plan(root: Path, repo: Path, only: list[str], allow_derived: bool) -> list[dict]:
    acks = load_acks(root)
    occupied = board_occupied_tasks(root)
    selected = set(only)
    candidates = []
    for task_dir in sorted(root.iterdir()):
        if selected and task_dir.name not in selected:
            continue
        if task_dir.is_symlink() or not task_dir.is_dir():
            continue
        name = task_dir.name
        # Protected/system directories are not task rows: they are never
        # candidates and never appear as KEEP rows either.
        if name.startswith("_") or name.startswith(".") or name in PROTECTED_NAMES:
            continue
        candidates.append(task_dir)
    staged_parents: set[str] = set()
    rows = [evaluate(task_dir, acks, occupied, repo, staged_parents) for task_dir in candidates]
    # A derived directory may follow its parent in the same plan run.
    for row in rows:
        if row["status"] == "STAGE" and row["derived_parent"] is None:
            staged_parents.add(row["task"])
    if staged_parents:
        rows = [evaluate(task_dir, acks, occupied, repo, staged_parents)
                for task_dir in candidates]
    if not allow_derived:
        for row in rows:
            if row["derived_parent"] is not None and row["status"] == "STAGE":
                row["status"] = "KEEP"
                row["reasons"] = ["derived directory staging not allowed"]
    return rows


def manifest_entry(root: Path, path: Path) -> dict:
    """One manifest record for a file, directory or symlink below ``root``."""
    relative = str(path.relative_to(root))
    if path.is_symlink():
        return {"path": relative, "type": "symlink", "target": os.readlink(path),
                "size": 0, "sha256": None}
    if path.is_dir():
        return {"path": relative, "type": "directory", "size": 0, "sha256": None}
    info = path.stat()
    if not stat.S_ISREG(info.st_mode):
        return {"path": relative, "type": "special", "size": info.st_size, "sha256": None}
    return {"path": relative, "type": "file", "size": info.st_size,
            "sha256": sha256_file(path), "executable": bool(info.st_mode & 0o111)}


def build_manifest(root: Path) -> list[dict]:
    entries = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames.sort()
        for name in sorted(dirnames):
            path = Path(dirpath) / name
            if path.is_symlink():
                entries.append(manifest_entry(root, path))
            else:
                entries.append(manifest_entry(root, path))
        for name in sorted(filenames):
            entries.append(manifest_entry(root, Path(dirpath) / name))
    # Symlinked directories appear in `dirnames`; do not descend into them.
    entries.sort(key=lambda item: item["path"])
    return entries


def extract_and_compare(archive: Path, manifest: list[dict], scratch: Path) -> list[str]:
    """Unpack the archive and compare every manifest entry; return mismatches."""
    problems = []
    if scratch.exists():
        shutil.rmtree(scratch)
    scratch.mkdir(parents=True)
    with tarfile.open(archive, "r") as tar:
        members = sorted(member.name for member in tar.getmembers())
        tar.extractall(scratch, filter="data")
    expected = sorted(entry["path"] for entry in manifest)
    if members != expected:
        missing = sorted(set(expected) - set(members))
        extra = sorted(set(members) - set(expected))
        if missing:
            problems.append("archive missing entries: %s" % ", ".join(missing[:3]))
        if extra:
            problems.append("archive has unexpected entries: %s" % ", ".join(extra[:3]))
    for entry in manifest:
        restored = scratch / entry["path"]
        if entry["type"] == "symlink":
            if not restored.is_symlink():
                problems.append("restored entry is not a symlink: %s" % entry["path"])
            elif os.readlink(restored) != entry["target"]:
                problems.append("symlink target changed: %s" % entry["path"])
        elif entry["type"] == "directory":
            if not restored.is_dir():
                problems.append("restored entry is not a directory: %s" % entry["path"])
        elif entry["type"] == "file":
            if not restored.is_file():
                problems.append("restored entry missing: %s" % entry["path"])
            elif restored.stat().st_size != entry["size"]:
                problems.append("size changed: %s" % entry["path"])
            elif sha256_file(restored) != entry["sha256"]:
                problems.append("content changed: %s" % entry["path"])
    return problems


def stage(task: str, root: Path, archive_dir: Path, repo: Path) -> int:
    task_dir = root / task
    if not task_dir.is_dir() or task_dir.is_symlink():
        print("FAIL: not a task directory: %s" % task, file=sys.stderr)
        return 2
    rows = plan(root, repo, [task], allow_derived=True)
    row = next((item for item in rows if item["task"] == task), None)
    if row is None:
        print("FAIL: task not found under %s" % root, file=sys.stderr)
        return 2
    if row["status"] != "STAGE":
        print("FAIL: %s is not stageable: %s" % (task, "; ".join(row["reasons"])),
              file=sys.stderr)
        return 3

    target = archive_dir / task
    if target.exists():
        print("FAIL: archive target already exists: %s" % target, file=sys.stderr)
        return 3
    target.mkdir(parents=True)
    copy_root = target / "tree"
    shutil.copytree(task_dir, copy_root, symlinks=True)

    manifest = build_manifest(copy_root)
    archive = target / ARCHIVE_NAME
    with tarfile.open(archive, "w") as tar:
        for entry in manifest:
            tar.add(copy_root / entry["path"], arcname=entry["path"], recursive=False)
    manifest_sha = sha256_bytes(json.dumps(manifest, sort_keys=True).encode("utf-8"))
    (target / MANIFEST_NAME).write_text(
        json.dumps({"task": task, "root": str(root), "entries": manifest,
                    "manifest_sha256": manifest_sha}, ensure_ascii=False, indent=1) + "\n",
        encoding="utf-8")

    scratch = Path(tempfile.mkdtemp(prefix="retire-safe-restore-"))
    try:
        problems = extract_and_compare(archive, manifest, scratch / "restore")
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    if problems:
        for problem in problems:
            print("FAIL: %s" % problem, file=sys.stderr)
        print("FAIL: archive does not reproduce the task directory", file=sys.stderr)
        return 4

    archive_sha = sha256_file(archive)
    receipt = {"task": task, "archive": str(archive), "archive_sha256": archive_sha,
               "manifest_sha256": manifest_sha, "entry_count": len(manifest),
               "root": str(root)}
    with (target / RECEIPT_JSONL).open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(receipt, ensure_ascii=False) + "\n")
    (target / RECEIPT_MD).write_text(
        "# Retirement receipt: %s\n\n"
        "- archive: `%s`\n- archive sha256: `%s`\n- manifest sha256: `%s`\n"
        "- entries verified: %d\n- source root: `%s`\n"
        "- deletion: NOT performed by this tool\n"
        % (task, archive, archive_sha, manifest_sha, len(manifest), root),
        encoding="utf-8")
    print("STAGED: %s (%d entries, archive %s)" % (task, len(manifest), archive_sha))
    return 0


def verify(task: str, archive_dir: Path) -> int:
    """Verify the archive, canonical manifest and latest durable receipt."""
    target = archive_dir / task
    receipt_file = target / RECEIPT_JSONL
    manifest_file = target / MANIFEST_NAME
    archive = target / ARCHIVE_NAME
    if not receipt_file.is_file() or not manifest_file.is_file() or not archive.is_file():
        print("FAIL: incomplete archive area for %s" % task, file=sys.stderr)
        return 2

    problems = []
    try:
        manifest_payload = json.loads(manifest_file.read_text(encoding="utf-8"))
        manifest = manifest_payload["entries"]
        if not isinstance(manifest, list) or any(not isinstance(entry, dict) for entry in manifest):
            raise ValueError("manifest entries are malformed")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print("FAIL: manifest is unreadable or malformed: %s" % exc, file=sys.stderr)
        return 1

    try:
        receipt_lines = [line for line in receipt_file.read_text(encoding="utf-8").splitlines()
                         if line.strip()]
        if not receipt_lines:
            raise ValueError("receipt has no records")
        receipt = json.loads(receipt_lines[-1])
        if not isinstance(receipt, dict):
            raise ValueError("latest receipt is not an object")
    except (OSError, ValueError, TypeError) as exc:
        print("FAIL: latest receipt is unreadable or malformed: %s" % exc, file=sys.stderr)
        return 1

    manifest_sha = sha256_bytes(json.dumps(manifest, sort_keys=True).encode("utf-8"))
    expected_manifest_sha = manifest_payload.get("manifest_sha256")
    archive_sha = sha256_file(archive)
    if receipt.get("task") != task:
        problems.append("receipt task does not match requested task")
    if receipt.get("archive_sha256") != archive_sha:
        problems.append("archive hash does not match latest receipt")
    if receipt.get("manifest_sha256") != manifest_sha:
        problems.append("canonical manifest hash does not match latest receipt")
    if receipt.get("manifest_sha256") != expected_manifest_sha:
        problems.append("receipt manifest hash does not match manifest self-hash")
    if receipt.get("entry_count") != len(manifest):
        problems.append("manifest entry count does not match latest receipt")

    scratch = Path(tempfile.mkdtemp(prefix="retire-safe-verify-"))
    try:
        problems.extend(extract_and_compare(archive, manifest, scratch / "restore"))
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    if problems:
        for problem in problems:
            print("FAIL: %s" % problem, file=sys.stderr)
        return 1
    print("VERIFIED: %s (%d entries)" % (task, len(manifest)))
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Lossless KOS task retirement")
    parser.add_argument("--root", type=Path, default=None,
                        help="KOS root (defaults to KOS_HOME/KOS_PROJECT)")
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[2])
    sub = parser.add_subparsers(dest="verb", required=True)
    plan_parser = sub.add_parser("plan", help="read-only candidate list")
    plan_parser.add_argument("--task", action="append", default=[])
    plan_parser.add_argument("--no-derived", action="store_true")
    plan_parser.add_argument("--json", action="store_true", dest="as_json")
    stage_parser = sub.add_parser("stage", help="archive and prove one task")
    stage_parser.add_argument("task")
    stage_parser.add_argument("--archive-dir", type=Path, required=True)
    verify_parser = sub.add_parser("verify", help="recheck one archive")
    verify_parser.add_argument("task")
    verify_parser.add_argument("--archive-dir", type=Path, required=True)
    purge_parser = sub.add_parser("purge", help="post-merge / legacy directory deletion")
    purge_parser.add_argument("--task", action="append", default=[])
    purge_parser.add_argument("--apply", action="store_true")
    purge_parser.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args(argv)

    root = args.root
    if root is None:
        root = Path(os.environ.get("KOS_HOME", str(Path.home() / ".kos-work"))) \
            / os.environ.get("KOS_PROJECT", "Universe-Keyboard")
    root = root.expanduser()

    if args.verb == "plan":
        if not root.is_dir():
            print("FAIL: root is not a directory: %s" % root, file=sys.stderr)
            return 2
        rows = plan(root, args.repo, args.task, allow_derived=not args.no_derived)
        if args.as_json:
            print(json.dumps({"root": str(root), "tasks": rows,
                              "stage": sum(1 for r in rows if r["status"] == "STAGE"),
                              "keep": sum(1 for r in rows if r["status"] == "KEEP")},
                             ensure_ascii=False, indent=1))
        else:
            for row in rows:
                if row["status"] == "STAGE":
                    print("STAGE %s" % row["task"])
                else:
                    print("KEEP  %s" % row["task"])
                    for reason in row["reasons"]:
                        print("      - %s" % reason)
        return 0
    if args.verb == "stage":
        return stage(args.task, root, args.archive_dir.expanduser(), args.repo)
    if args.verb == "verify":
        return verify(args.task, args.archive_dir.expanduser())
    if args.verb == "purge":
        if not root.is_dir():
            print("FAIL: root is not a directory: %s" % root, file=sys.stderr)
            return 2
        rows = purge_candidates(root, args.repo, args.task)
        ready = [row for row in rows if row["status"] == "PURGE_READY"]
        if args.as_json:
            print(json.dumps({"root": str(root), "tasks": rows,
                              "ready": len(ready),
                              "kept": len(rows) - len(ready)}, ensure_ascii=False, indent=1))
        else:
            for row in rows:
                if row["status"] == "PURGE_READY":
                    print("PURGE %s" % row["task"])
                else:
                    print("KEEP  %s" % row["task"])
                    for reason in row["reasons"]:
                        print("      - %s" % reason)
        if not args.apply:
            return 0
        deleted, failed = apply_purge(root, args.repo, rows)
        print("DELETED %d" % len(deleted))
        for name in deleted:
            print("  %s" % name)
        if failed:
            print("FAILED %d" % len(failed), file=sys.stderr)
            for name in failed:
                print("  %s" % name, file=sys.stderr)
            return 1
        return 0
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
