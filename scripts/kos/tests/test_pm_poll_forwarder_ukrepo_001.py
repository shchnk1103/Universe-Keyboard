#!/usr/bin/env python3
"""KOS-PM-POLL-FORWARDER-FIX-001: UK_REPO-unset forwarder resolution.

`kos-pm-poll.py` imports the live board parser so badge-late detection stays
single-sourced. Phase 1b made that live entry an exec forwarder, so the
loader must read the *default repository* out of

    TARGET = os.path.join(os.environ.get("UK_REPO", "<repo>"), ...)

When UK_REPO is unset the old regex captured the trailing script name
("kos-board.py") as the repository, built a nonexistent path, and degraded
badge-late detection with BADGE-SCAN-SKIPPED. These tests pin the fix:

* the resolver picks the forwarder's default repo when UK_REPO is unset;
* an unresolvable forwarder fails closed (visible warning, no crash) instead
  of importing/executing the forwarder.

The tests drive the shipped CLI as a subprocess against a sandbox work dir;
they never touch the real ledger, board or live tools/ tree.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
TOOL = Path(os.environ.get("KOS_TEST_PM_POLL_TOOL", str(KOS / "kos-pm-poll.py")))
BOARD_TOOL_SRC = KOS / "kos-board.py"

BOARD_HEADER = (
    "# 岗位牌子\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n|---|---|---|---|---|\n"
)
ROSTER_HEADER = "# 岗位花名册\n| 名字 | 部门 |\n|---|---|\n"

# Same shape as docs/kos/phase1b-forwarders/*.py, with the default repo
# substituted so the test proves the *default* branch of the lookup.
FORWARDER = (
    "#!/usr/bin/env python3\n"
    '"""Forwarder: the authoritative copy lives in the repository."""\n'
    "import os, sys\n"
    'TARGET = os.path.join(os.environ.get("UK_REPO", {repo!r}), '
    '"scripts", "kos", "kos-board.py")\n'
    'os.execv(sys.executable, [sys.executable, "-I", "-B", TARGET, '
    "*sys.argv[1:]])\n"
)


class PmPollForwarderUkRepoTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-poll-forwarder-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        # pm-poll reads KOS_PM_POLL_WORK_DIR; the imported board module and
        # subprocess calls read KOS_HOME. Point both at the sandbox.
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        os.environ["KOS_HOME"] = str(self.home)
        # The bug only exists when the live entry is a forwarder and no
        # override is exported.
        os.environ.pop("UK_REPO", None)
        (self.home / "tools").mkdir()
        roles = self.home / "KOS-ROLES-001"
        (roles / "roles").mkdir(parents=True)
        (roles / "roles" / "ROSTER.md").write_text(
            ROSTER_HEADER + "| Lucy | Executor（代码） |\n", encoding="utf-8")
        (roles / "BOARD.md").write_text(BOARD_HEADER, encoding="utf-8")
        self.board = roles / "BOARD.md"
        self.now = time.time()

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        os.environ.pop("KOS_HOME", None)
        self._tmp.cleanup()

    # --- helpers -------------------------------------------------------

    def write_forwarder(self, default_repo: str) -> None:
        (self.home / "tools" / "kos-board.py").write_text(
            FORWARDER.format(repo=default_repo), encoding="utf-8")

    def claim_and_report(self) -> None:
        """A running claim whose task already has a DONE report (a finding)."""
        claim_dt = time.strftime("%Y-%m-%d %H:%M",
                                 time.localtime(self.now - 3600))
        with open(self.board, "a", encoding="utf-8") as fh:
            fh.write(f"| Lucy | 工作中 | KOS-DEMO-001 | {claim_dt} | "
                     f"claim={claim_dt} |\n")
        reports = self.home / "KOS-DEMO-001" / "reports"
        reports.mkdir(parents=True)
        report = reports / "code-r1.md"
        report.write_text("DONE\n\nbody\n", encoding="utf-8")
        os.utime(report, (self.now - 600, self.now - 600))

    def run_badge(self) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [PY, "-B", str(TOOL), "badge", "--json"],
            capture_output=True, text=True, timeout=120,
            env=dict(os.environ))

    # --- tests ---------------------------------------------------------

    def test_unset_uk_repo_uses_forwarder_default_repo(self) -> None:
        """Default repo from the forwarder resolves; badge scan stays live."""
        self.write_forwarder(str(REPO))
        self.claim_and_report()
        proc = self.run_badge()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("BADGE-SCAN-SKIPPED", proc.stderr)
        data = json.loads(proc.stdout)
        self.assertEqual(data["count"], 1)
        self.assertEqual(data["badge_late"][0]["task"], "KOS-DEMO-001")

    def test_missing_forwarder_target_fails_closed(self) -> None:
        """An unresolvable forwarder degrades visibly, never crashes."""
        absent = Path(self._tmp.name) / "no-such-repo"
        self.write_forwarder(str(absent))
        self.claim_and_report()
        proc = self.run_badge()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("BADGE-SCAN-SKIPPED", proc.stderr)
        self.assertEqual(json.loads(proc.stdout)["count"], 0)


if __name__ == "__main__":
    unittest.main()
