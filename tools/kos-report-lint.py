#!/usr/bin/env python3
"""Forwarder: authoritative lint lives in the repository (scripts/kos/kos-report-lint.py, PR #283).
KOS-home addition (KOS-WORKFLOW-001, 2026-11-14): when the lint passes and the report's first line is a
terminal status, release the author's board badge (name from line 2, task from the path).
Opt out with --no-release or KOS_NO_RELEASE=1. Never changes the lint's exit code.
Repo copy (KOS-REPORT-DISCIPLINE-LINT-001, forwarded from the KOS root): resolves the
delegated lint and kos-suggest.py relative to this file's repository instead of a
hardcoded home path, and adds opt-in report-discipline checks:

  --discipline  R1 first line must be a BARE terminal status word
                (DONE/PASS/FAIL/STOPPED/BLOCKED/PARTIAL/CHANGES_REQUESTED/WAITING_CI
                — no suffix, no task id, no dash);
                R2 report bodies must not contain worker-authored dispatch-block
                syntax (任务：/角色：/包路径：/SHA-256： block-shaped lines, or a bare
                授权，直接执行 line) — handoff stays next_role:/next_step: or the
                交回 free-text form, and ONLY the PM creates dispatch blocks via
                kos_handoff.py dispatch;
                R3 terminal DONE/PASS/FAIL reports must contain a closing
                badge-release line (看板角色：<name> 已交卸, a set <name> idle
                record, or the kos 牌子已改回空闲 record) confirming the worker
                released their own board seat.
                Each violation prints a named, greppable error with the line
                number (R1_FIRST_LINE_NOT_BARE_STATUS / R2_WORKER_DISPATCH_BLOCK /
                R3_MISSING_BADGE_RELEASE; line 0-style "not found" gaps anchor at
                the report's last line). Without --discipline nothing changes, so
                existing callers are unaffected."""
import os, re, subprocess, sys
_DEFAULT_REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TARGET = os.path.join(os.environ.get("UK_REPO", _DEFAULT_REPO), "scripts", "kos", "kos-report-lint.py")
require_problems = "--require-problems" in sys.argv[1:]
require_publish_params = "--require-publish-params" in sys.argv[1:]
require_discipline = "--discipline" in sys.argv[1:]
args = [a for a in sys.argv[1:] if a not in ("--no-release", "--require-problems", "--require-publish-params", "--discipline")]
rc = subprocess.call([sys.executable, "-I", "-B", TARGET, *args])

# KOS-REPORT-DISCIPLINE-LINT-001: the three report-discipline rules, checked on
# the report file itself (the delegated scripts/kos lint stays untouched — the
# old copy is out of scope for this task).
DISCIPLINE_STATUSES = (
    "DONE", "PASS", "FAIL", "STOPPED", "BLOCKED", "PARTIAL", "CHANGES_REQUESTED", "WAITING_CI")
TERMINAL_BADGE_STATUSES = ("DONE", "PASS", "FAIL")
DISPATCH_KEY_LINES = ("任务：", "角色：", "包路径：", "SHA-256：")
DISPATCH_AUTH_LINE = "授权，直接执行"
DISPATCH_WINDOW_LINES = 6   # a dispatch block is 5 fixed lines; keys spread wider than this are prose
DISPATCH_WINDOW_MIN_KEYS = 3  # single-key lines (e.g. quoted SHA-256：…) are legitimate report content
BADGE_RELEASE_PATTERNS = (
    re.compile(r"看板角色：\S+\s+已交卸"),
    re.compile(r"set\s+\S+\s+idle\b"),
    re.compile(r"牌子已改回空闲"),
)

def _discipline_problems(lines):
    stripped = [line.strip() for line in lines]
    problems = []
    first = stripped[0] if stripped else ""
    # R1: bare terminal status first line — no suffix, no task id, no dash.
    if first not in DISCIPLINE_STATUSES:
        shown = first if len(first) <= 48 else first[:45] + "..."
        problems.append(
            f"R1_FIRST_LINE_NOT_BARE_STATUS: line 1: 首行不是裸终态词"
            f"（{'/'.join(DISCIPLINE_STATUSES)} 之一，无后缀/任务号/破折号）：{shown}")
    # R2: no worker-authored dispatch blocks. 授权，直接执行 is a block-shaped
    # line on its own; the four keys only count as a block when >=3 distinct
    # keys appear as line prefixes within one dispatch-block-sized window, so
    # legitimately quoted single lines (SHA-256：…, 任务：…) stay clean.
    i, n = 0, len(stripped)
    while i < n:
        line = stripped[i]
        if line.startswith(DISPATCH_AUTH_LINE):
            problems.append(
                f"R2_WORKER_DISPATCH_BLOCK: line {i + 1}: 正文含派发块语法"
                f"「{DISPATCH_AUTH_LINE}」；派发块仅由 PM 经 kos_handoff.py dispatch 产生，"
                "交接只允许 next_role:/next_step: 或「交回」自由文本")
            i += 1
            continue
        window = stripped[i:i + DISPATCH_WINDOW_LINES]
        keys = {key for text in window for key in DISPATCH_KEY_LINES if text.startswith(key)}
        if len(keys) >= DISPATCH_WINDOW_MIN_KEYS:
            first_hit = min(idx for idx, text in enumerate(window)
                            if any(text.startswith(key) for key in keys))
            problems.append(
                f"R2_WORKER_DISPATCH_BLOCK: line {i + first_hit + 1}: 正文含疑似手写派发块"
                "（任务：/角色：/包路径：/SHA-256： 块状行）；派发块仅由 PM 经 "
                "kos_handoff.py dispatch 产生，交接只允许 next_role:/next_step: 或「交回」自由文本")
            i += len(window)
            continue
        i += 1
    # R3: terminal DONE/PASS/FAIL reports must close with a badge-release line.
    status = first.split()[0].upper() if first else ""
    if status in TERMINAL_BADGE_STATUSES and not any(
            pattern.search(text) for text in stripped for pattern in BADGE_RELEASE_PATTERNS):
        problems.append(
            f"R3_MISSING_BADGE_RELEASE: line {len(stripped)}: 终态 {status} 报告缺少收尾交卸行"
            "（如「看板角色：<name> 已交卸」或「set <name> idle」记录）：worker 须自行释放看板席位")
    return problems

if require_discipline:
    try:
        discipline_path = next((os.path.abspath(a) for a in args
                                if not a.startswith("-") and os.path.isfile(a)), None)
        if discipline_path:
            discipline_lines = open(discipline_path, encoding="utf-8").read().split("\n")
            discipline_problems = _discipline_problems(discipline_lines)
            for problem in discipline_problems:
                print(f"问题：{problem}", file=sys.stderr)
            if discipline_problems and rc == 0:
                rc = 1
    except (OSError, ValueError) as e:
        print(f"问题：报告纪律检查失败：{e}", file=sys.stderr)
        rc = 1
try:
    path = next((os.path.abspath(a) for a in args if not a.startswith("-") and os.path.isfile(a)), None)
    if path:
        lines = open(path, encoding="utf-8").read().split("\n")
        heading = re.compile(r"^ {0,3}##[ \t]+本轮遇到的问题(?:[ \t]+#+)?[ \t]*$")
        boundary = re.compile(r"^ {0,3}#{1,2}(?:[ \t]+|$)")
        sections = []
        for line in lines:
            if heading.match(line):
                sections.append([])
            elif boundary.match(line):
                if sections and sections[-1] is not None:
                    sections.append(None)
            elif sections and sections[-1] is not None:
                sections[-1].append(line)
        problem_sections = [section for section in sections if section is not None]
        def has_content(section):
            text = re.sub(r"<!--[\s\S]*?-->", "", "\n".join(section))
            for line in text.splitlines():
                line = re.sub(r"^\s*(?:#{3,6}\s+.*|(?:[-*+]\s+|\d+[.)、]\s*)?)", "", line).strip()
                template_placeholder = re.fullmatch(
                    r"(?:逐项|逐条)?填写[^。]*；?没有则写“无。”。?", line)
                if line and not template_placeholder and not re.fullmatch(
                        r"(?:待补充|待填写|待完善|TODO|TBD|占位)(?:[。.!！…]+)?", line, re.IGNORECASE):
                    return True
            return False
        if (require_problems and not problem_sections) or any(not has_content(section) for section in problem_sections):
            print("问题：请填写本轮遇到的问题，或明确写‘无。’；可用 kos-report-template.py 生成标准骨架", file=sys.stderr)
            if rc == 0:
                rc = 1
        if any(re.match(r"^ {0,3}##[ \t]+(?:观察与改进意见|Observations\s*&\s*Suggestions)(?:[ \t]+#+)?[ \t]*$", line, re.IGNORECASE) for line in lines):
            # KOS-REPORT-LINT-SUGGEST-PATH-FIX-001: the delegated repo ships the
            # suggest tool as scripts/kos/kos_suggest.py (underscore) next to
            # TARGET; if that is absent, fall back to an alongside-self
            # kos-suggest.py (hyphen) next to this forwarder (KOS-root
            # deployment shape). Neither site hardcodes both spellings.
            suggest = os.path.join(os.path.dirname(TARGET), "kos_suggest.py")
            if not os.path.isfile(suggest):
                suggest = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kos-suggest.py")
            pending = subprocess.run([sys.executable, "-I", "-B", suggest, "pending", path],
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if pending.returncode:
                print(pending.stdout, end="", file=sys.stderr)
                print(pending.stderr, end="", file=sys.stderr)
                if rc == 0:
                    rc = 1
        status = lines[0].strip().split()[0].upper() if lines and lines[0].strip() else ""
        identity = lines[1].strip() if len(lines) > 1 else ""
        role = re.match(r"^[^（(\s]+\s*[（(]([^）)]+)[）)]", identity)
        independent = role and re.fullmatch(
            r"(?:Quality(?:\s+Reviewer)?|质检|架构(?:审查|\s*/\s*设计)?)(?:\s*部门)?",
            role.group(1).strip(), re.IGNORECASE)
        if independent and status in {"PASS", "FAIL", "DONE", "PARTIAL", "STOPPED", "BLOCKED", "CHANGES_REQUESTED", "APPROVE", "CONDITIONAL"}:
            header = "\n".join(lines[:15])
            declaration = re.search(r"(?:跨会话独立性声明|独立性声明)\s*[：:]\s*([^\n]+)", header)
            contradiction = re.search(r"同一会话|同会话|未独立|不独立|参与了本任务|与执行者.{0,8}同.{0,4}会话", header)
            if not declaration or not re.search(r"独立|未参与", declaration.group(1)) or contradiction:
                print("问题：独立审查报告缺少有效跨会话独立性声明或声明存在矛盾", file=sys.stderr)
                rc = 1
except UnicodeDecodeError as e:
    print(f"问题：报告不是有效 UTF-8：{e}", file=sys.stderr)
    rc = 1
except (OSError, ValueError) as e:
    print(f"问题：独立性声明检查失败：{e}", file=sys.stderr)
    rc = 1
# KOS-PM-OFFLOAD-P1-001: --require-publish-params validates the machine-readable
# Publish relay footer on Quality PASS reports (design-kos-pm-offload-r1.md §2/§5 P1).
# Quality PASS reports missing the block or any of the 6 keys -> fail; other
# statuses/roles skip the rule so existing non-Quality lints stay green.
PUBLISH_PARAMS_HEADING = "## Publish 接力参数（机器可读）"
PUBLISH_PARAM_KEYS = ("branch", "commit", "pr", "worktree", "forbidden", "report_path")
if require_publish_params:
    try:
        params_path = next((os.path.abspath(a) for a in args
                            if not a.startswith("-") and os.path.isfile(a)), None)
        problems = None
        if params_path:
            plines = open(params_path, encoding="utf-8").read().split("\n")
            pstatus = plines[0].strip().split()[0].upper() if plines and plines[0].strip() else ""
            pidentity = plines[1].strip() if len(plines) > 1 else ""
            prole = re.match(r"^[^（(\s]+\s*[（(]([^）)]+)[）)]", pidentity)
            is_quality = bool(prole and re.fullmatch(
                r"Quality(?:\s+Reviewer)?|质检(?:\s*部门)?",
                prole.group(1).strip(), re.IGNORECASE))
            if not is_quality:
                # Fallback probe (KOS-PM-OFFLOAD-P1-001 r2, Quality r1 Blocking
                # Finding): the report template's own identity line is the
                # `Name: …; Department: Quality Reviewer; …` form with no
                # parenthesized role; recognize it or real Quality reports are
                # silently not enforced.
                m_dept = re.search(
                    r"Department:\s*(Quality(?:\s+Reviewer)?|质检(?:\s*部门)?)\s*[;；]",
                    pidentity, re.IGNORECASE)
                is_quality = bool(m_dept)
            if pstatus == "PASS" and is_quality:
                problems = []
                start = None
                for i, line in enumerate(plines):
                    if re.match(r"^ {0,3}##[ \t]+Publish 接力参数（机器可读）(?:[ \t]+#+)?[ \t]*$", line):
                        start = i
                        break
                if start is None:
                    problems.append(f"缺少 {PUBLISH_PARAMS_HEADING} 机器可读接力参数节")
                else:
                    values = {}
                    in_fence = False
                    for line in plines[start + 1:]:
                        stripped = line.strip()
                        if not in_fence:
                            if stripped.startswith("```"):
                                in_fence = True
                            continue
                        if stripped.startswith("```"):
                            break
                        kv = re.match(r"([A-Za-z_]+)\s*[：:]\s*(.*)", stripped)
                        if kv:
                            values[kv.group(1)] = kv.group(2)
                    for key in PUBLISH_PARAM_KEYS:
                        if key not in values:
                            problems.append(f"接力参数缺少键：{key}")
                        elif not values[key].strip().strip("`").strip():
                            problems.append(f"接力参数键为空：{key}")
        if problems:
            for problem in problems:
                print(f"问题：{problem}", file=sys.stderr)
            if rc == 0:
                rc = 1
    except (OSError, ValueError) as e:
        print(f"问题：Publish 接力参数检查失败：{e}", file=sys.stderr)
        rc = 1
if rc == 0 and "--no-release" not in sys.argv and not os.environ.get("KOS_NO_RELEASE"):
    try:
        path = next((os.path.abspath(a) for a in args if not a.startswith("-") and os.path.isfile(a)), None)
        if path:
            lines = open(path, encoding="utf-8").read().split("\n")
            # O211：终态判定统一 .strip().upper()，与独立性检查口径一致，大小写混合首行不漏触发
            status = lines[0].strip().split()[0].upper() if lines and lines[0].strip() else ""
            m2 = re.match(r"([A-Za-z]+)[（(]", lines[1].strip()) if len(lines) > 1 else None
            m3 = re.search(r"/Universe-Keyboard/([^/]+)/reports/", path)
            if status in {"PASS", "FAIL", "DONE", "PARTIAL", "STOPPED", "BLOCKED", "CHANGES_REQUESTED"} and m2 and m3:
                name, task = m2.group(1), m3.group(1)
                roles = os.environ.get("KOS_ROLES", os.path.expanduser("~/.kos-work/Universe-Keyboard/KOS-ROLES-001"))
                board = open(os.path.join(roles, "BOARD.md"), encoding="utf-8").read()
                if re.search(rf"^\| {name} \| 工作中 \| {re.escape(task)} \|", board, re.M):
                    here = os.path.dirname(os.path.abspath(__file__))
                    subprocess.call(["bash", os.path.join(here, "kos-role-release.sh"), name, task, status], stdout=subprocess.DEVNULL)
                    print(f"[kos] 牌子已改回空闲：{name} · {task} · {status}")
    except Exception as e:  # never break the lint
        print(f"[kos] 自动释放牌子跳过：{e}", file=sys.stderr)
sys.exit(rc)
