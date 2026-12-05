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
      no hash argument and its source carries no literal 64-hex constant).

Isolation: every path is a TemporaryDirectory; the department roster is the
shared O207 fixture (KOS_PM_NEXT_TOOL + KOS_ROSTER); KOS_HOME is cleared so
the seat guard cannot reach the machine ledger.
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
        self.assertIn("step=lint", result.stderr)
        self.assertFalse((self.task_dir / "packets").exists())
        # The frozen packet this run created is rolled back, so a retry is clean.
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
