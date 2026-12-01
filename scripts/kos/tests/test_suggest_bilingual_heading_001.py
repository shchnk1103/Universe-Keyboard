"""KOS-ACK-LINT-GATE-001 Fix 2: 建议段标题必须同时认中英文。

契约（红测先行）：
- `## Observations & Suggestions` 段的条目必须被 kos_suggest.section_items 提取；
- `## 观察与改进意见` 仍然工作（回归）；
- 英文标题大小写不敏感（`## observations & suggestions`）；
- check_report.py 提取段同样认英文标题；
- tools/kos-report-lint.py 在英文标题存在时会触发 suggestions 探针（走 stub 验证）。
"""
from __future__ import annotations

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"
PY = sys.executable
SUGGEST = KOS / "kos_suggest.py"
CHECK_REPORT = KOS / "check_report.py"
TOOLS_LINT = REPO / "tools" / "kos-report-lint.py"


def load_suggest():
    """按绝对路径加载 kos_suggest 模块（与 CLI 同一份实现）。"""
    spec = importlib.util.spec_from_file_location("kos_suggest_under_test", SUGGEST)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class SectionItemsHeadingTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="kos-suggest-heading-001-")
        self.root = Path(self._tmp.name)
        self.mod = load_suggest()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def test_english_heading_extracted(self) -> None:
        p = self.write("en.md",
                       "DONE\n署名\n\n## Observations & Suggestions\n\n- idea en\n")
        items = self.mod.section_items(str(p))
        self.assertIsNotNone(items, "英文标题段应被识别，不得返回 None")
        self.assertIn("idea en", "\n".join(items))

    def test_chinese_heading_still_works(self) -> None:
        p = self.write("zh.md",
                       "DONE\n署名\n\n## 观察与改进意见\n\n- 意见甲\n")
        items = self.mod.section_items(str(p))
        self.assertIsNotNone(items)
        self.assertIn("意见甲", "\n".join(items))

    def test_english_heading_case_insensitive(self) -> None:
        p = self.write("lower.md",
                       "DONE\n署名\n\n## observations & suggestions\n\n- idea lower\n")
        items = self.mod.section_items(str(p))
        self.assertIsNotNone(items, "英文标题应大小写不敏感")
        self.assertIn("idea lower", "\n".join(items))

    def test_check_report_echoes_english_section(self) -> None:
        p = self.write("check_en.md",
                       "DONE\n署名\n\n## Observations & Suggestions\n\n- idea check\n")
        proc = subprocess.run(
            [PY, "-B", str(CHECK_REPORT), str(p), "--no-suggest-check"],
            capture_output=True, text=True, timeout=120, env=dict(os.environ))
        self.assertIn("idea check", proc.stdout,
                      "check_report 应原样提取英文建议段")

    def test_tools_lint_invokes_suggest_on_english_heading(self) -> None:
        """英文标题须触发 suggestions 探针。

        用 UK_REPO 指向一个桩仓库：委派 lint 直接 OK，kos_suggest.py 为桩，
        被调用时打印唯一标记。若英文标题未被识别（bug），探针不会运行、标记
        不会出现——以此把「认英文标题」变成可观测行为。
        """
        fakeroot = self.root / "fakeroot"
        (fakeroot / "scripts" / "kos").mkdir(parents=True)
        (fakeroot / "scripts" / "kos" / "kos-report-lint.py").write_text(
            "#!/usr/bin/env python3\nimport sys\nprint('OK')\nsys.exit(0)\n",
            encoding="utf-8")
        (fakeroot / "scripts" / "kos" / "kos_suggest.py").write_text(
            "#!/usr/bin/env python3\nimport sys\n"
            "sys.stderr.write('STUB-SUGGEST-INVOKED\\n')\nsys.exit(1)\n",
            encoding="utf-8")
        report = self.write(
            "probe_en.md",
            "DONE\n署名\n\n## Observations & Suggestions\n\n- idea probe\n")
        env = dict(os.environ, UK_REPO=str(fakeroot), KOS_NO_RELEASE="1")
        proc = subprocess.run(
            [PY, "-B", str(TOOLS_LINT), str(report), "--no-release"],
            capture_output=True, text=True, timeout=120, env=env)
        self.assertIn("STUB-SUGGEST-INVOKED", proc.stdout + proc.stderr,
                      "英文标题应触发 suggestions 探针")


if __name__ == "__main__":
    unittest.main()
