#!/usr/bin/env python3
"""KOS-SINGLE-ENTRY-PHASE1B-001: preserve CLI aliases in single-file layout."""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
BOARD_TOOL = REPO / "scripts" / "kos" / "kos-board.py"
PY = sys.executable

ROSTER = """# roster
| name | role | holder | card |
|---|---|---|---|
| Lucy | Executor（代码） | Codex | Lucy.md |
"""


class BoardSingleFileRoleAliasTests(unittest.TestCase):
    """A live backup copied alone must still resolve historical pool aliases."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="board-single-file-")
        self.home = Path(self.tmp.name)
        roles = self.home / "KOS-ROLES-001"
        (roles / "roles").mkdir(parents=True)
        (roles / "roles" / "ROSTER.md").write_text(ROSTER, encoding="utf-8")
        (roles / "BOARD.md").write_text(
            "| name | badge | task | updated | notes |\n|---|---|---|---|---|\n",
            encoding="utf-8",
        )
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "kos-board.py").write_bytes(BOARD_TOOL.read_bytes())

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_claim_resolves_code_alias_without_kos_roles(self) -> None:
        result = subprocess.run(
            [PY, "-I", "-B", str(self.home / "tools" / "kos-board.py"),
             "claim", "--role", "code", "--task", "KOS-ALIAS-001"],
            env={**os.environ, "KOS_HOME": str(self.home)},
            capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("CLAIMED: Lucy", result.stdout)


if __name__ == "__main__":
    unittest.main()
