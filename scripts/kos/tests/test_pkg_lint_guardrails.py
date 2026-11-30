"""Guardrail coverage for kos-pkg-lint E5–E8 and W5. Stdlib only."""
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "scripts/kos/kos-pkg-lint.py"
START = "a" * 40

# KOS-LINT-FIXTURE-CLEANUP-001: /tmp on macOS is a symlink to /private/tmp.
# The fixture cleanups used to register shutil.rmtree(root.parent.parent,
# ignore_errors=True) — i.e. the /tmp symlink itself, which rmtree refuses
# (OSError) and ignore_errors=True silently swallowed, so prefixed fixture
# dirs accumulated on macOS. Fixture cleanup must actually remove the
# session-created, explicitly-prefixed fixture root: resolve through the
# symlink, tolerate genuinely-missing paths, surface real removal failures,
# and refuse anything outside the guarded fixture namespace.
_TMP_BASE = "/tmp" if os.path.isdir("/tmp") else tempfile.gettempdir()
_TMP_BASE_REAL = os.path.realpath(_TMP_BASE)
_FIXTURE_DIR_PREFIXES = ("kos-e5-fixture-", "kos-e6-fixture-")


def _remove_fixture_tree(path: "Path | str") -> None:
    real = Path(os.path.realpath(str(path)))
    if not real.exists():
        return  # genuinely missing: nothing to clean
    if str(real.parent) != _TMP_BASE_REAL or not real.name.startswith(_FIXTURE_DIR_PREFIXES):
        raise AssertionError(f"refusing to remove non-fixture path: {real}")
    shutil.rmtree(str(real))

def run(text: str, extra: "list[str] | None" = None) -> subprocess.CompletedProcess[str]:
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "task-package-impl.md"
        path.write_text(text, encoding="utf-8")
        return subprocess.run(
            [sys.executable, "-I", str(SCRIPT), "--start", START, str(path),
             "--no-git-check", *(extra or [])],
            text=True, capture_output=True, check=False,
        )


# O111: baseline SHAs must be validated against real git objects by default.
# These tests exercise the default-on path, so they use a real commit SHA.
def _repo_head() -> str:
    return subprocess.run(
        ["git", "-C", str(ROOT), "rev-parse", "HEAD"],
        text=True, capture_output=True, check=True,
    ).stdout.strip()


class BaselineExistenceTests(unittest.TestCase):
    """KOS-LINT-BASELINE-GUARD-001 (O111): --start and 起点类 SHA must exist
    as commits in the local object database (git cat-file -e <sha>^{commit})."""

    REAL: str = ""

    @classmethod
    def setUpClass(cls) -> None:
        cls.REAL = _repo_head()

    def _lint(self, start: str, text: str, extra: "list[str] | None" = None) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "task-package-impl.md"
            path.write_text(text, encoding="utf-8")
            return subprocess.run(
                [sys.executable, "-I", str(SCRIPT), "--start", start, str(path), *(extra or [])],
                text=True, capture_output=True, check=False,
            )

    def test_nonexistent_start_sha_is_rejected_by_default(self) -> None:
        result = self._lint("f" * 40, "普通文本包。\n")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("E11", result.stdout)
        self.assertIn("f" * 8, result.stdout)

    def test_real_start_sha_passes(self) -> None:
        result = self._lint(self.REAL, "普通文本包。\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("E11", result.stdout)

    def test_nonexistent_context_baseline_sha_is_rejected(self) -> None:
        fake = "9" * 40
        result = self._lint(self.REAL, f"基线提交 {fake}\n")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("E11", result.stdout)
        self.assertIn(fake[:8], result.stdout)

    def test_real_context_baseline_sha_passes(self) -> None:
        result = self._lint(self.REAL, f"基线提交 {self.REAL}\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("E11", result.stdout)

    def test_no_git_check_skips_validation(self) -> None:
        result = self._lint("f" * 40, "纯文本 fixture。\n", extra=["--no-git-check"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("E11", result.stdout)

    def test_missing_git_dir_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            result = self._lint(self.REAL, "普通文本包。\n",
                                extra=["--repo-root", tmp])
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("E11", result.stdout)
            self.assertIn(".git", result.stdout)

class GuardrailTests(unittest.TestCase):
    def test_token_table_is_explicit(self) -> None:
        spec = importlib.util.spec_from_file_location("kos_pkg_lint", SCRIPT)
        module = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(module)
        self.assertEqual(len(module.E7_REQUIRED_TOKENS), 6)
        self.assertIn(("CODE_SIGN_IDENTITY=-", "-only-testing"), module.E7_REQUIRED_TOKENS)

    def test_worktree_under_repository_is_e5(self) -> None:
        result = run("新建 worktree：/Users/doubleshy0n/Dev/Universe Keyboard/.worktrees/key\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("E5 ", result.stdout)

    def test_arbitrary_absolute_worktree_is_e5(self) -> None:
        result = run("新建 worktree /srv/invalid/worktree\n")
        self.assertIn("E5 ", result.stdout)

    def test_external_kos_worktree_is_allowed(self) -> None:
        result = run("新建 worktree：~/.kos-work/Universe-Keyboard/KOS-PKG-LINT-001/worktree\n")
        self.assertNotIn("E5 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_historical_cleanup_is_exempt(self) -> None:
        result = run("清理旧 /Users/doubleshy0n/Dev/Universe Keyboard/.worktrees/key，不再使用。\n".replace("不再使用。", "。"))
        self.assertNotIn("E5 ", result.stdout)

    def test_obsolete_handoff_script_is_e6(self) -> None:
        result = run("使用 render_handoff_v1.py 交接。\n")
        self.assertIn("E6 ", result.stdout)

    def test_canonical_handoff_script_exists(self) -> None:
        result = run("python3 -I scripts/kos/kos_handoff.py render\n")
        self.assertNotIn("E6 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_wrong_signing_flag_is_e7(self) -> None:
        result = run("命令含 CODE_SIGNING_IDENTITY=-。\n")
        self.assertIn("CODE_SIGNING_IDENTITY=-", result.stdout)
        self.assertIn("E7 ", result.stdout)

    def test_incomplete_full_gate_is_e7(self) -> None:
        result = run("本地 full 门禁只写 swift-format lint 与 swift test KeyboardCore。\n")
        self.assertIn("缺少步骤", result.stdout)

    def test_complete_full_gate_passes(self) -> None:
        text = "\n".join([
            "本地 full 门禁与 CI 参数完整一致，但 -retry-tests-on-failure 不属于本地门禁。",
            "xcrun swift-format lint --strict .",
            "swift test --package-path Packages/KeyboardCore",
            "xcodebuild -scheme RimeBridgeTests test",
            'xcodebuild -scheme "Universe Keyboard" test',
            'xcodebuild -scheme "Universe Keyboard" CODE_SIGN_IDENTITY=- -only-testing:UniverseKeyboardTests/RimeSyncModelTests/testRimeSyncSecretStorePersistsUpdatesAndDeletesAUniqueKeychainItem test',
            'xcodebuild -scheme "Universe Keyboard" -configuration Release build',
        ])
        result = run(text + "\n")
        self.assertNotIn("E7 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_unpaired_declared_hash_is_e8(self) -> None:
        result = run("运行 kos-verify-inputs.py\n/Users/a/frozen.md " + "b" * 64 + "\n")
        self.assertIn("E8 ", result.stdout)
        self.assertIn("W5 ", result.stdout)

    def test_backtick_pair_has_no_hash_warning(self) -> None:
        result = run("冻结输入：`/Users/doubleshy0n/.kos-work/Universe-Keyboard/KOS-PKG-LINT-001/reports/frozen.md` `" + "c" * 64 + "`\n")
        self.assertNotIn("E8 ", result.stdout)
        self.assertNotIn("W5 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_placeholder_pair_does_not_satisfy_verify(self) -> None:
        result = run('运行 kos-verify-inputs.py\n`/tmp/<file>.md` `' + 'a' * 64 + '`\n')
        self.assertIn('E8 ', result.stdout)

    def test_worktree_cannot_escape_root(self) -> None:
        result = run('新建 worktree ~/.kos-work/Universe-Keyboard/../../other/worktree\n')
        self.assertIn('E5 ', result.stdout)

    def test_scattered_tokens_are_not_commands(self) -> None:
        text = '''本地 full 门禁
swift-format lint
swift test KeyboardCore
RimeBridgeTests
scheme "Universe Keyboard" test
CODE_SIGN_IDENTITY=- -only-testing
-configuration Release build
'''
        self.assertIn('E7 ', run(text).stdout)

    def test_handoff_absolute_path_with_spaces_and_placeholder(self) -> None:
        result = run(f'python3 -I "{ROOT}/scripts/kos/kos_handoff.py" render\n`tools/<example>.py`\n')
        self.assertNotIn('E6 ', result.stdout)

    def test_missing_absolute_script_even_if_relative_exists(self) -> None:
        result = run('python3 scripts/kos/kos_handoff.py render\n`/tmp/no such place/scripts/kos/kos_handoff.py`\n')
        self.assertIn('E6 ', result.stdout)

    # KOS-PKG-LINT-E6-FIX-001: a checkout root outside /Users whose path
    # contains a space (e.g. /tmp/…/Universe Keyboard) must not trip the
    # handoff existence check — the old regex only tolerated spaces under
    # /Users and truncated such refs at the space (~13 false reds). The
    # fixture tree is anchored at /tmp on purpose: TMPDIR may resolve under
    # /Users, where the old /Users branch would mask the bug.

    def _space_repo_tree(self) -> "Path":
        base = "/tmp" if os.path.isdir("/tmp") else tempfile.gettempdir()
        root = Path(base) / f"kos-e6-fixture-{os.getpid()}" / "repo checkout"
        (root / "scripts/kos").mkdir(parents=True, exist_ok=True)
        (root / "scripts/kos/kos_handoff.py").write_text("# fixture\n", encoding="utf-8")
        self.addCleanup(_remove_fixture_tree, root.parent)
        return root

    def test_tmp_rooted_handoff_path_with_space_is_not_e6(self) -> None:
        repo = self._space_repo_tree()
        result = run(f'python3 -I "{repo}/scripts/kos/kos_handoff.py" render\n')
        self.assertNotIn('E6 ', result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_unquoted_tmp_rooted_handoff_path_with_space_is_not_e6(self) -> None:
        repo = self._space_repo_tree()
        result = run(f'python3 {repo}/scripts/kos/kos_handoff.py render\n')
        self.assertNotIn('E6 ', result.stdout)

    def test_missing_tmp_rooted_handoff_path_with_space_is_e6(self) -> None:
        base = "/tmp" if os.path.isdir("/tmp") else tempfile.gettempdir()
        repo = Path(base) / f"kos-e6-fixture-{os.getpid()}-missing" / "repo checkout"
        result = run(f'python3 -I "{repo}/scripts/kos/kos_handoff.py" render\n')
        self.assertIn('E6 ', result.stdout)

    def test_cjk_prose_between_paths_is_not_overcaptured(self) -> None:
        repo = self._space_repo_tree()
        result = run(f'对照 /etc/hosts 与 {repo}/scripts/kos/kos_handoff.py render\n')
        self.assertNotIn('E6 ', result.stdout)

    # KOS-LINT-FIXTURE-CLEANUP-001: the registered fixture cleanup must
    # actually remove the session-created fixture root. The old
    # root.parent.parent target was the /tmp symlink itself — rmtree
    # refuses symlinks and ignore_errors=True swallowed the OSError, so
    # cleanup was a macOS no-op and prefixed fixture dirs accumulated.

    def test_fixture_cleanup_actually_removes_tmp_root(self) -> None:
        repo = self._space_repo_tree()
        fixture_root = repo.parent
        self.assertTrue(fixture_root.exists())
        self.doCleanups()
        survived = fixture_root.exists()
        if survived:
            # red-run hygiene: remove what the broken cleanup left behind
            shutil.rmtree(os.path.realpath(str(fixture_root)))
        self.assertFalse(survived, "fixture root survived the registered cleanup (old /tmp-symlink no-op)")
        self.assertTrue(os.path.isdir(_TMP_BASE_REAL), "/tmp itself must survive fixture cleanup")

    def test_fixture_cleanup_refuses_non_fixture_paths(self) -> None:
        # fail-closed: a real dir directly under /tmp without the fixture
        # prefix is never a cleanup target — the refusal must surface.
        victim = Path(_TMP_BASE_REAL) / f"kos-not-a-fixture-{os.getpid()}"
        victim.mkdir(parents=True, exist_ok=True)
        self.addCleanup(shutil.rmtree, str(victim), ignore_errors=True)
        with self.assertRaises(AssertionError):
            _remove_fixture_tree(victim)
        self.assertTrue(victim.exists(), "refused non-fixture path must not be removed")

    def test_fixture_cleanup_tolerates_genuinely_missing_path(self) -> None:
        missing = Path(_TMP_BASE) / f"kos-e6-fixture-{os.getpid()}-gone" / "repo checkout"
        _remove_fixture_tree(missing.parent)  # never created: must not raise

    # KOS-PKG-LINT-E5-FIX-001: mirror Maya's 6-failure matrix (quoted /
    # unquoted / outside-tree × space-bearing paths, /tmp-rooted like her
    # `/tmp/q-e6/main check` clone). E5 must (a) not truncate scanned tokens
    # at spaces — a quoted repo script path on a worktree line keeps its
    # .py/.sh exemption, and a full space-bearing path must survive into the
    # error text; (b) accept symlink-resolved /tmp equivalents
    # (/private/tmp) as canonical without weakening fail-closed: worktrees
    # outside the accepted trees and escape attempts stay red.

    def _space_worktree_fixture(self, suffix: str = "") -> str:
        base = "/tmp" if os.path.isdir("/tmp") else tempfile.gettempdir()
        root = Path(base) / f"kos-e5-fixture-{os.getpid()}{suffix}" / "repo checkout"
        root.mkdir(parents=True, exist_ok=True)
        self.addCleanup(_remove_fixture_tree, root.parent)
        return str(root)

    def test_quoted_tmp_space_worktree_is_not_e5(self) -> None:
        repo = self._space_worktree_fixture()
        result = run(f"新建 worktree：'{repo}/worktree'\n")
        self.assertNotIn('E5 ', result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_unquoted_tmp_space_worktree_is_not_e5(self) -> None:
        repo = self._space_worktree_fixture()
        result = run(f"新建 worktree {repo}/worktree\n")
        self.assertNotIn('E5 ', result.stdout)

    def test_private_tmp_spelled_worktree_is_not_e5(self) -> None:
        repo = self._space_worktree_fixture().replace("/tmp/", "/private/tmp/", 1)
        result = run(f"新建 worktree：'{repo}/worktree'\n")
        self.assertNotIn('E5 ', result.stdout)

    def test_quoted_repo_script_on_worktree_line_is_not_e5(self) -> None:
        # The exact packet-line-48 shape from the red run: a worktree line
        # whose quoted repo script path is space-bearing — the old scan
        # truncated at the space, lost the .py exemption and false-red E5.
        repo = self._space_worktree_fixture()
        result = run(f"依次运行 `python3 -I '{repo}/scripts/kos/kos-report-lint.py' report.md` 与 `python3 '{repo}/scripts/kos/kos_handoff.py' relay-quality --repo '{repo}/worktree'`\n")
        self.assertNotIn('E5 ', result.stdout)

    def test_outside_tree_space_worktree_is_e5_with_full_path(self) -> None:
        # fail-closed: a space-bearing worktree outside every accepted tree
        # stays red, and the error text quotes the full path (no truncation
        # at the space).
        result = run("新建 worktree：'/srv/some place/worktree'\n")
        self.assertIn('E5 ', result.stdout)
        self.assertIn('/srv/some place/worktree', result.stdout)

    def test_tmp_worktree_cannot_escape_canonical_root(self) -> None:
        # fail-closed: .. traversal out of the accepted /tmp root stays red.
        repo = self._space_worktree_fixture()
        result = run(f"新建 worktree {repo}/../../elsewhere/worktree\n")
        self.assertIn('E5 ', result.stdout)

    def test_markdown_list_full_gate_and_each_missing_step(self) -> None:
        commands = [
            "- `xcrun swift-format lint --strict .`",
            "1. `swift test --package-path Packages/KeyboardCore`",
            "* `xcodebuild -scheme RimeBridgeTests test`",
            '2. `xcodebuild -scheme "Universe Keyboard" test`',
            '3. `xcodebuild -scheme "Universe Keyboard" CODE_SIGN_IDENTITY=- -only-testing:UniverseKeyboardTests/RimeSyncModelTests/testRimeSyncSecretStorePersistsUpdatesAndDeletesAUniqueKeychainItem test`',
            '4. `xcodebuild -scheme "Universe Keyboard" -configuration Release build`',
        ]
        def package(lines):
            return "本地 full 门禁\n" + "\n".join(lines) + "\n"
        full = run(package(commands))
        self.assertEqual(full.returncode, 0, full.stdout)
        for i in range(len(commands)):
            with self.subTest(missing=i):
                self.assertIn("E7 ", run(package(commands[:i] + commands[i+1:])).stdout)

    def test_inline_backtick_fragments_in_command(self) -> None:
        text = '本地 full 门禁\n- `xcrun` swift-format `lint` --strict .\n'
        self.assertNotIn("swift-format", run(text).stdout.split("缺少步骤：", 1)[-1])

    def test_rule_and_revision_explanations_are_exempt(self) -> None:
        for text in [
            "出现 `render_handoff_v1.py` 报 E6。",
            "出现 `CODE_SIGNING_IDENTITY=-` 报 E7。",
            "已修正旧值 `CODE_SIGNING_IDENTITY=-` -> `CODE_SIGN_IDENTITY=-`。",
            "禁止 `render_handoff_v1.py`。",
        ]:
            with self.subTest(text=text):
                output = run(text + "\n").stdout
                self.assertNotIn("E6 ", output)
                self.assertNotIn("E7 ", output)

    def test_actual_invalid_commands_are_rejected(self) -> None:
        self.assertIn("E6 ", run("- `python3 render_handoff_v1.py`\n").stdout)
        self.assertIn("E7 ", run("- `xcodebuild CODE_SIGN_IDENTITY=- test`\n").stdout)
        self.assertIn("E6 ", run("使用 render_handoff_v1.py 交接\n").stdout)


class LocalFastGateTests(unittest.TestCase):
    FORMAT = "xcrun swift-format lint --strict .\n"
    CORE = "swift test --package-path Packages/KeyboardCore\n"
    TARGET = 'xcodebuild -scheme "Universe Keyboard" -only-testing:KeyboardTests/ExampleTests test\n'

    def test_valid_local_fast_commands(self) -> None:
        for declaration in ("本机定向快验", "local-fast"):
            for test_command in (self.CORE, self.TARGET):
                with self.subTest(declaration=declaration, command=test_command):
                    self.assertNotIn("E7 ", run(declaration + "\n" + self.FORMAT + test_command).stdout)

    def test_local_fast_requires_strict_format_and_real_targeted_test(self) -> None:
        for commands in ("", self.CORE, self.FORMAT,
                         "swift-format lint .\n" + self.CORE,
                         self.FORMAT + "xcodebuild -only-testing: test\n",
                         self.FORMAT + "echo swift test --package-path Packages/KeyboardCore\n",
                         self.FORMAT + "xcodebuild -only-testing:KeyboardTests/ExampleTests build\n"):
            with self.subTest(commands=commands):
                self.assertIn("E7 ", run("本机定向快验 local-fast\n" + commands).stdout)

    def test_explicit_full_gate_takes_priority(self) -> None:
        for declaration in ("本地 full 门禁", "全量门禁", "本地全量门禁"):
            with self.subTest(declaration=declaration):
                text = declaration + "，同时提及 local-fast\n" + self.FORMAT + self.CORE
                self.assertIn("E7 ", run(text).stdout)

    def test_full_gate_with_modifier_words_takes_priority(self) -> None:
        # O134 r2: 「全量…门禁」带修饰词（如「全量 CI 质量门禁」）也算 full 声明，
        # 即使同包出现 local-fast 也不得跳过六步校验。
        for declaration in (
            "本轮执行全量 CI 质量门禁",
            "本轮执行全量质量门禁",
            "全量 CI 质量门禁",
            "本轮执行全量 CI 质量门禁，同包亦可参考 local-fast",
        ):
            with self.subTest(declaration=declaration):
                text = declaration + "。\n本包亦可参考 local-fast 定向快验。\n" + self.FORMAT + self.CORE
                self.assertIn("E7 ", run(text).stdout)

    def test_full_gate_with_modifier_words_passes_when_steps_complete(self) -> None:
        text = "\n".join([
            "本轮执行全量 CI 质量门禁，与 CI 参数完整一致，但 -retry-tests-on-failure 不属于本地门禁。",
            "xcrun swift-format lint --strict .",
            "swift test --package-path Packages/KeyboardCore",
            "xcodebuild -scheme RimeBridgeTests test",
            'xcodebuild -scheme "Universe Keyboard" test',
            'xcodebuild -scheme "Universe Keyboard" CODE_SIGN_IDENTITY=- -only-testing:UniverseKeyboardTests/RimeSyncModelTests/testRimeSyncSecretStorePersistsUpdatesAndDeletesAUniqueKeychainItem test',
            'xcodebuild -scheme "Universe Keyboard" -configuration Release build',
        ])
        result = run(text + "\n")
        self.assertNotIn("E7 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_local_fast_declaration_with_annotation_suffix(self) -> None:
        # O134 r2: 声明支持括号 / 中文说明后缀（如「门禁：local-fast（本机定向快验）」）。
        for declaration in (
            "门禁：local-fast（本机定向快验）",
            "- 门禁：local-fast（本机定向快验）",
            "本地门禁：local-fast（本机定向快验）",
            "模式：local-fast（本机定向快验）",
        ):
            for test_command in (self.CORE, self.TARGET):
                with self.subTest(declaration=declaration, command=test_command):
                    result = run(declaration + "\n" + self.FORMAT + test_command)
                    self.assertNotIn("E7 ", result.stdout)
                    self.assertEqual(result.returncode, 0, result.stdout)

    def test_local_fast_annotation_suffix_still_requires_steps(self) -> None:
        for commands in (
            "",
            self.CORE,
            self.FORMAT,
            "swift-format lint .\n" + self.CORE,
            self.FORMAT + "xcodebuild -only-testing:KeyboardTests/ExampleTests build\n",
        ):
            with self.subTest(commands=commands):
                self.assertIn("E7 ", run("门禁：local-fast（本机定向快验）\n" + commands).stdout)

    def test_keyword_in_prose_does_not_waive_signed_gate(self) -> None:
        text = "可参考 local-fast，但本任务执行签名测试。\n" + self.FORMAT + self.CORE
        text += 'xcodebuild -scheme "Universe Keyboard" CODE_SIGN_IDENTITY=- test\n'
        self.assertIn("E7 ", run(text).stdout)

    def test_signed_target_in_declared_local_fast(self) -> None:
        text = "本机定向快验\n" + self.FORMAT + self.TARGET
        text += 'xcodebuild -scheme "Universe Keyboard" CODE_SIGN_IDENTITY=- -only-testing:KeyboardTests/ExampleTests test\n'
        self.assertNotIn("E7 ", run(text).stdout)


class HandoffFlagLintTests(unittest.TestCase):
    """E6 subcommand/flag legality and anti-wrapping notice requirements (KOS-LINT-HANDOFF-FLAGS)."""

    def _run(self, text: str) -> subprocess.CompletedProcess[str]:
        return run(text + "\n")

    def test_unknown_subcommand_is_e6(self) -> None:
        result = self._run("- `python3 scripts/kos/kos_handoff.py blast --report x.md`\n")
        self.assertIn("E6 ", result.stdout)
        self.assertIn("未知子命令", result.stdout)

    def test_illegal_flag_on_relay_subcommands_is_e6(self) -> None:
        for sub in ("relay-exec", "relay-quality", "final"):
            with self.subTest(sub=sub):
                result = self._run(f"- `python3 scripts/kos/kos_handoff.py {sub} --grade code-fix`\n")
                self.assertIn("E6 ", result.stdout)
                self.assertIn("--grade", result.stdout)

    def test_legal_relay_call_without_wrap_notice_is_e6(self) -> None:
        result = self._run("- `python3 scripts/kos/kos_handoff.py final --report x.md`\n")
        self.assertIn("E6 ", result.stdout)
        self.assertIn("防套", result.stdout)

    def test_legal_relay_call_with_wrap_notice_passes(self) -> None:
        result = self._run(
            "- `python3 scripts/kos/kos_handoff.py final --report x.md`\n"
            "- 将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。\n"
        )
        self.assertNotIn("E6 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_profile_grade_is_legal(self) -> None:
        result = self._run(
            "- `python3 scripts/kos/kos_handoff.py profile --grade code-fix`\n"
            "- 无接力。\n"
        )
        self.assertNotIn("E6 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_render_handoff_flags_still_legal(self) -> None:
        result = self._run(
            "- `python3 scripts/kos/kos_handoff.py render --status DONE --summary s --next-role r --report-path p`\n"
            "- 无接力。\n"
        )
        self.assertNotIn("E6 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)


class HandoffStderrNoticeTests(unittest.TestCase):
    """final/relay-exec/relay-quality must print the anti-wrap NOTE to stderr, stdout unchanged."""

    def _run_py(self, args, cwd=None):
        return subprocess.run(
            [sys.executable, "-I", "-B", str(ROOT / "scripts/kos/kos_handoff.py"), *args],
            capture_output=True, text=True, check=False, cwd=cwd)

    def _final_report(self, tmp: Path):
        report = tmp / "report.md"
        report.write_text(
            "DONE\nLucy（Executor（代码））；身份。\n\n"
            "## 下一站接力（O41）\n- next_role：Maya（Quality）\n- next_step：复核\n",
            encoding="utf-8")
        return report

    def test_final_prints_stderr_note_and_keeps_stdout(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            report = self._final_report(root)
            roles = root / "roles"
            roles.mkdir()
            (roles / "BOARD.md").write_text(
                "| 名字 | 牌子 | 任务 | 更新时间 | 备注 |\n"
                "|---|---|---|---|---|\n"
                "| Maya | 空闲 | - | 2026-11-23 00:00 | |\n",
                encoding="utf-8")
            result = self._run_py([
                "final", "--report", str(report), "--skip-lint",
                "--board-roles-dir", str(roles),
            ])
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("严禁外层再套代码块", result.stderr)
            self.assertIn("# NOTE:", result.stderr)
            self.assertNotIn("# NOTE:", result.stdout)
            self.assertTrue(result.stdout.startswith("结论："))

    def test_failing_final_has_no_note(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            missing = Path(tmp) / "nope.md"
            result = self._run_py(["final", "--report", str(missing)])
            self.assertEqual(result.returncode, 2)
            self.assertNotIn("# NOTE:", result.stderr)


LOOP_BUILT_HANDOFF = '''import argparse

FLAGS = {"final": ["--report"], "render": ["--status"]}

def main(argv=None):
    parser = argparse.ArgumentParser(prog="kos_handoff")
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name, flags in FLAGS.items():
        p = sub.add_parser(name)
        for flag in flags:
            p.add_argument(flag)
    args = parser.parse_args(argv)
    return 0
'''

CRASHING_HANDOFF = 'raise RuntimeError("fixture: kos_handoff import fails")\n'


class HandoffFlagTableTests(unittest.TestCase):
    """_handoff_flag_table must reflect the real argparse parser and fail closed."""

    def _lint_with_sandbox(self, handoff_src: str, packet_text: str) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as tmp:
            kos = Path(tmp) / "scripts" / "kos"
            kos.mkdir(parents=True)
            shutil.copy(ROOT / "scripts/kos/kos-pkg-lint.py", kos / "kos-pkg-lint.py")
            # KOS-REVIEW-FOCUS-HEADER-TOLERANCE-001-REV2: kos-pkg-lint.py 按绝对路径
            # 加载同一目录下的 kos_review_focus.py（缺失即 fail-closed）。真实仓库里
            # 两者永远相邻，沙箱 fixture 也必须一并拷入，否则会以 fail-closed 报错。
            shutil.copy(ROOT / "scripts/kos/kos_review_focus.py", kos / "kos_review_focus.py")
            (kos / "kos_handoff.py").write_text(handoff_src, encoding="utf-8")
            packet = Path(tmp) / "packet.md"
            packet.write_text(packet_text + "\n", encoding="utf-8")
            return subprocess.run(
                [sys.executable, "-I", str(kos / "kos-pkg-lint.py"), "--start", START, str(packet), "--no-git-check"],
                text=True, capture_output=True, check=False)

    def test_reflection_catches_loop_built_parser_flag(self) -> None:
        result = self._lint_with_sandbox(
            LOOP_BUILT_HANDOFF,
            "- `python3 scripts/kos/kos_handoff.py final --bogus x.md`\n"
            "- 将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。\n",
        )
        self.assertIn("E6 ", result.stdout)
        self.assertIn("--bogus", result.stdout)

    def test_reflection_accepts_legal_loop_built_call(self) -> None:
        result = self._lint_with_sandbox(
            LOOP_BUILT_HANDOFF,
            "- `python3 scripts/kos/kos_handoff.py final --report x.md`\n"
            "- 将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。\n",
        )
        self.assertNotIn("E6 ", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_reflection_failure_fails_closed(self) -> None:
        result = self._lint_with_sandbox(
            CRASHING_HANDOFF,
            "- `python3 scripts/kos/kos_handoff.py final --report x.md`\n"
            "- 将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。\n",
        )
        self.assertIn("E6 ", result.stdout)
        self.assertIn("argparse", result.stdout)

    def test_existing_e1_e4_w4_regressions(self) -> None:
        wrong = "c" * 40
        e1 = run(f"起点提交 {wrong}\n")
        self.assertIn("E1 ", e1.stdout)
        e4 = run("/Users/kos-tools-006-definitely-missing/other.txt\n")
        self.assertIn("E4 ", e4.stdout)
        w4 = run("命令 $name中文\n")
        self.assertEqual(w4.returncode, 0, w4.stdout)
        self.assertIn("W4 ", w4.stdout)

if __name__ == "__main__":
    unittest.main()


class HandoffReflectionQuietTests(unittest.TestCase):
    """KOS-REPORT-AUDIT-001 (O70): reflection must not leak argparse usage/error to stderr."""

    def test_legal_packet_lint_stderr_empty(self) -> None:
        text = ("- `python3 scripts/kos/kos_handoff.py final --report x.md`\n"
                "- 将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。\n")
        result = run(text)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("profile: error", result.stderr)
        self.assertNotIn("usage:", result.stderr)
