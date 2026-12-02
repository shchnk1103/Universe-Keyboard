"""KOS-TASK-STATE-VIEW-001：kos-state.py 派生状态判定表 + kos-block.sh fail-closed。

覆盖：
  * 四态（DONE / RUNNING / WAITING / STALE）与 WAITING 的 W1..W6 子原因；
  * 设计第 4/6 节的「假 RUNNING」（报告已终态、pane 还亮着）压成 WAITING；
  * 矛盾输入不报错、照判定表出态且 confidence=low；
  * 只读契约：跑完前后文件内容与 mtime 完全一致；
  * kos-block.sh：带派发参数却没给 --task-dir 必须 fail-closed，老用法不受影响。

所有外部命令（alma / gh / git）都走临时目录与 stub，不碰真实 KOS 家目录。
"""
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import _kos_pm_next_fixture

ROOT = Path(__file__).resolve().parents[3]
KOS = ROOT / "scripts" / "kos"
STATE = KOS / "kos-state.py"
BLOCK = KOS / "kos-block.sh"

# 与 kos_current.py / kos-state.py 同一个 CURRENT 文件名
CURRENT_NAME = "CURRENT.json"
STOPPED_TEXT = "STOPPED: dispatch requires --task-dir (<任务目录>)；否则 CURRENT 不会被写"


def _now_iso():
    import datetime
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


class StateViewTestBase(unittest.TestCase):
    """临时 KOS 家目录 + 假 git 仓库 + alma/gh stub。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        self.home = self.base / "kos-home"
        self.home.mkdir()
        self.repo = self.base / "repo"
        self.repo.mkdir()
        self.bin = self.base / "bin"
        self.bin.mkdir()
        self.chats_file = self.base / "chats.txt"
        self.chats_file.write_text("", encoding="utf-8")
        self.prs_file = self.base / "prs.json"
        self.prs_file.write_text("[]", encoding="utf-8")
        self._write_stub("alma", f'cat "{self.chats_file}"')
        self._write_stub("gh", f'cat "{self.prs_file}"')
        self._git("init", "-q")
        self._git("config", "user.email", "t@example.com")
        self._git("config", "user.name", "t")
        (self.repo / "f.txt").write_text("x\n", encoding="utf-8")
        self._git("add", "f.txt")
        self._git("commit", "-qm", "init")

    def tearDown(self):
        self.tmp.cleanup()

    # ------------------------------------------------------------ 夹具

    def _write_stub(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + body + "\n", encoding="utf-8")
        path.chmod(0o755)

    def _git(self, *args):
        return subprocess.run(["git", "-C", str(self.repo), *args],
                              capture_output=True, text=True)

    def task_dir(self, task_id):
        d = self.home / task_id
        d.mkdir(parents=True, exist_ok=True)
        return d

    def write_current(self, task_id, **fields):
        entry = {"schema": 3, "task_id": task_id, "state": "READY_TO_DISPATCH",
                 "revision": 1, "updated_at": _now_iso()}
        entry.update(fields)
        (self.task_dir(task_id) / CURRENT_NAME).write_text(
            json.dumps(entry), encoding="utf-8")
        return entry

    def write_report(self, task_id, body="DONE\n"):
        reports = self.task_dir(task_id) / "reports"
        reports.mkdir(exist_ok=True)
        path = reports / "code-r1.md"
        path.write_text(body, encoding="utf-8")
        return path

    def write_board(self, rows):
        roles = self.home / "KOS-ROLES-001"
        roles.mkdir(exist_ok=True)
        lines = ["| 名字 | 牌子 | 任务 | 更新时间 | 备注 |", "|---|---|---|---|---|"]
        for row in rows:
            lines.append("| " + " | ".join(row) + " |")
        (roles / "BOARD.md").write_text("\n".join(lines) + "\n", encoding="utf-8")

    def set_chats(self, *lines):
        self.chats_file.write_text("\n".join(lines) + "\n", encoding="utf-8")

    def set_prs(self, prs):
        self.prs_file.write_text(json.dumps(prs), encoding="utf-8")

    def branch(self, name):
        self._git("branch", name)

    # ------------------------------------------------------------ 运行

    def run_state(self, *args, repo=None):
        env = os.environ.copy()
        env["PATH"] = str(self.bin) + os.pathsep + env.get("PATH", "")
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        return subprocess.run(
            ["python3", "-I", "-B", str(STATE), *args,
             "--home", str(self.home), "--repo", str(repo or self.repo)],
            capture_output=True, text=True, env=env, timeout=120)

    def derive(self, task_id):
        """跑一次 --json，返回 (derived dict, 解析后的 entry)。"""
        r = self.run_state(task_id, "--json")
        self.assertEqual(r.returncode, 0, r.stderr)
        entry = json.loads(r.stdout)
        return entry["derived"], entry


class DecisionTableTests(StateViewTestBase):
    # ------------------------------------------------------------ DONE

    def test_done_by_completed_with_matching_report_hash(self):
        task = "KOS-STATE-DONE-HASH-001"
        report = self.write_report(task)
        sha = hashlib.sha256(report.read_bytes()).hexdigest()
        self.write_current(task, state="COMPLETED", report_path=str(report),
                           report_sha256=sha)
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("DONE", "completed+hash"))

    def test_completed_with_mismatched_hash_is_not_done(self):
        task = "KOS-STATE-DONE-MISMATCH-001"
        report = self.write_report(task)
        self.write_current(task, state="COMPLETED", report_path=str(report),
                           report_sha256="0" * 64)
        derived, _ = self.derive(task)
        # 哈希对不上 → 不能凭 CURRENT 判 DONE；退回 STALE 并压低置信度
        self.assertNotEqual(derived["state"], "DONE")
        self.assertEqual(derived["confidence"], "low")

    def test_done_by_merged_pr(self):
        task = "KOS-STATE-DONE-MERGED-001"
        self.branch("feat/" + task.lower())
        self.set_prs([{"number": 9, "state": "MERGED", "mergeable": "UNKNOWN",
                       "headRefName": "feat/" + task.lower(), "url": "u",
                       "statusCheckRollup": []}])
        derived, entry = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("DONE", "merged"))
        self.assertEqual(entry["gate"]["kind"], "MERGED")

    def test_done_by_success_report_without_gate(self):
        task = "KOS-STATE-DONE-REPORT-001"
        self.write_report(task, "DONE\nNEXT-HANDOFF: next_role=PM ; packet_type=none ; input=x\n")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("DONE", "report-terminal"))

    # ------------------------------------------------------------ RUNNING

    def test_running_on_claim_plus_recent_activity(self):
        task = "KOS-STATE-RUNNING-001"
        self.write_current(task, state="CLAIMED", claimed_by="Ivy")
        self.write_report(task, "PARTIAL\n")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("RUNNING", "claim+mtime"))

    def test_running_on_board_claim_plus_working_pane(self):
        task = "KOS-STATE-RUNNING-PANE-001"
        self.write_board([["Ivy", "工作中", task, _now_iso(), "claim=2099-01-01 00:00"]])
        self.set_chats("  workspace bad-row", f"    hc:t7     claude working     {task} 在做")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("RUNNING", "claim+pane"))

    # ------------------------------------------------------------ WAITING

    def _green_pr(self, task, number=11):
        self.branch("feat/" + task.lower())
        self.set_prs([{"number": number, "state": "OPEN", "mergeable": "MERGEABLE",
                       "headRefName": "feat/" + task.lower(), "url": "u",
                       "statusCheckRollup": [
                           {"__typename": "CheckRun", "status": "COMPLETED", "conclusion": "SUCCESS"}]}])

    def test_waiting_merge_on_green_pr(self):
        task = "KOS-STATE-WAIT-MERGE-001"
        self._green_pr(task)
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "merge"))

    def test_waiting_ci_on_red_pr(self):
        task = "KOS-STATE-WAIT-RED-001"
        self.branch("feat/" + task.lower())
        self.set_prs([{"number": 12, "state": "OPEN", "mergeable": "MERGEABLE",
                       "headRefName": "feat/" + task.lower(), "url": "u",
                       "statusCheckRollup": [
                           {"__typename": "CheckRun", "status": "COMPLETED", "conclusion": "FAILURE"}]}])
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "ci"))
        self.assertEqual(derived["confidence"], "low")  # 没有 CURRENT

    def test_waiting_ci_on_running_pr(self):
        task = "KOS-STATE-WAIT-RUNNING-001"
        self.branch("feat/" + task.lower())
        self.set_prs([{"number": 13, "state": "OPEN", "mergeable": "UNKNOWN",
                       "headRefName": "feat/" + task.lower(), "url": "u",
                       "statusCheckRollup": [
                           {"__typename": "CheckRun", "status": "IN_PROGRESS", "conclusion": ""}]}])
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "ci"))

    def test_quality_review_packet_is_next_stage_not_done(self):
        task = "KOS-STATE-WAIT-NEXT-STAGE-001"
        self.write_report(task, "DONE\nNEXT-HANDOFF: next_role=Quality ; packet_type=quality-review ; input=x\n")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "next-stage"))

    def test_blocked_report_for_pm_is_human_wait(self):
        task = "KOS-STATE-WAIT-HUMAN-001"
        self.write_report(task, "BLOCKED\nNEXT-HANDOFF: next_role=PM ; packet_type=decision ; input=x\n")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "human"))

    # ------------------------------------------------------------ B-1 全角括号 PM 交接

    def test_full_width_pm_handoff_is_human_wait(self):
        """真实交接写 `next_role=Jack（PM）`（全角括号），旧正则读不出 → 假 STALE。"""
        task = "KOS-STATE-WAIT-HUMAN-FULLWIDTH-001"
        self.write_report(task, "STOPPED\nNEXT-HANDOFF: next_role=Jack（PM） ; packet_type=decision ; input=x\n")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "human"))

    def test_bare_full_width_pm_handoff_is_human_wait(self):
        task = "KOS-STATE-WAIT-HUMAN-BARE-001"
        self.write_report(task, "STOPPED\nNEXT-HANDOFF: next_role=（PM） ; packet_type=decision ; input=x\n")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "human"))

    def test_pm_handoff_ascii_and_full_width_agree(self):
        """表驱动：同一交接的 ASCII / 全角写法必须得到同一判定。"""
        for i, role in enumerate(["PM", "（PM）", "Jack(PM)", "Jack（PM）"]):
            with self.subTest(role=role):
                task = f"KOS-STATE-WAIT-HUMAN-CANON-{i:03d}"
                self.write_report(
                    task, f"STOPPED\nNEXT-HANDOFF: next_role={role} ; packet_type=decision ; input=x\n")
                derived, _ = self.derive(task)
                self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "human"))

    def test_handoff_to_someone_else_is_not_human_wait(self):
        """`交给 Ivy` 不是 PM 交接，不能被读成等 Human。"""
        task = "KOS-STATE-WAIT-HUMAN-NOT-001"
        self.write_report(task, "STOPPED\nNEXT-HANDOFF: next_role=交给 Ivy ; packet_type=fix ; input=x\n")
        derived, _ = self.derive(task)
        self.assertNotEqual(derived["reason"], "human")

    def test_fresh_ready_registration_is_dispatch_wait(self):
        task = "KOS-STATE-WAIT-DISPATCH-001"
        self.write_current(task, state="READY_TO_DISPATCH")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "dispatch"))

    # ------------------------------------------------------------ STALE

    def test_missing_current_is_stale_not_quiet_idle(self):
        task = "KOS-STATE-STALE-001"
        self.task_dir(task)
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("STALE", "no-current"))
        # 渲染文本里必须直说，而不是留白
        r = self.run_state(task)
        self.assertIn("DERIVED: STALE reason=no-current", r.stdout)
        self.assertIn("CURRENT: MISSING", r.stdout)

    def test_expired_ready_registration_is_stale(self):
        task = "KOS-STATE-STALE-EXPIRED-001"
        self.write_current(task, state="READY_TO_DISPATCH",
                           updated_at="2020-01-01T00:00:00+08:00")
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("STALE", "dispatch-expired"))

    # ------------------------------------------------------------ 交叉与矛盾

    def test_terminal_report_supersedes_a_pane_that_still_says_working(self):
        """设计第 4/6 节 hc:t2x：报告已 PASS，pane 还 working，真正的门是合并。"""
        task = "KOS-STATE-SUPERSEDE-001"
        self.write_board([["Ivy", "工作中", task, _now_iso(), "claim=2020-01-01 00:00"]])
        self.set_chats(f"    hc:t2x     claude working     {task} 收尾")
        self.write_report(task, "PASS\nNEXT-HANDOFF: next_role=Quality ; packet_type=quality-review ; input=x\n")
        self._green_pr(task)
        derived, _ = self.derive(task)
        self.assertEqual((derived["state"], derived["reason"]), ("WAITING", "merge"))

    def test_contradictory_board_report_pair_follows_table_with_low_confidence(self):
        """BOARD=工作中 + 报告 DONE(packet none) + 无 PR → 判定表给 DONE，但置信度低。"""
        task = "KOS-STATE-CONTRADICTION-001"
        self.write_board([["Ivy", "工作中", task, _now_iso(), "claim=2026-01-01 00:00"]])
        self.write_report(task, "DONE\nNEXT-HANDOFF: next_role=PM ; packet_type=none ; input=x\n")
        derived, entry = self.derive(task)
        self.assertEqual(derived["state"], "DONE")
        self.assertEqual(derived["confidence"], "low")
        self.assertTrue(any("board badge disagrees" in e for e in entry["evidence"]))

    # ------------------------------------------------------------ 只读

    def test_running_the_view_writes_nothing(self):
        """只读契约：前后文件集合、内容、mtime 全一致。"""
        task = "KOS-STATE-READONLY-001"
        self.write_current(task, state="CLAIMED", claimed_by="Ivy")
        self.write_report(task, "PARTIAL\n")
        self.write_board([["Ivy", "工作中", task, _now_iso(), "claim=2026-01-01 00:00"]])
        self._green_pr(task)

        def snapshot():
            out = {}
            for root, dirs, files in os.walk(self.home):
                for name in dirs:
                    out[os.path.join(root, name)] = "dir"
                for name in files:
                    p = os.path.join(root, name)
                    out[p] = (os.path.getmtime(p), Path(p).read_bytes())
            return out

        before = snapshot()
        r = self.run_state(task)
        self.assertEqual(r.returncode, 0, r.stderr)
        after = snapshot()
        self.assertEqual(before, after, "kos-state.py must not write anything")

    # ------------------------------------------------------------ 全量视图

    def test_all_and_stale_lists(self):
        done = "KOS-STATE-ALL-DONE-001"
        stale = "KOS-STATE-ALL-STALE-001"
        self.write_report(done, "DONE\nNEXT-HANDOFF: next_role=PM ; packet_type=none ; input=x\n")
        # 任务目录的标志是有 CURRENT 或 reports/；给空 reports/ 让全量视图能收录它
        (self.task_dir(stale) / "reports").mkdir()
        r = self.run_state("--all")
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = r.stdout.strip().splitlines()
        self.assertEqual(lines[0].split()[0], "TASK")
        self.assertTrue(any(done in l and " DONE " in l for l in lines[1:]))
        self.assertTrue(any(stale in l and " STALE " in l for l in lines[1:]))

        r = self.run_state("--stale")
        self.assertEqual(r.returncode, 0, r.stderr)
        body = [l for l in r.stdout.strip().splitlines()[1:] if l.strip()]
        self.assertTrue(body)
        self.assertTrue(all(" STALE " in l for l in body))
        self.assertTrue(any(stale in l for l in body))


class GateUnknownTests(StateViewTestBase):
    """B-2：外部命令失败 → 门禁 UNKNOWN，绝不落 DONE。"""

    SUCCESS_NO_GATE = "DONE\nNEXT-HANDOFF: next_role=PM ; packet_type=none ; input=x\n"

    def _success_task_with_branch(self, task):
        self.branch("feat/" + task.lower())
        return self.write_report(task, self.SUCCESS_NO_GATE)

    def test_gh_failure_does_not_fabricate_done(self):
        """同一份任务，只把 gh 桩改成失败 → 旧代码 DONE，新代码 STALE gate-unknown。"""
        task = "KOS-STATE-GATE-GH-FAIL-001"
        self._success_task_with_branch(task)
        self._write_stub("gh", 'echo "gh: could not connect" >&2; exit 1')
        derived, entry = self.derive(task)
        self.assertNotEqual(derived["state"], "DONE")
        self.assertEqual(entry["gate"]["kind"], "UNKNOWN")
        self.assertEqual((derived["state"], derived["reason"]), ("STALE", "gate-unknown"))
        self.assertTrue(any("gh unavailable" in e for e in entry["evidence"]))

    def test_git_failure_does_not_fabricate_done(self):
        """git 不可用（仓库目录不再是 git 仓库）→ 门禁未知，不是「没有分支」。"""
        task = "KOS-STATE-GATE-GIT-FAIL-001"
        self.write_report(task, self.SUCCESS_NO_GATE)
        shutil.rmtree(self.repo / ".git")
        derived, entry = self.derive(task)
        self.assertNotEqual(derived["state"], "DONE")
        self.assertEqual(entry["gate"]["kind"], "UNKNOWN")
        self.assertEqual((derived["state"], derived["reason"]), ("STALE", "gate-unknown"))
        self.assertTrue(any("git unavailable" in e for e in entry["evidence"]))

    def test_non_repo_path_does_not_fabricate_done(self):
        """--repo 指向非仓库 → 同样不能读成「没有 PR 门禁」。"""
        task = "KOS-STATE-GATE-NONREPO-001"
        self.write_report(task, self.SUCCESS_NO_GATE)
        r = self.run_state(task, "--json", repo=self.base / "not-a-repo")
        self.assertEqual(r.returncode, 0, r.stderr)
        entry = json.loads(r.stdout)
        derived = entry["derived"]
        self.assertNotEqual(derived["state"], "DONE")
        self.assertEqual(entry["gate"]["kind"], "UNKNOWN")
        self.assertEqual((derived["state"], derived["reason"]), ("STALE", "gate-unknown"))

    def test_genuinely_missing_branch_is_still_none(self):
        """对照组：git/gh 都正常、确实没有分支 → 门禁 NONE，DONE 规则 3 照常成立。"""
        task = "KOS-STATE-GATE-NONE-001"
        self.write_report(task, self.SUCCESS_NO_GATE)
        derived, entry = self.derive(task)
        self.assertEqual(entry["gate"]["kind"], "NONE")
        self.assertEqual((derived["state"], derived["reason"]), ("DONE", "report-terminal"))


class BlockFailClosedTests(unittest.TestCase):
    """kos-block.sh：派发形态必须带 --task-dir。"""

    def setUp(self):
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        pkg_dir = self.base / "Universe-Keyboard" / "TASK-A"
        pkg_dir.mkdir(parents=True)
        self.pkg = pkg_dir / "packet.md"
        self.pkg.write_text("packet\n", encoding="utf-8")
        self.n = 0

    def tearDown(self):
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)
        self.tmp.cleanup()

    def block(self, *extra):
        self.n += 1
        params = self.base / f"params-{self.n}.txt"
        block = self.base / f"block-{self.n}.txt"
        env = os.environ.copy()
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env.pop("KOS_BLOCK_FORCE", None)
        env.pop("KOS_Q_GATE", None)
        return subprocess.run(
            ["bash", str(BLOCK), "Cole", "step", str(self.pkg), str(params), str(block), *extra],
            capture_output=True, text=True, env=env, timeout=120), params, block

    def test_task_id_without_task_dir_fails_closed(self):
        r, params, block = self.block("--task-id", "TASK-A")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(STOPPED_TEXT, r.stderr)
        self.assertFalse(params.exists() or block.exists())

    def test_active_step_without_task_dir_fails_closed(self):
        r, params, block = self.block("--active-step", "step")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(STOPPED_TEXT, r.stderr)
        self.assertFalse(params.exists() or block.exists())

    def test_auth_path_without_task_dir_fails_closed(self):
        auth = self.base / "auth.md"
        auth.write_text("授权，直接执行\n", encoding="utf-8")
        r, params, block = self.block("--auth-path", str(auth))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(STOPPED_TEXT, r.stderr)
        self.assertFalse(params.exists() or block.exists())

    def test_plain_block_generation_still_works(self):
        r, params, block = self.block()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(block.read_text(encoding="utf-8").splitlines()[0], "任务：TASK-A")

    def test_dispatch_with_task_dir_registers_current(self):
        task_dir = self.base / "tasks" / "TASK-A"
        task_dir.mkdir(parents=True)
        auth = task_dir / "auth.md"
        auth.write_text("授权，直接执行\n", encoding="utf-8")
        r, params, block = self.block(
            "--task-id", "TASK-A", "--task-dir", str(task_dir),
            "--active-step", "step", "--role", "Cole", "--auth-path", str(auth), "--updated-by", "test")
        self.assertEqual(r.returncode, 0, r.stderr)
        entry = json.loads((task_dir / CURRENT_NAME).read_text(encoding="utf-8"))
        self.assertEqual(entry["state"], "READY_TO_DISPATCH")
        self.assertEqual(entry["task_id"], "TASK-A")


if __name__ == "__main__":
    unittest.main()
