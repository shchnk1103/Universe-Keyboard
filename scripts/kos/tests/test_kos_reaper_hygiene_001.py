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

    def test_squash_merged_clean_worktree_is_removed_without_ancestor(self):
        """分支尖端不是 main 的祖先（squash）但 PR 已证明合并、工作区干净 → 清掉。"""
        task = self.root / "TASK-001"
        worktree = task / "worktree"
        worktree.mkdir()
        receipt = self.root / "receipt.jsonl"
        worktrees = [
            {"path": str(self.root), "branch": "main", "is_main": True,
             "locked": False, "bare": False, "prunable": False, "head": "m"},
            {"path": str(worktree), "branch": "feature/squash", "is_main": False,
             "locked": False, "bare": False, "prunable": False, "head": "s"},
        ]
        calls = []

        class Result:
            def __init__(self, stdout="", code=0, stderr=""):
                self.stdout = stdout
                self.returncode = code
                self.stderr = stderr

        def fake_git(repo, *args):
            calls.append(args)
            if args[:2] == ("ls-remote", "--heads"):
                return Result("deadbeef\trefs/heads/main\n")
            if args[:2] == ("rev-parse", "--verify"):
                return Result("deadbeef\n")
            if args[:2] == ("worktree", "remove"):
                worktrees.pop()
                return Result()
            if args[:2] == ("branch", "-d"):
                return Result()
            return Result()

        def ancestor(repo, ref, of_ref):
            # 合并提交在 main 上；分支尖端不是祖先。
            return ref == "c" * 40

        proof = {"source": "gh", "pr": "12", "commit": "c" * 40}
        with patch.object(REAPER, "hygiene_merge_proof", return_value=(proof, None)), \
             patch.object(REAPER, "list_worktrees", side_effect=lambda repo: list(worktrees)), \
             patch.object(REAPER, "is_clean", return_value=True), \
             patch.object(REAPER, "is_ancestor", side_effect=ancestor), \
             patch.object(REAPER, "git", side_effect=fake_git), \
             patch.object(REAPER, "resolve_default_branch", return_value="main"), \
             patch.object(REAPER, "_hygiene_module") as layers, \
             contextlib.redirect_stdout(io.StringIO()):
            layers.return_value.collect_artifacts.return_value = []
            layers.return_value.collect_derived_data.return_value = []
            code = REAPER.main([
                "--repo", str(self.root), "--task", "TASK-001", "--merged-pr", "12",
                "--kos-root", str(self.root), "--apply", "--hygiene-report", str(receipt),
            ])
        self.assertEqual(code, 0)
        self.assertIn(("worktree", "remove", str(worktree)), calls)
        self.assertIn(("branch", "-d", "feature/squash"), calls)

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


class HygieneMergeProofEvidenceTests(unittest.TestCase):
    """D1-D3: base+merge quoting, squash reachability and the clean-merge phrase.

    These cases consult real git history, so each one runs against a temporary
    repository instead of a patched `is_ancestor`. The fixture has three useful
    commits: `base` and `merge` are both reachable from `origin/main`, and the
    local `main` deliberately lags at `base`; `side` is reachable from nothing.
    """

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        reports = self.root / "TASK-001" / "reports"
        reports.mkdir(parents=True)
        self.report = reports / "publish.md"
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.git("init", "-b", "main")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.invalid")
        (self.repo / "a").write_text("a")
        self.git("add", "a")
        self.git("commit", "-m", "base")
        self.base = self.git("rev-parse", "HEAD")
        (self.repo / "b").write_text("b")
        self.git("add", "b")
        self.git("commit", "-m", "merge")
        self.merge = self.git("rev-parse", "HEAD")
        # origin/main already has the merge; local main still points at base.
        self.git("update-ref", "refs/remotes/origin/main", self.merge)
        self.git("update-ref", "refs/heads/main", self.base)
        tree = self.git("rev-parse", "HEAD^{tree}")
        self.side = self.git("commit-tree", tree, "-m", "side")
        self.other = self.git("commit-tree", tree, "-m", "other")

    def git(self, *args):
        return subprocess.run(["git", "-C", str(self.repo), *args], check=True,
                              capture_output=True, text=True).stdout.strip()

    def proof(self, text, response=None):
        """Run the proof against real git.

        `is_ancestor` goes through the same `_run` helper as the gh call, so the
        offline case points `gh_bin` at a path that does not exist instead of
        patching `_run` — that keeps the reachability check honest. The one case
        that needs a GitHub answer patches `_run` on purpose: it only asserts a
        refusal that happens before reachability is consulted.
        """
        self.report.write_text(text, encoding="utf-8")
        offline = SimpleNamespace(returncode=1, stdout="")
        if response is None:
            return REAPER.hygiene_merge_proof(
                self.repo, self.root, "TASK-001", "12", self.report,
                gh_bin=str(self.root / "no-gh"))
        with patch.object(REAPER, "_run", return_value=response):
            return REAPER.hygiene_merge_proof(
                self.repo, self.root, "TASK-001", "12", self.report,
                gh_bin=str(self.root / "no-gh"))

    def test_base_plus_merge_prefers_the_reachable_commit(self):
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"base commit: {self.side}\nmerge commit: {self.merge}\n")
        self.assertIsNone(problem)
        self.assertEqual(proof["commit"], self.merge)
        self.assertNotEqual(proof["commit"], self.side)

    def test_base_plus_merge_with_no_reachable_commit_is_refused(self):
        # The report names `other` as the merge; that label is trusted, so the
        # refusal is about the labelled commit not being on main.
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"base commit: {self.side}\nmerge commit: {self.other}\n")
        self.assertIsNone(proof)
        self.assertEqual(problem, "merge commit not in main")

    def test_labelled_merge_wins_when_base_is_also_reachable(self):
        # F1: the ordinary report. The base is an ancestor of origin/main (it is
        # where the branch was cut), so both SHAs are reachable and a
        # reachability count cannot separate them. The label must decide.
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"base commit: {self.base}\nmerge commit: {self.merge}\n")
        self.assertIsNone(problem, problem)
        self.assertEqual(proof["commit"], self.merge)

    def test_labelled_merge_is_read_before_the_sha_too(self):
        for tail in (f"merge commit {self.merge}\n",
                     f"{self.merge} is the merge commit\n",
                     f"mergeCommit: `{self.merge}`\n"):
            with self.subTest(tail=tail):
                proof, problem = self.proof(
                    "DONE\nPR #12 squash merged.\n"
                    f"base commit: {self.base}\n" + tail)
                self.assertIsNone(problem, problem)
                self.assertEqual(proof["commit"], self.merge)

    def test_labelled_but_unreachable_merge_is_refused(self):
        # The base is on main, the labelled merge is not: the gate exists for
        # exactly this shape, so the label must not be swapped for a reachable
        # candidate.
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"base commit: {self.base}\nmerge commit: {self.other}\n")
        self.assertIsNone(proof)
        self.assertEqual(problem, "merge commit not in main")

    def test_no_label_two_reachable_commits_are_refused(self):
        # code-r3 accepted this by picking the reachable one; D13 refuses it.
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"commits {self.base} and {self.merge}\n")
        self.assertIsNone(proof)
        self.assertEqual(problem, "missing explicit merge evidence")

    def test_no_label_one_reachable_one_dangling_is_refused(self):
        # Reversed on purpose. This case used to be accepted; an unlabelled SHA
        # is not a statement that this commit is the merge, so it no longer
        # authorises a cleanup even when it happens to be on main.
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"commits {self.side} and {self.merge}\n")
        self.assertIsNone(proof)
        self.assertEqual(problem, "missing explicit merge evidence")

    def test_no_label_single_sha_is_refused(self):
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"base commit: {self.merge}\n")
        self.assertIsNone(proof)
        self.assertEqual(problem, "missing explicit merge evidence")

    def test_two_distinct_labelled_commits_are_contradictory(self):
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"merge commit: {self.base}\nsquash merge commit: {self.merge}\n")
        self.assertIsNone(proof)
        self.assertIn("contradictory evidence", problem)
        self.assertIn("2 distinct", problem)

    def test_same_commit_labelled_twice_is_not_a_contradiction(self):
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"merge commit: {self.merge}\nsquash merge commit: {self.merge}\n")
        self.assertIsNone(problem, problem)
        self.assertEqual(proof["commit"], self.merge)

    def test_clean_merge_phrase_is_not_a_contradiction(self):
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"merge commit: {self.merge}\nno merge conflicts\n")
        self.assertIsNone(problem, problem)
        self.assertEqual(proof["commit"], self.merge)

    def test_unmerged_is_still_refused(self):
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"merge commit: {self.merge}\nleft unmerged by mistake\n")
        self.assertIsNone(proof)
        self.assertEqual(problem, "contradictory evidence")

    def test_blocked_first_line_is_still_refused(self):
        proof, problem = self.proof(
            "BLOCKED\n"
            f"PR #12 squash merged.\nmerge commit: {self.merge}\n")
        self.assertIsNone(proof)
        self.assertEqual(problem, "evidence is not terminal")

    def test_open_pr_overrides_supplied_evidence(self):
        response = SimpleNamespace(returncode=0, stdout=json.dumps({"state": "OPEN"}))
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"merge commit: {self.merge}\n", response=response)
        self.assertIsNone(proof)
        self.assertEqual(problem, "NOT_MERGED")

    def test_squash_merge_reachable_only_from_origin_main(self):
        # The fixture's whole point: local main lags, so a check against "main"
        # alone would refuse a merge that really happened.
        self.assertFalse(REAPER.is_ancestor(self.repo, self.merge, "main"))
        self.assertTrue(REAPER.is_ancestor(self.repo, self.merge, "origin/main"))
        proof, problem = self.proof(
            "DONE\nPR #12 squash merged.\n"
            f"merge commit: {self.merge}\n")
        self.assertIsNone(problem, problem)
        self.assertEqual(proof["commit"], self.merge)


if __name__ == "__main__":
    unittest.main()
