"""KOS-TODO-MAINT-001: read-only queue audit and history-preserving retire.

Every fixture is a throw-away copy under a temp dir; the real QUEUE.json and
QUEUE-LOG.md are never touched.  `retire` is exercised only in the copy, and
never against the live KOS home.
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

ROOT = Path(__file__).resolve().parents[3]
TOOL = ROOT / "scripts" / "kos" / "kos-q.py"
PY = sys.executable


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def _digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class QueueFixture(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-q-maint-")
        self.home = Path(self._tmp.name) / "kos-home"
        self.root = self.home / "Universe-Keyboard"
        self.root.mkdir(parents=True)
        self.queue = self.root / "QUEUE.json"
        self.log = self.root / "QUEUE-LOG.md"
        self.view = self.root / "PRIORITY.md"
        _write(self.log, "# 历史\n")
        _write(self.view, "old view\n")
        self.env = {
            **os.environ,
            "KOS_HOME": str(self.home),
            "KOS_PROJECT": "Universe-Keyboard",
            "PYTHONDONTWRITEBYTECODE": "1",
            "TMPDIR": "/private/tmp",
        }
        self.env.pop("KOS_QUEUE_ROOT", None)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write_queue(self, items: list[dict]) -> None:
        payload = {"focus": "", "items": items}
        _write(self.queue, json.dumps(payload, ensure_ascii=False, indent=1) + "\n")

    def item(self, id_: str, zone: str = "queue", **extra) -> dict:
        record = {"id": id_, "zone": zone, "rank": 1, "state": "", "next": "",
                  "owner": "", "hold": "", "touched": "2026-12-05",
                  "title": f"title {id_}"}
        record.update(extra)
        return record

    def task(self, name: str) -> Path:
        path = self.root / name
        path.mkdir(parents=True, exist_ok=True)
        return path

    def report(self, task: str, name: str, first_line: str) -> Path:
        path = self.root / task / "reports" / name
        _write(path, first_line + "\nbody\n")
        return path

    def board(self, text: str) -> None:
        _write(self.root / "KOS-ROLES-001" / "BOARD.md", text)

    def run_tool(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([PY, "-B", str(TOOL), *args], capture_output=True,
                              text=True, timeout=120, env=self.env)

    def queue_payload(self) -> dict:
        return json.loads(self.queue.read_text(encoding="utf-8"))


class AuditTests(QueueFixture):
    def test_classifies_complete_in_progress_and_uncertain(self) -> None:
        self.write_queue([
            self.item("KOS-DONE-001"),
            self.item("KOS-LIVE-001"),
            self.item("KOS-NODIR-001"),
        ])
        self.report("KOS-DONE-001", "code-r1.md", "DONE")
        self.task("KOS-LIVE-001").joinpath("worktree").mkdir()
        self.report("KOS-LIVE-001", "code-r1.md", "open, not finished")

        proc = self.run_tool("audit", "--json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        rows = {row["id"]: row for row in json.loads(proc.stdout)["items"]}
        self.assertEqual(rows["KOS-DONE-001"]["classification"], "complete")
        self.assertEqual(rows["KOS-LIVE-001"]["classification"], "in-progress")
        self.assertEqual(rows["KOS-NODIR-001"]["classification"], "uncertain")
        self.assertIn("code-r1.md", json.dumps(rows["KOS-DONE-001"], ensure_ascii=False))

    def test_conflicting_terminal_status_is_uncertain(self) -> None:
        self.write_queue([self.item("KOS-CONFLICT-001")])
        self.report("KOS-CONFLICT-001", "code-r1.md", "DONE")
        self.report("KOS-CONFLICT-001", "code-r2.md", "BLOCKED")
        rows = {row["id"]: row for row in
                json.loads(self.run_tool("audit", "--json").stdout)["items"]}
        self.assertEqual(rows["KOS-CONFLICT-001"]["classification"], "uncertain")

    def test_busy_badge_marks_in_progress(self) -> None:
        self.write_queue([self.item("KOS-BUSY-001")])
        self.report("KOS-BUSY-001", "code-r1.md", "DONE")
        self.board("Ivy 工作中 KOS-BUSY-001 2026-12-05\n")
        rows = {row["id"]: row for row in
                json.loads(self.run_tool("audit", "--json").stdout)["items"]}
        self.assertEqual(rows["KOS-BUSY-001"]["classification"], "in-progress")

    def test_audit_is_read_only(self) -> None:
        self.write_queue([self.item("KOS-DONE-001")])
        self.report("KOS-DONE-001", "code-r1.md", "DONE")
        before = {p: _digest(p) for p in
                  (self.queue, self.log, self.view,
                   self.root / "KOS-DONE-001" / "reports" / "code-r1.md")}
        self.assertEqual(self.run_tool("audit").returncode, 0)
        after = {p: _digest(p) for p in before}
        self.assertEqual(before, after)


class RetireTests(QueueFixture):
    def _complete_fixture(self) -> None:
        self.write_queue([self.item("KOS-DONE-001", rank=1, owner="Ivy")])
        self.report("KOS-DONE-001", "code-r1.md", "DONE")

    def test_dry_run_writes_nothing(self) -> None:
        self._complete_fixture()
        before = (_digest(self.queue), _digest(self.log), _digest(self.view))
        proc = self.run_tool("retire", "KOS-DONE-001", "--reason", "proof exists")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("dry-run", proc.stdout)
        after = (_digest(self.queue), _digest(self.log), _digest(self.view))
        self.assertEqual(before, after)

    def test_apply_moves_to_done_and_appends_tombstone(self) -> None:
        self._complete_fixture()
        proc = self.run_tool("retire", "KOS-DONE-001", "--reason", "proof exists",
                             "--evidence", "code-r1.md:DONE", "--apply")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        record = self.queue_payload()["items"][0]
        self.assertEqual(record["zone"], "done")
        self.assertEqual(record["title"], "title KOS-DONE-001")
        log = self.log.read_text(encoding="utf-8")
        self.assertIn("retire KOS-DONE-001", log)
        self.assertIn("reason=proof exists", log)
        self.assertIn("evidence=code-r1.md:DONE", log)

    def test_in_progress_requires_force_and_why(self) -> None:
        self.write_queue([self.item("KOS-LIVE-001")])
        self.task("KOS-LIVE-001").joinpath("worktree").mkdir()
        refused = self.run_tool("retire", "KOS-LIVE-001", "--reason", "cleanup",
                                "--apply")
        self.assertEqual(refused.returncode, 3, refused.stderr)
        self.assertIn("in-progress", refused.stderr)
        self.assertEqual(self.queue_payload()["items"][0]["zone"], "queue")
        forced = self.run_tool("retire", "KOS-LIVE-001", "--reason", "cleanup",
                              "--force", "--why", "Human asked", "--apply")
        self.assertEqual(forced.returncode, 0, forced.stderr)
        self.assertIn("why=Human asked", self.log.read_text(encoding="utf-8"))


class ViewTests(QueueFixture):
    def test_render_omits_done_zone_items(self) -> None:
        self.write_queue([
            self.item("KOS-OPEN-001"),
            self.item("KOS-DONE-001", zone="done"),
        ])
        proc = self.run_tool("render")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        view = self.view.read_text(encoding="utf-8")
        self.assertIn("KOS-OPEN-001", view)
        self.assertNotIn("KOS-DONE-001", view)

    def test_list_default_omits_done_zone(self) -> None:
        self.write_queue([self.item("KOS-DONE-001", zone="done")])
        proc = self.run_tool("list")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("KOS-DONE-001", proc.stdout)


if __name__ == "__main__":
    unittest.main()
