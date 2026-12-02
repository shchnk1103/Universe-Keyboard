"""KOS-BOARD-PARALLEL-LIMIT-SYNC-001: `lines` must read the configured parallel limit.

Problem (ledger topic board-parallel-limit-drift): the并行上限 实际由
`<KOS_HOME>/PARALLEL_LIMIT.json` 的 `limit` 决定（PM 调过），但 `kos-board.py lines`
把目标线数硬编码成 3。于是看板说「目标 3 线」，真实上限是 8 —— PM 按看板判断
「该补派几线」，就会少派 5 条。看板是派发决策的输入，输入错了决策就错了。

Contract under test:
- `lines` 默认线数 = `PARALLEL_LIMIT.json` 的 `limit`；
- 文件缺失 → 4（不是 3，也不报错）；
- 文件损坏 / `limit` 不是正整数 → 4（fail-safe，绝不让脏配置把线数变成 0 或负）；
- 显式 `--target N` 仍然覆盖配置（保留手测/临时调参能力）。

All cases run against a temporary KOS_HOME seeded with the repo-canonical
scripts/kos/kos-board.py; the live BOARD.md / QUEUE.json are never touched.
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
BOARD_TOOL = REPO / "scripts" / "kos" / "kos-board.py"
PY = sys.executable

ROSTER = """# 名册（试行）
| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Cole | Executor（代码） | Codex | Cole.md |
| Jack | PM | Human | Jack.md |
"""

BOARD_HEADER = """# 岗位牌子（领取角色时自动挂“工作中”，收尾运行 kos-role-release.sh 改回“空闲”）
| 名字 | 牌子 | 任务 | 更新时间 | 备注 |
|---|---|---|---|---|
"""


def init_home(root: Path) -> Path:
    """Fake KOS_HOME seeded with the repo-canonical kos-board.py."""
    home = root / "home"
    roles = home / "KOS-ROLES-001" / "roles"
    tools = home / "tools"
    roles.mkdir(parents=True)
    tools.mkdir(parents=True)
    (roles / "ROSTER.md").write_text(ROSTER, encoding="utf-8")
    (home / "KOS-ROLES-001" / "BOARD.md").write_text(BOARD_HEADER, encoding="utf-8")
    (tools / "kos-board.py").write_text(
        BOARD_TOOL.read_text(encoding="utf-8"), encoding="utf-8")
    return home


def lines(home: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [PY, "-B", str(home / "tools" / "kos-board.py"), "lines", *args],
        env={**os.environ, "KOS_HOME": str(home)},
        capture_output=True, text=True, timeout=120)


def write_limit(home: Path, payload) -> None:
    """payload=None deletes the file; otherwise it is written as JSON text."""
    path = home / "PARALLEL_LIMIT.json"
    if payload is None:
        if path.exists():
            path.unlink()
        return
    path.write_text(payload if isinstance(payload, str) else json.dumps(payload),
                    encoding="utf-8")


class BoardParallelLimitTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    # --- the configured limit is what the board reports ----------------------

    def test_limit_is_read_from_parallel_limit_json(self) -> None:
        # 真实形状：PM 把上限调到 8，看板仍说 3 —— 这就是本单存在的理由。
        write_limit(self.home, {"limit": 8})
        r = lines(self.home)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("目标 8 线", r.stdout)
        self.assertNotIn("目标 3 线", r.stdout)

    def test_missing_file_defaults_to_four(self) -> None:
        write_limit(self.home, None)
        r = lines(self.home)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("目标 4 线", r.stdout)

    # --- explicit --target still wins ---------------------------------------

    def test_explicit_target_overrides_configured_limit(self) -> None:
        write_limit(self.home, {"limit": 8})
        r = lines(self.home, "--target", "5")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("目标 5 线", r.stdout)

    # --- fail-safe: a broken config must never shrink the board -------------

    def test_malformed_json_falls_back_to_four(self) -> None:
        write_limit(self.home, "{oops not json")
        r = lines(self.home)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("目标 4 线", r.stdout)

    def test_non_integer_limit_falls_back_to_four(self) -> None:
        for payload in ({"limit": "8"}, {"limit": None}, {"limit": True}, {"nope": 8}):
            with self.subTest(payload=payload):
                write_limit(self.home, payload)
                r = lines(self.home)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertIn("目标 4 线", r.stdout, r.stdout)

    def test_non_positive_limit_falls_back_to_four(self) -> None:
        for payload in ({"limit": 0}, {"limit": -3}):
            with self.subTest(payload=payload):
                write_limit(self.home, payload)
                r = lines(self.home)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertIn("目标 4 线", r.stdout, r.stdout)


if __name__ == "__main__":
    unittest.main()
