"""KOS-REPORT-ENGLISH-LINT-001: R6_ENGLISH_ONLY — report body must be English.

AGENTS.md (Human 2026-11-27, enforced 2026-11-28) requires English for all
KOS task packets, worker reports and code comments. Nothing enforced it.
This rule (R6) blocks reports whose body contains CJK characters, with
precise exemptions for fixed protocol marker lines.

Contract (red-first):
- R6: report body must contain no CJK characters (U+4E00–U+9FFF,
  U+3000–U+303F CJK punctuation, U+FF00–U+FFEF fullwidth forms).
  EXEMPT lines (CJK allowed):
    (a) badge-release closing lines — lines matching BADGE_RELEASE_PATTERNS
        (已交卸 / 已交牌|本人交牌|立即交牌|先交牌 / ``set <name> idle <task>``);
    (b) the fixed relay-section heading ``## 下一站接力（O41）``;
    (c) ``看板角色：`` prefix lines (fixed badge-role protocol prefix).
  Disable flag: --no-english-only (KOS-TEMPLATES-RELAY-001 pattern).
  Default ON for new reports; historical reports grandfathered via
  REPORT_ACK.json acked_at (same mechanism as R5) — reports acked before
  the R6 cutover stay valid; reports outside any REPORT_ACK.json-rooted
  tree are treated as pre-cutover artifacts.
  Non-terminal statuses are still subject to the rule (Chinese prose is
  wrong regardless of terminality).

Red-first test matrix:
- a report with Chinese prose fails;
- a report with only the fixed Chinese closing/marker lines passes;
- an empty report and a pure-ASCII report pass.

Stdlib only. All fixtures are synthetic and run under temp dirs; no real
task reports and no local absolute paths are committed.
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
LINT = KOS / "kos-report-lint.py"

R6_ERR = "R6_ENGLISH_ONLY"
SHA64 = "a" * 64

GRANDFATHERED_ACKED_AT = "2026-11-20T10:00:00+0800"
POST_CUTOVER_ACKED_AT = "2026-12-05T10:00:00+0800"

# A valid NEXT-HANDOFF tail note (pure ASCII — not subject to R6).
_TAIL = (
    "NEXT-HANDOFF: next_role=Quality ; packet_type=quality-review ; "
    f"input=/tmp/kos-english-fixture/SRC-001/reports/code-r0.md+{SHA64}"
)


def _ascii_done_report(tail: str | None = _TAIL) -> str:
    """A fully-ASCII DONE report that should pass all lint rules."""
    lines = [
        "DONE",
        "Lucy, Executor (code) department; runtime identity: Codex.",
        "",
        "## Summary",
        "",
        "Implemented the lint rule with red-first tests.",
        "",
        "Badge released: set Lucy idle KOS-REPORT-ENGLISH-LINT-001",
    ]
    if tail is not None:
        lines.append(tail)
    return "\n".join(lines) + "\n"


def _run_lint(report_path: Path, *extra: str) -> subprocess.CompletedProcess:
    env = os.environ.copy()
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run(
        [PY, "-B", str(LINT), str(report_path), *extra],
        capture_output=True, text=True, env=env, timeout=120)


def _seed_empty_ack(root: Path) -> None:
    """Place an empty REPORT_ACK.json so R5/R6 grandfathering does NOT apply
    (an existing book with no entry → report is post-cutover, not grandfathered)."""
    (root / "REPORT_ACK.json").write_text('{"acked": {}}', encoding="utf-8")


class R6EnglishOnlyRedTests(unittest.TestCase):
    """Red-first: these must fail before implementation, pass after."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-red-")
        self.root = Path(self._tmp.name)
        _seed_empty_ack(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    # --- must PASS (clean) ---

    def test_empty_report_passes(self) -> None:
        """An empty report file has no CJK — R6 must not fire."""
        p = self._write("empty.md", "")
        r = _run_lint(p, "--no-english-only")
        # empty file still fails first-line check, but R6 itself is clean
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_pure_ascii_report_passes(self) -> None:
        """A pure-ASCII DONE report passes R6 (and all other rules)."""
        p = self._write("ascii.md", _ascii_done_report())
        r = _run_lint(p)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_report_with_only_exempt_lines_passes(self) -> None:
        """A report whose only CJK lines are exempt markers passes R6."""
        body = (
            "DONE\n"
            "Lucy, Executor department; runtime identity: Codex.\n"
            "\n"
            "## Summary\n"
            "\n"
            "Implemented the lint rule.\n"
            "\n"
            "## 下一站接力（O41）\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
        )
        p = self._write("exempt.md", body)
        # Disable R5 (no NEXT-HANDOFF) to isolate R6.
        r = _run_lint(p, "--no-next-handoff")
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    # --- must FAIL (red) ---

    def test_report_with_chinese_prose_fails(self) -> None:
        """A report with Chinese prose in the body is blocked by R6."""
        body = (
            "DONE\n"
            "Lucy, Executor department; runtime identity: Codex.\n"
            "\n"
            "## Summary\n"
            "\n"
            "实现了 lint 规则，红测先行。\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("prose.md", body)
        r = _run_lint(p)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_chinese_in_heading_is_blocked(self) -> None:
        """A non-exempt heading with CJK is blocked."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "## 执行摘要\n"
            "\n"
            "Done.\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("heading.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_chinese_in_table_is_blocked(self) -> None:
        """A table with CJK cell content is blocked."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "| 文件 | 要点 |\n"
            "|---|---|\n"
            "| lint.py | 规则 |\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("table.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_fullwidth_paren_in_identity_line_is_blocked(self) -> None:
        """Fullwidth parens with CJK in the identity line are blocked
        (not a pure fixed protocol marker — it carries body content)."""
        body = (
            "DONE\n"
            "Lucy, Executor（代码）department; runtime identity: Codex.\n"
            "\n"
            "Done.\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("identity.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)


class R6ExemptionBoundaryTests(unittest.TestCase):
    """Precise exemption definition: only the documented markers are exempt."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-exempt-")
        self.root = Path(self._tmp.name)
        _seed_empty_ack(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def test_badge_release_line_is_exempt(self) -> None:
        """A badge-release closing line with CJK is exempt."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("badge.md", body)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_relay_section_heading_is_exempt(self) -> None:
        """The fixed relay heading ``## 下一站接力（O41）`` is exempt."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "## 下一站接力（O41）\n"
            "\n"
            "Done.\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("relay.md", body)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_set_idle_command_line_is_exempt(self) -> None:
        """A literal ``set <name> idle <task>`` line is exempt (badge-release)."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "python3 tools/kos-board.py set Lucy idle KOS-X-001\n"
            + _TAIL + "\n"
        )
        p = self._write("setidle.md", body)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_chinese_prose_on_same_line_as_exempt_prefix_is_blocked(self) -> None:
        """``看板角色：`` prefix exempts that line, but CJK prose on a
        *different* line is still blocked."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "这是中文正文。\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("mixed.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)


class R6DisableFlagTests(unittest.TestCase):
    """--no-english-only disables R6 entirely."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-flag-")
        self.root = Path(self._tmp.name)
        _seed_empty_ack(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_flag_disables_r6(self) -> None:
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "这是中文正文。\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self.root / "flag.md"
        p.write_text(body, encoding="utf-8")
        r = _run_lint(p, "--no-english-only")
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)


class R6GrandfatherTests(unittest.TestCase):
    """Historical reports acked before the R6 cutover are grandfathered."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-grand-")
        self.home = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write_report(self, text: str) -> Path:
        d = self.home / "TASK-G" / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / "code-r1.md"
        p.write_text(text, encoding="utf-8")
        return p

    def _ack(self, report: Path, acked_at: str) -> None:
        book_path = self.home / "REPORT_ACK.json"
        book = {"acked": {}}
        if book_path.is_file():
            book = json.loads(book_path.read_text(encoding="utf-8"))
        rel = str(report.relative_to(self.home))
        book["acked"][rel] = {
            "sha256": hashlib.sha256(report.read_bytes()).hexdigest(),
            "acked_at": acked_at,
        }
        book_path.write_text(
            json.dumps(book, ensure_ascii=False, indent=2), encoding="utf-8")

    def test_grandfathered_acked_before_cutover_is_exempt(self) -> None:
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "这是中文正文。\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write_report(body)
        self._ack(p, GRANDFATHERED_ACKED_AT)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_acked_after_cutover_still_blocked(self) -> None:
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "这是中文正文。\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write_report(body)
        self._ack(p, POST_CUTOVER_ACKED_AT)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
