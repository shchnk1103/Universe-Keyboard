"""Red tests for the device-before-merge gate.

Stdlib only. A path the gate cannot place on the tool or doc whitelist is a
product change, and a product or diagnostic change may not merge without a
Human device verdict for that exact head.
"""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS = Path(__file__).resolve().parents[1]
PY = sys.executable
GATE = KOS / "kos-merge-gate.py"


def _git(repo: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise AssertionError(result.stderr or result.stdout)
    return result.stdout.strip()


class MergeGateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = tempfile.TemporaryDirectory()
        self.repo = Path(self.root.name) / "repo"
        self.repo.mkdir()
        _git(self.repo, "init", "-q")
        _git(self.repo, "config", "user.email", "gate@example.com")
        _git(self.repo, "config", "user.name", "Gate")
        (self.repo / "README.md").write_text("base\n", encoding="utf-8")
        _git(self.repo, "add", "README.md")
        _git(self.repo, "commit", "-q", "-m", "base")
        self.base = _git(self.repo, "rev-parse", "HEAD")

    def tearDown(self) -> None:
        self.root.cleanup()

    def _commit(self, rel: str, text: str = "x\n") -> str:
        path = self.repo / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        _git(self.repo, "add", rel)
        _git(self.repo, "commit", "-q", "-m", rel)
        return _git(self.repo, "rev-parse", "HEAD")

    def _run(self, head: str, *extra: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [
                PY,
                "-I",
                "-B",
                str(GATE),
                "--worktree",
                str(self.repo),
                "--base",
                self.base,
                "--head",
                head,
                "--json",
                *extra,
            ],
            check=False,
            capture_output=True,
            text=True,
        )

    def _payload(self, result: subprocess.CompletedProcess[str]) -> dict:
        return json.loads(result.stdout)

    def test_scripts_kos_only_is_tool_and_may_merge(self) -> None:
        head = self._commit("scripts/kos/kos-merge-gate.py", "print(1)\n")
        result = self._run(head)
        body = self._payload(result)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(body["tier"], "tool")
        self.assertTrue(body["merge_allowed"])

    def test_docs_only_is_doc_and_may_merge(self) -> None:
        head = self._commit("docs/kos/merge-gate.md", "rule\n")
        result = self._run(head)
        body = self._payload(result)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(body["tier"], "doc")
        self.assertTrue(body["merge_allowed"])

    def test_keyboard_path_is_product_and_blocked(self) -> None:
        head = self._commit("Keyboard/Info.plist", "x\n")
        result = self._run(head)
        body = self._payload(result)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(body["tier"], "product")
        self.assertFalse(body["merge_allowed"])
        self.assertIn("Keyboard/Info.plist", body["product_paths"])

    def test_packages_path_is_product_and_blocked(self) -> None:
        head = self._commit("Packages/KeyboardCore/Sources/A.swift", "x\n")
        result = self._run(head)
        body = self._payload(result)
        self.assertEqual(body["tier"], "product")
        self.assertFalse(body["merge_allowed"])
        self.assertNotEqual(result.returncode, 0)

    def test_pbxproj_is_product_and_blocked(self) -> None:
        head = self._commit("App.xcodeproj/project.pbxproj", "x\n")
        result = self._run(head)
        body = self._payload(result)
        self.assertEqual(body["tier"], "product")
        self.assertFalse(body["merge_allowed"])
        self.assertNotEqual(result.returncode, 0)

    def test_unknown_prefix_fails_closed_as_product(self) -> None:
        head = self._commit("somewhere/else.txt", "x\n")
        result = self._run(head)
        body = self._payload(result)
        self.assertEqual(body["tier"], "product")
        self.assertFalse(body["merge_allowed"])
        self.assertEqual(result.returncode, 1)

    def test_unreadable_range_fails_closed(self) -> None:
        result = self._run("not-a-commit")
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("merge_allowed\": true", result.stdout)

    def test_diagnostic_deliverable_blocks_even_on_doc_paths(self) -> None:
        head = self._commit("docs/probe.md", "probe\n")
        result = self._run(head, "--deliverable", "diagnostic")
        body = self._payload(result)
        self.assertEqual(body["tier"], "diagnostic")
        self.assertFalse(body["merge_allowed"])
        self.assertEqual(result.returncode, 1)

    def test_product_merges_only_with_matching_human_verdict(self) -> None:
        head = self._commit("Packages/KeyboardCore/Sources/A.swift", "x\n")
        verdict = Path(self.root.name) / "human-verify.md"
        verdict.write_text(
            "VERDICT: APPROVED\nBUILD: %s @ Debug 1\n" % head,
            encoding="utf-8",
        )
        result = self._run(head, "--human-verify", str(verdict))
        body = self._payload(result)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(body["merge_allowed"])

        verdict.write_text(
            "VERDICT: APPROVED\nBUILD: %s @ Debug 1\n" % self.base,
            encoding="utf-8",
        )
        stale = self._run(head, "--human-verify", str(verdict))
        self.assertEqual(stale.returncode, 1)
        self.assertFalse(self._payload(stale)["merge_allowed"])


if __name__ == "__main__":
    unittest.main()
