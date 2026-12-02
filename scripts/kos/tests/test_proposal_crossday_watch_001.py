"""KOS-PROPOSAL-CROSSDAY-WATCH-001: cross-day proposal watch in kos-pm-poll.py.

台账条目 prflow-wait-…/kos_suggest 跨日老化（Ivy 2026-11-29 意见账）：kos_suggest
登记的提案若跨日老化，PM 的 watch/poll 只浮出新鲜提案，昨天的未处理提案会静默消失。

契约（红测先行）：
- 扫描期枚举 live suggestions 台账（SUGGESTIONS.json）里全部开放（非终态）提案，
  不限登记日期；按提案登记时间戳（first，YYYY-MM-DD）计算以天计的 age；
- age ≥ 1 天的开放提案产生 `proposal-stale` finding：列任务 id（link，未挂为
  「未挂」）、提案标题（topic）、age 天数、原始 section（观察与改进意见）；
  默认 status pass 末尾输出 PROPOSAL-STALE 汇总节——KOS-INBOX-PROPOSAL-STALE-FIX-001
  起该节是陈旧提案唯一的浮出通道：`--unacked`（文本+JSON）不再注入
  status=PROPOSAL-STALE 的合成条目（旧实现指向不存在的合成路径，令
  kos-pm-next.py inbox 以 FileNotFoundError 退出、queue 按提案数重复刷屏）；
- `proposals` 子命令：只读列出全部开放提案按 age 降序（--json 机器可读）；
  零个开放提案文本打印 0、exit 0（JSON 输出 {"proposals":[],"count":0}）；
- 终态提案（已拒绝/不采纳/已完成/已关闭/关闭，与 kos_suggest.CLOSED 只读对齐）
  永不浮出；
- 只读红线：绝不改动 SUGGESTIONS.json、REPORT_ACK.json、PM-LOG 或工作区任何
  文件；import 侧零副作用（不在 live 工具旁落 pycache）。

全部用例在临时 KOS_PM_POLL_WORK_DIR 里跑合成 fixture，绝不触碰真实台账。
TOOL 可用 KOS_TEST_PM_POLL_TOOL 覆盖，仅用于对照修复前行为。
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
TOOL = Path(os.environ.get("KOS_TEST_PM_POLL_TOOL", str(KOS / "kos-pm-poll.py")))

TODAY = date.today()
YESTERDAY = (TODAY - timedelta(days=1)).isoformat()
TWO_DAYS_AGO = (TODAY - timedelta(days=2)).isoformat()
OLD = (TODAY - timedelta(days=5)).isoformat()
TERMINAL_STATUSES = ("已拒绝", "不采纳", "已完成", "已关闭", "关闭")


def _topic(status: str, first: str, link: str = "", task: str = "SOMETASK-001",
           text: str = "一句意见原文", report_sha: str = "abcd1234") -> dict:
    return {
        "count": 1,
        "status": status,
        "link": link,
        "layer": "KOS 流程",
        "first": first,
        "last": first,
        "sources": [[task, report_sha, text, first]],
    }


class ProposalCrossDayWatchTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-crossday-watch-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        # 默认 status pass 会调用 <work>/tools/kos-board.py——沙箱内放空壳桩
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "kos-board.py").write_text("#!/usr/bin/env python3\n",
                                            encoding="utf-8")

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        self._tmp.cleanup()

    # --- 辅助 ---

    def write_suggestions(self, topics: dict) -> Path:
        path = self.home / "SUGGESTIONS.json"
        path.write_text(json.dumps({"topics": topics}, ensure_ascii=False,
                                   indent=1) + "\n", encoding="utf-8")
        return path

    def snapshot(self) -> dict:
        """递归快照沙箱工作区全部文件（路径 → sha256）。"""
        import hashlib
        out: dict[str, str] = {}
        for base, _dirs, files in os.walk(self.home):
            for name in files:
                p = Path(base) / name
                out[str(p.relative_to(self.home))] = hashlib.sha256(
                    p.read_bytes()).hexdigest()
        return out

    def run_poll(self, *args: str, bytecode: bool = False) -> subprocess.CompletedProcess:
        argv = [PY] if bytecode else [PY, "-B"]
        return subprocess.run(
            argv + [str(TOOL), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))

    def stale_entries(self, payload: dict) -> list:
        return [e for e in payload.get("unacked", [])
                if e.get("status") == "PROPOSAL-STALE"]

    def unacked_json(self) -> dict:
        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    # --- 1. 跨日开放提案 → PROPOSAL-STALE finding ---

    def test_stale_open_proposal_not_injected_into_unacked_channel(self) -> None:
        self.write_suggestions({
            "stale-topic": _topic("新", OLD, link="O123"),
        })
        payload = self.unacked_json()
        self.assertEqual(self.stale_entries(payload), [])
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("stale-topic", proc.stdout)
        self.assertIn("O123", proc.stdout)
        self.assertIn("age=5天", proc.stdout)

    def test_stale_finding_lists_task_title_age_and_section(self) -> None:
        self.write_suggestions({
            "跨日主题": _topic("需 Human 决定", TWO_DAYS_AGO, link="KOS-XXX-001"),
        })
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("PROPOSAL-STALE", proc.stdout)
        self.assertIn("跨日主题", proc.stdout)
        self.assertIn("KOS-XXX-001", proc.stdout)
        self.assertIn("age=2天", proc.stdout)
        self.assertIn("观察与改进意见", proc.stdout)

    def test_default_status_pass_shows_stale_section(self) -> None:
        self.write_suggestions({
            "stale-topic": _topic("新", OLD),
        })
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("PROPOSAL-STALE", proc.stdout)
        self.assertIn("stale-topic", proc.stdout)

    # --- 2. 新鲜提案不浮出；age 边界 ---

    def test_fresh_today_proposal_not_stale(self) -> None:
        self.write_suggestions({
            "fresh-topic": _topic("新", TODAY.isoformat()),
        })
        payload = self.unacked_json()
        self.assertEqual(self.stale_entries(payload), [])
        proc = self.run_poll()
        self.assertNotIn("PROPOSAL-STALE", proc.stdout)

    def test_age_boundary_exactly_one_day_is_stale(self) -> None:
        self.write_suggestions({
            "yesterday-topic": _topic("新", YESTERDAY),
        })
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("yesterday-topic", proc.stdout)
        self.assertIn("age=1天", proc.stdout)
        self.assertEqual(self.stale_entries(self.unacked_json()), [])

    def test_age_boundary_registered_today_is_zero_not_stale(self) -> None:
        self.write_suggestions({
            "today-topic": _topic("新", TODAY.isoformat()),
        })
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("today-topic", proc.stdout)
        self.assertEqual(self.stale_entries(self.unacked_json()), [])

    # --- 3. 终态提案永不浮出 ---

    def test_terminal_proposals_never_surface(self) -> None:
        topics = {
            f"closed-{s}": _topic(s, OLD) for s in TERMINAL_STATUSES
        }
        topics["open-one"] = _topic("新", OLD)
        self.write_suggestions(topics)
        proc_section = self.run_poll()
        self.assertEqual(proc_section.returncode, 0, proc_section.stderr)
        section_lines = [line for line in proc_section.stdout.splitlines()
                         if line.startswith("- ") and "status=" in line]
        self.assertEqual(len(section_lines), 1)
        self.assertIn("open-one", section_lines[0])
        self.assertEqual(self.stale_entries(self.unacked_json()), [])
        proc = self.run_poll("proposals", "--json")
        payload2 = json.loads(proc.stdout)
        names = [p["topic"] for p in payload2["proposals"]]
        self.assertEqual(names, ["open-one"])
        for s in TERMINAL_STATUSES:
            self.assertNotIn(f"closed-{s}", names)

    # --- 4. proposals 子命令：全部开放提案 age 降序 ---

    def test_proposals_subcommand_sorted_age_desc(self) -> None:
        self.write_suggestions({
            "old-one": _topic("新", OLD),
            "mid-one": _topic("已采纳", TWO_DAYS_AGO),
            "fresh-one": _topic("需 Human 决定", TODAY.isoformat()),
            "closed-one": _topic("已完成", OLD),
        })
        proc = self.run_poll("proposals")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        lines = [l for l in proc.stdout.splitlines() if l.startswith("- ")]
        self.assertEqual(len(lines), 3)
        self.assertIn("old-one", lines[0])
        self.assertIn("mid-one", lines[1])
        self.assertIn("fresh-one", lines[2])
        self.assertNotIn("closed-one", proc.stdout)

    def test_proposals_json_payload(self) -> None:
        self.write_suggestions({
            "old-one": _topic("新", OLD, link="O9"),
            "fresh-one": _topic("新", TODAY.isoformat()),
        })
        proc = self.run_poll("proposals", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        payload = json.loads(proc.stdout)
        self.assertEqual(payload["count"], 2)
        self.assertEqual(len(payload["proposals"]), 2)
        self.assertEqual(payload["proposals"][0]["topic"], "old-one")
        self.assertEqual(payload["proposals"][0]["age_days"], 5)
        self.assertEqual(payload["proposals"][0]["task"], "O9")
        self.assertEqual(payload["proposals"][0]["section"], "观察与改进意见")

    def test_proposals_zero_open_prints_zero_exit_zero(self) -> None:
        self.write_suggestions({"closed-one": _topic("已完成", OLD)})
        proc = self.run_poll("proposals")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "0")

    def test_proposals_zero_open_json_count_zero(self) -> None:
        self.write_suggestions({})
        proc = self.run_poll("proposals", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        payload = json.loads(proc.stdout)
        self.assertEqual(payload, {"proposals": [], "count": 0})

    # --- 5. 只读红线 ---

    def test_read_only_never_mutates_work_dir(self) -> None:
        self.write_suggestions({
            "stale-topic": _topic("新", OLD, link="O123"),
            "closed-topic": _topic("已完成", OLD),
        })
        (self.home / "PM-LOG").mkdir()
        (self.home / "PM-LOG" / "suggestions-ledger.md").write_text(
            "台账原文\n", encoding="utf-8")
        before = self.snapshot()
        for args in (("proposals",), ("proposals", "--json"),
                     ("--unacked",), ("--unacked", "--json"), ()):
            proc = self.run_poll(*args)
            self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse((self.home / "REPORT_ACK.json").exists())

    def test_no_pycache_written_beside_tool(self) -> None:
        pycache = TOOL.parent / "__pycache__"
        before = {p.name: p.stat().st_mtime_ns for p in pycache.iterdir()} \
            if pycache.is_dir() else {}
        self.write_suggestions({"stale-topic": _topic("新", OLD)})
        # 故意不加 -B：主脚本执行 + 任何内部 import 都不得在工具旁落 .pyc
        proc = self.run_poll("proposals", bytecode=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        after = {p.name: p.stat().st_mtime_ns for p in pycache.iterdir()} \
            if pycache.is_dir() else {}
        new = set(after) - set(before)
        self.assertEqual(new, set(), f"新增 pycache 文件: {new}")

    # --- 6. 台账缺失 / 损坏：降级不崩溃 ---

    def test_missing_suggestions_file_silent_zero(self) -> None:
        proc = self.run_poll("proposals")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "0")
        payload = self.unacked_json()
        self.assertEqual(self.stale_entries(payload), [])

    def test_corrupt_suggestions_json_degrades_no_crash(self) -> None:
        (self.home / "SUGGESTIONS.json").write_text("{not-json", encoding="utf-8")
        proc = self.run_poll("proposals")
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(proc.stdout.strip(), "0")
        self.assertIn("WARNING", proc.stderr)
        payload = self.unacked_json()
        self.assertEqual(self.stale_entries(payload), [])

    def test_unlinked_open_proposal_reports_unlinked_task(self) -> None:
        self.write_suggestions({
            "no-link-topic": _topic("新", OLD, link=""),
        })
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("no-link-topic", proc.stdout)
        self.assertIn("task=未挂", proc.stdout)
        self.assertEqual(self.stale_entries(self.unacked_json()), [])


if __name__ == "__main__":
    unittest.main()
