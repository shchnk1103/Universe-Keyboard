"""KOS-DISK-THRESHOLD-ALERT-TOOLIZE-001: disk threshold alert in kos-pm-poll.py.

台账条目 storage-priority-no-tool-enforcement（背景：根分区 14Gi 可用低于
PM 手册 15Gi 存储优先阈值，回收仅因 PM 手动 df 才发生）。

契约（红测先行）：
- `disk` 子命令（只读）：输出当前可用 Gi 与活动档位（OK / LOW <20Gi /
  CRITICAL <15Gi）；`--json` 输出机器可读档位与字节数；
- 档位边界（注入假磁盘探测）：恰好 20Gi → OK；20Gi-1B → LOW；
  恰好 15Gi → LOW；15Gi-1B → CRITICAL（严格小于）；
- 默认 status pass：<20Gi 时输出 DISK-LOW 行（含精确 Gi）；OK 档完全静默
  （不新增任何行）；
- 菜单栏告警通道（`--unacked` 文本+JSON，kos-pm-next.py 消费）：
  仅 CRITICAL（<15Gi）注入一条 status=DISK-LOW 的合成告警条目，
  与 STOPPED/FAIL/HASH-DRIFT 同通道；LOW/OK 不进入该通道；
- 只读红线：磁盘探测只读 statvfs/注入桩，绝不解析 df 字符串、
  绝不执行任何回收/删除/清理动作、绝不写工作区任何文件。

全部用例在临时 KOS_PM_POLL_WORK_DIR 里跑，磁盘值经 KOS_PM_POLL_DISK_FAKE
注入（JSON 文件 {"available_bytes": N, "volume": "..."}），绝不触碰真实台账。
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
GIB = 1024 ** 3


class DiskThresholdAlertTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-disk-threshold-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        # 默认 status pass 会调用 <work>/tools/kos-board.py——沙箱内放空壳桩
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "kos-board.py").write_text("#!/usr/bin/env python3\n",
                                            encoding="utf-8")
        # 注入桩放在沙箱工作区外，"零写入"守卫才能覆盖真实告警路径
        self.fake_file = Path(self._tmp.name) / "fake-disk.json"

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        os.environ.pop("KOS_PM_POLL_DISK_FAKE", None)
        self._tmp.cleanup()

    # --- helpers ---

    def inject_disk(self, available_bytes: int) -> None:
        self.fake_file.write_text(
            json.dumps({"available_bytes": available_bytes,
                        "volume": "/fake/data-volume"}),
            encoding="utf-8")
        os.environ["KOS_PM_POLL_DISK_FAKE"] = str(self.fake_file)

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(TOOL), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))

    def run_disk_json(self, available_bytes: int) -> dict:
        self.inject_disk(available_bytes)
        proc = self.run_poll("disk", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def work_tree(self) -> set[str]:
        out: set[str] = set()
        for base, _dirs, files in os.walk(self.home):
            for name in files:
                out.add(os.path.relpath(os.path.join(base, name), self.home))
        return out

    # --- tier boundaries (injected fake disk probe) ---

    def test_tier_ok_at_exactly_20_gib(self) -> None:
        self.assertEqual(self.run_disk_json(20 * GIB)["tier"], "OK")

    def test_tier_low_just_below_20_gib(self) -> None:
        self.assertEqual(self.run_disk_json(20 * GIB - 1)["tier"], "LOW")

    def test_tier_low_at_exactly_15_gib(self) -> None:
        self.assertEqual(self.run_disk_json(15 * GIB)["tier"], "LOW")

    def test_tier_critical_just_below_15_gib(self) -> None:
        self.assertEqual(self.run_disk_json(15 * GIB - 1)["tier"], "CRITICAL")

    def test_disk_json_reports_bytes_and_volume(self) -> None:
        data = self.run_disk_json(10 * GIB)
        self.assertEqual(data["available_bytes"], 10 * GIB)
        self.assertEqual(data["volume"], "/fake/data-volume")
        self.assertAlmostEqual(data["available_gi"], 10.0, places=6)

    def test_disk_text_output_shows_gi_and_tier(self) -> None:
        self.inject_disk(10 * GIB)
        proc = self.run_poll("disk")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("CRITICAL", proc.stdout)
        self.assertIn("10.00Gi", proc.stdout)

    # --- default status pass ---

    def test_status_pass_ok_tier_silent(self) -> None:
        # 前置正向断言（实现前必红）：注入值确实落在 OK 档
        self.assertEqual(self.run_disk_json(50 * GIB)["tier"], "OK")
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("DISK-LOW", proc.stdout)

    def test_status_pass_low_shows_disk_low_line_with_exact_gi(self) -> None:
        self.inject_disk(14 * GIB)
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("DISK-LOW", proc.stdout)
        self.assertIn("14.00Gi", proc.stdout)

    def test_status_pass_critical_shows_disk_low_line(self) -> None:
        self.inject_disk(9 * GIB)
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("DISK-LOW", proc.stdout)

    # --- menu-bar alert channel (--unacked, consumed by kos-pm-next.py) ---

    def unacked_json(self) -> dict:
        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_unacked_json_critical_enters_alert_channel(self) -> None:
        self.inject_disk(10 * GIB)
        payload = self.unacked_json()
        disk_entries = [e for e in payload["unacked"]
                        if e.get("status") == "DISK-LOW"]
        self.assertEqual(len(disk_entries), 1)
        entry = disk_entries[0]
        # 消费方 report_keys 只要求 rel/sha256 是字符串（快照键合法）
        self.assertIsInstance(entry["rel"], str)
        self.assertIsInstance(entry["sha256"], str)
        self.assertTrue(entry["disk_alert"])
        self.assertAlmostEqual(entry["available_gi"], 10.0, places=6)
        self.assertEqual(entry["tier"], "CRITICAL")

    def test_unacked_low_and_ok_do_not_enter_alert_channel(self) -> None:
        for gib, tier in ((19, "LOW"), (25, "OK")):
            # 前置正向断言（实现前必红）：注入值确实落在预期档位
            self.assertEqual(self.run_disk_json(gib * GIB)["tier"], tier)
            payload = self.unacked_json()
            self.assertFalse(
                [e for e in payload["unacked"]
                 if e.get("status") == "DISK-LOW"],
                f"{gib}Gi ({tier}) must not trigger the menu-bar alert path")

    def test_unacked_text_critical_shows_disk_low_line(self) -> None:
        self.inject_disk(10 * GIB)
        proc = self.run_poll("--unacked")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("DISK-LOW", proc.stdout)
        self.assertIn("10.00Gi", proc.stdout)

    # --- read-only red line ---

    def test_disk_alert_writes_nothing_to_work_dir(self) -> None:
        before = self.work_tree()
        self.inject_disk(10 * GIB)
        for args in (("disk",), ("disk", "--json"),
                     ("--unacked",), ("--unacked", "--json"), ()):
            proc = self.run_poll(*args)
            self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.work_tree(), before,
                         "alert path must be read-only: no file written")

    def test_real_probe_without_fake_env_succeeds(self) -> None:
        os.environ.pop("KOS_PM_POLL_DISK_FAKE", None)
        proc = self.run_poll("disk")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("DISK", proc.stdout)
        self.assertIn("Gi", proc.stdout)


if __name__ == "__main__":
    unittest.main()
