#!/usr/bin/env python3
"""KOS-PM-OFFLOAD-P2-001: `kos_handoff.py relay-publish` gates + Review Focus alias.

Covers design-kos-pm-offload-r1.md §2 gates 1–7 (PASS check, report SHA-256
freeze, origin/main drift, Publish params footer + git commit/branch/worktree
checks, unfilled-placeholder rejection, tier inheritance, write-once packet
generation, 5-line dispatch block) and the English `Review Focus` alias of
`复核重点` for relay-quality / relay-exec.  Stdlib only; style mirrors
test_handoff_tier_alias_001.py / test_relay_unify_core_001.py.
"""
from __future__ import annotations

import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(KOS_DIR))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402
import kos_handoff  # noqa: E402

PUBLISH_PARAMS_HEADING = "## Publish 接力参数（机器可读）"
SOURCE_TASK = "O999-DEMO-SOURCE-001"
PUBLISH_TASK = "O999-DEMO-PUBLISH-001"


def _sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _quality_report(report_path: Path, commit: str, branch: str, worktree: str,
                    status: str = "PASS", pr: str = "new", forbidden: str = "none",
                    with_params: bool = True, branch_value: str = None,
                    pr_value: str = None) -> Path:
    """Write a fixture Quality PASS report with the machine-readable footer."""
    report_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        status,
        "Quinn（Quality Reviewer）；运行时身份 Test；跨会话独立性声明：本复核与实现跨会话独立。",
        "",
        "结论：独立复核通过。",
    ]
    if with_params:
        lines += [
            "",
            PUBLISH_PARAMS_HEADING,
            "",
            "```text",
            "branch: %s" % (branch_value if branch_value is not None else branch),
            "commit: %s" % commit,
            "pr: %s" % (pr_value if pr_value is not None else pr),
            "worktree: %s" % worktree,
            "forbidden: %s" % forbidden,
            "report_path: %s" % report_path,
            "```",
            "",
        ]
    report_path.write_text("\n".join(lines), encoding="utf-8")
    return report_path


class RelayPublishGateTests(unittest.TestCase):
    """CLI level: relay-publish gate sequence on a fixture git repo + KOS home."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.kos_home = self.root / "kos-home"
        self.task_dir = self.kos_home / SOURCE_TASK
        (self.task_dir / "instructions").mkdir(parents=True)
        (self.task_dir / "reports").mkdir(parents=True)
        self.repo = self.root / "repo"
        self.wt = self.root / "wt"
        self._build_git_fixtures()
        self._build_source_packet()
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)
        self.tmp.cleanup()

    # --- fixture builders -------------------------------------------------

    def _git(self, *argv: str, cwd: Path) -> subprocess.CompletedProcess:
        return subprocess.run(["git", "-C", str(cwd), *argv],
                              capture_output=True, text=True)

    def _build_git_fixtures(self) -> None:
        self._git("init", "-b", "main", ".", cwd=self.repo.parent)
        self.repo.mkdir()
        r = self._git("init", "-b", "main", ".", cwd=self.repo)
        self.assertEqual(r.returncode, 0, r.stderr)
        self._git("config", "user.email", "fixture@example.com", cwd=self.repo)
        self._git("config", "user.name", "Fixture", cwd=self.repo)
        (self.repo / "file.txt").write_text("base\n", encoding="utf-8")
        self._git("add", ".", cwd=self.repo)
        self._git("commit", "-m", "base", cwd=self.repo)
        self.base = self._git("rev-parse", "HEAD", cwd=self.repo).stdout.strip()
        # bare origin + remote so `git fetch origin` works offline
        origin = self.root / "origin.git"
        r = self._git("clone", "--bare", str(self.repo), str(origin), cwd=self.root)
        self.assertEqual(r.returncode, 0, r.stderr)
        r = self._git("remote", "add", "origin", str(origin), cwd=self.repo)
        self.assertEqual(r.returncode, 0, r.stderr)
        r = self._git("fetch", "origin", cwd=self.repo)
        self.assertEqual(r.returncode, 0, r.stderr)
        # implementation branch + worktree with one commit
        r = self._git("worktree", "add", str(self.wt), "-b", "feature/demo",
                      cwd=self.repo)
        self.assertEqual(r.returncode, 0, r.stderr)
        self._git("config", "user.email", "fixture@example.com", cwd=self.wt)
        self._git("config", "user.name", "Fixture", cwd=self.wt)
        (self.wt / "file.txt").write_text("impl\n", encoding="utf-8")
        self._git("add", ".", cwd=self.wt)
        self._git("commit", "-m", "impl", cwd=self.wt)
        self.commit = self._git("rev-parse", "HEAD", cwd=self.wt).stdout.strip()

    def _build_source_packet(self, tier_line: str = "- Tier: code-fix") -> None:
        packet = self.task_dir / "instructions" / "exec-source-r1.md"
        packet.write_text(
            "# Executor Code Packet: %s (r1)\n\n%s\n\n"
            "**Review Focus**:\n"
            "  1. Confirm the demo gate.\n" % (SOURCE_TASK, tier_line),
            encoding="utf-8")
        self.source_packet = packet

    def _report(self, **kwargs) -> Path:
        kwargs.setdefault("commit", self.commit)
        kwargs.setdefault("branch", "feature/demo")
        kwargs.setdefault("worktree", str(self.wt))
        return _quality_report(self.task_dir / "reports" / "quality-source-r1.md",
                               **kwargs)

    def _run(self, *args: str, base: str = None) -> subprocess.CompletedProcess:
        env = dict(os.environ)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["KOS_HOME"] = str(self.kos_home)
        argv = ["relay-publish", "--report", str(self.report_path),
                "--task", PUBLISH_TASK, "--repo", str(self.repo),
                "--base", base if base is not None else self.base]
        argv += list(args)
        return subprocess.run(
            [sys.executable, "-I", "-B", str(KOS_DIR / "kos_handoff.py"), *argv],
            capture_output=True, text=True, env=env)

    @property
    def packet_path(self) -> Path:
        return (self.kos_home / PUBLISH_TASK / "instructions"
                / ("publish-%s.md" % PUBLISH_TASK.lower()))

    # --- happy path (gates 1-7) -------------------------------------------

    def test_happy_path_writes_packet_once_and_renders_block(self) -> None:
        self.report_path = self._report()
        focus = "1. Push only the frozen commit.\n2. Never merge."
        result = self._run("--focus", focus)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("STOPPED", result.stdout + result.stderr)
        # Dispatch block rendered through format_dispatch_block: a pool name is
        # canonicalised to the claimable member-table role.
        self.assertIn("```text", result.stdout)
        self.assertIn("任务：%s" % PUBLISH_TASK, result.stdout)
        self.assertIn("角色：Executor（记录/文档）", result.stdout)
        self.assertIn("授权，直接执行", result.stdout)
        # packet written once, hashed, sha printed matches file bytes
        self.assertTrue(self.packet_path.is_file())
        printed = [line for line in result.stdout.splitlines()
                   if "SHA-256" in line and str(self.packet_path.resolve()) in line]
        self.assertTrue(printed, result.stdout)
        self.assertIn(_sha(self.packet_path), printed[0])
        text = self.packet_path.read_text(encoding="utf-8")
        # §0 frozen inputs: quality PASS path + recomputed sha + git facts
        self.assertIn(str(self.report_path.resolve()), text)
        self.assertIn(_sha(self.report_path), text)
        self.assertIn(self.commit, text)
        self.assertIn("feature/demo", text)
        self.assertIn(str(self.wt), text)
        # tier inherited verbatim from the source packet head
        self.assertIn("`code-fix`", text)
        # PM-designated review focus carried verbatim
        self.assertIn("Push only the frozen commit.", text)
        # department-pool claim hint addressed at the new task id
        self.assertIn("--task %s" % PUBLISH_TASK, text)
        self.assertIn("--role publish", text)
        # report path + human-authorization note per current convention
        expected_report = (self.kos_home / PUBLISH_TASK / "reports"
                           / ("publish-%s.md" % PUBLISH_TASK.lower()))
        self.assertIn(str(expected_report), text)
        self.assertIn("human-authorization", text)
        # write-once freeze: a second run refuses to overwrite
        again = self._run("--focus", focus)
        self.assertNotEqual(again.returncode, 0)
        self.assertIn("already exists", again.stderr)

    def test_happy_path_default_focus_without_arg(self) -> None:
        self.report_path = self._report()
        result = self._run()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        text = self.packet_path.read_text(encoding="utf-8")
        self.assertIn("**复核重点**：", text)

    # --- gate 1: non-PASS report -------------------------------------------

    def test_non_pass_report_rejected(self) -> None:
        self.report_path = self._report(status="DONE")
        result = self._run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STOPPED", result.stderr)
        self.assertIn("PASS", result.stderr)
        self.assertFalse(self.packet_path.exists())

    # --- gate 4: params footer missing / placeholder / git checks ----------

    def test_missing_params_block_rejected(self) -> None:
        self.report_path = self._report(with_params=False)
        result = self._run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STOPPED", result.stderr)
        self.assertIn(PUBLISH_PARAMS_HEADING, result.stderr)
        self.assertFalse(self.packet_path.exists())

    def test_unfilled_template_placeholders_rejected(self) -> None:
        for key, value in (("branch", "填写接力分支名"),
                           ("pr", "PR number or new"),
                           ("worktree", "fill in the worktree path")):
            self.report_path = self._report(
                branch_value=value if key == "branch" else None,
                pr_value=value if key == "pr" else None,
                worktree=value if key == "worktree" else str(self.wt))
            result = self._run()
            self.assertNotEqual(result.returncode, 0, msg=key)
            self.assertIn("STOPPED", result.stderr, msg=key)
            self.assertIn("unfilled", result.stderr, msg=key)
            self.assertFalse(self.packet_path.exists(), msg=key)

    def test_commit_not_reachable_on_branch_rejected(self) -> None:
        # a local main commit that never lands on feature/demo is unreachable
        (self.repo / "file.txt").write_text("other\n", encoding="utf-8")
        self._git("add", ".", cwd=self.repo)
        self._git("commit", "-m", "unrelated", cwd=self.repo)
        unreachable = self._git("rev-parse", "HEAD", cwd=self.repo).stdout.strip()
        self.report_path = self._report(commit=unreachable)
        result = self._run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STOPPED", result.stderr)
        self.assertIn("reachable", result.stderr)
        self.assertFalse(self.packet_path.exists())

    def test_missing_worktree_rejected(self) -> None:
        self.report_path = self._report(worktree=str(self.root / "no-such-wt"))
        result = self._run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STOPPED", result.stderr)
        self.assertIn("worktree", result.stderr)
        self.assertFalse(self.packet_path.exists())

    # --- gate 3: baseline drift ---------------------------------------------

    def test_baseline_drift_rejected_with_rereview_hint(self) -> None:
        self.report_path = self._report()
        # real drift: a second clone advances origin/main past the frozen base
        clone = self.root / "clone"
        r = self._git("clone", str(self.root / "origin.git"), str(clone),
                      cwd=self.root)
        self.assertEqual(r.returncode, 0, r.stderr)
        self._git("config", "user.email", "fixture@example.com", cwd=clone)
        self._git("config", "user.name", "Fixture", cwd=clone)
        (clone / "file.txt").write_text("moved\n", encoding="utf-8")
        self._git("add", ".", cwd=clone)
        self._git("commit", "-m", "advance", cwd=clone)
        r = self._git("push", "origin", "main", cwd=clone)
        self.assertEqual(r.returncode, 0, r.stderr)
        result = self._run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STOPPED", result.stderr)
        self.assertIn("drift", result.stderr.lower())
        self.assertFalse(self.packet_path.exists())

    def test_stale_base_argument_rejected_as_drift(self) -> None:
        self.report_path = self._report()
        result = self._run(base=self.commit)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STOPPED", result.stderr)
        self.assertFalse(self.packet_path.exists())

    # --- gate 5: tier inheritance -------------------------------------------

    def test_unknown_source_tier_rejected(self) -> None:
        self._build_source_packet(tier_line="- Tier: mystery-grade")
        self.report_path = self._report()
        result = self._run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STOPPED", result.stderr)
        self.assertFalse(self.packet_path.exists())


class ReviewFocusAliasTests(unittest.TestCase):
    """English `Review Focus` is an equivalent alias of `复核重点`."""

    PACKET_TMPL = (
        "# Executor Code Packet: TASK-DEMO (r1)\n\n"
        "- Tier: code-fix\n\n"
        "{header}\n"
        "  1. Confirm the alias is honored.\n"
    )

    def test_extract_review_focus_accepts_both_languages(self) -> None:
        body = "  1. line one\n  2. line two\n"
        for header in ("**复核重点**：",
                       "**Review Focus**:",
                       "- Review Focus (`复核重点`):",
                       "Review Focus（复核重点）:",
                       "复核重点:"):
            text = "# packet\n\n%s\n%s" % (header, body)
            self.assertEqual(kos_handoff._extract_review_focus(text),
                             body.rstrip("\n"), msg=header)

    def test_extract_review_focus_missing_returns_none(self) -> None:
        self.assertIsNone(kos_handoff._extract_review_focus("# packet\nno focus\n"))

    def test_extract_review_focus_allows_blank_line_after_heading(self) -> None:
        """KOS-PM-OFFLOAD-P2-LAND-001 B1: live packets put a blank line under the heading."""
        body = "  1. Confirm the blank line is tolerated.\n"
        for header in ("**复核重点**：", "**Review Focus**:",
                       "- **复核重点**：", "- **Review Focus**:"):
            text = "# packet\n\n%s\n\n%s" % (header, body)
            self.assertEqual(kos_handoff._extract_review_focus(text),
                             body.rstrip("\n"), msg=header)

    def test_extract_review_focus_keeps_blank_lines_inside_body(self) -> None:
        body = "  1. First item.\n\n  2. Second item after a blank line.\n"
        text = "# packet\n\n**复核重点**：\n\n%s" % body
        self.assertEqual(kos_handoff._extract_review_focus(text),
                         body.rstrip("\n"))

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.stub = self.root / "stub_pass.py"
        self.stub.write_text("import sys\nsys.exit(0)\n", encoding="utf-8")
        self._name_counter = 0
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)
        self.tmp.cleanup()

    def _packet(self, header: str) -> Path:
        self._name_counter += 1
        path = self.root / ("fixture-%d.md" % self._name_counter)
        path.write_text(self.PACKET_TMPL.format(header=header), encoding="utf-8")
        return path

    def _run(self, *args: str) -> subprocess.CompletedProcess:
        env = dict(os.environ)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        return subprocess.run(
            [sys.executable, "-I", "-B", str(KOS_DIR / "kos_handoff.py"), *args],
            capture_output=True, text=True, env=env)

    def _relay_quality(self, packet: Path) -> subprocess.CompletedProcess:
        report = self.root / "q-report.md"
        report.write_text("PENDING\n\nnot done yet\n", encoding="utf-8")
        return self._run("relay-quality", "--packet", str(packet),
                         "--report", str(report), "--base", "HEAD",
                         "--repo", str(self.repo))

    def _relay_exec(self, packet: Path) -> subprocess.CompletedProcess:
        report = self.root / "p-report.md"
        report.write_text(
            "PASS\nQuinn（Quality 部门）\n\n跨会话独立性声明：本复核与本实现跨会话独立完成。\n",
            encoding="utf-8")
        out = self.root / ("exec-relay-block-%d.txt" % self._name_counter)
        return self._run("relay-exec", "--packet", str(packet),
                         "--report", str(report), "--base", "HEAD",
                         "--repo", str(self.repo),
                         "--verify-tool", str(self.stub),
                         "--pkg-lint-tool", str(self.stub),
                         "--out", str(out))

    # --- relay-quality -----------------------------------------------------

    def test_relay_quality_english_review_focus_reaches_next_gate(self) -> None:
        zh = self._relay_quality(self._packet("**复核重点**："))
        for header in ("**Review Focus**:",
                       "- Review Focus (`复核重点`):",
                       "Review Focus:"):
            en = self._relay_quality(self._packet(header))
            self.assertEqual(en.returncode, zh.returncode, msg=header)
            self.assertEqual(en.stderr, zh.stderr, msg=header)
            self.assertNotIn("no 复核重点 section", en.stderr, msg=header)
            # alias passes the focus gate and fails at the next one
            self.assertIn("report status is PENDING", en.stderr, msg=header)

    # --- relay-exec ----------------------------------------------------------

    def test_relay_exec_english_review_focus_echoed_like_chinese(self) -> None:
        zh = self._relay_exec(self._packet("**复核重点**："))
        self.assertEqual(zh.returncode, 0, zh.stdout + zh.stderr)
        self.assertIn("Confirm the alias is honored.", zh.stdout)
        for header in ("**Review Focus**:",
                       "- Review Focus (`复核重点`):",
                       "Review Focus:"):
            en = self._relay_exec(self._packet(header))
            self.assertEqual(en.returncode, 0, msg=header)
            self.assertIn("Confirm the alias is honored.", en.stdout, msg=header)


if __name__ == "__main__":
    unittest.main()
