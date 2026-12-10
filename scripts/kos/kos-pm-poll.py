#!/usr/bin/env python3
"""PM one-shot return poll: find recent reports, check board lines, and run check_report.py.

O130-PRB 扩展（O130-KOSBAR-REPORTS-AND-SIMSLOTS-DESIGN-001 §1.1–1.2）：
  --unacked           全量 backlog 视角：扫描 <KOS_WORK_DIR>/*/reports/*.md 中
                      终态报告（首行 ∈ {DONE, PASS, FAIL, STOPPED, BLOCKED, PARTIAL}），
                      减去 REPORT_ACK.json 中 (rel_path, sha256) 双匹配销账项。
                      同一任务目录内有更晚（mtime 严格更大）的 PASS/DONE 时，
                      该目录更早的 FAIL/STOPPED/BLOCKED 不再计入告警（O170）。
  --json              与 --unacked 组合输出机器可读 JSON：
                      {"unacked": [{"path","rel","status","sha256","mtime","task"}], "count": N}
  ack <report路径>    fcntl 锁下读报告实测 SHA-256 幂等写入 REPORT_ACK.json；
                      报告修订后 SHA 变化 → 旧销账记录双匹配失败 → 自动重标未阅。
隔离红线：销账流只读报告目录 + 只写 REPORT_ACK.json；QUEUE.json 零触碰。
既有 --minutes 默认文本输出完全不变（PM 现有巡检流程零破坏）。

KOS-ACK-LEGACY-TOOLIZE-001（台账 legacy-suffixed-first-line-unackable）：
  历史尾缀首行容忍——首行以终态 token（DONE/STOPPED/PASS/FAIL/
  CHANGES_REQUESTED）开头、后跟任意分隔文本的报告（如 `DONE — <说明>`），
  按该 token（而非整行）做终态分类，ack 可销账；这类报告在
  REPORT_ACK.json 的销账记录里额外标记 `"legacy": true`，裸首行报告的
  记录不含该键，纪律指标可区分历史与合规报告。token 之后的紧邻字符
  必须是分隔符（非字母数字/下划线），故 `DONEISH` 之类整行仍不算终态；
  其余首行（IN-PROGRESS / 未知 / 读失败）照旧拒绝。报告纪律 lint 的
  裸首行规则不变：新报告仍必须写裸终态首行。

KOS-FROZEN-HASH-GUARD-TOOLIZE-001（台账 report-revised-after-ack-frozen-hash-drift，
背景事件 2026-11-29：SUGGESTIONS-LOG 尾注编辑使报告 SHA 在 ack 后漂移，
靠人手才发现）：冻结哈希漂移守卫——
  每次 scan/status pass 重算每条已 ack 报告的磁盘 SHA-256，与 REPORT_ACK.json
  里 ack 时冻结的哈希比对；不匹配 ⇒ `--unacked`（文本+JSON，菜单栏告警路径
  kos-pm-next.py 消费该 JSON）标 `HASH-DRIFT` 并附旧/新哈希，默认 status pass
  末尾同样输出漂移汇总——只检测，不自动重 ack、不自动恢复、不改报告。
  `drift [--json]` 子命令只读列出全部漂移条目（旧/新 SHA，含 legacy 标记）。
  合法的 PM 授权修正后重 ack：仅显式 `ack <report> --reack` 才用新哈希重冻结
  并清漂移标志（输出 REACKED），绝不静默；无 --reack 的普通 ack 遇漂移报告
  拒绝（非零退出，提示 --reack），`ack --all` 跳过漂移条目，均不改旧记录。
  legacy 标记与漂移检测正交：legacy 报告同样被检测，--reack 重冻结时按当前
  首行重分类并保留 legacy 标记。

KOS-SUGGEST-AUTOREG-001（Human 2026-12-05 23:56：每位员工返报告后自动提取并
登记「观察与改进意见」）：
  ack 成功后（ACKED / REACKED / ACK-NOOP）自动调用同级 kos_suggest.py 的
  register_report，把该报告 观察与改进意见 / Findings 段的每条意见登记进权威
  SUGGESTIONS.json——复用其解析（section_items / is_none_item）与写入路径
  （apply_mention，同一 [task, 报告 sha8, 原文] 幂等键），不建第二套台账。
  登记只记账：status=open、layer=KOS 流程、不自动挂接、不改 priority、不把
  count>=3 的自动入账带进 ack；空意见段与「没有更多」哨兵零登记、零写盘，
  同一份报告重复登记字节一致。`--no-suggest` 关闭（回到旧行为）；`--all`
  对本次新销账的每份报告逐份登记（不回填历史）。登记失败只打
  `SUGGEST-AUTOREG-SKIPPED` 可见警告，绝不改变 ack 退出码、冻结哈希与
  既有 lint/badge 守卫。

KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001（台账 storage-priority-no-tool-enforcement，
背景 2026-11-30：根分区 14Gi 可用低于 PM 手册 15Gi 存储优先阈值，回收仅因
PM 手动 df 才发生）：磁盘阈值告警——
  每次默认 status pass 末尾探测 Data 卷（`/System/Volumes/Data`，回退 `/`）
  可用空间（os.statvfs，绝不解析 df 字符串）；<20Gi 输出 `DISK-LOW` 行
  （含精确 Gi），OK 档完全静默。`--unacked`（文本+JSON，菜单栏告警路径
  kos-pm-next.py 消费）仅在 CRITICAL（<15Gi）注入一条 status=DISK-LOW 的
  合成告警条目，与 STOPPED/FAIL/HASH-DRIFT 同通道。`disk [--json]` 子命令
  只读输出当前可用 Gi 与活动档位（OK / LOW <20Gi / CRITICAL <15Gi）。
  隔离红线：只读 statvfs/注入桩，绝不执行任何回收/删除/清理动作，
  告警路径不写工作区任何文件。
  测试钩子：环境变量 KOS_PM_POLL_DISK_FAKE 指向 JSON 文件
  {"available_bytes": N, "volume": "..."} 时跳过真实探测（红测隔离用），
  生产环境不设置该变量，行为不变。

KOS-PROPOSAL-CROSSDAY-WATCH-001（Ivy 2026-11-29 意见账：kos_suggest 登记的
提案若跨日老化，PM 的 watch/poll 只浮出新鲜提案，昨天的未处理提案会静默
消失）：跨日提案守望——
  scan/poll 期间枚举 live suggestions 台账（SUGGESTIONS.json）中所有开放
  （非终态）提案，不限登记日期；按提案登记时间戳（first，YYYY-MM-DD）计算
  以天计的 age。age ≥ 1 天的开放提案产生 `proposal-stale` finding：列任务
  id（link，未挂为「未挂」）、提案标题（topic）、age 天数、原始 section
  （观察与改进意见，附首个 source 的任务/报告 sha8/日期作溯源）。终态提案
  （已拒绝/不采纳/已完成/已关闭/关闭，与 kos_suggest.CLOSED 只读对齐）永不
  浮出。`proposals` 子命令只读列出全部开放提案按 age 降序（--json 机器可读）；
  零个开放提案打印 0、exit 0。默认 status pass 末尾输出 PROPOSAL-STALE 汇总节
  （无陈旧提案时完全静默）。KOS-INBOX-PROPOSAL-STALE-FIX-001：该汇总节是
  陈旧提案**唯一**的浮出通道——`--unacked`（文本+JSON，kos-pm-next.py 消费）
  不再注入合成告警条目，因为它按条目 path 直接 open()：合成条目指向永不存在的
  `PROPOSAL-STALE/reports/proposal-stale.md`，使 inbox 以 FileNotFoundError
  退出、queue 按提案数打印同名重复行（生产台账 980 条陈旧提案 = 980 行噪声），
  并把提案载荷摘要混进报告哈希流。`--unacked` 因此只承载真实报告条目
  （每条 path 必可打开）；DISK-CRITICAL / BADGE-LATE 等合成条目此前已由
  各自函数直接 append，不在此列。
  隔离红线：只读台账——绝不改动 SUGGESTIONS.json、REPORT_ACK.json、PM-LOG
  或工作区任何文件；纯 stdlib 实现，不导入任何 live 工具（import 零副作用，
  不在工具旁落 pycache）。
KOS-BADGE-NUDGE-TOOLIZE-001（fix 方向登记 badge-release-late-after-terminal-recurrence，
2026-11-30：工人报告已终态但牌子仍被持有，系统（而非 Human）要能发现）：
badge-late 自动催办——
  检测（scan/poll 全程只读）：看板行牌子「工作中」且带 claim= 时间戳
  （真正开工，kos-board.py _is_running 同口径；牌子「工作中」但无 claim=
  按看板状态机属「待转达」，不计入——宁可少报），而其任务目录
  <task>/reports/ 已有终态报告（复用本模块终态首行分类，含 legacy 尾缀
  容忍；且报告 mtime 晚于 claim 时刻，规避复牌场景把上一轮旧报告误报）
  ⇒ badge-late 发现（task id、worker、报告落盘分钟数）。
  催办输出：默认 status pass 打印单行提醒，点名 worker、已完成任务与
  「牌子未释放，请收尾交牌」（PM 手工催办同款话术）。只读——绝不改看板、
  绝不动 REPORT_ACK.json、绝不代替工人交牌（交牌必须工人本人收尾执行）。
  升级只走既有告警通道：同一 badge-late 持续 >30 分钟（以报告 mtime 锚定，
  无状态、跨轮自然成立）⇒ `--unacked`（文本+JSON，kos-pm-next.py 消费）
  注入一条 status=BADGE-LATE 合成告警条目（#486 同款通道与 payload 稳定
  SHA 语义），≤30 分钟不进入该通道；PM-only 释放规则不变——这是提醒，
  不是动作。`badge [--json]` 子命令只读列出当前全部 badge-late 发现，
  干净状态打印 count=0 且退出码 0。
  看板解析权威来源：import 沙箱/部署布局中与 BOARD_TOOL 同路径的
  kos-board.py（load/_is_running/_parse_ts）；缺该文件时可见降级
  （stderr WARNING，badge-late 视为无发现，默认流程不中断）。

KOS-AUTO-RELEASE-TOOLIZE-001（终态报告后自动交牌工具化，2026-11-30 Human
授权自动化的保守落地；⚠ 红线裁决披露——用户 2026-11-29 规矩「交卸工牌必须由
工人本人作为收尾最后一步执行，PM/工具绝不能代释」与派发包「任意 badge-late
席位自动释放」措辞冲突，按用户指示取更保守实现）：自我门控自动交牌——
  旗帜（opt-in，缺省 0/off = 现状只提醒、零写入）：KOS_AUTO_RELEASE_MINUTES
  设为 N>0 才启用；非法值（非正整数）按关闭处理（fail-closed，stderr WARNING）。
  上升顺序不变：<30min 只催办；≥30min BADGE-LATE 告警通道；≥N 分钟才可能
  自动交牌。
  红线身份门（KOS_AUTO_RELEASE_SELF）：运行会话必须显式声明本人名字且与
  席位 worker 一致，才允许对该席位执行交牌；未声明/不匹配一律 skip + flag
  （AUTO-RELEASE-SKIPPED reason=not-self / self-mismatch），绝不 set idle——
  绝不代他人释放。
  安全栏（每个都要过才动手）：终态报告释放前复查（缺失 ⇒ reason=report-gone）；
  看板行状态复查（TOCTOU：已非工作中 ⇒ reason=badge-changed；任务号已变
  （工人开新任务）⇒ reason=task-changed），全部绝不触碰。
  释放动作：kos-board.py set <ROLES> <worker> idle <task>
  auto-release=<UTC时间>——走看板状态机原路径，claim= 凭证剥离、done= 刷新，
  与本人正常收尾同一写入；看板拒绝（非零退出）⇒ reason=board-rejected，
  绝不代强释。
  输出：事件行 AUTO-RELEASED / AUTO-RELEASE-SKIPPED 打到 stdout；`badge`
  输出计数 auto-released=k skipped=m（JSON 键 auto_released / auto_skipped /
  auto_events）。--unacked 告警通道保持全只读（告警即止，不做动作）；
  REPORT_ACK.json 零触碰。live kos_current.py 不在本包改动范围。

测试钩子：环境变量 KOS_PM_POLL_WORK_DIR 可重定向工作目录（默认值不变，
生产路径行为不受影响），供临时目录回归验证使用；badge-late 测试另以
KOS_HOME 重定向 kos-board.py（import 与子进程两侧同沙箱，绝不触碰真实台账）。
"""

from __future__ import annotations

import argparse
import fcntl
import glob
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
from datetime import date, datetime
from pathlib import Path

DEFAULT_KOS_WORK_DIR = "/Users/doubleshy0n/.kos-work/Universe-Keyboard"
KOS_WORK_DIR = os.environ.get("KOS_PM_POLL_WORK_DIR", DEFAULT_KOS_WORK_DIR)
ROLES_DIR = os.path.join(KOS_WORK_DIR, "KOS-ROLES-001")
BOARD_TOOL = os.path.join(KOS_WORK_DIR, "tools", "kos-board.py")
DEFAULT_REPO = "/Users/doubleshy0n/Dev/Universe Keyboard"
REPORT_ACK_FILE = os.path.join(KOS_WORK_DIR, "REPORT_ACK.json")
REPORT_ACK_LOCK = os.path.join(KOS_WORK_DIR, "REPORT_ACK.lock")
# KOS-ACK-LINT-GATE-001：销账前的报告 lint 门禁。lint 工具与本脚本同目录，
# 不依赖 --repo（--repo 有时指向沙箱桩仓库），永远指向随包发布的权威 lint。
REPORT_LINT_TOOL = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "kos-report-lint.py")
# KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：终态词汇表改为从唯一权威源导入。
# 本文件此前是权威源（8 token），但 kos-board.py / kos-seat-preflight.py /
# kos_watch.py / kos-report-lint.py 各写各的，导致 drift。现在统一到
# scripts/kos/kos_terminal_status.py。
#
# 同级模块缺失时回退到与权威源同值的内嵌副本（单文件部署场景）。
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:
    from kos_terminal_status import (TERMINAL_STATUSES,
                                     LEGACY_TERMINAL_PREFIXES,
                                     is_terminal_first_line,
                                     non_terminal_hint)
except ImportError:  # pragma: no cover - single-file deployment fallback
    import warnings
    warnings.warn(
        "kos_terminal_status.py not found next to kos-pm-poll.py — using the "
        "embedded fallback vocabulary (same values).",
        RuntimeWarning, stacklevel=2)
    TERMINAL_STATUSES = (
        "CHANGES_REQUESTED", "WAITING_CI", "DONE", "PASS",
        "FAIL", "STOPPED", "BLOCKED", "PARTIAL",
    )
    LEGACY_TERMINAL_PREFIXES = (
        "DONE", "STOPPED", "PASS", "FAIL", "CHANGES_REQUESTED",
    )
    CJK_TERMINAL_PREFIXES = (
        "终态", "终態", "状态", "狀態",
    )

    def _fb_is_separator(ch: str) -> bool:
        """True when *ch* separates a status token from trailing text."""
        return not (ch.isalnum() or ch == "_")

    def is_terminal_first_line(first: str) -> tuple:
        """Fallback classifier — same semantics as the shared module.

        KOS-TERMINAL-STATUS-VOCAB-UNIFY-001-REV2: this copy used to
        implement only the bare-token and legacy-suffix logic and omit the
        CJK-prefix branch entirely, so a single-file deployment silently
        reverted to the old behaviour — ``终态 PASS — ...`` became
        unackable again, in exactly the environment this fallback exists to
        protect. The CJK branch below (including the separator boundary)
        must stay behaviourally identical to
        kos_terminal_status.is_terminal_first_line.
        """
        if not first:
            return None, False
        first = first.strip()
        if first in TERMINAL_STATUSES:
            return first, False
        for prefix in CJK_TERMINAL_PREFIXES:
            if not first.startswith(prefix):
                continue
            after_prefix = first[len(prefix):]
            # The prefix and the token must be separated: "终态PASS" fuses
            # them and is not a protocol form.
            if not after_prefix or not _fb_is_separator(after_prefix[0]):
                continue
            rest = after_prefix.lstrip()
            if not rest:
                continue
            for token in TERMINAL_STATUSES:
                if rest.startswith(token):
                    tail = rest[len(token):]
                    if not tail or _fb_is_separator(tail[0]):
                        return token, True
            return None, False
        for token in LEGACY_TERMINAL_PREFIXES:
            if first.startswith(token):
                rest = first[len(token):]
                if rest and _fb_is_separator(rest[0]):
                    return token, True
                break
        return None, False

    def non_terminal_hint(first: str) -> str:
        """Fallback hint — same guidance as the shared module.

        KOS-TERMINAL-STATUS-VOCAB-UNIFY-001-REV2: this copy used to always
        emit the generic message, never the actionable one. It must only
        name forms the fallback classifier actually accepts — so the
        bare-line-only tokens get the bare-token hint with no suffix form.
        """
        stripped = (first or "").strip()
        if not stripped:
            return ("报告首行为空：首行必须是裸状态词之一（"
                    + "/".join(TERMINAL_STATUSES) + "），例如 `DONE`。")
        for token in TERMINAL_STATUSES:
            if token in stripped:
                if token in LEGACY_TERMINAL_PREFIXES:
                    return (f"首行含状态词 `{token}` 但未被识别为终态："
                            f"请把状态词放到行首并去掉中文前缀，"
                            f"写成裸状态词 `{token}`（或 `{token} — 说明`）。")
                return (f"首行含状态词 `{token}` 但未被识别为终态："
                        f"请把状态词放到行首并去掉中文前缀，"
                        f"写成裸状态词 `{token}`。")
        return ("首行不是终态状态词：必须以裸状态词开头（"
                + "/".join(TERMINAL_STATUSES) + "），例如 `DONE`。")

# KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001: disk threshold tiers. Alert-only:
# nothing here reclaims, deletes, or cleans anything.
DISK_DATA_VOLUME = "/System/Volumes/Data"
DISK_FALLBACK_VOLUME = "/"
DISK_LOW_GI = 20.0
DISK_CRITICAL_GI = 15.0
GIB = 1024 ** 3

# KOS-PROPOSAL-CROSSDAY-WATCH-001: cross-day proposal watch. Alert-only:
# the suggestions ledger is read, never written.
SUGGESTIONS_FILE = os.path.join(KOS_WORK_DIR, "SUGGESTIONS.json")
# 与 kos_suggest.py 的 CLOSED（中文别名）+ CANON_CLOSED（规范英文）只读对齐
# （不导入 live 工具，import 侧零副作用）；kos_suggest 变更时这里须同步。
# KOS-SELF-UPGRADE-TRIGGER-001：补上规范英文 done/rejected——台账自
# KOS-SUGGESTION-BACKLOG-SPLIT-001 起把状态存成规范值，只认中文别名会让已收尾
# 的提案继续当开放提案催办。两侧词表逐值比对见
# tests/test_self_upgrade_trigger_001.py（ClosedVocabularyParityTests）。
def _suggest_closed_statuses() -> tuple:
    """Derive the closed vocabulary from kos_suggest's canonical alias table.

    KOS-SUGGEST-PARITY-001: a literal copy silently drifted (完成/已处理 were
    closed in kos_suggest but not here).  Loading the sibling module keeps one
    source of truth; a deployed copy without the sibling falls back to the
    historical set instead of failing every status pass.
    """
    import importlib.util
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kos_suggest.py")
    try:
        spec = importlib.util.spec_from_file_location("_kos_suggest_vocabulary", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return tuple(alias for alias, canon in module.STATUS_ALIAS.items()
                     if canon in module.CANON_CLOSED)
    except Exception:
        return ("已拒绝", "不采纳", "已完成", "已关闭", "关闭", "完成", "已处理",
                "done", "rejected")


PROPOSAL_CLOSED_STATUSES = _suggest_closed_statuses()
# KOS-PROPOSAL-HEADING-BILINGUAL-001-REV2：建议段标题词表在 clauses_spec（唯一
# 一份）。撤回上一轮的说法——这里原先写「与 kos_suggest.py 的 HEADINGS /
# tools/kos-report-lint.py 同口径（小写 substring）」，实测那几处都是锚定标题行、
# 只认中文（逐条见 clauses_spec.SUGGEST_SECTION_HEADINGS 的说明）。共享的是词表，
# 不是匹配规则。
#
# 本模块没有「读报告找建议段」的路径——提案来自 SUGGESTIONS.json，section 只是
# 输出标签；引用同一份词表是为了让标签与识别口径不再各自成文。
#
# 同级模块缺失时回退到同值内嵌副本（单文件部署形态，与本文件 kos_terminal_status
# 的既有约定一致）；tests/test_proposal_heading_bilingual_001.py 在隔离部署形态下
# 逐值比对该副本与 clauses_spec，两份不允许静默分叉。
try:
    from clauses_spec import SUGGEST_SECTION_HEADINGS, SUGGEST_SECTION_HEADING
except ImportError:  # pragma: no cover - single-file deployment fallback
    SUGGEST_SECTION_HEADINGS = ("观察与改进意见", "Observations & Suggestions")
    SUGGEST_SECTION_HEADING = SUGGEST_SECTION_HEADINGS[0]
# 输出用的规范标签：始终中文，保持下游（format_proposal_line / --json）不变。
PROPOSAL_SECTION_HEADINGS = SUGGEST_SECTION_HEADINGS
PROPOSAL_SECTION_HEADING = SUGGEST_SECTION_HEADING
PROPOSAL_STALE_STATUS = "PROPOSAL-STALE"
PROPOSAL_UNLINKED = "未挂"
# KOS-SELF-UPGRADE-TRIGGER-001: early-upgrade escalation (Human 2026-12-05 21:32
# 「自我升级机制应该更早地提醒我们去进行优化」). Unlinked open proposals that are
# P0/P1, or already raised >= 2 times, are recurring friction nobody owns — they
# get a conspicuous block on every status pass instead of waiting for a manual
# `kos-suggest.py digest`. Same thresholds as kos_suggest.EARLY_ESCALATION_*
# (each tool implements it separately; the values must stay in sync). Read-only:
# no ledger write, no link, no synthetic --unacked entries.
PROPOSAL_EARLY_STATUS = "PROPOSAL-EARLY-UPGRADE"
PROPOSAL_EARLY_PRIORITIES = ("P0", "P1")
PROPOSAL_EARLY_REPEAT_MIN = 2
PROPOSAL_EARLY_MARK = "!!! "
# 优先级词表与 kos_suggest.PRIORITIES / DEFAULT_PRIORITY 同值。
PROPOSAL_PRIORITIES = ("P0", "P1", "P2")
PROPOSAL_DEFAULT_PRIORITY = "P2"
PROPOSAL_PRIORITY_RANK = {"P0": 0, "P1": 1, "P2": 2}
# KOS-BADGE-NUDGE-TOOLIZE-001: badge-late escalation tier. Reminder-only:
# nothing here releases a badge, mutates the board, or touches REPORT_ACK.json.
BADGE_LATE_STATUS = "BADGE-LATE"
BADGE_LATE_ESCALATION_MINUTES = 30
BADGE_LATE_NUDGE = "牌子未释放，请收尾交牌"

# KOS-AUTO-RELEASE-TOOLIZE-001: badge auto-release toolization. Opt-in and
# self-gated: the red line (2026-11-29 rule) is that a badge is ALWAYS handed
# back by the worker themself as their own closing step — a tool must never
# release someone else's seat. So the auto threshold only acts when the
# running session explicitly declares the worker's own identity via
# KOS_AUTO_RELEASE_SELF, and only for that worker's own seat; every other
# badge-late seat stays reminder-only (nudge / BADGE-LATE alert), never
# set idle. Default (env unset / 0) = exactly the pre-existing behavior.
AUTO_RELEASE_MINUTES_ENV = "KOS_AUTO_RELEASE_MINUTES"
AUTO_RELEASE_SELF_ENV = "KOS_AUTO_RELEASE_SELF"
AUTO_RELEASE_NOTE_PREFIX = "auto-release="


class DiskProbeError(RuntimeError):
    """Disk probe failed on every known volume (fail-visible, not silent)."""


def disk_probe() -> dict:
    """KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001: read-only available-space probe.

    Reads the Data volume via os.statvfs (never parses df output) with a
    fallback to `/`. Test hook: KOS_PM_POLL_DISK_FAKE points at a JSON file
    {"available_bytes": N, "volume": "..."} and bypasses the real probe.
    Returns {"available_bytes", "available_gi", "volume"}; raises
    DiskProbeError when nothing measurable is found.
    """
    fake = os.environ.get("KOS_PM_POLL_DISK_FAKE")
    if fake:
        with open(fake, encoding="utf-8") as fh:
            data = json.load(fh)
        available = int(data["available_bytes"])
        return {"available_bytes": available,
                "available_gi": available / GIB,
                "volume": str(data.get("volume", DISK_DATA_VOLUME))}
    for volume in (DISK_DATA_VOLUME, DISK_FALLBACK_VOLUME):
        try:
            st = os.statvfs(volume)
        except OSError:
            continue
        available = st.f_bavail * st.f_frsize
        return {"available_bytes": available,
                "available_gi": available / GIB,
                "volume": volume}
    raise DiskProbeError(
        f"disk probe failed on {DISK_DATA_VOLUME} and {DISK_FALLBACK_VOLUME}")


def disk_tier(available_bytes: float) -> tuple[str, float]:
    """Active tier for an available-byte value: OK >= 20Gi,
    LOW in [15Gi, 20Gi), CRITICAL < 15Gi (strict comparisons)."""
    gi = available_bytes / GIB
    if gi < DISK_CRITICAL_GI:
        return "CRITICAL", gi
    if gi < DISK_LOW_GI:
        return "LOW", gi
    return "OK", gi


def disk_alert_entry(tier: str, gi: float, available_bytes: int) -> dict:
    """Synthetic DISK-LOW entry for the menu-bar alert channel (CRITICAL only).

    rel/sha256 are stable strings so kos-pm-next.py report_keys snapshots
    treat it like any other alert; the sha256 digests the alert payload, so
    a changed reading re-surfaces as a new alert on the next diff.
    """
    payload = f"DISK-LOW|{tier}|{available_bytes}"
    digest = hashlib.sha256(payload.encode("utf-8")).hexdigest()
    return {
        "path": os.path.join(KOS_WORK_DIR, "DISK-LOW", "reports",
                             "disk-alert.md"),
        "rel": "DISK-LOW/reports/disk-alert.md",
        "status": "DISK-LOW",
        "sha256": digest,
        "mtime": int(time.time()),
        "task": "DISK-LOW",
        "disk_alert": True,
        "tier": tier,
        "available_gi": gi,
        "available_bytes": available_bytes,
    }


def format_gi(gi: float) -> str:
    return f"{gi:.2f}Gi"


# ---------------------------------------------------------------------------
# KOS-BADGE-NUDGE-TOOLIZE-001: badge-late auto-nudge (read-only reminder).
# ---------------------------------------------------------------------------

_BOARD_MODULE_CACHE: list = []


def _load_board_module():
    """KOS-BADGE-NUDGE-TOOLIZE-001: import the authoritative board parser.

    Loads kos-board.py from BOARD_TOOL (the same path the subprocess calls
    use), so sandbox tests and the deployed tools/ layout both resolve to the
    live parser — load/_is_running/_parse_ts stay single-sourced, no parsing
    drift. If that live entry is an exec forwarder, import the repository
    implementation named by the forwarder instead: exec semantics use a fresh
    process, while import semantics would otherwise run the forwarder's
    ``__main__`` block. Returns None (and prints a visible stderr warning)
    when the file is missing or not importable; badge detection then degrades
    to "no findings" instead of crashing the poll.
    """
    if _BOARD_MODULE_CACHE:
        return _BOARD_MODULE_CACHE[0]
    module = None
    board_tool = BOARD_TOOL
    try:
        text = Path(board_tool).read_text(encoding="utf-8")
        marker = "TARGET = os.path.join(os.environ.get("
        if "os.execv(" in text:
            start = text.find(marker)
            if start < 0:
                raise ValueError("forwarder target declaration not found")
            line_end = text.find("\n", start)
            if line_end < 0:
                raise ValueError("unterminated forwarder target expression")
            expression = text[start:line_end].strip()
            if not expression.endswith(")"):
                raise ValueError("unterminated forwarder target expression")
            expression = expression[:-1].strip()
            repository = os.environ.get("UK_REPO")
            if repository is None:
                # KOS-PM-POLL-FORWARDER-FIX-001: anchor on the whole
                # ``os.environ.get(<quote>UK_REPO<same quote>, <repo>)``
                # lookup and take the *default* (group 3).  The old pattern
                # matched the last quoted string in the line, i.e. the
                # trailing script name, which produced a nonexistent path
                # and silently degraded badge-late detection.
                default_match = re.search(
                    r"os\.environ\.get\(\s*(['\"])UK_REPO\1\s*,\s*"
                    r"(['\"])(.*?)\2\s*\)",
                    expression)
                if not default_match:
                    raise ValueError("forwarder repository default not found")
                repository = default_match.group(3)
            target_match = re.search(
                r",\s*(['\"])([^'\"]*\.py)\1\s*$", expression)
            if not target_match:
                raise ValueError("forwarder script name not found")
            resolved = os.path.join(
                repository, "scripts", "kos", target_match.group(2))
            # Fail closed: a forwarder whose target is absent must never fall
            # through to exec_module — importing a forwarder executes its
            # os.execv line and replaces this interpreter.
            if not os.path.isfile(resolved):
                raise ValueError("forwarder target not found")
            board_tool = resolved
        spec = importlib.util.spec_from_file_location("kos_board", board_tool)
        if spec is not None and spec.loader is not None:
            loaded = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(loaded)
            # 空壳桩（既有测试沙箱放占位文件）能 import 但缺权威解析函数——
            # 同样按不可用处理，绝不半解析。
            for attr in ("load", "names", "_is_running", "_parse_ts",
                         "CLAIM_RE"):
                if not hasattr(loaded, attr):
                    loaded = None
                    break
            module = loaded
    except (OSError, AttributeError, SyntaxError, ValueError):
        # ValueError covers forwarder parse failures (missing default, missing
        # target): the scan degrades to "no findings" with a visible warning
        # instead of crashing the whole poll.
        module = None
    if module is None:
        print(f"WARNING: BADGE-SCAN-SKIPPED (board tool not importable at "
              f"{BOARD_TOOL}; badge-late detection degraded to no findings)",
              file=sys.stderr)
        return None
    _BOARD_MODULE_CACHE.append(module)
    return module


def scan_badge_late(now: float | None = None) -> list[dict]:
    """KOS-BADGE-NUDGE-TOOLIZE-001: read-only badge-late scan.

    For each roster worker whose board row is truly running（牌子「工作中」
    且带 claim= 时间戳，kos-board.py _is_running 口径；无 claim= 的
    「工作中」按状态机属「待转达」，不计入——宁可少报），check the active
    task's reports/ for terminal-first-line reports（本模块终态分类，含
    legacy 尾缀容忍）newer than the claim timestamp（复牌场景旧报告不误报）.
    A finding carries task id, worker, report age in minutes（mtime 锚定，
    无状态跨轮成立）. Read-only: glob + stat + readline, no writes.
    """
    module = _load_board_module()
    if module is None:
        return []
    current = time.time() if now is None else now
    try:
        rows = module.load(ROLES_DIR)
        roster_names = module.names(ROLES_DIR)
    except (OSError, AttributeError):
        print(f"WARNING: BADGE-SCAN-SKIPPED (roster unreadable under "
              f"{ROLES_DIR})", file=sys.stderr)
        return []
    findings: list[dict] = []
    for name in roster_names:
        row = rows.get(name, [name, "空闲", "", "", ""])
        if not module._is_running(row):
            continue
        task = row[2] if len(row) > 2 else ""
        if not task:
            continue
        claim_match = module.CLAIM_RE.search(row[4] if len(row) > 4 else "")
        claim_ts = module._parse_ts(claim_match.group(1)) if claim_match else 0.0
        best: tuple[float, str, str] | None = None
        for path in glob.glob(os.path.join(KOS_WORK_DIR, task,
                                           "reports", "*.md")):
            status = report_status(path)
            if status is None:
                continue
            try:
                mtime = os.stat(path).st_mtime
            except OSError:
                continue
            if claim_ts and mtime <= claim_ts:
                continue  # 报告早于本次领牌 → 上一轮旧报告，复牌场景不催
            if best is None or mtime > best[0]:
                best = (mtime, path, status)
        if best is None:
            continue
        mtime, path, status = best
        age_seconds = max(0.0, current - mtime)
        findings.append({
            "task": task,
            "worker": name,
            "status": status,
            "report": os.path.basename(path),
            "mtime": int(mtime),
            "age_minutes": int(age_seconds // 60),
            "escalated": age_seconds > BADGE_LATE_ESCALATION_MINUTES * 60,
        })
    return findings


def badge_alert_entry(finding: dict) -> dict:
    """Synthetic BADGE-LATE entry for the menu-bar alert channel (>30 min).

    Mirrors disk_alert_entry (#486): rel/sha256 are stable strings so
    kos-pm-next.py report_keys snapshots treat it like any other alert; the
    sha256 digests the stable (task, worker) payload, so the same badge-late
    stays deduped across polls and a new (task, worker) pair re-surfaces.
    """
    payload = f"{BADGE_LATE_STATUS}|{finding['task']}|{finding['worker']}"
    digest = hashlib.sha256(payload.encode("utf-8")).hexdigest()
    return {
        "path": os.path.join(KOS_WORK_DIR, BADGE_LATE_STATUS, "reports",
                             "badge-late.md"),
        "rel": f"{BADGE_LATE_STATUS}/{finding['task']}/reports/badge-late.md",
        "status": BADGE_LATE_STATUS,
        "sha256": digest,
        "mtime": int(time.time()),
        "task": finding["task"],
        "badge_late": True,
        "worker": finding["worker"],
        "report": finding["report"],
        "age_minutes": finding["age_minutes"],
    }


def format_badge_line(finding: dict) -> str:
    """PM 手工催办同款话术的单行提醒（点 worker、点任务、点收尾交牌）。"""
    line = (f"- {finding['worker']} | 任务 {finding['task']} 的 "
            f"{finding['report']} 已终态（{finding['status']}），落盘 "
            f"{finding['age_minutes']} 分钟 → {BADGE_LATE_NUDGE}")
    if finding["escalated"]:
        line += (f" | 已超 {BADGE_LATE_ESCALATION_MINUTES} 分钟，"
                 f"{BADGE_LATE_STATUS} 已入菜单栏告警通道")
    return line


def auto_release_minutes() -> int:
    """KOS-AUTO-RELEASE-TOOLIZE-001: parse the opt-in threshold, fail closed.

    Unset / 0 / off ⇒ 0 = current behavior (reminder only). A value that is
    not a positive integer (garbage or negative) is treated as OFF with a
    visible stderr warning — never guesses, never releases on a bad value.
    """
    raw = (os.environ.get(AUTO_RELEASE_MINUTES_ENV) or "").strip()
    if not raw:
        return 0
    try:
        value = int(raw)
    except ValueError:
        print(f"WARNING: {AUTO_RELEASE_MINUTES_ENV}={raw!r} 不是正整数，"
              f"自动交牌按关闭处理（fail-closed）", file=sys.stderr)
        return 0
    if value <= 0:
        return 0
    return value


def auto_release_self() -> str:
    """Declared self identity for the red-line gate (empty = gate closed)."""
    return (os.environ.get(AUTO_RELEASE_SELF_ENV) or "").strip()


_AUTO_RELEASE_SKIP_REASON_TEXT = {
    "not-self": "未声明本人身份（KOS_AUTO_RELEASE_SELF），按红线绝不代释",
    "self-mismatch": "持牌者与声明本人身份不一致，绝不代释",
    "task-changed": "检测后席位任务已变（疑开新任务），绝不触碰",
    "badge-changed": "检测后牌子已非工作中（可能已本人正常交回），不重复动作",
    "report-gone": "释放前复查：终态报告缺失，绝不释放",
    "board-unreadable": "看板不可读，fail-closed 跳过",
    "board-tool-unavailable": "看板工具不可用，fail-closed 跳过",
    "board-rejected": "看板状态机拒绝（set 非零退出），不代强释",
}


def run_auto_release(findings: list[dict]) -> list[dict]:
    """KOS-AUTO-RELEASE-TOOLIZE-001: self-gated auto hand-back of badge-late seats.

    Only findings already held >= the opt-in threshold are considered. For
    each one, ALL gates must pass before any write happens:
      1. self gate (red line): KOS_AUTO_RELEASE_SELF declared AND equal to
         the seat's worker — a tool may never release someone else's badge;
      2. terminal-report gate: the finding's report is re-read and must
         still classify terminal at release time;
      3. state gate (TOCTOU): the board row is re-loaded and must still be
         truly running (工作中 + claim=) on the SAME task id the finding was
         raised for — a worker who started a new task (task id mismatch) or
         whose badge already moved is skipped + flagged, never touched.
    The release itself goes through the board state machine (kos-board.py
    set <ROLES> <worker> idle <task> auto-release=<UTC>), which strips the
    claim= token and refreshes done= — byte-for-byte the worker's own normal
    closing write. Everything else stays read-only; REPORT_ACK.json is
    never touched. Returns event dicts {action, worker, task, ...}.
    """
    minutes = auto_release_minutes()
    if minutes <= 0:
        return []
    self_name = auto_release_self()
    module = _load_board_module()
    events: list[dict] = []
    for finding in findings:
        if finding["age_minutes"] < minutes:
            continue  # 未达阈值：只催办，不产生事件
        base = {"worker": finding["worker"], "task": finding["task"]}

        def _skip(reason: str) -> dict:
            event = dict(base)
            event.update({"action": "skipped", "reason": reason})
            events.append(event)
            return event

        if module is None:
            _skip("board-tool-unavailable")
            continue
        if not self_name:
            _skip("not-self")
            continue
        if self_name != finding["worker"]:
            _skip("self-mismatch")
            continue
        report_path = os.path.join(KOS_WORK_DIR, finding["task"], "reports",
                                   finding["report"])
        if report_status(report_path) is None:
            _skip("report-gone")
            continue
        try:
            rows = module.load(ROLES_DIR)
        except OSError:
            _skip("board-unreadable")
            continue
        row = rows.get(finding["worker"], [finding["worker"], "空闲", "", "", ""])
        if not module._is_running(row):
            _skip("badge-changed")
            continue
        if (row[2] if len(row) > 2 else "") != finding["task"]:
            _skip("task-changed")
            continue
        utc = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        proc = subprocess.run(
            [sys.executable, BOARD_TOOL, "set", ROLES_DIR,
             finding["worker"], "idle", finding["task"],
             f"{AUTO_RELEASE_NOTE_PREFIX}{utc}"],
            capture_output=True, text=True, timeout=60)
        if proc.returncode != 0:
            _skip("board-rejected")
            if proc.stderr.strip():
                print(f"WARNING: AUTO-RELEASE board set stderr: "
                      f"{proc.stderr.strip()}", file=sys.stderr)
            continue
        event = dict(base)
        event.update({"action": "released", "utc": utc,
                      "note": f"{AUTO_RELEASE_NOTE_PREFIX}{utc}"})
        events.append(event)
    return events


def format_auto_release_event(event: dict) -> str:
    """单行事件输出：AUTO-RELEASED（本人交回）或 AUTO-RELEASE-SKIPPED（带 reason）。"""
    if event["action"] == "released":
        return (f"AUTO-RELEASED: {event['worker']} | 任务 {event['task']} | "
                f"{event['note']}（牌子已交回空闲，等同本人收尾；"
                f"claim= 凭证已剥离）")
    reason = event.get("reason", "")
    detail = _AUTO_RELEASE_SKIP_REASON_TEXT.get(reason, reason)
    return (f"AUTO-RELEASE-SKIPPED: {event['worker']} | 任务 {event['task']} | "
            f"reason={reason}（{detail}）")


def format_auto_release_summary(events: list[dict]) -> str:
    """badge 输出尾行计数：auto-released=k skipped=m。"""
    released = len([e for e in events if e["action"] == "released"])
    skipped = len([e for e in events if e["action"] == "skipped"])
    return f"auto-released={released} skipped={skipped}"


def cmd_badge(as_json: bool) -> int:
    """KOS-BADGE-NUDGE-TOOLIZE-001: `badge` 子命令，列出 badge-late 发现。

    干净状态打印 count=0 且退出码 0；--json 输出
    {"badge_late":[…],"count":N}。未启用自动交牌（KOS-AUTO-RELEASE-TOOLIZE-001
    旗帜关闭）时绝不写任何文件。启用后：≥阈值席位在本人身份门 + 终态复查 +
    状态复查全过时走看板状态机交牌，事件行打印并计数 auto-released=k
    skipped=m（JSON 键 auto_released / auto_skipped / auto_events）；
    其余席位仍只催办，绝不代释。
    """
    findings = scan_badge_late()
    enabled = auto_release_minutes() > 0
    events = run_auto_release(findings) if enabled else []
    if as_json:
        payload = {"badge_late": findings, "count": len(findings)}
        if enabled:
            payload["auto_released"] = len(
                [e for e in events if e["action"] == "released"])
            payload["auto_skipped"] = len(
                [e for e in events if e["action"] == "skipped"])
            payload["auto_events"] = events
        print(json.dumps(payload, ensure_ascii=False))
        return 0
    if not findings:
        print(f"{BADGE_LATE_STATUS} count=0"
              f"（无「终态报告已落盘而牌子未释放」的席位）")
        if enabled:
            print(format_auto_release_summary(events))
        return 0
    header = (f"只读提醒，不自动释放" if not enabled else
              f"自动交牌仅限本人身份门通过（KOS-AUTO-RELEASE-TOOLIZE-001）")
    print(f"=== {BADGE_LATE_STATUS} 终态未交牌（{len(findings)} 条，{header}） ===")
    for finding in findings:
        print(format_badge_line(finding))
    if enabled:
        for event in events:
            print(format_auto_release_event(event))
        print(format_auto_release_summary(events))
    return 0


def find_recent_reports(minutes: int) -> list[tuple[float, str]]:
    cutoff = time.time() - minutes * 60
    results: list[tuple[float, str]] = []
    for path in glob.glob(os.path.join(KOS_WORK_DIR, "*", "reports", "*.md")):
        if os.path.basename(path).startswith("human-authorization"):
            continue
        try:
            st = os.stat(path)
        except OSError:
            continue
        if st.st_mtime >= cutoff:
            results.append((st.st_mtime, path))
    results.sort(key=lambda x: x[0], reverse=True)
    return results


def find_all_reports() -> list[tuple[float, str]]:
    results: list[tuple[float, str]] = []
    for path in glob.glob(os.path.join(KOS_WORK_DIR, "*", "reports", "*.md")):
        if os.path.basename(path).startswith("human-authorization"):
            continue
        try:
            results.append((os.stat(path).st_mtime, path))
        except OSError:
            continue
    results.sort(key=lambda x: x[0], reverse=True)
    return results


def sha256_of(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 16), b""):
            digest.update(chunk)
    return digest.hexdigest()


def classify_first_line(first: str) -> tuple[str | None, bool]:
    """报告首行终态分类（KOS-ACK-LEGACY-TOOLIZE-001）。

    KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：实现已迁到唯一权威源
    scripts/kos/kos_terminal_status.py，本函数保留为薄封装以保持既有
    调用点不变。

    返回 (状态词, legacy)：
    - 裸终态首行（恰为 TERMINAL_STATUSES 之一）→ (token, False)；
    - 以 LEGACY_TERMINAL_PREFIXES 中的 token 开头、后跟分隔文本的
      历史尾缀首行（如 `DONE — <说明>`）→ (token, True)；
    - 以受限中文协议前缀开头的终态首行（如 `终态 PASS — 说明`）
      → (token, True)（Human 2026-11-30 决策：方案 A 前缀白名单）；
    - 其余（IN-PROGRESS / 未知首行 / 空行）→ (None, False)。
    分隔判定：token 后紧邻字符存在且不是字母数字/下划线即视为分隔符，
    因此 `DONEISH`、`FAILed` 这类整行不会误判成终态。
    """
    return is_terminal_first_line(first)


def report_status_with_legacy(path: str) -> tuple[str | None, bool]:
    """读报告首行并返回 (终态状态词, legacy 标记)；读失败 → (None, False)。"""
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            first = fh.readline().strip()
    except OSError:
        return None, False
    return classify_first_line(first)


def report_status(path: str) -> str | None:
    """报告首行为终态则返回状态词，否则（含 IN-PROGRESS / 读失败）返回 None。"""
    return report_status_with_legacy(path)[0]


def task_of(path: str) -> str:
    rel = os.path.relpath(path, KOS_WORK_DIR)
    parts = rel.split(os.sep)
    return parts[0] if len(parts) >= 3 else ""


def load_ack_book() -> dict:
    try:
        with open(REPORT_ACK_FILE, encoding="utf-8") as fh:
            data = json.load(fh)
        if isinstance(data, dict) and isinstance(data.get("acked"), dict):
            return data
    except (OSError, json.JSONDecodeError):
        pass
    return {"acked": {}}


def save_ack_book(book: dict) -> None:
    tmp = REPORT_ACK_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(json.dumps(book, indent=2, ensure_ascii=False) + "\n")
    os.replace(tmp, REPORT_ACK_FILE)


# KOS-ACK-LINT-GATE-001-REV2：冻结记录里的门禁状态，让后来的人一眼分清
# 「这份冻结是过了 lint 的」还是「绕过/跳过的」。
LINT_GATE_PASSED = "passed"
LINT_GATE_SKIPPED_BYPASS = "skipped:no-lint-gate"
LINT_GATE_SKIPPED_REACK = "skipped:reack"


def _ack_record(digest: str, legacy: bool, lint_gate: str | None = None) -> dict:
    """销账记录：裸首行报告与历史版本完全一致；legacy 尾缀首行额外标记。

    lint_gate 为 None 时不写该键（--all 批量路径保持旧结构），其余路径显式记录
    门禁结果，便于事后区分已 lint 与未 lint 的冻结。
    """
    record = {
        "sha256": digest,
        "acked_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }
    if legacy:
        record["legacy"] = True
    if lint_gate is not None:
        record["lint_gate"] = lint_gate
    return record


def scan_drift() -> list[dict]:
    """KOS-FROZEN-HASH-GUARD-TOOLIZE-001：冻结哈希漂移检测（只读）。

    遍历 REPORT_ACK.json 每条销账记录，重算对应报告的磁盘 SHA-256，与
    ack 时冻结的哈希比对。不匹配（含报告被删）⇒ 漂移条目，含旧哈希
    （ack_sha256）/ 新哈希（sha256，报告缺失时为 None）、当前首行终态
    状态与 legacy 标记。legacy 标记正交：所有记录一视同仁被检测。
    不写任何文件、不改报告、不重 ack。
    """
    acked = load_ack_book()["acked"]
    out: list[dict] = []
    for rel in sorted(acked):
        rec = acked[rel]
        if not isinstance(rec, dict) or not isinstance(rec.get("sha256"), str):
            continue
        old = rec["sha256"]
        path = os.path.join(KOS_WORK_DIR, rel)
        try:
            new = sha256_of(path)
        except OSError:
            new = None
        if new == old:
            continue  # 双匹配 → 未漂移
        status, _legacy_now = (report_status_with_legacy(path)
                               if new is not None else (None, False))
        out.append({
            "rel": rel,
            "task": task_of(path),
            "ack_sha256": old,
            "sha256": new,
            "status": status,
            "legacy": bool(rec.get("legacy")),
            "acked_at": rec.get("acked_at"),
            "missing": new is None,
        })
    return out


def scan_unacked() -> list[dict]:
    """全量 backlog 扫描：终态报告减去 (rel_path, sha256) 双匹配销账项。

    O170：同一任务目录里若存在 mtime 更晚、首行恰为 PASS 或 DONE 的报告，
    该目录下更早的 FAIL/STOPPED/BLOCKED 不再算告警（旧的失败告警被后到的通过盖掉）；
    PARTIAL 及其它终态不受此规则影响。取代方无论是否已销账都算数。
    KOS-ACK-LEGACY-TOOLIZE-001：历史尾缀首行（如 `DONE — <说明>`）按
    token 分类后同样进入阅办区、可销账。
    """
    acked = load_ack_book()["acked"]
    supersedable = ("FAIL", "STOPPED", "BLOCKED")
    passing = ("PASS", "DONE")
    reports = find_all_reports()
    statuses: dict[str, str | None] = {}
    latest_pass: dict[str, float] = {}
    for mtime, path in reports:
        status = report_status(path)
        statuses[path] = status
        if status in passing:
            task = task_of(path)
            if mtime > latest_pass.get(task, 0.0):
                latest_pass[task] = mtime
    out: list[dict] = []
    for mtime, path in reports:
        status = statuses[path]
        if status is None:
            continue  # 非终态（IN-PROGRESS / 未知首行）不进入阅办区
        if status in supersedable:
            later = latest_pass.get(task_of(path))
            if later is not None and later > mtime:
                continue  # 同目录有更晚的 PASS/DONE → 这条旧失败告警已被盖掉
        try:
            digest = sha256_of(path)
        except OSError:
            continue
        rel = os.path.relpath(path, KOS_WORK_DIR)
        rec = acked.get(rel)
        if isinstance(rec, dict) and rec.get("sha256") == digest:
            continue  # (rel_path, sha256) 双匹配 → 已销账
        entry = {
            "path": path,
            "rel": rel,
            "status": status,
            "sha256": digest,
            "mtime": int(mtime),
            "task": task_of(path),
        }
        # KOS-FROZEN-HASH-GUARD-TOOLIZE-001：已有销账记录但哈希不匹配
        # ⇒ 冻结哈希漂移，标 HASH-DRIFT（只检测，不自动重 ack）。
        if isinstance(rec, dict) and isinstance(rec.get("sha256"), str):
            entry["hash_drift"] = True
            entry["ack_sha256"] = rec["sha256"]
        out.append(entry)
    return out


def load_suggestions() -> dict | None:
    """KOS-PROPOSAL-CROSSDAY-WATCH-001：只读加载 suggestions 台账。

    文件缺失 → None（尚无台账 = 零提案，静默）；损坏/形状异常 → None 并在
    stderr 打 WARNING（降级不崩溃，告警路径永不被台账问题打断）。
    绝不写任何文件。
    """
    try:
        with open(SUGGESTIONS_FILE, encoding="utf-8") as fh:
            data = json.load(fh)
    except FileNotFoundError:
        return None
    except (OSError, json.JSONDecodeError, ValueError) as exc:
        print(f"WARNING: SUGGESTIONS-UNREADABLE {SUGGESTIONS_FILE}: {exc}",
              file=sys.stderr)
        return None
    if not isinstance(data, dict) or not isinstance(data.get("topics"), dict):
        print(f"WARNING: SUGGESTIONS-SHAPE-UNEXPECTED {SUGGESTIONS_FILE}",
              file=sys.stderr)
        return None
    return data


def proposal_age_days(first: str | None) -> int | None:
    """登记时间戳（YYYY-MM-DD）到今天的自然日天数；不可解析 → None。

    未来日期（时钟偏差）钳为 0：不算陈旧，也不显示负数。
    """
    if not isinstance(first, str):
        return None
    try:
        registered = datetime.strptime(first, "%Y-%m-%d").date()
    except ValueError:
        return None
    return max(0, (date.today() - registered).days)


def scan_proposals() -> list[dict]:
    """枚举台账中全部开放（非终态）提案，不限登记日期，age 降序。

    每条含 topic（提案标题）、status、task（link，未挂为「未挂」）、
    age_days（first 不可解析时回退最早 source 日期，仍不可解析为 None）、
    section（原始 section 名）与首个 source 溯源（task/report_sha8/date）。
    终态提案（PROPOSAL_CLOSED_STATUSES）永不返回。只读。
    """
    data = load_suggestions()
    if data is None:
        return []
    out: list[dict] = []
    for topic, rec in data["topics"].items():
        if not isinstance(rec, dict):
            continue
        status = rec.get("status")
        if status in PROPOSAL_CLOSED_STATUSES:
            continue  # 终态永不浮出
        age = proposal_age_days(rec.get("first"))
        first_source = None
        for src in rec.get("sources") or []:
            if isinstance(src, list) and len(src) >= 4:
                first_source = src
                if age is None:
                    age = proposal_age_days(src[3])  # 回退最早 source 日期
                break
        entry = {
            "topic": str(topic),
            "status": status if isinstance(status, str) else "",
            "task": str(rec.get("link") or PROPOSAL_UNLINKED),
            "age_days": age,
            "section": PROPOSAL_SECTION_HEADING,
            "count": rec.get("count"),
            "priority": proposal_priority(rec),
        }
        if first_source is not None:
            entry["source"] = {
                "task": str(first_source[0]),
                "report_sha8": str(first_source[1]),
                "date": str(first_source[3]),
            }
        reasons = proposal_early_reasons(entry)
        entry["early_reasons"] = reasons
        entry["early_upgrade"] = bool(reasons)
        out.append(entry)
    out.sort(key=_proposal_sort_key)
    return out


def _proposal_sort_key(entry: dict) -> tuple:
    """age 降序；age 未知（None）排最后；同级按 topic 字典序稳定输出。"""
    age = entry["age_days"]
    if age is None:
        return (1, 0, entry["topic"])
    return (0, -age, entry["topic"])


def proposal_is_stale(entry: dict) -> bool:
    """age ≥ 1 天的开放提案即陈旧（跨日老化，Ivy 2026-11-29 意见账）。"""
    age = entry["age_days"]
    return age is not None and age >= 1


def scan_stale_proposals() -> list[dict]:
    """全部陈旧（age ≥ 1 天）开放提案，age 降序。只读。"""
    return [p for p in scan_proposals() if proposal_is_stale(p)]


def proposal_priority(rec: dict) -> str:
    """提案优先级档位；缺省/非法值按 P2（routine）处理，与 kos_suggest 同口径。"""
    priority = rec.get("priority")
    if isinstance(priority, str) and priority in PROPOSAL_PRIORITIES:
        return priority
    return PROPOSAL_DEFAULT_PRIORITY


def proposal_early_reasons(entry: dict) -> list[str]:
    """KOS-SELF-UPGRADE-TRIGGER-001：早期升级的触发原因（空列表 = 不升级）。

    只对未挂接（link 为空 ⇒ task=未挂）的开放提案生效：P0/P1（阻塞发布 /
    与发布相关），或已被独立提出 ≥ PROPOSAL_EARLY_REPEAT_MIN 次。
    """
    if entry.get("task") != PROPOSAL_UNLINKED:
        return []
    reasons: list[str] = []
    if entry.get("priority") in PROPOSAL_EARLY_PRIORITIES:
        reasons.append(f"priority={entry['priority']}")
    count = entry.get("count")
    if isinstance(count, int) and count >= PROPOSAL_EARLY_REPEAT_MIN:
        reasons.append(f"repeat={count}")
    return reasons


def scan_early_escalations() -> list[dict]:
    """未挂接且（P0/P1 或重复 ≥2 次）的开放提案：priority → count → topic。只读。

    直接在 scan_proposals() 的结果上过滤，不另开读盘路径（口径唯一）。
    """
    early = [p for p in scan_proposals() if p.get("early_reasons")]
    early.sort(key=lambda e: (PROPOSAL_PRIORITY_RANK.get(e.get("priority", ""), 2),
                              -(e.get("count") or 0), e["topic"]))
    return early


def format_early_escalation_line(entry: dict) -> str:
    """醒目的单条早期升级行：优先级 + 重复次数 + 既有提案行口径（含 topic key）。"""
    count = entry.get("count")
    count_s = f"重复 {count} 次" if isinstance(count, int) else "重复 未知"
    detail = format_proposal_line(entry)
    if detail.startswith("- "):
        detail = detail[2:]
    return (f"{PROPOSAL_EARLY_MARK}- 早期升级｜"
            f"{entry.get('priority', PROPOSAL_DEFAULT_PRIORITY)}｜{count_s}｜{detail}")


def format_early_escalation_block(entries: list[dict]) -> list[str]:
    """早期升级块（标题 + 每提案一行）；无条目时返回空列表（完全静默）。"""
    if not entries:
        return []
    head = (f"{PROPOSAL_EARLY_MARK}{PROPOSAL_EARLY_STATUS} 早期升级提醒："
            f"未挂接的高优/重复开放提案 {len(entries)} 条"
            f"（P0/P1 或重复 ≥{PROPOSAL_EARLY_REPEAT_MIN} 次；只读，"
            f"须 PM link 或立项，不自动挂接）")
    return [head] + [format_early_escalation_line(e) for e in entries]


def format_proposal_line(proposal: dict) -> str:
    """单条提案的人类可读行：标题 | 状态 | 任务 id | age | 原始 section | 溯源。"""
    age = proposal["age_days"]
    age_s = "未知" if age is None else f"{age}天"
    line = (f"- {proposal['topic']} | status={proposal['status']} | "
            f"task={proposal['task']} | age={age_s} | "
            f"section={proposal['section']}")
    source = proposal.get("source")
    if source:
        line += (f" | source={source['task']}/{source['report_sha8']}"
                 f"（{source['date']}）")
    return line


def cmd_proposals(as_json: bool) -> int:
    """KOS-PROPOSAL-CROSSDAY-WATCH-001：`proposals` 子命令，只读列出全部
    开放（非终态）提案按 age 降序；零个开放提案打印 0、exit 0。"""
    proposals = scan_proposals()
    if as_json:
        print(json.dumps({"proposals": proposals,
                          "count": len(proposals)}, ensure_ascii=False))
        return 0
    if not proposals:
        print("0")
        return 0
    print(f"=== 开放提案（{len(proposals)} 条，age 降序；终态永不浮出） ===")
    for proposal in proposals:
        print(format_proposal_line(proposal))
    return 0


def cmd_disk(as_json: bool) -> int:
    """KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001: `disk` subcommand (read-only).

    Prints current available Gi and the active tier (OK / LOW <20Gi /
    CRITICAL <15Gi). Probe failure is fail-visible: non-zero exit, no fake
    reading, no cleanup of any kind.
    """
    try:
        probe = disk_probe()
    except (DiskProbeError, OSError, ValueError, KeyError) as exc:
        print(f"ERROR: DISK-PROBE-FAILED {exc}", file=sys.stderr)
        return 1
    tier, gi = disk_tier(probe["available_bytes"])
    if as_json:
        print(json.dumps({"available_gi": probe["available_gi"],
                          "available_bytes": probe["available_bytes"],
                          "tier": tier,
                          "volume": probe["volume"]}, ensure_ascii=False))
        return 0
    print(f"DISK {tier}: 可用 {format_gi(gi)} volume={probe['volume']}"
          f"（门槛 LOW<{DISK_LOW_GI:.0f}Gi / CRITICAL<{DISK_CRITICAL_GI:.0f}Gi）")
    return 0


def cmd_unacked(as_json: bool) -> int:
    entries = scan_unacked()
    # KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001: only CRITICAL (<15Gi) enters the
    # menu-bar alert channel (same channel as STOPPED/FAIL/HASH-DRIFT).
    # LOW/OK stay out. Probe failure degrades to a stderr warning so report
    # alerts are never masked by a disk-probe problem.
    disk_warning: str | None = None
    try:
        probe = disk_probe()
    except (DiskProbeError, OSError, ValueError, KeyError) as exc:
        disk_warning = str(exc)
    else:
        tier, gi = disk_tier(probe["available_bytes"])
        if tier == "CRITICAL":
            entries.append(disk_alert_entry(
                tier, probe["available_gi"], probe["available_bytes"]))
    # KOS-PROPOSAL-CROSSDAY-WATCH-001 + KOS-INBOX-PROPOSAL-STALE-FIX-001:
    # cross-day stale open proposals are NOT injected here. --unacked is a
    # report channel: every entry's path must be an openable report file
    # (kos-pm-next.py inbox opens each path). The old synthetic entry pointed
    # at <KOS_WORK_DIR>/PROPOSAL-STALE/reports/proposal-stale.md, which never
    # exists — inbox died with FileNotFoundError and queue printed one
    # duplicate line per stale proposal. Stale proposals surface instead in
    # the dedicated summary section of the default status pass (one line per
    # proposal, read-only).
    # KOS-BADGE-NUDGE-TOOLIZE-001: only badge-late findings held >30 minutes
    # enter the menu-bar alert channel (same channel as DISK-LOW). Reminder
    # only — never an auto-release.
    for finding in scan_badge_late():
        if finding["escalated"]:
            entries.append(badge_alert_entry(finding))
    if as_json:
        print(json.dumps({"unacked": entries, "count": len(entries)},
                         ensure_ascii=False))
        if disk_warning:
            print(f"WARNING: DISK-PROBE-FAILED {disk_warning}", file=sys.stderr)
        return 0
    print(f"=== 待 PM 阅办（终态未销账，{len(entries)} 份） ===")
    for entry in entries:
        line = (f"- [{time.strftime('%H:%M:%S', time.localtime(entry['mtime']))}] "
                f"{entry['rel']} | {entry['status']} | "
                f"sha256={entry['sha256'][:12]}… | task={entry['task']}")
        if entry.get("hash_drift"):
            line += (f" | HASH-DRIFT ack={entry['ack_sha256'][:12]}… "
                     f"disk={entry['sha256'][:12]}…")
        if entry.get("disk_alert"):
            line += (f" | 可用 {format_gi(entry['available_gi'])} "
                     f"{entry['tier']}")
        if entry.get("badge_late"):
            line += (f" | {entry['worker']} 持牌 {entry['age_minutes']} 分钟，"
                     f"{BADGE_LATE_NUDGE}")
        print(line)
    if disk_warning:
        print(f"WARNING: DISK-PROBE-FAILED {disk_warning}", file=sys.stderr)
    return 0


def cmd_drift(as_json: bool) -> int:
    """KOS-FROZEN-HASH-GUARD-TOOLIZE-001：`drift` 子命令，只读列出全部
    冻结哈希漂移条目（旧/新 SHA），不写任何文件。"""
    entries = scan_drift()
    if as_json:
        print(json.dumps({"drift": entries, "count": len(entries)},
                         ensure_ascii=False))
        return 0
    print(f"=== HASH-DRIFT 冻结哈希漂移（已销账报告 vs ack 冻结哈希，"
          f"{len(entries)} 条） ===")
    for entry in entries:
        disk = (entry["sha256"][:12] + "…") if entry["sha256"] else "<missing>"
        legacy_sfx = " legacy" if entry["legacy"] else ""
        print(f"- {entry['rel']} | ack={entry['ack_sha256'][:12]}… | "
              f"disk={disk}{legacy_sfx} | status={entry['status']} | "
              f"acked_at={entry['acked_at']}")
    return 0


def _lint_env_suppressing_release() -> dict:
    """KOS-ACK-LINT-GATE-001-REV2：给 lint 子进程一份「绝不动看板」的环境。

    live 的 tools/kos-report-lint.py 是转发器，末尾会调 kos-role-release.sh 把
    作者牌子改回空闲——而规矩是「归牌是工人自己的收尾动作，PM 绝不代还」。
    销账路径不该触发它。

    两道保险，不是一道：
    * argv 上追加 `--no-release`（转发器据此整段跳过）；
    * 环境里显式写 KOS_NO_RELEASE=1。转发器用的是
      `not os.environ.get("KOS_NO_RELEASE")`，`"0"` 在 Python 里是真值（会抑制）、
      未设置却是假值（不抑制）——只看环境变量的行为取决于谁 export 过什么，
      所以这里写死 "1"，让结果与调用方环境无关。
    """
    env = dict(os.environ)
    env["KOS_NO_RELEASE"] = "1"
    return env


def _lint_gate_report(report_path: str) -> int:
    """KOS-ACK-LINT-GATE-001：销账前对报告跑 kos-report-lint.py。

    返回 0 = 通过；1 = 拦截（lint 失败，或 lint 工具缺失）。

    REV2 改动两处：
    * 工具缺失改为 fail closed。以前只打印 WARN 然后照常销账，于是「半个部署的
      tools/」会把门禁变成隐形失效；现在拦住，留 `--no-lint-gate`（PM 例外，
      且会在 REPORT_ACK.json 里留痕）作为唯一出口。
    * 「工具缺失」与「报告不合格」用不同文案——前者是安装问题，不该让报告背锅。
    """
    if not os.path.isfile(REPORT_LINT_TOOL):
        print(f"ERROR: report lint tool missing — cannot verify report lint "
              f"({REPORT_LINT_TOOL}); deploy the lint tool, or re-run with "
              f"--no-lint-gate (PM only; the skip is recorded)", file=sys.stderr)
        return 1
    proc = subprocess.run(
        [sys.executable, REPORT_LINT_TOOL, report_path, "--no-release"],
        cwd=os.path.dirname(REPORT_LINT_TOOL),
        capture_output=True, text=True,
        env=_lint_env_suppressing_release())
    if proc.returncode == 0:
        return 0
    problems = [ln for ln in (proc.stdout + proc.stderr).splitlines() if ln.strip()]
    for ln in problems:
        print(f"LINT-GATE: {ln}", file=sys.stderr)
    print("ERROR: report fails lint — fix before ack; use --no-lint-gate "
          "to bypass (PM only)", file=sys.stderr)
    return 1


def _check_badge_guard(task_id: str) -> list[str]:
    """KOS-ACK-WORKTREE-GUARD-001: return names of workers whose badge is
    ``working`` on *task_id* in BOARD.md.  Returns an empty list when
    BOARD.md is absent (treat as no active badge so isolated unit tests
    without a board are unaffected).
    """
    # 看板不存在即无活动 badge：先查文件再加载解析模块，沙箱内无看板时
    # 不触发 _load_board_module 的 BADGE-SCAN-SKIPPED 噪声告警。
    if not os.path.isfile(os.path.join(ROLES_DIR, "BOARD.md")):
        return []
    module = _load_board_module()
    if module is None:
        return []
    try:
        rows = module.load(ROLES_DIR)
        worker_names = module.names(ROLES_DIR)
    except (OSError, AttributeError):
        return []
    blockers: list[str] = []
    for name in worker_names:
        row = rows.get(name, [name, "空闲", "", "", ""])
        if module._is_running(row) and (row[2] if len(row) > 2 else "") == task_id:
            blockers.append(name)
    return blockers


# KOS-SUGGEST-AUTOREG-001：销账成功后自动、幂等地把报告的「观察与改进意见」
# 登记进权威 SUGGESTIONS.json。复用同级 kos_suggest.py 的解析与写入路径
# （register_report），不建第二套台账。登记永远只是 ack 的副作用，不是门禁：
# 失败只打可见警告，退出码与冻结哈希一律不动。
SUGGEST_AUTOREG_OK = "SUGGEST-AUTOREG"
SUGGEST_AUTOREG_SKIPPED = "SUGGEST-AUTOREG-SKIPPED"
_SUGGEST_AUTOREG_CACHE: dict = {}


def _suggest_autoreg_module(root: str):
    """Load the sibling kos_suggest.py for auto-registration (cached per data root).

    Same-directory import, kos_suggest.py's own convention. The module's data root
    follows this tool's workspace (`KOS_HOME` when set, else this tool's
    `KOS_WORK_DIR`) so a redirected/sandboxed workspace can never write the live
    `SUGGESTIONS.json`. Returns None when the sibling is missing or unloadable.
    """
    if root in _SUGGEST_AUTOREG_CACHE:
        return _SUGGEST_AUTOREG_CACHE[root]
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kos_suggest.py")
    module = None
    try:
        spec = importlib.util.spec_from_file_location("_kos_suggest_autoreg", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    except Exception as exc:  # noqa: BLE001 - a broken sibling must not break ack
        print(f"WARN: {SUGGEST_AUTOREG_SKIPPED} cannot load {path}: "
              f"{type(exc).__name__}: {exc}", file=sys.stderr)
        module = None
    if module is not None:
        module.ROOT = root
        module.DATA = os.path.join(root, "SUGGESTIONS.json")
        module.LEDGER = os.path.join(root, "PM-LOG", "suggestions-ledger.md")
        module.QUEUE = os.path.join(root, "QUEUE.json")
        module.REGISTER = os.path.join(root, "KOS-IMPROVEMENT-REGISTER.md")
    _SUGGEST_AUTOREG_CACHE[root] = module
    return module


def _suggest_root() -> str:
    """Where auto-registration reads/writes SUGGESTIONS.json (never a hard-coded home)."""
    return os.environ.get("KOS_HOME") or KOS_WORK_DIR


def _task_id_from_rel(rel: str) -> str:
    """Task ID from a `<TASK-ID>/reports/<file>.md` workspace-relative path."""
    return rel.split(os.sep)[0].split("/")[0]


def autoreg_suggestions(report_path: str, rel: str = "", enabled: bool = True) -> None:
    """Register one acked report's suggestions (best-effort, never raises).

    `enabled=False` (`--no-suggest`) keeps the historical ack behaviour exactly.
    Everything else is printed so a failure is visible: SUGGEST-AUTOREG for the
    counts, SUGGEST-AUTOREG-SKIPPED (stderr) when registration could not run.
    """
    if not enabled:
        return
    root = _suggest_root()
    module = _suggest_autoreg_module(root)
    if module is None:
        print(f"WARN: {SUGGEST_AUTOREG_SKIPPED} sibling kos_suggest.py unavailable; "
              f"suggestions of {report_path} were not registered", file=sys.stderr)
        return
    try:
        res = module.register_report(report_path, _task_id_from_rel(rel) if rel else "")
    except Exception as exc:  # noqa: BLE001 - registration must never gate ack
        print(f"WARN: {SUGGEST_AUTOREG_SKIPPED} {report_path}: "
              f"{type(exc).__name__}: {exc}", file=sys.stderr)
        return
    if not res.get("section"):
        return  # 没有观察与改进意见段：无登记、无输出、零写盘
    print(f"{SUGGEST_AUTOREG_OK} {rel or report_path} "
          f"registered={len(res['registered'])} duplicate={len(res['duplicate'])} "
          f"unparsed={len(res['unparsed'])}")


# KOS-RECORDS-001：销账成功后把终态报告累计进战绩账 RECORDS.json。复用同级
# kos-records.py 的读写路径（record_report），不建第二套台账。战绩累计永远
# 只是 ack 的副作用，不是门禁：失败只打可见警告（RECORDS-SKIPPED），退出码
# 与冻结哈希一律不动。RECORDS.json 缺失时正常累计建文件（单文件部署场景）。
RECORDS_OK = "RECORDS"
RECORDS_SKIPPED = "RECORDS-SKIPPED"
_RECORDS_AUTOREG_CACHE: dict = {}


def _records_module(root: str):
    """Load the sibling kos-records.py (cached per data root).

    Same-directory import, kos_suggest.py autoreg convention. The module's
    data root follows this tool's workspace (`KOS_HOME` when set, else this
    tool's `KOS_WORK_DIR`) so a redirected/sandboxed workspace can never
    write the live `RECORDS.json`. Returns None when the sibling is missing
    or unloadable.
    """
    if root in _RECORDS_AUTOREG_CACHE:
        return _RECORDS_AUTOREG_CACHE[root]
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "kos-records.py")
    module = None
    try:
        spec = importlib.util.spec_from_file_location("_kos_records_autoreg",
                                                      path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    except Exception as exc:  # noqa: BLE001 - a broken sibling must not break ack
        print(f"WARN: {RECORDS_SKIPPED} cannot load {path}: "
              f"{type(exc).__name__}: {exc}", file=sys.stderr)
        module = None
    if module is not None:
        module.KOS_HOME = root
        module.DATA = os.path.join(root, "RECORDS.json")
        module.LOCK = os.path.join(root, "RECORDS.lock")
    _RECORDS_AUTOREG_CACHE[root] = module
    return module


def record_ack(report_path: str, rel: str, status: str, sha256: str) -> None:
    """Accumulate one acked report into RECORDS.json (best-effort, no raise).

    Mirrors autoreg_suggestions: a side effect of a successful freeze, never
    a gate. Missing RECORDS.json is created on the first record; corrupt
    data or an unparsable member name prints RECORDS-SKIPPED (visible, but
    the ack exit code and frozen hash stay untouched).
    """
    root = _suggest_root()
    module = _records_module(root)
    if module is None:
        print(f"WARN: {RECORDS_SKIPPED} sibling kos-records.py unavailable; "
              f"record of {report_path} was not accumulated", file=sys.stderr)
        return
    try:
        res = module.record_report(
            report_path, rel, status, sha256, _task_id_from_rel(rel))
    except Exception as exc:  # noqa: BLE001 - records must never gate ack
        print(f"WARN: {RECORDS_SKIPPED} {report_path}: "
              f"{type(exc).__name__}: {exc}", file=sys.stderr)
        return
    if res.get("recorded"):
        print(f"{RECORDS_OK} {rel} recorded=1")
    elif res.get("reason") == "duplicate":
        print(f"{RECORDS_OK} {rel} recorded=0 (duplicate)")
    elif res.get("reason") == "member-unparsed":
        print(f"WARN: {RECORDS_SKIPPED} {report_path}: member name not "
              f"parsable from report line 2", file=sys.stderr)


# KOS-LESSON-001：CHANGES_REQUESTED 时把报告里的 ### 教训（@席位） 小节
# 写入对应席位的 LESSONS.json。复用同级 kos-lessons.py 的读写路径，
# 不建第二套台账。lesson 落账永远只是 ack 的副作用，不是门禁：失败只打
# 可见警告（LESSONS-SKIPPED），退出码与冻结哈希一律不动。
LESSONS_OK = "LESSONS"
LESSONS_SKIPPED = "LESSONS-SKIPPED"
_LESSONS_AUTOREG_CACHE: dict = {}


def _lessons_module(root: str):
    """Load the sibling kos-lessons.py (cached per data root)."""
    if root in _LESSONS_AUTOREG_CACHE:
        return _LESSONS_AUTOREG_CACHE[root]
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "kos-lessons.py")
    module = None
    try:
        spec = importlib.util.spec_from_file_location("_kos_lessons_autoreg",
                                                      path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    except Exception as exc:  # noqa: BLE001 - a broken sibling must not break ack
        print(f"WARN: {LESSONS_SKIPPED} cannot load {path}: "
              f"{type(exc).__name__}: {exc}", file=sys.stderr)
        module = None
    if module is not None:
        module.KOS_HOME = root
        module.DATA = os.path.join(root, "LESSONS.json")
        module.LOCK = os.path.join(root, "LESSONS.lock")
    _LESSONS_AUTOREG_CACHE[root] = module
    return module


def lessons_ack(report_path: str, rel: str, status: str, sha256: str) -> None:
    """Record lessons from a CHANGES_REQUESTED report (best-effort, no raise).

    Only CHANGES_REQUESTED triggers lesson recording. Missing LESSONS.json is
    created on first write; corrupt data prints LESSONS-SKIPPED but never
    changes the ack exit code or frozen hash.
    """
    if status != "CHANGES_REQUESTED":
        return
    root = _suggest_root()
    module = _lessons_module(root)
    if module is None:
        print(f"WARN: {LESSONS_SKIPPED} sibling kos-lessons.py unavailable; "
              f"lessons of {report_path} were not recorded", file=sys.stderr)
        return
    try:
        res = module.record_lessons(
            report_path, rel, sha256, _task_id_from_rel(rel))
    except Exception as exc:  # noqa: BLE001 - lessons must never gate ack
        print(f"WARN: {LESSONS_SKIPPED} {report_path}: "
              f"{type(exc).__name__}: {exc}", file=sys.stderr)
        return
    if res.get("recorded"):
        print(f"{LESSONS_OK} {rel} recorded={res['recorded']}")


def _objectives_gate(task_id: str, task_dir: str) -> tuple[bool, list[str]]:
    """KOS-OBJECTIVES-001：在 lint 闸门与哈希冻结之前核对 declared objectives。

    返回 (allowed, notes)：
    - rc == 0（全绿）：(True, [])
    - rc == 2（未声明 objectives.json）：(True, ["未声明 objectives（<task_id> 按旧流程放行）"])
    - rc != 0/2（任意一条失败或坏声明）：(False, [失败详情行...])，fail-closed 拒绝销账。
    """
    obj_tool = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kos-objectives.py")
    if not os.path.isfile(obj_tool):
        return (True, [])
    try:
        proc = subprocess.run(
            [sys.executable, "-B", obj_tool, "check", "--task", task_id, "--task-dir", task_dir, "--json"],
            capture_output=True, text=True, timeout=180,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return (False, [f"ERROR: OBJECTIVES-GATE {task_id} — runner error: {exc}"])
    if proc.returncode == 2:
        return (True, [f"NOTE: {task_id} 未声明 objectives（按旧流程放行）"])
    if proc.returncode == 0:
        return (True, [])
    lines = [f"ERROR: OBJECTIVES-GATE {task_id} — objectives 未全绿，拒绝销账（fail-closed）:"]
    try:
        payload = json.loads(proc.stdout)
        green = payload.get("green", 0)
        total = payload.get("total", 0)
        lines[0] = (
            f"ERROR: OBJECTIVES-GATE {task_id} — {green}/{total} GREEN "
            f"(OBJECTIVES 未全绿，拒绝销账):"
        )
        for item in payload.get("objectives", []):
            if not item.get("ok"):
                oid = item.get("id", "?")
                reason = item.get("reason", "fail")
                detail = item.get("detail", "")
                lines.append(f"  - {oid} [{reason}] {detail}".rstrip())
        if payload.get("error"):
            lines.append(f"  - {payload['error']}")
    except Exception:
        tail = (proc.stdout + proc.stderr).strip()
        if tail:
            lines.append(f"  - {tail[:400]}")
    return (False, lines)


def cmd_ack(report_arg: str | None, ack_all: bool = False,
            reack: bool = False, no_lint_gate: bool = False,
            force_while_working: bool = False, suggest: bool = True) -> int:
    if ack_all:
        return _cmd_ack_all(suggest=suggest)
    if report_arg is None:
        print("ERROR: ack 需要 <report路径> 或 --all（二选一）", file=sys.stderr)
        return 2
    report_path = os.path.abspath(report_arg)
    if not os.path.isfile(report_path):
        print(f"ERROR: report not found: {report_path}", file=sys.stderr)
        return 1
    # 报告必须在受管工作区内（rel 路径作销账键）
    try:
        rel = os.path.relpath(report_path, KOS_WORK_DIR)
    except ValueError:
        rel = None
    if rel is None or rel.startswith(".."):
        print(f"ERROR: report outside managed workspace {KOS_WORK_DIR}: "
              f"{report_path}", file=sys.stderr)
        return 1
    status, legacy = report_status_with_legacy(report_path)
    if status is None:
        # KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：Human 决策方案 B 的可操作
        # 提示——不只说「不是终态报告」，还要告诉执行者第一行该怎么改。
        try:
            with open(report_path, encoding="utf-8", errors="replace") as fh:
                first_line = fh.readline().strip()
        except OSError:
            first_line = ""
        print(f"ERROR: not a terminal-state report (first line must be one of "
              f"{', '.join(TERMINAL_STATUSES)}, or a legacy-suffixed "
              f"{', '.join(LEGACY_TERMINAL_PREFIXES)} line): {report_path}",
              file=sys.stderr)
        print(f"HINT: {non_terminal_hint(first_line)}", file=sys.stderr)
        return 1
    task_id = _task_id_from_rel(rel)
    task_dir = os.path.join(KOS_WORK_DIR, task_id)
    obj_ok, obj_msgs = _objectives_gate(task_id, task_dir)
    for msg in obj_msgs:
        print(msg, file=sys.stderr if not obj_ok else sys.stdout)
    if not obj_ok:
        return 1
    # KOS-ACK-LINT-GATE-001：终态通过后、冻结（计算 digest）前跑 lint 门禁。
    # --reack（PM 授权重冻结，可能 grandfather 旧报告）与 --no-lint-gate
    # （PM 显式例外）皆豁免；--all 走独立批量路径，不在本门禁范围。
    # REV2：每条路径都算出 lint_gate 状态并写进冻结记录——绕过不再无声无息。
    if reack:
        lint_gate = LINT_GATE_SKIPPED_REACK
    elif no_lint_gate:
        lint_gate = LINT_GATE_SKIPPED_BYPASS
        print(f"WARN: --no-lint-gate 生效：本次销账未做 lint，"
              f"冻结记录标记 lint_gate={lint_gate}", file=sys.stderr)
    else:
        if _lint_gate_report(report_path) != 0:
            return 1
        lint_gate = LINT_GATE_PASSED
    # KOS-ACK-WORKTREE-GUARD-001：冻结前检查 BOARD.md 是否有工作中的 badge。
    # rel 格式为 <TASK-ID>/reports/<file>.md；取第一路径段得任务 ID。
    if not force_while_working:
        blockers = _check_badge_guard(task_id)
        if blockers:
            names_str = ", ".join(blockers)
            print(
                f"ERROR: BADGE-WORKING-GUARD {task_id} — worker(s) {names_str} "
                f"still have badge ``working`` on {task_id}; ack refused to "
                f"prevent premature hash freeze. Release the badge first, or "
                f"pass --force-while-working to override.",
                file=sys.stderr,
            )
            return 1
    digest = sha256_of(report_path)
    os.makedirs(os.path.dirname(REPORT_ACK_LOCK), exist_ok=True)
    with open(REPORT_ACK_LOCK, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        book = load_ack_book()
        existing = book["acked"].get(rel)
        if isinstance(existing, dict) and existing.get("sha256") == digest:
            ack_line = f"ACK-NOOP {rel} sha256={digest} (already acked, unchanged)"
        else:
            # KOS-FROZEN-HASH-GUARD-TOOLIZE-001：已有销账记录但磁盘哈希不匹配
            # ⇒ 冻结哈希漂移。绝不静默重冻结：仅显式 --reack 才用新哈希重冻结。
            refreeze = (isinstance(existing, dict)
                        and isinstance(existing.get("sha256"), str))
            suffix = " legacy" if legacy else ""
            if refreeze and not reack:
                print(f"ERROR: HASH-DRIFT {rel} ack={existing['sha256']} disk={digest} "
                      f"（报告在 ack 后被修改；绝不静默重冻结，PM 授权修正后"
                      f"用 ack <report> --reack 重冻结）", file=sys.stderr)
                return 1
            book["acked"][rel] = _ack_record(digest, legacy, lint_gate)
            save_ack_book(book)
            if refreeze:
                ack_line = (f"REACKED {rel} status={status} sha256={digest} "
                            f"(was {existing['sha256']}){suffix}")
            else:
                ack_line = f"ACKED {rel} status={status} sha256={digest}{suffix}"
    print(ack_line)
    # KOS-SUGGEST-AUTOREG-001：冻结完成后再自动登记意见（只写 SUGGESTIONS.json，
    # 不碰 REPORT_ACK.json；幂等，失败可见但不改变退出码）。
    autoreg_suggestions(report_path, rel, enabled=suggest)
    # KOS-RECORDS-001：同样挂在冻结后 —— 终态报告累计进战绩账（幂等，
    # 失败可见但不改变退出码）。ACK-NOOP 不重计（sha 未变，走 duplicate）。
    record_ack(report_path, rel, status, digest)
    # KOS-LESSON-001：CHANGES_REQUESTED 时把报告里的 ### 教训（@席位） 小节
    # 写入对应席位的 LESSONS.json（幂等，失败可见但不改变退出码）。
    lessons_ack(report_path, rel, status, digest)
    _reconcile_after_ack()
    return 0


def _reconcile_after_ack():
    """Warn about drift without affecting acknowledgement."""
    try:
        import importlib.util
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'kos-reconcile.py')
        spec = importlib.util.spec_from_file_location('kos_reconcile_ack', path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        home = _suggest_root()
        result = module.collect_drifts(home)
        if result.drifts:
            print('WARN: RECONCILE-DRIFT')
            print(module.format_report(home, result))
    except Exception as exc:
        print(f'WARN: RECONCILE-SKIPPED {exc}')


def _cmd_ack_all(suggest: bool = True) -> int:
    """批量销账：单次 fcntl 独占锁内把全部当前未阅终态报告原子写入
    REPORT_ACK.json（幂等，已销账项 no-op；零触碰 QUEUE.json）。
    输出 `ACK_ALL count=N`（N = 本次新销账数）。
    KOS-ACK-LEGACY-TOOLIZE-001：历史尾缀首行报告按 token 分类销账，
    记录同样带 `"legacy": true` 标记。
    KOS-FROZEN-HASH-GUARD-TOOLIZE-001：已有销账记录但磁盘哈希不匹配的
    报告（冻结哈希漂移）被跳过、不清漂移——绝不静默重冻结，须逐份走
    `ack <report> --reack`；跳过数在输出尾行报告。
    KOS-SUGGEST-AUTOREG-001：批量路径对本次新销账的每份报告逐份自动登记意见
    （`--no-suggest` 关闭）；历史上已销账的报告不在批量路径回填，避免一次
    批量运行把旧意见一次性灌进台账。"""
    os.makedirs(os.path.dirname(REPORT_ACK_LOCK), exist_ok=True)
    with open(REPORT_ACK_LOCK, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        book = load_ack_book()
        acked = book["acked"]
        newly: list[str] = []
        skipped_drift: list[str] = []
        skipped_objectives: list[str] = []
        for _mtime, path in find_all_reports():
            status, legacy = report_status_with_legacy(path)
            if status is None:
                continue  # 非终态不销账
            try:
                digest = sha256_of(path)
            except OSError:
                continue
            rel = os.path.relpath(path, KOS_WORK_DIR)
            existing = acked.get(rel)
            if isinstance(existing, dict) and existing.get("sha256") == digest:
                continue  # 已销账 no-op
            if isinstance(existing, dict) \
                    and isinstance(existing.get("sha256"), str):
                skipped_drift.append(rel)  # 冻结哈希漂移 → 跳过，不清漂移
                continue
            task_id = _task_id_from_rel(rel)
            obj_ok, obj_msgs = _objectives_gate(task_id, os.path.join(KOS_WORK_DIR, task_id))
            for msg in obj_msgs:
                print(msg, file=sys.stderr if not obj_ok else sys.stdout)
            if not obj_ok:
                skipped_objectives.append(rel)
                continue
            acked[rel] = _ack_record(digest, legacy)
            newly.append(rel)
        if newly:
            save_ack_book(book)
    print(f"ACK_ALL count={len(newly)}")
    for rel in newly:
        print(f"  acked {rel}")
    if skipped_objectives:
        print(f"ACK_ALL skipped_objectives={len(skipped_objectives)}")
        for rel in skipped_objectives:
            print(f"  skipped (objectives) {rel}")
    if skipped_drift:
        print(f"  HASH-DRIFT skipped_drift={len(skipped_drift)} "
              f"（ack 后被修改，绝不静默重冻结；逐份 ack <report> --reack）")
        for rel in skipped_drift:
            print(f"  skipped {rel}")
    for rel in newly:
        autoreg_suggestions(os.path.join(KOS_WORK_DIR, rel), rel, enabled=suggest)
        # KOS-RECORDS-001：批量路径同样只对本次新销账逐份累计战绩（历史上
        # 已销账的报告不在批量路径回填，与 autoreg 同口径）。sha 取冻结记录，
        # status 重读首行（与收集循环同一词表）。
        _path = os.path.join(KOS_WORK_DIR, rel)
        _rec = book["acked"].get(rel)
        _sha = _rec.get("sha256", "") if isinstance(_rec, dict) else ""
        _status = report_status(_path)
        if _sha and _status is not None:
            record_ack(_path, rel, _status, _sha)
            lessons_ack(_path, rel, _status, _sha)
    _reconcile_after_ack()
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="PM one-shot return poll")
    parser.add_argument("--minutes", type=int, default=20, help="Lookback window in minutes (default: 20)")
    parser.add_argument("--target", type=int, default=4, help="Target parallel lines (default: 4)")
    parser.add_argument("--repo", default=DEFAULT_REPO, help="Repo root containing scripts/kos/check_report.py")
    parser.add_argument("--unacked", action="store_true",
                        help="全量终态未销账报告 backlog（不限时间窗，O130 §1.2）")
    parser.add_argument("--json", dest="as_json", action="store_true",
                        help="与 --unacked 组合输出机器可读 JSON")
    sub = parser.add_subparsers(dest="cmd")
    ack_p = sub.add_parser("ack", help="销账：一份终态报告 <report路径>，或 --all 全部（幂等，O130 §1.2 + 热修）")
    ack_p.add_argument("report", nargs="?", default=None, help="报告文件路径（与 --all 互斥）")
    ack_p.add_argument("--all", dest="ack_all", action="store_true",
                       help="一次性批量销账全部当前未阅终态报告")
    ack_p.add_argument("--reack", dest="reack", action="store_true",
                       help="KOS-FROZEN-HASH-GUARD-TOOLIZE-001：显式重冻结——仅当报告在 "
                            "ack 后被修改（HASH-DRIFT）且 PM 已授权该修正时使用，"
                            "用新哈希覆盖销账记录并清漂移标志；无此旗标遇漂移即拒绝")
    ack_p.add_argument("--no-lint-gate", dest="no_lint_gate", action="store_true",
                       help="KOS-ACK-LINT-GATE-001：跳过销账前的报告 lint 门禁"
                            "（仅 PM 在 grandfather/例外时使用）")
    ack_p.add_argument("--force-while-working", dest="force_while_working",
                       action="store_true",
                       help="KOS-ACK-WORKTREE-GUARD-001：强制跳过工作中 badge 守卫"
                            "（仅 PM 在已确认 badge 释放延迟时使用）")
    ack_p.add_argument("--no-suggest", dest="no_suggest", action="store_true",
                       help="KOS-SUGGEST-AUTOREG-001：销账后不自动登记该报告的"
                            "「观察与改进意见」（默认登记；失败绝不阻断销账）")
    drift_p = sub.add_parser("drift",
                             help="KOS-FROZEN-HASH-GUARD-TOOLIZE-001：只读列出全部冻结哈希"
                                  "漂移条目（旧/新 SHA）；--json 输出机器可读 JSON")
    drift_p.add_argument("--json", dest="as_json", action="store_true",
                         help="输出 {\"drift\":[…],\"count\":N} JSON")
    disk_p = sub.add_parser("disk",
                            help="KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001：只读输出当前可用 "
                                 "Gi 与活动档位（OK / LOW <20Gi / CRITICAL <15Gi）；"
                                 "--json 输出机器可读 JSON")
    disk_p.add_argument("--json", dest="as_json", action="store_true",
                        help="输出 {\"available_gi\":…,\"tier\":…,\"volume\":…} JSON")
    prop_p = sub.add_parser(
        "proposals",
        help="KOS-PROPOSAL-CROSSDAY-WATCH-001：只读列出全部开放（非终态）提案"
             "按 age 降序；终态永不浮出；零个开放提案打印 0、exit 0")
    prop_p.add_argument("--json", dest="as_json", action="store_true",
                        help="输出 {\"proposals\":[…],\"count\":N} JSON")
    badge_p = sub.add_parser(
        "badge",
        help="KOS-BADGE-NUDGE-TOOLIZE-001：只读列出当前 badge-late 发现"
             "（牌子工作中而任务已有终态报告）；--json 输出机器可读 JSON")
    badge_p.add_argument("--json", dest="as_json", action="store_true",
                         help="输出 {\"badge_late\":[…],\"count\":N} JSON")
    args = parser.parse_args()

    if args.cmd == "disk":
        return cmd_disk(args.as_json)
    if args.cmd == "proposals":
        return cmd_proposals(args.as_json)
    if args.cmd == "badge":
        return cmd_badge(args.as_json)

    if args.cmd == "ack":
        if args.ack_all and args.report:
            print("ERROR: ack 的 <report路径> 与 --all 互斥（二选一）", file=sys.stderr)
            return 2
        if args.reack and args.ack_all:
            print("ERROR: --reack 与 --all 互斥（重冻结须逐份显式授权）", file=sys.stderr)
            return 2
        return cmd_ack(args.report, ack_all=args.ack_all, reack=args.reack,
                       no_lint_gate=args.no_lint_gate,
                       force_while_working=args.force_while_working,
                       suggest=not args.no_suggest)
    if args.cmd == "drift":
        return cmd_drift(args.as_json)
    if args.unacked:
        return cmd_unacked(args.as_json)

    reports = find_recent_reports(args.minutes)
    print(f"=== 最近 {args.minutes} 分钟落盘报告 ({len(reports)} 份) ===")
    drift_by_rel = {e["rel"]: e for e in scan_drift()}
    check_script = os.path.join(args.repo, "scripts", "kos", "check_report.py")
    for mtime, rpt in reports:
        ts = time.strftime("%H:%M:%S", time.localtime(mtime))
        rel = os.path.relpath(rpt, KOS_WORK_DIR)
        status_line = "UNKNOWN"
        sha_line = ""
        sug_line = ""
        if os.path.isfile(check_script):
            proc = subprocess.run(
                [sys.executable, check_script, rpt],
                cwd=args.repo,
                capture_output=True,
                text=True,
            )
            for line in proc.stdout.splitlines():
                if line.startswith("STATUS:") and status_line == "UNKNOWN":
                    status_line = line
                elif line.startswith("REPORT SHA-256:") and not sha_line:
                    sha_line = line
                elif line.startswith("SUGGESTIONS:") and not sug_line:
                    sug_line = line
        drift_mark = " | HASH-DRIFT" if rel in drift_by_rel else ""
        print(f"- [{ts}] {rel} | {status_line} | {sha_line} | {sug_line}{drift_mark}")

    # KOS-SELF-UPGRADE-TRIGGER-001: early-upgrade escalation, at the top of the
    # pass so recurring friction is seen before anything else. Unlinked P0/P1 and
    # unlinked repeats (count >= 2) only; fully silent when nothing fires.
    # Read-only — no ledger write, no auto-link, no --unacked injection.
    for line in format_early_escalation_block(scan_early_escalations()):
        print(line)

    if drift_by_rel:
        print()
        print(f"=== HASH-DRIFT 冻结哈希漂移（{len(drift_by_rel)} 条，"
              f"已销账报告在 ack 后被修改——只检测，须 PM 授权后逐份 "
              f"ack <report> --reack 重冻结） ===")
        for e in drift_by_rel.values():
            disk = (e["sha256"][:12] + "…") if e["sha256"] else "<missing>"
            legacy_sfx = " legacy" if e["legacy"] else ""
            print(f"- {e['rel']} | ack={e['ack_sha256'][:12]}… | "
                  f"disk={disk}{legacy_sfx} | acked_at={e['acked_at']}")

    # KOS-BADGE-NUDGE-TOOLIZE-001: badge-late nudge on every scan. A single
    # reminder line per finding naming worker, finished task and the hand-back
    # phrase; empty board state stays fully silent. Read-only reminder —
    # never mutates the board, never releases anything.
    badge_findings = scan_badge_late()
    if badge_findings:
        print()
        print(f"=== {BADGE_LATE_STATUS} 终态未交牌（{len(badge_findings)} 条，"
              f"只读提醒，不自动释放） ===")
        for finding in badge_findings:
            print(format_badge_line(finding))

    # KOS-AUTO-RELEASE-TOOLIZE-001: gated auto hand-back on every scan. Only
    # fires when the opt-in threshold env is set AND the red-line self-identity
    # gate passes for a seat; every other badge-late seat stays reminder-only.
    # The --unacked alert channel stays fully read-only (alert, never action).
    auto_events = run_auto_release(badge_findings)
    if auto_release_minutes() > 0:
        for event in auto_events:
            print(format_auto_release_event(event))
        if auto_events:
            print(format_auto_release_summary(auto_events))

    # KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001: disk check on every scan.
    # Below 20Gi a DISK-LOW line (exact Gi) is appended; OK tier stays fully
    # silent. Probe failure is fail-visible (DISK-PROBE-FAILED), never a
    # fabricated reading, and never any cleanup action.
    try:
        probe = disk_probe()
    except (DiskProbeError, OSError, ValueError, KeyError) as exc:
        print()
        print(f"DISK-PROBE-FAILED: {exc}")
    else:
        tier, gi = disk_tier(probe["available_bytes"])
        if tier != "OK":
            print()
            print(f"DISK-LOW: 可用 {format_gi(gi)}（tier={tier}，"
                  f"volume={probe['volume']}；"
                  f"门槛 LOW<{DISK_LOW_GI:.0f}Gi / "
                  f"CRITICAL<{DISK_CRITICAL_GI:.0f}Gi，告警即止，不自动回收）")

    # KOS-PROPOSAL-CROSSDAY-WATCH-001 (+ KOS-INBOX-PROPOSAL-STALE-FIX-001: this
    # section is the only channel): cross-day stale open proposals on every
    # scan — open proposals never silently age out of the PM's attention.
    # Read-only; zero stale proposals stay fully silent.
    stale = scan_stale_proposals()
    if stale:
        print()
        print(f"=== {PROPOSAL_STALE_STATUS} 跨日开放提案（{len(stale)} 条，age≥1天，"
              f"只读告警，不改台账） ===")
        for proposal in stale:
            print(format_proposal_line(proposal))

    print()
    board_proc = subprocess.run(
        [sys.executable, BOARD_TOOL, "lines", "--target", str(args.target), "--no-reports"],
        capture_output=True,
        text=True,
    )
    print(board_proc.stdout.rstrip())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
