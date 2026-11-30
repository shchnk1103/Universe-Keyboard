"""Tests for KOS-REPORT-LINT-SUGGEST-PATH-FIX-001: forwarder suggest-delegation path.

The tools/kos-report-lint.py forwarder resolves the kos-suggest delegation
target when a report carries an 「## 观察与改进意见」 section. The frozen
resolution: prefer the repo-owned scripts/kos/kos_suggest.py (underscore) next
to the delegated TARGET; if absent, fall back to an alongside-self
kos-suggest.py (hyphen) next to the forwarder itself (KOS-root deployment
shape). Neither site may hardcode both spellings.

Regression: the forwarder previously joined os.path.dirname(TARGET) with the
hyphen spelling, so any report with an observations section made the lint exit
1 via subprocess exit 2 ("can't open file") — the repo tool lives as
kos_suggest.py (underscore).

Stdlib only. All fixtures are synthetic tempdirs: no real task reports, no
real SUGGESTIONS.json/ledger (KOS_HOME is pointed at a temp dir for pending
probes), and no local absolute paths are committed (check_no_local_paths
stays offenders=0). The repo's own kos_suggest.py pending semantics are
covered by test_suggest_link.py and are intentionally not re-tested here.
"""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
FORWARDER = REPO / "tools" / "kos-report-lint.py"
PY = sys.executable

IDENTITY = "实名：测试员；部门：Executor（代码）；运行时身份：本地；是否使用子代理：无。\n"

OBSERVATIONS_SECTION = "## 观察与改进意见\n\n无。\n"

REPORT_WITH_OBSERVATIONS = (
    "PASS\n"
    + IDENTITY
    + "\n## 执行与验证\n\n红测、实现、绿测命令及实测结果（略）。\n\n"
    + OBSERVATIONS_SECTION
    + "\n看板角色：Lucy 已交卸。\n"  # KOS-BADGE-FIRST-TOOLIZE-001 R4 收尾行
)

REPORT_WITHOUT_OBSERVATIONS = (
    "PASS\n"
    + IDENTITY
    + "\n## 执行与验证\n\n红测、实现、绿测命令及实测结果（略）。\n"
    + "看板角色：Lucy 已交卸。\n"  # KOS-BADGE-FIRST-TOOLIZE-001 R4 收尾行
)

# Stub delegated lint: the forwarder only needs TARGET to exist and exit 0
# here; resolution of the suggest tool is what these tests pin down.
DELEGATED_STUB = 'import sys\nprint("OK")\nsys.exit(0)\n'

# Stub suggest tool: ignores its arguments, appends the basename it was
# invoked as (sys.argv[0] is the stub path) to a marker file named by the
# KOS_SUGGEST_STUB_MARKER env var, exits 0 so the forwarder keeps the
# delegated lint's exit code. A marker file (not stdout) is needed because
# the forwarder surfaces a successful pending run's output nowhere.
SUGGEST_STUB = (
    'import os, sys\n'
    'p = os.environ.get("KOS_SUGGEST_STUB_MARKER")\n'
    'if p:\n'
    '    with open(p, "a", encoding="utf-8") as f:\n'
    '        f.write(os.path.basename(sys.argv[0]) + "\\n")\n'
    'sys.exit(0)\n'
)


def _report_body(with_observations: bool) -> str:
    return REPORT_WITH_OBSERVATIONS if with_observations else REPORT_WITHOUT_OBSERVATIONS


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def repo_underscore_path(root: Path) -> Path:
    return root / "repo" / "scripts" / "kos" / "kos_suggest.py"


def _run_forwarder(lint_path: Path, report: Path, *, uk_repo: str | None = None,
                   env_extra: dict | None = None) -> subprocess.CompletedProcess:
    env = os.environ.copy()
    env["KOS_NO_RELEASE"] = "1"
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    if uk_repo is not None:
        env["UK_REPO"] = uk_repo
    else:
        env.pop("UK_REPO", None)
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        [PY, "-B", str(lint_path), str(report)],
        capture_output=True, text=True, timeout=120, env=env,
    )


class ForwarderObservationsSectionTests(unittest.TestCase):
    """End-to-end: worktree forwarder + UK_REPO pointed at the worktree itself."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        # Real repo-owned kos_suggest.py pending probe is read-only, but point
        # KOS_HOME at a temp dir so no real data file is ever touched.
        self.env_extra = {"KOS_HOME": str(self.home)}

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_report_with_observations_section_lints_clean(self):
        # Red-first regression: before the fix the forwarder looked for
        # scripts/kos/kos-suggest.py (hyphen, missing) next to TARGET and the
        # subprocess died with exit 2 ("can't open file"), forcing exit 1.
        report = _write(Path(self.tmp.name) / "task" / "reports" / "r.md",
                        REPORT_WITH_OBSERVATIONS)
        r = _run_forwarder(FORWARDER, report, uk_repo=str(REPO), env_extra=self.env_extra)
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 0, out)
        self.assertNotIn("can't open file", out)
        self.assertNotIn("kos-suggest.py", out)

    def test_report_without_observations_section_unaffected(self):
        # Clean case: no observations heading -> suggest delegation is never
        # attempted, exit code unchanged.
        report = _write(Path(self.tmp.name) / "task" / "reports" / "r.md",
                        REPORT_WITHOUT_OBSERVATIONS)
        r = _run_forwarder(FORWARDER, report, uk_repo=str(REPO), env_extra=self.env_extra)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("OK", r.stdout)


class SuggestTargetResolutionTests(unittest.TestCase):
    """Synthetic layouts pin the frozen resolution: underscore beside TARGET,
    hyphen fallback beside the forwarder itself, underscore wins when both."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.marker = self.root / "marker.txt"
        self.env_extra = {"KOS_HOME": str(self.home),
                          "KOS_SUGGEST_STUB_MARKER": str(self.marker)}

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _invoked(self) -> list[str]:
        if not self.marker.exists():
            return []
        return self.marker.read_text(encoding="utf-8").split()

    def _layout(self, *, repo_underscore: Path | None, self_hyphen: Path | None):
        repo = self.root / "repo"
        _write(repo / "scripts" / "kos" / "kos-report-lint.py", DELEGATED_STUB)
        if repo_underscore is not None:
            _write(repo_underscore, SUGGEST_STUB)
        tools = self.root / "tools"
        _write(tools / "kos-report-lint.py", FORWARDER.read_text(encoding="utf-8"))
        if self_hyphen is not None:
            _write(self_hyphen, SUGGEST_STUB)
        return tools, repo

    def _run(self, tools: Path, repo: Path, with_observations: bool):
        report = _write(self.root / "task" / "reports" / "r.md",
                        _report_body(with_observations))
        return _run_forwarder(tools / "kos-report-lint.py", report,
                              uk_repo=str(repo), env_extra=self.env_extra)

    def test_underscore_next_to_target_is_preferred(self):
        tools, repo = self._layout(
            repo_underscore=repo_underscore_path(self.root),
            self_hyphen=None)
        r = self._run(tools, repo, with_observations=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self._invoked(), ["kos_suggest.py"])

    def test_hyphen_alongside_self_fallback_when_repo_has_none(self):
        tools, repo = self._layout(
            repo_underscore=None,
            self_hyphen=self.root / "tools" / "kos-suggest.py")
        r = self._run(tools, repo, with_observations=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self._invoked(), ["kos-suggest.py"])

    def test_underscore_wins_when_both_exist(self):
        tools, repo = self._layout(
            repo_underscore=repo_underscore_path(self.root),
            self_hyphen=self.root / "tools" / "kos-suggest.py")
        r = self._run(tools, repo, with_observations=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self._invoked(), ["kos_suggest.py"])

    def test_no_observations_section_never_invokes_suggest(self):
        tools, repo = self._layout(
            repo_underscore=repo_underscore_path(self.root),
            self_hyphen=self.root / "tools" / "kos-suggest.py")
        r = self._run(tools, repo, with_observations=False)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self._invoked(), [])

    def test_missing_both_targets_still_degrades_to_exit_1_with_evidence(self):
        # Neither target exists: the forwarder keeps failing loudly (exit 1,
        # subprocess stderr surfaced) instead of silently skipping the probe.
        tools, repo = self._layout(repo_underscore=None, self_hyphen=None)
        r = self._run(tools, repo, with_observations=True)
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 1, out)
        self.assertIn("can't open file", out)


class FrozenSourceContractTests(unittest.TestCase):
    """Static contract: neither resolution site hardcodes both spellings."""

    def test_target_adjacent_resolution_uses_underscore_only(self):
        src = FORWARDER.read_text(encoding="utf-8")
        self.assertNotIn('os.path.join(os.path.dirname(TARGET), "kos-suggest.py")', src)
        self.assertIn('os.path.join(os.path.dirname(TARGET), "kos_suggest.py")', src)

    def test_fallback_resolution_uses_hyphen_alongside_self(self):
        src = FORWARDER.read_text(encoding="utf-8")
        self.assertIn('"kos-suggest.py"', src)
        self.assertIn('os.path.dirname(os.path.abspath(__file__)), "kos-suggest.py"', src)


if __name__ == "__main__":
    unittest.main()
