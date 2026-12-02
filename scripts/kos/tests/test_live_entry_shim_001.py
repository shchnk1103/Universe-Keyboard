#!/usr/bin/env python3
"""KOS-SINGLE-ENTRY-PHASE1A-001: live-entry shim acceptance tests.

The live `tools/` entries for `kos-relay.py` and `kos-report-lint.py` are now
generated exec forwarders.  These tests prove the live path still behaves like
the repo copy: a bad report is refused with the Chinese reason, a good report
is accepted, verdicts agree on stored reports, and `kos doctor` sees both
entries converged.
"""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS_DIR = Path(__file__).resolve().parent.parent
LIVE_ROOT = Path(
    os.environ.get("KOS_LIVE_TOOLS")
    or Path(os.environ.get("KOS_HOME", Path.home() / (".kos" + "-work"))) / "Universe-Keyboard" / "tools"
)


def _run_live(script: str, *args: str, env: dict | None = None):
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    merged.setdefault("UK_REPO", str(REPO))
    if env:
        merged.update(env)
    return subprocess.run(
        ["/usr/bin/env", "python3", "-I", "-B", str(LIVE_ROOT / script), *args],
        capture_output=True,
        text=True,
        env=merged,
    )


def _run_repo(script: str, *args: str):
    return subprocess.run(
        ["/usr/bin/env", "python3", "-I", "-B", str(REPO / "scripts" / "kos" / script), *args],
        capture_output=True,
        text=True,
    )


class LiveEntryShimTests(unittest.TestCase):
    """Phase 1a acceptance: the live entry must stay equivalent to the repo entry."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _bad_report(self) -> Path:
        path = self.root / "bad-report.md"
        path.write_text("not a status word\n\n", encoding="utf-8")
        return path

    def _good_report(self) -> Path:
        packet_sha = "0" * 64
        path = self.root / "good-report.md"
        path.write_text(
            "DONE\n"
            "Name: Test (Executor（代码）部门); Runtime identity: Codex; Host user: doubleshy0n; Subagents used: none.\n"
            "\n"
            "# Report\n"
            "\n"
            "看板角色：Test 已交卸\n"
            "\n"
            "NEXT-HANDOFF: next_role=Quality ; packet_type=quality-review "
            f"; input={self.root}/instructions/code-r1.md+{packet_sha}\n",
            encoding="utf-8",
        )
        return path

    def test_live_bad_report_exits_one_with_required_reason(self) -> None:
        if not (LIVE_ROOT / "kos-report-lint.py").is_file():
            self.skipTest("live tools tree unavailable")
        proc = _run_live("kos-report-lint.py", str(self._bad_report()))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        combined = proc.stdout + proc.stderr
        self.assertIn("第一行不是状态词", combined)

    def test_live_good_report_exits_zero(self) -> None:
        if not (LIVE_ROOT / "kos-report-lint.py").is_file():
            self.skipTest("live tools tree unavailable")
        proc = _run_live("kos-report-lint.py", str(self._good_report()))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_verdicts_match_on_ten_stored_reports(self) -> None:
        if not (LIVE_ROOT / "kos-report-lint.py").is_file():
            self.skipTest("live tools tree unavailable")
        reports_root = LIVE_ROOT.parent
        reports = []
        for path in sorted(reports_root.glob("KOS-*/reports/code-r*.md")):
            text = path.read_text(encoding="utf-8")
            if text.strip() and text.splitlines()[0].strip():
                reports.append(path)
            if len(reports) >= 10:
                break
        self.assertEqual(len(reports), 10, "expected 10 stored reports")
        for report in reports:
            live = _run_live("kos-report-lint.py", str(report))
            repo = _run_repo("kos-report-lint.py", str(report))
            self.assertEqual(
                (live.returncode, live.stdout, live.stderr),
                (repo.returncode, repo.stdout, repo.stderr),
                msg=str(report),
            )

    def test_doctor_sees_both_entries_converged(self) -> None:
        if not (LIVE_ROOT / "kos-report-lint.py").is_file():
            self.skipTest("live tools tree unavailable")
        env = {**os.environ, "KOS_LIVE_TOOLS": str(LIVE_ROOT), "PYTHONDONTWRITEBYTECODE": "1"}
        env.pop("KOS_HOME", None)
        proc = subprocess.run(
            ["/usr/bin/env", "python3", "-I", "-B", str(KOS_DIR / "kos"), "doctor", "--json"],
            capture_output=True,
            text=True,
            env=env,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        data = json.loads(proc.stdout)
        rows = {row["script"]: row for row in data["tools"]}
        for script in ("kos-relay.py", "kos-report-lint.py"):
            self.assertEqual(rows[script]["live_state"], "forwarder", msg=script)
            self.assertEqual(rows[script]["state"], "OK", msg=script)


if __name__ == "__main__":
    unittest.main()
