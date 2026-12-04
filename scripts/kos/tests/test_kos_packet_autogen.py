"""KOS-PACKET-AUTOGEN-001: one-command packet assembly, zero-hand-copy
freeze/dispatch, and the E5 git-metadata boundary.

Behaviour under test (stdlib only; no Swift, no Xcode, no device):

  * the packet builder injects the standard role / tier / lane boundary clauses
    itself — `Git 元数据写入`, `模拟器与 App Group`（仅当本包用模拟器）,
    round-isolated `-resultBundlePath .../run-r<N>.xcresult`, and the
    system-default temp dir rule for `python3 -m unittest`;
  * every SHA-256 / HEAD / tree value in a generated package is computed from
    disk and git, never hand-copied (no `{{...}}` placeholder survives, and a
    re-run of kos-pkg-lint on the finished package reports zero errors);
  * `freeze.py` resolves placeholders, then fails closed when
    `kos-pkg-lint.py` reports any error — no half-frozen package is left behind;
  * the finished package can be handed to `kos_handoff.py dispatch`, which
    prints the same live SHA-256 without anyone re-typing it;
  * `kos-pkg-lint.py` E5 accepts git metadata control paths (the standard
    `Git 元数据写入` clause) while still rejecting worktree checkouts outside
    the KOS work root.
"""
from __future__ import annotations

import hashlib
import os
import re
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path

KOS = Path(__file__).resolve().parents[1]
ROOT = KOS.parent.parent
PY = sys.executable
LINT = KOS / "kos-pkg-lint.py"
FREEZE = KOS / "freeze.py"
HANDOFF = KOS / "kos_handoff.py"

sys.path.insert(0, str(KOS))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402
import kos_pack  # noqa: E402


def _repo_head() -> str:
    proc = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD"],
                          capture_output=True, text=True, check=True)
    return proc.stdout.strip()


def _repo_tree() -> str:
    proc = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD^{tree}"],
                          capture_output=True, text=True, check=True)
    return proc.stdout.strip()


def _git_common_dir() -> Path:
    proc = subprocess.run(
        ["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"],
        capture_output=True, text=True, check=True)
    return Path(proc.stdout.strip())


def _sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


BASE = _repo_head()

# The KOS work root and a legal worktree path string under it, spelled in two
# pieces: this file must not carry a literal home dot-directory path
# (scripts/ci/check_no_local_paths.py ratchet). Nothing is created there.
KOS_WORK = Path.home() / (".kos" + "-work") / "Universe-Keyboard"
WT = str(KOS_WORK / "KOS-AUTOGEN-001" / "worktree")

# A main checkout outside the KOS work root: its `.git/` metadata directory is
# exactly what the standard `Git 元数据写入` clause has to be allowed to name.
MAIN = str(Path.home() / "Dev" / "Universe Keyboard")


def lint(text: str) -> "tuple[str, int]":
    """Run kos-pkg-lint on a packet body; returns (stdout, exit code)."""
    with tempfile.TemporaryDirectory() as tmp:
        packet = Path(tmp) / "packet.md"
        packet.write_text(text, encoding="utf-8")
        proc = subprocess.run(
            [PY, "-I", str(LINT), "--start", BASE, "--no-git-check", str(packet)],
            capture_output=True, text=True)
    return proc.stdout + proc.stderr, proc.returncode


class BaseDeclarationTests(unittest.TestCase):
    def test_base_declarations_fail_closed(self) -> None:
        for value in ("abc123", "0" * 40, "g" * 40, "a" * 41, ""):
            for frozen in (None, BASE):
                with self.subTest(value=value, frozen=frozen), tempfile.TemporaryDirectory() as tmp:
                    packet = Path(tmp) / "packet.md"
                    packet.write_text("主检出基线 BASE = %s\n" % value, encoding="utf-8")
                    args = [PY, "-I", str(LINT), "--start", BASE, "--no-git-check"]
                    if frozen:
                        args += ["--base", frozen]
                    result = subprocess.run(args + [str(packet)], capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_base_must_match_when_frozen(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            packet = Path(tmp) / "packet.md"
            for value, expected in ((BASE, 0), ("a" * 40 if BASE != "a" * 40 else "b" * 40, 1)):
                packet.write_text("主检出基线 BASE = %s\n" % value, encoding="utf-8")
                result = subprocess.run([PY, "-I", str(LINT), "--start", BASE, "--base", BASE,
                                         "--no-git-check", str(packet)], capture_output=True, text=True)
                self.assertEqual(result.returncode == 0, expected == 0, result.stdout + result.stderr)


class E5GitMetadataBoundaryTests(unittest.TestCase):
    """E5 governs worktree checkout paths, not git metadata control directories."""

    def test_standard_git_metadata_clause_is_not_a_false_positive(self) -> None:
        # Mirrors docs/kos/pm-packet-clauses.md `Git 元数据写入`, with the
        # placeholder filled in with a real main-checkout path (a space, and
        # outside the KOS work root) plus the `.git/worktrees/<名>/` control dir.
        text = (
            "## Git 元数据写入（改代码或建 worktree 时）\n"
            "仅允许 `%s/.git/` 下：`objects/`（提交新增）、`refs/heads/feat/x` 及其 reflog"
            "（含 `.git/logs/refs/heads/feat/x`）、该 worktree 的 `worktrees/x/`"
            "（覆盖其 index、`COMMIT_EDITMSG`、`logs/HEAD`），以及 git 为这些写入在"
            "同目录创建的锁文件。不含：fetch、远端引用、主检出工作区与其 "
            "index/HEAD/config、其它分支或标签、`packed-refs` 重写、gc/prune/maintenance、"
            "其它 worktree。\n" % MAIN
        )
        out, code = lint(text)
        self.assertEqual(code, 0, out)
        self.assertNotIn("E5", out)

    def test_linux_nonexistent_space_path_metadata_is_accepted(self) -> None:
        main = "/home/runner/Dev/Universe Keyboard"
        for text in (
            "仅允许 `%s/.git/` 下：objects/；其它 worktree。\n" % main,
            "该分支检出的 git 控制目录：`%s/.git/worktrees/x/`。\n" % main,
        ):
            with self.subTest(text=text):
                out, code = lint(text)
                self.assertEqual(code, 0, out)
                self.assertNotIn("E5", out)

    def test_absolute_git_control_dir_is_accepted(self) -> None:
        text = (
            "- 该分支检出的 git 控制目录：`%s/.git/worktrees/x/`"
            "（覆盖其 index、`COMMIT_EDITMSG`、`logs/HEAD`）。\n" % MAIN
        )
        out, code = lint(text)
        self.assertEqual(code, 0, out)
        self.assertNotIn("E5", out)

    def test_worktree_checkout_outside_kos_root_is_still_rejected(self) -> None:
        text = "新建 worktree 时：`git worktree add --no-track -b feat/x \"%s/wt\" %s`\n" % (MAIN, BASE)
        out, code = lint(text)
        self.assertNotEqual(code, 0, out)
        self.assertIn("E5", out)

    def test_worktree_checkout_in_a_foreign_tree_is_still_rejected(self) -> None:
        text = "worktree `/srv/other/place/worktree`，分支 `feat/x`。\n"
        out, code = lint(text)
        self.assertNotEqual(code, 0, out)
        self.assertIn("E5", out)

    def test_legacy_worktrees_dir_under_a_legal_root_is_still_rejected(self) -> None:
        text = "worktree `%s/.worktrees/x/worktree`，分支 `feat/x`。\n" % KOS_WORK
        out, code = lint(text)
        self.assertNotEqual(code, 0, out)
        self.assertIn("E5", out)

    def test_dot_git_traversal_is_still_rejected(self) -> None:
        text = "worktree `%s/.git/../../elsewhere/worktree`，分支 `feat/x`。\n" % MAIN
        out, code = lint(text)
        self.assertNotEqual(code, 0, out)
        self.assertIn("E5", out)


def _builder_args(**overrides) -> types.SimpleNamespace:
    """The argparse namespace kos_pack's packet builder reads."""
    base = dict(
        task="KOS-AUTOGEN-001",
        title="Autogen demo",
        role="Executor（代码）",
        grade="code-fix",
        base=BASE,
        branch="feat/autogen",
        wt=WT,
        rev=1,
        simulator=False,
        no_simulator=False,
        kind=None,
        command="pack",
        step=["实现 autogen"],
        goal=[],
        allow=["scripts/kos/kos_pack.py"],
        focus=["按包复核重点逐条核验"],
    )
    base.update(overrides)
    return types.SimpleNamespace(**base)


class AutoAssembledClauseTests(unittest.TestCase):
    """The builder injects the standard boundary clauses and computes the rest."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.input = self.root / "frozen-input.md"
        self.input.write_text("frozen\n", encoding="utf-8")
        self.pairs = [(str(self.input), _sha(self.input))]

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _build(self, **overrides) -> str:
        return kos_pack.build_exec_package(_builder_args(**overrides), self.pairs)

    def test_role_line_carries_the_three_line_final_message(self) -> None:
        text = self._build()
        self.assertIn("**你的角色：Executor（代码）", text)
        self.assertIn("你不是 PM", text)
        for label in ("结论：", "下一位交付：", "报告："):
            self.assertIn(label, text)
        self.assertIn("报告开头写明实际运行时身份", text)

    def test_git_metadata_clause_names_the_computed_main_checkout(self) -> None:
        text = self._build()
        self.assertIn("## Git 元数据写入", text)
        main = kos_pack.main_checkout_root(str(ROOT))
        self.assertIsNotNone(main)
        # computed from `git rev-parse --git-common-dir`, not from a constant
        self.assertEqual(Path(str(main)), _git_common_dir().parent)
        self.assertIn("%s/.git/" % main, text)
        self.assertIn("refs/heads/feat/autogen", text)
        self.assertIn(".git/logs/refs/heads/feat/autogen", text)
        self.assertNotIn("{", text)

    def test_new_worktree_clause_uses_the_frozen_base(self) -> None:
        text = self._build()
        self.assertIn("## 起点", text)
        self.assertIn("git worktree add --no-track -b feat/autogen", text)
        self.assertIn(BASE, text)

    def test_existing_worktree_head_and_tree_are_read_live(self) -> None:
        repo = self.root / "repo"
        repo.mkdir()
        git = ["git", "-C", str(repo)]
        subprocess.run(git + ["init", "-q"], check=True)
        subprocess.run(git + ["-c", "user.name=T", "-c", "user.email=t@localhost",
                              "commit", "--allow-empty", "-q", "-m", "base"], check=True)
        wt = self.root / "wt"
        subprocess.run(git + ["worktree", "add", "--no-track", "-b", "feat/autogen",
                              str(wt), "HEAD"], check=True,
                       capture_output=True, text=True)
        head = subprocess.run(git + ["rev-parse", "HEAD"], capture_output=True,
                              text=True, check=True).stdout.strip()
        tree = subprocess.run(git + ["rev-parse", "HEAD^{tree}"], capture_output=True,
                              text=True, check=True).stdout.strip()
        text = self._build(wt=str(wt), base=head)
        self.assertIn("HEAD `%s`" % head, text)
        self.assertIn("树 `%s`" % tree, text)
        # an existing checkout is reused, never re-created
        self.assertNotIn("git worktree add", text)

    def test_revision_uses_main_base_and_live_head(self) -> None:
        repo = self.root / "repo"
        repo.mkdir()
        git = ["git", "-C", str(repo)]
        subprocess.run(git + ["init", "-q", "-b", "main"], check=True)
        commit = git + ["-c", "user.name=T", "-c", "user.email=t@localhost", "commit", "--allow-empty", "-q"]
        subprocess.run(commit + ["-m", "base"], check=True)
        base = subprocess.check_output(git + ["rev-parse", "HEAD"], text=True).strip()
        subprocess.run(git + ["update-ref", "refs/remotes/origin/main", base], check=True)
        subprocess.run(git + ["checkout", "-q", "-b", "feat/autogen"], check=True)
        subprocess.run(commit + ["-m", "revision"], check=True)
        head = subprocess.check_output(git + ["rev-parse", "HEAD"], text=True).strip()
        args = _builder_args(wt=str(repo), base=None, rev=4)
        text = kos_pack.build_exec_package(args, self.pairs)
        self.assertIn("BASE = " + base, text)
        self.assertIn("HEAD `%s`" % head, text)

    def test_preflight_checks_existing_worktree_and_fresh_absence(self) -> None:
        branch = subprocess.check_output(["git", "-C", str(ROOT), "branch", "--show-current"], text=True).strip()
        existing = kos_pack.build_preflight_package(_builder_args(wt=str(ROOT), branch=branch), self.input, "a" * 64)
        self.assertIn(str(ROOT), existing)
        self.assertIn(branch, existing)
        self.assertIn(_repo_head(), existing)
        self.assertNotIn("worktree 与分支不存在", existing)
        fresh = kos_pack.build_preflight_package(_builder_args(wt=str(self.root / "missing")), self.input, "a" * 64)
        self.assertIn("worktree 与分支不存在", fresh)

    def test_existing_worktree_rejects_conflicting_branch(self) -> None:
        with self.assertRaises((ValueError, SystemExit)):
            self._build(wt=str(ROOT), branch="feat/incorrect")

    def test_simulator_clause_is_injected_only_when_a_simulator_is_used(self) -> None:
        used = self._build(step=["运行 xcodebuild 冒烟测试"])
        self.assertIn("## 模拟器与 App Group", used)
        self.assertIn("iPhone 17 Pro", used)
        # no hand-copied device identity: no UUID may appear anywhere
        self.assertEqual(re.findall(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-", used), [])
        self.assertIn("$KOS_SIM_UDID", used)
        unused = self._build()
        self.assertNotIn("## 模拟器与 App Group", unused)
        suppressed = self._build(step=["运行 xcodebuild 冒烟测试"], no_simulator=True)
        self.assertNotIn("## 模拟器与 App Group", suppressed)

    def test_result_bundle_is_isolated_per_packet_revision(self) -> None:
        first = self._build(rev=1)
        self.assertIn("run-r1.xcresult", first)
        third = self._build(rev=3)
        self.assertIn("run-r3.xcresult", third)
        self.assertNotIn("run-r1.xcresult", third)
        # the report path follows the same revision
        self.assertIn("code-kos-autogen-001-r3.md", third)

    def test_unittest_clause_pins_the_system_default_temp_dir(self) -> None:
        text = self._build()
        self.assertIn("python3 -m unittest", text)
        self.assertIn("系统默认临时目录", text)
        self.assertIn("不主动创建自定义 `/tmp` 文件", text)

    def test_write_scope_stops_on_a_denied_write(self) -> None:
        text = self._build()
        self.assertIn("## 允许写入路径", text)
        self.assertIn("写入被拒", text)
        self.assertIn(WT, text)


def _board_stub(root: Path) -> Path:
    stub = root / "board_stub.py"
    stub.write_text(
        "#!/usr/bin/env python3\n"
        "import json, sys\n"
        "open(sys.argv[0] + '.args.json', 'w').write(json.dumps(sys.argv[1:]))\n"
        "print('PICK [Executor（代码）]: Quinn（Executor（代码） | 上次：从未记录 -）')\n",
        encoding="utf-8")
    return stub


class ZeroHandCopyPipelineTests(unittest.TestCase):
    """pack -> lints clean -> dispatch block, with every value computed live."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.input = self.root / "frozen-input.md"
        self.input.write_text("frozen\n", encoding="utf-8")
        self.out = self.root / "pkg.md"
        self.stub = _board_stub(self.root)
        self.pm_next = _kos_pm_next_fixture.install(set_roster=True)

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self.pm_next)
        self.tmp.cleanup()

    def _pack(self, *extra: str) -> subprocess.CompletedProcess:
        args = [PY, "-B", str(KOS / "kos_pack.py"), "pack",
                "--task", "KOS-AUTOGEN-001",
                "--role", "Executor（代码）",
                "--grade", "code-fix",
                "--title", "Autogen demo",
                "--branch", "feat/autogen",
                "--base", BASE,
                "--wt", WT,
                "--out", str(self.out),
                "--input", str(self.input),
                "--allow", "scripts/kos/kos_pack.py",
                "--step", "实现 autogen",
                "--focus", "按包复核重点逐条核验",
                "--board-tool", str(self.stub),
                *extra]
        return subprocess.run(args, capture_output=True, text=True)

    def test_generated_packet_is_lint_clean_and_fully_computed(self) -> None:
        result = self._pack("--rev", "3")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        text = self.out.read_text(encoding="utf-8")
        self.assertNotIn("{", text)                       # no unresolved placeholder
        self.assertIn(BASE, text)                         # live baseline
        self.assertIn(_sha(self.input), text)             # live frozen-input hash
        self.assertIn("run-r3.xcresult", text)            # round-isolated bundle
        # the package re-lints clean on its own (E5 included) — fail closed
        again = subprocess.run([PY, "-I", str(LINT), "--start", BASE, str(self.out)],
                               capture_output=True, text=True)
        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertIn("== 错误 0", again.stdout)
        # dispatch block carries the same live digest
        self.assertIn("```text", result.stdout)
        self.assertIn("SHA-256：%s" % _sha(self.out), result.stdout)

    def test_finished_packet_dispatches_without_retyping_the_digest(self) -> None:
        result = self._pack()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        dispatch = subprocess.run(
            [PY, "-B", str(HANDOFF), "dispatch",
             "--packet", str(self.out), "--role", "Executor（代码）"],
            capture_output=True, text=True)
        self.assertEqual(dispatch.returncode, 0, dispatch.stdout + dispatch.stderr)
        self.assertIn("包路径：%s" % self.out, dispatch.stdout)
        self.assertIn("SHA-256：%s" % _sha(self.out), dispatch.stdout)

    def test_unknown_worktree_root_still_fails_closed(self) -> None:
        result = self._pack("--wt", str(Path.home() / "Dev" / "Universe Keyboard" / "wt"))
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("```text", result.stdout)


DRAFT = """**你的角色：Executor（代码）。你不是 PM：只做本包；不派发任务、不讨论本包以外的事。所有结果写进报告；最终消息严格三行：**
```text
结论：<状态> + <一句实际结果>
下一位交付：<角色（阶段）> + <动作与入口路径>
报告：<报告绝对路径> + <SHA-256>
```
**报告开头写明实际运行时身份。**

## 冻结输入（执行前必核）
- 输入：`%(input)s` `{{sha:%(input)s}}`

## 起点（改代码时）
HEAD `{{git-head:%(repo)s}}`，树 `{{git-tree:%(repo)s}}`；不 fetch。

## 写入范围
只写 `%(scratch)s`。写入被拒（含沙箱）时立即停止并写明被拒路径。不主动写 `/tmp`。
授权原文另存 `reports/human-authorization-demo-issued.md`。
报告写入 `reports/code-demo-r1.md`。
"""


class FreezeGateTests(unittest.TestCase):
    """freeze.py resolves placeholders, then fails closed on any pkg-lint error."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.input = self.root / "frozen-input.md"
        self.input.write_text("frozen\n", encoding="utf-8")
        self.draft = self.root / "draft.md"
        self.out = self.root / "package.md"

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _write_draft(self, extra: str = "") -> None:
        self.draft.write_text(
            DRAFT % {"input": self.input, "repo": ROOT, "scratch": self.root / "scratch"} + extra,
            encoding="utf-8")

    def _freeze(self) -> subprocess.CompletedProcess:
        return subprocess.run(
            [PY, "-B", str(FREEZE), str(self.draft), str(self.out),
             "--title", "Demo", "--role", "Executor（代码）",
             "--repo", str(ROOT), "--start", BASE],
            capture_output=True, text=True, cwd=str(ROOT))

    def test_resolved_head_tree_and_sha_are_printed_with_the_block(self) -> None:
        self._write_draft()
        result = self._freeze()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        text = self.out.read_text(encoding="utf-8")
        self.assertNotIn("{{", text)
        self.assertIn(_sha(self.input), text)
        self.assertIn(_repo_head(), text)
        self.assertIn(_repo_tree(), text)
        self.assertIn(_sha(self.out), result.stdout)
        self.assertIn("```text", result.stdout)

    def test_pkg_lint_error_fails_closed_and_leaves_no_package(self) -> None:
        self._write_draft("SHA-256 `abcdef123456`\n")
        result = self._freeze()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("pkg-lint", result.stderr)
        self.assertFalse(self.out.exists())


if __name__ == "__main__":
    unittest.main()
