"""KOS-INBOX-PROPOSAL-STALE-FIX-001: `--unacked` must stay a report-only channel.

背景（生产实测）：kos-pm-poll.py 曾把每条跨日陈旧提案合成为 status=PROPOSAL-STALE
的告警条目（path/rel 固定指向不存在的
`<KOS_WORK_DIR>/PROPOSAL-STALE/reports/proposal-stale.md`）注入 `--unacked`。消费方
kos-pm-next.py 对每条条目 `open(item['path'])`：inbox 立刻 FileNotFoundError →
exit 1；queue 为每条陈旧提案打印一行同名 rel（同一路径刷屏），live 台账 980 条陈旧
提案即 980 行重复噪声。

契约（红测先行）：
- `--unacked`（文本+JSON）只含真实报告条目：不含 status=PROPOSAL-STALE 的合成条目，
  不含 PROPOSAL-STALE 合成路径；每条条目的 path 必须是可打开的真实文件；
- 报告哈希/销账语义不被提案台账污染：条目集合与 sha256 只随报告文件变化，提案
  age 变化不产生新条目（旧实现每条提案=一个新 sha256 摘要条目）；
- 跨日陈旧提案仍在**专属汇总节**（默认 status pass 的
  `=== PROPOSAL-STALE 跨日开放提案（N 条...`）逐条浮出，计数与提案数一致、
  同一 topic 不重复；
- 陈旧提案再多也不得在 `--unacked` 里堆出重复合成路径行（queue 刷屏根因）；
- 只读红线：运行前后沙箱工作区零变化。

全部用例在临时 KOS_PM_POLL_WORK_DIR 里跑合成 fixture，绝不触碰真实台账；仓库内
无硬编码本机路径（check_no_local_paths.py 棘轮）。TOOL 可用
KOS_TEST_PM_POLL_TOOL 覆盖（两解释器对照用）。
"""
from __future__ import annotations

import hashlib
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
STALE_DAYS = (2, 3, 4, 6, 9)
SYNTHETIC_REL = "PROPOSAL-STALE/reports/proposal-stale.md"


def _topic(status: str, days: int, link: str, text: str = "一句意见原文") -> dict:
    first = (TODAY - timedelta(days=days)).isoformat()
    return {
        "count": 1,
        "status": status,
        "link": link,
        "layer": "KOS 流程",
        "first": first,
        "last": first,
        "sources": [[link or "SOMETASK-001", "abcd1234", text, first]],
    }


class UnackedProposalStaleTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-inbox-stale-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        # 默认 status pass 会调用 <work>/tools/kos-board.py——沙箱内放空壳桩
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "kos-board.py").write_text("#!/usr/bin/env python3\n",
                                            encoding="utf-8")
        # 一份真实终态报告（消费者必须能 open 到它）
        self.report = self.home / "PROBE-TASK-001" / "reports" / "code-r1.md"
        self.report.parent.mkdir(parents=True)
        self.report.write_text("DONE\nLucy, Executor（代码）部门; fixture.\n",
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

    def stale_topics(self, extra: int = 0) -> dict:
        topics = {"stale-topic-%d" % days: _topic("新", days, "KOS-PROBE-%03d" % days)
                  for days in STALE_DAYS}
        for index in range(extra):
            topics["bulk-topic-%02d" % index] = _topic(
                "新", 5, "KOS-BULK-%03d" % index)
        return topics

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([PY, "-B", str(TOOL), *args], capture_output=True,
                              text=True, timeout=120, env=dict(os.environ))

    def unacked_json(self) -> dict:
        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def snapshot(self) -> dict:
        out = {}
        for base, _dirs, files in os.walk(self.home):
            for name in files:
                path = Path(base) / name
                out[str(path.relative_to(self.home))] = hashlib.sha256(
                    path.read_bytes()).hexdigest()
        return out

    # --- 1. --unacked 不再注入合成条目 ---

    def test_unacked_json_has_no_synthetic_proposal_stale_entry(self) -> None:
        self.write_suggestions(self.stale_topics())
        payload = self.unacked_json()
        statuses = [entry["status"] for entry in payload["unacked"]]
        self.assertNotIn("PROPOSAL-STALE", statuses)
        rels = [entry["rel"] for entry in payload["unacked"]]
        self.assertNotIn(SYNTHETIC_REL, rels)
        self.assertFalse([rel for rel in rels if "PROPOSAL-STALE" in rel])

    def test_unacked_json_paths_are_real_openable_files(self) -> None:
        """消费方（kos-pm-next.py inbox）对每条 path 直接 open()。"""
        self.write_suggestions(self.stale_topics(extra=20))
        payload = self.unacked_json()
        self.assertTrue(payload["unacked"], "夹具应至少含 1 份真实报告")
        for entry in payload["unacked"]:
            path = Path(entry["path"])
            self.assertTrue(path.is_file(), "条目 path 不存在: %s" % path)
            with open(path, encoding="utf-8") as handle:
                self.assertTrue(handle.readline().strip())

    def test_unacked_text_has_no_proposal_stale_lines(self) -> None:
        self.write_suggestions(self.stale_topics())
        proc = self.run_poll("--unacked")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("PROPOSAL-STALE", proc.stdout)
        self.assertNotIn("提案 age=", proc.stdout)
        self.assertIn("PROBE-TASK-001", proc.stdout)

    # --- 2. 报告哈希 / 条目集合不被提案台账污染 ---

    def test_report_hashing_unaffected_by_stale_proposals(self) -> None:
        self.write_suggestions(self.stale_topics())
        payload = self.unacked_json()
        self.assertEqual(payload["count"], 1)
        entry = payload["unacked"][0]
        self.assertEqual(entry["rel"], "PROBE-TASK-001/reports/code-r1.md")
        self.assertEqual(entry["task"], "PROBE-TASK-001")
        self.assertEqual(entry["status"], "DONE")
        self.assertEqual(
            entry["sha256"],
            hashlib.sha256(self.report.read_bytes()).hexdigest())

    def test_aged_proposals_do_not_change_unacked_payload(self) -> None:
        """提案老化/编辑只影响汇总节，绝不新增/改写 --unacked 条目。"""
        self.write_suggestions({"stale-topic-0": _topic("新", 2, "KOS-PROBE-002")})
        before = self.unacked_json()
        self.write_suggestions({
            "stale-topic-0": _topic("需 Human 决定", 8, "KOS-PROBE-002",
                                    text="改过的意见原文"),
            "stale-topic-1": _topic("新", 3, "KOS-PROBE-003"),
        })
        after = self.unacked_json()
        self.assertEqual(before, after)

    # --- 3. 重复合成路径行（queue 刷屏根因）归零 ---

    def test_no_synthetic_path_spam_with_many_stale_proposals(self) -> None:
        self.write_suggestions(self.stale_topics(extra=45))
        self.assertEqual(len(self.stale_topics(extra=45)), 50)
        proc = self.run_poll("--unacked")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.count(SYNTHETIC_REL), 0)
        payload = self.unacked_json()
        self.assertEqual(
            json.dumps(payload, ensure_ascii=False).count(SYNTHETIC_REL), 0)

    # --- 4. 专属汇总节仍逐条、不重复地浮出 ---

    def test_stale_alerts_surface_once_in_dedicated_section(self) -> None:
        topics = self.stale_topics()
        self.write_suggestions(topics)
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("=== PROPOSAL-STALE 跨日开放提案（%d 条" % len(topics),
                      proc.stdout)
        bullet_lines = [line for line in proc.stdout.splitlines()
                        if line.startswith("- ") and "status=" in line]
        self.assertEqual(len(bullet_lines), len(topics))
        for topic in topics:
            self.assertEqual(
                sum(1 for line in bullet_lines if line.startswith("- %s |" % topic)), 1)
        self.assertIn("age=9天", proc.stdout)
        self.assertIn("section=观察与改进意见", proc.stdout)

    def test_fresh_and_terminal_proposals_stay_silent(self) -> None:
        self.write_suggestions({
            "fresh-topic": _topic("新", 0, "KOS-PROBE-900"),
            "closed-topic": _topic("已完成", 30, "KOS-PROBE-901"),
        })
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("PROPOSAL-STALE", proc.stdout)
        payload = self.unacked_json()
        self.assertEqual(payload["count"], 1)
        self.assertEqual(payload["unacked"][0]["task"], "PROBE-TASK-001")

    # --- 5. 只读红线 ---

    def test_read_only_never_mutates_work_dir(self) -> None:
        self.write_suggestions(self.stale_topics())
        before = self.snapshot()
        for args in (("--unacked",), ("--unacked", "--json"), (),
                     ("proposals",), ("proposals", "--json")):
            proc = self.run_poll(*args)
            self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse((self.home / "REPORT_ACK.json").exists())


if __name__ == "__main__":
    unittest.main()
