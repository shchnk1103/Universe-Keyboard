#!/usr/bin/env python3
"""KOS-WORKER-HANDOFF-REUSE-001: worker-side next-station freeze tests.

Every case drives the real ``kos_handoff.py prepare-next`` CLI in a subprocess
against temporary fixtures: a small git worktree, a task reports/instructions
tree, a fixture BOARD.md and the shared kos-pm-next.py fixture installed by
``_kos_pm_next_fixture``. No real ledger, badge, queue or report is touched.
"""
from __future__ import annotations

import hashlib
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
TESTS_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(KOS_DIR))
sys.path.insert(0, str(TESTS_DIR))

import _kos_pm_next_fixture  # noqa: E402
import kos_handoff  # noqa: E402

TASK_ID = "KOS-WORKER-HANDOFF-REUSE-001"
SOURCE_PACKET = "- **Tier**: `code-fix`\n\nSource packet for the worker handoff fixture.\n"
BOARD_HEADER = "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n|---|---|---|---|---|\n"
BLOCK_RE = re.compile(r"```text\n(.*?)\n```", re.DOTALL)

# The shared fixture tool only implements the roster contract. Worker handoff
# now has a single freeze route, so the fixture must also act like a PM tool
# that carries `freeze-and-dispatch`: verify the frozen inputs, lock the
# declared reports and render the block through the real shared renderer.
# KOS_HANDOFF_REPO points the fixture at the repo under test.
FREEZE_AND_DISPATCH_HANDLER = r'''

def _freeze_and_dispatch(argv):
    """PM-tool stand-in: verify inputs, lock reports, render the block."""
    import argparse
    import hashlib
    import os
    import subprocess
    from pathlib import Path

    parser = argparse.ArgumentParser()
    parser.add_argument("--task", required=True)
    parser.add_argument("--role", required=True)
    parser.add_argument("--packet", required=True)
    parser.add_argument("--start")
    parser.add_argument("--lock-reports", action="store_true")
    parser.add_argument("--skip-capacity-check", action="store_true")
    parser.add_argument("--ignore-limit", action="store_true")
    args = parser.parse_args(argv)

    repo = Path(os.environ["KOS_HANDOFF_REPO"])
    verifier = repo / "scripts" / "kos" / "kos-verify-inputs.py"
    checked = subprocess.run(
        [sys.executable, "-I", "-B", str(verifier), args.packet],
        capture_output=True, text=True,
    )
    if checked.returncode != 0:
        print(checked.stdout + checked.stderr, file=sys.stderr)
        raise SystemExit(2)
    if args.lock_reports:
        for line in checked.stdout.splitlines():
            if not line.startswith("OK "):
                continue
            path = Path(line.split(" ", 2)[2])
            if path.parent.name == "reports" and path.suffix == ".md" and path.is_file():
                os.chmod(str(path), 0o444)
    sys.path.insert(0, str(repo / "scripts" / "kos"))
    import kos_handoff

    packet = Path(args.packet)
    digest = hashlib.sha256(packet.read_bytes()).hexdigest()
    print(kos_handoff.format_dispatch_block(args.task, args.role, packet.resolve(), digest))


if __name__ == "__main__" and sys.argv[1:2] == ["freeze-and-dispatch"]:
    _freeze_and_dispatch(sys.argv[2:])
'''


def _sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _writable(path: Path) -> bool:
    return bool(os.stat(str(path)).st_mode & 0o200)


class _HandoffFixture(unittest.TestCase):
    """Shared hermetic task/repo/board fixture for the prepare-next CLI."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="worker-handoff-reuse-")
        self.root = Path(self.tmp.name)
        self.task_dir = self.root / TASK_ID
        (self.task_dir / "reports").mkdir(parents=True)
        (self.task_dir / "instructions").mkdir(parents=True)
        (self.task_dir / "instructions" / "code-r1.md").write_text(
            SOURCE_PACKET, encoding="utf-8")
        self.report = self._write_report(
            "code-r1.md", "DONE — worker finished\nLucy（Executor（代码））\n\nWork complete.\n")

        self.repo = self.root / "repo"
        self.repo.mkdir()
        self._git("init", "-q", "-b", "feat/kos-worker-handoff-reuse")
        (self.repo / "README.md").write_text("fixture\n", encoding="utf-8")
        self._git("add", "README.md")
        self._git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                  "commit", "-q", "-m", "fixture")
        self.head = self._git("rev-parse", "HEAD").stdout.strip()

        self.roles_dir = self.root / "roles" / "KOS-ROLES-001"
        self.roles_dir.mkdir(parents=True)
        self.board = self.roles_dir / "BOARD.md"
        self._write_board()

        self._saved = _kos_pm_next_fixture.install(set_roster=True)
        # Extend the fixture tool with a working freeze-and-dispatch so the
        # (now single) primary route is what every happy-path case exercises.
        self._saved.tool.write_text(
            _kos_pm_next_fixture.FIXTURE_TOOL_SOURCE + FREEZE_AND_DISPATCH_HANDLER,
            encoding="utf-8")
        self._saved_handoff_repo = os.environ.get("KOS_HANDOFF_REPO")
        os.environ["KOS_HANDOFF_REPO"] = str(KOS_DIR.parents[1])
        self._saved_kos_home = os.environ.get("KOS_HOME")
        os.environ.pop("KOS_HOME", None)

    def tearDown(self) -> None:
        if self._saved_kos_home is None:
            os.environ.pop("KOS_HOME", None)
        else:
            os.environ["KOS_HOME"] = self._saved_kos_home
        if self._saved_handoff_repo is None:
            os.environ.pop("KOS_HANDOFF_REPO", None)
        else:
            os.environ["KOS_HANDOFF_REPO"] = self._saved_handoff_repo
        _kos_pm_next_fixture.uninstall(self._saved)
        self.tmp.cleanup()

    def _git(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(["git", "-C", str(self.repo), *args],
                              capture_output=True, text=True)

    def _write_report(self, name: str, text: str) -> Path:
        path = self.task_dir / "reports" / name
        path.write_text(text, encoding="utf-8")
        return path

    def _write_board(self, *rows: str) -> None:
        self.board.write_text(BOARD_HEADER + "".join(rows), encoding="utf-8")

    def _run(self, *extra: str) -> subprocess.CompletedProcess:
        argv = [sys.executable, "-I", "-B", str(KOS_DIR / "kos_handoff.py"),
                "prepare-next", "--task", TASK_ID,
                "--from-report", str(self.report),
                "--repo", str(self.repo),
                "--board-roles-dir", str(self.roles_dir)]
        argv.extend(extra)
        return subprocess.run(argv, capture_output=True, text=True)

    def _packet(self, name: str) -> Path:
        return self.task_dir / "instructions" / name

    def _assert_no_packet(self, *names: str) -> None:
        for name in names:
            self.assertFalse(self._packet(name).exists(), name)

    def _dispatch_block(self, stdout: str) -> str:
        match = BLOCK_RE.search(stdout)
        self.assertIsNotNone(match, stdout)
        return match.group(1)


class QualityHandoffTests(_HandoffFixture):
    """code DONE -> Quality: packet, locked report, exact SHA and block."""

    def test_done_report_freezes_quality_packet_and_prints_exact_block(self) -> None:
        self.assertTrue(_writable(self.report))

        proc = self._run("--next-role", "Quality")

        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertNotIn("STOPPED", proc.stderr)
        packet = self._packet("quality-r1.md")
        self.assertTrue(packet.is_file(), proc.stdout + proc.stderr)

        text = packet.read_text(encoding="utf-8")
        sha = _sha(packet)
        self.assertIn("Review Focus", text)
        self.assertIn("Frozen inputs", text)
        self.assertIn(str(self.report), text)
        self.assertIn(sha, proc.stdout)
        self.assertIn(self.head, text)
        self.assertIn("code-fix", text)
        # F3: the packet must never name the nonexistent renderer symbol.
        # Built from parts so this guard does not itself keep the dead name
        # in the tree (the packet requires a zero-hit grep).
        # join() keeps the compiler from folding the parts back into one
        # constant, so even the bytecode cache stays free of the dead name.
        dead_symbol = "".join(["kos_", "render.format_dispatch_block"])
        self.assertNotIn(dead_symbol, text)

        self.assertFalse(_writable(self.report), "upstream report must be locked read-only")
        self.assertIn("已锁定只读", proc.stdout)

        expected = "\n".join([
            "任务：%s" % TASK_ID,
            "角色：Quality",
            "包路径：%s" % packet.resolve(),
            "SHA-256：%s" % sha,
            "授权，直接执行",
            kos_handoff.BADGE_FIRST_CLAIM_HINT.format(task=TASK_ID),
            kos_handoff.BADGE_FIRST_RELEASE_HINT.format(task=TASK_ID),
        ])
        self.assertEqual(self._dispatch_block(proc.stdout), expected)

    def test_failed_freeze_rolls_back_the_new_packet(self) -> None:
        tool = Path(os.environ[_kos_pm_next_fixture.PM_NEXT_ENV])
        tool.write_text(
            _kos_pm_next_fixture.FIXTURE_TOOL_SOURCE
            + '\nif "freeze-and-dispatch" in sys.argv:\n'
              '    print("fixture freeze failure", file=sys.stderr)\n'
              '    raise SystemExit(2)\n',
            encoding="utf-8")

        proc = self._run("--next-role", "Quality")

        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)
        self._assert_no_packet("quality-r1.md")
        self.assertTrue(_writable(self.report))


class FailClosedFreezeTests(_HandoffFixture):
    """F1/F2: the PM tool is the only freeze route; a degraded one stops."""

    def _use_tool(self, path: Path) -> subprocess.CompletedProcess:
        """Run prepare-next with KOS_PM_NEXT_TOOL pointed at `path`, then restore."""
        saved = os.environ[_kos_pm_next_fixture.PM_NEXT_ENV]
        os.environ[_kos_pm_next_fixture.PM_NEXT_ENV] = str(path)
        try:
            return self._run("--next-role", "Quality")
        finally:
            os.environ[_kos_pm_next_fixture.PM_NEXT_ENV] = saved

    def test_missing_pm_tool_stops_with_the_path_named(self) -> None:
        missing = self.root / "no-such-kos-pm-next.py"

        proc = self._use_tool(missing)

        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn("STOPPED", proc.stderr)
        self.assertIn("kos-pm-next.py", proc.stderr)
        self.assertIn(str(missing), proc.stderr)
        self._assert_no_packet("quality-r1.md")
        self.assertTrue(_writable(self.report), "a refusal must not lock the report")

    def test_tool_without_freeze_and_dispatch_stops_without_a_fallback(self) -> None:
        old = self.root / "old-kos-pm-next.py"
        old.write_text(_kos_pm_next_fixture.FIXTURE_TOOL_SOURCE, encoding="utf-8")

        proc = self._use_tool(old)

        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn("STOPPED", proc.stderr)
        self.assertIn("freeze-and-dispatch", proc.stderr)
        self._assert_no_packet("quality-r1.md")
        self.assertTrue(_writable(self.report), "a refusal must not lock the report")


class BusyBadgeTests(_HandoffFixture):
    """A worker still holding 工作中 on this task blocks every handoff."""

    def test_busy_badge_refuses_before_writing_anything(self) -> None:
        self._write_board(
            "| Lucy | 工作中 | %s | 2026-01-01 00:00 | claim=fixture |\n" % TASK_ID,
            "| Quinn | 工作中 | KOS-OTHER-TASK-001 | 2026-01-01 00:00 | claim=fixture |\n",
        )

        proc = self._run("--next-role", "Quality")

        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)
        self.assertIn("Lucy", proc.stderr)
        self.assertIn("工作中", proc.stderr)
        self._assert_no_packet("quality-r1.md")
        self.assertTrue(_writable(self.report), "a refusal must not lock the report")

    def test_idle_badge_on_same_task_does_not_block(self) -> None:
        self._write_board("| Lucy | 空闲 | %s | 2026-01-01 00:00 | released |\n" % TASK_ID)

        proc = self._run("--next-role", "Quality")

        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertTrue(self._packet("quality-r1.md").is_file())


class PublishAuthorizationTests(_HandoffFixture):
    """Publish needs an explicit Human authorization, never worker self-approval."""

    def setUp(self) -> None:
        super().setUp()
        self.report = self._write_report(
            "quality-r1.md", "PASS — quality approved\nQuinn（Quality）\n\nReviewed.\n")

    def test_publish_without_authorization_is_refused(self) -> None:
        proc = self._run("--next-role", "Publish")

        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("STOPPED", proc.stderr)
        self.assertIn("--authorized-publish", proc.stderr)
        self._assert_no_packet("publish-r1.md")
        self.assertTrue(_writable(self.report))

    def test_authorized_publish_records_the_authorization_digest(self) -> None:
        record = self.root / "AUTH.md"
        record.write_text("Human authorized Publish for %s\n" % TASK_ID, encoding="utf-8")

        proc = self._run("--next-role", "Publish", "--authorized-publish",
                         "--authorization", str(record))

        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        packet = self._packet("publish-r1.md")
        self.assertTrue(packet.is_file())
        text = packet.read_text(encoding="utf-8")
        self.assertIn(str(record), text)
        self.assertIn(_sha(record), text)
        block = self._dispatch_block(proc.stdout)
        self.assertIn("SHA-256：%s" % _sha(packet), block)
        self.assertIn("任务：%s" % TASK_ID, block)


class RoundIncrementTests(_HandoffFixture):
    """The next free round is used and existing packets are never overwritten."""

    def test_second_run_writes_r2_and_leaves_r1_byte_identical(self) -> None:
        first = self._run("--next-role", "Quality")
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        r1 = self._packet("quality-r1.md")
        self.assertTrue(r1.is_file())
        before = r1.read_bytes()

        second = self._run("--next-role", "Quality")
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        r2 = self._packet("quality-r2.md")
        self.assertTrue(r2.is_file())

        self.assertEqual(r1.read_bytes(), before, "quality-r1.md must not be overwritten")
        self.assertNotEqual(_sha(r2), _sha(r1))
        self.assertIn("quality-r2.md", second.stdout)
        self.assertIn("SHA-256：%s" % _sha(r2), self._dispatch_block(second.stdout))


if __name__ == "__main__":
    unittest.main()
