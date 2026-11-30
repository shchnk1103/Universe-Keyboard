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

测试钩子：环境变量 KOS_PM_POLL_WORK_DIR 可重定向工作目录（默认值不变，
生产路径行为不受影响），供临时目录回归验证使用。
"""

from __future__ import annotations

import argparse
import fcntl
import glob
import hashlib
import json
import os
import subprocess
import sys
import time

DEFAULT_KOS_WORK_DIR = "/Users/doubleshy0n/.kos-work/Universe-Keyboard"
KOS_WORK_DIR = os.environ.get("KOS_PM_POLL_WORK_DIR", DEFAULT_KOS_WORK_DIR)
ROLES_DIR = os.path.join(KOS_WORK_DIR, "KOS-ROLES-001")
BOARD_TOOL = os.path.join(KOS_WORK_DIR, "tools", "kos-board.py")
DEFAULT_REPO = "/Users/doubleshy0n/Dev/Universe Keyboard"
REPORT_ACK_FILE = os.path.join(KOS_WORK_DIR, "REPORT_ACK.json")
REPORT_ACK_LOCK = os.path.join(KOS_WORK_DIR, "REPORT_ACK.lock")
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
# KOS-ACK-LEGACY-TOOLIZE-001: token-prefix (legacy-suffixed) tolerance set.
# 派发包明确枚举的终态 token；其余终态（WAITING_CI/BLOCKED/PARTIAL）保持
# 仅裸首行识别，行为与历史版本一致。
LEGACY_TERMINAL_PREFIXES = (
    "DONE",
    "STOPPED",
    "PASS",
    "FAIL",
    "CHANGES_REQUESTED",
)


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

    返回 (状态词, legacy)：
    - 裸终态首行（恰为 TERMINAL_STATUSES 之一）→ (token, False)；
    - 以 LEGACY_TERMINAL_PREFIXES 中的 token 开头、后跟分隔文本的
      历史尾缀首行（如 `DONE — <说明>`）→ (token, True)；
    - 其余（IN-PROGRESS / 未知首行 / 空行）→ (None, False)。
    分隔判定：token 后紧邻字符存在且不是字母数字/下划线即视为分隔符，
    因此 `DONEISH`、`FAILed` 这类整行不会误判成终态。
    """
    if first in TERMINAL_STATUSES:
        return first, False
    for token in LEGACY_TERMINAL_PREFIXES:
        if first.startswith(token):
            rest = first[len(token):]
            if rest and not (rest[0].isalnum() or rest[0] == "_"):
                return token, True
            break  # token 后无分隔（如 DONEISH）→ 不算终态
    return None, False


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


def _ack_record(digest: str, legacy: bool) -> dict:
    """销账记录：裸首行报告与历史版本完全一致；legacy 尾缀首行额外标记。"""
    record = {
        "sha256": digest,
        "acked_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }
    if legacy:
        record["legacy"] = True
    return record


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
        out.append({
            "path": path,
            "rel": rel,
            "status": status,
            "sha256": digest,
            "mtime": int(mtime),
            "task": task_of(path),
        })
    return out


def cmd_unacked(as_json: bool) -> int:
    entries = scan_unacked()
    if as_json:
        print(json.dumps({"unacked": entries, "count": len(entries)},
                         ensure_ascii=False))
        return 0
    print(f"=== 待 PM 阅办（终态未销账，{len(entries)} 份） ===")
    for entry in entries:
        ts = time.strftime("%H:%M:%S", time.localtime(entry["mtime"]))
        print(f"- [{ts}] {entry['rel']} | {entry['status']} | "
              f"sha256={entry['sha256'][:12]}… | task={entry['task']}")
    return 0


def cmd_ack(report_arg: str | None, ack_all: bool = False) -> int:
    if ack_all:
        return _cmd_ack_all()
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
        print(f"ERROR: not a terminal-state report (first line must be one of "
              f"{', '.join(TERMINAL_STATUSES)}, or a legacy-suffixed "
              f"{', '.join(LEGACY_TERMINAL_PREFIXES)} line): {report_path}",
              file=sys.stderr)
        return 1
    digest = sha256_of(report_path)
    os.makedirs(os.path.dirname(REPORT_ACK_LOCK), exist_ok=True)
    with open(REPORT_ACK_LOCK, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        book = load_ack_book()
        existing = book["acked"].get(rel)
        if isinstance(existing, dict) and existing.get("sha256") == digest:
            print(f"ACK-NOOP {rel} sha256={digest} (already acked, unchanged)")
            return 0
        book["acked"][rel] = _ack_record(digest, legacy)
        save_ack_book(book)
    suffix = " legacy" if legacy else ""
    print(f"ACKED {rel} status={status} sha256={digest}{suffix}")
    return 0


def _cmd_ack_all() -> int:
    """批量销账：单次 fcntl 独占锁内把全部当前未阅终态报告原子写入
    REPORT_ACK.json（幂等，已销账项 no-op；零触碰 QUEUE.json）。
    输出 `ACK_ALL count=N`（N = 本次新销账数）。
    KOS-ACK-LEGACY-TOOLIZE-001：历史尾缀首行报告按 token 分类销账，
    记录同样带 `"legacy": true` 标记。"""
    os.makedirs(os.path.dirname(REPORT_ACK_LOCK), exist_ok=True)
    with open(REPORT_ACK_LOCK, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        book = load_ack_book()
        acked = book["acked"]
        newly: list[str] = []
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
            acked[rel] = _ack_record(digest, legacy)
            newly.append(rel)
        if newly:
            save_ack_book(book)
    print(f"ACK_ALL count={len(newly)}")
    for rel in newly:
        print(f"  acked {rel}")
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
    args = parser.parse_args()

    if args.cmd == "ack":
        if args.ack_all and args.report:
            print("ERROR: ack 的 <report路径> 与 --all 互斥（二选一）", file=sys.stderr)
            return 2
        return cmd_ack(args.report, ack_all=args.ack_all)
    if args.unacked:
        return cmd_unacked(args.as_json)

    reports = find_recent_reports(args.minutes)
    print(f"=== 最近 {args.minutes} 分钟落盘报告 ({len(reports)} 份) ===")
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
        print(f"- [{ts}] {rel} | {status_line} | {sha_line} | {sug_line}")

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
