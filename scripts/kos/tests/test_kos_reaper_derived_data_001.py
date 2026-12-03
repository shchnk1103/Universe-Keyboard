"""DerivedData ownership must authorize every removal."""
import importlib.util
import os
from pathlib import Path
import plistlib
import tempfile
import time
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "kos_hygiene_derived_data.py"
SPEC = importlib.util.spec_from_file_location("hygiene_dd", SCRIPT)
DD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(DD)


class DerivedDataTests(unittest.TestCase):
    def test_mutation_after_intent_prevents_removal(self):
        for mutation in ("freshness", "owner", "identity"):
            with self.subTest(mutation=mutation), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                kos = root / "kos"
                worktree = kos / "TASK-001" / "worktree"
                main = root / "main"
                main.mkdir()
                dd = root / "derived"
                dd.mkdir()
                directory = dd / "Universe_Keyboard-test"
                directory.mkdir()
                info = directory / "info.plist"
                info.write_bytes(plistlib.dumps({"WorkspacePath": str(worktree / "App.xcodeproj")}))
                old = time.time() - 7200
                os.utime(info, (old, old))
                os.utime(directory, (old, old))
                original = info.read_bytes()
                outcomes = []

                def action(row, operation):
                    # Simulate state changing after the durable intent record.
                    if mutation == "freshness":
                        os.utime(info, None)
                    elif mutation == "owner":
                        info.write_bytes(plistlib.dumps({"WorkspacePath": str(main / "App.xcodeproj")}))
                    else:
                        directory.rename(dd / "old")
                        directory.mkdir()
                        (directory / "info.plist").write_bytes(original)
                        os.utime(directory / "info.plist", (old, old))
                        os.utime(directory, (old, old))
                    try:
                        operation()
                    except Exception:
                        outcomes.append("ERROR")
                    else:
                        outcomes.append(row["decision"])

                with patch.object(DD.shutil, "rmtree") as remove:
                    rows = DD.collect_derived_data(dd, "Universe Keyboard", kos, worktree,
                                                   main, 30, True, action)
                remove.assert_not_called()
                self.assertEqual(outcomes, ["ERROR"])
                self.assertEqual(rows[0]["decision"], "KEEP")
                self.assertTrue(rows[0]["reason"])

    def test_orphan_only_and_exact_task_ownership(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            kos = root / "kos"
            worktree = kos / "TASK-001" / "worktree"
            main = root / "main"
            main.mkdir()
            dd = root / "derived"
            dd.mkdir()
            def make(name, owner):
                directory = dd / ("Universe_Keyboard-" + name)
                directory.mkdir()
                info = directory / "info.plist"
                with info.open("wb") as stream:
                    plistlib.dump({"WorkspacePath": str(owner / "App.xcodeproj")}, stream)
                old = time.time() - 7200
                os.utime(info, (old, old))
                os.utime(directory, (old, old))
                return directory
            orphan = make("orphan", worktree)
            other = make("other", kos / "TASK-002" / "worktree")
            protected = make("main", main)
            unknown = dd / "Universe_Keyboard-unknown"
            unknown.mkdir()
            actions = []
            def action(row, operation):
                actions.append(row["dir"])
                operation()
            rows = DD.collect_derived_data(dd, "Universe Keyboard", kos, worktree,
                                           main, 30, True, action)
            self.assertFalse(orphan.exists())
            self.assertTrue(other.exists())
            self.assertTrue(protected.exists())
            self.assertTrue(unknown.exists())
            self.assertEqual(len(actions), 1)
            self.assertEqual(next(r for r in rows if r["dir"] == str(unknown))["decision"], "UNKNOWN")
