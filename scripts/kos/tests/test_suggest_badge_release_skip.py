"""KOS-LINT-SUGGEST-REGRESSION-FIX-001: badge-release closing lines are not suggestions.

报告纪律 R3 要求终态报告收尾交卸行（「看板角色：<name> 已交卸」/「set <name> idle」/
「牌子已改回空闲」），这行常落在「## 观察与改进意见」节之后。section_items() 曾经把
它收成意见条目，导致 pending 误认（KOS-LIVE-PROPAGATE-001 曾靠手工移除该行绕过）。

修复语义：匹配交卸尾注形态的行 continue 跳过，但不 break——交卸行之后的普通文本
仍按原逻辑收为条目。三形态正则与 tools/kos-report-lint.py 的 BADGE_RELEASE_PATTERNS
只读对齐。真实 SUGGESTIONS.json / 台账永不触碰：CLI 用例把 KOS_HOME 指向临时目录。
"""
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

KOS = Path(__file__).resolve().parents[1]
SUGGEST = KOS / "kos_suggest.py"
PY = sys.executable

_spec = importlib.util.spec_from_file_location("kos_suggest_under_test", SUGGEST)
kos_suggest = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(kos_suggest)
section_items = kos_suggest.section_items

RELEASE_BADGE = "看板角色：Ivy 已交卸"
RELEASE_SET_IDLE = "set Ivy idle"
RELEASE_SIGN_BACK = "牌子已改回空闲"

ITEM = "- 优先把 lint 规则进 CI"
AFTER_RELEASE_PROSE = "收尾说明文字。"

REPORT_TEMPLATE = """DONE
Quinn

## 观察与改进意见

{body}
"""


def write_report(root: Path, body: str, name: str = "r.md") -> Path:
    root.mkdir(parents=True, exist_ok=True)
    path = root / name
    path.write_text(REPORT_TEMPLATE.format(body=body), encoding="utf-8")
    return path


class SectionItemsBadgeReleaseTests(unittest.TestCase):
    """section_items 语义：交卸尾注行跳过但不停收。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.reports = Path(self.tmp.name) / "reports"

    def test_release_line_inside_section_not_counted(self):
        # 交卸行落在观察节内：不再多计条目（历史缺陷场景）。
        path = write_report(self.reports, f"{ITEM}\n\n{RELEASE_BADGE}\n")
        self.assertEqual(section_items(path), ["优先把 lint 规则进 CI"])

    def test_text_after_release_line_still_collected(self):
        # 交卸行之后的普通文本仍按原逻辑收为条目（continue 不是 break）。
        path = write_report(self.reports, f"{ITEM}\n\n{RELEASE_BADGE}\n\n{AFTER_RELEASE_PROSE}\n")
        self.assertEqual(section_items(path), ["优先把 lint 规则进 CI", AFTER_RELEASE_PROSE])

    def test_report_without_release_unchanged(self):
        # 正常无尾注报告行为不变。
        path = write_report(self.reports, f"{ITEM}\n\n{AFTER_RELEASE_PROSE}\n")
        self.assertEqual(section_items(path), ["优先把 lint 规则进 CI", AFTER_RELEASE_PROSE])

    def test_each_release_form_is_skipped(self):
        # 三种交卸形态各一，匹配其一即跳过。
        for i, release in enumerate((RELEASE_BADGE, RELEASE_SET_IDLE, RELEASE_SIGN_BACK)):
            path = write_report(self.reports, f"{ITEM}\n\n{release}\n", name=f"r{i}.md")
            self.assertEqual(section_items(path), ["优先把 lint 规则进 CI"], release)

    def test_release_line_with_prefix_marks_still_skipped(self):
        # 交卸行带列表前缀也应跳过（转发器对整行做 search，不锚定行首）。
        path = write_report(self.reports, f"{ITEM}\n\n- {RELEASE_BADGE}\n")
        self.assertEqual(section_items(path), ["优先把 lint 规则进 CI"])


class PendingBadgeReleaseTests(unittest.TestCase):
    """CLI pending 语义：交卸尾注不造成误报，也不影响正常登记流程。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name) / "home"
        (self.home / "PM-LOG").mkdir(parents=True)
        (self.home / "SUGGESTIONS.json").write_text('{"topics": {}}', encoding="utf-8")
        self.reports = self.home / "reports"

    def run_suggest(self, *args):
        return subprocess.run(
            [PY, "-B", str(SUGGEST), *map(str, args)],
            env={**os.environ, "KOS_HOME": str(self.home)},
            capture_output=True, text=True, timeout=120,
        )

    def pending(self, report):
        return self.run_suggest("pending", report)

    def test_pending_does_not_count_release_line(self):
        # 历史缺陷场景：观察节 + 交卸尾注的正常报告，pending 只见 1 条真意见。
        report = write_report(self.reports, f"{ITEM}\n\n{RELEASE_BADGE}\n")
        result = self.pending(report)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("该报告有 1 条意见", result.stdout)
        self.assertIn(RELEASE_BADGE, report.read_text(encoding="utf-8"))
        self.assertNotIn(RELEASE_BADGE, result.stdout)

    def test_registered_report_with_release_tail_passes(self):
        # 唯一意见登记后，带交卸尾注的报告 pending 通过（KOS-LIVE-PROPAGATE-001 场景）。
        report = write_report(self.reports, f"{ITEM}\n\n{RELEASE_BADGE}\n")
        added = self.run_suggest("add", "--task", "KOS-LIVE-PROPAGATE-001", "--report", report,
                                 "--text", "优先把 lint 规则进 CI", "--topic", "lint-ci")
        self.assertEqual(added.returncode, 0, added.stdout + added.stderr)
        result = self.pending(report)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("均已登记", result.stdout)

    def test_pending_without_release_unchanged(self):
        # 正常无尾注报告行为不变。
        report = write_report(self.reports, f"{ITEM}\n\n{AFTER_RELEASE_PROSE}\n")
        result = self.pending(report)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("该报告有 2 条意见", result.stdout)


if __name__ == "__main__":
    unittest.main()
