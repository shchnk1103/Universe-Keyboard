#!/usr/bin/env python3
"""kos-report-lint.py <报告.md> [--max-bytes N] [--warn-bytes N] [--rep-lines 20]
机械检查"摘要报告"是否合规（O16）：大小、首行状态、机器输出整段内嵌、引用的日志路径+SHA 是否实测一致。
默认上限按文件名分层：design-*.md 与 arch-review-*.md 为 24576 字节（16384 提醒），其余报告为 12288（8192 提醒）。
显式 --max-bytes / --warn-bytes 始终覆盖默认值。
退出码：0 合规；1 有问题（逐条打印）。只读。"""
import sys, re, hashlib, os, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from clauses_spec import (PM_HANDOFF_ROLE, RELAY_SECTION_HEADING, REPORT_IDENTITY_RE, NEXT_HANDOFF_RE,
                         NEXT_HANDOFF_PACKET_TYPES, SUGGEST_SECTION_HEADING,
                         THREE_LINE_FINAL_LABELS)
# KOS-HYGIENE-POLISH-001: the error text below lists the accepted packet types.
# It is rendered from the single source, not typed out again, so a new value
# can never be accepted by the grammar while the message still tells workers
# to write an old one.
PACKET_TYPE_HINT = "|".join(NEXT_HANDOFF_PACKET_TYPES)
# KOS-ROLE-VOCAB-ONE-SOURCE-001：角色词表只有一个源。正名、别名（部门池名、
# 旧职责名）与部门名正则都来自 kos_roles；本文件不再自带第二份角色清单。
from kos_roles import (RoleError, department_name_pattern,
                       is_known_role_text, load_roster, resolve)
# The roster is read once; every role check below (R7 and the R6 vocabulary)
# uses this same object.
_ROSTER = load_roster()
# KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：终态词表改为从唯一权威源导入。
# APPROVE / CONDITIONAL 是 lint 专用的状态词（质检结论），不属于终态词汇表，
# 故单列为局部常量，与 TERMINAL_STATUSES 合并后作为 lint 的合法首行集合。
#
# 同级模块缺失时回退到与权威源同值的内嵌副本（单文件部署场景）。
try:
    from kos_terminal_status import TERMINAL_STATUSES, is_terminal_first_line
except ImportError:  # pragma: no cover - single-file deployment fallback
    import warnings
    warnings.warn(
        "kos_terminal_status.py not found next to kos-report-lint.py — using "
        "the embedded fallback vocabulary (same values).",
        RuntimeWarning, stacklevel=2)
    TERMINAL_STATUSES = (
        "CHANGES_REQUESTED", "WAITING_CI", "DONE", "PASS",
        "FAIL", "STOPPED", "BLOCKED", "PARTIAL",
    )

    def is_terminal_first_line(first: str) -> tuple:
        """Fallback classifier — same semantics as the shared module."""
        if not first:
            return None, False
        first = first.strip()
        if first in TERMINAL_STATUSES:
            return first, False
        for token in ("DONE", "STOPPED", "PASS", "FAIL", "CHANGES_REQUESTED"):
            if first.startswith(token):
                rest = first[len(token):]
                if rest and not (rest[0].isalnum() or rest[0] == "_"):
                    return token, True
                break
        return None, False

LINT_EXTRA_STATUSES = ("APPROVE", "CONDITIONAL")
LINT_STATUSES = tuple(TERMINAL_STATUSES) + LINT_EXTRA_STATUSES

args = sys.argv[1:]
require_o41 = "--require-o41" in args or os.environ.get("KOS_REQUIRE_O41") == "1"
args = [a for a in args if a != "--require-o41"]
# KOS-TEMPLATES-RELAY-001 (C): each new format check can be disabled with --no-<flag>.
CHECK_IDENTITY_LINE, CHECK_NEXT_STEP, CHECK_FINAL_BLOCK = "--no-identity-line" not in args, "--no-next-step" not in args, "--no-final-block" not in args
# KOS-BADGE-FIRST-TOOLIZE-001：终态报告必须有本人交牌收尾行（可 --no-badge-release 关闭）。
CHECK_BADGE_RELEASE = "--no-badge-release" not in args
# KOS-RELAY-L1-TOOLIZE-001（R5）：终态报告（DONE/PASS/FAIL）必须以一行机器可读
# NEXT-HANDOFF 尾注结尾（可 --no-next-handoff 关闭）。
CHECK_NEXT_HANDOFF = "--no-next-handoff" not in args
# KOS-REPORT-ENGLISH-LINT-001（R6）：AGENTS.md (Human 2026-11-27, enforced
# 2026-11-28) requires English for all KOS worker reports. The report body
# must contain no CJK characters. Exempt lines (CJK allowed): (a) badge-release
# closing lines matching BADGE_RELEASE_PATTERNS; (b) the fixed relay-section
# heading RELAY_SECTION_HEADING; (c) ``看板角色：`` prefix lines (fixed badge-
# role protocol prefix). Default ON for new reports; historical reports
# grandfathered via REPORT_ACK.json acked_at (same mechanism as R5).
# Disable flag: --no-english-only (KOS-TEMPLATES-RELAY-001 pattern).
CHECK_ENGLISH_ONLY = "--no-english-only" not in args
args = [a for a in args if a not in ("--no-identity-line", "--no-next-step", "--no-final-block", "--no-badge-release", "--no-next-handoff", "--no-english-only")]
def opt(n, d):
    return int(args[args.index(n)+1]) if n in args else d
path = args[0]
name = os.path.basename(path)
if name.endswith('.md') and (name.startswith('design-') or name.startswith('arch-review-')):
    default_max, default_warn = 24576, 16384
else:
    default_max, default_warn = 12288, 8192
mx, wn, rep = opt('--max-bytes', default_max), opt('--warn-bytes', default_warn), opt('--rep-lines', 20)
raw = open(path, 'rb').read(); txt = raw.decode('utf-8', 'replace'); lines = txt.splitlines()
bad = []
if len(raw) > mx: bad.append(f"报告 {len(raw)} 字节，超过上限 {mx}：把机器输出移到日志/附录文件，只在摘要里写路径、SHA-256、计数")
elif len(raw) > wn: print(f"提示：报告 {len(raw)} 字节，接近上限 {mx}")
status = lines[0].strip().split()[0] if lines and lines[0].strip() else ""
# KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：首行状态词判定改用共享分类器
# is_terminal_first_line（唯一权威源），与 kos-pm-poll.py / kos-board.py 等
# 完全一致——否则「终态 PASS — 说明」这类首行会被本 linter 判成「不是状态
# 词」，而 pm-poll 却认它是终态，正是本包要消灭的 drift 类别。
#
# LINT_EXTRA_STATUSES（APPROVE / CONDITIONAL）是 lint 专用状态词，不属于
# 终态词汇表，因此不走终态分类，只按首词直接接受。
_first_line = lines[0].strip() if lines else ""
_status_token, _status_legacy = is_terminal_first_line(_first_line)
if _status_token:
    status = _status_token
elif status not in LINT_STATUSES:
    bad.append("第一行不是状态词")
pre = collections.Counter()
for l in lines:
    m = re.match(r'^([A-Z][A-Z0-9_]{5,})\b', l)
    if m: pre[m.group(1)] += 1
for k, v in pre.items():
    if v > rep: bad.append(f"以 {k} 开头的行出现 {v} 次（>{rep}）：疑似整段内嵌机器输出，应改为引用日志文件")
for m in re.finditer(r'(/[^\s`（）()]+?\.(?:log|txt|md|json|patch))[^\n]{0,40}?(?:SHA-256[ ：:]*`?|`)([0-9a-f]{64})', txt):
    p, h = m.group(1), m.group(2)
    if os.path.isfile(p):
        a = hashlib.sha256(open(p,'rb').read()).hexdigest()
        if a != h: bad.append(f"引用文件 SHA 与实测不符：{p}")
has_relay = RELAY_SECTION_HEADING in txt
if require_o41 and not has_relay:
    bad.append(f"缺少 O41 接力节：{RELAY_SECTION_HEADING}")
if has_relay:
    relay_sec = txt.split(RELAY_SECTION_HEADING, 1)[1]
    m_role = re.search(r"next_role[^\n:：]*[:：]\s*`?([^\n`]+)", relay_sec)
    if not m_role:
        bad.append(f"{RELAY_SECTION_HEADING} 缺少 next_role")
    elif status in ('PARTIAL', 'BLOCKED', 'STOPPED', 'FAIL') and PM_HANDOFF_ROLE not in m_role.group(1):
        bad.append(f"状态为 {status} 时 next_role 必须交 {PM_HANDOFF_ROLE}（实为 {m_role.group(1).strip()}）")
    if CHECK_NEXT_STEP and status in ('DONE', 'PARTIAL', 'BLOCKED', 'STOPPED') and not re.search(r"next_step[^\n:：]*[:：]\s*\S", relay_sec):
        bad.append(f"{RELAY_SECTION_HEADING} 缺少 next_step：状态 {status} 须写明下一步")
# KOS-BADGE-FIRST-TOOLIZE-001：交牌收尾行判定——「已交卸」「交牌」或字面
# `kos-board.py set <实名> idle <task>` 命令行，任一命中即算收尾。
BADGE_RELEASE_PATTERNS = [
    re.compile(r"已交卸"),
    re.compile(r"已交牌|本人交牌|立即交牌|先交牌"),
    re.compile(r"set\s+\S+\s+idle"),
]
if CHECK_BADGE_RELEASE and status in ('DONE', 'PASS', 'FAIL') and not any(
        pat.search(l) for l in lines for pat in BADGE_RELEASE_PATTERNS):
    bad.append("R4_BADGE_RELEASE_LINE_MISSING：终态报告缺本人交牌收尾行"
               "（Human 常设规则 2026-11-30：终态报告落盘后立即本人交牌，"
               "先交牌再转 Quality/下一步——python3 ~/.kos-work/Universe-Keyboard/tools/"
               "kos-board.py set <领到的实名> idle <task-id>）")
# KOS-RELAY-L1-TOOLIZE-001（R5）grandfather 判定：以最近上层 REPORT_ACK.json 的
# acked_at 时间戳为准——本合并（merge of KOS-RELAY-L1-TOOLIZE-001，基线
# b559b54eb5ecb54692f7ede5df25c6df50f865f7；cutover merge SHA 记录在包报告）之前
# 已 ack 的旧报告没有尾注仍有效。cutover 时刻取合并当日末（23:59:59+0800）近似
# 「本合并前」：只多覆盖合并当日、live tools/ 尚未传播 R5 时的旧格式 ack，方向
# 安全（绝不误伤旧报告）。找不到 REPORT_ACK.json 锚的报告视为 kos-work 树外的
# 合并前产物（grandfathered）；ack 后文件又被改过（SHA 不符）→ 不豁免。
R5_CUTOVER_ACKED_AT = "2026-11-30T23:59:59+0800"
# KOS-REPORT-ENGLISH-LINT-001（R6）grandfather：英文强制规则自 2026-11-28 起在
# AGENTS.md 生效，但 enforcement（本 lint 规则）于 2026-11-30 落地。cutover 取
# 2026-11-30 末（与 R5 同日），方向安全：只多覆盖 enforcement 当日尚未传播 R6
# 时的旧格式 ack。找不到 REPORT_ACK.json 锚的报告视为 kos-work 树外的合并前产物
# （grandfathered）。
R6_CUTOVER_ACKED_AT = "2026-11-30T23:59:59+0800"
# Preserve unchanged reports acknowledged before this identity rule was introduced.
R8_CUTOVER_ACKED_AT = "2026-12-10T12:07:06+0000"

def _grandfathered(report_path, raw_bytes, cutoff_str, missing_ack_is_old=True):
    """True when the report was acked at or before *cutoff_str* per the nearest
    upstream REPORT_ACK.json. Reports outside any REPORT_ACK.json-rooted tree are
    treated as pre-cutover artifacts (grandfathered). Ack-then-modify (SHA
    mismatch) loses grandfathering."""
    import json, datetime
    d = os.path.dirname(os.path.abspath(report_path))
    for _ in range(4):
        ack_file = os.path.join(d, "REPORT_ACK.json")
        if os.path.isfile(ack_file):
            try:
                with open(ack_file, encoding="utf-8") as fh:
                    book = json.load(fh)
                rel = os.path.relpath(os.path.abspath(report_path), d)
                entry = (book.get("acked") or {}).get(rel)
                if not entry or entry.get("sha256") != hashlib.sha256(raw_bytes).hexdigest():
                    return False
                try:
                    t = datetime.datetime.strptime(entry.get("acked_at", ""), "%Y-%m-%dT%H:%M:%S%z")
                except ValueError:
                    return False
                cut = datetime.datetime.strptime(cutoff_str, "%Y-%m-%dT%H:%M:%S%z")
                return t <= cut
            except (OSError, ValueError):
                return False
        parent = os.path.dirname(d)
        if parent == d:
            return missing_ack_is_old
        d = parent
    return missing_ack_is_old

if CHECK_NEXT_HANDOFF and status in ('DONE', 'PASS', 'FAIL') and not _grandfathered(path, raw, R5_CUTOVER_ACKED_AT):
    tail = next((l for l in reversed(lines) if l.strip()), "")
    # KOS-RELAY-R5-POSITION-LINT-001（R5-POSITION）：报告里出现过 NEXT-HANDOFF 行
    # 却不在字面最后一非空行（如写在交牌收尾行之前）→ lint 失败。relay 只认末行
    # 尾注，位置不符会被误判为 grandfathered 旧报告而漏接力（live incident）。
    if not tail.startswith("NEXT-HANDOFF:") and any(
            l.strip().startswith("NEXT-HANDOFF:") for l in lines):
        bad.append("R5_NEXT_HANDOFF_NOT_LAST（R5-POSITION）：NEXT-HANDOFF 尾注不在报告末行——"
                   "终态报告的 NEXT-HANDOFF 尾注必须为字面最后一非空行（之后不得再有交牌收尾行、"
                   "说明文字等；报告本体应先交牌收尾、尾注压轴）")
    elif not tail.startswith("NEXT-HANDOFF:"):
        bad.append("R5_NEXT_HANDOFF_MISSING：终态报告（" + status + "）缺机器可读 NEXT-HANDOFF 尾注——"
                   "须以一行结尾：NEXT-HANDOFF: next_role=<部门> ; packet_type=<" + PACKET_TYPE_HINT + "> ; "
                   "input=<report path>+<SHA256>（none = 链终止，报告作为 FINAL 回到 PM；"
                   "本合并前已 ack 的旧报告按 REPORT_ACK.json acked_at grandfather）")
    elif not NEXT_HANDOFF_RE.match(tail.strip()):
        bad.append("R5_NEXT_HANDOFF_MALFORMED：NEXT-HANDOFF 尾注格式错误——"
                   "格式：NEXT-HANDOFF: next_role=<部门> ; packet_type=<" + PACKET_TYPE_HINT + "> ; "
                   "input=<report path>+<SHA256>")
    else:
        m5 = NEXT_HANDOFF_RE.match(tail.strip())
        in_path = m5.group(3)
        if os.path.isfile(in_path):
            a = hashlib.sha256(open(in_path, 'rb').read()).hexdigest()
            if a != m5.group(4): bad.append(f"R5_NEXT_HANDOFF_INPUT_SHA_MISMATCH：尾注 input 文件 SHA 与实测不符：{in_path}")
# KOS-ROLE-VOCAB-ONE-SOURCE-001（R7_ROLE_VOCAB）：接力目标角色必须是名册正名。
# Incident (2026-12-01): three reports in a row were rejected for the same
# cause — the role string used at dispatch time and the role string accepted at
# lint time came from different places. The roster spells `Quality`; a worker
# wrote `Quality 部门` in NEXT-HANDOFF and the English-only rule (R6) fired.
# This rule validates next_role against the single role vocabulary: a value
# the vocabulary knows passes (and is exempt from R6), an unknown value is
# refused with the valid list — an actionable fix, instead of making the
# worker guess from a "contains CJK" error. The strict "canonical only" gate
# belongs at generation time (kos-block.sh), before a packet goes out.
# Note: tool messages are Chinese, like every other lint message; code comments
# follow AGENTS.md (English).
# Grandfathering: same mechanism as R5/R6 (REPORT_ACK.json acked_at); the
# cutover is the end of this task's landing day, which only ever over-covers
# old acks taken before the new rule propagated.
ROLE_VOCAB_CUTOVER_ACKED_AT = "2026-12-01T23:59:59+0800"
if not _grandfathered(path, raw, ROLE_VOCAB_CUTOVER_ACKED_AT):
    # Two next_role slots: the machine tail note (format already checked by R5)
    # and the relay-section body. Both must agree with the roster — either one
    # drifting leaves the next worker unable to recognise their own role.
    role_slots = []
    tail_check = next((l for l in reversed(lines) if l.strip()), "")
    tail_m = NEXT_HANDOFF_RE.match(tail_check.strip()) if tail_check else None
    if tail_m:
        role_slots.append((tail_m.group(1).strip(), "NEXT-HANDOFF 尾注 next_role"))
    if has_relay:
        relay_check = txt.split(RELAY_SECTION_HEADING, 1)[1]
        relay_m = re.search(r"next_role[^\n:：]*[:：]\s*`?([^\n`]+)", relay_check)
        if relay_m:
            role_slots.append((relay_m.group(1).strip(), "接力节 next_role"))
    for value, where in role_slots:
        try:
            # Tolerant on purpose: this rule judges reports that are already
            # written, and the relay toolchain itself renders pool names
            # (`角色：Quality 部门`) into the five-line block it embeds. Banning
            # them here would reject the toolchain's own output. So everything
            # the vocabulary KNOWS is accepted (canonical role, alias, pool
            # name, person name, `Name（Role）` composite) and only an unknown
            # string is refused — with the valid list, and, when it is a known
            # alias, with the canonical form plus the roster line.
            # The strict gate lives at generation time (kos-block.sh).
            #
            # No roster on this machine (CI, a bare checkout)? Then a person
            # name such as `Jack` is indistinguishable from a typo, and refusing
            # it would reject the ordinary `next_role=Jack` hand-back. R7 stays
            # silent rather than guessing: it can only judge what it can parse.
            if _ROSTER is not None:
                resolve(value, _ROSTER)
        except RoleError as exc:
            bad.append("R7_ROLE_VOCAB：%s —— %s（角色词表唯一源：scripts/kos/kos_roles.py）"
                       % (where, exc))

# KOS-REPORT-ENGLISH-LINT-001（R6）：report body must be English (AGENTS.md
# 2026-11-28). CJK characters are blocked outside exempt protocol-marker lines.
#
# Exemption rule (packet wording: "EXEMPT: the badge-release closing lines and
# any line that is purely a fixed protocol marker"): a line is exempt only
# when what remains after stripping the FIXED protocol tokens is free of CJK.
# So ``结论：Quality 部门`` is exempt (the label plus the role name are both
# fixed protocol vocabulary), while ``结论：这是中文正文`` is NOT (the prose
# after the label is free text).
#
# The fixed protocol tokens are the ones the KOS toolchain itself mandates:
# (a) badge-release closing lines (BADGE_RELEASE_PATTERNS — 已交卸 /
#     已交牌|本人交牌|立即交牌|先交牌 / ``set <name> idle <task>``);
# (b) the fixed relay-section heading RELAY_SECTION_HEADING
#     (``## 下一站接力（O41）``);
# (c) the fixed protocol LABELS of the hand-back / entry blocks that
#     kos_render.py emits (交回：/ 事项：/ 报告：/ 派给：/ 任务：/ 包路径：/
#     开工文档：) plus the three-line final-message labels (结论：/
#     下一位交付：/ 报告：) — CHECK_FINAL_BLOCK and the O41 relay section
#     enforce these blocks, so their labels MUST be exempt;
# (d) the ``看板角色：`` badge-role protocol prefix;
# (e) ``NEXT-HANDOFF:`` machine-readable tail-note lines;
# (f) the suggestions-section heading — the Chinese form comes from
#     clauses_spec (SUGGEST_SECTION_HEADING), the one place the vocabulary is
#     defined; kos_suggest.py and this regex are the two matchers that read it;
# (g) department role names (``Quality 部门``, ``Executor（代码）部门`` …),
#     which appear as fixed protocol vocabulary inside relay/final blocks.
# Historical reports grandfathered via REPORT_ACK.json acked_at (same as R5).
_CJK_RE = re.compile(
    r'[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af'
    r'\u3000-\u303f\uff00-\uffef]')
_EXEMPT_PREFIX_RE = re.compile(r'^\s*看板角色[：:]')
# Fixed protocol labels. THREE_LINE_FINAL_LABELS come from clauses_spec (the
# shared clause spec); the rest are the hand-back / entry block labels that
# kos_render.py final_block() / entry_block() emit verbatim.
_RENDER_BLOCK_LABELS = ("交回：", "事项：", "派给：", "任务：", "包路径：", "开工文档：")
_PROTOCOL_LABELS = tuple(THREE_LINE_FINAL_LABELS) + _RENDER_BLOCK_LABELS
_PROTOCOL_LABEL_RE = re.compile(
    r'^\s*(?:' + '|'.join(re.escape(lbl) for lbl in _PROTOCOL_LABELS) + r')')
# KOS-PROPOSAL-HEADING-BILINGUAL-001-REV2: vocabulary from clauses_spec, not a
# second literal. The match SHAPE stays exactly what it was (anchored heading
# line, Chinese form only) — widening the R6 exemption is a separate change.
_SUGGEST_HEADING_RE = re.compile(r'^\s*#{1,6}\s*' + re.escape(SUGGEST_SECTION_HEADING))
# Fixed department-pool names used as protocol vocabulary (role slots).
# KOS-ROLE-VOCAB-ONE-SOURCE-001: the pattern is built from the shared role
# vocabulary (kos_roles.DEPARTMENT_ROOTS + canonical roles + the pool names in
# ROSTER.md), so a new pool name in the roster is exempt without touching this
# file. A missing roster falls back to kos_roles' shipped vocabulary.
_DEPT_NAME_RE = department_name_pattern(_ROSTER)
# Shape of a hand-back / entry block head: ``交回：<name>（<duty>）``. The two
# slots are validated against kos_roles (see _r6_strip_fixed_tokens).
# The protocol label is stripped before this pattern is applied, so it is
# optional here: it still has to hold when a caller passes the raw line.
_HANDOFF_HEAD_RE = re.compile(
    r'^\s*(?:(?:交回：|派给：)\s*)?([^（）()\n]*)（([^（）()\n]*)）')
# Relay-section role line: same key the relay check reads (R5/R7).
_RELAY_NEXT_ROLE_RE = re.compile(r'^\s*next_role[^\n:：]*[:：]\s*`?([^\n`]+)$')


def _r6_strip_fixed_tokens(line):
    """Remove the fixed protocol tokens from *line* and return the remainder.

    The remainder is what the English rule applies to: if it still contains
    CJK, the line carries free-text Chinese and is not exempt.
    """
    rest = line
    # Whole-line markers: the line IS the fixed marker.
    if rest.strip() == RELAY_SECTION_HEADING:
        return ""
    # Fixed protocol label (hand-back / entry / three-line final message).
    rest = _PROTOCOL_LABEL_RE.sub("", rest, count=1)
    # KOS-ROLE-VOCAB-ONE-SOURCE-001: the role/duty slots are checked against
    # the shared vocabulary (a hand-back line reads 交回：<name>（<duty>）).
    # A whole department name (``Executor（代码）部门``) is vocabulary too, and
    # must be recognised as one token before its inner ``（代码）`` is mistaken
    # for a duty slot.
    if is_known_role_text(rest.strip(), _ROSTER):
        return ""
    head = _HANDOFF_HEAD_RE.match(rest)
    if head:
        name_slot, duty_slot = head.group(1).strip(), head.group(2).strip()
        if ((re.fullmatch(r'[A-Za-z][A-Za-z0-9_-]*', name_slot)
             or is_known_role_text(name_slot, _ROSTER))
                and is_known_role_text(duty_slot, _ROSTER)):
            rest = rest[head.end():]
    # Suggestions-section heading.
    rest = _SUGGEST_HEADING_RE.sub("", rest, count=1)
    # Badge-role protocol prefix and the badge-release tokens.
    rest = _EXEMPT_PREFIX_RE.sub("", rest, count=1)
    # KOS-R6-BADGE-LINE-COLON-FIX-001: the separator introducing a
    # badge-release line's free text is part of the badge-release grammar,
    # and the usual separator is the FULL-WIDTH colon (U+FF1A), which lies
    # inside _CJK_RE. Stripping the token alone left that orphan colon behind,
    # so a legal English-only line was reported as R6_ENGLISH_ONLY.
    # Consume at most one attached separator (plus optional spaces) right
    # after the token: that keeps the exemption inside the badge-release
    # grammar — free-text Chinese after the separator is still blocked.
    for pat in BADGE_RELEASE_PATTERNS:
        rest = re.sub(r'(?:' + pat.pattern + r')[ \t]*[：:]?', '', rest)
    # NEXT-HANDOFF tail note (machine-readable, pure protocol).
    #
    # Defect 2 (KOS-REPORT-ENGLISH-LINT-001-REV2): the exemption is
    # grammar-based, not prefix-based. A line that merely *starts* with
    # "NEXT-HANDOFF:" and then carries free-text Chinese must NOT be
    # exempt — only a line that satisfies the R5 protocol grammar
    # (NEXT_HANDOFF_RE: next_role / packet_type / input+sha) is protocol.
    #
    # The grammar (rather than a plain-ASCII test) is the right oracle
    # here: real reports legitimately carry a CJK next_role such as
    # "Jack（PM）" (full-width parentheses), so an ASCII-only rule would
    # reject every tail note the toolchain actually produces.
    if rest.lstrip().startswith("NEXT-HANDOFF:"):
        match = NEXT_HANDOFF_RE.match(rest.strip())
        # KOS-ROLE-VOCAB-ONE-SOURCE-001: the next_role slot is validated by the
        # role rule (R7) with a fix message; R6 must not double-report the same
        # string. So any role the shared vocabulary knows (canonical, alias,
        # person name or Name（Role） composite) is protocol here.
        if match and (re.fullmatch(r'[A-Za-z][A-Za-z0-9_-]*(?:（[ -~]+）)?', match.group(1).strip())
                      or is_known_role_text(match.group(1).strip(), _ROSTER)):
            return ""
        return rest
    # Relay-section ``next_role`` line whose value is role vocabulary
    # (``next_role：Quinn（Quality）``). R7 owns the role verdict and prints an
    # actionable fix, so R6 must not double-report the same CJK.
    relay_role = _RELAY_NEXT_ROLE_RE.match(rest)
    if relay_role and is_known_role_text(relay_role.group(1).strip(), _ROSTER):
        return ""
    # Fixed department role names.
    rest = _DEPT_NAME_RE.sub("", rest)
    return rest


def _r6_line_exempt(l):
    """True when *l* is purely a fixed protocol marker line (CJK allowed)."""
    if not _CJK_RE.search(l):
        return True
    return not _CJK_RE.search(_r6_strip_fixed_tokens(l))


# KOS-R6-FENCED-CODE-EXEMPT-001: CJK inside a fenced code block is evidence
# (raw compiler/test output embedded verbatim), not report prose, so R6 skips
# it. Only backtick fences are recognised (the agreed wording); a tilde fence
# or single-backtick inline code stays ordinary text.
#
# Pairing is deliberate: a closing fence is a backtick run alone on its line
# (CommonMark allows trailing whitespace), and only a *closed* pair grants the
# exemption. An opening fence with no matching close exempts nothing — a
# dangling ``` must not swallow the rest of the report's Chinese.
_FENCE_OPEN_RE = re.compile(r'^ {0,3}`{3,}')
_FENCE_CLOSE_RE = re.compile(r'^ {0,3}`{3,}[ \t]*$')


def _r6_fenced_line_flags(lines):
    """Return a per-line bool: True when the line sits inside a closed fence.

    Fence delimiters themselves are marked True as part of their block (they
    carry machine-output context, e.g. an info string). Lines in an unclosed
    trailing fence are left False, so they remain subject to R6.
    """
    flags = [False] * len(lines)
    open_idx = None
    for i, l in enumerate(lines):
        if open_idx is None:
            if _FENCE_OPEN_RE.match(l):
                open_idx = i
        elif _FENCE_CLOSE_RE.match(l):
            # Mark the whole block, delimiters included.
            for j in range(open_idx, i + 1):
                flags[j] = True
            open_idx = None
    return flags


if CHECK_ENGLISH_ONLY and not _grandfathered(path, raw, R6_CUTOVER_ACKED_AT):
    fenced = _r6_fenced_line_flags(lines)
    for i, l in enumerate(lines):
        if fenced[i]:
            continue
        if _CJK_RE.search(l) and not _r6_line_exempt(l):
            bad.append(f"R6_ENGLISH_ONLY：第 {i+1} 行含 CJK 字符——AGENTS.md 要求 KOS 员工报告一律用英文"
                       "（固定协议标记行除外：交牌行、协议标签行、接力节标题、"
                       "看板角色行、观察与改进意见标题、部门角色名；"
                       "围栏代码块内的机器输出豁免）；"
                       "可用 --no-english-only 关闭本规则")
            break
if CHECK_IDENTITY_LINE:
    if len(lines) < 2 or not lines[1].strip():
        bad.append("第二行缺少身份信息")
    elif not _grandfathered(path, raw, R8_CUTOVER_ACKED_AT, missing_ack_is_old=False) and not REPORT_IDENTITY_RE.fullmatch(lines[1].strip()):
        bad.append("R8_IDENTITY_FORMAT：第二行格式错误；示例：Lucy (Executor); runtime identity: Codex")
if any(re.search(r'交回[：:]|交给|交回给', line) for line in lines) and any(
        item.startswith(('R4_BADGE_RELEASE_LINE_MISSING', 'R5_NEXT_HANDOFF_MISSING')) for item in bad):
    import shlex
    task_guess = os.path.basename(os.path.dirname(os.path.dirname(os.path.abspath(path))))
    cmd = [sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'kos-handoff-note.py'),
           '--task', task_guess, '--report', os.path.abspath(path)]
    bad.append('生成交接：' + shlex.join(cmd))
if CHECK_FINAL_BLOCK and has_relay and status in ('DONE', 'PARTIAL', 'BLOCKED', 'STOPPED') and not re.search(r"```text\n交回：", txt):
    bad.append("缺少末尾最终消息三行段（```text 交回：…）")
print("\n".join(("问题：" + b) for b in bad) if bad else "OK")
sys.exit(1 if bad else 0)
