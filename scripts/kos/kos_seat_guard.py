#!/usr/bin/env python3
"""KOS-DISPATCH-GUARD-TOOLIZE-001: dispatch entry-point seat guard.

问题账 pm-block-issued-on-full-department-recurrence（PM-LOG/problems-ledger.md
最新条目 2026-11-30 08:58）：PM 生成 5 行派发块时不检查目标部门空席数，部门满
时 Human 无法粘贴块，反复发生。本模块在两个派发入口前置同一份席位守卫：

- ``kos_handoff.py dispatch``（授权生成）；
- ``kos_current.py dispatch``（登记）。

职责与口径（冻结包要求）：
  1. FREE 判定完全复用 scripts/kos/kos-seat-preflight.py（importlib 装载，
     不复制 FREE 定义/状态机）；
  2. 部门零空闲：拒绝（exit 2），报出部门名与逐席位占用明细；除非调用方
     传 --force 显式覆盖（输出 forced=true）；
  3. 空闲数 < 同部门请求数：警告但放行（PM 可能预登记排队），警告写明
     free=N requested=M；
  4. 待转达（pending/待转达）席位与 preflight 同侧，归 OCCUPIED。

角色文本无法归一到部门池（如个人名、组合角色）时跳过守卫——生成入口的
角色合法性由 O207 部门池归一负责，登记入口保持既有行为。

席位状态源（KOS 根）解析顺序：``KOS_HOME`` > ``KOS_ROSTER`` 所在 KOS 根
（测试隔离用）> 缺省 ``~/.kos-work/Universe-Keyboard``。找不到状态源
kos-board.py（CI/隔离环境）时打印 NOTE 并放行：状态源不可用不是「部门满」，
不在本守卫拒绝（kos-seat-preflight.py 的 exit 3 语义保持在其自身入口）。
"""
from __future__ import annotations

import importlib.util
import os
import re
import sys

DEFAULT_SEATS_HOME = os.path.expanduser("~/.kos-work/Universe-Keyboard")

_PREFLIGHT_MODULE = None


def resolve_pool_key(text: str) -> "str | None":
    """把角色/部门文本归一到部门池键，无法归一返回 None。

    与 kos_handoff._pool_key / kos-board ROLE_ALIASES 的池域一致
    （preflight/quality/publish/code/doc/arch）。这里按「英文词头 /
    中文词素」匹配：``Maya（Quality Reviewer）`` 之类个人组合不命中
    （quality 不在词头），``Quality 部门``、``Executor（代码）``、
    ``架构 / 设计`` 命中。刻意不复用 kos_handoff._pool_key——本模块被
    kos_current.py（不经 kos_handoff）复用，保持单向依赖。
    """
    norm = re.sub(r"\s+", "", (text or "").strip()).lower()
    if not norm:
        return None
    if norm.startswith(("preflight", "precheck")) or "预检" in norm:
        return "preflight"
    if norm.startswith("quality") or "质量" in norm or "质检" in norm:
        return "quality"
    if norm.startswith("publish") or "发布" in norm:
        return "publish"
    if "代码" in norm or norm.startswith(("code", "impl")):
        return "code"
    if "文档" in norm or norm.startswith(("doc", "docs", "merge", "release")):
        return "doc"
    if norm.startswith(("arch", "design")) or "架构" in norm or "设计" in norm:
        return "arch"
    return None


def seats_home() -> str:
    """Resolve the KOS root that holds tools/kos-board.py and KOS-ROLES-001."""
    home = os.environ.get("KOS_HOME")
    if home:
        return home
    roster = os.environ.get("KOS_ROSTER")
    if roster:
        norm = os.path.normpath(roster)
        parts = norm.split(os.sep)
        if "KOS-ROLES-001" in parts:
            return os.sep.join(parts[: parts.index("KOS-ROLES-001")]) or os.sep
        # 测试夹具花名册（非 KOS-ROLES-001 布局）：以其所在目录为 KOS 根，
        # 使守卫不落到机器真实台账上。
        return os.path.dirname(norm) or "."
    return DEFAULT_SEATS_HOME


def load_seat_preflight():
    """importlib-load the sibling kos-seat-preflight.py (FREE 判定唯一来源)."""
    global _PREFLIGHT_MODULE
    if _PREFLIGHT_MODULE is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "kos-seat-preflight.py")
        if not os.path.isfile(path):
            return None
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location("kos_seat_guard_preflight", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        _PREFLIGHT_MODULE = module
    return _PREFLIGHT_MODULE


def seat_snapshot(role_text: str) -> "dict | None":
    """部门席位快照；返回 None 表示守卫跳过（无法归一 / 状态源不可用）。

    快照字段：pool_key、department（preflight 归一后的部门名）、workers
    （逐席位，FREE 判定来自 kos-seat-preflight.seat_state）、free、total。
    """
    key = resolve_pool_key(role_text)
    if not key:
        return None
    preflight = load_seat_preflight()
    if preflight is None:
        return None
    home = seats_home()
    board_tool = os.path.join(home, "tools", "kos-board.py")
    if not os.path.isfile(board_tool):
        print("# NOTE: 席位守卫跳过（状态源不可用：找不到 %s）" % board_tool,
              file=sys.stderr)
        return None
    saved = os.environ.get("KOS_HOME")
    try:
        os.environ["KOS_HOME"] = home
        try:
            kb = preflight.load_kos_board()
        except SystemExit:
            return None
    finally:
        if saved is None:
            os.environ.pop("KOS_HOME", None)
        else:
            os.environ["KOS_HOME"] = saved
    roles_dir = os.path.join(kb.HOME, "KOS-ROLES-001")
    target_role, members, _alias_used = preflight.department_members(kb, roles_dir, key)
    workers = []
    for name, role in members:
        free, badge, task, queue_task, pending = preflight.seat_state(kb, roles_dir, name)
        workers.append({
            "name": name, "role": role, "free": bool(free), "pending": bool(pending),
            "badge": badge, "task": task, "queue_task": queue_task,
        })
    return {
        "pool_key": key,
        "department": target_role,
        "workers": workers,
        "free": sum(1 for w in workers if w["free"]),
        "total": len(workers),
    }


def check_dispatch_seats(role_text: str, requested: int = 1, force: bool = False,
                         stream=None) -> tuple[bool, int, bool]:
    """派发入口席位守卫。返回 (放行?, exit_code, 是否 forced 覆盖)。

    stream 缺省 stderr；stdout 由调用方保留给派发块本体，守卫一切输出
    （拒绝原因 / forced 标记 / free-requested 警告）走 stderr。
    """
    stream = stream if stream is not None else sys.stderr
    snapshot = seat_snapshot(role_text)
    if snapshot is None:
        return True, 0, False
    department = snapshot["department"] or snapshot["pool_key"]
    if snapshot["free"] < 1 or snapshot["total"] == 0:
        if force:
            print("forced=true（部门 %s 无空闲席位 FREE=%d/%d，--force 显式覆盖派发）"
                  % (department, snapshot["free"], snapshot["total"]), file=stream)
            return True, 0, True
        print("STOPPED: 部门 %s 无空闲席位（FREE=%d/%d），拒绝派发："
              % (department, snapshot["free"], snapshot["total"]), file=stream)
        for w in snapshot["workers"]:
            if w["free"]:
                continue
            reasons = load_seat_preflight().occupancy_reasons(
                w["badge"], w["task"], w["queue_task"], w["pending"])
            print("  %s  %s  OCCUPIED  %s" % (w["name"], w["role"], "；".join(reasons)),
                  file=stream)
        if snapshot["total"] == 0:
            print("  （部门池无席位成员：%s）" % department, file=stream)
        print("如确需覆盖请加 --force（显式覆盖将被记录 forced=true）", file=stream)
        return False, 2, False
    if snapshot["free"] < requested:
        print("警告：部门 %s 空闲席位数不足（free=%d requested=%d），已放行"
              "（PM 可能预登记排队）" % (department, snapshot["free"], requested),
              file=stream)
        return True, 0, False
    return True, 0, False
