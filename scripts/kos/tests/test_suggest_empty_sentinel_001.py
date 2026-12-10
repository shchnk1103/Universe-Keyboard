"""Empty-suggestion sentinels must not enter the ledger, and a one-shot prune
must drop only exact sentinel sources from topic report-empty-sentinel.

Red-first contract:
  1. A sentinel (`没有更多。`, `None`, `N/A`, `（无）`) is not registered:
     no new topic, no count, no source. stderr names SUGGEST-EMPTY-SENTINEL-SKIPPED.
  2. The same words wrapped in spaces or trailing punctuation are still sentinels.
  3. A sentence that merely contains a sentinel word keeps real content and IS registered.
  4. prune-empty-sentinel backs up SUGGESTIONS.json, drops sentinel sources on
     topic report-empty-sentinel, recomputes count, and deletes the topic only
     when nothing real remains.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
SUGGEST = REPO / "scripts" / "kos" / "kos_suggest.py"
PY = sys.executable


class SandboxCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-empty-sentinel-")
        self.home = Path(self._tmp.name) / "kos-home"
        (self.home / "PM-LOG").mkdir(parents=True)
        self.report = self.home / "r.md"
        self.report.write_text("DONE\n", encoding="utf-8")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def run_suggest(self, *args: str) -> subprocess.CompletedProcess:
        env = {**os.environ, "KOS_HOME": str(self.home), "PYTHONDONTWRITEBYTECODE": "1"}
        return subprocess.run(
            [PY, "-B", str(SUGGEST), *args],
            env=env, capture_output=True, text=True, timeout=60,
        )

    def add(self, text: str, topic: str = "probe") -> subprocess.CompletedProcess:
        return self.run_suggest(
            "add", "--task", "T-1", "--report", str(self.report),
            "--text", text, "--topic", topic,
        )

    def db(self) -> dict:
        path = self.home / "SUGGESTIONS.json"
        if not path.exists():
            return {"topics": {}}
        return json.loads(path.read_text(encoding="utf-8"))


class SentinelSkipTests(SandboxCase):
    def test_exact_sentinel_is_not_registered(self) -> None:
        for text in ("没有更多。", "没有更多", "无", "无。", "无。无", "None", "none", "N/A", "（无）"):
            with self.subTest(text=text):
                proc = self.add(text)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertIn("SUGGEST-EMPTY-SENTINEL-SKIPPED", proc.stderr)
                self.assertNotIn("probe", self.db().get("topics", {}))

    def test_punct_and_space_variants_are_not_registered(self) -> None:
        for text in ("  没有更多！ ", "（无）。", " N/A. ", "「无」", "none."):
            with self.subTest(text=text):
                proc = self.add(text, topic="probe-var")
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertIn("SUGGEST-EMPTY-SENTINEL-SKIPPED", proc.stderr)
                self.assertNotIn("probe-var", self.db().get("topics", {}))

    def test_paraphrase_and_handoff_are_not_registered(self) -> None:
        for text in (
            '原报告「没有更多。」是空值，不作为新建议。',
            'next_role: Quality Reviewer（实为空节后接力行，非建议）',
            '无新增；沿用 r5 报告两条既有观察（登记簿水位回写、外置/仓内 suggest 脚本单源化）交 PM 处置。',
            '无新增；沿用执行者既有两条观察（登记簿水位回写、外置/仓内 suggest 脚本单源化）交 PM 处置。',
        ):
            with self.subTest(text=text):
                proc = self.add(text)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertIn('SUGGEST-EMPTY-SENTINEL-SKIPPED', proc.stderr)
                self.assertNotIn('probe', self.db()['topics'])

    def test_sentence_containing_sentinel_word_is_registered(self) -> None:
        text = "没有更多问题，但拼音栏仍残留已选词。"
        proc = self.add(text, topic="real-topic")
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertNotIn("SUGGEST-EMPTY-SENTINEL-SKIPPED", proc.stderr)
        topic = self.db()["topics"]["real-topic"]
        self.assertEqual(topic["count"], 1)
        self.assertEqual(topic["sources"][0][2], text)


class PruneTests(SandboxCase):
    def test_prune_drops_sentinels_recounts_and_keeps_real_text(self) -> None:
        real = "无新增；沿用既有观察交 PM 处置。"
        payload = {
            "topics": {
                "report-empty-sentinel": {
                    "count": 18,
                    "status": "open",
                    "link": "KOS-TEMPLATES",
                    "layer": "KOS 流程",
                    "priority": "P2",
                    "first": "2026-11-15",
                    "last": "2026-11-24",
                    "sources": [
                        ["T-A", "aaaaaaa1", "没有更多。", "2026-11-15"],
                        ["T-A", "bbbbbbb2", "没有更多。", "2026-11-16"],
                        ["T-B", "ccccccc3", "（无）", "2026-11-17"],
                        ["T-C", "ddddddd4", real, "2026-11-18"],
                        ["T-D", "eeeeeee5", "原报告「没有更多。」是空值，不作为新建议。", "2026-11-19"],
                    ],
                },
                "keep-me": {
                    "count": 1, "status": "open", "link": "", "layer": "KOS 流程",
                    "priority": "P2", "first": "2026-11-01", "last": "2026-11-01",
                    "sources": [["T-Z", "fffffff6", "一条真建议。", "2026-11-01"]],
                },
            }
        }
        data = self.home / "SUGGESTIONS.json"
        data.write_text(json.dumps(payload, ensure_ascii=False, indent=1), encoding="utf-8")
        before_topics = 2
        proc = self.run_suggest("prune-empty-sentinel")
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        backups = list((self.home / "PM-LOG").glob("SUGGESTIONS.backup.*.json"))
        self.assertEqual(len(backups), 1)
        backed = json.loads(backups[0].read_text(encoding="utf-8"))
        self.assertEqual(backed["topics"]["report-empty-sentinel"]["count"], 18)
        topics = self.db()["topics"]
        self.assertEqual(len(topics), before_topics)
        topic = topics["report-empty-sentinel"]
        texts = [s[2] for s in topic["sources"]]
        self.assertEqual(texts, [real])
        self.assertEqual(topic["count"], 1)
        self.assertEqual(topics["keep-me"]["count"], 1)

    def test_prune_deletes_topic_when_every_source_is_a_sentinel(self) -> None:
        payload = {
            "topics": {
                "report-empty-sentinel": {
                    "count": 2, "status": "open", "link": "", "layer": "KOS 流程",
                    "priority": "P2", "first": "2026-11-15", "last": "2026-11-16",
                    "sources": [
                        ["T-A", "aaaaaaa1", "没有更多。", "2026-11-15"],
                        ["T-B", "bbbbbbb2", "None", "2026-11-16"],
                        ["T-C", "ccccccc3", "原报告「没有更多。」是空值，不作为新建议。", "2026-11-17"],
                        ["T-D", "ddddddd4", "next_role: Quality Reviewer（实为空节后接力行，非建议）", "2026-11-18"],
                    ],
                }
            }
        }
        (self.home / "SUGGESTIONS.json").write_text(
            json.dumps(payload, ensure_ascii=False), encoding="utf-8")
        proc = self.run_suggest("prune-empty-sentinel")
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertNotIn("report-empty-sentinel", self.db().get("topics", {}))


if __name__ == "__main__":
    unittest.main()
