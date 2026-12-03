import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

MODULE = Path(__file__).resolve().parents[1] / "kos_hygiene_artifacts.py"
spec = importlib.util.spec_from_file_location("hygiene_artifacts", MODULE)
hygiene = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hygiene)
PROTECTED = {"_archive", ".rime-vendor-cache", "instructions", "reports", "worktree", ".git"}


def git(path, *args):
    subprocess.run(["git", "-C", str(path), *args], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


class ArtifactsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.events = []

    def tearDown(self):
        self.temp.cleanup()

    def file(self, name, data=b"data"):
        p = self.root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        return p

    def run_clean(self, dry_run=False):
        return hygiene.cleanup(self.root, PROTECTED, self.events.append, dry_run=dry_run)

    def test_protected_siblings_and_dry_run(self):
        safe = self.file("scratch/foo/build/data")
        report = self.file("scratch/foo/reports/x")
        markdown = self.file("scratch/foo/note.md")
        evidence = self.file("scratch/evidence/trace")
        link = self.root / "scratch/link"
        link.symlink_to(report)
        self.run_clean(True)
        self.assertTrue(safe.exists())
        self.assertEqual(self.events, [])
        self.run_clean()
        self.assertFalse(safe.exists())
        self.assertTrue(report.exists() and markdown.exists() and evidence.exists() and link.is_symlink())
        self.assertEqual([e['phase'] for e in self.events], ['intent', 'outcome'] * (len(self.events) // 2))

    def test_enclosing_and_nested_indexes(self):
        git(self.root, "init", "-q")
        tracked = self.file("scratch/foo/build/data.bin", b"tracked")
        sibling = self.file("scratch/safe/data")
        git(self.root, "add", "scratch/foo/build/data.bin")
        nested = self.root / "build/nested"
        nested.mkdir(parents=True)
        git(nested, "init", "-q")
        inner = self.file("build/nested/data.bin", b"inner")
        git(nested, "add", "data.bin")
        self.run_clean()
        self.assertEqual(tracked.read_bytes(), b"tracked")
        self.assertEqual(inner.read_bytes(), b"inner")
        self.assertFalse(sibling.exists())
        self.assertTrue((nested / ".git").is_dir())

    def test_git_failure_and_index_change_fail_closed(self):
        git(self.root, "init", "-q")
        target = self.file("build/data.bin")
        original = hygiene._git
        def fail(path, *args):
            if args[0] == "ls-files":
                return subprocess.CompletedProcess([], 1, b"", b"injected failure")
            return original(path, *args)
        with mock.patch.object(hygiene, "_git", side_effect=fail):
            rows = self.run_clean()
        self.assertEqual(rows[0]["decision"], "ERROR")
        self.assertTrue(target.exists())
        self.assertFalse(self.events)

    def test_index_change_after_intent_prevents_deletion(self):
        git(self.root, "init", "-q")
        target = self.file("scratch/file")
        def action(row, operation):
            git(self.root, "add", "scratch/file")
            operation()
        with self.assertRaises(RuntimeError):
            hygiene.collect_artifacts(self.root, 20, 200, True, action, protected_segments=PROTECTED)
        self.assertTrue(target.exists())

    def test_integration_action_runs_each_removal(self):
        target = self.file("scratch/file")
        calls = []
        def action(row, operation):
            calls.append(row["path"])
            operation()
        hygiene.collect_artifacts(self.root, 20, 200, True, action, protected_segments=PROTECTED)
        self.assertFalse(target.exists())
        self.assertIn(str(target), calls)

    def test_advisories_do_not_delete_evidence_or_protected_content(self):
        evidence = self.file("scratch/evidence/log", b"123456")
        protected = self.file("reports/large.bin", b"123456")
        result = self.file("build/run.xcresult/data", b"123")
        self.file("scratch/ignored.xcresult/data", b"1")
        rows = hygiene.cleanup(self.root, PROTECTED, self.events.append, dry_run=True,
                               log_threshold_bytes=4, evidence_cap_bytes=4)
        advisories = {(r['path'], r['reason']) for r in rows if r['decision'] == 'ADVISORY'}
        self.assertIn((str(evidence.parent), 'evidence exceeds cap'), advisories)
        self.assertIn((str(protected), 'oversize file in protected directory'), advisories)
        self.assertIn((str(result.parent), 'xcresult outside scratch'), advisories)
        self.assertFalse(any('ignored.xcresult' in path for path, reason in advisories if reason == 'xcresult outside scratch'))
        self.run_clean()
        self.assertTrue(evidence.exists() and protected.exists() and result.exists())

    def test_scan_error_aborts_integration(self):
        target = self.file('scratch/file')
        with mock.patch.object(hygiene, '_scan', side_effect=hygiene.ScanError('failed')):
            with self.assertRaisesRegex(RuntimeError, 'failed'):
                hygiene.collect_artifacts(self.root, 20, 200, True, lambda row, op: op(), protected_segments=PROTECTED)
        self.assertTrue(target.exists())

    def test_callback_failure_prevents_deletion(self):
        target = self.file("scratch/file")
        def fail(_):
            raise RuntimeError("receipt unavailable")
        with self.assertRaises(RuntimeError):
            hygiene.cleanup(self.root, PROTECTED, fail, dry_run=False)
        self.assertTrue(target.exists())


if __name__ == "__main__":
    unittest.main()
