"""KOS-PROPOSAL-HEADING-BILINGUAL-001 (+ REV2): the bilingual suggestion heading.

Round 1 added the bilingual vocabulary and the handoff gate. Round 2 (this
revision) answers the independent review, and two claims in the round-1
docstring are retracted here because they were measured false.

Blocker 1 — the "same rule" claim. Round 1 said the gate used the matching rule
that ``kos_suggest.py`` and the lint entry points already use. Measured on the
frozen base ``b99e40b``, they do not: every pre-existing matcher anchors to a
heading LINE and knows the Chinese form only.

    scripts/kos/kos_suggest.py:215       l.startswith('#') and HEADING in l
    scripts/kos/kos-report-lint.py:238   ^\\s*#{1,6}\\s*观察与改进意见
    tools/kos-report-lint.py:141         ^ {0,3}##[ \\t]+观察与改进意见...[ \\t]*$
    scripts/kos/check_report.py:155      ^#{1,3}\\s*观察与改进意见

None of them is a case-insensitive substring matcher, and none recognises the
English form. The two rules are different rules. What is shared now is the
VOCABULARY (``clauses_spec.SUGGEST_SECTION_HEADINGS``), not the matching rule.

Blocker 2 — the gate is looser than those matchers. That is a decision, tested
here rather than left implicit: ``SuggestGateAcceptanceSetTests`` spells out
every accepted form one test per form, plus the negative cases. The looseness
is kept because the two error directions are not symmetric -- a false negative
silently drops the O88 warning this gate exists to preserve, a false positive
costs one read-only ``kos_suggest.py pending`` subprocess.

Round 1's original cases are kept below unchanged in intent: an English report
must reach ``pending``, a Chinese one must not regress, and a report that never
names the section must not be scanned at all.
"""

from __future__ import annotations

import importlib
import importlib.util
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"

ZH_FORM = "观察与改进意见"
EN_FORM = "Observations & Suggestions"

EN_HEADING = "## " + EN_FORM
ZH_HEADING = "## " + ZH_FORM
UNREGISTERED_ITEM = "- EN 报告的未登记意见：英文标题报告也要能触发提醒"

_REPORT_HEAD = "DONE\n某个执行者（Executor（代码））\n\n# 任务报告\n\n正文。\n"


def _load_module(path: Path, name: str, sandbox: Path = None):
    """Load a hyphenated script by path, optionally isolating its work dir."""
    old = os.environ.get("KOS_PM_POLL_WORK_DIR")
    if sandbox is not None:
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(sandbox)
    try:
        spec = importlib.util.spec_from_file_location(name, path)
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
        return module
    finally:
        if sandbox is not None:
            if old is None:
                os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
            else:
                os.environ["KOS_PM_POLL_WORK_DIR"] = old


def _write_report(directory: Path, body: str, name: str = "code-r2.md") -> Path:
    report = directory / name
    report.write_text(_REPORT_HEAD + body, encoding="utf-8")
    return report


class _FakeResult:
    """Stand-in for kos_suggest.py pending output; never reads the real ledger."""

    def __init__(self, stdout: str):
        self.stdout = stdout
        self.stderr = ""
        self.returncode = 0


class SharedVocabularyTests(unittest.TestCase):
    """The vocabulary must have one definition, in clauses_spec.py."""

    @classmethod
    def setUpClass(cls) -> None:
        if str(KOS) not in sys.path:
            sys.path.insert(0, str(KOS))
        cls.spec = importlib.import_module("clauses_spec")
        cls._tmp = tempfile.TemporaryDirectory()
        cls.sandbox = Path(cls._tmp.name)

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def test_vocabulary_is_defined_once_in_clauses_spec(self) -> None:
        """One definition, both forms, Chinese first (index 0 is the label)."""
        self.assertEqual(self.spec.SUGGEST_SECTION_HEADINGS,
                         (ZH_FORM, EN_FORM))
        self.assertEqual(self.spec.SUGGEST_SECTION_HEADING, ZH_FORM)

    def test_handoff_uses_the_shared_vocabulary(self) -> None:
        """kos_handoff must reference the shared tuple, not carry its own copy."""
        handoff = importlib.import_module("kos_handoff")
        self.assertIs(handoff.SUGGEST_SECTION_HEADINGS,
                      self.spec.SUGGEST_SECTION_HEADINGS)

    def test_pm_poll_uses_the_shared_vocabulary(self) -> None:
        """kos-pm-poll must reference the shared tuple, not carry its own copy."""
        poll = _load_module(KOS / "kos-pm-poll.py", "kos_pm_poll_src", self.sandbox)
        self.assertIs(getattr(poll, "SUGGEST_SECTION_HEADINGS", None),
                      self.spec.SUGGEST_SECTION_HEADINGS)
        self.assertIs(getattr(poll, "PROPOSAL_SECTION_HEADINGS", None),
                      self.spec.SUGGEST_SECTION_HEADINGS)

    def test_pm_poll_canonical_label_is_the_chinese_form(self) -> None:
        """The emitted section= label stays canonical for --json consumers."""
        poll = _load_module(KOS / "kos-pm-poll.py", "kos_pm_poll_label", self.sandbox)
        self.assertEqual(poll.PROPOSAL_SECTION_HEADING, ZH_FORM)

    def test_report_lint_exemption_regex_uses_the_shared_chinese_form(self) -> None:
        """The R6 exemption regex is sourced from the shared constant.

        kos-report-lint.py is a script (it runs its checks on import), so this
        reads the assignment out of the source instead of executing it.
        """
        import ast

        source = (KOS / "kos-report-lint.py").read_text(encoding="utf-8")
        segment = None
        for node in ast.parse(source).body:
            targets = getattr(node, "targets", [])
            if any(getattr(t, "id", None) == "_SUGGEST_HEADING_RE" for t in targets):
                segment = ast.get_source_segment(source, node)
        self.assertIsNotNone(segment, "_SUGGEST_HEADING_RE not found in the linter")
        self.assertIn("SUGGEST_SECTION_HEADING", segment,
                      "the linter does not take the heading from clauses_spec")
        self.assertNotIn(self.spec.SUGGEST_SECTION_HEADING, segment,
                         "the linter still carries its own copy of the heading literal")

    def test_pm_poll_standalone_fallback_matches_the_shared_vocabulary(self) -> None:
        """Single-file deployment keeps working *and* cannot silently drift.

        kos-pm-poll.py is loaded as a standalone copy elsewhere in this suite
        (the terminal-vocabulary fallback tests do exactly that), so it keeps a
        try/except ImportError fallback. The round-1 review observation was that
        the two copies were never compared; this is the comparison.
        """
        with tempfile.TemporaryDirectory(prefix="kos-heading-fallback-") as tmp:
            isolated = Path(tmp) / "kos-pm-poll.py"
            isolated.write_text((KOS / "kos-pm-poll.py").read_text(encoding="utf-8"),
                                encoding="utf-8")
            code = (
                "import importlib.util, sys\n"
                "spec = importlib.util.spec_from_file_location('poll_iso', %r)\n"
                "m = importlib.util.module_from_spec(spec)\n"
                "sys.modules['poll_iso'] = m\n"
                "spec.loader.exec_module(m)\n"
                "print('|'.join(m.PROPOSAL_SECTION_HEADINGS))\n" % str(isolated)
            )
            proc = subprocess.run([sys.executable, "-I", "-B", "-W", "ignore", "-c", code],
                                  cwd=tmp, capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(tuple(proc.stdout.strip().split("|")),
                         self.spec.SUGGEST_SECTION_HEADINGS)


class SuggestGateAcceptanceSetTests(unittest.TestCase):
    """The acceptance set of has_suggest_section(), one test per form."""

    @classmethod
    def setUpClass(cls) -> None:
        if str(KOS) not in sys.path:
            sys.path.insert(0, str(KOS))
        cls.handoff = importlib.import_module("kos_handoff")

    def test_accepts_the_chinese_markdown_heading(self) -> None:
        self.assertTrue(self.handoff.has_suggest_section("# 报告\n\n" + ZH_HEADING + "\n"))

    def test_accepts_the_english_markdown_heading(self) -> None:
        self.assertTrue(self.handoff.has_suggest_section("# 报告\n\n" + EN_HEADING + "\n"))

    def test_accepts_any_case_of_the_english_heading(self) -> None:
        self.assertTrue(self.handoff.has_suggest_section("## OBSERVATIONS & SUGGESTIONS\n"))
        self.assertTrue(self.handoff.has_suggest_section("## observations & suggestions\n"))

    def test_accepts_the_chinese_heading_without_a_hash_prefix(self) -> None:
        """No anchor: a bolded or plain section label is still the section."""
        self.assertTrue(self.handoff.has_suggest_section("报告\n\n" + ZH_FORM + "\n"))
        self.assertTrue(self.handoff.has_suggest_section("**" + ZH_FORM + "**\n"))

    def test_accepts_a_prose_mention_on_purpose(self) -> None:
        """Blocker 2, decided and pinned: the loose case stays accepted.

        The two error directions are not symmetric. A false positive costs one
        read-only ``kos_suggest.py pending`` subprocess. A false negative
        silently drops the unregistered-item warning -- exactly the defect this
        gate was added for. So the gate errs open, deliberately.
        """
        self.assertTrue(self.handoff.has_suggest_section(
            "DONE\n\nThe report has no " + EN_FORM + " section at all.\n"))

    def test_rejects_a_document_that_never_names_the_section(self) -> None:
        self.assertFalse(self.handoff.has_suggest_section(
            "DONE\n\n# 报告\n\n没有这一节，也没有英文形态。\n"))

    def test_rejects_near_miss_wording(self) -> None:
        """Accepted forms are exact; a paraphrase is not the section."""
        self.assertFalse(self.handoff.has_suggest_section("## Observations and Suggestions\n"))
        self.assertFalse(self.handoff.has_suggest_section("## 观察与建议\n"))


class HandoffSuggestionGateTests(unittest.TestCase):
    """kos_handoff 的标题门：英文标题的报告不能再被静默跳过。"""

    def setUp(self) -> None:
        if str(KOS) not in sys.path:
            sys.path.insert(0, str(KOS))
        self.handoff = importlib.import_module("kos_handoff")
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _with_recorded_run(self, stdout: str):
        """Swap subprocess.run for a recorder; return (calls, restore)."""
        calls = []
        original = self.handoff.subprocess.run

        def fake_run(cmd, *args, **kwargs):
            calls.append(list(cmd))
            return _FakeResult(stdout)

        self.handoff.subprocess.run = fake_run
        return calls, lambda: setattr(self.handoff.subprocess, "run", original)

    def test_handoff_observation_english(self) -> None:
        """英文标题 + 未登记条目 ⇒ 必须真的去跑 pending 并给出 ⚠ 提醒。"""
        report = _write_report(self.dir, EN_HEADING + "\n\n" + UNREGISTERED_ITEM + "\n")
        calls, restore = self._with_recorded_run(UNREGISTERED_ITEM + "\n")
        try:
            warning = self.handoff._suggest_pending_warning(str(report), force=False)
        finally:
            restore()

        self.assertEqual(len(calls), 1, "英文标题没有触发 kos_suggest.py pending")
        self.assertIn("未登记", warning)

    def test_handoff_observation_chinese_still_works(self) -> None:
        """中文标题不能被这次放宽改坏（回归保护）。"""
        report = _write_report(self.dir, ZH_HEADING + "\n\n" + UNREGISTERED_ITEM + "\n")
        calls, restore = self._with_recorded_run(UNREGISTERED_ITEM + "\n")
        try:
            warning = self.handoff._suggest_pending_warning(str(report), force=False)
        finally:
            restore()

        self.assertEqual(len(calls), 1)
        self.assertIn("未登记", warning)

    def test_report_without_suggestion_section_is_not_scanned(self) -> None:
        """没有建议段标题的报告不该白跑一趟 pending（原优化意图保留）。"""
        report = _write_report(self.dir, "没有建议段。\n", name="no-section.md")
        calls, restore = self._with_recorded_run(UNREGISTERED_ITEM + "\n")
        try:
            warning = self.handoff._suggest_pending_warning(str(report), force=False)
        finally:
            restore()

        self.assertEqual(calls, [], "无建议段的报告不该调用 pending")
        self.assertEqual(warning, "")


if __name__ == "__main__":
    unittest.main()
