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

    def _checking_tool(self, name: str = "swift-format") -> Path:
        """A fake swift-format that fails unless the given path exists in its cwd.

        This is what makes "linted nothing but printed PASS" observable: the
        real binary exits 0 for a missing path, so the fake refuses instead.
        """
        path = Path(self.tmp.name) / name
        path.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "target = sys.argv[-1]\n"
            "with open(os.environ['FAKE_SWIFT_FORMAT_LOG'], 'a', encoding='utf-8') as handle:\n"
            "    handle.write(json.dumps({'argv': sys.argv[1:], 'cwd': os.getcwd(),"
            " 'exists': os.path.exists(target)}) + '\\n')\n"
            "if not os.path.exists(target):\n"
            "    sys.stderr.write('injected: path not visible from cwd: %s\\n' % target)\n"
            "    raise SystemExit(3)\n"
            "raise SystemExit(0)\n",
            encoding="utf-8",
        )
        path.chmod(0o755)
        return path

    def test_repo_option_from_another_cwd_lints_the_repo_files(self) -> None:
        """F1: --repo <fixture> from a different cwd must lint the fixture's files."""
        far_name = "Far.swift"
        self._commit(far_name, "let far = 1\n")
        tool = self._checking_tool()
        elsewhere = Path(self.tmp.name) / "elsewhere"
        elsewhere.mkdir()
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--repo", str(self.repo),
             "--base", "HEAD~1", "--head", "HEAD"],
            cwd=elsewhere, capture_output=True, text=True,
            env={**os.environ, "PATH": str(tool.parent) + os.pathsep + os.environ.get("PATH", ""),
                 "FAKE_SWIFT_FORMAT_LOG": str(self.log)},
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: " + far_name, result.stdout)
        calls = [json.loads(line) for line in self.log.read_text(encoding="utf-8").splitlines()]
        self.assertTrue(calls, "the fake tool must actually run")
        self.assertTrue(all(call["exists"] for call in calls),
                        "every linted path must exist from the tool's cwd")
        self.assertEqual(Path(calls[0]["cwd"]).resolve(), self.repo.resolve())

    def test_missing_file_on_disk_fails_without_pass(self) -> None:
        """F2: a range naming a deleted file must not print PASS for it."""
        gone_name = "Gone.swift"
        self._commit(gone_name, "let gone = 1\n")
        (self.repo / "Gone.swift").unlink()
        tool = self._checking_tool()
        result = self._run(tool)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("PASS: " + gone_name, result.stdout)
        self.assertIn("FAIL: Gone.swift", result.stdout)

    def test_subdirectory_invocation_sees_repo_wide_diff(self) -> None:
        """F1: running from a subdirectory must not scope the diff to it."""
        nested_name = "Nested.swift"
        self._commit(nested_name, "let nested = 1\n")
        sub = self.repo / "sub" / "dir"
        sub.mkdir(parents=True)
        tool = self._checking_tool()
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--base", "HEAD~1", "--head", "HEAD"],
            cwd=sub, capture_output=True, text=True,
            env={**os.environ, "PATH": str(tool.parent) + os.pathsep + os.environ.get("PATH", ""),
                 "FAKE_SWIFT_FORMAT_LOG": str(self.log)},
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: " + nested_name, result.stdout)

    def test_explicit_invalid_tool_fails_closed_even_with_path_tool(self) -> None:
        """F3: an invalid explicit path must never fall back to PATH."""
        self._commit("D.swift", "let d = 4\n")
        usable = self._tool("swift-format", 0)
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--base", "HEAD~1", "--head", "HEAD",
             "--swift-format", "/nonexistent/definitely-not-swift-format"],
            cwd=self.repo, capture_output=True, text=True,
            env={**os.environ, "PATH": str(usable.parent) + os.pathsep + os.environ.get("PATH", ""),
                 "FAKE_SWIFT_FORMAT_LOG": str(self.log)},
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.log.exists(), "the PATH tool must not be used as a fallback")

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
