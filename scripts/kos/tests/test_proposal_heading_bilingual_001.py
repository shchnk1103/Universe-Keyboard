"""KOS-PROPOSAL-HEADING-BILINGUAL-001：建议段标题的英文形态识别缺口。

背景：kos_suggest.py / tools/kos-report-lint.py 已按中英双语识别建议段标题，
但另外两处仍只认中文，于是英文模板（tools/kos-report-template.py template_en）
产出的报告会被当成「没有建议段」：

1. `scripts/kos/kos-pm-poll.py`：`PROPOSAL_SECTION_HEADING` 是单形态中文字面量。
   注意：该模块**没有**「读报告文本找建议段」的路径——提案来自 SUGGESTIONS.json，
   section 只是输出标签。所以这里校验的是词表本身与规范标签，防止它再次分叉成
   仅中文。
2. `scripts/kos/kos_handoff.py`：`_suggest_pending_warning()` 在 `--skip-lint`
   路径上先做一次标题存在性判断，只认中文 → 英文报告直接返回空，未登记意见
   的 ⚠ 提醒被静默丢掉。

红测只断言行为与词表，不复制实现细节。
"""
from __future__ import annotations

import importlib.util
import os
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KOS = REPO / "scripts" / "kos"

EN_HEADING = "## Observations & Suggestions"
ZH_HEADING = "## 观察与改进意见"
UNREGISTERED_ITEM = "- EN 报告的未登记意见：英文标题报告也要能触发提醒"


def _load_module(path: Path, name: str, sandbox: Path):
    """按文件路径加载带连字符的脚本（kos-pm-poll.py）并隔离其工作目录。"""
    old = os.environ.get("KOS_PM_POLL_WORK_DIR")
    os.environ["KOS_PM_POLL_WORK_DIR"] = str(sandbox)
    try:
        spec = importlib.util.spec_from_file_location(name, path)
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
        return module
    finally:
        if old is None:
            os.environ.pop("KOS_PM_POLL_WORK_DIR", None)
        else:
            os.environ["KOS_PM_POLL_WORK_DIR"] = old


def _write_report(directory: Path, heading: str) -> Path:
    report = directory / "code-r1.md"
    report.write_text(
        "DONE\n某个执行者（Executor（代码））\n\n# 任务报告\n\n正文。\n\n"
        f"{heading}\n\n{UNREGISTERED_ITEM}\n",
        encoding="utf-8",
    )
    return report


class _FakeResult:
    """替身：模拟 kos_suggest.py pending 的输出，避免真的去读建议账。"""

    def __init__(self, stdout: str):
        self.stdout = stdout
        self.stderr = ""
        self.returncode = 0


class ProposalHeadingVocabularyTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.sandbox = Path(self._tmp.name)
        self.mod = _load_module(KOS / "kos-pm-poll.py", "kos_pm_poll_under_test", self.sandbox)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_proposal_heading_recorded_bilingually(self) -> None:
        """词表必须含英文形态，否则英文报告的建议段永远对不上。"""
        headings = [h.lower() for h in self.mod.PROPOSAL_SECTION_HEADINGS]
        self.assertIn("观察与改进意见", headings)
        self.assertIn("observations & suggestions", headings)

    def test_proposal_section_label_stays_canonical(self) -> None:
        """输出标签保持中文规范形态，下游 format_proposal_line / --json 不用改。"""
        self.assertEqual(self.mod.PROPOSAL_SECTION_HEADING, "观察与改进意见")


class HandoffSuggestionGateTests(unittest.TestCase):
    """kos_handoff 的标题门：英文标题的报告不能再被静默跳过。"""

    def setUp(self) -> None:
        if str(KOS) not in sys.path:
            sys.path.insert(0, str(KOS))
        self.handoff = importlib.import_module("kos_handoff")
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _with_recorded_run(self, stdout: str):
        """把 subprocess.run 换成记录器，返回 (调用记录, 恢复函数)。"""
        calls = []
        original = self.handoff.subprocess.run

        def fake_run(cmd, *args, **kwargs):
            calls.append(list(cmd))
            return _FakeResult(stdout)

        self.handoff.subprocess.run = fake_run
        return calls, lambda: setattr(self.handoff.subprocess, "run", original)

    def test_handoff_observation_english(self) -> None:
        """英文标题 + 未登记条目 ⇒ 必须真的去跑 pending 并给出 ⚠ 提醒。"""
        report = _write_report(self.dir, EN_HEADING)
        calls, restore = self._with_recorded_run(UNREGISTERED_ITEM + "\n")
        try:
            warning = self.handoff._suggest_pending_warning(str(report), force=False)
        finally:
            restore()

        self.assertEqual(len(calls), 1, "英文标题没有触发 kos_suggest.py pending")
        self.assertIn("未登记", warning)

    def test_handoff_observation_chinese_still_works(self) -> None:
        """中文标题不能被这次放宽改坏（回归保护）。"""
        report = _write_report(self.dir, ZH_HEADING)
        calls, restore = self._with_recorded_run(UNREGISTERED_ITEM + "\n")
        try:
            warning = self.handoff._suggest_pending_warning(str(report), force=False)
        finally:
            restore()

        self.assertEqual(len(calls), 1)
        self.assertIn("未登记", warning)

    def test_report_without_suggestion_section_is_not_scanned(self) -> None:
        """没有建议段标题的报告不该白跑一趟 pending（原优化意图保留）。"""
        report = self.dir / "no-section.md"
        report.write_text("DONE\n某人\n\n# 报告\n\n没有建议段。\n", encoding="utf-8")
        calls, restore = self._with_recorded_run(UNREGISTERED_ITEM + "\n")
        try:
            warning = self.handoff._suggest_pending_warning(str(report), force=False)
        finally:
            restore()

        self.assertEqual(calls, [], "无建议段的报告不该调用 pending")
        self.assertEqual(warning, "")


if __name__ == "__main__":
    unittest.main()
