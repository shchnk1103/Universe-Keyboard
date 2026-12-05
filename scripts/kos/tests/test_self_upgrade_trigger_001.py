"""KOS-SELF-UPGRADE-TRIGGER-001: 英文 Observations/Findings 识别 + 早期升级提醒。

Human 2026-12-05 21:32：「自我升级机制应该更早地提醒我们去进行优化」。

契约（红测先行）：
- `kos_suggest.py pending <report>` 识别英文 `## Observations`（含 `(non-blocking)`
  子项）与 `## Findings`，不再漏检为 `MISSING_SECTION`；`Findings` 里只有
  `None` / `No blocking findings.` 这类空内容时仍按无意见处理（exit 0）；
- 中文 `## 观察与改进意见` 与既有的 `## Observations & Suggestions` 行为不变（回归）；
- `kos_suggest.py digest` 与 `kos-pm-poll.py` 默认 status pass 都对
  「未挂接」且 P0/P1 的开放主题、以及「未挂接」且 count>=2 的重复开放主题，
  输出醒目的早期升级块（带重复次数与 topic key）；
- 已挂接、已终态、以及未挂接但 P2 且只提过一次的主题不进入该块；
- 两侧 CLOSED 词表必须一致（pm-poll 注释要求与 kos_suggest.CLOSED 同步，
  且规范英文 done/rejected 也算终态）；
- 只读红线：pm-poll 的早期升级块绝不改台账/不注入 --unacked 合成条目。

所有用例都在临时目录里跑合成 fixture，绝不触碰真实台账。
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
SUGGEST = KOS / "kos_suggest.py"
POLL = Path(os.environ.get("KOS_TEST_PM_POLL_TOOL", str(KOS / "kos-pm-poll.py")))

TODAY = date.today()
TWO_DAYS_AGO = (TODAY - timedelta(days=2)).isoformat()

EARLY_MARK = "!!! "
MISSING_SECTION = "MISSING_SECTION"


def load_suggest():
    """按绝对路径加载 kos_suggest 模块（与 CLI 同一份实现）。"""
    spec = importlib.util.spec_from_file_location("kos_suggest_under_test", SUGGEST)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def early_lines(stdout: str) -> list[str]:
    """醒目的早期升级块 = 前缀 `!!! ` 的行（既有 digest 行是单 `! `）。"""
    return [l for l in stdout.splitlines() if l.startswith(EARLY_MARK)]


def block_lines_for(stdout: str, key: str) -> list[str]:
    return [l for l in early_lines(stdout) if key in l]


def topic(count: int = 1, status: str = "open", link: str = "",
          priority: str = "P2", first: str = TWO_DAYS_AGO,
          text: str = "一句意见原文") -> dict:
    """SUGGESTIONS.json 单条主题记录（canonical 模型，与 kos_suggest.add 同形）。"""
    return {
        "count": count,
        "status": status,
        "link": link,
        "layer": "KOS 流程",
        "priority": priority,
        "first": first,
        "last": first,
        "sources": [["SOMETASK-001", "abcd1234", text, first]],
    }


class KosHome:
    """临时 KOS_HOME（kos_suggest.py 的全部数据路径都从这里派生）。"""

    def __init__(self, root: Path) -> None:
        self.home = root / "kos-home"
        self.home.mkdir()

    def write_suggestions(self, topics: dict) -> Path:
        path = self.home / "SUGGESTIONS.json"
        path.write_text(
            json.dumps({"topics": topics}, ensure_ascii=False, indent=1) + "\n",
            encoding="utf-8")
        return path

    def run(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(SUGGEST), *args],
            env={**os.environ, "KOS_HOME": str(self.home)},
            capture_output=True, text=True, timeout=120)

    def snapshot(self) -> dict:
        out = {}
        for base, _dirs, files in os.walk(self.home):
            for name in files:
                p = Path(base) / name
                out[str(p.relative_to(self.home))] = hashlib.sha256(
                    p.read_bytes()).hexdigest()
        return out


class EnglishSectionParsingTests(unittest.TestCase):
    """section_items()：英文 Observations / Findings 与空内容口径。"""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-early-parse-")
        self.root = Path(self._tmp.name)
        self.mod = load_suggest()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def items(self, body: str) -> list[str]:
        return self.mod.section_items(str(self.write("r.md", "DONE\n某人\n\n" + body)))

    def test_observations_heading_extracted(self) -> None:
        items = self.items("## Observations\n\n- english observation\n")
        self.assertIsNotNone(items, "英文 ## Observations 不得漏检为 None")
        self.assertIn("english observation", "\n".join(items))

    def test_observations_non_blocking_suffix_extracted(self) -> None:
        items = self.items("## Observations (non-blocking)\n\n- non blocking note\n")
        self.assertIsNotNone(items, "## Observations (non-blocking) 不得漏检")
        self.assertIn("non blocking note", "\n".join(items))

    def test_findings_heading_extracted(self) -> None:
        items = self.items("## Findings\n\n- blocking: flaky lint\n")
        self.assertIsNotNone(items, "英文 ## Findings 不得漏检为 None")
        self.assertIn("blocking: flaky lint", "\n".join(items))

    def test_findings_none_only_is_no_suggestion(self) -> None:
        self.assertEqual(self.items("## Findings\n\n- None\n"), [])

    def test_findings_no_blocking_findings_only_is_no_suggestion(self) -> None:
        self.assertEqual(self.items("## Findings\n\n- No blocking findings.\n"), [])
        self.assertEqual(self.items("## Findings\n\n- No blocking findings\n"), [])

    def test_findings_none_plus_real_item_keeps_real_item(self) -> None:
        items = self.items("## Findings\n\n- None\n- real finding\n")
        self.assertEqual(items, ["real finding"])

    def test_findings_prose_paragraph_is_not_a_suggestion(self) -> None:
        # F2: a prose Findings body must not become one suggestion per line.
        items = self.items(
            "## Findings\n\n"
            "The gate passed and the merge tree is clean; no follow-up is needed.\n"
        )
        self.assertEqual(items, [])

    def test_findings_prose_plus_bullets_keeps_only_bullets(self) -> None:
        items = self.items(
            "## Findings\n\n"
            "A prose summary that should be ignored.\n\n"
            "- first real item\n"
            "- second real item\n\n"
            "Another prose paragraph.\n"
        )
        self.assertEqual(items, ["first real item", "second real item"])

    def test_findings_numbered_items_are_extracted(self) -> None:
        items = self.items("## Findings\n\n1. numbered one\n2. numbered two\n")
        self.assertEqual(items, ["numbered one", "numbered two"])

    def test_chinese_heading_still_works(self) -> None:
        items = self.items("## 观察与改进意见\n\n- 意见甲\n")
        self.assertIn("意见甲", "\n".join(items))

    def test_chinese_heading_prose_behaviour_is_unchanged(self) -> None:
        # The legacy Chinese section keeps collecting plain lines: only the
        # English-only headings are list-item filtered.
        items = self.items("## 观察与改进意见\n\n这句是正文，不是列表项。\n")
        self.assertEqual(items, ["这句是正文，不是列表项。"])

    def test_observations_and_suggestions_heading_still_works(self) -> None:
        items = self.items("## Observations & Suggestions\n\n- idea en\n")
        self.assertIn("idea en", "\n".join(items))

    def test_missing_section_still_none(self) -> None:
        self.assertIsNone(self.items("## 结论\n\n正文。\n"))


class PendingCliEnglishTests(unittest.TestCase):
    """pending <report>：英文标题报告不再误报 MISSING_SECTION。"""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-early-pending-")
        self.root = Path(self._tmp.name)
        self.kos = KosHome(self.root)
        self.kos.write_suggestions({})

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def report(self, body: str, name: str = "report.md") -> Path:
        p = self.root / name
        p.write_text("DONE\n某人\n\n" + body, encoding="utf-8")
        return p

    def test_pending_observations_lists_item_not_missing_section(self) -> None:
        proc = self.kos.run(
            "pending", str(self.report("## Observations\n\n- 英文意见一条\n")))
        self.assertNotIn(MISSING_SECTION, proc.stdout)
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("英文意见一条", proc.stdout)

    def test_pending_findings_lists_item(self) -> None:
        proc = self.kos.run(
            "pending", str(self.report("## Findings\n\n- finding one\n")))
        self.assertNotIn(MISSING_SECTION, proc.stdout)
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("finding one", proc.stdout)

    def test_pending_findings_none_only_exits_zero(self) -> None:
        proc = self.kos.run(
            "pending", str(self.report("## Findings\n\n- None\n")))
        self.assertNotIn(MISSING_SECTION, proc.stdout)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("无意见需要登记", proc.stdout)

    def test_pending_no_section_still_missing_section(self) -> None:
        proc = self.kos.run(
            "pending", str(self.report("## 结论\n\n正文。\n")))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn(MISSING_SECTION, proc.stdout)


class SuggestDigestEarlyEscalationTests(unittest.TestCase):
    """digest：未挂接的高优/重复主题必须醒目置顶。"""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-early-digest-")
        self.kos = KosHome(Path(self._tmp.name))

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def digest(self) -> str:
        proc = self.kos.run("digest")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def test_unlinked_p0_surfaced_with_key_and_repeat_count(self) -> None:
        self.kos.write_suggestions({"swift-format-per-file-lint-log": topic(
            count=1, priority="P0")})
        out = self.digest()
        hits = block_lines_for(out, "swift-format-per-file-lint-log")
        self.assertTrue(hits, f"未挂 P0 主题未进入早期升级块：\n{out}")
        self.assertIn("P0", hits[0])
        self.assertIn("重复 1 次", hits[0])
        self.assertIn("未挂", hits[0])

    def test_unlinked_p1_surfaced(self) -> None:
        self.kos.write_suggestions({"safety-defect": topic(count=1, priority="P1")})
        out = self.digest()
        self.assertTrue(block_lines_for(out, "safety-defect"),
                        f"未挂 P1 主题未进入早期升级块：\n{out}")

    def test_unlinked_repeat_surfaced_with_count(self) -> None:
        self.kos.write_suggestions({"stale-report-wording": topic(count=2, priority="P2")})
        out = self.digest()
        hits = block_lines_for(out, "stale-report-wording")
        self.assertTrue(hits, f"未挂 count=2 主题未进入早期升级块：\n{out}")
        self.assertIn("重复 2 次", hits[0])

    def test_block_is_eye_catching_marker(self) -> None:
        self.kos.write_suggestions({"p0-topic": topic(count=1, priority="P0")})
        self.assertIn("早期升级", "\n".join(early_lines(self.digest())))

    def test_linked_topics_never_escalated(self) -> None:
        self.kos.write_suggestions({
            "linked-p0": topic(count=1, priority="P0", link="KOS-X-001"),
            "linked-repeat": topic(count=4, priority="P2", link="O77"),
        })
        out = self.digest()
        self.assertEqual(block_lines_for(out, "linked-p0"), [])
        self.assertEqual(block_lines_for(out, "linked-repeat"), [])

    def test_closed_topics_never_escalated(self) -> None:
        self.kos.write_suggestions({
            "closed-canon": topic(count=5, priority="P0", status="done"),
            "closed-legacy": topic(count=5, priority="P0", status="已完成"),
            "closed-rejected": topic(count=2, priority="P1", status="rejected"),
        })
        self.assertEqual(early_lines(self.digest()), [])

    def test_quiet_p2_single_unlinked_topic_not_escalated(self) -> None:
        self.kos.write_suggestions({"quiet-topic": topic(count=1, priority="P2")})
        self.assertEqual(early_lines(self.digest()), [])

    def test_digest_is_read_only(self) -> None:
        self.kos.write_suggestions({"p0-topic": topic(count=3, priority="P0")})
        before = self.kos.snapshot()
        self.digest()
        self.assertEqual(self.kos.snapshot(), before)


class PmPollEarlyEscalationTests(unittest.TestCase):
    """kos-pm-poll.py 默认 status pass：同一口径的早期升级块（只读）。"""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-early-poll-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "kos-board.py").write_text("#!/usr/bin/env python3\n",
                                            encoding="utf-8")

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        self._tmp.cleanup()

    def write_suggestions(self, topics: dict) -> Path:
        path = self.home / "SUGGESTIONS.json"
        path.write_text(json.dumps({"topics": topics}, ensure_ascii=False,
                                   indent=1) + "\n", encoding="utf-8")
        return path

    def run_poll(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([PY, "-B", str(POLL), *args],
                              capture_output=True, text=True, timeout=120,
                              env=dict(os.environ))

    def snapshot(self) -> dict:
        out = {}
        for base, _dirs, files in os.walk(self.home):
            for name in files:
                p = Path(base) / name
                out[str(p.relative_to(self.home))] = hashlib.sha256(
                    p.read_bytes()).hexdigest()
        return out

    def status_pass(self) -> str:
        proc = self.run_poll()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def test_unlinked_p0_surfaced_with_key_repeat_and_priority(self) -> None:
        self.write_suggestions({"swift-format-per-file-lint-log": topic(
            count=1, priority="P0")})
        hits = block_lines_for(self.status_pass(), "swift-format-per-file-lint-log")
        self.assertTrue(hits, "未挂 P0 提案未进入早期升级块")
        self.assertIn("P0", hits[0])
        self.assertIn("重复 1 次", hits[0])
        self.assertIn("task=未挂", hits[0])

    def test_unlinked_p1_surfaced(self) -> None:
        self.write_suggestions({"safety-defect": topic(count=1, priority="P1")})
        self.assertTrue(block_lines_for(self.status_pass(), "safety-defect"),
                        "未挂 P1 提案未进入早期升级块")

    def test_unlinked_repeat_surfaced_with_count(self) -> None:
        self.write_suggestions({"stale-report-wording": topic(count=3, priority="P2")})
        hits = block_lines_for(self.status_pass(), "stale-report-wording")
        self.assertTrue(hits, "未挂 count=3 提案未进入早期升级块")
        self.assertIn("重复 3 次", hits[0])

    def test_linked_and_quiet_topics_not_escalated(self) -> None:
        self.write_suggestions({
            "linked-p0": topic(count=1, priority="P0", link="KOS-X-001"),
            "linked-repeat": topic(count=4, priority="P2", link="O77"),
            "quiet-topic": topic(count=1, priority="P2"),
        })
        out = self.status_pass()
        self.assertEqual(early_lines(out), [])

    def test_closed_canonical_topics_not_escalated(self) -> None:
        self.write_suggestions({
            "closed-canon": topic(count=5, priority="P0", status="done"),
            "closed-rejected": topic(count=2, priority="P1", status="rejected"),
        })
        out = self.status_pass()
        self.assertEqual(early_lines(out), [])
        payload = json.loads(self.run_poll("proposals", "--json").stdout)
        self.assertEqual([p["topic"] for p in payload["proposals"]], [])

    def test_proposals_json_exposes_priority(self) -> None:
        self.write_suggestions({"p1-topic": topic(count=1, priority="P1")})
        payload = json.loads(self.run_poll("proposals", "--json").stdout)
        self.assertEqual(payload["proposals"][0]["priority"], "P1")

    def test_escalation_not_injected_into_unacked_channel(self) -> None:
        self.write_suggestions({"p0-topic": topic(count=1, priority="P0")})
        payload = json.loads(self.run_poll("--unacked", "--json").stdout)
        statuses = [e.get("status") for e in payload["unacked"]]
        self.assertFalse([s for s in statuses if s and "EARLY" in s],
                         "早期升级不得注入 --unacked 合成条目（通道只承载可打开报告）")

    def test_escalation_block_is_read_only(self) -> None:
        self.write_suggestions({
            "p0-topic": topic(count=2, priority="P0"),
            "closed-canon": topic(count=5, status="done"),
        })
        before = self.snapshot()
        for args in ((), ("proposals",), ("proposals", "--json")):
            proc = self.run_poll(*args)
            self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.snapshot(), before)


class ClosedVocabularyParityTests(unittest.TestCase):
    """KOS-SELF-UPGRADE-TRIGGER-001：两侧 CLOSED 词表必须一致。"""

    def _poll_constants(self, names: tuple[str, ...]) -> dict:
        """在隔离子进程里读 kos-pm-poll.py 的模块常量（不污染本进程 sys.path）。"""
        code = (
            "import importlib.util, json, sys\n"
            "spec = importlib.util.spec_from_file_location('poll_consts', %r)\n"
            "m = importlib.util.module_from_spec(spec)\n"
            "sys.modules['poll_consts'] = m\n"
            "spec.loader.exec_module(m)\n"
            "print(json.dumps({n: list(getattr(m, n)) if isinstance("
            "getattr(m, n), (tuple, list)) else getattr(m, n) "
            "for n in %r}, ensure_ascii=False))\n" % (str(POLL), list(names))
        )
        with tempfile.TemporaryDirectory(prefix="kos-parity-") as tmp:
            proc = subprocess.run([PY, "-I", "-B", "-W", "ignore", "-c", code],
                                  cwd=tmp, capture_output=True, text=True,
                                  timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_pm_poll_closed_vocabulary_matches_kos_suggest(self) -> None:
        suggest = load_suggest()
        # KOS-SUGGEST-PARITY-001: the canonical source is the alias table, so
        # 完成/已处理 are closed here too (the old CLOSED tuple omitted them).
        expected = {alias for alias, canon in suggest.STATUS_ALIAS.items()
                    if canon in suggest.CANON_CLOSED}
        poll = self._poll_constants(("PROPOSAL_CLOSED_STATUSES",))
        self.assertEqual(set(poll["PROPOSAL_CLOSED_STATUSES"]), expected,
                         "kos-pm-poll.PROPOSAL_CLOSED_STATUSES 与 "
                         "kos_suggest.STATUS_ALIAS 的完结别名已分叉")

    def test_early_escalation_thresholds_match_kos_suggest(self) -> None:
        """两侧各自实现早期升级，阈值与优先级词表不许静默分叉。"""
        suggest = load_suggest()
        poll = self._poll_constants(("PROPOSAL_EARLY_PRIORITIES",
                                     "PROPOSAL_EARLY_REPEAT_MIN",
                                     "PROPOSAL_PRIORITIES",
                                     "PROPOSAL_DEFAULT_PRIORITY"))
        self.assertEqual(tuple(poll["PROPOSAL_EARLY_PRIORITIES"]),
                         tuple(suggest.EARLY_ESCALATION_PRIORITIES))
        self.assertEqual(poll["PROPOSAL_EARLY_REPEAT_MIN"],
                         suggest.EARLY_ESCALATION_REPEAT_MIN)
        self.assertEqual(tuple(poll["PROPOSAL_PRIORITIES"]), tuple(suggest.PRIORITIES))
        self.assertEqual(poll["PROPOSAL_DEFAULT_PRIORITY"], suggest.DEFAULT_PRIORITY)


class ClosedBehaviourParityTests(unittest.TestCase):
    """KOS-SUGGEST-PARITY-001：完结词表按**行为**对齐，而不只比声明。"""

    CLOSED_ALIASES = ("已完成", "已关闭", "关闭", "完成", "已处理",
                      "已拒绝", "不采纳", "done", "rejected")
    OPEN_ALIASES = ("新", "已采纳", "open", "in-progress", "needs-Human")

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-suggest-parity-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.home.mkdir()
        os.environ["KOS_PM_POLL_WORK_DIR"] = str(self.home)
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "kos-board.py").write_text("#!/usr/bin/env python3\n",
                                            encoding="utf-8")

    def tearDown(self) -> None:
        os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        self._tmp.cleanup()

    def write_suggestions(self, topics: dict) -> None:
        (self.home / "SUGGESTIONS.json").write_text(
            json.dumps({"topics": topics}, ensure_ascii=False, indent=1) + "\n",
            encoding="utf-8")

    def listed_topics(self) -> list[str]:
        proc = subprocess.run([PY, "-B", str(POLL), "proposals", "--json"],
                              capture_output=True, text=True, timeout=120,
                              env=dict(os.environ))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return [p["topic"] for p in json.loads(proc.stdout)["proposals"]]

    def test_every_closed_alias_is_hidden_by_pm_poll(self) -> None:
        topics = {f"closed-{index}": topic(status=alias) for index, alias
                  in enumerate(self.CLOSED_ALIASES)}
        self.write_suggestions(topics)
        self.assertEqual(self.listed_topics(), [],
                         "kos-pm-poll 仍把完结别名当作开放提案")

    def test_both_tools_agree_on_closed_aliases(self) -> None:
        suggest = load_suggest()
        for alias in self.CLOSED_ALIASES:
            with self.subTest(status=alias):
                self.assertTrue(suggest.is_closed({"status": alias}),
                                f"kos_suggest 未把 {alias} 视为完结")

    def test_open_aliases_remain_listed(self) -> None:
        topics = {f"open-{index}": topic(status=alias) for index, alias
                  in enumerate(self.OPEN_ALIASES)}
        self.write_suggestions(topics)
        self.assertEqual(sorted(self.listed_topics()), sorted(topics))


if __name__ == "__main__":
    unittest.main()
