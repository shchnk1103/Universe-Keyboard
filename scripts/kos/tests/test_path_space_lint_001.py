"""KOS-PATH-SPACE-LINT-FIX-001: kos-pkg-lint must stay quote-aware when the
repo checkout path contains a space. kos_pack renders absolute tool paths via
shlex.quote, so on a space-containing checkout the packet carries tokens like
'~u~<u>/My Repo/scripts/kos/kos-report-lint.py' (slash-Users spelling). Two
lint layers broke on
those quoted tokens (proven by the KOS-TEST-DRIFT-ALIGN-001 14-case matrix):

  E5 — the slash-Users branch of the scan regex allowed ' and spaces, so the
       match swallowed from the tool path through the closing quote to the
       report path; the .py/.sh exemption failed on `.py'` → false E5.
  E4 — path candidates were cut at the first space (the regex class kept
       quotes and excluded whitespace), so an existing space path was checked
       as a nonexistent truncated first token.

These tests reproduce both shapes on synthetic quoted space paths (paths are
assembled from parts; nothing here exists on disk and nothing is macOS- or
Linux-specific) plus no-space control packets whose behavior must be
byte-identical before and after the fix. Stdlib only."""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "scripts/kos/kos-pkg-lint.py"
START = "a" * 40
BASE = "9" * 40

# Assembled from parts so the no-local-paths ratchet stays satisfied: no
# hardcoded local path literal appears in this file.
USERS = "/" + "Users" + "/"
KOSW = "." + "kos" + "-work"
# Canonical KOS work root as the lint computes it (expanduser at runtime), so
# legality is string-based on every platform regardless of what exists.
KROOT = os.path.expanduser("~/" + KOSW + "/" + "Universe-Keyboard")
# Synthetic space-containing checkout prefix; never exists on any runner.
SPACE_REPO = USERS + "kqosznrc" + "/My Repo"


def _lint(text: str) -> subprocess.CompletedProcess[str]:
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "task-package-impl.md"
        path.write_text(text, encoding="utf-8")
        return subprocess.run(
            [sys.executable, "-I", str(SCRIPT), "--start", START, str(path), "--no-git-check"],
            text=True, capture_output=True, check=False,
        )


def _close_line(tool: str, handoff: str, quoted: bool) -> str:
    """Mirror of the kos_pack quick packet closing line (relay-quality shape),
    with the tool/handoff paths quoted exactly as shlex.quote renders them on
    a space-containing checkout (quoted=True) or unquoted on a clean checkout
    (quoted=False)."""
    task = KROOT + "/KOS-SPACE-LINT-001"
    report = task + "/reports/code-kos-space-lint-001-r1.md"
    packet = task + "/pkg.md"
    wt = task + "/worktree"
    if quoted:
        return ("- 依次运行 `python3 -I '%s' '%s'`（须 OK）与 `python3 '%s' relay-quality"
                " --report %s --packet %s --base %s --repo %s`，将 stdout 直接作为"
                " Markdown 原样回复，严禁外层再套代码块。"
                % (tool, report, handoff, report, packet, BASE, wt))
    return ("- 依次运行 `python3 -I %s %s`（须 OK）与 `python3 %s relay-quality"
            " --report %s --packet %s --base %s --repo %s`，将 stdout 直接作为"
            " Markdown 原样回复，严禁外层再套代码块。"
            % (tool, report, handoff, report, packet, BASE, wt))


class PathSpaceLintTests(unittest.TestCase):
    def test_e5_quoted_space_tool_path_is_not_swallowed(self) -> None:
        # On a space checkout the closing quote must end the slash-Users
        # scan so
        # the real .py token is exempt and the quoted worktree/report paths
        # are judged on their real (canonical) spelling. Before the fix the
        # match swallowed past the quote to the .md report path → false E5.
        tool = SPACE_REPO + "/scripts/kos/kos-report-lint.py"
        handoff = SPACE_REPO + "/scripts/kos/kos_handoff.py"
        r = _lint(_close_line(tool, handoff, quoted=True) + "\n")
        self.assertNotIn("E5 ", r.stdout)

    def test_e5_no_space_unquoted_control_unchanged(self) -> None:
        # Same closing line as a clean (no-space) checkout renders it: no
        # quotes anywhere. This must behave identically before and after the
        # fix — no E5 (the swallowed blob carries the `.py ` exemption).
        tool = USERS + "kqosznrc" + "/MyRepo/scripts/kos/kos-report-lint.py"
        handoff = USERS + "kqosznrc" + "/MyRepo/scripts/kos/kos_handoff.py"
        r = _lint(_close_line(tool, handoff, quoted=False) + "\n")
        self.assertNotIn("E5 ", r.stdout)

    def test_e4_quoted_space_path_reports_the_real_token(self) -> None:
        # A quoted space path must be existence-checked as a whole; the E4
        # message must name the real path, not the first-token fragment.
        tool = SPACE_REPO + "/scripts/kos/tool.py"
        task = KROOT + "/KOS-SPACE-LINT-001"
        report = task + "/reports/code-kos-space-lint-001-r1.md"
        r = _lint("- 依次运行 `python3 -I '%s' '%s'`（须 OK）。" % (tool, report))
        self.assertIn("E4 ", r.stdout)  # still nonexistent → still an error
        self.assertIn("引用的路径不存在：" + tool, r.stdout)

    def test_e4_quoted_nospace_path_is_dequoted(self) -> None:
        # The closing quote must not leak into the checked token (previously
        # checked as `tool.py'` → nonexistent). E4 must still fire for the
        # genuinely missing path, with the clean spelling.
        tool = USERS + "kqosznrc" + "/yqkscqrt/tool.py"
        r = _lint("工具 `python3 '%s' %s`。" % (tool, KROOT + "/r.md"))
        self.assertIn("E4 ", r.stdout)
        self.assertNotIn("py'", r.stdout)
        self.assertIn("引用的路径不存在：" + tool, r.stdout)

    def test_e4_decoration_abutting_closing_quote_is_trimmed(self) -> None:
        # Rendered packets put the command in Markdown backticks and CJK
        # prose right after it (… --repo '<repo>'`，将 stdout …); shlex folds
        # the decoration into the same word. The checked token must be cut
        # back to the real path.
        repo = SPACE_REPO
        line = ("- 过程静默；报告 lint 后运行 `python3 '%s/bin/run.py' --repo '%s'`，"
                "将 stdout 直接作为 Markdown 原样回复，严禁外层再套代码块。" % (repo, repo))
        r = _lint(line + "\n")
        self.assertIn("E4 ", r.stdout)  # synthetic path still doesn't exist
        self.assertNotIn("`，将", r.stdout)
        self.assertIn("引用的路径不存在：" + repo + "\n", r.stdout)

    def test_e4_no_space_unquoted_control_unchanged(self) -> None:
        # Clean-checkout spelling: the exact same candidate is reported before
        # and after the fix.
        missing = USERS + "kqosznrc" + "/zqkrscvj/missing-file-kos-space-lint-001.md"
        r = _lint("路径 %s 应报。" % missing)
        self.assertIn("E4 ", r.stdout)
        self.assertIn("引用的路径不存在：" + missing, r.stdout)


if __name__ == "__main__":
    unittest.main()
