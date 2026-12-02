"""Dispatch renderers use claimable roster roles and one shared footer."""
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import _kos_pm_next_fixture

KOS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(KOS))
import kos_handoff

spec = importlib.util.spec_from_file_location("kos_board_test", KOS / "kos-board.py")
board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(board)


class DispatchMemberRoleTests(unittest.TestCase):
    def setUp(self) -> None:
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)

    def test_pools_match_actual_roster_and_claim_predicate(self):
        pools = kos_handoff.load_department_pools()
        rows = dict(board.roster(str(KOS), roster_path=str(kos_handoff._default_roster_path())))
        expected = {"Executor（代码）", "Quality", "Preflight", "架构 / 设计", "Executor（记录/文档）"}
        rendered = set()
        for pool, people in pools.items():
            with self.subTest(pool=pool):
                block = kos_handoff.format_dispatch_block("TASK-1", pool, "/tmp/pkg", "a" * 64)
                role = block.splitlines()[1].removeprefix("角色：")
                rendered.add(role)
                self.assertIn(role, expected)
                self.assertFalse(role.endswith("部门"))
                self.assertTrue(all(board.role_matches(role, rows[p]) for p in people))
        self.assertEqual(rendered, expected)

    def test_shell_and_python_share_body_footer_and_current_role(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pkg = root / "packet.md"
            auth = root / "auth.md"
            pkg.write_text("packet", encoding="utf-8")
            auth.write_text("authorized", encoding="utf-8")
            params, block = root / "params", root / "block"
            cmd = ["bash", str(KOS / "kos-block.sh"), "Cole（Executor（代码））", "step", str(pkg), str(params), str(block),
                   "--task-dir", tmp, "--task-id", "TASK-1", "--active-step", "r1", "--role", "Executor（代码）部门",
                   "--auth-path", str(auth), "--updated-by", "PM"]
            result = subprocess.run(cmd, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = block.read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(lines), 7)
            self.assertEqual(lines[0], "任务：TASK-1")
            self.assertEqual(lines[4], "授权，直接执行")
            self.assertEqual(lines[5].count("本人原子领岗"), 1)
            self.assertEqual(lines[6].count("终态报告落盘后立即本人交牌"), 1)
            role = lines[1].split("：", 1)[1]
            self.assertEqual(json.loads((root / "CURRENT.json").read_text())["role"], role)
            self.assertEqual("\n".join(lines), kos_handoff.format_dispatch_block("TASK-1", role, pkg, lines[3].split("：", 1)[1]))


if __name__ == "__main__":
    unittest.main()
