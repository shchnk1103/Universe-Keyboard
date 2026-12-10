"""End-to-end relay recognition of a generated handoff snapshot."""
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import _kos_pm_next_fixture  # noqa: E402  CI has no external kos-pm-next.py

KOS = Path(__file__).resolve().parents[1]
NOTE = KOS / "kos-handoff-note.py"
RELAY = KOS / "kos-relay.py"
TAIL = re.compile(r"^NEXT-HANDOFF: .+$", re.MULTILINE)


class HandoffRelayIntegrationTest(unittest.TestCase):
    def setUp(self):
        self._pm_next = _kos_pm_next_fixture.install(set_roster=True)
        self.tmp = tempfile.TemporaryDirectory()
        self.work = Path(self.tmp.name)
        self.report = self.work / "TASK-001" / "report.md"
        self.report.parent.mkdir()
        self.report.write_text(
            "DONE\nLucy (Executor); runtime identity: Codex\n\nWork complete.\n",
            encoding="utf-8",
        )
        # kos-block.sh derives the task id from .../Universe-Keyboard/<TASK-ID>/...
        self.packet = self.work / "Universe-Keyboard" / "TASK-001" / "packet.md"
        self.packet.parent.mkdir(parents=True)
        self.packet.write_text("Review this task.\n", encoding="utf-8")

    def tearDown(self):
        self.tmp.cleanup()
        _kos_pm_next_fixture.uninstall(self._pm_next)

    def generate(self):
        result = subprocess.run(
            [
                sys.executable, "-I", "-B", str(NOTE),
                "--task", "TASK-001",
                "--next-role", "Quality",
                "--packet", str(self.packet),
                "--report", str(self.report),
            ],
            text=True,
            capture_output=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        tails = TAIL.findall(result.stdout)
        self.assertEqual(len(tails), 1, result.stdout)
        tail = tails[0]
        input_spec = tail.split("input=", 1)[1].strip()
        snapshot_text, digest = input_spec.rsplit("+", 1)
        snapshot = Path(snapshot_text)
        self.assertTrue(snapshot.is_file(), snapshot)
        self.assertEqual(hashlib.sha256(snapshot.read_bytes()).hexdigest(), digest)
        self.report.write_text(
            snapshot.read_text(encoding="utf-8") + result.stdout,
            encoding="utf-8",
        )
        return snapshot, digest

    def acknowledge(self):
        digest = hashlib.sha256(self.report.read_bytes()).hexdigest()
        (self.work / "REPORT_ACK.json").write_text(
            json.dumps({"acked": {"TASK-001/report.md": {"sha256": digest}}}),
            encoding="utf-8",
        )

    def relay(self):
        return subprocess.run(
            [sys.executable, "-I", "-B", str(RELAY), "draft"],
            text=True,
            capture_output=True,
            env={"KOS_RELAY_WORK_DIR": str(self.work), "PYTHONDONTWRITEBYTECODE": "1"},
        )

    def test_real_ack_recognizes_snapshot_and_rejects_tampering(self):
        snapshot, digest = self.generate()
        self.acknowledge()
        result = self.relay()
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("DRAFTED: TASK-001/report.md", output)
        pending = (self.work / "PM-LOG" / "relay-pending.md").read_text(encoding="utf-8")
        self.assertIn(f"输入报告：{snapshot}", pending)
        self.assertIn(f"输入 SHA-256：{digest}", pending)

        snapshot.write_text(snapshot.read_text(encoding="utf-8") + "tampered\n", encoding="utf-8")
        (self.work / "PM-LOG" / "relay-pending.md").unlink()
        rejected = self.relay()
        rejected_output = rejected.stdout + rejected.stderr
        self.assertEqual(rejected.returncode, 0, rejected_output)
        self.assertIn("SKIPPED: TASK-001/report.md: 输入 SHA 不符", rejected_output)
        self.assertNotIn("DRAFTED:", rejected_output)


if __name__ == "__main__":
    unittest.main()
