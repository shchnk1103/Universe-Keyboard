"""Exercise research-first checks through the real packet lint CLI."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

LINT = Path(__file__).resolve().parents[1] / 'kos-pkg-lint.py'


class ResearchFirstTests(unittest.TestCase):
    def lint(self, content, *options):
        with tempfile.TemporaryDirectory() as directory:
            packet = Path(directory) / 'packet.md'
            packet.write_text(content, encoding='utf-8')
            return subprocess.run(
                [sys.executable, '-B', str(LINT), '--start', 'a' * 40,
                 '--no-git-check', *options, str(packet)],
                capture_output=True, text=True, check=False)

    def test_research_with_link_passes(self):
        result = self.lint('任务类别：行为对齐\n## 事前调研\n产品 1.0：行为。 https://example.org/source\n')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn('RESEARCH-FIRST', result.stdout)

    def test_no_source_warns_and_strict_blocks(self):
        text = '任务类别：行为对齐\n## 事前调研\n参考了微信输入法。\n'
        warning = self.lint(text)
        self.assertEqual(warning.returncode, 0, warning.stdout + warning.stderr)
        self.assertIn('缺少出处', warning.stdout)
        strict = self.lint(text, '--research-first', 'error')
        self.assertEqual(strict.returncode, 1, strict.stdout + strict.stderr)
        self.assertIn('缺少出处', strict.stdout)

    def test_missing_section_and_off(self):
        text = 'Task category: behavior-alignment\n## Goal\nExample\n'
        self.assertIn('缺少事前调研节', self.lint(text).stdout)
        self.assertNotIn('RESEARCH-FIRST', self.lint(text, '--research-first', 'off').stdout)

    def test_repo_path_and_unrelated_task(self):
        with_path = '任务类别：行为对齐\n## 事前调研\n来源：`src/keyboard.swift`\n'
        self.assertNotIn('RESEARCH-FIRST', self.lint(with_path).stdout)
        other = self.lint('任务类别：纯内部工具\n## 工作\n参考了微信输入法。\n')
        self.assertEqual(other.returncode, 0, other.stdout + other.stderr)
        self.assertNotIn('RESEARCH-FIRST', other.stdout)

    def test_source_outside_section_does_not_count(self):
        text = '任务类别：行为对齐\n## 事前调研\n参考了微信输入法。\n## 其他\nhttps://example.org\n'
        self.assertIn('缺少出处', self.lint(text).stdout)


if __name__ == '__main__':
    unittest.main()
