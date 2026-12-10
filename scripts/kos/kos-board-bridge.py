#!/usr/bin/env python3
"""KOS-BOARD-BRIDGE-001: thin, idempotent bridge between alma board cards
and KOS badges (kos-board.py).

KOS stays the single source of truth for badges.  The bridge only observes
an alma board and translates three directions, never inventing state:

  1. Card in `doing` with card-body metadata (`task-id:` + `role:`, optional
     `assignee:`) -> `kos-board.py claim --role <role> --task <task-id>
     --name <real name>` where <real name> is resolved from the KOS roster
     (never claimed on another person's behalf: the --name value MUST come
     from the roster mapping, and only an idle roster member of that role is
     selected unless `assignee:` names one).
  2. Card in `done` -> if that task still holds a `工作中` badge, release it
     with `kos-board.py set <name> idle <task-id>`.
  3. Reverse: a KOS badge running `task T` (claim= recorded) whose matching
     card is still in `todo` or `review` -> move that card to `doing`.

Fail-closed: any claim failure (non-zero exit from kos-board.py) aborts the
run with a non-zero exit code and the underlying reason printed verbatim.
Repeated reconcile runs are safe: an ALREADY_ACTIVE claim result is treated
as in-sync, not an error.

Dry-run by default: without `--apply` nothing is written anywhere (no claim,
no badge release, no card move); the plan is printed instead.

No alma board (or unreachable alma CLI) is a safe no-op: exit 0, nothing
done.  Requires python3.9+ standard library only.
"""

import argparse
import json
import os
import re
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))

# Columns of a KOS BOARD.md row: [名字, 牌子, 任务, 更新时间, 备注].
COL_NAME, COL_BADGE, COL_TASK, COL_TS, COL_NOTE = range(5)
RUNNING_BADGE = "工作中"

# Card-body metadata lines (leading whitespace tolerated, value optional-
# stripped): task-id: TASK-X / role: code / assignee: Cole
META_TASK_RE = re.compile(r"^\s*task-id:\s*(\S.*?)\s*$", re.M)
META_ROLE_RE = re.compile(r"^\s*role:\s*(\S.*?)\s*$", re.M)
META_ASSIGNEE_RE = re.compile(r"^\s*assignee:\s*(\S.*?)\s*$", re.M)

ROLE_ALIASES = {
    "code": "Executor（代码）",
    "impl": "Executor（代码）",
    "doc": "Executor（记录/文档）",
    "merge": "Executor（记录/文档）",
    "preflight": "Preflight",
    "quality": "Quality",
    "arch": "架构 / 设计",
}


def fail(msg):
    """Fail-closed: print the reason and abort with a non-zero exit."""
    print("kos-board-bridge: FAIL: %s" % msg, file=sys.stderr)
    sys.exit(4)


# ---------------------------------------------------------------- alma board

def alma_json(argv_tail):
    """Run `alma board show <name> --json`-style command, return parsed JSON.

    Returns None when the board/tool is unavailable (safe no-op contract).
    """
    try:
        proc = subprocess.run(
            ["alma"] + argv_tail, capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as exc:
        print("kos-board-bridge: alma CLI unavailable (%s); nothing to do"
              % exc, file=sys.stderr)
        return None
    if proc.returncode != 0:
        # e.g. no such board yet -> nothing to reconcile.
        print("kos-board-bridge: alma board read failed (exit %d): %s"
              % (proc.returncode, (proc.stderr or "").strip()), file=sys.stderr)
        return None
    try:
        return json.loads(proc.stdout)
    except ValueError as exc:
        fail("alma board output is not JSON: %s" % exc)


def board_cards(board):
    data = alma_json(["board", "show", board, "--json"])
    if data is None:
        return None
    cards = data.get("cards") if isinstance(data, dict) else None
    if cards is None:
        fail("alma board JSON has no 'cards' field")
    return cards


def move_card(board, card_id, column):
    proc = subprocess.run(
        ["alma", "board", "move", card_id, column],
        capture_output=True, text=True, timeout=30)
    if proc.returncode != 0:
        fail("alma board move %s -> %s failed (exit %d): %s"
             % (card_id, column, proc.returncode, (proc.stderr or "").strip()))
    print("MOVED: card %s -> %s" % (card_id, column))


# ------------------------------------------------------------------- KOS side

def kos_board_tool():
    """Path to the kos-board.py implementation: live copy if present, else
    the sibling repo script (single-file deploy / tests without a live tree)."""
    home = os.environ.get("KOS_HOME") or os.path.expanduser(
        "~/.kos-work/Universe-Keyboard")
    live = os.path.join(home, "tools", "kos-board.py")
    if os.path.isfile(live):
        return live
    return os.path.join(SCRIPT_DIR, "kos-board.py")


def parse_board_rows(path):
    """Parse BOARD.md rows into {name: [name, badge, task, ts, note]}.

    Mirrors kos-board.py load() semantics (>=5 cells, header/--- skipped).
    """
    rows = {}
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        return rows
    for line in text.splitlines():
        s = line.strip()
        if not (s.startswith("|") and s.endswith("|")):
            continue
        cells = [c.strip() for c in s.strip("|").split("|")]
        if len(cells) < 5 or cells[0] in ("名字", "---") or set(cells[0]) <= {"-"}:
            continue
        rows[cells[0]] = cells
    return rows


def roster_mapping():
    """{lower name: (real name, role)} from the KOS roster, header skipped.

    A card claiming on behalf of a name NOT in this mapping is refused
    (never claim another person's seat / a non-roster identity).
    """
    home = os.environ.get("KOS_HOME") or os.path.expanduser(
        "~/.kos-work/Universe-Keyboard")
    path = os.path.join(home, "KOS-ROLES-001", "roles", "ROSTER.md")
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        fail("roster not found: %s" % path)
    mapping = {}
    for line in text.splitlines():
        s = line.strip()
        if not (s.startswith("|") and s.endswith("|")):
            continue
        cells = [c.strip() for c in s.strip("|").split("|")]
        if len(cells) < 2 or cells[0] in ("名字",) or set(cells[0]) <= {"-"}:
            continue
        mapping[cells[0].lower()] = (cells[0], cells[1])
    return mapping


def run_kos_board(args, allow_fail=True):
    """Run kos-board.py; return (returncode, stdout, stderr)."""
    proc = subprocess.run(
        [sys.executable, "-B", kos_board_tool()] + args,
        capture_output=True, text=True, timeout=60)
    return proc.returncode, proc.stdout, proc.stderr


def resolve_claim_target(task, role_raw, assignee, rows, roster):
    """Pick the roster member to claim for `task`; refuse with a reason when
    no honest target exists (never guesses, never claims a busy seat)."""
    role = ROLE_ALIASES.get(role_raw.lower(), role_raw)
    if assignee:
        entry = roster.get(assignee.lower())
        if entry is None:
            return None, "assignee %r is not in the roster" % assignee
        name, member_role = entry
        if member_role != role:
            return None, ("assignee %r holds role %r, card says %r"
                          % (assignee, member_role, role))
        return name, None
    # No assignee: choose an idle member of that role (roster order).
    for low, (name, member_role) in roster.items():
        if member_role != role:
            continue
        cell = rows.get(name, [name, "空闲", "", "", ""])
        if cell[COL_BADGE] == "空闲":
            return name, None
    return None, "no idle roster member with role %r for task %r" % (role, task)


# ---------------------------------------------------------------- reconcile

def reconcile(cards, rows, roster, apply, board):
    """One idempotent reconcile pass; returns process exit code."""
    exit_code = 0
    planned = []  # (description, callable) executed only with --apply

    def claim(card_id, task, role_raw, assignee):
        name, reason = resolve_claim_target(task, role_raw, assignee, rows,
                                            roster)
        if reason:
            fail("card %s (task %s): %s" % (card_id, task, reason))

        rc, out, err = run_kos_board(
            ["claim", "--role", role_raw, "--task", task, "--name", name])
        if rc == 0:
            print("CLAIMED: %s -> %s (task %s, card %s)" % (name, task, task,
                                                            card_id))
            return 0
        combined = (out or "") + (err or "")
        if "ALREADY_ACTIVE" in combined:
            # Already running under someone's badge: in-sync, not an error.
            print("IN-SYNC: task %s already active (%s); card %s left as-is"
                  % (task, combined.strip(), card_id))
            return 0
        # Any other failure is fail-closed with the underlying reason.
        print(combined.strip(), file=sys.stderr)
        fail("claim for card %s (task %s, name %s) failed with exit %d"
             % (card_id, task, name, rc))

    def release(name, task):
        rc, out, err = run_kos_board(["set", name, "idle", task])
        if rc != 0:
            print(((out or "") + (err or "")).strip(), file=sys.stderr)
            fail("set %s idle for task %s failed with exit %d"
                 % (name, task, rc))
        print("RELEASED: %s (task %s)" % (name, task))

    # ---- direction 1 & 2: card-driven ----
    for c in cards:
        cid = c.get("id") or "?"
        column = c.get("column") or ""
        body = c.get("body") or ""
        task_m = META_TASK_RE.search(body)
        if not task_m:
            if column in ("doing", "done"):
                print("SKIP: card %s (%s) has no task-id metadata"
                      % (cid, column))
            continue
        task = task_m.group(1)
        role_m = META_ROLE_RE.search(body)
        assignee_m = META_ASSIGNEE_RE.search(body)
        role_raw = role_m.group(1) if role_m else ""

        if column == "doing":
            planned.append(("claim %s for task %s (card %s)"
                            % (resolve_target_label(role_raw, assignee_m, roster, rows, task),
                               task, cid),
                            lambda cid=cid, task=task, role_raw=role_raw,
                            assignee=(assignee_m.group(1) if assignee_m else None):
                            claim(cid, task, role_raw, assignee)))
        elif column == "done":
            holder = badge_holder(rows, task)
            if holder:
                planned.append(("release %s from task %s (card %s done)"
                                % (holder, task, cid),
                                lambda name=holder, task=task: release(name, task)))

    # ---- direction 3: KOS badge -> card move ----
    cards_by_task = {}
    for c in cards:
        m = META_TASK_RE.search(c.get("body") or "")
        if m:
            cards_by_task.setdefault(m.group(1), c)
    for name, cells in rows.items():
        if cells[COL_BADGE] != RUNNING_BADGE:
            continue
        if "claim=" not in cells[COL_NOTE]:
            continue
        task = cells[COL_TASK]
        c = cards_by_task.get(task)
        if c is None:
            continue
        if c.get("column") in ("todo", "review"):
            planned.append(("move card %s (task %s) to doing (badge %s)"
                            % (c.get("id"), task, name),
                            lambda cid=c.get("id"): move_card(board, cid,
                                                              "doing")))

    # ---- report + execute ----
    if not planned:
        print("kos-board-bridge: nothing to do (board %s)" % board)
        return 0
    for desc, action in planned:
        print("PLAN: %s" % desc)
    if not apply:
        print("kos-board-bridge: dry-run (%d action(s)); re-run with --apply "
              "to execute" % len(planned))
        return 0
    for desc, action in planned:
        action()
    return exit_code


def resolve_target_label(role_raw, assignee_m, roster, rows, task):
    """Best-effort human label for the dry-run plan line (never fails)."""
    assignee = assignee_m.group(1) if assignee_m else None
    name, reason = resolve_claim_target(task, role_raw, assignee, rows, roster)
    return name or ("unresolved(%s)" % reason)


def badge_holder(rows, task):
    """Name of the member currently holding a working badge for `task`."""
    for name, cells in rows.items():
        if cells[COL_BADGE] == RUNNING_BADGE and cells[COL_TASK] == task:
            return name
    return None


def main():
    parser = argparse.ArgumentParser(
        description="Bridge alma board cards and KOS badges (KOS stays the "
                    "single source of truth). Dry-run by default; --apply "
                    "writes. Claim failures are fail-closed.")
    parser.add_argument("--board", required=True,
                        help="alma board name to reconcile")
    parser.add_argument("--apply", action="store_true",
                        help="execute the planned writes (default: dry-run)")
    args = parser.parse_args()

    cards = board_cards(args.board)
    if cards is None:
        print("kos-board-bridge: no readable board %r; idle no-op" % args.board)
        return 0
    rows = parse_board_rows(os.path.join(
        os.environ.get("KOS_HOME") or os.path.expanduser(
            "~/.kos-work/Universe-Keyboard"),
        "KOS-ROLES-001", "BOARD.md"))
    roster = roster_mapping()
    return reconcile(cards, rows, roster, args.apply, args.board)


if __name__ == "__main__":
    sys.exit(main())
