#!/usr/bin/env python3
"""kos-suggest: register report suggestions ("观察与改进意见"), count repeats, raise priority.

Human 2026-11-15 approved: suggestions are registered by tool, not by memory; the
same topic raised again raises the priority of the work item it is linked to.

Data  SUGGESTIONS.json            one record per topic (count, link, status, sources)
Log   PM-LOG/suggestions-ledger.md  append-only human-readable ledger (one row per mention)

  add --task T --report PATH --text "一句话" --topic KEY [--layer L] [--status S] [--link ID]
        Register one suggestion. Same --topic again = repeat: count +1.
        2nd mention: shown in digest. 3rd and later: linked queue item moves up one
        place (never above rank 2) and the output says to tell the Human.
  topics [WORD]     list topic keys (use before add, to reuse an existing key)
  link TOPIC ID     attach a topic to a register item (kos-q id)
  status TOPIC S    open / in-progress / done / rejected / needs-Human
                    (Chinese aliases 新/已采纳/已拒绝/已完成/需 Human 决定 still accepted)
  pending [REPORT]  no arg: list open topics ordered by priority→count→age.
                    with REPORT: exit 1 if the report has unregistered suggestions.
                    Section headings recognised: 观察与改进意见, Observations,
                    Observations (non-blocking), Observations & Suggestions, Findings
                    (a Findings section holding only None / No blocking findings. is
                    "no suggestions").
  priority TOPIC P  set priority tier: P0 (blocks release) / P1 (release-relevant) / P2 (routine)
  render            regenerate the live ledger from SUGGESTIONS.json (open items only)
  migrate           parse the flat ledger into the data model, archive history, verify
  verify            assert archived-row count == pre-migration row count
  prune-empty-sentinel [--topic KEY]
                    one-shot: back up SUGGESTIONS.json under PM-LOG/, drop sources
                    of KEY (default report-empty-sentinel) whose text is an empty
                    sentinel, recount, and delete the topic if nothing remains.
  digest            early-upgrade block first (unlinked P0/P1 and unlinked repeats),
                    then repeats (count>=2, still open) with their register link state.
  verify-report REPORT  read-only: print every suggestion of one report as
                    SUGGEST-REGISTERED / SUGGEST-MISSING / SUGGEST-UNPARSED;
                    exit 1 when anything is missing/unparsed, else 0. Never writes.
  register_report(REPORT, TASK)  library entry (KOS-SUGGEST-AUTOREG-001): register
                    every suggestion of a returned report through the same code
                    path as `add` (same [task, report-sha8, text] idempotency key).
                    Called by kos-pm-poll.py `ack`; creates `auto-<hash8>` topics,
                    never auto-links, never changes priority.
Statuses that close a topic: rejected, done.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import time

ROOT = os.environ.get('KOS_HOME', os.path.expanduser('~/.kos-work/Universe-Keyboard'))
DATA = os.path.join(ROOT, 'SUGGESTIONS.json')
LEDGER = os.path.join(ROOT, 'PM-LOG', 'suggestions-ledger.md')
QUEUE = os.path.join(ROOT, 'QUEUE.json')
TODAY = time.strftime('%Y-%m-%d')
REGISTER = os.path.join(ROOT, 'KOS-IMPROVEMENT-REGISTER.md')
OXX_RE = re.compile(r'^O\d+$')
AUTO_STATUS = '待Human拍板'  # KOS-SUGGEST-AUTO-PROMOTE-001: never auto-立项为 待实施


def link_ok(link_id, register=None):
    """Accept a kos-q id or an Oxx register id (KOS-SUGGEST-LINK-001, fixed here
    for the in-repo copy which had lost the Oxx half; see O94)."""
    if queue_item(link_id):
        return True
    if OXX_RE.match(link_id):
        reg = register or REGISTER
        if os.path.exists(reg):
            with open(reg, encoding='utf-8') as f:
                return re.search(r'(?<![A-Za-z0-9])' + re.escape(link_id) + r'(?![0-9])', f.read()) is not None
    return False


def auto_register(register, topic, text, task, rsha, count):
    """Append a new Oxx row right after the current max Oxx row (KOS-SUGGEST-AUTO-PROMOTE-001).

    Status is fixed to 待Human拍板; no priority or rank is ever touched.
    Returns the new id, or None when the register cannot be updated.
    """
    if OXX_RE.match(topic):
        return None
    if not os.path.exists(register):
        print(f'警告：登记簿不存在，无法自动入账：{register}')
        return None
    with open(register, encoding='utf-8') as f:
        lines = f.read().split('\n')
    rows = [(i, int(re.match(r'\|\s*O(\d+)\s*\|', l).group(1)))
            for i, l in enumerate(lines) if re.match(r'\|\s*O\d+\s*\|', l)]
    new_id = f'O{max(n for _, n in rows) + 1}' if rows else 'O1'
    source = task or f'报告 {rsha}'
    row = (f'| {new_id} | **[P3 自动登记]** {topic}：{text[:160]} | G6 | '
           f'{TODAY} kos-suggest 自动登记（独立提及 {count} 次，最近 {source}） | '
           f'{AUTO_STATUS} | — | 由 kos_suggest.py 在第 {count} 次独立提及时自动追加，'
           f'待 Human 拍板立项或关闭，不自动排期 | 待 Human 决定 |')
    insert_at = (rows[-1][0] + 1) if rows else len(lines)
    lines.insert(insert_at, row)
    with open(register, 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines))
    return new_id


def independent(t, task, rsha):
    """KOS-SUGGEST-AUTO-PROMOTE-001: a mention counts only once per task; without
    a task, once per report."""
    if task:
        return all(s[0] != task for s in t['sources'])
    return all(s[1] != rsha for s in t['sources'])


def sha8(path):
    with open(path, 'rb') as f:
        return hashlib.sha256(f.read()).hexdigest()[:8]


# KOS-LINT-PRECHECK-001（Ivy 意见账 auto-approve-skip-discipline-lint）：
# 自动批准（count>=3 未挂接时的 auto_register 自动入账）授予前，先对关联报告
# 跑适用的 report-lint 检查。复用同级目录的 kos-report-lint.py（不复制 lint
# 逻辑；alongside-self 解析，KOS_SUGGEST_REPORT_LINT 仅作测试/部署路径覆盖）。
# fail-closed：lint 失败扣留批准并记 lint-blocked；无法核验扣留批准并记
# lint-unverifiable，绝不静默批准；lint 干净才走原自动入账行为。
REPORT_LINT = os.environ.get('KOS_SUGGEST_REPORT_LINT') or os.path.join(
    os.path.dirname(os.path.abspath(__file__)), 'kos-report-lint.py')
LINT_BLOCKED, LINT_UNVERIFIABLE, LINT_CLEAN = 'lint-blocked', 'lint-unverifiable', 'lint-clean'
# 把 kos-report-lint.py 的问题文案映射为稳定规则名；未识别文案原样截断记录。
LINT_RULE_PATTERNS = (
    ('超过上限', 'report-size-limit'),
    ('第一行不是状态词', 'status-first-line'),
    ('疑似整段内嵌机器输出', 'machine-output-inline'),
    ('引用文件 SHA 与实测不符', 'referenced-sha-mismatch'),
    ('缺少 O41 接力节', 'relay-section-missing'),
    ('缺少 next_role', 'relay-next-role-missing'),
    ('next_role 必须', 'relay-next-role-not-pm'),
    ('缺少 next_step', 'relay-next-step-missing'),
    ('第二行为空', 'identity-line-missing'),
    ('缺少末尾最终消息三行段', 'final-handoff-block-missing'),
)


def lint_rule_names(output):
    names = []
    for line in output.splitlines():
        msg = line.strip()
        if not msg:
            continue
        for pat, name in LINT_RULE_PATTERNS:
            if pat in msg:
                names.append(name)
                break
        else:
            names.append(msg[:80])
    return names


def lint_precheck(report):
    """Run the sibling report-lint on the linked report before an auto-approval.

    Returns (state, rules): state is LINT_CLEAN / LINT_BLOCKED / LINT_UNVERIFIABLE;
    rules lists the failing rule names for LINT_BLOCKED (else []). Read-only:
    never modifies the report, the register, the queue or REPORT_ACK.json.
    """
    if not os.path.isfile(report):
        return LINT_UNVERIFIABLE, []
    try:
        with open(report, 'rb'):
            pass
    except OSError:
        return LINT_UNVERIFIABLE, []
    if not os.path.isfile(REPORT_LINT):
        return LINT_UNVERIFIABLE, []
    try:
        proc = subprocess.run([sys.executable, '-B', REPORT_LINT, report],
                              capture_output=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return LINT_UNVERIFIABLE, []
    if proc.returncode == 0:
        return LINT_CLEAN, []
    if proc.returncode != 1:
        return LINT_UNVERIFIABLE, []  # lint crash（exit>=2）不可作批准依据
    return LINT_BLOCKED, lint_rule_names(proc.stdout.decode('utf-8', 'replace'))


STATUSES = ('新', '已采纳', '已拒绝', '不采纳', '已完成', '已关闭', '关闭', '需 Human 决定')
CLOSED = ('已拒绝', '不采纳', '已完成', '已关闭', '关闭')

# KOS-SUGGESTION-BACKLOG-SPLIT-001: canonical priority + status model.
# Priority tiers: P0 blocks release / P1 release-relevant / P2 routine (default).
PRIORITIES = ('P0', 'P1', 'P2')
DEFAULT_PRIORITY = 'P2'
# Canonical English statuses; Chinese aliases map onto these.
CANON_STATUSES = ('open', 'in-progress', 'done', 'rejected', 'needs-Human')
CANON_CLOSED = ('done', 'rejected')
# Old Chinese status → canonical English (KOS-SUGGESTION-BACKLOG-SPLIT-001).
STATUS_ALIAS = {
    '新': 'open', '已采纳': 'open', '采纳': 'open',
    '已完成': 'done', '已关闭': 'done', '关闭': 'done', '完成': 'done', '已处理': 'done',
    '已拒绝': 'rejected', '不采纳': 'rejected',
    '需 Human 决定': 'needs-Human',
    # canonical passthrough
    'open': 'open', 'in-progress': 'in-progress', 'done': 'done',
    'rejected': 'rejected', 'needs-Human': 'needs-Human',
}
# Canonical → display (for the ledger render and human output).
STATUS_DISPLAY = {
    'open': 'open', 'in-progress': 'in-progress', 'done': 'done',
    'rejected': 'rejected', 'needs-Human': 'needs-Human',
}
PRIORITY_RANK = {'P0': 0, 'P1': 1, 'P2': 2}
# KOS-SELF-UPGRADE-TRIGGER-001：早期升级提醒（digest 顶部的醒目块）。
# 未挂接（link 为空）的开放主题，只要升到 P0/P1（阻塞发布 / 与发布相关）或已被
# 独立提出 ≥2 次，就是「反复出现、没人认领」的摩擦点，必须在每次 digest 主动
# 置顶，而不是等第 3 次自动入账才曝光。口径与 kos-pm-poll.py 的
# PROPOSAL_EARLY_* 保持一致（两侧各自实现，值必须同步）。
EARLY_ESCALATION_PRIORITIES = ('P0', 'P1')
EARLY_ESCALATION_REPEAT_MIN = 2
EARLY_ESCALATION_MARK = '!!! '
# KOS-ACK-LINT-GATE-001：建议段标题中英双语。中文沿用旧标题，英文模板
# （tools/kos-report-template.py template_en）用 "Observations & Suggestions"，
# 大小写不敏感匹配。用 substring 判定，兼容带括号后缀的中文标题。
# 本行来自 main（#514），落地 KOS-SUGGESTION-BACKLOG-SPLIT-001 时逐字保留。
# KOS-SELF-UPGRADE-TRIGGER-001：英文报告另有两类既有写法——`## Observations`
# （可带 `(non-blocking)` 后缀）与 `## Findings`，此前都漏检为 MISSING_SECTION。
# 它们与 `observations & suggestions` 一样按小写 substring 认，不另立匹配规则。
HEADINGS = ('观察与改进意见', 'observations & suggestions', 'observations', 'findings')
# KOS-SUGGEST-PARITY-001（F2）：`## Observations` / `## Findings` 是英文报告的
# 散文段落标题，只有列表项才算建议；中文旧标题与 `Observations & Suggestions`
# 保持逐行收集的既有行为。编号兼容 `1.` / `1)` / `1、` 与旧的 `O-1:` 写法。
LIST_ITEM = re.compile(r'^\s*(?:[-*+]|\d+[.)、]|O-?\d+[:：])\s+')
NONE_WORDS = ('没有', '没有。', '无', '无。', 'None', 'none')
# KOS-SELF-UPGRADE-TRIGGER-001：英文「无意见」写法（`- None` / `- No blocking
# findings.`）。比对前统一去尾句点、转小写，所以大小写与句点都不敏感。
NONE_PHRASES = ('none', 'no blocking findings', 'no findings', 'no suggestions')
# KOS-LINT-SUGGEST-REGRESSION-FIX-001: 报告纪律 R3 要求终态报告收尾交卸行，该行常落在
# 观察节之后，不是意见条目。三形态与 tools/kos-report-lint.py 的 BADGE_RELEASE_PATTERNS
# 保持一致（只读对齐，不改转发器）。
BADGE_RELEASE_PATTERNS = (
    re.compile(r'看板角色：\S+\s+已交卸'),
    re.compile(r'set\s+\S+\s+idle\b'),
    re.compile(r'牌子已改回空闲'),
)


def die(msg, code=2):
    print(msg, file=sys.stderr)
    sys.exit(code)


def load():
    if not os.path.exists(DATA):
        return {'topics': {}}
    with open(DATA, encoding='utf-8') as f:
        return json.load(f)


def save(db):
    tmp = DATA + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(db, f, ensure_ascii=False, indent=1)
    os.replace(tmp, DATA)


def queue_item(item_id):
    if not os.path.exists(QUEUE):
        return None
    with open(QUEUE, encoding='utf-8') as f:
        for r in json.load(f).get('items', []):
            if r['id'] == item_id:
                return r
    return None


# Exact "no suggestion" placeholders. Match the core after whitespace removal and
# after peeling wrapping punctuation — never a substring — so a real sentence
# that merely starts with 没有更多 is still a suggestion.
_WRAP_PUNCT = set('。.!！;；,，、:：?？…~～"\'“”‘’「」『』（）()[]【】<>《》·')
EMPTY_SENTINEL_CORES = frozenset({'没有更多', '无', '无。无', 'none', 'n/a'})
SUGGEST_EMPTY_SENTINEL_SKIPPED = 'SUGGEST-EMPTY-SENTINEL-SKIPPED'
PRUNE_TOPIC = 'report-empty-sentinel'


def sentinel_core(text):
    """Comparable form of a suggestion: no whitespace, no wrapping punctuation."""
    s = re.sub(r'\s+', '', text or '')
    changed = True
    while s and changed:
        changed = False
        if s[0] in _WRAP_PUNCT:
            s = s[1:]
            changed = True
        if s and s[-1] in _WRAP_PUNCT:
            s = s[:-1]
            changed = True
    return s.casefold()


def is_empty_suggestion(text):
    """True only when the whole line is an empty-suggestion sentinel.

    「没有更多问题，但 X 仍存在」 does not match: after peeling, the core is the
    whole sentence, not 没有更多.
    """
    core = sentinel_core(text)
    if core in EMPTY_SENTINEL_CORES:
        return True
    # Explicit whole-line forms found in the polluted ledger; do not swallow
    # appended findings or arbitrary descriptions of previous observations.
    exact = {
        '原报告「没有更多。」是空值，不作为新建议',
        'next_role:qualityreviewer（实为空节后接力行，非建议',
        '无新增；沿用r5报告两条既有观察（登记簿水位回写、外置/仓内suggest脚本单源化）交pm处置',
        '无新增；沿用执行者既有两条观察（登记簿水位回写、外置/仓内suggest脚本单源化）交pm处置',
    }
    return core in exact or bool(re.fullmatch(r'next_role[:：][a-z][a-z0-9_-]*', core))


def is_none_item(text):
    """True for a suggestion line that means "no suggestions" (中/英两种写法).

    `- None` / `- No blocking findings.` 这类占位内容不算意见；比对忽略大小写
    与尾句点，避免同一句换写法就又变成一条待登记意见。
    """
    if text in NONE_WORDS or is_empty_suggestion(text):
        return True
    return text.strip().rstrip('.。').strip().lower() in NONE_PHRASES


def section_items(path, drop_empty=True):
    """Return the suggestion lines of every 观察与改进意见 section (empty if none/没有).

    Subheadings (### and deeper) inside a section do not stop collection; only a
    heading of the same or higher level than the section (or a handoff block) does.
    Badge-release closing lines (R3 交卸尾注，如「看板角色：<name> 已交卸」) are skipped,
    not collected — they may fall after the section body but are handoff bookkeeping,
    not suggestions (KOS-LINT-SUGGEST-REGRESSION-FIX-001).
    """
    with open(path, encoding='utf-8') as f:
        lines = f.read().split('\n')
    starts = [i for i, l in enumerate(lines)
              if l.startswith('#') and any(h in l.lower() for h in HEADINGS)]
    if not starts:
        return None
    body = []
    for start in starts:
        heading = lines[start].lower()
        # Only the two English-only headings are prose sections; the legacy
        # Chinese heading and the explicit "& Suggestions" heading keep the
        # historical line-by-line collection.
        list_only = ('观察与改进意见' not in lines[start]
                     and 'observations & suggestions' not in heading)
        level = len(lines[start]) - len(lines[start].lstrip('#'))
        for l in lines[start + 1:]:
            if l.startswith('```'):
                break
            if l.startswith('交回：'):
                break
            if l.startswith('#'):
                l_level = len(l) - len(l.lstrip('#'))
                if l_level <= level:
                    break
                continue
            if '报告格式检查' in l or 'kos-report-lint' in l:
                continue
            if any(p.search(l) for p in BADGE_RELEASE_PATTERNS):
                continue  # R3 交卸尾注：跳过但不停收（交卸行后的普通文本仍按原逻辑处理）
            if l.strip():
                if list_only and not LIST_ITEM.match(l):
                    continue  # prose paragraph in an English-only section
                body.append(l.strip())
    items = [re.sub(r'^([-*]|\d+[.、)]|O-?\d+[:：]?)\s*', '', l) for l in body]
    items = [i for i in items if i]
    if not drop_empty:
        return items
    return [i for i in items if not is_none_item(i)
            and re.fullmatch(r'(?:没有更多|无其他建议|无其它建议)[。.!！]?', i) is None]


def normalize(text):
    return re.sub(r'\s+', '', text).strip('。.!！;；')


def canon_status(status):
    """Map any accepted status (canonical English or Chinese alias) to canonical."""
    if status in STATUS_ALIAS:
        return STATUS_ALIAS[status]
    return status


def is_closed(t):
    """True if a topic record's status is a closed (done/rejected) status.

    KOS-SELF-UPGRADE-TRIGGER-001：先规范化再判，词表只有 CANON_CLOSED 一份。
    旧记录可能还存着中文别名（已完成/已拒绝/…），只看规范值会把它们当开放
    主题继续催办（与 CLOSED 词表分叉）；records written by `add` are canonical.
    """
    return canon_status(t.get('status')) in CANON_CLOSED


def validate_status(status, task='', evidence='', reason=''):
    canon = canon_status(status)
    if canon == 'done' and not re.search(
        r'(?<![0-9A-Za-z])[0-9a-fA-F]{7,64}(?![0-9A-Za-z])|/|\.(?:md|py|sh)\b|PR\s*#\s*\d+', evidence, re.I
    ):
        die('done/已完成/已关闭 needs verifiable evidence (commit SHA / path / PR #)')
    if canon == 'rejected' and not reason.strip():
        die('rejected/已拒绝/不采纳 needs a reason')
    # 已采纳 (accepted) with a task id is fine — keep the old guard for Chinese alias.
    if status == '已采纳' and not re.search(r'\b[A-Z0-9]+-[A-Z0-9-]+\b', ' '.join((task, evidence))):
        die('已采纳需要挂接任务 ID')


def log_ledger(topic, t, text, task, rsha, layer):
    """Append one row to the human-readable, append-only ledger."""
    row = (f'| {TODAY} | {task} | {rsha} | {text.replace("|", "／")} | {layer} | '
           f'{t["status"]}｜主题 {topic} 第 {t["count"]} 次｜挂 {t["link"] or "未挂"} |\n')
    with open(LEDGER, 'a', encoding='utf-8') as f:
        f.write(row)


def apply_mention(db, topic, text, task, rsha, status='open', layer='KOS 流程',
                  report='', register='', evidence='', reason='', link='', note='',
                  auto_promote=True):
    """Record one mention of *text* under *topic* — the single mutation path.

    Shared by `add` (auto_promote=True, its historical behaviour) and by
    `register_report` (KOS-SUGGEST-AUTOREG-001, auto_promote=False). Keeping one
    implementation is what makes the idempotency key `[task, rsha, text]`, the
    `count` rule and the closed→open notice identical on both paths.

    Never persists anything itself: the caller owns save()/log_ledger(), so a
    duplicate mention leaves SUGGESTIONS.json byte-identical.

    Returns a dict:
      duplicate   True when this [task, rsha, text] source is already recorded
      grew        True when this is a new independent mention (count +1)
      count       the topic's repeat count after the call
      reopened    True when a closed topic was reopened by a new mention
      known       True when the topic already existed before this call
      promoted    the new Oxx register id when the count>=3 auto-promote ran
      lint        lint-blocked / lint-unverifiable when auto-approval was withheld
      lint_rules  failing report-lint rule names for lint-blocked
    """
    out = {'duplicate': False, 'grew': False, 'count': 0, 'reopened': False,
           'known': topic in db['topics'], 'promoted': None,
           'lint': None, 'lint_rules': [], 'skipped_sentinel': False}
    # Refuse before setdefault: a sentinel must not create a topic or a source.
    if is_empty_suggestion(text):
        print(f'{SUGGEST_EMPTY_SENTINEL_SKIPPED} {text}', file=sys.stderr)
        out['skipped_sentinel'] = True
        return out
    t = db['topics'].setdefault(topic, {'count': 0, 'status': canon_status(status), 'link': '',
                                        'layer': layer, 'priority': DEFAULT_PRIORITY,
                                        'first': TODAY, 'sources': []})
    # Migrate old Chinese-status records to canonical on touch.
    if t['status'] not in CANON_STATUSES:
        t['status'] = canon_status(t['status'])
    if 'priority' not in t:
        t['priority'] = DEFAULT_PRIORITY
    key = [task, rsha, text]
    if any(s[:3] == key for s in t['sources']):
        out['duplicate'] = True
        out['count'] = t['count']
        return out
    grew = independent(t, task, rsha)
    out['grew'] = grew
    if grew:
        t['count'] += 1
    t['last'] = TODAY
    t['sources'].append(key + [TODAY])
    if evidence:
        t['evidence'] = evidence
    if reason:
        t['reason'] = reason
    if link:
        t['link'] = link
    if note:
        t['note'] = note
    if grew and t['count'] > 1 and is_closed(t):
        print(f'注意：主题 {topic} 原状态为「{t["status"]}」却再次被提出，已改回 open')
        t['status'] = 'open'
        out['reopened'] = True
    elif grew and t['count'] == 1:
        t['status'] = canon_status(status)
    if t['count'] >= 3 and not t['link'] and auto_promote:
        # KOS-LINT-PRECHECK-001: 自动批准授予前先对关联报告跑 report-lint 预检
        # （fail-closed）。lint 失败/无法核验 → 扣留批准，条目记 lint-blocked /
        # lint-unverifiable（lint_rules 记失败规则名）；不删除任何条目、不自动
        # 合并；lint 干净 → 行为不变（照旧自动入账）。
        state, rules = lint_precheck(report)
        if state == LINT_BLOCKED:
            t['lint'] = LINT_BLOCKED
            t['lint_rules'] = rules
            out['lint'], out['lint_rules'] = LINT_BLOCKED, rules
            print('自动批准扣留（lint-blocked）：关联报告未通过 report-lint，不自动入账')
            for r in rules:
                print('  lint 失败规则：' + r)
            print('不删除任何条目；修复报告后以新报告重新 add，或由 Human/PM 手动 link')
        elif state == LINT_UNVERIFIABLE:
            t['lint'] = LINT_UNVERIFIABLE
            t.pop('lint_rules', None)
            out['lint'] = LINT_UNVERIFIABLE
            print('自动批准扣留（lint-unverifiable）：关联报告无法核验 lint，不自动入账、不静默批准')
        else:
            t.pop('lint_rules', None)
            t.pop('lint', None)
            # KOS-SUGGEST-AUTO-PROMOTE-001: auto-register one new Oxx row (待Human拍板)
            # and bind it; never auto-立项为 待实施, never change any priority/rank.
            new_id = auto_register(register, topic, text, task, rsha, t['count'])
            if new_id:
                t['link'] = new_id
                out['promoted'] = new_id
                print(f'自动入账：主题「{topic}」第 {t["count"]} 次独立提及，已在登记簿追加 {new_id}（{AUTO_STATUS}）并自动挂接')
    out['count'] = t['count']
    return out


def cmd_add(a, db):
    # KOS-SUGGESTION-BACKLOG-SPLIT-001: accept canonical English statuses and
    # Chinese aliases; store the canonical form in the record.
    raw_status = a.status
    if raw_status not in STATUSES and canon_status(raw_status) not in CANON_STATUSES:
        die('status 只能是：' + ' / '.join(STATUSES) + ' / ' + ' / '.join(CANON_STATUSES))
    # Pass the RAW status (not canon) so the 已采纳-needs-task-id guard in
    # validate_status sees the original Chinese alias and can enforce it.
    # （规范值由 apply_mention 内部换算，与旧路径同一处代码。）
    validate_status(raw_status, a.target_task or a.link, ' '.join((a.evidence, a.note)), a.reason)
    reg = a.register or REGISTER
    if a.link and not link_ok(a.link, reg):
        die(f'登记簿里没有 {a.link}（kos-q 或 KOS-IMPROVEMENT-REGISTER.md 的 Oxx 编号）；先登记再 --link')
    if not os.path.exists(a.report):
        die(f'报告不存在：{a.report}')
    rsha = sha8(a.report)
    res = apply_mention(db, a.topic, a.text, a.task, rsha, status=a.status,
                        layer=a.layer, report=a.report, register=reg,
                        evidence=a.evidence, reason=a.reason,
                        link=a.target_task or a.link, note=a.note)
    if res.get('skipped_sentinel'):
        return
    if res['duplicate']:
        die(f'已登记过（同一报告同一句）：{a.topic}', 0)
    save(db)
    t = db['topics'][a.topic]
    log_ledger(a.topic, t, a.text, a.task, rsha, a.layer)
    if res['grew']:
        print(f'已登记：{a.topic} 第 {t["count"]} 次（状态 {t["status"]}，挂 {t["link"] or "未挂"}）')
    else:
        print(f'已记录转述：{a.topic}（同任务/同报告重复，不重复计数，仍第 {t["count"]} 次；挂 {t["link"] or "未挂"}）')
    if t['count'] >= 3:
        print(f'告诉 Human：主题「{a.topic}」已被独立提出 {t["count"]} 次'
              + ('' if t['link'] else '，尚未挂登记簿，先 kos-suggest.py link 再处理'))


def registered_texts(db, rsha):
    """Normalized texts already recorded for one report (any task).

    This is the one "已登记?" rule: `pending`/`check-task`/`verify-report` and
    `register_report` all read it, so a report's suggestions cannot be pending on
    one surface and registered on another.
    """
    return {normalize(s[2]) for t in db['topics'].values()
            for s in t.get('sources', []) if len(s) > 2 and s[1] == rsha}


def pending_items(report, db, items):
    done = registered_texts(db, sha8(report))
    items = list({normalize(i): i for i in items}.values())
    matched = {i for i in items if normalize(i) in done}
    return items, matched


# KOS-SUGGEST-AUTOREG-001：员工返报告后自动、幂等地登记「观察与改进意见」。
# 复用本文件既有的解析（section_items / is_none_item / normalize）、独立的判定
# （independent）与 add 的同一条写入路径（apply_mention），不建第二套台账。
AUTO_TOPIC_PREFIX = 'auto-'
AUTOREG_LAYER = 'KOS 流程'
SUGGEST_REGISTERED = 'SUGGEST-REGISTERED'
SUGGEST_MISSING = 'SUGGEST-MISSING'
SUGGEST_UNPARSED = 'SUGGEST-UNPARSED'
SUGGEST_NO_SECTION = 'SUGGEST-NO-SECTION'
UNPARSED_REASON = 'normalize() 后为空：整条只有标点/空白，无可登记内容'


def auto_topic_key(text):
    """Deterministic topic key for a brand-new suggestion: auto-<sha256(norm)[:8]>."""
    return AUTO_TOPIC_PREFIX + hashlib.sha256(
        normalize(text).encode('utf-8')).hexdigest()[:8]


def topic_for_text(db, text):
    """Reuse an existing topic whose stored text normalizes identically.

    Never invents a semantic mapping: identical normalized text → that topic,
    otherwise the deterministic auto-key.
    """
    n = normalize(text)
    if not n:
        return None
    for k in sorted(db['topics']):
        for s in db['topics'][k].get('sources', []):
            if len(s) > 2 and normalize(s[2]) == n:
                return k
    return auto_topic_key(text)


def classify_report(report, db):
    """Read-only per-item classification of one report's suggestions.

    Returns dict(section, registered, missing, unparsed). `section` is False when
    the report has no 观察与改进意见/Findings heading at all.
    """
    items = section_items(report) if os.path.isfile(report) else None
    out = {'section': items is not None, 'registered': [], 'missing': [], 'unparsed': []}
    items = items or []
    done = registered_texts(db, sha8(report)) if items else set()
    for text in items:
        n = normalize(text)
        if not n:
            out['unparsed'].append(text)
        elif n in done:
            out['registered'].append(text)
        else:
            out['missing'].append(text)
    return out


def register_report(report, task='', db=None, layer=AUTOREG_LAYER, ledger=True):
    """Register every suggestion of a returned report — idempotent, never raises on data.

    Called by `kos-pm-poll.py ack` (KOS-SUGGEST-AUTOREG-001). Empty sections and
    "no suggestions" sentinels register nothing (section_items/is_none_item decide
    that); items already recorded for this very report sha are skipped, so
    re-running on the same report rewrites nothing. New topics are `open`,
    layer `KOS 流程`, unlinked, P2 — same as `add` — and the count>=3 auto-promote
    into KOS-IMPROVEMENT-REGISTER.md stays an `add`-only behaviour: automatic
    registration records evidence, it never links or approves on the Human's behalf.

    Returns dict(section, registered=[(topic, text)], duplicate=[(topic, text)],
    unparsed=[text], wrote=bool); nothing is written when nothing changed.
    """
    if db is None:
        db = load()
    out = {'section': False, 'registered': [], 'duplicate': [], 'unparsed': [], 'wrote': False}
    # drop_empty=False so a sentinel still reaches this loop and is reported,
    # instead of disappearing inside the parser with no stderr line.
    items = section_items(report, drop_empty=False) if os.path.isfile(report) else None
    out['section'] = items is not None
    if not items:
        return out
    rsha = sha8(report)
    changed = False
    for text in items:
        if is_none_item(text) or re.fullmatch(r'(?:没有更多|无其他建议|无其它建议)[。.!！]?', text):
            if is_empty_suggestion(text):
                print(f'{SUGGEST_EMPTY_SENTINEL_SKIPPED} {text}', file=sys.stderr)
            continue
        if not normalize(text):
            out['unparsed'].append(text)
            print(f'{SUGGEST_UNPARSED} {text} ｜ reason={UNPARSED_REASON}')
            continue
        topic = topic_for_text(db, text)
        if normalize(text) in registered_texts(db, rsha):
            out['duplicate'].append((topic, text))
            continue
        res = apply_mention(db, topic, text, task, rsha, status='open', layer=layer,
                            evidence=f'{report} sha256={_sha256_file(report)}',
                            auto_promote=False)
        if res['duplicate']:
            out['duplicate'].append((topic, text))
            continue
        changed = True
        out['registered'].append((topic, text))
        if ledger and os.path.isdir(os.path.dirname(LEDGER)):
            try:
                log_ledger(topic, db['topics'][topic], text, task, rsha, layer)
            except OSError as exc:
                print(f'警告：台账追加失败（不影响登记）：{LEDGER}: {exc}')
        print(f'{SUGGEST_REGISTERED} {topic} ｜ {"旧主题" if res["known"] else "新主题"}'
              f' 第 {res["count"]} 次 ｜ {text[:160]}')
    if changed:
        save(db)
        out['wrote'] = True
    return out


def cmd_verify_report(a, db):
    """Read-only: print each suggestion of one report as registered/missing/unparsed.

    Exit 1 when anything is missing or unparsed, else 0. Never writes (no
    SUGGESTIONS.json load/save side effect, no ledger row, no REPORT_ACK touch).
    """
    if not os.path.isfile(a.report):
        die(f'报告不存在：{a.report}')
    res = classify_report(a.report, db)
    if not res['section']:
        print(f'{SUGGEST_NO_SECTION} {a.report}')
    for text in res['registered']:
        print(f'{SUGGEST_REGISTERED} {text[:200]}')
    for text in res['missing']:
        print(f'{SUGGEST_MISSING} {text[:200]}')
    for text in res['unparsed']:
        print(f'{SUGGEST_UNPARSED} {text[:200]} ｜ reason={UNPARSED_REASON}')
    print(f'SUGGEST-VERIFY section={"yes" if res["section"] else "no"} '
          f'registered={len(res["registered"])} missing={len(res["missing"])} '
          f'unparsed={len(res["unparsed"])}')
    return 1 if (res['missing'] or res['unparsed']) else 0


def _open_topics_sorted(db):
    """Open topics ordered by priority → repeat count (desc) → age (asc first date)."""
    def sort_key(kv):
        k, t = kv
        pr = PRIORITY_RANK.get(t.get('priority', DEFAULT_PRIORITY), 2)
        return (pr, -t.get('count', 1), t.get('first', '9999'), k)
    return sorted(((k, t) for k, t in db['topics'].items() if not is_closed(t)), key=sort_key)


def cmd_pending(a, db):
    # KOS-SUGGESTION-BACKLOG-SPLIT-001: no report arg → list open topics (ordered).
    if not getattr(a, 'report', None):
        opens = _open_topics_sorted(db)
        if not opens:
            print('无 open 意见（全部 done/rejected）')
            return 0
        print(f'open 意见 {len(opens)} 条（按优先级 → 重复次数 → 年龄排序）：')
        for k, t in opens:
            print(f'  {t.get("priority", DEFAULT_PRIORITY)}｜{k}｜{t["count"]} 次｜{status_of(t)}｜挂 {t.get("link") or "未挂"}｜{t["sources"][-1][2][:60]}')
        return 0
    items = section_items(a.report)
    if items is None:
        print('MISSING_SECTION: 缺少观察与改进意见')
        return 1
    if not items:
        print('无意见需要登记')
        return 0
    items, matched = pending_items(a.report, db, items)
    n = len(matched)
    if n == len(items):
        print(f'该报告 {len(items)} 条意见均已登记')
        return 0
    print(f'该报告有 {len(items)} 条意见，已登记 {n} 条。待登记原文：')
    for i in items:
        print(('  [可能已登记] ' if i in matched else '  - ') + i[:200])
    print('用 kos-suggest.py topics 找已有主题，再 kos-suggest.py add 逐条登记')
    return 1


def cmd_check_task(task, db):
    reports = os.path.join(task, 'reports')
    if not os.path.exists(reports):
        return 0
    if not os.path.isdir(reports):
        die(f'报告目录不是目录：{reports}')
    pending = False
    for name in sorted(os.listdir(reports)):
        if not name.endswith('.md'):
            continue
        report = os.path.join(reports, name)
        items = section_items(report)
        if items is None or not items:
            continue
        items, matched = pending_items(report, db, items)
        count = len(items) - len(matched)
        if count:
            print(f'{report}: {count} 条未登记意见。待登记原文：')
            for i in items:
                if i not in matched:
                    print('  - ' + i[:200])
            pending = True
    return 1 if pending else 0


def early_escalations(db):
    """Unlinked open topics that must be surfaced early — grouped.

    Returns (high, repeated):
      high     — unlinked and P0/P1 (blocks release / release-relevant);
      repeated — unlinked and raised >= EARLY_ESCALATION_REPEAT_MIN times.
    A topic appears in one group only (`high` wins); its line carries the repeat
    count either way, so nothing is hidden by the grouping. Both groups keep the
    digest order: priority → repeat count (desc) → age.
    """
    high, repeated = [], []
    for k, t in _open_topics_sorted(db):
        if t.get('link'):
            continue  # 已挂接：有人认领了，不再早期升级
        if t.get('priority', DEFAULT_PRIORITY) in EARLY_ESCALATION_PRIORITIES:
            high.append((k, t))
        elif t.get('count', 1) >= EARLY_ESCALATION_REPEAT_MIN:
            repeated.append((k, t))
    return high, repeated


def _early_line(key, t):
    """One eye-catching escalation line: tier | repeat count | key | state."""
    return (EARLY_ESCALATION_MARK + '  - 早期升级｜'
            f'{t.get("priority", DEFAULT_PRIORITY)}｜重复 {t.get("count", 1)} 次｜'
            f'{key}｜{status_of(t)}｜挂 未挂')


def early_escalation_lines(db):
    """The early-upgrade block for digest: [] when nothing needs escalating."""
    high, repeated = early_escalations(db)
    total = len(high) + len(repeated)
    if not total:
        return []
    lines = [EARLY_ESCALATION_MARK +
             f'早期升级提醒：未挂接的高优/重复开放意见 {total} 条'
             f'（P0/P1 或重复 ≥{EARLY_ESCALATION_REPEAT_MIN} 次；'
             f'别等自动入账，先 link 或立项）']
    if high:
        lines.append(EARLY_ESCALATION_MARK + f'  高优未挂 P0/P1（{len(high)} 条）')
        lines.extend(_early_line(k, t) for k, t in high)
    if repeated:
        lines.append(EARLY_ESCALATION_MARK +
                     f'  重复未挂 count≥{EARLY_ESCALATION_REPEAT_MIN}（{len(repeated)} 条）')
        lines.extend(_early_line(k, t) for k, t in repeated)
    return lines


def cmd_digest(db):
    for line in early_escalation_lines(db):
        print(line)
    out = []
    for k, t in sorted(db['topics'].items(), key=lambda kv: -kv[1]['count']):
        if is_closed(t):
            continue
        if t['count'] >= 2:
            out.append(f'意见重复 {t["count"]} 次：{k}（{status_of(t)}，挂 {t.get("link") or "未挂"}）')
    for l in out[:6]:
        print('! ' + l)
    if len(out) > 6:
        print(f'! …另有 {len(out) - 6} 条重复或未挂任务的意见（kos-suggest.py topics）')


# KOS-SUGGESTION-BACKLOG-SPLIT-001: migrate / render / verify / priority.

ARCHIVE = os.path.join(ROOT, 'PM-LOG', 'suggestions-ledger.archive.md')
TOPIC_RE = re.compile(r'主题\s+(\S+?)\s+第\s+\d+\s*次')
LINK_RE = re.compile(r'挂\s+(\S+?)\s*\|?\s*$')


def _slugify(text):
    """Make a short slug from arbitrary text for derived topic keys."""
    s = re.sub(r'[^\w\u4e00-\u9fff]+', '-', text.strip()).strip('-').lower()
    return s[:40] or 'topic'


def _derive_key(task, text):
    """Derive a topic key from slugified task+text + 8-char hash."""
    raw = f'{task}|{text}'
    h = hashlib.sha256(raw.encode('utf-8')).hexdigest()[:8]
    return f'{_slugify(task)}-{_slugify(text)[:20]}-{h}'


def _parse_ledger_row(line):
    """Parse one ledger data row into a dict of fields. None for non-data lines.

    Handles three historical formats:
      8-part: | date | task | sha | text | layer | status-with-topic-marker |
      7-part: | date | merged-task | text | status... | (various)
      6-part: | task-with-sha | text | status |
    """
    if not line.startswith('| ') or '---' in line or line.startswith('| 日期') or line.startswith('| 报告'):
        return None
    parts = [p.strip() for p in line.split('|')]
    if len(parts) >= 2 and parts[0] == '' and parts[-1] == '':
        parts = parts[1:-1]
    if not parts:
        return None

    date = task = sha = text = layer = status = ''
    topic = count = link = None

    if len(parts) >= 6:
        date = parts[0]
        task = parts[1]
        sha = parts[2]
        text = parts[3]
        layer = parts[4]
        status = parts[5]
    elif len(parts) == 3:
        task = parts[0]
        text = parts[1]
        status = parts[2]
    else:
        task = parts[0] if parts else ''
        text = parts[1] if len(parts) > 1 else ''
        status = parts[-1] if parts else ''
        layer = parts[2] if len(parts) > 2 else ''

    m = TOPIC_RE.search(status)
    if m:
        topic = m.group(1)
        cm = re.search(r'第\s*(\d+)\s*次', status)
        count = int(cm.group(1)) if cm else None
        lm = LINK_RE.search(line)
        if lm and lm.group(1) != '未挂':
            link = lm.group(1)
        status_raw = re.split(r'｜主题\s+', status)[0].strip()
    else:
        status_raw = status

    return {
        'date': date, 'task': task, 'sha': sha, 'text': text,
        'layer': layer, 'status_raw': status_raw, 'topic': topic,
        'count': count, 'link': link, 'line': line,
    }


# 否定标记：出现任何一个，这条状态就不是「已完成」。
# 只看子串「完成」会把「未完成」「待完成」一起吃掉，所以先判否定、再判关键词。
NEGATION_MARKERS = ('未', '没', '待', '尚未', 'not yet', 'to be', 'pending')


def _map_old_status(raw):
    """Map a free-form historical status string to a canonical status."""
    raw_l = raw.strip()
    if not raw_l or raw_l == '—':
        return 'open'
    if raw_l in STATUS_ALIAS:
        return STATUS_ALIAS[raw_l]
    # 明确表态的关闭方向先判：「不采纳」带「不」但它不是否定式完成状态。
    for keyword, canon in [('已拒绝', 'rejected'), ('不采纳', 'rejected'), ('拒绝', 'rejected'),
                           ('需 Human', 'needs-Human'), ('需Human', 'needs-Human')]:
        if keyword in raw_l:
            return canon
    if any(m in raw_l.lower() for m in NEGATION_MARKERS):
        return 'open'
    for keyword, canon in [('已完成', 'done'), ('已关闭', 'done'), ('关闭', 'done'),
                           ('完成', 'done'), ('已处理', 'done'), ('已答', 'done'),
                           ('已采纳', 'open'), ('采纳', 'open'), ('新', 'open')]:
        if keyword in raw_l:
            return canon
    return 'open'


# `render` 生成的台账第一段都带这句；看到它就说明这张表已经不再是旧平表。
LEDGER_GENERATED_MARK = '工具维护：kos-suggest.py render 生成'


def _ledger_is_generated(lines):
    """True when the ledger looks like `render` output rather than the old flat table."""
    return any(LEDGER_GENERATED_MARK in l for l in lines[:5])


def _sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(65536), b''):
            h.update(chunk)
    return h.hexdigest()


def _archive_path(db):
    """This tree's archive: the one recorded by migrate, else the default path."""
    return db.get('_meta', {}).get('archive_path') or ARCHIVE


def status_of(t):
    """Status for display/export: always the canonical token.

    Stored records may still carry legacy aliases (rows written before the
    canonical model, or hand-edited data). Read-only surfaces canonicalise on the
    way out so the tool never re-emits the vocabulary this task retired; stored
    data is not rewritten here (that is `migrate`/`status`' job).
    """
    return canon_status(t.get('status', '')) or 'open'


def cmd_migrate(a, db):
    """Parse the flat ledger into the data model, archive history, then verify.

    Registers every row through the tool's own add code path (no hand-written
    JSON). Rows with a 主题 marker use the parsed key; rows without get a derived
    key (slugified task + short hash) so nothing is lost.
    """
    if not os.path.exists(LEDGER):
        die(f'台账不存在：{LEDGER}')
    with open(LEDGER, encoding='utf-8') as f:
        original = f.read()
    lines = original.split('\n')

    force = getattr(a, 'force', False)
    # 一次性迁移只能跑一次。live 树已经是迁移后的状态，再跑一次会把 render
    # 生成的 9 列表格当成旧平表再解析（r1 实测：917 条 derived 垃圾主题），
    # 顺便把归档就地覆盖掉。两个判据各自独立 —— 就算 _meta 丢了，台账的
    # 生成头也还在，所以两条都查。
    if not force:
        migrated_at = db.get('_meta', {}).get('migrated')
        if migrated_at:
            die(f'已经迁移过（_meta.migrated={migrated_at}）；确需重跑请加 --force')
        if _ledger_is_generated(lines):
            die('台账已是 render 生成格式，不能再按旧平表迁移；确需重跑请加 --force')

    # 归档是迁移前历史的唯一副本，绝不就地覆盖：已有就要求 --force，
    # 且 --force 也只是另写一个带时间戳的归档文件。
    if os.path.exists(ARCHIVE):
        if not force:
            die(f'归档已存在：{ARCHIVE}；先移走，或加 --force（会另写带时间戳的归档，不覆盖它）')
        archive = ARCHIVE[:-len('.md')] + time.strftime('.%Y%m%dT%H%M%S') + '.md'
    else:
        archive = ARCHIVE

    pre_rows = [l for l in lines if _parse_ledger_row(l) is not None]
    pre_count = len(pre_rows)

    parsed = 0
    derived = 0
    migrated_rows = []

    for line in pre_rows:
        row = _parse_ledger_row(line)
        canon = _map_old_status(row['status_raw'])
        topic = row['topic']
        if not topic:
            topic = _derive_key(row['task'], row['text'])
            derived += 1
        else:
            parsed += 1

        t = db['topics'].setdefault(topic, {
            'count': 0, 'status': canon, 'link': row['link'] or '',
            'layer': row['layer'] or 'KOS 流程', 'priority': DEFAULT_PRIORITY,
            'first': row['date'] or TODAY, 'sources': []})
        if 'priority' not in t:
            t['priority'] = DEFAULT_PRIORITY
        if t['status'] not in CANON_STATUSES:
            t['status'] = canon_status(t['status'])
        key = [row['task'], row['sha'], row['text']]
        if not any(s[:3] == key for s in t['sources']):
            if independent(t, row['task'], row['sha']):
                t['count'] += 1
            t['last'] = row['date'] or TODAY
            if row['date'] and row['date'] < t.get('first', '9999'):
                t['first'] = row['date']
            t['sources'].append(key + [row['date'] or TODAY])
        if canon in CANON_CLOSED:
            t['status'] = canon
        elif not t.get('link') and row['link']:
            t['link'] = row['link']
        migrated_rows.append((line, topic, 'parsed' if row['topic'] else 'derived'))

    with open(archive, 'w', encoding='utf-8') as f:
        f.write(original)
        if not original.endswith('\n'):
            f.write('\n')

    # KOS-SUGGESTION-BACKLOG-SPLIT-001: record the pre-migration row count so the
    # verify command can assert archive rows == migrated rows without depending on
    # source-entry counts (which include pre-existing tool-registered sources).
    # 只记行数等于让 verify 自己确认自己：改一条建议正文行数不变，篡改就看不见。
    db['_meta'] = {
        'archive_row_count': pre_count,
        'archive_path': archive,
        'archive_sha256': _sha256_file(archive),
        'migrated': TODAY,
    }
    save(db)
    _render_ledger(db)

    print(f'migrated={len(migrated_rows)} parsed={parsed} derived={derived} '
          f'pre_rows={pre_count} topics={len(db["topics"])}')
    print(f'archive={archive}')
    v = _verify(db, pre_count)
    if v:
        print(f'verify=PASS archived_rows={pre_count}')
    else:
        print('verify=FAIL', file=sys.stderr)
        sys.exit(1)


def _render_ledger(db):
    """Regenerate the live ledger from SUGGESTIONS.json — open items only."""
    opens = _open_topics_sorted(db)
    lines = [
        '# 报告改进意见台账（工具维护：kos-suggest.py render 生成）',
        '状态：open / in-progress / done / rejected / needs-Human。本表仅列 open 条目；',
        f'历史与已关闭条目见 suggestions-ledger.archive.md。生成于 {TODAY}。',
        '',
        '| 优先级 | 主题 | 重复 | 状态 | 挂接 | 影响层 | 首次 | 最近 | 摘要 |',
        '|---|---|---|---|---|---|---|---|---|',
    ]
    for k, t in opens:
        pr = t.get('priority', DEFAULT_PRIORITY)
        summary = t['sources'][-1][2][:80].replace('|', '／') if t.get('sources') else ''
        lines.append(f'| {pr} | {k} | {t["count"]} | {status_of(t)} | {t.get("link") or "未挂"} | {t.get("layer", "")} | {t.get("first", "")} | {t.get("last", "")} | {summary} |')
    if not opens:
        lines.append('| — | 无 open 条目 | — | — | — | — | — | — | — |')
    with open(LEDGER, 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines) + '\n')


def cmd_render(a, db):
    """Regenerate the live ledger from structured data (open items only)."""
    _render_ledger(db)
    opens = _open_topics_sorted(db)
    print(f'render: {len(opens)} open 条目写入 {LEDGER}')


def _verify(db, pre_count=None):
    """Assert archive integrity: recorded SHA-256 matches, and row count holds.

    Return True/False. The SHA check is what makes this an integrity check rather
    than a self-confirmation: row counts survive an edit to a suggestion's text.
    """
    path = _archive_path(db)
    if not os.path.exists(path):
        return False
    recorded_sha = db.get('_meta', {}).get('archive_sha256')
    if recorded_sha and _sha256_file(path) != recorded_sha:
        print(f'verify FAIL: archive SHA-256 differs from _meta.archive_sha256 ({path})',
              file=sys.stderr)
        return False
    with open(path, encoding='utf-8') as f:
        lines = f.read().split('\n')
    arch_rows = [l for l in lines if _parse_ledger_row(l) is not None]
    arch_count = len(arch_rows)
    if pre_count is not None and arch_count != pre_count:
        print(f'verify FAIL: archive has {arch_count} data rows, expected {pre_count}', file=sys.stderr)
        return False
    return True


def cmd_verify(a, db):
    """Verify archive integrity. Exits non-zero on failure.

    Asserts: (a) every archive data row maps to a topic in SUGGESTIONS.json,
    and (b) the archive data-row count == the pre-migration row count stored in
    _meta during migrate (so a missing archive row is detected).
    """
    archive = _archive_path(db)
    if not os.path.exists(archive):
        die(f'archive 不存在：{archive}')
    recorded_sha = db.get('_meta', {}).get('archive_sha256')
    if recorded_sha and _sha256_file(archive) != recorded_sha:
        print(f'verify FAIL: archive SHA-256 differs from _meta.archive_sha256 ({archive})',
              file=sys.stderr)
        sys.exit(1)
    with open(archive, encoding='utf-8') as f:
        lines = f.read().split('\n')
    arch_rows = [l for l in lines if _parse_ledger_row(l) is not None]
    arch_count = len(arch_rows)
    missing = 0
    for line in arch_rows:
        row = _parse_ledger_row(line)
        topic = row['topic'] or _derive_key(row['task'], row['text'])
        if topic not in db['topics']:
            missing += 1
    expected = db.get('_meta', {}).get('archive_row_count')
    if missing:
        print(f'verify FAIL: {missing} archive rows have no topic in SUGGESTIONS.json', file=sys.stderr)
        sys.exit(1)
    if expected is not None and arch_count != expected:
        print(f'verify FAIL: archive has {arch_count} data rows, expected {expected} (stored in _meta)', file=sys.stderr)
        sys.exit(1)
    print(f'verify PASS: archive has {arch_count} data rows, all present in SUGGESTIONS.json')
    print(f'archived_rows={arch_count}')


def _independent_count(sources):
    """Recount the way `independent` does: once per task, else once per report."""
    count = 0
    seen_task = set()
    seen_report = set()
    for src in sources:
        task = src[0] if src else ''
        rsha = src[1] if len(src) > 1 else ''
        if task:
            if task in seen_task:
                continue
            seen_task.add(task)
        else:
            if rsha in seen_report:
                continue
            seen_report.add(rsha)
        count += 1
    return count


def cmd_prune_empty_sentinel(a, db):
    """Drop sentinel sources from one topic. Backup first; real text stays."""
    topic = a.topic or PRUNE_TOPIC
    log_dir = os.path.join(ROOT, 'PM-LOG')
    os.makedirs(log_dir, exist_ok=True)
    stamp = time.strftime('%Y%m%dT%H%M%S')
    backup = os.path.join(log_dir, f'SUGGESTIONS.backup.{stamp}.json')
    if os.path.exists(DATA):
        with open(DATA, 'rb') as src, open(backup, 'wb') as dst:
            dst.write(src.read())
    else:
        with open(backup, 'w', encoding='utf-8') as f:
            json.dump(db, f, ensure_ascii=False, indent=1)
    before_topics = len(db.get('topics', {}))
    record = db.get('topics', {}).get(topic)
    if not record:
        print(f'prune-empty-sentinel: 没有主题 {topic}；备份 {backup}')
        return
    before_count = record.get('count', 0)
    before_sources = len(record.get('sources', []))
    kept = [src for src in record.get('sources', []) if not is_empty_suggestion(src[2] if len(src) > 2 else '')]
    dropped = before_sources - len(kept)
    if not kept:
        del db['topics'][topic]
        after_count = 0
    else:
        record['sources'] = kept
        record['count'] = _independent_count(kept)
        dates = [src[3] for src in kept if len(src) > 3 and src[3]]
        if dates:
            record['first'] = min(dates)
            record['last'] = max(dates)
        after_count = record['count']
    save(db)
    if os.path.isdir(log_dir):
        _render_ledger(db)
    after_topics = len(db.get('topics', {}))
    print(f'prune-empty-sentinel: topic={topic} backup={backup} '
          f'topics {before_topics}->{after_topics} '
          f'sources {before_sources}->{len(kept)} dropped={dropped} '
          f'count {before_count}->{after_count}')


def cmd_priority(a, db):
    """Set the priority tier of a topic (P0/P1/P2)."""
    if a.topic not in db['topics']:
        die(f'没有主题 {a.topic}（kos-suggest.py topics）')
    if a.priority not in PRIORITIES:
        die('priority 只能是：' + ' / '.join(PRIORITIES))
    db['topics'][a.topic]['priority'] = a.priority
    save(db)
    print(f'priority: {a.topic} → {a.priority}')


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    s = p.add_subparsers(dest='cmd', required=True)
    a = s.add_parser('add')
    for k in ('task', 'report', 'text', 'topic'):
        a.add_argument('--' + k, required=True)
    a.add_argument('--layer', default='KOS 流程'); a.add_argument('--status', default='新'); a.add_argument('--link', default='')
    a.add_argument('--evidence', default=''); a.add_argument('--reason', default='')
    a.add_argument('--target-task', default=''); a.add_argument('--note', default='')
    a.add_argument('--register', default='', help='覆盖登记簿路径（默认 KOS_HOME/KOS-IMPROVEMENT-REGISTER.md）')
    a = s.add_parser('topics'); a.add_argument('word', nargs='?', default='')
    a.add_argument('--json', dest='as_json', action='store_true', help='机器可读 JSON（含 lint-blocked / lint-unverifiable 状态）')
    a = s.add_parser('link'); a.add_argument('topic'); a.add_argument('id')
    a.add_argument('--register', default='', help='覆盖登记簿路径（默认 KOS_HOME/KOS-IMPROVEMENT-REGISTER.md）')
    a = s.add_parser('status'); a.add_argument('topic'); a.add_argument('status')
    a.add_argument('--task', default=''); a.add_argument('--target-task', default=''); a.add_argument('--evidence', default=''); a.add_argument('--note', default=''); a.add_argument('--reason', default='')
    a = s.add_parser('pending'); a.add_argument('report', nargs='?', default='')
    a = s.add_parser('check-task'); a.add_argument('task_dir')
    a = s.add_parser('verify-report')
    a.add_argument('report', help='报告路径（只读：逐条打印 registered / missing / unparsed）')
    s.add_parser('digest')
    a = s.add_parser('priority'); a.add_argument('topic'); a.add_argument('priority')
    s.add_parser('render')
    a = s.add_parser('migrate')
    a.add_argument('--force', action='store_true',
                   help='已迁移/归档已存在时仍然重跑（会另写带时间戳的归档）')
    s.add_parser('verify')
    a = s.add_parser('prune-empty-sentinel')
    a.add_argument('--topic', default=PRUNE_TOPIC,
                   help='topic whose sentinel sources are removed (default report-empty-sentinel)')
    a = p.parse_args()
    db = load()
    if a.cmd == 'add':
        cmd_add(a, db)
    elif a.cmd == 'topics':
        # KOS-LINT-PRECHECK-001: 扣留状态（lint-blocked / lint-unverifiable）在
        # topics 文本输出与 --json 中同步可见。
        hits = {k: t for k, t in sorted(db['topics'].items())
                if a.word in k or any(a.word in src[2] for src in t['sources'])}
        if getattr(a, 'as_json', False):
            payload = {k: {'count': t['count'], 'status': status_of(t), 'link': t.get('link', ''),
                           'priority': t.get('priority', DEFAULT_PRIORITY),
                           'lint': t.get('lint'), 'lint_rules': t.get('lint_rules', [])}
                       for k, t in hits.items()}
            print(json.dumps(payload, ensure_ascii=False))
        else:
            for k, t in hits.items():
                line = f'{k}｜{t["count"]} 次｜{t.get("priority", DEFAULT_PRIORITY)}｜{status_of(t)}｜挂 {t["link"] or "未挂"}｜{t["sources"][-1][2][:50]}'
                if t.get('lint'):
                    line += f'｜{t["lint"]}'
                print(line)
    elif a.cmd in ('link', 'status'):
        if a.topic not in db['topics']:
            die(f'没有主题 {a.topic}（kos-suggest.py topics）')
        if a.cmd == 'link':
            if not link_ok(a.id, a.register):
                die(f'登记簿里没有 {a.id}（kos-q 或 KOS-IMPROVEMENT-REGISTER.md 的 Oxx 编号）')
            db['topics'][a.topic]['link'] = a.id
            # KOS-LINT-PRECHECK-001: 手动挂接即解除扣留状态（扣留只针对自动批准）
            db['topics'][a.topic].pop('lint', None)
            db['topics'][a.topic].pop('lint_rules', None)
        else:
            # KOS-SUGGESTION-BACKLOG-SPLIT-001: accept canonical English statuses
            # and Chinese aliases; store canonical form.
            if a.status not in STATUSES and canon_status(a.status) not in CANON_STATUSES:
                die('status 只能是：' + ' / '.join(STATUSES) + ' / ' + ' / '.join(CANON_STATUSES))
            canon = canon_status(a.status)
            validate_status(a.status, a.target_task or a.task or db['topics'][a.topic].get('link', ''), ' '.join((a.evidence, a.note)), a.reason)
            db['topics'][a.topic]['status'] = canon
            if a.target_task or a.task:
                db['topics'][a.topic]['link'] = a.target_task or a.task
            if a.note:
                db['topics'][a.topic]['note'] = a.note
            if a.evidence:
                db['topics'][a.topic]['evidence'] = a.evidence
            if a.reason:
                db['topics'][a.topic]['reason'] = a.reason
        save(db)
    elif a.cmd == 'pending':
        sys.exit(cmd_pending(a, db))
    elif a.cmd == 'check-task':
        sys.exit(cmd_check_task(a.task_dir, db))
    elif a.cmd == 'verify-report':
        sys.exit(cmd_verify_report(a, db))
    elif a.cmd == 'digest':
        cmd_digest(db)
    elif a.cmd == 'priority':
        cmd_priority(a, db)
    elif a.cmd == 'render':
        cmd_render(a, db)
    elif a.cmd == 'migrate':
        cmd_migrate(a, db)
    elif a.cmd == 'verify':
        cmd_verify(a, db)
    elif a.cmd == 'prune-empty-sentinel':
        cmd_prune_empty_sentinel(a, db)


if __name__ == '__main__':
    main()
