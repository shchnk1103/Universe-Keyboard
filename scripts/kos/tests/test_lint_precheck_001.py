"""KOS-LINT-PRECHECK-001: auto-approval lint pre-check in kos_suggest.py.

Ivy's ledgered suggestion `auto-approve-skip-discipline-lint`: the auto-approval
path (count>=3, unlinked → auto-register Oxx row) grants the approval without
checking whether the linked report itself passes report-lint. After this change:

1. lint failure  → auto-approval withheld, topic flagged `lint-blocked` with the
   failing rule names recorded; nothing is deleted or auto-merged.
2. lint unverifiable (missing report path / unreadable / lint unavailable) →
   flagged `lint-unverifiable`, never silently approved.
3. lint clean → behavior unchanged (auto-register as before).

The real SUGGESTIONS.json / ledgers / register are never touched: every case
runs the in-repo scripts/kos/kos_suggest.py with KOS_HOME pointed at a
temporary directory. The lint script is the real sibling scripts/kos/
kos-report-lint.py (reused, not copied); KOS_SUGGEST_REPORT_LINT only overrides
the script path in tests that exercise the unverifiable path.
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS = Path(__file__).resolve().parents[1]
SUGGEST = KOS / "kos_suggest.py"
PY = sys.executable

REGISTER_HEAD = """# KOS 优化登记清单

编号登记（主表）：

| 编号 | 内容 | 组别 | 来源 | 当前处置 | 承接 | 计划 | 价值 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| O93 | 历史项丙 | G6 | 2026-11-20 某报告 | 待处置 | — | 待排期 | 待评估 |
| O94 | 建议自动提级登记 | G6 | 2026-11-24 Human 提出 | 待实施 | KOS-SUGGEST-AUTO-PROMOTE-001 | 见任务包 | 见任务包 |
"""


def init_home(root: Path) -> Path:
    """A fake KOS_HOME: empty SUGGESTIONS.json, untouched queue, register with O94."""
    home = root / "home"
    (home / "PM-LOG").mkdir(parents=True)
    (home / "tools").mkdir()
    (home / "SUGGESTIONS.json").write_text('{"topics": {}}', encoding="utf-8")
    (home / "QUEUE.json").write_text('{"items": [{"id": "Q-TASK-1", "zone": "queue", "rank": 9}]}', encoding="utf-8")
    (home / "KOS-IMPROVEMENT-REGISTER.md").write_text(REGISTER_HEAD, encoding="utf-8")
    return home


def write_report(task: Path, body: str = "1. 某某建议", first_line: str = "DONE") -> Path:
    (task / "reports").mkdir(parents=True, exist_ok=True)
    report = task / "reports" / "r.md"
    report.write_text(
        first_line + "\nCole (Executor); runtime identity: Codex\n\n"
        # KOS-BADGE-FIRST-TOOLIZE-001: terminal fixtures need the badge-release
        # closing line to pass the report-lint R4 rule.
        + "看板角色：Cole 已交卸。\n\n"
        "## 观察与改进意见（不影响状态，不在本包范围）\n" + body + "\n",
        encoding="utf-8",
    )
    return report


def run_suggest(home: Path, *args: str, env_extra: dict = None, bytecode: bool = True) -> subprocess.CompletedProcess:
    env = {**os.environ, "KOS_HOME": str(home)}
    if env_extra:
        env.update(env_extra)
    cmd = [PY]
    if bytecode:
        cmd.append("-B")
    cmd += [str(SUGGEST), *args]
    return subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=120)


def add(home: Path, task_name: str, topic: str, report: Path, **kwargs) -> subprocess.CompletedProcess:
    return run_suggest(home, "add", "--task", task_name, "--report", str(report),
                       "--text", "某建议", "--topic", topic, **kwargs)


def db_topics(home: Path) -> dict:
    return json.loads((home / "SUGGESTIONS.json").read_text(encoding="utf-8"))["topics"]


def register_text(home: Path) -> str:
    return (home / "KOS-IMPROVEMENT-REGISTER.md").read_text(encoding="utf-8")


def pyc_paths() -> set:
    out = set()
    for base, _dirs, files in os.walk(KOS):
        for f in files:
            if f.endswith(".pyc"):
                out.add(str(Path(base) / f))
    return out


class LintPrecheck(unittest.TestCase):
    """KOS-LINT-PRECHECK-001: fail-closed lint gate on the auto-approval path."""

    def test_lint_blocked_report_withholds_auto_register_and_records_rules(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = init_home(root)
            queue_before = (home / "QUEUE.json").read_text(encoding="utf-8")
            register_before = register_text(home)
            for name in ("T1", "T2"):
                add(home, name, "t-lintblock", write_report(root / name))
            # the triggering (3rd) report fails the real sibling report-lint
            r3 = add(home, "T3", "t-lintblock", write_report(root / "T3", first_line="NOSTATUS"))
            self.assertEqual(r3.returncode, 0, r3.stderr + r3.stdout)
            topics = db_topics(home)["t-lintblock"]
            # registration itself is unchanged: counted, ledgered, still open
            self.assertEqual(topics["count"], 3)
            self.assertEqual(topics["status"], "open")  # KOS-SUGGESTION-BACKLOG-SPLIT-001: canonical status
            self.assertEqual((home / "PM-LOG" / "suggestions-ledger.md").read_text(encoding="utf-8").count("\n"), 3)
            # approval withheld: no Oxx row appended, no auto-link, nothing deleted
            self.assertEqual(topics["link"], "")
            self.assertNotIn("| O95 |", register_text(home))
            self.assertEqual(register_text(home), register_before)
            self.assertEqual((home / "QUEUE.json").read_text(encoding="utf-8"), queue_before)
            # flagged lint-blocked with the failing rule name recorded
            self.assertEqual(topics["lint"], "lint-blocked")
            self.assertIn("status-first-line", topics["lint_rules"])
            self.assertIn("lint-blocked", r3.stdout)
            # a 4th mention whose report lints clean retries and auto-registers
            r4 = add(home, "T4", "t-lintblock", write_report(root / "T4"))
            self.assertEqual(r4.returncode, 0, r4.stderr + r4.stdout)
            topics = db_topics(home)["t-lintblock"]
            self.assertEqual(topics["link"], "O95")
            self.assertIn("| O95 |", register_text(home))
            self.assertIn("| O94 |", register_text(home))
            self.assertNotIn("lint", topics)
            self.assertIn("自动入账", r4.stdout)

    def test_lint_unverifiable_missing_lint_script_never_silently_approves(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = init_home(root)
            register_before = register_text(home)
            env = {"KOS_SUGGEST_REPORT_LINT": str(root / "no-such-lint.py")}
            for name in ("T1", "T2"):
                add(home, name, "t-unver", write_report(root / name))
            r3 = add(home, "T3", "t-unver", write_report(root / "T3"), env_extra=env)
            self.assertEqual(r3.returncode, 0, r3.stderr + r3.stdout)
            topics = db_topics(home)["t-unver"]
            self.assertEqual(topics["count"], 3)
            self.assertEqual(topics["link"], "")
            self.assertNotIn("| O95 |", register_text(home))
            self.assertEqual(register_text(home), register_before)
            self.assertEqual(topics["lint"], "lint-unverifiable")
            self.assertIn("lint-unverifiable", r3.stdout)

    def test_lint_precheck_missing_or_unreadable_report_is_unverifiable(self):
        code = (
            "import sys; sys.dont_write_bytecode = True\n"
            f"sys.path.insert(0, {str(KOS)!r})\n"
            "import kos_suggest\n"
            "print(kos_suggest.lint_precheck('/nonexistent/dir/report.md')[0])\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            secret = Path(tmp) / "unreadable.md"
            secret.write_text("DONE\nCole\n", encoding="utf-8")
            secret.chmod(0o000)
            probe = code.replace(
                "print(kos_suggest.lint_precheck('/nonexistent/dir/report.md')[0])",
                "print(kos_suggest.lint_precheck(%r)[0])" % str(secret),
            )
            for source in (code, probe):
                r = subprocess.run([PY, "-B", "-c", source], capture_output=True, text=True, timeout=120)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(r.stdout.strip(), "lint-unverifiable")

    def test_topics_json_and_plain_surface_lint_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = init_home(root)
            for name in ("T1", "T2"):
                add(home, name, "t-observe", write_report(root / name))
            add(home, "T3", "t-observe", write_report(root / "T3", first_line="NOSTATUS"))
            j = run_suggest(home, "topics", "t-observe", "--json")
            self.assertEqual(j.returncode, 0, j.stderr + j.stdout)
            payload = json.loads(j.stdout)
            self.assertIn("t-observe", payload)
            self.assertEqual(payload["t-observe"]["lint"], "lint-blocked")
            self.assertIn("status-first-line", payload["t-observe"]["lint_rules"])
            self.assertEqual(payload["t-observe"]["count"], 3)
            self.assertEqual(payload["t-observe"]["link"], "")
            plain = run_suggest(home, "topics", "t-observe")
            self.assertEqual(plain.returncode, 0, plain.stderr + plain.stdout)
            self.assertIn("lint-blocked", plain.stdout)
            # clean topics carry no lint state in either output
            for name in ("T1", "T2", "T3"):
                add(home, name, "t-clean", write_report(root / ("c" + name)))
            jc = json.loads(run_suggest(home, "topics", "t-clean", "--json").stdout)
            # stable JSON schema: a clean (auto-registered) topic carries lint=None;
            # the ledger record itself never gains a lint key on the clean path
            self.assertIsNone(jc["t-clean"]["lint"])
            self.assertEqual(jc["t-clean"]["lint_rules"], [])
            self.assertEqual(jc["t-clean"]["link"], "O95")
            self.assertNotIn("lint", db_topics(home)["t-clean"])

    def test_link_clears_lint_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = init_home(root)
            for name in ("T1", "T2"):
                add(home, name, "t-relink", write_report(root / name))
            add(home, "T3", "t-relink", write_report(root / "T3", first_line="NOSTATUS"))
            self.assertEqual(db_topics(home)["t-relink"]["lint"], "lint-blocked")
            l = run_suggest(home, "link", "t-relink", "O94")
            self.assertEqual(l.returncode, 0, l.stderr + l.stdout)
            topics = db_topics(home)["t-relink"]
            self.assertEqual(topics["link"], "O94")
            self.assertNotIn("lint", topics)

    def test_lint_clean_keeps_auto_register_behavior_unchanged(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = init_home(root)
            for name in ("T1", "T2"):
                add(home, name, "t-clean-reg", write_report(root / name))
            r3 = add(home, "T3", "t-clean-reg", write_report(root / "T3"))
            self.assertEqual(r3.returncode, 0, r3.stderr + r3.stdout)
            topics = db_topics(home)["t-clean-reg"]
            self.assertEqual(topics["count"], 3)
            self.assertEqual(topics["link"], "O95")
            self.assertIn("| O95 |", register_text(home))
            self.assertIn("待Human拍板", register_text(home))
            self.assertIn("自动入账", r3.stdout)
            self.assertNotIn("lint", topics)

    def test_no_pycache_beside_tools_even_without_b_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = init_home(root)
            before = pyc_paths()
            for name in ("T1", "T2"):
                add(home, name, "t-pycache", write_report(root / name), bytecode=False)
            r3 = add(home, "T3", "t-pycache", write_report(root / "T3"), bytecode=False)
            self.assertEqual(r3.returncode, 0, r3.stderr + r3.stdout)
            self.assertEqual(db_topics(home)["t-pycache"]["link"], "O95")
            after = pyc_paths()
            self.assertEqual(after - before, set(), "new .pyc files appeared beside live tools")


if __name__ == "__main__":
    unittest.main()
