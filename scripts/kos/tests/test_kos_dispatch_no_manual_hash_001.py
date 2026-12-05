#!/usr/bin/env python3
"""KOS-DISPATCH-NO-MANUAL-HASH-001: freeze -> lint -> dispatch in one command.

The PM used to freeze a packet with ``freeze.py``, run ``kos-pkg-lint.py`` by
hand, then copy the 40/64-character SHA-256 into a ``kos_handoff.py dispatch``
call.  A copied hash can be wrong; a measured hash cannot.  The new
``kos-freeze-dispatch.py`` entry measures the frozen packet itself, refuses to
emit a block when the lint gate fails, and persists the block under
``packets/<step>.block.txt`` together with ``packets/<step>.params.txt``.

Red-first coverage:
  (a) happy path: a 5-line block (plus the mandatory badge footer) whose
      SHA-256 line equals a hash measured from the frozen file, never copied;
  (b) lint failure: non-zero exit, dispatch never invoked, no packets residue;
  (c) the packets/ output is written with the measured frozen SHA;
  (d) no manually transcribed hash exists anywhere in the flow (the tool takes
      no hash argument and its source carries no literal 64-hex constant);
  (e) B3: two runs racing on one --out must not deadlock, and the losing run
      must never delete the packet the winning run published;
  (f) B4: a staging-directory cleanup error raised after both artifacts were
      committed must not leave artifacts pointing at a removed packet;
  (g) B5: when the block publish fails and the prior-params restore also
      fails, both errors are reported and the prior bytes stay recoverable.

Isolation: every path is a TemporaryDirectory; the department roster is the
shared O207 fixture (KOS_PM_NEXT_TOOL + KOS_ROSTER); KOS_HOME is cleared so
the seat guard cannot reach the machine ledger.  B4/B5 run the tool
in-process with a narrow ``os``/``tempfile`` proxy so the injected failures
are confined to the call under test; B3 runs two real subprocesses whose only
scheduling control is bounded event files inside the fixture directory.
"""
from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(KOS_DIR))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402

TOOL = KOS_DIR / "kos-freeze-dispatch.py"
HEX64 = re.compile(r"(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])")

# Minimal draft that satisfies freeze.py's REQUIRED clauses.  It carries one
# {{sha:<file>}} placeholder so the frozen packet differs from the draft — the
# block's hash must then be the frozen file's hash, not the draft's.
DRAFT_TEMPLATE = """**你的角色：Executor（代码）测试夹具**

你不是 PM。
写入被拒时停止，不做任何回滚。
最终消息只写一句话。
本夹具不读 /tmp，也不写 /tmp。
授权原文另存 packets/auth.txt。
报告写 reports/code-r1.md。
夹具指纹：{{{{sha:{fingerprint_file}}}}}。
"""


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _sha256(path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


# Prior artifact bytes for the late-failure cases (B4/B5).
PRIOR_PARAMS_TEXT = "prior params for KOS-FIXTURE-001\n"
PRIOR_BLOCK_TEXT = "prior block for KOS-FIXTURE-001\n"
PRIOR_PARAMS_BYTES = PRIOR_PARAMS_TEXT.encode("utf-8")

# Distinct sentinels so a diagnostic can be tied to the failure it reports.
BLOCK_PUBLISH_ERROR = "injected: block publish failed"
PARAMS_RESTORE_ERROR = "injected: params restore failed"

# Test-only freeze wrapper for B3.  It schedules the two racing runs and then
# runs the real freeze.py argument-for-argument, so nothing about freeze is
# reimplemented.  Both bounds keep the schedule deadlock-free: an
# implementation that serialises the two runs behind the packets/ lock can
# never make one wrapper wait for a peer that is itself blocked on that lock.
FREEZE_WRAPPER_TEMPLATE = '''#!/usr/bin/env python3
"""Test-only freeze wrapper: gate the two racing runs, then freeze for real.

The start event proves this run already decided whether the packet existed
(that decision precedes the freeze subprocess), so waiting for the peer's
start event pins both runs to the same pre-freeze observation.  The final
wait keeps this (losing) run alive until the winner's publication is visible,
so any rollback is exercised against a committed packet.  Both waits are
bounded on purpose: an implementation that serialises the runs must still be
able to finish instead of deadlocking against this wrapper.
"""
import subprocess
import sys
import time
from pathlib import Path

REAL_FREEZE = {real_freeze!r}
TAG = {tag!r}
PEER = {peer!r}
EVENTS = Path({events!r})
PACKET = Path({packet!r})
PUBLISHED_BLOCK = Path({block!r})
START_TIMEOUT = {start_timeout!r}
PUBLISH_TIMEOUT = {publish_timeout!r}


def wait_for(condition, timeout):
    """Poll ``condition`` until it holds or ``timeout`` seconds elapse."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if condition():
            return True
        time.sleep(0.02)
    return condition()


(EVENTS / ("start-" + TAG)).write_text("started\\n", encoding="utf-8")
wait_for(
    lambda: (EVENTS / ("start-" + PEER)).exists() or PACKET.exists(),
    START_TIMEOUT,
)

frozen = subprocess.run(
    [sys.executable, "-I", "-B", REAL_FREEZE, *sys.argv[1:]],
    capture_output=True,
    text=True,
)
sys.stdout.write(frozen.stdout)
sys.stderr.write(frozen.stderr)
if frozen.returncode != 0:
    wait_for(PUBLISHED_BLOCK.exists, PUBLISH_TIMEOUT)
sys.exit(frozen.returncode)
'''


class _StagingCleanupFailureDirectory(tempfile.TemporaryDirectory):
    """Real staging directory whose normal context exit raises after cleanup.

    Mirrors B4: both artifacts are published inside the ``with`` block, so the
    raise happens only once the committed pair is on disk.
    """

    def __exit__(self, exc_type, exc, tb):
        super().__exit__(exc_type, exc, tb)
        if exc_type is None:
            raise OSError("injected: staging cleanup failed after publication")
        return False


class _TempfileProxy:
    """Stand-in for the ``tempfile`` module with one overridable factory."""

    def __init__(self, directory_factory) -> None:
        self._directory_factory = directory_factory

    def TemporaryDirectory(self, *args, **kwargs):
        return self._directory_factory(*args, **kwargs)

    def __getattr__(self, name):
        return getattr(tempfile, name)


class _InjectingOs:
    """Stand-in for the ``os`` module that injects the B5 failure pair.

    The block publish fails, and moving the recorded prior-params backup back
    onto ``params_path`` fails too (recognised by the backup's bytes, so the
    injection survives a rename of the backup file).  Everything else
    delegates to the real ``os``, which keeps the injection inside the one
    call under test.
    """

    def __init__(self, block_path: Path, params_path: Path, prior_bytes: bytes) -> None:
        self._block_path = Path(block_path)
        self._params_path = Path(params_path)
        self._prior_bytes = prior_bytes

    def _check(self, src, dst) -> None:
        if Path(dst) == self._block_path:
            raise OSError(BLOCK_PUBLISH_ERROR)
        if Path(dst) == self._params_path:
            try:
                payload = Path(src).read_bytes()
            except OSError:
                return
            if payload == self._prior_bytes:
                raise OSError(PARAMS_RESTORE_ERROR)

    def replace(self, src, dst, *args, **kwargs):
        self._check(src, dst)
        return os.replace(src, dst, *args, **kwargs)

    def rename(self, src, dst, *args, **kwargs):
        self._check(src, dst)
        return os.rename(src, dst, *args, **kwargs)

    def link(self, src, dst, *args, **kwargs):
        self._check(src, dst)
        return os.link(src, dst, *args, **kwargs)

    def __getattr__(self, name):
        return getattr(os, name)


def _files_with_bytes(root: Path, wanted: bytes) -> list:
    """Every regular file under ``root`` whose bytes are exactly ``wanted``."""
    found = []
    for dirpath, _dirnames, filenames in os.walk(root):
        for name in filenames:
            candidate = Path(dirpath) / name
            try:
                if candidate.read_bytes() == wanted:
                    found.append(candidate)
            except OSError:
                continue
    return found


class FreezeDispatchTest(unittest.TestCase):
    def setUp(self) -> None:
        self._fixture = _kos_pm_next_fixture.install(set_roster=True)
        self._saved_home = os.environ.pop("KOS_HOME", None)
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.task_dir = self.root / "KOS-FIXTURE-001"
        self.out = self.task_dir / "instructions" / "code-r1.md"
        self.fingerprint = _write(self.root / "fingerprint.txt", "fixture\n")
        self.draft = _write(
            self.root / "code-r1.draft.md",
            DRAFT_TEMPLATE.format(fingerprint_file=self.fingerprint),
        )

    def tearDown(self) -> None:
        if self._saved_home is not None:
            os.environ["KOS_HOME"] = self._saved_home
        _kos_pm_next_fixture.uninstall(self._fixture)
        self.tmp.cleanup()

    def _args(self) -> list:
        return [
            "--draft", str(self.draft),
            "--out", str(self.out),
            "--title", "KOS-FIXTURE-001",
            "--role", "Executor（代码）",
            "--task", "KOS-FIXTURE-001",
            "--task-dir", str(self.task_dir),
            "--step", "code-r1",
            "--start", "a" * 40,
            "--no-git-check",
        ]

    def _run(self, *extra) -> subprocess.CompletedProcess:
        env = dict(os.environ)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        return subprocess.run(
            [sys.executable, "-I", "-B", str(TOOL), *self._args(), *extra],
            capture_output=True, text=True, env=env,
        )

    # (a) happy path: the block's SHA line is a measured hash of the frozen file.
    def test_happy_path_emits_block_with_measured_sha(self) -> None:
        result = self._run()
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertGreaterEqual(len(lines), 5)
        self.assertEqual(lines[0], "任务：KOS-FIXTURE-001")
        self.assertEqual(lines[1], "角色：Executor（代码）")
        self.assertEqual(lines[2], "包路径：" + str(self.out.resolve()))
        measured = _sha256(self.out)
        self.assertEqual(lines[3], "SHA-256：" + measured)
        self.assertEqual(lines[4], "授权，直接执行")
        # The frozen packet resolved the placeholder, so its hash differs from
        # the draft's hash: the block proves it used the frozen artifact.
        self.assertNotEqual(measured, _sha256(self.draft))
        # Mandatory badge footer (KOS-BADGE-FIRST-TOOLIZE-001) is preserved.
        self.assertEqual(len(lines), 7, result.stdout)
        self.assertIn("本人原子领岗", lines[5])
        self.assertIn("终态报告落盘后立即本人交牌", lines[6])

    # (c) the persisted block and params carry the measured frozen SHA.
    def test_packets_artifacts_use_measured_frozen_sha(self) -> None:
        result = self._run()
        self.assertEqual(result.returncode, 0, result.stderr)
        measured = _sha256(self.out)
        block_path = self.task_dir / "packets" / "code-r1.block.txt"
        params_path = self.task_dir / "packets" / "code-r1.params.txt"
        self.assertTrue(block_path.is_file())
        self.assertTrue(params_path.is_file())
        self.assertEqual(block_path.read_text(encoding="utf-8"),
                         result.stdout if result.stdout.endswith("\n")
                         else result.stdout + "\n")
        params = params_path.read_text(encoding="utf-8")
        self.assertIn(str(self.out.resolve()), params)
        self.assertIn(measured, params)

    # (b) lint failure aborts before dispatch, non-zero, no packets residue.
    def test_lint_failure_aborts_before_dispatch(self) -> None:
        # A feature-grade marker without the arch-* report pair trips E8.
        self.draft.write_text(
            self.draft.read_text(encoding="utf-8") + "\n包头档位：`feature`\n",
            encoding="utf-8",
        )
        result = self._run()
        self.assertNotEqual(result.returncode, 0)
        # The same pkg-lint rejection can surface from freeze.py's internal gate
        # (step=freeze) or from the standalone lint step (step=lint); which one
        # fires depends on the runner's path forms, not on the tool's contract.
        # Both are a fail-closed lint rejection, so accept either stage.
        self.assertRegex(result.stderr, r"step=(?:freeze|lint):")
        # Both stage labels carry the same E8 lint rejection; a non-lint stop
        # (for example a missing draft) would not.
        self.assertIn("E8", result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse((self.task_dir / "packets").exists())
        # The frozen packet this run created is rolled back, so a retry is clean.
        self.assertFalse(self.out.exists())

    def test_freeze_stage_lint_failure_is_also_rejected(self) -> None:
        # Pin the other stage explicitly: a freeze tool that already applies the
        # pkg-lint gate must abort at step=freeze with the same fail-closed
        # guarantees, so the test above cannot silently widen to accept a
        # non-lint error.
        freeze = _write(
            self.root / "freeze-rejects.py",
            "import sys\n"
            "sys.stderr.write('pkg-lint failed (injected at the freeze stage)\\n')\n"
            "sys.exit(1)\n",
        )
        result = self._run("--freeze-tool", str(freeze))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("step=freeze", result.stderr)
        self.assertIn("pkg-lint", result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse((self.task_dir / "packets").exists())
        self.assertFalse(self.out.exists())

    def test_standalone_lint_stage_failure_aborts_before_dispatch(self) -> None:
        # Pin the lint stage on its own: freeze succeeds, the standalone lint
        # rejects, and nothing is emitted or persisted.
        lint = _write(
            self.root / "lint-rejects.py",
            "import sys\n"
            "sys.stderr.write('pkg-lint failed (injected at the lint stage)\\n')\n"
            "sys.exit(1)\n",
        )
        result = self._run("--lint-tool", str(lint))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("step=lint", result.stderr)
        self.assertIn("pkg-lint", result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse((self.task_dir / "packets").exists())
        self.assertFalse(self.out.exists())

    # (b2) a failing dispatch also leaves no packets residue.
    def test_dispatch_failure_leaves_no_packets_residue(self) -> None:
        result = self._run("--handoff-tool", str(self.root / "missing-tool.py"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("step=dispatch", result.stderr)
        self.assertFalse((self.task_dir / "packets").exists())

    # (B1) the frozen packet must not alias either persisted artifact.
    def test_out_colliding_with_artifact_is_rejected_before_writing(self) -> None:
        for artifact in ("block", "params"):
            with self.subTest(artifact=artifact):
                self.out = self.task_dir / "packets" / f"code-r1.{artifact}.txt"
                result = self._run("--overwrite")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("step=validate_paths", result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertFalse(self.out.exists())
                self.assertFalse((self.task_dir / "packets").exists())

    # (B2) a failed pair publish must not leave newly written params behind.
    def test_block_write_failure_removes_new_params(self) -> None:
        packets = self.task_dir / "packets"
        block_path = packets / "code-r1.block.txt"
        params_path = packets / "code-r1.params.txt"
        block_path.mkdir(parents=True)

        result = self._run("--overwrite")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("step=write_packets", result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse(params_path.exists())
        self.assertEqual(list(packets.iterdir()), [block_path])
        self.assertFalse(self.out.exists())

    # (B2) a failed overwrite must restore the prior params byte for byte.
    def test_block_write_failure_preserves_prior_params(self) -> None:
        packets = self.task_dir / "packets"
        block_path = packets / "code-r1.block.txt"
        params_path = _write(packets / "code-r1.params.txt", "prior params\n")
        block_path.mkdir()

        result = self._run("--overwrite")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("step=write_packets", result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(params_path.read_text(encoding="utf-8"), "prior params\n")
        self.assertEqual(set(packets.iterdir()), {block_path, params_path})
        self.assertFalse(self.out.exists())

    # -- helpers for the late-failure and concurrency cases -----------------

    def _artifact_paths(self):
        packets = self.task_dir / "packets"
        return packets / "code-r1.block.txt", packets / "code-r1.params.txt"

    def _load_tool_module(self):
        """Import the entry point in-process so os/tempfile can be proxied."""
        spec = importlib.util.spec_from_file_location(
            "kos_freeze_dispatch_under_test", TOOL)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def _run_in_process(self, module, *extra):
        """Run the tool in this interpreter, capturing its stdout and stderr."""
        captured_out, captured_err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(captured_out), \
                contextlib.redirect_stderr(captured_err):
            code = module.main([*self._args(), *extra])
        return code, captured_out.getvalue(), captured_err.getvalue()

    def _assert_consistent_publication(self, block_path: Path, params_path: Path,
                                       context: str) -> str:
        """Assert the packet and both artifacts are all published, or all absent.

        Returns ``"published"`` or ``"rolled_back"`` so the caller can tie the
        exit status to the observed set.
        """
        present = {
            "packet": self.out.is_file(),
            "block": block_path.is_file(),
            "params": params_path.is_file(),
        }
        if not any(present.values()):
            return "rolled_back"
        self.assertEqual(
            set(present.values()), {True},
            f"{context}: the committed set must be whole or fully rolled back: {present}",
        )
        digest = _sha256(self.out)
        self.assertEqual(
            block_path.read_text(encoding="utf-8").splitlines()[3],
            "SHA-256：" + digest,
            f"{context}: the persisted block must name the existing packet's digest",
        )
        params_text = params_path.read_text(encoding="utf-8")
        self.assertIn(digest, params_text, f"{context}: params digest mismatch")
        self.assertIn(str(self.out.resolve()), params_text,
                      f"{context}: params must name the existing packet")
        return "published"

    def _write_freeze_wrapper(self, tag: str, peer: str, events: Path) -> Path:
        """Write the B3 freeze wrapper for one of the two racing runs."""
        block_path, _params_path = self._artifact_paths()
        return _write(
            self.root / f"freeze-{tag}.py",
            FREEZE_WRAPPER_TEMPLATE.format(
                real_freeze=str(KOS_DIR / "freeze.py"),
                tag=tag,
                peer=peer,
                events=str(events),
                packet=str(self.out),
                block=str(block_path),
                start_timeout=3.0,
                publish_timeout=30.0,
            ),
        )

    # (B3) two runs racing on one --out: the winner's publication must survive.
    #
    # Both runs decide whether the packet existed before they reach the freeze
    # boundary, so the losing run believes it created the packet and would
    # delete it during rollback.  The wrapper's waits are bounded: a
    # serialising implementation finishes normally instead of deadlocking, and
    # whichever run wins, the loser must not remove the published packet or
    # leave artifacts pointing at it.
    def test_concurrent_freeze_failure_keeps_winning_packet(self) -> None:
        block_path, params_path = self._artifact_paths()
        events = self.root / "events"
        events.mkdir()
        wrappers = [
            self._write_freeze_wrapper(tag, peer, events)
            for tag, peer in (("first", "second"), ("second", "first"))
        ]
        env = dict(os.environ)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        procs = [
            subprocess.Popen(
                [sys.executable, "-I", "-B", str(TOOL), *self._args(),
                 "--freeze-tool", str(wrapper)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
            )
            for wrapper in wrappers
        ]
        results = []
        for proc in procs:
            try:
                stdout, stderr = proc.communicate(timeout=180)
            except subprocess.TimeoutExpired:
                proc.kill()
                stdout, stderr = proc.communicate()
                self.fail(
                    "a concurrent run hung (bounded scheduling must not deadlock)"
                    f": {proc.args}\nstdout={stdout!r}\nstderr={stderr!r}"
                )
            results.append((proc.returncode, stdout, stderr))

        winners = [r for r in results if r[0] == 0]
        losers = [r for r in results if r[0] != 0]
        started = sorted(p.name for p in events.iterdir())
        self.assertEqual(
            len(winners), 1,
            "exactly one concurrent run must win:"
            f" observed={results} events={started}",
        )
        self.assertEqual(len(losers), 1)
        win_stdout = winners[0][1]
        lose_stdout, lose_stderr = losers[0][1], losers[0][2]
        self.assertEqual(lose_stdout, "", "a losing run must not emit a block")
        self.assertIn("STOPPED: step=", lose_stderr, lose_stderr)

        # The winning publication must still describe an existing packet.
        self.assertTrue(
            self.out.is_file(),
            "the losing run removed the winning run's frozen packet:"
            f" stdout={win_stdout!r} loser_stderr={lose_stderr!r}",
        )
        outcome = self._assert_consistent_publication(
            block_path, params_path, "concurrent freeze")
        self.assertEqual(outcome, "published")
        digest = _sha256(self.out)
        self.assertEqual(win_stdout.splitlines()[3], "SHA-256：" + digest)

    # (B4) a staging cleanup error after both artifacts are committed: keep the
    # committed set consistent or roll the whole set back — never leave the two
    # artifacts pointing at a packet the failure path deleted.
    def test_staging_cleanup_failure_after_publication_keeps_set_consistent(self) -> None:
        block_path, params_path = self._artifact_paths()
        module = self._load_tool_module()
        saved_tempfile = module.tempfile
        module.tempfile = _TempfileProxy(_StagingCleanupFailureDirectory)
        try:
            code, stdout, stderr = self._run_in_process(module)
        finally:
            module.tempfile = saved_tempfile

        outcome = self._assert_consistent_publication(
            block_path, params_path, "staging cleanup error after publication")
        if code == 0:
            self.assertEqual(outcome, "published", stderr)
            self.assertGreaterEqual(len(stdout.splitlines()), 5, stderr)
        else:
            self.assertEqual(stdout, "", "a failing run must not emit a block")
            self.assertIn("STOPPED: step=", stderr, stderr)

    # (B5) the block publish fails and restoring the prior params fails too:
    # both errors must be reported and the prior bytes must stay recoverable.
    def test_block_and_restore_failure_reports_both_and_keeps_prior_bytes(self) -> None:
        block_path, params_path = self._artifact_paths()
        _write(params_path, PRIOR_PARAMS_TEXT)
        _write(block_path, PRIOR_BLOCK_TEXT)
        module = self._load_tool_module()
        saved_os = module.os
        module.os = _InjectingOs(block_path, params_path, PRIOR_PARAMS_BYTES)
        try:
            code, stdout, stderr = self._run_in_process(module, "--overwrite")
        finally:
            module.os = saved_os

        self.assertNotEqual(code, 0, "a dual failure must not report success")
        self.assertEqual(stdout, "", "a failing run must not emit a block")
        self.assertIn(
            BLOCK_PUBLISH_ERROR, stderr,
            "the initiating block-publish error must survive the restore failure:"
            f" {stderr!r}",
        )
        self.assertIn(
            PARAMS_RESTORE_ERROR, stderr,
            f"the params-restore error must also be reported: {stderr!r}",
        )
        self.assertEqual(
            block_path.read_text(encoding="utf-8"), PRIOR_BLOCK_TEXT,
            "the failed block publish must leave the prior block untouched",
        )
        recoverable = _files_with_bytes(self.task_dir, PRIOR_PARAMS_BYTES)
        self.assertTrue(
            recoverable,
            "the prior params bytes must remain recoverable after a failed restore;"
            f" files under {self.task_dir}: {sorted(str(p) for p in self.task_dir.rglob('*'))}",
        )

    # (F1) a `.prior-params` left behind by an earlier failed run is the only
    # recovery copy of the params it could not restore. A retrying --overwrite
    # that also fails must not have destroyed it on the way in.
    def test_retrying_overwrite_keeps_a_leftover_prior_params_backup(self) -> None:
        block_path, params_path = self._artifact_paths()
        _write(params_path, PRIOR_PARAMS_TEXT)
        _write(block_path, PRIOR_BLOCK_TEXT)
        leftover = block_path.parent / f".{block_path.stem}.prior-params"
        # Distinct bytes, so "still there" cannot be satisfied by a fresh
        # backup this run created from the current params.
        leftover_text = "leftover recovery copy from an earlier failed run\n"
        _write(leftover, leftover_text)
        module = self._load_tool_module()
        saved_os = module.os
        module.os = _InjectingOs(block_path, params_path, PRIOR_PARAMS_BYTES)
        try:
            code, stdout, stderr = self._run_in_process(module, "--overwrite")
        finally:
            module.os = saved_os

        self.assertNotEqual(code, 0, "a refused retry must not report success")
        self.assertEqual(stdout, "", "a failing run must not emit a block")
        self.assertTrue(
            leftover.is_file(),
            "the retry discarded a leftover prior-params backup, which is the only"
            f" recovery copy for an earlier failed run; stderr={stderr!r}",
        )
        self.assertEqual(
            leftover.read_text(encoding="utf-8"), leftover_text,
            "the leftover backup must keep the exact bytes it was holding, not a"
            " copy this run made from the current params",
        )

    # (d) nothing in the tool transcribes a hash by hand.
    def test_flow_carries_no_manual_hash(self) -> None:
        source = TOOL.read_text(encoding="utf-8")
        self.assertEqual(
            HEX64.findall(source), [],
            "tool source must not embed a literal 64-hex hash",
        )
        self.assertNotIn('"--sha', source, "no hash may be supplied as an argument")

        result = self._run()
        self.assertEqual(result.returncode, 0, result.stderr)
        measured = _sha256(self.out)
        # The only 64-hex value in the flow is the measured frozen-packet hash.
        in_output = set(HEX64.findall(result.stdout)) | set(HEX64.findall(result.stderr))
        self.assertEqual(in_output, {measured})


if __name__ == "__main__":
    unittest.main()
