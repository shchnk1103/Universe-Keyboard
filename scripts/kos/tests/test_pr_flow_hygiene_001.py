import json
import unittest
from unittest import mock

import test_pr_flow as existing


FLOW = existing.FLOW


class HygieneTests(unittest.TestCase):
    setUp = existing.LandAutoCleanupTests.setUp
    tearDown = existing.LandAutoCleanupTests.tearDown
    _land = existing.LandAutoCleanupTests._land
    _happy_queue = existing.LandAutoCleanupTests._happy_queue
    _write_stub = existing.LandAutoCleanupTests._write_stub
    def _hygiene_queue(self, code=0):
        queue = self._happy_queue()
        queue.steps[-1] = (lambda argv: str(self.tool) in argv, FLOW.Result(code))
        return queue

    def test_merged_runs_hygiene_once_with_receipt(self):
        self.tool.touch()
        runner = self._hygiene_queue()
        code = FLOW.main(self._land([
            "--merge", "--task-id", "KOS-DEMO-001", "--hygiene-tool", str(self.tool),
        ]), runner=runner)
        self.assertEqual(code, 0)
        calls = [c for c in runner.calls if str(self.tool) in c]
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][2:], ["--repo", "/main", "--task", "KOS-DEMO-001", "--merged-pr", "266",
                                      "--apply", "--json", "--hygiene-report",
                                      str(self.logs / "hygiene-KOS-DEMO-001.json")])
        self.assertEqual(json.loads((self.logs / "land-266.json").read_text())["status"], "merged")

    def test_hygiene_failure_preserves_merged(self):
        self.tool.touch()
        runner = self._hygiene_queue(2)
        clock = existing._Clock()
        with mock.patch.object(FLOW, "_WAIT_CLOCK", clock):
            code = FLOW.main(self._land([
                "--merge", "--task-id", "KOS-DEMO-001", "--hygiene-tool", str(self.tool),
            ]), runner=runner)
        self.assertEqual(code, 0)
        self.assertTrue(any("hygiene-warning:" in line for line in clock.prints))
        self.assertEqual(json.loads((self.logs / "land-266.json").read_text())["status"], "merged")

    def test_dry_run_skips_hygiene(self):
        self.tool.touch()
        runner = existing.Queue([(existing.has("pr", "view"), existing._view())])
        self.assertEqual(FLOW.main(self._land([
            "--dry-run", "--task-id", "KOS-DEMO-001", "--hygiene-tool", str(self.tool),
        ]), runner=runner), 0)
        self.assertFalse(any(str(self.tool) in c for c in runner.calls))

    def test_explicit_cleanup_uses_new_hygiene_receipt_outcomes(self):
        self.tool.touch()
        runner = self._hygiene_queue()
        runner.steps.append((existing.has("ls-remote"), existing.ok()))
        original_run = runner.run
        worktree = str(self.root / "worktree")

        def run(argv, **kwargs):
            result = original_run(argv, **kwargs)
            if str(self.tool) in argv:
                receipt = self.logs / "hygiene-KOS-DEMO-001.json"
                with receipt.open("a") as stream:
                    for kind, path in (("worktree", worktree), ("branch", "feature/x")):
                        stream.write(json.dumps({"phase": "outcome", "task": "KOS-DEMO-001",
                                                 "result": "removed", "action": {"class": kind, "path": path}}) + "\n")
            return result

        runner.run = run
        code = FLOW.main(self._land([
            "--merge", "--task-id", "KOS-DEMO-001", "--hygiene-tool", str(self.tool),
            "--cleanup-worktree", worktree, "--cleanup-branch", "feature/x",
        ]), runner=runner)
        self.assertEqual(code, 0)
        self.assertFalse(any("worktree" in call and "remove" in call for call in runner.calls))
        self.assertFalse(any("branch" in call and "-d" in call for call in runner.calls))
        self.assertEqual(json.loads((self.logs / "land-266.json").read_text())["status"], "merged")
        self.assertLess(next(i for i, call in enumerate(runner.calls) if "--ff-only" in call),
                        next(i for i, call in enumerate(runner.calls) if str(self.tool) in call))

    def test_old_receipt_outcomes_do_not_authorize_skipping_cleanup(self):
        self.tool.touch()
        self.logs.mkdir(parents=True)
        receipt = self.logs / "hygiene-KOS-DEMO-001.json"
        receipt.write_text(json.dumps({"phase": "outcome", "task": "KOS-DEMO-001",
                                       "result": "removed", "action": {"class": "worktree", "path": "/wt"}}) + "\n")
        args = FLOW._parser().parse_args(self._land([
            "--merge", "--task-id", "KOS-DEMO-001", "--hygiene-tool", str(self.tool),
        ]))
        runner = existing.Queue([(lambda argv: str(self.tool) in argv, FLOW.Result(0))])
        self.assertEqual(FLOW._run_hygiene(args, runner), set())

    def test_partial_hygiene_does_not_delete_branch_again(self):
        self.tool.touch()
        runner = self._hygiene_queue(1)
        original_run = runner.run
        worktree = str(self.root / "worktree")

        def run(argv, **kwargs):
            result = original_run(argv, **kwargs)
            if str(self.tool) in argv:
                receipt = self.logs / "hygiene-KOS-DEMO-001.json"
                receipt.write_text(json.dumps({"phase": "outcome", "task": "KOS-DEMO-001",
                                               "result": "removed", "action": {"class": "worktree", "path": worktree}}) + "\n")
            return result

        runner.run = run
        code = FLOW.main(self._land([
            "--merge", "--task-id", "KOS-DEMO-001", "--hygiene-tool", str(self.tool),
            "--cleanup-worktree", worktree, "--cleanup-branch", "feature/x",
        ]), runner=runner)
        self.assertEqual(code, 1)
        self.assertFalse(any("branch" in call and "-d" in call for call in runner.calls))
        self.assertEqual(json.loads((self.logs / "land-266.json").read_text())["status"], "cleanup-stopped")

    def test_no_hygiene_restores_legacy_cleanup(self):
        self._write_stub()
        runner = self._happy_queue()
        self.assertEqual(FLOW.main(self._land([
            "--merge", "--task-id", "KOS-DEMO-001", "--no-hygiene",
            "--cleanup-tool", str(self.tool),
        ]), runner=runner), 0)
        self.assertEqual(sum(str(self.tool) in c for c in runner.calls), 1)
