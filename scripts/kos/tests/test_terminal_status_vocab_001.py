"""KOS-TERMINAL-STATUS-VOCAB-UNIFY-001: one authoritative terminal-status vocabulary.

Six KOS tools each hard-coded their own terminal-status word list, so they
drifted: kos-pm-poll.py knew 8 tokens, kos-board.py knew 2 in one place and
7 in another, kos-seat-preflight.py knew 7, kos_watch.py knew 6, and
kos-report-lint.py knew 9 plus 2 lint-only extras. A report whose first line
was ``WAITING_CI`` was terminal for one tool and unknown to another, so
the queue slot was never released.

This module locks the unification:

- ``scripts/kos/kos_terminal_status.py`` owns the single source of truth:
  ``TERMINAL_STATUSES`` (8 tokens) and ``LEGACY_TERMINAL_PREFIXES``.
- every consumer imports from it instead of repeating the list;
- ``is_terminal_first_line`` reproduces the historical classification
  semantics of kos-pm-poll.py's ``classify_first_line`` exactly;
- ``has_terminal_head`` is the "first token is terminal" convenience used by
  the board / seat-preflight / watch tools.

Decision on the CJK-prefixed first line (Human 2026-11-30, PM supplement):
option (A) — a restricted prefix whitelist accepts ``终态 PASS — ...`` as
terminal. The whitelist is intentionally narrow: it holds the fixed
protocol prefixes the KOS toolchain itself emits, and nothing else. A
report line such as ``这个报告 PASS`` is NOT accepted. Option (B) (reject
with an actionable hint) is therefore implemented as the fallback for
anything outside the whitelist, with the hint naming the bare token.

Red-first test matrix:
- the vocabulary has exactly the 8 authoritative tokens;
- every bare token classifies as terminal;
- legacy-suffixed lines (``DONE — 说明``) classify as terminal+legacy;
- the CJK-prefixed line ``终态 PASS — 说明`` classifies as terminal
  (option A) — paired against a NON-terminal line that merely mentions a
  token in prose;
- a look-alike token (``DONEISH``) does not classify as terminal;
- each consumer tool exposes the unified vocabulary.
"""
from __future__ import annotations

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"

# The authoritative vocabulary — the 8 tokens the packet names.
EXPECTED_TERMINAL_STATUSES = (
    "CHANGES_REQUESTED",
    "WAITING_CI",
    "DONE",
    "PASS",
    "FAIL",
    "STOPPED",
    "BLOCKED",
    "PARTIAL",
)
EXPECTED_LEGACY_PREFIXES = ("DONE", "STOPPED", "PASS", "FAIL", "CHANGES_REQUESTED")


def _load_module(name: str, path: Path):
    """Load a scripts/kos module by path without importing the package."""
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader, f"cannot load {path}"
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


class TerminalStatusVocabularyTests(unittest.TestCase):
    """The authoritative vocabulary itself."""

    def test_terminal_statuses_has_exactly_the_eight_tokens(self) -> None:
        mod = _load_module("kos_terminal_status", KOS / "kos_terminal_status.py")
        self.assertEqual(
            tuple(mod.TERMINAL_STATUSES), EXPECTED_TERMINAL_STATUSES)

    def test_legacy_terminal_prefixes_matches_poll(self) -> None:
        mod = _load_module("kos_terminal_status", KOS / "kos_terminal_status.py")
        self.assertEqual(
            tuple(mod.LEGACY_TERMINAL_PREFIXES), EXPECTED_LEGACY_PREFIXES)

    def test_bare_tokens_classify_as_terminal_non_legacy(self) -> None:
        mod = _load_module("kos_terminal_status", KOS / "kos_terminal_status.py")
        for token in EXPECTED_TERMINAL_STATUSES:
            with self.subTest(token=token):
                self.assertEqual(mod.is_terminal_first_line(token),
                                 (token, False))

    def test_has_terminal_head_for_every_token(self) -> None:
        mod = _load_module("kos_terminal_status", KOS / "kos_terminal_status.py")
        for token in EXPECTED_TERMINAL_STATUSES:
            with self.subTest(token=token):
                self.assertTrue(mod.has_terminal_head(token))

    def test_has_terminal_head_uses_first_token_only(self) -> None:
        mod = _load_module("kos_terminal_status", KOS / "kos_terminal_status.py")
        self.assertTrue(mod.has_terminal_head("DONE — some explanation"))
        self.assertTrue(mod.has_terminal_head("WAITING_CI"))
        self.assertFalse(mod.has_terminal_head("IN-PROGRESS"))
        self.assertFalse(mod.has_terminal_head(""))


class TerminalFirstLineClassificationTests(unittest.TestCase):
    """classify semantics — including the CJK-prefix decision (option A)."""

    def setUp(self) -> None:
        self.mod = _load_module(
            "kos_terminal_status", KOS / "kos_terminal_status.py")

    def test_legacy_suffixed_line_is_terminal_and_legacy(self) -> None:
        self.assertEqual(self.mod.is_terminal_first_line("DONE — 说明"),
                         ("DONE", True))
        self.assertEqual(self.mod.is_terminal_first_line("PASS: all green"),
                         ("PASS", True))

    def test_lookalike_token_is_not_terminal(self) -> None:
        """``DONEISH`` must not classify — the separator rule protects it."""
        self.assertEqual(self.mod.is_terminal_first_line("DONEISH"),
                         (None, False))
        self.assertEqual(self.mod.is_terminal_first_line("FAILed"),
                         (None, False))

    def test_non_terminal_first_lines(self) -> None:
        for line in ("IN-PROGRESS", "", "TODO", "DONEISH"):
            with self.subTest(line=line):
                self.assertEqual(self.mod.is_terminal_first_line(line),
                                 (None, False))

    # --- option (A): restricted CJK-prefix whitelist ---

    def test_cjk_prefixed_terminal_line_is_terminal(self) -> None:
        """``终态 PASS — 已按冻结输入完成`` is terminal (option A).

        The PM hit this live: kos-pm-poll.py ack rejected the report with
        "not a terminal-state report" because the CJK prefix hid the token.
        """
        self.assertEqual(
            self.mod.is_terminal_first_line("终态 PASS — 已按冻结输入完成…"),
            ("PASS", True))
        self.assertEqual(self.mod.is_terminal_first_line("终态 DONE"),
                         ("DONE", True))

    def test_cjk_prefixed_line_is_terminal_for_every_whitelisted_prefix(self) -> None:
        for prefix in self.mod.CJK_TERMINAL_PREFIXES:
            with self.subTest(prefix=prefix):
                status, legacy = self.mod.is_terminal_first_line(
                    f"{prefix} PASS — 说明")
                self.assertEqual(status, "PASS")
                self.assertTrue(legacy)

    def test_cjk_prefix_whitelist_is_restricted(self) -> None:
        """Only the fixed protocol prefixes are accepted — not any prefix."""
        self.assertEqual(
            self.mod.is_terminal_first_line("这个报告 PASS — 说明"),
            (None, False))
        self.assertEqual(
            self.mod.is_terminal_first_line("随便写点前缀 DONE"),
            (None, False))

    def test_cjk_prefixed_non_terminal_token_stays_non_terminal(self) -> None:
        """A prefix in front of a NON-terminal word is still non-terminal."""
        self.assertEqual(self.mod.is_terminal_first_line("终态 IN-PROGRESS"),
                         (None, False))

    def test_bare_token_wins_over_prefix_tolerance(self) -> None:
        """A bare token is never reported as legacy."""
        for token in EXPECTED_TERMINAL_STATUSES:
            with self.subTest(token=token):
                self.assertEqual(self.mod.is_terminal_first_line(token),
                                 (token, False))

    def test_non_legacy_prefix_tokens_have_no_suffix_tolerance(self) -> None:
        """WAITING_CI / BLOCKED / PARTIAL keep the bare-line-only rule."""
        self.assertEqual(self.mod.is_terminal_first_line("WAITING_CI — running"),
                         (None, False))
        self.assertEqual(self.mod.is_terminal_first_line("BLOCKED — reason"),
                         (None, False))
        self.assertEqual(self.mod.is_terminal_first_line("PARTIAL — half"),
                         (None, False))


class ConsumerToolUnificationTests(unittest.TestCase):
    """Every consumer tool must expose the unified vocabulary."""

    def _load(self, name: str, filename: str):
        return _load_module(name, KOS / filename)

    def test_board_task_has_terminal_report_recognises_waiting_ci(self) -> None:
        """kos-board.py's _task_has_terminal_report used to know only
        DONE/PASS — a WAITING_CI report never released the queue slot."""
        board = self._load("kos_board_vocab", "kos-board.py")
        self.assertEqual(
            tuple(board.TERMINAL_STATUSES), EXPECTED_TERMINAL_STATUSES)

        with tempfile.TemporaryDirectory(prefix="kos-vocab-board-") as tmp:
            home = Path(tmp)
            reports = home / "TASK-X" / "reports"
            reports.mkdir(parents=True)
            (reports / "code-r1.md").write_text(
                "WAITING_CI\n\nWaiting for CI.\n", encoding="utf-8")
            board.HOME = str(home)
            self.assertTrue(board._task_has_terminal_report("TASK-X"))

    def test_board_running_terminal_tuple_is_unified(self) -> None:
        board = self._load("kos_board_vocab2", "kos-board.py")
        self.assertEqual(
            tuple(board.TERMINAL_STATUSES), EXPECTED_TERMINAL_STATUSES)

    def test_seat_preflight_terminal_heads_contains_waiting_ci(self) -> None:
        pre = self._load("kos_seat_preflight_vocab", "kos-seat-preflight.py")
        self.assertIn("WAITING_CI", tuple(pre.TERMINAL_HEADS))
        self.assertEqual(
            tuple(pre.TERMINAL_HEADS), EXPECTED_TERMINAL_STATUSES)

    def test_watch_status_words_contains_changes_requested_and_waiting_ci(self) -> None:
        watch = self._load("kos_watch_vocab", "kos_watch.py")
        self.assertIn("CHANGES_REQUESTED", tuple(watch.STATUS_WORDS))
        self.assertIn("WAITING_CI", tuple(watch.STATUS_WORDS))
        self.assertEqual(
            tuple(watch.STATUS_WORDS), EXPECTED_TERMINAL_STATUSES)

    def test_report_lint_keeps_lint_only_extras(self) -> None:
        """APPROVE / CONDITIONAL are lint-only, not terminal statuses.

        kos-report-lint.py is a script (importing it runs the linter), so
        its constants are read by parsing the module source rather than by
        importing it.
        """
        source = (KOS / "kos-report-lint.py").read_text(encoding="utf-8")
        self.assertIn('LINT_EXTRA_STATUSES = ("APPROVE", "CONDITIONAL")', source)
        self.assertIn("from kos_terminal_status import", source)

        # The lint extras must NOT leak into the shared terminal vocabulary.
        shared = _load_module(
            "kos_terminal_status_lintcmp", KOS / "kos_terminal_status.py")
        self.assertNotIn("APPROVE", tuple(shared.TERMINAL_STATUSES))
        self.assertNotIn("CONDITIONAL", tuple(shared.TERMINAL_STATUSES))

    def test_report_lint_accepts_a_cjk_prefixed_terminal_first_line(self) -> None:
        """The linter must agree with the poll tool about what a terminal
        first line is — this exact drift is what the package removes."""
        with tempfile.TemporaryDirectory(prefix="kos-vocab-lint-") as tmp:
            report = Path(tmp) / "code-r1.md"
            report.write_text(
                "终态 PASS — 已按冻结输入完成\n\nBody.\n", encoding="utf-8")
            env = os.environ.copy()
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            r = subprocess.run(
                [sys.executable, "-B", str(KOS / "kos-report-lint.py"),
                 str(report)],
                capture_output=True, text=True, env=env, timeout=120)
            out = r.stdout + r.stderr
            self.assertNotIn("第一行不是状态词", out)

    def test_embedded_fallback_matches_the_authoritative_module(self) -> None:
        """The single-file-deployment fallback must carry the SAME values.

        The consumers (kos-board.py, kos-seat-preflight.py, kos_watch.py,
        kos-pm-poll.py, kos-report-lint.py) embed a fallback vocabulary for
        the case where the sibling module is not deployed. A fallback that
        drifted from the authority would reintroduce exactly the drift this
        package removes — so the two must be asserted equal.
        """
        shared = _load_module(
            "kos_terminal_status_fallbackcmp", KOS / "kos_terminal_status.py")
        self.assertEqual(
            tuple(shared.FALLBACK_TERMINAL_STATUSES),
            tuple(shared.TERMINAL_STATUSES))
        self.assertEqual(
            tuple(shared.FALLBACK_LEGACY_TERMINAL_PREFIXES),
            tuple(shared.LEGACY_TERMINAL_PREFIXES))
        self.assertEqual(
            tuple(shared.FALLBACK_CJK_TERMINAL_PREFIXES),
            tuple(shared.CJK_TERMINAL_PREFIXES))

    def test_consumer_fallbacks_match_the_authoritative_vocabulary(self) -> None:
        """Each consumer's embedded fallback must equal the authority."""
        shared = _load_module(
            "kos_terminal_status_fallbackcmp2", KOS / "kos_terminal_status.py")
        expected = tuple(shared.TERMINAL_STATUSES)
        for filename in ("kos-board.py", "kos-seat-preflight.py",
                         "kos_watch.py", "kos-pm-poll.py",
                         "kos-report-lint.py"):
            with self.subTest(filename=filename):
                source = (KOS / filename).read_text(encoding="utf-8")
                self.assertIn("except ImportError:", source)
                # Every fallback literal must name the same 8 tokens.
                for token in expected:
                    self.assertIn(f'"{token}"', source)

    def test_pm_poll_uses_the_shared_vocabulary(self) -> None:
        poll = self._load("kos_pm_poll_vocab", "kos-pm-poll.py")
        self.assertEqual(
            tuple(poll.TERMINAL_STATUSES), EXPECTED_TERMINAL_STATUSES)
        self.assertEqual(
            tuple(poll.LEGACY_TERMINAL_PREFIXES), EXPECTED_LEGACY_PREFIXES)

    def test_pm_poll_classify_first_line_matches_shared_module(self) -> None:
        """The shared module must not drift from pm-poll's live behaviour."""
        poll = self._load("kos_pm_poll_vocab2", "kos-pm-poll.py")
        shared = _load_module(
            "kos_terminal_status_cmp", KOS / "kos_terminal_status.py")
        samples = [
            "DONE", "PASS", "WAITING_CI", "CHANGES_REQUESTED",
            "DONE — 说明", "PASS: green", "DONEISH", "IN-PROGRESS",
            "终态 PASS — 已按冻结输入完成…", "终态 DONE", "这个报告 PASS",
            "", "TODO",
        ]
        for line in samples:
            with self.subTest(line=line):
                self.assertEqual(poll.classify_first_line(line),
                                 shared.is_terminal_first_line(line))


class PollAckEndToEndTests(unittest.TestCase):
    """The live failure mode: ack must accept a CJK-prefixed terminal line.

    PM measured `kos-pm-poll.py ack <report>` failing with
    "not a terminal-state report" on a ``终态 PASS — ...`` first line.
    """

    def _run_poll(self, *args: str, work_dir: Path | None = None):
        env = os.environ.copy()
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        if work_dir is not None:
            # Point the poll tool at an isolated workspace so the ack path
            # runs against a throwaway REPORT_ACK.json instead of the real
            # one. The tool refuses reports outside its managed workspace.
            env["KOS_PM_POLL_WORK_DIR"] = str(work_dir)
        return subprocess.run(
            [sys.executable, "-B", str(KOS / "kos-pm-poll.py"), *args],
            capture_output=True, text=True, env=env, timeout=120)

    def test_ack_accepts_cjk_prefixed_terminal_report(self) -> None:
        with tempfile.TemporaryDirectory(prefix="kos-vocab-poll-") as tmp:
            work = Path(tmp)
            reports = work / "TASK-Y" / "reports"
            reports.mkdir(parents=True)
            report = reports / "code-r1.md"
            report.write_text(
                "终态 PASS — 已按冻结输入完成测试\n\nBody.\n", encoding="utf-8")

            r = self._run_poll("ack", str(report), work_dir=work)
            out = r.stdout + r.stderr
            self.assertNotIn("not a terminal-state report", out)
            self.assertEqual(r.returncode, 0, out)

    def test_ack_still_rejects_a_genuinely_non_terminal_report(self) -> None:
        """The prefix tolerance must not turn every report into a terminal one."""
        with tempfile.TemporaryDirectory(prefix="kos-vocab-poll2-") as tmp:
            work = Path(tmp)
            reports = work / "TASK-Z" / "reports"
            reports.mkdir(parents=True)
            report = reports / "code-r1.md"
            report.write_text("IN-PROGRESS\n\nStill working.\n",
                              encoding="utf-8")

            r = self._run_poll("ack", str(report), work_dir=work)
            out = r.stdout + r.stderr
            self.assertIn("not a terminal-state report", out)
            self.assertNotEqual(r.returncode, 0)


if __name__ == "__main__":
    unittest.main()
