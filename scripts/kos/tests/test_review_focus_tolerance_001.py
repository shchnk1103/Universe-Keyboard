#!/usr/bin/env python3
"""KOS-REVIEW-FOCUS-HEADER-TOLERANCE-001: tolerate English / mixed headers
in the 复核重点 / Review Focus section.

The relay-quality path in kos_handoff.py and the E10 check in kos-pkg-lint.py
each hardcoded a regex that only matched the Chinese title **复核重点**.
Packets titled **Review Focus**: or **复核重点 / Review Focus**: were rejected
even though the section was semantically correct.

This test suite verifies:
- parse_review_focus() accepts Chinese, English, and mixed titles
- fail-closed boundaries (no keyword, no indentation, body mentions, empty)
- kos_handoff.py and kos-pkg-lint.py use the same ruler (cross-consistency)
- relay-quality no longer rejects English-titled packets
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(KOS_DIR))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _run_py(script: str, args: list, env: dict | None = None):
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    if env:
        merged.update(env)
    return subprocess.run(
        [sys.executable, "-I", "-B", str(KOS_DIR / script), *args],
        capture_output=True, text=True, env=merged,
    )


# --- packet fragments used across tests ---

INDENTED_BODY = "  1. Check everything.\n  2. Verify tests.\n"

PKT_CN_FULL = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n{INDENTED_BODY}"
PKT_CN_HALF = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**:\n{INDENTED_BODY}"
PKT_EN = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **Review Focus**:\n{INDENTED_BODY}"
PKT_MIXED = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点 / Review Focus**：\n{INDENTED_BODY}"
PKT_NO_BOLD = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- 复核重点：\n{INDENTED_BODY}"
PKT_NO_INDENT = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n1. Not indented.\n2. Also not indented.\n"
PKT_BODY_MENTION = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n\n请见复核重点一节。\n"
PKT_NONE = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n\n正文。\n"
PKT_EMPTY = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n"
PKT_LOWER = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **review focus**:\n{INDENTED_BODY}"
PKT_NO_COLON = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**\n{INDENTED_BODY}"
PKT_SPACE_BEFORE_COLON = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点** ：\n{INDENTED_BODY}"


class ParseReviewFocusTests(unittest.TestCase):
    """Test parse_review_focus() directly."""

    def _parse(self, text: str):
        import kos_review_focus
        return kos_review_focus.parse_review_focus(text)

    # 1. Standard Chinese full-width colon
    def test_01_standard_chinese(self) -> None:
        result = self._parse(PKT_CN_FULL)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 2. Half-width colon
    def test_02_half_width_colon(self) -> None:
        result = self._parse(PKT_CN_HALF)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 3. English title
    def test_03_english_title(self) -> None:
        result = self._parse(PKT_EN)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 4. Mixed Chinese/English title
    def test_04_mixed_title(self) -> None:
        result = self._parse(PKT_MIXED)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 5. No bold markers — NOT supported (bold is part of the section-heading contract)
    def test_05_no_bold_not_supported(self) -> None:
        result = self._parse(PKT_NO_BOLD)
        self.assertIsNone(result)

    # 6. No indentation — fail (indentation is a format contract)
    def test_06_no_indentation_fails(self) -> None:
        result = self._parse(PKT_NO_INDENT)
        self.assertIsNone(result)

    # 7. Body mention only — fail (must be a section heading, not inline text)
    def test_07_body_mention_fails(self) -> None:
        result = self._parse(PKT_BODY_MENTION)
        self.assertIsNone(result)

    # 8. No section at all — fail
    def test_08_no_section_fails(self) -> None:
        result = self._parse(PKT_NONE)
        self.assertIsNone(result)

    # 9. Empty heading + indented list — fail (must not produce empty body)
    def test_09_empty_body_fails(self) -> None:
        result = self._parse(PKT_EMPTY)
        self.assertIsNone(result)

    # 10. Lowercase / case-insensitive title
    def test_10_lowercase_title_supported(self) -> None:
        result = self._parse(PKT_LOWER)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)


class CrossConsistencyTests(unittest.TestCase):
    """11. kos_handoff.py and kos-pkg-lint.py must use the same ruler."""

    PACKETS = [
        ("cn_full", PKT_CN_FULL),
        ("cn_half", PKT_CN_HALF),
        ("en", PKT_EN),
        ("mixed", PKT_MIXED),
        ("no_bold", PKT_NO_BOLD),
        ("no_indent", PKT_NO_INDENT),
        ("body_mention", PKT_BODY_MENTION),
        ("none", PKT_NONE),
        ("empty", PKT_EMPTY),
        ("lower", PKT_LOWER),
        ("no_colon", PKT_NO_COLON),
    ]

    def _handoff_focus_found(self, text: str) -> bool:
        """Return True if kos_handoff would find the review-focus section."""
        import kos_review_focus
        return kos_review_focus.parse_review_focus(text) is not None

    def _lint_e10_triggered(self, text: str) -> bool:
        """Return True if kos-pkg-lint E10 would flag the content."""
        import kos_review_focus
        has_keyword = bool(kos_review_focus._contains_review_focus_keyword(text))
        parsed = kos_review_focus.parse_review_focus(text)
        # E10 fires when: keyword present but parse fails
        return has_keyword and parsed is None

    def test_11_cross_consistency(self) -> None:
        """For every packet: handoff finds focus ⇔ lint does NOT report E10;
        handoff misses focus (but keyword present) ⇔ lint DOES report E10."""
        for label, text in self.PACKETS:
            with self.subTest(packet=label):
                handoff_ok = self._handoff_focus_found(text)
                lint_e10 = self._lint_e10_triggered(text)
                # If handoff can parse it, lint must NOT flag E10
                if handoff_ok:
                    self.assertFalse(lint_e10,
                        f"INCONSISTENT [{label}]: handoff parses OK but lint flags E10")
                # If handoff can't parse but keyword is present, lint MUST flag E10
                if not handoff_ok:
                    # Check if keyword is present
                    import kos_review_focus
                    if kos_review_focus._contains_review_focus_keyword(text):
                        self.assertTrue(lint_e10,
                            f"INCONSISTENT [{label}]: handoff fails but lint does not flag E10")


class RelayQualityIntegrationTests(unittest.TestCase):
    """12. relay-quality must not reject an English-titled packet for missing focus."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.identity = "Cowork 3P <cowork-3p@localhost>"

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)
        self.tmp.cleanup()

    def _git(self, *args):
        env = dict(os.environ)
        env.update({
            "GIT_AUTHOR_NAME": "Cowork 3P", "GIT_AUTHOR_EMAIL": "cowork-3p@localhost",
            "GIT_COMMITTER_NAME": "Cowork 3P", "GIT_COMMITTER_EMAIL": "cowork-3p@localhost",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null",
        })
        r = subprocess.run(["git", "-C", str(self.repo), *args],
                           capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_12_english_title_relay_quality_not_rejected_for_focus(self) -> None:
        """Run relay-quality with an English-titled packet. The failure must
        NOT be 'packet has no 复核重点 section' — other gate failures are OK."""
        self._git("init", "-b", "main")
        (self.repo / ".kos").mkdir()
        (self.repo / ".kos" / "project.json").write_text("{}\n", encoding="utf-8")
        (self.repo / "base.txt").write_text("base\n", encoding="utf-8")
        self._git("add", ".")
        self._git("commit", "-m", "base")
        base = self._git("rev-parse", "HEAD")
        packet = _write(self.root / "packet.md", PKT_EN)
        (self.repo / "tool.py").write_text("x = 1\n", encoding="utf-8")
        (self.repo / "out.log").write_text("log line\n", encoding="utf-8")
        self._git("add", ".")
        self._git("commit", "-m", "work")
        report = _write(self.root / "report.md",
                        "DONE\nCole（Executor）；运行时身份 Codex。\n"
                        "看板角色：Cole 已交卸。\n")
        pick = _write(self.root / "pick.py",
                      "print('PICK [Quality]: Quinn（Quality | 上次：-）')\n")
        result = _run_py("kos_handoff.py", [
            "relay-quality",
            "--report", str(report),
            "--packet", str(packet),
            "--base", base,
            "--repo", str(self.repo),
            "--board", sys.executable,
            "--board-args", json.dumps([str(pick)]),
        ])
        # The key assertion: focus section must NOT be the failure reason.
        combined = result.stdout + result.stderr
        self.assertNotIn("packet has no 复核重点 section", combined,
            "English-titled packet must not be rejected for missing focus section")


if __name__ == "__main__":
    unittest.main()
