#!/usr/bin/env python3
"""KOS-TASK-STATE-VIEW-001：任务三处状态对照 + 派生状态（只读工具，切片 A）。

用法：
  kos-state.py <TASK-ID> [--json] [--home DIR] [--repo DIR]
  kos-state.py --all           全量表格（每个任务一行）
  kos-state.py --stale         只列 STALE 的任务
  kos-state.py --all --json    全量 JSON

三处真相（设计 KOS-TASK-STATE-TRUTH-001 第 3 节）：
  CURRENT  <任务目录>/CURRENT.json（kos_current.py 写的每任务状态机）
  BOARD    <KOS_HOME>/KOS-ROLES-001/BOARD.md（岗位牌子，按任务 id 反查）
  herdr    `alma herdr chats` 的列式输出（按标题里的任务 id 只读联结）
再加 artifacts：最新报告首行/末行、分支、PR 状态与 checks。

判定表（照抄设计第 3 节，优先级从上到下，STALE 兜底，四态全序两两不交）：

  1 DONE    C=COMPLETED 且报告哈希匹配；或 PR 已合并；
            或（报告成功 且 packet_type=none 且 无 PR/只有本地分支）
  2 RUNNING 非 DONE，且（C=CLAIMED 或有 board claim=），
            且（herdr working 或 任务目录 mtime ≤ 30 分钟），且未合并
  3 WAITING 非 DONE/RUNNING，且命中 W1..W6（见 WAITING_REASONS）
  4 STALE   其余（无 CURRENT 且无其它证据时 reason=no-current）

对设计表的一处判读（设计第 4/6 节原文：hc:t2x 在报告终态后仍显示 working，
是「假 RUNNING」的典型）：报告已成功、且报告比开工时刻更新、且 PR 门还开着时，
「还亮着的 pane」不再算存活证据——工作已交付，剩下的是等 CI/合并。实现在
derive() 的 _report_supersedes_liveness()。

契约：无写入、无锁、任务自相矛盾也退出 0——矛盾本身就是输出。
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_HOME = os.environ.get("KOS_HOME") or os.path.expanduser("~/.kos-work/Universe-Keyboard")
# 与 kos_current.py 的 current_path 同一个文件名（切片 A 不改状态机，只读它）
CURRENT_FILENAME = "CURRENT.json"
ROLES_DIRNAME = "KOS-ROLES-001"

REPORT_SUCCESS = ("DONE", "PASS")
REPORT_TERMINAL = ("DONE", "PASS", "FAIL", "STOPPED", "PARTIAL", "BLOCKED", "CHANGES_REQUESTED")
# 设计表 W5：交付后链条继续的 packet_type。
# KOS-HYGIENE-POLISH-001：权威词表在 clauses_spec.NEXT_HANDOFF_PACKET_TYPES；
# 这里只列「链条继续」的那部分。`code`（下一站 Executor（代码）修复包）同样让链
# 条继续，否则 state 会把它当成链终点。两处集合的一致性由
# tests/test_next_handoff_packet_types_001.py 守住。
NEXT_STAGE_PACKET_TYPES = ("quality-review", "publish", "fix", "code")

# RUNNING 的 mtime 阈值（设计第 3 节：≤30 分钟算还活着）
RUNNING_MTIME_SECONDS = 30 * 60
# W6：登记后 24 小时内还没人 claim 才算「等派发」
DISPATCH_FRESH_SECONDS = 24 * 3600

DEFAULT_GATE_NOTE = ""


# ---------------------------------------------------------------- 通用小工具

def _now():
    return datetime.datetime.now().astimezone()


def _iso(ts):
    return datetime.datetime.fromtimestamp(ts).astimezone().isoformat(timespec="seconds")


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _run(cmd, cwd=None, timeout=30):
    """跑一个只读外部命令；找不到/超时都退化成 (127, "", 原因)，绝不抛异常。"""
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 127, "", str(exc)


def _task_token(task_id):
    """任务 id 的整词匹配（避免 TASK-1 误配 TASK-10），大小写不敏感。"""
    return re.compile(r"(?<![A-Za-z0-9-])" + re.escape(task_id) + r"(?![A-Za-z0-9-])", re.IGNORECASE)


# ---------------------------------------------------------------- CURRENT

def read_current(task_dir):
    """读 CURRENT；缺失/坏 JSON 返回 (None, note)。"""
    path = os.path.join(task_dir, CURRENT_FILENAME)
    if not os.path.isfile(path):
        return None, "missing"
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError) as exc:
        return None, f"unreadable: {exc}"
    if not isinstance(data, dict):
        return None, "unreadable: not a JSON object"
    return data, None


def _current_claim(cur):
    """CURRENT 是否处于 CLAIMED，以及 claimed_at / updated_at 的时间戳。"""
    state = (cur or {}).get("state") or ""
    claimed_at = _parse_iso_ts((cur or {}).get("claimed_at"))
    updated_at = _parse_iso_ts((cur or {}).get("updated_at"))
    return state == "CLAIMED", claimed_at, updated_at


def _parse_iso_ts(value):
    if not value:
        return None
    try:
        return datetime.datetime.fromisoformat(value).timestamp()
    except ValueError:
        return None


# ---------------------------------------------------------------- BOARD

def _load_board_module():
    """复用 kos-board.py 的 BOARD.md 解析（与 seat-preflight 同一做法，不复制状态机）。"""
    tool = os.path.join(SCRIPT_DIR, "kos-board.py")
    spec = importlib.util.spec_from_file_location("kos_board_for_state", tool)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def read_board(home, task_id):
    """按任务 id 反查牌子行；只有能被任务 id 唯一指认的行才算（任务列精确相等）。

    返回 {"badge", "task", "updated", "note", "name"} 或 None。同一任务多个成员
    领牌时取第一行，并在 rows 里保留全部（矛盾本身就是输出）。
    """
    kb = _load_board_module()
    rows = kb.load(os.path.join(home, ROLES_DIRNAME))
    hits = [c for c in rows.values() if len(c) > 2 and c[2] == task_id]
    if not hits:
        return None
    c = hits[0]
    badge = kb._badge_display(c)
    note = c[4] if len(c) > 4 else ""
    return {
        "name": c[0],
        "badge": badge,
        "task": c[2],
        "updated": c[3] if len(c) > 3 else "",
        "note": note,
        "claim_at": (kb.CLAIM_RE.search(note).group(1) if kb.CLAIM_RE.search(note) else None),
        "rows": len(hits),
    }


def board_has_claim(board):
    return bool(board and (board.get("badge") == "工作中" or board.get("claim_at")))


# ---------------------------------------------------------------- herdr

def herdr_chats():
    """`alma herdr chats` 的机器读取；alma 不存在时返回 [].每行拆成人可读字段。

    行格式（实测）：缩进 + pane id + 两个以上空格 + "агент status" + 标题，
    例如 `    hc:t1k     claude idle     O164 陈旧告警确认 — ...`；
    无 agent 的 pane 是 `    hc:t4      none   no agent (a shell, ...) TITLE`。
    """
    code, out, _ = _run(["alma", "herdr", "chats"], timeout=20)
    if code != 0:
        return []
    chats = []
    for line in out.splitlines():
        if not line.startswith((" ", "\t")):
            continue  # 工作区标题行不从 pane id 开始
        m = re.match(r"\s+(hc:\S+)\s+(.*)$", line)
        if not m:
            continue
        pane, rest = m.group(1), m.group(2)
        # 状态词不止 working/idle：实测还有 done 等，一律当「非 working」处理
        m2 = re.match(r"(claude|codex|pi)\s+(\w+)\s*(.*)$", rest)
        if m2:
            agent, status, title = m2.group(1), m2.group(2), m2.group(3)
        else:
            m3 = re.match(r"none\s+(.*)$", rest)
            agent, status, title = "none", "none", (m3.group(1) if m3 else rest)
        chats.append({"pane": pane, "agent": agent, "status": status, "title": title.strip()})
    return chats


def herdr_for_task(chats, task_id):
    """按标题里的任务 id 联结；working 的 pane 优先。返回 dict 或 None。"""
    pat = _task_token(task_id)
    hits = [c for c in chats if pat.search(c.get("title", ""))]
    if not hits:
        return None
    hits.sort(key=lambda c: (c["status"] != "working", c["status"] != "busy"))
    return hits[0]


# ---------------------------------------------------------------- 报告

def latest_report(task_dir):
    """reports/ 下最新 mtime 的 .md；返回首行状态、NEXT-HANDOFF 与末行。"""
    reports_dir = os.path.join(task_dir, "reports")
    if not os.path.isdir(reports_dir):
        return None
    files = [os.path.join(reports_dir, f) for f in os.listdir(reports_dir) if f.endswith(".md")]
    files = [f for f in files if os.path.isfile(f)]
    if not files:
        return None
    path = max(files, key=os.path.getmtime)
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return None
    head = lines[0].strip() if lines else ""
    status = head.split()[0] if head.split() else ""
    if status not in REPORT_TERMINAL:
        status = status if status else ""
    last = next((l.strip() for l in reversed(lines) if l.strip()), "")
    packet_type, next_role = _parse_handoff(lines)
    return {
        "path": path,
        "name": os.path.basename(path),
        "mtime": os.path.getmtime(path),
        "head": head,
        "status": status,
        "last": last,
        "packet_type": packet_type,
        "next_role": next_role,
    }


def _parse_handoff(lines):
    """NEXT-HANDOFF 行：`NEXT-HANDOFF: next_role=PM ; packet_type=none ; input=...`。

    next_role 的值不再是「ASCII 字母开头的一串」——真实交接会写成
    `next_role=Jack（PM）`（全角括号、中文/人名），旧正则在这里匹配失败，
    于是 PM 交接被读成 STALE。这里取分号前的原文，括号归一交给 _is_pm_handoff()。
    """
    for line in reversed(lines[-15:]):
        if "NEXT-HANDOFF" not in line:
            continue
        m_next = re.search(r"next_role=([^;]+?)\s*(?:;|$)", line)
        m_pkt = re.search(r"packet_type=([\w\-]+)", line)
        return (m_pkt.group(1) if m_pkt else None), (m_next.group(1).strip() if m_next else None)
    return None, None


def _is_pm_handoff(value):
    """判断 next_role 是否交回 PM/Human：`PM`、`Jack(PM)` 或全角括号写法都算。

    先把 U+FF08/U+FF09（全角括号）归一成 ASCII 再比较，别的规则只调这一个函数，
    不再各自写正则。`交给 Ivy` 这类不是 PM 交接，返回 False。
    """
    text = (value or "").translate({0xFF08: "(", 0xFF09: ")"})
    m = re.search(r"\(([^)]+)\)", text)
    return ((m.group(1) if m else text).strip().upper() == "PM")


def newest_mtime(task_dir):
    if not os.path.isdir(task_dir):
        return None
    newest = 0.0
    for root, dirs, files in os.walk(task_dir):
        for name in files:
            try:
                newest = max(newest, os.path.getmtime(os.path.join(root, name)))
            except OSError:
                continue
    return newest or None


# ---------------------------------------------------------------- 分支与 PR 门

def worktree_branches(repo, task_id):
    """git worktree 列表里按任务 id（分支名或目录名）认领候选分支。

    返回 `(branch_info, error)`，两种「没有分支」必须区分：
      - `(None, None)`   git 正常、确实没有这个任务的分支 → 门禁 NONE（可信的「无分支」）；
      - `(None, "…")`    外部 git 命令失败 → 证据拿不到，门禁 UNKNOWN（不能当成 NONE）。
    """
    pat = _task_token(task_id)
    code, out, err = _run(["git", "-C", repo, "worktree", "list", "--porcelain"], timeout=20)
    if code != 0:
        return None, (err or out or "git worktree list failed").strip().splitlines()[0][:200]
    candidates = []
    current = {}
    for line in out.splitlines() + [""]:
        if not line.strip():
            if current.get("branch"):
                candidates.append(current)
            current = {}
            continue
        key, _, value = line.partition(" ")
        if key == "worktree":
            current["path"] = value
        elif key == "branch":
            current["branch"] = value[len("refs/heads/"):] if value.startswith("refs/heads/") else value
        elif key == "HEAD":
            current["head"] = value
    for c in candidates:
        # 分支名常常省掉 KOS- 前缀（ci/seal-concurrency-isolation-001），
        # 而 worktree 目录名总是完整任务 id，所以按整条路径匹配而不是 basename
        if pat.search(c["branch"]) or pat.search(c["path"]):
            return c, None
    # 分支存在但没挂 worktree 的情况
    code, out, err = _run(["git", "-C", repo, "branch", "--format=%(refname:short)"], timeout=20)
    if code != 0:
        return None, (err or out or "git branch failed").strip().splitlines()[0][:200]
    for branch in out.splitlines():
        if pat.search(branch):
            return {"branch": branch, "path": None, "head": None}, None
    return None, None


def pr_map(repo):
    """一次 `gh pr list` 拿全部 PR，按 headRefName 建索引（--all 全量时也只打一次网络）。"""
    code, out, err = _run(
        ["gh", "pr", "list", "--state", "all", "--limit", "500", "--json",
         "number,state,mergeable,url,headRefName,statusCheckRollup"],
        cwd=repo, timeout=60)
    if code != 0:
        return {}, (err or out or "gh failed").strip().splitlines()[0][:200]
    try:
        data = json.loads(out)
    except ValueError:
        return {}, "gh output not JSON"
    result = {}
    for pr in data:
        branch = pr.get("headRefName") or ""
        prev = result.get(branch)
        # 同一分支多个 PR：OPEN 优先，其次号大的
        rank = (pr.get("state") == "OPEN", pr.get("number") or 0)
        if prev is None or rank > prev[0]:
            result[branch] = (rank, pr)
    return {b: v[1] for b, v in result.items()}, None


def classify_checks(rollup):
    """把 statusCheckRollup 归成 (pass, fail, pending) 三个计数。"""
    passed = failed = pending = 0
    for item in rollup or []:
        kind = item.get("__typename")
        if kind == "StatusContext":
            state = (item.get("state") or "").upper()
            if state == "SUCCESS":
                passed += 1
            elif state in ("FAILURE", "ERROR"):
                failed += 1
            else:
                pending += 1
            continue
        conclusion = (item.get("conclusion") or "").upper()
        status = (item.get("status") or "").upper()
        if conclusion in ("SUCCESS", "NEUTRAL", "SKIPPED"):
            passed += 1
        elif conclusion in ("FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED",
                            "STARTUP_FAILURE", "STALE"):
            failed += 1
        elif status in ("IN_PROGRESS", "QUEUED", "PENDING", "WAITING", "REQUESTED") or not conclusion:
            pending += 1
        else:
            pending += 1
    return passed, failed, pending


def gate_for(branch_info, prs, gh_error=None, branch_error=None):
    """判门：MERGED / PR_OPEN_RED / PR_OPEN_RUNNING / PR_OPEN_GREEN / BRANCH_ONLY / NONE / UNKNOWN。

    UNKNOWN 表示「外部证据拿不到」（git/gh 失败），不是「没有门禁」。它被排除在
    DONE 判据之外，只能降低置信度，绝不能升级成完成。
    """
    gate = {"kind": "NONE", "branch": None, "pr": None, "checks": None, "note": ""}
    if branch_error:
        # git 失败：连「有没有这个任务的分支」都不知道，门禁未知
        gate["kind"] = "UNKNOWN"
        gate["note"] = f"git unavailable: {branch_error}"
        return gate
    if not branch_info:
        # git 正常且确实没有分支：这是可信的 NONE，DONE 规则 3 可以接受
        return gate
    branch = branch_info.get("branch")
    gate["branch"] = branch
    gate["head"] = branch_info.get("head")
    pr = prs.get(branch)
    if pr is None:
        if gh_error:
            # gh 失败：PR 列表不可信，不能把「查不到 PR」当成「没有 PR」
            gate["kind"] = "UNKNOWN"
            gate["note"] = f"gh unavailable: {gh_error}"
        else:
            gate["kind"] = "BRANCH_ONLY"
        return gate
    passed, failed, pending = classify_checks(pr.get("statusCheckRollup"))
    gate["pr"] = {
        "number": pr.get("number"),
        "state": pr.get("state"),
        "mergeable": pr.get("mergeable"),
        "url": pr.get("url"),
    }
    gate["checks"] = {"pass": passed, "fail": failed, "pending": pending}
    state = pr.get("state")
    if state == "MERGED":
        gate["kind"] = "MERGED"
    elif state != "OPEN":
        # CLOSED 且未合并：当作只剩本地分支
        gate["kind"] = "BRANCH_ONLY"
    elif failed:
        gate["kind"] = "PR_OPEN_RED"
    elif pending or (passed == 0):
        # 还没有任何 check 报回来（刚开 PR）不能算绿，宁可算在跑
        gate["kind"] = "PR_OPEN_RUNNING"
    elif pr.get("mergeable") == "CONFLICTING":
        gate["kind"] = "PR_OPEN_RUNNING"
        gate["note"] = "mergeable=CONFLICTING"
    else:
        gate["kind"] = "PR_OPEN_GREEN"
    return gate


# ---------------------------------------------------------------- 派生状态

def _report_is_success(report):
    return bool(report and report.get("status") in REPORT_SUCCESS)


def _report_supersedes_liveness(report, claimed_ts, gate_kind):
    """报告已成功、比开工时刻新、PR 门还开着 → 工作已交付，pane 亮着不再算存活。

    设计第 4/6 节的 hc:t2x 就是这么一行：报告 22:30 PASS，pane 仍 working，
    真正在等的是 #525 的合并门。false RUNNING 会白占席位，故这里压成 WAITING。
    """
    if not _report_is_success(report):
        return False
    if gate_kind not in ("PR_OPEN_RED", "PR_OPEN_RUNNING", "PR_OPEN_GREEN"):
        return False
    return claimed_ts is None or report["mtime"] >= claimed_ts


def derive(task_id, cur, cur_note, board, chat, report, gate, newest):
    """按设计第 3 节判定表定态；返回 (state, reason, confidence, evidence_list)。"""
    now = _now().timestamp()
    evidence = []
    confidence_low = []

    current_state = (cur or {}).get("state") or ("MISSING" if cur is None else "")
    is_claimed, claimed_ts, updated_ts = _current_claim(cur)
    gate_kind = gate["kind"]

    if cur is None:
        confidence_low.append("current-missing")

    # ---- DONE：三条，任一成立即终态
    if current_state == "COMPLETED":
        report_path = (cur or {}).get("report_path")
        expected = (cur or {}).get("report_sha256")
        if report_path and expected and os.path.isfile(report_path) and _sha256(report_path) == expected:
            evidence.append(f"current COMPLETED; report hash matches {os.path.basename(report_path)}")
            return "DONE", "completed+hash", "high", evidence
        evidence.append("current COMPLETED but report hash missing/mismatch")
        confidence_low.append("report-hash-mismatch")
    if gate_kind == "MERGED":
        evidence.append(f"PR #{gate['pr']['number']} MERGED")
        return "DONE", "merged", _confidence(confidence_low), evidence
    # 规则 3 只接受「可信的没有门禁」（NONE / BRANCH_ONLY）；UNKNOWN（外部命令失败）
    # 不在判据里——拿不到证据不等于没有门禁，缺证据只能降置信度。
    if (_report_is_success(report)
            and report.get("packet_type") == "none"
            and gate_kind in ("NONE", "BRANCH_ONLY")):
        evidence.append(f"{report['name']} head={report['status']} packet_type=none, no PR gate")
        return "DONE", "report-terminal", _confidence(confidence_low), evidence

    # ---- RUNNING：开工凭证 + 一条存活信号，且没合并
    claim_evidence = is_claimed or board_has_claim(board)
    if is_claimed:
        evidence.append("CURRENT state=CLAIMED")
    elif board_has_claim(board):
        evidence.append(f"board badge={board['badge']} claim={board.get('claim_at')}")
    pane_live = bool(chat and chat.get("status") in ("working", "busy"))
    mtime_live = bool(newest and (now - newest) <= RUNNING_MTIME_SECONDS)
    if chat:
        evidence.append(f"herdr {chat['pane']} status={chat['status']}")
    if newest:
        evidence.append(f"newest mtime {_iso(newest)}")
    claim_ts = claimed_ts
    if claim_ts is None and board and board.get("claim_at"):
        claim_ts = _parse_board_ts(board["claim_at"])
    superseded = _report_supersedes_liveness(report, claim_ts, gate_kind)
    if superseded:
        evidence.append(f"{report['name']} is a success report newer than the claim; pane no longer proves work")
    if claim_evidence and (pane_live or mtime_live) and gate_kind != "MERGED" and not superseded:
        why = "claim+" + ("pane" if pane_live else "mtime")
        return "RUNNING", why, _confidence(confidence_low), evidence

    # ---- WAITING：W1..W6，先命中先算
    if gate_kind == "PR_OPEN_RED":
        return "WAITING", "ci", _confidence(confidence_low), evidence
    if gate_kind == "PR_OPEN_RUNNING":
        return "WAITING", "ci", _confidence(confidence_low), evidence
    if gate_kind == "PR_OPEN_GREEN":
        return "WAITING", "merge", _confidence(confidence_low), evidence
    if current_state == "UPGRADED_TO_PM" or (
            report and report.get("status") in ("BLOCKED", "STOPPED")
            and _is_pm_handoff(report.get("next_role"))):
        evidence.append("waiting on a PM/Human decision")
        return "WAITING", "human", _confidence(confidence_low), evidence
    if _report_is_success(report) and report.get("packet_type") in NEXT_STAGE_PACKET_TYPES:
        evidence.append(f"{report['name']} packet_type={report['packet_type']}")
        return "WAITING", "next-stage", _confidence(confidence_low), evidence
    if current_state in ("READY_TO_DISPATCH", "READY") and updated_ts and (now - updated_ts) <= DISPATCH_FRESH_SECONDS:
        evidence.append(f"CURRENT READY registered {_iso(updated_ts)}")
        return "WAITING", "dispatch", _confidence(confidence_low), evidence

    # ---- STALE：兜底。无 CURRENT 时明确说 no-current，绝不渲染成安静空闲
    # 门禁未知时优先报 gate-unknown：原因要说「哪条外部命令失败了」，
    # 而不是含糊的 dispatch-expired / no-liveness。
    if gate_kind == "UNKNOWN":
        evidence.append(gate.get("note") or "external evidence unavailable; gate is UNKNOWN")
        return "STALE", "gate-unknown", _confidence(confidence_low), evidence
    if cur is None:
        evidence.append("no CURRENT entry for this task")
        return "STALE", "no-current", "low", evidence
    if not claim_evidence:
        evidence.append("READY but nobody claimed it and the dispatch is older than 24h")
        return "STALE", "dispatch-expired", _confidence(confidence_low), evidence
    evidence.append("claim exists but no liveness signal and no open gate")
    return "STALE", "no-liveness", _confidence(confidence_low), evidence


def _parse_board_ts(text):
    try:
        return datetime.datetime.strptime(text, "%Y-%m-%d %H:%M").astimezone().timestamp()
    except (ValueError, TypeError):
        return None


def _confidence(flags):
    return "low" if flags else "high"


def _board_conflicts(derived, board):
    """看板牌子与派生状态不一致（矛盾输出的一部分，同时压低置信度）。"""
    if not board:
        return False
    working = board.get("badge") == "工作中"
    return working != (derived == "RUNNING")


# ---------------------------------------------------------------- 单任务视图

def inspect_task(task_id, home, repo, chats=None, prs=None, gh_error=None):
    task_dir = os.path.join(home, task_id)
    cur, cur_note = read_current(task_dir)
    board = read_board(home, task_id)
    if chats is None:
        chats = herdr_chats()
    chat = herdr_for_task(chats, task_id)
    report = latest_report(task_dir)
    branch_info, branch_error = worktree_branches(repo, task_id)
    if prs is None:
        prs, gh_error = pr_map(repo)
    gate = gate_for(branch_info, prs, gh_error, branch_error)
    newest = newest_mtime(task_dir)
    state, reason, confidence, evidence = derive(task_id, cur, cur_note, board, chat, report, gate, newest)
    if _board_conflicts(state, board):
        confidence = "low"
        evidence.append("board badge disagrees with the derived state")
    return {
        "task_id": task_id,
        "task_dir": task_dir,
        "current": cur,
        "current_note": cur_note,
        "board": board,
        "herdr": chat,
        "report": report,
        "gate": gate,
        "newest_mtime": newest,
        "derived": {"state": state, "reason": reason, "confidence": confidence},
        "evidence": evidence,
    }


def _fmt_current(entry):
    cur = entry["current"]
    if cur is None:
        note = entry.get("current_note")
        return "MISSING" + (f" ({note})" if note and note != "missing" else "")
    parts = [
        f"state={cur.get('state')}",
        f"revision={cur.get('revision')}",
        f"claimed_by={cur.get('claimed_by') or '-'}",
    ]
    if cur.get("report_sha256"):
        parts.append(f"report_sha256={cur['report_sha256']}")
    if cur.get("updated_at"):
        parts.append(f"updated_at={cur['updated_at']}")
    return " ".join(parts)


def _fmt_board(entry):
    board = entry["board"]
    if not board:
        return "no row"
    return (f"badge={board['badge']} task={board['task'] or '-'} "
            f"note={board['note'] or '-'} holder={board['name']}")


def _fmt_herdr(entry):
    chat = entry["herdr"]
    if not chat:
        return "no chat"
    return f"pane={chat['pane']} status={chat['status']} title={chat['title'][:120]}"


def _fmt_artifacts(entry):
    parts = []
    report = entry["report"]
    if report:
        parts.append(f"report={report['name']} head={report['status'] or report['head'][:40]}")
        if report.get("packet_type"):
            parts.append(f"packet_type={report['packet_type']}")
        if report.get("next_role"):
            parts.append(f"next_role={report['next_role']}")
        parts.append(f"last={report['last'][:80]}")
    else:
        parts.append("report=none")
    gate = entry["gate"]
    parts.append(f"branch={gate.get('branch') or '-'}")
    parts.append(f"gate={gate['kind']}")
    if gate.get("pr"):
        parts.append(f"pr=#{gate['pr']['number']} {gate['pr']['state']} mergeable={gate['pr']['mergeable']}")
    if gate.get("checks"):
        c = gate["checks"]
        parts.append(f"checks=pass:{c['pass']},fail:{c['fail']},pending:{c['pending']}")
    if gate.get("note"):
        parts.append(f"note={gate['note']}")
    return " ".join(parts)


def render(entry):
    d = entry["derived"]
    lines = [
        f"TASK: {entry['task_id']}",
        f"CURRENT: {_fmt_current(entry)}",
        f"BOARD: {_fmt_board(entry)}",
        f"herdr: {_fmt_herdr(entry)}",
        f"artifacts: {_fmt_artifacts(entry)}",
    ]
    for ev in entry["evidence"]:
        lines.append(f"  evidence: {ev}")
    lines.append(f"DERIVED: {d['state']} reason={d['reason']} confidence={d['confidence']}")
    return "\n".join(lines)


# ---------------------------------------------------------------- 全量视图

def task_dirs(home):
    if not os.path.isdir(home):
        return []
    out = []
    for name in sorted(os.listdir(home)):
        path = os.path.join(home, name)
        if not os.path.isdir(path) or name.startswith("."):
            continue
        # 任务目录的可靠标志：有 CURRENT 或 reports/
        if os.path.isfile(os.path.join(path, CURRENT_FILENAME)) or os.path.isdir(os.path.join(path, "reports")):
            out.append(name)
    return out


def inspect_all(home, repo):
    chats = herdr_chats()
    prs, gh_error = pr_map(repo)
    return [inspect_task(t, home, repo, chats=chats, prs=prs, gh_error=gh_error)
            for t in task_dirs(home)]


def render_table(entries):
    head = f"{'TASK':48} {'DERIVED':8} {'reason':15} {'conf':5} CURRENT  BOARD"
    lines = [head]
    for e in entries:
        d = e["derived"]
        cur = (e["current"] or {}).get("state") or "MISSING"
        badge = e["board"]["badge"] if e["board"] else "none"
        lines.append(f"{e['task_id']:48} {d['state']:8} {d['reason']:15} {d['confidence']:5} {cur:8} {badge}")
    return "\n".join(lines)


# ---------------------------------------------------------------- 入口

def main(argv):
    parser = argparse.ArgumentParser(prog="kos-state.py", description="KOS 任务三处状态对照（只读）")
    parser.add_argument("task_id", nargs="?")
    parser.add_argument("--all", action="store_true", help="全量表格")
    parser.add_argument("--stale", action="store_true", help="只列 STALE")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--home", default=DEFAULT_HOME, help="KOS 家目录（默认 $KOS_HOME 或 ~/.kos-work/Universe-Keyboard）")
    parser.add_argument("--repo", default=os.path.abspath(os.path.join(SCRIPT_DIR, "..", "..")), help="仓库路径（认领分支与 PR 用）")
    args = parser.parse_args(argv)

    if not args.task_id and not (args.all or args.stale):
        parser.error("需要 TASK-ID，或 --all / --stale")

    if args.task_id:
        entry = inspect_task(args.task_id, args.home, args.repo)
        if args.json:
            print(json.dumps(entry, ensure_ascii=False, indent=2))
        else:
            print(render(entry))
        return 0

    entries = inspect_all(args.home, args.repo)
    if args.stale:
        entries = [e for e in entries if e["derived"]["state"] == "STALE"]
    if args.json:
        print(json.dumps(entries, ensure_ascii=False, indent=2))
    else:
        print(render_table(entries))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
