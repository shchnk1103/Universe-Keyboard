#!/usr/bin/env python3
"""KOS-SINGLE-ENTRY-PHASE1B-001 (r4): board role alias resolution, one source.

After the hardcoded alias fallback was removed from ``kos-board.py``
(KOS-ROLE-VOCAB-ONE-SOURCE-001), ``kos_roles.py`` is the single role
vocabulary.  Two deployment modes are pinned here:

* sibling deployed — ``kos-board.py`` + ``kos_roles.py`` copied together:
  the historical pool alias (``code``) still resolves to
  ``Executor（代码）`` and the claim succeeds;
* sibling absent — resolution fails CLOSED: canonical member roles only,
  the alias claim is refused (exit 1, ``CLAIM: NONE``, board untouched),
  and the tool warns that alias resolution is disabled instead of silently
  carrying a second vocabulary copy that would drift from the roster.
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
BOARD_TOOL = KOS / "kos-board.py"
ROLES_TOOL = KOS / "kos_roles.py"
PY = sys.executable

ROSTER = """# roster
| name | role | holder | card |
|---|---|---|---|
| Lucy | Executor（代码） | Codex | Lucy.md |
"""

BOARD = "| name | badge | task | updated | notes |\n|---|---|---|---|---|\n"


class BoardSingleFileRoleAliasTests(unittest.TestCase):
    """Alias resolution follows the deployed sibling module, nothing else."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="board-single-file-")
        self.home = Path(self.tmp.name)
        roles = self.home / "KOS-ROLES-001"
        (roles / "roles").mkdir(parents=True)
        (roles / "roles" / "ROSTER.md").write_text(ROSTER, encoding="utf-8")
        (roles / "BOARD.md").write_text(BOARD, encoding="utf-8")
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "kos-board.py").write_bytes(BOARD_TOOL.read_bytes())

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _deploy_sibling_module(self) -> None:
        (self.home / "tools" / "kos_roles.py").write_bytes(ROLES_TOOL.read_bytes())

    def _claim(self, role: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [PY, "-I", "-B", str(self.home / "tools" / "kos-board.py"),
             "claim", "--role", role, "--task", "KOS-ALIAS-001"],
            env={**os.environ, "KOS_HOME": str(self.home)},
            capture_output=True, text=True, timeout=30,
        )

    def test_claim_resolves_code_alias_with_sibling_kos_roles(self) -> None:
        # Sibling module deployed: pool aliases keep working, read from kos_roles.
        self._deploy_sibling_module()
        result = self._claim("code")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("CLAIMED: Lucy", result.stdout)

    def test_claim_fails_closed_without_kos_roles(self) -> None:
        # Sibling module absent: the alias is NOT resolved and the claim is
        # refused cleanly — no crash, no silent alias match, board untouched.
        result = self._claim("code")
        combined = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, combined)
        self.assertNotIn("CLAIMED", result.stdout)
        self.assertIn("CLAIM: NONE", result.stderr)
        self.assertIn("alias resolution is disabled", combined)
        board = (self.home / "KOS-ROLES-001" / "BOARD.md").read_text(encoding="utf-8")
        self.assertNotIn("工作中", board)

    def test_canonical_role_still_claims_without_kos_roles(self) -> None:
        # Fail closed still accepts the canonical member role spelled exactly
        # as the roster spells it — the CLI degrades, it does not die.
        result = self._claim("Executor（代码）")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("CLAIMED: Lucy", result.stdout)


if __name__ == "__main__":
    unittest.main()
