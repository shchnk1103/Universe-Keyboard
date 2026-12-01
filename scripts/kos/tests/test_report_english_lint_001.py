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

    def test_badge_release_separators_preserve_english_only(self) -> None:
        for token in ("已交卸", "已交牌", "本人交牌", "立即交牌", "先交牌"):
            for separator in ("：", ":", " "):
                for text, blocked in (("Cole releases the badge.", False),
                                      ("仍有中文正文", True)):
                    with self.subTest(token=token, separator=separator, blocked=blocked):
                        body = _ascii_done_report().replace(
                            "Badge released: set Lucy idle KOS-REPORT-ENGLISH-LINT-001",
                            token + separator + text)
                        p = self._write("badge-separator.md", body)
                        r = _run_lint(p)
                        self.assertEqual(R6_ERR in r.stdout + r.stderr, blocked,
                                         r.stdout + r.stderr)

    def test_unrelated_fullwidth_colon_is_still_blocked(self) -> None:
        body = _ascii_done_report().replace(
            "Implemented the lint rule with red-first tests.", "Note：English text.")
        p = self._write("unrelated-colon.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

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
        """A1: Chinese prose *on the exempt line itself* is blocked.

        The prefix ``看板角色：`` and the badge token ``已交卸`` are fixed
        protocol markers; free-text Chinese appended after them on the
        same line is not protocol and must not escape.

        (The previous version of this test asserted on Chinese prose in a
        *different* line, so the same-line escape was never covered —
        the test passed for the wrong reason while the implementation
        exempted the whole line.)
        """
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "看板角色：Lucy 已交卸 另外中文叙述\n"
            + _TAIL + "\n"
        )
        p = self._write("mixed.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_chinese_prose_after_set_idle_command_is_blocked(self) -> None:
        """A3: Chinese prose after a ``set … idle`` command is blocked.

        The command itself is exempt protocol; trailing prose is not.
        """
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "python3 tools/kos-board.py set Lucy idle KOS-X-001 另外中文\n"
            + _TAIL + "\n"
        )
        p = self._write("setidle-prose.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_chinese_prose_after_badge_release_token_is_blocked(self) -> None:
        """A4: Chinese prose after a bare ``已交卸`` token is blocked."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "已交卸，另外中文\n"
            + _TAIL + "\n"
        )
        p = self._write("badge-prose.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_chinese_prose_on_a_different_line_is_blocked(self) -> None:
        """A companion of A1: CJK prose on its own line is blocked too."""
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


class R6NextHandoffBoundaryTests(unittest.TestCase):
    """Defect 2: the NEXT-HANDOFF tail note is a machine-readable protocol
    line — it must not become a free-text Chinese escape hatch.

    Exemption is granted only when the line matches the R5 protocol
    grammar ``NEXT_HANDOFF_RE`` (next_role / packet_type / input+sha).
    A line that merely *starts* with ``NEXT-HANDOFF:`` and then carries
    Chinese prose does not match the grammar, so it is NOT exempt and the
    Chinese is blocked.

    Regression guard: a legitimate tail note whose ``next_role`` uses the
    full-width parenthesis form actually present in real reports
    (``next_role=Jack（PM）``) must stay exempt — the fix must not
    blanket-reject every non-ASCII byte.
    """

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-nh-")
        self.root = Path(self._tmp.name)
        _seed_empty_ack(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def test_chinese_prose_on_the_next_handoff_line_is_blocked(self) -> None:
        """A2: Chinese free text appended to a NEXT-HANDOFF line is blocked.

        The assertion is on the *same* line as the exempt prefix — the
        previous implementation exempted the whole line, so this escaped.
        """
        bad_tail = (
            "NEXT-HANDOFF: next_role=Jack ; packet_type=none ; "
            f"input=/tmp/kos-english-fixture/SRC-001/reports/code-r0.md+{SHA64}"
            " 另外中文说明"
        )
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Implemented the lint rule.\n"
            "\n"
            + bad_tail + "\n"
        )
        p = self._write("nh-prose.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_next_handoff_line_that_is_only_a_prefix_is_blocked(self) -> None:
        """A NEXT-HANDOFF line lacking the protocol fields is not exempt."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Implemented the lint rule.\n"
            "\n"
            "NEXT-HANDOFF: 这里是一段中文\n"
        )
        p = self._write("nh-prefix-only.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_legitimate_next_handoff_with_fullwidth_role_is_exempt(self) -> None:
        """A well-formed tail note using the real ``Jack（PM）`` role form
        stays exempt — the exemption is grammar-based, not ASCII-based."""
        good_tail = (
            "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
            f"input=/tmp/kos-english-fixture/SRC-001/reports/code-r0.md+{SHA64}"
        )
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Implemented the lint rule.\n"
            "\n"
            + good_tail + "\n"
        )
        p = self._write("nh-valid.md", body)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)


class R6CJKCoverageTests(unittest.TestCase):
    """Defect 3: the CJK detector must cover Japanese kana and Hangul too.

    The original character class only covered CJK ideographs, CJK
    punctuation and fullwidth forms, so Japanese kana (U+3040–U+30FF) and
    Hangul syllables (U+AC00–U+D7AF) slipped through — Chinese prose is
    wrong in a report regardless of which CJK script it is written in.
    """

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-cjk-")
        self.root = Path(self._tmp.name)
        _seed_empty_ack(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def _assert_blocked(self, name: str, prose: str) -> None:
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            + prose + "\n"
            + _TAIL + "\n"
        )
        p = self._write(name, body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr,
                      f"expected R6 to block {prose!r}: {r.stdout}{r.stderr}")

    def test_japanese_kana_is_blocked(self) -> None:
        """C1: Japanese kana (U+3040–U+30FF) is blocked.

        The sample is *pure kana* on purpose: mixing in kanji would let
        the old ideograph-only character class block the line for the
        wrong reason, and the case would pass without ever exercising
        the kana range.
        """
        self._assert_blocked("kana.md", "\u3053\u3093\u306b\u3061\u306f\u306f\u30d5\u30e9\u30b8\u30fc")

    def test_hangul_syllables_are_blocked(self) -> None:
        """C2: Hangul syllables (U+AC00–U+D7AF) are blocked.

        Pure Hangul, for the same reason as the kana case above.
        """
        self._assert_blocked("hangul.md", "\uc548\ub155\ud558\uc138\uc694")

    def test_cjk_extension_a_is_blocked(self) -> None:
        """CJK extension A (U+3400–U+4DBF) is blocked too.

        Pure extension-A characters — no ideographs, so the assertion
        cannot be satisfied by the pre-existing U+4E00–U+9FFF range.
        """
        self._assert_blocked("ext-a.md", "\u3400\u3401\u3402")

    def test_cjk_punctuation_only_is_blocked(self) -> None:
        """B2: CJK punctuation (U+3000–U+303F / fullwidth forms) is blocked
        even when no ideograph is present."""
        self._assert_blocked("punct.md", "。，（）：")

    def test_fullwidth_space_only_is_blocked(self) -> None:
        """B3: the ideographic space U+3000 is blocked on its own."""
        self._assert_blocked("ideographic-space.md", "\u3000")

    def test_japanese_punctuation_only_is_blocked(self) -> None:
        """C3: Japanese punctuation (U+FF01 / U+FF1F) is blocked on its own."""
        self._assert_blocked("jp-punct.md", "\uff01\uff1f")


class R6ProtocolMarkerCompatibilityTests(unittest.TestCase):
    """R6 must not make a report unlintable.

    The KOS toolchain itself mandates CJK protocol markers: the three-line
    final message (``结论：`` / ``下一位交付：`` / ``报告：``) is required by
    CHECK_FINAL_BLOCK, the relay heading by the O41 rule, and the suggestions
    heading by kos_suggest.py. A report whose prose is entirely English but
    which carries those mandated markers MUST still lint clean — otherwise
    every English report becomes permanently red and the rule is unusable.
    """

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-compat-")
        self.root = Path(self._tmp.name)
        _seed_empty_ack(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def _english_report_with_mandated_markers(self) -> str:
        """An all-English report that still carries every mandated CJK marker."""
        return (
            "DONE\n"
            "Lucy, Executor (code) department; runtime identity: Codex.\n"
            "\n"
            "## Summary\n"
            "\n"
            "Implemented the lint rule with red-first tests on both interpreters.\n"
            "\n"
            "## 观察与改进意见\n"
            "\n"
            "None.\n"
            "\n"
            "## 下一站接力（O41）\n"
            "\n"
            "- next_role: Quality 部门\n"
            "- next_step: Independent review of the exemption boundary.\n"
            "\n"
            "```text\n"
            "交回：Quality 部门\n"
            "下一位交付：R6 exemption boundary\n"
            "报告：this report\n"
            "```\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )

    def test_english_report_with_mandated_markers_passes(self) -> None:
        """The whole point: English prose + mandated CJK markers → clean."""
        p = self._write("compat.md", self._english_report_with_mandated_markers())
        r = _run_lint(p)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_three_line_final_labels_are_exempt(self) -> None:
        """The three-line final-message labels are exempt individually."""
        for label in ("结论：", "下一位交付：", "报告："):
            with self.subTest(label=label):
                body = (
                    "DONE\n"
                    "Lucy, Executor department.\n"
                    "\n"
                    "Done.\n"
                    "\n"
                    f"{label} Some English value.\n"
                    "看板角色：Lucy 已交卸\n"
                    + _TAIL + "\n"
                )
                p = self._write(f"label-{label[:2]}.md", body)
                r = _run_lint(p)
                self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_suggestions_section_heading_is_exempt(self) -> None:
        """The ``观察与改进意见`` section heading is exempt."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "## 观察与改进意见\n"
            "\n"
            "None.\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("suggest.md", body)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_chinese_prose_after_a_final_label_is_still_blocked(self) -> None:
        """The label is exempt, but Chinese prose on the SAME line after it is
        not — the exemption covers the fixed marker, not arbitrary content."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "结论：这是中文正文。\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("label-prose.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    def test_department_role_name_after_a_final_label_is_exempt(self) -> None:
        """E1: ``结论：Quality 部门`` is exempt — the department name is
        fixed role-pool vocabulary, not free-text prose."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "结论：Quality 部门\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("label-dept.md", body)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_relay_next_role_department_name_is_exempt(self) -> None:
        """E2: the relay section's ``next_role: Quality 部门`` line is exempt
        — the role-pool name is fixed vocabulary."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "## 下一站接力（O41）\n"
            "\n"
            "- next_role: Quality 部门\n"
            "- next_step: Independent review of the exemption boundary.\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("relay-dept.md", body)
        r = _run_lint(p)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def test_free_chinese_next_role_value_is_blocked(self) -> None:
        """The relay section's ``next_role`` value is protocol vocabulary —
        but an arbitrary Chinese value in that slot is still prose."""
        body = (
            "DONE\n"
            "Lucy, Executor department.\n"
            "\n"
            "Done.\n"
            "\n"
            "## 下一站接力（O41）\n"
            "\n"
            "- next_role: 这里是一段中文\n"
            "- next_step: Independent review of the exemption boundary.\n"
            "\n"
            "看板角色：Lucy 已交卸\n"
            + _TAIL + "\n"
        )
        p = self._write("relay-free-cn.md", body)
        r = _run_lint(p)
        self.assertIn(R6_ERR, r.stdout + r.stderr)


class R6FencedCodeExemptionTests(unittest.TestCase):
    """CJK inside a *closed* fenced code block is evidence, not prose.

    A worker report must embed raw machine output (compiler errors, test
    logs) verbatim as evidence; that output is frequently Chinese. The
    agreed wording: fenced code blocks are exempt from R6, but everything
    outside a fence is still English-only.

    Fence pairing is deliberate: an opening fence with no matching closing
    fence grants NO exemption, so a dangling ``` cannot be used to swallow
    the rest of the report's Chinese.
    """

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-r6-fence-")
        self.root = Path(self._tmp.name)
        _seed_empty_ack(self.root)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write(self, name: str, body_lines: list[str]) -> Path:
        """A valid DONE report whose body sits between the header and the
        badge-release/tail-note closing lines."""
        text = "\n".join(
            [
                "DONE",
                "Lucy, Executor (code) department; runtime identity: Codex.",
                "",
                "## Summary",
                "",
                "Implemented the lint rule with red-first tests.",
                "",
            ] + body_lines + [
                "",
                "Badge released: set Lucy idle KOS-R6-FENCED-001",
                _TAIL,
            ]
        ) + "\n"
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def _assert_r6_clean(self, name: str, body_lines: list[str]) -> None:
        r = _run_lint(self._write(name, body_lines))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn(R6_ERR, r.stdout + r.stderr)

    def _assert_r6_blocked(self, name: str, body_lines: list[str]) -> None:
        r = _run_lint(self._write(name, body_lines))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn(R6_ERR, r.stdout + r.stderr)

    # --- must PASS: closed fenced blocks are evidence ---

    def test_chinese_inside_fenced_block_passes(self) -> None:
        """Red-first: Chinese machine output inside a closed fence is exempt."""
        self._assert_r6_clean("fenced-cjk.md", [
            "```text",
            "编译失败：找不到模块 Foo",
            "error: 未定义的符号 bar",
            "```",
        ])

    def test_chinese_inside_plain_fence_without_info_string_passes(self) -> None:
        """A fence without an info string is still a fence."""
        self._assert_r6_clean("fenced-noinfo.md", [
            "```",
            "错误：文件不存在",
            "```",
        ])

    def test_fence_may_be_indented_up_to_three_spaces(self) -> None:
        """CommonMark allows an opening fence indented up to three spaces."""
        self._assert_r6_clean("fenced-indented.md", [
            "   ```text",
            "错误：文件不存在",
            "   ```",
        ])

    def test_multiple_closed_fences_are_exempt(self) -> None:
        """Every properly closed fence is exempt, not just the first one."""
        self._assert_r6_clean("fenced-multiple.md", [
            "```text",
            "错误一",
            "```",
            "",
            "```text",
            "错误二",
            "```",
        ])

    # --- must FAIL: the rule is only narrowed, never switched off ---

    def test_chinese_outside_fenced_block_is_blocked(self) -> None:
        """Reverse case: Chinese prose before a fence is still blocked."""
        self._assert_r6_blocked("fenced-outside-before.md", [
            "这是围栏外的中文正文。",
            "```text",
            "error: not found",
            "```",
        ])

    def test_chinese_after_a_closed_fence_is_blocked(self) -> None:
        """Reverse case: the exemption ends at the closing fence."""
        self._assert_r6_blocked("fenced-outside-after.md", [
            "```text",
            "error: not found",
            "```",
            "这是围栏外的中文正文。",
        ])

    def test_chinese_between_two_closed_fences_is_blocked(self) -> None:
        """Reverse case: text between two fences is outside both."""
        self._assert_r6_blocked("fenced-between.md", [
            "```text",
            "错误一",
            "```",
            "围栏之间的中文",
            "```text",
            "错误二",
            "```",
        ])

    def test_unclosed_fence_does_not_grant_exemption(self) -> None:
        """Security case: an opening fence with no closing fence exempts
        nothing — otherwise one dangling ``` would swallow the report."""
        self._assert_r6_blocked("fenced-unclosed.md", [
            "```text",
            "编译失败：找不到模块 Foo",
        ])

    def test_inline_code_does_not_grant_exemption(self) -> None:
        """Only fenced blocks are exempt; single-backtick inline code is not."""
        self._assert_r6_blocked("inline-code.md", [
            "Inline sample: `错误` is still prose.",
        ])

    def test_tilde_fence_does_not_grant_exemption(self) -> None:
        """Scope guard: per the agreed wording only backtick fences are
        exempt. A tilde fence is ordinary text."""
        self._assert_r6_blocked("tilde-fence.md", [
            "~~~text",
            "错误：文件不存在",
            "~~~",
        ])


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


class R6Rev5FixtureTests(unittest.TestCase):
    PASS_LINES = [
        "交回：Jack（PM）",
        "交回：Quality 部门（Quality Reviewer）",
        "派给：Lucy（Executor·代码）",
        "派给：Pete（Preflight 独立预检）",
        "看板角色：Ivy 已交卸",
    ]
    FAIL_LINES = [
        "交回：麻烦帮我复核一下这个包，重点看边界（PM）",
        "派给：这个任务交给他来跟进一下比较好",
    ]

    def assert_lines(self, lines, blocked):
        with tempfile.TemporaryDirectory(prefix="kos-r6-rev5-") as tmp:
            root = Path(tmp)
            _seed_empty_ack(root)
            for line in lines:
                with self.subTest(line=line):
                    report = root / "report.md"
                    report.write_text("DONE\nLucy, Executor.\n" + line + "\n" + _TAIL + "\n", encoding="utf-8")
                    result = _run_lint(report)
                    self.assertEqual(R6_ERR in result.stdout, blocked, result.stdout)

    def test_protocol_lines_pass(self):
        self.assert_lines(self.PASS_LINES, False)

    def test_prose_lines_fail(self):
        self.assert_lines(self.FAIL_LINES, True)


class R6Rev3BoundaryTests(unittest.TestCase):
    def test_protocol_and_prose_boundaries(self) -> None:
        cases = {
            "交回：Jack（PM）": False,
            "交回：Quality 部门（Quality Reviewer）": False,
            "派给：Lucy（Executor·代码）": False,
            "派给：Pete（Preflight 独立预检）": False,
            "交回：这是一段中文（PM）": True,
            "（这是一整段自由中文散文）部门": True,
            "结论：（这是一整段自由中文散文）部门": True,
            "交回：Executor（代码）部门": False,
            "结论：Quality 部门": False,
            f"NEXT-HANDOFF: next_role=这是中文散文 ; packet_type=none ; input=/tmp/x.md+{SHA64}": True,
            f"NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; input=/tmp/x.md+{SHA64}": False,
            f"NEXT-HANDOFF: next_role=Jack（中文） ; packet_type=none ; input=/tmp/x.md+{SHA64}": True,
        }
        with tempfile.TemporaryDirectory(prefix="kos-r6-rev3-") as tmp:
            root = Path(tmp)
            _seed_empty_ack(root)
            for line, blocked in cases.items():
                with self.subTest(line=line):
                    report = root / "report.md"
                    report.write_text("DONE\nLucy, Executor.\n" + line + "\n" + _TAIL + "\n", encoding="utf-8")
                    result = _run_lint(report)
                    self.assertEqual(R6_ERR in result.stdout, blocked, result.stdout)


if __name__ == "__main__":
    unittest.main()
