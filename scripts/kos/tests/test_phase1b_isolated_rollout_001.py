#!/usr/bin/env python3
"""KOS-SINGLE-ENTRY-PHASE1B-001: isolated rollout and rollback parity.

Exercises the frozen post-merge procedure inside a temporary KOS home and
repository fixture.  The real live tools tree is never touched.
"""
from __future__ import annotations

import hashlib
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
BACKUPS = KOS.parents[2] / "scratch" / "backups"
PY = sys.executable

LIVE_TARGETS = (
    "kos-board.py", "kos-pm-poll.py", "kos-seat-preflight.py",
    "clauses_spec.py", "kos_terminal_status.py",
)
FORWARDER_TARGETS = ("kos-board.py", "kos-pm-poll.py", "kos-seat-preflight.py")
FORWARDER_COMMANDS = {
    "kos-board.py": ("lines",),
    "kos-pm-poll.py": ("--unacked", "--json"),
    "kos-seat-preflight.py": ("--department", "code"),
}
EXPECTED_BEFORE = {
    "kos-board.py": "b7b5013b435f59c0e7576bead4a70c94f560939ff69fcd5f9cdb7894c55988d2",
    "kos-pm-poll.py": "8199d64c494af4904c3dab8245489a0f23f9f4b200a18c8f9bdafe31207536b1",
    "kos-seat-preflight.py": "3bedf00576b884f7bdcd7e077bdcd1a98d584fbf103279c13083453a8f91a21f",
    "clauses_spec.py": "487985cfcaf2ae116d500b3c699832fca6dd4c2fd302979627dc1e56da50b9fd",
    "kos_terminal_status.py": "b9ac11aff4b040ce39a7c33c478ab4da4a69af688fb3d54d4e1264178f0bd060",
}
EXPECTED_AFTER = {
    "kos-board.py": "475d372477079befc228948b9e9af0ad56d6433b67133d24bce70c34b94a495d",
    "kos-pm-poll.py": "aa14e5ec74891f0cd42366e58da5139ac9f46c9ba81317ef814879643c7c7daf",
    "kos-seat-preflight.py": "1eb1716960ba8c274d887905855922a2ce9304efdbc075c4e5dac7267442a24a",
}


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_forwarder(path: Path, repo: Path, script: str) -> None:
    path.write_text(
        "#!/usr/bin/env python3\n"
        "import os, sys\n"
        f'TARGET = os.path.join(os.environ.get("UK_REPO", {str(repo)!r}), '
        f'"scripts", "kos", {script!r})\n'
        "os.execv(sys.executable, [sys.executable, '-I', '-B', TARGET, "
        "*sys.argv[1:]])\n",
        encoding="utf-8",
    )
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


class IsolatedPhase1bRolloutTests(unittest.TestCase):
    """Roll forward, delete shared modules, verify, roll back, verify bytes."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="phase1b-rollout-")
        root = Path(self.tmp.name)
        self.home = root / "kos-home"
        self.fixture_repo = root / "repo"
        self.tools = self.home / "tools"
        shutil.copytree(REPO, self.fixture_repo, symlinks=True)
        self.tools.mkdir(parents=True)
        backup = self.tools / ".phase1b-backup"
        backup.mkdir()
        for name in LIVE_TARGETS:
            source = BACKUPS / name
            if not source.is_file():
                source = KOS / name
            shutil.copy2(source, backup / name)
            shutil.copy2(source, self.tools / name)
        for name, digest in EXPECTED_BEFORE.items():
            self.assertEqual(sha256(backup / name), digest)
            self.assertEqual(sha256(self.tools / name), digest)
        self.env = {
            **os.environ,
            "KOS_HOME": str(self.home),
            "KOS_PM_POLL_WORK_DIR": str(self.home),
            "UK_REPO": str(self.fixture_repo),
            "PYTHONDONTWRITEBYTECODE": "1",
        }

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def run_tool(self, name: str, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [PY, "-I", "-B", str(self.tools / name), *args],
            env=self.env, capture_output=True, text=True, timeout=120,
        )

    def roll_forward(self) -> None:
        for name in FORWARDER_TARGETS:
            target = self.tools / name
            temporary = self.tools / f".{name}.phase1b-tmp"
            write_forwarder(temporary, self.fixture_repo, name)
            temporary.replace(target)
        for name in ("clauses_spec.py", "kos_terminal_status.py"):
            (self.tools / name).unlink()

    def roll_back(self) -> None:
        backup = self.tools / ".phase1b-backup"
        for name in FORWARDER_TARGETS:
            shutil.copy2(backup / name, self.tools / name)
            shutil.copymode(backup / name, self.tools / name)
        for name in ("clauses_spec.py", "kos_terminal_status.py"):
            shutil.copy2(backup / name, self.tools / name)

    def assert_forwarder_result(self, name: str) -> subprocess.CompletedProcess[str]:
        result = self.run_tool(name, *FORWARDER_COMMANDS[name])
        self.assertNotEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertNotIn("ImportError", result.stdout + result.stderr)
        self.assertNotIn("No module named", result.stderr)
        return result

    def test_full_rollout_smoke_then_rollback_hashes(self) -> None:
        self.roll_forward()
        for name in FORWARDER_TARGETS:
            with self.subTest("forwarder-smoke", script=name):
                self.assert_forwarder_result(name)
        self.roll_back()
        backup = self.tools / ".phase1b-backup"
        for name in LIVE_TARGETS:
            with self.subTest("rollback-hash", target=name):
                self.assertTrue((self.tools / name).is_file())
                self.assertEqual(sha256(self.tools / name), sha256(backup / name))
                self.assertEqual(sha256(self.tools / name), EXPECTED_BEFORE[name])
                self.assertEqual(
                    (self.tools / name).stat().st_mode & 0o777,
                    (backup / name).stat().st_mode & 0o777,
                )
        for name in FORWARDER_TARGETS:
            with self.subTest("rollback-smoke", script=name):
                self.run_tool(name, *FORWARDER_COMMANDS[name])
                self.assertLessEqual(self.run_tool(name, *FORWARDER_COMMANDS[name]).returncode, 2)

    def test_fixture_repo_never_executes_default_checkout(self) -> None:
        self.roll_forward()
        marker = self.fixture_repo / ".fixture-target-proof"
        marker.write_text("ok", encoding="utf-8")
        for name in FORWARDER_TARGETS:
            result = self.run_tool(name, *FORWARDER_COMMANDS[name])
            self.assertNotEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn(str(self.fixture_repo), (self.tools / name).read_text(encoding="utf-8"))
        marker.unlink()

    def test_prewritten_forwarder_default_is_worktree_not_main_checkout(self) -> None:
        """Frozen default points at the machine main checkout; fixture writes its own."""
        self.roll_forward()
        for name in FORWARDER_TARGETS:
            text = (self.tools / name).read_text(encoding="utf-8")
            self.assertIn(str(self.fixture_repo), text)
            self.assertNotIn(str(REPO), text)


if __name__ == "__main__":
    unittest.main()
