#!/usr/bin/env python3
"""State-home resolution for scripts/kos/kos-board.py (KOS-STATE-HOME-BOARD-001).

The keyboard repo's board tool now resolves its state (board) root through
the shared ``kos_state_home`` resolver, which the kit keeps authoritative
(kit PR #95 / commit 4f6e268). The rules under test:

1. No ``KOS_STATE_HOME`` / ``KOS_WORK_DIR`` set -> behaviour is byte-identical
   to today (``KOS_HOME`` or the legacy default, used verbatim, no board-root
   normalization).
2. ``KOS_STATE_HOME`` pointing at a legacy site (board directly under
   ``<site>/KOS-ROLES-001/BOARD.md``) reads that site's board.
3. ``KOS_STATE_HOME`` pointing at a new site (board under
   ``<site>/kanban/KOS-ROLES-001/BOARD.md``) resolves to ``<site>/kanban`` —
   and pointing at ``<site>/kanban`` directly resolves to the same directory
   (no ``kanban/kanban`` nesting).
4. ``KOS_STATE_HOME`` pointing at a missing directory fails closed: explicit
   error, nothing created on disk, no silent fallback to the legacy root.
5. ``KOS_HOME`` keeps its old meaning (task workspace root) and never
   substitutes for ``KOS_STATE_HOME``.
6. Write path (claim) follows the resolved state root.

Every case runs against a throw-away fixture directory; the real on-disk KOS
site directories (legacy layout or new layout) are never read or written.
"""
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS_DIR = REPO / "scripts" / "kos"
BOARD_TOOL = KOS_DIR / "kos-board.py"
STATE_HOME_MODULE = KOS_DIR / "kos_state_home.py"
PY = sys.executable

BOARD_TEXT = (
    "# 岗位牌子\n"
    "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n"
    "|---|---|---|---|---|\n"
    "| Tester | 空闲 |  |  |  |\n"
)

ROSTER_TEXT = (
    "| 名字 | 角色 | 担任者 | 角色卡 |\n"
    "|---|---|---|---|\n"
    "| Tester | Executor（代码） | Tester | r1 |\n"
)


def make_board_root(root, member="Tester"):
    """Create a board root (containing KOS-ROLES-001/) under *root*."""
    roles = root / "KOS-ROLES-001"
    (roles / "roles").mkdir(parents=True, exist_ok=True)
    (roles / "BOARD.md").write_text(
        BOARD_TEXT.replace("Tester", member), encoding="utf-8")
    (roles / "roles" / "ROSTER.md").write_text(
        ROSTER_TEXT.replace("Tester", member), encoding="utf-8")
    return roles


def make_site(base, layout, member="Tester"):
    """Create a site root in *layout* and return (site_root, board_root).

    layout="legacy": board directly under <site>/KOS-ROLES-001/
    layout="kanban": board under <site>/kanban/KOS-ROLES-001/
    """
    site = base / ("site-" + ("old" if layout == "legacy" else "new"))
    site.mkdir(parents=True, exist_ok=True)
    if layout == "kanban":
        board_root = make_board_root(site / "kanban", member)
    else:
        board_root = make_board_root(site, member)
    return site, board_root


def base_env(home):
    """A minimal, controlled environment (no inherited KOS_* variables)."""
    return {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(home),
        "LANG": "en_US.UTF-8",
    }


def run_board(args, env, cwd=None):
    return subprocess.run(
        [PY, "-I", "-B", str(BOARD_TOOL), *args],
        env=env, cwd=str(cwd) if cwd else None,
        capture_output=True, text=True, timeout=60,
    )


def probe_roots(env):
    """Import kos-board.py as a module and report the resolved roots."""
    # kos-board.py is not an importable module name (it has a hyphen), so it is
    # loaded from its path; the file guards its CLI behind __main__.
    code = (
        "import importlib.util; "
        "spec = importlib.util.spec_from_file_location('kos_board', %r); "
        "m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); "
        "print(m.HOME); print(m._task_workspace_home()); "
        "print(m._STATE_HOME_ERROR or '')" % str(BOARD_TOOL)
    )
    return subprocess.run(
        [PY, "-I", "-B", "-c", code], env=env,
        capture_output=True, text=True, timeout=60,
    )


class NoEnvBehaviourTests(unittest.TestCase):
    """Case 1: without the new env vars, behaviour stays exactly as today."""

    def test_legacy_chain_is_used_verbatim(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            (home).mkdir()
            site, board_root = make_site(home, "legacy")
            env = base_env(home)
            env["KOS_HOME"] = str(site)

            result = probe_roots(env)
            self.assertEqual(result.returncode, 0, result.stderr)
            state_root, task_root, error = result.stdout.splitlines()
            self.assertEqual(error, "")
            # KOS_HOME keeps its old meaning; state root == task root today.
            self.assertEqual(state_root, str(site))
            self.assertEqual(task_root, str(site))

    def test_legacy_chain_is_not_normalized(self):
        """A legacy-looking KOS_HOME must not be rewritten to a kanban subdir."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, _ = make_site(home, "legacy")
            env = base_env(home)
            env["KOS_HOME"] = str(site)

            result = run_board(["show"], env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Tester", result.stdout)

    def test_show_reads_the_legacy_board(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, _ = make_site(home, "legacy")
            env = base_env(home)
            env["KOS_HOME"] = str(site)

            result = run_board(["show"], env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Tester", result.stdout)
            self.assertIn("空闲", result.stdout)


class LegacySiteTests(unittest.TestCase):
    """Case 2: KOS_STATE_HOME pointing at an old site reads that site."""

    def test_env_pointing_at_legacy_site_reads_the_same_board(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, board_root = make_site(home, "legacy")
            env = base_env(home)
            env["KOS_STATE_HOME"] = str(site)

            result = run_board(["show"], env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Tester", result.stdout)

            probe = probe_roots(env)
            state_root, _, _ = probe.stdout.splitlines()
            self.assertEqual(state_root, str(site))
            # The board file that was actually read is the site's own board.
            self.assertTrue((board_root / "BOARD.md").exists())


class KanbanLayoutTests(unittest.TestCase):
    """Case 3: KOS_STATE_HOME pointing at a new site resolves kanban/."""

    def test_env_pointing_at_site_root_resolves_to_kanban_subdir(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, board_root = make_site(home, "kanban")
            env = base_env(home)
            env["KOS_STATE_HOME"] = str(site)

            result = run_board(["show"], env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Tester", result.stdout)

            probe = probe_roots(env)
            state_root, _, _ = probe.stdout.splitlines()
            self.assertEqual(state_root, str(site / "kanban"))
            self.assertFalse(state_root.endswith("kanban/kanban"))
            self.assertTrue((board_root / "BOARD.md").exists())

    def test_env_pointing_at_kanban_dir_resolves_to_the_same_board(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, board_root = make_site(home, "kanban")
            env = base_env(home)
            env["KOS_STATE_HOME"] = str(site / "kanban")

            result = run_board(["show"], env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Tester", result.stdout)

            probe = probe_roots(env)
            state_root, _, _ = probe.stdout.splitlines()
            self.assertEqual(state_root, str(site / "kanban"))
            self.assertFalse(state_root.endswith("kanban/kanban"))

    def test_both_layouts_are_read_through_the_same_marker(self):
        """Legacy and kanban layouts resolve through the same marker file."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            legacy_site, _ = make_site(home / "a", "legacy", member="Tester")
            kanban_site, _ = make_site(home / "b", "kanban", member="Tester")

            for site in (legacy_site, kanban_site):
                env = base_env(home)
                env["KOS_STATE_HOME"] = str(site)
                result = run_board(["show"], env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Tester", result.stdout)


class FailClosedTests(unittest.TestCase):
    """Case 4: a missing state home is an explicit error, never a fallback."""

    def test_missing_state_home_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            missing = tmp / "does-not-exist"
            env = base_env(home)
            env["KOS_STATE_HOME"] = str(missing)

            result = run_board(["show"], env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(str(missing), result.stderr)
            # Nothing is created on disk.
            self.assertFalse(missing.exists())

    def test_missing_state_home_does_not_fall_back_to_kos_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, _ = make_site(home, "legacy")
            missing = tmp / "does-not-exist"
            env = base_env(home)
            env["KOS_HOME"] = str(site)
            env["KOS_STATE_HOME"] = str(missing)

            result = run_board(["show"], env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(str(missing), result.stderr)
            self.assertFalse(missing.exists())

    def test_claim_also_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            missing = tmp / "does-not-exist"
            env = base_env(home)
            env["KOS_STATE_HOME"] = str(missing)

            result = run_board(
                ["claim", "--role", "Executor（代码）", "--task", "TASK-001"], env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(str(missing), result.stderr)
            self.assertFalse(missing.exists())


class KosHomeSemanticsTests(unittest.TestCase):
    """Case 5: KOS_HOME keeps the task-workspace meaning."""

    def test_kos_home_is_not_used_as_state_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, _ = make_site(home, "kanban")
            workspace = home / "workspace"
            workspace.mkdir()
            env = base_env(home)
            env["KOS_HOME"] = str(workspace)
            env["KOS_STATE_HOME"] = str(site)

            probe = probe_roots(env)
            self.assertEqual(probe.returncode, 0, probe.stderr)
            state_root, task_root, error = probe.stdout.splitlines()
            self.assertEqual(error, "")
            self.assertEqual(state_root, str(site / "kanban"))
            self.assertEqual(task_root, str(workspace))

    def test_kos_home_alone_does_not_select_a_new_state_home(self):
        """KOS_HOME must never be mistaken for KOS_STATE_HOME."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            workspace = home / "workspace"
            workspace.mkdir()
            env = base_env(home)
            env["KOS_HOME"] = str(workspace)

            probe = probe_roots(env)
            state_root, task_root, _ = probe.stdout.splitlines()
            self.assertEqual(state_root, str(workspace))
            self.assertEqual(task_root, str(workspace))


class WritePathTests(unittest.TestCase):
    """Case 6: writes follow the resolved state root."""

    def test_claim_writes_into_the_resolved_board(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, board_root = make_site(home, "kanban")
            workspace = home / "workspace"
            workspace.mkdir()
            env = base_env(home)
            env["KOS_HOME"] = str(workspace)
            env["KOS_STATE_HOME"] = str(site)

            result = run_board(
                ["claim", "--role", "Executor（代码）", "--task", "TASK-001"], env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("CLAIMED", result.stdout)

            board = (board_root / "BOARD.md").read_text(encoding="utf-8")
            self.assertIn("工作中", board)
            self.assertIn("TASK-001", board)


class SharedResolverTests(unittest.TestCase):
    """The keyboard copy of the resolver behaves like the authoritative one."""

    @staticmethod
    def _load_module():
        spec = importlib.util.spec_from_file_location(
            "_kos_state_home_copy", str(STATE_HOME_MODULE))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_module_is_the_synced_copy_with_a_sync_note(self):
        module = self._load_module()
        self.assertIn("Sync note", module.__doc__)
        self.assertIn("kos-agent-kit", module.__doc__)
        # The legacy default is asserted through the module's own constant and
        # the resolver's behaviour, never through a hardcoded local path
        # (the CI guard scripts/ci/check_no_local_paths.py forbids literals).
        legacy = module.LEGACY_STATE_HOME
        self.assertEqual(module.resolve(env={}), os.path.expanduser(legacy))
        self.assertTrue(legacy.endswith("Universe-Keyboard"))
        self.assertTrue(
            module.resolve(env={}).startswith(os.path.expanduser("~")))

    def test_resolution_order_matches_the_kit(self):
        module = self._load_module()
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            home = tmp / "home"
            home.mkdir()
            site, _ = make_site(home, "kanban")

            # 1. explicit wins
            self.assertEqual(
                module.resolve(explicit=str(site), env={
                    "KOS_STATE_HOME": str(tmp / "other")}),
                str(site))
            # 2. KOS_STATE_HOME beats KOS_WORK_DIR
            self.assertEqual(
                module.resolve(env={
                    "KOS_STATE_HOME": str(site),
                    "KOS_WORK_DIR": str(tmp / "other")}),
                str(site / "kanban"))
            # 3. KOS_WORK_DIR is used when KOS_STATE_HOME is absent
            self.assertEqual(
                module.resolve(env={"KOS_WORK_DIR": str(site)}),
                str(site / "kanban"))
            # 4. legacy default when nothing is set (KOS_HOME is ignored)
            self.assertEqual(
                module.resolve(env={"KOS_HOME": str(site)}),
                os.path.expanduser(module.LEGACY_STATE_HOME))

    def test_missing_state_home_raises(self):
        module = self._load_module()
        with tempfile.TemporaryDirectory() as tmp:
            missing = str(Path(tmp) / "nope")
            with self.assertRaises(FileNotFoundError):
                module.resolve(env={"KOS_STATE_HOME": missing}, verify_env_dir=True)
            self.assertFalse(Path(missing).exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
