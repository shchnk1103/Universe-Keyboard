"""KOS-BLOCK-PRINT-FOOTER-001: kos-block.sh --print is the single send surface.

The generated block has always been 7 lines: the 5-line dispatch body plus the
two badge footer lines (claim / release). The docs lagged behind and the PM had
no way to print a ready-to-paste block, so footer lines got hand-copied and
sometimes dropped. These tests pin:

1. the block file keeps the 5-line body order and both footer lines;
2. `--print` writes exactly the block file to stdout (no chatter), so the
   printed text can be pasted as-is;
3. the default invocation still reports where the files were written.
"""
from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402


class KosBlockPrintFooterTests(unittest.TestCase):
    def setUp(self) -> None:
        self._saved = _kos_pm_next_fixture.install(set_roster=True)

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self._saved)

    def _run(self, tmp, extra=()):
        root = Path(tmp)
        pkg = root / "packet.md"
        auth = root / "auth.md"
        pkg.write_text("packet", encoding="utf-8")
        auth.write_text("authorized", encoding="utf-8")
        params = root / "params.txt"
        block = root / "block.txt"
        cmd = [
            "bash", str(KOS / "kos-block.sh"),
            "Cole（Executor（代码））", "step", str(pkg), str(params), str(block),
            "--task-dir", tmp, "--task-id", "TASK-X", "--active-step", "r1",
            "--role", "Executor（代码）部门", "--auth-path", str(auth),
            "--updated-by", "PM", *extra,
        ]
        result = subprocess.run(cmd, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result, block

    def test_block_has_five_line_body_then_claim_and_release_footer(self):
        with tempfile.TemporaryDirectory() as tmp:
            _, block = self._run(tmp)
            lines = block.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(lines), 7)
        self.assertEqual(lines[0], "任务：TASK-X")
        self.assertTrue(lines[1].startswith("角色："))
        self.assertTrue(lines[2].startswith("包路径："))
        self.assertTrue(lines[3].startswith("SHA-256："))
        self.assertEqual(lines[4], "授权，直接执行")
        # 尾注两行：本人领牌 / 本人交牌，缺一不可。
        self.assertTrue(lines[5].startswith("领取："))
        self.assertIn("本人原子领岗", lines[5])
        self.assertIn("TASK-X", lines[5])
        self.assertIn("交牌", lines[6])
        self.assertIn("TASK-X", lines[6])

    def test_print_emits_exactly_the_block_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            result, block = self._run(tmp, ("--print",))
            self.assertEqual(result.stdout, block.read_text(encoding="utf-8"))
            self.assertNotIn("已写", result.stdout)
            self.assertEqual(result.stdout.count("领取："), 1)
            self.assertEqual(result.stdout.count("授权，直接执行"), 1)

    def test_default_invocation_still_reports_written_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            result, _ = self._run(tmp)
            self.assertIn("已写", result.stdout)


if __name__ == "__main__":
    unittest.main()