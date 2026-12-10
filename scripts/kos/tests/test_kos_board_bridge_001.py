#!/usr/bin/env python3
"""KOS-BOARD-BRIDGE-001 red tests: bridge script does not exist yet.

Fails until scripts/kos/kos-board-bridge.py implements the bridge between
alma board cards and KOS badges (kos-board.py).  KOS stays the single source
of truth; the bridge is a thin, idempotent reconcile loop:

  1. Card enters Doing with task-id + role metadata -> claim the badge via
     kos-board.py claim --name <real name from ROSTER> (never another
     person's seat; failures are fail-closed with a printed reason).
  2. Card enters Done -> kos-board.py set <name> idle <task-id>.
  3. Reverse direction: a KOS badge claimed for task T moves the matching
     board card (in todo/review) into doing.

The bridge MUST default to dry-run (no writes anywhere) and only write with
--apply.  It must be safe to run with no boards at all (idle no-op).
"""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
BRIDGE = KOS / "kos-board-bridge.py"
BOARD_TOOL = KOS / "kos-board.py"

# Match the interpreters used by the KOS CI contract.
PY39 = "/usr/bin/python3"
PY315 = "/opt/homebrew/bin/python3.15"

ROSTER = """# 名册（试行）
| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Cole | Executor（代码） | Codex | Cole.md |
| Lucy | Executor（代码） | Alma | Lucy.md |
| Jack | PM | Human | Jack.md |
"""

BOARD_HEADER = """# 岗位牌子（PM 登记挂「待转达」，worker claim 后翻「工作中」，收尾运行 kos-role-release.sh 改回「空闲」）
| 名字 | 牌子 | 任务 | 更新时间 | 备注 |
|---|---|---|---|---|
"""


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


class BridgeHarness:
    """Fake KOS_HOME + fake `alma` stub on PATH recording every invocation.

    The stub answers `board show <name> --json` with a scripted payload and
    appends each call line to ALMA_CALLS (one argv joined by NUL, one per
    line).  Everything else exits non-zero so the bridge cannot silently
    rely on an unexpected subcommand.
    """

    def __init__(self, root: Path):
        self.root = root
        self.home = root / "home"
        roles = self.home / "KOS-ROLES-001" / "roles"
        tools = self.home / "tools"
        roles.mkdir(parents=True)
        tools.mkdir(parents=True)
        _write(roles / "ROSTER.md", ROSTER)
        _write(self.home / "KOS-ROLES-001" / "BOARD.md", BOARD_HEADER)
        (tools / "kos-board.py").write_text(
            BOARD_TOOL.read_text(encoding="utf-8"), encoding="utf-8")
        self.bin = root / "bin"
        self.bin.mkdir()
        self.calls_file = root / "alma_calls.log"
        self.calls_file.write_text("", encoding="utf-8")
        stub = self.bin / "alma"
        stub.write_text(ALMA_STUB, encoding="utf-8")
        stub.chmod(0o755)
        self.board_name = "kos-bridge-test"
        self.cards = []  # list of card dicts served by the stub

    # ---------- board payload control ----------

    def set_cards(self, cards):
        payload = json.dumps({"board": self.board_name, "cards": cards},
                             ensure_ascii=False)
        _write(self.root / "board_payload.json", payload)

    def calls(self):
        """Recorded stub invocations as argv lists."""
        out = []
        for line in self.calls_file.read_text(encoding="utf-8").splitlines():
            if line:
                out.append(line.split("\x00"))
        return out

    def alma_calls(self, verb):
        """Calls whose argv[1] == verb (e.g. 'board')."""
        return [c for c in self.calls() if len(c) > 1 and c[1] == verb]

    # ---------- running the bridge ----------

    def run(self, *extra):
        return subprocess.run(
            [os.environ.get("BRIDGE_PY") or PY39, "-B", str(BRIDGE),
             "--board", self.board_name, *extra],
            env={**os.environ,
                 "KOS_HOME": str(self.home),
                 "PATH": f"{self.bin}:{os.environ['PATH']}",
                 "ALMA_STUB_LOG": str(self.calls_file),
                 "ALMA_STUB_PAYLOAD": str(self.root / "board_payload.json")},
            capture_output=True, text=True, timeout=120)


ALMA_STUB = '''#!/usr/bin/env python3
"""Test stub for the real `alma` CLI: serve a scripted board, log argv."""
import json
import os
import sys

log = os.environ["ALMA_STUB_LOG"]
payload = os.environ["ALMA_STUB_PAYLOAD"]

with open(log, "a", encoding="utf-8") as f:
    f.write("\\x00".join(sys.argv) + "\\n")

if len(sys.argv) < 2 or sys.argv[1] != "board":
    sys.stderr.write("alma-stub: unexpected argv\\n")
    sys.exit(9)

args = sys.argv[2:]
# board show <name> --json
if len(args) >= 2 and args[0] == "show" and "--json" in args:
    with open(payload, encoding="utf-8") as f:
        sys.stdout.write(f.read())
    sys.exit(0)
# board move <card-id> doing|done|...
if len(args) >= 3 and args[0] == "move":
    # Success but record only; the test asserts via calls().
    sys.stdout.write('OK Moved: %s -> %s\\n' % (args[1], args[2]))
    sys.exit(0)
sys.stderr.write("alma-stub: unexpected board argv\\n")
sys.exit(9)
'''


def card(cid, title, column, body=""):
    return {"id": cid, "title": title, "column": column, "body": body}


def meta(task=None, role=None, assignee=None):
    """Render the card-body metadata block the bridge parses."""
    lines = []
    if task:
        lines.append("task-id: %s" % task)
    if role:
        lines.append("role: %s" % role)
    if assignee:
        lines.append("assignee: %s" % assignee)
    return "\n".join(lines)


class BridgeContractTests(unittest.TestCase):
    """Contract tests that hold before the script exists (red phase)."""

    def test_script_exists(self):
        self.assertTrue(BRIDGE.is_file(),
                        "scripts/kos/kos-board-bridge.py must exist")

    def test_registered_in_tools_json(self):
        idx = json.loads((KOS / "TOOLS.json").read_text(encoding="utf-8"))
        match = [t for t in idx["tools"] if t.get("script") == "kos-board-bridge.py"]
        self.assertEqual(len(match), 1,
                         "TOOLS.json must register kos-board-bridge.py")
        tool = match[0]
        self.assertEqual(tool.get("kind"), "impl")
        self.assertEqual(tool.get("load"), "exec")
        self.assertEqual(tool.get("deploy"), "repo-only")
        self.assertIn("board", tool.get("may_mutate", []))
        self.assertTrue(tool.get("mutating_precondition"),
                        "may_mutate board requires mutating_precondition")
        self.assertIn("scripts/kos/tests/test_kos_board_bridge_001.py",
                      tool.get("tests", []))

    def test_expected_scripts_bumped(self):
        import re
        src = (KOS / "tests" / "test_tool_index_001.py").read_text(encoding="utf-8")
        idx = json.loads((KOS / "TOOLS.json").read_text(encoding="utf-8"))
        m = re.search(r"EXPECTED_SCRIPTS\s*=\s*(\d+)", src)
        self.assertIsNotNone(m, "EXPECTED_SCRIPTS missing in test_tool_index_001.py")
        self.assertEqual(int(m.group(1)), len(idx["tools"]),
                         "EXPECTED_SCRIPTS must match the current registry size")
        self.assertGreaterEqual(int(m.group(1)), 51)

    def test_dual_interpreter_help_runs(self):
        """--help must exit 0 on both interpreters once the script exists."""
        for py in (PY39, PY315):
            with self.subTest(python=py):
                if not Path(py).exists():
                    continue
                proc = subprocess.run(
                    [py, "-B", str(BRIDGE), "--help"],
                    capture_output=True, text=True, timeout=120)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertIn("dry-run", proc.stdout.lower())


class BridgeBehaviorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.h = BridgeHarness(self.root)

    def tearDown(self):
        self.tmp.cleanup()

    # ---- direction 1: card -> claim ----

    def test_doing_card_claims_badge_via_roster(self):
        self.h.set_cards([card("c_abc001", "T1 build", "doing",
                               meta(task="TASK-X", role="code"))])
        proc = self.h.run("--apply")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        rows = self.board_rows()
        self.assertIn("Cole", rows)
        self.assertEqual(rows["Cole"][1], "工作中")
        self.assertEqual(rows["Cole"][2], "TASK-X")
        self.assertIn("claim=", rows["Cole"][4])

    def test_doing_card_without_task_id_is_skipped(self):
        self.h.set_cards([card("c_abc002", "no meta card", "doing", "")])
        proc = self.h.run("--apply")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        rows = self.board_rows()
        self.assertEqual(rows, {})  # nobody claimed anything
        # The skip must be reported, not silent.
        self.assertIn("c_abc002", proc.stdout)

    def test_claim_failure_is_fail_closed(self):
        # Named assignee busy on another task: claim --name Cole fails BUSY
        # -> the bridge must exit non-zero and surface the reason verbatim
        # instead of silently re-routing to someone else.
        self.h.set_cards([card("c_abc003", "T2", "doing",
                               meta(task="TASK-Y", role="code",
                                    assignee="Cole"))])
        self.run_board("set", "Cole", "busy", "OTHER-1")
        proc = self.h.run("--apply")
        self.assertNotEqual(proc.returncode, 0,
                            "claim failure must fail closed (non-zero exit)")
        self.assertIn("BUSY", proc.stdout + proc.stderr)

    def test_duplicate_claim_is_idempotent_not_second_badge(self):
        # TASK already has an active badge -> claim prints CLAIM: ALREADY_ACTIVE
        # (exit 1); the bridge treats that as already-in-sync, not an error.
        self.h.set_cards([card("c_abc004", "T3", "doing",
                               meta(task="TASK-Z", role="code"))])
        self.run_board("claim", "--role", "code", "--task", "TASK-Z",
                       "--name", "Lucy")
        first = self.h.run("--apply")
        self.assertEqual(first.returncode, 0, first.stderr)
        rows = self.board_rows()
        self.assertEqual(rows.get("Lucy", ["", "", ""])[1], "工作中")
        # Second reconcile run: ALREADY_ACTIVE path -> still exit 0, no new
        # badge for anyone else.
        second = self.h.run("--apply")
        self.assertEqual(second.returncode, 0, second.stderr)
        rows = self.board_rows()
        claimed = [n for n, r in rows.items()
                   if r[1] == "工作中" and r[2] == "TASK-Z"]
        self.assertEqual(claimed, ["Lucy"])

    def test_dry_run_default_writes_nothing(self):
        self.h.set_cards([card("c_abc005", "T4", "doing",
                               meta(task="TASK-D", role="code"))])
        proc = self.h.run()  # no --apply
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.board_rows(), {}, "dry-run must not claim")
        moves = [c for c in self.h.alma_calls("board")
                 if len(c) > 2 and c[2] == "move"]
        self.assertEqual(moves, [], "dry-run must not move cards")
        self.assertIn("TASK-D", proc.stdout, "dry-run still reports the plan")

    # ---- direction 2: done card -> set idle ----

    def test_done_card_releases_badge(self):
        self.h.set_cards([card("c_abc006", "T5", "done",
                               meta(task="TASK-E", role="code"))])
        self.run_board("claim", "--role", "code", "--task", "TASK-E",
                       "--name", "Cole")
        rows = self.board_rows()
        self.assertEqual(rows["Cole"][1], "工作中",
                         "precondition: badge claimed before done card arrives")
        proc = self.h.run("--apply")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        rows = self.board_rows()
        self.assertEqual(rows["Cole"][1], "空闲",
                         "done card must release the badge via set idle")
        # The release must go through kos-board.py set ... idle: claim= is
        # stripped and done= is refreshed (the real finishing receipt).
        self.assertIn("done=", rows["Cole"][4])
        self.assertNotIn("claim=", rows["Cole"][4])

    # ---- direction 3: KOS badge -> move card to doing ----

    def test_kos_claim_moves_card_to_doing(self):
        self.h.set_cards([card("c_abc007", "T6", "todo",
                               meta(task="TASK-F", role="code"))])
        self.run_board("claim", "--role", "code", "--task", "TASK-F",
                       "--name", "Cole")
        proc = self.h.run("--apply")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        moves = [c for c in self.h.alma_calls("board")
                 if len(c) > 3 and c[2] == "move" and c[3] == "c_abc007"]
        self.assertEqual(len(moves), 1)
        self.assertEqual(moves[0][4], "doing")

    def test_no_boards_is_idle_noop(self):
        # The stub serves an empty board; the bridge must still exit 0.
        self.h.set_cards([])
        proc = self.h.run("--apply")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    # ---------- helpers ----------

    def board_rows(self):
        """Parse the fake home's BOARD.md into {name: [name,badge,task,ts,note]}."""
        text = (self.h.home / "KOS-ROLES-001" / "BOARD.md").read_text(
            encoding="utf-8")
        rows = {}
        for line in text.splitlines():
            s = line.strip()
            if not (s.startswith("|") and s.endswith("|")):
                continue
            cells = [c.strip() for c in s.strip("|").split("|")]
            if len(cells) < 5 or cells[0] in ("名字", "---"):
                continue
            if cells[0] == "---":
                continue
            rows[cells[0]] = cells
        return rows

    def run_board(self, *args):
        return subprocess.run(
            [PY39, "-B", str(self.h.home / "tools" / "kos-board.py"), *args],
            env={**os.environ, "KOS_HOME": str(self.h.home)},
            capture_output=True, text=True, timeout=120)


if __name__ == "__main__":
    unittest.main()
