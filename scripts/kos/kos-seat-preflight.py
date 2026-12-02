#!/usr/bin/env python3
"""KOS-SEAT-TOOLIZE-001：部门岗位预检 + 工牌提醒（只读）。

用法：
  kos-seat-preflight.py --department <pool 名> [--require-free N] [--json]
  kos-seat-preflight.py --nudge [--department <pool 名>] [--json]

Item 1 — 部门岗位预检（意见账 pm-dispatch-department-seat-preflight）：
  逐 worker 输出一行 FREE / OCCUPIED（含占用原因与任务 id），末行
  `FREE=<n>/<total>`；>=1 空闲（或 >= --require-free N）exit 0，
  部门满 exit 2。
  FREE 判定复用 kos-board.py 的状态逻辑（load / roster / _queue_owners /
  ROLE_ALIASES，经 import 复用，不复制状态机）：牌子已释放（空闲）且
  QUEUE.json 中无已登记但无 DONE/PASS 终态报告的在途任务绑定到该成员。
  牌被领（工作中）或未释放（已预占）即 OCCUPIED，即使看板文本陈旧。
  KOS-BOARD-PENDING-TOOLIZE-001：待转达席位（PM 已登记派发、工人未 claim）
  归 OCCUPIED 一侧——牌子未释放（保留给其登记任务），绝不算 free。
  KOS-BOARD-COMPAT-FIX-001：牌子字面「工作中」一律优先于待转达启发式（旧版
  遗留行——工作中、无 claim=——按工作中归 OCCUPIED，不再并入待转达）。

Item 2 — 工牌提醒通道（意见账 badge-release-stale-no-nudge-channel）：
  --nudge 检测「worker 绑定任务已存在终态报告但牌子仍未释放」，输出一条
  可直接粘贴的一行中文提醒：称呼用 worker 的看板角色名（不含个人姓名），
  附任务 id 与报告路径。只读：绝不自己释放牌子、绝不写任何 KOS 文件。

退出码：
  预检模式  0 = 空闲 >= require-free（默认 1）；2 = 部门满 / 未达阈值 / 无该部门成员
  提醒模式  0 = 无漏交卸；1 = 有 >=1 条提醒
  状态源不可用（找不到 kos-board.py）时 exit 3。

本工具自身只读：不创建/不修改 BOARD.md、QUEUE.json 或任何任务文件。
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import sys

# KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：终态首词集合改为从唯一权威源导入
# （此前本文件内联 7 元组，缺 WAITING_CI，与 kos-pm-poll.py 的 8 token
# 词表 drift）。TERMINAL_HEADS 保留为别名，保持本文件的既有引用不变。
#
# 同级模块缺失时回退到与权威源同值的内嵌副本（单文件部署场景），
# 并向 stderr 告警，绝不静默收窄或放宽终态集合。
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:
    from kos_terminal_status import TERMINAL_STATUSES
except ImportError:  # pragma: no cover - single-file deployment fallback
    import warnings
    warnings.warn(
        "kos_terminal_status.py not found next to kos-seat-preflight.py — "
        "using the embedded fallback vocabulary (same values).",
        RuntimeWarning, stacklevel=2)
    TERMINAL_STATUSES = (
        "CHANGES_REQUESTED", "WAITING_CI", "DONE", "PASS",
        "FAIL", "STOPPED", "BLOCKED", "PARTIAL",
    )

TERMINAL_HEADS = TERMINAL_STATUSES


def load_kos_board():
    """Import the machine's kos-board.py and reuse its state logic.

    sys.dont_write_bytecode keeps the import side-effect free: no __pycache__
    is ever written next to the live tool.
    """
    home = os.environ.get("KOS_HOME") or os.path.expanduser("~/.kos-work/Universe-Keyboard")
    tool = os.path.join(home, "tools", "kos-board.py")
    if not os.path.isfile(tool):
        print("kos-seat-preflight.py: 状态源不可用（找不到 %s）" % tool, file=sys.stderr)
        sys.exit(3)
    # Phase 1b turns live entries into exec forwarders.  Import semantics are
    # different: executing the forwarder would run its argv-based main block
    # instead of returning reusable state functions, so resolve the repository
    # implementation named by the forwarder before importing it.
    try:
        with open(tool, encoding="utf-8") as forwarder:
            forwarder_text = forwarder.read()
        if "os.execv(" in forwarder_text:
            marker = "TARGET = os.path.join(os.environ.get("
            start = forwarder_text.find(marker)
            if start < 0:
                raise ValueError("forwarder target declaration not found")
            line_end = forwarder_text.find("\n", start)
            if line_end < 0:
                raise ValueError("unterminated forwarder target expression")
            expression = forwarder_text[start:line_end].strip()
            if not expression.endswith(")"):
                raise ValueError("unterminated forwarder target expression")
            expression = expression[:-1].strip()
            repository = os.environ.get("UK_REPO")
            if repository is None:
                default_match = re.search(
                    r"os\.environ\.get\(\s*(['\"])UK_REPO\1\s*,\s*(['\"])(.*?)\2\s*\)",
                    expression)
                if not default_match:
                    raise ValueError("forwarder repository default not found")
                repository = default_match.group(3)
            target_match = re.search(r",\s*(?:['\"])([^'\"]*\.py)(?:['\"])\s*$", expression)
            if not target_match:
                raise ValueError("forwarder script name not found")
            resolved = os.path.join(repository, "scripts", "kos", target_match.group(1))
            if not os.path.isfile(resolved):
                raise ValueError("forwarder target not found")
            tool = resolved
    except (OSError, ValueError):
        print("kos-seat-preflight.py: 状态源不可用（forwarder 解析失败：%s）" % tool,
              file=sys.stderr)
        sys.exit(3)
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("kos_board", tool)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def resolve_department(kb, dept: str):
    """Resolve a department pool name; return (target_role, alias_used, raw).

    KOS-POOL-ALIAS-RENAME-001：别名解析与 kos-board.py pick 完全同源；额外
    做一次「字面名诚实化」——`Publish 部门` 这类带「部门」后缀的字面名剥掉
    后缀后若命中别名表，按共享池（Wendy/Sam）解析，不再静默空池。
    alias_used = 输入是别名（含剥后缀命中）而非字面池名。
    """
    raw = dept.strip()
    low = raw.lower()
    target_role = kb.ROLE_ALIASES.get(low, raw)
    if low not in kb.ROLE_ALIASES:
        stripped = re.sub(r"部门\s*$", "", low).strip()
        if stripped and stripped != low and stripped in kb.ROLE_ALIASES:
            target_role = kb.ROLE_ALIASES[stripped]
    # 别名判定：解析出的真实池名与字面输入不同（大小写不敏感）才算别名命中
    # （"Quality" 这类仅大小写差异的恒等映射不算，JSON department 保持原值）。
    alias_used = target_role.lower() != raw.lower()
    return target_role, alias_used, raw


def pool_label(target_role: str, alias_used: bool, raw: str) -> str:
    """KOS-POOL-ALIAS-RENAME-001：诚实池名标签。
    别名命中时标注真实池与别名（如 `Executor（记录/文档）部门 (publish alias)`）；
    字面池名原样返回。"""
    if alias_used:
        return "%s部门 (%s alias)" % (target_role, raw)
    return target_role


def department_members(kb, roles_dir: str, dept: str):
    """Resolve a department pool name exactly like kos-board.py pick does.

    Returns (target_role, members, alias_used) — KOS-POOL-ALIAS-RENAME-001
    起三元组；别名命中（含剥「部门」后缀命中）只做精确匹配，字面名保留
    原有关键词包含回退。"""
    target_role, alias_used, raw = resolve_department(kb, dept)
    target_kw = target_role.lower()
    members = []
    for name, role in kb.roster(roles_dir):
        same_role = target_kw == role.lower() or (
            not alias_used and target_kw in role.lower())
        if same_role:
            members.append((name, role))
    return target_role, members, alias_used


def seat_pending(kb, row) -> bool:
    """KOS-BOARD-PENDING-TOOLIZE-001：席位是否「待转达」（已登记未开工）。

    复用 kos-board.py 的判定（badge=待转达；牌子字面「工作中」按
    KOS-BOARD-COMPAT-FIX-001 一律优先，不再并入待转达）；旧版 kos-board.py
    无 _is_pending 时按 badge 字面值保守回退。
    归属决定（冻结包要求写明）：待转达席位在 OCCUPIED 一侧——FREE = 牌已释放
    且无在途任务，待转达的牌子未释放（保留给其登记任务），不算 free。
    """
    if hasattr(kb, "_is_pending"):
        return bool(kb._is_pending(row))
    badge = row[1] if len(row) > 1 and row[1] else "空闲"
    return badge == "待转达"


def seat_state(kb, roles_dir: str, name: str):
    """Return (free, badge, task, queue_task, pending) reusing kos-board state logic."""
    rows = kb.load(roles_dir)
    row = rows.get(name, [name, "空闲", "", "", ""])
    badge = row[1] if len(row) > 1 and row[1] else "空闲"
    task = row[2] if len(row) > 2 else ""
    queue_task = kb._queue_owners().get(name.lower())
    pending = seat_pending(kb, row)
    free = badge == "空闲" and not queue_task
    return free, badge, task, queue_task, pending


def occupancy_reasons(badge: str, task: str, queue_task, pending: bool = False) -> list:
    reasons = []
    if badge != "空闲":
        if pending:
            # 待转达：已登记、派发块尚待转达/工人未 claim——占用但非在跑。
            reasons.append("badge=%s task=%s（已登记待转达，未 claim 开工，不算 free）"
                           % (badge, task or "-"))
        else:
            # 牌被领或未释放即占用，即使看板文本陈旧。
            reasons.append("badge=%s task=%s（牌子未释放）" % (badge, task or "-"))
    if queue_task:
        reasons.append("occupied-by-task-id=%s（QUEUE 在途，无 DONE/PASS 终态报告）" % queue_task)
    return reasons


def terminal_reports(kb, task_id: str):
    """All terminal-headed reports for a task, newest first.

    Mirrors the report layout kos-board.py cmd_show / _task_has_terminal_report
    scan (<KOS_HOME>/<task>/reports/*.md, first token of first line).
    """
    if not task_id:
        return []
    import glob
    out = []
    for f in glob.glob(os.path.join(kb.HOME, task_id, "reports", "*.md")):
        try:
            with open(f, encoding="utf-8") as report:
                head = report.readline().strip().split()[:1]
            if head and head[0] in TERMINAL_HEADS:
                out.append((os.path.getmtime(f), head[0], f))
        except Exception:
            pass
    return sorted(out, reverse=True)


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(
        prog="kos-seat-preflight.py",
        description="部门岗位预检 + 工牌提醒（只读，复用 kos-board.py 状态逻辑）")
    parser.add_argument("--department", default="", metavar="POOL",
                        help="部门池名（支持 kos-board 别名，如 code/quality/preflight）")
    parser.add_argument("--require-free", type=int, default=1, metavar="N",
                        help="需要的空闲席位下限（默认 1，低于该数 exit 2）")
    parser.add_argument("--nudge", action="store_true",
                        help="工牌提醒模式：检测已有终态报告但牌子未释放的成员")
    parser.add_argument("--json", action="store_true", help="输出 JSON")
    args = parser.parse_args(argv)

    kb = load_kos_board()
    roles_dir = os.path.join(kb.HOME, "KOS-ROLES-001")

    if not args.nudge:
        if not args.department:
            parser.error("预检模式需要 --department <pool 名>")
        target_role, members, alias_used = department_members(
            kb, roles_dir, args.department)
        label = pool_label(target_role, alias_used, args.department.strip())
        results = []
        for name, role in members:
            free, badge, task, queue_task, pending = seat_state(kb, roles_dir, name)
            results.append({"name": name, "role": role, "free": free, "pending": pending,
                            "badge": badge, "task": task, "queue_task": queue_task})
        free_count = sum(1 for w in results if w["free"])
        if not members:
            # KOS-POOL-ALIAS-RENAME-001：真实空池显式报错——exit 2，与
            # require_free 无关，不再静默输出裸计数。
            print("kos-seat-preflight.py: pool has no members：%s（部门池无成员）"
                  % label, file=sys.stderr)
            sys.exit(2)
        if args.json:
            print(json.dumps({
                # KOS-POOL-ALIAS-RENAME-001：诚实池名——别名命中时 department
                # 带别名标注，pool 字段恒为解析出的真实池名。
                "department": label,
                "pool": target_role,
                "workers": results,
                "free": free_count,
                "total": len(results),
                "require_free": args.require_free,
            }, ensure_ascii=False))
        else:
            if alias_used:
                print("POOL %s" % label)
            for w, (name, role) in zip(results, members):
                if w["free"]:
                    print("%s  %s  FREE" % (name, role))
                else:
                    reasons = occupancy_reasons(w["badge"], w["task"], w["queue_task"], w["pending"])
                    print("%s  %s  OCCUPIED  %s" % (name, role, "；".join(reasons)))
            print("FREE=%d/%d" % (free_count, len(results)))
        sys.exit(0 if free_count >= args.require_free else 2)

    # --nudge 工牌提醒模式（只读）：绑定任务已有终态报告但牌子未释放。
    if args.department:
        _, members, _alias_used = department_members(kb, roles_dir, args.department)
    else:
        members = list(kb.roster(roles_dir))
    rows = kb.load(roles_dir)
    nudges = []
    for name, role in members:
        row = rows.get(name, [name, "空闲", "", "", ""])
        badge = row[1] if len(row) > 1 and row[1] else "空闲"
        task = row[2] if len(row) > 2 else ""
        if badge == "空闲" or not task:
            continue
        reports = terminal_reports(kb, task)
        if not reports:
            continue
        _, head, report_path = reports[0]
        rel = os.path.relpath(report_path, kb.HOME)
        nudges.append({"role": role, "task": task, "head": head,
                       "report": rel, "badge": badge,
                       "line": "【工牌提醒】%s：绑定的任务 %s 已存在终态报告（%s，%s），"
                               "看板牌子仍为「%s」未释放，请收尾交卸。"
                               % (role, task, head, rel, badge)})
    if args.json:
        print(json.dumps({"nudges": nudges}, ensure_ascii=False))
    else:
        for n in nudges:
            print(n["line"])
    sys.exit(1 if nudges else 0)


if __name__ == "__main__":
    main()
