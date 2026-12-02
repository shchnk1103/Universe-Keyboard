"""Tests for the explicit force_full intent (KOS-SEAL-BASESHA-ASSERT-001).

A seal run must not depend on a typed base being wide enough to look like a
full change: `--force-full` selects every job without reading a diff. These
tests pin that down, including the case where a narrow base is supplied and the
job set must still be full.
"""

from __future__ import annotations

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

SCRIPT = Path(__file__).parents[1] / "classify_changes.py"
SPEC = importlib.util.spec_from_file_location("classify_changes_force_full", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)


def commit(repository: Path, relative: str, content: str, message: str) -> str:
    path = repository / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    subprocess.run(["git", "add", relative], cwd=repository, check=True)
    subprocess.run(["git", "commit", "-qm", message], cwd=repository, check=True)
    return subprocess.run(
        ["git", "rev-parse", "HEAD"], cwd=repository, check=True, capture_output=True, text=True
    ).stdout.strip()


class ForceFullTests(unittest.TestCase):
    def setUp(self) -> None:
        self._directory = tempfile.TemporaryDirectory()
        self.repo = Path(self._directory.name)
        subprocess.run(["git", "init", "-q"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "user.email", "ci-test@example.invalid"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "user.name", "CI Test"], cwd=self.repo, check=True)
        self.root = commit(self.repo, "docs/ledger.md", "v1\n", "root")
        self.docs_only = commit(self.repo, "docs/ledger.md", "v2\n", "docs only")
        self.head = commit(self.repo, "Keyboard/Controller.swift", "v3\n", "key work")

    def tearDown(self) -> None:
        self._directory.cleanup()

    def run_cli(self, *arguments: str) -> tuple[int, dict]:
        output = self.repo / "out.json"
        summary = self.repo / "summary.md"
        completed = subprocess.run(
            [
                sys.executable, str(SCRIPT),
                "--head", self.head,
                "--github-output", str(output),
                "--summary", str(summary),
                *arguments,
            ],
            cwd=self.repo,
            check=False,
            capture_output=True,
            text=True,
        )
        payload: dict[str, str] = {}
        if output.exists():
            for line in output.read_text().splitlines():
                if "=" in line:
                    key, value = line.split("=", 1)
                    payload[key] = value
        return completed.returncode, payload

    def test_force_full_selects_every_job_without_a_base(self) -> None:
        code, payload = self.run_cli("--force-full")
        self.assertEqual(code, 0)
        self.assertEqual(payload["classification"], "full")
        self.assertEqual(payload["reason"], "force_full_requested")
        self.assertTrue(all(payload[f"run_{key}"] == "true" for key in MODULE.JOB_KEYS))
        # No diff was read, so no changed path is reported.
        self.assertEqual(payload["changed_count"], "0")
        # The diff base falls back to the root commit for the downstream jobs.
        self.assertEqual(payload["base_sha"], self.root)

    def test_force_full_stays_full_even_with_a_narrow_base(self) -> None:
        # docs_only would select no job at all; force_full must ignore it.
        self.assertEqual(MODULE.classify_paths(["docs/ledger.md"]).name, "docs_only")
        code, payload = self.run_cli("--force-full", "--base", self.docs_only)
        self.assertEqual(code, 0)
        self.assertEqual(payload["classification"], "full")
        self.assertTrue(all(payload[f"run_{key}"] == "true" for key in MODULE.JOB_KEYS))
        self.assertEqual(payload["base_sha"], self.docs_only)

    def test_force_full_uses_the_previous_seal_tag_as_diff_base(self) -> None:
        subprocess.run(
            ["git", "tag", "-a", "seal-v0", "-m", "previous seal", self.docs_only],
            cwd=self.repo, check=True,
        )
        code, payload = self.run_cli("--force-full")
        self.assertEqual(code, 0)
        self.assertEqual(payload["base_sha"], self.docs_only)

    def test_force_full_never_reads_the_diff(self) -> None:
        output = self.repo / "out.json"
        summary = self.repo / "summary.md"
        original = Path.cwd()
        try:
            os.chdir(self.repo)
            with mock.patch.object(MODULE, "classify_paths", side_effect=AssertionError("diff read")):
                with mock.patch.object(MODULE, "changed_paths", side_effect=AssertionError("diff read")):
                    code = MODULE.main(
                        ["--force-full", "--head", self.head,
                         "--github-output", str(output), "--summary", str(summary)]
                    )
        finally:
            os.chdir(original)
        self.assertEqual(code, 0)
        self.assertIn("classification=full", output.read_text())

    def test_seal_skipping_a_job_is_impossible(self) -> None:
        # The regression: a base that looks narrow must not shrink a seal run.
        _, payload = self.run_cli("--force-full", "--base", self.docs_only)
        for key in MODULE.JOB_KEYS:
            self.assertEqual(payload[f"run_{key}"], "true", f"{key} was skipped in a seal run")

    def test_without_force_full_a_base_is_required(self) -> None:
        code, payload = self.run_cli()
        self.assertEqual(code, 2)
        self.assertEqual(payload, {})

    def test_without_force_full_the_base_still_selects_a_narrow_tier(self) -> None:
        code, payload = self.run_cli("--base", self.docs_only)
        self.assertEqual(code, 0)
        self.assertEqual(payload["classification"], "keyboard_ui_only")
        self.assertEqual(payload["run_keyboardcore"], "false")


if __name__ == "__main__":
    unittest.main()
