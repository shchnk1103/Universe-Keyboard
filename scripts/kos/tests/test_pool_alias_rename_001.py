"""KOS-POOL-ALIAS-RENAME-001: honest pool naming for the publish alias.

Ledger item (logged 2026-11-30 under PROPAGATE-005, status 新): the
`publish` preflight alias maps to the Executor（记录/文档）pool while a
literal "Publish 部门" lookup reported an empty pool — misleading at
dispatch time. Wendy/Sam share one pool; only the naming lied.

Contract under test:
- `--department publish` keeps working; its output/JSON labels the pool
  honestly as `Executor（记录/文档）部门 (publish alias)`; JSON gains a
  `pool` field naming the resolved real pool.
- Literal `--department "Publish 部门"` no longer returns a silent empty
  pool: it resolves via the alias table to the shared pool.
- A genuinely empty pool exits 2 with an explicit "pool has no members"
  message instead of a bare count (even with --require-free 0).
- Non-alias lookups keep their previous JSON `department` value exactly
  (e.g. "Quality"); other departments/aliases are unaffected.

All cases run against a temporary KOS_HOME seeded with the repo-canonical
tools; the real BOARD.md / QUEUE.json are never touched.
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
PREFLIGHT_TOOL = KOS / "kos-seat-preflight.py"
PY = sys.executable

DOCS_POOL = "Executor（记录/文档）"

ROSTER = """# 名册（试行）
| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Pete | Quality | Claude | Pete.md |
| Ivy | Quality | Claude | Ivy.md |
| Cole | Executor（代码） | Codex | Cole.md |
| Wendy | Executor（记录/文档） | Claude | Wendy.md |
| Sam | Executor（记录/文档） | Claude | Sam.md |
| Jack | PM | Human | Jack.md |
"""

BOARD_HEADER = """# 岗位牌子（领取角色时自动挂“工作中”，收尾运行 kos-role-release.sh 改回“空闲”）
| 名字 | 牌子 | 任务 | 更新时间 | 备注 |
|---|---|---|---|---|
"""


def init_home(root: Path) -> Path:
    """Fake KOS_HOME: all seats idle, empty board, no queue; seeded with the
    repo-canonical kos-board.py (preflight loads it from KOS_HOME/tools)."""
    home = root / "home"
    roles = home / "KOS-ROLES-001" / "roles"
    tools = home / "tools"
    roles.mkdir(parents=True)
    tools.mkdir(parents=True)
    (roles / "ROSTER.md").write_text(ROSTER, encoding="utf-8")
    (home / "KOS-ROLES-001" / "BOARD.md").write_text(BOARD_HEADER, encoding="utf-8")
    (tools / "kos-board.py").write_text(
        (KOS / "kos-board.py").read_text(encoding="utf-8"), encoding="utf-8")
    return home


def preflight(home: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [PY, "-B", str(PREFLIGHT_TOOL), *args],
        env={**os.environ, "KOS_HOME": str(home)},
        capture_output=True, text=True, timeout=120)


class PoolAliasRenameTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_publish_alias_labels_pool_honestly(self) -> None:
        r = preflight(self.home, "--department", "publish")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        # Text output labels the pool honestly instead of bare rows.
        self.assertIn("%s部门 (publish alias)" % DOCS_POOL, r.stdout)
        self.assertIn("FREE=2/2", r.stdout)
        j = preflight(self.home, "--department", "publish", "--json")
        self.assertEqual(j.returncode, 0, j.stdout + j.stderr)
        data = json.loads(j.stdout)
        self.assertEqual(data["pool"], DOCS_POOL)
        self.assertIn("publish alias", data["department"])
        self.assertEqual(data["free"], 2)
        self.assertEqual(data["total"], 2)

    def test_literal_publish_bumen_resolves_shared_pool(self) -> None:
        """The literal honest-name lookup no longer returns a silent empty pool."""
        r = preflight(self.home, "--department", "Publish 部门")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("FREE=2/2", r.stdout)
        self.assertIn("Wendy", r.stdout)
        self.assertIn("Sam", r.stdout)
        j = preflight(self.home, "--department", "Publish 部门", "--json")
        data = json.loads(j.stdout)
        self.assertEqual(data["pool"], DOCS_POOL)
        self.assertEqual(data["free"], 2)

    def test_unknown_pool_exits_2_with_explicit_message(self) -> None:
        """Genuinely zero members → explicit message, exit 2 even at require-free 0."""
        r = preflight(self.home, "--department", "NoSuchPool-XYZ",
                      "--require-free", "0")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("pool has no members", r.stderr)

    def test_non_alias_departments_keep_json_contract(self) -> None:
        """Existing JSON department value unchanged for literal pool names."""
        j = preflight(self.home, "--department", "Quality", "--json")
        self.assertEqual(j.returncode, 0, j.stdout + j.stderr)
        data = json.loads(j.stdout)
        self.assertEqual(data["department"], "Quality")
        self.assertEqual(data["pool"], "Quality")
        self.assertEqual(data["free"], 2)

    def test_code_alias_still_resolves(self) -> None:
        """Other aliases (code) keep resolving; rows unchanged."""
        r = preflight(self.home, "--department", "code")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("FREE=1/1", r.stdout)


if __name__ == "__main__":
    unittest.main()
