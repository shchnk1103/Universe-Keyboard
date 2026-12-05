#!/usr/bin/env python3
"""KOS-DISPATCH-NO-MANUAL-HASH-001: freeze -> lint -> dispatch in one command.

Before this tool the PM froze a packet with ``freeze.py``, ran
``kos-pkg-lint.py``, then typed the packet's SHA-256 into a
``kos_handoff.py dispatch`` call.  Copying a hash by hand is the one step
that produced wrong hashes.  This entry removes it:

  1. freeze   -- run ``freeze.py`` to resolve placeholders and write the
                 frozen packet;
  2. lint     -- run ``kos-pkg-lint.py`` on the frozen packet; any error
                 aborts BEFORE a block is rendered;
  3. dispatch -- call ``kos_handoff.py dispatch`` (the authoritative
                 renderer, including the badge-first footer and the seat
                 guard) for the frozen packet;
  4. persist  -- write ``<task-dir>/packets/<step>.block.txt`` and
                 ``<task-dir>/packets/<step>.params.txt``.

The SHA-256 is measured from the frozen file with ``hashlib`` after freeze
writes it.  There is no ``--sha256`` argument: a hash cannot be supplied,
only measured.  The emitted block is re-checked against the measured value,
so a renderer that printed a different hash fails closed.

packets/ filename convention (matches the existing task dirs):
  packets/<step>.block.txt   -- the 5-line block + mandatory badge footer
  packets/<step>.params.txt  -- package path and the measured SHA-256

Fail-closed: any failing step prints ``STOPPED: step=<name>: ...``, exits
non-zero, and leaves no ``packets/`` artifacts.  A frozen packet created by
this run is removed again on failure, so the same command can be retried.

Concurrency and late failures (quality-r2 B3-B5):

  * one task-dir lock (an ``flock`` on ``--task-dir`` itself) is held across
    the existence check, freeze, publication and rollback, so two runs that
    share a task directory cannot interleave;
  * rollback unlinks only the packet this invocation created, pinned to its
    device and inode, so a losing run never deletes a published packet;
  * the prior ``.params.txt`` backup lives beside the artifacts instead of in
    the auto-deleted staging directory, and a failed restore reports both the
    initiating publish error and the restore error;
  * a staging-cleanup error raised after both artifacts are committed is a
    warning, not a rollback: a committed publication stays whole.

Design: a thin orchestrator instead of flags on ``freeze.py`` because
freeze's stdout contract (hash + its own block) is already used elsewhere;
and ``kos_handoff.py``'s dispatch semantics stay untouched -- this tool
shells out to it exactly as the PM would.
"""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent


def _sha256(path) -> str:
    """Measure the file's SHA-256; never copy a hash by hand."""
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _fail(step: str, msg: str) -> int:
    """Uniform failure output: non-zero exit, step name, reason."""
    detail = (msg or "").strip()
    print(f"STOPPED: step={step}: {detail}", file=sys.stderr)
    return 1


def _run(cmd) -> subprocess.CompletedProcess:
    """Run a child tool without bytecode side effects."""
    env = dict(os.environ)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run(cmd, capture_output=True, text=True, env=env)


def _step_output(result: subprocess.CompletedProcess) -> str:
    return (result.stdout or "") + (result.stderr or "")


def _freeze_cmd(args) -> list:
    cmd = [
        sys.executable, "-I", "-B", str(args.freeze_tool),
        args.draft, args.out,
        "--title", args.title,
        "--role", args.role,
    ]
    if args.forbid:
        cmd += ["--forbid", *args.forbid]
    if args.requires_commit:
        cmd.append("--requires-commit")
    if args.readonly:
        cmd.append("--readonly")
    if args.identity:
        cmd += ["--identity", args.identity]
    return cmd


def _lint_cmd(args) -> list:
    cmd = [
        sys.executable, "-I", "-B", str(args.lint_tool),
        "--start", args.start,
    ]
    if args.prev:
        cmd += ["--prev", args.prev]
    if args.charter:
        cmd += ["--charter", args.charter]
    if args.repo_root:
        cmd += ["--repo-root", args.repo_root]
    if args.no_git_check:
        cmd.append("--no-git-check")
    cmd.append(args.out)
    return cmd


def _dispatch_cmd(args) -> list:
    cmd = [
        sys.executable, "-I", "-B", str(args.handoff_tool), "dispatch",
        "--packet", args.out,
        "--role", args.role,
        "--task-name", args.task,
    ]
    if args.department:
        cmd += ["--department", args.department]
    if args.members:
        cmd += ["--members", args.members]
    if args.requested is not None:
        cmd += ["--requested", str(args.requested)]
    if args.force_seats:
        cmd.append("--force")
    return cmd


def _block_parts(block: str):
    """Split the rendered block into (first-five-lines, remainder)."""
    lines = block.splitlines()
    return lines[:5], lines[5:]


def _check_block(block: str, task: str, packet: Path, measured: str) -> str:
    """Fail closed when the block's measured identity does not match ours."""
    core, _footer = _block_parts(block)
    if len(core) < 5:
        raise ValueError(f"dispatch block has {len(core)} core lines, expected 5")
    if core[0] != f"任务：{task}":
        raise ValueError(f"block task line mismatch: {core[0]!r}")
    if core[2] != f"包路径：{packet.resolve()}":
        raise ValueError(f"block packet path mismatch: {core[2]!r}")
    if core[3] != f"SHA-256：{measured}":
        raise ValueError(
            f"block SHA line {core[3]!r} does not match measured {measured}")
    if core[4] != "授权，直接执行":
        raise ValueError(f"block authorization line mismatch: {core[4]!r}")
    return block


def _artifact_paths(packets: Path, step: str) -> tuple[Path, Path]:
    return packets / f"{step}.block.txt", packets / f"{step}.params.txt"


def _validate_paths(packet: Path, artifacts: tuple[Path, Path]) -> None:
    resolved = packet.resolve()
    for artifact in artifacts:
        if resolved == artifact.resolve() or (
            packet.exists() and artifact.exists() and packet.samefile(artifact)
        ):
            raise ValueError(f"--out must differ from persisted artifact {artifact}")


def _acquire_task_lock(task_dir: Path) -> int:
    """Hold the task-dir lock that guards ownership of the frozen packet.

    The lock is taken before the packet's existence is read and released only
    after publication or rollback, so two runs that share a task directory
    cannot both conclude "the packet is absent" and then race freeze.  It is
    an ``flock`` on the task directory itself: no lock file is left behind,
    and ``packets/`` still does not exist after a failed run.
    """
    task_dir.mkdir(parents=True, exist_ok=True)
    fd = os.open(task_dir, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
    except OSError:
        os.close(fd)
        raise
    return fd


class _FrozenPacket:
    """The frozen packet this invocation created, pinned to device and inode.

    Rollback unlinks only through this token, so a failure can never remove a
    packet that another run published after our freeze.
    """

    def __init__(self, path: Path) -> None:
        stat = os.stat(path)
        self.path = path
        self.identity = (stat.st_dev, stat.st_ino)

    def still_ours(self) -> bool:
        try:
            stat = os.stat(self.path)
        except OSError:
            return False
        return (stat.st_dev, stat.st_ino) == self.identity

    def discard(self) -> None:
        if self.still_ours():
            try:
                self.path.unlink()
            except OSError:
                pass


def _roll_back_params(params_path: Path, backup: Path, has_prior: bool,
                      publish_error: BaseException) -> BaseException:
    """Undo the params publish; a failed restore keeps the backup and reports both.

    The backup is a hard link that lives beside the artifacts, outside the
    auto-deleted staging directory, so it survives without being copied.
    """
    if not has_prior:
        try:
            params_path.unlink()
        except OSError as exc:
            return OSError(
                f"{publish_error}; removing the newly written params also failed: {exc}")
        return publish_error
    try:
        if os.path.exists(params_path) and os.path.samefile(backup, params_path):
            # The params publish itself failed, so the prior params were never
            # replaced: drop the redundant link instead of renaming it onto
            # the file it already names (POSIX makes that a no-op).
            backup.unlink()
        else:
            os.replace(backup, params_path)
    except OSError as exc:
        return OSError(
            f"{publish_error}; restoring the prior params also failed: {exc};"
            f" prior params preserved at {backup}")
    return publish_error


def _write_artifacts(packets: Path, artifacts: tuple[Path, Path], block: str,
                     packet: Path, measured: str, overwrite: bool) -> None:
    """Stage both files, then publish params first and the block last.

    The caller holds the task lock, so the existence check, both publications
    and any rollback are atomic with respect to other runs.

    A publish failure rolls the pair back and is reported.  If the prior
    params cannot be restored, both errors are reported and the backup is
    kept.  If the staging context's cleanup raises *after* both artifacts
    were committed, the committed pair is kept and the cleanup error is a
    warning: a failure path must never delete one side of a published set.
    """
    block_path, params_path = artifacts
    packets.mkdir(parents=True, exist_ok=True)
    if not overwrite:
        for path in artifacts:
            if os.path.lexists(path):
                raise FileExistsError(f"{path} already exists; pass --overwrite to replace")
    params = (
        "参数文件（由 kos-freeze-dispatch.py 生成；SHA-256 均为生成时对文件实测）\n"
        f"- package_path: {packet.resolve()}（SHA-256 {measured}）\n"
    )
    backup = packets / f".{block_path.stem}.prior-params"
    has_prior = overwrite and os.path.lexists(params_path)
    if has_prior and os.path.lexists(backup):
        # A leftover backup means an earlier --overwrite could not restore the
        # params it replaced. It is the only copy of those bytes, so deleting it
        # here would lose them for good if this retry also failed. Refuse and
        # point at the preserved file instead.
        raise FileExistsError(
            f"a prior-params backup from an earlier failed run is preserved at {backup};"
            " restore it over the params or remove it before retrying --overwrite")
    failure = None
    published = False
    staging_name = None
    try:
        with tempfile.TemporaryDirectory(dir=packets, prefix=".dispatch-") as staging:
            # __enter__ yields the directory name; keep it for the cleanup
            # fallback below, where the context manager itself may fail.
            staging_name = staging if isinstance(staging, str) else staging.name
            staged_params = Path(staging_name) / "params"
            staged_block = Path(staging_name) / "block"
            staged_params.write_text(params, encoding="utf-8")
            staged_block.write_text(block + "\n", encoding="utf-8")
            if has_prior:
                os.link(params_path, backup, follow_symlinks=False)
            publish = os.replace if overwrite else os.link
            try:
                publish(staged_params, params_path)
                publish(staged_block, block_path)
            except OSError as exc:
                combined = _roll_back_params(params_path, backup, has_prior, exc)
                if combined is not exc:
                    failure = combined
                    raise combined from exc
                raise
            published = True
            if has_prior:
                # Both artifacts are committed; the rollback copy is spent.
                try:
                    backup.unlink()
                except OSError as exc:
                    print(f"warning: prior-params backup {backup} could not be"
                          f" removed: {exc}", file=sys.stderr)
    except BaseException as exc:
        # The staging context's cleanup runs on the way out and can raise on
        # its own. Sweep any leftover directory before classifying the error,
        # whatever the exception type: a cleanup failure should not also leave
        # an empty .dispatch-* directory behind.
        if staging_name is not None:
            shutil.rmtree(staging_name, ignore_errors=True)
        if failure is not None:
            raise failure from (None if exc is failure else exc)
        if isinstance(exc, OSError) and published:
            print(f"warning: staging cleanup failed after publication: {exc}",
                  file=sys.stderr)
            return
        raise


class _StepFailed(Exception):
    """A child tool failed; carries the step name for the STOPPED line."""

    def __init__(self, step: str, msg: str) -> None:
        super().__init__(msg)
        self.step = step


def run(args) -> int:
    """Run freeze -> lint -> dispatch -> persist, failing closed at each step."""
    out = Path(args.out)
    packets = Path(args.task_dir) / "packets"
    artifacts = _artifact_paths(packets, args.step)
    try:
        _validate_paths(out, artifacts)
    except (OSError, RuntimeError, ValueError) as exc:
        return _fail("validate_paths", str(exc))

    try:
        lock_fd = _acquire_task_lock(Path(args.task_dir))
    except OSError as exc:
        return _fail("lock", str(exc))
    try:
        return _run_locked(args, out, packets, artifacts)
    finally:
        os.close(lock_fd)


def _run_locked(args, out: Path, packets: Path, artifacts: tuple[Path, Path]) -> int:
    """The guarded run: packet ownership is decided under the task lock."""
    created = None
    step = "freeze"
    try:
        # freeze.py writes with open(...,"x") and does not create directories.
        out.parent.mkdir(parents=True, exist_ok=True)
        preexisting = out.exists()

        # 1. Freeze: resolves placeholders and enforces freeze.py's own lint.
        result = _run(_freeze_cmd(args))
        if result.returncode != 0:
            raise _StepFailed(step, _step_output(result))
        if not out.is_file():
            raise _StepFailed(step, f"freeze reported success but {out} is missing")
        measured = _sha256(out)
        if not preexisting:
            # Ownership token: rollback may only remove this exact file.
            created = _FrozenPacket(out)

        # 2. Lint the frozen packet; nothing is rendered when this fails.
        step = "lint"
        result = _run(_lint_cmd(args))
        if result.returncode != 0:
            raise _StepFailed(step, _step_output(result))

        # 3. Dispatch: the authoritative renderer, unmodified.
        step = "dispatch"
        result = _run(_dispatch_cmd(args))
        if result.returncode != 0:
            raise _StepFailed(step, _step_output(result))
        block = result.stdout.rstrip("\n")
        try:
            _check_block(block, args.task, out, measured)
        except ValueError as exc:
            raise _StepFailed("verify_block", str(exc)) from exc

        # 4. Persist under packets/<step>.{block,params}.txt.
        step = "write_packets"
        _validate_paths(out, artifacts)
        _write_artifacts(packets, artifacts, block, out, measured, args.overwrite)
    except _StepFailed as exc:
        if created is not None:
            created.discard()
        return _fail(exc.step, str(exc))
    except Exception as exc:  # noqa: BLE001 - fail closed, then roll back
        if created is not None:
            created.discard()
        return _fail(step, str(exc))

    print(block)
    for artifact in artifacts:
        print(f"persisted: {artifact}", file=sys.stderr)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="KOS-DISPATCH-NO-MANUAL-HASH-001: freeze, lint, dispatch"
                    " and persist a packet's dispatch block in one command")
    parser.add_argument("--draft", required=True, help="packet draft (with placeholders)")
    parser.add_argument("--out", required=True, help="frozen packet path to create")
    parser.add_argument("--title", required=True, help="freeze.py --title (block line 1 default)")
    parser.add_argument("--role", required=True, help="role/department, e.g. Executor（代码）")
    parser.add_argument("--task", required=True, help="task id shown on block line 1")
    parser.add_argument("--task-dir", required=True, help="task directory holding packets/")
    parser.add_argument("--step", default=None,
                        help="packets filename stem (default: --out file stem)")

    # lint passthrough (kos-pkg-lint.py contract)
    parser.add_argument("--start", required=True, help="baseline commit SHA for lint")
    parser.add_argument("--prev", default=None)
    parser.add_argument("--charter", default=None)
    parser.add_argument("--repo-root", default=None)
    parser.add_argument("--no-git-check", action="store_true")

    # freeze passthrough
    parser.add_argument("--forbid", action="append", default=[],
                        help="freeze --forbid leftover (repeatable)")
    parser.add_argument("--requires-commit", action="store_true")
    parser.add_argument("--readonly", action="store_true")
    parser.add_argument("--identity", default=None)

    # dispatch passthrough
    parser.add_argument("--department", default=None)
    parser.add_argument("--members", default=None)
    parser.add_argument("--requested", type=int, default=1)
    parser.add_argument("--force-seats", action="store_true",
                        help="forward --force to dispatch's seat guard")

    parser.add_argument("--overwrite", action="store_true",
                        help="replace existing packets/<step>.* files")
    parser.add_argument("--freeze-tool", default=str(SCRIPT_DIR / "freeze.py"))
    parser.add_argument("--lint-tool", default=str(SCRIPT_DIR / "kos-pkg-lint.py"))
    parser.add_argument("--handoff-tool", default=str(SCRIPT_DIR / "kos_handoff.py"))
    return parser


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    if args.step is None:
        args.step = Path(args.out).stem
    return run(args)


if __name__ == "__main__":
    sys.exit(main())
