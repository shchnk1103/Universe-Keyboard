#!/usr/bin/env python3
"""kos-objectives.py — KOS-OBJECTIVES-001 "objectives 全绿才判胜"

用法：
    python3 kos-objectives.py check --task <TASK-ID> [--task-dir <dir>]
                                     [--json] [--missing-ok]

退出码：
    0  全绿（或未声明 objectives 且调用方传了 --missing-ok）
    1  有任意一条失败（含坏 JSON / 超时 / 未允许命令）
    2  未声明 objectives（objectives.json 不存在，默认退出码）

脱敏规则：所有绝对路径（以 / 开头的 token）一律替换成 <path>，
防止把本机环境信息泄漏到输出中。

三类断言：
    {"id": "o1", "type": "cmd",        "cmd": "python3 -m pytest …"}
    {"id": "o2", "type": "file_exists","path": "instructions/objectives.json"}
    {"id": "o3", "type": "sha256",     "path": "instructions/objectives.json",
                                        "expect": "<hex>"}

cmd allowlist（生产）：以下前缀允许运行；其余全部 command-not-allowed。
测试时可设 KOS_OBJECTIVES_TEST_CMD_ALLOW=1 额外放行 "python3 -c " 形式。
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import hashlib
from pathlib import Path
from typing import Any, Dict, List, Tuple

# ── 允许运行的命令前缀（生产 allowlist） ──────────────────────────────────────
# 只匹配命令字符串的开头；追加 "python3 -c " 通过 TEST_CMD_ALLOW 环境变量。
_CMD_ALLOW_PREFIXES: Tuple[str, ...] = (
    "python3 -m pytest",
    "python3 -m unittest",
    "python3 scripts/",
    "swift test",
    "xcodebuild test",
    "make ",
    "bash scripts/",
)

_DEFAULT_TIMEOUT = 60  # 秒


def _redact(text: str) -> str:
    """把所有绝对路径 token（以 / 开头的连续非空格字符串）替换成 <path>。"""
    return re.sub(r"(?<!\S)/[^\s]+", "<path>", text)


def _cmd_allowed(cmd: str) -> bool:
    """检查命令字符串是否在允许集合内。"""
    # 测试专用豁免：KOS_OBJECTIVES_TEST_CMD_ALLOW=1 时额外放行 "python3 -c "
    if os.environ.get("KOS_OBJECTIVES_TEST_CMD_ALLOW") == "1":
        if cmd.startswith("python3 -c "):
            return True
    for prefix in _CMD_ALLOW_PREFIXES:
        if cmd.startswith(prefix):
            return True
    return False


def _run_objective(obj: Dict[str, Any], task_dir: Path
                   ) -> Dict[str, Any]:
    """
    执行单条 objective，返回结果 dict：
        {"id": ..., "ok": bool, "reason": str, "detail": str}

    reason 枚举（失败时）：
        nonzero-exit      命令正常退出但 rc != 0
        timeout-exceeded  命令超时被杀
        missing-file      file_exists / sha256 的目标文件不存在
        mismatch          sha256 实际值与预期不符
        bad-declaration   objective 结构不合法（缺字段等）
        command-not-allowed  cmd 不在 allowlist 内
        error             其它执行异常
    """
    oid = obj.get("id", "?")
    otype = obj.get("type")
    # 规范类型名是 test_passes（设计稿 §3.2）；cmd 作为等价别名保留，
    # 方便手写声明时少打字。
    if otype == "cmd":
        otype = "test_passes"

    # ── cmd / test_passes 类断言 ────────────────────────────────────────────
    if otype == "test_passes":
        cmd = obj.get("cmd")
        if not cmd or not isinstance(cmd, str):
            return {"id": oid, "ok": False, "reason": "bad-declaration",
                    "detail": "cmd 字段缺失或类型错误"}
        if not _cmd_allowed(cmd):
            return {"id": oid, "ok": False, "reason": "command-not-allowed",
                    "detail": f"cmd 不在 allowlist: {_redact(cmd[:60])}"}
        timeout_sec = obj.get("timeout_sec", _DEFAULT_TIMEOUT)
        try:
            result = subprocess.run(
                cmd, shell=True, capture_output=True, text=True,
                timeout=timeout_sec,
            )
        except subprocess.TimeoutExpired:
            return {"id": oid, "ok": False, "reason": "timeout-exceeded",
                    "detail": f"超出 {timeout_sec}s"}
        except Exception as exc:  # noqa: BLE001
            return {"id": oid, "ok": False, "reason": "error",
                    "detail": _redact(str(exc))}
        if result.returncode != 0:
            # 仅输出最后 3 行，并脱敏绝对路径
            tail_lines = (result.stdout + result.stderr).strip().splitlines()
            tail = _redact("\n".join(tail_lines[-3:])) if tail_lines else ""
            return {"id": oid, "ok": False, "reason": "nonzero-exit",
                    "detail": f"exit={result.returncode} tail: {tail}"}
        return {"id": oid, "ok": True, "reason": "ok", "detail": ""}

    # ── file_exists 类断言 ───────────────────────────────────────────────────
    if otype == "file_exists":
        rel = obj.get("path")
        if not rel or not isinstance(rel, str):
            return {"id": oid, "ok": False, "reason": "bad-declaration",
                    "detail": "path 字段缺失或类型错误"}
        target = task_dir / rel
        if obj.get("file_contains") is not None:
            # 可选 file_contains 子断言
            needle = obj["file_contains"]
            if not target.is_file():
                return {"id": oid, "ok": False, "reason": "missing-file",
                        "detail": f"<path>/{rel} 不存在"}
            try:
                content = target.read_text(encoding="utf-8", errors="replace")
            except OSError as exc:
                return {"id": oid, "ok": False, "reason": "error",
                        "detail": _redact(str(exc))}
            if needle not in content:
                return {"id": oid, "ok": False, "reason": "mismatch",
                        "detail": f"文件存在但不含期望字符串"}
            return {"id": oid, "ok": True, "reason": "ok", "detail": ""}
        # 普通 file_exists
        if not target.is_file():
            return {"id": oid, "ok": False, "reason": "missing-file",
                    "detail": f"<path>/{rel} 不存在"}
        return {"id": oid, "ok": True, "reason": "ok", "detail": ""}

    # ── sha256 类断言 ────────────────────────────────────────────────────────
    if otype == "sha256":
        rel = obj.get("path")
        expect = obj.get("expect")
        if not rel or not isinstance(rel, str):
            return {"id": oid, "ok": False, "reason": "bad-declaration",
                    "detail": "path 字段缺失"}
        if not expect or not isinstance(expect, str):
            return {"id": oid, "ok": False, "reason": "bad-declaration",
                    "detail": "expect 字段缺失或类型错误"}
        target = task_dir / rel
        if not target.is_file():
            return {"id": oid, "ok": False, "reason": "missing-file",
                    "detail": f"<path>/{rel} 不存在"}
        try:
            actual = hashlib.sha256(target.read_bytes()).hexdigest()
        except OSError as exc:
            return {"id": oid, "ok": False, "reason": "error",
                    "detail": _redact(str(exc))}
        if actual != expect:
            return {"id": oid, "ok": False, "reason": "mismatch",
                    "detail": f"expect={expect[:16]}… actual={actual[:16]}…"}
        return {"id": oid, "ok": True, "reason": "ok", "detail": ""}

    # ── 未知类型 ─────────────────────────────────────────────────────────────
    return {"id": oid, "ok": False, "reason": "bad-declaration",
            "detail": f"未知 objective type: {otype!r}"}


def check(task_id: str, task_dir: Path, as_json: bool = False,
          missing_ok: bool = False) -> int:
    """
    核心逻辑：加载 objectives.json，逐条执行，汇总并输出结果。

    返回值即退出码（0 / 1 / 2）。
    """
    obj_file = task_dir / "instructions" / "objectives.json"

    # ── 未声明 objectives ────────────────────────────────────────────────────
    if not obj_file.is_file():
        msg = f"未声明 objectives（{task_id}/instructions/objectives.json 不存在）"
        if as_json:
            print(json.dumps({"status": "MISSING", "message": msg}))
        else:
            print(msg)
        return 0 if missing_ok else 2

    # ── 加载 JSON ────────────────────────────────────────────────────────────
    try:
        raw = obj_file.read_text(encoding="utf-8")
        data = json.loads(raw)
    except Exception as exc:  # noqa: BLE001
        msg = f"bad-declaration: objectives.json 解析失败 — {_redact(str(exc))}"
        if as_json:
            print(json.dumps({"status": "FAIL", "error": msg}))
        else:
            print(msg)
        return 1

    if not isinstance(data, dict) or not isinstance(data.get("objectives"), list):
        msg = "bad-declaration: objectives.json 格式错误（缺 'objectives' 数组）"
        if as_json:
            print(json.dumps({"status": "FAIL", "error": msg}))
        else:
            print(msg)
        return 1

    objectives: List[Dict[str, Any]] = data["objectives"]
    total = len(objectives)
    results: List[Dict[str, Any]] = []

    # ── 逐条执行 ─────────────────────────────────────────────────────────────
    for obj in objectives:
        if not isinstance(obj, dict):
            results.append({"id": "?", "ok": False, "reason": "bad-declaration",
                             "detail": "objective 条目必须是对象"})
            continue
        r = _run_objective(obj, task_dir)
        results.append(r)

    green = sum(1 for r in results if r["ok"])
    all_green = (green == total)

    # ── 输出 ─────────────────────────────────────────────────────────────────
    if as_json:
        payload = {
            "status": "ALL GREEN" if all_green else "FAIL",
            "green": green,
            "total": total,
            "objectives": [
                {
                    "id": r["id"],
                    "ok": r["ok"],
                    "reason": r["reason"],
                    "detail": r["detail"],
                }
                for r in results
            ],
        }
        print(json.dumps(payload, ensure_ascii=False))
    else:
        for r in results:
            status_tag = "OK  " if r["ok"] else "FAIL"
            detail = f" — {r['detail']}" if r["detail"] else ""
            reason_tag = "" if r["ok"] else f" [{r['reason']}]"
            print(f"  {status_tag} {r['id']}{reason_tag}{detail}")
        if all_green:
            print(f"OBJECTIVES: ALL GREEN ({total}/{total})")
        else:
            print(f"OBJECTIVES: {green}/{total} GREEN")

    return 0 if all_green else 1


def _build_parser():
    import argparse
    p = argparse.ArgumentParser(
        prog="kos-objectives.py",
        description="KOS-OBJECTIVES-001 — objectives 全绿才判胜",
    )
    sub = p.add_subparsers(dest="cmd")

    chk = sub.add_parser("check", help="检查指定任务的 objectives")
    chk.add_argument("--task", required=True, metavar="TASK-ID",
                     help="任务 ID（用于定位默认 task-dir）")
    chk.add_argument("--task-dir", default=None, metavar="DIR",
                     help="任务根目录（覆盖默认 KOS_WORK_DIR/<TASK-ID>）")
    chk.add_argument("--json", dest="as_json", action="store_true",
                     help="机器可读 JSON 输出")
    chk.add_argument("--missing-ok", dest="missing_ok", action="store_true",
                     help="未声明 objectives 时退出码 0（供旧包放行用）")

    # 设计稿 §3.3 的接口草案写作 `kos-objectives.py run <TASK-ID> [--json]`。
    # 任务包建议 `check --task <id>`。两者都支持，run 只是别名。
    run_p = sub.add_parser("run", help="check 的别名（设计稿 §3.3 草案接口）")
    run_p.add_argument("task", metavar="TASK-ID", help="任务 ID")
    run_p.add_argument("--task-dir", default=None, metavar="DIR",
                       help="任务根目录（覆盖默认 KOS_WORK_DIR/<TASK-ID>）")
    run_p.add_argument("--json", dest="as_json", action="store_true",
                       help="机器可读 JSON 输出")
    run_p.add_argument("--missing-ok", dest="missing_ok", action="store_true",
                       help="未声明 objectives 时退出码 0（供旧包放行用）")
    return p


def main() -> int:
    p = _build_parser()
    args = p.parse_args()

    if args.cmd in ("check", "run"):
        task_id: str = args.task
        if args.task_dir:
            task_dir = Path(args.task_dir)
        else:
            # 默认从 KOS_WORK_DIR 或 ~/.kos-work/Universe-Keyboard/ 推断
            work_dir = os.environ.get(
                "KOS_WORK_DIR",
                os.path.expanduser("~/.kos-work/Universe-Keyboard"),
            )
            task_dir = Path(work_dir) / task_id
        return check(task_id, task_dir, as_json=args.as_json,
                     missing_ok=args.missing_ok)

    p.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
