"""Identify task-owned Xcode DerivedData using recorded workspace ownership."""

from pathlib import Path
import os
import plistlib
import shutil
import time


def _within(path, root):
    return path == root or root in path.parents


def _inspect(directory, kos_root, task_worktree, main_checkout, active_seconds):
    row = {"dir": str(directory), "workspace_path": None, "owner": None,
           "owner_exists": None, "bytes": 0, "decision": "KEEP", "reason": ""}
    try:
        if _within(directory.resolve(), (kos_root / "_cache").resolve()):
            row["reason"] = "shared build cache"
            return row
        if directory.is_symlink() or not directory.is_dir():
            row["reason"] = "not a real directory"
            return row
        with (directory / "info.plist").open("rb") as stream:
            workspace = plistlib.load(stream).get("WorkspacePath")
        if not isinstance(workspace, str) or not workspace:
            raise ValueError("missing WorkspacePath")
        owner = Path(workspace).parent.resolve()
        row.update(workspace_path=workspace, owner=str(owner), owner_exists=owner.exists())
        if owner == main_checkout or not _within(owner, kos_root):
            row["reason"] = "owner is main checkout or outside KOS root"
            return row
        if not _within(owner, task_worktree):
            row["reason"] = "owner belongs to another task"
            return row
        if owner.exists():
            row["reason"] = "owner still exists"
            return row
        newest = directory.stat().st_mtime
        for root, dirs, files in os.walk(directory, followlinks=False, onerror=lambda e: (_ for _ in ()).throw(e)):
            for name in dirs + files:
                child = Path(root) / name
                stat = child.lstat()
                newest = max(newest, stat.st_mtime)
                if child.is_symlink():
                    row["reason"] = "symlink in DerivedData"
                    return row
                if child.is_file():
                    row["bytes"] += stat.st_size
        if newest > time.time() - active_seconds:
            row["reason"] = "recent activity"
            return row
        row.update(decision="PRUNE", reason="orphaned task workspace")
    except (OSError, ValueError, TypeError, plistlib.InvalidFileException):
        row.update(decision="UNKNOWN", reason="unreadable workspace metadata")
    return row


def collect_derived_data(root, repo_name, kos_root, task_worktree, main_checkout,
                         active_minutes, apply, action):
    """Return candidate rows; action(row, callable) persists each attempted removal."""
    root = Path(root)
    kos_root = Path(kos_root).resolve()
    task_worktree = Path(task_worktree).resolve()
    main_checkout = Path(main_checkout).resolve()
    rows = []
    if not root.exists():
        return rows
    for directory in sorted(root.glob(repo_name.replace(" ", "_") + "-*")):
        row = _inspect(directory, kos_root, task_worktree, main_checkout, active_minutes * 60)
        rows.append(row)
        if apply and row["decision"] == "PRUNE":
            try:
                stat = directory.lstat()
                identity = (stat.st_dev, stat.st_ino, directory.resolve(strict=True))
            except OSError:
                row.update(decision="KEEP", reason="unreadable directory identity")
                continue

            def remove_checked():
                try:
                    stat = directory.lstat()
                    current_identity = (stat.st_dev, stat.st_ino, directory.resolve(strict=True))
                    current = _inspect(directory, kos_root, task_worktree, main_checkout, active_minutes * 60)
                    if (current_identity != identity or current["decision"] != "PRUNE"
                            or current["workspace_path"] != row["workspace_path"]
                            or current["owner"] != row["owner"]):
                        raise ValueError("directory identity, ownership or freshness changed")
                except Exception as exc:
                    row.update(decision="KEEP", reason=str(exc))
                    raise RuntimeError("DerivedData reinspection failed: %s" % exc) from exc
                shutil.rmtree(directory)

            action(row, remove_checked)
    return rows
