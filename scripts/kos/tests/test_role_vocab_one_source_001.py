"""KOS-ROLE-VOCAB-ONE-SOURCE-001: one role vocabulary for blocks and reports.

Incident (2026-12-01): three reports were rejected for the same cause — the
role string used at dispatch time and the role string accepted at lint time
came from different places.  The roster spells ``Quality``; a worker wrote
``Quality 部门`` in NEXT-HANDOFF and the English-only rule (R6) fired on it.
Elsewhere ``Executor（代码）部门`` failed to match a roster member at claim
time with a false "nobody is free" error.

Contract under test (red-first):
- ``scripts/kos/kos_roles.py`` parses ROSTER.md into the canonical member-role
  vocabulary; department-pool names / old duties are explicit aliases.
- ``resolve()`` MAPS aliases (``Quality 部门`` -> ``Quality``,
  ``executor（文档）`` -> ``Executor（记录/文档）``, ``publish`` ->
  ``Executor（记录/文档）``); ``check_role()`` REFUSES them with a message
  naming the canonical form and quoting the roster line — never a silent
  rewrite in a generated artifact.
- Unknown strings are refused with the list of valid roles.
- Both consumers import the module: ``kos-block.sh`` refuses a non-canonical
  role at block-generation time, ``kos-report-lint.py`` validates the
  NEXT-HANDOFF ``next_role`` and takes its R6 department-name vocabulary from
  ``kos_roles`` instead of a second literal.
- A guard test fails if a second hardcoded role list reappears in either
  consumer, and a behavioural test proves the lint reads the ROSTER (not a
  baked list): a role that exists only in the fixture roster is accepted.

Everything runs against temp dirs; the real roster / board / reports are never
touched.
"""
from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
LINT = KOS / "kos-report-lint.py"
BLOCK = KOS / "kos-block.sh"
ROLES_MODULE = KOS / "kos_roles.py"
PY = sys.executable

# Fixture roster: six member roles + the department-pool table, plus one role
# ("Turbo") that exists ONLY here — proof the consumers read the roster file
# rather than a list baked into the source.
ROSTER = """# 名册（测试夹具，2026-12-01）
| 名字 | 角色 | 当前担任者 | 角色卡 |
|---|---|---|---|
| Jack | PM | Human | Jack.md |
| Quinn | Quality | Claude | Quinn.md |
| Rex | Turbo | Claude | Rex.md |
| Cole | Executor（代码） | Codex | Cole.md |
| Wendy | Executor（记录/文档） | Claude | Wendy.md |
| Pete | Preflight | Claude | Pete.md |
| Nick | 架构 / 设计 | Claude | Nick.md |

## 部门池与流转规则（测试夹具）

| 部门池 | 全员名单 | 对应单卡 |
|---|---|---|
| Executor（代码）部门 | Cole | Cole.md |
| Executor（文档）部门 | Wendy | Wendy.md |
| Quality 部门 | Quinn | Quinn.md |
| Publish 部门 | Wendy | Wendy.md |
| Preflight 部门 | Pete | Pete.md |
| 架构 / 设计 部门 | Nick | Nick.md |
"""

SHA64 = "a" * 64


def _env_with_roster(roster_path: Path) -> dict:
    env = os.environ.copy()
    env["KOS_ROSTER"] = str(roster_path)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return env


class RoleVocabularyUnitTests(unittest.TestCase):
    """The single module: canonical accepted, alias mapped or refused."""

    def setUp(self) -> None:
        sys.path.insert(0, str(KOS))
        import kos_roles  # noqa: E402
        self.kos_roles = kos_roles
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-roles-")
        self.roster_file = Path(self._tmp.name) / "ROSTER.md"
        self.roster_file.write_text(ROSTER, encoding="utf-8")
        self.roster = kos_roles.load_roster(self.roster_file)

    def tearDown(self) -> None:
        self._tmp.cleanup()
        sys.path.remove(str(KOS))

    def test_canonical_roles_parsed_from_roster(self) -> None:
        roles = self.roster.canonical_roles
        for expected in ("PM", "Quality", "Executor（代码）", "Executor（记录/文档）",
                         "Preflight", "架构 / 设计", "Turbo"):
            self.assertIn(expected, roles)

    def test_canonical_accepted(self) -> None:
        self.assertEqual(self.kos_roles.check_role("Quality", self.roster), "Quality")
        self.assertEqual(self.kos_roles.check_role("Turbo", self.roster), "Turbo")
        self.assertEqual(
            self.kos_roles.check_role("Executor（记录/文档）", self.roster),
            "Executor（记录/文档）")

    def test_alias_mapped_by_resolver(self) -> None:
        res = self.kos_roles.resolve("Quality 部门", self.roster)
        self.assertEqual(res.canonical, "Quality")
        self.assertEqual(res.via, "alias")
        self.assertIn("Quality 部门", res.roster_line)
        self.assertEqual(
            self.kos_roles.resolve("executor（文档）", self.roster).canonical,
            "Executor（记录/文档）")
        self.assertEqual(
            self.kos_roles.resolve("publish", self.roster).canonical,
            "Executor（记录/文档）")

    def test_alias_refused_with_fix_and_roster_line(self) -> None:
        with self.assertRaises(self.kos_roles.RoleError) as ctx:
            self.kos_roles.check_role("Quality 部门", self.roster)
        msg = str(ctx.exception)
        self.assertIn("Quality", msg)          # canonical form named
        self.assertIn("Quality 部门 | Quinn", msg)  # roster line quoted
        self.assertIn("正名", msg)

    def test_unknown_refused_with_valid_list(self) -> None:
        with self.assertRaises(self.kos_roles.RoleError) as ctx:
            self.kos_roles.check_role("Wizardry", self.roster)
        msg = str(ctx.exception)
        self.assertIn("Wizardry", msg)
        self.assertIn("Executor（代码）", msg)   # valid roles listed
        self.assertIn("Quality", msg)

    def test_member_name_resolves_to_role(self) -> None:
        res = self.kos_roles.resolve("Quinn", self.roster)
        self.assertEqual(res.canonical, "Quality")
        self.assertEqual(res.via, "member")
        # A badge holder's own name is a legitimate value in the role slot:
        # `kos-block.sh --role Lucy` is the long-standing usage and every
        # KOS test fixture (tools/ included) relies on it.
        self.assertEqual(self.kos_roles.check_role("Quinn", self.roster), "Quality")
        # `allow_member` is a no-op kept for call-site compatibility.
        self.assertEqual(
            self.kos_roles.check_role("Quinn", self.roster, allow_member=True),
            "Quality")

    def test_member_names_come_from_the_roster_not_a_literal(self) -> None:
        # `Rex` only exists in the fixture roster (role `Turbo` only there too),
        # so a hardcoded name list in the module could not resolve it.
        self.assertEqual(self.kos_roles.check_role("Rex", self.roster), "Turbo")

    def test_true_unknown_still_refused_when_roster_present(self) -> None:
        # The leniency above must not swallow typos when the roster IS readable.
        with self.assertRaises(self.kos_roles.RoleError):
            self.kos_roles.check_role("Lucie", self.roster)

    def test_without_roster_unverifiable_passes_but_alias_still_refused(self) -> None:
        # CI has no ~/.kos-work roster: a person name cannot be recognised, so
        # refusing it would break every legacy `--role Lucy` fixture. The gate
        # therefore stays silent on unverifiable text ...
        # (Clear the env first: another test module in the same run may have
        # exported KOS_ROSTER, and roster lookup is env-driven by design. The
        # paths point nowhere so the developer's own ~/.kos-work roster cannot
        # leak in — CI simply has no such directory at all.)
        with mock.patch.dict(os.environ, {
                "KOS_ROSTER": str(Path(self._tmp.name) / "no-ROSTER.md"),
                "KOS_HOME": str(Path(self._tmp.name) / "no-kos-home")}):
            self.assertIsNone(self.kos_roles.load_roster())
            self.assertEqual(self.kos_roles.check_role("Lucy", None), "Lucy")
        # ... while what the module KNOWS is wrong (a department-pool alias) is
        # still refused without a roster — that is the drift class this task
        # exists for, and it does not need the roster to detect.
        with self.assertRaises(self.kos_roles.RoleError):
            self.kos_roles.check_role("Quality 部门", None)
        with self.assertRaises(self.kos_roles.RoleError):
            self.kos_roles.check_role("Executor（代码）部门", None)

    def test_composite_name_and_role(self) -> None:
        self.assertEqual(
            self.kos_roles.check_role("Jack（PM）", self.roster, allow_member=True),
            "PM")
        self.assertEqual(
            self.kos_roles.check_role("Quinn（Quality 部门）", self.roster,
                                      allow_member=True),
            "Quality")

    def test_department_name_pattern_covers_vocabulary(self) -> None:
        pat = self.kos_roles.department_name_pattern(self.roster)
        for name in ("Quality 部门", "Executor（代码）部门", "Executor（文档）部门",
                     "架构 / 设计 部门", "架构／设计部门"):
            self.assertRegex(name, pat)


class ReportLintRoleTests(unittest.TestCase):
    """kos-report-lint.py validates next_role through the shared vocabulary."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-role-lint-")
        self.root = Path(self._tmp.name)
        self.roster_file = self.root / "ROSTER.md"
        self.roster_file.write_text(ROSTER, encoding="utf-8")
        self.reports = self.root / "reports"
        self.reports.mkdir()
        # Empty ack book: grandfathering does NOT apply (see R6 tests).
        (self.root / "REPORT_ACK.json").write_text('{"acked": {}}', encoding="utf-8")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _report(self, next_role: str) -> Path:
        src = self.root / "input.md"
        src.write_text("executor report\n", encoding="utf-8")
        src_sha = hashlib.sha256(src.read_bytes()).hexdigest()
        body = (
            "DONE\n"
            "Cole, Executor; runtime identity: Codex.\n"
            "\n"
            "## Summary\n"
            "\n"
            "Implemented the shared role vocabulary.\n"
            "\n"
            "## 下一站接力（O41）\n"
            "\n"
            "next_role: %s\n" % next_role
            + "next_step: hand the report to Quality review\n"
            + "\n"
            "已交牌：set Cole idle KOS-ROLE-VOCAB-ONE-SOURCE-001\n"
            "\n"
            "```text\n"
            "交回：Jack（PM）\n"
            "结论：role vocabulary wired\n"
            "报告：reports/code-r1.md\n"
            "```\n"
            "\n"
            "NEXT-HANDOFF: next_role=%s ; packet_type=quality-review ; "
            "input=%s+%s\n" % (next_role, src, src_sha)
        )
        p = self.reports / "code-r1.md"
        p.write_text(body, encoding="utf-8")
        return p

    def _run(self, report: Path) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(LINT), str(report), "--require-o41"],
            capture_output=True, text=True,
            env=_env_with_roster(self.roster_file), timeout=120)

    def test_canonical_next_role_passes(self) -> None:
        r = self._run(self._report("Quality"))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("R6_ENGLISH_ONLY", r.stdout + r.stderr)

    def test_alias_next_role_accepted_by_lint(self) -> None:
        """Lint is tolerant: the relay toolchain renders pool names itself.

        The strict gate is at generation time (see BlockGenerationRoleTests);
        a report that already exists must not be rejected for using a name the
        vocabulary knows — that was the incident (R6 fired on ``Quality 部门``).
        """
        r = self._run(self._report("Quality 部门"))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("R6_ENGLISH_ONLY", r.stdout + r.stderr)

    def test_unknown_next_role_refused_with_list(self) -> None:
        r = self._run(self._report("Wizardry"))
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 1, out)
        self.assertIn("R7_ROLE_VOCAB", out)
        self.assertIn("Executor（代码）", out)

    def test_roster_only_role_accepted(self) -> None:
        """Turbo exists only in the fixture roster -> the lint reads the roster."""
        r = self._run(self._report("Turbo"))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_person_next_role_accepted(self) -> None:
        r = self._run(self._report("Jack（PM）"))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_no_roster_leaves_person_next_role_alone(self) -> None:
        """CI has no ~/.kos-work roster; `next_role=Jack` must still pass.

        With no roster a person name is indistinguishable from a typo, so R7
        stays silent instead of rejecting the ordinary hand-back (this exact
        case failed CI on PR #526: test_relay_r5_position_lint_001).
        """
        report = self._report("Jack")
        env = os.environ.copy()
        env["KOS_ROSTER"] = str(self.root / "missing-ROSTER.md")
        env["KOS_HOME"] = str(self.root / "missing-kos-home")
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        r = subprocess.run([PY, "-B", str(LINT), str(report), "--require-o41"],
                           capture_output=True, text=True, env=env, timeout=120)
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 0, out)
        self.assertNotIn("R7_ROLE_VOCAB", out)


class BlockGenerationRoleTests(unittest.TestCase):
    """kos-block.sh refuses a non-canonical role at generation time."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-role-block-")
        self.root = Path(self._tmp.name)
        self.roster_file = self.root / "ROSTER.md"
        self.roster_file.write_text(ROSTER, encoding="utf-8")
        self.pkg = self.root / "Universe-Keyboard" / "TASK-1" / "instructions" / "code-r1.md"
        self.pkg.parent.mkdir(parents=True)
        self.pkg.write_text("packet\n", encoding="utf-8")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _run(self, role: str, name: str) -> subprocess.CompletedProcess:
        params = self.root / (name + ".params.txt")
        block = self.root / (name + ".block.txt")
        return subprocess.run(
            ["bash", str(BLOCK), "Quinn（Quality）", "step", str(self.pkg),
             str(params), str(block), "--task-id", "TASK-1", "--role", role],
            capture_output=True, text=True,
            env=_env_with_roster(self.roster_file), timeout=120)

    def test_canonical_role_written(self) -> None:
        r = self._run("Quality", "ok")
        self.assertEqual(r.returncode, 0, r.stderr)
        block = (self.root / "ok.block.txt").read_text(encoding="utf-8")
        self.assertIn("角色：Quality\n", block)
        self.assertEqual(len(block.strip().splitlines()), 5)

    def test_alias_role_refused_before_writing(self) -> None:
        r = self._run("Quality 部门", "bad")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("正名", r.stderr)
        self.assertFalse((self.root / "bad.block.txt").exists(),
                         "refused role must not leave a block behind")

    def test_warn_flag_allows_but_prints(self) -> None:
        env = _env_with_roster(self.roster_file)
        env["KOS_ROLE_VOCAB_WARN"] = "1"
        params = self.root / "warn.params.txt"
        block = self.root / "warn.block.txt"
        r = subprocess.run(
            ["bash", str(BLOCK), "Quinn（Quality）", "step", str(self.pkg),
             str(params), str(block), "--task-id", "TASK-1", "--role", "Quality 部门"],
            capture_output=True, text=True, env=env, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("正名", r.stderr)
        # Warning-only mode never rewrites the user's string on disk.
        self.assertIn("角色：Quality 部门\n", block.read_text(encoding="utf-8"))

    def test_badge_holder_name_accepted(self) -> None:
        """`--role <worker name>` is the historical usage; it must keep working."""
        r = self._run("Cole", "member")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("角色：Cole\n", (self.root / "member.block.txt").read_text(encoding="utf-8"))

    def test_without_roster_name_passes_but_department_suffix_refused(self) -> None:
        """The gate must not need a roster to catch the drift it exists for."""
        env = os.environ.copy()
        env["KOS_ROSTER"] = str(self.root / "missing-ROSTER.md")
        env["KOS_HOME"] = str(self.root / "missing-kos-home")
        env["PYTHONDONTWRITEBYTECODE"] = "1"

        def run(role: str, name: str) -> subprocess.CompletedProcess:
            return subprocess.run(
                ["bash", str(BLOCK), "Quinn（Quality）", "step", str(self.pkg),
                 str(self.root / (name + ".params.txt")),
                 str(self.root / (name + ".block.txt")),
                 "--task-id", "TASK-1", "--role", role],
                capture_output=True, text=True, env=env, timeout=120)

        ok = run("Cole", "no-roster-member")
        self.assertEqual(ok.returncode, 0, ok.stderr)
        for role, name in (("Quality 部门", "no-roster-dept"),
                           ("Executor（代码）部门", "no-roster-exec")):
            bad = run(role, name)
            self.assertNotEqual(bad.returncode, 0, bad.stderr)
            self.assertIn("正名", bad.stderr)
            self.assertFalse((self.root / (name + ".block.txt")).exists())


class SingleSourceGuardTests(unittest.TestCase):
    """No second hardcoded role list may reappear in any consumer."""

    # The literal fragments the consumers used before this task.  Their return
    # would mean a second role vocabulary copy came back.
    FORBIDDEN_FRAGMENTS = {
        "kos-report-lint.py": [
            r"(?:Quality|Executor|Publish|Preflight",
            "Quality\\s*部门",
            "Executor·代码",
        ],
        "kos-block.sh": [
            "Executor（代码）部门",
            "Quality 部门",
        ],
        # The legacy alias tables that lived in these three tools.
        "kos_handoff.py": [
            '"preflightreviewer"',
            '"独立architecture审查"',
        ],
        "kos-board.py": [
            '"executor（文档）"',
            '"arch-review": "架构 / 设计"',
        ],
        "kos_seat_guard.py": [
            '"质量" in norm',
            'norm.startswith("publish")',
        ],
    }

    CONSUMERS = ("kos-report-lint.py", "kos-block.sh", "kos_handoff.py",
                 "kos-board.py", "kos_seat_guard.py")

    def test_consumers_import_the_shared_module(self) -> None:
        for name in self.CONSUMERS:
            src = (KOS / name).read_text(encoding="utf-8")
            self.assertIn(
                "kos_roles", src,
                "%s does not import the shared role vocabulary" % name)

    def test_no_second_role_list_in_consumers(self) -> None:
        for name, fragments in self.FORBIDDEN_FRAGMENTS.items():
            src = (KOS / name).read_text(encoding="utf-8")
            for fragment in fragments:
                self.assertNotIn(
                    fragment, src,
                    "%s carries a second hardcoded role vocabulary: %r" % (name, fragment))


if __name__ == "__main__":
    unittest.main()
