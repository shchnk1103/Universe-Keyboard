"""Tests for KOS-REPORT-DISCIPLINE-LINT-001: report discipline lint rules.

R1: bare terminal status first line (opt-in --discipline).
R2: no worker-authored dispatch blocks in report bodies.
R3: terminal DONE/PASS/FAIL reports carry a closing badge-release line.

Stdlib only. All fixtures are synthetic and repo-relative: no real task
reports and no local absolute paths are committed (check_no_local_paths
stays offenders=0). Fixtures avoid the 观察与改进意见 heading so the
forwarder never invokes kos-suggest on disposable temp paths.
"""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
LINT = REPO / "tools" / "kos-report-lint.py"
TEMPLATE = REPO / "tools" / "kos-report-template.py"

R1_ERR = "R1_FIRST_LINE_NOT_BARE_STATUS"
R2_ERR = "R2_WORKER_DISPATCH_BLOCK"
R3_ERR = "R3_MISSING_BADGE_RELEASE"

IDENTITY = "Tester (Executor); runtime identity: Local\n"
BADGE_LINE = "看板角色：测试员 已交卸\n"
SHA64 = "a" * 64
DISPATCH_BLOCK = (
    "任务：KOS-EXAMPLE-001\n"
    "角色：Executor（代码）\n"
    "包路径：KOS-EXAMPLE-001/instructions/code-r1.md\n"
    f"SHA-256：{SHA64}\n"
    "授权，直接执行\n"
)


def _report(first_line: str, body: str = "") -> str:
    return first_line + "\n" + IDENTITY + body


def _lint(report_text: str, *extra_args: str) -> subprocess.CompletedProcess:
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "report.md"
        path.write_text(report_text, encoding="utf-8")
        env = os.environ.copy()
        env["KOS_NO_RELEASE"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        return subprocess.run(
            [sys.executable, "-B", str(LINT), str(path), *extra_args],
            capture_output=True, text=True, env=env,
        )


def _template(*args: str) -> subprocess.CompletedProcess:
    env = os.environ.copy()
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run(
        [sys.executable, "-B", str(TEMPLATE), "show", *args],
        capture_output=True, text=True, env=env,
    )


class R1BareStatusFirstLineTests(unittest.TestCase):
    def test_dashed_prefixed_first_line_is_flagged_with_line_number(self):
        text = _report("DONE — KOS-EXAMPLE-001 code-r1", BADGE_LINE)
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn(R1_ERR, r.stdout + r.stderr)
        self.assertIn("line 1", r.stdout + r.stderr)

    def test_suffixed_task_id_first_line_is_flagged(self):
        text = _report("DONE code-r1", BADGE_LINE)
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn(R1_ERR, r.stdout + r.stderr)

    def test_bare_status_first_line_passes(self):
        text = _report("DONE", "红测、实现、绿测命令及实测结果（略）。\n" + BADGE_LINE)
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("OK", r.stdout)


class R2NoWorkerDispatchBlockTests(unittest.TestCase):
    def test_full_dispatch_block_is_flagged_with_line_number(self):
        body = DISPATCH_BLOCK + "执行摘要（略）。\n" + BADGE_LINE
        text = _report("DONE", body)
        r = _lint(text, "--discipline")
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 1, out)
        self.assertIn(R2_ERR, out)
        # 任务： line is report line 3 (after status + identity)
        self.assertIn("line 3", out)

    def test_bare_authorization_line_is_flagged(self):
        body = "执行摘要（略）。\n授权，直接执行\n" + BADGE_LINE
        text = _report("DONE", body)
        r = _lint(text, "--discipline")
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 1, out)
        self.assertIn(R2_ERR, out)

    def test_sparse_quoted_keys_stay_clean(self):
        # Legitimate quoting: 包路径/SHA-256 lines far apart never form a block.
        body = (
            "## 冻结输入核验\n\n"
            "- 包路径：KOS-EXAMPLE-001/instructions/code-r1.md\n\n"
            "（中间隔着执行摘要）红测、实现、绿测命令及实测结果（略）。\n\n"
            f"- SHA-256：{SHA64}（实测一致）\n"
            + BADGE_LINE
        )
        text = _report("DONE", body)
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_two_keys_without_authorization_stay_clean(self):
        body = (
            "- 包路径：KOS-EXAMPLE-001/instructions/code-r1.md\n"
            f"- SHA-256：{SHA64}\n"
            + BADGE_LINE
        )
        text = _report("DONE", body)
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class R3BadgeReleaseClosingLineTests(unittest.TestCase):
    def test_done_without_badge_release_is_flagged(self):
        text = _report("DONE", "红测、实现、绿测命令及实测结果（略）。\n")
        r = _lint(text, "--discipline")
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 1, out)
        self.assertIn(R3_ERR, out)

    def test_pass_without_badge_release_is_flagged(self):
        text = _report("PASS", "复核复测命令及实测结果（略）。\n")
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn(R3_ERR, r.stdout + r.stderr)

    def test_kanban_release_line_passes(self):
        text = _report("DONE", "执行摘要（略）。\n" + BADGE_LINE)
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_set_idle_record_passes(self):
        text = _report("DONE", "执行摘要（略）。\nset 测试员 idle\n")
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_non_terminal_status_skips_r3(self):
        text = _report("STOPPED", "阻塞原因（略）。\n")
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn(R3_ERR, r.stdout + r.stderr)


class OptInAndCombinedTests(unittest.TestCase):
    def test_without_discipline_flag_existing_callers_stay_green(self):
        # Same R1-violating report: default invocation (no --discipline) is
        # unchanged so existing callers don't break.
        text = _report("DONE — KOS-EXAMPLE-001 code-r1", BADGE_LINE)
        r = _lint(text)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_combined_report_reports_all_three_rules(self):
        text = _report(
            "PASS — KOS-EXAMPLE-001",
            DISPATCH_BLOCK + "复核摘要（略）。\n",
        )
        r = _lint(text, "--discipline")
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 1, out)
        self.assertIn(R1_ERR, out)
        self.assertIn(R2_ERR, out)
        self.assertIn(R3_ERR, out)

    def test_regression_compliant_report_lints_clean_with_discipline(self):
        # Synthetic de-privatized stand-in for today's compliant reports:
        # quoted 包路径/SHA-256 in 冻结输入核验, O41 relay section, badge release.
        text = (
            "PASS\n"
            + IDENTITY
            + "任务：KOS-EXAMPLE-001\n"
            "\n"
            "## 冻结输入核验\n\n"
            "- 任务包：task-package-impl.md\n"
            "- 包路径：KOS-EXAMPLE-001/instructions/code-r1.md\n"
            f"- SHA-256：{SHA64}（实测一致）\n"
            "\n"
            "## 执行与验证\n\n"
            "红测、实现、绿测命令及实测结果（略）。\n"
            "\n"
            "## 下一站接力（O41）\n\n"
            "- next_role: Jack\n"
            "- next_step: 无——本报告已闭环，交回 PM。\n"
            "\n"
            "## 本轮遇到的问题\n\n"
            "无。\n"
            + BADGE_LINE
        )
        r = _lint(text, "--discipline")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class TemplateDisciplinePlaceholdersTests(unittest.TestCase):
    def test_zh_template_has_bare_status_badge_line_and_handoff_note(self):
        r = _template("--role", "exec")
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = r.stdout.split("\n")
        self.assertEqual(lines[0], "STOPPED")
        self.assertIn("裸状态词", r.stdout)
        self.assertIn("看板角色：", r.stdout)
        self.assertIn("已交卸", r.stdout)
        self.assertIn("next_role", r.stdout)
        self.assertIn("next_step", r.stdout)

    def test_en_template_has_bare_status_badge_line_and_handoff_note(self):
        r = _template("--role", "quality", "--lang", "en")
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = r.stdout.split("\n")
        self.assertEqual(lines[0], "STOPPED")
        self.assertIn("bare status word", r.stdout)
        self.assertIn("已交卸", r.stdout)
        self.assertIn("next_role", r.stdout)

    def test_generated_template_has_no_discipline_errors(self):
        # The raw skeleton still fails the pre-existing unfilled-placeholder
        # guard, so assert the discipline contract directly: none of the three
        # rule errors may fire on the generated template.
        for role in ("exec", "quality", "preflight", "publish", "arch", "diag"):
            for lang in ("zh", "en"):
                with self.subTest(role=role, lang=lang):
                    r = _template("--role", role, "--lang", lang)
                    self.assertEqual(r.returncode, 0, r.stderr)
                    with tempfile.TemporaryDirectory() as tmp:
                        path = Path(tmp) / "report.md"
                        path.write_text(r.stdout, encoding="utf-8")
                        env = os.environ.copy()
                        env["KOS_NO_RELEASE"] = "1"
                        env["PYTHONDONTWRITEBYTECODE"] = "1"
                        lint = subprocess.run(
                            [sys.executable, "-B", str(LINT), str(path), "--discipline"],
                            capture_output=True, text=True, env=env,
                        )
                        out = lint.stdout + lint.stderr
                        for err in (R1_ERR, R2_ERR, R3_ERR):
                            self.assertNotIn(err, out, f"{role}/{lang}: {out}")


if __name__ == "__main__":
    unittest.main()
