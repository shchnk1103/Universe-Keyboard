"""Parent-reports exclusion and phase1b full-repo leak decisions."""

import importlib.util
import os
import time
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "kos-reaper.py"
SPEC = importlib.util.spec_from_file_location("kos_reaper_temp", SCRIPT)
REAPER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REAPER)


class ReportsExclusionTests(unittest.TestCase):
    def test_worktree_is_not_shielded_by_parent_reports(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            task = Path(tmp) / "TASK-001"
            reports = task / "reports"
            worktree = task / "worktree"
            reports.mkdir(parents=True)
            worktree.mkdir()
            self.assertIsNone(REAPER.excluded_reason(worktree))
            self.assertIsNotNone(REAPER.excluded_reason(task))


class TempRepoLeakTests(unittest.TestCase):
    def test_old_idle_clean_copy_is_removable_and_dirty_is_kept(self):
        import tempfile
        now = time.time()
        old = now - 5 * 86400
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            stale = root / "phase1b-rollout-old"
            dirty = root / "phase1b-rollout-dirty"
            young = root / "phase1b-rollout-young"
            busy = root / "phase1b-rollout-busy"
            for path in (stale, dirty, young, busy):
                path.mkdir()
            os.utime(stale, (old, old))
            os.utime(dirty, (old, old))
            os.utime(busy, (old, old))

            def status(path):
                return "dirty" if path.name.endswith("dirty") else ""

            rows = REAPER.scan_temp_repo_leaks(
                [root], now=now, occupied_cwds=[str(busy.resolve())], status_fn=status)
            by_name = {Path(row["path"]).name: row["decision"] for row in rows}
            self.assertEqual(by_name["phase1b-rollout-old"], REAPER.REMOVE)
            self.assertEqual(by_name["phase1b-rollout-dirty"], REAPER.KEEP)
            self.assertEqual(by_name["phase1b-rollout-young"], REAPER.KEEP)
            self.assertEqual(by_name["phase1b-rollout-busy"], REAPER.KEEP)

            removed = REAPER.apply_temp_repo_leaks(rows)
            self.assertEqual(removed, [str(stale)])
            self.assertFalse(stale.exists())
            self.assertTrue(dirty.exists())
