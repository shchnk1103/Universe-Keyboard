#!/usr/bin/env python3
"""KOS-DISPATCH-ONE-COMMAND-001: single-command dispatch orchestrator.

The PM previously ran five manual steps per dispatch: write the packet
file, write params.txt, write the authorization receipt, register
CURRENT.json, and copy the block into chat. Omitting any one produced a
STOPPED report from a worker who did nothing wrong.

This test covers kos-dispatch-one.py — ONE command that does the whole
sequence and refuses to proceed if any step fails. Tests run in /tmp
isolation; no real KOS ledger is touched. Paths are assembled from parts
so the no-local-paths ratchet stays satisfied.

Every failure case asserts BOTH halves of the fail-closed contract:
  (a) the failing step name is reported (``step=<name>``), and
  (b) the task directory holds no residue left by this run.
A residue assertion that only checks the exit code is what let the
REV2 findings slip through, so ``_residual_files`` is the primary
assertion in every failure case below.
"""
from __future__ import annotations

# Roster fixture shared with the O95/O207 dispatch-unify test suite.
FIXTURE_ROSTER = """# 名册（KOS-DISPATCH-ONE-COMMAND-001 测试夹具）
| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Jack | PM | Fixture | Jack.md |
| Pete | Preflight | Fixture | Pete.md |

## 部门池与流转规则（测试夹具）

| 部门池 | 全员名单 | 对应单卡 |
|---|---|---|
| Preflight 部门 | Pete、Reed | Pete.md、Reed.md |
| Executor（代码）部门 | Cole、Lucy、Ivy | Cole.md、Lucy.md、Ivy.md |
| Executor（文档）部门 | Sam、Wendy | Sam.md、Wendy.md |
| Quality 部门 | Quinn、Maya | Quinn.md、Maya.md |
| Publish 部门 | Wendy、Sam | Wendy.md、Sam.md |
| 架构 / 设计 部门 | Nick、Alex | Nick.md、Alex.md |
"""
import argparse
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(KOS_DIR))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402

# The five artifacts a completed dispatch must leave in the task directory.
# .CURRENT.lock is a lock handle, not an artifact, and is excluded.
FULL_INVENTORY = [
    "CURRENT.json",
    "authorization.txt",
    "dispatch-block.txt",
    "instructions/code-r1.md",
    "params.txt",
]


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _sha256(path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def _run_one(script: str, args: list, env: dict | None = None):
    """Run kos-dispatch-one.py in a subprocess (isolated -I)."""
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    if env:
        merged.update(env)
    return subprocess.run(
        [sys.executable, "-I", "-B", str(KOS_DIR / script), *args],
        capture_output=True, text=True, env=merged,
    )


def _residual_files(task_dir) -> list:
    """Every file under a task dir, recursively, as sorted relative names.

    Excludes .CURRENT.lock (a lock handle that survives by design). A task
    dir that does not exist holds no residue, so it returns []. This is the
    assertion that distinguishes a clean rollback from a half-written dir.
    """
    root = Path(task_dir)
    if not root.is_dir():
        return []
    names = [
        p.relative_to(root).as_posix()
        for p in root.rglob("*")
        if p.is_file() and p.name != ".CURRENT.lock"
    ]
    return sorted(names)


def _load_dispatch_module():
    """Import kos-dispatch-one.py by path.

    The module filename contains hyphens, so it cannot be imported by name;
    spec_from_file_location is the only way to reach its functions for the
    in-process injection that has no CLI trigger.
    """
    path = KOS_DIR / "kos-dispatch-one.py"
    spec = importlib.util.spec_from_file_location(
        "kos_dispatch_one_under_test", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class _RosterEnvMixin(unittest.TestCase):
    """Inject /tmp roster + kos-pm-next fixture for department-pool resolution."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        roster = Path(self.tmp.name) / "ROSTER.md"
        roster.write_text(FIXTURE_ROSTER, encoding="utf-8")
        self.roster_env = {"KOS_ROSTER": str(roster)}
        self._old = os.environ.get("KOS_ROSTER")
        os.environ["KOS_ROSTER"] = str(roster)
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)
        if self._old is None:
            os.environ.pop("KOS_ROSTER", None)
        else:
            os.environ["KOS_ROSTER"] = self._old
        self.tmp.cleanup()


class OneCommandHappyPathTests(_RosterEnvMixin):
    """Happy path: --task / --department / --packet / --authorization produces
    a complete task directory with all five artifacts, and the printed block's
    SHA-256 matches a freshly measured file."""

    def setUp(self) -> None:
        super().setUp()
        self.root = Path(self.tmp.name)
        # Simulate a KOS root layout: <root>/<TASK-ID>/{instructions,reports}
        self.kos_root = self.root / "kos-work" / "Universe-Keyboard"
        self.task_id = "TEST-ONE-001"
        self.task_dir = self.kos_root / self.task_id
        self.instructions_dir = self.task_dir / "instructions"
        self.reports_dir = self.task_dir / "reports"
        self.packet = _write(self.instructions_dir / "code-r1.md",
                             "# 任务包\n\n内容\n")
        self.auth_text = "授权，直接执行"

    def test_produces_complete_task_dir_and_block(self) -> None:
        result = _run_one("kos-dispatch-one.py", [
            "--task", self.task_id,
            "--department", "Executor（代码）",
            "--packet", str(self.packet),
            "--authorization", self.auth_text,
            "--task-dir", str(self.task_dir),
            "--updated-by", "TestPM",
            "--active-step", "code-r1",
        ], env=self.roster_env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        # Exactly the five artifacts, nothing stray.
        self.assertEqual(_residual_files(self.task_dir), FULL_INVENTORY)

        # The printed block must contain the measured SHA-256 of the packet.
        expected_sha = _sha256(self.packet)
        self.assertIn(f"SHA-256：{expected_sha}", result.stdout)
        self.assertIn(f"任务：{self.task_id}", result.stdout)
        self.assertIn("角色：Executor（代码）部门", result.stdout)
        self.assertIn("授权，直接执行", result.stdout)

        # params.txt must exist with the measured packet hash.
        params = self.task_dir / "params.txt"
        self.assertTrue(params.is_file())
        params_text = params.read_text(encoding="utf-8")
        self.assertIn(expected_sha, params_text)

        # authorization receipt must exist.
        auth = self.task_dir / "authorization.txt"
        self.assertTrue(auth.is_file())
        self.assertIn(self.auth_text, auth.read_text(encoding="utf-8"))

        # block file must exist and carry the block printed to stdout.
        block = self.task_dir / "dispatch-block.txt"
        self.assertTrue(block.is_file())
        self.assertEqual(block.read_text(encoding="utf-8").strip(),
                         result.stdout.strip())

        # CURRENT.json must be registered with revision 1 and READY_TO_DISPATCH.
        current = json.loads(
            (self.task_dir / "CURRENT.json").read_text(encoding="utf-8"))
        self.assertEqual(current["state"], "READY_TO_DISPATCH")
        self.assertEqual(current["revision"], 1)
        self.assertEqual(current["task_id"], self.task_id)
        self.assertEqual(current["package_sha256"], expected_sha)
        self.assertEqual(current["params_sha256"], _sha256(params))
        self.assertEqual(current["authorization_sha256"], _sha256(auth))

    def test_block_sha_matches_freshly_measured_file(self) -> None:
        """The block must never print a hash it did not just measure."""
        result = _run_one("kos-dispatch-one.py", [
            "--task", self.task_id,
            "--department", "Quality 部门",
            "--packet", str(self.packet),
            "--authorization", self.auth_text,
            "--task-dir", str(self.task_dir),
            "--updated-by", "TestPM",
            "--active-step", "quality-r1",
        ], env=self.roster_env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # Re-measure the packet from disk right now and compare.
        fresh = _sha256(self.packet)
        self.assertIn(fresh, result.stdout)


class OneCommandFailClosedTests(_RosterEnvMixin):
    """Fail-closed: any step failure exits non-zero, names the failed step, and
    leaves no artifact this run created.

    The packet lives OUTSIDE the task dir so the copy into
    <task-dir>/instructions/ is a file this run creates and must roll back;
    the task dir starts absent so "no residue" is a real assertion rather
    than a vacuous one.
    """

    def setUp(self) -> None:
        super().setUp()
        self.root = Path(self.tmp.name)
        self.kos_root = self.root / "kos-work" / "Universe-Keyboard"
        self.task_id = "TEST-FAIL-001"
        self.task_dir = self.kos_root / self.task_id
        self.packet = _write(self.root / "packets" / "code-r1.md",
                             "# 任务包\n\n内容\n")

    def _args(self, **overrides) -> list:
        """Base argv with per-case overrides (True/False toggle store_true)."""
        base = {
            "--task": self.task_id,
            "--department": "Executor（代码）",
            "--packet": str(self.packet),
            "--authorization": "授权，直接执行",
            "--task-dir": str(self.task_dir),
            "--updated-by": "TestPM",
            "--active-step": "code-r1",
        }
        for key, value in overrides.items():
            flag = "--" + key.replace("_", "-")
            if value is None:
                base.pop(flag, None)
            else:
                base[flag] = value
        argv = []
        for flag, value in base.items():
            if value is True or value is False:
                if value:
                    argv.append(flag)
                continue
            argv += [flag, str(value)]
        return argv

    def _assert_stopped_at(self, result, step: str) -> None:
        combined = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, combined)
        self.assertIn(f"step={step}", combined)

    def test_packet_missing_stops_at_write_packet(self) -> None:
        result = _run_one("kos-dispatch-one.py", self._args(
            packet=str(self.root / "packets" / "nonexistent.md")),
            env=self.roster_env)
        self._assert_stopped_at(result, "write_packet")
        self.assertEqual(_residual_files(self.task_dir), [])
        self.assertFalse(self.task_dir.exists())

    def test_packet_path_is_a_directory_stops_at_write_packet(self) -> None:
        packet_dir = self.root / "packets"
        self.assertTrue(packet_dir.is_dir())
        result = _run_one("kos-dispatch-one.py", self._args(
            packet=str(packet_dir)), env=self.roster_env)
        self._assert_stopped_at(result, "write_packet")
        self.assertEqual(_residual_files(self.task_dir), [])
        self.assertFalse(self.task_dir.exists())

    def test_empty_authorization_stops_at_write_auth_with_no_residue(self) -> None:
        """QC finding 1: an empty receipt used to leave params.txt behind."""
        result = _run_one("kos-dispatch-one.py", self._args(authorization=""),
                          env=self.roster_env)
        self._assert_stopped_at(result, "write_auth")
        self.assertEqual(_residual_files(self.task_dir), [])
        self.assertFalse(self.task_dir.exists())

    def test_task_mismatching_dir_name_rejected_before_any_write(self) -> None:
        """QC finding 4: --task must match the task directory name."""
        result = _run_one("kos-dispatch-one.py", self._args(
            task="COMPLETELY-DIFFERENT"), env=self.roster_env)
        self._assert_stopped_at(result, "task_dir_mismatch")
        self.assertEqual(_residual_files(self.task_dir), [])
        # Rejected before the first write: the task dir was never created and
        # no CURRENT.json claiming a foreign task_id exists anywhere.
        self.assertFalse(self.task_dir.exists())

    def test_expect_rev_conflict_keeps_first_dispatch_intact(self) -> None:
        """QC finding 2 + 3: a failed re-registration must not delete the
        params/receipt/block of the dispatch that is already on record, and
        must not leave a CURRENT.json hashing files that no longer exist."""
        inside = _write(self.task_dir / "instructions" / "code-r1.md",
                        "# 任务包\n\n内容\n")
        first = _run_one("kos-dispatch-one.py", self._args(packet=str(inside)),
                         env=self.roster_env)
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        before_files = _residual_files(self.task_dir)
        current_path = self.task_dir / "CURRENT.json"
        before_current = json.loads(current_path.read_text(encoding="utf-8"))
        self.assertEqual(before_files, FULL_INVENTORY)

        second = _run_one("kos-dispatch-one.py", self._args(
            packet=str(inside), expect_rev=0), env=self.roster_env)
        self._assert_stopped_at(second, "register_current")

        # Back to the exact post-dispatch-1 state: nothing added, nothing lost.
        self.assertEqual(_residual_files(self.task_dir), before_files)
        self.assertEqual(json.loads(current_path.read_text(encoding="utf-8")),
                         before_current)
        # And every hash CURRENT.json records still points at a live file with
        # that digest — no dangling pointer.
        for path_key, sha_key in (
                ("package_path", "package_sha256"),
                ("params_path", "params_sha256"),
                ("authorization_path", "authorization_sha256")):
            target = Path(before_current[path_key])
            self.assertTrue(target.is_file(), f"{path_key} points at a missing file")
            self.assertEqual(_sha256(target), before_current[sha_key])

    def test_corrupted_current_json_stops_at_register_current(self) -> None:
        """A pre-existing, unparsable CURRENT.json must stay untouched and no
        new CURRENT.json may be written pointing at rolled-back files."""
        corrupt = "{ this is not json"
        current_path = _write(self.task_dir / "CURRENT.json", corrupt)
        result = _run_one("kos-dispatch-one.py", self._args(),
                          env=self.roster_env)
        self._assert_stopped_at(result, "register_current")
        # Only the pre-existing corrupt file remains; nothing this run wrote.
        self.assertEqual(_residual_files(self.task_dir), ["CURRENT.json"])
        self.assertEqual(current_path.read_text(encoding="utf-8"), corrupt)

    def test_unwritable_task_dir_stops_cleanly(self) -> None:
        self.task_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(self.task_dir, 0o500)
        try:
            result = _run_one("kos-dispatch-one.py", self._args(),
                              env=self.roster_env)
            self._assert_stopped_at(result, "write_packet")
            self.assertEqual(_residual_files(self.task_dir), [])
        finally:
            # Must be restored or TemporaryDirectory cleanup fails.
            os.chmod(self.task_dir, 0o700)

    def _live_setup(self) -> tuple:
        """Point KOS_WORK_ROOT at a /tmp fixture root: a task dir below it is
        indistinguishable from a live one to the kos_current.py guard.

        Returns the task dir plus the subprocess env carrying that root.
        """
        live_root = self.root / "kos-live"
        task_dir = live_root / "TEST-LIVE-001"
        return task_dir, {"KOS_WORK_ROOT": str(live_root)}

    def test_live_task_dir_without_allow_live_is_denied(self) -> None:
        task_dir, env = self._live_setup()
        result = _run_one("kos-dispatch-one.py", self._args(
            task=task_dir.name, task_dir=str(task_dir)),
            env={**self.roster_env, **env})
        self._assert_stopped_at(result, "register_current")
        self.assertIn("DENIED", result.stderr + result.stdout)
        self.assertEqual(_residual_files(task_dir), [])
        self.assertFalse(task_dir.exists())

    def test_live_task_dir_ignores_session_wide_allow_live(self) -> None:
        """A session-wide KOS_ALLOW_LIVE_WRITE=1 must not authorize a live
        write: the tool decides per directory, behind --allow-live."""
        task_dir, env = self._live_setup()
        result = _run_one("kos-dispatch-one.py", self._args(
            task=task_dir.name, task_dir=str(task_dir)),
            env={**self.roster_env, **env, "KOS_ALLOW_LIVE_WRITE": "1"})
        self._assert_stopped_at(result, "register_current")
        self.assertIn("DENIED", result.stderr + result.stdout)
        self.assertEqual(_residual_files(task_dir), [])

    def test_live_task_dir_with_allow_live_registers(self) -> None:
        task_dir, env = self._live_setup()
        result = _run_one("kos-dispatch-one.py", self._args(
            task=task_dir.name, task_dir=str(task_dir), allow_live=True),
            env={**self.roster_env, **env})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(_residual_files(task_dir), FULL_INVENTORY)
        current = json.loads(
            (task_dir / "CURRENT.json").read_text(encoding="utf-8"))
        self.assertEqual(current["task_id"], task_dir.name)

    def test_existing_packet_refuses_without_force(self) -> None:
        """Overwrite refusal is a write_packet failure; the pre-existing packet
        is not ours, so it must survive untouched."""
        seeded = _write(self.task_dir / "instructions" / "code-r1.md",
                        "# pre-existing packet\n")
        result = _run_one("kos-dispatch-one.py", self._args(),
                          env=self.roster_env)
        self._assert_stopped_at(result, "write_packet")
        self.assertIn("--force", result.stderr + result.stdout)
        self.assertEqual(_residual_files(self.task_dir),
                         ["instructions/code-r1.md"])
        self.assertEqual(seeded.read_text(encoding="utf-8"),
                         "# pre-existing packet\n")

    def test_force_overwrites_existing_packet(self) -> None:
        seeded = _write(self.task_dir / "instructions" / "code-r1.md",
                        "# pre-existing packet\n")
        result = _run_one("kos-dispatch-one.py", self._args(force=True),
                          env=self.roster_env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(_residual_files(self.task_dir), FULL_INVENTORY)
        self.assertEqual(seeded.read_text(encoding="utf-8"),
                         self.packet.read_text(encoding="utf-8"))


class OneCommandGenerateBlockFailureTests(_RosterEnvMixin):
    """generate_block has no CLI trigger, so it is injected in-process against
    the loaded module — no test-only env backdoor in the implementation."""

    def test_generate_block_failure_leaves_no_residue(self) -> None:
        module = _load_dispatch_module()
        task_dir = (Path(self.tmp.name) / "kos-work" / "Universe-Keyboard"
                    / "TEST-GEN-001")
        packet = _write(Path(self.tmp.name) / "packets" / "code-r1.md",
                        "# 任务包\n\n内容\n")
        args = argparse.Namespace(
            task=task_dir.name,
            department="Executor（代码）",
            packet=str(packet),
            authorization="授权，直接执行",
            task_dir=str(task_dir),
            updated_by="TestPM",
            active_step="code-r1",
            expect_rev=0,
            force=False,
            allow_live=False,
        )
        stderr = io.StringIO()
        with mock.patch.object(module, "_generate_block",
                               side_effect=RuntimeError("renderer exploded")):
            with contextlib.redirect_stderr(stderr):
                rc = module.run_dispatch(args)
        self.assertNotEqual(rc, 0)
        self.assertIn("step=generate_block", stderr.getvalue())
        self.assertEqual(_residual_files(task_dir), [])
        self.assertFalse(task_dir.exists())


if __name__ == "__main__":
    unittest.main()
