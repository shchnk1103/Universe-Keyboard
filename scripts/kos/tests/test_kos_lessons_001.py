"""KOS-LESSON-001: lesson 随人走 — Quality 判 CHANGES_REQUESTED 时把报告里的
教训文本追加到被返工席位的 LESSONS.json 档案。

契约（红测先行，全部先跑红再实现）：
  1. 首次 ack（CHANGES_REQUESTED + ### 教训（@Lucy）小节）⇒ Lucy 档案新增
     lesson 条目，含 task/report/sha256/text/created_at。
  2. 同一报告重复 ack ⇒ 不重复写入，LESSONS.json 字节不变。
  3. 不同报告同文本 ⇒ 合并计数（recurrences +1），不新增条目。
  4. LESSONS.json 缺失 ⇒ 工具正常跑、ack 退出码不变；读取侧（board show）
     不报错。
  5. kos-board.py lessons --seat Lucy ⇒ 只列 Lucy 的教训；--seat Ivy ⇒ 不列
     Lucy 的。
  6. 非 CHANGES_REQUESTED 状态（DONE/PASS）⇒ 不写 lesson。
  7. 报告无 ### 教训（@席位） 小节 ⇒ 不写 lesson，ack 正常完成。

全部用例把 KOS_HOME / KOS_PM_POLL_WORK_DIR 指向临时沙箱，绝不触碰线上工作区。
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
LESSONS_TOOL = KOS / "kos-lessons.py"
PM_POLL = KOS / "kos-pm-poll.py"
BOARD_TOOL = KOS / "kos-board.py"
PY = sys.executable

CLEAN_TAIL = (
    "已交牌\n"
    "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
    "input=KOS-LESSON-001/instructions/code-r1.md+" + "0" * 64 + "\n"
)


def quality_report(status: str = "CHANGES_REQUESTED",
                   task: str = "KOS-LESSON-001",
                   lessons: dict | None = None) -> str:
    """构造一份 Quality 报告，含可选的 ### 教训（@席位） 小节。

    lessons: {seat_name: [lesson_text, ...]}，如
        {"Lucy": ["[board-lock] 改 BOARD.md 前必须先走 kos-board.py"]}
    """
    body = (
        f"{status}\n"
        f"Maya, Quality department.\n\n"
        "## Verdict\n\n返工。\n\n"
    )
    if lessons:
        for seat, items in lessons.items():
            body += f"### 教训（@{seat}）\n"
            for text in items:
                body += f"- {text}\n"
            body += "\n"
    body += CLEAN_TAIL
    return body


class SandboxCase(unittest.TestCase):
    """Temporary KOS_HOME sandbox; the live workspace is never touched."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-lesson-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        (self.home / "PM-LOG").mkdir(parents=True)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    # --- helpers ---

    def lessons_file(self) -> Path:
        return self.home / "LESSONS.json"

    def write_report(self, task: str, body: str,
                     name: str = "quality-r1.md") -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / name
        p.write_text(body, encoding="utf-8")
        return p

    def read_lessons(self) -> dict:
        return json.loads(self.lessons_file().read_text(encoding="utf-8"))

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        env = {**os.environ, "KOS_HOME": str(self.home),
               "KOS_PM_POLL_WORK_DIR": str(self.home),
               "PYTHONDONTWRITEBYTECODE": "1"}
        return subprocess.run([PY, "-B", str(PM_POLL), *args], env=env,
                              capture_output=True, text=True, timeout=180)

    def board_show(self, name: str) -> str:
        """Run kos-board.py show against sandbox roster."""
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

    def board_lessons(self, seat: str | None = None) -> str:
        """Run kos-board.py lessons [--seat <name>] against sandbox."""
        roster = ("# 名册（试行）\n"
                  "| 名字 | 角色 | 当前担任者 | 角色卡 |\n|---|---|---|---|\n"
                  "| Lucy | Executor（代码） | Claude | Lucy.md |\n"
                  "| Ivy | Executor（代码） | Claude | Ivy.md |\n")
        roles = self.home / "KOS-ROLES-001" / "roles"
        roles.mkdir(parents=True, exist_ok=True)
        (roles / "ROSTER.md").write_text(roster, encoding="utf-8")
        env = {**os.environ, "KOS_HOME": str(self.home),
               "PYTHONDONTWRITEBYTECODE": "1"}
        cmd = [PY, "-B", str(BOARD_TOOL), "lessons"]
        if seat:
            cmd += ["--seat", seat]
        proc = subprocess.run(cmd, env=env, capture_output=True, text=True,
                              timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout


class FirstWriteTests(SandboxCase):
    """用例 1：首次 ack（CHANGES_REQUESTED + 教训小节）⇒ 写入席位档案。"""

    def test_first_ack_creates_lesson_entry(self) -> None:
        report = self.write_report(
            "T1",
            quality_report(lessons={
                "Lucy": ["[board-lock] 改 BOARD.md 前必须先走 kos-board.py"]
            })
        )
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("LESSONS", proc.stdout, "lesson 落账必须有可见输出")
        data = self.read_lessons()
        self.assertEqual(data["schema"], 1)
        lucy_lessons = data["members"]["Lucy"]
        self.assertEqual(len(lucy_lessons), 1)
        entry = lucy_lessons[0]
        self.assertEqual(entry["task"], "T1")
        self.assertIn("quality-r1.md", entry["report"])
        self.assertEqual(entry["sha256"],
                         hashlib.sha256(report.read_bytes()).hexdigest())
        self.assertIn("board-lock", entry["text"])
        self.assertIn("T", entry["created_at"], "时间戳须 ISO 形态")

    def test_multiple_lessons_for_same_seat(self) -> None:
        report = self.write_report(
            "T2",
            quality_report(lessons={
                "Lucy": [
                    "[board-lock] 改 BOARD.md 前必须先走 kos-board.py",
                    "[report-format] 报告首行必须写裸终态词",
                ]
            })
        )
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self.read_lessons()
        self.assertEqual(len(data["members"]["Lucy"]), 2)


class IdempotencyTests(SandboxCase):
    """用例 2：同一报告重复 ack ⇒ 不重复写入，字节不变。"""

    def test_duplicate_ack_no_new_entries(self) -> None:
        report = self.write_report(
            "T3",
            quality_report(lessons={"Lucy": ["[test] 幂等测试"]})
        )
        proc1 = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc1.returncode, 0, proc1.stderr)
        bytes1 = self.lessons_file().read_bytes()

        proc2 = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc2.returncode, 0, proc2.stderr)
        bytes2 = self.lessons_file().read_bytes()
        self.assertEqual(bytes1, bytes2, "重复 ack 不得改变 LESSONS.json")
        data = self.read_lessons()
        self.assertEqual(len(data["members"]["Lucy"]), 1)


class CrossReportMergeTests(SandboxCase):
    """用例 3：不同报告同文本 ⇒ 合并计数，不新增条目。"""

    def test_same_text_different_reports_merges(self) -> None:
        text = "[board-lock] 改 BOARD.md 前必须先走 kos-board.py"
        r1 = self.write_report(
            "T4", quality_report(lessons={"Lucy": [text]}),
            name="quality-r1.md"
        )
        self.run_poll("ack", str(r1), "--no-lint-gate")

        r2 = self.write_report(
            "T5", quality_report(lessons={"Lucy": [text]}),
            name="quality-r2.md"
        )
        self.run_poll("ack", str(r2), "--no-lint-gate")

        data = self.read_lessons()
        lucy = data["members"]["Lucy"]
        self.assertEqual(len(lucy), 1, "同文本应合并为一条")
        self.assertEqual(lucy[0]["recurrences"], 1, "第二次出现应计 recurrences=1")

    def test_duplicate_ack_after_merge_keeps_recurrence(self) -> None:
        """合并之后再 ack 同一份报告：幂等键 = report+sha，不得再累加。"""
        text = "[board-lock] 改 BOARD.md 前必须先走 kos-board.py"
        r1 = self.write_report(
            "T4", quality_report(lessons={"Lucy": [text]}),
            name="quality-r1.md"
        )
        self.run_poll("ack", str(r1), "--no-lint-gate")

        r2 = self.write_report(
            "T5", quality_report(lessons={"Lucy": [text]}),
            name="quality-r2.md"
        )
        self.run_poll("ack", str(r2), "--no-lint-gate")
        before = self.read_lessons()["members"]["Lucy"][0]["recurrences"]

        # 同一份报告再 ack 一次
        self.run_poll("ack", str(r2), "--no-lint-gate")
        after = self.read_lessons()["members"]["Lucy"]
        self.assertEqual(len(after), 1)
        self.assertEqual(
            after[0]["recurrences"], before,
            "重复 ack 同一份报告不得再累加 recurrences")


class MissingFileTests(SandboxCase):
    """用例 4：LESSONS.json 缺失 ⇒ 正常跑，不报错。"""

    def test_ack_without_lessons_file(self) -> None:
        report = self.write_report(
            "T6",
            quality_report(lessons={"Lucy": ["[test] 首次建文件"]})
        )
        self.assertFalse(self.lessons_file().exists())
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(self.lessons_file().exists(), "首次写入应建文件")

    def test_board_show_without_lessons_file(self) -> None:
        """board show 没有 LESSONS.json 时不报错。"""
        self.assertFalse(self.lessons_file().exists())
        stdout = self.board_show("Lucy")
        self.assertIn("Lucy", stdout)


class SeatFilterTests(SandboxCase):
    """用例 5：board lessons --seat 过滤。"""

    def test_lessons_filter_by_seat(self) -> None:
        r1 = self.write_report(
            "T7", quality_report(lessons={"Lucy": ["[test] Lucy 的教训"]}),
            name="quality-r1.md"
        )
        self.run_poll("ack", str(r1), "--no-lint-gate")

        r2 = self.write_report(
            "T8", quality_report(lessons={"Ivy": ["[test] Ivy 的教训"]}),
            name="quality-r2.md"
        )
        self.run_poll("ack", str(r2), "--no-lint-gate")

        lucy_out = self.board_lessons("Lucy")
        self.assertIn("Lucy", lucy_out)
        self.assertNotIn("Ivy 的教训", lucy_out)

        ivy_out = self.board_lessons("Ivy")
        self.assertIn("Ivy", ivy_out)
        self.assertNotIn("Lucy 的教训", ivy_out)


class NonChangesRequestedTests(SandboxCase):
    """用例 6：非 CHANGES_REQUESTED 状态 ⇒ 不写 lesson。"""

    def test_done_report_no_lessons(self) -> None:
        report = self.write_report(
            "T9", quality_report(status="DONE"),
        )
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse(self.lessons_file().exists(),
                         "DONE 不应创建 LESSONS.json")

    def test_pass_report_no_lessons(self) -> None:
        report = self.write_report(
            "T10", quality_report(status="PASS"),
        )
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse(self.lessons_file().exists(),
                         "PASS 不应创建 LESSONS.json")


class NoLessonSectionTests(SandboxCase):
    """用例 7：报告无 ### 教训（@席位） 小节 ⇒ 不写 lesson，ack 正常。"""

    def test_no_lesson_section(self) -> None:
        report = self.write_report(
            "T11",
            quality_report(lessons=None),
        )
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse(self.lessons_file().exists(),
                         "无教训小节不应创建 LESSONS.json")


if __name__ == "__main__":
    unittest.main()
