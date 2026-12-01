"""KOS-FROZEN-HASH-GUARD-TOOLIZE-001: frozen-hash drift guard for acked reports.

台账条目 report-revised-after-ack-frozen-hash-drift（背景事件 2026-11-29：
SUGGESTIONS-LOG 尾注编辑使报告 SHA 在 ack 后漂移，靠人手才发现）。

契约（红测先行）：
- ack 后改报告 → 每次 scan/status pass 重算磁盘 SHA-256 与 ack 冻结哈希比对，
  不匹配 ⇒ `--unacked` 输出标 `HASH-DRIFT`（含旧/新哈希），JSON 带
  hash_drift/ack_sha256 字段（菜单栏告警路径 kos-pm-next.py 消费该 JSON）；
- 未改动的已 ack 报告 → clean（unacked/drift 均零条目）；
- `drift` 子命令：只读列出全部漂移条目（旧/新 SHA），不写任何文件；
- `ack <report> --reack`：显式旗标才用新哈希重冻结并清漂移标志（REACKED）；
- 无 --reack 时漂移绝不被静默清除：普通 ack 对漂移报告拒绝（非零退出），
  `ack --all` 跳过漂移条目，销账记录保持旧哈希；
- legacy 标记与漂移检测正交：legacy 报告同样被检测，reack 后保留 legacy 标记。

全部用例在临时 KOS_PM_POLL_WORK_DIR 里跑，绝不触碰真实台账/告警。
TOOL 可用 KOS_TEST_PM_POLL_TOOL 覆盖，仅用于对照修复前行为。

KOS-ACK-LINT-GATE-001：本套用例聚焦「漂移/冻结」语义，单份 ack 统一带
--no-lint-gate 以隔离新增的 lint 门禁（门禁本身由 test_ack_lint_gate_001.py
覆盖，那里才测 lint 通过/失败/豁免三种路径）。
"""
from __future__ import annotations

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

BARE_FIRST = "DONE"
LEGACY_FIRST = "PASS — 历史尾缀说明"


class FrozenHashGuardTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-frozen-hash-guard-001-")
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

    def write_report(self, task: str, filename: str, first_line: str) -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / filename
        p.write_text(
            first_line + "\n测试署名（Executor（代码）部门）\n\n## 结论\n\n正文。\n",
            encoding="utf-8")
        return p

    @staticmethod
    def mutate_report(path: Path) -> None:
        with open(path, "a", encoding="utf-8") as fh:
            fh.write("\n尾注修订（ack 后追加）\n")

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(TOOL), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))

    def ack_book(self) -> dict:
        with open(self.home / "REPORT_ACK.json", encoding="utf-8") as fh:
            return json.load(fh)

    def acked_record(self, rel: str) -> dict:
        return self.ack_book()["acked"][rel]

    def drift_json(self) -> dict:
        proc = self.run_poll("drift", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    # --- 1. ack 后改报告 → 漂移被标 ---

    def test_mutated_acked_report_flagged_hash_drift(self) -> None:
        report = self.write_report("TASK-DRIFT", "code-r1.md", BARE_FIRST)
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        old_sha = self.acked_record("TASK-DRIFT/reports/code-r1.md")["sha256"]
        self.mutate_report(report)
        new_sha = subprocess.run(
            [PY, "-c",
             "import hashlib,sys;"
             "print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())",
             str(report)],
            capture_output=True, text=True, check=True).stdout.strip()
        self.assertNotEqual(old_sha, new_sha)

        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = json.loads(proc.stdout)
        self.assertEqual(data["count"], 1)
        entry = data["unacked"][0]
        self.assertEqual(entry["rel"], "TASK-DRIFT/reports/code-r1.md")
        self.assertEqual(entry["status"], "DONE")
        self.assertIs(entry["hash_drift"], True)
        self.assertEqual(entry["ack_sha256"], old_sha)
        self.assertEqual(entry["sha256"], new_sha)

        proc_text = self.run_poll("--unacked")
        self.assertEqual(proc_text.returncode, 0, proc_text.stderr)
        self.assertIn("HASH-DRIFT", proc_text.stdout)
        self.assertIn(old_sha[:12], proc_text.stdout)
        self.assertIn(new_sha[:12], proc_text.stdout)
        self.assertIn("TASK-DRIFT/reports/code-r1.md", proc_text.stdout)

    # --- 2. 未改动的 acked 报告 → clean ---

    def test_unmutated_acked_report_is_clean(self) -> None:
        report = self.write_report("TASK-CLEAN", "code-r1.md", BARE_FIRST)
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        unacked = json.loads(self.run_poll("--unacked", "--json").stdout)
        self.assertEqual(unacked["count"], 0)
        drift = self.drift_json()
        self.assertEqual(drift["count"], 0)
        self.assertEqual(drift["drift"], [])

    # --- 3. drift 子命令：只读列出旧/新 SHA ---

    def test_drift_subcommand_lists_old_and_new_sha_readonly(self) -> None:
        report = self.write_report("TASK-LIST", "code-r1.md", BARE_FIRST)
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        old_sha = self.acked_record("TASK-LIST/reports/code-r1.md")["sha256"]
        self.mutate_report(report)
        new_sha = subprocess.run(
            [PY, "-c",
             "import hashlib,sys;"
             "print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())",
             str(report)],
            capture_output=True, text=True, check=True).stdout.strip()

        ack_bytes_before = (self.home / "REPORT_ACK.json").read_bytes()
        proc = self.run_poll("drift")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("TASK-LIST/reports/code-r1.md", proc.stdout)
        self.assertIn(old_sha[:12], proc.stdout)
        self.assertIn(new_sha[:12], proc.stdout)
        data = self.drift_json()
        self.assertEqual(data["count"], 1)
        entry = data["drift"][0]
        self.assertEqual(entry["rel"], "TASK-LIST/reports/code-r1.md")
        self.assertEqual(entry["ack_sha256"], old_sha)
        self.assertEqual(entry["sha256"], new_sha)
        # 只读：drift 前后 REPORT_ACK.json 逐字节不变
        self.assertEqual((self.home / "REPORT_ACK.json").read_bytes(),
                         ack_bytes_before)

    # --- 4. --reack 用新哈希重冻结并清标志 ---

    def test_reack_refreezes_new_hash_and_clears_flag(self) -> None:
        report = self.write_report("TASK-REACK", "code-r1.md", BARE_FIRST)
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        old_sha = self.acked_record("TASK-REACK/reports/code-r1.md")["sha256"]
        self.mutate_report(report)
        new_sha = subprocess.run(
            [PY, "-c",
             "import hashlib,sys;"
             "print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())",
             str(report)],
            capture_output=True, text=True, check=True).stdout.strip()
        self.assertEqual(self.drift_json()["count"], 1)

        proc = self.run_poll("ack", str(report), "--reack")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("REACKED", proc.stdout)
        record = self.acked_record("TASK-REACK/reports/code-r1.md")
        self.assertEqual(record["sha256"], new_sha)
        self.assertNotEqual(record["sha256"], old_sha)
        self.assertEqual(self.drift_json()["count"], 0)
        unacked = json.loads(self.run_poll("--unacked", "--json").stdout)
        self.assertEqual(unacked["count"], 0)
        # 重冻结后普通 ack 幂等 no-op
        proc2 = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc2.returncode, 0, proc2.stderr)
        self.assertIn("ACK-NOOP", proc2.stdout)

    # --- 5. 无 --reack 时漂移不被静默清除 ---

    def test_plain_ack_refuses_drift_and_does_not_silently_clear(self) -> None:
        report = self.write_report("TASK-NO-SILENT", "code-r1.md", BARE_FIRST)
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        old_sha = self.acked_record("TASK-NO-SILENT/reports/code-r1.md")["sha256"]
        self.mutate_report(report)

        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("HASH-DRIFT", proc.stderr)
        self.assertIn("--reack", proc.stderr)
        record = self.acked_record("TASK-NO-SILENT/reports/code-r1.md")
        self.assertEqual(record["sha256"], old_sha)

        # ack --all 也不得清漂移：跳过漂移条目，记录保持旧哈希
        proc_all = self.run_poll("ack", "--all")
        self.assertEqual(proc_all.returncode, 0, proc_all.stderr)
        record = self.acked_record("TASK-NO-SILENT/reports/code-r1.md")
        self.assertEqual(record["sha256"], old_sha)
        self.assertEqual(self.drift_json()["count"], 1)

    # --- 6. legacy 报告漂移同样被检测（正交） ---

    def test_legacy_acked_report_drift_detected_and_reack_keeps_legacy(self) -> None:
        report = self.write_report("TASK-LEGACY-DRIFT", "code-r1.md",
                                   LEGACY_FIRST)
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        rel = "TASK-LEGACY-DRIFT/reports/code-r1.md"
        self.assertEqual(self.acked_record(rel).get("legacy"), True)
        old_sha = self.acked_record(rel)["sha256"]
        self.mutate_report(report)
        new_sha = subprocess.run(
            [PY, "-c",
             "import hashlib,sys;"
             "print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())",
             str(report)],
            capture_output=True, text=True, check=True).stdout.strip()

        drift = self.drift_json()
        self.assertEqual(drift["count"], 1)
        entry = drift["drift"][0]
        self.assertEqual(entry["rel"], rel)
        self.assertEqual(entry["ack_sha256"], old_sha)
        self.assertEqual(entry["sha256"], new_sha)
        self.assertIs(entry["legacy"], True)

        proc_text = self.run_poll("--unacked")
        self.assertIn("HASH-DRIFT", proc_text.stdout)

        proc_reack = self.run_poll("ack", str(report), "--reack")
        self.assertEqual(proc_reack.returncode, 0, proc_reack.stderr)
        record = self.acked_record(rel)
        self.assertEqual(record["sha256"], new_sha)
        self.assertEqual(record.get("legacy"), True)
        self.assertEqual(self.drift_json()["count"], 0)

    # --- 7. 默认 status pass 同样呈现漂移 ---

    def test_default_status_pass_surfaces_drift(self) -> None:
        report = self.write_report("TASK-STATUS", "code-r1.md", BARE_FIRST)
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        old_sha = self.acked_record("TASK-STATUS/reports/code-r1.md")["sha256"]
        self.mutate_report(report)
        proc = self.run_poll("--minutes", "60", "--repo", str(REPO))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("HASH-DRIFT", proc.stdout)
        self.assertIn("TASK-STATUS/reports/code-r1.md", proc.stdout)
        self.assertIn(old_sha[:12], proc.stdout)


if __name__ == "__main__":
    unittest.main()
