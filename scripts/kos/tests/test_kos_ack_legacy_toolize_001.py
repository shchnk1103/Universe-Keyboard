"""KOS-ACK-LEGACY-TOOLIZE-001: legacy-suffixed terminal first lines are ackable.

台账条目 legacy-suffixed-first-line-unackable（PM-LOG/problems-ledger.md）：
首行为历史尾缀终态（如 `DONE — <说明>` 而非裸 DONE）的报告被
kos-pm-poll.py ack 拒绝，成为永久未清告警。

契约（红测先行）：
- 首行以终态 token（DONE/STOPPED/PASS/FAIL/CHANGES_REQUESTED）开头、
  后跟分隔文本 → 按该 token 分类，ack 成功且销账记录标记 legacy；
- 裸终态首行行为不变：销账记录恰为 {sha256, acked_at}，无 legacy 键；
- 非终态首行（IN-PROGRESS 等）仍拒绝，不写销账记录；
- 冻结样例形状（KOS-POLL-TERMINAL-STATUS-FIX-DEPLOY-001 首行）可 ack。

全部用例在临时 KOS_WORK_DIR（KOS_PM_POLL_WORK_DIR）里跑，绝不触碰
真实 REPORT_ACK.json 与真实任务目录。TOOL 可用 KOS_TEST_PM_POLL_TOOL
覆盖，仅用于对照修复前行为。
"""
from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
TOOL = Path(os.environ.get("KOS_TEST_PM_POLL_TOOL", str(KOS / "kos-pm-poll.py")))

# 冻结样例（KOS-POLL-TERMINAL-STATUS-FIX-DEPLOY-001 reports/code-r1.md）首行原样
FROZEN_FIRST_LINE = "DONE — KOS-POLL-TERMINAL-STATUS-FIX-DEPLOY-001 code-r1"
FROZEN_TASK = "KOS-POLL-TERMINAL-STATUS-FIX-DEPLOY-001"
LEGACY_PREFIX_TOKENS = ("DONE", "STOPPED", "PASS", "FAIL", "CHANGES_REQUESTED")


def write_report(home: Path, task: str, filename: str, first_line: str) -> Path:
    d = home / task / "reports"
    d.mkdir(parents=True, exist_ok=True)
    p = d / filename
    p.write_text(
        first_line + "\n测试署名（Executor（代码）部门）\n\n## 结论\n\n正文。\n",
        encoding="utf-8")
    return p


def load_module(path: Path):
    spec = importlib.util.spec_from_file_location("kos_pm_poll_under_test", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class LegacyAckTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-ack-legacy-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        self._tmp.cleanup()

    # KOS-ACK-LINT-GATE-001：单份 ack 调用统一带 --no-lint-gate 隔离 lint 门禁
    # （本套只测首行终态/legacy 分类，门禁本身由 test_ack_lint_gate_001.py 覆盖）。
    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(TOOL), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))

    def ack_book(self) -> dict:
        ack_file = self.home / "REPORT_ACK.json"
        self.assertTrue(ack_file.is_file(), "REPORT_ACK.json not written")
        with open(ack_file, encoding="utf-8") as fh:
            return json.load(fh)

    # --- 冻结样例验收：尾缀首行可 ack 且标记 legacy ---

    def test_frozen_sample_shape_is_ackable_and_marked_legacy(self) -> None:
        report = write_report(self.home, FROZEN_TASK, "code-r1.md",
                              FROZEN_FIRST_LINE)
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("legacy", proc.stdout)
        entry = self.ack_book()["acked"][f"{FROZEN_TASK}/reports/code-r1.md"]
        self.assertEqual(entry.get("legacy"), True)
        self.assertIn("sha256", entry)
        self.assertIn("acked_at", entry)
        # 幂等：重复 ack → ACK-NOOP，不重复写记录
        proc2 = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc2.returncode, 0, proc2.stderr)
        self.assertIn("ACK-NOOP", proc2.stdout)

    def test_each_legacy_prefix_token_is_ackable_and_marked_legacy(self) -> None:
        for token in LEGACY_PREFIX_TOKENS:
            with self.subTest(token=token):
                report = write_report(self.home, f"TASK-{token}",
                                      "code-r1.md", f"{token} — 尾缀说明")
                proc = self.run_poll("ack", str(report), "--no-lint-gate")
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertIn("ACKED", proc.stdout)
                entry = self.ack_book()["acked"][
                    f"TASK-{token}/reports/code-r1.md"]
                self.assertEqual(entry.get("legacy"), True)

    # --- 裸首行行为不变 ---

    def test_bare_first_line_acks_without_legacy_key(self) -> None:
        report = write_report(self.home, "TASK-BARE", "code-r1.md", "DONE")
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertNotIn(" legacy", proc.stdout)
        entry = self.ack_book()["acked"]["TASK-BARE/reports/code-r1.md"]
        # KOS-ACK-LINT-GATE-001-REV2：裸首行记录现在还会带一个门禁状态键
        # （此处是 --no-lint-gate 绕过的 skip 标记），legacy 键仍然不得出现。
        self.assertEqual(sorted(entry), ["acked_at", "lint_gate", "sha256"])
        self.assertNotIn("legacy", entry)

    def test_bare_and_suffixed_same_token_yield_distinct_records(self) -> None:
        bare = write_report(self.home, "TASK-MIX", "bare.md", "PASS")
        suffixed = write_report(self.home, "TASK-MIX", "suffix.md",
                                "PASS — 历史尾缀")
        self.assertEqual(self.run_poll("ack", str(bare), "--no-lint-gate").returncode, 0)
        self.assertEqual(self.run_poll("ack", str(suffixed), "--no-lint-gate").returncode, 0)
        book = self.ack_book()["acked"]
        self.assertNotIn("legacy", book["TASK-MIX/reports/bare.md"])
        self.assertEqual(book["TASK-MIX/reports/suffix.md"].get("legacy"), True)

    # --- 非终态首行仍拒绝 ---

    def test_non_terminal_first_line_still_rejected(self) -> None:
        report = write_report(self.home, "TASK-PROG", "code-r1.md",
                              "IN-PROGRESS — 进行中摘要")
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("not a terminal-state report", proc.stderr)
        ack_file = self.home / "REPORT_ACK.json"
        self.assertFalse(ack_file.exists(), "rejected report must not be acked")

    def test_unknown_and_token_glued_first_lines_still_rejected(self) -> None:
        for first in ("DONEISH — 说明", "FAILed", "RANDOM", "DONE_NO_SEP"):
            with self.subTest(first=first):
                report = write_report(self.home, "TASK-BAD",
                                      f"{abs(hash(first))}.md", first)
                proc = self.run_poll("ack", str(report), "--no-lint-gate")
                self.assertEqual(proc.returncode, 1, proc.stdout)
                self.assertIn("not a terminal-state report", proc.stderr)

    # --- 阅办区（--unacked）：尾缀报告进入告警且可销账清除 ---

    def test_legacy_report_enters_unacked_then_ack_clears_it(self) -> None:
        report = write_report(self.home, FROZEN_TASK, "code-r1.md",
                              FROZEN_FIRST_LINE)
        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = json.loads(proc.stdout)
        self.assertEqual(data["count"], 1)
        self.assertEqual(data["unacked"][0]["status"], "DONE")
        self.assertEqual(data["unacked"][0]["rel"],
                         f"{FROZEN_TASK}/reports/code-r1.md")
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        after = json.loads(self.run_poll("--unacked", "--json").stdout)
        self.assertEqual(after["count"], 0)

    # --- 分类单元：token（非整行）驱动状态分类 ---

    def test_classify_first_line_unit(self) -> None:
        mod = load_module(TOOL)
        cases = {
            "DONE": ("DONE", False),
            "PASS": ("PASS", False),
            "FAIL": ("FAIL", False),
            "STOPPED": ("STOPPED", False),
            "CHANGES_REQUESTED": ("CHANGES_REQUESTED", False),
            "BLOCKED": ("BLOCKED", False),
            "PARTIAL": ("PARTIAL", False),
            "WAITING_CI": ("WAITING_CI", False),
            FROZEN_FIRST_LINE: ("DONE", True),
            "DONE — 说明": ("DONE", True),
            "STOPPED — x": ("STOPPED", True),
            "PASS: 冒号分隔": ("PASS", True),
            "DONE\t制表符": ("DONE", True),
            "IN-PROGRESS — 摘要": (None, False),
            "DONEISH": (None, False),
            "FAILed": (None, False),
            "DONE_": (None, False),
            "": (None, False),
        }
        for first, expected in cases.items():
            with self.subTest(first=first):
                self.assertEqual(mod.classify_first_line(first), expected)


if __name__ == "__main__":
    unittest.main()
