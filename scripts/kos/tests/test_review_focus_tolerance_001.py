#!/usr/bin/env python3
"""KOS-REVIEW-FOCUS-HEADER-TOLERANCE-001: tolerate English / mixed headers
in the 复核重点 / Review Focus section.

The relay-quality path in kos_handoff.py and the E10 check in kos-pkg-lint.py
each hardcoded a regex that only matched the Chinese title **复核重点**.
Packets titled **Review Focus**: or **复核重点 / Review Focus**: were rejected
even though the section was semantically correct.

This test suite verifies:
- parse_review_focus() accepts Chinese, English, and mixed titles
- fail-closed boundaries (no keyword, no indentation, body mentions, empty)
- kos_handoff.py and kos-pkg-lint.py use the same ruler (cross-consistency)
- relay-quality no longer rejects English-titled packets
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

# --start 只用于满足 kos-pkg-lint 的参数断言；--no-git-check 跳过 E11 真实性校验
START_SHA = "a" * 40
# 复核重点格式不符时的 E10 文本（kos-pkg-lint.py 抛出）
RF_E10 = "复核重点格式不符合交接脚本要求"
# 加载失败时 fail-closed 的显式标记（REV2 新增；用于区分「静默降级」）
RF_LOAD_FAIL_MARK = "共享复核重点解析器"

KOS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(KOS_DIR))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _kos_pm_next_fixture  # noqa: E402


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _run_py(script: str, args: list, env: dict | None = None):
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    if env:
        merged.update(env)
    return subprocess.run(
        [sys.executable, "-I", "-B", str(KOS_DIR / script), *args],
        capture_output=True, text=True, env=merged,
    )


# --- packet fragments used across tests ---

INDENTED_BODY = "  1. Check everything.\n  2. Verify tests.\n"

PKT_CN_FULL = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n{INDENTED_BODY}"
PKT_CN_HALF = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**:\n{INDENTED_BODY}"
PKT_EN = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **Review Focus**:\n{INDENTED_BODY}"
PKT_MIXED = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点 / Review Focus**：\n{INDENTED_BODY}"
PKT_NO_BOLD = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- 复核重点：\n{INDENTED_BODY}"
PKT_NO_INDENT = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n1. Not indented.\n2. Also not indented.\n"
PKT_BODY_MENTION = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n\n请见复核重点一节。\n"
PKT_NONE = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n\n正文。\n"
PKT_EMPTY = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n"
PKT_LOWER = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **review focus**:\n{INDENTED_BODY}"
PKT_NO_COLON = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**\n{INDENTED_BODY}"
PKT_SPACE_BEFORE_COLON = f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点** ：\n{INDENTED_BODY}"

# --- REV2 追加的边界输入（KOS-REVIEW-FOCUS-HEADER-TOLERANCE-001-REV2）---
# B1：列表项之间有空行，body 不得在空行处被截断
PKT_ITEMS_BLANK = (
    "Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n"
    "- **复核重点**：\n  1. first\n\n  2. second\n"
)
# 英文标题 + 全角冒号
PKT_EN_FULLCOLON = (
    f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **Review Focus**：\n{INDENTED_BODY}"
)
# 空格分隔的中英混排（英文在前，无斜杠）
PKT_MIXED_EN_FIRST = (
    f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **Review Focus 复核重点**:\n{INDENTED_BODY}"
)
# 空格分隔的中英混排（中文在前，无斜杠）
PKT_MIXED_SPACE = (
    f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点 Review Focus**:\n{INDENTED_BODY}"
)
# 标题后紧跟空行再接列表
PKT_HEADING_BLANK = (
    f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n\n{INDENTED_BODY}"
)
# 单条列表
PKT_SINGLE_ITEM = (
    "Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点**：\n  1. only one item.\n"
)
# 粗体内部跨换行（关键词「复核重点」保持连续，换行落在关键词之后）
PKT_BOLD_NEWLINE = (
    f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点\n（Review Focus）**：\n{INDENTED_BODY}"
)
# 关键词嵌在更长的粗体里
PKT_BOLD_EMBED = (
    f"Executor（代码）；你不是 PM\n\n# 任务包\n\n- **包头档位**：`code-fix`\n- **复核重点说明**：\n{INDENTED_BODY}"
)


class ParseReviewFocusTests(unittest.TestCase):
    """Test parse_review_focus() directly."""

    def _parse(self, text: str):
        import kos_review_focus
        return kos_review_focus.parse_review_focus(text)

    # 1. Standard Chinese full-width colon
    def test_01_standard_chinese(self) -> None:
        result = self._parse(PKT_CN_FULL)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 2. Half-width colon
    def test_02_half_width_colon(self) -> None:
        result = self._parse(PKT_CN_HALF)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 3. English title
    def test_03_english_title(self) -> None:
        result = self._parse(PKT_EN)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 4. Mixed Chinese/English title
    def test_04_mixed_title(self) -> None:
        result = self._parse(PKT_MIXED)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)

    # 5. No bold markers — supported after #541 made bold optional in the live heading contract
    def test_05_no_bold_matches_live_tolerance(self) -> None:
        result = self._parse(PKT_NO_BOLD)
        self.assertEqual(result, INDENTED_BODY.rstrip("\n"))

    # 6. No indentation — fail (indentation is a format contract)
    def test_06_no_indentation_fails(self) -> None:
        result = self._parse(PKT_NO_INDENT)
        self.assertIsNone(result)

    # 7. Body mention only — fail (must be a section heading, not inline text)
    def test_07_body_mention_fails(self) -> None:
        result = self._parse(PKT_BODY_MENTION)
        self.assertIsNone(result)

    # 8. No section at all — fail
    def test_08_no_section_fails(self) -> None:
        result = self._parse(PKT_NONE)
        self.assertIsNone(result)

    # 9. Empty heading + indented list — fail (must not produce empty body)
    def test_09_empty_body_fails(self) -> None:
        result = self._parse(PKT_EMPTY)
        self.assertIsNone(result)

    # 10. Lowercase / case-insensitive title
    def test_10_lowercase_title_supported(self) -> None:
        result = self._parse(PKT_LOWER)
        self.assertIsNotNone(result)
        self.assertIn("Check everything", result)


class CrossConsistencyTests(unittest.TestCase):
    """11. kos_handoff.py and kos-pkg-lint.py must use the same ruler."""

    PACKETS = [
        ("cn_full", PKT_CN_FULL),
        ("cn_half", PKT_CN_HALF),
        ("en", PKT_EN),
        ("mixed", PKT_MIXED),
        ("no_bold", PKT_NO_BOLD),
        ("no_indent", PKT_NO_INDENT),
        ("body_mention", PKT_BODY_MENTION),
        ("none", PKT_NONE),
        ("empty", PKT_EMPTY),
        ("lower", PKT_LOWER),
        ("no_colon", PKT_NO_COLON),
    ]

    def _handoff_focus_found(self, text: str) -> bool:
        """Return True if kos_handoff would find the review-focus section."""
        import kos_review_focus
        return kos_review_focus.parse_review_focus(text) is not None

    def _lint_e10_triggered(self, text: str) -> bool:
        """Return True if kos-pkg-lint E10 would flag the content."""
        import kos_review_focus
        has_keyword = bool(kos_review_focus._contains_review_focus_keyword(text))
        parsed = kos_review_focus.parse_review_focus(text)
        # E10 fires when: keyword present but parse fails
        return has_keyword and parsed is None

    def test_11_cross_consistency(self) -> None:
        """For every packet: handoff finds focus ⇔ lint does NOT report E10;
        handoff misses focus (but keyword present) ⇔ lint DOES report E10."""
        for label, text in self.PACKETS:
            with self.subTest(packet=label):
                handoff_ok = self._handoff_focus_found(text)
                lint_e10 = self._lint_e10_triggered(text)
                # If handoff can parse it, lint must NOT flag E10
                if handoff_ok:
                    self.assertFalse(lint_e10,
                        f"INCONSISTENT [{label}]: handoff parses OK but lint flags E10")
                # If handoff can't parse but keyword is present, lint MUST flag E10
                if not handoff_ok:
                    # Check if keyword is present
                    import kos_review_focus
                    if kos_review_focus._contains_review_focus_keyword(text):
                        self.assertTrue(lint_e10,
                            f"INCONSISTENT [{label}]: handoff fails but lint does not flag E10")


class RelayQualityIntegrationTests(unittest.TestCase):
    """12. relay-quality must not reject an English-titled packet for missing focus."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self._pm_next_saved = _kos_pm_next_fixture.install(set_roster=True)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.identity = "Cowork 3P <cowork-3p@localhost>"

    def tearDown(self) -> None:
        _kos_pm_next_fixture.uninstall(self._pm_next_saved)
        self.tmp.cleanup()

    def _git(self, *args):
        env = dict(os.environ)
        env.update({
            "GIT_AUTHOR_NAME": "Cowork 3P", "GIT_AUTHOR_EMAIL": "cowork-3p@localhost",
            "GIT_COMMITTER_NAME": "Cowork 3P", "GIT_COMMITTER_EMAIL": "cowork-3p@localhost",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null",
        })
        r = subprocess.run(["git", "-C", str(self.repo), *args],
                           capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_12_english_title_relay_quality_not_rejected_for_focus(self) -> None:
        """Run relay-quality with an English-titled packet. The failure must
        NOT be 'packet has no 复核重点 section' — other gate failures are OK."""
        self._git("init", "-b", "main")
        (self.repo / ".kos").mkdir()
        (self.repo / ".kos" / "project.json").write_text("{}\n", encoding="utf-8")
        (self.repo / "base.txt").write_text("base\n", encoding="utf-8")
        self._git("add", ".")
        self._git("commit", "-m", "base")
        base = self._git("rev-parse", "HEAD")
        packet = _write(self.root / "packet.md", PKT_EN)
        (self.repo / "tool.py").write_text("x = 1\n", encoding="utf-8")
        (self.repo / "out.log").write_text("log line\n", encoding="utf-8")
        self._git("add", ".")
        self._git("commit", "-m", "work")
        report = _write(self.root / "report.md",
                        "DONE\nCole（Executor）；运行时身份 Codex。\n"
                        "看板角色：Cole 已交卸。\n")
        pick = _write(self.root / "pick.py",
                      "print('PICK [Quality]: Quinn（Quality | 上次：-）')\n")
        result = _run_py("kos_handoff.py", [
            "relay-quality",
            "--report", str(report),
            "--packet", str(packet),
            "--base", base,
            "--repo", str(self.repo),
            "--board", sys.executable,
            "--board-args", json.dumps([str(pick)]),
        ])
        # The key assertion: focus section must NOT be the failure reason.
        combined = result.stdout + result.stderr
        self.assertNotIn("packet has no 复核重点 section", combined,
            "English-titled packet must not be rejected for missing focus section")


class HeaderVariantTests(unittest.TestCase):
    """13. REV2 追加的标题写法容错 + body 保真（含 B1 空行截断回归）。"""

    def _parse(self, text: str):
        import kos_review_focus
        return kos_review_focus.parse_review_focus(text)

    def test_13_english_fullwidth_colon(self) -> None:
        r = self._parse(PKT_EN_FULLCOLON)
        self.assertIsNotNone(r)
        self.assertIn("Check everything", r)

    def test_14_mixed_english_first(self) -> None:
        r = self._parse(PKT_MIXED_EN_FIRST)
        self.assertIsNotNone(r)
        self.assertIn("Check everything", r)

    def test_15_mixed_space_separated(self) -> None:
        r = self._parse(PKT_MIXED_SPACE)
        self.assertIsNotNone(r)
        self.assertIn("Check everything", r)

    def test_16_heading_then_blank_line(self) -> None:
        r = self._parse(PKT_HEADING_BLANK)
        self.assertIsNotNone(r)
        self.assertIn("Check everything", r)

    def test_17_items_separated_by_blank_line_verbatim(self) -> None:
        """B1：列表项之间有空行时，body 必须完整保留两项（不得在空行处截断）。

        用 QC 报告里的原文片段，断言返回恰好 '  1. first\\n\\n  2. second'。
        """
        qc_text = "- **复核重点**：\n  1. first\n\n  2. second\n"
        r = self._parse(qc_text)
        self.assertEqual(r, "  1. first\n\n  2. second")
        # 包级夹具同样要完整保留两项
        self.assertEqual(self._parse(PKT_ITEMS_BLANK), "  1. first\n\n  2. second")

    def test_18_single_item(self) -> None:
        r = self._parse(PKT_SINGLE_ITEM)
        self.assertEqual(r, "  1. only one item.")

    def test_19_bold_spanning_newline(self) -> None:
        r = self._parse(PKT_BOLD_NEWLINE)
        self.assertIsNotNone(r)
        self.assertIn("Check everything", r)

    def test_20_keyword_embedded_in_bold(self) -> None:
        r = self._parse(PKT_BOLD_EMBED)
        self.assertIsNotNone(r)
        self.assertIn("Check everything", r)


def _lint_run(script: Path, packet_path: Path, isolated: bool = True,
              extra_env: dict | None = None):
    """跑 kos-pkg-lint.py 子进程；isolated=False 时不加 -I 以让 PYTHONPATH 生效。"""
    merged = dict(os.environ)
    merged["PYTHONDONTWRITEBYTECODE"] = "1"
    if extra_env:
        merged.update(extra_env)
    flags = ["-I", "-B"] if isolated else ["-B"]
    return subprocess.run(
        [sys.executable, *flags, str(script),
         "--start", START_SHA, str(packet_path), "--no-git-check"],
        capture_output=True, text=True, env=merged,
    )


class LintRealPathTests(unittest.TestCase):
    """B3：用子进程真跑 kos-pkg-lint.py，比较 lint 输出与共享解析器判定是否一致。

    与旧的 CrossConsistencyTests 不同：旧的 lint 期望由共享函数「构造得出」，
    真正的 lint 代码路径从未执行；这里 lint 侧走真实子进程，输出里出现 E10
    文本才算数。若 lint 侧被破坏（例如 _rf_bad 恒为 False），坏包用例会红。
    """

    PACKETS = [
        ("cn_full", PKT_CN_FULL),
        ("cn_half", PKT_CN_HALF),
        ("en", PKT_EN),
        ("mixed", PKT_MIXED),
        ("no_bold", PKT_NO_BOLD),
        ("no_indent", PKT_NO_INDENT),
        ("body_mention", PKT_BODY_MENTION),
        ("none", PKT_NONE),
        ("empty", PKT_EMPTY),
        ("lower", PKT_LOWER),
        ("no_colon", PKT_NO_COLON),
        ("items_blank", PKT_ITEMS_BLANK),
    ]

    def _lint_e10(self, text: str) -> bool:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "task-package-impl.md"
            path.write_text(text, encoding="utf-8")
            r = _lint_run(KOS_DIR / "kos-pkg-lint.py", path, isolated=True)
        return RF_E10 in (r.stdout + r.stderr)

    def test_13_lint_subprocess_agrees_with_parser(self) -> None:
        import kos_review_focus
        for label, text in self.PACKETS:
            with self.subTest(packet=label):
                parse_ok = kos_review_focus.parse_review_focus(text) is not None
                keyword = kos_review_focus._contains_review_focus_keyword(text)
                expected_e10 = bool(keyword and not parse_ok)
                got_e10 = self._lint_e10(text)
                self.assertEqual(
                    got_e10, expected_e10,
                    f"[{label}] lint E10={got_e10} but expected {expected_e10} "
                    f"(parse_ok={parse_ok}, keyword={keyword})")

    def test_14_bad_packet_emits_e10_text(self) -> None:
        """坏包（关键词在但无缩进列表）必须让 lint 真的打出 E10 文本。"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "task-package-impl.md"
            path.write_text(PKT_NO_INDENT, encoding="utf-8")
            r = _lint_run(KOS_DIR / "kos-pkg-lint.py", path, isolated=True)
        self.assertIn(RF_E10, r.stdout + r.stderr)
        self.assertNotEqual(r.returncode, 0)


class LintFallbackFailClosedTests(unittest.TestCase):
    """B2：删除静默回退，按绝对路径加载共享解析器，缺失即 fail-closed。

    两个方向：
      - 真模块在其所在目录、PYTHONPATH 有假货 → 绝对路径加载使真模块胜出；
      - 真模块缺失 + PYTHONPATH 有假货 → 必须 fail-closed，绝不静默接受坏包。
    """

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _copy_script_only(self) -> Path:
        d = self.root / "lintsolo"
        d.mkdir()
        lint = d / "kos-pkg-lint.py"
        shutil.copy2(KOS_DIR / "kos-pkg-lint.py", lint)
        return lint

    def _copy_script_with_module(self) -> Path:
        d = self.root / "lintboth"
        d.mkdir()
        lint = d / "kos-pkg-lint.py"
        shutil.copy2(KOS_DIR / "kos-pkg-lint.py", lint)
        shutil.copy2(KOS_DIR / "kos_review_focus.py", d / "kos_review_focus.py")
        return lint

    def _fake_shadow_module(self) -> Path:
        d = self.root / "shadow"
        d.mkdir()
        (d / "kos_review_focus.py").write_text(
            "def parse_review_focus(text):\n    return '  1. fake\\n'\n"
            "def _contains_review_focus_keyword(text):\n    return False\n",
            encoding="utf-8")
        return d

    def test_21_missing_module_fails_closed_explicit(self) -> None:
        """共享解析器缺失时：fail-closed（非零 + 显式加载失败标记），
        且不得沿用旧正则回退去报误导性的『格式不符』。"""
        lint = self._copy_script_only()
        pkt = self.root / "tp-impl.md"
        pkt.write_text(PKT_MIXED, encoding="utf-8")
        r = _lint_run(lint, pkt, isolated=True)
        out = r.stdout + r.stderr
        self.assertNotEqual(r.returncode, 0, out)
        self.assertIn(RF_LOAD_FAIL_MARK, out, out)
        # 旧回退会在这里给出误导性的 E10 格式不符——必须已删除
        self.assertNotIn(RF_E10, out, out)

    def test_22_pythonpath_shadow_cannot_silently_accept(self) -> None:
        """模块缺失 + PYTHONPATH 假货永不报错时，不得静默接受坏包。"""
        lint = self._copy_script_only()
        shadow = self._fake_shadow_module()
        pkt = self.root / "bad.md"
        pkt.write_text(PKT_NO_INDENT, encoding="utf-8")
        r = _lint_run(lint, pkt, isolated=False,
                      extra_env={"PYTHONPATH": str(shadow)})
        out = r.stdout + r.stderr
        self.assertNotEqual(r.returncode, 0, out)
        self.assertTrue(RF_E10 in out or RF_LOAD_FAIL_MARK in out, out)

    def test_23_pythonpath_shadow_ignored_when_real_module_present(self) -> None:
        """真模块在脚本同目录、PYTHONPATH 有假货时，绝对路径加载须选真模块：
        坏包照样报 E10（假货抑制不了）。"""
        lint = self._copy_script_with_module()
        shadow = self._fake_shadow_module()
        pkt = self.root / "bad2.md"
        pkt.write_text(PKT_NO_INDENT, encoding="utf-8")
        r = _lint_run(lint, pkt, isolated=False,
                      extra_env={"PYTHONPATH": str(shadow)})
        out = r.stdout + r.stderr
        self.assertIn(RF_E10, out, out)


if __name__ == "__main__":
    unittest.main()
