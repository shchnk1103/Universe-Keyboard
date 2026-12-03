"""Task-bound hygiene merge-proof regression tests."""

import importlib.util
import contextlib
import io
import os
from pathlib import Path
import unittest
from unittest.mock import patch
import json
import tempfile
import subprocess
import signal
import sys
import textwrap
from types import SimpleNamespace


SCRIPT = Path(__file__).resolve().parents[1] / "kos-reaper.py"
SPEC = importlib.util.spec_from_file_location("kos_reaper_hygiene", SCRIPT)
REAPER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REAPER)


class HygieneMergeProofTests(unittest.TestCase):
    def test_apply_requires_receipt(self):
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors), self.assertRaises(SystemExit) as raised:
            REAPER.main(["--task", "TEST-001", "--apply"])
        self.assertEqual(raised.exception.code, 2)
        self.assertIn("--apply requires --hygiene-report", errors.getvalue())

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        reports = self.root / "TASK-001" / "reports"
        reports.mkdir(parents=True)
        self.report = reports / "publish.md"
        self.sha = "a" * 40
        self.report.write_text(f"DONE\nPR #12 merged.\nMerge commit: {self.sha}\n")

    def proof(self, response, report=True, ancestor=True, pr="12"):
        with patch.object(REAPER, "_run", return_value=response), patch.object(
            REAPER, "is_ancestor", return_value=ancestor
        ):
            return REAPER.hygiene_merge_proof(
                self.root, self.root, "TASK-001", pr,
                self.report if report else None,
            )

    def test_offline_rejects_unmerged_or_unrelated_commit(self):
        offline = SimpleNamespace(returncode=1, stdout="")
        for text in (
            f"DONE\nPR #12 was CLOSED without merge.\nBase commit: {self.sha}\n",
            f"DONE\nPR #12 merged.\nBase commit: {self.sha}\n",
            f"DONE\nPR #12 not merged.\nMerge commit: {self.sha}\n",
            f"DONE\nPR #12 merged.\nMerge commit: {self.sha}\nBLOCKED\n",
        ):
            with self.subTest(text=text):
                self.report.write_text(text)
                self.assertIsNone(self.proof(offline)[0])

    def test_open_and_closed_override_evidence(self):
        for state in ("OPEN", "CLOSED"):
            response = SimpleNamespace(returncode=0, stdout=json.dumps({"state": state}))
            self.assertEqual(self.proof(response)[1], "NOT_MERGED")

    def test_offline_requires_task_bound_matching_evidence_and_ancestor(self):
        offline = SimpleNamespace(returncode=1, stdout="")
        self.assertEqual(self.proof(offline)[0]["source"], "evidence")
        self.assertIsNone(self.proof(offline, report=False)[0])
        self.assertIsNone(self.proof(offline, pr="13")[0])
        self.assertIsNone(self.proof(offline, ancestor=False)[0])
        other = self.root / "other.md"
        other.write_text(self.report.read_text())
        with patch.object(REAPER, "_run", return_value=offline):
            self.assertIsNone(REAPER.hygiene_merge_proof(
                self.root, self.root, "TASK-001", "12", other
            )[0])

    def test_merge_refusal_records_reason_without_deletion(self):
        receipt = self.root / "receipt.jsonl"
        victim = self.root / "TASK-001" / "scratch" / "cache.bin"
        victim.parent.mkdir()
        victim.write_bytes(b"keep")
        with patch.object(REAPER, "hygiene_merge_proof", return_value=(None, "NOT_MERGED")):
            with contextlib.redirect_stderr(io.StringIO()):
                result = REAPER.main(["--repo", str(self.root), "--task", "TASK-001",
                                      "--kos-root", str(self.root), "--apply",
                                      "--hygiene-report", str(receipt)])
        self.assertEqual(result, 2)
        self.assertEqual(victim.read_bytes(), b"keep")
        row = json.loads(receipt.read_text())
        self.assertEqual((row["phase"], row["reason"]), ("refusal", "NOT_MERGED"))

    def test_offline_apply_end_to_end(self):
        repo = self.root / "repo"
        repo.mkdir()
        def git(*args):
            return subprocess.run(["git", "-C", str(repo), *args], check=True,
                                  capture_output=True, text=True).stdout.strip()
        git("init", "-b", "main")
        git("config", "user.name", "Test")
        git("config", "user.email", "test@example.invalid")
        (repo / "tracked").write_text("tracked")
        git("add", "tracked")
        git("commit", "-m", "initial")
        sha = git("rev-parse", "HEAD")
        self.report.write_text(f"DONE\nPR #12 merged.\nMerge commit: {sha}\n")
        scratch = self.root / "TASK-001" / "scratch" / "foo"
        scratch.mkdir(parents=True)
        (scratch / "cache.bin").write_bytes(b"cache")
        (scratch / "keep.md").write_text("keep")
        receipt = self.root / "receipt.jsonl"
        cmd = ["python3", str(SCRIPT), "--repo", str(repo), "--task", "TASK-001",
               "--merged-pr", "12", "--merged-evidence", str(self.report),
               "--gh", str(self.root / "no-gh"), "--kos-root", str(self.root),
               "--derived-data-root", str(self.root / "dd"), "--apply",
               "--hygiene-report", str(receipt)]
        result = subprocess.run(cmd, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertFalse((scratch / "cache.bin").exists())
        self.assertEqual((scratch / "keep.md").read_text(), "keep")
        phases = [json.loads(line)["phase"] for line in receipt.read_text().splitlines()]
        self.assertEqual(phases, ["intent", "outcome", "summary"])

    def test_dirty_worktree_refuses_before_any_layer(self):
        task = self.root / "TASK-001"
        worktree = task / "worktree"
        worktree.mkdir()
        worktrees = [{"path": str(self.root)}, {"path": str(worktree)}]
        with patch.object(REAPER, "hygiene_merge_proof", return_value=({"source": "gh"}, None)), \
             patch.object(REAPER, "list_worktrees", return_value=worktrees), \
             patch.object(REAPER, "is_clean", return_value=False), \
             patch.object(REAPER, "_hygiene_module") as layers, \
             contextlib.redirect_stderr(io.StringIO()):
            result = REAPER.main(["--repo", str(self.root), "--task", "TASK-001", "--merged-pr", "12",
                                  "--kos-root", str(self.root)])
        self.assertEqual(result, 2)
        layers.assert_not_called()

    def test_intent_is_durable_before_action_and_outcome_follows(self):
        task = self.root / "TASK-001"
        receipt = self.root / "receipt.jsonl"
        victim = task / "scratch" / "cache.bin"
        victim.parent.mkdir()
        victim.write_bytes(b"cache")
        observed = []
        def collect(_task, _threshold, _cap, apply, action, *, protected_segments):
            row = {"path": str(victim), "class": "A", "bytes": 5, "decision": "PRUNE"}
            if apply:
                def remove():
                    observed.extend(json.loads(line)["phase"] for line in receipt.read_text().splitlines())
                    victim.unlink()
                action(row, remove)
            return [row]
        modules = {
            "kos_hygiene_artifacts": SimpleNamespace(collect_artifacts=collect),
            "kos_hygiene_derived_data": SimpleNamespace(collect_derived_data=lambda *args: []),
        }
        with patch.object(REAPER, "hygiene_merge_proof", return_value=({"source": "gh"}, None)), \
             patch.object(REAPER, "list_worktrees", return_value=[{"path": str(self.root)}]), \
             patch.object(REAPER, "_hygiene_module", side_effect=lambda name: modules[name]), \
             patch.object(REAPER.os, "fsync", wraps=os.fsync) as fsync, \
             contextlib.redirect_stdout(io.StringIO()):
            result = REAPER.main(["--repo", str(self.root), "--task", "TASK-001", "--merged-pr", "12",
                                  "--kos-root", str(self.root), "--apply", "--hygiene-report", str(receipt)])
        self.assertEqual(result, 0)
        self.assertFalse(victim.exists())
        self.assertEqual(observed, ["intent"])
        self.assertEqual([json.loads(line)["phase"] for line in receipt.read_text().splitlines()],
                         ["intent", "outcome", "summary"])
        self.assertEqual(fsync.call_count, 3)

    def test_sigkill_leaves_durable_intent_matching_filesystem(self):
        # Kill during the second real artifact action, on either side of unlink.
        child = textwrap.dedent("""\
            import importlib.util, os, pathlib, signal, sys
            from types import SimpleNamespace
            from unittest.mock import patch

            script, root, timing = sys.argv[1:]
            spec = importlib.util.spec_from_file_location('reaper_child', script)
            reaper = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(reaper)
            real_module = reaper._hygiene_module
            artifacts = real_module('kos_hygiene_artifacts')
            real_collect = artifacts.collect_artifacts
            count = 0

            def collect(task, threshold, cap, apply, action, *, protected_segments):
                def interrupting_action(row, operation):
                    global count
                    count += 1
                    def interrupted_operation():
                        if count == 2 and timing == 'before':
                            os.kill(os.getpid(), signal.SIGKILL)
                        operation()
                        if count == 2 and timing == 'after':
                            os.kill(os.getpid(), signal.SIGKILL)
                    action(row, interrupted_operation)
                return real_collect(task, threshold, cap, apply, interrupting_action,
                                    protected_segments=protected_segments)

            artifacts.collect_artifacts = collect
            def module(name):
                return artifacts if name == 'kos_hygiene_artifacts' else real_module(name)
            with patch.object(reaper, 'hygiene_merge_proof',
                              return_value=({'source': 'test', 'commit': 'a' * 40}, None)), \\
                 patch.object(reaper, 'list_worktrees', return_value=[{'path': root}]), \\
                 patch.object(reaper, '_hygiene_module', side_effect=module):
                reaper.main(['--repo', root, '--task', 'TASK-001', '--kos-root', root,
                             '--apply', '--hygiene-report', str(pathlib.Path(root) / 'receipt.jsonl')])
            sys.exit(99)
        """)
        for timing in ("before", "after"):
            with self.subTest(timing=timing), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                scratch = root / "TASK-001" / "scratch"
                scratch.mkdir(parents=True)
                first, second = scratch / "a.bin", scratch / "b.bin"
                first.write_bytes(b"first")
                second.write_bytes(b"second")
                result = subprocess.run([sys.executable, "-c", child, str(SCRIPT), str(root), timing],
                                        capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, -signal.SIGKILL, result.stderr)
                rows = [json.loads(line) for line in (root / "receipt.jsonl").read_text().splitlines()]
                self.assertEqual([row["phase"] for row in rows], ["intent", "outcome", "intent"])
                self.assertEqual([Path(row["action"]["path"]).name for row in rows],
                                 ["a.bin", "a.bin", "b.bin"])
                self.assertEqual(rows[1]["result"], "removed")
                self.assertFalse(first.exists())
                self.assertEqual(second.exists(), timing == "before")

    def test_online_merge_requires_consistent_commit_and_main_history(self):
        def response(sha):
            return SimpleNamespace(returncode=0, stdout=json.dumps({
                "state": "MERGED", "mergedAt": "2026-01-01T00:00:00Z",
                "mergeCommit": {"oid": sha},
            }))
        self.assertEqual(self.proof(response(self.sha))[0]["source"], "gh")
        self.assertIsNone(self.proof(response("b" * 40))[0])
        self.assertIsNone(self.proof(response(self.sha), ancestor=False)[0])
        self.assertIsNone(self.proof(response(""))[0])
