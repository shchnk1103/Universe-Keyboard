#!/usr/bin/env python3
"""Tests for scripts/ci/check_xcstrings_json.py (REL-108-B1-BUMP-001).

Xcode 27.2 writes .xcstrings files in one canonical layout: 2-space indent,
``"key" : value`` separators, empty containers rendered as ``{`` newline
newline ``}``, no trailing newline, and keys sorted with ICU collation.

The Python checker owns everything EXCEPT key ordering (ICU collation is
not reproducible in pure Python; the Swift checker
scripts/ci/check_xcstrings_canonical.swift covers it on macOS). These tests
pin the Python checker's contract:

- canonical fixture passes
- legacy ``"key": value`` layout fails
- trailing newline fails
- empty-string key fails
- invalid JSON fails
- missing required top-level keys fail
- malformed string entries fail
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
CHECKER = REPO_ROOT / "scripts" / "ci" / "check_xcstrings_json.py"

# Canonical fixture: exactly what Xcode 27.2 writes for this tiny catalog.
CANONICAL = (
    "{\n"
    '  "sourceLanguage" : "zh-Hans",\n'
    '  "strings" : {\n'
    '    "你好" : {\n'
    '      "extractionState" : "manual",\n'
    '      "localizations" : {\n'
    '        "en" : {\n'
    '          "stringUnit" : {\n'
    '            "state" : "translated",\n'
    '            "value" : "Hello"\n'
    "          }\n"
    "        },\n"
    '        "zh-Hans" : {\n'
    '          "stringUnit" : {\n'
    '            "state" : "translated",\n'
    '            "value" : "你好"\n'
    "          }\n"
    "        }\n"
    "      }\n"
    "    }\n"
    "  },\n"
    '  "version" : "1.0"\n'
    "}"
)


def run_checker(*files: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(CHECKER), *(str(f) for f in files)],
        capture_output=True,
        text=True,
        cwd=REPO_ROOT,
    )


class XcstringsJsonCheckerTests(unittest.TestCase):
    """Contract tests: pass/fail cases for the format checker."""

    def _write(self, content: str) -> Path:
        tmp = Path(tempfile.mkdtemp(prefix="xcstrings-test-"))
        path = tmp / "Localizable.xcstrings"
        path.write_text(content, encoding="utf-8")
        self.addCleanup(_rm_tree, tmp)
        return path

    def test_canonical_fixture_passes(self) -> None:
        path = self._write(CANONICAL)
        proc = run_checker(path)
        self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)

    def test_legacy_layout_fails(self) -> None:
        # Pre-Xcode-27 layout: "key": value (no space before colon).
        legacy = CANONICAL.replace('" : ', '": ')
        path = self._write(legacy)
        proc = run_checker(path)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("canonical", (proc.stdout + proc.stderr).lower())

    def test_trailing_newline_fails(self) -> None:
        path = self._write(CANONICAL + "\n")
        proc = run_checker(path)
        self.assertNotEqual(proc.returncode, 0)

    def test_empty_string_key_fails(self) -> None:
        # Xcode can leave a junk "" key behind; it must be rejected.
        with_key = CANONICAL.replace(
            '  "strings" : {\n', '  "strings" : {\n    "" : {\n\n    },\n', 1
        )
        self.assertNotEqual(with_key, CANONICAL)
        path = self._write(with_key)
        proc = run_checker(path)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("empty", (proc.stdout + proc.stderr).lower())

    def test_invalid_json_fails(self) -> None:
        path = self._write("{not json")
        proc = run_checker(path)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("json", (proc.stdout + proc.stderr).lower())

    def test_missing_required_top_level_keys_fails(self) -> None:
        obj = json.loads(CANONICAL)
        del obj["version"]
        # Re-serialize canonically (input-order canon is fine here; the
        # schema check fires before the byte comparison).
        path = self._write(json.dumps(obj, ensure_ascii=False, indent=2))
        proc = run_checker(path)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("version", (proc.stdout + proc.stderr).lower())

    def test_malformed_string_entry_fails(self) -> None:
        obj = json.loads(CANONICAL)
        # Drop the value out of the en stringUnit; the schema check must fail.
        del obj["strings"]["你好"]["localizations"]["en"]["stringUnit"]["value"]
        path = self._write(json.dumps(obj, ensure_ascii=False, indent=2))
        proc = run_checker(path)
        self.assertNotEqual(proc.returncode, 0)

    def test_missing_file_fails(self) -> None:
        proc = run_checker(REPO_ROOT / "docs" / "no-such-file.xcstrings")
        self.assertNotEqual(proc.returncode, 0)

    def test_real_repo_files_pass(self) -> None:
        # The two checked-in catalogs must satisfy the Python-layer contract
        # (schema + format details; key order is the Swift checker's job).
        files = [
            REPO_ROOT / "Universe Keyboard" / "Localizable.xcstrings",
            REPO_ROOT / "Keyboard" / "Localizable.xcstrings",
        ]
        proc = run_checker(*files)
        self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)


class SwiftCanonicalCheckerTests(unittest.TestCase):
    """Byte-level check incl. ICU key order; runs only where Swift exists."""

    def setUp(self) -> None:
        probe = subprocess.run(
            ["swift", "--version"], capture_output=True, text=True
        )
        if probe.returncode != 0:
            self.skipTest("swift toolchain unavailable (e.g. ubuntu CI)")

    def test_real_repo_files_canonical(self) -> None:
        swift_checker = REPO_ROOT / "scripts" / "ci" / "check_xcstrings_canonical.swift"
        proc = subprocess.run(
            [
                "swift",
                str(swift_checker),
                str(REPO_ROOT / "Universe Keyboard" / "Localizable.xcstrings"),
                str(REPO_ROOT / "Keyboard" / "Localizable.xcstrings"),
            ],
            capture_output=True,
            text=True,
            cwd=REPO_ROOT,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)


def _rm_tree(path: Path) -> None:
    import shutil

    shutil.rmtree(path, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
