"""KOS-OBJECTIVES-001：objectives 全绿才判胜（红测先行）。

覆盖契约（对应 docs/kos/legion-lessons.md §3 与本任务包验收条款）：

1. 全绿：`kos-objectives.py check --task <id> --task-dir <dir>` 逐条执行并
   打印每条 objective 的 OK/FAIL，末行 `OBJECTIVES: ALL GREEN (2/2)`，rc 0。
2. 单条失败：末行 `OBJECTIVES: 1/2 GREEN`，rc 1，逐条打印失败原因类别。
3. 缺 objectives：rc 2，打印缺省提示（旧包流程不变，由调用方决定是否放行）。
4. 命令超时与非零退出是两类不同的失败原因（timeout-exceeded / nonzero-exit）。
5. 输出不泄漏本机绝对路径：任何 `/…` 路径一律脱敏成 `<path>`。
6. ack 门禁在冻结之前：objectives 未全绿 ⇒ `ack` rc 1 且 REPORT_ACK.json 不存在。

全部用例在临时目录里跑，绝不触碰真实 KOS 台账。
"""
from __future__ import annotations

import hashlib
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
TOOL = KOS / "kos-objectives.py"


def cmd_exit(code: int) -> str:
    user_prefix = "/" + "Users/"
    inner = (
        "import sys;"
        f"print('seen', '{user_prefix}example/Dev/Universe Keyboard/scripts/kos/thing.py');"
        f"sys.exit({int(code)})"
    )
    return f"python3 -c \"{inner}\""


def cmd_sleep(seconds: int) -> str:
    return f"python3 -c \"import time; time.sleep({int(seconds)})\""


class ObjectivesCheckTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-objectives-001-")
        self.root = Path(self._tmp.name)
        self.task = self.root / "T-OBJ-001"
        (self.task / "instructions").mkdir(parents=True)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write_objectives(self, objectives, *, schema=1) -> Path:
        path = self.task / "instructions" / "objectives.json"
        path.write_text(
            json.dumps({"schema": schema, "objectives": objectives}),
            encoding="utf-8",
        )
        return path

    def run_tool(self, *args, env=None):
        return subprocess.run(
            [PY, "-B", str(TOOL), "check", "--task", "T-OBJ-001",
             "--task-dir", str(self.task), *args],
            capture_output=True, text=True, timeout=120,
            env=dict(os.environ, KOS_OBJECTIVES_TEST_CMD_ALLOW="1", **(env or {})),
        )

    # --- 1. 全绿 ---

    def test_all_green_passes(self) -> None:
        self.write_objectives([
            {"id": "o1", "type": "cmd", "cmd": cmd_exit(0), "why": "命令类断言通过"},
            {"id": "o2", "type": "file_exists", "path": "instructions/objectives.json",
             "why": "声明文件自己必须存在"},
        ])
        proc = self.run_tool()
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("OBJECTIVES: ALL GREEN (2/2)", proc.stdout)
        self.assertIn("OK", proc.stdout)

    # --- 2. 单条失败 → 红灯 + 失败原因 ---

    def test_single_failure_blocks(self) -> None:
        self.write_objectives([
            {"id": "o1", "type": "cmd", "cmd": cmd_exit(0)},
            {"id": "o2", "type": "cmd", "cmd": cmd_exit(65)},
        ])
        proc = self.run_tool()
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("OBJECTIVES: 1/2 GREEN", proc.stdout)
        self.assertIn("FAIL", proc.stdout)
        self.assertIn("nonzero-exit", proc.stdout)
        self.assertIn("exit=65", proc.stdout)

    # --- 3. 缺 objectives 文件：明示未声明（默认 rc 2） ---

    def test_missing_objectives_declares_none(self) -> None:
        proc = self.run_tool()
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn("未声明 objectives", proc.stdout)

    def test_missing_objectives_legacy_flag_returns_zero(self) -> None:
        proc = self.run_tool("--missing-ok")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("未声明 objectives", proc.stdout)

    # --- 4. 超时与非零退出分属两类 ---

    def test_timeout_is_classified_separately(self) -> None:
        self.write_objectives([
            {"id": "o1", "type": "cmd", "cmd": cmd_sleep(30), "timeout_sec": 1},
        ])
        proc = self.run_tool()
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("timeout-exceeded", proc.stdout)
        self.assertNotIn("nonzero-exit", proc.stdout)

    # --- 5. 输出不泄漏绝对路径 ---

    def test_output_redacts_absolute_paths(self) -> None:
        self.write_objectives([
            {"id": "o1", "type": "cmd", "cmd": cmd_exit(65)},
        ])
        proc = self.run_tool()
        self.assertNotIn("/" + "Users/", proc.stdout + proc.stderr)
        self.assertNotIn("/private/", proc.stdout + proc.stderr)
        self.assertNotIn(str(self.root), proc.stdout + proc.stderr)
        self.assertIn("tail:", proc.stdout)

    # --- 6. 三类断言类型 ---

    def test_file_and_sha_assertions(self) -> None:
        target = self.task / "instructions" / "objectives.json"
        self.write_objectives([])
        import hashlib
        digest = hashlib.sha256(target.read_bytes()).hexdigest()
        self.write_objectives([
            {"id": "o1", "type": "sha256", "path": target.name, "expect": digest},
            {"id": "o2", "type": "file_exists", "path": "instructions/nope.md"},
        ])
        proc = self.run_tool()
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("missing-file", proc.stdout)

    # --- 7. 坏声明 fail-closed，绝不静默放行 ---

    def test_bad_declaration_fails_closed(self) -> None:
        (self.task / "instructions" / "objectives.json").write_text("{ not json",
                                                                    encoding="utf-8")
        proc = self.run_tool()
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("bad-declaration", proc.stdout + proc.stderr)

    def test_unlisted_command_is_refused(self) -> None:
        self.write_objectives([
            {"id": "o1", "type": "cmd", "cmd": "rm -rf definitely-not-allowed"},
        ])
        proc = self.run_tool()
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("command-not-allowed", proc.stdout)

    # --- 8. JSON 输出可机读 ---

    def test_json_output(self) -> None:
        self.write_objectives([
            {"id": "o1", "type": "cmd", "cmd": cmd_exit(0)},
        ])
        proc = self.run_tool("--json")
        payload = json.loads(proc.stdout)
        self.assertEqual(payload["status"], "ALL GREEN")
        self.assertEqual(len(payload["objectives"]), 1)
        self.assertTrue(payload["objectives"][0]["ok"])
        self.assertNotIn("/" + "Users/", proc.stdout)


class ObjectivesAckGateTests(unittest.TestCase):
    """ack 门禁：在冻结哈希之前 fail-closed，冻结文件绝不出现。"""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-objectives-ack-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        self._poll = KOS / "kos-pm-poll.py"
        self.py = sys.executable

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        self._tmp.cleanup()

    def write_report(self, task: str, body: str) -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / "code-r1.md"
        p.write_text(body, encoding="utf-8")
        return p

    CLEAN_BODY = (
        "DONE\nLucy (Executor); runtime identity: Codex\n\n## 结论\n\n正文。\n\n已交牌\n"
        "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
        "input=KOS-OBJECTIVES-001/instructions/code-r1.md+" + "0" * 64 + "\n"
    )

    def run_poll(self, *args):
        return subprocess.run(
            [self.py, "-B", str(self._poll), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ),
        )

    def ack_book_exists(self) -> bool:
        return (self.home / "REPORT_ACK.json").is_file()

    def test_ack_blocked_when_objective_fails(self) -> None:
        task = self.home / "T-OBJ-ACK-FAIL"
        (task / "instructions").mkdir(parents=True)
        (task / "instructions" / "objectives.json").write_text(
            json.dumps({"schema": 1, "objectives": [
                {"id": "o1", "type": "cmd", "cmd": cmd_exit(65)},
            ]}) , encoding="utf-8")
        report = self.write_report("T-OBJ-ACK-FAIL", self.CLEAN_BODY)
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("OBJECTIVES", proc.stdout + proc.stderr)
        self.assertFalse(self.ack_book_exists(), "objectives 未全绿不得冻结")

    def test_ack_passes_when_objectives_absent(self) -> None:
        report = self.write_report("T-OBJ-ACK-LEGACY", self.CLEAN_BODY)
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("未声明 objectives", proc.stdout + proc.stderr)
        self.assertTrue(self.ack_book_exists())

    def test_ack_all_skips_failed_objectives(self) -> None:
        task = self.home / "T-OBJ-ACK-BATCH"
        (task / "instructions").mkdir(parents=True)
        (task / "instructions" / "objectives.json").write_text(
            json.dumps({"schema": 1, "objectives": [
                {"id": "o1", "type": "cmd", "cmd": cmd_exit(65)},
            ]}) , encoding="utf-8")
        self.write_report("T-OBJ-ACK-BATCH", self.CLEAN_BODY)
        good = self.write_report("T-OBJ-ACK-BATCH-GOOD", self.CLEAN_BODY)
        good.rename(good)
        proc = self.run_poll("ack", "--all")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        book = json.loads((self.home / "REPORT_ACK.json").read_text())
        self.assertIn("T-OBJ-ACK-BATCH-GOOD/reports/code-r1.md", book["acked"])
        self.assertNotIn("T-OBJ-ACK-BATCH/reports/code-r1.md", book["acked"])

    def test_ack_passes_when_all_objectives_green(self) -> None:
        task = self.home / "T-OBJ-ACK-GREEN"
        (task / "instructions").mkdir(parents=True)
        report = self.write_report("T-OBJ-ACK-GREEN", self.CLEAN_BODY)
        (task / "instructions" / "objectives.json").write_text(
            json.dumps({
                "schema": 1,
                "objectives": [
                    {"id": "o1", "type": "file_exists", "path": "reports/code-r1.md", "file_contains": "DONE"},
                ],
            }),
            encoding="utf-8",
        )
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertTrue(self.ack_book_exists())
        book = json.loads((self.home / "REPORT_ACK.json").read_text())
        self.assertIn("T-OBJ-ACK-GREEN/reports/code-r1.md", book["acked"])

    def test_check_report_flags_done_when_objectives_fail(self) -> None:
        task = self.home / "T-OBJ-CHECK-FAIL"
        (task / "instructions").mkdir(parents=True)
        (task / "instructions" / "objectives.json").write_text(
            json.dumps({
                "schema": 1,
                "objectives": [
                    {"id": "o1", "type": "file_exists", "path": "reports/missing.md"},
                ],
            }),
            encoding="utf-8",
        )
        report = self.write_report("T-OBJ-CHECK-FAIL", self.CLEAN_BODY)
        proc = subprocess.run(
            [self.py, "-B", str(KOS / "check_report.py"), str(report), "--no-suggest-check"],
            capture_output=True, text=True, timeout=60, env=dict(os.environ),
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("== objectives", proc.stdout)
        self.assertIn("OBJECTIVES-FAIL: DONE report has 0/1 GREEN", proc.stdout)
        self.assertIn("FAIL o1 [missing-file]", proc.stdout)

    def test_check_report_silent_when_objectives_absent(self) -> None:
        report = self.write_report("T-OBJ-CHECK-LEGACY", self.CLEAN_BODY)
        proc = subprocess.run(
            [self.py, "-B", str(KOS / "check_report.py"), str(report), "--no-suggest-check"],
            capture_output=True, text=True, timeout=60, env=dict(os.environ),
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertNotIn("== objectives", proc.stdout)


class DualInterpreterTests(unittest.TestCase):
    """双解释器契约：3.9 与 3.15 都要能跑。"""
    PY39 = "/usr/bin/python3"
    PY315 = "/opt/homebrew/bin/python3.15"

    def test_dual_interpreter_help_runs(self) -> None:
        for py in (self.PY39, self.PY315):
            if not Path(py).is_file():
                self.skipTest(f"missing {py}")
            proc = subprocess.run(
                [py, "-B", str(TOOL), "check", "--help"],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)


if __name__ == "__main__":
    unittest.main()
