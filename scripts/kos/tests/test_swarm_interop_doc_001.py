"""KOS-SWARM-INTEROP-001: docs/kos/swarm-interop.md 文档合规测试.

Problem: swarm（一个任务内部多代理并行、父会话收口）与 KOS 的互通只有
口头约定，没有落成文档——什么任务可以用 swarm、什么任务必须走
lead/board、swarm 子代理能否重复领工牌、swarm 产出是否豁免报告纪律，
均无书面约束，新会话容易按各自习惯行事。

Contract under test:
- docs/kos/swarm-interop.md 存在，且为规范 swarm 使用方式的文档；
- 「何时用」必须写明：单个大任务内部拆调研/实现/自查、整单交给一个
  herdr 会话长 worker；
- 「何时不用」必须写明：互不相干的小任务走 lead/board、KOS 席位不直接
  swarm；
- 工牌纪律必须写明：swarm 内子代理不得重复领取 KOS 工牌，父会话一张牌
  走全程；
- 产出纪律必须写明：swarm 产出仍按 KOS 报告纪律（reports/ 目录、
  SHA-256、kos-report-lint lint）。

测试只做文档合规（存在性 + 关键约束语句），不执行任何 KOS 工具。
"""
from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
DOC = ROOT / "docs" / "kos" / "swarm-interop.md"


class SwarmInteropDocComplianceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.assertTrue(DOC.exists(), f"缺少规范文档: {DOC}")
        cls.text = DOC.read_text(encoding="utf-8")

    def test_document_states_purpose(self) -> None:
        # 文档必须明确它是 swarm 与 KOS 的互通规范
        for needle in ("swarm", "KOS"):
            self.assertIn(needle, self.text)

    def test_when_to_use_swarm(self) -> None:
        # 何时用：单个大任务内部拆调研/实现/自查，整单交一个 herdr 会话长 worker
        self.assertIn("单个大任务", self.text)
        self.assertIn("调研", self.text)
        self.assertIn("实现", self.text)
        self.assertIn("自查", self.text)
        self.assertIn("herdr", self.text)
        self.assertIn("长 worker", self.text)

    def test_when_not_to_use_swarm(self) -> None:
        # 何时不用：互不相干的小任务走 lead/board；KOS 席位不直接 swarm
        self.assertIn("互不相干", self.text)
        self.assertIn("lead", self.text)
        self.assertIn("board", self.text)
        self.assertIn("席位不直接 swarm", self.text)

    def test_badge_discipline(self) -> None:
        # 工牌纪律：子代理不得重复领 KOS 工牌；父会话一张牌走全程
        self.assertIn("子代理不得重复领取 KOS 工牌", self.text)
        self.assertIn("一张牌走全程", self.text)
        self.assertIn("父会话", self.text)

    def test_output_discipline_reports_sha_lint(self) -> None:
        # 产出纪律：仍按 KOS 报告纪律 reports/ + SHA-256 + lint
        self.assertIn("reports/", self.text)
        self.assertIn("SHA-256", self.text)
        self.assertIn("kos-report-lint.py", self.text)
        self.assertIn("不豁免任何报告纪律", self.text)


if __name__ == "__main__":
    unittest.main()
