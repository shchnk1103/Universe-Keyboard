"""KOS-SUGGEST-AUTOREG-001: 员工返报告后自动、幂等地登记「观察与改进意见」。

契约（红测先行，全部先跑红再实现）：
  1. 空意见段 / 缺意见段 ⇒ 零登记、零写盘（SUGGESTIONS.json 不被创建）。
  2. 只有空意见哨兵（`没有更多。` / `None` / `No blocking findings.`）⇒ 零登记。
  3. 两条真意见 ⇒ 两个主题，各带一条 source `[task, 报告 sha8, 原文, 日期]`，
     status=open、layer=KOS 流程、不自动挂接、不改 priority。
  4. 同一份报告重复登记（含 ack 的 ACK-NOOP 与 `--reack`）⇒ 不增 count、
     不重复 source、SUGGESTIONS.json 字节一致。
  5. 无法归一化的条目 ⇒ 显式 `SUGGEST-UNPARSED` 行（含原文与原因），登记路径
     退出码仍为 0，绝不静默丢弃；只读的 `verify-report` 则按包内契约退出 1。

全部用例把 KOS_HOME / KOS_PM_POLL_WORK_DIR 指向临时沙箱，绝不触碰线上工作区的
SUGGESTIONS.json。
"""
from __future__ import annotations

import hashlib
import importlib.util
import itertools
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
SUGGEST = KOS / "kos_suggest.py"
PM_POLL = KOS / "kos-pm-poll.py"
PY = sys.executable

_MOD_SEQ = itertools.count()

CLEAN_TAIL = (
    "已交牌\n"
    "NEXT-HANDOFF: next_role=Jack（PM） ; packet_type=none ; "
    "input=KOS-SUGGEST-AUTOREG-001/instructions/code-r1.md+" + "0" * 64 + "\n"
)

REAL_ITEMS = (
    "- ack 之后的意见登记仍靠人记，报告与意见账脱节。\n"
    "- pm-poll 批量销账没有意见登记路径。\n"
)
SENTINEL_ITEMS = "- 没有更多。\n- None\n- No blocking findings.\n"
UNPARSED_ITEM = "- ...\n"


def report_body(section_items: str = "", with_section: bool = True,
                with_real_items: bool = True) -> str:
    """A terminal-state report; the 观察与改进意见 section is configurable."""
    out = ["DONE\n树莓（Executor（代码））\n\n## 结论\n\n正文。\n\n"]
    if with_section:
        out.append("## 观察与改进意见\n\n")
        out.append(section_items if with_real_items else "")
        out.append("\n## 交付\n\n" + CLEAN_TAIL)
    else:
        out.append("## 交付\n\n" + CLEAN_TAIL)
    return "".join(out)


def sha8(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()[:8]


def load_suggest(home: Path):
    """Import a fresh kos_suggest bound to *home* (data root overridden after load).

    The module computes ROOT/DATA at import time; overriding the module globals
    after exec keeps every function pointed at the scratch sandbox without
    mutating this process's environment.
    """
    spec = importlib.util.spec_from_file_location(
        f"_kos_suggest_autoreg_ut_{next(_MOD_SEQ)}", SUGGEST)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.ROOT = str(home)
    module.DATA = os.path.join(str(home), "SUGGESTIONS.json")
    module.LEDGER = os.path.join(str(home), "PM-LOG", "suggestions-ledger.md")
    module.QUEUE = os.path.join(str(home), "QUEUE.json")
    module.REGISTER = os.path.join(str(home), "KOS-IMPROVEMENT-REGISTER.md")
    return module


class SandboxCase(unittest.TestCase):
    """Temporary KOS_HOME sandbox; the real ledger is never touched."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-suggest-autoreg-001-")
        self.home = Path(self._tmp.name) / "kos-home"
        (self.home / "PM-LOG").mkdir(parents=True)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    # --- helpers ---

    def suggestions_file(self) -> Path:
        return self.home / "SUGGESTIONS.json"

    def write_report(self, task: str, body: str, name: str = "code-r1.md") -> Path:
        d = self.home / task / "reports"
        d.mkdir(parents=True, exist_ok=True)
        p = d / name
        p.write_text(body, encoding="utf-8")
        return p

    def read_db(self) -> dict:
        return json.loads(self.suggestions_file().read_text(encoding="utf-8"))

    def run_suggest(self, *args: str) -> subprocess.CompletedProcess:
        env = {**os.environ, "KOS_HOME": str(self.home),
               "PYTHONDONTWRITEBYTECODE": "1"}
        return subprocess.run([PY, "-B", str(SUGGEST), *args], env=env,
                              capture_output=True, text=True, timeout=120)

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        env = {**os.environ, "KOS_HOME": str(self.home),
               "KOS_PM_POLL_WORK_DIR": str(self.home),
               "PYTHONDONTWRITEBYTECODE": "1"}
        return subprocess.run([PY, "-B", str(PM_POLL), *args], env=env,
                              capture_output=True, text=True, timeout=180)


class EmptyOrSentinelSectionTests(SandboxCase):
    """用例 1 + 2：空意见段与纯哨兵段都不得造出建议。"""

    def test_empty_section_registers_nothing_and_writes_nothing(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T1", report_body(with_real_items=False))
        res = mod.register_report(str(report), "T1")
        self.assertEqual(res["registered"], [])
        self.assertEqual(res["unparsed"], [])
        self.assertFalse(self.suggestions_file().exists(),
                         "空意见段不得写 SUGGESTIONS.json")

    def test_missing_section_registers_nothing(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T2", report_body(with_section=False))
        res = mod.register_report(str(report), "T2")
        self.assertFalse(res["section"], "报告没有观察段时应报告 section=False")
        self.assertEqual(res["registered"], [])
        self.assertFalse(self.suggestions_file().exists(),
                         "缺意见段不得写 SUGGESTIONS.json")

    def test_sentinel_only_section_registers_nothing(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T3", report_body(SENTINEL_ITEMS))
        res = mod.register_report(str(report), "T3")
        self.assertEqual(res["registered"], [],
                         "只有空意见哨兵时不得登记任何建议")
        self.assertFalse(self.suggestions_file().exists(),
                         "哨兵段不得写 SUGGESTIONS.json")


class TwoRealItemsTests(SandboxCase):
    """用例 3：两条真意见 ⇒ 两个主题，source = [task, 报告 sha8, 原文, 日期]。"""

    def test_two_real_items_register_two_topics(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T4", report_body(REAL_ITEMS))
        res = mod.register_report(str(report), "T4")
        self.assertEqual(len(res["registered"]), 2, res)
        db = self.read_db()
        self.assertEqual(len(db["topics"]), 2)
        rsha = sha8(report)
        for topic, text in res["registered"]:
            t = db["topics"][topic]
            self.assertEqual(t["count"], 1)
            self.assertEqual(t["status"], "open")
            self.assertEqual(t["layer"], "KOS 流程")
            self.assertEqual(t["link"], "", "自动登记不得自动挂接")
            self.assertEqual(t["priority"], "P2", "自动登记不得改 priority")
            self.assertEqual(len(t["sources"]), 1)
            src = t["sources"][0]
            self.assertEqual(src[0], "T4")
            self.assertEqual(src[1], rsha)
            self.assertEqual(src[2], text)
            self.assertEqual(len(src), 4, "source 必须带日期字段")

    def test_topic_key_is_deterministic_auto_hash(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T5", report_body(REAL_ITEMS))
        res = mod.register_report(str(report), "T5")
        db = self.read_db()
        for topic, text in res["registered"]:
            expected = "auto-" + hashlib.sha256(
                mod.normalize(text).encode("utf-8")).hexdigest()[:8]
            self.assertEqual(topic, expected)
            self.assertIn(topic, db["topics"])

    def test_existing_topic_is_reused_by_normalized_text(self) -> None:
        """已存在主题的原文归一化后相同 ⇒ 复用同一 topic key，不建新主题。"""
        mod = load_suggest(self.home)
        db = {"topics": {"manual-topic": {
            "count": 1, "status": "open", "link": "", "layer": "KOS 流程",
            "priority": "P1", "first": mod.TODAY,
            "sources": [["OLD-TASK", "deadbeef", "ack 之后的意见登记仍靠人记，报告与意见账脱节。",
                         mod.TODAY]]}}}
        report = self.write_report("T6", report_body(REAL_ITEMS))
        res = mod.register_report(str(report), "T6", db=db)
        self.assertIn("manual-topic", [topic for topic, _ in res["registered"]])
        self.assertEqual(db["topics"]["manual-topic"]["priority"], "P1",
                         "复用主题不得改 priority")


class IdempotencyTests(SandboxCase):
    """用例 4：重复登记不增 count、不重复 source、文件字节一致。"""

    def test_repeat_registration_is_byte_identical(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T7", report_body(REAL_ITEMS))
        first = mod.register_report(str(report), "T7")
        self.assertEqual(len(first["registered"]), 2)
        before = self.suggestions_file().read_bytes()
        db_before = json.loads(before.decode("utf-8"))

        again = load_suggest(self.home).register_report(str(report), "T7")
        self.assertEqual(again["registered"], [])
        self.assertEqual(len(again["duplicate"]), 2)
        self.assertEqual(self.suggestions_file().read_bytes(), before,
                         "重复登记必须让 SUGGESTIONS.json 字节一致")
        db_after = self.read_db()
        for topic, t in db_after["topics"].items():
            self.assertEqual(t["count"], db_before["topics"][topic]["count"])
            self.assertEqual(len(t["sources"]),
                             len(db_before["topics"][topic]["sources"]))

    def test_repeat_with_different_task_arg_adds_no_source(self) -> None:
        """幂等键里的 task 换写法也不得造成重复 source（同报告同原文）。"""
        mod = load_suggest(self.home)
        report = self.write_report("T8", report_body(REAL_ITEMS))
        mod.register_report(str(report), "T8")
        before = self.suggestions_file().read_bytes()
        load_suggest(self.home).register_report(str(report), "T8-OTHER-SPELLING")
        self.assertEqual(self.suggestions_file().read_bytes(), before)


class UnparsedItemTests(SandboxCase):
    """用例 5：无法归一化的条目必须显式报出，绝不静默丢弃。"""

    def test_unparsed_item_is_reported_not_dropped(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T9", report_body(REAL_ITEMS + UNPARSED_ITEM))
        res = mod.register_report(str(report), "T9")
        self.assertEqual(len(res["registered"]), 2, "两条真意见仍须登记")
        self.assertEqual(len(res["unparsed"]), 1, "无法解析项必须出现在结果里")
        self.assertIn("...", res["unparsed"][0])

    def test_register_report_never_raises_on_unparsed(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("T10", report_body(UNPARSED_ITEM + "\n"))
        res = mod.register_report(str(report), "T10")  # 不得抛异常
        self.assertEqual(res["registered"], [])
        self.assertEqual(len(res["unparsed"]), 1)


class VerifyReportCliTests(SandboxCase):
    """只读命令 verify-report：逐条 registered/missing/unparsed，缺项退出 1。"""

    def test_missing_items_exit_1(self) -> None:
        report = self.write_report("V1", report_body(REAL_ITEMS))
        proc = self.run_suggest("verify-report", str(report))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("SUGGEST-MISSING", proc.stdout)
        self.assertFalse(self.suggestions_file().exists(),
                         "verify-report 必须只读，不得写盘")

    def test_all_registered_exit_0(self) -> None:
        mod = load_suggest(self.home)
        report = self.write_report("V2", report_body(REAL_ITEMS))
        mod.register_report(str(report), "V2")
        before = self.suggestions_file().read_bytes()
        proc = self.run_suggest("verify-report", str(report))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(proc.stdout.count("SUGGEST-REGISTERED"), 2)
        self.assertNotIn("SUGGEST-MISSING", proc.stdout)
        self.assertEqual(self.suggestions_file().read_bytes(), before,
                         "verify-report 不得改写 SUGGESTIONS.json")

    def test_unparsed_item_exits_1_and_names_reason(self) -> None:
        report = self.write_report("V3", report_body(UNPARSED_ITEM))
        proc = self.run_suggest("verify-report", str(report))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("SUGGEST-UNPARSED", proc.stdout)
        self.assertIn("reason=", proc.stdout)

    def test_empty_section_exit_0_with_no_writes(self) -> None:
        report = self.write_report("V4", report_body(with_real_items=False))
        proc = self.run_suggest("verify-report", str(report))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertFalse(self.suggestions_file().exists())


class AckAutoregTests(SandboxCase):
    """kos-pm-poll.py ack 成功后自动登记（默认开、--no-suggest 关、--all 逐份）。"""

    def test_ack_registers_suggestions_by_default(self) -> None:
        report = self.write_report("A1", report_body(REAL_ITEMS))
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("SUGGEST-AUTOREG", proc.stdout)
        db = self.read_db()
        self.assertEqual(len(db["topics"]), 2)
        self.assertTrue((self.home / "REPORT_ACK.json").is_file(),
                        "冻结记录必须照旧写入")

    def test_no_suggest_disables_registration(self) -> None:
        report = self.write_report("A2", report_body(REAL_ITEMS))
        proc = self.run_poll("ack", str(report), "--no-lint-gate", "--no-suggest")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACKED", proc.stdout)
        self.assertNotIn("SUGGEST-AUTOREG", proc.stdout)
        self.assertFalse(self.suggestions_file().exists(),
                         "--no-suggest 时不得写 SUGGESTIONS.json")

    def test_ack_all_registers_each_report(self) -> None:
        r1 = self.write_report("B1", report_body(REAL_ITEMS))
        r2 = self.write_report("B2", report_body("- 另一份报告的意见。\n"))
        proc = self.run_poll("ack", "--all")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACK_ALL count=2", proc.stdout)
        self.assertIn("SUGGEST-AUTOREG", proc.stdout)
        db = self.read_db()
        self.assertEqual(len(db["topics"]), 3, db["topics"].keys())
        texts = {s[2] for t in db["topics"].values() for s in t["sources"]}
        self.assertIn("另一份报告的意见。", texts)
        self.assertIn("ack 之后的意见登记仍靠人记，报告与意见账脱节。", texts)

    def test_reack_and_noop_do_not_duplicate_or_rewrite(self) -> None:
        report = self.write_report("A3", report_body(REAL_ITEMS))
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        before = self.suggestions_file().read_bytes()
        # 第二次普通 ack ⇒ ACK-NOOP，自动登记全部命中幂等键。
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ACK-NOOP", proc.stdout)
        self.assertEqual(self.suggestions_file().read_bytes(), before)
        # --reack（无漂移 ⇒ 同样走 NOOP）⇒ 依旧零改写。
        proc = self.run_poll("ack", str(report), "--no-lint-gate", "--reack")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.suggestions_file().read_bytes(), before)

    def test_genuine_reack_does_not_grow_count(self) -> None:
        report = self.write_report("A4", report_body(REAL_ITEMS))
        self.assertEqual(self.run_poll("ack", str(report), "--no-lint-gate").returncode, 0)
        counts = {k: t["count"] for k, t in self.read_db()["topics"].items()}
        # 报告在 ack 后被改动（真漂移），--reack 重冻结；同一任务同一原文不得加倍计数。
        report.write_text(report_body(REAL_ITEMS) + "\n补充一行。\n", encoding="utf-8")
        proc = self.run_poll("ack", str(report), "--reack")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("REACKED", proc.stdout)
        after = {k: t["count"] for k, t in self.read_db()["topics"].items()}
        self.assertEqual(after, counts, "同任务同一句不得虚增 count")

    def test_lint_gate_refusal_registers_nothing(self) -> None:
        """既有 lint 门禁行为不变：被拦下的 ack 不得触发登记。"""
        dirty = ("DONE\n树莓（Executor（代码））\n\n## 结论\n\n正文，无交牌行。\n\n"
                 "## 观察与改进意见\n\n- 这条不该被登记。\n")
        report = self.write_report("A5", dirty)
        proc = self.run_poll("ack", str(report))
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("LINT-GATE:", proc.stderr)
        self.assertFalse(self.suggestions_file().exists(),
                         "门禁拒绝时不得登记、不得写盘")

    def test_registration_failure_is_visible_and_never_blocks_ack(self) -> None:
        self.suggestions_file().write_text("{not json", encoding="utf-8")
        report = self.write_report("A6", report_body(REAL_ITEMS))
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, "自动登记失败不得改变 ack 退出码")
        self.assertIn("ACKED", proc.stdout)
        self.assertIn("SUGGEST-AUTOREG-SKIPPED", proc.stdout + proc.stderr,
                      "失败必须可见，绝不静默")
        self.assertEqual(self.suggestions_file().read_text(encoding="utf-8"),
                         "{not json", "失败时不得改写既有文件")
        book = json.loads((self.home / "REPORT_ACK.json").read_text(encoding="utf-8"))
        rel = "A6/reports/code-r1.md"
        self.assertEqual(book["acked"][rel]["sha256"], hashlib.sha256(
            report.read_bytes()).hexdigest(), "冻结哈希不受登记影响")

    def test_unparsed_item_exits_0_on_ack(self) -> None:
        report = self.write_report("A7", report_body(REAL_ITEMS + UNPARSED_ITEM))
        proc = self.run_poll("ack", str(report), "--no-lint-gate")
        self.assertEqual(proc.returncode, 0, "无法解析项不得让 ack 失败")
        self.assertIn("SUGGEST-UNPARSED", proc.stdout)
        self.assertIn("reason=", proc.stdout)
        self.assertEqual(len(self.read_db()["topics"]), 2)


if __name__ == "__main__":
    unittest.main()
