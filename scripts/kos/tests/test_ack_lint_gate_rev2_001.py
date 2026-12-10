"""KOS-ACK-LINT-GATE-001-REV2: the ack lint gate must not release badges, and must
fail closed when the lint tool is absent.

Authorities: KOS-ACK-LINT-GATE-001-REVIEW/reports/quality-r1.md (CHANGES_REQUESTED,
one blocking item) and this round's packet.

Why this file exists: the first round's tests all ran `scripts/kos/kos-pm-poll.py`,
where the lint sibling is the plain linter. Only the `tools/` deployment layout has a
forwarder sibling that rewrites the board row to idle — so the defect was invisible to
the suite. Case 1 below reproduces that layout and asserts the board file is
byte-identical before and after an ordinary `ack`.

Contract under test (red first, all inside a throwaway KOS_PM_POLL_WORK_DIR):
1. tools/-shaped layout: ack must not touch the board, even through a forwarder-style
   lint sibling that releases unless suppressed.
2. lint tool missing: ack must refuse (rc 1), print a message that blames the install
   rather than the report, and must not write REPORT_ACK.json.
3. `--no-lint-gate` still works when the tool is missing, and the freeze records that
   the gate was skipped.
4. A normal linted freeze records that the gate passed.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable

# 干净报告：本人交牌收尾行（R4）+ 格式合法的 NEXT-HANDOFF 尾注（R5）。
# NEXT-HANDOFF 的 input 指向不存在的相对路径，lint 的 isfile 校验会跳过，
# 因此不需要真实任务包。
# 第二行署名必须与看板行的名字一致：转发器就是靠它定位要代还的牌子。
CLEAN_BODY = (
    "DONE\nIvy (Executor); runtime identity: Codex\n\n## 结论\n\n正文。\n\n"
    "已交牌\n"
    "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
    "input=NO-SUCH-TASK/instructions/code-r1.md+" + "0" * 64 + "\n"
)

# 转发器式 lint 替身：与 live tools/ 版同构——除非显式抑制，否则把作者牌子改回空闲。
# 它把真正的 lint 判定转发给仓库版，所以门禁结果仍然是真判定。
# 注意：这段代码用 __REAL_LINT__ 占位符替换，不走 str.format——stub 里本身有
# 大量 f-string 花括号，用 format 会被当成占位符炸掉。
FORWARDER_STUB = '''#!/usr/bin/env python3
"""Forwarder-shaped lint sibling used by the REV2 layout test."""
import os
import re
import subprocess
import sys

REAL_LINT = "__REAL_LINT__"
HERE = os.path.dirname(os.path.abspath(__file__))


def released_by_env():
    # 与 live 转发器同样的问题：os.environ.get 对 "0" 也返回真值。
    return bool(os.environ.get("KOS_NO_RELEASE"))


def main():
    args = [a for a in sys.argv[1:] if a != "--no-release"]
    proc = subprocess.run([sys.executable, "-B", REAL_LINT, *args],
                          capture_output=True, text=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    rc = proc.returncode
    if rc != 0 or "--no-release" in sys.argv or released_by_env():
        return rc
    # 只有 lint 通过时才可能走到这里：复刻转发器的代还牌行为。
    report = args[0]
    task = os.path.basename(os.path.dirname(os.path.dirname(report)))
    try:
        second = open(report, encoding="utf-8").read().splitlines()[1]
    except (OSError, IndexError):
        return rc
    name = re.split(r"[（(\\s]", second.strip())[0]
    board_path = os.path.join(HERE, "KOS-ROLES-001", "BOARD.md")
    if not os.path.isfile(board_path):
        return rc
    board = open(board_path, encoding="utf-8").read()
    row = re.compile(rf"^\\| {re.escape(name)} \\| 工作中 \\| {re.escape(task)} \\|", re.M)
    if not row.search(board):
        return rc
    board = row.sub(f"| {name} | 空闲 | {task} |", board, count=1)
    with open(board_path, "w", encoding="utf-8") as fh:
        fh.write(board)
    print(f"[kos] 牌子已改回空闲：{name} · {task}")
    return rc


if __name__ == "__main__":
    sys.exit(main())
'''

BOARD_HEADER = (
    "# 岗位牌子\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n|---|---|---|---|---|\n"
)


class _Sandbox(unittest.TestCase):
    """共享的沙箱：一整套 tools/-shaped 部署，加一个干净的看板行。"""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-ack-lint-gate-rev2-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.tools = self.home / "tools"
        self.home.mkdir()
        # 整个 scripts/kos 复制过去，保证同目录导入（kos_terminal_status 等）都成立。
        shutil.copytree(KOS, self.tools,
                        ignore=shutil.ignore_patterns("tests", "__pycache__"))
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        self.board = self.tools / "KOS-ROLES-001" / "BOARD.md"
        self.board.parent.mkdir(parents=True, exist_ok=True)

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        self._tmp.cleanup()

    def install_forwarder(self) -> None:
        """把 lint 兄弟换成转发器式替身——这一步就是 live tools/ 布局。"""
        stub = self.tools / "kos-report-lint.py"
        stub.write_text(
            FORWARDER_STUB.replace("__REAL_LINT__", str(KOS / "kos-report-lint.py")),
            encoding="utf-8")
        stub.chmod(0o755)

    def write_report(self, task: str, body: str = CLEAN_BODY) -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / "code-r1.md"
        p.write_text(body, encoding="utf-8")
        return p

    def set_board_busy(self, name: str, task: str) -> None:
        self.board.write_text(
            BOARD_HEADER + f"| {name} | 工作中 | {task} | 2026-12-01 12:30 | |\n",
            encoding="utf-8")

    def run_poll(self, *args: str, tool: Path | None = None) -> subprocess.CompletedProcess:
        target = tool or (self.tools / "kos-pm-poll.py")
        return subprocess.run([PY, "-B", str(target), *args],
                              capture_output=True, text=True, timeout=120,
                              env=dict(os.environ))

    def ack_record(self, rel: str) -> dict:
        book = json.loads((self.home / "REPORT_ACK.json").read_text(encoding="utf-8"))
        return book["acked"][rel]


class ToolsLayoutReleaseTests(_Sandbox):
    def test_tools_layout_ack_leaves_board_byte_identical(self) -> None:
        """BLOCKING 项回归：tools/ 布局下普通 ack 不得改动看板。"""
        self.install_forwarder()
        report = self.write_report("TASK-REV2-BOARD")
        self.set_board_busy("Ivy", "TASK-REV2-BOARD")
        before = self.board.read_bytes()

        proc = self.run_poll("ack", str(report))

        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertEqual(self.board.read_bytes(), before,
                         "ack 改了看板：lint 兄弟的代还牌行为没有被抑制")
        self.assertNotIn("牌子已改回空闲", proc.stdout + proc.stderr)


class MissingLintToolTests(_Sandbox):
    def setUp(self) -> None:
        super().setUp()
        # 单文件部署：只有一个孤零零的 kos-pm-poll.py，没有 lint 兄弟。
        self.solo = Path(self._tmp.name) / "solo"
        self.solo.mkdir()
        for name in ("kos-pm-poll.py", "kos_terminal_status.py"):
            shutil.copy2(self.tools / name, self.solo / name)
        (self.tools / "kos-report-lint.py").unlink()

    def test_missing_lint_tool_blocks_ack_and_does_not_freeze(self) -> None:
        report = self.write_report("TASK-REV2-NOLINT")
        proc = self.run_poll("ack", str(report), tool=self.solo / "kos-pm-poll.py")
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertFalse((self.home / "REPORT_ACK.json").is_file(),
                         "lint 工具缺失时必须 fail closed，不得冻结")
        message = proc.stdout + proc.stderr
        # 文案必须指向安装问题，而不是指责报告内容。
        self.assertIn("lint tool", message.lower())
        self.assertNotIn("report fails lint", message)

    def test_bypass_acks_and_records_the_skip(self) -> None:
        report = self.write_report("TASK-REV2-BYPASS")
        proc = self.run_poll("ack", str(report), "--no-lint-gate",
                             tool=self.solo / "kos-pm-poll.py")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        record = self.ack_record("TASK-REV2-BYPASS/reports/code-r1.md")
        self.assertIn("skip", str(record.get("lint_gate", "")).lower(),
                      "绕过门禁的冻结必须留下痕迹")


class LintedFreezeRecordTests(_Sandbox):
    def test_normal_ack_records_gate_passed(self) -> None:
        report = self.write_report("TASK-REV2-PASSED")
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        record = self.ack_record("TASK-REV2-PASSED/reports/code-r1.md")
        self.assertEqual(record.get("lint_gate"), "passed")

    def test_failing_report_message_differs_from_missing_tool(self) -> None:
        """两条失败路径的文案必须可区分：别把安装错误说成报告问题。"""
        report = self.write_report("TASK-REV2-DIRTY",
                                   "DONE\nSigner (Executor); runtime identity: Codex\n\n正文，无交牌行。\n")
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 1)
        self.assertIn("report fails lint", proc.stderr)
        self.assertNotIn("lint tool", proc.stderr.lower())


if __name__ == "__main__":
    unittest.main()
