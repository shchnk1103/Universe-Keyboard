"""KOS-RECORDS-001: 战绩与军衔 — ack 成功时把终态报告累计进 RECORDS.json。

契约（红测先行，全部先跑红再实现）：
  1. 首次 ack ⇒ 成员计数与事件落盘（completed/first_pass/reworks、events
     append-only，幂等键 = (报告 rel 路径, sha256)）。
  2. 同一份报告重复 ack（含 --reack 无漂移）⇒ 不重复累计，文件字节一致。
  3. RECORDS.json 缺失 ⇒ 工具正常跑、ack 退出码不变，首次累计时原子建文件；
     损坏 ⇒ 跳过累计并显式警告，绝不崩 ack。
  4. 报告被 --reack 重冻结（真漂移，新 sha）⇒ 追加一条新事件、不覆盖历史。
  5. 并发两次 ack ⇒ 借 RECORDS.lock（fcntl 排他锁 + tmp+os.replace 原子写）
     不丢计数。
  6. 状态映射（legion-lessons.md §1.5）：DONE/PASS → completed（该任务无更早
     CHANGES_REQUESTED/FAIL 记录 ⇒ first_pass）；CHANGES_REQUESTED/FAIL →
     reworks；STOPPED/BLOCKED/PARTIAL 不计不罚。
  7. kos-board.py show 每行尾追加「战绩=完成N/一次通过P%/返修R」；读不到记录
     （无文件/损坏/无该成员）就省略该段。

全部用例把 KOS_HOME / KOS_PM_POLL_WORK_DIR 指向临时沙箱，绝不触碰线上工作区的
RECORDS.json。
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
RECORDS_TOOL = KOS / "kos-records.py"
PM_POLL = KOS / "kos-pm-poll.py"
BOARD_TOOL = KOS / "kos-board.py"
PY = sys.executable

CLEAN_TAIL = (
    "已交牌\n"
    "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
    "input=KOS-RECORDS-001/instructions/code-r1.md+" + "0" * 64 + "\n"
)


def report_body(status: str = "DONE", member: str = "Lucy",
                task: str = "KOS-RECORDS-001") -> str:
    """A terminal-state report; lint-clean like the autoreg test's template."""
    return (
        f"{status}\n"
        f"{member}（Executor（代码））\n\n"
        "## 结论\n\n正文。\n\n## 交付\n\n" + CLEAN_TAIL
    )


class SandboxCase(unittest.TestCase):
    """Temporary KOS_HOME sandbox; the live workspace is never touched."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-records-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        (self.home / "PM-LOG").mkdir(parents=True)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    # --- helpers ---

    def records_file(self) -> Path:
        return self.home / "RECORDS.json"

    def write_report(self, task: str, body: str, name: str = "code-r1.md") -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / name
        p.write_text(body, encoding="utf-8")
        return p

    def read_records(self) -> dict:
        return json.loads(self.records_file().read_text(encoding="utf-8"))

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        env = {**os.environ, "KOS_HOME": str(self.home),
               "KOS_PM_POLL_WORK_DIR": str(self.home),
               "PYTHONDONTWRITEBYTECODE": "1"}
        return subprocess.run([PY, "-B", str(PM_POLL), *args], env=env,
                              capture_output=True, text=True, timeout=180)

    def board_stdout(self, name: str) -> str:
        """Run the repo-canonical kos-board.py against the sandbox roster.

        cmd_show reads HOME (KOS_HOME) and ROSTER.md under
        KOS-ROLES-001/roles/, so seeding both is enough for `show`.
        """
        roster = ("# 名册（试行）\n"
                  "| 名字 | 角色 | 当前担任者 | 角色卡 |\n|---|---|---|---|\n"
                  f"| {name} | Executor（代码） | Claude | {name}.md |\n")
        roles = self.home / "KOS-ROLES-001" / "roles"
        roles.mkdir(parents=True, exist_ok=True)
        (roles / "ROSTER.md").write_text(roster, encoding="utf-8")
        env = {**os.environ, "KOS_HOME": str(self.home),
               "PYTHONDONTWRITEBYTECODE": "1"}
        proc = subprocess.run([PY, "-B", str(BOARD_TOOL), "show"], env=env,
                              capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def board_line(self, name: str) -> str:
        stdout = self.board_stdout(name)
        lines = [ln for ln in stdout.splitlines() if ln.startswith(name)]
        self.assertTrue(lines, f"no line for {name} in:\n{stdout}")
        return lines[0]


class FirstAckTests(SandboxCase):
    """用例 1：首次 ack ⇒ 计数与事件落盘，幂等键 = (rel, sha256)。"""

    def test_first_ack_creates_records_with_event(self) -> None:
        report = self.write_report("T1", report_body())
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("RECORDS", proc.stdout,
                      "战绩累计必须有可见输出")
        rec = self.read_records()
        self.assertEqual(rec["schema"], 1)
        lucy = rec["members"]["Lucy"]
        self.assertEqual(lucy["completed"], 1)
        self.assertEqual(lucy["first_pass"], 1)
        self.assertEqual(lucy["reworks"], 0)
        self.assertEqual(lucy["last_task"], "T1")
        self.assertIn("T", lucy["last_completed_at"], "时间戳须 ISO 形态")
        events = lucy["events"]
        self.assertEqual(len(events), 1)
        ev = events[0]
        self.assertEqual(ev["task"], "T1")
        self.assertEqual(ev["report"], "T1/reports/code-r1.md")
        self.assertEqual(ev["sha256"], hashlib.sha256(
            report.read_bytes()).hexdigest())
        self.assertEqual(ev["status"], "DONE")

    def test_fail_report_counts_reworks_not_completed(self) -> None:
        report = self.write_report("T2", report_body(status="FAIL"))
        self.assertEqual(self.run_poll("ack", str(report),
                                       "--no-lint-gate").returncode, 0)
        lucy = self.read_records()["members"]["Lucy"]
        self.assertEqual(lucy["completed"], 0)
        self.assertEqual(lucy["first_pass"], 0)
        self.assertEqual(lucy["reworks"], 1)
        self.assertEqual(lucy["events"][0]["status"], "FAIL")

    def test_pass_report_counts_completed(self) -> None:
        report = self.write_report("T3", report_body(status="PASS"))
        self.assertEqual(self.run_poll("ack", str(report),
                                       "--no-lint-gate").returncode, 0)
        lucy = self.read_records()["members"]["Lucy"]
        self.assertEqual(lucy["completed"], 1)
        self.assertEqual(lucy["first_pass"], 1)
        self.assertEqual(lucy["reworks"], 0)

    def test_stopped_report_is_not_counted(self) -> None:
        """STOPPED/BLOCKED/PARTIAL 不计不罚（§1.5），但事件仍入账。"""
        report = self.write_report("T4", report_body(status="STOPPED"))
        self.assertEqual(self.run_poll("ack", str(report),
                                       "--no-lint-gate").returncode, 0)
        lucy = self.read_records()["members"]["Lucy"]
        self.assertEqual(lucy["completed"], 0)
        self.assertEqual(lucy["reworks"], 0)
        self.assertEqual(len(lucy["events"]), 1, "不计分也要留事件可对账")
        self.assertEqual(lucy["events"][0]["status"], "STOPPED")

    def test_canonical_ascii_identity_is_recorded(self) -> None:
        """规范身份行 `Lucy (Executor); runtime identity: Codex` 必须入账。"""
        body = report_body().replace(
            "Lucy（Executor（代码））",
            "Lucy (Executor); runtime identity: Codex",
            1,
        )
        report = self.write_report("T4A", body)
        self.assertEqual(self.run_poll("ack", str(report),
                                       "--no-lint-gate").returncode, 0)
        self.assertEqual(self.read_records()["members"]["Lucy"]["completed"], 1)

    def test_unparsable_member_is_skipped_visibly(self) -> None:
        """第 2 行提取不到成员名 ⇒ RECORDS-SKIPPED 警告，ack 照常成功。"""
        body = report_body().replace("Lucy（Executor（代码））\n\n", "", 1)
        report = self.write_report("T5", body)
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("RECORDS-SKIPPED", proc.stdout + proc.stderr)
        self.assertFalse(self.records_file().exists(),
                         "解析不出成员名不得造文件")

    def test_changes_requested_then_done_counts_both(self) -> None:
        """§1.5：CHANGES_REQUESTED 后同任务 DONE ⇒ completed=1、first_pass=0、
        reworks=1；first_pass 判定看该任务是否有更早的返修记录。"""
        cr = self.write_report("T6", report_body(status="CHANGES_REQUESTED"),
                               name="review-r1.md")
        self.assertEqual(self.run_poll("ack", str(cr),
                                       "--no-lint-gate").returncode, 0)
        done = self.write_report("T6", report_body(), name="code-r1.md")
        self.assertEqual(self.run_poll("ack", str(done),
                                       "--no-lint-gate").returncode, 0)
        lucy = self.read_records()["members"]["Lucy"]
        self.assertEqual(lucy["completed"], 1)
        self.assertEqual(lucy["first_pass"], 0, "有返修史 ⇒ 非一次通过")
        self.assertEqual(lucy["reworks"], 1)
        self.assertEqual(len(lucy["events"]), 2, "events append-only")


class IdempotencyTests(SandboxCase):
    """用例 2：重复 ack / 无漂移 --reack ⇒ 字节一致。"""

    def test_repeat_ack_is_byte_identical(self) -> None:
        report = self.write_report("T1", report_body())
        self.assertEqual(self.run_poll("ack", str(report),
                                       "--no-lint-gate").returncode, 0)
        before = self.records_file().read_bytes()
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACK-NOOP", proc.stdout)
        self.assertEqual(self.records_file().read_bytes(), before,
                         "重复 ack 不得重复累计")
        self.assertEqual(len(self.read_records()["members"]["Lucy"]["events"]), 1)

    def test_noop_reack_is_byte_identical(self) -> None:
        report = self.write_report("T1", report_body())
        self.assertEqual(self.run_poll("ack", str(report),
                                       "--no-lint-gate").returncode, 0)
        before = self.records_file().read_bytes()
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate",
                                       "--reack").returncode, 0)
        self.assertEqual(self.records_file().read_bytes(), before,
                         "无漂移 --reack 走 NOOP，不得累计")


class MissingAndCorruptTests(SandboxCase):
    """用例 3：缺文件正常跑；损坏显式警告不崩 ack。"""

    def test_missing_records_file_is_created_on_first_ack(self) -> None:
        self.assertFalse(self.records_file().exists())
        report = self.write_report("T1", report_body())
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(self.records_file().is_file())
        self.assertEqual(self.read_records()["schema"], 1)

    def test_corrupt_records_file_warns_and_never_blocks_ack(self) -> None:
        self.records_file().write_text("{not json", encoding="utf-8")
        report = self.write_report("T1", report_body())
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, "战绩失败不得改变 ack 退出码")
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("RECORDS-SKIPPED", proc.stdout + proc.stderr,
                      "失败必须可见，绝不静默")
        self.assertEqual(self.records_file().read_text(encoding="utf-8"),
                         "{not json", "失败时不得改写既有文件")
        book = json.loads((self.home / "REPORT_ACK.json").read_text(
            encoding="utf-8"))
        rel = "T1/reports/code-r1.md"
        self.assertEqual(book["acked"][rel]["sha256"], hashlib.sha256(
            report.read_bytes()).hexdigest(), "冻结哈希不受战绩影响")

    def test_board_show_omits_section_when_records_missing(self) -> None:
        line = self.board_line("Lucy")
        self.assertNotIn("战绩=", line)

    def test_board_show_omits_section_when_records_corrupt(self) -> None:
        self.records_file().write_text("{not json", encoding="utf-8")
        line = self.board_line("Lucy")
        self.assertNotIn("战绩=", line, "损坏记录 ⇒ 省略该段（PARALLEL_LIMIT 先例）")


class ReackDriftTests(SandboxCase):
    """用例 4：真漂移 --reack（新 sha）⇒ 新事件追加，不覆盖历史。"""

    def test_genuine_reack_appends_new_event(self) -> None:
        report = self.write_report("T1", report_body())
        self.assertEqual(self.run_poll("ack", str(report),
                                       "--no-lint-gate").returncode, 0)
        first = self.read_records()["members"]["Lucy"]
        self.assertEqual(len(first["events"]), 1)
        old_sha = first["events"][0]["sha256"]

        # 真漂移：报告在 ack 后被修改，--reack 重冻结。
        report.write_text(report_body() + "\n补充一行。\n", encoding="utf-8")
        proc = self.run_poll("ack", str(report), "--reack")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("REACKED", proc.stdout)

        lucy = self.read_records()["members"]["Lucy"]
        self.assertEqual(len(lucy["events"]), 2, "新 sha ⇒ 新事件")
        self.assertEqual(lucy["events"][0]["sha256"], old_sha,
                         "历史事件不得被覆盖")
        self.assertEqual(lucy["events"][1]["sha256"], hashlib.sha256(
            report.read_bytes()).hexdigest())
        self.assertEqual(lucy["completed"], 1, "同一任务不因重冻结双计 completed")


class ConcurrencyTests(SandboxCase):
    """用例 5：并发两次 ack 不同报告 ⇒ 两份计数都不丢。"""

    def test_parallel_acks_of_two_reports_keep_both_counts(self) -> None:
        # 两份不同成员的报告；若锁失效，两进程 read-modify-write 会互相覆盖。
        r1 = self.write_report("T1", report_body(member="Lucy"))
        r2 = self.write_report("T2", report_body(member="Cole"))
        env = {**os.environ, "KOS_HOME": str(self.home),
               "KOS_PM_POLL_WORK_DIR": str(self.home),
               "PYTHONDONTWRITEBYTECODE": "1"}
        procs = [
            subprocess.Popen([PY, "-B", str(PM_POLL), "ack", str(r),
                              "--no-lint-gate"], env=env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True)
            for r in (r1, r2)
        ]
        outs = [p.communicate(timeout=180) for p in procs]
        for p, (o, e) in zip(procs, outs):
            self.assertEqual(p.returncode, 0, o + e)
            self.assertIn("ACKED", o)
        rec = self.read_records()
        self.assertEqual(rec["members"]["Lucy"]["completed"], 1, outs)
        self.assertEqual(rec["members"]["Cole"]["completed"], 1, outs)
        self.assertEqual(len(rec["members"]["Lucy"]["events"]), 1)
        self.assertEqual(len(rec["members"]["Cole"]["events"]), 1)


class BoardDisplayTests(SandboxCase):
    """用例 7：show 行尾追加战绩段；读不到就省略。"""

    def seed_records(self, member: str = "Lucy", completed: int = 3,
                     first_pass: int = 2, reworks: int = 1) -> None:
        self.records_file().write_text(json.dumps({
            "schema": 1,
            "members": {member: {
                "completed": completed, "first_pass": first_pass,
                "reworks": reworks,
                "last_task": "T9",
                "last_completed_at": "2026-12-10T12:00:00+08:00",
                "events": []}}},
            ensure_ascii=False), encoding="utf-8")

    def test_show_appends_records_segment(self) -> None:
        self.seed_records()
        line = self.board_line("Lucy")
        self.assertIn("战绩=完成3/一次通过67%/返修1", line,
                      "67% = round(2/3*100)；格式须与设计稿一致")

    def test_show_omits_segment_for_member_without_records(self) -> None:
        self.seed_records(member="Cole")
        line = self.board_line("Lucy")
        self.assertNotIn("战绩=", line, "无该成员记录 ⇒ 省略")

    def test_show_zero_completed_omits_percent(self) -> None:
        self.seed_records(completed=0, first_pass=0, reworks=2)
        line = self.board_line("Lucy")
        self.assertIn("战绩=完成0/一次通过0%/返修2", line, "0 完成不得除零")

    def test_ack_all_records_each_newly_acked_report(self) -> None:
        r1 = self.write_report("B1", report_body(member="Lucy"))
        r2 = self.write_report("B2", report_body(member="Cole"))
        proc = self.run_poll("ack", "--all")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACK_ALL count=2", proc.stdout)
        rec = self.read_records()
        self.assertEqual(rec["members"]["Lucy"]["completed"], 1)
        self.assertEqual(rec["members"]["Cole"]["completed"], 1)

    def test_lint_gate_refusal_records_nothing(self) -> None:
        """既有 lint 门禁行为不变：被拦下的 ack 不得触发战绩累计。"""
        dirty = ("DONE\nLucy（Executor（代码））\n\n## 结论\n\n正文，无交牌行。\n")
        report = self.write_report("T1", dirty)
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("LINT-GATE:", proc.stderr)
        self.assertFalse(self.records_file().exists(),
                         "门禁拒绝时不得累计、不得写盘")


if __name__ == "__main__":
    unittest.main()
