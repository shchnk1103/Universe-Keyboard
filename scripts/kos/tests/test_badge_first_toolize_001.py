"""KOS-BADGE-FIRST-TOOLIZE-001: badge-release-first toolization.

Human standing rule (2026-11-30 14:51): a worker MUST release their own
badge immediately when the task reaches a terminal report — BEFORE any
handoff to Quality review or anything else. The next step's owner claims
their own badge. Today's incident: workers skipped release because some
earlier flow suggested "hand to Quality first, release later".

Contract under test:
- `format_dispatch_block` (the single renderer behind relay-exec,
  relay-quality and the `dispatch` subcommand) appends two mandatory
  footer lines after the fixed 5 lines: (a) atomic claim / real name /
  no proxy; (b) self badge-release immediately after the terminal report,
  with the exact `kos-board.py set <实名> idle <task-id>` command and the
  verbatim intent 「即使报告要转 Quality 复核…也必须先交牌…PM 不代收」.
- `kos-report-lint.py` new discipline rule: a terminal report (first line
  DONE/PASS/FAIL) with NO badge-release closing line matching
  BADGE_RELEASE_PATTERNS gets a blocking R4_BADGE_RELEASE_LINE_MISSING.
  Disable flag: --no-badge-release (KOS-TEMPLATES-RELAY-001 pattern).
- Non-terminal first lines are not subject to the rule.
"""
from __future__ import annotations

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import _kos_pm_next_fixture  # noqa: E402  (O207 external-tool fixture)

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def report_lint(text: str, *extra: str) -> subprocess.CompletedProcess:
    """Run the repo-canonical kos-report-lint.py on a temp report."""
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "code-r1.md"
        p.write_text(text, encoding="utf-8")
        return subprocess.run(
            [PY, "-B", str(KOS / "kos-report-lint.py"), str(p), *extra],
            capture_output=True, text=True, timeout=120)


# The release footer line must carry the verbatim intent fragments.
RELEASE_FRAGMENTS = ("set ", " idle ", "必须先交牌", "PM 不代收")


class DispatchBlockFooterTests(unittest.TestCase):
    """format_dispatch_block: 5 clean lines kept, two mandatory footer lines."""

    @classmethod
    def setUpClass(cls) -> None:
        # O207: dispatch surfaces need the external kos-pm-next.py; install
        # the /tmp fixture and clear the external-module cache per class.
        cls._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)
        cls.h = load_module("handoff", KOS / "kos_handoff.py")
        try:
            cls.h._external_module_cache = None
        except AttributeError:
            pass

    @classmethod
    def tearDownClass(cls) -> None:
        _kos_pm_next_fixture.uninstall(cls._pm_next_saved)

    def block(self, **kw) -> str:
        base = dict(task_name="KOS-DEMO-001", role="Executor（代码）",
                    packet_path="/tmp/pkg.md", sha256="a" * 64)
        base.update(kw)
        return self.h.format_dispatch_block(**base)

    def test_five_lines_kept_then_two_footers(self) -> None:
        """O95 5-line block intact; footer appends exactly two lines."""
        b = self.block()
        lines = b.splitlines()
        self.assertEqual(len(lines), 7)
        self.assertEqual(lines[0], "任务：KOS-DEMO-001")
        self.assertEqual(lines[4], "授权，直接执行")

    def test_footer_claim_line_atomic_real_name_no_proxy(self) -> None:
        b = self.block()
        footer = b.splitlines()[5]
        self.assertIn("claim", footer)
        self.assertIn("KOS-DEMO-001", footer)
        self.assertIn("实名", footer)
        self.assertIn("禁止代领", footer)

    def test_footer_release_line_verbatim_intent(self) -> None:
        b = self.block()
        footer = b.splitlines()[6]
        for frag in RELEASE_FRAGMENTS:
            self.assertIn(frag, footer)
        # The release command targets the board tool and the worker's own name.
        self.assertIn("kos-board.py", footer)
        self.assertIn("<领到的实名>", footer)
        self.assertIn("Quality", footer)

    def test_footer_surfaces_through_role_and_members_variants(self) -> None:
        """Every render path (members/department variants) carries the footer."""
        b = self.block(members="Lucy / Cole", department="Executor（代码） 部门")
        self.assertEqual(len(b.splitlines()), 7)
        self.assertIn("禁止代领", b)
        self.assertIn("PM 不代收", b)


class ReportLintBadgeReleaseRuleTests(unittest.TestCase):
    """kos-report-lint.py: terminal reports must carry a badge-release line."""

    def done_report(self, closing: str = "看板角色：Lucy 已交卸") -> str:
        body = ("DONE\n"
                "Lucy (Executor); runtime identity: Codex\n"
                "\n## 交付\n做了事。\n"
                "\nnext_role: Jack（PM）\nnext_step: 复核\n"
                + closing + "\n")
        return body

    def test_done_with_release_line_passes(self) -> None:
        r = report_lint(self.done_report())
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_done_without_release_line_blocked(self) -> None:
        r = report_lint(self.done_report(closing="看板角色：Lucy（未交）"))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("R4_BADGE_RELEASE_LINE_MISSING", r.stdout)

    def test_pass_and_fail_terminal_statuses_covered(self) -> None:
        base = self.done_report(closing="")
        for status in ("PASS", "FAIL"):
            body = base.replace("DONE", status, 1)
            r = report_lint(body.replace("做了事。", "做了事。\n本人交牌：set Lucy idle X"))
            self.assertEqual(r.returncode, 0, "%s: %s" % (status, r.stdout + r.stderr))
            r2 = report_lint(body)
            self.assertEqual(r2.returncode, 1, status)
            self.assertIn("R4_BADGE_RELEASE_LINE_MISSING", r2.stdout)

    def test_release_command_line_counts_as_closing(self) -> None:
        """A literal `kos-board.py set <name> idle <task>` line satisfies the rule."""
        body = self.done_report(closing="python3 tools/kos-board.py set Lucy idle KOS-X-001")
        r = report_lint(body)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_flag_disables_rule(self) -> None:
        r = report_lint(self.done_report(closing="（未交）"), "--no-badge-release")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_non_terminal_first_line_not_subject(self) -> None:
        body = self.done_report().replace("DONE", "CHANGES_REQUESTED", 1)
        r = report_lint(body.replace("看板角色：Lucy 已交卸", ""))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
