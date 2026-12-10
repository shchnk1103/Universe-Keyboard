"""KOS-ACK-LINT-GATE-001: ack 在冻结前必须跑报告 lint。

契约（红测先行）：
- 终态报告 lint 不通过 ⇒ ack 失败（rc 1），stderr 逐行带 `LINT-GATE:` 前缀，
  并有一行 `ERROR: report fails lint ...`；且**不**写 REPORT_ACK.json（未冻结）。
- lint 通过的报告 ⇒ 正常 `ACKED`（rc 0）并写销账记录。
- `--no-lint-gate` ⇒ 跳过门禁，脏报告也能 ACKED（PM 例外通道）。
- `--reack` ⇒ 门禁一律跳过（PM 授权重冻结，可能涉及 grandfather 旧报告）。

全部用例在临时 KOS_PM_POLL_WORK_DIR 里跑，绝不触碰真实台账。
"""
from __future__ import annotations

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

# 有效但「脏」的终态报告：缺本人交牌收尾行（R4）——sandbox 内无 REPORT_ACK.json，
# R5 尾注按 grandfather 跳过，因此 R4 是唯一稳定触发项，正好用来验门禁。
DIRTY_BODY = "DONE\nSigner (Executor); runtime identity: Codex\n\n## 结论\n\n正文，无交牌行。\n"
# 干净报告：补齐本人交牌收尾行；附一个格式合法的 NEXT-HANDOFF 尾注（更贴近真实）。
CLEAN_BODY = (
    "DONE\nSigner (Executor); runtime identity: Codex\n\n## 结论\n\n正文。\n\n"
    "已交牌\n"
    "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
    "input=KOS-ACK-LINT-GATE-001/instructions/code-r1.md+" + "0" * 64 + "\n"
)


class AckLintGateTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-ack-lint-gate-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        self._tmp.cleanup()

    def write_report(self, task: str, body: str) -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / "code-r1.md"
        p.write_text(body, encoding="utf-8")
        return p

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(TOOL), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))

    def ack_book_exists(self) -> bool:
        return (self.home / "REPORT_ACK.json").is_file()

    # --- 1. 脏报告被门禁拦下、不冻结 ---

    def test_dirty_report_blocked_and_not_frozen(self) -> None:
        report = self.write_report("TASK-ACK-GATE-DIRTY", DIRTY_BODY)
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn("LINT-GATE:", proc.stderr)
        self.assertIn("ERROR: report fails lint", proc.stderr)
        self.assertFalse(self.ack_book_exists(),
                         "门禁失败时不得写 REPORT_ACK.json（不得冻结）")

    # --- 2. 干净报告正常销账 ---

    def test_clean_report_acked(self) -> None:
        report = self.write_report("TASK-ACK-GATE-CLEAN", CLEAN_BODY)
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertTrue(self.ack_book_exists())

    # --- 3. --no-lint-gate 豁免 ---

    def test_no_lint_gate_bypass_acks_dirty(self) -> None:
        report = self.write_report("TASK-ACK-GATE-BYPASS", DIRTY_BODY)
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)

    # --- 4. --reack 不因 lint 被拦 ---

    def test_reack_not_blocked_by_lint(self) -> None:
        report = self.write_report("TASK-ACK-GATE-REACK", CLEAN_BODY)
        self.assertEqual(self.run_poll("ack", str(report)).returncode, 0)
        # 改成脏内容（字节变化 ⇒ 漂移；同时必然 lint 失败）
        report.write_text(DIRTY_BODY, encoding="utf-8")
        proc = self.run_poll("ack", str(report), "--reack")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("REACKED", proc.stdout)


if __name__ == "__main__":
    unittest.main()
