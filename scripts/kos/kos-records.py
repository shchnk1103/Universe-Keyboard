#!/usr/bin/env python3
"""kos-records.py — KOS 战绩与军衔的数据文件读写（KOS-RECORDS-001）。

RECORDS.json 的唯一写入口，挂在 PM 销账（kos-pm-poll.py ack）成功之后：
kos-pm-poll.py 是唯一触发方（单 ack 与 --all 新销账路径各调一次），本工具只
提供 record_report() 内部 API 与只读 CLI。RECORDS.json 缺失时工具正常跑、
不报错（单文件部署场景）。

数据形态（docs/kos/legion-lessons.md §1.3 草案）：
    {"schema": 1,
     "members": {"Lucy": {"completed": 12, "first_pass": 9, "reworks": 3,
                          "last_task": "...", "last_completed_at": "...",
                          "events": [{"task": "...", "report": "...",
                                      "sha256": "...", "status": "DONE",
                                      "at": "..."}]}}}

口径（§1.5）：
    DONE/PASS → completed（该任务无更早 CHANGES_REQUESTED/FAIL 记录 ⇒
    first_pass）；CHANGES_REQUESTED/FAIL → reworks；STOPPED/BLOCKED/PARTIAL
    不计不罚（但事件入账，可对账）。events append-only，幂等键 =
    (报告 rel 路径, sha256)。

并发：RECORDS.lock（fcntl 排他锁）+ tmp + os.replace 原子写，与
REPORT_ACK.lock 同模式。防篡改三防线（§1.6）：工具+fcntl 锁、事件带 SHA
可对账、REPORT_ACK.json 独立第二账本。

只读 CLI：
    kos-records.py show [--member NAME]   人读战绩
    kos-records.py --json                 机读战绩（stdout）
"""
from __future__ import annotations

import fcntl
import json
import os
import re
import sys
import tempfile
import time

# KOS-TERMINAL-STATUS-VOCAB-UNIFY-001：终态词表只有一个源；单文件部署回退到
# 与权威源同值的内嵌副本（kos-board.py / kos-report-lint.py 同先例）。
try:
    from kos_terminal_status import TERMINAL_STATUSES
except ImportError:  # pragma: no cover - single-file deployment fallback
    import warnings
    warnings.warn(
        "kos_terminal_status.py not found next to kos-records.py — using "
        "the embedded fallback vocabulary (same values).",
        RuntimeWarning, stacklevel=2)
    TERMINAL_STATUSES = (
        "CHANGES_REQUESTED", "WAITING_CI", "DONE", "PASS",
        "FAIL", "STOPPED", "BLOCKED", "PARTIAL",
    )

# 数据根：与 kos_suggest 的 autoreg 同约定 —— KOS_HOME 优先，缺省单文件部署
# 的线上工作区。RECORDS.json / RECORDS.lock 都落在这里。
KOS_HOME = os.environ.get("KOS_HOME") or os.path.expanduser(
    "~/.kos-work/Universe-Keyboard")
DATA = os.path.join(KOS_HOME, "RECORDS.json")
LOCK = os.path.join(KOS_HOME, "RECORDS.lock")

SCHEMA_VERSION = 1

# 口径常量（§1.5）。WAITING_CI 不属于任何一个桶：等 CI 的报告不算完成也不算
# 返修，与 STOPPED/BLOCKED/PARTIAL 一样只入事件账。
COMPLETED_STATUSES = ("DONE", "PASS")
REWORK_STATUSES = ("CHANGES_REQUESTED", "FAIL")
NEUTRAL_STATUSES = ("WAITING_CI", "STOPPED", "BLOCKED", "PARTIAL")

# Extract the member before the canonical ASCII or legacy full-width parenthesis.
# 解析不出 ⇒ None（调用方打 RECORDS-SKIPPED，绝不阻断 ack）。
_MEMBER_LINE_RE = re.compile(r"^([A-Za-z][A-Za-z0-9_]*)\s*[（(]")


class RecordsCorrupt(Exception):
    """RECORDS.json 存在但不是合法 JSON —— 由调用方决定降级方式。"""


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S%z")


def _empty_db() -> dict:
    return {"schema": SCHEMA_VERSION, "members": {}}


def load() -> dict:
    """Read RECORDS.json; missing ⇒ empty schema; corrupt ⇒ RecordsCorrupt."""
    try:
        with open(DATA, encoding="utf-8") as fh:
            db = json.load(fh)
    except FileNotFoundError:
        return _empty_db()
    except (OSError, ValueError) as exc:
        raise RecordsCorrupt(f"{DATA}: {exc}") from exc
    if not isinstance(db, dict) or not isinstance(db.get("members"), dict):
        raise RecordsCorrupt(f"{DATA}: not a records document")
    return db


def save(db: dict) -> None:
    """Atomically persist *db* under the exclusive RECORDS.lock.

    Caller must already hold the lock (record_report locks internally);
    the lock file is created on demand so a fresh KOS_HOME just works.
    """
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    with open(LOCK, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        _save_locked(db)


def _save_locked(db: dict) -> None:
    # tmp + os.replace 原子写：崩溃也不会留下半个 RECORDS.json。
    os.makedirs(os.path.dirname(DATA), exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(
        dir=os.path.dirname(DATA), prefix=".RECORDS-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(db, fh, ensure_ascii=False, indent=1, sort_keys=True)
            fh.write("\n")
        os.replace(tmp_path, DATA)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def _bucket(status: str) -> str:
    """Map a terminal status to its §1.5 bucket: completed/rework/neutral."""
    if status in COMPLETED_STATUSES:
        return "completed"
    if status in REWORK_STATUSES:
        return "rework"
    return "neutral"


def member_from_report(report_path: str) -> Optional[str]:
    """Extract the member name from the report's second line.

    Line 2 shape: ``Lucy（Executor（代码））``. Returns None when the line
    cannot be parsed (caller prints a visible RECORDS-SKIPPED and ack keeps
    its exit code).
    """
    try:
        with open(report_path, encoding="utf-8", errors="replace") as fh:
            fh.readline()  # line 1: terminal status
            second = fh.readline()
    except OSError:
        return None
    m = _MEMBER_LINE_RE.match(second.strip())
    return m.group(1) if m else None


def record_report(report_path: str, rel: str, status: str, sha256: str,
                  task_id: str) -> dict:
    """Accumulate one terminal report into RECORDS.json (idempotent).

    Idempotency key = (rel, sha256) — the same key REPORT_ACK.json freezes
    on, so a plain re-ack of an unchanged report is a no-op and a genuine
    --reack (new sha) appends a new event without rewriting history.

    Returns {"recorded": bool, "reason": str|None} for caller-visible
    reporting; never raises on data problems the caller should merely see.
    """
    member = member_from_report(report_path)
    if not member:
        return {"recorded": False, "reason": "member-unparsed"}
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    with open(LOCK, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        db = load()
        entry = db["members"].setdefault(member, {
            "completed": 0, "first_pass": 0, "reworks": 0,
            "last_task": "", "last_completed_at": "",
            "events": [],
        })
        # 幂等：同 (rel, sha256) 的事件已存在 ⇒ no-op。
        for ev in entry["events"]:
            if ev.get("report") == rel and ev.get("sha256") == sha256:
                return {"recorded": False, "reason": "duplicate"}
        ev = {"task": task_id, "report": rel, "sha256": sha256,
              "status": status, "at": _now_iso()}
        entry["events"].append(ev)  # append-only：绝不改写既有事件
        bucket = _bucket(status)
        # 计数只动一次：同报告路径（同 rel）此前已入过账（不论旧事件是什么
        # 状态桶），--reack 新 sha 只追加事件不重计 —— 重冻结是 PM 修正动作，
        # 不是工人的新成果，否则战绩会被重冻结灌水。首ack（rel 首次出现）
        # 才动计数。
        already_counted = any(e.get("report") == rel
                              for e in entry["events"][:-1])
        if bucket == "completed" and not already_counted:
            entry["completed"] += 1
            entry["last_task"] = task_id
            entry["last_completed_at"] = ev["at"]
            # first_pass：该任务此前没有更早的返修记录 ⇒ 一次通过。
            if not any(e.get("task") == task_id
                       and e.get("status") in REWORK_STATUSES
                       for e in entry["events"][:-1]):
                entry["first_pass"] += 1
        elif bucket == "rework" and not already_counted:
            entry["reworks"] += 1
        _save_locked(db)
    return {"recorded": True, "reason": None}


def segment(member: str) -> Optional[str]:
    """The board-tail segment ``战绩=完成N/一次通过P%/返修R`` for *member*.

    None when the member has no record (board show omits the segment).
    Corrupt data propagates RecordsCorrupt so the board can omit uniformly.
    """
    db = load()
    entry = db["members"].get(member)
    if not entry:
        return None
    completed = entry.get("completed", 0)
    first_pass = entry.get("first_pass", 0)
    reworks = entry.get("reworks", 0)
    pct = round(first_pass / completed * 100) if completed else 0
    return f"战绩=完成{completed}/一次通过{pct}%/返修{reworks}"


def cmd_show(member: Optional[str]) -> int:
    try:
        db = load()
    except RecordsCorrupt as exc:
        print(f"RECORDS-SKIPPED corrupt: {exc}", file=sys.stderr)
        return 1
    members = db["members"]
    if member:
        members = {k: v for k, v in members.items() if k == member}
    if not members:
        print("（暂无战绩记录）")
        return 0
    for name, entry in sorted(members.items()):
        seg = segment(name) or ""
        print(f"{name:10} {seg} last={entry.get('last_task') or '-'}")
    return 0


def main(argv: list) -> int:
    args = [a for a in argv if a != "--json"]
    machine = "--json" in argv
    if args and args[0] == "show":
        member = None
        if len(args) >= 3 and args[1] == "--member":
            member = args[2]
        if machine:
            try:
                db = load()
            except RecordsCorrupt as exc:
                print(f"RECORDS-SKIPPED corrupt: {exc}", file=sys.stderr)
                return 1
            if member:
                db = {"schema": db.get("schema"),
                      "members": {k: v for k, v in db["members"].items()
                                  if k == member}}
            print(json.dumps(db, ensure_ascii=False, indent=1, sort_keys=True))
            return 0
        return cmd_show(member)
    print(__doc__.strip().splitlines()[0], file=sys.stderr)
    print("usage: kos-records.py show [--member NAME] | --json", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
