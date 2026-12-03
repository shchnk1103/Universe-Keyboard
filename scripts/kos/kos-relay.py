#!/usr/bin/env python3
"""kos-relay.py — Relay L1 toolization (KOS-RELAY-L1-TOOLIZE-001, PILOT).

Human decisions (2026-11-30 15:47 / 15:52):
- block generation may be delegated to PM-authorized tools (PM audits after);
  this tool DRAFTS relay blocks — it never registers dispatches. PM reviews
  the pending queue, Human pastes.
- any new mechanism lands PILOT-tagged; ADOPTED only after >=3 clean
  real-task runs + Human confirmation (--human-confirmed enforced here).
- upgrade gate L1->L2 = 20 consecutive clean relay runs + Human confirmation
  (counter tracked, confirmation stays Human-owned).

Subcommands:
  draft   Scan acked terminal reports (REPORT_ACK.json + first line
          DONE/PASS/FAIL), read the NEXT-HANDOFF tail note (lint R5 format),
          render the next dispatch block + 目的行 from templates into
          PM-LOG/relay-pending.md (append-only, idempotent via
          NEXT-HANDOFF-SRC markers). packet_type=none means the chain ends
          (report returns to PM as FINAL) — skipped. Badge-first pre-check
          reuses BOARD.md rows: if the proposing worker's badge is still
          「工作中」 for the task, the block is skipped with a nudge; badge
          late by >30min additionally records a badge-late incident (stats
          reset). Input path+SHA verified whenever the file is readable.
  stats   Consecutive-clean counter + incidents, state in
          PM-LOG/relay-stats.json. --clean increments;
          --incident pm-reject|badge-late|precheck-fail resets;
          --set-status <mech> ADOPTED requires >=3 consecutive clean runs
          AND --human-confirmed. Mechanisms default PILOT.

Isolation red line: KOS_RELAY_WORK_DIR overrides the work dir (tests, sandbox
HOME); the tool REQUIRES an existing REPORT_ACK.json and never creates or
modifies one; writes are limited to PM-LOG/relay-pending.md and
PM-LOG/relay-stats.json inside the work dir; everything else read-only.
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from clauses_spec import NEXT_HANDOFF_RE

DEFAULT_KOS_WORK_DIR = "/Users/doubleshy0n/.kos-work/Universe-Keyboard"
CHAIN_STATUSES = ("DONE", "PASS", "FAIL")
BADGE_LATE_MINUTES = 30
INCIDENT_TYPES = ("pm-reject", "badge-late", "precheck-fail")
# KOS-HYGIENE-POLISH-001: `code` (next station is an Executor（代码） fix
# packet) gets its own suffix so a code handoff does not borrow FIX's name.
# Every accepted non-`none` packet type must appear here, or the next packet
# would raise KeyError when the chain is drafted.
PTYPE_SUFFIX = {"quality-review": "REVIEW", "publish": "PUBLISH", "fix": "FIX",
                "code": "CODE"}
# PILOT（冻结 2026-11-30 15:52）：新机制默认 PILOT；ADOPTED 需 >=3 次干净真实
# run + Human 确认（--human-confirmed），缺一即拒。
ADOPT_MIN_CLEAN_RUNS = 3
DEFAULT_MECHANISMS = {
    "next-handoff-tail-note": "PILOT",
    "relay-draft": "PILOT",
    "relay-stats": "PILOT",
}
PILOT_TAG = "PILOT（KOS-RELAY-L1-TOOLIZE-001）"
PENDING_HEADER = (
    "# Relay 待审队列（kos-relay.py draft，" + PILOT_TAG + "）\n"
    "不登记：PM 逐块审核后由 Human 粘贴派发；"
    "NEXT-HANDOFF-SRC 行为幂等去重标记，勿删。\n\n")


def work_dir() -> Path:
    return Path(os.environ.get("KOS_RELAY_WORK_DIR") or DEFAULT_KOS_WORK_DIR)


def _assert_within_workdir(target: Path, wd: Path, action: str) -> bool:
    """包边界守卫（KOS-RELAY-R5-POSITION-LINT-001 REV3, fix a）：draft /
    stats 的写入必须落在任务树（work dir）之内。解析 target 与 wd（跟随
    符号链接、折叠 ``..``），若 target 不在 wd 之内则报告违规路径并返回
    False，调用方据此拒绝写入、不继续；复核者通过 RelayBoundaryTests
    检测此行为（写入越界必须被拒绝并报告，而非静默落到任务树之外）。"""
    try:
        target_r = target.resolve(strict=False)
        wd_r = wd.resolve(strict=False)
    except OSError as e:
        print(f"BLOCKED: 包边界——无法解析写入路径 {target}（{action}）：{e}",
              file=sys.stderr)
        return False
    if target_r != wd_r and wd_r not in target_r.parents:
        print(f"BLOCKED: 包边界违规（KOS-RELAY-R5-POSITION-LINT-001）——{action} "
              f"目标 {target_r} 不在任务树 {wd_r} 之内；已拒绝写入并报告违规路径，"
              f"不继续",
              file=sys.stderr)
        return False
    return True


def now_iso() -> str:
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def classify_first_line(text: str):
    """Terminal first-line token (legacy-suffix tolerant, pm-poll 口径)."""
    first = text.splitlines()[0].strip() if text.splitlines() else ""
    token = first.split()[0] if first else ""
    return token if token in CHAIN_STATUSES else None


def find_tail_note(text: str):
    """R5-POSITION (KOS-RELAY-R5-POSITION-LINT-001): return (match, is_last)
    for the LAST syntactically valid NEXT-HANDOFF line in the report.
    is_last is True only when that line is the literal last non-empty line.
    No valid tail anywhere -> (None, False): grandfathered legacy report.
    A valid tail that is NOT the last non-empty line (e.g. placed before the
    badge-release closing line) still chains — the caller drafts with a
    warning instead of silently misclassifying it as grandfathered."""
    stripped = [l.strip() for l in text.splitlines()]
    last = next((l for l in reversed(stripped) if l), "")
    matches = [l for l in stripped
               if l.startswith("NEXT-HANDOFF:") and NEXT_HANDOFF_RE.match(l)]
    if not matches:
        return None, False
    return NEXT_HANDOFF_RE.match(matches[-1]), matches[-1] == last


def load_board_rows(workdir: Path):
    """Reuse BOARD.md state (badge-first pre-check). Missing board → [] with
    a visible warning; draft degrades to no badge findings (PM audits)."""
    board = workdir / "BOARD.md"
    if not board.is_file():
        print(f"WARNING: BOARD.md not found under {workdir}; badge-first "
              f"pre-check degraded to no findings", file=sys.stderr)
        return []
    rows = []
    for line in board.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line.strip().startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 4 or cells[0] in ("名字", "") or set(cells[0]) <= {"-", ":"}:
            continue
        rows.append({"name": cells[0], "badge": cells[1],
                     "task": cells[2], "ts_text": cells[3] if len(cells) > 3 else ""})
    return rows


def _parse_board_ts(ts_text: str):
    try:
        return datetime.datetime.strptime(ts_text.strip(), "%Y-%m-%d %H:%M")
    except ValueError:
        return None


def badge_state(rows, task: str):
    """(released: bool, worker: str|None, late: bool) for the task's board row."""
    for row in rows:
        if task and (row["task"] == task or task in row["task"]):
            if row["badge"] == "工作中":
                ts = _parse_board_ts(row["ts_text"])
                late = False
                if ts is not None:
                    delta = datetime.datetime.now() - ts
                    late = delta > datetime.timedelta(minutes=BADGE_LATE_MINUTES)
                return False, row["name"], late
            return True, row["name"], False
    return True, None, False  # no matching row → no badge finding


def load_stats(workdir: Path) -> dict:
    p = workdir / "PM-LOG" / "relay-stats.json"
    if p.is_file():
        return json.loads(p.read_text(encoding="utf-8"))
    return {
        "consecutive_clean": 0,
        "incidents": [],
        "mechanisms": dict(DEFAULT_MECHANISMS),
        "upgrade_gate": {
            "l1_to_l2_consecutive_clean_required": 20,
            "requires_human_confirmation": True,
        },
    }


def save_stats(workdir: Path, stats: dict) -> bool:
    """包边界守卫：写入 relay-stats.json 前校验目标仍在任务树内。返回
    True 表示已写；False 表示越界被拒（已报告违规路径，复核者可据此检测）。"""
    p = workdir / "PM-LOG" / "relay-stats.json"
    if not _assert_within_workdir(p, workdir, "save_stats"):
        return False
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(stats, ensure_ascii=False, indent=2) + "\n",
                 encoding="utf-8")
    return True


def record_incident(workdir: Path, kind: str, note: str) -> None:
    if kind not in INCIDENT_TYPES:
        raise ValueError(f"unknown incident type: {kind}")
    stats = load_stats(workdir)
    stats["incidents"].append({"ts": now_iso(), "type": kind, "note": note})
    stats["consecutive_clean"] = 0  # PM 打回 / BADGE-LATE>30min / 前置不符 → reset
    save_stats(workdir, stats)


# ---------------------------------------------------------------------------
# draft
# ---------------------------------------------------------------------------

def render_quality_review(new_task, role, in_path, in_sha, source_rel, status):
    return [
        f"事项：独立复核 {in_path}（SHA-256 {in_sha}）——源报告 {source_rel} 终态 {status}，"
        f"NEXT-HANDOFF 指定 next_role={role}",
        f"任务：{new_task}",
        f"角色：{role}",
        f"输入报告：{in_path}",
        f"输入 SHA-256：{in_sha}",
        "复核方式：对上述报告按其结论逐项独立核验（只读，不改动源报告）",
        f"授权：PM 审核本块后由 Human 粘贴派发（{PILOT_TAG}）",
    ]


def render_minimal(new_task, role, ptype, in_path, in_sha, source_rel, status):
    return [
        f"事项：{ptype} 接力——源报告 {source_rel} 终态 {status}，"
        f"NEXT-HANDOFF 指定 next_role={role}",
        f"任务：{new_task}",
        f"角色：{role}",
        f"输入报告：{in_path}（SHA-256 {in_sha}）",
        f"授权：PM 审核本块后由 Human 粘贴派发（{PILOT_TAG}）",
    ]


def resolve_input(workdir: Path, in_path: str):
    """Return the input file path if it exists locally (as-is or relative to
    the work dir), else None (cross-machine paths stay unverifiable)."""
    cand = Path(in_path)
    if not cand.is_file():
        cand = workdir / in_path
    return cand if cand.is_file() else None


def cmd_draft(args) -> int:
    wd = work_dir()
    ack_file = wd / "REPORT_ACK.json"
    if not ack_file.is_file():
        print(f"BLOCKED: REPORT_ACK.json 不存在于 {wd}——draft 只读现有台账，"
              f"绝不新建（隔离红线）；确认 KOS_RELAY_WORK_DIR 指向正确的 kos-work 树",
              file=sys.stderr)
        return 2
    book = json.loads(ack_file.read_text(encoding="utf-8"))
    pending = wd / "PM-LOG" / "relay-pending.md"
    existing = pending.read_text(encoding="utf-8") if pending.is_file() else ""
    board_rows = load_board_rows(wd)
    drafted, skipped, boundary_violations = [], [], 0

    for rel, entry in sorted((book.get("acked") or {}).items()):
        report = wd / rel
        skip = lambda reason: skipped.append(f"{rel}: {reason}")
        if not report.is_file():
            skip("报告文件缺失"); continue
        actual = hashlib.sha256(report.read_bytes()).hexdigest()
        if entry.get("sha256") != actual:
            skip("ack SHA 与磁盘实测不符（报告 ack 后又改过）"); continue
        status = classify_first_line(report.read_text(encoding="utf-8", errors="replace"))
        if status not in CHAIN_STATUSES:
            skip(f"非链上终态首行（{status or '无'}）"); continue
        m, tail_is_last = find_tail_note(
            report.read_text(encoding="utf-8", errors="replace"))
        if m is None:
            skip("缺 NEXT-HANDOFF 尾注（grandfathered 旧报告，不接力）"); continue
        if not tail_is_last:
            # 修 (b) 源契约一致：实现确会带告警起草（链继续），文案须如实
            # 声明，而非谎称「无法识别链」（否则与实现矛盾，复核 (b)）。
            print(f"WARNING: {rel} 的 NEXT-HANDOFF 尾注不在报告末行（R5-POSITION 位置"
                  f"不符，KOS-RELAY-R5-POSITION-LINT-001）——链仍按该尾注带本告警起草"
                  f"（不跳过、不被当作无尾注处理）；该报告应修正为以尾注作为字面"
                  f"最后一非空行")
        role, ptype, in_path, in_sha = m.groups()
        if ptype == "none":
            skip("packet_type=none → 链终止，报告作为 FINAL 回到 PM"); continue
        marker = f"NEXT-HANDOFF-SRC: {rel}+{entry.get('sha256', '')}"
        if marker in existing:
            skip("已起草（幂等去重）"); continue
        inp = resolve_input(wd, in_path)
        if inp is not None and hashlib.sha256(inp.read_bytes()).hexdigest() != in_sha:
            skip("输入 SHA 不符"); continue
        task = rel.split("/")[0]
        released, worker, late = badge_state(board_rows, task)
        if not released:
            nudge = (f"NUDGE: {worker} 工牌未释放（{task}）——立即本人交牌："
                     f"kos-board.py set <领到的实名> idle {task}；PM 不代收")
            print(nudge)
            if late:
                record_incident(wd, "badge-late",
                                f"工牌未释放超过 {BADGE_LATE_MINUTES} 分钟：{rel}")
                skip(f"工牌未释放且已超 {BADGE_LATE_MINUTES} 分钟（badge-late，stats 已 reset）")
            else:
                skip("工牌未释放（badge-first 前置检查）")
            continue
        new_task = f"{task}-{PTYPE_SUFFIX[ptype]}"
        if ptype == "quality-review":
            block = render_quality_review(new_task, role, in_path, in_sha, rel, status)
        else:
            block = render_minimal(new_task, role, ptype, in_path, in_sha, rel, status)
        entry_text = (f"\n### {new_task}（{ptype}，源自 {rel}）\n\n"
                      "```text\n" + "\n".join(block) + "\n```\n\n"
                      f"{marker}\n")
        # 修 (a) 包边界落进工具：写入前校验 pending 仍在任务树内，越界则
        # 报告违规路径并拒绝写入（不继续、不静默落到任务树之外）；计入
        # boundary_violations，使 draft 在发生越界时退出非 0（复核者可检测）。
        if not _assert_within_workdir(pending, wd, "draft pending"):
            boundary_violations += 1
            skip("包边界违规——pending 写入路径越界，已拒绝"); continue
        pending.parent.mkdir(parents=True, exist_ok=True)
        with open(pending, "a", encoding="utf-8") as fh:
            if not existing:
                fh.write(PENDING_HEADER)
                existing = PENDING_HEADER
            fh.write(entry_text)
        drafted.append(f"{rel} → {new_task}（{ptype}）")

    print(f" drafting 完成：起草 {len(drafted)}，跳过 {len(skipped)}")
    for d in drafted:
        print(f"  DRAFTED: {d}")
    for s in skipped:
        print(f"  SKIPPED: {s}")
    print(f"待审队列：{pending}（不登记——PM 审核后由 Human 粘贴派发）")
    if boundary_violations:
        print(f"BLOCKED: {boundary_violations} 个包边界违规——写入被拒，"
              f"已报告违规路径（KOS-RELAY-R5-POSITION-LINT-001）", file=sys.stderr)
        return 2
    return 0


# ---------------------------------------------------------------------------
# stats
# ---------------------------------------------------------------------------

def cmd_stats(args) -> int:
    wd = work_dir()
    stats = load_stats(wd)
    if args.clean:
        stats["consecutive_clean"] += 1
    elif args.incident:
        record_incident(wd, args.incident, args.note or "")
        stats = load_stats(wd)
    elif args.set_status:
        mech, status = args.set_status
        if mech not in stats["mechanisms"]:
            print(f"BLOCKED: 未知机制 {mech}（已知：{', '.join(stats['mechanisms'])}）",
                  file=sys.stderr)
            return 2
        if status not in ("PILOT", "ADOPTED"):
            print(f"BLOCKED: 未知状态 {status}（PILOT|ADOPTED）", file=sys.stderr)
            return 2
        if status == "ADOPTED":
            if not args.human_confirmed:
                print("BLOCKED: PILOT→ADOPTED 需 Human 确认（--human-confirmed）"
                      "——冻结 2026-11-30 15:52", file=sys.stderr)
                return 2
            if stats["consecutive_clean"] < ADOPT_MIN_CLEAN_RUNS:
                print(f"BLOCKED: PILOT→ADOPTED 需 >= {ADOPT_MIN_CLEAN_RUNS} 次干净真实 run，"
                      f"当前连续干净 {stats['consecutive_clean']}", file=sys.stderr)
                return 2
        stats["mechanisms"][mech] = status
    if not save_stats(wd, stats):
        # 包边界违规：写入被拒，已报告违规路径；不继续打印成功状态
        return 2
    last_inc = stats["incidents"][-1] if stats["incidents"] else None
    print(f"consecutive_clean={stats['consecutive_clean']}")
    print(f"incidents={len(stats['incidents'])}"
          + (f"（最近：{last_inc['ts']} {last_inc['type']}）" if last_inc else ""))
    for mech, status in sorted(stats["mechanisms"].items()):
        print(f"mechanism {mech}: {status}")
    gate = stats["upgrade_gate"]
    print(f"upgrade_gate L1→L2: {stats['consecutive_clean']}/"
          f"{gate['l1_to_l2_consecutive_clean_required']} 连续干净"
          f"（升级需 Human 确认）")
    print(f"状态文件：{wd / 'PM-LOG' / 'relay-stats.json'}")
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Relay L1 toolization（PILOT）")
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("draft", help="起草 relay 块进 PM-LOG/relay-pending.md（不登记）")

    p_stats = sub.add_parser("stats", help="连续干净计数 + 事故 + 机制 PILOT/ADOPTED 状态")
    p_stats.add_argument("--clean", action="store_true", help="记一次干净 relay run")
    p_stats.add_argument("--incident", choices=INCIDENT_TYPES,
                         help="记事故（pm-reject/badge-late/precheck-fail）→ reset 计数")
    p_stats.add_argument("--note", default="", help="事故备注")
    p_stats.add_argument("--set-status", nargs=2, metavar=("MECHANISM", "STATUS"),
                         help="设置机制状态（PILOT|ADOPTED）")
    p_stats.add_argument("--human-confirmed", action="store_true",
                         help="Human 已确认（ADOPTED 必需）")
    args = parser.parse_args(argv)
    return cmd_draft(args) if args.cmd == "draft" else cmd_stats(args)


if __name__ == "__main__":
    sys.exit(main())
