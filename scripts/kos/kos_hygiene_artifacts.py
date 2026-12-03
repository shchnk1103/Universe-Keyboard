"""Conservative L2 artifact cleanup; caller owns authorization and durable receipt.

Call cleanup(task_dir, protected_segments, record, dry_run=True).  ``record``
receives a dict and must synchronously persist and fsync it, raising on failure.
The caller must establish merge proof and complete L1 before calling this module.
"""
from __future__ import annotations

import hashlib
import os
from pathlib import Path
import stat
import subprocess


class ScanError(Exception):
    pass


def _git(path, *args):
    try:
        return subprocess.run(["git", "-C", os.fspath(path), *args],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              check=False, env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"})
    except OSError as exc:
        raise ScanError(str(exc)) from exc


def _identity(path):
    s = path.lstat()
    return (s.st_dev, s.st_ino, s.st_mode, s.st_size, s.st_mtime_ns)


def _within(path, root):
    return path == root or root in path.parents


def _protected(name, segments):
    return name in segments or name == "evidence" or name.startswith("evidence-")


def _scan(root, segments):
    """Discover repositories without following links, then snapshot their indexes."""
    repos = set()
    probe = _git(root, "rev-parse", "--show-toplevel")
    if probe.returncode == 0:
        try:
            repos.add(Path(os.fsdecode(probe.stdout.rstrip(b'\n'))).resolve(strict=True))
        except (OSError, ValueError) as exc:
            raise ScanError(f"invalid repository root: {exc}") from exc
    elif b"not a git repository" not in probe.stderr.lower():
        raise ScanError(f"repository discovery failed: {os.fsdecode(probe.stderr)}")

    entries = {}
    queue = [root]
    while queue:
        directory = queue.pop(0)
        try:
            children = sorted(os.scandir(directory), key=lambda e: e.name)
            for entry in children:
                p = Path(entry.path)
                ident = _identity(p)
                entries[p] = ident
                if stat.S_ISLNK(ident[2]) or _protected(entry.name, segments):
                    continue
                if stat.S_ISDIR(ident[2]):
                    if not _within(p.resolve(strict=True), root):
                        continue
                    marker = p / ".git"
                    if os.path.lexists(marker):
                        result = _git(p, "rev-parse", "--show-toplevel")
                        if result.returncode:
                            raise ScanError(f"indeterminate repository: {p}: {os.fsdecode(result.stderr)}")
                        repo = Path(os.fsdecode(result.stdout.rstrip(b'\n'))).resolve(strict=True)
                        if repo != p:
                            raise ScanError(f"ambiguous repository root: {p}")
                        repos.add(repo)
                    queue.append(p)
        except (OSError, ValueError) as exc:
            raise ScanError(f"cannot enumerate {directory}: {exc}") from exc

    tracked = set()
    indexes = {}
    for repo in sorted(repos):
        intersect = root if _within(root, repo) else repo
        relative = os.path.relpath(intersect, repo)
        result = _git(repo, "ls-files", "-z", "--", ":(literal)" + relative)
        if result.returncode or (result.stdout and not result.stdout.endswith(b'\0')):
            raise ScanError(f"git index failed: {repo}: {os.fsdecode(result.stderr)}")
        index_path = _git(repo, "rev-parse", "--git-path", "index")
        if index_path.returncode or not index_path.stdout.endswith(b'\n'):
            raise ScanError(f"cannot locate index: {repo}")
        index = Path(os.fsdecode(index_path.stdout.rstrip(b'\n')))
        if not index.is_absolute():
            index = repo / index
        try:
            digest = hashlib.sha256(index.read_bytes()).digest() if index.exists() else None
        except OSError as exc:
            raise ScanError(f"cannot read index: {repo}: {exc}") from exc
        indexes[repo] = (result.stdout, digest)
        for raw in result.stdout.split(b'\0'):
            if not raw:
                continue
            rel = Path(os.fsdecode(raw))
            if rel.is_absolute() or '..' in rel.parts:
                raise ScanError(f"invalid index path in {repo}")
            p = repo / rel
            if _within(p, root):
                tracked.add(p)
    return entries, indexes, tracked


def _advisories(root, segments, log_threshold_bytes, evidence_cap_bytes):
    """Inspect protected content read-only, never following symbolic links."""
    rows = []

    def walk(directory, protected=False):
        total = 0
        try:
            with os.scandir(directory) as iterator:
                children = sorted(iterator, key=lambda entry: entry.name)
            for entry in children:
                path = Path(entry.path)
                info = path.lstat()
                if stat.S_ISLNK(info.st_mode):
                    continue
                is_protected = protected or _protected(entry.name, segments)
                evidence = entry.name == "evidence" or entry.name.startswith("evidence-")
                size = 0
                if stat.S_ISDIR(info.st_mode):
                    size = walk(path, is_protected)
                elif stat.S_ISREG(info.st_mode):
                    size = info.st_size
                    if is_protected and size > log_threshold_bytes:
                        rows.append({"path": str(path), "bytes": size, "decision": "ADVISORY", "reason": "oversize file in protected directory"})
                total += size
                if evidence and size > evidence_cap_bytes:
                    rows.append({"path": str(path), "bytes": size, "decision": "ADVISORY", "reason": "evidence exceeds cap"})
                if entry.name.endswith(".xcresult") and path.relative_to(root).parts[0] != "scratch":
                    rows.append({"path": str(path), "bytes": size, "decision": "ADVISORY", "reason": "xcresult outside scratch"})
        except OSError as exc:
            raise ScanError(f"advisory enumeration failed: {directory}: {exc}") from exc
        return total

    walk(root)
    return rows


def cleanup(task_dir, protected_segments, record, *, dry_run=True, log_threshold_bytes=20 * 1024 * 1024, evidence_cap_bytes=200 * 1024 * 1024, action=None):
    """Return receipt rows; fail closed on uncertainty, callback failure or deletion error.

    The receipt callback is called with phase=intent before each mutation and
    phase=outcome afterwards.  Dry runs never invoke it. Paths in rows are strings.
    """
    root = Path(os.path.abspath(task_dir))
    segments = frozenset(protected_segments) | {"packets", "reviews", ".git"}
    if not callable(record):
        raise ValueError("a durable receipt callback is required")
    if root.is_symlink() or not root.is_dir() or root.resolve() != root:
        raise ValueError("task directory must be an existing canonical non-symlink directory")
    rows = []
    try:
        entries, indexes, tracked = _scan(root, segments)
        rows.extend(_advisories(root, segments, log_threshold_bytes, evidence_cap_bytes))
    except (ScanError, OSError) as exc:
        return [{"path": str(root), "decision": "ERROR", "reason": str(exc), "bytes": 0}]

    blocked = set()
    for item in tracked:
        p = item
        while p != root and _within(p, root):
            blocked.add(p)
            p = p.parent

    tracked_parents = {p.parent for p in tracked if p.parent != root}
    selected = {}
    for p, ident in entries.items():
        parts = p.relative_to(root).parts
        if (any(_protected(part, segments) for part in parts)
                or (parts[0] != "scratch" and any(part.endswith(".xcresult") for part in parts))
                or stat.S_ISLNK(ident[2])):
            continue
        if p in tracked or any(parent in tracked_parents for parent in p.parents if parent != root):
            continue
        if not _within(p.resolve(), root):
            continue
        scratch = parts[0] == "scratch"
        build = any(i < 3 and (name in {".build", "build", "DerivedData", "ModuleCache.noindex"}
                    or name.startswith("DerivedData-") or name.endswith("-derived"))
                    for i, name in enumerate(parts))
        large_log = (stat.S_ISREG(ident[2]) and p.suffix.lower() in
                     {".log", ".raw", ".trace", ".profraw", ".xcactivitylog"}
                     and ident[3] > log_threshold_bytes)
        if (scratch or build or large_log) and not (stat.S_ISREG(ident[2]) and p.suffix.lower() == ".md"):
            if stat.S_ISDIR(ident[2]) or stat.S_ISREG(ident[2]):
                selected[p] = ident

    retained = set(blocked)
    for p in sorted(selected, key=lambda x: (-len(x.parts), str(x))):
        ident = selected[p]
        if p in blocked:
            rows.append({"path": str(p), "decision": "KEEP", "reason": "tracked descendant", "bytes": 0})
            continue
        if stat.S_ISDIR(ident[2]):
            # A directory is removable only if every child is itself removable.
            try:
                if any(child not in selected or child in retained for child in p.iterdir()):
                    retained.add(p)
                    rows.append({"path": str(p), "decision": "KEEP", "reason": "retained child", "bytes": 0})
                    continue
            except OSError as exc:
                rows.append({"path": str(p), "decision": "ERROR", "reason": str(exc), "bytes": 0})
                break
        row = {"path": str(p), "decision": "PRUNE", "reason": "artifact", "bytes": ident[3] if stat.S_ISREG(ident[2]) else 0}
        if dry_run:
            rows.append(row)
            continue
        try:
            current, current_indexes, current_tracked = _scan(root, segments)
            if current_indexes != indexes or current_tracked != tracked:
                raise ScanError("repository or index changed")
            current_ident = current.get(p)
            # Directory timestamps change as our own children are removed.
            if current_ident is None or (current_ident[:3] != ident[:3] if stat.S_ISDIR(ident[2]) else current_ident != ident):
                raise ScanError("path identity changed")
            for ancestor in p.parents:
                if ancestor == root:
                    break
                if ancestor not in entries or ancestor not in current or entries[ancestor][:3] != current[ancestor][:3]:
                    raise ScanError("ancestor identity changed")
            def operation():
                # The receipt callback can take time; recheck after its intent fsync.
                latest, latest_indexes, latest_tracked = _scan(root, segments)
                latest_ident = latest.get(p)
                if latest_indexes != indexes or latest_tracked != tracked or latest_ident is None:
                    raise ScanError("repository or path changed after intent")
                if (latest_ident[:3] != ident[:3] if stat.S_ISDIR(ident[2]) else latest_ident != ident):
                    raise ScanError("path identity changed after intent")
                for ancestor in p.parents:
                    if ancestor == root:
                        break
                    if ancestor not in latest or entries[ancestor][:3] != latest[ancestor][:3]:
                        raise ScanError("ancestor identity changed after intent")
                if stat.S_ISDIR(ident[2]):
                    p.rmdir()
                else:
                    p.unlink()

            if action is not None:
                action(row.copy(), operation)
            else:
                record({**row, "phase": "intent"})
                try:
                    operation()
                except (OSError, ScanError) as exc:
                    record({**row, "phase": "outcome", "decision": "ERROR", "reason": str(exc)})
                    raise
                record({**row, "phase": "outcome"})
            rows.append(row)
        except (ScanError, OSError) as exc:
            rows.append({"path": str(p), "decision": "ERROR", "reason": str(exc), "bytes": 0})
            break
    return rows


def collect_artifacts(task, log_threshold_mb, evidence_cap_mb, apply, action, *, protected_segments):
    """L2 API. action(row, operation) must fsync intent and outcome."""
    rows = cleanup(task, protected_segments, lambda row: None, dry_run=not apply,
                   log_threshold_bytes=log_threshold_mb * 1024 * 1024,
                   evidence_cap_bytes=evidence_cap_mb * 1024 * 1024, action=action)
    errors = [row for row in rows if row["decision"] == "ERROR"]
    if errors:
        raise RuntimeError(f"artifact cleanup failed at {errors[0]['path']}: {errors[0]['reason']}")
    return rows
