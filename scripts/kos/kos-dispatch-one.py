#!/usr/bin/env python3
"""KOS-DISPATCH-ONE-COMMAND-001: single-command dispatch orchestrator.

Collapses the manual steps every PM dispatch used to run by hand into one
command:
  1. Write (or verify an existing) packet file
  2. Render the dispatch block with a measured SHA-256 (block first, then
     registration, so a failed run cannot leave a half-dispatched dir)
  3. Write params.txt (SHA-256 measured, never copied by hand)
  4. Write the authorization receipt
  5. Register CURRENT.json (through kos_current.py dispatch)
  6. Persist dispatch-block.txt and print the block

Fail-closed: any failing step exits non-zero, names the failed step, and
rolls back every file this dispatch created, so the task dir never keeps a
half-written state. A hash that was not measured is never printed.

REV2 revision (addresses the six blocking findings of
KOS-DISPATCH-ONE-COMMAND-001-QC):
  * `_Rollback` records each file this run actually created and undoes them
    in reverse order on any failure; pre-existing files that this run
    overwrites are snapshotted first and restored afterwards, so a failed
    re-dispatch neither deletes registered params/authorization/block files
    nor leaves a CURRENT.json pointing at deleted files.
  * Block rendering moves ahead of CURRENT registration: when rendering
    fails, the directory holds only packet copies that were rolled back,
    never a directory that merely looks dispatched.
  * `--task` must equal the task directory name, otherwise the run refuses
    BEFORE any write (step=task_dir_mismatch).
  * live-write authorization is granted per child process (`--allow-live`
    plus a target under the live root sets KOS_ALLOW_LIVE_WRITE=1 for that
    kos_current.py call only); it is never exported globally and never
    inherited from the ambient session.

Design choice: a standalone script instead of adding --one-shot to
kos-block.sh, because bash exception handling and atomic cleanup are not as
clean as Python's; kos_handoff.py's dispatch only prints a block and writes
no files; kos_current.py is a state machine, not an orchestrator. A Python
wrapper reuses all three components and keeps a single responsibility.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
LIVE_ROOT_ENV = "KOS_WORK_ROOT"
LIVE_ROOT_DEFAULT = "~/.kos-work/Universe-Keyboard"
LIVE_WRITE_FLAG = "KOS_ALLOW_LIVE_WRITE"


def _sha256(path) -> str:
    """Measure the file's SHA-256 for real; never copy a hash by hand."""
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _fail(step: str, msg: str) -> int:
    """Uniform failure output: non-zero exit, step name, and reason."""
    print(f"STOPPED: step={step}: {msg}", file=sys.stderr)
    return 1


def _live_root() -> str:
    """Real path of the live KOS work root (same resolution as kos_current.py)."""
    configured = (os.environ.get(LIVE_ROOT_ENV)
                  or os.path.expanduser(LIVE_ROOT_DEFAULT))
    return os.path.realpath(configured)


def _is_under_live_root(task_dir) -> bool:
    """True when the task dir really lives under the live/shared KOS root.

    Symlinks are resolved first so a link cannot smuggle a scratch path into
    the live tree (or the reverse).
    """
    real_dir = os.path.realpath(str(task_dir))
    live_root = _live_root()
    return real_dir == live_root or real_dir.startswith(live_root + os.sep)


class _Rollback:
    """Undo log for one dispatch run.

    Only artifacts this run creates are removed; files that already existed
    are snapshotted before being overwritten and restored afterwards. That
    distinction is what keeps an aborted re-dispatch from destroying the
    CURRENT.json already on record: its params/authorization hashes would
    otherwise point at deleted files.
    """

    def __init__(self, task_dir: Path) -> None:
        self.task_dir = task_dir
        self._created_files: list = []
        self._created_dirs: list = []
        self._prior_content: list = []

    def track_dir(self, path: Path) -> None:
        """Create a directory tree, recording the levels this run introduced."""
        missing = []
        cursor = path
        while not cursor.exists():
            missing.append(cursor)
            if cursor.parent == cursor:
                break
            cursor = cursor.parent
        for directory in reversed(missing):
            directory.mkdir(parents=True, exist_ok=True)
            self._created_dirs.append(directory)

    def track_write(self, path: Path) -> Path:
        """Register an imminent write: snapshot it, or mark it as ours."""
        if path.exists():
            self._prior_content.append((path, path.read_bytes()))
        else:
            self._created_files.append(path)
        return path

    def track_lock(self) -> None:
        """kos_current.py creates .CURRENT.lock; claim it only if we create it."""
        lock = self.task_dir / ".CURRENT.lock"
        if not lock.exists():
            self._created_files.append(lock)

    def rollback(self) -> None:
        """Undo in reverse order; best-effort so one failure cannot leak the rest."""
        for path in reversed(self._created_files):
            try:
                path.unlink()
            except OSError:
                pass
        for path, data in reversed(self._prior_content):
            try:
                path.write_bytes(data)
            except OSError:
                pass
        for directory in reversed(self._created_dirs):
            try:
                directory.rmdir()  # only succeeds when empty: a real residue guard
            except OSError:
                pass


def _write_packet(task_dir: Path, packet_path: str, force: bool,
                  tx: _Rollback) -> Path:
    """Step 1: verify the packet exists. When packet_path already points inside
    task_dir it is used in place; otherwise it is copied into
    task_dir/instructions/ and the target path is returned."""
    src = Path(packet_path)
    if not src.is_file():
        raise FileNotFoundError(f"packet not found: {packet_path}")
    # Packet already inside task_dir: use it as-is (no copy, no overwrite).
    try:
        src.resolve().relative_to(task_dir.resolve())
    except ValueError:
        pass
    else:
        return src
    # Copy into instructions/.
    dest = task_dir / "instructions" / src.name
    tx.track_dir(dest.parent)
    if dest.exists() and not force:
        raise FileExistsError(
            f"packet already exists at {dest}; use --force to overwrite")
    tx.track_write(dest)
    if dest.exists() and force:
        dest.unlink()
    shutil.copy2(src, dest)
    return dest


def _write_params(task_dir: Path, packet_path: Path, tx: _Rollback) -> Path:
    """Step 3: write params.txt with a measured SHA-256."""
    params = task_dir / "params.txt"
    pkg_sha = _sha256(packet_path)
    lines = [
        "params file generated by kos-dispatch-one.py; every SHA-256 below"
        " was measured at generation time",
        f"- package_path: {packet_path} (SHA-256 {pkg_sha})",
    ]
    tx.track_write(params)
    params.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return params


def _write_auth(task_dir: Path, auth_text: str, tx: _Rollback) -> Path:
    """Step 4: write the authorization receipt."""
    if not auth_text or not auth_text.strip():
        raise ValueError("authorization text is empty")
    auth = task_dir / "authorization.txt"
    tx.track_write(auth)
    auth.write_text(auth_text.strip() + "\n", encoding="utf-8")
    return auth


def _register_current(task_dir: Path, task_id: str, active_step: str,
                      role: str, packet_path: Path, params_path: Path,
                      auth_path: Path, updated_by: str,
                      expect_rev: int, force: bool, allow_live: bool) -> dict:
    """Step 5: register CURRENT.json through kos_current.py dispatch.

    The live-write authorization is handed to the child process only, and
    only when --allow-live was given AND the target really sits under the
    live root. A session-wide KOS_ALLOW_LIVE_WRITE=1 is deliberately dropped
    so this tool, not the ambient environment, decides per directory.
    """
    args = [
        sys.executable, "-I", "-B",
        str(SCRIPT_DIR / "kos_current.py"),
        "dispatch",
        "--task-dir", str(task_dir),
        "--task-id", task_id,
        "--active-step", active_step,
        "--role", role,
        "--package-path", str(packet_path),
        "--params-path", str(params_path),
        "--authorization-path", str(auth_path),
        "--updated-by", updated_by,
        "--expect-rev", str(expect_rev),
    ]
    if force:
        args.append("--force")
    child_env = dict(os.environ)
    child_env.pop(LIVE_WRITE_FLAG, None)
    if allow_live and _is_under_live_root(task_dir):
        child_env[LIVE_WRITE_FLAG] = "1"
    result = subprocess.run(args, capture_output=True, text=True,
                            env=child_env)
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        hint = ""
        if not allow_live and _is_under_live_root(task_dir):
            hint = (" (task dir is under the live KOS root; pass --allow-live "
                    "to authorize this directory)")
        raise RuntimeError(
            f"kos_current.py dispatch failed (exit {result.returncode}): "
            f"{detail}{hint}")
    return json.loads(result.stdout)


def _generate_block(task_id: str, role: str, packet_path: Path) -> str:
    """Step 2: reuse kos_handoff.format_dispatch_block to render the block.
    The SHA-256 is measured here, never copied by hand."""
    sys.path.insert(0, str(SCRIPT_DIR))
    import kos_handoff  # noqa: E402
    packet_sha = _sha256(packet_path)
    return kos_handoff.format_dispatch_block(
        task_id, role, str(packet_path.resolve()), packet_sha)


def _write_block_file(task_dir: Path, block: str, tx: _Rollback) -> Path:
    """Step 6: persist dispatch-block.txt."""
    block_path = task_dir / "dispatch-block.txt"
    tx.track_write(block_path)
    block_path.write_text(block + "\n", encoding="utf-8")
    return block_path


def run_dispatch(args) -> int:
    """Main flow: run the steps in order; any failure rolls back to the state
    from before this run (fail-closed)."""
    task_dir = Path(args.task_dir)
    # A CURRENT.json whose task_id disagrees with its directory name is
    # unverifiable, so refuse before the first write of any kind.
    if task_dir.name != args.task:
        return _fail(
            "task_dir_mismatch",
            f"--task {args.task} does not match task dir name "
            f"{task_dir.name!r}")

    allow_live = bool(getattr(args, "allow_live", False))
    tx = _Rollback(task_dir)
    # One exit point for every failure: the step name is carried by the
    # current value of `step`, and the rollback log undoes what this run did.
    step = "prepare_task_dir"
    try:
        tx.track_dir(task_dir)

        step = "write_packet"
        packet_path = _write_packet(task_dir, args.packet, args.force, tx)

        # Rendered before registration: a renderer failure must not leave a
        # directory that already looks dispatched.
        step = "generate_block"
        block = _generate_block(args.task, args.department, packet_path)

        step = "write_params"
        params_path = _write_params(task_dir, packet_path, tx)

        step = "write_auth"
        auth_path = _write_auth(task_dir, args.authorization, tx)

        step = "register_current"
        tx.track_write(task_dir / "CURRENT.json")
        tx.track_lock()
        _register_current(
            task_dir, args.task, args.active_step, args.department,
            packet_path, params_path, auth_path,
            args.updated_by, args.expect_rev, args.force, allow_live)

        step = "write_block"
        _write_block_file(task_dir, block, tx)
    except Exception as exc:  # noqa: BLE001 - fail-closed: report and undo
        tx.rollback()
        return _fail(step, str(exc))

    # Print the block to stdout.
    print(block)
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="KOS-DISPATCH-ONE-COMMAND-001: single-command dispatch orchestrator")
    parser.add_argument("--task", required=True, help="task ID")
    parser.add_argument(
        "--department", required=True,
        help="ROSTER member-table role, e.g. Executor（代码） or Quality;"
             " a department-pool label with the 部门 suffix is refused by"
             " kos_roles.py validate --allow-member")
    parser.add_argument("--packet", required=True, help="packet file path")
    parser.add_argument("--authorization", required=True,
                        help="authorization text, exactly as given in the"
                             " dispatch block")
    parser.add_argument("--task-dir", required=True,
                        help="task directory path")
    parser.add_argument("--updated-by", required=True,
                        help="operator signature")
    parser.add_argument("--active-step", default="code-r1",
                        help="current step identifier")
    parser.add_argument("--expect-rev", type=int, default=0,
                        help="expected CURRENT.json revision"
                             " (default 0 = new task)")
    parser.add_argument("--force", action="store_true",
                        help="overwrite an existing packet file / skip the"
                             " seat guard")
    parser.add_argument("--allow-live", action="store_true", default=False,
                        help="allow writing to a task dir under the live KOS"
                             " root (authorizes that directory for the child"
                             " process only; not a global switch)")
    return run_dispatch(parser.parse_args(argv))


if __name__ == "__main__":
    sys.exit(main())
