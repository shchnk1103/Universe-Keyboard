#!/usr/bin/env python3
"""Unified O41 three-line renderer and conditional relay orchestrator."""
import argparse
import hashlib
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)

from clauses_spec import (PM_HANDOFF_ROLE, RELAY_SECTION_HEADING,
                          SUGGEST_SECTION_HEADINGS, THREE_LINE_FINAL_LABELS)
import kos_seat_guard  # KOS-DISPATCH-GUARD-TOOLIZE-001: dispatch seat guard
import kos_roles  # KOS-ROLE-VOCAB-ONE-SOURCE-001: the single role vocabulary
from kos_render import dispatch_block, entry_block, final_block  # noqa: F401
from kos_review_focus import parse_review_focus  # KOS-REVIEW-FOCUS-HEADER-TOLERANCE-001


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


# --- O207: department-pool authority (reuse kos-pm-next.py's spec) ---------

DEFAULT_KOS_HOME = os.path.expanduser("~/.kos-work/Universe-Keyboard")
PM_NEXT_TOOL_ENV = "KOS_PM_NEXT_TOOL"
DEFAULT_PM_NEXT_TOOL = os.path.join(DEFAULT_KOS_HOME, "tools", "kos-pm-next.py")

_PM_NEXT_MODULE = None


def _pm_next_tool_path():
    return Path(os.environ.get(PM_NEXT_TOOL_ENV) or DEFAULT_PM_NEXT_TOOL)


def _load_pm_next_module():
    """Load the external kos-pm-next.py module (O207).

    The PM dispatcher is the single authority for the 6-department-pool
    ROSTER.md spec; loading its load_department_pools here means the
    kos_handoff.py dispatch surfaces and kos-pm-next.py can never drift
    apart. The tool file is read-only for us — it is never modified.
    """
    global _PM_NEXT_MODULE
    if _PM_NEXT_MODULE is None:
        path = _pm_next_tool_path()
        if not path.is_file():
            raise ValueError(
                "STOPPED: 找不到外置 kos-pm-next.py（%s），无法按部门池规范校验派发块角色" % path)
        spec = importlib.util.spec_from_file_location("kos_pm_next_external", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        _PM_NEXT_MODULE = module
    return _PM_NEXT_MODULE


def _default_roster_path():
    env = os.environ.get("KOS_ROSTER")
    if env:
        return Path(env)
    if os.environ.get("KOS_HOME"):
        return Path(os.environ["KOS_HOME"]) / "KOS-ROLES-001" / "roles" / "ROSTER.md"
    return Path(DEFAULT_KOS_HOME) / "KOS-ROLES-001" / "roles" / "ROSTER.md"


def load_department_pools(roster_path=None):
    """O207: parse the six department pools from ROSTER.md via
    kos-pm-next.py's load_department_pools — same parsing, same 6-pool
    validation; its SystemExit-on-error contract is converted to ValueError.

    Roster resolution mirrors kos-pm-next.roster_path(): explicit path >
    KOS_ROSTER > KOS_HOME > ~/.kos-work default.  Tests inject /tmp
    fixtures via KOS_ROSTER; the real ledger is never written.
    """
    path = Path(roster_path) if roster_path else _default_roster_path()
    module = _load_pm_next_module()
    try:
        return module.load_department_pools(path)
    except SystemExit as exc:
        raise ValueError(
            "STOPPED: 部门池花名册解析失败（%s），拒绝生成派发块" % path) from exc


def _norm_role(text):
    return re.sub(r"\s+", "", (text or "").strip())


# KOS-ROLE-VOCAB-ONE-SOURCE-001：旧别名表与池键启发式搬到
# scripts/kos/kos_roles.py，本文件只转发。ROSTER.md 部门池表仍是唯一权威，
# 键只用于把历史别名与 GENERIC_BOARD_ROLES 职务名归一到标准部门池——
# 但「哪些写法算别名」从此只有一份，出块、报告 lint、看板、席位守卫共用。
def _pool_key(pool_name):
    """部门池键；口径见 kos_roles.pool_key（本函数保留为薄转发，语义不变）。"""
    return kos_roles.pool_key(pool_name)


def canonical_department_role(role, pools=None):
    """O207: map a role / duty / old alias / personal name to the standard
    ROSTER.md department-pool name, or fail closed (ValueError "STOPPED: …").

    `某人（职务）` composites resolve by the duty — the personal name is
    stripped and never reaches a rendered role line.  A bare personal name
    maps only when it belongs to exactly one pool; multi-pool members and
    unknown input are rejected: the dispatch block's role field must be a
    standard department name, never a person.
    """
    if pools is None:
        pools = load_department_pools()
    text = (role or "").strip()
    if not text:
        raise ValueError("STOPPED: 角色为空，派发块拒绝生成（角色字段必须是标准部门名）")
    by_norm = {_norm_role(name): name for name in pools}
    norm = _norm_role(text)
    if norm in by_norm:
        return by_norm[norm]
    key = kos_roles.alias_pool_key(text)
    if key:
        for name in pools:
            if _pool_key(name) == key:
                return name
    duty = None
    name_part = None
    if (text.endswith("）") or text.endswith(")")) and ("（" in text or "(" in text):
        open_idx = min(i for i in (text.find("（"), text.find("(")) if i != -1)
        inner = text[open_idx + 1:-1].strip()
        if inner:
            duty = inner
            name_part = text[:open_idx].strip()
    for candidate in (duty, name_part):
        if not candidate:
            continue
        try:
            return canonical_department_role(candidate, pools)
        except ValueError:
            continue
    members = {}
    for name, roster in pools.items():
        for person in roster:
            members.setdefault(_norm_role(person), []).append(name)
    hits = members.get(norm)
    if hits and len(hits) == 1:
        return hits[0]
    if hits and len(hits) > 1:
        raise ValueError(
            "STOPPED: %s 同属多个部门池（%s），无法唯一定位标准部门名；请改用部门池名派发"
            % (text, "、".join(hits)))
    raise ValueError(
        "STOPPED: 角色 %r 不是标准部门池名（%s），也不是可映射的个人名或旧别名；派发块拒绝生成"
        % (text, "、".join(pools)))


# KOS-BADGE-FIRST-TOOLIZE-001（Human 常设规则 2026-11-30 14:51）：派发块强制
# 页脚的单一事实源——(a) 本人原子领岗（实名、禁止代领）；(b) 终态报告落盘后
# 立即本人交牌（先交牌再转 Quality/下一步，Quality/后续步骤另行领牌，
# PM 不代收）。测试经 import 复用，不在 test_*.py 里硬编码本地路径。
BADGE_FIRST_CLAIM_HINT = (
    "领取：本人原子领岗——python3 ~/.kos-work/Universe-Keyboard/tools/kos-board.py"
    " claim --role <角色行的成员表角色> --task {task}；实名领取，禁止代领。"
)
BADGE_FIRST_RELEASE_HINT = (
    "终态报告落盘后立即本人交牌：python3 ~/.kos-work/Universe-Keyboard/tools/"
    "kos-board.py set <领到的实名> idle {task}；即使报告要转 Quality 复核或"
    "下一步另有安排，也必须先交牌——Quality/后续步骤另行领牌，PM 不代收。"
)


def canonical_member_role(role):
    """Resolve a pool to its shared member-table role, failing closed on drift."""
    pools = load_department_pools()
    pool = canonical_department_role(role, pools)
    spec = importlib.util.spec_from_file_location("kos_board_roles", os.path.join(SCRIPT_DIR, "kos-board.py"))
    board = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(board)
    rows = dict(board.roster(None, roster_path=_default_roster_path()))
    roles = {rows[name] for name in pools[pool] if name in rows}
    if len(roles) != 1:
        raise ValueError("STOPPED: 部门池成员表角色不唯一或缺失：%s" % pool)
    member_role = roles.pop()
    if not all(name in rows and board.role_matches(member_role, rows[name]) for name in pools[pool]):
        raise ValueError("STOPPED: 部门池成员不能用同一角色领取：%s" % pool)
    return member_role


def format_dispatch_block(task_name: str, role: str, packet_path, sha256: str,
                          members: Optional[str] = None,
                          department: Optional[str] = None) -> str:
    """O95: the single dispatch-block renderer shared by PM and employee relays.

    Fixed 5 clean lines (任务名/角色/包路径/SHA-256/授权，直接执行) with no
    outer fence; callers wrap as needed. relay-exec, relay-quality and the
    `dispatch` subcommand all route through here so one edit updates every
    dispatch surface.

    O105: `members` optionally attaches the department roster to the role
    line; `department` labels it (e.g. `Preflight 部门（Pete / Reed）`).

    O207: the role field is canonicalized against the ROSTER.md department
    pools (kos-pm-next.py's spec) before rendering — personal names and old
    aliases are mapped to the standard department name, unresolvable input
    raises ValueError so no block ever ships with a person on line 2.
    """
    role = canonical_member_role(role)
    role_line = f"角色：{role}"
    # KOS-BADGE-FIRST-TOOLIZE-001（Human 常设规则 2026-11-30 14:51）：任何
    # 派发块都必须带两行强制页脚——(a) 本人原子领岗（实名、禁止代领）；
    # (b) 终态报告落盘后立即本人交牌（先交牌再转 Quality/下一步，
    # Quality/后续步骤另行领牌，PM 不代收）。O95 的 5 行正文保持不动，
    # 页脚只增不删。文案单一事实源：模块级模板常量。
    footer = (
        BADGE_FIRST_CLAIM_HINT.format(task=task_name),
        BADGE_FIRST_RELEASE_HINT.format(task=task_name),
    )
    return "\n".join([
        f"任务：{task_name}",
        role_line,
        f"包路径：{packet_path}",
        f"SHA-256：{sha256}",
        "授权，直接执行",
        footer[0],
        footer[1],
    ])


def _join_fields(head, tail):
    head = (head or "").strip()
    tail = (tail or "").strip()
    if head and tail:
        return f"{head}，{tail}"
    return head or tail


KNOWN_ROLES = ("Alex", "Quinn", "Nick", "Lucy", "Cole", "Pete", "Wendy", "Ivy", "Jack")


def _extract_role_name(role_text):
    token = re.split(r"[\s（(：:,，]", (role_text or "").strip())[0]
    if token in KNOWN_ROLES:
        return token
    for role in KNOWN_ROLES:
        if re.search(rf"\b{re.escape(role)}\b", role_text or ""):
            return role
    return token


def _extract_entry_declared_roles(entry_path):
    with open(entry_path, encoding="utf-8") as f:
        head_lines = [next(f, "") for _ in range(10)]
    declared = []
    patterns = (
        re.compile(r"^#\s*([A-Za-z]+)\s*[：:]"),
        re.compile(r"(?:你的角色|角色)\s*[：:]?\s*([A-Za-z]+)"),
        re.compile(r"^派给\s*[：:]\s*([A-Za-z]+)"),
    )
    for line in head_lines:
        stripped = line.strip()
        for pat in patterns:
            m = pat.search(stripped)
            if m:
                declared.append(m.group(1))
    return declared


def _validate_render_handoff(status, next_role, entry_path, block_path):
    status_clean = (status or "").strip()
    has_entry = bool((entry_path or "").strip())
    has_block = bool((block_path or "").strip())
    if status_clean not in ("DONE", "PASS") and (has_entry or has_block):
        raise ValueError(
            f"STOPPED: non-passing status ({status_clean}) cannot dispatch a next-station entry; hand back to Jack（PM）"
        )
    if has_entry:
        expected_role = _extract_role_name(next_role)
        declared_roles = _extract_entry_declared_roles(entry_path)
        if declared_roles and expected_role not in declared_roles:
            raise ValueError(
                f"STOPPED: entry_path role mismatch: next_role={next_role} does not match {entry_path}"
            )


def render_three_line(status, summary, next_role, next_detail, report_path, entry_path=None, task_title=None, block_path=None, block_role=None):
    _validate_render_handoff(status, next_role, entry_path, block_path)
    real_report = os.path.realpath(report_path)
    report_sha = _sha256(real_report)
    l1, l2, l3 = THREE_LINE_FINAL_LABELS
    line1_body = _join_fields(status, summary)
    role_s = (next_role or "").strip()
    detail_s = (next_detail or "").strip()
    if role_s and detail_s and detail_s.startswith(role_s):
        line2_body = detail_s
    else:
        line2_body = _join_fields(role_s, detail_s)
    block_owner = (block_role or role_s).strip() or role_s
    if block_path:
        with open(block_path, encoding="utf-8") as block_file:
            block = block_file.read().rstrip("\r\n")
    elif entry_path:
        real_entry = os.path.realpath(entry_path)
        block = entry_block(block_owner, task_title or detail_s, real_entry, _sha256(real_entry), fenced=False)
    else:
        block = final_block(block_owner, detail_s, real_report, report_sha, fenced=False)
    return "\n\n".join([
        f"{l1}{line1_body}", f"{l2}{line2_body}",
        f"{l3}{real_report}（SHA-256 {report_sha}）", f"```text\n{block}\n```",
    ])


def _parse_report(report_path):
    text = open(report_path, encoding="utf-8").read()
    lines = text.splitlines()
    status = lines[0].strip().split()[0] if lines and lines[0].strip() else ""
    next_role = ""
    if RELAY_SECTION_HEADING in text:
        sec = text.split(RELAY_SECTION_HEADING, 1)[1]
        m = re.search(r"next_role[^\n:：]*[:：]\s*`?([^\n`]+)", sec)
        if m:
            next_role = m.group(1).strip()
    return status, next_role


def cmd_render(args):
    if not os.path.isfile(args.report_path):
        print(f"STOPPED: report not found: {args.report_path}", file=sys.stderr)
        return 2
    for path in (args.entry_path, args.block_path):
        if path and not os.path.isfile(path):
            print(f"STOPPED: file not found: {path}", file=sys.stderr)
            return 2
    try:
        output = render_three_line(
            args.status, args.summary, args.next_role, args.next_detail, args.report_path,
            args.entry_path, args.task_title, args.block_path,
        )
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    print(output)
    return 0


def cmd_handoff(args):
    if not os.path.isfile(args.report_path):
        print(f"STOPPED: report not found: {args.report_path}", file=sys.stderr)
        return 2

    lint_cmd = [
        sys.executable,
        "-I",
        "-B",
        os.path.join(SCRIPT_DIR, "kos-report-lint.py"),
        "--require-o41",
        args.report_path,
    ]
    lint_res = subprocess.run(lint_cmd, capture_output=True, text=True)
    if lint_res.returncode != 0:
        sys.stderr.write(lint_res.stdout + lint_res.stderr)
        return lint_res.returncode

    status, report_next_role = _parse_report(args.report_path)
    is_success = status in ("DONE", "PASS")
    can_relay_next = (
        is_success
        and not args.terminal
        and args.next_pkg
        and args.next_params
        and args.next_block
        and args.next_role
        and args.next_step
        and args.auth_path
        and os.path.isfile(args.auth_path)
    )

    if can_relay_next:
        block_cmd = [
            "bash",
            os.path.join(SCRIPT_DIR, "kos-block.sh"),
            args.next_role,
            args.next_step,
            args.next_pkg,
            args.next_params,
            args.next_block,
            "--task-dir",
            args.task_dir,
            "--task-id",
            args.task_id,
            "--active-step",
            args.next_step,
            "--role",
            args.next_role,
            "--auth-path",
            args.auth_path,
            "--expect-rev",
            str(args.expect_rev),
            "--claim-id",
            args.claim_id,
            "--updated-by",
            args.updated_by,
        ]
        res = subprocess.run(block_cmd, capture_output=True, text=True)
        if res.returncode != 0:
            sys.stderr.write(res.stdout + res.stderr)
            return res.returncode
        next_role_out = args.next_role
        next_detail = f"块已生成未派发（待 Human 通知），入口 {os.path.realpath(args.task_dir)}/CURRENT.json"
    elif is_success and args.terminal:
        comp_cmd = [
            sys.executable,
            "-I",
            "-B",
            os.path.join(SCRIPT_DIR, "kos_current.py"),
            "complete",
            "--task-dir",
            args.task_dir,
            "--expect-rev",
            str(args.expect_rev),
            "--claim-id",
            args.claim_id,
            "--updated-by",
            args.updated_by,
        ]
        res = subprocess.run(comp_cmd, capture_output=True, text=True)
        if res.returncode != 0:
            sys.stderr.write(res.stdout + res.stderr)
            return res.returncode
        next_role_out = report_next_role or f"{PM_HANDOFF_ROLE}（PM）"
        next_detail = "已完成当前阶段，等待 Human / PM 后续决定"
    else:
        reason = args.reason or (f"status={status}" if not is_success else "missing next-station authorization")
        upg_cmd = [
            sys.executable,
            "-I",
            "-B",
            os.path.join(SCRIPT_DIR, "kos_current.py"),
            "upgrade",
            "--task-dir",
            args.task_dir,
            "--expect-rev",
            str(args.expect_rev),
            "--claim-id",
            args.claim_id,
            "--updated-by",
            args.updated_by,
            "--reason",
            reason,
        ]
        res = subprocess.run(upg_cmd, capture_output=True, text=True)
        if res.returncode != 0:
            sys.stderr.write(res.stdout + res.stderr)
            return res.returncode
        next_role_out = f"{PM_HANDOFF_ROLE}（PM）"
        next_detail = f"已升级至 PM（{reason}），未生成下一站入口"

    print(render_three_line(status, args.summary, next_role_out, next_detail, args.report_path,
                            block_path=args.next_block if can_relay_next else None))
    return 0




DEFAULT_IDENTITY = "Cowork 3P <cowork-3p@localhost>"
FORBIDDEN_WORDS = ("git push", "pr_flow.py", "--merge")


def _relay_check_identity(repo: str, expect: str) -> tuple[bool, str]:
    result = subprocess.run(
        [sys.executable, "-I", os.path.join(SCRIPT_DIR, "check_identity.py"),
         "--repo", repo, "--expect", expect, "--rev", "HEAD"],
        capture_output=True, text=True)
    ok = result.returncode == 0 and "IDENTITY_MATCH" in result.stdout
    return ok, (result.stdout + result.stderr).strip()


TASK_ID_RE = re.compile(r"KOS-[A-Za-z0-9-]+")


def _relay_pick(board: str, board_args_json: str, excludes: list[str], role: str = "quality") -> tuple[Optional[str], str]:
    return _relay_pick_with_reserve(board, board_args_json, excludes, role=role, reserve_task=None)


def _relay_pick_with_reserve(board: str, board_args_json: str, excludes: list[str], role: str = "quality",
                             reserve_task: Optional[str] = None, env: Optional[dict] = None) -> tuple[Optional[str], str]:
    """Pick a specialist, optionally reserving them for a task.

    O108: the plain pick runs first and is fully validated (parse + exclude
    check) BEFORE the board is asked to write 已预占, so a failed or rejected
    pick (NONE, fallback line, excluded name) never leaves a dirty reserve
    row behind.  The reserve is only requested after validation passes, and
    a board that does not know --reserve (older stubs) keeps the plain pick.
    """
    if reserve_task and not TASK_ID_RE.fullmatch(reserve_task):
        reserve_task = None  # only genuine KOS task ids reserve; scratch paths stay read-only
    clean_excludes = [e for e in dict.fromkeys(e.strip() for e in excludes) if e]
    base_argv = [board] + json.loads(board_args_json) + ["pick", "--role", role, "--exclude", ",".join(clean_excludes)]

    def run(argv: list[str]) -> subprocess.CompletedProcess:
        return subprocess.run(argv, capture_output=True, text=True, env=env)

    result = run(base_argv)
    first = (result.stdout or "").strip().splitlines()
    line = first[0].strip() if first else ""
    if result.returncode != 0 or not line.startswith("PICK ["):
        return None, line or (result.stderr or "pick failed").strip()
    match = re.match(r"PICK \[[^\]]+\]:\s*(\S+?)（", line)
    if not match:
        return None, "unparsed pick line: " + line
    name = match.group(1)
    if any(name == e.strip() for e in excludes):
        return None, f"picked {name} is excluded"
    if reserve_task:
        reserve = run(base_argv + ["--reserve", reserve_task])
        if reserve.returncode != 0 and "unrecognized" in (reserve.stderr or ""):
            print("# NOTE: board tool rejected --reserve, retrying without it", file=sys.stderr)
        elif reserve.returncode != 0:
            # Board state moved between the two calls; refuse rather than
            # hand off a person the board did not actually reserve.
            return None, (reserve.stdout or reserve.stderr or "reserve failed").strip()
        else:
            reserved = re.search(r"RESERVE:\s*(\S+?)\s*->", reserve.stdout or "")
            if reserved and reserved.group(1) != name:
                return None, f"board reserved {reserved.group(1)} instead of validated pick {name}"
    return name, line


GENERIC_BOARD_ROLES = {
    "Quality Reviewer": "quality",
    "Quality": "quality",
    "Preflight Reviewer": "preflight",
    "Preflight": "preflight",
    "Executor（代码）": "code",
    "Executor（记录/文档）": "doc",
    "Architect": "architect",
    "独立 Architecture 审查": "architect",
}
FALLBACK_QUALITY_EXCLUDES = ["Cole", "Pete", "Ivy"]


def _identity_name(path: Path) -> Optional[str]:
    """Extract the role-holder name from a report's line 2 (`Name（role）…`)."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return None
    if len(lines) < 2:
        return None
    m = re.match(r"^\s*([A-Za-z][A-Za-z0-9_-]*)（", lines[1].strip())
    return m.group(1) if m else None


def _collect_participant_names(report: Path, extra_patterns: tuple[str, ...] = ()) -> list[str]:
    """Names of people who already worked on this task, from report line-2 fields."""
    candidates = [report]
    seen = {report.resolve()}
    for pattern in extra_patterns:
        for p in sorted(report.parent.glob(pattern)):
            r = p.resolve()
            if r not in seen:
                seen.add(r)
                candidates.append(p)
    names: list[str] = []
    for p in candidates:
        name = _identity_name(p)
        if name and name not in names:
            names.append(name)
    return names


def _split_next_role(next_role: str) -> tuple[Optional[str], str]:
    """Split `Maya（Quality Reviewer）` into (name, duty). A bare duty has no name."""
    head = re.split(r"[，,]", (next_role or "").strip(), maxsplit=1)[0].strip()
    match = re.match(r"^([A-Za-z][A-Za-z0-9_-]*)（([^）]+)）$", head)
    if match:
        return match.group(1), match.group(2).strip()
    return None, head


def _board_roles_dir(args) -> str:
    explicit = getattr(args, "board_roles_dir", None)
    if explicit:
        return explicit
    if os.environ.get("KOS_HOME"):
        return os.path.join(os.environ["KOS_HOME"], "KOS-ROLES-001")
    return os.path.expanduser("~/.kos-work/Universe-Keyboard/KOS-ROLES-001")


def _board_slot_state(args, name: str) -> Optional[str]:
    """Current BOARD.md slot for `name`, or None when the board cannot be read."""
    path = os.path.join(_board_roles_dir(args), "BOARD.md")
    try:
        lines = open(path, encoding="utf-8")
    except OSError:
        return None
    with lines:
        for line in lines:
            cols = [part.strip() for part in line.strip().strip("|").split("|")]
            if len(cols) >= 2 and cols[0] == name:
                return cols[1]
    return None


def _auto_pick_next_role(args, report: Path, status: str, next_role: str) -> str:
    """Fill a bare duty, or move a busy named person, to the longest-idle peer.

    Jack（PM） stays put. A missing or failing board tool keeps the original
    text and never fails the handoff (O85).
    """
    if status not in ("DONE", "PASS"):
        return next_role
    name, duty = _split_next_role(next_role)
    if name == PM_HANDOFF_ROLE or duty == "PM":
        return next_role
    board_role = GENERIC_BOARD_ROLES.get(duty)
    if not board_role:
        return next_role
    excludes = _collect_participant_names(report)
    if name:
        # A concrete person is only replaced while their slot is busy or reserved.
        state = _board_slot_state(args, name)
        if state not in ("工作中", "已预占"):
            return next_role
        if name not in excludes:
            excludes.append(name)
    if not getattr(args, "board", None):
        return next_role
    task_id = report.parent.parent.name
    try:
        picked, pick_line = _relay_pick_with_reserve(
            args.board, args.board_args, excludes, role=board_role, reserve_task=task_id)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"# NOTE: auto-pick kept next_role={next_role}: {exc}", file=sys.stderr)
        return next_role
    if not picked:
        print(f"# NOTE: auto-pick kept next_role={next_role}: {pick_line}", file=sys.stderr)
        return next_role
    return f"{picked}（{duty}）"


_GRADE_RE = (
    # 包头档位 (Chinese) and `Tier` (English) are equivalent header labels
    # (Quality Observation #1, KOS-ENGLISH-AND-RELAY-RULE-001). An optional
    # parenthetical such as `Tier (包头档位)` may follow the label.
    r"(?:包头档位|\bTier\b)\s*(?:\([^)\n]*\))?[**：: \t]*"
    r"(?:`([^`\n]+)`|([a-z][a-z0-9-]*)(?=[ \t（(\n]|$))"
)


def _packet_grade(packet_text: str) -> str:
    match = re.search(_GRADE_RE, packet_text)
    return (match.group(1) or match.group(2)).strip() if match else ""


# KOS-PM-OFFLOAD-P2-001: English `Review Focus` is an equivalent alias of
# `复核重点` in packet section lookup (pm-playbook.md rule 8 makes `Review
# Focus:` the mandatory packet header for new packets).  The heading may be
# bold or plain, carry an optional parenthetical (`Review Focus (`复核重点`)`,
# `Review Focus（复核重点）`) and a list bullet; the body lines follow the
# original `**复核重点**` shape (at least two spaces of indentation).
#
# KOS-PM-OFFLOAD-P2-LAND-001 (B1): packets in the live ledger separate the
# heading from its body with a blank line, and a few keep blank lines inside
# the body.  A single-newline rule refused 26 real packets that the pre-merge
# extractor accepted, so both gaps are tolerated explicitly here.
_REVIEW_FOCUS_RE = re.compile(
    r"^[ \t]*(?:[-*][ \t]+)?(?:\*\*)?"
    r"(?:Review Focus|复核重点)"
    r"[ \t]*(?:（[^）\n]*）|\([^)\n]*\))?"
    r"(?:\*\*)?"
    r"[ \t]*[：:][ \t]*\n"
    r"(?:[ \t]*\n)*"
    r"((?:[ \t]{2,}[^\n]*(?:\n|$))"
    r"(?:(?:[ \t]*\n)*[ \t]{2,}[^\n]*(?:\n|$))*)",
    re.MULTILINE,
)


def _extract_review_focus(packet_text: str) -> Optional[str]:
    """Return the packet's Review Focus / 复核重点 body, or None when absent."""
    match = _REVIEW_FOCUS_RE.search(packet_text or "")
    return match.group(1).rstrip("\n") if match else None


def _incremented_relay_path(path: Path) -> Path:
    """O108: never overwrite an existing relay block; bump a numbered suffix
    (quality-relay-block.md -> quality-relay-block-2.md -> -3.md ...)."""
    base = re.sub(r"-\d+$", "", path.stem)
    n = 1
    while True:
        n += 1
        candidate = path.with_name(f"{base}-{n}{path.suffix}")
        if not candidate.exists():
            return candidate


def _dept_claim_command(args, role: str, task_id: str, excludes: list[str]) -> str:
    """O129: the department-pool claim hint carried by every direct-relay packet.

    不点名具体接班人：接单者开工前用 kos-board.py claim 对部门池原子领牌；
    前序参与者经 --exclude 提示保留（排除名单，不是指定接班人）。
    """
    argv = [args.board] + json.loads(args.board_args) + [
        "claim", "--role", role, "--task", task_id]
    clean = [e for e in dict.fromkeys(e.strip() for e in excludes) if e]
    if clean:
        argv += ["--exclude", ",".join(clean)]
    return shlex.join(argv)


def cmd_relay_quality(args):
    pm = "Jack（PM）"

    def back(reason: str):
        print(f"STOPPED: relay-quality falls back to {pm}: {reason}", file=sys.stderr)
        return 1

    packet_text = Path(args.packet).read_text(encoding="utf-8")
    grade = _packet_grade(packet_text)
    profile = TIER_PROFILES.get(grade)
    if not profile or "relay-quality" not in profile["relays"]:
        return back(f"packet grade {grade or '(none)'} does not allow relay-quality")
    if grade == "feature":
        reason = _check_feature_arch_gate(packet_text)
        if reason:
            return back(f"feature arch gate failed: {reason}")
    review_focus = parse_review_focus(packet_text)
    if not review_focus:
        return back("packet has no 复核重点 section")

    report = Path(args.report)
    report_text = report.read_text(encoding="utf-8")
    status = report_text.splitlines()[0].strip().split()[0] if report_text.strip() else ""
    if status != "DONE":
        return back(f"report status is {status}, not DONE")
    lint = subprocess.run([sys.executable, "-I", "-B", os.path.join(SCRIPT_DIR, "kos-report-lint.py"), str(report)],
                          capture_output=True, text=True)
    if lint.returncode != 0:
        return back("report lint failed: " + (lint.stdout + lint.stderr).strip().splitlines()[-1] if (lint.stdout + lint.stderr).strip() else "report lint failed")

    git = lambda *a: subprocess.run(["git", "-C", args.repo, *a], capture_output=True, text=True)
    count = git("rev-list", "--count", f"{args.base}..HEAD")
    if count.returncode != 0 or count.stdout.strip() != "1":
        return back(f"expected exactly 1 commit since {args.base}, got {count.stdout.strip() or count.stderr.strip()}")
    commit = git("rev-parse", "HEAD").stdout.strip()

    ok, detail = _relay_check_identity(args.repo, args.expect_identity)
    if not ok:
        return back("identity mismatch: " + detail)

    files_out = git("diff", "--name-only", args.base, "HEAD")
    files = [line for line in files_out.stdout.splitlines() if line.strip()]
    for path in files:
        m = re.search(re.escape(path) + r"[^\n]{0,40}?SHA-256[ ：:]*`?([0-9a-f]{64})", report_text)
        if not m:
            continue
        digest = hashlib.sha256(open(os.path.join(args.repo, path), "rb").read()).hexdigest()
        if digest != m.group(1):
            return back(f"log SHA mismatch for {path}")

    for word in FORBIDDEN_WORDS:
        if word in report_text:
            return back(f"report mentions forbidden word: {word}")

    excludes = list(FALLBACK_QUALITY_EXCLUDES)
    for name in _collect_participant_names(report, extra_patterns=("preflight*.md",)):
        if name not in excludes:
            excludes.append(name)
    # O129: department-pool dispatch — no named pick, no busy reserve; the
    # taker claims the quality department atomically before starting.
    out = Path(args.out) if getattr(args, "out", None) else Path(args.packet).parent / "quality-relay-block.md"
    if out.exists():
        out = _incremented_relay_path(out)
    task_id = Path(args.packet).parent.parent.name

    log_shas = re.findall(r"(/[^\s`（）()]+?\.(?:log|txt|md|json|patch))[^\n]{0,40}?SHA-256[ ：:]*`?([0-9a-f]{64})", report_text)
    log_list = "\n".join(f"- {p}（SHA-256 `{h}`）" for p, h in log_shas) or "（无）"
    file_list = "\n".join(f"- {path}" for path in files) or "（无）"
    quality_report = report.parent / f"quality-{Path(args.packet).stem}.md"
    template = Path(SCRIPT_DIR, "quality_relay_template.md").read_text(encoding="utf-8")
    claim_cmd = _dept_claim_command(args, "quality", task_id, excludes)
    block = (template
             .replace("{TASK}", Path(args.packet).stem)
             .replace("{DEPT}", QUALITY_DEPT_LABEL)
             .replace("{CLAIM}", claim_cmd)
             .replace("{BASE}", args.base)
             .replace("{COMMIT}", commit)
             .replace("{WORKTREE}", str(Path(args.repo).resolve()))
             .replace("{PACKET}", str(Path(args.packet).resolve()))
             .replace("{PACKET_SHA}", hashlib.sha256(Path(args.packet).read_bytes()).hexdigest())
             .replace("{QUALITY_REPORT}", str(quality_report.resolve()))
             .replace("{EXCLUDES}", "、".join(excludes))
             .replace("{EXEC_REPORT}", str(report.resolve()))
             .replace("{EXEC_REPORT_SHA}", hashlib.sha256(report.read_bytes()).hexdigest())
             .replace("{FILE_LIST}", file_list)
             .replace("{LOG_SHA_LIST}", log_list)
             .replace("{REVIEW_FOCUS}", review_focus))
    out_sha = hashlib.sha256(block.encode("utf-8")).hexdigest()
    # O207: render the suggestion before writing anything, so an
    # uncanonicalizable role fails closed without leaving a block behind.
    try:
        suggestion = format_dispatch_block(Path(args.packet).stem, QUALITY_DEPT_LABEL,
                                           out.resolve(), out_sha)
    except ValueError as exc:
        return back(str(exc))
    out.write_text(block, encoding="utf-8")
    print(f"交回：{QUALITY_DEPT_LABEL}（Quality Reviewer）")
    print(f"事项：直通质检 {Path(args.packet).stem}（部门池派发，接单者开工前原子领牌）")
    print(f"质检块：{out.resolve()}（SHA-256 {out_sha}）")
    print(f"```text\n{suggestion}\n```")
    warning = _suggest_pending_warning(str(report), force=True)
    if warning:
        print(warning)
    _print_anti_wrap_note()
    return 0


def _check_feature_arch_gate(packet_text: str) -> Optional[str]:
    """Feature-grade arch gate (O92 RS-2 + m2): the packet's 冻结输入 section
    must contain arch-* report frozen inputs as same-line backtick pairs
    (path + 64-hex SHA-256), the file's real SHA-256 must match, and the
    report's first line must be PASS.  Returns a stop reason or None.

    Applied to BOTH relay-exec and relay-quality under the feature grade so
    starting directly from relay-quality cannot bypass the arch gate.
    """
    if "冻结输入" not in packet_text:
        return "packet has no 冻结输入 section (feature grade requires frozen arch-* report)"
    section = packet_text.split("冻结输入", 1)[1]
    for heading in re.finditer(r"^#{1,6} ", section, re.MULTILINE):
        section = section[:heading.start()]
        break
    pairs = re.findall(r"`([^`\n]+/arch-[^`\n]*\.md)`[^`\n]{0,80}?`([0-9a-f]{64})`", section)
    if not pairs:
        return ("packet 冻结输入 has no arch-* report path+SHA-256 backtick pair "
                "(same-line backtick format required)")
    last_reason = None
    for path, digest in pairs:
        p = Path(path.strip())
        if not p.is_file():
            last_reason = f"arch report file missing: {path}"
            continue
        actual = _sha256(str(p))
        if actual != digest:
            return f"arch report SHA-256 mismatch: {path} (declared {digest[:8]}, actual {actual[:8]})"
        first_line = ""
        with open(p, encoding="utf-8") as f:
            for line in f:
                if line.strip():
                    first_line = line.strip().split()[0]
                    break
        if first_line != "PASS":
            return f"arch report first line is {first_line or '(empty)'}, not PASS: {path}"
        last_reason = None
        break
    return last_reason


# --- KOS-PM-OFFLOAD-P2-001: relay-publish -----------------------------------

PUBLISH_DEPT_LABEL = "Publish 部门"
PUBLISH_PARAMS_HEADING = "## Publish 接力参数（机器可读）"
PUBLISH_PARAM_KEYS = ("branch", "commit", "pr", "worktree", "forbidden", "report_path")
PUBLISH_TASK_ID_RE = re.compile(r"[A-Z][A-Z0-9]*(?:-[A-Z0-9]+)+")

# Unfilled template placeholders (fail-closed): the exact placeholder values the
# Quality report template emits (kos-report-template.py publish_params_footer,
# zh + en) plus generic fill-in markers. A params value matching any of these
# means the Quality report was frozen with an unfilled footer — relay-publish
# refuses to guess (P16) and stops.
_UNFILLED_PLACEHOLDER_LITERALS = frozenset({
    "填写接力分支名", "填写接力提交完整 SHA", "填写 PR 编号或 new",
    "填写工作树路径", "填写禁止项，逗号分隔；无则写 none", "填写本报告绝对路径",
    "branch to relay", "full commit SHA to relay", "PR number or new",
    "worktree path", "forbidden items, comma-separated; write none if empty",
    "absolute path of this report",
})
_UNFILLED_PLACEHOLDER_PATTERNS = (
    re.compile(r"填写"),
    re.compile(r"fill\s+in", re.IGNORECASE),
    re.compile(r"\bTBD\b", re.IGNORECASE),
)


def _is_unfilled_placeholder(value: str) -> bool:
    text = (value or "").strip().strip("`").strip()
    if not text:
        return True
    if text in _UNFILLED_PLACEHOLDER_LITERALS:
        return True
    return any(pattern.search(text) for pattern in _UNFILLED_PLACEHOLDER_PATTERNS)


def _parse_publish_params(report_text: str):
    """Parse the machine-readable Publish relay footer (P1 contract, §2 gate 4).

    Returns (values, None) or (None, stop-reason). Only the fenced block under
    the fixed heading is read — never prose (design-kos-pm-offload-r1.md §2).
    """
    lines = report_text.split("\n")
    start = None
    for i, line in enumerate(lines):
        if re.match(r"^ {0,3}##[ \t]+Publish 接力参数（机器可读）(?:[ \t]+#+)?[ \t]*$", line):
            start = i
            break
    if start is None:
        return None, f"report has no {PUBLISH_PARAMS_HEADING} footer"
    values = {}
    in_fence = False
    for line in lines[start + 1:]:
        stripped = line.strip()
        if not in_fence:
            if stripped.startswith("```"):
                in_fence = True
            continue
        if stripped.startswith("```"):
            break
        kv = re.match(r"([A-Za-z_]+)\s*[：:]\s*(.*)", stripped)
        if kv:
            values[kv.group(1)] = kv.group(2).strip()
    return values, None


def _kos_home() -> Path:
    return Path(os.environ.get("KOS_HOME") or DEFAULT_KOS_HOME)


def _publish_packet_text(task_id: str, tier: str, commit: str, branch: str,
                         worktree: str, pr: str, forbidden: str,
                         quality_report: Path, quality_report_sha: str,
                         focus: str, claim_cmd: str) -> str:
    """Gate 6: the Publish packet, O153 anatomy + design §2 frozen clauses."""
    publish_report_path = (_kos_home() / task_id / "reports"
                           / f"publish-{task_id.lower()}.md")
    lines = [
        "角色：Publish 部门（你不是 PM）",
        f"任务：{task_id}（发布已通过独立复核的实现）",
        "",
        f"- **包头档位**：`{tier}`",
        f"- **开工领牌（O129，接单者开工前原子领牌）**：`{claim_cmd}`",
        "- **复核重点**：",
    ]
    lines += [f"  {line}" for line in focus.splitlines()]
    lines += [
        "",
        "## 0. 冻结输入",
        "",
        f"- Quality PASS：`{quality_report.resolve()}`（SHA-256 `{quality_report_sha}`，开工复算，不符即停）",
        f"- 期望提交：`{commit}`",
        f"- 分支：`{branch}`",
        f"- 工作树：`{worktree}`",
        f"- PR：`{pr}`",
        "",
        "## 1. 允许",
        "",
        f"非 force 推送分支 `{branch}`。PR 为编号时可用 `gh pr view {pr}` 只读核对 head；PR 为 new 时允许创建新 PR。CI 只观察，不重跑、不改测试。",
        "",
        "## 2. 禁止",
        "",
        "不合并（不 `gh pr merge`）。不 force push。不改提交。不快进主检出。不删分支。写入被拒就停。",
    ]
    if forbidden and forbidden.lower() != "none":
        items = "、".join(item.strip() for item in forbidden.split(",") if item.strip())
        if items:
            lines.append(f"追加禁止（来自 Quality 报告接力参数）：{items}。")
    lines += [
        "",
        "## 3. 报告",
        "",
        f"报告写入：`{publish_report_path.resolve()}`",
        f"授权原文另存 `reports/human-authorization-{task_id.lower()}-issued.md`。",
        "首行 `DONE` / `STOPPED` / `BLOCKED`。第二行写实名和部门。",
        "写明推送前后 PR head、CI 结论。",
        "最终消息只写：状态、报告路径、SHA-256。",
        "",
    ]
    return "\n".join(lines)


def cmd_relay_publish(args):
    """KOS-PM-OFFLOAD-P2-001: Quality PASS → frozen Publish packet (design §2).

    PM-invoked generator (H7/H8/H9): it never dispatches anything — it only
    authors + hashes the Publish packet and renders the 5-line block through
    format_dispatch_block. Every gate failure prints STOPPED and writes
    nothing (no partial output).
    """
    pm = "Jack（PM）"

    def back(reason: str):
        print(f"STOPPED: relay-publish falls back to {pm}: {reason}", file=sys.stderr)
        return 1

    # --- gate 1: report first line is PASS + line-2 identity ----------------
    report = Path(args.report)
    if not report.is_file():
        return back(f"report not found: {args.report}")
    status, _ = _parse_report(str(report))
    if status != "PASS":
        return back(f"report status is {status or '(empty)'}, not PASS")
    actor = _identity_name(report)
    if not actor:
        return back("report line 2 has no identity (Name（部门）…)")

    # --- gate 2: recompute the report SHA-256 now and freeze it -------------
    report_sha = hashlib.sha256(report.read_bytes()).hexdigest()

    git = lambda *a: subprocess.run(["git", "-C", args.repo, *a],
                                    capture_output=True, text=True)

    # --- gate 3: origin/main must not have drifted since the frozen baseline -
    fetch = git("fetch", "origin")
    if fetch.returncode != 0:
        return back("git fetch origin failed: "
                    + (fetch.stderr or fetch.stdout).strip())
    main_rev = git("rev-parse", "--verify", "--quiet", "origin/main")
    main_sha = main_rev.stdout.strip()
    if main_rev.returncode != 0 or not main_sha:
        return back("cannot resolve origin/main after fetch")
    if args.base != main_sha:
        return back(
            f"origin/main drifted since the quality review baseline "
            f"(frozen {args.base}, now {main_sha}); re-run the Quality review "
            f"on the new baseline before publishing")

    # --- gate 4: params footer + placeholders + git reachability checks ------
    params, err = _parse_publish_params(report.read_text(encoding="utf-8"))
    if err:
        return back(err)
    for key in PUBLISH_PARAM_KEYS:
        value = (params.get(key) or "").strip()
        if not value:
            return back(f"publish params key empty or missing: {key}")
        if _is_unfilled_placeholder(value):
            return back(
                f"publish params key {key} is an unfilled template "
                f"placeholder: {value}")
    branch, commit = params["branch"], params["commit"]
    worktree, pr = params["worktree"], params["pr"]
    forbidden = params["forbidden"]
    if not re.fullmatch(r"#?\d+|[Nn]ew", pr):
        return back(f"publish params pr must be a PR number or 'new': {pr}")
    branch_rev = git("rev-parse", "--verify", "--quiet", f"{branch}^{{commit}}")
    if branch_rev.returncode != 0:
        return back(f"branch not resolvable in repo: {branch}")
    ancestor = git("merge-base", "--is-ancestor", commit, branch)
    if ancestor.returncode != 0:
        return back(f"commit {commit} is not reachable on branch {branch}")
    wt_out = git("worktree", "list", "--porcelain")
    registered = set()
    for line in wt_out.stdout.splitlines():
        if line.startswith("worktree "):
            registered.add(os.path.realpath(line[len("worktree "):].strip()))
    if os.path.realpath(worktree) not in registered:
        return back(f"worktree not in git worktree list: {worktree}")

    # --- gate 5: tier from the source task's packet head, inherited verbatim -
    instructions_dir = report.parent.parent / "instructions"
    packets = []
    if instructions_dir.is_dir():
        packets = sorted(instructions_dir.glob("*.md"),
                         key=lambda p: p.stat().st_mtime)
    if not packets:
        return back(f"cannot locate the source task packet under {instructions_dir}")
    tier = _packet_grade(packets[-1].read_text(encoding="utf-8"))
    if tier not in TIER_PROFILES:
        return back(f"source packet tier unknown: {tier or '(none)'}")

    # --- gate 6: generate the packet (all gates passed before any write) -----
    task_id = (args.task or "").strip()
    if not PUBLISH_TASK_ID_RE.fullmatch(task_id):
        return back(f"--task is not a KOS-style task id: {task_id}")
    packet_path = _kos_home() / task_id / "instructions" / f"publish-{task_id.lower()}.md"
    if packet_path.exists():
        return back(f"publish packet already exists (write-once freeze): {packet_path}")
    focus = (args.focus or "").strip() or "\n".join([
        "1. 推送的提交与冻结的 commit 一致，非 force 推送。",
        "2. 不合并；CI 结论只观察、如实记录。",
    ])
    claim_cmd = _dept_claim_command(args, "publish", task_id, [actor])
    text = _publish_packet_text(
        task_id, tier, commit, branch, worktree, pr, forbidden,
        report, report_sha, focus, claim_cmd)
    packet_sha = hashlib.sha256(text.encode("utf-8")).hexdigest()

    # --- gate 7: render the 5-line block before writing anything -------------
    try:
        block = format_dispatch_block(task_id, PUBLISH_DEPT_LABEL,
                                      packet_path.resolve(), packet_sha)
    except ValueError as exc:
        return back(str(exc))
    packet_path.parent.mkdir(parents=True, exist_ok=True)
    packet_path.write_text(text, encoding="utf-8")
    print("结论：PASS")
    print(f"Publish 包：{packet_path.resolve()}（SHA-256 {packet_sha}）")
    print(f"来源：Quality PASS {report.resolve()}（SHA-256 {report_sha}，复核人 {actor}）")
    print(f"目标：分支 {branch}，提交 {commit}，PR {pr}，档位 {tier}")
    print(f"```text\n{block}\n```")
    _print_anti_wrap_note()
    return 0


TIER_PROFILES = {
    "doc-light": {
        "role": "doc",
        "stations": ["PM 写包", "实现·文档", "PM 终审", "发布*", "合并*"],
        "preflight": False,
        "red_tests": False,
        "independent_review": False,
        "relays": [],
    },
    "doc-rule": {
        "role": "doc",
        "stations": ["PM 写包", "预检", "实现·文档", "PM 终审", "发布*", "合并*"],
        "preflight": True,
        "red_tests": False,
        "independent_review": False,
        "relays": ["relay-exec"],
    },
    "code-fix": {
        "role": "code",
        "stations": ["PM 写包", "预检", "实现·代码（红测）", "独立复核", "PM 终审", "发布*", "真机(Human)*", "合并*"],
        "preflight": True,
        "red_tests": True,
        "independent_review": True,
        "relays": ["relay-exec", "relay-quality"],
    },
    "feature": {
        "role": "code",
        "stations": ["设计(Nick)", "架构审查(Alex)", "PM 写包", "预检", "实现·代码", "独立复核", "PM 终审", "发布*", "真机(Human)*", "合并*"],
        "preflight": True,
        "red_tests": True,
        "independent_review": True,
        "relays": ["relay-exec", "relay-quality"],
    },
}


def cmd_profile(args):
    pm = "Jack（PM）"
    grade = (args.grade or "").strip()
    profile = TIER_PROFILES.get(grade)
    if not profile:
        print(f"STOPPED: unknown grade: {grade}", file=sys.stderr)
        return 2
    if args.action:
        action = args.action.strip()
        if action not in ("relay-exec", "relay-quality"):
            print(f"STOPPED: unknown action: {action}", file=sys.stderr)
            return 2
        if action not in profile["relays"]:
            print(
                f"STOPPED: {grade} 不允许 {action} 直通（允许: {', '.join(profile['relays']) or '无'}），回退 {pm}",
                file=sys.stderr)
            return 1
        print(f"{grade}: {action} allowed")
        return 0
    lines = [f"{grade}:"]
    lines.append("站点: " + " → ".join(profile["stations"]))
    lines.append(f"预检: {'必经' if profile['preflight'] else '免'}")
    lines.append(f"红测: {'必经' if profile['red_tests'] else '免'}")
    lines.append(f"独立复核: {'必经' if profile['independent_review'] else '免'}")
    lines.append("直通: " + (", ".join(profile["relays"]) if profile["relays"] else "无（严禁越级直通）"))
    print("\n".join(lines))
    return 0


def cmd_dispatch(args):
    """O95: print the unified 5-line dispatch block for a packet, no fence.

    O105: --members attaches the department roster to the role line;
    --department labels it (e.g. `Preflight 部门（Pete / Reed）`).

    KOS-DISPATCH-GUARD-TOOLIZE-001: seat guard before emitting the block
    (问题账 pm-block-issued-on-full-department-recurrence). The block's
    canonical department runs the kos-seat-preflight FREE logic via
    kos_seat_guard: zero free seats refuses (exit 2) unless --force, fewer
    free seats than --requested warns (free=N requested=M) but allows.
    """
    packet = Path(args.packet)
    if not packet.is_file():
        print(f"STOPPED: packet not found: {args.packet}", file=sys.stderr)
        return 2
    requested = getattr(args, "requested", 1)
    if requested < 1:
        print("STOPPED: --requested 必须 >= 1，收到 %s" % requested, file=sys.stderr)
        return 2
    try:
        department = canonical_department_role(args.role.strip())
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    proceed, code, _forced = kos_seat_guard.check_dispatch_seats(
        department, requested=requested, force=bool(getattr(args, "force", False)))
    if not proceed:
        return code
    packet_sha = hashlib.sha256(packet.read_bytes()).hexdigest()
    task_name = (args.task_name or packet.stem).strip()
    try:
        block = format_dispatch_block(task_name, args.role.strip(), packet.resolve(), packet_sha,
                                      members=getattr(args, "members", None),
                                      department=getattr(args, "department", None))
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    print(block)
    return 0


EXEC_ROLE_LABELS = {"code": "Executor（代码）", "doc": "Executor（记录/文档）"}
EXEC_DEPT_LABELS = {"code": "Executor（代码）部门", "doc": "Executor（文档）部门"}
QUALITY_DEPT_LABEL = "Quality 部门"
EXEC_GRADE_ROLES = {"code-fix": "code", "doc-rule": "doc"}


def cmd_relay_exec(args):
    pm = "Jack（PM）"

    def back(reason: str):
        print(f"STOPPED: relay-exec falls back to {pm}: {reason}", file=sys.stderr)
        return 1

    report = Path(args.report)
    report_lines = report.read_text(encoding="utf-8").splitlines()
    if not report_lines or report_lines[0].strip() != "PASS":
        return back("precheck report first line is not PASS")
    m = re.match(r"^([A-Za-z]+)（", report_lines[1].strip()) if len(report_lines) > 1 else None
    if not m:
        return back("precheck report line 2 has no identity")
    excludes = [m.group(1)]

    packet = Path(args.packet)
    packet_text = packet.read_text(encoding="utf-8")
    grade = _packet_grade(packet_text)
    profile = TIER_PROFILES.get(grade)
    if not profile or "relay-exec" not in profile["relays"]:
        return back(f"packet grade {grade or '(none)'} does not allow relay-exec")
    if grade == "feature":
        reason = _check_feature_arch_gate(packet_text)
        if reason:
            return back(f"feature arch gate failed: {reason}")
    role = profile["role"]
    # KOS-PM-OFFLOAD-P2-001: English `Review Focus` is accepted as an alias of
    # `复核重点` here too; when the packet carries the section it is echoed
    # verbatim (informational only — its absence is not a relay-exec failure).
    review_focus = _extract_review_focus(packet_text)
    m_author = re.search(r"^\s*[-*]?\s*\*?\*?包作者\*?\*?[：:]\s*(\S+)", packet_text, re.MULTILINE)
    if m_author:
        excludes.append(m_author.group(1))
    else:
        excludes.append("Jack")

    verify = subprocess.run([sys.executable, "-I", args.verify_tool, str(packet)], capture_output=True, text=True)
    if verify.returncode != 0:
        return back("kos-verify-inputs failed: " + (verify.stdout + verify.stderr).strip().splitlines()[-1] if (verify.stdout + verify.stderr).strip() else "kos-verify-inputs failed")
    lint = subprocess.run([sys.executable, "-I", args.pkg_lint_tool, "--start", args.base, str(packet)], capture_output=True, text=True)
    if lint.returncode != 0:
        return back("kos-pkg-lint failed: " + (lint.stdout + lint.stderr).strip().splitlines()[-1] if (lint.stdout + lint.stderr).strip() else "kos-pkg-lint failed")

    # O142: the independence declaration gate runs after the tier gates so a
    # packet/verify/lint failure keeps its own message, and before the
    # dispatch block is written so no block ships without the declaration.
    if "跨会话独立性声明" not in "\n".join(report_lines[:15]):
        return back("precheck report missing 跨会话独立性声明 in first 15 lines")

    # O129: department-pool dispatch — no named pick, no busy reserve; the
    # taker claims the executor department atomically before starting.
    out = Path(args.out) if getattr(args, "out", None) else packet.parent / "exec-relay-block.txt"
    if out.exists():
        out = _incremented_relay_path(out)

    packet_sha = hashlib.sha256(packet.read_bytes()).hexdigest()
    report_sha = hashlib.sha256(report.read_bytes()).hexdigest()
    dept = EXEC_DEPT_LABELS[role]
    task_id = Path(args.packet).parent.parent.name
    claim_cmd = _dept_claim_command(args, role, task_id, excludes)
    try:
        block = format_dispatch_block(packet.stem, dept, packet.resolve(), packet_sha)
    except ValueError as exc:
        return back(str(exc))
    out.write_text(f"开工领牌（O129 部门池）：`{claim_cmd}`\n\n{block}\n", encoding="utf-8")
    print("\n\n".join([
        f"结论：PASS",
        f"下一位交付：{dept}",
        f"报告：{report.resolve()}（SHA-256 {report_sha}）",
        f"```text\n{block}\n```",
    ]))
    print(f"开工领牌（部门池）：`{claim_cmd}`")
    if review_focus:
        print(f"复核重点（逐字复制自包）：\n{review_focus}")
    warning = _suggest_pending_warning(str(report), force=True)
    if warning:
        print(warning)
    _print_anti_wrap_note()
    return 0


# --- KOS-HANDOFF-PROPOSE-001: worker handoff proposals ----------------------
#
# PM-frozen design (2026-11-29 21:15 +08): dispatch authority splits into
# PROPOSAL blocks (any worker may file via `propose`) and EXECUTION blocks
# (PM-only, existing freeze-and-dispatch flow — `dispatch` itself gains
# nothing worker-facing). A proposal authorizes nothing by itself: it is a
# structured suggestion (NEXT-HANDOFF.json in the worker's task dir) the PM
# inbox surfaces as a first-class item. Only the two fixed whitelist patterns
# below may be tool-auto-approved, and only at level <= 2; everything else
# (cross-department, live/deploy target, release action, level >= 3) always
# escalates to the PM. All guards are fail-closed: any doubt leaves the
# proposal un-approved (or unfilled) and in the PM's hands.

NEXT_HANDOFF_FILENAME = "NEXT-HANDOFF.json"
PROPOSAL_NOTE = "提案本身不授权任何事"
_PROPOSAL_HEX64_RE = re.compile(r"[0-9a-f]{64}")
_PROPOSAL_TASK_ID_RE = re.compile(r"^KOS-[A-Za-z0-9-]+$")
# 任何 live/deploy 目标、任何 release 动作一律升级 PM；purpose 里出现同类
# 关键词同样只升不批（fail-closed：宁可多升级，绝不误自动批准）。
_PROPOSAL_TARGET_KEYWORDS_RE = re.compile(
    r"(?i)\b(live|deploy|release)\b|上线|发布|部署")


def _proposal_error(message):
    print("STOPPED: %s" % message, file=sys.stderr)
    return 2


def _atomic_write_json(path, data):
    path = Path(path)
    tmp = path.with_name("%s.tmp.%d" % (path.name, os.getpid()))
    tmp.write_text(
        json.dumps(data, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8")
    os.replace(tmp, path)


def _proposal_now():
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def _load_task_proposer(task_dir):
    """Fail-closed proposer identity: the task dir's CURRENT.json claimed_by.

    A proposal is filed from the worker's own claimed task dir; the identity
    is read from the ledger state machine, never taken from CLI args, so it
    cannot be spoofed.
    """
    current_path = Path(task_dir) / "CURRENT.json"
    if not current_path.is_file():
        return None, "任务目录缺少 CURRENT.json，不能提交提案：%s" % task_dir
    try:
        current = json.loads(current_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return None, "CURRENT.json 无法解析（%s）：%s" % (exc, current_path)
    if not isinstance(current, dict):
        return None, "CURRENT.json 结构异常：%s" % current_path
    proposer = str(current.get("claimed_by") or "").strip()
    if not proposer:
        return None, "任务未领牌（claimed_by 为空），不能提交提案：%s" % task_dir
    return proposer, ""


def _validate_proposal_evidence(evidence, evidence_sha):
    """Every evidence file must exist with a matching recorded SHA-256.

    Unknown or mismatched hashes are rejected at filing time — a proposal may
    only reference evidence files that exist and whose digest the filer has
    recorded (fail-closed: no "trust me" references).
    """
    evidence = list(evidence or [])
    evidence_sha = list(evidence_sha or [])
    if len(evidence) != len(evidence_sha):
        return None, "每个 --evidence 都必须配对一个 --evidence-sha"
    records = []
    for raw_path, declared in zip(evidence, evidence_sha):
        path = Path(raw_path)
        if not path.is_file():
            return None, "证据文件不存在：%s" % raw_path
        declared = str(declared or "").strip().lower()
        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        if not declared or declared != actual:
            return None, (
                "未知哈希被拒：证据 %s 实际 SHA-256=%s，与声明 %r 不符；"
                "提案只能引用存在且记录了 SHA-256 的证据文件"
                % (raw_path, actual, declared))
        records.append({"path": str(path), "sha256": actual})
    return records, ""


def _report_identity(report_path):
    """(name, role_text) from a report's line 2, e.g. `Maya（Quality Reviewer）`."""
    try:
        lines = Path(report_path).read_text(encoding="utf-8").splitlines()
    except OSError:
        return "", ""
    if len(lines) < 2:
        return "", ""
    role_text = lines[1].strip()
    name = re.split(r"[（(]", role_text)[0].strip()
    return name, role_text


def _proposer_pool(pools, proposer):
    norm = _norm_role(proposer)
    for name, members in pools.items():
        for member in members:
            if _norm_role(member) == norm:
                return name
    return None


def _station_key(next_department, next_role):
    return "%s|%s" % (next_department, next_role)


def _check_rerun_pattern(records, next_role_name):
    """Whitelist a): same-reviewer quality rerun after a CHANGES_REQUESTED fix.

    The evidence must contain a report whose first line is CHANGES_REQUESTED,
    whose line-2 identity IS the proposed reviewer (同审：回到已在审的同一
    Quality 站点，不新建跨部门线), and which freezes candidate hashes
    (SHA-256). Returns (ok, failure_detail).
    """
    detail = ""
    for record in records:
        try:
            text = Path(record["path"]).read_text(encoding="utf-8")
        except OSError:
            continue
        lines = text.splitlines()
        if not lines or lines[0].strip() != "CHANGES_REQUESTED":
            detail = "证据 %s 首行不是 CHANGES_REQUESTED" % record["path"]
            continue
        if not _PROPOSAL_HEX64_RE.search(text):
            detail = "证据 %s 未冻结候选哈希（无 SHA-256）" % record["path"]
            continue
        reviewer, _role_text = _report_identity(record["path"])
        if not reviewer or reviewer != next_role_name:
            detail = "同审不符：报告身份 %r ≠ 指派对象 %r" % (reviewer, next_role_name)
            continue
        return True, ""
    return False, detail or "无 CHANGES_REQUESTED 质量报告证据"


def _check_diag_land_pattern(records, pools, next_role_name, next_department):
    """Whitelist b): diagnose-then-land, hash-frozen plan, same executor
    department, landing executor != diag author (independence kept)."""
    detail = ""
    for record in records:
        try:
            text = Path(record["path"]).read_text(encoding="utf-8")
        except OSError:
            continue
        if "落地计划" not in text:
            detail = "证据 %s 不含完整落地计划（缺「落地计划」）" % record["path"]
            continue
        if not _PROPOSAL_HEX64_RE.search(text):
            detail = "证据 %s 落地计划未冻结哈希（无 SHA-256）" % record["path"]
            continue
        author, author_role_text = _report_identity(record["path"])
        if not author:
            detail = "证据 %s 第二行无作者身份" % record["path"]
            continue
        if author == next_role_name:
            detail = "落地点与 diag 作者相同（%s）：独立性检查不通过" % author
            continue
        try:
            author_department = canonical_department_role(author_role_text, pools)
        except ValueError as exc:
            detail = "diag 作者部门无法归一（%s）" % exc
            continue
        if author_department != next_department:
            detail = "diag 作者部门 %s ≠ 指派部门 %s：仅同执行部门可自动批准" % (
                author_department, next_department)
            continue
        return True, ""
    return False, detail or "无 diag 报告证据"


def _load_previous_proposal(path):
    """Read an existing NEXT-HANDOFF.json for the decline/re-file guards."""
    try:
        previous = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return previous if isinstance(previous, dict) else None


def cmd_propose(args):
    """KOS-HANDOFF-PROPOSE-001: a worker files a structured handoff proposal.

    Writes NEXT-HANDOFF.json into the worker's own (claimed) task dir and
    evaluates the frozen auto-approval whitelist. All guards are fail-closed;
    the proposal itself authorizes nothing — only the PM turns a proposal
    into a real packet + dispatch block via the existing flow.
    """
    task_dir = Path(args.task_dir)
    if not task_dir.is_dir():
        return _proposal_error("任务目录不存在：%s" % args.task_dir)
    proposer, err = _load_task_proposer(task_dir)
    if err:
        return _proposal_error(err)
    level = args.level
    if level < 1 or level > 4:
        return _proposal_error("difficulty level 必须在 1–4，收到 %s" % level)
    purpose = (args.purpose or "").strip()
    if not purpose or "\n" in purpose:
        return _proposal_error("--purpose 必须是一行非空目的说明")
    suggest_task = (args.suggest_task or "").strip()
    if not _PROPOSAL_TASK_ID_RE.match(suggest_task):
        return _proposal_error(
            "--suggest-task 必须是 KOS 风格任务 id（KOS-...），收到 %r" % suggest_task)
    evidence, err = _validate_proposal_evidence(args.evidence, args.evidence_sha)
    if err:
        return _proposal_error(err)
    next_role = (args.next_role or "").strip()
    if not next_role:
        return _proposal_error("--next-role 不能为空")
    pools = load_department_pools()
    try:
        next_department = canonical_department_role(
            args.next_department or next_role, pools)
    except ValueError as exc:
        return _proposal_error(str(exc))

    # Guard: a worker can never be the assignee of their own proposal.
    next_role_name = _extract_role_name(next_role)
    if next_role_name == proposer:
        return _proposal_error(
            "worker 不能成为自己提案的指派对象（%s）；请提案给其他成员或交 PM 排线" % proposer)

    # Guard: a declined station cannot be silently re-filed; a revised
    # proposal must reference new evidence.
    proposal_path = task_dir / NEXT_HANDOFF_FILENAME
    declines = []
    history = []
    previous = _load_previous_proposal(proposal_path)
    if previous is not None:
        declines = list(previous.get("declines") or [])
        previous_snapshot = dict(previous)
        previous_snapshot.pop("history", None)
        history = list(previous.get("history") or []) + [previous_snapshot]
        station = _station_key(next_department, next_role)
        declined_shas = set()
        for decline in declines:
            if isinstance(decline, dict) and decline.get("station") == station:
                declined_shas.update(decline.get("evidence_shas") or [])
        if declined_shas and {r["sha256"] for r in evidence} <= declined_shas:
            return _proposal_error(
                "next station「%s」已有被拒记录（%s）；同一 next station 不得静默重提，"
                "修订提案必须引用新证据"
                % (station, "；".join(
                    "%s: %s" % (d.get("by"), d.get("reason"))
                    for d in declines
                    if isinstance(d, dict) and d.get("station") == station)))

    # Escalations (fail-closed: anything not on the frozen whitelist stays
    # with the PM).
    escalations = []
    target = args.target
    if target in ("live", "deploy"):
        escalations.append("live/deploy-target")
    elif target == "release":
        escalations.append("release-action")
    if _PROPOSAL_TARGET_KEYWORDS_RE.search(purpose):
        escalations.append("target-keyword")
    if level >= 3:
        escalations.append("level>=3")
    proposer_pool = _proposer_pool(pools, proposer)
    if proposer_pool is None:
        escalations.append("proposer-department-unknown")

    # Graded auto-approval whitelist (level <= 2 only, fixed patterns only).
    # A fully-matched whitelist pattern is the frozen exception to the generic
    # cross-department escalation: rerun returns to the SAME reviewer already
    # engaged on this task line (no new line), diag-land is same-department by
    # check. Every other cross-department handoff always escalates.
    auto_approved = False
    whitelist_exempt = None
    pattern = args.pattern
    if pattern == "rerun":
        ok, detail = _check_rerun_pattern(evidence, next_role_name)
        if ok and level <= 2 and not escalations:
            auto_approved = True
            whitelist_exempt = (
                "rerun：同审回到已在审站点，免跨部门升级（level=%d，白名单 a）" % level)
        elif not ok:
            escalations.append("rerun-pattern-incomplete: %s" % detail)
    elif pattern == "diag-land":
        ok, detail = _check_diag_land_pattern(
            evidence, pools, next_role_name, next_department)
        if ok and level <= 2 and not escalations:
            auto_approved = True
            whitelist_exempt = (
                "diag-land：同部门不同执行者按冻结落地计划，免跨部门升级"
                "（level=%d，白名单 b）" % level)
        elif not ok:
            escalations.append("diag-land-pattern-incomplete: %s" % detail)
    if not auto_approved and proposer_pool is not None \
            and proposer_pool != next_department:
        escalations.append("cross-department")

    if auto_approved:
        status = "auto-approved"
    elif escalations:
        status = "escalated"
    else:
        status = "proposed"

    proposal = {
        "schema": 1,
        "kind": "handoff-proposal",
        "task_id": task_dir.name,
        "proposer": proposer,
        "suggest_task_id": suggest_task,
        "next_department": next_department,
        "next_role": next_role,
        "level": level,
        "purpose": purpose,
        "target": target,
        "pattern": pattern,
        "evidence": evidence,
        "auto_approved": auto_approved,
        "whitelist_exempt": whitelist_exempt,
        "escalations": escalations,
        "status": status,
        "declines": declines,
        "history": history,
        "filed_at": _proposal_now(),
        "note": PROPOSAL_NOTE,
    }
    _atomic_write_json(proposal_path, proposal)
    print("PROPOSED: %s 提案人=%s → %s %s level=%d status=%s" % (
        suggest_task, proposer, next_department, next_role, level, status))
    for reason in escalations:
        print("升级 PM：%s" % reason)
    if whitelist_exempt:
        print("白名单：%s" % whitelist_exempt)
    print("提案文件：%s" % proposal_path.resolve())
    print("%s；转真包+派发块仅限 PM 既有流程。" % PROPOSAL_NOTE)
    return 0


def cmd_propose_decline(args):
    """KOS-HANDOFF-PROPOSE-001: PM records a declined proposal (who/why).

    The decline record freezes the station and the evidence digests so the
    same station cannot be silently re-filed without new evidence.
    """
    proposal_path = Path(args.task_dir) / NEXT_HANDOFF_FILENAME
    if not proposal_path.is_file():
        return _proposal_error("无可拒绝的提案：%s 不存在" % proposal_path)
    data = _load_previous_proposal(proposal_path)
    if data is None:
        return _proposal_error("提案文件无法解析：%s" % proposal_path)
    if data.get("status") == "declined":
        return _proposal_error(
            "提案已被拒绝并记录（%s：%s），不得重复拒绝"
            % (args.by, args.reason))
    declines = list(data.get("declines") or [])
    declines.append({
        "by": args.by.strip(),
        "reason": args.reason.strip(),
        "at": _proposal_now(),
        "evidence_shas": [e.get("sha256") for e in (data.get("evidence") or [])
                          if isinstance(e, dict)],
        "station": _station_key(data.get("next_department") or "",
                                data.get("next_role") or ""),
    })
    data["declines"] = declines
    data["status"] = "declined"
    data["declined_at"] = _proposal_now()
    _atomic_write_json(proposal_path, data)
    print("DECLINED: %s 提案（%s）已记录拒绝：by=%s reason=%s" % (
        data.get("task_id"), proposal_path, args.by, args.reason))
    return 0


# --- KOS-WORKER-HANDOFF-REUSE-001: worker-side next-station packet freeze ---
#
# A worker who finishes a station may prepare the NEXT station's instruction
# packet and the formal dispatch block themselves, but this adds no dispatch
# authority of its own:
#
#   * the packet is frozen, the reports it declares are locked read-only and
#     the dispatch block is rendered by the PM tooling —
#     `kos-pm-next.py freeze-and-dispatch`, which ends in
#     `kos_handoff.py dispatch` -> `format_dispatch_block`.  When that external
#     tool is not installed (CI / isolated HOME) the same steps run in-process
#     through `kos-verify-inputs.py` + `format_dispatch_block`, so the branch
#     reuse the shared verifier and renderer instead of re-implementing them;
#   * Quality review handoff is allowed by default after a passing report, and
#     a Publish handoff additionally requires `--authorized-publish`, so a
#     worker can never self-authorize push / PR / merge;
#   * every gate runs BEFORE anything is written: a refused handoff leaves no
#     packet and no read-only report behind.

NEXT_STATION_LABELS = {
    "quality": QUALITY_DEPT_LABEL,
    "publish": PUBLISH_DEPT_LABEL,
}
# A next-station packet may only continue a report that already succeeded.
PASSING_REPORT_STATUSES = ("DONE", "PASS")
NEXT_STATION_TASK_ID_RE = re.compile(r"^KOS-[A-Za-z0-9-]+$")
NEXT_STATION_COMMIT_RE = re.compile(r"^[0-9a-f]{7,40}$")

DEFAULT_QUALITY_FOCUS = (
    "1. Recompute the frozen SHA-256 of the upstream report before starting; a mismatch stops the review.",
    "2. Review only: no code changes, no push, no PR, no merge.",
)
DEFAULT_PUBLISH_FOCUS = (
    "1. Push exactly the frozen commit on the frozen branch, non-force only.",
    "2. Do not merge; record the CI conclusion as observed, never re-run or edit tests.",
)


def _next_station_key(role):
    """Map `--next-role` to a station key (`quality` / `publish`), else refuse.

    Canonicalization goes through the ROSTER.md department pools, so the
    spellings workers actually type (`Quality`, `Quality Reviewer`,
    `Quality 部门`) all land on the same station; anything else is rejected
    because this worker-facing surface may only prepare those two stations.
    """
    try:
        department = canonical_department_role(role)
    except ValueError as exc:
        raise ValueError(str(exc))
    key = _pool_key(department)
    if key not in NEXT_STATION_LABELS:
        raise ValueError(
            "STOPPED: --next-role 只支持 Quality 或 Publish（下一站仅限独立复核与发布），"
            "收到 %r（归一为 %s）" % (role, department))
    return key


def _load_board_module():
    """Load the sibling kos-board.py (read-only use of its board/badge logic)."""
    spec = importlib.util.spec_from_file_location(
        "kos_board_badges", os.path.join(SCRIPT_DIR, "kos-board.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def busy_badge_holders(task_id, roles_dir):
    """Names still holding a 工作中 badge on `task_id` (read-only board read).

    The 工作中 semantics come from kos-board.py's own `_is_running`, the one
    definition the board, the seat guard and the queue all agree on — this
    module does not keep a second copy of the badge state machine.  A missing
    board (CI, isolated HOME) has no busy row and therefore no holder.
    """
    board = _load_board_module()
    try:
        rows = board.load(str(roles_dir))
    except (OSError, ValueError):
        return []
    holders = []
    for name in sorted(rows):
        cols = rows[name]
        if not board._is_running(cols):
            continue
        if len(cols) > 2 and cols[2].strip() == task_id:
            holders.append(name)
    return holders


def _git_read(repo, *argv):
    return subprocess.run(["git", "-C", str(repo), *argv],
                          capture_output=True, text=True)


def _fallback_base(repo, head):
    """Baseline commit: merge-base with origin/main, else HEAD~1, else HEAD."""
    for argv in (("merge-base", head, "origin/main"), ("rev-parse", head + "~1")):
        result = _git_read(repo, *argv)
        if result.returncode == 0 and result.stdout.strip():
            return result.stdout.strip()
    return head


def _next_station_metadata(repo, base=None):
    """(worktree, branch, head, base) read deterministically from git.

    Fail-closed: a directory that is not a worktree, a detached HEAD or an
    unknown `--base` commit all stop the handoff instead of guessing.
    """
    top = _git_read(repo, "rev-parse", "--show-toplevel")
    if top.returncode != 0 or not top.stdout.strip():
        raise ValueError("STOPPED: %s 不是 git 工作树（%s）"
                         % (repo, (top.stderr or top.stdout).strip()))
    worktree = os.path.realpath(top.stdout.strip())
    branch_out = _git_read(repo, "rev-parse", "--abbrev-ref", "HEAD")
    branch = branch_out.stdout.strip()
    if branch_out.returncode != 0 or not branch or branch == "HEAD":
        raise ValueError("STOPPED: 无法确定 %s 的分支（分离 HEAD？）；下一站包必须绑定具名分支"
                         % worktree)
    head_out = _git_read(repo, "rev-parse", "HEAD")
    head = head_out.stdout.strip()
    if head_out.returncode != 0 or not head:
        raise ValueError("STOPPED: 无法读取 %s 的 HEAD" % worktree)
    if base:
        candidate = base.strip()
        if not NEXT_STATION_COMMIT_RE.fullmatch(candidate):
            raise ValueError("STOPPED: --base 不是提交 SHA：%r" % base)
        resolved = _git_read(repo, "rev-parse", "--verify", "--quiet",
                             candidate + "^{commit}")
        if resolved.returncode != 0 or not resolved.stdout.strip():
            raise ValueError("STOPPED: --base 提交在 %s 中不存在：%s" % (worktree, base))
        base = resolved.stdout.strip()
    else:
        base = _fallback_base(repo, head)
    return worktree, branch, head, base


def _next_station_round(instructions_dir, station):
    """Next free `<station>-r<N>.md` number; existing packets are never reused."""
    highest = 0
    directory = Path(instructions_dir)
    if directory.is_dir():
        pattern = re.compile(re.escape(station) + r"-r(\d+)\.md")
        for entry in directory.iterdir():
            match = pattern.fullmatch(entry.name)
            if match:
                highest = max(highest, int(match.group(1)))
    return highest + 1


def _write_once(path, text):
    """Create `path` with its final bytes, refusing to replace an existing file."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        handle = os.open(str(path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except FileExistsError:
        raise ValueError("STOPPED: 下一站包已存在，拒绝覆盖：%s" % path)
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as stream:
            stream.write(text)
    except OSError:
        try:
            os.unlink(str(path))
        except OSError:
            pass
        raise


def _arch_frozen_inputs(reports_dir):
    """PASS `arch-*.md` reports of this task, as (path, sha256) frozen inputs.

    Feature-grade packets are relayed through `_check_feature_arch_gate`, which
    requires the packet's frozen-inputs section to carry the architecture
    report as a same-line path + SHA-256 pair.  Reading the task's own PASS
    architecture reports keeps that gate satisfiable without the worker
    hand-typing a digest.
    """
    pairs = []
    directory = Path(reports_dir)
    if not directory.is_dir():
        return pairs
    for path in sorted(directory.glob("arch-*.md")):
        try:
            first = path.read_text(encoding="utf-8").splitlines()[0].strip().split()[:1]
        except (OSError, IndexError):
            continue
        if first and first[0] == "PASS":
            pairs.append((path.resolve(), _sha256(str(path))))
    return pairs


def _next_station_focus(focus, station):
    """Review-focus body: `--focus` text (or file contents), else the default."""
    text = (focus or "").strip()
    if text:
        candidate = Path(text)
        if "\n" not in text and candidate.is_file():
            text = candidate.read_text(encoding="utf-8").strip()
        if text:
            return text
    return "\n".join(DEFAULT_QUALITY_FOCUS if station == "quality"
                     else DEFAULT_PUBLISH_FOCUS)


def _resolve_task_dir(explicit, task_id, report):
    """Task dir: `--task-dir` > the report's `reports/` parent > KOS home."""
    if explicit:
        return Path(explicit).resolve()
    if report.parent.name == "reports":
        return report.parent.parent.resolve()
    return (_kos_home() / task_id).resolve()


def _next_station_packet(task_id, station, packet_name, upstream_report,
                         upstream_sha, upstream_status, worktree, branch, head,
                         base, tier, claim_cmd, focus, frozen_inputs,
                         next_report, authorization):
    """Render the English next-station packet (design: relay-publish anatomy).

    The `Review Focus:` heading and the `Frozen inputs（冻结输入）` heading are
    the two protocol markers the packet linters look for
    (`kos_review_focus.parse_review_focus`, `_check_feature_arch_gate`); the
    rest of the body is written in English per AGENTS.md.
    """
    lines = [
        "Role: %s（next station of this task line; you are not the PM）"
        % NEXT_STATION_LABELS[station],
        "Task: %s（%s station）" % (task_id, packet_name[:-3]),
        "",
        "- **Tier**: `%s`" % tier,
        "- **Claim before starting (atomic, real name, no proxy)**: `%s`" % claim_cmd,
        "- **Review Focus**:",
    ]
    lines += ["  %s" % line for line in focus.splitlines()]
    lines += [
        "",
        "## 0. Frozen inputs（冻结输入）",
        "",
        "- Upstream report (%s): `%s`（SHA-256 `%s`，recompute before starting; "
        "a mismatch stops the run）" % (upstream_status, upstream_report, upstream_sha),
    ]
    for path, digest in frozen_inputs:
        lines.append("- Architecture PASS report: `%s`（SHA-256 `%s`）" % (path, digest))
    lines += [
        "- Worktree: `%s`" % worktree,
        "- Branch: `%s`" % branch,
        "- HEAD: `%s`" % head,
        "- Baseline: `%s`" % base,
    ]
    if authorization:
        lines.append("- Authorization: `--authorized-publish`（Human authorization record: "
                     "`%s`，SHA-256 `%s`）" % authorization)
    else:
        lines.append("- Authorization: `--authorized-publish`（no authorization record path "
                     "supplied）")
    lines += [
        "",
        "## 1. Allowed",
        "",
    ]
    if station == "quality":
        lines += [
            "Read the branch and worktree above, run the repository test commands read-only, "
            "and write the review report named below.",
            "Recompute every frozen SHA-256 and stop on the first mismatch.",
        ]
    else:
        lines += [
            "Push the frozen branch non-force. When the source report names a PR number, "
            "`gh pr view` it read-only; when it names `new`, open a new PR.",
            "Observe CI; never re-run jobs or edit tests.",
        ]
    lines += [
        "",
        "## 2. Forbidden",
        "",
    ]
    if station == "quality":
        lines += [
            "No code changes, no commits, no push, no PR, no merge. Do not rewrite the "
            "frozen inputs.",
            "Do not review your own output: if you authored the upstream work, hand the "
            "station back to the PM.",
        ]
    else:
        lines += [
            "Do not merge (no `gh pr merge`). No force push. Do not rewrite commits. "
            "Do not fast-forward the main checkout. Do not delete the branch.",
            "Stop on any refused write instead of retrying around it.",
        ]
    lines += [
        "",
        "## 3. Report",
        "",
        "Write the report to: `%s`" % next_report,
        "First line: `DONE` / `STOPPED` / `BLOCKED`. Second line: real name and department.",
        "After the report lands, release your own badge "
        "(`kos-board.py set <name> idle %s`) before any further handoff." % task_id,
        "",
    ]
    return "\n".join(lines)


def _pm_next_freeze(packet_path, task_id, department, lock_reports, start):
    """Freeze + render the block through the external kos-pm-next.py, if present.

    Returns (block, note).  (None, note) means the tool is not installed or
    does not carry `freeze-and-dispatch`, so the caller reuses the in-repo
    verifier and renderer instead.  A tool that IS installed but fails is a
    hard stop — silently degrading a real failure would hide a broken freeze.

    `--skip-capacity-check` / `--ignore-limit` are deliberate: department and
    global concurrency limits are PM scheduling policy, while the seat guard
    that must still apply runs inside `kos_handoff.py dispatch` itself.
    """
    tool = _pm_next_tool_path()
    if not tool.is_file():
        return None, "外置 kos-pm-next.py 未安装（%s）" % tool
    try:
        text = tool.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        return None, "外置 kos-pm-next.py 不可读（%s）：%s" % (tool, exc)
    if "freeze-and-dispatch" not in text:
        return None, "外置 kos-pm-next.py 没有 freeze-and-dispatch 子命令（%s）" % tool
    argv = [sys.executable, "-B", str(tool), "freeze-and-dispatch",
            "--task", task_id, "--role", department,
            "--packet", str(packet_path),
            "--skip-capacity-check", "--ignore-limit"]
    if lock_reports:
        argv.append("--lock-reports")
    if start:
        argv += ["--start", start]
    result = subprocess.run(argv, capture_output=True, text=True)
    if result.returncode != 0:
        raise ValueError("STOPPED: kos-pm-next.py freeze-and-dispatch 失败：%s"
                         % (result.stdout + result.stderr).strip())
    return result.stdout.strip(), ""


def _local_freeze(packet_path, task_id, department, lock_reports, start):
    """In-repo fallback: the shared verifier + the shared block renderer.

    Same end state as `kos-pm-next.py freeze-and-dispatch` for the parts a
    worker handoff needs: every frozen input must verify OK, the `reports/*.md`
    inputs are locked read-only, the optional package lint runs with `--start`,
    and the block is rendered by `format_dispatch_block` (never re-implemented).
    """
    verifier = os.path.join(SCRIPT_DIR, "kos-verify-inputs.py")
    verified = subprocess.run([sys.executable, "-I", "-B", verifier, str(packet_path)],
                              capture_output=True, text=True)
    if verified.returncode != 0:
        raise ValueError("STOPPED: 冻结输入校验失败（kos-verify-inputs.py）：%s"
                         % (verified.stdout + verified.stderr).strip())
    if start:
        linter = os.path.join(SCRIPT_DIR, "kos-pkg-lint.py")
        linted = subprocess.run([sys.executable, "-I", "-B", linter,
                                 "--start", start, str(packet_path)],
                                capture_output=True, text=True)
        if linted.returncode != 0:
            raise ValueError("STOPPED: 包 lint 失败（kos-pkg-lint.py --start）：%s"
                             % (linted.stdout + linted.stderr).strip())
    # Render before locking: a renderer refusal must never leave reports
    # read-only without a usable block to go with them.
    sha256 = _sha256(str(packet_path))
    block = format_dispatch_block(task_id, department, Path(packet_path).resolve(), sha256)
    if lock_reports:
        for line in verified.stdout.splitlines():
            if not line.startswith("OK "):
                continue
            path = Path(line.split(" ", 2)[2])
            if path.parent.name == "reports" and path.suffix == ".md" and path.is_file():
                os.chmod(str(path), 0o444)
    return block


def _freeze_next_station(packet_path, task_id, department, lock_reports, start):
    """(block, route, note): PM-tool freeze when available, else in-repo reuse."""
    block, note = _pm_next_freeze(packet_path, task_id, department, lock_reports,
                                 start)
    if block is not None:
        return block, "kos-pm-next.py freeze-and-dispatch", ""
    return (_local_freeze(packet_path, task_id, department, lock_reports, start),
            "本地复用 kos-verify-inputs.py + format_dispatch_block", note)


def _is_read_only(path):
    try:
        return not (os.stat(str(path)).st_mode & 0o200)
    except OSError:
        return False


def cmd_prepare_next(args):
    """KOS-WORKER-HANDOFF-REUSE-001: freeze the next station and print the block.

    Run by the worker who just finished a station, after their report reached a
    passing terminal status and after they released their own badge.  Every
    gate below runs before anything is written, so a refusal never leaves a
    packet or a read-only report behind.
    """
    def refuse(reason, code=2):
        print("STOPPED: %s" % reason, file=sys.stderr)
        return code

    task_id = (args.task or "").strip()
    if not NEXT_STATION_TASK_ID_RE.fullmatch(task_id):
        return refuse("--task 必须是 KOS 风格任务 id（KOS-...），收到 %r" % task_id)

    report = Path(args.from_report)
    if not report.is_file():
        return refuse("上游报告不存在：%s" % args.from_report)
    report = report.resolve()

    try:
        station = _next_station_key(args.next_role)
    except ValueError as exc:
        return refuse(str(exc))

    task_dir = _resolve_task_dir(args.task_dir, task_id, report)
    reports_dir = task_dir / "reports"
    if report.parent != reports_dir:
        return refuse("上游报告必须位于 %s 下，收到 %s" % (reports_dir, report))

    status = _report_status_token(report)
    if status not in PASSING_REPORT_STATUSES:
        return refuse("上游报告首行不是通过态终态（DONE/PASS），收到 %r，未准备下一站：%s"
                      % (status, report))
    if station == "publish" and status != "PASS":
        return refuse("Publish 站必须由 Quality PASS 报告发起，收到 %r：%s" % (status, report))

    holders = busy_badge_holders(task_id, _board_roles_dir(args))
    if holders:
        return refuse("任务 %s 上仍有「工作中」牌子（%s）：请先由本人交牌"
                      "（kos-board.py set <实名> idle %s）再准备下一站"
                      % (task_id, "、".join(holders), task_id))

    if station == "publish" and not args.authorized_publish:
        return refuse("Publish 站需要显式 Human 授权：加 --authorized-publish；"
                      "worker 不得自行授权推送 / PR / 合并")
    authorization = None
    if args.authorization:
        auth_path = Path(args.authorization)
        if not auth_path.is_file():
            return refuse("授权记录不存在：%s" % args.authorization)
        try:
            auth_text = auth_path.read_text(encoding="utf-8", errors="replace").strip()
        except OSError as exc:
            return refuse("授权记录不可读：%s（%s）" % (args.authorization, exc))
        if not auth_text:
            return refuse("授权记录为空：%s" % args.authorization)
        auth_path = auth_path.resolve()
        authorization = (str(auth_path), _sha256(str(auth_path)))

    try:
        tier = _next_station_tier(args.tier, task_dir)
    except ValueError as exc:
        return refuse(str(exc))
    profile = TIER_PROFILES[tier]
    if station == "quality" and "relay-quality" not in profile["relays"]:
        return refuse("档位 %s 不允许 Quality 直达复核（允许：%s）"
                      % (tier, "、".join(profile["relays"]) or "无"))

    try:
        worktree, branch, head, base = _next_station_metadata(
            Path(args.repo or os.getcwd()), args.base)
    except ValueError as exc:
        return refuse(str(exc))

    instructions_dir = task_dir / "instructions"
    number = _next_station_round(instructions_dir, station)
    packet_name = "%s-r%d.md" % (station, number)
    packet_path = instructions_dir / packet_name
    next_report = reports_dir / ("%s-r%d.md" % (station, number))

    focus = _next_station_focus(args.focus, station)
    frozen_inputs = _arch_frozen_inputs(reports_dir)
    claim_cmd = _dept_claim_command(args, station, task_id,
                                    _collect_participant_names(report))
    text = _next_station_packet(
        task_id, station, packet_name, report, _sha256(str(report)), status,
        worktree, branch, head, base, tier, claim_cmd, focus, frozen_inputs,
        next_report, authorization)
    try:
        _write_once(packet_path, text)
    except ValueError as exc:
        return refuse(str(exc))

    packet_sha = _sha256(str(packet_path))
    try:
        block, route, note = _freeze_next_station(
            packet_path, task_id, NEXT_STATION_LABELS[station],
            args.lock_reports, args.start)
    except ValueError as exc:
        # A refused freeze is a refused handoff: do not leave a half-frozen
        # packet behind for a later run to mistake for a real station packet.
        try:
            packet_path.unlink()
        except OSError:
            pass
        return refuse(str(exc))

    print("结论：%s → %s（%s）" % (status, NEXT_STATION_LABELS[station], packet_name))
    print("包：%s（SHA-256 %s）" % (packet_path.resolve(), packet_sha))
    print("上游：%s（SHA-256 %s，%s）" % (
        report, _sha256(str(report)),
        "已锁定只读" if _is_read_only(report) else "未锁定"))
    print("档位：%s　工作树：%s　分支：%s　HEAD：%s"
          % (tier, worktree, branch, head))
    print("冻结路由：%s%s" % (route, ("（%s）" % note) if note else ""))
    print("```text\n%s\n```" % block)
    _print_anti_wrap_note()
    return 0


def _next_station_tier(explicit, task_dir):
    """Tier of the packet being prepared: `--tier` > newest source packet.

    Inherited verbatim from the newest existing packet in the task's
    `instructions/` (same rule as relay-publish), so a chain of station packets
    keeps one tier.  Unknown or missing tiers fail closed — the tier decides
    which relays a packet permits.
    """
    if explicit:
        tier = explicit.strip()
        if tier not in TIER_PROFILES:
            raise ValueError("STOPPED: 未知档位：%s（已知：%s）"
                             % (tier, "、".join(TIER_PROFILES)))
        return tier
    instructions_dir = Path(task_dir) / "instructions"
    packets = []
    if instructions_dir.is_dir():
        packets = sorted(instructions_dir.glob("*.md"),
                         key=lambda p: p.stat().st_mtime)
    if not packets:
        raise ValueError("STOPPED: 找不到本任务的源包（%s），无法继承档位；请显式传 --tier"
                         % instructions_dir)
    tier = _packet_grade(packets[-1].read_text(encoding="utf-8"))
    if tier not in TIER_PROFILES:
        raise ValueError("STOPPED: 源包档位未知（%r，来自 %s）；请显式传 --tier"
                         % (tier, packets[-1]))
    return tier


def _report_status_token(path):
    """Status token on a report's first line (empty when unreadable/blank)."""
    try:
        lines = Path(path).read_text(encoding="utf-8").splitlines()
    except OSError:
        return ""
    return lines[0].strip().split()[0] if lines and lines[0].strip() else ""


def main(argv=None):
    parser = argparse.ArgumentParser(description="KOS O41 three-line renderer and relay orchestrator")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_ren = sub.add_parser("render")
    p_ren.add_argument("--status", required=True)
    p_ren.add_argument("--summary", default="")
    p_ren.add_argument("--next-role", required=True)
    p_ren.add_argument("--next-detail", default="")
    p_ren.add_argument("--report-path", required=True)
    p_ren.add_argument("--entry-path")
    p_ren.add_argument("--task-title")
    p_ren.add_argument("--block-path")

    p_han = sub.add_parser("handoff")
    p_han.add_argument("--task-dir", required=True)
    p_han.add_argument("--task-id", required=True)
    p_han.add_argument("--expect-rev", type=int, required=True)
    p_han.add_argument("--claim-id", required=True)
    p_han.add_argument("--updated-by", required=True)
    p_han.add_argument("--report-path", required=True)
    p_han.add_argument("--summary", required=True)
    p_han.add_argument("--terminal", action="store_true")
    p_han.add_argument("--next-role", default=None)
    p_han.add_argument("--next-step", default=None)
    p_han.add_argument("--next-pkg", default=None)
    p_han.add_argument("--next-params", default=None)
    p_han.add_argument("--next-block", default=None)
    p_han.add_argument("--auth-path", default=None)
    p_han.add_argument("--reason", default="")

    p_fin = sub.add_parser("final")
    p_fin.add_argument("--report", required=True)
    p_fin.add_argument("--status", default=None)
    p_fin.add_argument("--skip-lint", action="store_true")
    p_fin.add_argument("--summary", default="")
    p_fin.add_argument("--next-role", default=None)
    p_fin.add_argument("--next-detail", default=None)
    p_fin.add_argument("--entry-path")
    p_fin.add_argument("--task-title")
    p_fin.add_argument("--block-path")
    p_fin.add_argument("--board", default=sys.executable)
    p_fin.add_argument("--board-args", default=json.dumps([os.path.expanduser("~/.kos-work/Universe-Keyboard/tools/kos-board.py")]))
    p_fin.add_argument("--actor", default=None, help="override actor name for board idle release")
    p_fin.add_argument("--board-roles-dir", default=None, help="KOS-ROLES dir for board idle release (default: KOS_HOME or ~/.kos-work)")

    p_rel = sub.add_parser("relay-quality")
    p_rel.add_argument("--report", required=True)
    p_rel.add_argument("--packet", required=True)
    p_rel.add_argument("--base", required=True)
    p_rel.add_argument("--repo", required=True)
    p_rel.add_argument("--expect-identity", default=DEFAULT_IDENTITY)
    p_rel.add_argument("--board", default=sys.executable)
    p_rel.add_argument("--board-args", default=json.dumps([os.path.expanduser("~/.kos-work/Universe-Keyboard/tools/kos-board.py")]))
    p_rel.add_argument("--board-roles-dir", default=None, help="KOS-ROLES dir for board idle release (default: KOS_HOME or ~/.kos-work)")
    p_rel.add_argument("--out")

    p_prof = sub.add_parser("profile")
    p_prof.add_argument("--grade", required=True)
    p_prof.add_argument("--action", default=None)

    p_exe = sub.add_parser("relay-exec")
    p_exe.add_argument("--report", required=True)
    p_exe.add_argument("--packet", required=True)
    p_exe.add_argument("--base", required=True)
    p_exe.add_argument("--repo", required=True)
    p_exe.add_argument("--verify-tool", default=os.path.expanduser("~/.kos-work/Universe-Keyboard/tools/kos-verify-inputs.py"))
    p_exe.add_argument("--pkg-lint-tool", default=os.path.expanduser("~/.kos-work/Universe-Keyboard/tools/kos-pkg-lint.py"))
    p_exe.add_argument("--board", default=sys.executable)
    p_exe.add_argument("--board-args", default=json.dumps([os.path.expanduser("~/.kos-work/Universe-Keyboard/tools/kos-board.py")]))
    p_exe.add_argument("--board-roles-dir", default=None, help="KOS-ROLES dir for board idle release (default: KOS_HOME or ~/.kos-work)")
    p_exe.add_argument("--out")

    p_pub = sub.add_parser("relay-publish", help="KOS-PM-OFFLOAD-P2-001: Quality PASS -> frozen Publish packet + 5-line dispatch block")
    p_pub.add_argument("--report", required=True,
                       help="Quality PASS report carrying the ## Publish 接力参数（机器可读） footer")
    p_pub.add_argument("--task", required=True, help="new Publish task id (KOS-style uppercase-hyphen id)")
    p_pub.add_argument("--base", required=True,
                       help="frozen origin/main baseline the Quality review used; drift -> STOPPED")
    p_pub.add_argument("--repo", default=os.getcwd(), help="git repo hosting branch/commit/worktree (default: cwd)")
    p_pub.add_argument("--focus", default=None, help="PM-designated 复核重点 for the generated packet (defaulted when omitted)")
    p_pub.add_argument("--board", default=sys.executable)
    p_pub.add_argument("--board-args", default=json.dumps([os.path.expanduser("~/.kos-work/Universe-Keyboard/tools/kos-board.py")]))

    p_dis = sub.add_parser("dispatch", help="O95: print the unified 5-line dispatch block")
    p_dis.add_argument("--packet", required=True)
    p_dis.add_argument("--role", required=True)
    p_dis.add_argument("--task-name", default=None)
    p_dis.add_argument("--department", default=None,
                       help="O105: department name shown with the member list on the role line")
    p_dis.add_argument("--members", default=None,
                       help="O105: comma/slash-separated department members for the role line")
    p_dis.add_argument("--requested", type=int, default=1, metavar="N",
                       help="KOS-DISPATCH-GUARD-TOOLIZE-001: number of blocks the PM intends "
                            "to issue for this department (free<N warns, free=0 refuses)")
    p_dis.add_argument("--force", action="store_true",
                       help="KOS-DISPATCH-GUARD-TOOLIZE-001: explicit override when the "
                            "department has zero free seats (recorded as forced=true)")

    p_prop = sub.add_parser(
        "propose",
        help="KOS-HANDOFF-PROPOSE-001: file a worker handoff proposal "
             "(NEXT-HANDOFF.json); a proposal authorizes nothing by itself")
    p_prop.add_argument("--task-dir", required=True,
                        help="the proposer's own claimed task dir (proposer identity = CURRENT.json claimed_by)")
    p_prop.add_argument("--suggest-task", required=True,
                        help="suggested KOS-style task id (KOS-...) for the next station")
    p_prop.add_argument("--next-role", required=True,
                        help="proposed next station role/person（部门池可归一）")
    p_prop.add_argument("--next-department", default=None,
                        help="optional explicit department pool name; canonicalized and verified")
    p_prop.add_argument("--level", required=True, type=int,
                        help="difficulty level 1-4 (levels >= 3 always escalate to the PM)")
    p_prop.add_argument("--purpose", required=True,
                        help="one-line purpose")
    p_prop.add_argument("--target", default="task",
                        choices=["task", "live", "deploy", "release"],
                        help="live/deploy/release targets always escalate to the PM")
    p_prop.add_argument("--pattern", default=None, choices=["rerun", "diag-land"],
                        help="auto-approval whitelist pattern (level <= 2 only)")
    p_prop.add_argument("--evidence", action="append", required=True,
                        help="evidence file path (must exist); repeatable")
    p_prop.add_argument("--evidence-sha", action="append", required=True,
                        dest="evidence_sha",
                        help="recorded SHA-256 of the matching --evidence file; unknown hashes are rejected at filing")

    p_dec = sub.add_parser(
        "propose-decline",
        help="KOS-HANDOFF-PROPOSE-001: PM records a declined proposal (who/why)")
    p_dec.add_argument("--task-dir", required=True,
                       help="task dir holding the NEXT-HANDOFF.json to decline")
    p_dec.add_argument("--by", required=True, help="who declined (PM identity)")
    p_dec.add_argument("--reason", required=True, help="why it was declined")

    p_prep = sub.add_parser(
        "prepare-next",
        help="KOS-WORKER-HANDOFF-REUSE-001: worker-side next-station freeze — "
             "writes instructions/<role>-r<N>.md, locks upstream reports and "
             "prints the formal dispatch block")
    p_prep.add_argument("--task", required=True, help="this task's KOS id (KOS-...)")
    p_prep.add_argument("--from-report", required=True, dest="from_report",
                        help="the worker's own report; must sit under <task-dir>/reports/ "
                             "and start with a passing terminal status (DONE/PASS)")
    p_prep.add_argument("--next-role", required=True, dest="next_role",
                        help="next station: Quality (independent review) or Publish")
    p_prep.add_argument("--authorized-publish", action="store_true",
                        dest="authorized_publish",
                        help="explicit Human authorization for a Publish handoff "
                             "(refused without it)")
    p_prep.add_argument("--authorization", default=None,
                        help="path to the Human authorization record (hashed into the packet)")
    p_prep.add_argument("--task-dir", default=None,
                        help="task dir (default: the report's reports/ parent)")
    p_prep.add_argument("--repo", default=None,
                        help="git worktree holding the work (default: cwd)")
    p_prep.add_argument("--base", default=None,
                        help="frozen baseline commit (default: merge-base with origin/main, "
                             "else HEAD~1)")
    p_prep.add_argument("--tier", default=None,
                        help="packet tier (default: inherited from the newest source packet)")
    p_prep.add_argument("--focus", default=None,
                        help="Review Focus text, or a path to a file holding it "
                             "(default: the station's standard focus)")
    p_prep.add_argument("--start", default=None,
                        help="optional package-lint start commit; when given the packet is "
                             "linted with kos-pkg-lint.py --start")
    p_prep.add_argument("--no-lock-reports", action="store_false", dest="lock_reports",
                        help="do not lock the frozen reports read-only")
    p_prep.add_argument("--board", default=sys.executable)
    p_prep.add_argument("--board-args", default=json.dumps([os.path.expanduser("~/.kos-work/Universe-Keyboard/tools/kos-board.py")]))
    p_prep.add_argument("--board-roles-dir", default=None,
                        help="KOS-ROLES dir holding BOARD.md (default: KOS_HOME or ~/.kos-work)")
    p_prep.set_defaults(lock_reports=True, cmd="prepare-next")

    import kos_watch  # O90: read-only PM report watch
    p_watch = sub.add_parser("watch", help="O90 read-only scan for newly returned reports and pending relays")
    kos_watch.attach_arguments(p_watch)

    args = parser.parse_args(argv)
    if args.cmd == "render":
        return cmd_render(args)
    if args.cmd == "final":
        return cmd_final(args)
    if args.cmd == "relay-quality":
        return cmd_relay_quality(args)
    if args.cmd == "relay-exec":
        return cmd_relay_exec(args)
    if args.cmd == "relay-publish":
        return cmd_relay_publish(args)
    if args.cmd == "profile":
        return cmd_profile(args)
    if args.cmd == "dispatch":
        return cmd_dispatch(args)
    if args.cmd == "propose":
        return cmd_propose(args)
    if args.cmd == "propose-decline":
        return cmd_propose_decline(args)
    if args.cmd == "prepare-next":
        return cmd_prepare_next(args)
    if args.cmd == "watch":
        return kos_watch.execute(args)
    return cmd_handoff(args)


ANTI_WRAP_NOTE = "# NOTE: 请将以上 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。"


def _print_anti_wrap_note() -> None:
    print(ANTI_WRAP_NOTE, file=sys.stderr)


def cmd_final(args):
    """Lint the report, then print the standard three-line handoff + block.

    The report file is never modified: lint, SHA-256 and parsing all read it
    in place, and `render_three_line` only consumes the digest.
    """
    import hashlib
    report = Path(args.report).resolve()
    if not report.is_file():
        print(f"report not found: {report}", file=sys.stderr)
        return 2
    if not args.skip_lint:
        lint = Path(__file__).resolve().parent / "kos-report-lint.py"
        linted = subprocess.run(
            [sys.executable, "-I", str(lint), str(report)],
            text=True, capture_output=True, check=False)
        if linted.returncode != 0:
            print("STOPPED: report lint failed", file=sys.stderr)
            print(linted.stdout, file=sys.stderr)
            return 1
    status, report_next_role, report_next_step = _parse_report_fields(report)
    status = (args.status or status).strip()
    next_role = (args.next_role or report_next_role or f"{PM_HANDOFF_ROLE}（PM）").strip()
    next_detail = (args.next_detail if args.next_detail is not None else (report_next_step or "")).strip()
    next_role = _auto_pick_next_role(args, report, status, next_role)
    _release_board_idle(args, report)
    suggestion = None
    suggestion_block = None
    pm_role = f"{PM_HANDOFF_ROLE}（PM）"
    name, duty = _split_next_role(next_role)
    if next_role != pm_role and name and name != PM_HANDOFF_ROLE:
        # final always hands back to the PM; a picked employee becomes a
        # separate suggestion block the PM reviews (O92 final semantics).
        suggestion = next_role
        block_role = pm_role
    else:
        block_role = None
    if suggestion and not (args.entry_path or args.block_path):
        # O207: the suggestion is a real 5-line dispatch block rendered
        # through format_dispatch_block — its role field is canonicalized
        # to a standard department-pool name, never the picked person.
        # An uncanonicalizable duty refuses the block (fail-closed for the
        # block, never a personal name) but does not brick the PM handback:
        # final still hands back to Jack（PM）, who routes manually.
        try:
            suggestion_block = format_dispatch_block(
                report.parent.parent.name, duty, str(report), _sha256(str(report)))
        except ValueError as exc:
            print(f"# NOTE: 建议派发块已跳过，交回 PM 人工路由：{exc}", file=sys.stderr)
    print(render_three_line(status, args.summary, next_role, next_detail, str(report),
                            entry_path=args.entry_path, task_title=args.task_title,
                            block_path=args.block_path, block_role=block_role))
    if suggestion_block:
        print()
        print("## 建议派发（PM 复核后使用）")
        print(suggestion_block)
    warning = _suggest_pending_warning(str(report), force=not args.skip_lint)
    if warning:
        print(warning)
    _print_anti_wrap_note()
    return 0


def _release_board_idle(args, report: Path) -> None:
    """Best-effort: flip the report actor's board slot back to idle (O77).

    Reads the actor name from report line 2 (or --actor); any failure only
    prints a stderr note and never blocks the final handoff output.
    """
    name = getattr(args, "actor", None) or _identity_name(report)
    if not name:
        print("# NOTE: board idle release skipped: no actor name in report line 2", file=sys.stderr)
        return
    task_id = report.parent.parent.name
    explicit = getattr(args, "board_roles_dir", None)
    if explicit:
        roles_dir = explicit
    elif os.environ.get("KOS_HOME"):
        roles_dir = os.path.join(os.environ["KOS_HOME"], "KOS-ROLES-001")
    else:
        roles_dir = os.path.expanduser("~/.kos-work/Universe-Keyboard/KOS-ROLES-001")
    board_md = os.path.join(roles_dir, "BOARD.md")
    # Only flip the slot when the board actually shows this actor as busy on
    # this exact task; otherwise leave it alone (never touch other rows).
    hit = False
    try:
        for l in open(board_md, encoding="utf-8"):
            c = [x.strip() for x in l.strip().strip("|").split("|")]
            if len(c) >= 4 and c[0] == name and c[1] == "工作中" and c[2] == task_id:
                hit = True
                break
    except OSError:
        hit = False
    if not hit:
        print("# NOTE: board idle release skipped: no busy row for this actor+task", file=sys.stderr)
        return
    try:
        argv = [args.board] + json.loads(args.board_args) + ["set", roles_dir, name, "idle", task_id]
        result = subprocess.run(argv, capture_output=True, text=True, timeout=30)
        if result.returncode != 0:
            print("# NOTE: board idle release failed (nonfatal): "
                  + (result.stderr or result.stdout or "").strip(), file=sys.stderr)
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        print(f"# NOTE: board idle release failed (nonfatal): {exc}", file=sys.stderr)


def _parse_report_fields(report: Path) -> tuple[str, str, str]:
    """Return (status, next_role, next_step) read from the report without writing."""
    text = report.read_text(encoding="utf-8")
    lines = text.splitlines()
    status = lines[0].strip().split()[0] if lines and lines[0].strip() else ""
    next_role = ""
    next_step = ""
    if RELAY_SECTION_HEADING in text:
        sec = text.split(RELAY_SECTION_HEADING, 1)[1]
        m = re.search(r"next_role[^\n:：]*[:：]\s*`?([^\n`]+)", sec)
        if m:
            next_role = m.group(1).strip()
        m = re.search(r"next_step[^\n:：]*[:：]\s*`?([^\n`]+)", sec)
        if m:
            next_step = m.group(1).strip()
    return status, next_role, next_step


# KOS-PROPOSAL-HEADING-BILINGUAL-001-REV2：词表在 clauses_spec（唯一一份），
# 本文件只保留判定，不再自带副本。
#
# 撤回上一轮的说法：这里原先写「判定口径与 kos_suggest.py 的 HEADINGS、
# tools/kos-report-lint.py 的正则一致：小写 substring，大小写不敏感」。实测
# 冻结基线 b99e40b 上并没有那条共享规则——四处既有匹配器全是「锚定标题行、
# 只认中文」：
#   kos_suggest.py:215          l.startswith('#') and HEADING in l
#   scripts/kos/kos-report-lint.py:238   ^\s*#{1,6}\s*观察与改进意见
#   tools/kos-report-lint.py:141         ^ {0,3}##[ \t]+观察与改进意见...[ \t]*$
#   check_report.py:155                  ^#{1,3}\s*观察与改进意见
# 没有一处是小写 substring 匹配，也没有一处认英文形态。共享的是词表，不是规则。


def has_suggest_section(text: str) -> bool:
    """报告文本是否含建议段标题（中/英任一形态）。

    可接受集合（每一条都有 tests/test_proposal_heading_bilingual_001.py 的
    对应用例钉住，见 SuggestGateAcceptanceSetTests）：
      1. 中文标题行，如 "## 观察与改进意见"；
      2. 英文标题行，如 "## Observations & Suggestions"；
      3. 上述两者的任意大小写变体；
      4. 不带 "#" 的写法（加粗或纯文本一行）——本判定不做锚定；
      5. 正文或代码块里提到的同一短语——**故意接受**。
    不接受：完全不出现该短语的文档；近似措辞（"Observations and Suggestions"、
    "观察与建议"）。

    第 4、5 条比上面那四个锚定匹配器宽松，这是有意的取舍：两个错误方向的代价
    不对称。误判为「有」只多跑一次只读的 kos_suggest.py pending；误判为「没有」
    就静默丢掉未登记意见的 ⚠ 提醒——正是本判定要修的那个缺陷。故宁可放宽。
    """
    lowered = text.lower()
    return any(heading.lower() in lowered for heading in SUGGEST_SECTION_HEADINGS)


def _suggest_pending_warning(report_path: str, force: bool = False) -> str:
    """O88: safe read-only call to kos_suggest.py pending.

    Returns a ⚠ warning string when the report has unregistered suggestion
    items, or an empty string when the section is missing, empty, or all
    registered.  Never writes to SUGGESTIONS.json (kos_suggest.py pending is
    read-only) and never blocks the handoff exit code.

    When *force* is False (the caller passed --skip-lint), the call is only
    made if the report actually contains a suggestion-section heading (Chinese
    or English) — this avoids running pending on reports that have no
    suggestions section at all.
    """
    suggest_script = os.path.join(SCRIPT_DIR, "kos_suggest.py")
    if not force:
        try:
            text = open(report_path, encoding="utf-8").read()
        except OSError:
            return ""
        if not has_suggest_section(text):
            return ""
    try:
        result = subprocess.run(
            [sys.executable, "-I", "-B", suggest_script, "pending", report_path],
            capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return ""
    out = result.stdout.strip()
    if not out or out.startswith("MISSING_SECTION") or out.startswith("无意见"):
        return ""
    if out.startswith("该报告") and "均已登记" in out:
        return ""
    # Count unregistered items (lines starting with "  - ")
    count = sum(1 for line in out.splitlines() if line.strip().startswith("- "))
    if count == 0:
        return ""
    return (f"\n⚠ 报告含 {count} 条未登记观察意见，"
            f"请 PM 运行 kos_suggest.py pending/add")


if __name__ == "__main__":
    sys.exit(main())
