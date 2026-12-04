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

Design: a thin orchestrator instead of flags on ``freeze.py`` because
freeze's stdout contract (hash + its own block) is already used elsewhere;
and ``kos_handoff.py``'s dispatch semantics stay untouched -- this tool
shells out to it exactly as the PM would.
"""
from __future__ import annotations

import argparse
import hashlib
import os
import subprocess
import sys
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


def _write_artifacts(task_dir: Path, step: str, block: str, packet: Path,
                     measured: str, overwrite: bool) -> tuple:
    """Persist the block and params; params first, block last as the marker."""
    packets = task_dir / "packets"
    block_path = packets / f"{step}.block.txt"
    params_path = packets / f"{step}.params.txt"
    if (block_path.exists() or params_path.exists()) and not overwrite:
        raise FileExistsError(
            f"{block_path} already exists; pass --overwrite to replace")
    packets.mkdir(parents=True, exist_ok=True)
    params = (
        "参数文件（由 kos-freeze-dispatch.py 生成；SHA-256 均为生成时对文件实测）\n"
        f"- package_path: {packet.resolve()}（SHA-256 {measured}）\n"
    )
    params_path.write_text(params, encoding="utf-8")
    block_path.write_text(block + "\n", encoding="utf-8")
    return block_path, params_path


class _StepFailed(Exception):
    """A child tool failed; carries the step name for the STOPPED line."""

    def __init__(self, step: str, msg: str) -> None:
        super().__init__(msg)
        self.step = step


def run(args) -> int:
    """Run freeze -> lint -> dispatch -> persist, failing closed at each step."""
    out = Path(args.out)
    created_out = not out.exists()
    step = "freeze"
    try:
        # freeze.py writes with open(...,"x") and does not create directories.
        out.parent.mkdir(parents=True, exist_ok=True)

        # 1. Freeze: resolves placeholders and enforces freeze.py's own lint.
        result = _run(_freeze_cmd(args))
        if result.returncode != 0:
            raise _StepFailed(step, _step_output(result))
        if not out.is_file():
            raise _StepFailed(step, f"freeze reported success but {out} is missing")
        measured = _sha256(out)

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
        block_path, params_path = _write_artifacts(
            Path(args.task_dir), args.step, block, out, measured, args.overwrite)
    except _StepFailed as exc:
        if created_out:
            try:
                out.unlink()
            except OSError:
                pass
        return _fail(exc.step, str(exc))
    except Exception as exc:  # noqa: BLE001 - fail closed, then roll back
        if created_out:
            try:
                out.unlink()
            except OSError:
                pass
        return _fail(step, str(exc))

    print(block)
    print(f"persisted: {block_path}", file=sys.stderr)
    print(f"persisted: {params_path}", file=sys.stderr)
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
