"""KOS-SUGGESTION-BACKLOG-SPLIT-001 r2: guards for a one-way migration.

Quality r1 (CHANGES_REQUESTED) found three things the r1 suite could not see:

B1  `migrate` had no second-run guard. The live tree is already migrated, and a
    single re-run would re-parse the rendered 9-column table as if it were the
    old flat one (917 derived topics from garbage), overwrite the only copy of
    the pre-migration history in place, and still print `verify=PASS` because
    the row count was rewritten in the same run.
B2  `_render_ledger` wrote `t["status"]` raw, so the ledger the tool generates
    re-emitted the legacy vocabulary the task exists to retire (30 records in
    the live data still hold it).
N1  `_map_old_status` matched by substring, so a negated status ("not yet
    completed" and friends) mapped to `done`.

Red-first: every case below fails against the r1 implementation (`a6b6b67`).

The real SUGGESTIONS.json / PM-LOG files are never touched: each case runs the
repo-owned kos_suggest.py with KOS_HOME pointed at a temporary directory.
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

FLAT_LEDGER = """\
# 报告改进意见台账（PM 维护）
状态：新 / 已采纳 / 已拒绝 / 需 Human 决定。

| 日期 | 任务 | 报告 SHA | 建议 | 影响层 | 状态 |
|---|---|---|---|---|---|
| 2026-11-02 | TASK-A | aabbccdd | alpha suggestion | KOS 流程 | 新 |
| 2026-11-03 | TASK-B | eeff0011 | beta suggestion | 项目代码 | 已采纳 |
| 2026-11-04 | TASK-C | 11223344 | gamma suggestion | 项目代码 | 已完成 |
"""


def run_suggest(home, *args):
    return subprocess.run(
        [PY, "-B", str(SUGGEST), *args],
        env={**os.environ, "KOS_HOME": str(home)},
        capture_output=True, text=True, timeout=180)


def init_home(root, ledger=FLAT_LEDGER, db=None):
    home = root / "home"
    (home / "PM-LOG").mkdir(parents=True)
    (home / "SUGGESTIONS.json").write_text(
        json.dumps(db if db is not None else {"topics": {}}), encoding="utf-8")
    (home / "QUEUE.json").write_text('{"items": [{"id": "Q-1"}]}', encoding="utf-8")
    (home / "KOS-IMPROVEMENT-REGISTER.md").write_text(
        "# KOS 优化登记清单\n\n| 编号 | 内容 |\n| O1 | x |\n", encoding="utf-8")
    if ledger is not None:
        (home / "PM-LOG" / "suggestions-ledger.md").write_text(ledger, encoding="utf-8")
    return home


def ledger_path(home):
    return home / "PM-LOG" / "suggestions-ledger.md"


def archive_path(home):
    return home / "PM-LOG" / "suggestions-ledger.archive.md"


def db_of(home):
    return json.loads((home / "SUGGESTIONS.json").read_text(encoding="utf-8"))


class _Case(unittest.TestCase):
    ledger = FLAT_LEDGER

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self._tmp.name), ledger=self.ledger)

    def tearDown(self):
        self._tmp.cleanup()


# --- B1: a second migrate must be refused -----------------------------------

class MigrateSecondRunGuard(_Case):
    def test_second_migrate_is_refused_without_force(self):
        first = run_suggest(self.home, "migrate")
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        topics_before = db_of(self.home)["topics"]
        archive_before = archive_path(self.home).read_bytes()

        second = run_suggest(self.home, "migrate")
        self.assertNotEqual(second.returncode, 0,
                            "第二次 migrate 必须拒绝，不能把已渲染的表格再解析一遍")
        self.assertIn("--force", second.stdout + second.stderr)
        self.assertEqual(db_of(self.home)["topics"], topics_before,
                         "被拒绝的第二次 migrate 不得改动 SUGGESTIONS.json")
        self.assertEqual(archive_path(self.home).read_bytes(), archive_before,
                         "被拒绝的第二次 migrate 不得改动归档")

    def test_second_migrate_is_refused_even_if_meta_was_lost(self):
        # 数据文件被换过、_meta 丢失，但台账已经是工具生成的样子：
        # 仍然必须拒绝 —— 判据是「台账头是生成的」，不只是 _meta 标记。
        run_suggest(self.home, "migrate")
        db = db_of(self.home)
        db.pop("_meta", None)
        (self.home / "SUGGESTIONS.json").write_text(json.dumps(db), encoding="utf-8")

        again = run_suggest(self.home, "migrate")
        self.assertNotEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertIn("--force", again.stdout + again.stderr)

    def test_force_still_works_when_explicitly_asked(self):
        run_suggest(self.home, "migrate")
        forced = run_suggest(self.home, "migrate", "--force")
        self.assertEqual(forced.returncode, 0, forced.stdout + forced.stderr)


# --- B1: an existing archive must never be clobbered ------------------------

class ArchiveNotClobbered(_Case):
    SENTINEL = "# 旧归档（迁移前的唯一副本）\n\n| 日期 | 任务 |\n|---|---|\n| 2026-10-01 | OLD |\n"

    def setUp(self):
        super().setUp()
        archive_path(self.home).write_text(self.SENTINEL, encoding="utf-8")

    def test_migrate_refuses_when_an_archive_already_exists(self):
        r = run_suggest(self.home, "migrate")
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(archive_path(self.home).read_text(encoding="utf-8"),
                         self.SENTINEL, "既有归档被就地覆盖了")

    def test_force_writes_a_side_archive_instead_of_overwriting(self):
        r = run_suggest(self.home, "migrate", "--force")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(archive_path(self.home).read_text(encoding="utf-8"),
                         self.SENTINEL, "旧归档必须一字不动")
        side = [p for p in (self.home / "PM-LOG").iterdir()
                if p.name.startswith("suggestions-ledger.archive.") and p != archive_path(self.home)]
        self.assertTrue(side, "强制迁移必须把本次归档写到带时间戳的新文件")
        # 带时间戳的那份装的是「这次迁移前的台账」，不是旧归档的副本。
        self.assertIn("alpha suggestion", side[0].read_text(encoding="utf-8"))
        self.assertEqual(db_of(self.home)["_meta"]["archive_path"], str(side[0]))


# --- B1: verify must detect a tampered archive -----------------------------

class VerifyDetectsTampering(_Case):
    def test_verify_fails_after_the_archive_is_edited(self):
        ok = run_suggest(self.home, "migrate")
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertIn("archive_sha256", db_of(self.home)["_meta"],
                      "_meta 必须记下归档的 SHA-256，verify 才有得比")

        clean = run_suggest(self.home, "verify")
        self.assertEqual(clean.returncode, 0, clean.stdout + clean.stderr)

        text = archive_path(self.home).read_text(encoding="utf-8")
        archive_path(self.home).write_text(text.replace("alpha suggestion", "alpha SUGGESTION"),
                                           encoding="utf-8")
        dirty = run_suggest(self.home, "verify")
        self.assertNotEqual(dirty.returncode, 0,
                            "归档被改动后 verify 必须失败（否则它只是在自我确认）")
        self.assertIn("sha", (dirty.stdout + dirty.stderr).lower())


# --- B2: every generated surface speaks the canonical vocabulary -----------

class RenderSpeaksCanonical(_Case):
    def setUp(self):
        LegacyDB = {
            "topics": {
                "legacy-new-topic": {
                    "count": 1, "status": "新", "link": "", "layer": "KOS 流程",
                    "priority": "P2", "first": "2026-11-01", "last": "2026-11-01",
                    "sources": [["TASK-A", "aabbccdd", "legacy row", "2026-11-01"]],
                },
                "in-progress-topic": {
                    "count": 1, "status": "in-progress", "link": "", "layer": "KOS 流程",
                    "priority": "P1", "first": "2026-11-01", "last": "2026-11-01",
                    "sources": [["TASK-A", "aabbccdd", "wip row", "2026-11-01"]],
                },
            },
            "_meta": {"migrated": "2026-11-30"},
        }
        self._tmp = tempfile.TemporaryDirectory()
        self.home = init_home(Path(self._tmp.name), ledger=None, db=LegacyDB)

    def test_render_writes_canonical_status_not_the_legacy_token(self):
        r = run_suggest(self.home, "render")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        text = ledger_path(self.home).read_text(encoding="utf-8")
        self.assertIn("| open |", text, text)
        self.assertNotIn("新", text, "生成的台账不得再出现旧词表里的状态字")

    def test_pending_and_topics_show_canonical_status(self):
        pending = run_suggest(self.home, "pending")
        self.assertEqual(pending.returncode, 0, pending.stdout + pending.stderr)
        self.assertIn("open", pending.stdout)
        self.assertNotIn("新", pending.stdout)

        topics = run_suggest(self.home, "topics")
        self.assertEqual(topics.returncode, 0, topics.stdout + topics.stderr)
        self.assertNotIn("新", topics.stdout)
        as_json = run_suggest(self.home, "topics", "--json")
        payload = json.loads(as_json.stdout)
        self.assertEqual(payload["legacy-new-topic"]["status"], "open")


# --- N1: a negated status is never done ------------------------------------

class NegationIsNotDone(_Case):
    def test_negated_statuses_do_not_map_to_done(self):
        rows = [
            ("N-1", "未完成的事项"),
            ("N-2", "未关闭的事项"),
            ("N-3", "待完成的事项"),
            ("N-4", "已完成｜主题 done-topic 第 1 次｜挂 未挂"),
        ]
        lines = "\n".join(
            f"| 2026-11-0{i} | TASK-{tid} | aabbccdd | text {tid} | 项目代码 | {status} |"
            for i, (tid, status) in enumerate(rows, 1))
        with tempfile.TemporaryDirectory() as tmp:
            home = init_home(Path(tmp), ledger=(
                "# 报告改进意见台账（PM 维护）\n\n"
                "| 日期 | 任务 | 报告 SHA | 建议 | 影响层 | 状态 |\n"
                "|---|---|---|---|---|---|\n" + lines + "\n"))
            r = run_suggest(home, "migrate")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            topics = json.loads(run_suggest(home, "topics", "--json").stdout)
            statuses = {name: t["status"] for name, t in topics.items()}
            for name, status in statuses.items():
                if "done" in name:
                    self.assertEqual(status, "done", statuses)
                else:
                    self.assertNotEqual(status, "done",
                                        f"{name} 是否定式状态，不得映射成 done（{statuses}）")


if __name__ == "__main__":
    unittest.main()
