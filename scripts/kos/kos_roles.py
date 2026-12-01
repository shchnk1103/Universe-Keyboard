#!/usr/bin/env python3
"""KOS-ROLE-VOCAB-ONE-SOURCE-001: the single role vocabulary.

Problem (2026-12-01): the role string used when a dispatch block is generated
and the role string accepted when a report is linted came from different
places.  The roster spells ``Quality``; a worker wrote ``Quality 部门`` in
NEXT-HANDOFF and the English-only rule (R6) fired on it.  Elsewhere
``Executor（代码）部门`` failed to match a roster member at claim time with a
false "nobody is free" error.

This module is the ONE source of that vocabulary:

* it parses ``KOS-ROLES-001/roles/ROSTER.md`` into the canonical member-role
  vocabulary (the 角色 column of the member table), and
* it carries the explicit alias table (department-pool names, old duties such
  as ``publish`` / ``executor（文档）``) that maps those legacy spellings to
  canonical roles.

Consumers (``kos-block.sh``, ``kos-report-lint.py``, and the legacy pool
tables in ``kos_handoff.py`` / ``kos-board.py`` / ``kos_seat_guard.py``)
import it — none of them keeps its own role list.

Resolution never rewrites a caller's string.  ``resolve()`` returns the
mapping (canonical role + the quoted roster line); ``check_role()`` refuses
anything that is not a canonical role with a message that names the fix.
The CLI supports a warning-only mode (``KOS_ROLE_VOCAB_WARN=1``) by design,
but the default is to refuse.

Roster lookup order: explicit path > ``KOS_ROSTER`` > ``KOS_HOME`` >
``~/.kos-work/Universe-Keyboard`` (same order the other KOS tools use).
When no roster can be read (CI / single-file deployment), the shipped
fallback vocabulary below is used and no error is raised for that reason.
"""
from __future__ import annotations

import os
import re
import sys

DEFAULT_KOS_HOME = os.path.expanduser("~/.kos-work/Universe-Keyboard")
_ROSTER_REL = os.path.join("KOS-ROLES-001", "roles", "ROSTER.md")

# Fallback vocabulary, mirroring the roster's 角色 column.  Used only when the
# roster file cannot be read; this is the single place the vocabulary is
# enumerated in code.  Keep in sync with ROSTER.md when the roster changes.
FALLBACK_CANONICAL_ROLES = (
    "PM",
    "架构 / 设计",
    "Executor（代码）",
    "Executor（记录/文档）",
    "Preflight",
    "Quality",
)

# Department roots used by the report lint's R6 exemption.  The report body
# rule exempts fixed protocol vocabulary such as ``Quality 部门``; that
# vocabulary is built from these roots plus the canonical roles and the pool
# names found in the roster.
DEPARTMENT_ROOTS = (
    "Quality",
    "Executor",
    "Publish",
    "Preflight",
    r"架构\s*[／/]\s*设计",
    "文档",
    "代码",
)

# Explicit alias table (requirement 1): surface spelling -> canonical role.
# Every legacy/department spelling KOS historically accepted goes here.
ALIAS_PAIRS = (
    # Quality pool
    ("quality", "Quality"),
    ("quality reviewer", "Quality"),
    ("quality department", "Quality"),
    ("Quality 部门", "Quality"),
    ("质量", "Quality"),
    ("质检", "Quality"),
    # Preflight pool
    ("preflight", "Preflight"),
    ("precheck", "Preflight"),
    ("preflight department", "Preflight"),
    ("preflight reviewer", "Preflight"),
    ("Preflight 部门", "Preflight"),
    ("预检", "Preflight"),
    ("独立预检", "Preflight"),
    ("Preflight 独立预检", "Preflight"),
    # Executor (code) pool
    ("code", "Executor（代码）"),
    ("impl", "Executor（代码）"),
    ("executor（代码）", "Executor（代码）"),
    ("executor(代码)", "Executor（代码）"),
    ("Executor（代码）部门", "Executor（代码）"),
    # Renderer spelling used by hand-back lines (``交回：Lucy（Executor·代码）``).
    ("Executor·代码", "Executor（代码）"),
    ("代码", "Executor（代码）"),
    ("代码部门", "Executor（代码）"),
    # Executor (records/docs) pool; `publish` is the documented alias of it
    # (see KOS-POOL-ALIAS-RENAME-001).
    ("doc", "Executor（记录/文档）"),
    ("docs", "Executor（记录/文档）"),
    ("executor（文档）", "Executor（记录/文档）"),
    ("executor(文档)", "Executor（记录/文档）"),
    ("Executor（文档）", "Executor（记录/文档）"),
    ("Executor（文档）部门", "Executor（记录/文档）"),
    ("Executor·文档", "Executor（记录/文档）"),
    ("Executor（记录/文档）部门", "Executor（记录/文档）"),
    # The canonical spelling itself is listed so exact-alias lookups (pool
    # routing in kos_handoff) see it too, not only resolve().
    ("Executor（记录/文档）", "Executor（记录/文档）"),
    ("记录/文档", "Executor（记录/文档）"),
    ("文档", "Executor（记录/文档）"),
    ("文档部门", "Executor（记录/文档）"),
    ("merge", "Executor（记录/文档）"),
    ("release", "Executor（记录/文档）"),
    ("publish", "Executor（记录/文档）"),
    ("publish department", "Executor（记录/文档）"),
    ("Publish 部门", "Executor（记录/文档）"),
    ("发布", "Executor（记录/文档）"),
    # Architecture / design pool
    ("arch", "架构 / 设计"),
    ("architect", "架构 / 设计"),
    ("architecture", "架构 / 设计"),
    ("arch-review", "架构 / 设计"),
    ("architecture reviewer", "架构 / 设计"),
    ("架构", "架构 / 设计"),
    ("设计", "架构 / 设计"),
    ("架构/设计", "架构 / 设计"),
    ("架构 / 设计 部门", "架构 / 设计"),
    ("架构/设计部门", "架构 / 设计"),
    ("设计部门", "架构 / 设计"),
    ("独立architecture审查", "架构 / 设计"),
    # PM (hand-back target, never a dispatch pool)
    ("pm", "PM"),
    ("project manager", "PM"),
)


def _norm(text):
    """Normalisation used for lookups only: lower-case, whitespace removed,
    half-width parentheses unified to full-width (the roster's spelling)."""
    s = re.sub(r"\s+", "", (text or "").strip()).lower()
    return s.replace("(", "（").replace(")", "）")


def _build_alias_map():
    aliases = {}
    for surface, canonical in ALIAS_PAIRS:
        aliases[_norm(surface)] = canonical
        # The board/preflight tools look aliases up by a plain lower-case key;
        # expose that spelling too (harmless duplicate for space-free names).
        aliases.setdefault(surface.strip().lower(), canonical)
    return aliases


ALIASES = _build_alias_map()


def _pool_key(pool_name):
    """Map a role/pool spelling to the historical department-pool key.

    This reproduces the routing heuristics the legacy tools used (prefix /
    Chinese-morpheme matching) so importing the shared vocabulary does not
    change which pool a dispatch lands in.
    """
    norm = _norm(pool_name)
    if not norm:
        return None
    if norm.startswith(("preflight", "precheck")) or "预检" in norm:
        return "preflight"
    if norm.startswith("quality") or "质量" in norm or "质检" in norm:
        return "quality"
    if norm.startswith("publish") or "发布" in norm:
        return "publish"
    if "代码" in norm or norm.startswith(("code", "impl")):
        return "code"
    if "文档" in norm or norm.startswith(("doc", "docs", "merge", "release")):
        return "doc"
    if norm.startswith(("arch", "design")) or "架构" in norm or "设计" in norm:
        return "arch"
    return None


def pool_key(text):
    """Public pool-key resolver (replaces kos_handoff._pool_key and
    kos_seat_guard.resolve_pool_key copies)."""
    return _pool_key(text)


def alias_pool_key(text):
    """Pool key for an exact alias spelling, or None.

    kos_handoff.canonical_department_role() maps old aliases by exact lookup
    (unlike its prefix-based _pool_key), so it needs that narrower contract.
    """
    norm = _norm(text)
    if norm not in ALIASES:
        return None
    key = _pool_key(text)
    return key if key else _pool_key(ALIASES[norm])


# Exported compatibility view for kos-board.ROLE_ALIASES / kos-seat-preflight
# (alias -> canonical member role).  Keyed both normalised and raw-lower.
ROLE_ALIASES = dict(ALIASES)


class RoleError(ValueError):
    """A role string that is not the roster's canonical form.

    ``str(exc)`` is the user-facing fix message: it names the canonical form,
    quotes the roster line when one exists, and lists valid roles for unknown
    input.
    """

    def __init__(self, text, canonical=None, roster_line=None, valid=(), roster_path=None):
        self.text = text
        self.canonical = canonical
        self.roster_line = roster_line
        self.valid = tuple(valid)
        self.roster_path = roster_path
        super().__init__(self._message())

    def _message(self):
        shown = (self.text or "").strip()
        if self.canonical:
            msg = ("角色「%s」不是名册正名（别名/部门池名/人名）；正名是「%s」。"
                   "请改写为「%s」。" % (shown, self.canonical, self.canonical))
            if self.roster_line:
                msg += "（名册行：%s）" % self.roster_line.strip()
            return msg
        valid = "、".join(self.valid) if self.valid else "（名册不可读）"
        msg = "未知角色「%s」：合法角色为 %s" % (shown, valid)
        if self.roster_path:
            msg += "（名册：%s）" % self.roster_path
        return msg


class Resolution(object):
    """What a role string resolves to, with the evidence used.

    ``via`` is one of ``canonical`` / ``alias`` / ``member`` / ``composite``.
    """

    __slots__ = ("text", "canonical", "via", "roster_line")

    def __init__(self, text, canonical, via, roster_line=None):
        self.text = text
        self.canonical = canonical
        self.via = via
        self.roster_line = roster_line

    def __repr__(self):  # pragma: no cover - debugging aid
        return "Resolution(%r -> %r, via=%s)" % (self.text, self.canonical, self.via)


class Roster(object):
    """Parsed ROSTER.md: member table + department-pool table."""

    def __init__(self, path, members, pools):
        self.path = path
        self.members = members  # list of (name, role, raw_line)
        self.pools = pools      # list of (pool_name, [member names], raw_line)

    @property
    def canonical_roles(self):
        seen = []
        for _name, role, _line in self.members:
            if role and role not in seen:
                seen.append(role)
        return tuple(seen) or FALLBACK_CANONICAL_ROLES

    def member_line(self, name):
        for member, _role, line in self.members:
            if _norm(member) == _norm(name):
                return line
        return None

    def member_role(self, name):
        for member, role, _line in self.members:
            if _norm(member) == _norm(name):
                return role
        return None

    def pool_line(self, pool_name):
        for pool, _members, line in self.pools:
            if _norm(pool) == _norm(pool_name):
                return line
        return None

    def line_for_role(self, role):
        """First roster line evidencing *role* (pool row preferred)."""
        for pool, _members, line in self.pools:
            if _pool_key(pool) == _pool_key(role):
                return line
        for _name, member_role, line in self.members:
            if _norm(member_role) == _norm(role):
                return line
        return None


def roster_path(path=None):
    """Resolve the ROSTER.md path (explicit > KOS_ROSTER > KOS_HOME > home)."""
    if path:
        return str(path)
    env = os.environ.get("KOS_ROSTER")
    if env:
        return env
    home = os.environ.get("KOS_HOME")
    if home:
        return os.path.join(home, _ROSTER_REL)
    return os.path.join(DEFAULT_KOS_HOME, _ROSTER_REL)


def _cells(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def load_roster(path=None):
    """Parse ROSTER.md; return None when it is absent or unparsable.

    Missing roster is an environment fact (CI, single-file deployment), not a
    vocabulary error: callers fall back to FALLBACK_CANONICAL_ROLES.
    """
    resolved = roster_path(path)
    if not os.path.isfile(resolved):
        return None
    members, pools = [], []
    in_pools = False
    try:
        with open(resolved, encoding="utf-8") as fh:
            for line in fh:
                if not line.lstrip().startswith("|"):
                    in_pools = False
                    continue
                cells = _cells(line)
                if not cells or set(cells[0]) <= set("-: "):
                    continue
                if cells[0] == "名字":
                    continue
                if cells[0] == "部门池":
                    in_pools = True
                    continue
                if in_pools and len(cells) >= 2:
                    names = [n.strip() for n in re.split(r"[、,，/]", cells[1]) if n.strip()]
                    pools.append((cells[0], names, line.rstrip("\n")))
                elif len(cells) >= 2 and cells[1]:
                    members.append((cells[0], cells[1], line.rstrip("\n")))
    except OSError:
        return None
    if not members:
        return None
    return Roster(resolved, members, pools)


def _canonical_set(roster):
    return roster.canonical_roles if roster else FALLBACK_CANONICAL_ROLES


def _find_canonical(norm, roster):
    for role in _canonical_set(roster):
        if _norm(role) == norm:
            return role
    return None


def resolve(text, roster=None):
    """Resolve *text* to a canonical role; raise RoleError when unknown.

    Aliases and person names resolve (``via`` says which); callers decide
    which ``via`` values they accept via ``check_role``.
    """
    if roster is None:
        roster = load_roster()
    shown = (text or "").strip()
    norm = _norm(shown)
    canonical_roles = _canonical_set(roster)
    if not norm:
        raise RoleError(shown, valid=canonical_roles,
                        roster_path=roster.path if roster else None)

    role = _find_canonical(norm, roster)
    if role:
        line = roster.line_for_role(role) if roster else None
        return Resolution(shown, role, "canonical", line)

    if norm in ALIASES:
        role = ALIASES[norm]
        line = None
        if roster:
            line = roster.pool_line(shown) or roster.line_for_role(role)
        return Resolution(shown, role, "alias", line)

    if roster:
        role = roster.member_role(shown)
        if role:
            return Resolution(shown, role, "member", roster.member_line(shown))

        # Composite "Name（Duty）" — the name is ignored, the duty decides
        # (same rule the O207 dispatch renderer used).
        if shown.endswith(("）", ")")) and ("（" in shown or "(" in shown):
            open_idx = min(i for i in (shown.find("（"), shown.find("(")) if i != -1)
            name_part = shown[:open_idx].strip()
            inner = shown[open_idx + 1:-1].strip()
            member_role = roster.member_role(name_part) if name_part else None
            try:
                inner_res = resolve(inner, roster)
            except RoleError:
                inner_res = None
            if inner_res is not None and (not name_part or member_role):
                return Resolution(shown, inner_res.canonical, "composite",
                                  inner_res.roster_line)

    raise RoleError(shown, valid=canonical_roles,
                    roster_path=roster.path if roster else None)


def check_role(text, roster=None, allow_member=False):
    """Return the canonical role, or raise RoleError with the fix message.

    Accepted (in this slot): the canonical spelling, a roster member's own name
    (``Lucy``, ``Cole``, ``Quinn`` — the badge holder, the historical
    ``--role <name>`` usage) and the ``Name（Duty）`` composite.

    Refused: an ALIAS — department-pool names and historical duty names
    (``Quality 部门``, ``Executor（代码）部门``, ``publish``).  That refusal is the
    whole point of this module: the pool-name spelling is what failed to match
    a roster member at claim time and what the English-only lint read as a
    Chinese leak.  The caller's string is never rewritten.

    Unverifiable: without a roster (CI, single-file deployments) member names
    cannot be recognised, so an unknown string is let through rather than
    refused — the fallback refuses only what it knows is wrong (the aliases).

    ``allow_member`` is kept for call-site compatibility and is now a no-op:
    a person name is accepted whether or not the caller asks for it.
    """
    roster = roster if roster is not None else load_roster()
    try:
        res = resolve(text, roster)
    except RoleError:
        if roster is None:
            # No roster → membership unverifiable; refuse only known-bad text.
            if ALIASES.get(_norm(text)):
                raise
            return (text or "").strip()
        raise
    if res.via == "alias":
        raise RoleError(text, res.canonical, res.roster_line,
                        valid=_canonical_set(roster),
                        roster_path=roster.path if roster else None)
    return res.canonical


def is_known_role_text(text, roster=None):
    """True when *text* is canonical, an alias, a member name or a composite."""
    try:
        resolve(text, roster)
        return True
    except RoleError:
        return False


def department_name_pattern(roster=None):
    """Regex matching the fixed department vocabulary R6 exempts.

    Built from the shared vocabulary (department roots + canonical roles +
    roster pool names), never from a second literal list in the lint.
    """
    if roster is None:
        roster = load_roster()
    alternatives = []
    for root in DEPARTMENT_ROOTS:
        # ``Quality（独立质检）部门`` and the bare ``Quality 部门`` spelling.
        alternatives.append(root + r"[（(][^\n（）()]*[)）]\s*部门")
        alternatives.append(root + r"\s*部门")
    for role in _canonical_set(roster):
        alternatives.append(re.escape(role) + r"\s*部门")
    if roster:
        for pool, _members, _line in roster.pools:
            alternatives.append(re.escape(pool))
    # Longest first so ``Executor（代码）部门`` wins over ``Executor``.
    alternatives.sort(key=len, reverse=True)
    return re.compile("|".join(alternatives))


def main(argv):
    """CLI: ``validate <role>`` (exit 0 canonical / 2 refused), ``resolve``,
    ``list``, ``pattern``.  ``KOS_ROLE_VOCAB_WARN=1`` turns refusal into a
    warning (exit 0) — never a rewrite."""
    args = list(argv[1:])
    if not args or args[0] in ("-h", "--help"):
        print(__doc__.strip().splitlines()[0])
        print("usage: kos_roles.py validate <role> | resolve <role> | list | pattern")
        return 0
    cmd = args.pop(0)
    roster = load_roster()
    if cmd == "list":
        for role in _canonical_set(roster):
            print(role)
        return 0
    if cmd == "pattern":
        print(department_name_pattern(roster).pattern)
        return 0
    if cmd not in ("validate", "resolve"):
        print("unknown command: %s" % cmd, file=sys.stderr)
        return 2
    text = " ".join(tok for tok in args if not tok.startswith("--"))
    # Accepted in the role slot: a canonical role, a roster member's own name
    # (``--role Cole``, the historical usage) or ``Name（Role）``.  Refused: a
    # department-pool / duty alias (``Quality 部门``, ``Executor（代码）部门``) —
    # that drift class broke seat matching.  ``--allow-member`` is still parsed
    # so existing callers keep working; it no longer changes the verdict.
    allow_member = "--allow-member" in args
    if cmd == "resolve":
        try:
            res = resolve(text, roster)
        except RoleError as exc:
            print(str(exc), file=sys.stderr)
            return 2
        print("%s\t%s\t%s" % (res.canonical, res.via, res.roster_line or ""))
        return 0
    try:
        check_role(text, roster, allow_member=allow_member)
    except RoleError as exc:
        if os.environ.get("KOS_ROLE_VOCAB_WARN") == "1":
            print("WARN: %s" % exc, file=sys.stderr)
            return 0
        print(str(exc), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
