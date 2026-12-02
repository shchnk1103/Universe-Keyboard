#!/usr/bin/env python3
"""KOS-REVIEW-FOCUS-HEADER-TOLERANCE-001: shared review-focus parser.

The handoff parser and package lint previously maintained separate expressions
that recognized only the Chinese heading. This shared parser keeps them aligned
for Chinese, English, and bilingual headings.

Supported headings end in a colon and precede an indented body. Bold markup,
list prefixes, mixed languages and full-width colons are allowed:
  - **复核重点**： / **Review Focus**:
  - **复核重点 / Review Focus**：
  - 复核重点： / - Review Focus:

Unindented lists, incidental mentions, missing sections, empty bodies, and
headings without a colon are rejected.
"""
from __future__ import annotations

import re

# A heading accepts optional bold markup and a list prefix; the body is indented.
_REVIEW_FOCUS_RE = re.compile(
    r"^[ \t]*(?:[-*][ \t]+)?(?:\*\*)?"
    r"[^*\n]*(?:Review Focus|复核重点)[^*\n]*?"
    r"(?:\*\*)?"
    r"[ \t]*[：:][ \t]*\n"
    r"(?:[ \t]*\n)*"
    r"((?:[ \t]{2,}[^\n]*(?:\n|$))"
    r"(?:(?:[ \t]*\n)*[ \t]{2,}[^\n]*(?:\n|$))*)",
    re.MULTILINE | re.IGNORECASE,
)

# Detect mentions separately so lint can report malformed sections.
_KEYWORD_RE = re.compile(r"复核重点|Review Focus", re.IGNORECASE)


def parse_review_focus(packet_text: str) -> str | None:
    """Return the shared review-focus section body, or None if it is invalid."""
    m = _REVIEW_FOCUS_RE.search(packet_text)
    if not m:
        return None
    body = m.group(1).rstrip("\n")
    # Indented blank lines alone do not constitute a body.
    if not body.strip():
        return None
    return body


def _contains_review_focus_keyword(text: str) -> bool:
    """Detect mentions so E10 does not reject packets with no such section."""
    return bool(_KEYWORD_RE.search(text))
