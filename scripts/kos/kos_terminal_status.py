#!/usr/bin/env python3
"""KOS terminal-status vocabulary — the single authoritative source.

KOS-TERMINAL-STATUS-VOCAB-UNIFY-001.

Six KOS tools each hard-coded their own list of terminal-status words, and
the lists drifted:

- kos-pm-poll.py      8 tokens (the reference list)
- kos-board.py        2 tokens in one place, 7 in another
- kos-seat-preflight.py  7 tokens
- kos_watch.py        6 tokens
- kos-report-lint.py  9 tokens + 2 lint-only extras

The drift had a real cost: a report whose first line was ``WAITING_CI`` was
terminal for the poll tool but unknown to the board tool, so the queue slot
was never released and the worker looked like they were still busy.

This module owns the vocabulary. Every consumer imports from here instead of
repeating the list, so the lists cannot drift apart again.

Two classification helpers are provided:

``is_terminal_first_line(first_line)``
    Full classification — returns ``(status_token, legacy)``. ``legacy`` is
    True when the line carried a trailing explanation rather than being the
    bare token.

``has_terminal_head(first_line)``
    Convenience for the board / seat-preflight / watch tools: True when the
    first whitespace-separated token of the line is a terminal status.

Legacy-suffix tolerance
------------------------
``DONE — <说明>`` is accepted as a terminal line carrying the ``DONE``
status, with ``legacy=True``. The token must be followed by a separator
character (not alphanumeric/underscore), so look-alikes such as ``DONEISH``
and ``FAILed`` are never mistaken for terminal lines.

CJK-prefixed terminal lines (option A)
---------------------------------------
Human decision (2026-11-30, PM supplement): a first line such as
``终态 PASS — 已按冻结输入完成…`` MUST be recognized as terminal. The live
``kos-pm-poll.py ack`` rejected it with "not a terminal-state report",
because the CJK prefix hid the status token and the report could never be
written off.

The tolerance is a RESTRICTED prefix whitelist: only the fixed protocol
prefixes in ``CJK_TERMINAL_PREFIXES`` are accepted, and the prefix must be
followed by a real terminal token. ``终态 IN-PROGRESS`` stays non-terminal,
and free prose such as ``这个报告 PASS`` is not accepted either.

The alternative (option B — reject with an actionable hint naming the bare
token) is kept for anything outside the whitelist; see
``non_terminal_hint()``.
"""
from __future__ import annotations

# The authoritative terminal-status vocabulary: 8 tokens.
#
# A report whose first line starts with one of these is a terminal report.
# Order is irrelevant for membership tests but kept stable for readability.
TERMINAL_STATUSES = (
    "CHANGES_REQUESTED",
    "WAITING_CI",
    "DONE",
    "PASS",
    "FAIL",
    "STOPPED",
    "BLOCKED",
    "PARTIAL",
)

# Legacy-suffixed first lines: a bare token followed by a separator and an
# explanation (``DONE — <说明>``) is still terminal, flagged as legacy.
#
# WAITING_CI / BLOCKED / PARTIAL deliberately stay bare-line-only: they were
# added later and never shipped with the suffix-tolerant behaviour.
LEGACY_TERMINAL_PREFIXES = (
    "DONE",
    "STOPPED",
    "PASS",
    "FAIL",
    "CHANGES_REQUESTED",
)

# CJK protocol prefixes accepted in front of a terminal token (option A).
#
# This is a CLOSED list of fixed protocol prefixes the KOS toolchain itself
# emits — not a general "any prefix works" rule. A prefix not listed here
# leaves the line non-terminal.
CJK_TERMINAL_PREFIXES = (
    "终态",       # terminal state
    "终態",       # traditional variant
    "状态",       # status
    "狀態",       # traditional variant
)

# --- embedded fallback ---------------------------------------------------
#
# Some KOS tools are deployed as a single file: the live tools/ directory
# mirrors scripts/kos/, but sandbox tests (and any deployment that copies
# one tool at a time) may run kos-board.py without its sibling module.
#
# Rather than crashing, the consumer falls back to the values embedded here.
# They are a COPY of the constants above, kept in sync by
# scripts/kos/tests/test_terminal_status_vocab_001.py, which asserts the
# fallback and the module agree. The fallback is deliberately the same
# vocabulary — a degraded load must never silently narrow or widen the
# terminal set, because that is exactly the drift this package removes.
FALLBACK_TERMINAL_STATUSES = TERMINAL_STATUSES
FALLBACK_LEGACY_TERMINAL_PREFIXES = LEGACY_TERMINAL_PREFIXES
FALLBACK_CJK_TERMINAL_PREFIXES = CJK_TERMINAL_PREFIXES


def _is_separator(ch: str) -> bool:
    """True when *ch* separates a status token from trailing text.

    Alphanumerics and underscore are NOT separators, so ``DONEISH`` does not
    split into ``DONE`` + ``ISH``.
    """
    return not (ch.isalnum() or ch == "_")


def is_terminal_first_line(first: str) -> tuple[str | None, bool]:
    """Classify a report's first line into (status token, legacy flag).

    Returns:
        - ``(token, False)`` — the line is exactly a terminal token.
        - ``(token, True)`` — the line is a terminal token followed by a
          separator and trailing text (``DONE — 说明``), or a whitelisted
          CJK protocol prefix followed by such a token
          (``终态 PASS — 说明``).
        - ``(None, False)`` — not a terminal line (IN-PROGRESS, unknown,
          empty, or a look-alike such as ``DONEISH``).
    """
    if not first:
        return None, False
    first = first.strip()
    if first in TERMINAL_STATUSES:
        return first, False

    # Option A: restricted CJK protocol prefix in front of the token.
    for prefix in CJK_TERMINAL_PREFIXES:
        if not first.startswith(prefix):
            continue
        after_prefix = first[len(prefix):]
        # The prefix and the token must be separated. "终态PASS" is not a
        # protocol form — it fuses the prefix onto the token — so it stays
        # non-terminal. (The legacy branch below has the same rule via
        # _is_separator; the CJK branch needed the same boundary.)
        if not after_prefix or not _is_separator(after_prefix[0]):
            continue
        rest = after_prefix.lstrip()
        if not rest:
            continue
        for token in TERMINAL_STATUSES:
            if rest.startswith(token):
                tail = rest[len(token):]
                # The token must end the line or be followed by a separator;
                # "终态 DONEISH" must not classify as DONE.
                if not tail or _is_separator(tail[0]):
                    return token, True
        # A CJK-prefixed line whose token is not terminal (e.g.
        # "终态 IN-PROGRESS") stays non-terminal — do not fall through to
        # the legacy-suffix scan, which would wrongly accept the prefix's
        # own text.
        return None, False

    # Legacy suffix tolerance: token + separator + trailing text.
    for token in LEGACY_TERMINAL_PREFIXES:
        if first.startswith(token):
            rest = first[len(token):]
            if rest and _is_separator(rest[0]):
                return token, True
            break  # no separator (e.g. DONEISH) -> not terminal
    return None, False


def has_terminal_head(first: str) -> bool:
    """True when the first whitespace-separated token of *first* is terminal.

    Used by the board / seat-preflight / watch tools, which read a report's
    first line and look at its head token only.
    """
    if not first:
        return False
    head = first.strip().split()[:1]
    return bool(head) and head[0] in TERMINAL_STATUSES


def non_terminal_hint(first: str) -> str:
    """Actionable message for a first line that is not terminal.

    Option B of the CJK-prefix decision: when a line carries a terminal
    token but is not recognized (for example because it uses an unlisted
    prefix), say exactly how to fix it.

    The hint must only ever name a form the classifier ACCEPTS. WAITING_CI,
    BLOCKED and PARTIAL are bare-line-only (they are not in
    LEGACY_TERMINAL_PREFIXES), so for those the hint names the bare token
    and nothing else — suggesting ``WAITING_CI — 说明`` would recommend a
    form that is still rejected.
    """
    stripped = (first or "").strip()
    if not stripped:
        return ("报告首行为空：首行必须是裸状态词之一（"
                + "/".join(TERMINAL_STATUSES) + "），例如 `DONE`。")
    for token in TERMINAL_STATUSES:
        if token in stripped:
            if token in LEGACY_TERMINAL_PREFIXES:
                # This token tolerates a trailing explanation.
                return (f"首行含状态词 `{token}` 但未被识别为终态："
                        f"请把状态词放到行首并去掉中文前缀，"
                        f"写成裸状态词 `{token}`（或 `{token} — 说明`）。")
            # Bare-line-only token: never suggest a suffix form.
            return (f"首行含状态词 `{token}` 但未被识别为终态："
                    f"请把状态词放到行首并去掉中文前缀，"
                    f"写成裸状态词 `{token}`。")
    return ("首行不是终态状态词：必须以裸状态词开头（"
            + "/".join(TERMINAL_STATUSES) + "），例如 `DONE`。")
