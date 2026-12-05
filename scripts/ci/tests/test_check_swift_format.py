"""KOS-SWIFTFORMAT-LINT-LOG-001: per-file swift-format lint with real output.

Fixtures are throw-away git repositories in temp dirs.  `swift-format` itself
is replaced by a tiny script so the tests never depend on the installed
toolchain and can assert the exact argument vector and exit handling.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "scripts" / "ci" / "check_swift_format.py"


def _git(repo: Path, *args: str) -> None:
    subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True, capture_output=True, text=True,
        env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
             "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"},
    )


class CheckSwiftFormatTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name) / "repo"
        self.repo.mkdir()
        _git(self.repo, "init", "-q", "-b", "main")
        self._commit("base.txt", "base\n")
        self.log = Path(self.tmp.name) / "tool-args.jsonl"

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _commit(self, name: str, text: str) -> None:
        """Add one file and commit it; each call is one revision."""
        target = self.repo / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")
        _git(self.repo, "add", name)
        _git(self.repo, "commit", "-q", "-m", name)

    def _tool(self, name: str, exit_code: int, stderr: str = "") -> Path:
        """A fake swift-format that records its argv and exits as instructed."""
        path = Path(self.tmp.name) / name
        path.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "with open(os.environ['FAKE_SWIFT_FORMAT_LOG'], 'a', encoding='utf-8') as handle:\n"
            "    handle.write(json.dumps(sys.argv[1:]) + '\\n')\n"
            f"sys.stderr.write({stderr!r})\n"
            f"raise SystemExit({exit_code})\n",
            encoding="utf-8",
        )
        path.chmod(0o755)
        return path

    def _run(self, tool: Path, *args: str, base: str = "HEAD~1") -> subprocess.CompletedProcess:
        env = dict(os.environ)
        env["PATH"] = str(tool.parent) + os.pathsep + env.get("PATH", "")
        env["FAKE_SWIFT_FORMAT_LOG"] = str(self.log)
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--base", base, "--head", "HEAD", *args],
            cwd=self.repo, capture_output=True, text=True, env=env,
        )

    def _args(self) -> list[list[str]]:
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text(encoding="utf-8").splitlines()]

    def test_zero_changed_files_prints_explicit_message(self) -> None:
        tool = self._tool("swift-format", 0)
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--base", "HEAD", "--head", "HEAD"],
            cwd=self.repo, capture_output=True, text=True,
            env={**os.environ, "PATH": str(tool.parent) + os.pathsep + os.environ.get("PATH", "")},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS: 0 changed Swift files", result.stdout)

    def test_each_changed_file_is_named_and_linted(self) -> None:
        self._commit("A.swift", "let a = 1\n")
        self._commit("B.swift", "let b = 2\n")
        tool = self._tool("swift-format", 0)
        # Two commits back so both files are inside the diff range.
        result = self._run(tool, base="HEAD~2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS: A.swift", result.stdout)
        self.assertIn("PASS: B.swift", result.stdout)
        self.assertIn("PASS: 2 changed Swift files", result.stdout)
        lint_args = [argv for argv in self._args() if argv and argv[0] == "lint"]
        self.assertEqual(len(lint_args), 2)
        self.assertIn("--strict", lint_args[0])

    def test_lint_failure_is_reported_per_file_and_fails(self) -> None:
        self._commit("Bad.swift", "let bad=1\n")
        tool = self._tool("swift-format", 1, "Bad.swift:1:1: error: injected\n")
        result = self._run(tool)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FAIL: Bad.swift", result.stdout)
        self.assertIn("injected", result.stdout)
        self.assertIn("FAIL: 1 of 1 changed Swift files", result.stdout)

    def test_fix_runs_format_in_place_before_lint(self) -> None:
        self._commit("C.swift", "let c = 3\n")
        tool = self._tool("swift-format", 0)
        result = self._run(tool, "--fix")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self._args()
        self.assertEqual(calls[0][0], "format")
        self.assertIn("--in-place", calls[0])
        self.assertEqual(calls[1][0], "lint")

    def test_missing_tool_fails_closed_with_message(self) -> None:
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--base", "HEAD", "--head", "HEAD",
             "--swift-format", "/nonexistent/swift-format"],
            cwd=self.repo, capture_output=True, text=True,
            env={**os.environ, "PATH": "/nonexistent", "SWIFT_FORMAT": ""},
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("swift-format", (result.stdout + result.stderr))


if __name__ == "__main__":
    unittest.main()
