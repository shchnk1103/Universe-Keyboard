#!/usr/bin/env python3
"""Shared KOS O41 clause specifications (Single Source of Truth with docs/kos/pm-packet-clauses.md)."""
import re

REPORT_IDENTITY_RE = re.compile(
    r'^([A-Za-z][A-Za-z0-9_]*) \([A-Za-z][A-Za-z0-9 /_-]*\); '
    r'runtime identity: [A-Za-z][A-Za-z0-9 ._/-]*$'
)

THREE_LINE_FINAL_LABELS = ("结论：", "下一位交付：", "报告：")
LEGACY_ONE_SENTENCE_PATTERN = r"最终消息只写一句话"

# Transition-period pattern: accepts either the new three-line format
# (结论：/ 下一位交付：/ 报告：) or the legacy one-sentence clause.
FINAL_MESSAGE_TRANSITION_REGEX = (
    r"(?:结论：[\s\S]*?下一位交付：[\s\S]*?报告：|最终消息只写一句话)"
)

RELAY_SECTION_HEADING = "## 下一站接力（O41）"
UN_DISPATCHED_MARKER = "未派发"
PM_HANDOFF_ROLE = "Jack"

# KOS-PROPOSAL-HEADING-BILINGUAL-001-REV2 (centralised here on review): the
# suggestion-section heading vocabulary. ONE definition — every KOS tool that
# has to recognise a report's observations/suggestions section takes it from
# here instead of carrying its own literal.
#
# Index 0 is the Chinese form on purpose: it is the canonical label emitted
# downstream (kos-pm-poll's proposals ``section=`` field, and the R6 exemption
# label), so reordering this tuple is a contract change, not a cosmetic one.
#
# What is shared is the VOCABULARY, not the matching rule — the matchers
# genuinely differ and each one is deliberate:
#   * kos_handoff.has_suggest_section() — case-insensitive substring, anywhere
#     in the document. Errs open: a false positive costs one read-only
#     ``kos_suggest.py pending`` subprocess, a false negative silently drops
#     the unregistered-item warning the gate exists to preserve.
#   * kos_suggest.py:215, scripts/kos/kos-report-lint.py, kos/check_report.py
#     and tools/kos-report-lint.py — anchored heading-line matchers, Chinese
#     form only. Widening those is a separate change: they also delimit and
#     parse the section body.
SUGGEST_SECTION_HEADINGS = ("观察与改进意见", "Observations & Suggestions")
SUGGEST_SECTION_HEADING = SUGGEST_SECTION_HEADINGS[0]

# KOS-RELAY-L1-TOOLIZE-001 (R5, Human decision 2026-11-30 15:47): every
# terminal report (DONE/PASS/FAIL) must END with one machine-readable handoff
# tail note. `none` = chain ends, the report returns to PM as FINAL. Shared
# single source of truth between kos-report-lint.py (R5) and kos-relay.py
# (draft scans the same note).
#
# KOS-HYGIENE-POLISH-001 (2026-12-04): `code` joins the vocabulary. Before it,
# a design review that handed off to an Executor（代码） had to write `fix` and
# mean something else — the report said one thing and pointed at another, and
# no test noticed because the lint grammar was a second copy of this list.
# `code` = the next station is an Executor（代码） fix packet. `fix` stays
# accepted so historical reports keep linting.
NEXT_HANDOFF_PACKET_TYPES = ("quality-review", "publish", "fix", "code", "none")
# next_role may contain spaces（如 "Quality 部门"）——captured lazily up to the
# " ; packet_type=" separator; input must be a whitespace-free path token.
# KOS-RELAY-R5-POSITION-LINT-001: the dispatch template renders the tail as
# "… input=<path>+<sha256> (no spaces in path)" — the "(no spaces in path)"
# annotation is part of the template, so the optional suffix is tolerated
# (otherwise real reports like REL-105-D3B-HAPTIC-DIAG-FIX-001 parse as
# malformed and their chains are silently dropped).
#
# The alternation is built from the tuple above so the grammar cannot drift
# away from the vocabulary again.
_PACKET_TYPE_ALTERNATION = "|".join(NEXT_HANDOFF_PACKET_TYPES)
NEXT_HANDOFF_RE = re.compile(
    r"^NEXT-HANDOFF: next_role=(.+?) ; packet_type=(" + _PACKET_TYPE_ALTERNATION + r")"
    r" ; input=(\S+)\+([0-9a-f]{64})(?:\s+\(no spaces in path\))?\s*$")

# Specifications describe packet content; they do not certify execution or CI results.
COMMON_REQUIRED_CHECKS = frozenset({
    "classify-change", "lightweight-checks", "final-quality-gate",
    "GitGuardian Security Checks",
})
HEAVY_CHECKS = frozenset({
    "format-swift", "test-keyboardcore", "test-rimebridge",
    "test-app-keyboard", "test-rime-sync-keychain", "build-release",
})
CLASSIFICATION_REQUIRED_HEAVY = {
    "docs_only": frozenset(),
    "kos_tools_only": frozenset(),
    "keyboard_ui_only": frozenset({"format-swift", "test-app-keyboard", "build-release"}),
    "rimebridge_only": frozenset({"format-swift", "test-rimebridge", "test-app-keyboard", "build-release"}),
    "rimebridge_sync_only": frozenset({"format-swift", "test-rimebridge", "test-app-keyboard", "test-rime-sync-keychain", "build-release"}),
    "app_only": frozenset({"format-swift", "test-app-keyboard", "build-release"}),
    "app_sync_only": frozenset({"format-swift", "test-app-keyboard", "test-rime-sync-keychain", "build-release"}),
    "full": HEAVY_CHECKS,
}
CLASSIFICATION_ALLOWED_SKIPPED = {
    classification: HEAVY_CHECKS - required
    for classification, required in CLASSIFICATION_REQUIRED_HEAVY.items()
}

COMMON_PACKET_MARKERS = ("## 分类与检查结果（publish / land）",)
PUBLISH_PACKET_MARKERS = ("## 发布差异、manifest 与工具预检（publish）", "O21", "shasum -a 256 -c")
LAND_PACKET_MARKERS = ("## Wendy 合并与清理顺序（land）", "already_deleted_on_origin", "test -L")

CLAUSES_DOC_SYNC_MARKERS = (
    "结论：",
    "下一位交付：",
    "报告：",
    "## 唯一入口与条件接力（O41）",
    "CURRENT.json",
    "## 下一站接力（O41）",
    "--recover",
) + COMMON_PACKET_MARKERS + PUBLISH_PACKET_MARKERS + LAND_PACKET_MARKERS
