"""KOS-RELAY-L1-TOOLIZE-001: relay L1 toolization — lint R5 NEXT-HANDOFF tail
note + scripts/kos/kos-relay.py (draft/stats, PILOT).

Human decisions (2026-11-30 15:47 / 15:52): block generation may be delegated
to PM-authorized tools (PM audits after); any new mechanism lands PILOT-tagged
and becomes ADOPTED only after >=3 clean real-task runs + Human confirmation;
upgrade gate L1->L2 = 20 consecutive clean relay runs + Human confirmation.

Contract (red-first):
- lint R5: terminal reports (DONE/PASS/FAIL) must END with a machine-readable
  NEXT-HANDOFF line (exact single-line format); missing/malformed -> blocking
  problem; --no-next-handoff disables (KOS-TEMPLATES-RELAY-001 pattern);
  non-terminal statuses exempt; grandfathering follows the ack timestamp in
  the nearest REPORT_ACK.json — reports acked before the cutover stay valid
  (cutover SHA recorded in the packet report), and reports outside any
  REPORT_ACK.json-rooted tree are treated as pre-cutover artifacts.
- kos-relay.py draft: acked terminal reports with packet_type != none render
  the next dispatch block + 目的行 into PM-LOG/relay-pending.md (append-only,
  NOT registered — PM reviews, Human pastes; idempotent via NEXT-HANDOFF-SRC
  markers); badge-first pre-check reuses BOARD.md rows — unreleased badge ->
  skip + nudge, >30min late also records a badge-late incident (stats reset);
  packet_type none (chain ends, FINAL to PM) and grandfathered reports are
  skipped; input path+SHA verified when the file is readable.
- kos-relay.py stats: consecutive-clean counter + incidents in
  PM-LOG/relay-stats.json; pm-reject/badge-late/precheck-fail reset the
  counter; ADOPTED requires >=3 consecutive clean runs AND --human-confirmed;
  mechanisms default PILOT.

Isolation red line: every case runs against a temp KOS_RELAY_WORK_DIR; the
tool requires an existing REPORT_ACK.json and never creates one; no test
touches the real kos-work tree (env var is set in setUp and inherited by
every subprocess; no hardcoded local paths — check_no_local_paths clean).
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
LINT = KOS / "kos-report-lint.py"
RELAY = KOS / "kos-relay.py"

GRANDFATHERED_ACKED_AT = "2026-11-20T10:00:00+0800"
POST_CUTOVER_ACKED_AT = "2026-12-05T10:00:00+0800"
VALID_INPUT_REL = "SRC-TASK-001/reports/code-r0.md"
VALID_SHA = "a" * 64


def tail_note(role="Quality 部门", ptype="quality-review", inp="/tmp/kos-relay-fixture/"
              + VALID_INPUT_REL, sha=VALID_SHA):
    return (f"NEXT-HANDOFF: next_role={role} ; packet_type={ptype} ; "
            f"input={inp}+{sha}")


def report_text(status="DONE", tail=tail_note()):
    lines = [status,
             "Lucy (Executor code) department; sub-session does not claim badge",
             "",
             "## Conclusion",
             "",
             "Body text.",
             "",
             "看板角色：Lucy 已交卸"]
    if tail is not None:
        lines.append(tail)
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
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-relay-l1-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir(parents=True)
        os.environ["KOS_RELAY_WORK_DIR"] = str(self.home)
        os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
        # R5 的锚是 REPORT_ACK.json：存在即按 acked_at grandfather 判定。
        # 空台账 = 锚在、无销账项 → R5 全力生效（等价真实 kos-work 首报）。
        (self.home / "REPORT_ACK.json").write_text('{"acked": {}}',
                                                   encoding="utf-8")

    def tearDown(self) -> None:
        os.environ.pop("KOS_RELAY_WORK_DIR", None)
        os.environ.pop("PYTHONDONTWRITEBYTECODE", None)
        self._tmp.cleanup()

    # --- fixture builders -------------------------------------------------

    def write_report(self, task: str, filename: str, text: str) -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / filename
        p.write_text(text, encoding="utf-8")
        return p

    def ack(self, report: Path, acked_at: str) -> None:
        book_path = self.home / "REPORT_ACK.json"
        book = {"acked": {}}
        if book_path.is_file():
            book = json.loads(book_path.read_text(encoding="utf-8"))
        rel = str(report.relative_to(self.home))
        book["acked"][rel] = {"sha256": sha256_of(report), "acked_at": acked_at}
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

    def make_chain_task(self, ptype: str = "quality-review",
                        acked_at: str = POST_CUTOVER_ACKED_AT,
                        first_line: str = "DONE",
                        task: str = "REL-DEMO-001",
                        role: str = "Quality 部门",
                        inp: str | None = None) -> Path:
        """A terminal acked report whose NEXT-HANDOFF continues the chain."""
        tail = "" if ptype == "__no_note__" else tail_note(
            role=role, ptype=ptype,
            inp=("/tmp/kos-relay-fixture/" + VALID_INPUT_REL)
            if inp is None else inp)
        text = report_text(status=first_line, tail=tail or None)
        report = self.write_report(task, "code-r1.md", text)
        self.ack(report, acked_at)
        return report

    def pending_text(self) -> str:
        p = self.home / "PM-LOG" / "relay-pending.md"
        return p.read_text(encoding="utf-8") if p.is_file() else ""

    def stats(self) -> dict:
        p = self.home / "PM-LOG" / "relay-stats.json"
        return json.loads(p.read_text(encoding="utf-8"))


# ===========================================================================
# Part 1 — kos-report-lint.py R5: NEXT-HANDOFF tail note
# ===========================================================================

class LintR5TailNoteTests(RelayFixtureBase):
    """R5 blocks terminal reports missing/malformed the tail note."""

    def test_done_without_tail_note_is_blocked(self) -> None:
        p = self.write_report("T1", "code-r1.md", report_text(tail=None))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_MISSING", proc.stdout)

    def test_pass_and_fail_without_tail_note_are_blocked(self) -> None:
        for status in ("PASS", "FAIL"):
            with self.subTest(status=status):
                p = self.write_report(f"T-{status}", "code-r1.md",
                                      report_text(status=status, tail=None))
                proc = run_lint(p)
                self.assertEqual(proc.returncode, 1, proc.stdout)
                self.assertIn("R5_NEXT_HANDOFF_MISSING", proc.stdout)

    def test_non_terminal_status_is_exempt(self) -> None:
        p = self.write_report("T2", "code-r1.md",
                              report_text(status="PARTIAL", tail=None))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_valid_tail_note_passes_for_each_terminal_status(self) -> None:
        for status in ("DONE", "PASS", "FAIL"):
            with self.subTest(status=status):
                p = self.write_report(f"T-ok-{status}", "code-r1.md",
                                      report_text(status=status))
                # R5 accepts department names; R6 separately enforces its role grammar.
                proc = run_lint(p, "--no-english-only")
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_tail_note_must_be_last_nonempty_line(self) -> None:
        text = report_text() + "后续说明文字\n"
        p = self.write_report("T3", "code-r1.md", text)
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF", proc.stdout)

    def test_malformed_packet_type_is_blocked(self) -> None:
        bad = tail_note(ptype="magic-jump")
        p = self.write_report("T4", "code-r1.md", report_text(tail=bad))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_MALFORMED", proc.stdout)

    def test_malformed_sha_is_blocked(self) -> None:
        bad = tail_note(sha="deadbeef")
        p = self.write_report("T5", "code-r1.md", report_text(tail=bad))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_MALFORMED", proc.stdout)

    def test_missing_field_is_blocked(self) -> None:
        bad = "NEXT-HANDOFF: next_role=Quality 部门 ; packet_type=fix"
        p = self.write_report("T6", "code-r1.md", report_text(tail=bad))
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_MALFORMED", proc.stdout)

    def test_disable_flag_skips_r5(self) -> None:
        p = self.write_report("T7", "code-r1.md", report_text(tail=None))
        proc = run_lint(p, "--no-next-handoff")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_grandfathered_acked_before_cutover_is_exempt(self) -> None:
        p = self.make_chain_task(ptype="__no_note__",
                                 acked_at=GRANDFATHERED_ACKED_AT)
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_acked_after_cutover_still_blocked(self) -> None:
        p = self.make_chain_task(ptype="__no_note__",
                                 acked_at=POST_CUTOVER_ACKED_AT)
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_MISSING", proc.stdout)

    def test_ack_sha_mismatch_loses_grandfathering(self) -> None:
        p = self.make_chain_task(ptype="__no_note__",
                                 acked_at=GRANDFATHERED_ACKED_AT)
        p.write_text(p.read_text(encoding="utf-8") + "事后追加\n", encoding="utf-8")
        proc = run_lint(p)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("R5_NEXT_HANDOFF_MISSING", proc.stdout)


# ===========================================================================
# Part 2 — kos-relay.py draft
# ===========================================================================

class RelayDraftTests(RelayFixtureBase):

    def draft(self):
        return run_relay("draft")

    def test_quality_review_block_lands_in_pending_queue(self) -> None:
        self.write_board(badge="空闲")
        report = self.make_chain_task(ptype="quality-review")
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        pending = self.pending_text()
        self.assertIn("待审队列", pending.splitlines()[0])
        self.assertIn("不登记", pending.splitlines()[1])
        self.assertIn("事项：独立复核", pending)
        self.assertIn("NEXT-HANDOFF-SRC: REL-DEMO-001/reports/code-r1.md+",
                      pending)
        self.assertIn(sha256_of(report), pending)
        self.assertIn("Quality 部门", pending)
        self.assertIn("PILOT", pending)
        # 只进待审队列，不登记：除 PM-LOG/relay-pending.md 外无登记产物
        self.assertFalse((self.home / "CURRENT.json").exists())

    def test_publish_and_fix_templates_are_minimal(self) -> None:
        self.write_board(badge="空闲")
        self.make_chain_task(ptype="publish", task="REL-PUB-001")
        self.make_chain_task(ptype="fix", task="REL-FIX-001")
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        pending = self.pending_text()
        self.assertIn("REL-PUB-001-PUBLISH", pending)
        self.assertIn("REL-FIX-001-FIX", pending)
        self.assertNotIn("独立复核", pending)

    def test_none_packet_type_is_skipped_as_final(self) -> None:
        self.write_board(badge="空闲")
        self.make_chain_task(ptype="none")
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.pending_text(), "")
        self.assertIn("none", proc.stdout)

    def test_grandfathered_report_without_note_is_skipped(self) -> None:
        self.write_board(badge="空闲")
        self.make_chain_task(ptype="__no_note__",
                             acked_at=GRANDFATHERED_ACKED_AT)
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.pending_text(), "")

    def test_unreleased_badge_skips_draft_with_nudge(self) -> None:
        self.write_board(badge="工作中", task="REL-DEMO-001",
                         when=datetime.now().strftime("%Y-%m-%d %H:%M"))
        self.make_chain_task(ptype="quality-review")
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.pending_text(), "")
        self.assertIn("NUDGE", proc.stdout)
        self.assertIn("交牌", proc.stdout)

    def test_badge_late_over_30min_resets_stats(self) -> None:
        self.write_board(badge="工作中", task="REL-DEMO-001",
                         when=(datetime.now() - timedelta(minutes=40))
                         .strftime("%Y-%m-%d %H:%M"))
        self.make_chain_task(ptype="quality-review")
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        st = self.stats()
        self.assertEqual(st["consecutive_clean"], 0)
        self.assertTrue(any(i["type"] == "badge-late" for i in st["incidents"]))

    def test_draft_is_idempotent_via_src_marker(self) -> None:
        self.write_board(badge="空闲")
        report = self.make_chain_task(ptype="quality-review")
        first = self.draft()
        self.assertEqual(first.returncode, 0, first.stderr)
        pending_first = self.pending_text()
        second = self.draft()
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(self.pending_text(), pending_first)
        self.assertIn("已起草", second.stdout)

    def test_input_sha_mismatch_is_skipped(self) -> None:
        self.write_board(badge="空闲")
        # input 路径可解析到 work dir 内的文件但 SHA 不符 → 拒绝起草
        inp = self.home / VALID_INPUT_REL
        inp.parent.mkdir(parents=True, exist_ok=True)
        inp.write_text("实际内容与尾注声明不符\n", encoding="utf-8")
        self.make_chain_task(ptype="quality-review", inp=VALID_INPUT_REL)
        proc = self.draft()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.pending_text(), "")
        self.assertIn("输入 SHA 不符", proc.stdout)

    def test_missing_ack_book_blocks_without_writes(self) -> None:
        # 无 REPORT_ACK.json：BLOCKED，绝不新建台账（隔离红线）
        (self.home / "REPORT_ACK.json").unlink()
        self.write_board(badge="空闲")
        proc = self.draft()
        self.assertEqual(proc.returncode, 2)
        self.assertIn("REPORT_ACK", proc.stderr)
        self.assertFalse((self.home / "REPORT_ACK.json").exists())


# ===========================================================================
# Part 3 — kos-relay.py stats
# ===========================================================================

class RelayStatsTests(RelayFixtureBase):

    def stats_run(self, *args: str) -> subprocess.CompletedProcess:
        return run_relay("stats", *args)

    def test_initial_state_defaults_to_pilot_and_zero(self) -> None:
        proc = self.stats_run()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        st = self.stats()
        self.assertEqual(st["consecutive_clean"], 0)
        self.assertEqual(st["incidents"], [])
        self.assertTrue(st["mechanisms"])
        for mech, status in st["mechanisms"].items():
            self.assertEqual(status, "PILOT", mech)
        self.assertEqual(
            st["upgrade_gate"]["l1_to_l2_consecutive_clean_required"], 20)

    def test_clean_increments_counter(self) -> None:
        self.stats_run("--clean")
        self.stats_run("--clean")
        st = self.stats()
        self.assertEqual(st["consecutive_clean"], 2)

    def test_each_incident_type_resets_counter(self) -> None:
        for kind in ("pm-reject", "badge-late", "precheck-fail"):
            with self.subTest(kind=kind):
                self.stats_run("--clean")
                self.stats_run("--clean")
                proc = self.stats_run("--incident", kind, "--note", "回归")
                self.assertEqual(proc.returncode, 0, proc.stderr)
                st = self.stats()
                self.assertEqual(st["consecutive_clean"], 0)
                self.assertEqual(st["incidents"][-1]["type"], kind)

    def test_unknown_incident_type_is_refused(self) -> None:
        proc = self.stats_run("--incident", "mood")
        self.assertEqual(proc.returncode, 2)

    def test_adopt_requires_human_confirmation(self) -> None:
        for _ in range(3):
            self.stats_run("--clean")
        proc = self.stats_run("--set-status", "relay-draft", "ADOPTED")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(self.stats()["mechanisms"]["relay-draft"], "PILOT")

    def test_adopt_requires_three_clean_runs(self) -> None:
        self.stats_run("--clean")
        proc = self.stats_run("--set-status", "relay-draft", "ADOPTED",
                              "--human-confirmed")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(self.stats()["mechanisms"]["relay-draft"], "PILOT")

    def test_adopt_allowed_with_three_clean_and_confirmation(self) -> None:
        for _ in range(3):
            self.stats_run("--clean")
        proc = self.stats_run("--set-status", "relay-draft", "ADOPTED",
                              "--human-confirmed")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.stats()["mechanisms"]["relay-draft"], "ADOPTED")
        # 其他机制不受影响
        self.assertEqual(self.stats()["mechanisms"]["relay-stats"], "PILOT")

    def test_unknown_mechanism_or_status_is_refused(self) -> None:
        proc = self.stats_run("--set-status", "no-such-mech", "ADOPTED")
        self.assertEqual(proc.returncode, 2)
        proc2 = self.stats_run("--set-status", "relay-draft", "MAYBE")
        self.assertEqual(proc2.returncode, 2)


if __name__ == "__main__":
    unittest.main()
