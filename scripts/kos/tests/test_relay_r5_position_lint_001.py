"""KOS-RELAY-R5-POSITION-LINT-001: relay R5 tail-position hardening.

Live incident basis: a report with a syntactically valid NEXT-HANDOFF tail
placed BEFORE the badge-release closing line was skipped by kos-relay.py as
"grandfathered 旧报告" — the chain was silently dropped. R5 requires the tail
note to be the literal LAST non-empty line; position violations must be
surfaced, not misclassified as legacy.

Contract (red-first):
- kos-report-lint.py new rule (R5-POSITION): a report whose first line is a
  terminal status (DONE/PASS/FAIL) and which CONTAINS a NEXT-HANDOFF line
  must have that line as the literal last non-empty line; otherwise the lint
  fails with R5_NEXT_HANDOFF_NOT_LAST（R5-POSITION）. Reports with NO
  NEXT-HANDOFF line anywhere keep the existing R5_MISSING / grandfather
  semantics untouched (acked_at cutoff + SHA unchanged); --no-next-handoff
  disables the whole R5 block (KOS-TEMPLATES-RELAY-001 pattern); non-terminal
  statuses are exempt.
- kos-relay.py draft: a valid NEXT-HANDOFF tail found within the last 5
  non-empty lines but NOT at the last line must still chain — the report is
  DRAFTED with a WARNING (position violation surfaced), never skipped as
  grandfathered. Grandfathered classification only applies to reports with
  NO valid tail anywhere (invariant; holds for tails beyond the 5-line window
  too). Malformed last-line-only tails stay skipped (no valid tail anywhere).
  Idempotency via NEXT-HANDOFF-SRC markers unchanged.

Isolation red line: every case runs against a temp KOS_RELAY_WORK_DIR; no
test touches the real kos-work tree; no hardcoded local absolute paths
(check_no_local_paths clean).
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
RELAY = KOS / "kos-relay.py"

VALID_INPUT_REL = "SRC-TASK-001/reports/code-r0.md"
VALID_SHA = "b" * 64


def tail_note(role="Quality 部门", ptype="quality-review", inp="/tmp/kos-relay-fixture/"
              + VALID_INPUT_REL, sha=VALID_SHA):
    return (f"NEXT-HANDOFF: next_role={role} ; packet_type={ptype} ; "
            f"input={inp}+{sha}")


def report_text(status="DONE", tail=tail_note(), trailing=()):
    """Terminal report; `trailing` lines are appended AFTER the tail note —
    the exact live-incident shape (NEXT-HANDOFF before the closing lines)."""
    lines = [status,
             "Cole (Executor); runtime identity: Codex",
             "",
             "## 结论",
             "",
             "正文。",
             "",
             "看板角色：Cole 已交卸"]
    if tail is not None:
        lines.append(tail)
    lines.extend(trailing)
    return "\n".join(lines) + "\n"


def run_lint(path: Path, *extra: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [PY, "-B", str(LINT), str(path), *extra],
        capture_output=True, text=True, timeout=120,
        env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})


def run_relay(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [PY, "-B", str(RELAY), *args],
        capture_output=True, text=True, timeout=120, env=dict(os.environ))


def sha256_of(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class RelayFixtureBase(unittest.TestCase):
    """Temp kos-work home wired through KOS_RELAY_WORK_DIR only."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-relay-r5-pos-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir(parents=True)
        os.environ["KOS_RELAY_WORK_DIR"] = str(self.home)
        os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
        (self.home / "REPORT_ACK.json").write_text('{"acked": {}}',
                                                   encoding="utf-8")

    def tearDown(self) -> None:
        os.environ.pop("KOS_RELAY_WORK_DIR", None)
        os.environ.pop("PYTHONDONTWRITEBYTECODE", None)
        self._tmp.cleanup()

    def write_report(self, task: str, filename: str, text: str) -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / filename
        p.write_text(text, encoding="utf-8")
        return p

    def ack(self, report: Path) -> None:
        book_path = self.home / "REPORT_ACK.json"
        book = json.loads(book_path.read_text(encoding="utf-8"))
        rel = str(report.relative_to(self.home))
        book["acked"][rel] = {"sha256": sha256_of(report)}
        book_path.write_text(json.dumps(book, ensure_ascii=False, indent=2),
                             encoding="utf-8")

    def write_board(self, badge: str = "空闲", task: str = "OTHER-TASK-001",
                    when: str = "2026-11-30 15:00") -> None:
        rows = ["# 岗位牌子",
                "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |",
                "|---|---|---|---|---|"]
        if badge == "工作中":
            rows.append(f"| Lucy | 工作中 | {task} | {when} | 执行中 |")
        rows.append(f"| Cole | 空闲 | {task} | {when} |  |")
        (self.home / "BOARD.md").write_text("\n".join(rows) + "\n",
                                            encoding="utf-8")

    def pending_text(self) -> str:
        p = self.home / "PM-LOG" / "relay-pending.md"
        return p.read_text(encoding="utf-8") if p.is_file() else ""

    def draft(self):
        # 上提到基类：draft 子命令无参数，RelayR5PositionDraftTests 与
        # RelayBoundaryTests 共用（后者用于 fix (a) 包边界守卫测试）。
        return run_relay("draft")


# ===========================================================================
# Part 1 — kos-report-lint.py R5-POSITION: tail note must be the last line
# ===========================================================================

class LintR5PositionTests(RelayFixtureBase):
    """R5-POSITION: a contained NEXT-HANDOFF line must be the literal last
    non-empty line on terminal reports."""

    def test_tail_before_badge_release_line_fails_position_rule(self) -> None:
        # live-incident shape: valid tail placed before the closing line
        p = self.write_report("P1", "code-r1.md", report_text(
            trailing=("终态即本人交牌，转复核也不留牌——已交牌",)))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_NOT_LAST", proc.stdout)
        self.assertIn("R5-POSITION", proc.stdout)

    def test_tail_within_last_five_lines_but_not_last_fails(self) -> None:
        p = self.write_report("P2", "code-r1.md", report_text(
            trailing=("后续说明一", "后续说明二", "后续说明三")))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_NOT_LAST", proc.stdout)

    def test_tail_beyond_five_lines_still_fails_position_rule(self) -> None:
        p = self.write_report("P3", "code-r1.md", report_text(
            trailing=tuple(f"收尾 {i}" for i in range(6))))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_NOT_LAST", proc.stdout)

    def test_tail_as_literal_last_line_passes(self) -> None:
        p = self.write_report("P4", "code-r1.md", report_text())
        # R6 (English-only) is enforced independently of R5-POSITION; this
        # fixture exercises tail position, not the English policy.
        proc = run_lint(p, "--no-english-only")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_no_next_handoff_line_keeps_missing_semantics(self) -> None:
        p = self.write_report("P5", "code-r1.md", report_text(tail=None))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_MISSING", proc.stdout)
        self.assertNotIn("R5_NEXT_HANDOFF_NOT_LAST", proc.stdout)

    def test_non_terminal_status_with_stray_tail_is_exempt(self) -> None:
        p = self.write_report("P6", "code-r1.md", report_text(
            status="PARTIAL",
            trailing=("NEXT-HANDOFF: next_role=Jack ; packet_type=fix ; "
                      f"input=/tmp/kos-relay-fixture/{VALID_INPUT_REL}+{VALID_SHA}",)))
        proc = run_lint(p, "--no-english-only")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_suffix_tail_as_last_line_passes(self) -> None:
        # 「(no spaces in path)」是派发格式模板的一部分，作末行时不得判 MALFORMED
        p = self.write_report("P8", "code-r1.md",
                              report_text(tail=tail_note() + " (no spaces in path)"))
        proc = run_lint(p, "--no-english-only")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_disable_flag_skips_position_rule(self) -> None:
        p = self.write_report("P7", "code-r1.md", report_text(
            trailing=("终态即本人交牌，转复核也不留牌——已交牌",)))
        proc = run_lint(p, "--no-next-handoff", "--no-english-only")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)


# ===========================================================================
# Part 2 — kos-relay.py draft: position violation still chains (warned)
# ===========================================================================

class RelayR5PositionDraftTests(RelayFixtureBase):

    def make_acked_position_report(self, trailing) -> Path:
        report = self.write_report(
            "REL-POS-001", "code-r1.md",
            report_text(trailing=trailing))
        self.ack(report)
        return report

    def test_tail_in_last_five_lines_but_not_last_is_drafted_with_warning(self) -> None:
        self.write_board(badge="空闲")
        report = self.make_acked_position_report(
            ("终态即本人交牌，转复核也不留牌——已交牌",))
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        pending = self.pending_text()
        # 链必须继续：起草而不是误判 grandfathered
        self.assertIn("REL-POS-001-REVIEW", pending)
        self.assertIn(f"NEXT-HANDOFF-SRC: REL-POS-001/reports/code-r1.md+{sha256_of(report)}",
                      pending)
        self.assertIn("Quality 部门", pending)
        # 位置不符必须可见（警告），不得静默
        self.assertIn("WARNING", proc.stdout)
        self.assertIn("R5-POSITION", proc.stdout)
        self.assertNotIn("grandfathered", proc.stdout)
        # 修 (b) 源契约一致：告警文案须如实声明「链仍带告警起草」，
        # 不得再说「无法按末行识别链」（实现确实会起草，文案不得谎报）。
        self.assertIn("仍按该尾注带本告警起草", proc.stdout)
        self.assertNotIn("无法按末行识别链", proc.stdout)

    def test_tail_beyond_five_lines_still_not_grandfathered(self) -> None:
        # 不变量：grandfathered 只适用于「任何位置都没有有效尾注」的报告
        self.write_board(badge="空闲")
        report = self.make_acked_position_report(
            tuple(f"收尾 {i}" for i in range(6)))
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("REL-POS-001-REVIEW", self.pending_text())
        self.assertIn("WARNING", proc.stdout)
        self.assertNotIn("grandfathered", proc.stdout)

    def test_tail_at_last_line_drafts_without_warning(self) -> None:
        self.write_board(badge="空闲")
        report = self.write_report("REL-POS-002", "code-r1.md", report_text())
        self.ack(report)
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("REL-POS-002-REVIEW", self.pending_text())
        self.assertNotIn("WARNING", proc.stdout)

    def test_no_valid_tail_anywhere_is_still_skipped_grandfathered(self) -> None:
        self.write_board(badge="空闲")
        # 末行是 NEXT-HANDOFF 行但格式错误 → 无有效尾注 → grandfathered 跳过
        report = self.write_report(
            "REL-POS-003", "code-r1.md",
            report_text(tail="NEXT-HANDOFF: next_role=Quality 部门 ; packet_type=magic"))
        self.ack(report)
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.pending_text(), "")
        self.assertIn("grandfathered", proc.stdout)

    def test_real_suffix_tail_not_last_is_drafted_with_warning(self) -> None:
        # live-incident 真实形态（REL-105-D3B-HAPTIC-DIAG-FIX-001）：尾注带
        # 「(no spaces in path)」后缀且在交牌收尾行之前 —— 链必须被识别并起草
        self.write_board(badge="空闲")
        report = self.write_report(
            "REL-POS-004", "code-r1.md",
            report_text(tail=tail_note() + " (no spaces in path)",
                        trailing=("看板角色：Lucy 已交卸",)))
        self.ack(report)
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        pending = self.pending_text()
        self.assertIn("REL-POS-004-REVIEW", pending)
        self.assertIn(f"NEXT-HANDOFF-SRC: REL-POS-004/reports/code-r1.md+{sha256_of(report)}",
                      pending)
        self.assertIn("WARNING", proc.stdout)
        self.assertNotIn("grandfathered", proc.stdout)

    def test_position_draft_is_idempotent_via_src_marker(self) -> None:
        self.write_board(badge="空闲")
        report = self.make_acked_position_report(("已交牌",))
        first = self.draft()
        self.assertEqual(first.returncode, 0, first.stderr)
        pending_first = self.pending_text()
        second = self.draft()
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(self.pending_text(), pending_first)
        self.assertIn("已起草", second.stdout)


# ===========================================================================
# Part 3 — 包边界落进工具（KOS-RELAY-R5-POSITION-LINT-001 REV3, fix a）
# 写入越界必须被拒绝并报告违规路径，而非静默落到任务树之外；复核者据此
# 检测此类写入。守卫在 kos-relay.py _assert_within_workdir。
# ===========================================================================

class RelayBoundaryTests(RelayFixtureBase):
    """draft / stats 的写入必须落在任务树（work dir）之内；越界即拒、报告
    违规路径、退出非 0，复核者可据此检测此类写入。"""

    def _make_draftable_report(self) -> Path:
        """一个末行合法尾注、工牌已释放、可正常起草的报告。"""
        self.write_board(badge="空闲")
        report = self.write_report("REL-BND-001", "code-r1.md", report_text())
        self.ack(report)
        return report

    def test_boundary_guard_refuses_write_outside_task_tree(self) -> None:
        # 把 PM-LOG 用符号链接指向任务树之外的真实目录，使 pending 解析后
        # 落在任务树之外 —— 守卫必须拒绝、报告违规路径、退出非 0。
        report = self._make_draftable_report()
        outside = Path(self._tmp.name) / "outside-tree"
        outside.mkdir(parents=True, exist_ok=True)
        pmlog = self.home / "PM-LOG"
        # 构造越界：home/PM-LOG -> outside-tree（真实写入目标在树外）
        if pmlog.exists() or pmlog.is_symlink():
            import shutil
            if pmlog.is_dir() and not pmlog.is_symlink():
                shutil.rmtree(pmlog)
            else:
                pmlog.unlink()
        pmlog.symlink_to(outside, target_is_directory=True)
        proc = self.draft()
        # 守卫拒绝写入、报告违规路径、不静默落到树外
        self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("包边界违规", proc.stderr)
        self.assertIn("KOS-RELAY-R5-POSITION-LINT-001", proc.stderr)
        self.assertIn("不在任务树", proc.stderr)
        # 树外目录不得出现 pending 文件（写入被拒绝）
        self.assertFalse((outside / "relay-pending.md").exists())
        self.assertEqual(self.pending_text(), "")

    def test_boundary_guard_allows_normal_in_tree_write(self) -> None:
        # 对照组：正常任务树内写入不被误伤 —— 起草成功、退出 0、pending 落在树内
        report = self._make_draftable_report()
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        pending = self.pending_text()
        self.assertIn("REL-BND-001-REVIEW", pending)
        # pending 真实落在任务树内（非符号链接越界）
        pending_path = self.home / "PM-LOG" / "relay-pending.md"
        self.assertTrue(pending_path.is_file())
        self.assertTrue(pending_path.resolve().is_relative_to(self.home.resolve()))

    def test_stats_boundary_guard_refuses_write_outside_task_tree(self) -> None:
        # save_stats 写 relay-stats.json，同样受守卫保护：越界即拒、报告路径
        outside = Path(self._tmp.name) / "outside-stats"
        outside.mkdir(parents=True, exist_ok=True)
        pmlog = self.home / "PM-LOG"
        if pmlog.exists() or pmlog.is_symlink():
            import shutil
            if pmlog.is_dir() and not pmlog.is_symlink():
                shutil.rmtree(pmlog)
            else:
                pmlog.unlink()
        pmlog.symlink_to(outside, target_is_directory=True)
        proc = run_relay("stats", "--clean")
        self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("包边界违规", proc.stderr)
        self.assertFalse((outside / "relay-stats.json").exists())


if __name__ == "__main__":
    unittest.main()
