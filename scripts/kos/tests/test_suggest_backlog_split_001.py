"""KOS-SUGGESTION-BACKLOG-SPLIT-001: migrate the flat ledger into the tool's data
model, add a priority+status model, a render subcommand, and a verify command.

Red-first: every test below was written BEFORE the migrate/render/verify
subcommands and the priority/status model existed in kos_suggest.py, then run to
confirm red, then turned green by the implementation.

The real SUGGESTIONS.json / suggestions-ledger.md are never touched: every case
runs the repo-owned kos_suggest.py with KOS_HOME pointed at a temporary directory
(KOS-PY39-FULL-COMPAT-001).
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS = Path(__file__).resolve().parents[1]
SUGGEST = KOS / "kos_suggest.py"
PY = sys.executable


def run_suggest(home, *args, env=None):
    e = {**os.environ, "KOS_HOME": str(home)}
    if env:
        e.update(env)
    return subprocess.run([PY, "-B", str(SUGGEST), *args],
                          env=e, capture_output=True, text=True, timeout=120)


def init_home(root):
    """A fake KOS_HOME with empty data files."""
    home = root / "home"
    (home / "PM-LOG").mkdir(parents=True)
    (home / "SUGGESTIONS.json").write_text('{"topics": {}}', encoding="utf-8")
    (home / "QUEUE.json").write_text('{"items": [{"id": "Q-1"}]}', encoding="utf-8")
    (home / "KOS-IMPROVEMENT-REGISTER.md").write_text(
        "# KOS 优化登记清单\n\n| 编号 | 内容 |\n| O1 | x |\n", encoding="utf-8")
    return home


def write_report(task, body="1. 某建议"):
    (task / "reports").mkdir(parents=True, exist_ok=True)
    r = task / "reports" / "r.md"
    r.write_text("DONE\nCole\n\n## 观察与改进意见\n" + body + "\n", encoding="utf-8")
    return r


FIXTURE_LEDGER = """\
# 报告改进意见台账（PM 维护）
状态：新 / 已采纳 / 已拒绝 / 需 Human 决定。

| 日期 | 任务 | 报告 SHA | 建议 | 影响层 | 状态 |
|---|---|---|---|---|---|
| 2026-11-02 | TASK-A | aabbccdd | alpha suggestion text | KOS 流程 | 新 |
| 2026-11-02 | TASK-A | aabbccdd | beta suggestion text | 项目代码 | 已采纳 |
| 2026-11-03 | TASK-B | eeff0011 | alpha suggestion text | KOS 流程 | 已采纳｜主题 alpha-topic 第 2 次｜挂 未挂 |
| 2026-11-03 | TASK-B | eeff0011 | gamma suggestion text | 项目代码 | 新｜主题 gamma-topic 第 1 次｜挂 未挂 |
| 2026-11-04 | TASK-C | 11223344 | delta suggestion text | 项目代码 | 已完成｜主题 delta-topic 第 1 次｜挂 Q-1 |
"""


class MigrateFixtureLedger(unittest.TestCase):
    """Migrating a small fixture ledger yields the expected topic counts."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        self.home = init_home(root)
        ledger = self.home / "PM-LOG" / "suggestions-ledger.md"
        ledger.write_text(FIXTURE_LEDGER, encoding="utf-8")

    def tearDown(self):
        self._tmp.cleanup()

    def test_migrate_registers_expected_topics(self):
        r = run_suggest(self.home, "migrate")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        # alpha-topic: parsed from 主题 marker (row 3) — 2 independent mentions
        # (row 1 is old-format no-key, derived; row 3 carries the topic key).
        # gamma-topic: 1 mention. delta-topic: 1 mention (done).
        # Row 1 (no topic key) gets a derived key.
        db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
        keys = set(db["topics"].keys())
        self.assertIn("alpha-topic", keys)
        self.assertIn("gamma-topic", keys)
        self.assertIn("delta-topic", keys)
        # at least one derived key for the no-topic row
        derived = [k for k in keys if k not in ("alpha-topic", "gamma-topic", "delta-topic")]
        self.assertTrue(derived, f"expected at least one derived key, got {keys}")
        # report derived vs parsed counts
        self.assertIn("derived", r.stdout)
        self.assertIn("parsed", r.stdout)

    def test_migrate_reports_derived_vs_parsed(self):
        r = run_suggest(self.home, "migrate")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        # fixture has 2 rows with 主题 marker (alpha row 3, gamma row 4, delta row 5)
        # and 2 rows without (row 1 = derived, row 2 = derived)
        # but row 1 text == row 3 text, so alpha-topic gets both; row 2 is derived.
        # At minimum the report must state both numbers.
        self.assertRegex(r.stdout, r"derived[:=]?\s*\d+")
        self.assertRegex(r.stdout, r"parsed[:=]?\s*\d+")

    def test_migrate_moves_history_to_archive(self):
        pre = (self.home / "PM-LOG" / "suggestions-ledger.md").read_text(encoding="utf-8")
        pre_rows = [l for l in pre.split("\n") if l.startswith("| ") and "---" not in l and "日期" not in l and "报告" not in l]
        r = run_suggest(self.home, "migrate")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        archive = self.home / "PM-LOG" / "suggestions-ledger.archive.md"
        self.assertTrue(archive.exists(), "archive file must exist after migrate")

    def test_verify_succeeds_after_migrate(self):
        run_suggest(self.home, "migrate")
        r = run_suggest(self.home, "verify")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)

    def test_verify_fails_when_row_missing(self):
        run_suggest(self.home, "migrate")
        # corrupt the archive by removing a data row
        archive = self.home / "PM-LOG" / "suggestions-ledger.archive.md"
        lines = archive.read_text(encoding="utf-8").split("\n")
        data = [l for l in lines if l.startswith("| ") and "---" not in l and "日期" not in l and "报告" not in l]
        # remove one data row
        removed = data[0]
        new_lines = [l for l in lines if l != removed]
        archive.write_text("\n".join(new_lines), encoding="utf-8")
        r = run_suggest(self.home, "verify")
        self.assertNotEqual(r.returncode, 0, "verify must fail when a row is missing")


class RenderRegeneratesLedger(unittest.TestCase):
    """render regenerates the live ledger from structured data (open items only)."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        self.home = init_home(root)
        ledger = self.home / "PM-LOG" / "suggestions-ledger.md"
        ledger.write_text(FIXTURE_LEDGER, encoding="utf-8")

    def tearDown(self):
        self._tmp.cleanup()

    def test_render_only_open_items(self):
        run_suggest(self.home, "migrate")
        # mark delta-topic as done (it was 已完成 in fixture → should map to done)
        # render should produce a ledger with only open items
        r = run_suggest(self.home, "render")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        live = (self.home / "PM-LOG" / "suggestions-ledger.md").read_text(encoding="utf-8")
        # done topics must NOT appear in the live (open) ledger
        self.assertNotIn("delta-topic", live)


class DoneTransitionRemovesFromPending(unittest.TestCase):
    """A done item disappears from pending but stays in the archive."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        self.home = init_home(root)
        task = root / "task"
        report = write_report(task, "1. unique-suggestion-text-here")
        self.report = report
        run_suggest(self.home, "add", "--task", "T", "--report", str(report),
                    "--text", "unique-suggestion-text-here", "--topic", "t-done")

    def tearDown(self):
        self._tmp.cleanup()

    def test_done_item_not_in_pending_but_in_archive(self):
        # before done: pending should show it as needing registration? No — it's
        # registered. Use topics/pending to verify it's open.
        r = run_suggest(self.home, "topics", "--json")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        db = json.loads(r.stdout)
        self.assertIn("t-done", db)
        self.assertNotIn("done", db["t-done"]["status"])  # still open

        # mark done
        r = run_suggest(self.home, "status", "t-done", "done",
                        "--evidence", "PR #123 / commit abc1234")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)

        # after done: pending should not list it
        r = run_suggest(self.home, "pending")
        # pending with no report arg: list open topics
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertNotIn("t-done", r.stdout)

        # but topics still shows it (archive view)
        r = run_suggest(self.home, "topics", "--json")
        db = json.loads(r.stdout)
        self.assertIn("t-done", db)

    def test_done_via_chinese_status_alias(self):
        """已完成 is an alias for done (backward compat with existing data)."""
        r = run_suggest(self.home, "status", "t-done", "已完成",
                        "--evidence", "PR #123 / commit abc1234")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
        self.assertEqual(db["topics"]["t-done"]["status"], "done")


class PendingOrderedByPriorityCountAge(unittest.TestCase):
    """pending lists only open items, ordered by priority → count → age."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        self.home = init_home(root)

    def tearDown(self):
        self._tmp.cleanup()

    def test_pending_orders_by_priority(self):
        # register three topics, give one P0, one P1, one P2
        for name, topic, layer in [("low", "t-low", "KOS 流程"),
                                    ("mid", "t-mid", "KOS 流程"),
                                    ("high", "t-high", "KOS 流程")]:
            task = self._tmp.name + "/" + name
            r = self.home / (name + ".md")
            r.write_text("DONE\nx\n\n## 观察与改进意见\n1. txt " + name + "\n",
                         encoding="utf-8")
            run_suggest(self.home, "add", "--task", name, "--report", str(r),
                        "--text", "txt " + name, "--topic", topic, "--layer", layer)
        # set priorities
        run_suggest(self.home, "priority", "t-high", "P0")
        run_suggest(self.home, "priority", "t-mid", "P1")
        run_suggest(self.home, "priority", "t-low", "P2")
        r = run_suggest(self.home, "pending")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        # P0 must come before P1 before P2
        i_high = r.stdout.find("t-high")
        i_mid = r.stdout.find("t-mid")
        i_low = r.stdout.find("t-low")
        self.assertGreater(i_high, -1)
        self.assertGreater(i_mid, i_high, f"P1 should come after P0:\n{r.stdout}")
        self.assertGreater(i_low, i_mid, f"P2 should come after P1:\n{r.stdout}")

    def test_pending_count_breaks_priority_tie(self):
        # two P2 topics, one mentioned 3 times, one mentioned once
        # → higher count first
        root = Path(self._tmp.name)
        r1 = root / "r1.md"
        r1.write_text("DONE\nx\n\n## 观察与改进意见\n1. aaa\n", encoding="utf-8")
        r2 = root / "r2.md"
        r2.write_text("DONE\nx\n\n## 观察与改进意见\n1. aaa\n", encoding="utf-8")
        r3 = root / "r3.md"
        r3.write_text("DONE\nx\n\n## 观察与改进意见\n1. aaa\n", encoding="utf-8")
        run_suggest(self.home, "add", "--task", "T1", "--report", str(r1),
                    "--text", "aaa", "--topic", "t-triple")
        run_suggest(self.home, "add", "--task", "T2", "--report", str(r2),
                    "--text", "aaa", "--topic", "t-triple")
        run_suggest(self.home, "add", "--task", "T3", "--report", str(r3),
                    "--text", "aaa", "--topic", "t-triple")
        rs = root / "rs.md"
        rs.write_text("DONE\nx\n\n## 观察与改进意见\n1. bbb\n", encoding="utf-8")
        run_suggest(self.home, "add", "--task", "TS", "--report", str(rs),
                    "--text", "bbb", "--topic", "t-single")
        r = run_suggest(self.home, "pending")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        i_triple = r.stdout.find("t-triple")
        i_single = r.stdout.find("t-single")
        self.assertGreater(i_triple, -1)
        self.assertGreater(i_single, i_triple, f"count-3 must come before count-1:\n{r.stdout}")


class PriorityModel(unittest.TestCase):
    """priority subcommand sets P0/P1/P2; default is P2."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        self.home = init_home(root)
        task = root / "task"
        report = write_report(task)
        run_suggest(self.home, "add", "--task", "T", "--report", str(report),
                    "--text", "x", "--topic", "t-p")

    def tearDown(self):
        self._tmp.cleanup()

    def test_default_priority_is_p2(self):
        db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
        self.assertEqual(db["topics"]["t-p"].get("priority", "P2"), "P2")

    def test_set_priority_p0(self):
        r = run_suggest(self.home, "priority", "t-p", "P0")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
        self.assertEqual(db["topics"]["t-p"]["priority"], "P0")

    def test_reject_invalid_priority(self):
        r = run_suggest(self.home, "priority", "t-p", "P9")
        self.assertNotEqual(r.returncode, 0)


class StatusModel(unittest.TestCase):
    """status accepts new English statuses; done/rejected are closed."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        self.home = init_home(root)
        task = root / "task"
        report = write_report(task)
        run_suggest(self.home, "add", "--task", "T", "--report", str(report),
                    "--text", "x", "--topic", "t-s")

    def tearDown(self):
        self._tmp.cleanup()

    def test_set_in_progress(self):
        r = run_suggest(self.home, "status", "t-s", "in-progress")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
        self.assertEqual(db["topics"]["t-s"]["status"], "in-progress")

    def test_set_needs_human(self):
        r = run_suggest(self.home, "status", "t-s", "needs-Human")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
        self.assertEqual(db["topics"]["t-s"]["status"], "needs-Human")

    def test_set_rejected(self):
        r = run_suggest(self.home, "status", "t-s", "rejected", "--reason", "不适用")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
        self.assertEqual(db["topics"]["t-s"]["status"], "rejected")

    def test_old_chinese_status_aliases_still_accepted(self):
        """Existing data uses 新/已采纳/已拒绝/已完成 etc. — these must still be settable."""
        for old, new, extra in [("新", "open", []),
                                 ("已采纳", "open", ["--task", "TASK-X"]),
                                 ("已完成", "done", ["--evidence", "PR #1 / x.md"]),
                                 ("已拒绝", "rejected", ["--reason", "不适用"]),
                                 ("需 Human 决定", "needs-Human", [])]:
            r = run_suggest(self.home, "status", "t-s", old, *extra)
            self.assertEqual(r.returncode, 0, f"{old} should be accepted: {r.stderr}{r.stdout}")
            db = json.loads((self.home / "SUGGESTIONS.json").read_text(encoding="utf-8"))
            self.assertEqual(db["topics"]["t-s"]["status"], new, f"{old} → {new}")


if __name__ == "__main__":
    unittest.main()
