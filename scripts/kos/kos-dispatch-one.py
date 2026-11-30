#!/usr/bin/env python3
"""KOS-DISPATCH-ONE-COMMAND-001: single-command dispatch orchestrator.

将 PM 每次派发必须手动执行的五个步骤合成一条命令：
  1. 写入（或校验已存在的）包文件
  2. 渲染带实测 SHA-256 的派发块（先出块，后注册，避免残缺目录）
  3. 写 params.txt（SHA-256 实测）
  4. 写 authorization receipt
  5. 注册 CURRENT.json（经 kos_current.py dispatch）
  6. 落盘 dispatch-block.txt 并打印块

Fail-closed：任何步骤失败 → 非零退出 + 打印失败步骤名 + 回滚本次派发
创建的全部文件，任务目录不留半写状态。绝不打印未实测的哈希。

REV2 修订（对应 KOS-DISPATCH-ONE-COMMAND-001-QC 六条阻断项）：
  * 本次派发实际创建的文件由 `_Rollback` 逐一登记，任一步失败即逆序撤销；
    本次运行**改写**的既有文件先存快照再恢复——因此失败的重复派发不会
    删掉已在册的 params/authorization/块，也不会留下指向已删文件的
    CURRENT.json。
  * 块渲染前移到注册 CURRENT 之前：渲染失败时目录里只有已被回滚的包副本，
    不会出现「看起来已派发完」的目录。
  * `--task` 必须等于任务目录名，否则在**任何写操作之前**拒绝
    （step=task_dir_mismatch）。
  * live 写授权按子进程传环境（`--allow-live` + 目标目录确在 live root 之
    下才给 kos_current.py 设 KOS_ALLOW_LIVE_WRITE=1），绝不全局 export，
    也不继承会话级开关。

设计选择：独立脚本而非给 kos-block.sh 加 --one-shot，因为 bash 的异常
处理和原子清理不如 Python 干净；kos_handoff.py 的 dispatch 只打印块不
写文件；kos_current.py 是状态机不是编排器。Python 包装层能复用全部
三个组件而保持单一职责。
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
    """对文件实测 SHA-256，绝不手抄。"""
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _fail(step: str, msg: str) -> int:
    """统一失败输出：非零退出 + 步骤名 + 原因。"""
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
    """步骤 1：校验包文件存在。若 packet_path 指向 task_dir 内则就地使用；
    否则拷入 task_dir/instructions/ 并返回目标路径。"""
    src = Path(packet_path)
    if not src.is_file():
        raise FileNotFoundError(f"packet not found: {packet_path}")
    # 如果包文件已在 task_dir 内，直接使用（不复制、不覆盖）
    try:
        src.resolve().relative_to(task_dir.resolve())
    except ValueError:
        pass
    else:
        return src
    # 拷入 instructions/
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
    """步骤 3：写 params.txt，SHA-256 实测。"""
    params = task_dir / "params.txt"
    pkg_sha = _sha256(packet_path)
    lines = [
        "参数文件（由 kos-dispatch-one.py 生成；SHA-256 均为生成时对文件实测）",
        f"- package_path: {packet_path}（SHA-256 {pkg_sha}）",
    ]
    tx.track_write(params)
    params.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return params


def _write_auth(task_dir: Path, auth_text: str, tx: _Rollback) -> Path:
    """步骤 4：写 authorization receipt。"""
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
    """步骤 5：调用 kos_current.py dispatch 注册 CURRENT.json。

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
    """步骤 2：复用 kos_handoff.format_dispatch_block 生成派发块。
    SHA-256 由本函数实测，不手抄。"""
    sys.path.insert(0, str(SCRIPT_DIR))
    import kos_handoff  # noqa: E402
    packet_sha = _sha256(packet_path)
    return kos_handoff.format_dispatch_block(
        task_id, role, str(packet_path.resolve()), packet_sha)


def _write_block_file(task_dir: Path, block: str, tx: _Rollback) -> Path:
    """步骤 6：落盘 dispatch-block.txt。"""
    block_path = task_dir / "dispatch-block.txt"
    tx.track_write(block_path)
    block_path.write_text(block + "\n", encoding="utf-8")
    return block_path


def run_dispatch(args) -> int:
    """主流程：按序执行，任一步失败即回滚到本次运行前的状态（fail-closed）。"""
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

    # 打印块到 stdout
    print(block)
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="KOS-DISPATCH-ONE-COMMAND-001: single-command dispatch orchestrator")
    parser.add_argument("--task", required=True, help="任务 ID")
    parser.add_argument("--department", required=True,
                        help="部门池名（如 Executor（代码）部门）")
    parser.add_argument("--packet", required=True, help="包文件路径")
    parser.add_argument("--authorization", required=True,
                        help="授权文本（如「授权，直接执行」）")
    parser.add_argument("--task-dir", required=True, help="任务目录路径")
    parser.add_argument("--updated-by", required=True, help="操作者署名")
    parser.add_argument("--active-step", default="code-r1",
                        help="当前步骤标识")
    parser.add_argument("--expect-rev", type=int, default=0,
                        help="期望的 CURRENT.json revision（默认 0=新建）")
    parser.add_argument("--force", action="store_true",
                        help="强制覆盖已存在的包文件 / 跳过 seat guard")
    parser.add_argument("--allow-live", action="store_true", default=False,
                        help="允许写入 live KOS 根目录下的任务目录"
                             "（仅对该目录的子进程授权，非全局开关）")
    return run_dispatch(parser.parse_args(argv))


if __name__ == "__main__":
    sys.exit(main())
