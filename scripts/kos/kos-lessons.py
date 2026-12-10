#!/usr/bin/env python3
"""KOS-LESSON-001：lesson 随人走 — Quality 判 CHANGES_REQUESTED 时把报告里的
教训文本追加到被返工席位的 LESSONS.json 档案。

设计：docs/kos/legion-lessons.md 第二节。
数据：<KOS_HOME>/LESSONS.json，按席位名分组。
幂等键 = (report_rel, sha256)；跨报告同文本合并计数（recurrences）。

并发：LESSONS.lock（fcntl 排他锁）+ tmp + os.replace 原子写，与 RECORDS 同模式。
"""

import fcntl
import hashlib
import json
import os
import re
import sys
import tempfile
from datetime import datetime, timezone, timedelta

KOS_HOME = os.environ.get("KOS_HOME") or os.path.expanduser(
    "~/.kos-work/Universe-Keyboard")
DATA = os.path.join(KOS_HOME, "LESSONS.json")
LOCK = os.path.join(KOS_HOME, "LESSONS.lock")

SCHEMA_VERSION = 1

# 匹配 ### 教训（@席位） 或 ### 教训(@席位)（中英文括号均可）
LESSON_HEADING_RE = re.compile(
    r'^#{1,6}\s*教训[（(]\s*@([A-Za-z][A-Za-z0-9_-]*)\s*[)）]\s*$')

# 列表项前缀：- / * / 数字. / 数字、
LIST_ITEM_RE = re.compile(r'^[-*]\s+|^\d+[.、)]\s*')

# 文本归一化：去空白、去尾句点，与 kos_suggest.py 同口径
_NORMALIZE_STRIP = '。.!！;；'


class LessonsCorrupt(Exception):
    """LESSONS.json 存在但格式不合法。"""


def _now_iso() -> str:
    tz = timezone(timedelta(hours=8))
    return datetime.now(tz).isoformat()


def _normalize(text: str) -> str:
    """归一化文本用于跨报告同文本匹配合并。"""
    return re.sub(r'\s+', '', text).strip(_NORMALIZE_STRIP)


def _extract_tag(text: str) -> str:
    """从 [tag] 前缀提取标签，无则返回空串。"""
    m = re.match(r'^\[([^\]]+)\]', text)
    return m.group(1) if m else ""


def _empty_db() -> dict:
    return {"schema": SCHEMA_VERSION, "members": {}}


def load() -> dict:
    """Read LESSONS.json; missing ⇒ empty schema; corrupt ⇒ LessonsCorrupt."""
    try:
        with open(DATA, encoding="utf-8") as fh:
            db = json.load(fh)
    except FileNotFoundError:
        return _empty_db()
    except (OSError, ValueError) as exc:
        raise LessonsCorrupt(f"{DATA}: {exc}") from exc
    if not isinstance(db, dict) or not isinstance(db.get("members"), dict):
        raise LessonsCorrupt(f"{DATA}: not a lessons document")
    return db


def _save_locked(db: dict) -> None:
    """tmp + os.replace 原子写。调用方须已持有 LESSONS.lock。"""
    os.makedirs(os.path.dirname(DATA), exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(
        dir=os.path.dirname(DATA), prefix=".LESSONS-", suffix=".tmp")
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


def parse_lesson_sections(report_path: str) -> dict:
    """从 Quality 报告提取 ### 教训（@席位） 小节。

    返回 {seat_name: [lesson_text, ...]}；无小节时返回空 dict。
    """
    result = {}
    try:
        with open(report_path, encoding="utf-8", errors="replace") as fh:
            lines = fh.read().split("\n")
    except OSError:
        return result

    current_seat = None
    for line in lines:
        m = LESSON_HEADING_RE.match(line.strip())
        if m:
            current_seat = m.group(1)
            result.setdefault(current_seat, [])
            continue
        # 遇到下一个同级或更高级标题就停止收集
        if current_seat and line.startswith("#"):
            current_seat = None
            continue
        if current_seat:
            stripped = line.strip()
            if not stripped:
                continue
            # 只收集列表项（- / * / 数字.），其余行（如 已交牌、NEXT-HANDOFF）忽略
            if not LIST_ITEM_RE.match(stripped):
                continue
            text = LIST_ITEM_RE.sub("", stripped).strip()
            if text:
                result[current_seat].append(text)
    return result


def _report_seen(db: dict, rel: str, sha256: str) -> bool:
    """该 (report, sha) 是否已落过账 —— 幂等键 = report+sha。

    跨报告合并时 entry 的 report/sha256 保留首次出现的来源，所以还得扫
    每个 entry 的 sources：那里记着这条 lesson 出现过的所有报告。
    """
    for entries in db.get("members", {}).values():
        for e in entries:
            if e.get("report") == rel and e.get("sha256") == sha256:
                return True
            for src in e.get("sources") or []:
                if src.get("report") == rel and src.get("sha256") == sha256:
                    return True
    return False


def record_lessons(report_path: str, rel: str, sha256: str,
                   task_id: str) -> dict:
    """把报告中的教训写入 LESSONS.json（幂等）。

    幂等键 = (rel, sha256)：同一份报告只落一次账，重复 ack 不重复写。
    同一报告里的不同 lesson 都会写；不同报告出现相同文本（归一化后）时
    合并计数 recurrences+1，并把该来源记进 sources。

    返回 {"recorded": int, "skipped": int}。
    """
    sections = parse_lesson_sections(report_path)
    if not sections:
        return {"recorded": 0, "skipped": 0}

    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    recorded = 0
    with open(LOCK, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        db = load()
        # 整份报告的幂等判断在动手前做一次：同一份报告里的多条 lesson
        # 都要写，不能边写边判（否则第二条会被自己的第一条挡掉）。
        if _report_seen(db, rel, sha256):
            skipped = sum(len(v) for v in sections.values())
            return {"recorded": 0, "skipped": skipped}
        for seat, texts in sections.items():
            entries = db["members"].setdefault(seat, [])
            for text in texts:
                norm = _normalize(text)
                stamp = _now_iso()
                source = {
                    "task": task_id,
                    "report": rel,
                    "sha256": sha256,
                    "text": text,
                    "created_at": stamp,
                }
                # 跨报告同文本合并：归一化文本相同 ⇒ recurrences+1
                merged = None
                for e in entries:
                    if _normalize(e.get("text", "")) == norm:
                        merged = e
                        break
                if merged is not None:
                    merged["recurrences"] = merged.get("recurrences", 0) + 1
                    merged.setdefault("sources", []).append(source)
                    continue
                entries.append({
                    "task": task_id,
                    "report": rel,
                    "sha256": sha256,
                    "text": text,
                    "tags": _extract_tag(text),
                    "created_at": stamp,
                    "recurrences": 0,
                    "status": "open",
                    "sources": [source],
                })
                recorded += 1
        _save_locked(db)
    return {"recorded": recorded, "skipped": 0}


def list_lessons(seat: str = "") -> list:
    """列出教训条目；seat 非空时只列该席位。"""
    db = load()
    if seat:
        return db["members"].get(seat, [])
    # 全部：带席位名前缀
    result = []
    for name, entries in sorted(db["members"].items()):
        for e in entries:
            result.append({**e, "member": name})
    return result


def segment(member: str) -> str:
    """看板尾段：最近一条 lesson 摘要（截断 40 字）。

    无记录或文件损坏时返回空串（不报错）。
    """
    try:
        db = load()
    except LessonsCorrupt:
        return ""
    entries = db["members"].get(member, [])
    if not entries:
        return ""
    # 取最近一条（按 created_at 降序）
    latest = max(entries, key=lambda e: e.get("created_at", ""))
    text = latest.get("text", "")
    if len(text) > 40:
        text = text[:40] + "…"
    rec = latest.get("recurrences", 0)
    suffix = f" ×{rec + 1}" if rec > 0 else ""
    return f" 教训：{text}{suffix}"


def main() -> int:
    import argparse
    parser = argparse.ArgumentParser(description="KOS lesson 档案工具")
    sub = parser.add_subparsers(dest="cmd")
    p_list = sub.add_parser("list", help="列出席位教训")
    p_list.add_argument("--seat", default="", help="席位名过滤")
    args = parser.parse_args()

    if args.cmd == "list":
        try:
            items = list_lessons(args.seat)
        except LessonsCorrupt as exc:
            print(f"ERROR: {exc}", file=sys.stderr)
            return 1
        if not items:
            print("（无教训记录）")
            return 0
        for e in items:
            member = e.get("member", args.seat)
            rec = e.get("recurrences", 0)
            suffix = f" ×{rec + 1}" if rec > 0 else ""
            print(f"{member}: {e.get('text', '')}{suffix}")
        return 0

    parser.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
