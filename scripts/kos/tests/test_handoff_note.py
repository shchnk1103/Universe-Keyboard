"""Integration tests for worker handoff generation and report checks."""
import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import _kos_pm_next_fixture  # noqa: E402  CI has no external kos-pm-next.py

KOS = Path(__file__).resolve().parents[1]
NOTE = KOS / 'kos-handoff-note.py'
LINT = KOS / 'kos-report-lint.py'


class HandoffNoteTest(unittest.TestCase):
    def setUp(self):
        # kos-block.sh validates the dispatch role through the external tool.
        self._pm_next = _kos_pm_next_fixture.install(set_roster=True)
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / 'REPORT_ACK.json').write_text('{"acked": {}}')
        self.report = self.root / 'report.md'
        self.report.write_text('DONE\nLucy (Executor); runtime identity: Codex\n\nWork complete.\n')
        # kos-block.sh derives the task id from this path segment and refuses
        # to invent one. The id must stay TASK-001, matching --task.
        packet_dir = self.root / 'Universe-Keyboard' / 'TASK-001'
        packet_dir.mkdir(parents=True)
        self.packet = packet_dir / 'packet.md'
        self.packet.write_text('Review this task.\n')

    def tearDown(self):
        _kos_pm_next_fixture.uninstall(self._pm_next)
        self.tmp.cleanup()

    def run_note(self, *args):
        return subprocess.run([sys.executable, str(NOTE), '--task', 'TASK-001',
                               '--next-role', 'Quality', '--packet', str(self.packet),
                               '--report', str(self.report), *args],
                              text=True, capture_output=True)

    def test_generate_snapshot_and_dispatch_match_shared_renderer(self):
        result = self.run_note()
        self.assertEqual(result.returncode, 0, result.stderr)
        snapshots = list(self.root.glob('report.md.snapshot-*'))
        self.assertEqual(len(snapshots), 1)
        snap = snapshots[0]
        self.assertNotEqual(snap.suffix, '.md')
        digest = hashlib.sha256(snap.read_bytes()).hexdigest()
        self.assertIn(f'input={snap}+{digest}', result.stdout)
        # Byte-for-byte with the real block script, not a second renderer.
        scratch = self.root / 'block-scratch'
        scratch.mkdir()
        expected = subprocess.run(
            ['bash', str(KOS / 'kos-block.sh'), 'handoff（Quality）', 'next handoff',
             str(self.packet), str(scratch / 'params.txt'), str(scratch / 'block.txt'), '--print'],
            text=True, capture_output=True, check=True).stdout.strip()
        self.assertIn(expected, result.stdout)
        self.assertIn('NEXT-HANDOFF:', result.stdout.split(expected)[0])
        self.assertNotEqual(self.run_note().returncode, 0)
        self.assertEqual(snap.read_text(), 'DONE\nLucy (Executor); runtime identity: Codex\n\nWork complete.\n')

    def test_check_rejects_modified_snapshot(self):
        result = self.run_note()
        self.assertEqual(result.returncode, 0, result.stderr)
        handoff = result.stdout.split('NEXT-HANDOFF: ', 1)
        handoff = handoff[0] + 'NEXT-HANDOFF: ' + handoff[1].splitlines()[0] + '\n'
        with self.report.open('a') as report:
            report.write(handoff)
        snapshot = next(self.root.glob('report.md.snapshot-*'))
        checked = self.run_note('--check')
        self.assertEqual(checked.returncode, 0, checked.stdout + checked.stderr)
        snapshot.write_text('tampered\n')
        checked = self.run_note('--check')
        self.assertNotEqual(checked.returncode, 0)
        self.assertIn('SHA-256', checked.stdout + checked.stderr)

    def test_check_missing_parts_provides_command(self):
        for ending in ('', '本人交牌\n', '交回：Quality\n'):
            self.report.write_text('DONE\nLucy (Executor); runtime identity: Codex\n' + ending)
            result = self.run_note('--check')
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('kos-handoff-note.py', result.stdout + result.stderr)
            self.assertIn('--task', result.stdout + result.stderr)

    def test_identity_without_ack_ledger_is_checked(self):
        (self.root / 'REPORT_ACK.json').unlink()
        self.report.write_text('DONE\ninvalid identity\n本人交牌\n')
        result = subprocess.run([sys.executable, str(LINT), str(self.report),
            '--no-next-handoff', '--no-english-only'], text=True, capture_output=True)
        self.assertIn('R8_IDENTITY_FORMAT', result.stdout)

    def test_identity_line(self):
        for identity, valid in [('Lucy (Executor); runtime identity: Codex', True),
                                ('Lucy (Executor', False),
                                ('角色：Lucy（Executor）', False)]:
            self.report.write_text('DONE\n' + identity + '\n本人交牌\n')
            result = subprocess.run([sys.executable, str(LINT), str(self.report),
                '--no-next-handoff', '--no-english-only'], text=True, capture_output=True)
            self.assertEqual('R8_IDENTITY_FORMAT' not in result.stdout, valid, result.stdout)


if __name__ == '__main__':
    unittest.main()
