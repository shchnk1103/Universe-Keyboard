"""KOS-QUEUE-ROOT-FAILCLOSED-001: a missing QUEUE.json is an error, never an empty table.

Lead bug: `save()` used to `makedirs()` the resolved root, so a wrong
`KOS_HOME` silently forked a second, empty register. Every subcommand except
the explicit `init` must now fail closed (exit 2) without touching the disk.
"""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
QUEUE = ROOT / "scripts" / "kos" / "kos-q.py"


def run(args, env=None):
    """Run kos-q.py with the queue env stripped, then apply the test's overrides."""
    merged = os.environ.copy()
    for key in ("KOS_QUEUE_ROOT", "KOS_HOME", "KOS_PROJECT", "KOS_QUEUE_INIT"):
        merged.pop(key, None)
    if env:
        merged.update(env)
    return subprocess.run(
        ["python3", "-I", "-B", str(QUEUE), *args],
        capture_output=True, text=True, env=merged,
    )


class MissingQueueFailsClosedTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        self.home = self.base / "home"
        # 空的 KOS_HOME：默认解析到 home/Universe-Keyboard，那里没有 QUEUE.json
        self.home.mkdir()
        self.env = {"KOS_HOME": str(self.home)}

    def tearDown(self):
        self.tmp.cleanup()

    def assert_fails_closed(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        # 同一份报错必须点名绝对路径、三个环境变量、修法与退役副本
        self.assertIn(str(self.home / "Universe-Keyboard" / "QUEUE.json"),
                      result.stderr)
        for token in ("KOS_QUEUE_ROOT", "KOS_HOME", "KOS_PROJECT", "init"):
            self.assertIn(token, result.stderr)
        self.assertIn("scripts/kos/kos-q.py", result.stderr)
        self.assertIn("退役", result.stderr)

    def test_every_read_only_command_fails_closed(self):
        for args in (["digest"], ["list"], ["list", "queue"], ["render"],
                     ["show", "ANY"], ["gate", "ANY"]):
            with self.subTest(args=args):
                self.assert_fails_closed(run(args, self.env))
                # 关键回归：绝不落一份空表，也不建目录
                self.assertFalse((self.home / "Universe-Keyboard").exists())

    def test_write_commands_fail_closed_too(self):
        for args in (["add", "TASK-A", "--title", "x"],
                     ["set", "TASK-A", "--state", "y"],
                     ["inbox", "later"]):
            with self.subTest(args=args):
                self.assert_fails_closed(run(args, self.env))
                self.assertFalse((self.home / "Universe-Keyboard").exists())

    def test_exit_code_is_two(self):
        result = run(["digest"], self.env)
        self.assertEqual(result.returncode, 2, result.stderr)

    def test_gate_missing_queue_fails_closed(self):
        result = run(["gate", "SOME-TASK"], self.env)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse((self.home / "Universe-Keyboard").exists())


class InitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        self.root = self.base / "root"
        self.env = {"KOS_QUEUE_ROOT": str(self.root)}

    def tearDown(self):
        self.tmp.cleanup()

    def test_init_creates_queue_with_expected_shape(self):
        result = run(["init"], self.env)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads((self.root / "QUEUE.json").read_text(encoding="utf-8"))
        self.assertEqual(data, {"focus": "", "items": []})
        # 初始化同样留下日志与视图，后续命令才有完整容器
        self.assertTrue((self.root / "QUEUE-LOG.md").is_file())
        self.assertTrue((self.root / "PRIORITY.md").is_file())

    def test_init_refuses_to_clobber_existing_queue(self):
        self.assertEqual(run(["init"], self.env).returncode, 0)
        self.assertEqual(run(["add", "TASK-A", "--title", "a"], self.env).returncode, 0)
        before = (self.root / "QUEUE.json").read_bytes()
        again = run(["init"], self.env)
        self.assertNotEqual(again.returncode, 0)
        self.assertEqual((self.root / "QUEUE.json").read_bytes(), before)


class HappyPathTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        self.root = self.base / "root"
        self.root.mkdir()
        self.env = {"KOS_QUEUE_ROOT": str(self.root)}

    def tearDown(self):
        self.tmp.cleanup()

    def test_explicit_root_round_trip(self):
        self.assertEqual(run(["init"], self.env).returncode, 0)
        added = run(["add", "TASK-A", "--title", "one", "--rank", "1"], self.env)
        self.assertEqual(added.returncode, 0, added.stderr)
        listed = run(["list", "queue"], self.env)
        self.assertEqual(listed.returncode, 0, listed.stderr)
        self.assertIn("TASK-A", listed.stdout)
        digested = run(["digest"], self.env)
        self.assertEqual(digested.returncode, 0, digested.stderr)

    def test_home_project_resolution_after_init(self):
        home = self.base / "home"
        env = {"KOS_HOME": str(home), "KOS_PROJECT": "Proj"}
        self.assertEqual(run(["init"], env).returncode, 0)
        self.assertTrue((home / "Proj" / "QUEUE.json").is_file())
        self.assertEqual(run(["digest"], env).returncode, 0)


if __name__ == "__main__":
    unittest.main()
