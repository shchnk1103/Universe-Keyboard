"""KOS-AUTO-RELEASE-TOOLIZE-001: badge auto-release toolization in kos-pm-poll.py.

在 KOS-BADGE-NUDGE-TOOLIZE-001（PR #492，BADGE-LATE 检测/催办）之上工具化
「终态报告后自动交牌」。包内联需求：KOS_AUTO_RELEASE_MINUTES>0 时把
badge-late 席位自动释放（走看板状态机 set idle），备注列记 auto-release=UTC。

⚠ 用户红线裁决（2026-11-29 规矩：交卸工牌必须由工人本人作为收尾最后一步执行，
PM/工具绝不能代释）与包措辞冲突时按更保守实现：自动释放只对「领取者本人身份」
生效——运行工具的会话必须显式声明 KOS_AUTO_RELEASE_SELF=<本人名字> 且与席位
worker 一致；否则一律只催办、绝不 set idle（测试守住「绝不代他人释放」红线）。

契约（红测先行，全部在临时 KOS_PM_POLL_WORK_DIR / KOS_HOME 沙箱内跑，
绝不触碰真实台账/看板/REPORT_ACK.json）：
- 旗帜：KOS_AUTO_RELEASE_MINUTES 缺省 0/off = 现状（只提醒，零写入）；
- 升级顺序不变：<30min 只催办；≥30min BADGE-LATE 告警通道；≥N 分钟（且
  本人身份门通过）才自动交牌；
- 释放走看板状态机：kos-board.py set <ROLES> <worker> idle <task>
  auto-release=<UTC>，claim= 被剥离、done= 刷新（等同本人正常收尾）；
- 安全栏：任务无终态报告永不释放（检测器口径 + 释放前复查）；检测后看板
  行已变（工人已开新任务 / 牌子已非工作中 / claim= 缺失）⇒ skip + flag，
  绝不触碰；
- 输出：AUTO-RELEASED / AUTO-RELEASE-SKIPPED 事件行打到 stdout；
  `badge` 输出计数 auto-released=k skipped=m（JSON 键 auto_released/auto_skipped）；
- 其余只读；REPORT_ACK.json 零触碰。
"""
from __future__ import annotations

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
TOOL = Path(os.environ.get("KOS_TEST_PM_POLL_TOOL", str(KOS / "kos-pm-poll.py")))
BOARD_TOOL_SRC = KOS / "kos-board.py"

BOARD_HEADER = (
    "# 岗位牌子（PM 登记挂「待转达」，worker claim 后翻「工作中」，"
    "收尾运行 kos-role-release.sh 改回「空闲」）\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n|---|---|---|---|---|\n"
)
ROSTER_HEADER = "# 岗位花名册\n| 名字 | 部门 |\n|---|---|\n"


def board_row(name: str, badge: str, task: str, updated: str,
              note: str = "") -> str:
    return f"| {name} | {badge} | {task} | {updated} | {note} |\n"


class AutoReleaseToolizeTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-auto-release-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        os.environ["KOS_HOME"] = str(self.home)
        tools = self.home / "tools"
        tools.mkdir()
        shutil.copy(BOARD_TOOL_SRC, tools / "kos-board.py")
        roles = self.home / "KOS-ROLES-001"
        (roles / "roles").mkdir(parents=True)
        (roles / "roles" / "ROSTER.md").write_text(
            ROSTER_HEADER + "| Lucy | Executor（代码） |\n"
            "| Sam | Executor（代码） |\n", encoding="utf-8")
        (roles / "BOARD.md").write_text(BOARD_HEADER, encoding="utf-8")
        self.roles = roles
        self.board = roles / "BOARD.md"
        self.now = time.time()
        self._env_keys = ("KOS_AUTO_RELEASE_MINUTES", "KOS_AUTO_RELEASE_SELF")
        for key in self._env_keys:
            os.environ.pop(key, None)

    def tearDown(self) -> None:
        for key in self._env_keys:
            os.environ.pop(key, None)
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        os.environ.pop("KOS_HOME", None)
        self._tmp.cleanup()

    # --- helpers ---

    def enable(self, minutes: int = 60, self_name: str | None = None) -> None:
        os.environ["KOS_AUTO_RELEASE_MINUTES"] = str(minutes)
        if self_name is not None:
            os.environ["KOS_AUTO_RELEASE_SELF"] = self_name

    def claim_board(self, name: str = "Lucy", task: str = "KOS-DEMO-001",
                    claimed_since_s: float = 7200.0) -> None:
        claim_dt = time.strftime("%Y-%m-%d %H:%M",
                                 time.localtime(self.now - claimed_since_s))
        with open(self.board, "a", encoding="utf-8") as fh:
            fh.write(board_row(name, "工作中", task, claim_dt,
                               f"claim={claim_dt}"))

    def put_report(self, task: str, first_line: str = "DONE",
                   age_s: float = 5400.0, name: str = "code-r1.md") -> Path:
        rep_dir = self.home / task / "reports"
        rep_dir.mkdir(parents=True, exist_ok=True)
        path = rep_dir / name
        path.write_text(f"{first_line}\n\nbody\n", encoding="utf-8")
        os.utime(path, (self.now - age_s, self.now - age_s))
        return path

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(TOOL), *args],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))

    def run_badge_json(self) -> dict:
        proc = self.run_poll("badge", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def unacked_json(self) -> dict:
        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def work_tree(self) -> set:
        out = set()
        for base, _dirs, files in os.walk(self.home):
            for f in files:
                out.add(os.path.relpath(os.path.join(base, f), self.home))
        return out

    def work_tree_hashes(self) -> dict:
        """rel 路径 → 内容 sha256（检测内容级写入，不只看路径集合）。"""
        import hashlib
        out = {}
        for base, _dirs, files in os.walk(self.home):
            for f in files:
                path = os.path.join(base, f)
                rel = os.path.relpath(path, self.home)
                with open(path, "rb") as fh:
                    out[rel] = hashlib.sha256(fh.read()).hexdigest()
        return out

    def board_text(self) -> str:
        return self.board.read_text(encoding="utf-8")

    def load_module(self, name: str):
        spec = importlib.util.spec_from_file_location(name, str(TOOL))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    # --- 红线：绝不代他人释放（self 身份门） ---

    def test_red_line_no_self_identity_never_releases(self) -> None:
        # KOS_AUTO_RELEASE_MINUTES>0 但未声明本人身份 ⇒ 只催办，绝不 set idle
        self.claim_board()
        self.put_report("KOS-DEMO-001", "DONE")
        before = self.board_text()
        self.enable(minutes=10)
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.board_text(), before,
                         "红线：未声明本人身份时绝不改看板（不代释）")
        self.assertIn("牌子未释放，请收尾交牌", proc.stdout)  # 催办仍在
        self.assertIn("AUTO-RELEASE-SKIPPED", proc.stdout)
        self.assertIn("auto-released=0", proc.stdout)

    def test_red_line_self_mismatch_never_releases_others_seat(self) -> None:
        # 本人=Sam，持牌者是 Lucy ⇒ Lucy 的牌子绝不被释放
        self.claim_board(name="Lucy", task="KOS-DEMO-001")
        self.put_report("KOS-DEMO-001", "DONE")
        before = self.board_text()
        self.enable(minutes=10, self_name="Sam")
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.board_text(), before,
                         "红线：身份不匹配绝不释放他人席位")
        self.assertIn("AUTO-RELEASE-SKIPPED", proc.stdout)
        self.assertIn("auto-released=0", proc.stdout)

    def test_red_line_multi_seat_only_self_released(self) -> None:
        # Lucy、Sam 双席位均 badge-late，本人=Lucy ⇒ 只交 Lucy，Sam 原样
        self.claim_board(name="Lucy", task="KOS-DEMO-001")
        self.claim_board(name="Sam", task="KOS-DEMO-002")
        self.put_report("KOS-DEMO-001", "DONE")
        self.put_report("KOS-DEMO-002", "DONE")
        self.enable(minutes=10, self_name="Lucy")
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        text = self.board_text()
        lucy_released = any(
            "Lucy" in line and "空闲" in line and "auto-release=" in line
            for line in text.splitlines())
        sam_row = next(line for line in text.splitlines()
                       if line.startswith("| Sam "))
        self.assertTrue(lucy_released, "本人席位应被交回空闲并记 auto-release=")
        self.assertIn("工作中", sam_row)
        self.assertIn("claim=", sam_row)
        self.assertIn("auto-released=1", proc.stdout)

    # --- 核心行为：本人身份 + ≥N 分钟 ⇒ 走看板状态机交牌 ---

    def test_self_release_via_board_state_machine(self) -> None:
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)  # 90 分钟
        self.enable(minutes=60, self_name="Lucy")
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        row = next(line for line in self.board_text().splitlines()
                   if line.startswith("| Lucy "))
        cells = [c.strip() for c in row.strip().strip("|").split("|")]
        self.assertEqual(cells[1], "空闲", "牌子应翻回空闲（看板状态机 set idle）")
        self.assertEqual(cells[2], "KOS-DEMO-001")
        self.assertIn("auto-release=", cells[4])
        self.assertNotIn("claim=", cells[4], "释放后不得残留 claim= 凭证")
        self.assertIn("done=", cells[4])
        self.assertIn("AUTO-RELEASED", proc.stdout)
        self.assertIn("auto-released=1", proc.stdout)

    def test_below_threshold_no_release_nudge_only(self) -> None:
        # 持牌 10 分钟 < N=60 ⇒ 不释放，只催办（升级顺序不变）
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=600.0)
        self.enable(minutes=60, self_name="Lucy")
        before = self.board_text()
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.board_text(), before)
        self.assertIn("牌子未释放，请收尾交牌", proc.stdout)
        self.assertIn("auto-released=0", proc.stdout)

    def test_default_scan_pass_prints_release_event(self) -> None:
        # 默认 status pass 也要打印 AUTO-RELEASED 事件行
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        self.enable(minutes=60, self_name="Lucy")
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("AUTO-RELEASED", proc.stdout)
        self.assertIn("Lucy", proc.stdout)
        row = next(line for line in self.board_text().splitlines()
                   if line.startswith("| Lucy "))
        self.assertIn("空闲", row)

    def test_feature_off_is_current_behavior_zero_writes(self) -> None:
        # 0/off = 现状：即使本人身份声明了、阈值也超了，也绝不释放、零写入
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        os.environ["KOS_AUTO_RELEASE_SELF"] = "Lucy"
        before = self.work_tree()
        for args in (("badge",), ("badge", "--json"), ()):
            proc = self.run_poll(*args)
            self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.work_tree(), before,
                         "off 语义 = 现状只读提醒，零文件写入")
        self.assertNotIn("auto-release=", self.board_text())

    def test_invalid_minutes_value_fails_closed(self) -> None:
        # 非法分钟数（非正整数）⇒ 按关闭处理（fail-closed），绝不释放
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        os.environ["KOS_AUTO_RELEASE_MINUTES"] = "abc"
        os.environ["KOS_AUTO_RELEASE_SELF"] = "Lucy"
        before = self.board_text()
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.board_text(), before)

    def test_negative_minutes_value_fails_closed(self) -> None:
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        os.environ["KOS_AUTO_RELEASE_MINUTES"] = "-5"
        os.environ["KOS_AUTO_RELEASE_SELF"] = "Lucy"
        before = self.board_text()
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.board_text(), before)

    # --- 升级顺序保持：<30 催办 / ≥30 BADGE-LATE 告警 / ≥N 释放 ---

    def test_escalation_order_between_30_and_n_no_release(self) -> None:
        # 35 分钟：已进告警通道（≥30），但 < N=60 ⇒ 只告警不释放
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=35 * 60)
        self.enable(minutes=60, self_name="Lucy")
        data = self.unacked_json()
        self.assertEqual(
            len([e for e in data["unacked"] if e.get("status") == "BADGE-LATE"]),
            1, "≥30 分钟仍要走 BADGE-LATE 告警通道")
        row = next(line for line in self.board_text().splitlines()
                   if line.startswith("| Lucy "))
        self.assertIn("工作中", row, "低于 N 分钟绝不释放")

    def test_alert_channel_still_read_only_with_feature_on(self) -> None:
        # --unacked 永远只读（告警通道不做动作）
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        self.enable(minutes=10, self_name="Lucy")
        before = self.work_tree()
        proc = self.run_poll("--unacked", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.work_tree(), before,
                         "--unacked 通道必须保持只读")

    # --- 安全栏：无终态报告 / 检测后状态漂移 ⇒ skip + flag，绝不触碰 ---

    def test_no_terminal_report_never_released(self) -> None:
        # 任务无终态报告（IN-PROGRESS）⇒ 根本不构成 badge-late ⇒ 绝不释放
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "IN-PROGRESS", age_s=5400.0)
        self.enable(minutes=10, self_name="Lucy")
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("工作中", self.board_text())
        self.assertNotIn("AUTO-RELEASED", proc.stdout)

    def test_task_changed_after_detection_skips_with_flag(self) -> None:
        # TOCTOU：检测后工人已开新任务（行任务号变了）⇒ skip + flag，绝不触碰
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        self.enable(minutes=10, self_name="Lucy")
        module = self.load_module("kos_pm_poll_auto_task_changed")
        findings = module.scan_badge_late()
        self.assertEqual(len(findings), 1)
        # 模拟检测与释放之间工人 claim 了新任务
        claim_dt = time.strftime("%Y-%m-%d %H:%M")
        lines = self.board_text().splitlines()
        lines[-1] = board_row("Lucy", "工作中", "KOS-DEMO-NEW", claim_dt,
                              f"claim={claim_dt}")
        self.board.write_text("\n".join(lines) + "\n", encoding="utf-8")
        events = module.run_auto_release(findings)
        self.assertEqual(len([e for e in events if e["action"] == "released"]),
                         0, "任务号已变 ⇒ 绝不释放")
        self.assertTrue(any(e["action"] == "skipped" and e.get("reason")
                            for e in events), "skip 必须带 flag（reason）")
        row = next(line for line in self.board_text().splitlines()
                   if line.startswith("| Lucy "))
        self.assertIn("KOS-DEMO-NEW", row)
        self.assertIn("工作中", row)
        self.assertNotIn("auto-release=", row,
                         "已开新任务的席位绝不被写入 auto-release=")

    def test_badge_released_between_detection_and_release_skips(self) -> None:
        # TOCTOU：检测后牌子已被本人正常交回（非工作中）⇒ skip，不重复动作
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        self.enable(minutes=10, self_name="Lucy")
        module = self.load_module("kos_pm_poll_auto_released")
        findings = module.scan_badge_late()
        self.assertEqual(len(findings), 1)
        now_dt = time.strftime("%Y-%m-%d %H:%M")
        lines = self.board_text().splitlines()
        lines[-1] = board_row("Lucy", "空闲", "KOS-DEMO-001", now_dt)
        self.board.write_text("\n".join(lines) + "\n", encoding="utf-8")
        events = module.run_auto_release(findings)
        self.assertFalse([e for e in events if e["action"] == "released"])
        self.assertTrue(all(e["action"] == "skipped" for e in events))

    def test_report_missing_at_release_time_skips(self) -> None:
        # 释放前复查：终态报告被移走 ⇒ skip，绝不释放（安全栏）
        self.claim_board(claimed_since_s=7200.0)
        rep = self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        self.enable(minutes=10, self_name="Lucy")
        module = self.load_module("kos_pm_poll_auto_missing")
        findings = module.scan_badge_late()
        self.assertEqual(len(findings), 1)
        rep.unlink()
        events = module.run_auto_release(findings)
        self.assertFalse([e for e in events if e["action"] == "released"])
        self.assertTrue(any(e["action"] == "skipped" for e in events))
        self.assertIn("工作中", self.board_text())

    # --- 输出契约：badge 计数 / JSON / 台账零触碰 ---

    def test_badge_json_counts_auto_released_and_skipped(self) -> None:
        self.claim_board(name="Lucy", task="KOS-DEMO-001")
        self.claim_board(name="Sam", task="KOS-DEMO-002")
        self.put_report("KOS-DEMO-001", "DONE")
        self.put_report("KOS-DEMO-002", "DONE")
        self.enable(minutes=10, self_name="Lucy")
        data = self.run_badge_json()
        self.assertEqual(data["auto_released"], 1)
        self.assertEqual(data["auto_skipped"], 1)

    def test_release_leaves_report_ack_untouched(self) -> None:
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        self.enable(minutes=10, self_name="Lucy")
        before = self.work_tree_hashes()
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse((self.home / "REPORT_ACK.json").exists(),
                         "REPORT_ACK.json 必须零触碰")
        changed = {rel for rel, sha in self.work_tree_hashes().items()
                   if before.get(rel) != sha}
        added = set(self.work_tree_hashes()) - set(before)
        self.assertEqual(changed | added, {"KOS-ROLES-001/BOARD.md"},
                         "释放只允许改 BOARD.md")

    def test_utc_timestamp_recorded_in_remark(self) -> None:
        self.claim_board(claimed_since_s=7200.0)
        self.put_report("KOS-DEMO-001", "DONE", age_s=5400.0)
        self.enable(minutes=10, self_name="Lucy")
        proc = self.run_poll("badge")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        import re
        m = re.search(r"auto-release=(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)",
                      self.board_text())
        self.assertIsNotNone(m, "备注列应记录 auto-release=UTC（…Z 格式）")


if __name__ == "__main__":
    unittest.main()
